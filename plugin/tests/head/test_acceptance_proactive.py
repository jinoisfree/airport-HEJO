"""수락 시험: 먼저 말 걸기(능동형 헤드 1차, `docs/changes/b6db1974-0bd1-4eb5-89af-adf1af887bda/spec.md` REQ-B6DB-04·05, T-B6DB-05).

공개 라우터 + `FakeHermes` 통합으로 본다. 깨우기 틱은 `runtime.head.reminders.tick()`을 직접 부른다(작업 루프는 시험에서 돌지 않는다).
도구 관문의 준비 상태는 플러그인 `register`가 훅 등록에 성공했을 때 적는 `runtime.mark_guard`를 시험이 직접 불러 만든다.
"꺼짐"은 엔진의 끝내기를 막은 채 작업을 버려 DB에 `running` 전달이 남게 하는 것으로 흉내 낸다(위임 수락 시험과 같은 방식).
시계는 2026-01-01T00:00:00Z(한국 시간 09:00, 기본 조용한 시간 밖)에서 시작한다.

REQ-B6DB-03 AC-02(옛 판 안내문 번호가 남은 DB로 시작하면 다음 전달에 안내가 다시 붙는다)는
`test_acceptance_delegation.py::test_changed_guide_generation_reattaches_the_guide_to_running_head_sessions`가
`HEAD_GUIDE_GEN - 1`(= 옛 판 3)로 이미 같은 것을 보장하므로 여기서 되풀이하지 않는다.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any

import pytest

from fake_hermes import Approval, Complete, Gate, Question, Wait
from harness import Env, async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import head_space, runtime as rt_mod
from hejo_app.constants import (
    HEAD_HOLD_GUARD,
    HEAD_HOLD_RETRY,
    HEAD_WAKE_MARKER,
    HEAD_WAKE_MAX_ATTEMPTS,
    HEAD_WAKE_RETRY_MINUTES,
    HEAD_WAKE_TOPIC_INTRO,
    HEAD_WAKE_TOPIC_TITLE,
)
from hejo_app.head.types import REMIND_FAILED, REMIND_PENDING, REMIND_SENDING, REMIND_SENT, MemorySource
from hejo_app.push import rules
from hejo_app.runner import AppliedItem
from hejo_app.runtime import build_runtime

HEAD = "default"
PAST = "2025-12-31T00:00:00Z"
READ = {"op": "read", "payload": {"path": "notes.txt"}}
BLOCK_TOOLS = ("terminal", "write_file", "memory", "cronjob_manage", "delegate_task", "execute_code", "mcp__x__y")


# -- 도우미 ------------------------------------------------------------------------------------------------------------
async def stage(env: Env) -> tuple[str, str]:
    """헤드(default)를 지정하고(관제실이 생긴다) 헤드·atlas·mira가 있는 프로젝트와 주제 하나를 만든다. (project_id, topic_id)."""
    env.fake.toolset_configured["hejo_head"] = True
    revision = (await env.ok(await env.get("/head")))["revision"]
    await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))
    return await new_topic(env, members=(HEAD, "atlas", "mira"), lead="atlas", title="여행 준비")


def remember(rt: Any, project: str, topic: str, line: str, *, due: str = PAST, requested: bool = False,
             profiles: tuple[str, ...] = (HEAD,), body: str = "") -> Any:
    mem = rt.head.mem
    item = mem.add(kind="open_item", line=line, body=body, project_id=project, topic_id=topic,
                   sources=(MemorySource(topic, 1, 1, profiles),))
    mem.reminder_set(item.id, due, requested)
    return item


def rows(rt: Any, sql: str, params: tuple = ()) -> list[dict[str, Any]]:
    return [dict(r) for r in rt.store.all(sql, params)]


def wakes(rt: Any) -> list[dict[str, Any]]:
    return rows(rt, "SELECT * FROM deliveries WHERE head_wake IS NOT NULL ORDER BY seq")


def wake_turns(env: Env) -> list[dict[str, Any]]:
    return [c for c in env.fake.calls_of("run_turn") if (c["text"] or "").startswith(HEAD_WAKE_MARKER)]


def state(rt: Any, item: Any) -> tuple[str, int]:
    r = rt.head.mem.reminder_of(item.id)
    return r.state, r.attempts


def capture(rt: Any) -> list[tuple[str, dict[str, Any]]]:
    seen: list[tuple[str, dict[str, Any]]] = []
    original = rt.bus.emit

    def emit(event_type: str, data: dict[str, Any], **kwargs: Any) -> str:
        seen.append((event_type, data))
        return original(event_type, data, **kwargs)

    rt.bus.emit = emit
    return seen


async def idle(rt: Any) -> None:
    await asyncio.wait_for(rt.engine.idle(), timeout=10)


def reopen(env: Env) -> Any:
    """같은 홈으로 플러그인을 다시 시작하고(엔진 `recover`까지) 시작 복구(`head_catch_up`)를 돈다."""
    rt = build_runtime(env.home, env.fake, env.fake, clock=env.clock)
    rt_mod.install(rt)
    rt.head_catch_up()
    return rt


async def crash(rt: Any) -> None:
    rt.engine._finish = lambda *a, **k: None
    await rt.engine.shutdown()


def snapshot(rt: Any, item: Any) -> tuple:
    return state(rt, item), rt.head.mem.wake_retry_at(), len(wakes(rt))


# -- REQ-04 AC-01·02·12 ------------------------------------------------------------------------------------------------
@async_test
async def test_due_items_wake_head_in_watch_topic_without_user_message(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        a = remember(rt, project, topic, "항공권 결제 확인")
        b = remember(rt, project, topic, "호텔 체크인 시간 알리기", requested=True)
        events = capture(rt)

        delivery_id = rt.head.reminders.tick()
        assert delivery_id
        await env.idle()

        mem, store = rt.head.mem, rt.store
        wake_topic = mem.wake_topic_id()
        row = store.one("SELECT * FROM topics WHERE id = ?", (wake_topic,))
        assert row["title"] == HEAD_WAKE_TOPIC_TITLE and row["project_id"] == head_space.project_id(store)
        assert row["archived"] == 0
        found = wakes(rt)
        assert [(d["id"], d["recipient_profile"], d["topic_id"], d["state"]) for d in found] == [
            (delivery_id, HEAD, wake_topic, "done")]
        assert found[0]["head_relay"] is None
        turns = wake_turns(env)
        assert len(turns) == 1 and turns[0]["profile"] == HEAD and turns[0]["delivery_id"] == delivery_id
        text = turns[0]["text"]
        assert text.splitlines()[0] == HEAD_WAKE_MARKER
        assert "항공권 결제 확인" in text and "호텔 체크인 시간 알리기" in text
        assert "출처 주제: HJ001 여행 준비" in text and "다시 볼 때: 2025-12-31" in text and "적은 날: 2026-01-01" in text
        assert turns[0]["attachments"] == []

        listed = await messages(env, wake_topic)
        assert [m["author_kind"] for m in listed] == ["agent", "agent"]
        intro, reply = listed
        assert (intro["author_profile"], intro["delivery_id"], intro["state"], intro["text"]) == (
            HEAD, None, "completed", HEAD_WAKE_TOPIC_INTRO)
        assert intro["card"] is None and intro["recipients"] is None
        assert (reply["author_profile"], reply["delivery_id"], reply["state"]) == (HEAD, delivery_id, "completed")
        assert reply["text"].startswith(f"{HEAD}의 답: {HEAD_WAKE_MARKER}")
        assert found[0]["message_id"] == intro["id"]
        assert store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ? AND author_kind = 'user'", (wake_topic,)) == 0
        created = [d for t, d in events if t == "message.created"]
        assert all(d["message"]["author_kind"] != "user" for d in created)
        completed = [d for t, d in events if t == "message.completed" and d["delivery"]["id"] == delivery_id]
        assert len(completed) == 1
        assert isinstance(completed[0]["delivery"]["message_id"], str) and completed[0]["delivery"]["message_id"]

        # AC-02: 끝나면 두 항목은 보냄, 대기 날짜가 없어지고, 다음 틱에 전달이 다시 생기지 않는다
        assert state(rt, a) == (REMIND_SENT, 0) and state(rt, b) == (REMIND_SENT, 0)
        assert mem.remind_dates([a.id, b.id]) == {}
        assert rt.head.reminders.tick() is None
        assert len(wakes(rt)) == 1 and len(wake_turns(env)) == 1

        # 가정 확인: 기준 글이 직원 글이어도 맥락 계산·보기가 정상이다. 사용자가 그 주제에서 답하고, 다음 깨우기는 헤드의 지난 답을 기준 글로 쓴다
        await send(env, wake_topic, "고마워, 확인할게", [HEAD])
        await env.idle()
        later = remember(rt, project, topic, "여권 만료일 확인", requested=True)
        second = rt.head.reminders.tick()
        await env.idle()
        listed = await messages(env, wake_topic)
        assert [m["author_kind"] for m in listed] == ["agent", "agent", "user", "agent", "agent"]
        d2 = store.one("SELECT * FROM deliveries WHERE id = ?", (second,))
        assert d2["state"] == "done" and d2["message_id"] == listed[3]["id"]  # 그 주제의 가장 최근 글(헤드의 지난 답)
        assert listed[4]["delivery_id"] == second and listed[4]["state"] == "completed"
        session = store.one("SELECT * FROM topic_sessions WHERE topic_id = ? AND profile = ?", (wake_topic, HEAD))
        assert session["last_seen_seq"] == listed[4]["seq"]
        assert state(rt, later) == (REMIND_SENT, 0)
        third_turn = wake_turns(env)[-1]
        assert "여권 만료일 확인" in third_turn["text"] and "항공권" not in third_turn["text"]


# -- REQ-04 AC-06 ------------------------------------------------------------------------------------------------------
@async_test
async def test_failed_wake_returns_item_and_closes_after_max_attempts(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "보험 갱신")
        for n in range(1, HEAD_WAKE_MAX_ATTEMPTS + 1):
            env.fake.script(HEAD, Complete(status="error", error="모델 오류"))
            assert rt.head.reminders.tick()
            await env.idle()
            assert wakes(rt)[-1]["state"] == "failed"
            expected = REMIND_FAILED if n == HEAD_WAKE_MAX_ATTEMPTS else REMIND_PENDING
            assert state(rt, item) == (expected, n)
            assert rt.head.reminders.tick() is None            # 간격 안
            env.clock.advance(HEAD_WAKE_RETRY_MINUTES * 60)
        assert rt.head.reminders.tick() is None
        assert len(wakes(rt)) == HEAD_WAKE_MAX_ATTEMPTS


# -- 정해진 글(H-04) ----------------------------------------------------------------------------------------------------
@async_test
async def test_requested_item_is_left_as_a_note_after_three_failures(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "여권 갱신하기", requested=True, body="사진 두 장")
        for n in range(HEAD_WAKE_MAX_ATTEMPTS):
            env.clock.advance(HEAD_WAKE_RETRY_MINUTES * 60)
            env.fake.script(HEAD, Complete(status="error", error="모델 오류"))
            assert rt.head.reminders.tick()
            await env.idle()
            assert state(rt, item) == (REMIND_PENDING, n + 1)
        assert rt.head.reminders.hold_reason() == HEAD_HOLD_RETRY
        delivery_id = rt.head.reminders.tick()                 # 30분을 기다리지 않는다
        await env.idle()
        assert len(env.fake.calls_of("run_turn")) == HEAD_WAKE_MAX_ATTEMPTS
        found = wakes(rt)[-1]
        assert (found["id"], found["state"], found["head_wake"][:5]) == (delivery_id, "done", "note_")
        last = (await messages(env, rt.head.mem.wake_topic_id()))[-1]
        assert (last["author_profile"], last["state"], last["text"]) == (
            HEAD, "completed", "부탁하신 알림이에요.\n- 여권 갱신하기 (2025-12-31 09:00)\n  사진 두 장")
        assert state(rt, item) == (REMIND_SENT, HEAD_WAKE_MAX_ATTEMPTS)
        assert rt.head.reminders.tick() is None and len(wakes(rt)) == HEAD_WAKE_MAX_ATTEMPTS + 1


@async_test
async def test_note_cut_by_a_restart_is_left_again_without_a_turn(tmp_path):
    """전달만 저장되고 글을 남기기 전에 꺼졌다: 다시 시작해도 AI 턴으로 돌지 않고, 다음 확인 때 글이 한 번 남는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)                                 # AI 턴의 조건은 갖춰져 있다
        item = remember(rt, project, topic, "여권 갱신하기", requested=True)
        rt.store.run("UPDATE head_reminders SET attempts = ? WHERE memory_id = ?", (HEAD_WAKE_MAX_ATTEMPTS, item.id))
        rt.engine.say = lambda delivery_id, text: None
        assert rt.head.reminders.tick()
        await crash(rt)
        assert [d["state"] for d in wakes(rt)] == ["queued"]
        assert rt.head.wake_text(wakes(rt)[0]["head_wake"]) is None  # 이 전달이 실행되어도 AI에게 줄 글이 없다
        after = reopen(env)
        await idle(after)
        assert [d["state"] for d in wakes(after)] == ["failed"] and state(after, item)[0] == REMIND_PENDING
        assert after.head.reminders.tick()
        await idle(after)
        assert env.fake.calls_of("run_turn") == []
        assert [d["state"] for d in wakes(after)] == ["failed", "done"] and state(after, item)[0] == REMIND_SENT
        left = [m["text"] for m in await messages(env, after.head.mem.wake_topic_id()) if "여권 갱신하기" in m["text"]]
        assert len(left) == 1
        await after.shutdown()


