// Run explicitly with node scripts/vault/ego/live/check.mjs on the Ego Lite host.
import assert from "node:assert/strict";
import {execFileSync, spawnSync} from "node:child_process";
import {randomUUID} from "node:crypto";
import {mkdtempSync, rmSync} from "node:fs";
import {createServer} from "node:http";
import {once} from "node:events";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {fileURLToPath} from "node:url";
import {fixtureBridge} from "../bridge/client.mjs";
import {readFrame} from "../bridge/frame.mjs";

const name = "HEJO AC04 " + randomUUID();

export async function check(task, first, selected, mac) {
  // data: URLs have opaque origins. Serve only static, synthetic HTML.
  const server = createServer((req, res) => {
    res.writeHead(req.url === "/hejo-document-fixture" ? 200 : 404, {
      "Content-Type": "text/html", "Cache-Control": "no-store",
      "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
    });
    res.end("<title>HEJO</title><input>");
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  try {
    const url = "http://127.0.0.1:" + server.address().port + "/hejo-document-fixture";
    await exercise(task, first, selected, mac, url);
  } finally {
    server.close();
    server.closeAllConnections();
  }
}

async function exercise(task, first, selected, mac, url) {
  const origin = new URL(url).origin;
  async function identity(page) {
    const {frameTree: {frame}} = await page.cdp("Page.getFrameTree");
    const targetId = page.targetId;
    if (!targetId || !frame.loaderId || frame.parentId || frame.id !== targetId ||
        frame.securityOrigin !== origin || frame.url !== url || frame.urlFragment) return null;
    return {targetId, loaderId: frame.loaderId, origin: frame.securityOrigin, url: frame.url};
  }
  const tabs = await task.tabs();
  assert.equal(tabs.length, 2);
  for (const tab of tabs) assert.equal(tab.openedBy, "agent");
  await Promise.all([first, selected].map(page => page.goto(url)));
  async function prepare(page) {
    const target = await identity(page);
    assert.ok(target);
    const nonce = await page.evaluate(expected => {
      if (window !== top || location.href !== expected.url || location.origin !== expected.origin) {
        throw Error("unexpected document");
      }
      const field = document.querySelector("input");
      const bytes = crypto.getRandomValues(new Uint8Array(16));
      bytes[6] = bytes[6] & 15 | 64;
      bytes[8] = bytes[8] & 63 | 128;
      const nonce = Array.from(bytes, (b, i) =>
        ([4, 6, 8, 10].includes(i) ? "-" : "") + b.toString(16).padStart(2, "0")).join("");
      let stale = false;
      let writes = 0;
      // The URL and even the original input can be restored before delivery.
      // This static fixture has no legitimate node removals during approval.
      const observer = new MutationObserver(checkRemovals);
      function invalidate() {
        stale = true;
        observer.disconnect();
      }
      function checkRemovals(records) {
        if (records.some(record => record.removedNodes.length)) invalidate();
      }
      observer.observe(document, {childList: true, subtree: true});
      for (const event of ["pagehide", "hashchange", "popstate"]) {
        addEventListener(event, invalidate, {once: true});
      }
      window.navigation.addEventListener("navigate", invalidate, {once: true});
      window.deliver = reply => {
        checkRemovals(observer.takeRecords());
        const now = Date.now();
        if (!stale && location.href === expected.url && location.origin === expected.origin &&
            reply?.nonce === nonce &&
            now >= reply.issuedAt && now < reply.expiresAt &&
            document.querySelector("input") === field && !field.form && !field.value) {
          invalidate();
          field.value = "HEJO-FIXTURE";
          writes++;
        }
        return [writes, document.querySelector("input").value];
      };
      window.inspectFixture = () => [writes, document.querySelector("input").value];
      return nonce;
    }, {url, origin});
    return Object.freeze({...target, nonce});
  }
  async function matches(page, target) {
    const current = await identity(page);
    return current !== null && Object.entries(current).every(([key, value]) => target[key] === value);
  }
  async function deliver(page, reply) {
    if (!await matches(page, reply)) return page.evaluate(() => window.inspectFixture());
    return page.evaluate(value => window.deliver(value), reply);
  }
  const blank = [0, ""];
  const other = await prepare(first);
  const initial = await prepare(selected);
  assert.notEqual(other.nonce, initial.nonce);
  assert.notEqual(other.targetId, initial.targetId);

  async function request(document, authorize, now = Date.now) {
    const issuedAt = now();
    const target = Object.freeze({...document, issuedAt, expiresAt: issuedAt + 30000});
    if (!await matches(selected, target) || !await authorize(target) ||
        !await matches(selected, target)) return false;
    return target;
  }
  let original;
  const sign = fixtureBridge(mac, {receive: async pipe => original = await readFrame(pipe)});
  const reply = await request(initial, sign);
  assert.equal(reply.nonce, initial.nonce);
  assert.deepEqual(await deliver(first, reply), blank);
  assert.deepEqual(await deliver(selected, reply), [1, "HEJO-FIXTURE"]);
  await selected.evaluate(() => { document.querySelector("input").value = ""; });
  assert.deepEqual(await deliver(selected, reply), [1, ""]);
  assert.equal(await request(initial, sign), false);
  let injected = false;
  const replay = fixtureBridge(mac, {receive: async pipe => {
    await readFrame(pipe);
    injected = true;
    return original;
  }});
  assert.equal(await request(initial, replay), false);
  assert.ok(injected);
  assert.deepEqual(await deliver(selected, original), [1, ""]);

  await selected.reload();
  const fresh = await prepare(selected);
  assert.notEqual(fresh.nonce, initial.nonce);
  assert.notEqual(fresh.loaderId, initial.loaderId);
  assert.deepEqual(await deliver(selected, reply), blank);
  const pending = await request(fresh, fixtureBridge(mac));
  assert.equal(pending.nonce, fresh.nonce);
  await selected.evaluate(() => {
    const field = document.querySelector("input");
    field.replaceWith(field.cloneNode());
  });
  assert.deepEqual(await deliver(selected, pending), blank);

  let changed;
  const moving = fixtureBridge(mac, {receive: async pipe => {
    const signed = await readFrame(pipe);
    await selected.reload();
    changed = await prepare(selected);
    return signed;
  }});
  assert.equal(await request(fresh, moving), false);
  assert.ok(changed && changed.loaderId !== fresh.loaderId);
  assert.deepEqual(await selected.evaluate(() => window.inspectFixture()), blank);

  const reinsert = await request(changed, fixtureBridge(mac));
  assert.equal(reinsert.nonce, changed.nonce);
  assert.ok(await selected.evaluate(() => {
    const field = document.querySelector("input");
    field.remove();
    document.body.append(field);
    return document.querySelector("input") === field;
  }));
  assert.ok(await matches(selected, reinsert));
  assert.deepEqual(await deliver(selected, reinsert), blank);

  await selected.reload();
  const sameDocument = await prepare(selected);
  const fragment = await request(sameDocument, fixtureBridge(mac));
  assert.equal(fragment.nonce, sameDocument.nonce);
  await selected.evaluate(() => { location.hash = "away"; });
  await selected.waitForURL(url + "#away");
  await selected.evaluate(() => history.back());
  await selected.waitForURL(url);
  assert.ok(await matches(selected, fragment));
  assert.deepEqual(await deliver(selected, fragment), blank);

  await selected.reload();
  const before = await prepare(selected);
  const back = await request(before, fixtureBridge(mac));
  assert.equal(back.nonce, before.nonce);
  await selected.goto("data:text/html,<title>Away</title>");
  await selected.evaluate(() => history.back());
  await selected.waitForURL(url);
  if (!await selected.evaluate(() => typeof window.deliver === "function")) {
    assert.notEqual((await prepare(selected)).nonce, before.nonce);
  }
  assert.deepEqual(await deliver(selected, back), blank);

  await selected.reload();
  const last = await prepare(selected);
  // Sign near the end of the fixture lifetime, then cross its actual deadline.
  const issued = Date.now() - 27000;
  const expiring = await request(last, fixtureBridge(mac), () => issued);
  assert.equal(expiring.nonce, last.nonce);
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
    console.log("HEJO selected=1 other=0 reuse=0 replay=0 reload=0 field=0 moving=0 reinsert=0 hash=0 back=0 expired=0 finished");
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}
