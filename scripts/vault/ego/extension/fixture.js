// Test-only synthetic page. Nothing from the message becomes field data.
(() => {
  const page = "https://example.com/hejo-document-fixture";
  const button = document.querySelector("button#hejo-test[type=button]");
  const selector = "input#hejo-fixture[type=text]";
  const field = document.querySelector(selector);
  if (window !== window.top || location.href !== page || !window.navigation ||
      !button || !field || button.form || field.form) return;

  let stale = false;
  const cancel = () => { stale = true; };
  window.addEventListener("pagehide", cancel);
  window.navigation.addEventListener("navigate", cancel);

  function ready() {
    return !stale && location.href === page && document.visibilityState === "visible" &&
      document.hasFocus() && document.querySelector(selector) === field &&
      !field.form && !field.disabled && !field.readOnly && field.value === "";
  }

  button.addEventListener("click", async event => {
    if (!event.isTrusted || !ready()) return;
    document.addEventListener("visibilitychange", cancel);
    try {
      const approval = await chrome.runtime.sendMessage("check-fixture");
      const now = Date.now();
      if (approval && now >= approval.issuedAt && now < approval.expiresAt && ready()) {
        field.value = "HEJO-FIXTURE";
      }
    } catch {
      cancel();
    }
  }, {once: true});
})();