@async_test
async def test_leave_note_same_text_stays_one_and_rings_once(tmp_path):
    async with make_env(tmp_path) as env:
        rt = env.runtime
        desk = rt.service.head_desk
        desk.leave_note("백업이 멈췄어요.")                      # 헤드가 없으면 남길 곳이 없다
        assert wakes(rt) == []
        await stage(env)
        events = capture(rt)
        for _ in range(3):                                      # 관문이 준비되지 않았어도 남긴다. 헤드 차례는 예약하지 않는다
            desk.leave_note("백업이 멈췄어요.")
            await env.idle()
        assert env.fake.calls_of("run_turn") == []
        assert [(d["state"], d["recipient_profile"]) for d in wakes(rt)] == [("done", HEAD)]
        listed = await messages(env, rt.head.mem.wake_topic_id())
        assert [(m["author_profile"], m["text"]) for m in listed] == [(HEAD, HEAD_WAKE_TOPIC_INTRO), (HEAD, "백업이 멈췄어요.")]
        notices = [n for n in (rules.notice(name, data) for name, data in events) if n is not None]
        assert [(n.kind, n.topic_id) for n in notices] == [("completed", rt.head.mem.wake_topic_id())]
        desk.leave_note("문자를 읽지 못하고 있어요.")            # 다른 글은 따로 남는다
        assert len(wakes(rt)) == 2


