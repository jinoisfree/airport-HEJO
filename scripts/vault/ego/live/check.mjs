// Run explicitly with node scripts/vault/ego/live/check.mjs on the Ego Lite host.
import assert from "node:assert/strict";
import {execFileSync, spawnSync} from "node:child_process";
import {randomUUID} from "node:crypto";
import {mkdtempSync, rmSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {fileURLToPath} from "node:url";
import {fixtureBridge} from "../bridge/client.mjs";
import {readFrame} from "../bridge/frame.mjs";
import {browser} from "../extension/browser.mjs";

const name = "HEJO AC04 " + randomUUID();
const url = "data:text/html,<title>HEJO</title><input>";

export async function check(task, first, selected, mac) {
  await Promise.all([first, selected].map(page => page.goto(url)));
  async function prepare(page) {
    return page.evaluate(expected => {
      if (window !== top || location.href !== expected) throw Error("unexpected document");
      const field = document.querySelector("input");
      const bytes = crypto.getRandomValues(new Uint8Array(16));
      bytes[6] = bytes[6] & 15 | 64;
      bytes[8] = bytes[8] & 63 | 128;
      const nonce = Array.from(bytes, (b, i) =>
        ([4, 6, 8, 10].includes(i) ? "-" : "") + b.toString(16).padStart(2, "0")).join("");
      let stale = false;
      let writes = 0;
      addEventListener("pagehide", () => { stale = true; }, {once: true});
      window.deliver = reply => {
        const now = Date.now();
        if (!stale && location.href === expected && reply?.nonce === nonce &&
            now >= reply.issuedAt && now < reply.expiresAt &&
            document.querySelector("input") === field && !field.form && !field.value) {
          stale = true;
          field.value = "HEJO-FIXTURE";
          writes++;
        }
        return [writes, document.querySelector("input").value];
      };
      return nonce;
    }, url);
  }
  const deliver = (page, reply) => page.evaluate(value => window.deliver(value), reply);
  const blank = [0, ""];
  const other = await prepare(first);
  const nonce = await prepare(selected);
  assert.notEqual(other, nonce);

  // Only the nonce comes from the live DOM. Chrome extension IDs and HTTPS
  // origin remain synthetic and never grant access to an external website.
  function request(value, authorize, now = Date.now) {
    const fixture = browser({authorize, now});
    fixture.open(1).tab.active = false;
    return fixture.open(2).sendMessage({type: "check-fixture", nonce: value});
  }
  let original;
  const sign = fixtureBridge(mac, {receive: async pipe => original = await readFrame(pipe)});
  const reply = await request(nonce, sign);
  assert.equal(reply.nonce, nonce);
  assert.deepEqual(await deliver(first, reply), blank);
  assert.deepEqual(await deliver(selected, reply), [1, "HEJO-FIXTURE"]);
  await selected.evaluate(() => { document.querySelector("input").value = ""; });
  assert.deepEqual(await deliver(selected, reply), [1, ""]);
  assert.equal(await request(nonce, sign), false);
  let injected = false;
  const replay = fixtureBridge(mac, {receive: async pipe => {
    await readFrame(pipe);
    injected = true;
    return original;
  }});
  assert.equal(await request(nonce, replay), false);
  assert.ok(injected);
  assert.deepEqual(await deliver(selected, original), [1, ""]);

  await selected.reload();
  const fresh = await prepare(selected);
  assert.notEqual(fresh, nonce);
  assert.deepEqual(await deliver(selected, reply), blank);
  const pending = await request(fresh, fixtureBridge(mac));
  assert.equal(pending.nonce, fresh);
  await selected.evaluate(() => {
    const field = document.querySelector("input");
    field.replaceWith(field.cloneNode());
  });
  assert.deepEqual(await deliver(selected, pending), blank);

  await selected.reload();
  const before = await prepare(selected);
  const back = await request(before, fixtureBridge(mac));
  assert.equal(back.nonce, before);
  await selected.goto("data:text/html,<title>Away</title>");
  await selected.evaluate(() => history.back());
  await selected.waitForURL(url);
  if (!await selected.evaluate(() => typeof window.deliver === "function")) {
    assert.notEqual(await prepare(selected), before);
  }
  assert.deepEqual(await deliver(selected, back), blank);

  await selected.reload();
  const last = await prepare(selected);
  // Sign near the end of the fixture lifetime, then cross its actual deadline.
  const issued = Date.now() - 27000;
  const expiring = await request(last, fixtureBridge(mac), () => issued);
  assert.equal(expiring.nonce, last);
  await selected.waitForFunction(end => Date.now() >= end, expiring.expiresAt, {timeout: 5000});
  assert.deepEqual(await deliver(selected, expiring), blank);
  assert.deepEqual(await deliver(first, reply), blank);
  assert.equal((await task.pages()).length, 2);
  console.log("HEJO_FIXTURE_PASS");
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const dir = mkdtempSync(join(tmpdir(), "hejo-ego-"));
  try {
    const mac = join(dir, "mac");
    execFileSync("/usr/bin/swiftc", [fileURLToPath(new URL("../bridge/mac.swift", import.meta.url)),
      "-o", mac, "-module-cache-path", join(dir, "cache")],
      {env: {PATH: "/usr/bin:/bin", HOME: dir, HERMES_HOME: dir}});
    const round = input => {
      const result = spawnSync("ego-browser", ["nodejs"], {
        input, encoding: "utf8", env: {...process.env, HERMES_HOME: dir},
      });
      // Do not echo tab titles or try to resume a failed or handed-off space.
      // The installed CLI forwards console.log on stderr. Never print either stream.
      const lines = [result.stdout, result.stderr].join("\n").split(/\r?\n/);
      if (result.status !== 0 || lines.some(line => line.includes("user_control"))) {
        throw Error("Ego round interrupted. Check the signed fixture task.");
      }
      return lines;
    };
    const result = round(`
      const {check} = await import(${JSON.stringify(import.meta.url)});
      const task = await createTaskSpace(${JSON.stringify(name)});
      try {
        await check(task, task.page("p1"), await task.newPage(), ${JSON.stringify(mac)});
      } catch (error) {
        if (error.code !== "ERR_ASSERTION") throw error;
        console.log("HEJO_FIXTURE_FAIL");
      }
    `);
    const passed = result.includes("HEJO_FIXTURE_PASS");
    if (!passed && !result.includes("HEJO_FIXTURE_FAIL")) throw Error("Missing Ego verdict");
    const cleanup = round(`
      const task = await useTaskSpace(${JSON.stringify(name)});
      await task.finish({keep: []});
      console.log("HEJO_FIXTURE_FINISHED");
    `);
    assert.ok(cleanup.includes("HEJO_FIXTURE_FINISHED"), "Ego cleanup not confirmed");
    assert.ok(passed, "Signed fixture failed");
    console.log("HEJO selected=1 other=0 reuse=0 replay=0 reload=0 field=0 back=0 expired=0 finished");
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}
