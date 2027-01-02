"""M2, M11, M14, M15: exercise the configured worker and public writing paths."""

from __future__ import annotations

import asyncio
from dataclasses import replace
import json

import pytest

from drive import ObservedHermes, WorkerTicks, observe_daily, reply
from fake_hermes import Gate, Wait
from harness import TestClock, async_test, make_env, send
from head.conftest import Seed
from hejo_app.clock import format_ts
from hejo_app.head.types import MemorySource


DAY = 86400
REWRITE = "원문 대조로 확인한 합성 기억"
CORRECTION = "정정 뒤에 남길 새 합성 기억"
NEW_FACT = "안내판의 사진은 왼쪽에 둡니다."
REPLAYED = "정정 전 각본으로 다시 쓴 요약"
FOLLOW_UP_LINK = "다음 정리에서 정정 자료를 대조함"


def ops(*items):
    return reply({"ops": list(items)})


def summary(line):
    return {"op": "upsert_summary", "line": line, "body": line, "keywords": ["합성"]}


def decision(line):
    return {"op": "add_decision", "line": line, "body": "", "keywords": ["합성"]}


class Model:
    def __init__(self):
        self.project = ""
        self.merge_ids = ()
        self.gate_kind = ""
        self.gate = WaitingGate()
        self.edit_used = False
        self.produce_changes = False
        self.follow_up = False

    def __call__(self, operation, prompt):
        if operation == "daily_consolidation" and self.follow_up:
            keep, drop = self.merge_ids
            result = ops({"op": "link", "from": keep, "to": drop, "note": FOLLOW_UP_LINK}) if CORRECTION in prompt else ops()
        elif operation == "daily_consolidation" and self.produce_changes:
            if self.merge_ids:
                keep, drop = self.merge_ids
                result = ops({"op": "merge", "keep": keep, "drop": [drop], "line": REWRITE,
                              "body": REWRITE, "keywords": ["합성"]})
            else:
                result = ops({"op": "project_summary", "project_id": self.project, "line": REWRITE,
                              "body": REWRITE, "keywords": ["합성"]})
        elif operation == "source_check":
            assert "원문 발췌:" in prompt
            result = reply({"verdicts": [{"index": 1, "ok": True}]})
        elif operation == "topic_summary" or operation == "unclassified":
            fact = next((text for text in (CORRECTION, NEW_FACT) if text in prompt), None)
            result = ops(decision(fact)) if fact else ops(summary("새 글을 읽은 요약"))
        elif operation == "full_resummary":
            result = ops(summary(REPLAYED))
        elif operation == "study_review":
            result = reply({"proposals": []})
        else:
            result = ops()
        if self.gate_kind == operation and not self.edit_used:
            self.edit_used = True
            result = [Wait(self.gate), *result]
        return result


class WaitingGate(Gate):
    def __init__(self):
        super().__init__()
        self.waiting = asyncio.Event()

    async def wait(self):
        self.waiting.set()
        await super().wait()


def world(env, model, *, rewrite_count=21):
    head = env.runtime.head
    observe_daily(head.consolidator)
    head.scope.assign("default", "scribe")
    head.scope.set_managed("nova", False)
    seed = Seed(env.runtime.store, env.clock)
    project = model.project = seed.project("가상 전시", members=("default", "atlas", "nova"))
    rooms, item_ids = {}, {}
    for label in ("focus", "quiet"):
        topic = rooms[label] = seed.topic(project, f"합성 {label}")
        seed.user(topic, "지난달의 평범한 전시 자료", ["atlas"])
        seed.agent(topic, "atlas", "오래된 답변")
        seq = head.mem.max_seq(topic)
        head.mem.set_cursor(topic, seq)
        source = (MemorySource(topic, 1, seq, ("atlas",)),)
        item = head.mem.add(kind="topic_summary", line=f"합성 {label} 요약", topic_id=topic, project_id=project,
                            sources=source)
        head.mem.update(item.id, rewrites=rewrite_count)
        first = head.mem.add(kind="decision", line=f"합성 {label} 결정 하나", topic_id=topic, project_id=project,
                             sources=source)
        second = head.mem.add(kind="decision", line=f"합성 {label} 결정 둘", topic_id=topic, project_id=project,
                              sources=source)
        item_ids[label] = (item.id, first.id, second.id)
    head.mem.add(kind="project_summary", line="예전 전시 계획 요약", project_id=project)
    seed.session(rooms["focus"], "default", "accept-head-session")
    env.clock.advance(DAY)
    head.mem.save_state(replace(head.mem.state(), last_consolidated_at=format_ts(env.clock.now())))
    return head, seed, rooms, item_ids