@async_test
async def test_leave_note_waits_for_quiet_hours_to_end(tmp_path):
    async with make_env(tmp_path) as env:
        await stage(env)
        rt = env.runtime
        env.clock.advance(13 * 3600)                            # 한국 시간 22:00
        rt.service.head_desk.leave_note("백업이 멈췄어요.")
        assert wakes(rt) == []
        env.clock.advance(10 * 3600)                            # 다음 날 08:00
        rt.service.head_desk.leave_note("백업이 멈췄어요.")
        assert [d["state"] for d in wakes(rt)] == ["done"]


@async_test
async def test_head_sees_a_note_once_in_its_next_turn(tmp_path):
    """9.3절: 사용자가 답할 때도, 정해진 글을 기준 글로 삼은 깨우기 턴에서도 헤드는 그 글을 한 번 본다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        rt.service.head_desk.leave_note("백업이 멈췄어요.")
        watch = rt.head.mem.wake_topic_id()
        for text in ("왜 멈췄어?", "알겠어"):
            await send(env, watch, text, [HEAD])
            await env.idle()
        rt.service.head_desk.leave_note("문자를 읽지 못하고 있어요.")
        remember(rt, project, topic, "약 먹기")
        assert rt.head.reminders.tick()
        await env.idle()
        assert wakes(rt)[-1]["message_id"] == rt.store.scalar(
            "SELECT id FROM messages WHERE text = '문자를 읽지 못하고 있어요.'")
        await send(env, watch, "고마워", [HEAD])
        await env.idle()
        blocks = [c["context_block"] or "" for c in env.fake.calls_of("run_turn")]
        assert [b.count(f"{HEAD}: 백업이 멈췄어요.") for b in blocks] == [1, 0, 0, 0]
        assert [b.count(f"{HEAD}: 문자를 읽지 못하고 있어요.") for b in blocks] == [0, 0, 1, 0]


# -- REQ-04 AC-09 ------------------------------------------------------------------------------------------------------
@async_test
async def test_silent_reply_is_kept_and_item_is_sent(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "물 주기")
        env.fake.script(HEAD, Complete(text="[SILENT]"))
        delivery_id = rt.head.reminders.tick()
        await env.idle()
        reply = rt.store.one("SELECT m.text, m.state FROM deliveries d JOIN messages m ON m.id = d.reply_message_id "
                             "WHERE d.id = ?", (delivery_id,))
        assert (reply["text"], reply["state"]) == ("[SILENT]", "completed")
        assert state(rt, item) == (REMIND_SENT, 0)


# -- REQ-04 AC-11 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("how", ["archive", "delete"])
@async_test
async def test_archived_or_deleted_watch_topic_is_recreated(tmp_path, how):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        remember(rt, project, topic, "첫 일")
        rt.head.reminders.tick()
        await env.idle()
        first = rt.head.mem.wake_topic_id()
        if how == "archive":
            await env.ok(await env.post(f"/topics/{first}/archive"))
        else:
            response = await env.delete(f"/topics/{first}")
            assert response.status_code in (200, 204), response.text
        later = remember(rt, project, topic, "둘째 일")
        second_delivery = rt.head.reminders.tick()
        await env.idle()
        second = rt.head.mem.wake_topic_id()
        assert second != first
        assert rt.store.one("SELECT title, archived FROM topics WHERE id = ?", (second,))["title"] == HEAD_WAKE_TOPIC_TITLE
        assert rt.store.scalar("SELECT topic_id FROM deliveries WHERE id = ?", (second_delivery,)) == second
        listed = await messages(env, second)
        assert listed[0]["text"] == HEAD_WAKE_TOPIC_INTRO and listed[0]["author_kind"] == "agent"
        assert state(rt, later) == (REMIND_SENT, 0)


# -- REQ-04 AC-13·14·15 ------------------------------------------------------------------------------------------------
@async_test
async def test_done_saved_without_finished_settles_on_next_tick(tmp_path):
    """AC-13(다음 틱): 완료 알림이 예외로 끝나도 다음 틱의 정산이 보냄으로 닫고 새 전달을 만들지 않는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "약 먹기")

        def broken(delivery_id: str) -> None:
            raise RuntimeError("완료 알림 실패")

        rt.head.finished = broken
        rt.head.reminders.tick()
        await env.idle()
        assert wakes(rt)[0]["state"] == "done" and state(rt, item) == (REMIND_SENDING, 0)
        assert rt.head.reminders.tick() is None
        assert state(rt, item) == (REMIND_SENT, 0) and len(wakes(rt)) == 1


