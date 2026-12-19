import assert from "node:assert/strict";
import test from "node:test";
import {runFixture} from "./check.mjs";

function fixture() {
  const issuedAt = Date.now();
  const target = Object.freeze({nonce: "fixture", issuedAt, expiresAt: issuedAt + 30000});
  const info = {instanceId: "original", profileId: "Profile 2", isDefault: false,
    disposable: true, offline: true, fresh: true};
  const raw = {id: 7, profileId: info.profileId, ownership: "agent"};
  const calls = [];
  const round = {
    ...info,
    native: {listTaskSpaces: () => ({taskSpaces: [{...raw}]})},
    createTaskSpace(name) {
      raw.name = name;
      return {spaceId: raw.id, name, ownership: "agent", page: () => "p1", newPage: () => "p2"};
    },
    useTaskSpace: () => ({spaceId: raw.id, name: raw.name, finish: () => calls.push("finish")}),
  };
  const host = {
    inspect: service => ({...info, service}),
    openRound(service) {
      calls.push("open");
      round.service = service;
      return round;
    },
  };
  const write = () => {
    calls.push("write");
    return "written";
  };
  return {host, info, raw, round, target, calls, write};
}

for (const phase of ["waiting", "approved"]) {
  for (const [source, field, replacement] of [
    ["raw", "ownership", "user"], ["raw", "profileId", "Profile 3"],
    ["info", "instanceId", "replacement"], ["round", "instanceId", "replacement"],
  ]) {
    test(`${source}.${field} changed while ${phase} permanently rejects this approval`, async () => {
      const f = fixture();
      const original = f[source][field];
      let restored = false;
      await assert.rejects(runFixture(f.host, async (_task, _first, _selected, guard) => {
        const approve = () => guard.approve(f.target, async () => {
          if (phase === "waiting") f[source][field] = replacement;
          return true;
        });
        if (phase === "approved") {
          assert.equal(await approve(), true);
          f[source][field] = replacement;
        }
        try {
          if (phase === "waiting") await approve();
          else await guard.consume(f.target, f.write);
          assert.fail("changed fixture accepted");
        } catch (error) {
          assert.equal(f[source][field], replacement);
          f[source][field] = original;
          assert.equal(await guard.consume(f.target, f.write), false);
          restored = true;
          throw error;
        }
      }), /isolation unconfirmed/);
      assert.ok(restored);
      assert.deepEqual(f.calls, ["open"]);
    });
  }
}

test("concurrent deliveries consume a single approval exactly once", async () => {
  const {host, target, calls, write} = fixture();
  await runFixture(host, async (_task, _first, _selected, guard) => {
    assert.equal(await guard.approve(target, async () => true), true);
    const deliver = () => guard.consume(target, write);
    assert.deepEqual(await Promise.all([deliver(), deliver()]), ["written", false]);
    assert.equal(await deliver(), false);
  });
  assert.deepEqual(calls, ["open", "write", "open", "finish"]);
});

test("host replacement during the last native lookup stops dispatch", async () => {
  const f = fixture();
  await assert.rejects(runFixture(f.host, async (_task, _first, _selected, guard) => {
    assert.equal(await guard.approve(f.target, async () => true), true);
    f.round.native.listTaskSpaces = async () => {
      f.info.instanceId = "replacement";
      return {taskSpaces: [f.raw]};
    };
    await guard.consume(f.target, f.write);
  }), /isolation unconfirmed/);
  assert.deepEqual(f.calls, ["open"]);
});

test("lost dispatch reply cannot be retried, cloned or approved twice", async () => {
  const {host, target, calls, write} = fixture();
  await runFixture(host, async (_task, _first, _selected, guard) => {
    assert.equal(await guard.approve(target, async () => true), true);
    const clone = Object.freeze({...target});
    assert.equal(await guard.consume(clone, write), false);
    await assert.rejects(guard.consume(target, async () => {
      write();
      throw Error("lost reply");
    }), /lost reply/);
    assert.equal(await guard.approve(clone, async () => true), false);
    assert.equal(await guard.consume(target, write), false);
    assert.equal(await guard.consume(clone, write), false);
  });
  assert.deepEqual(calls, ["open", "write", "open", "finish"]);
});

test("an unused approval cannot outlive the exercise", async () => {
  const {host, target, calls, write} = fixture();
  let late;
  await runFixture(host, async (_task, _first, _selected, guard) => {
    assert.equal(await guard.approve(target, async () => true), true);
    late = () => guard.consume(target, write);
  });
  assert.equal(await late(), false);
  assert.deepEqual(calls, ["open", "open", "finish"]);
});
