import assert from "node:assert/strict";
import {createHash, generateKeyPairSync, sign, verify} from "node:crypto";
import test from "node:test";
import {browser} from "../extension/browser.mjs";
import {fixtureDevice} from "./approval.mjs";

function scenario(answer) {
  let clock = 1000;
  const now = () => clock;
  const device = fixtureDevice();
  const {request, consume} = device.pending("employee-a", "session-a", now);
  const results = [];
  const b = browser({now, authorize(target) {
    const reply = answer({
      device, request, target, b,
      expire() { clock = target.expiresAt; },
    });
    const accepted = consume(target, reply);
    results.push(accepted);
    return accepted;
  }});
  return {b, results};
}

const approve = ({device, request, target}) => device.decide(request, target, "allow-fixture");

test("neither replay nor a new approval after cancellation can reopen a request", async () => {
  const attempts = [];
  const now = () => 1000;
  const device = fixtureDevice();
  const b = browser({now, authorize(target) {
    for (const decision of ["allow-fixture", "cancel-fixture"]) {
      const {request, consume} = device.pending("employee-a", "session-a", now);
      const reply = device.decide(request, target, decision);
      attempts.push(consume(target, reply), consume(target, reply),
        consume(target, approve({device, request, target})));
    }
    return false;
  }});
  await b.open(1).click();
  assert.deepEqual(attempts, [true, false, false, false, false, false]);
});

test("one signed request writes once to the selected document and cannot be reused", async () => {
  const {b, results} = scenario(approve);
  const other = b.open(1);
  other.tab.active = false;
  const selected = b.open(2);
  await selected.click();
  selected.tab.active = false;
  other.tab.active = true;
  await other.click(); // Even a fresh signature for this document cannot reuse the request.
  assert.deepEqual(results, [true, false]);
  assert.deepEqual(selected.writes, ["HEJO-FIXTURE"]);
  assert.deepEqual(other.writes, []);
});

for (const [field, replacement] of Object.entries({
  tabId: 2, windowId: 2, frameId: 1, documentId: "other",
  origin: "https://example.com:8443", url: "https://example.com/other",
  nonce: "other", issuedAt: 999, expiresAt: 31001,
})) {
  test("signature for a different " + field + " is refused", async () => {
    const {b, results} = scenario(context =>
      approve({...context, target: {...context.target, [field]: replacement}}));
    const t = b.open(1);
    await t.click();
    assert.deepEqual(results, [false]);
    assert.deepEqual(t.writes, []);
  });
}

for (const [reason, answer] of Object.entries({
  "different request": c => approve({...c, request: {...c.request, id: "other"}}),
  "different employee": c => approve({...c, request: {...c.request, employee: "other"}}),
  "different session": c => approve({...c, request: {...c.request, session: "other"}}),
  "untrusted key": c => approve({...c, device: fixtureDevice()}),
  "cancel": c => c.device.decide(c.request, c.target, "cancel-fixture"),
  "modified decision": c => ({
    ...c.device.decide(c.request, c.target, "cancel-fixture"), decision: "allow-fixture",
  }),
  "corrupt signature": c => {
    const reply = approve(c);
    reply.signature[0] ^= 1;
    return reply;
  },
  "expiry boundary": c => {
    const reply = approve(c);
    c.expire();
    return reply;
  },
})) {
  test(reason + " prevents input", async () => {
    const {b, results} = scenario(answer);
    const t = b.open(1);
    await t.click();
    assert.deepEqual(results, [false]);
    assert.deepEqual(t.writes, []);
  });
}

test("a valid lock signature from the proof format cannot authorize fixture input", async () => {
  const {privateKey, publicKey} = generateKeyPairSync("ec", {namedCurve: "prime256v1"});
  const point = publicKey.export({format: "der", type: "spki"}).subarray(-65);
  const fingerprint = createHash("sha256").update(point).digest("hex");
  const fields = ["HEJO-Vault-v1", "server-a", fingerprint, "session-a", "head", "직원",
    "requester-a", "lock", "bitwarden", "id-a", "approve", "nonce-a", "1900000000"];
  const message = Buffer.concat(fields.flatMap(field => {
    const size = Buffer.alloc(4);
    size.writeUInt32BE(Buffer.byteLength(field));
    return [size, Buffer.from(field)];
  }));
  const signature = sign("sha256", message, privateKey);
  assert.ok(verify("sha256", message, publicKey, signature));
  const {b, results} = scenario(() => ({decision: "allow-fixture", signature}));
  const t = b.open(1);
  await t.click();
  assert.deepEqual(results, [false]);
  assert.deepEqual(t.writes, []);
});

for (const [event, interrupt] of Object.entries({
  "tab replacement": b => b.tabs.onReplaced.fire(2, 1),
  "reload": b => b.open(1),
  "navigate and return": b => {
    b.webNavigation.onBeforeNavigate.fire({tabId: 1, frameId: 0});
    b.webNavigation.onCommitted.fire({tabId: 1, frameId: 0});
  },
})) {
  test(event + " invalidates the document even with a valid signature", async () => {
    const {b, results} = scenario(c => {
      const reply = approve(c);
      interrupt(c.b);
      return reply;
    });
    const t = b.open(1);
    await t.click();
    assert.deepEqual(results, [true]);
    assert.deepEqual(t.writes, []);
  });
}

test("child frames never reach the signer", async () => {
  const {b, results} = scenario(approve);
  const child = b.open(1, true);
  await child.click();
  assert.deepEqual(results, []);
  assert.deepEqual(child.writes, []);
});