@pytest.mark.parametrize("outcome", ["done", "failed"])
@async_test
async def test_restart_after_saved_outcome_settles_once(tmp_path, outcome):
    """AC-13·14·15: 전달이 done/failed로 저장된 뒤 완료 알림 전에 꺼졌다. 다시 시작하면 한 번만 정산되고, 세 번 더 다시 시작해도
    (뒤늦은 완료 알림 포함) 상태·시도·다시 시도 시각이 그대로다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "약 먹기")
        rt.head.finished = lambda delivery_id: None             # 저장 직후 꺼져 완료 알림이 오지 않음
        if outcome == "failed":
            env.fake.script(HEAD, Complete(status="error", error="모델 오류"))
        rt.head.reminders.tick()
        await env.idle()
        delivery_id = wakes(rt)[0]["id"]
        assert wakes(rt)[0]["state"] == outcome and state(rt, item) == (REMIND_SENDING, 0)
        await crash(rt)

        restarted = [reopen(env)]
        after = restarted[0]
        if outcome == "done":
            assert state(after, item) == (REMIND_SENT, 0) and after.head.mem.wake_retry_at() is None
        else:
            assert state(after, item) == (REMIND_PENDING, 1) and after.head.mem.wake_retry_at() is not None
            assert after.head.reminders.hold_reason() == HEAD_HOLD_RETRY
        first = snapshot(after, item)
        for _ in range(3):
            env.clock.advance(60)
            rt_n = reopen(env)
            restarted.append(rt_n)
            rt_n.head.reminders.tick()
            rt_n.head.finished(delivery_id)                     # 뒤늦은 완료 알림
            await idle(rt_n)
            assert snapshot(rt_n, item) == first
        assert len(wakes(restarted[-1])) == 1
        for r in restarted:
            await r.shutdown()


@async_test
async def test_restart_during_wake_turn_counts_one_failure_and_waits(tmp_path):
    """AC-08·15·20: 실행 중 꺼짐 → 다시 시작에서 대기·시도 1·간격 적용, 간격 안 0건, 간격이 지난 첫 틱에 정확히 1건."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "계약서 보내기", requested=True)
        gate = Gate()
        env.fake.script(HEAD, Wait(gate), Complete(text="곧 알릴게요"))
        rt.head.reminders.tick()
        await wait_for(lambda: len(wake_turns(env)) == 1)
        await crash(rt)
        assert wakes(rt)[0]["state"] == "running"

        restarted = [reopen(env)]
        after = restarted[0]
        assert wakes(after)[0]["state"] == "failed" and wakes(after)[0]["error_code"] == "interrupted"
        assert state(after, item) == (REMIND_PENDING, 1)
        retry_at = after.head.mem.wake_retry_at()
        assert retry_at is not None
        first = snapshot(after, item)
        for _ in range(3):
            rt_n = reopen(env)
            restarted.append(rt_n)
            rt_n.head.reminders.tick()
            rt_n.head.finished(wakes(rt_n)[0]["id"])
            assert snapshot(rt_n, item) == first
        last = restarted[-1]
        env.clock.advance(HEAD_WAKE_RETRY_MINUTES * 60 - 1)
        assert last.head.reminders.tick() is None and len(wakes(last)) == 1
        env.clock.advance(1)
        assert last.head.reminders.tick() is not None
        await idle(last)
        assert len(wakes(last)) == 2 and wakes(last)[1]["state"] == "done"
        assert state(last, item) == (REMIND_SENT, 1)
        assert last.head.reminders.tick() is None and len(wakes(last)) == 2
        for r in restarted:
            await r.shutdown()


