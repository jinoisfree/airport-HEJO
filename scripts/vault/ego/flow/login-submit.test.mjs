import assert from "node:assert/strict";
import test from "node:test";
import {loginFixture} from "./login.mjs";

function scenario(now = Date.now) {
  const calls = [];
  const protection = {domReadBlocked: true, submissionBlocked: true};
  const f = loginFixture({
    now,
    exposure: () => protection,
    submit: () => calls.push("submit"),
    confirm: () => calls.push("confirm"),
    resume: () => calls.push("resume"),
  });
  return {f, calls, protection};
}

test("an expired submit decision cannot dispatch", async () => {
  let clock = 1000;
  const {f, calls} = scenario(() => clock);
  assert.equal(await f.fill(), true);
  const reply = f.decision("allow-submit");
  clock += 30000;
  assert.equal(await f.submit(reply), false);
  assert.deepEqual(calls, []);
});

test("a signed fill alone writes once without submitting, checking or resuming", async () => {
  const {f, calls} = scenario();
  assert.equal(await f.submit(), false);
  assert.equal(await f.fill(), true);
  assert.equal(await f.fill(), false);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.tab.writes.length, 1);
  assert.deepEqual(calls, []);
});

for (const [reason, reply] of Object.entries({
  absent: () => undefined,
  rejected: f => f.decision("deny-submit"),
  fill: f => f.fillReply,
  relabelled: f => ({...f.fillReply, decision: "allow-submit"}),
  wrongPurpose: f => f.decision("allow-fixture"),
  unsigned: () => ({decision: "allow-submit"}),
  chat: () => "approve",
  differentAttempt: async () => {
    const {f} = scenario();
    assert.equal(await f.fill(), true);
    return f.decision("allow-submit");
  },
})) {
  test(`${reason} cannot authorize submission or leave a reusable decision`, async () => {
    const {f, calls} = scenario();
    assert.equal(await f.fill(), true);
    const valid = f.decision("allow-submit");
    assert.equal(await f.submit(await reply(f)), false);
    assert.equal(await f.submit(valid), false);
    assert.deepEqual(calls, []);
  });
}

for (const [reason, change] of Object.entries({
  reload: t => { t.frame.documentId = "replacement"; },
  redirect: t => { t.tab.pendingUrl = "https://example.com/other"; },
  window: t => { t.tab.windowId++; },
  tab: t => { t.tab.active = false; },
  field: t => { t.document.querySelector = () => null; },
  form: t => { t.field.form = {}; },
  observation: (_, p) => { p.domReadBlocked = false; },
  autoSubmit: (_, p) => { p.submissionBlocked = false; },
})) {
  test(`${reason} after fill invalidates separate submit approval`, async () => {
    const {f, protection, calls} = scenario();
    assert.equal(await f.fill(), true);
    const reply = f.decision("allow-submit");
    change(f.tab, protection);
    assert.equal(await f.submit(reply), false);
    assert.deepEqual(calls, []);
  });
}

test("an unsafe page cannot obtain a submission decision", async () => {
  const {f, protection, calls} = scenario();
  protection.submissionBlocked = false;
  assert.equal(await f.fill(), false);
  assert.equal(f.tab.writes.length, 0);
  assert.equal(f.decision("allow-submit"), undefined);
  assert.equal(await f.submit(f.fillReply), false);
  assert.deepEqual(calls, []);
});
