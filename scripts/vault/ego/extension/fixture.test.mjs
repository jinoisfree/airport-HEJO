import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import test from "node:test";
import vm from "node:vm";

const read = file => readFileSync(new URL(file, import.meta.url), "utf8");
const manifest = JSON.parse(read("manifest.json"));
const page = "https://example.com/hejo-document-fixture";

function browser() {
  const entries = new Map();
  const signal = () => ({
    addListener(listener) { this.fire = listener; },
  });
  const runtime = {id: "fixture", onMessage: signal()};
  const tabs = {
    onRemoved: signal(), onReplaced: signal(), onActivated: signal(),
    async get(id) { return {...entries.get(id).tab}; },
  };
  const webNavigation = {
    onBeforeNavigate: signal(), onCommitted: signal(),
    onHistoryStateUpdated: signal(), onReferenceFragmentUpdated: signal(),
    async getFrame({tabId, frameId}) {
      return frameId === 0 ? {...entries.get(tabId).frame} : null;
    },
  };
  vm.runInNewContext(read(manifest.background.service_worker), {
    chrome: {runtime, tabs, webNavigation}, URL,
  });

  function open(id, subframe = false) {
    const tab = {id, windowId: 1, active: true, url: page, status: "complete"};
    const frame = {
      documentId: "document-" + id, documentLifecycle: "active", url: page,
      frameType: "outermost_frame", parentFrameId: -1, errorOccurred: false,
    };
    entries.set(id, {tab, frame});
    const sender = {
      id: runtime.id, tab: {...tab}, frameId: 0, url: page, origin: "https://example.com",
      documentId: frame.documentId, documentLifecycle: "active",
    };
    const writes = [];
    const field = {
      get value() { return writes.at(-1) ?? ""; },
      set value(value) { writes.push(value); },
    };
    const button = new EventTarget();
    const window = new EventTarget();
    window.top = subframe ? {} : window;
    window.navigation = new EventTarget();
    const document = Object.assign(new EventTarget(), {
      visibilityState: "visible", hasFocus: () => true,
      querySelector(selector) {
        if (selector === "button#hejo-test[type=button]") return button;
        if (selector === "input#hejo-fixture[type=text]") return field;
        return null;
      },
    });
    const location = {href: page};
    function sendMessage(message) {
      return new Promise(resolve => {
        if (!runtime.onMessage.fire(message, sender, resolve)) resolve(false);
      });
    }
    vm.runInNewContext(read(manifest.content_scripts[0].js[0]), {
      window, document, location, chrome: {runtime: {sendMessage}},
    });
    function click(trusted = true) {
      const event = new Event("click");
      Object.defineProperty(event, "isTrusted", {value: trusted});
      button.dispatchEvent(event);
      return new Promise(resolve => setImmediate(resolve));
    }
    return {tab, frame, sender, window, document, location, field, writes, click};
  }
  return {open, tabs, webNavigation};
}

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
  "reload at same URL": t => { t.frame.documentId = "next"; },
  "different path": t => { t.frame.url += "/"; },
  "other origin": t => { t.sender.origin += ":8443"; },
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
