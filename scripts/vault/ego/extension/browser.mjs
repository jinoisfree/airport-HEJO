import {readFileSync} from "node:fs";
import {webcrypto} from "node:crypto";
import vm from "node:vm";

const read = file => readFileSync(new URL(file, import.meta.url), "utf8");
const manifest = JSON.parse(read("manifest.json"));
const page = "https://example.com/hejo-document-fixture";

// FLOW verifies the entire frozen target with its request and returns literal true
// on success. The callback cannot choose a field or provide any text to write.
export function browser({authorize, now = Date.now, observe = () => {}, exposure} = {}) {
  // In-memory probes only. Never expose the host clipboard or storage to a fixture.
  const sink = channel => (...args) => observe(channel, args);
  const clipboard = {write: sink("clipboard"), writeText: sink("clipboard")};
  const globals = {
    navigator: {clipboard},
    console: Object.fromEntries(["log", "debug", "info", "warn", "error"].map(k => [k, sink("log")])),
    localStorage: {setItem: sink("storage")}, sessionStorage: {setItem: sink("storage")},
  };
  const clock = {now};
  const entries = new Map();
  let documentNumber = 0;
  const signal = () => ({
    addListener(listener) { this.fire = listener; },
  });
  const runtime = {id: "fixture", onMessage: signal()};
  const tabs = {
    onRemoved: signal(), onDetached: signal(), onReplaced: signal(), onActivated: signal(),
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
    ...globals, chrome: {runtime, tabs, webNavigation}, URL, Date: clock,
    authorizeFixture: authorize,
  });

  function open(id, subframe = false) {
    const tab = {id, windowId: 1, active: true, url: page, status: "complete"};
    const frame = {
      documentId: "document-" + ++documentNumber, documentLifecycle: "active", url: page,
      frameType: "outermost_frame", parentFrameId: -1, errorOccurred: false,
    };
    entries.set(id, {tab, frame});
    const sender = {
      id: runtime.id, tab: {...tab}, frameId: 0, url: page, origin: "https://example.com",
      documentId: frame.documentId, documentLifecycle: "active",
    };
    const writes = [];
    const field = {
      closest: () => null,
      checkVisibility: () => true,
      getBoundingClientRect: () => ({x: 10, y: 20, width: 120, height: 24}),
      get value() { return writes.at(-1) ?? ""; },
      set value(value) { writes.push(value); },
    };
    const button = new EventTarget();
    const window = new EventTarget();
    Object.assign(window, globals);
    window.top = subframe ? {} : window;
    window.navigation = new EventTarget();
    const document = Object.assign(new EventTarget(), {
      visibilityState: "visible", hasFocus: () => true,
      elementFromPoint: (x, y) => x === 70 && y === 32 ? field : null,
      querySelector(selector) {
        if (selector === "button#hejo-test[type=button]") return button;
        if (selector === "input#hejo-fixture[type=text]") return field;
        return null;
      },
    });
    const location = {href: page};
    const changes = new Map();
    class MutationObserver {
      observe(target, options) { changes.set(target, options); }
      takeRecords() { return records.splice(0); }
      disconnect() { changes.clear(); }
    }
    const records = [];
    function mutate(target, type) {
      if (changes.get(target)?.[type]) records.push({target, type});
    }
    let reply;
    function sendMessage(message) {
      observe("request", message);
      reply = new Promise(resolve => {
        if (!runtime.onMessage.fire(message, sender, resolve)) resolve(false);
      }).then(value => {
        observe("reply", value);
        // Optional 04B simulation. A signed decision alone cannot establish isolation.
        if (exposure) {
          const state = exposure();
          if (state?.domReadBlocked !== true || state?.submissionBlocked !== true) return false;
        }
        return value;
      });
      return reply;
    }
    vm.runInNewContext(read(manifest.content_scripts[0].js[0]), {
      ...globals, window, document, location, MutationObserver, Date: clock, crypto: webcrypto, chrome: {runtime: {sendMessage}},
    });
    async function click(trusted = true) {
      const event = new Event("click");
      Object.defineProperty(event, "isTrusted", {value: trusted});
      button.dispatchEvent(event);
      await reply;
      await new Promise(resolve => setImmediate(resolve));
    }
    return {tab, frame, sender, window, document, location, field, writes, click, sendMessage, mutate};
  }
  return {open, tabs, webNavigation};
}