def setup_model():
    model = Model()
    fake = ObservedHermes(model)
    fake.add_profile("scribe", "Scribe")
    fake.add_profile("nova", "Nova")
    return model, fake


def maintenance(fake):
    sessions = {call["session"] for call in fake.calls_of("run_turn") if call["profile"] == "scribe"}
    return [item for item in fake.observed if item.session in sessions]


def new_turn(head, seed, topic, text, profile="atlas"):
    seed.user(topic, text, [profile])
    seed.agent(topic, profile, "합성 답변")
    head.completed(topic)


@async_test
async def test_m2_empty_and_scope_excluded_with_positive_control(tmp_path):
    model, fake = setup_model()
    async with make_env(tmp_path, fake=fake) as env:
        head, seed, rooms, _ = world(env, model)
        focus = rooms["focus"]
        tick = WorkerTicks(head.worker)
        head.completed(focus)
        new_turn(head, seed, rooms["quiet"], "관리 범위 밖의 합성 결정", "nova")
        env.clock.advance(3600)
        await tick.start()
        assert maintenance(fake) == []
        new_turn(head, seed, focus, NEW_FACT)
        env.clock.advance(3600)
        await tick.step()
        assert [call.operation for call in maintenance(fake)] == ["topic_summary"]
        assert NEW_FACT in {item.line for item in head.mem.items(topic_id=focus)}


@async_test
async def test_m11_three_days_without_inputs(tmp_path):
    model, fake = setup_model()
    async with make_env(tmp_path, fake=fake) as env:
        head, _, rooms, _ = world(env, model, rewrite_count=0)
        assert all(head.mem.messages(topic) and head.mem.items(topic_id=topic) for topic in rooms.values())
        tick = WorkerTicks(head.worker)
        await tick.start()
        assert head.mem.state().auto_review_digest is None
        env.clock.advance(DAY)
        await tick.step()
        assert [call.operation for call in maintenance(fake)] == ["daily_consolidation"]
        prior = head.mem.state().auto_review_digest
        assert prior and head.mem.state().auto_review_started_at
        for _ in range(3):
            env.clock.advance(DAY)
            await tick.step()
        assert [call.operation for call in maintenance(fake)] == ["daily_consolidation"]
        assert head.mem.state().auto_review_digest == prior


@async_test
async def test_m11_recovers_review_boundary_after_restart_and_rechecks_scope(tmp_path):
    model, fake = setup_model()
    clock = TestClock()
    async with make_env(tmp_path, fake=fake, clock=clock) as env:
        head, _, _, _ = world(env, model, rewrite_count=0)
        tick = WorkerTicks(head.worker)
        await tick.start()
        clock.advance(DAY)
        await tick.step()
        previous = head.mem.state().auto_review_digest
        assert previous and [call.operation for call in maintenance(fake)] == ["daily_consolidation"]
    async with make_env(tmp_path, fake=fake, clock=clock) as env:
        head = env.runtime.head
        observe_daily(head.consolidator)
        assert head.mem.state().auto_review_digest == previous
        clock.advance(DAY)
        tick = WorkerTicks(head.worker)
        await tick.start()
        assert [call.operation for call in maintenance(fake)] == ["daily_consolidation"]
        head.scope.set_managed("atlas", False)
        clock.advance(DAY)
        await tick.step()
        assert head.mem.state().auto_review_digest != previous


@async_test
async def test_m11_direct_consolidation_still_checks_original_source(tmp_path):
    model, fake = setup_model()
    async with make_env(tmp_path, fake=fake) as env:
        world(env, model, rewrite_count=0)
        model.produce_changes = True
        report = await env.ok(await env.post("/head/memory/consolidations", {}))
        calls = [call.operation for call in maintenance(fake)]
        assert calls == ["daily_consolidation", "source_check"]
        assert report["changes"]


@async_test
async def test_m11_after_auto_writes_memory_only_once(tmp_path):
    model, fake = setup_model()
    async with make_env(tmp_path, fake=fake) as env:
        head, seed, rooms, _ = world(env, model, rewrite_count=0)
        tick = WorkerTicks(head.worker)
        await tick.start()
        model.produce_changes = True
        new_turn(head, seed, rooms["focus"], "전시장이 열렸어요.")
        env.clock.advance(DAY)
        await tick.step()
        calls = [call.operation for call in maintenance(fake)]
        assert {"topic_summary", "daily_consolidation", "source_check"} <= set(calls)
        assert REWRITE in {item.line for item in head.mem.items(kinds=("project_summary",))}
        env.clock.advance(DAY)
        await tick.step()
        assert [call.operation for call in maintenance(fake)] == calls


