import assert from "node:assert/strict";
import {execFileSync, spawnSync} from "node:child_process";
import {randomUUID} from "node:crypto";
import {mkdtempSync, rmSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import test, {after, before} from "node:test";
import {fileURLToPath} from "node:url";
import {browser} from "../extension/browser.mjs";
import {fixtureDevice} from "../flow/approval.mjs";
import {fixtureBridge as bridge} from "./client.mjs";
import {frame, readFrame} from "./frame.mjs";

const directory = mkdtempSync(join(tmpdir(), "hejo-fixture-"));
const executable = join(directory, "mac");
after(() => rmSync(directory, {recursive: true, force: true}));
before(() => {
  execFileSync("/usr/bin/swiftc", [
    fileURLToPath(new URL("mac.swift", import.meta.url)), "-o", executable,
    "-module-cache-path", join(directory, "cache"),
  ], {env: {PATH: "/usr/bin:/bin", HOME: directory, HERMES_HOME: directory}});
});
const fixtureBridge = options => bridge(executable, options);

test("live approval binds the CDP target, loader and loopback origin", async () => {
  const issuedAt = Date.now();
  const origin = "http://127.0.0.1:50000";
  const target = {
    targetId: "A".repeat(32), loaderId: "B".repeat(32),
    origin, url: origin + "/hejo-document-fixture",
    nonce: randomUUID(), issuedAt, expiresAt: issuedAt + 30000,
  };
  assert.equal(await fixtureBridge()(target), true);
  for (const change of [
    {loaderId: undefined}, {targetId: ""}, {tabId: 1},
    {frameId: 1}, {executionContextId: 7}, {worldName: "page"},
    {origin: "https://example.com", url: "https://example.com/hejo-document-fixture"},
  ]) assert.equal(await fixtureBridge()({...target, ...change}), false);
  for (const change of [
    {targetId: "C".repeat(32)}, {loaderId: "D".repeat(32)},
    {origin: origin.replace("50000", "50001"), url: origin.replace("50000", "50001") + "/hejo-document-fixture"},
  ]) {
    let signed = false;
    const authorize = fixtureBridge({
      send(pipe, bytes) {
        const input = JSON.parse(bytes.subarray(4));
        pipe.end(frame({...input, target: {...target, ...change}}));
      },
      async receive(pipe) {
        const reply = await readFrame(pipe);
        signed = true;
        return reply;
      },
    });
    assert.equal(await authorize(target), false);
    assert.ok(signed);
  }
});

test("Swift signs exactly 1024 bytes but rejects overflow and duplicate fields before signing", () => {
  const issuedAt = Date.now();
  const input = {
    request: {id: randomUUID(), employee: "employee-a", session: "session-a"},
    target: {
      tabId: 1, windowId: 1, frameId: 0, documentId: "document-1",
      origin: "https://example.com", url: "https://example.com/hejo-document-fixture",
      nonce: randomUUID(), issuedAt, expiresAt: issuedAt + 30000,
    },
  };
  function run(body, expected) {
    const header = Buffer.alloc(4);
    header.writeUInt32LE(body.length);
    const result = spawnSync(executable, [], {
      input: Buffer.concat([header, body]), env: {}, timeout: 5000,
      stdio: ["pipe", "pipe", "pipe", "pipe"],
    });
    assert.equal(result.status, expected);
    assert.equal(result.stdout.length > 0, expected === 0);
  }
  const body = frame(input).subarray(4);
  run(Buffer.from(body.toString().replace('"tabId":1', '"tabId":1,"tabId":1')), 1);
  input.target.documentId += "0".repeat(1024 - body.length);
  const full = frame(input).subarray(4);
  assert.equal(full.length, 1024);
  run(full, 0);
  run(Buffer.from(full.toString().replace("document-1", "document-10")), 1);
});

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
  "subframe": (_, input) => frame({...input, target: {...input.target, frameId: 1}}),
  "different signed document": (_, input) =>
    frame({...input, target: {...input.target, documentId: "document-99"}}),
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
