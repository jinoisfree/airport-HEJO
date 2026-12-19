import assert from "node:assert/strict";
import test from "node:test";
import {runFixture} from "./check.mjs";

function fixture(changes = {}) {
  const calls = [];
  const profileId = "Profile 2";
  let expected, space, raw;
  function identity(service, step) {
    expected ??= service;
    assert.match(service, /^hejo-fixture-[a-f0-9-]{36}$/);
    assert.equal(service, expected);
    calls.push(step);
    return {service, instanceId: "instance-a", profileId, disposable: true, offline: true, fresh: !space,
      isDefault: false, ...changes[step]};
  }
  const host = {
    inspect: service => identity(service, space ? "recheck" : "inspect"),
    openRound: service => ({
      ...identity(service, space ? "cleanup" : "open"),
      native: {
        listTaskSpaces() {
          const step = calls.includes("use") ? "beforeFinish" :
            calls.includes("cleanup") ? "beforeUse" :
            calls.includes("newPage") ? "beforeExercise" : "verify";
          calls.push(step);
          const record = {...raw};
          return {taskSpaces: changes[step] ? changes[step](record) : [record]};
        },
      },
      createTaskSpace(name, options) {
        calls.push("create");
        assert.deepEqual(options, {profileId});
        raw = {id: 7, name, profileId, ownership: "agent"};
        space = {spaceId: 7, name, profileId, ownership: "agent",
          page: label => label, newPage() {
            calls.push("newPage");
            return "p2";
          }, ...changes.create};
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

const sequence = ["inspect", "open", "create", "verify", "newPage", "beforeExercise",
  "exercise", "recheck", "cleanup", "beforeUse", "use", "beforeFinish", "finish"];
test("both rounds bind to one fixture and close only its own space", async () => {
  const {calls, run} = fixture();
  await run();
  assert.deepEqual(calls, sequence);
});

test("raw records confirm SDK tasks without optional metadata", async () => {
  const {calls, run} = fixture({create: {ownership: undefined, profileId: undefined}});
  await run();
  assert.deepEqual(calls, sequence);
});

for (const step of ["inspect", "open", "recheck", "cleanup", "create", "use"]) {
  const cases = step === "create" || step === "use"
    ? [{ownership: "user"}, {name: "other"}, {name: undefined}, {id: 8},
       {spaceId: step === "use" ? 8 : null}, {profileId: "Profile 3"}]
    : [{service: "default"}, {profileId: "Default"}, {profileId: ""}, {isDefault: true},
       {offline: false}, {disposable: false}, {instanceId: undefined},
       ...(step === "inspect" ? [{fresh: false}] : [{profileId: "Profile 3"}, {instanceId: "instance-b"}])];
  for (const mismatch of cases) {
    test(`stop at ${step} on ${JSON.stringify(mismatch)}`, async () => {
      const {calls, run} = fixture({[step]: mismatch});
      await assert.rejects(run, /isolation unconfirmed/);
      assert.deepEqual(calls, sequence.slice(0, sequence.indexOf(step) + 1));
    });
  }
}

// The SDK task still reports "agent" when the raw list loses ownership.
for (const step of ["verify", "beforeExercise", "beforeUse", "beforeFinish"]) {
  for (const [reason, mutate] of Object.entries({
    missingOwner: ({ownership, ...rest}) => [rest],
    userOwned: row => [{...row, ownership: "user"}],
    wrongProfile: row => [{...row, profileId: "Profile 3"}],
    missingProfile: ({profileId, ...rest}) => [rest],
    wrongName: row => [{...row, name: "other"}],
    duplicateId: row => [row, {...row, ownership: "user"}],
    missingId: ({id, ...rest}) => [rest],
    wrongId: row => [{...row, id: 8}],
    missingSpace: () => [],
    invalidList: () => null,
    unavailable: () => { throw Error("unrelated fixture title"); },
  })) {
    test(`raw task spaces stop ${step} on ${reason}`, async () => {
      const {calls, run} = fixture({[step]: mutate});
      await assert.rejects(run, {message: "Ego fixture isolation unconfirmed"});
      assert.deepEqual(calls, sequence.slice(0, sequence.indexOf(step) + 1));
    });
  }
}

test("user takeover stops before reconnect", async () => {
  const {calls, run} = fixture({interrupt: true});
  await assert.rejects(run, /user_control/);
  assert.deepEqual(calls, sequence.slice(0, sequence.indexOf("recheck")));
});
