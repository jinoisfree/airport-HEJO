import assert from "node:assert/strict";
import test from "node:test";
import {browser as simulate} from "./browser.mjs";

const page = "https://example.com/hejo-document-fixture";
const browser = () => simulate({authorize: () => true});

test("only the clicked document writes, even on double click", async () => {
  const {open} = browser();
  const first = open(1);
  first.tab.active = false;
  const second = open(2);
  await Promise.all([second.click(), second.click()]);
  assert.deepEqual(first.writes, []);
  assert.deepEqual(second.writes, ["HEJO-FIXTURE"]);
});

for (const [name, change] of Object.entries({
  "inactive tab": t => { t.tab.active = false; },
  "different tab": t => { t.tab.id++; },
  "pending redirect": t => { t.tab.pendingUrl = page; },
  "tab moved": t => { t.tab.windowId++; },
  "missing window": t => { delete t.tab.windowId; delete t.sender.tab.windowId; },
  "reload at same URL": t => { t.frame.documentId = "next"; },
  "different path": t => { t.frame.url += "/"; },
  "other origin": t => { t.sender.origin += ":8443"; },
  "lookalike origin": t => { t.sender.origin = "https://examp1e.example.com"; },
  "subframe sender": t => { t.sender.frameId++; },
  "inactive document": t => { t.frame.documentLifecycle = "cached"; },
  "missing document": t => { delete t.sender.documentId; },
  "lost focus": t => { t.document.hasFocus = () => false; },
  "field in form": t => { t.field.form = {}; },
})) {
  test(name, async () => {
    const target = browser().open(1);
    change(target);
    await target.click();
    assert.deepEqual(target.writes, []);
  });
}

test("a covered field never requests approval", async () => {
  let calls = 0;
  const t = simulate({authorize() { calls++; return true; }}).open(1);
  t.document.elementFromPoint = () => ({});
  await t.click();
  assert.equal(calls, 0);
  assert.deepEqual(t.writes, []);
});

test("subframe and scripted clicks cannot trigger input", async () => {
  const {open} = browser();
  const child = open(1, true);
  const root = open(2);
  await child.click();
  await root.click(false);
  assert.deepEqual([...child.writes, ...root.writes], []);
});

// Revoke after both browser observations have been taken, before the reply.
for (const [name, interrupt] of Object.entries({
  "close": b => b.tabs.onRemoved.fire(1),
  "detach then return": b => b.tabs.onDetached.fire(1),
  "replacement": b => b.tabs.onReplaced.fire(2, 1),
  "switch tab": b => b.tabs.onActivated.fire({tabId: 2, windowId: 1}),
  "redirect": b => b.webNavigation.onBeforeNavigate.fire({tabId: 1, frameId: 0}),
  "history return": b => b.webNavigation.onHistoryStateUpdated.fire({tabId: 1, frameId: 0}),
  "back-forward cache": (_, t) => t.window.dispatchEvent(new Event("pagehide")),
  "same document navigation": (_, t) => t.window.navigation.dispatchEvent(new Event("navigate")),
  "hidden then visible": (_, t) => t.document.dispatchEvent(new Event("visibilitychange")),
  "location changed": (_, t) => { t.location.href += "#other"; },
})) {
  test(name + " while checking", async () => {
    const b = browser();
    const target = b.open(1);
    const done = target.click();
    interrupt(b, target);
    await done;
    await target.click();
    assert.deepEqual(target.writes, []);
  });
}

test("approval is bound to a fresh, immutable top document snapshot", async () => {
  const targets = [];
  const b = simulate({now: () => 1000, authorize(target) {
    targets.push(target);
    return true;
  }});
  const first = b.open(7);
  await first.click();
  await first.click();
  const next = b.open(7);
  await next.click();
  assert.equal(targets.length, 2);
  assert.ok(Object.isFrozen(targets[0]));
  assert.deepEqual({...targets[0]}, {
    tabId: 7, windowId: 1, frameId: 0, documentId: first.frame.documentId,
    origin: "https://example.com", url: page, nonce: targets[0].nonce,
    issuedAt: 1000, expiresAt: 31000,
  });
  assert.notEqual(targets[0].nonce, targets[1].nonce);
  assert.notEqual(targets[0].documentId, targets[1].documentId);
});

for (const [name, authorize] of Object.entries({
  "no verifier": undefined,
  "cancel": () => false,
  "non-boolean decision": () => "HEJO-FIXTURE",
  "verifier failure": async () => { throw new Error("unavailable"); },
})) {
  test(name, async () => {
    const t = simulate({authorize}).open(1);
    await t.click();
    assert.deepEqual(t.writes, []);
  });
}

for (const [name, change] of Object.entries({
  "expired": (_, __, target) => target.expiresAt,
  "clock rollback": (_, __, target) => target.issuedAt - 1,
  "tab reopened": b => { b.open(1); },
  "window changed": (_, t) => { t.tab.windowId++; },
  "queued tree mutation": (_, t) => t.mutate(t.document, "childList"),
  "queued field mutation": (_, t) => t.mutate(t.field, "attributes"),
  "covered field": (_, t) => { t.document.elementFromPoint = () => ({}); },
  "invisible field": (_, t) => { t.field.checkVisibility = () => false; },
  "inert ancestor": (_, t) => { t.field.closest = () => ({}); },
  "window loses and regains focus": (_, t) => {
    t.window.dispatchEvent(new Event("blur"));
    t.window.dispatchEvent(new Event("focus"));
  },
  "fragment changed and restored": (b, t) => {
    for (const url of [page + "#changed", page]) {
      t.location.href = t.tab.url = t.frame.url = url;
      b.webNavigation.onReferenceFragmentUpdated.fire({tabId: 1, frameId: 0, url});
    }
  },
  "navigation back to original": b => {
    b.webNavigation.onCommitted.fire({tabId: 1, frameId: 0});
    b.webNavigation.onCommitted.fire({tabId: 1, frameId: 0});
  },
})) {
  test(name + " during approval", async () => {
    let now = 1000;
    let calls = 0;
    const b = simulate({now: () => now, async authorize(target) {
      calls++;
      now = change(b, t, target) ?? now;
      return true;
    }});
    const t = b.open(1);
    await t.click();
    assert.equal(calls, 1);
    assert.deepEqual(t.writes, []);
  });
}
