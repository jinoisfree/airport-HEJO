import assert from "node:assert/strict";
import test from "node:test";
import {runFixture} from "./check.mjs";

function fixture(changes = {}) {
  const calls = [];
  const profileId = "Profile 2";
  let expected, space;
  function identity(service, step) {
    expected ??= service;
    assert.match(service, /^hejo-fixture-[a-f0-9-]{36}$/);
    assert.equal(service, expected);
    calls.push(step);
    return {service, profileId, disposable: true, offline: true, fresh: !space,
      isDefault: false, ...changes[step]};
  }
  const host = {
    inspect: service => identity(service, space ? "recheck" : "inspect"),
    openRound: service => ({
      ...identity(service, space ? "cleanup" : "open"),
      createTaskSpace(name, id) {
        calls.push("create");
        assert.equal(id, profileId);
        space = {id: 7, name, profileId, ownership: "agent",
          page: label => label, newPage: () => "p2", ...changes.create};
        return space;
      },
      useTaskSpace(id) {
        calls.push("use");
        assert.equal(id, 7);
        return {...space, ...changes.use, finish(options) {
          assert.deepEqual(options, {keep: []});
          calls.push("finish");
        }};
      },
    }),
  };
  return {calls, run: () => runFixture(host, (task, first, second) => {
    calls.push("exercise");
    assert.equal(task, space);
    assert.deepEqual([first, second], ["p1", "p2"]);
    if (changes.interrupt) throw Error("user_control");
  })};
}

const sequence = ["inspect", "open", "create", "exercise", "recheck", "cleanup", "use", "finish"];
test("both rounds bind to one fixture and close only its own space", async () => {
  const {calls, run} = fixture();
  await run();
  assert.deepEqual(calls, sequence);
});

for (const step of ["inspect", "open", "recheck", "cleanup", "create", "use"]) {
  const cases = step === "create" || step === "use"
    ? [{ownership: "user"}, {name: "other"}, {id: step === "use" ? 8 : null}, {profileId: "Profile 3"}]
    : [{service: "default"}, {profileId: "Default"}, {profileId: ""}, {isDefault: true},
       {offline: false}, {disposable: false}, ...(step === "inspect" ? [{fresh: false}] : [{profileId: "Profile 3"}])];
  for (const mismatch of cases) {
    test(`stop at ${step} on ${JSON.stringify(mismatch)}`, async () => {
      const {calls, run} = fixture({[step]: mismatch});
      await assert.rejects(run, /isolation unconfirmed/);
      assert.deepEqual(calls, sequence.slice(0, sequence.indexOf(step) + 1));
    });
  }
}

test("user takeover stops before reconnect", async () => {
  const {calls, run} = fixture({interrupt: true});
  await assert.rejects(run, /user_control/);
  assert.deepEqual(calls, sequence.slice(0, 4));
});
