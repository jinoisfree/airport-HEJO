// Only answer the originating document. Never broadcast to a tab by URL.
const page = "https://example.com/hejo-document-fixture";
const pending = new Map();
const lifetimeMs = 30_000;

function revoke(tabId) {
  pending.delete(tabId);
}

chrome.tabs.onRemoved.addListener(revoke);
chrome.tabs.onDetached.addListener(revoke);
chrome.tabs.onReplaced.addListener((_, removed) => revoke(removed));
chrome.tabs.onActivated.addListener(({tabId, windowId}) => {
  for (const [id, target] of pending) {
    if (target.windowId === windowId && id !== tabId) revoke(id);
  }
});
for (const event of [
  chrome.webNavigation.onBeforeNavigate, chrome.webNavigation.onCommitted,
  chrome.webNavigation.onHistoryStateUpdated, chrome.webNavigation.onReferenceFragmentUpdated,
]) {
  event.addListener(({tabId, frameId}) => {
    if (frameId === 0) revoke(tabId);
  });
}

async function current(target) {
  const {tabId, frameId} = target;
  const [tab, frame] = await Promise.all([
    chrome.tabs.get(tabId),
    chrome.webNavigation.getFrame({tabId, frameId}),
  ]);
  const now = Date.now();
  return pending.get(tabId) === target && now >= target.issuedAt && now < target.expiresAt &&
    tab.id === tabId && tab.windowId === target.windowId && tab.active === true &&
    tab.status === "complete" && !tab.pendingUrl && tab.url === target.url &&
    frame?.documentId === target.documentId && frame.documentLifecycle === "active" &&
    frame.frameType === "outermost_frame" && frame.parentFrameId === -1 &&
    frame.errorOccurred === false && frame.url === target.url;
}

async function approve(sender) {
  const tabId = sender.tab?.id;
  const windowId = sender.tab?.windowId;
  if (sender.id !== chrome.runtime.id || sender.frameId !== 0 ||
      sender.url !== page || sender.origin !== new URL(page).origin ||
      sender.documentLifecycle !== "active" || typeof sender.documentId !== "string" ||
      !sender.documentId || !Number.isSafeInteger(tabId) || tabId < 0 ||
      !Number.isSafeInteger(windowId) || windowId < 0 ||
      sender.tab.active !== true || pending.has(tabId)) return false;

  // Only the Node fixture supplies this verifier. No approval from page messages.
  if (typeof authorizeFixture !== "function") return false;
  const issuedAt = Date.now();
  const target = Object.freeze({
    tabId, windowId, frameId: sender.frameId, documentId: sender.documentId,
    origin: sender.origin, url: sender.url, nonce: crypto.randomUUID(),
    issuedAt, expiresAt: issuedAt + lifetimeMs,
  });
  pending.set(tabId, target);
  try {
    if (!await current(target) || await authorizeFixture(target) !== true ||
        !await current(target) || pending.get(tabId) !== target) return false;
    return {issuedAt, expiresAt: target.expiresAt};
  } finally {
    if (pending.get(tabId) === target) revoke(tabId);
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message !== "check-fixture") return false;
  approve(sender).then(reply, () => reply(false));
  return true;
});
