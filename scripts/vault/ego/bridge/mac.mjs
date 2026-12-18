// One simulated approval per child. Send its temporary verification key on a
// separate inherited pipe before the extension sends its request.
import {createWriteStream} from "node:fs";
import {fixtureDevice} from "../flow/approval.mjs";
import {frame, readFrame} from "./frame.mjs";

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const id = n => Number.isSafeInteger(n) && n >= 0;
function valid({request, target: t}) {
  const now = Date.now();
  return Object.keys(request).length === 3 && typeof request.id === "string" && uuid.test(request.id) &&
    request.employee === "employee-a" && request.session === "session-a" &&
    Object.keys(t).length === 9 && id(t.tabId) && id(t.windowId) && t.frameId === 0 &&
    typeof t.documentId === "string" && /^document-[1-9][0-9]*$/.test(t.documentId) &&
    typeof t.nonce === "string" && uuid.test(t.nonce) &&
    t.origin === "https://example.com" && t.url === t.origin + "/hejo-document-fixture" &&
    id(t.issuedAt) && t.expiresAt === t.issuedAt + 30_000 &&
    t.issuedAt <= now && now < t.expiresAt;
}

try {
  const device = fixtureDevice();
  const key = device.publicKey.export({format: "der", type: "spki"});
  createWriteStream(null, {fd: 3}).end(frame(key.toString("base64")));
  const input = await readFrame(process.stdin);
  if (Object.keys(input).length !== 2 || !valid(input)) throw new Error("invalid request");
  const reply = device.decide(input.request, input.target, "allow-fixture");
  process.stdout.write(frame({decision: reply.decision, signature: reply.signature.toString("base64")}));
} catch {
  process.exitCode = 1;
}
