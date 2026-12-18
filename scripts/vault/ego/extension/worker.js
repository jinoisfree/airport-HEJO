// Only answer the originating document. Never broadcast to a tab by URL.
const page = "https://example.com/hejo-document-fixture";
const pending = new Map();

function revoke(tabId) {
  pending.delete(tabId);
}

chrome.tabs.onRemoved.addListener(revoke);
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

async function current(sender) {
  const tabId = sender.tab?.id;
  if (sender.id !== chrome.runtime.id || sender.frameId !== 0 ||
      sender.url !== page || sender.origin !== new URL(page).origin ||
      sender.documentLifecycle !== "active" || typeof sender.documentId !== "string" ||
      !sender.documentId || !Number.isInteger(tabId) || tabId < 0 ||
      sender.tab.active !== true || pending.has(tabId)) return false;

  const target = {windowId: sender.tab.windowId, documentId: sender.documentId};
  pending.set(tabId, target);
  try {
    const [tab, frame] = await Promise.all([
      chrome.tabs.get(tabId),
      chrome.webNavigation.getFrame({tabId, frameId: 0}),
    ]);
    return pending.get(tabId) === target && tab.id === tabId &&
      tab.windowId === target.windowId && tab.active === true &&
      tab.status === "complete" && !tab.pendingUrl && tab.url === page &&
      frame?.documentId === target.documentId && frame.documentLifecycle === "active" &&
      frame.frameType === "outermost_frame" && frame.parentFrameId === -1 &&
      frame.errorOccurred === false && frame.url === page;
  } finally {
    if (pending.get(tabId) === target) revoke(tabId);
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message !== "check-fixture") return false;
  current(sender).then(reply, () => reply(false));
  return true;
});
