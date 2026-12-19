// Isolated host only. No CLI discovery, production site or real payment action.
import {randomUUID} from "node:crypto";
import {readFileSync} from "node:fs";

const script = readFileSync(new URL("../flow/payment-dom.js", import.meta.url), "utf8");

export async function checkoutFixture(page, guard, url, headDecision, verifyOrder) {
  if (typeof url !== "string" || !/^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}\/hejo-payment-fixture$/.test(url))
    return "blocked";
  let dispatched = false;
  try {
    const origin = new URL(url).origin;
    const targetId = page.targetId;
    async function documentId() {
      const {frameTree: {frame}} = await page.cdp("Page.getFrameTree");
      if (page.targetId !== targetId || frame.id !== targetId || frame.parentId ||
          frame.securityOrigin !== origin || frame.url !== url || frame.urlFragment ||
          typeof frame.loaderId !== "string" || !frame.loaderId) throw Error("document changed");
      return frame.loaderId;
    }
    await guard.recheck();
    const loaderId = await documentId();
    const {executionContextId} = await page.cdp("Page.createIsolatedWorld",
      {frameId: targetId, worldName: randomUUID()});
    if (!Number.isSafeInteger(executionContextId) || executionContextId <= 0 ||
        await documentId() !== loaderId) return "blocked";
    const call = (functionDeclaration, value) => page.cdp("Runtime.callFunctionOn", {
      executionContextId, functionDeclaration, arguments: [{value}], returnByValue: true,
    });
    const issuedAt = Date.now();
    const bound = await call("function(expected) { if (location.href !== expected) return null;\n" +
      script + "\nreturn globalThis.bindPayment(); }", url);
    const nonce = bound.result?.value;
    if (bound.exceptionDetails || typeof nonce !== "string" || !/^[0-9a-f]{32}$/.test(nonce) ||
        await documentId() !== loaderId) return "blocked";
    const target = Object.freeze({targetId, loaderId, origin, url, nonce, field: "button#pay",
      operation: "execute", issuedAt, expiresAt: issuedAt + 30000});
    if (!await guard.approve(target, headDecision)) return "blocked";
    const result = await guard.consume(target, async () => {
      if (await documentId() !== loaderId || await verifyOrder(target) !== true) return "blocked";
      await guard.recheck();
      if (await documentId() !== loaderId || page.targetId !== targetId) return "blocked";
      const now = Date.now();
      if (now < target.issuedAt || now >= target.expiresAt) return "blocked";
      dispatched = true;
      const reply = await call("function(nonce) { return globalThis.consumePayment(nonce); }", nonce);
      if (reply.exceptionDetails || typeof reply.result?.value !== "boolean") return "unknown";
      return reply.result.value ? "clicked" : "blocked";
    });
    return result || "blocked";
  } catch {
    return dispatched ? "unknown" : "blocked";
  }
}
