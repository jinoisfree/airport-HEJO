import assert from "node:assert/strict";
import test from "node:test";
import {runFixture, runPaymentFixture} from "./check.mjs";

function fixture() {
  const issuedAt = Date.now();
  const target = Object.freeze({nonce: "fixture", targetId: "b", issuedAt, expiresAt: issuedAt + 30000});
  const tabState = {rows: [{targetId: "a", openedBy: "agent"}, {targetId: "b", openedBy: "agent"}]};
  let created = false;
  const tabs = () => created ? tabState.rows.map(row => ({...row})) :
    [{targetId: "a", label: "p1", openedBy: "agent", page: {targetId: "a"}}];
  const info = {instanceId: "original", profileId: "Profile 2", isDefault: false,
    disposable: true, offline: true, fresh: true};
  const raw = {id: 7, profileId: info.profileId, ownership: "agent"};
  const calls = [];
  const round = {
    ...info,
    native: {listTaskSpaces: () => ({taskSpaces: [{...raw}]})},
    createTaskSpace(name) {
      raw.name = name;
      return {spaceId: raw.id, name, ownership: "agent", tabs,
        newPage() { created = true; return {targetId: "b"}; }};
    },
    useTaskSpace: () => ({spaceId: raw.id, name: raw.name, tabs, finish: () => calls.push("finish")}),
  };
  round.native.helpers = {
    createTaskSpace: (...args) => round.createTaskSpace(...args),
    useTaskSpace: (...args) => round.useTaskSpace(...args),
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
  return {host, info, raw, round, target, calls, write, tabState};
}

for (const scenario of ["approved", "denied", "price", "reload", "url", "button", "lost", "frame"]) {
  test("isolated checkout " + scenario, async () => {
    const f = fixture();
    let frame, approved, dispatches = 0;
    const nonce = "a".repeat(32);
    const create = f.round.createTaskSpace;
    f.round.createTaskSpace = name => {
      const space = create(name);
      return {...space, newPage() {
        const tab = space.newPage();
        return {...tab, async goto(url) {
          assert.equal(new URL(url).hostname, "127.0.0.1");
          assert.match(await (await fetch(url)).text(), /id="pay"/);
          frame = {id: tab.targetId, loaderId: "doc", securityOrigin: new URL(url).origin, url};
        }, async cdp(method, params) {
          if (method === "Page.getFrameTree") return {frameTree: {frame}};
          if (method === "Page.createIsolatedWorld") return {executionContextId: 42};
          assert.equal(method, "Runtime.callFunctionOn");
          assert.equal(params.executionContextId, 42);
          if (params.functionDeclaration.includes("globalThis.bindPayment()")) return {result: {value: nonce}};
          dispatches++;
          assert.equal(params.arguments[0].value, nonce);
          if (scenario === "lost") throw Error("lost reply");
          return {result: {value: scenario !== "button"}};
        }};
      }};
    };
    const result = await runPaymentFixture(f.host, target => {
      approved = target;
      if (scenario === "reload") frame.loaderId = "new";
      if (scenario === "url") frame.url += "#other";
      return scenario !== "denied";
    }, target => {
      if (scenario === "frame") frame.parentId = "other";
      return target === approved && scenario !== "price";
    });
    assert.equal(approved?.operation, "execute");
    assert.equal(approved?.field, "button#pay");
    assert.equal(dispatches, Number(["approved", "button", "lost"].includes(scenario)));
    assert.equal(result, scenario === "approved" ? "clicked" : scenario === "lost" ? "unknown" : "blocked");
  });
}

for (const phase of ["waiting", "approved"]) {
  for (const [source, field, replacement] of [
    ["raw", "ownership", "user"], ["raw", "profileId", "Profile 3"],
    ["info", "instanceId", "replacement"], ["round", "instanceId", "replacement"],
    ["tabState", "rows", [{targetId: "a", openedBy: "agent"}, {targetId: "c", openedBy: "agent"}]],
    ["tabState", "rows", [{targetId: "a", openedBy: "user"}, {targetId: "b", openedBy: "agent"}]],
    ["tabState", "rows", [{targetId: "b", openedBy: "agent"}, {targetId: "b", openedBy: "agent"}]],
    ["tabState", "rows", [{targetId: "b", openedBy: "agent"}]],
    ["tabState", "rows", [{targetId: "a", openedBy: "agent"}, {targetId: "b"}]],
  ]) {
    test(`${source}.${field} changed to ${JSON.stringify(replacement)} while ${phase} permanently rejects this approval`, async () => {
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

test("a user tab arriving after cleanup selection prevents finish", async () => {
  const f = fixture();
  const select = f.round.useTaskSpace;
  f.round.useTaskSpace = id => {
    const owned = select(id);
    f.tabState.rows.push({targetId: "c", openedBy: "user"});
    f.calls.push("added");
    return owned;
  };
  await assert.rejects(runFixture(f.host, async () => {}), /isolation unconfirmed/);
  assert.deepEqual(f.calls, ["open", "open", "added"]);
});

test("a missing SDK cannot fall back to top-level or native creation", async () => {
  const f = fixture();
  delete f.round.native.helpers;
  f.round.native.createTaskSpace = () => f.calls.push("native");
  await assert.rejects(runFixture(f.host, async () => {}), /isolation unconfirmed/);
  assert.deepEqual(f.calls, ["open"]);
});

test("approval cannot be diverted to the first tab", async () => {
  const f = fixture();
  await runFixture(f.host, async (_task, _first, _selected, guard) => {
    const wrong = Object.freeze({...f.target, targetId: "a"});
    assert.equal(await guard.approve(wrong, () => f.calls.push("sign")), false);
    assert.equal(await guard.consume(wrong, f.write), false);
  });
  assert.deepEqual(f.calls, ["open", "open", "finish"]);
});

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
