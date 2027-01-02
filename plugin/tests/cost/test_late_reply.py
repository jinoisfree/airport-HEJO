"""M19: settle delayed replies across failure, resequencing, restart, and rollback."""

from __future__ import annotations

import asyncio
from collections import Counter
from dataclasses import replace
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile

import pytest

from drive import ObservedHermes, WorkerTicks, reply
from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, Wait
from harness import TestClock, async_test, make_env, new_topic, send, wait_for
from head.conftest import Seed
from hejo_app.clock import format_ts
from hejo_app.runner import HermesError


BASELINE = "4673eb09d930e6f2424122b00e779f6b01d4c33f"
OLD = "[낡은색]"
FRESH = "[최신색]"
LATE = "[늦은자료]"
MOVED = "[뒤로옮긴답]"
FAILED = "[실패한답]"


class LateModel:
    def __init__(self, fail_once):
        self.fail_once = fail_once
        self.failures = 0
        self.batches = []

    def __call__(self, operation, prompt):
        if operation != "topic_summary":
            return reply({"ops": []})
        current, _, conversation = prompt.partition("\n[새 대화]\n")
        facts = re.findall(r"\[(?:낡은색|최신색|늦은자료|뒤로옮긴답|실패한답)\]", conversation)
        self.batches.append(facts)
        if LATE in facts and self.fail_once and not self.failures:
            self.failures += 1
            return [Raise(HermesError("합성 정리 재시도"))]
        ops = []
        fresh_id = re.search(r"^- (\S+): \[최신색\]$", current, re.MULTILINE)
        for fact in dict.fromkeys(facts):
            if fact == OLD and FRESH in facts:
                continue  # One prompt containing both decisions has explicit chronological evidence.
            replace_id = fresh_id[1] if fact == OLD and fresh_id else None
            ops.append({"op": "add_decision", "line": fact, "body": "", "keywords": ["합성"], "replaces": replace_id})
        return reply({"ops": ops})


class LateHermes(ObservedHermes):
    def __init__(self, model):
        super().__init__(model)
        for name in ("scribe", "mira", "nova"):
            self.add_profile(name, name.capitalize())

    async def run_turn(self, request):
        if request.session.profile == "scribe":
            stream = super().run_turn(request)
        else:
            stream = FakeHermes.run_turn(self, request)
        try:
            async for event in stream:
                yield event
        finally:
            await stream.aclose()


def current(head, topic):
    return Counter(item.line for item in head.mem.items(topic_id=topic, kinds=("decision",)))


def agent_row(env, topic, profile):
    return env.runtime.store.one("SELECT id, seq, text, state FROM messages WHERE topic_id = ? AND author_profile = ?",
                                 (topic, profile))


@async_test
async def test_m19_out_of_order_failure_restart_and_empty_reply_moves(tmp_path):
    model = LateModel(fail_once=True)
    fake = LateHermes(model)
    clock = TestClock()
    late_gate, moved_gate, fail_gate = Gate(), Gate(), Gate()
    async with make_env(tmp_path, clock=clock, fake=fake) as env:
        head = env.runtime.head
        head.scope.assign("default", "scribe")
        _, topic = await new_topic(env, members=("atlas", "mira", "nova", "default"), lead="atlas")
        fake.script("atlas", Delta("이미 쓰기 시작한 답이에요."), Wait(late_gate), Complete(text=f"{OLD} {LATE}"))
        fake.script("mira", Wait(moved_gate), Delta(MOVED), Complete(text=MOVED))
        fake.script("nova", Delta(FAILED), Wait(fail_gate), Complete(status="error", error="합성 답변 실패"))
        fake.script("default", Complete(text=FRESH))
        await send(env, topic, "먼저 시작한 작업", ["atlas"])
        await wait_for(lambda: bool((row := agent_row(env, topic, "atlas")) and row["text"]))
        await send(env, topic, "빈 답부터 시작한 작업", ["mira"])
        await wait_for(lambda: agent_row(env, topic, "mira") is not None)
        old_seq = agent_row(env, topic, "atlas")["seq"]
        empty_seq = agent_row(env, topic, "mira")["seq"]
        assert not agent_row(env, topic, "mira")["text"]
        await send(env, topic, "실패할 작업", ["nova"])
        await wait_for(lambda: bool((row := agent_row(env, topic, "nova")) and row["text"]))
        await send(env, topic, "뒤에 시작해 먼저 마친 작업", ["default"])
        await wait_for(lambda: bool((row := agent_row(env, topic, "default")) and row["state"] == "completed"))
        clock.advance(3601)
        tick = WorkerTicks(head.worker)
        await tick.start()
        assert head.mem.cursor(topic) > max(old_seq, empty_seq)
        assert current(head, topic) == {FRESH: 1}
    async with make_env(tmp_path, clock=clock, fake=fake) as env:
        late_gate.open()
        moved_gate.open()
        fail_gate.open()
        await env.idle()
        assert agent_row(env, topic, "mira")["seq"] > empty_seq
        assert agent_row(env, topic, "atlas")["seq"] == old_seq
        assert agent_row(env, topic, "nova")["state"] == "failed"
        clock.advance(3601)
        tick = WorkerTicks(env.runtime.head.worker)
        await tick.start()
        assert model.failures == 1
        assert LATE not in current(env.runtime.head, topic)
    async with make_env(tmp_path, clock=clock, fake=fake) as env:
        head = env.runtime.head
        clock.advance(3601)
        tick = WorkerTicks(head.worker)
        await tick.start()
        assert current(head, topic) == {FRESH: 1, LATE: 1, MOVED: 1}
        assert not any(FAILED in batch or batch.count(LATE) > 1 or batch.count(MOVED) > 1 for batch in model.batches)
        count = len(model.batches)
        clock.advance(3601)
        await tick.step()
        assert len(model.batches) == count


