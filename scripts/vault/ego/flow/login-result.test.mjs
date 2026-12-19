import assert from "node:assert/strict";
import test from "node:test";
import {loginFixture} from "./login.mjs";

const authenticated = attempt => ({...attempt, status: "authenticated"});

async function scenario(confirm, loseResponse = false) {
  let clock = 1000;
  const calls = [];
  const fixture = loginFixture({
    now: () => clock,
    async submit(attempt) {
      calls.push(["submit", {...attempt}]);
      if (loseResponse) throw Error("response lost");
      // Even a successful-looking transport receipt cannot prove a login.
      return authenticated(attempt);
    },
    async confirm(attempt) {
      calls.push(["confirm", {...attempt}]);
      return confirm(attempt, () => { clock += 30000; });
    },
    resume(owner) { calls.push(["resume", owner]); },
  });
  assert.equal(await fixture.fill(), true);
  assert.deepEqual(calls, []);
  const reply = fixture.decision("allow-submit");
  return {calls, send: () => fixture.submit(reply)};
}

for (const [reason, confirm] of Object.entries({
  "transport success alone": () => undefined,
  "rejected login": attempt => ({...attempt, status: "failed"}),
  "MFA pending": attempt => ({...attempt, status: "mfa"}),
  "confirmation timeout": () => { throw Error("timeout"); },
  "confirmation at expiry": (attempt, expire) => {
    expire();
    return authenticated(attempt);
  },
  ...Object.fromEntries(["id", "employee", "session", "origin", "documentId"].map(key =>
    [`mismatched ${key}`, attempt => ({...authenticated(attempt), [key]: "other"})])),
})) {
  test(`${reason} cannot resume the employee or repeat submission`, async () => {
    const {send, calls} = await scenario(confirm);
    assert.equal(await send(), false);
    assert.equal(await send(), false);
    assert.deepEqual(calls.map(([op]) => op), ["submit", "confirm"]);
    assert.deepEqual(calls[1][1], calls[0][1]);
  });
}

test("a lost submission response never triggers a retry", async () => {
  const {send, calls} = await scenario(authenticated, true);
  assert.equal(await send(), false);
  assert.equal(await send(), false);
  assert.deepEqual(calls.map(([op]) => op), ["submit"]);
});

test("concurrent decisions resume only the original employee after confirmation", async () => {
  const {send, calls} = await scenario(authenticated);
  const results = await Promise.all([send(), send()]);
  assert.deepEqual(results.sort(), [false, true]);
  assert.equal(await send(), false);
  assert.deepEqual(calls.map(([op]) => op), ["submit", "confirm", "resume"]);
  const attempt = calls[0][1];
  for (const key of ["id", "employee", "session", "origin", "documentId"]) {
    assert.ok(typeof attempt[key] === "string" && attempt[key].length > 0);
  }
  assert.deepEqual(calls[1][1], attempt);
  assert.deepEqual(calls[2][1], {employee: attempt.employee, session: attempt.session});
});

test("even a matching confirmation cannot resume a replaced document", async () => {
  const calls = [];
  const f = loginFixture({
    submit: () => calls.push("submit"),
    confirm(attempt) {
      calls.push("confirm");
      f.tab.frame.documentId = "replacement";
      return authenticated(attempt);
    },
    resume: () => calls.push("resume"),
  });
  assert.equal(await f.fill(), true);
  assert.equal(await f.submit(f.decision("allow-submit")), false);
  assert.deepEqual(calls, ["submit", "confirm"]);
});
