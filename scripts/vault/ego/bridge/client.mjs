import {spawn} from "node:child_process";
import {createPublicKey} from "node:crypto";
import {once} from "node:events";
import {fileURLToPath} from "node:url";
import {fixtureVerifier} from "../flow/approval.mjs";
import {frame, readFrame} from "./frame.mjs";

function decode(value) {
  if (typeof value !== "string") throw new Error("invalid fixture type");
  const bytes = Buffer.from(value, "base64");
  if (bytes.toString("base64") !== value) throw new Error("invalid fixture base64");
  return bytes;
}

export function fixtureBridge({
  now = Date.now, send = (pipe, bytes) => pipe.end(bytes), receive = readFrame,
} = {}) {
  let used = false;
  return async function authorize(target) {
    if (used) return false;
    used = true;
    const child = spawn(process.execPath, [fileURLToPath(new URL("mac.mjs", import.meta.url))], {
      stdio: ["pipe", "pipe", "ignore", "pipe"], env: {}, timeout: 5000,
    });
    const closed = once(child, "close").catch(() => [null]);
    child.stdin.on("error", () => child.kill());
    try {
      const key = await readFrame(child.stdio[3]);
      const publicKey = createPublicKey({key: decode(key), format: "der", type: "spki"});
      const {request, consume} = fixtureVerifier(publicKey)("employee-a", "session-a", now);
      send(child.stdin, frame({request, target}));
      const reply = await receive(child.stdout);
      const [status] = await closed;
      return status === 0 && Object.keys(reply).length === 2 &&
        consume(target, {decision: reply.decision, signature: decode(reply.signature)});
    } catch {
      child.kill();
      return false;
    }
  };
}