@pytest.fixture(scope="module")
def baseline_checkout(tmp_path_factory):
    folder = tmp_path_factory.mktemp("accept-baseline")
    root = Path(__file__).resolve().parents[3]
    archive = subprocess.run(["git", "archive", BASELINE, "plugin", "docs/api-examples"], cwd=root,
                             check=True, capture_output=True, timeout=20)
    with tarfile.open(fileobj=io.BytesIO(archive.stdout)) as files:
        files.extractall(folder, filter="data")
    return folder


def run_baseline(path, source, scenario, topic, clock):
    plugin = source / "plugin"
    env = {**os.environ, "PYTHONPATH": os.pathsep.join((str(plugin), str(plugin / "tests")))}
    result = subprocess.run([sys.executable, "-B", __file__, str(path), scenario, topic, clock.now().isoformat()],
                            env=env, capture_output=True, text=True, timeout=20)
    assert result.returncode == 0, result.stderr


async def baseline_write(home, scenario, topic, clock):
    fake = LateHermes(LateModel(fail_once=False))
    async with make_env(home, clock=clock, fake=fake) as env:
        head = env.runtime.head
        if scenario == "state_only":
            head.mem.save_state(replace(head.mem.state(), last_summary_at=format_ts(clock.now())))
            return
        if scenario == "new_summary":
            env.runtime.store.run("UPDATE messages SET state='completed', completed_at=? WHERE id='rollback-new'", (format_ts(clock.now()),))
            head.completed(topic)
            clock.advance(3601)
        else:
            await env.ok(await env.post("/head/memory/rebuild", {"scope": "topic", "topic_id": topic, "request_id": "accept-old-rebuild"}), 202)
        assert await head.worker.drain() >= 1
        assert any(call.operation == "topic_summary" for call in fake.observed)


@pytest.mark.parametrize("scenario", ("state_only", "new_summary", "topic_rebuild"))
@async_test
async def test_m19_downgrade_and_reopen_preserves_gap(tmp_path, baseline_checkout, scenario):
    fake = LateHermes(LateModel(fail_once=False))
    clock = TestClock()
    async with make_env(tmp_path, clock=clock, fake=fake) as env:
        head = env.runtime.head
        head.scope.assign("default", "scribe")
        seed = Seed(env.runtime.store, clock)
        project = seed.project("가상 되돌리기", members=("atlas", "mira"))
        topic = seed.topic(project, "가상 되돌리기 주제")
        seed.user(topic, "먼저 시작한 작업", ["atlas"])
        late_id = seed.agent(topic, "atlas", f"{OLD} {LATE}", state="streaming")
        late_seq = env.runtime.store.scalar("SELECT seq FROM messages WHERE id=?", (late_id,))
        seed.user(topic, "뒤에 시작한 작업", ["mira"])
        seed.agent(topic, "mira", FRESH)
        if scenario == "new_summary":
            extra = seed.agent(topic, "mira", MOVED, state="streaming")
            env.runtime.store.run("UPDATE messages SET id='rollback-new' WHERE id=?", (extra,))
        head.completed(topic)
        clock.advance(3601)
        tick = WorkerTicks(head.worker)
        await tick.start()
        assert head.mem.cursor(topic) > late_seq and current(head, topic) == {FRESH: 1}
        assert env.runtime.store.scalar("SELECT value FROM meta WHERE key='head_late'")
    run_baseline(tmp_path, baseline_checkout, scenario, topic, clock)
    clock.advance(7202)
    async with make_env(tmp_path, clock=clock, fake=fake) as env:
        env.runtime.store.run("UPDATE messages SET state='completed', completed_at=? WHERE id=?", (format_ts(clock.now()), late_id))
        head = env.runtime.head
        tick = WorkerTicks(head.worker)
        await tick.start()
        clock.advance(3601)
        await tick.step()
        expected = {FRESH: 1, LATE: 1}
        if scenario == "new_summary":
            expected[MOVED] = 1
        assert current(head, topic) == expected


if __name__ == "__main__":
    home, scenario, topic, instant = sys.argv[1:]
    import home_guard

    home_guard.install()
    asyncio.run(baseline_write(Path(home), scenario, topic, TestClock(instant)))
    home_guard.assert_clean()
