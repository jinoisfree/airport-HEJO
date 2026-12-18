import assert from "node:assert/strict";
import test from "node:test";
import {browser} from "../extension/browser.mjs";
import {fixtureDevice} from "../flow/approval.mjs";
import {fixtureBridge} from "./client.mjs";
import {frame, readFrame} from "./frame.mjs";

test("one child approval writes only once in the selected document", async () => {
  const b = browser({authorize: fixtureBridge()});
  const other = b.open(1);
  other.tab.active = false;
  const selected = b.open(2);
  await selected.click();
  selected.tab.active = false;
  other.tab.active = true;
  await other.click();
  assert.deepEqual(selected.writes, ["HEJO-FIXTURE"]);
  assert.deepEqual(other.writes, []);
});

for (const [reason, mutate] of Object.entries({
  "duplicate frames": bytes => Buffer.concat([bytes, bytes]),
  "disconnect": bytes => bytes.subarray(0, 6),
  "oversize header": () => Buffer.from([1, 4, 0, 0]),
  "arbitrary field": (_, input) => frame({...input, value: "other"}),
  "script": (_, input) => frame({...input, target: {...input.target, script: "other"}}),
  "different signed tab": (_, input) => frame({...input, target: {...input.target, tabId: 2}}),
})) {
  test(reason + " cannot write", async () => {
    let sent = false;
    const authorize = fixtureBridge({send(pipe, bytes) {
      const altered = mutate(bytes, JSON.parse(bytes.subarray(4)));
      pipe.end(altered);
      sent = true;
    }});
    const tab = browser({authorize}).open(1);
    await tab.click();
    assert.ok(sent);
    assert.deepEqual(tab.writes, []);
  });
}

for (const reason of [
  "navigation", "tab switch", "delay", "invalid base64", "forged signature", "key substitution",
]) {
  test(reason + " during round trip cannot write", async () => {
    let clock = Date.now();
    const now = () => clock;
    let input, received = false;
    const authorize = fixtureBridge({
      now,
      send(pipe, bytes) {
        input = JSON.parse(bytes.subarray(4));
        pipe.end(bytes);
      },
      async receive(pipe) {
        const reply = await readFrame(pipe);
        if (reason === "navigation") b.webNavigation.onBeforeNavigate.fire({tabId: 1, frameId: 0});
        if (reason === "tab switch") b.tabs.onActivated.fire({tabId: 2, windowId: 1});
        if (reason === "delay") clock = input.target.expiresAt;
        if (reason === "invalid base64") reply.signature += "!";
        if (reason === "forged signature" || reason === "key substitution") {
          const other = fixtureDevice();
          const forged = other.decide(input.request, input.target, reply.decision);
          reply.signature = forged.signature.toString("base64");
          if (reason === "key substitution") {
            reply.key = other.publicKey.export({format: "der", type: "spki"}).toString("base64");
          }
        }
        received = true;
        return reply;
      },
    });
    const b = browser({authorize, now});
    const tab = b.open(1);
    await tab.click();
    assert.ok(received);
    assert.deepEqual(tab.writes, []);
  });
}