@async_test
@pytest.mark.parametrize("quiet_rewrites", (20, 21))
async def test_m14_complete_history_is_read_only_for_topics_over_the_threshold(tmp_path, monkeypatch, quiet_rewrites):
    model, fake = setup_model()
    async with make_env(tmp_path, fake=fake) as env:
        head, seed, rooms, items = world(env, model)
        focus, quiet = rooms["focus"], rooms["quiet"]
        head.mem.update(items["quiet"][0], rewrites=quiet_rewrites)
        previous = head.mem.cursor(quiet), head.mem.get(items["quiet"][0])
        full_reads = []
        read = head.mem.messages

        def record_messages(topic_id, **kwargs):
            if not kwargs.get("after_seq") and kwargs.get("upto_seq") is None:
                full_reads.append(topic_id)
            return read(topic_id, **kwargs)

        monkeypatch.setattr(head.mem, "messages", record_messages)
        tick = WorkerTicks(head.worker)
        await tick.start()
        new_turn(head, seed, focus, "전시장이 열렸어요.")
        env.clock.advance(DAY)
        await tick.step()
        assert {"topic_summary", "full_resummary"} <= {call.operation for call in maintenance(fake)}
        assert full_reads and set(full_reads) == ({focus, quiet} if quiet_rewrites == 21 else {focus})
        assert all("합성 quiet" not in call.request for call in maintenance(fake)
                   if call.operation == "topic_summary")
        assert head.mem.cursor(quiet) == previous[0]
        assert head.mem.get(items["quiet"][0]).rewrites == (0 if quiet_rewrites == 21 else quiet_rewrites)


@pytest.mark.parametrize("automatic", (True, False))
@pytest.mark.parametrize("operation", ("daily_consolidation", "source_check", "full_resummary"))
@pytest.mark.parametrize("edit", ("user_message", "note", "patch", "unchanged"))
@async_test
async def test_m15_pending_result_does_not_overwrite_a_new_correction(tmp_path, automatic, operation, edit):
    model, fake = setup_model()
    async with make_env(tmp_path, fake=fake) as env:
        head, seed, rooms, ids = world(env, model, rewrite_count=21 if operation == "full_resummary" else 0)
        focus = rooms["focus"]
        summary_id, keep, drop = ids["focus"]
        model.merge_ids = keep, drop
        model.produce_changes = operation != "full_resummary"
        model.gate_kind = operation
        new_turn(head, seed, focus, "오늘 행사장이 열렸어요.")
        env.clock.advance(DAY)
        tick = WorkerTicks(head.worker)
        task = asyncio.create_task(tick.start() if automatic else env.post("/head/memory/consolidations", {}))
        try:
            await asyncio.wait_for(model.gate.waiting.wait(), timeout=5)
            env.clock.advance(1)
            if edit == "user_message":
                await send(env, focus, CORRECTION, ["atlas"])
                await env.idle()
            elif edit == "note":
                result = json.loads(head.ops.handle("default", "accept-head-session", {"command": {
                    "action": "note", "kind": "decision", "line": CORRECTION, "topic_id": focus,
                }}))
                assert result["ok"], result
            elif edit == "patch":
                await env.ok(await env.request("PATCH", f"/head/memory/{keep}", body={"line": CORRECTION}))
        finally:
            model.gate.open()
            result = await task
        if not automatic:
            await env.ok(result)
        assert model.edit_used
        if edit == "unchanged":
            if operation == "full_resummary":
                assert head.mem.get(summary_id).line == REPLAYED
            else:
                assert head.mem.get(drop).status == "superseded"
                assert head.mem.get(keep).line == REWRITE
            return
        assert head.mem.get(drop).status == "active"
        assert head.mem.get(keep).line != REWRITE
        assert head.mem.get(summary_id).line != REPLAYED
        model.produce_changes = False
        model.follow_up = True
        if not automatic:
            await tick.start()
        before_follow_up = len(maintenance(fake))
        assert not any(link.note == FOLLOW_UP_LINK for link in head.mem.links(keep))
        env.clock.advance(DAY)
        await tick.step()
        assert any(call.operation == "daily_consolidation" and CORRECTION in call.request
                   for call in maintenance(fake)[before_follow_up:]), "다음 정리에서 정정을 읽어야 합니다"
        assert any(link.to_id == drop and link.note == FOLLOW_UP_LINK for link in head.mem.links(keep))
        assert CORRECTION in {item.line for item in head.mem.items(topic_id=focus)}
