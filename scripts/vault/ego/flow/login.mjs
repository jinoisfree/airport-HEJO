// 04C only. No network, credentials, production approvals or employee processes.
import {browser} from "../extension/browser.mjs";
import {fixtureDevice} from "./approval.mjs";

export function loginFixture({submit, confirm, resume, now = Date.now,
  exposure = () => ({domReadBlocked: true, submissionBlocked: true})}) {
  const device = fixtureDevice();
  const employee = "employee-a", session = "session-a";
  const fill = device.pending(employee, session, now);
  let target, fillReply, submission;
  let started = false;
  const tab = browser({now, exposure, authorize(document) {
    target = document;
    fillReply = device.decide(fill.request, target, "allow-fixture");
    return fill.consume(target, fillReply);
  }}).open(1);

  function current() {
    const time = now();
    const protection = exposure();
    return target && time >= target.issuedAt && time < target.expiresAt &&
      protection?.domReadBlocked === true && protection?.submissionBlocked === true &&
      tab.tab.active === true && tab.tab.id === target.tabId && tab.tab.windowId === target.windowId &&
      tab.tab.status === "complete" && !tab.tab.pendingUrl && tab.tab.url === target.url &&
      tab.frame.documentId === target.documentId && tab.frame.documentLifecycle === "active" &&
      tab.frame.url === target.url && tab.location.href === target.url &&
      tab.document.querySelector("input#hejo-fixture[type=text]") === tab.field &&
      !tab.field.form && tab.writes.length === 1;
  }

  return {
    tab,
    get fillReply() { return fillReply; },
    async fill() {
      if (started) return false;
      started = true;
      await tab.click();
      if (!current()) return false;
      submission = device.pendingSubmit(employee, session, now);
      return true;
    },
    decision(action) {
      return submission && device.decide(submission.request, target, action);
    },
    async submit(reply) {
      const pending = submission;
      submission = undefined;
      if (!pending || !current() || !pending.consume(target, reply)) return false;
      const attempt = Object.freeze({id: pending.request.id, employee, session,
        origin: target.origin, documentId: target.documentId});
      try {
        // A transport acknowledgement is never authentication evidence.
        await submit(attempt);
        if (!current()) return false;
        const result = await confirm(attempt);
        if (!current() || result?.status !== "authenticated" ||
            !Object.keys(attempt).every(key => result[key] === attempt[key])) return false;
        await resume({employee, session});
        return true;
      } catch {
        // Unknown outcome: neither repeat submission nor forward provider diagnostics.
        return false;
      }
    },
  };
}
