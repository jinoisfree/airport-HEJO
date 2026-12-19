import assert from "node:assert/strict";
import {execFileSync, spawn} from "node:child_process";
import {once} from "node:events";
import {mkdtempSync, rmSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {createInterface} from "node:readline";
import test from "node:test";
import {fileURLToPath} from "node:url";
import {fixtureBridge} from "../bridge/client.mjs";
import {browser} from "../extension/browser.mjs";

test("WKWebView consumes a Swift fixture approval only in the original DOM", async t => {
  const directory = mkdtempSync(join(tmpdir(), "hejo-dom-"));
  t.after(() => rmSync(directory, {recursive: true, force: true}));
  const env = {PATH: "/usr/bin:/bin", HOME: directory, HERMES_HOME: directory,
    CFFIXED_USER_HOME: directory};
  const cwd = fileURLToPath(new URL(".", import.meta.url));
  for (const [input, output] of [["../bridge/mac.swift", "mac"], ["renderer.swift", "renderer"]]) {
    execFileSync("/usr/bin/swiftc", [...(output === "renderer" ? ["-parse-as-library"] : []),
      input, "-o", join(directory, output),
      "-module-cache-path", join(directory, "cache")], {cwd, env});
  }

  const child = spawn(join(directory, "renderer"), [], {
    cwd, env, timeout: 30000, stdio: ["pipe", "pipe", "pipe"],
  });
  const closed = once(child, "close");
  t.after(() => child.kill());
  const lines = createInterface({input: child.stdout});
  const diagnostics = [];
  child.stderr.on("data", chunk => diagnostics.push(chunk));
  // The renderer asks only after a real DOM listener requested check-fixture.
  // Hold the worker's verified reply in Swift across each navigation.
  let selected, other;
  const seen = [];
  let originalNonce;
  for await (const record of lines) {
    assert.ok(!record.includes("HEJO-FIXTURE"));
    const [line, payload] = record.split(" ");
    const message = JSON.parse(payload);
    assert.deepEqual(Object.keys(message).sort(), ["nonce", "type"]);
    seen.push(line);
    if (line !== "reuse") {
      const b = browser({authorize: fixtureBridge(join(directory, "mac"))});
      other = b.open(1);
      other.tab.active = false;
      selected = b.open(2);
    } else {
      selected.tab.active = false;
      other.tab.active = true;
    }
    const tab = line === "reuse" ? other : selected;
    const reply = await tab.sendMessage(message);
    assert.equal(Boolean(reply), line !== "reuse");
    if (line === "selected") originalNonce = reply.nonce;
    if (line === "reuse") assert.notEqual(message.nonce, originalNonce);
    else assert.equal(reply.nonce, message.nonce);
    const response = JSON.stringify(reply);
    assert.ok(!response.includes("HEJO-FIXTURE"));
    child.stdin.write(response + "\n");
  }
  const status = await closed;
  const stderr = Buffer.concat(diagnostics);
  assert.ok(!stderr.includes("HEJO-FIXTURE"));
  const failure = stderr.toString().match(/DOM assertion failed at line \d+/);
  assert.deepEqual(status, [0, null], failure?.[0] ?? "Renderer failed");
  assert.deepEqual(seen, ["selected", "reuse", "reload", "back", "replace", "field",
    "reinsert", "attribute", "history", "covered", "refocus", "form"]);
});