# -- REQ-04 AC-18 ------------------------------------------------------------------------------------------------------
@async_test
async def test_guard_not_ready_holds_wake_but_normal_turns_work(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        item = remember(rt, project, topic, "세금 신고")
        assert rt.head.reminders.tick() is None
        assert wakes(rt) == [] and wake_turns(env) == [] and rt.head.mem.wake_topic_id() is None
        assert state(rt, item) == (REMIND_PENDING, 0)
        assert rt.head.reminders.hold_reason() == HEAD_HOLD_GUARD
        sent = await send(env, topic, "오늘 할 일 정리해 줘", [HEAD])
        await env.idle()
        normal = rt.store.one("SELECT state FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],))
        assert normal["state"] == "done"
        rt_mod.mark_guard(HEAD)
        assert rt.head.reminders.hold_reason() is None
        assert rt.head.reminders.tick() is not None
        await env.idle()
        assert len(wakes(rt)) == 1 and len(wake_turns(env)) == 1 and state(rt, item) == (REMIND_SENT, 0)


# -- REQ-04 AC-19 ------------------------------------------------------------------------------------------------------
@async_test
async def test_yolo_off_not_applied_never_starts_the_turn(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "적금 만기")
        env.fake.apply_overrides["yolo"] = AppliedItem(applied=False, reason="unsupported")
        assert rt.head.reminders.tick()
        await env.idle()
        assert wake_turns(env) == [] and env.fake.calls_of("run_turn") == []
        first = wakes(rt)[0]
        assert (first["state"], first["error_code"]) == ("failed", "hermes_error")
        applied = env.fake.calls_of("apply_settings")
        assert applied and applied[-1]["settings"].yolo is False
        assert rt.store.scalar("SELECT COUNT(*) FROM agent_settings") == 0  # 사용자 설정을 저장하거나 바꾸지 않는다
        assert state(rt, item) == (REMIND_PENDING, 1)
        assert rt.head.reminders.hold_reason() == HEAD_HOLD_RETRY
        assert rt.head.reminders.tick() is None and len(wakes(rt)) == 1
        del env.fake.apply_overrides["yolo"]
        env.clock.advance(HEAD_WAKE_RETRY_MINUTES * 60)
        assert rt.head.reminders.tick() is not None
        await env.idle()
        assert len(wake_turns(env)) == 1 and [d["state"] for d in wakes(rt)] == ["failed", "done"]
        assert state(rt, item) == (REMIND_SENT, 1)
        assert rt.head.reminders.tick() is None and len(wakes(rt)) == 2


@async_test
async def test_yolo_off_raising_or_guard_lost_never_starts_the_turn(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        item = remember(rt, project, topic, "적금 만기")

        def boom(session, settings):
            raise RuntimeError("적용 실패")

        monkeypatch.setattr(env.fake, "apply_settings", boom)
        rt.head.reminders.tick()
        await env.idle()
        assert env.fake.calls_of("run_turn") == [] and wakes(rt)[0]["state"] == "failed"
        assert state(rt, item) == (REMIND_PENDING, 1)
        monkeypatch.undo()
        # 전달을 만든 뒤 시작 전에 관문 준비가 사라지면(턴 직전 다시 확인) 시작하지 않는다
        env.clock.advance(HEAD_WAKE_RETRY_MINUTES * 60)
        rt.head.guard_ready = lambda profile: False if rt.store.scalar(
            "SELECT 1 FROM deliveries WHERE head_wake IS NOT NULL AND state = 'running'") else True
        rt.head.reminders.tick()
        await env.idle()
        assert env.fake.calls_of("run_turn") == [] and [d["state"] for d in wakes(rt)] == ["failed", "failed"]
        assert state(rt, item) == (REMIND_PENDING, 2)


# -- REQ-05 AC-02 ------------------------------------------------------------------------------------------------------
@async_test
async def test_wake_turn_denies_approval_and_skips_question_without_cards(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        remember(rt, project, topic, "백업 확인")
        events = capture(rt)
        env.fake.script(HEAD, Approval(request_id="req_w"), Question(request_id="q_w"), Complete(text="알렸어요"))
        delivery_id = rt.head.reminders.tick()
        await env.idle()
        assert [(c["request_id"], c["choice"]) for c in env.fake.calls_of("respond_approval")] == [("req_w", "deny")]
        answered = env.fake.calls_of("answer_question")
        assert [c["request_id"] for c in answered] == ["q_w"] and all(v is None for v in answered[0]["answers"].values())
        assert rt.store.scalar("SELECT COUNT(*) FROM pending WHERE delivery_id = ?", (delivery_id,)) == 0
        assert not [t for t, _ in events if t in ("approval.requested", "question.requested", "approval.resolved")]
        assert rt.store.scalar("SELECT state FROM deliveries WHERE id = ?", (delivery_id,)) == "done"


# -- REQ-05 AC-03·05·06 + AC-04 대조 -----------------------------------------------------------------------------------
class Probe:
    """다섯 진입점의 안쪽(요청·작업·장부를 만드는 곳)을 기록 대역으로 바꾼다. 불리면 그 진입점이 깨우기 판정으로 거절되지 않은 것이다."""

    def __init__(self, env: Env, monkeypatch):
        from hejo_app import finance_tool
        from hejo_app.studio import devroom

        self.calls: list[str] = []
        svc = env.runtime.service
        monkeypatch.setattr(env.runtime.engine.devices, "dispatch", lambda *a: self._hit("device", {"ok": True}))
        monkeypatch.setattr(svc.vault_requests, "create", lambda *a, **k: self._hit("vault", True))
        monkeypatch.setattr(svc.studio, "dispatch", lambda *a: self._hit("studio", {"ok": True}))
        monkeypatch.setattr(finance_tool.FinanceOps, "handle", lambda self_, *a: self._hit("finance", '{"ok": true}'))
        monkeypatch.setattr(svc, "studio_jobs", object(), raising=False)
        monkeypatch.setattr(devroom.DevroomOps, "handle", lambda self_, *a: self._hit("devroom", '{"ok": true}'))

    def _hit(self, name: str, value: Any) -> Any:
        self.calls.append(name)
        return value

    def run_all(self, profile: str, session: str) -> dict[str, Any]:
        out: dict[str, Any] = {"device": json.loads(rt_mod.dispatch_device(profile, session, READ)),
                               "vault": rt_mod.dispatch_vault_request(profile, session, "atlas"),
                               "finance": json.loads(rt_mod.dispatch_finance(profile, session, {"action": "status"})),
                               "devroom": json.loads(rt_mod.dispatch_devroom(profile, session, {"op": "status"}))}
        out["studio"] = json.loads(rt_mod.dispatch_studio(profile, session, {"action": "list"}))
        return out


@async_test
async def test_wake_turn_refuses_entry_points_and_guard_blocks_tools(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        remember(rt, project, topic, "백업 확인")
        probe = Probe(env, monkeypatch)
        wake_gate, head_gate, mira_gate = Gate(), Gate(), Gate()
        env.fake.script(HEAD, Wait(wake_gate), Complete(text="알렸어요"))
        rt.head.reminders.tick()
        await wait_for(lambda: len(wake_turns(env)) == 1)
        wake_session = wake_turns(env)[0]["session"]
        # 같은 헤드의 다른 주제 턴과 다른 직원의 턴을 함께 세운다(AC-04 대조)
        env.fake.script(HEAD, Wait(head_gate), Complete(text="보통 답"))
        env.fake.script("mira", Wait(mira_gate), Complete(text="mira 답"))
        await send(env, topic, "일정 알려 줘", [HEAD, "mira"])
        await wait_for(lambda: len(env.fake.calls_of("run_turn")) == 3)
        others = {c["profile"]: c["session"] for c in env.fake.calls_of("run_turn")[1:]}
        assert others[HEAD] != wake_session

        # AC-03: 깨우기 턴의 다섯 진입점은 각자의 거절 값으로 답하고 안쪽(요청·작업·장부)에 닿지 않는다
        refused = probe.run_all(HEAD, wake_session)
        assert refused["device"] == {"ok": False, "error": "unavailable"}
        assert refused["vault"] is False
        assert refused["finance"]["ok"] is False and refused["devroom"]["ok"] is False
        assert refused["studio"] == {"status": 403}
        assert probe.calls == []
        # AC-05: 관문은 hejo_head가 아닌 모든 도구를 막고 hejo_head는 통과시킨다
        for name in BLOCK_TOOLS:
            verdict = rt_mod.tool_guard(HEAD, wake_session, name)
            assert verdict is not None and verdict["action"] == "block" and verdict["message"]
        assert rt_mod.tool_guard(HEAD, wake_session, "hejo_head") is None
        # AC-04 대조: 같은 헤드의 다른 주제 턴·다른 직원의 턴은 막지 않는다
        for profile, session in ((HEAD, others[HEAD]), ("mira", others["mira"])):
            assert all(rt_mod.tool_guard(profile, session, name) is None for name in BLOCK_TOOLS)
            before = len(probe.calls)
            probe.run_all(profile, session)
            assert probe.calls[before:] == ["device", "vault", "finance", "devroom", "studio"]
        # 표시가 없어도 DB가 깨우기 턴이라고 하면 막는다(2차 근거)
        rt_mod.wake_exit(HEAD, wake_session)
        assert rt_mod.tool_guard(HEAD, wake_session, "terminal")["action"] == "block"
        # AC-06: DB 확인이 예외를 내도 표시가 있으면 막고, 표시도 없으면 막지 않으며 예외가 밖으로 나오지 않는다
        rt_mod.wake_enter(HEAD, wake_session)

        def broken(profile: str, session: str) -> bool:
            raise RuntimeError("DB 읽기 실패")

        monkeypatch.setattr(rt.head.mem, "wake_turn", broken)
        assert rt_mod.tool_guard(HEAD, wake_session, "terminal")["action"] == "block"
        assert rt_mod.tool_guard(HEAD, others[HEAD], "terminal") is None
        assert rt_mod.dispatch_vault_request(HEAD, wake_session, "atlas") is False
        rt_mod.wake_exit(HEAD, wake_session)
        assert rt_mod.tool_guard(HEAD, wake_session, "terminal") is None
        assert rt_mod.tool_guard(None, None, None) is None      # type: ignore[arg-type]
        rt_mod.wake_enter(HEAD, wake_session)
        monkeypatch.undo()

        for gate in (wake_gate, head_gate, mira_gate):
            gate.open()
        await env.idle()
        assert [d["state"] for d in wakes(rt)] == ["done"]
        # 턴이 끝나면 표시가 지워지고 아무것도 막지 않는다
        assert rt_mod.tool_guard(HEAD, wake_session, "terminal") is None
        assert (HEAD, wake_session) not in rt_mod._waking


@async_test
async def test_marker_is_cleared_when_wake_turn_fails(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        remember(rt, project, topic, "백업 확인")
        env.fake.script(HEAD, Complete(status="error", error="모델 오류"))
        rt.head.reminders.tick()
        await env.idle()
        assert rt_mod._waking == set()


@async_test
async def test_report_turn_is_not_a_wake_turn(tmp_path, monkeypatch):
    """AC-04 대조(보고 턴): 헤드가 넘긴 일의 보고 턴에서는 관문이 막지 않고 진입점이 깨우기 판정으로 거절되지 않는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        probe = Probe(env, monkeypatch)
        ask_gate, report_gate = Gate(), Gate()
        env.fake.script(HEAD, Wait(ask_gate), Complete(text="넘겼어요"))
        await send(env, topic, "atlas에게 맡겨 줘", [HEAD])
        await wait_for(lambda: len(env.fake.calls_of("run_turn")) == 1)
        session = env.fake.calls_of("run_turn")[0]["session"]
        linked = json.loads(rt_mod.dispatch_head(HEAD, session, {"command": {
            "action": "connect", "profile": "atlas", "project_id": project, "title": "넘긴 일"}}))
        assert linked["ok"], linked
        env.fake.script(HEAD, Wait(report_gate), Complete(text="보고했어요"))
        ask_gate.open()
        await wait_for(lambda: any(c["profile"] == HEAD and c["text"] != "atlas에게 맡겨 줘"
                                   for c in env.fake.calls_of("run_turn")))
        report_session = [c for c in env.fake.calls_of("run_turn") if c["profile"] == HEAD][-1]["session"]
        assert rt.store.scalar("SELECT COUNT(*) FROM deliveries WHERE head_relay IS NOT NULL AND state = 'running'") == 1
        assert all(rt_mod.tool_guard(HEAD, report_session, name) is None for name in BLOCK_TOOLS)
        probe.run_all(HEAD, report_session)
        assert probe.calls == ["device", "vault", "finance", "devroom", "studio"]
        report_gate.open()
        await env.idle()
