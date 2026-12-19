// Synthetic checkout only. Inject once into the fixture's isolated world.
(() => {
  const url = location.href;
  if (window !== window.top || globalThis.bindPayment) return;
  if (url !== "hejo-test://example.com/hejo-document-fixture" &&
      !/^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}\/hejo-payment-fixture$/.test(url)) return;
  let bound = false, pending;
  const invalidate = () => { pending = undefined; };
  const changes = new MutationObserver(invalidate);
  function ready(button) {
    if (location.href !== url || document.visibilityState !== "visible" || !document.hasFocus() ||
        !(button instanceof HTMLButtonElement) || !button.isConnected || button.ownerDocument !== document ||
        button.type !== "button" || button.form || button.matches(":disabled") ||
        button.closest("[hidden],[inert],[aria-disabled=true]") || button.textContent !== "Pay fixture" ||
        document.querySelectorAll("#pay").length !== 1 || document.getElementById("pay") !== button) return false;
    const rect = button.getBoundingClientRect();
    const style = getComputedStyle(button);
    return rect.width > 0 && rect.height > 0 && style.visibility === "visible" && style.opacity === "1" &&
      document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === button;
  }
  globalThis.bindPayment = () => {
    const button = document.getElementById("pay");
    if (bound || !ready(button)) return null;
    bound = true;
    const nonce = Array.from(crypto.getRandomValues(new Uint8Array(16)),
      byte => byte.toString(16).padStart(2, "0")).join("");
    pending = {button, nonce, until: performance.now() + 30000};
    changes.observe(document, {subtree: true, childList: true, attributes: true, characterData: true});
    for (const event of ["pagehide", "blur", "hashchange", "popstate", "visibilitychange"]) {
      window.addEventListener(event, invalidate, {capture: true, once: true});
    }
    return nonce;
  };
  globalThis.consumePayment = nonce => {
    const grant = pending;
    invalidate();
    const changed = changes.takeRecords().length !== 0;
    changes.disconnect();
    if (!grant || changed || grant.nonce !== nonce || performance.now() >= grant.until ||
        !ready(grant.button)) return false;
    // Keep the last check and synthetic click in one synchronous dispatch.
    HTMLElement.prototype.click.call(grant.button);
    return true;
  };
})();
