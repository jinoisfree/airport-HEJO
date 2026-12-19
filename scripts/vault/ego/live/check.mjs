// Synthetic input only. Direct execution must never connect to a browser.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {randomUUID} from "node:crypto";
import {mkdtempSync, rmSync} from "node:fs";
import {createServer} from "node:http";
import {once} from "node:events";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {fileURLToPath} from "node:url";
import {fixtureBridge} from "../bridge/client.mjs";
import {readFrame} from "../bridge/frame.mjs";
import {checkoutFixture} from "./payment.mjs";

async function check(task, first, selected, guard) {
  const dir = mkdtempSync(join(tmpdir(), "hejo-ego-"));
  try {
    const mac = join(dir, "mac");
    execFileSync("/usr/bin/swiftc", [fileURLToPath(new URL("../bridge/mac.swift", import.meta.url)),
      "-o", mac, "-module-cache-path", join(dir, "cache")],
      {env: {PATH: "/usr/bin:/bin", HOME: dir, HERMES_HOME: dir}, stdio: "ignore"});
    await checkDocument(task, first, selected, mac, guard);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

async function checkDocument(task, first, selected, mac, guard, payment) {
  // data: URLs have opaque origins. Serve only static, synthetic HTML.
  let submissions = 0;
  const server = createServer((req, res) => {
    if (req.method !== "GET" || req.url.startsWith("/submit")) submissions++;
    const checkout = req.url === "/hejo-payment-fixture";
    res.writeHead(checkout || req.url === "/hejo-document-fixture" ? 200 : 404, {
      "Content-Type": "text/html", "Cache-Control": "no-store",
      "Content-Security-Policy": "default-src 'none'; frame-src 'self'; frame-ancestors 'none'; form-action 'self'",
    });
    if (checkout) {
      res.end('<button type="button" id="pay">Pay fixture</button>');
      return;
    }
    res.end(`<title>HEJO</title><input>
      <form action="/submit" method="post"><input></form>
      <iframe srcdoc='<form action="/submit" method="post"><input></form>'></iframe>`);
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  try {
    const url = "http://127.0.0.1:" + server.address().port + "/hejo-document-fixture";
    if (payment) {
      const checkout = new URL("/hejo-payment-fixture", url).href;
      await guard.recheck();
      await selected.goto(checkout);
      return await checkoutFixture(selected, guard, checkout, payment.headDecision, payment.verifyOrder);
    }
    await exercise(task, first, selected, mac, url, guard);
  } finally {
    server.close();
    server.closeAllConnections();
    assert.equal(submissions, 0);
  }
}

async function exercise(task, first, selected, mac, url, guard) {
  const origin = new URL(url).origin;
  async function identity(page) {
    const {frameTree: {frame}} = await page.cdp("Page.getFrameTree");
    const targetId = page.targetId;
    if (!targetId || !frame.loaderId || frame.parentId || frame.id !== targetId ||
        frame.securityOrigin !== origin || frame.url !== url || frame.urlFragment) return null;
    return {targetId, loaderId: frame.loaderId, origin: frame.securityOrigin, url: frame.url};
  }
  await guard.recheck();
  await Promise.all([first, selected].map(page => page.goto(url)));
  // Keep all approval state in a named isolated world in this round only.
  // Never retry in the default world if the document or its context disappears.
  const worldName = randomUUID();
  async function isolated(page, fn, argument = null, approval = null) {
    const target = await identity(page);
    assert.ok(target);
    const {executionContextId} = await page.cdp("Page.createIsolatedWorld", {
      frameId: target.targetId, worldName,
    });
    assert.ok(Number.isSafeInteger(executionContextId) && executionContextId > 0);
    const invoke = () => page.cdp("Runtime.callFunctionOn", {
      executionContextId, functionDeclaration: fn.toString(),
      arguments: [{value: argument}], returnByValue: true,
    });
    // The world is already selected. Do not await another page operation before dispatch.
    const response = approval ? await guard.consume(approval, invoke) : await invoke();
    if (response === false) return isolated(page, () => window.inspectFixture());
    const {result, exceptionDetails} = response;
    assert.ok(!exceptionDetails);
    return result.value;
  }
  async function prepare(page) {
    const target = await identity(page);
    assert.ok(target);
    const nonce = await isolated(page, expected => {
      if (window !== top || location.href !== expected.url || location.origin !== expected.origin) {
        throw Error("unexpected document");
      }
      const field = document.querySelector("input");
      const child = document.querySelector("iframe").contentDocument;
      const other = document.querySelector("form input");
      const nested = child.querySelector("input");
      let submits = 0;
      for (const doc of [document, child]) {
        doc.addEventListener("submit", event => {
          submits++;
          event.preventDefault();
        }, true);
      }
      const bytes = crypto.getRandomValues(new Uint8Array(16));
      bytes[6] = bytes[6] & 15 | 64;
      bytes[8] = bytes[8] & 63 | 128;
      const nonce = Array.from(bytes, (b, i) =>
        ([4, 6, 8, 10].includes(i) ? "-" : "") + b.toString(16).padStart(2, "0")).join("");
      let stale = false;
      let writes = 0;
      // The URL and even the original input can be restored before delivery.
      // This static fixture has no legitimate node removals during approval.
      const observer = new MutationObserver(checkChanges);
      function invalidate() {
        stale = true;
        observer.disconnect();
      }
      function checkChanges(records) {
        if (records.some(record => record.removedNodes.length ||
            (record.type === "attributes" && record.target === field))) invalidate();
      }
      function writable() {
        if (document.querySelector("input") !== field || field.form || field.value ||
            field.type !== "text" || field.readOnly || field.matches(":disabled") ||
            field.closest("[inert], [hidden]") ||
            !field.checkVisibility({opacityProperty: true, visibilityProperty: true})) return false;
        const rect = field.getBoundingClientRect();
        return document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === field;
      }
      if (!writable()) throw Error("unexpected fixture field");
      observer.observe(document, {childList: true, subtree: true});
      observer.observe(field, {attributes: true});
      for (const event of ["pagehide", "hashchange", "popstate"]) {
        addEventListener(event, invalidate, {once: true});
      }
      window.navigation.addEventListener("navigate", invalidate, {once: true});
      window.inspectFixture = () => {
        if (submits || other.value || nested.value) throw Error("unexpected form activity");
        const value = document.querySelector("input").value;
        return [writes, value === "", value === "HEJO-FIXTURE"];
      };
      window.deliver = reply => {
        checkChanges(observer.takeRecords());
        if (stale || reply?.nonce !== nonce) return window.inspectFixture();
        // Consume this document's approval even when the field is obstructed.
        invalidate();
        const now = Date.now();
        if (location.href === expected.url && location.origin === expected.origin &&
            now >= reply.issuedAt && now < reply.expiresAt && writable()) {
          field.value = "HEJO-FIXTURE";
          writes++;
        }
        return window.inspectFixture();
      };
      return nonce;
    }, {url, origin});
    return Object.freeze({...target, nonce});
  }
  async function matches(page, target) {
    const current = await identity(page);
    return current !== null && Object.entries(current).every(([key, value]) => target[key] === value);
  }
  async function deliver(page, reply) {
    if (!await matches(page, reply)) return isolated(page, () => window.inspectFixture());
    return isolated(page, value => window.deliver(value), reply, reply);
  }
  const blank = [0, true, false];
  const other = await prepare(first);
  const initial = await prepare(selected);
  assert.notEqual(other.nonce, initial.nonce);
  assert.notEqual(other.targetId, initial.targetId);

  async function request(document, authorize, now = Date.now) {
    const issuedAt = now();
    const target = Object.freeze({...document, issuedAt, expiresAt: issuedAt + 30000});
    if (!await matches(selected, target) || !await guard.approve(target, authorize) ||
        !await matches(selected, target)) return false;
    return target;
  }
  let original;
  const sign = fixtureBridge(mac, {receive: async pipe => original = await readFrame(pipe)});
  const reply = await request(initial, sign);
  assert.equal(reply.nonce, initial.nonce);
  assert.ok(await selected.evaluate(() => {
    if ("deliver" in window || "inspectFixture" in window) return false;
    window.interceptions = 0;
    window.deliver = window.inspectFixture = () => { window.interceptions++; };
    const field = document.querySelector("input");
    const descriptor = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value");
    Object.defineProperty(field, "value", {
      get: descriptor.get, set() { window.interceptions++; }, configurable: true,
    });
    return true;
  }));
  assert.deepEqual(await deliver(first, reply), blank);
  assert.deepEqual(await deliver(selected, reply), [1, false, true]);
  assert.deepEqual(await selected.evaluate(() => {
    const field = document.querySelector("input");
    const state = [window.interceptions === 0, field.value === "HEJO-FIXTURE",
      document.querySelector("form input").value === "",
      document.querySelector("iframe").contentDocument.querySelector("input").value === ""];
    delete field.value;
    field.value = "";
    return state;
  }), [true, true, true, true]);
  assert.deepEqual(await deliver(selected, reply), [1, true, false]);
  assert.equal(await request(initial, sign), false);
  let injected = false;
  const replay = fixtureBridge(mac, {receive: async pipe => {
    await readFrame(pipe);
    injected = true;
    return original;
  }});
  assert.equal(await request(initial, replay), false);
  assert.ok(injected);
  assert.deepEqual(await deliver(selected, original), [1, true, false]);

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
  assert.deepEqual(await isolated(selected, () => window.inspectFixture()), blank);

  const reinsert = await request(changed, fixtureBridge(mac));
  assert.equal(reinsert.nonce, changed.nonce);
  assert.ok(await selected.evaluate(() => {
    const field = document.querySelector("input");
    field.remove();
    document.body.prepend(field);
    return document.querySelector("input") === field;
  }));
  assert.ok(await matches(selected, reinsert));
  assert.deepEqual(await deliver(selected, reinsert), blank);

  for (const change of ["covered", "hidden", "readonly", "type-restored"]) {
    await selected.reload();
    const documentTarget = await prepare(selected);
    const approved = await request(documentTarget, fixtureBridge(mac));
    assert.equal(approved.nonce, documentTarget.nonce);
    await selected.evaluate(change => {
      const field = document.querySelector("input");
      if (change === "covered") {
        const cover = document.createElement("div");
        cover.style.position = "fixed";
        cover.style.inset = "0";
        document.body.append(cover);
      } else if (change === "hidden") field.hidden = true;
      else if (change === "readonly") field.readOnly = true;
      else {
        field.type = "password";
        field.removeAttribute("type");
      }
    }, change);
    assert.ok(await matches(selected, approved));
    assert.deepEqual(await deliver(selected, approved), blank, change);
    if (change === "covered") {
      await selected.evaluate(() => { document.querySelector("div").style.display = "none"; });
      assert.deepEqual(await deliver(selected, approved), blank, "retry after uncovering");
    }
  }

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
  if (!await isolated(selected, () => typeof window.deliver === "function")) {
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
}

export async function runPaymentFixture(host, headDecision, verifyOrder) {
  let result;
  await runFixture(host, async (task, first, selected, guard) => {
    result = await checkDocument(task, first, selected, null, guard, {headDecision, verifyOrder});
  });
  return result;
}

// Only an isolated test host may supply the two bound rounds. Never discover a CLI.
export async function runFixture(host, exerciseFixture = check) {
  const service = "hejo-fixture-" + randomUUID();
  const name = "HEJO AC04 " + randomUUID();
  const requireMatch = ok => {
    if (!ok) throw Error("Ego fixture isolation unconfirmed");
  };
  // Inspect the disposable host out of band, before any browser connection.
  async function checked(call) {
    try { return await call(); }
    catch { requireMatch(false); } // Never propagate SDK errors containing titles or URLs.
  }
  const initial = await checked(() => host.inspect(service));
  const profileId = initial?.profileId;
  const instanceId = initial?.instanceId;
  requireMatch(typeof instanceId === "string" && instanceId.trim() !== "" && instanceId !== service);
  requireMatch(typeof profileId === "string" && /^Profile [1-9][0-9]*$/.test(profileId));
  const matches = info => info?.service === service && info.profileId === profileId &&
    info.instanceId === instanceId &&
    info.isDefault === false && info.disposable === true && info.offline === true;
  requireMatch(matches(initial) && initial.fresh === true);
  async function connect() {
    const connection = await checked(() => host.openRound(service));
    requireMatch(matches(connection));
    const native = connection.native;
    const helpers = native?.helpers;
    requireMatch(typeof native?.listTaskSpaces === "function" &&
      typeof helpers?.createTaskSpace === "function" && typeof helpers.useTaskSpace === "function");
    return {connection, native, helpers};
  }
  const round = await connect();
  const task = await checked(() => round.helpers.createTaskSpace(name, {profileId}));
  const id = task?.spaceId;
  requireMatch(Number.isSafeInteger(id) && id > 0);
  function checkHandle(handle) {
    requireMatch(handle?.spaceId === id && (handle.id === undefined || handle.id === id) &&
      handle.name === name && (handle.profileId === undefined || handle.profileId === profileId) &&
      (handle.ownership === undefined || handle.ownership === "agent"));
  }
  async function verify({connection, native, helpers}) {
    // SDK handles may synthesize ownership. Only the native list is evidence.
    const bound = () => matches(connection) && connection.native === native && native.helpers === helpers;
    requireMatch(bound());
    const result = await checked(() => native.listTaskSpaces());
    requireMatch(bound() && Array.isArray(result?.taskSpaces) && !result.error_code && !result.error);
    const rows = result.taskSpaces.filter(row => row?.id === id);
    requireMatch(rows.length === 1 && rows[0].name === name &&
      rows[0].profileId === profileId && rows[0].ownership === "agent");
  }
  checkHandle(task);
  await verify(round);
  // task.page("p1") is lazy. The inventory supplies a resolved page and target.
  const initialTabs = await checked(() => task.tabs());
  requireMatch(Array.isArray(initialTabs) && initialTabs.length === 1 &&
    initialTabs[0]?.label === "p1" && initialTabs[0].openedBy === "agent");
  const {page: first, targetId: firstId} = initialTabs[0];
  requireMatch(typeof firstId === "string" && firstId.trim() !== "" && first?.targetId === firstId);
  await verify(round);
  const selected = await checked(() => task.newPage());
  const selectedId = selected?.targetId;
  requireMatch(typeof selectedId === "string" && selectedId.trim() !== "" && selectedId !== firstId);
  async function verifyTabs(handle) {
    const rows = await checked(() => handle.tabs());
    requireMatch(Array.isArray(rows) && rows.length === 2 &&
      [firstId, selectedId].every(id => rows.some(tab => tab?.targetId === id && tab.openedBy === "agent")));
    checkHandle(handle);
  }
  await verify(round);
  await verifyTabs(task);
  const pending = new WeakSet();
  const issued = new Set();
  let active = true;
  async function recheck() {
    try {
      requireMatch(active && matches(await host.inspect(service)));
      checkHandle(task);
      await verify(round);
      await verifyTabs(task);
      await verify(round);
      requireMatch(active && matches(await host.inspect(service)));
      requireMatch(active && matches(round.connection) && round.connection.native === round.native &&
        round.native.helpers === round.helpers && first.targetId === firstId && selected.targetId === selectedId);
      checkHandle(task);
    } catch {
      active = false;
      requireMatch(false);
    }
  }
  const guard = {
    recheck,
    async approve(target, authorize) {
      if (!active || target?.targetId !== selectedId || !Object.isFrozen(target)) return false;
      await recheck();
      const allowed = await authorize(target);
      await recheck();
      if (allowed !== true || issued.has(target.nonce)) return false;
      issued.add(target.nonce);
      pending.add(target);
      return true;
    },
    async consume(target, write) {
      // Claim before yielding. Neither failed verification nor lost replies allow retry.
      if (!active || !pending.delete(target)) return false;
      await recheck();
      const now = Date.now();
      if (!active || !(target.issuedAt <= now && now < target.expiresAt)) return false;
      return write();
    },
  };
  try {
    await exerciseFixture(task, first, selected, guard);
    requireMatch(active);
  } finally {
    active = false;
  }

  // A new round must still point to the original host and the same owned space.
  requireMatch(matches(await checked(() => host.inspect(service))));
  const cleanup = await connect();
  await verify(cleanup);
  const owned = await checked(() => cleanup.helpers.useTaskSpace(id));
  checkHandle(owned);
  await verify(cleanup);
  await verifyTabs(owned);
  await verify(cleanup);
  requireMatch(matches(await checked(() => host.inspect(service))));
  checkHandle(owned);
  requireMatch(matches(cleanup.connection) && cleanup.connection.native === cleanup.native &&
    cleanup.native.helpers === cleanup.helpers);
  await checked(() => owned.finish({keep: []}));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  console.error("Isolated Ego harness required");
  process.exitCode = 2;
}
