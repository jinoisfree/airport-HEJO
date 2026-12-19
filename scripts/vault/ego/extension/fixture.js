// Test-only synthetic page. Nothing from the message becomes field data.
(() => {
  const page = "https://example.com/hejo-document-fixture";
  const button = document.querySelector("button#hejo-test[type=button]");
  const selector = "input#hejo-fixture[type=text]";
  const field = document.querySelector(selector);
  if (window !== window.top || location.href !== page || !window.navigation ||
      !button || !field || button.form || field.form) return;

  // UUID v4 also works in the renderer's local, non-HTTPS test scheme.
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  const nonce = Array.from(bytes, (byte, i) =>
    ([4, 6, 8, 10].includes(i) ? "-" : "") + byte.toString(16).padStart(2, "0")).join("");

  let stale = false;
  const cancel = () => { stale = true; };
  window.addEventListener("pagehide", cancel);
  window.navigation.addEventListener("navigate", cancel);

  function ready() {
    if (stale || location.href !== page || document.visibilityState !== "visible" ||
        !document.hasFocus() || document.querySelector(selector) !== field ||
        field.form || field.disabled || field.readOnly || field.value !== "" ||
        field.closest("[inert], [hidden]") ||
        !field.checkVisibility?.({opacityProperty: true, visibilityProperty: true})) return false;
    const {x, y, width, height} = field.getBoundingClientRect();
    return width > 0 && height > 0 &&
      document.elementFromPoint(x + width / 2, y + height / 2) === field;
  }

  button.addEventListener("click", async event => {
    if (!event.isTrusted || !ready()) return;
    document.addEventListener("visibilitychange", cancel);
    window.addEventListener("blur", cancel);
    // The static fixture never changes its tree or field during approval.
    // Reattaching the original node must not restore the pending request.
    const changes = new MutationObserver(cancel);
    changes.observe(document, {childList: true, subtree: true});
    changes.observe(field, {attributes: true});
    try {
      const approval = await chrome.runtime.sendMessage({type: "check-fixture", nonce});
      if (changes.takeRecords().length) cancel();
      const now = Date.now();
      if (approval?.nonce === nonce && now >= approval.issuedAt && now < approval.expiresAt && ready()) {
        field.value = "HEJO-FIXTURE";
      }
    } catch {
      cancel();
    } finally {
      changes.disconnect();
      document.removeEventListener("visibilitychange", cancel);
      window.removeEventListener("blur", cancel);
    }
  }, {once: true});
})();
