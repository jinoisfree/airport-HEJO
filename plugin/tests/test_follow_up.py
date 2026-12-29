"""후속 답(계약 6절 **후속 답**, 11.4절 13번): 자동 차례가 새 직원 답으로 뜨고, 보일 내용이 없으면 흔적이 남지 않는다."""

from __future__ import annotations

import asyncio
import json
import secrets

import pytest

from fake_hermes import (
    Approval, Complete, Delta, FakeHermes, Gate, Question, Raise, Think, ToolEnd, ToolStart, Usage, Wait,
)
from harness import async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import follow_up
from hejo_app import runtime as rt_mod
from hejo_app.constants import FOLLOW_UP_WATCH_HOURS, FOLLOW_UP_WATCH_MAX_SESSIONS
from hejo_app.runner import HermesError
from stage6_util import agent_replies, delivery_state, ok_message, stored_events, wait_running
from test_stage10_resume import _customer_topic
from test_stage10_sync import sid as customer_sid


# -- 도우미 -------------------------------------------------------------------------------------------------------
async def answered(env, text="첫 답"):
    """mira가 한 번 답한 주제. (주제 id, 첫 전달 id, Hermes 세션 id)."""
    _, tid = await new_topic(env, ("mira",))
    env.fake.script("mira", Delta(text), Complete())
    sent = await send(env, tid, "시작", ["mira"])
    await env.idle()
    return tid, sent["deliveries"][0]["id"], env.fake.calls_of("run_turn")[-1]["session"]


def follow_rows(env):
    return env.runtime.store.all("SELECT * FROM deliveries WHERE follow_up_of IS NOT NULL ORDER BY seq")


def last_seq(env):
    return env.runtime.store.scalar("SELECT MAX(seq) FROM events", default=0)


def events_after(env, seq):
    return [e for e in stored_events(env) if e["seq"] > seq]


async def row_made(env, count=1):
    await wait_for(lambda: len(follow_rows(env)) == count)
    return follow_rows(env)[-1]


def assert_no_trace(env, seq):
    assert follow_rows(env) == []
    assert not [e for e in events_after(env, seq) if e["type"].startswith("message.")]
    assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'running'") == 0


async def pending_of(env, tid):
    await wait_for(lambda: env.runtime.store.scalar(
        "SELECT COUNT(*) FROM pending WHERE topic_id = ? AND state = 'pending'", (tid,)) == 1)
    return (await env.ok(await env.get("/pending", topic_id=tid)))["items"][0]


async def overlapped(env, tid, sid, *auto_steps, **device):
    """내 질문이 Hermes에서 기다리는 동안 자동 차례가 돈다. (내 전달 id, 내 질문의 문)."""
    gate = Gate()
    env.fake.script("mira", Wait(gate), Delta("내 답"), Complete())
    mine = (await ok_message(env, tid, text="둘째", to=["mira"], **device))["deliveries"][0]["id"]
    await wait_running(env, mine)
    env.fake.auto_turn(sid, *auto_steps)
    return mine, gate


# -- 침묵 판정(5.5) -------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("text", [
    "[SILENT]", "SILENT", "NO_REPLY", "NO REPLY", "[静默]", "静默", "[沉默]", "沉默", "[审核]", "审核",
    "silent", " no_reply\n", "*NO_REPLY*", ".NO_REPLY", "静默。", "【静默】", "[ SILENT ]", "[\u200bSILENT]", "NO\n REPLY",
])
def test_whole_markers_are_silence(text):
    assert follow_up.is_silence(text) and follow_up.is_partial_marker(text)
    assert follow_up.final_text(text, "", "", complete=True) == ""


@pytest.mark.parametrize("text", [
    "[SILENT] 새 소식 없음", "NO_REPLY라고 답할게요", "[SILENT", "SILENT]", "NO", "Silent retry succeeded", "[URGENT]", "", " ", "\u200b",
    "*" * 60 + "NO_REPLY",
])
def test_other_texts_are_not_silence(text):
    assert not follow_up.is_silence(text)


@pytest.mark.parametrize("text,expected", [
    ("결과입니다.\n\nNO_REPLY", "결과입니다."),
    ("결과입니다.\n*[ SILENT ]*\n", "결과입니다."),
    ("결과입니다. NO_REPLY", "결과입니다. NO_REPLY"),
    ("NO_REPLY\n결과입니다.", "NO_REPLY\n결과입니다."),
    ("결과입니다.\n", "결과입니다.\n"),
])
def test_only_a_closing_marker_line_is_stripped(text, expected):
    assert follow_up.strip_trailing_marker(text) == expected


@pytest.mark.parametrize("chunks,shown,rest", [
    (["NO", "_REPLY"], ["", ""], ""),
    (["*", "NO_REPLY", "*"], ["", "", ""], ""),
    (["\n", "[", " SILENT ]"], ["", "", ""], ""),
    (["NO", " problem"], ["", "NO problem"], ""),
    (["NO"], [""], "NO"),
    (["답", "\n\n", "NO_RE", "PLY"], ["답", "\n\n", "", ""], ""),
    (["답\nNO", " 문제"], ["답", "\nNO 문제"], ""),
    (["[SILENT]", " 새 소식"], ["", "[SILENT] 새 소식"], ""),
])
def test_stream_holds_what_could_become_a_marker(chunks, shown, rest):
    hold = follow_up.SilenceHold()
    assert [hold.feed(c) for c in chunks] == shown
    assert hold.finish() == rest


# -- 말풍선과 이벤트 순서 --------------------------------------------------------------------------------------------
@async_test
async def test_late_result_appears_once_as_a_new_reply_in_contract_order(hermes_home):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        seq = last_seq(env)
        gate = Gate()
        env.fake.auto_turn(sid, Think(), ToolStart("t1", "terminal", "로그 보기"), Think(), ToolEnd("t1", "terminal"),
                           Wait(gate), Delta("작업이 "), Delta("끝났어요."), Complete(used=500, tokens=77), after=base)
        row = await row_made(env)
        assert (row["state"], row["reply_message_id"], row["follow_up_of"]) == ("running", None, base)
        assert row["started_at"] and row["head_relay"] is None and row["head_wake"] is None
        assert row["message_id"] == env.runtime.store.scalar("SELECT message_id FROM deliveries WHERE id = ?", (base,))
        await wait_for(lambda: env.runtime.engine._lock(row["topic_session"]).locked())
        assert events_after(env, seq) == []  # 보일 내용이 오기 전에는 아무 이벤트도 없다
        gate.open()
        await env.idle()

        events = events_after(env, seq)
        kinds = [e["type"] for e in events]
        assert kinds[:3] == ["message.created", "agent.status", "topic.updated"]
        assert set(kinds[3:-3]) == {"message.activity"}
        assert kinds[-3:] == ["message.completed", "agent.status", "topic.updated"]
        created, done = events[0]["data"], events[-3]["data"]
        assert created["deliveries"] == [] and created["message"]["state"] == "streaming"
        assert done["message"]["text"] == "작업이 끝났어요." and done["delivery"]["id"] == row["id"]
        assert [a["kind"] for a in done["message"]["activities"]] == ["thinking", "tool", "thinking"]
        assert (events[1]["data"]["status"], events[-2]["data"]["status"]) == ("BOARDING", "STANDBY")
        assert events[-1]["data"]["topic"]["status"] == "DEPARTED"

        replies = await agent_replies(env, tid)
        assert [(m["text"], m["state"]) for m in replies] == [("첫 답", "completed"), ("작업이 끝났어요.", "completed")]
        (final,) = follow_rows(env)
        assert (final["state"], final["tokens"], final["reply_message_id"]) == ("done", 77, replies[1]["id"])
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM answer_ratings WHERE message_id = ?", (replies[1]["id"],)) == 1
        assert len([m for m in await messages(env, tid) if m["author_kind"] == "user"]) == 1
        assert not env.runtime.engine._lock(row["topic_session"]).locked()
        assert env.runtime.engine._streams == {} and env.runtime.engine._acts == {}


@async_test
async def test_completed_text_without_deltas_and_last_line_marker(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        env.fake.auto_turn(sid, Complete(text="본문만 왔어요."))
        await env.idle()
        env.fake.auto_turn(sid, Delta("결과예요.\n\n"), Delta("NO_REPLY"), Complete())
        await env.idle()
        assert [m["text"] for m in await agent_replies(env, tid)] == ["첫 답", "본문만 왔어요.", "결과예요."]


@async_test
async def test_base_is_the_given_delivery_or_the_last_finished_ordinary_one(hermes_home):
    async with make_env(hermes_home) as env:
        tid, first, sid = await answered(env)
        second = (await send(env, tid, "둘째", ["mira"]))["deliveries"][0]["id"]
        await env.idle()
        other_tid, other, _ = await answered(env)
        for after, expected in ((first, first), (None, second), (other, second), ("dlv_none", second)):
            env.fake.auto_turn(sid, Complete(text="후속"), after=after)
            await env.idle()
            assert follow_rows(env)[-1]["follow_up_of"] == expected
        # 후속 전달은 다음 후속 답의 앞 전달이 되지 않는다
        env.fake.auto_turn(sid, Complete(text="후속"), after=follow_rows(env)[-1]["id"])
        await env.idle()
        assert follow_rows(env)[-1]["follow_up_of"] == second
        assert len(await agent_replies(env, other_tid)) == 1


# -- 보일 내용 없음(AC4) ----------------------------------------------------------------------------------------------
@pytest.mark.parametrize("steps", [
    (Delta("NO_"), Delta("REPLY"), Complete()),
    (Complete(text="[SILENT]"),),
    (Complete(text=""),),
    (Delta(" \n"), Complete()),
    (Think(), ToolStart("t1", "terminal"), ToolEnd("t1", "terminal"), Delta("静默"), Complete(tokens=9)),
    (Complete(text="", status="error", error="실패"),),
    (Delta("NO_RE"), Complete(status="interrupted")),
    (Think(),),
    (Raise(HermesError("끊김")),),
    (Raise(RuntimeError("버그")),),
], ids=["marker", "bracket", "empty", "blank", "tools", "error", "interrupted", "no-complete", "hermes-error", "bug"])
@async_test
async def test_turn_without_visible_content_leaves_no_trace(hermes_home, steps):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        seq, gate = last_seq(env), Gate()
        env.fake.auto_turn(sid, Wait(gate), *steps)
        row = await row_made(env)
        gate.open()
        await env.idle()
        assert_no_trace(env, seq)
        assert len(await agent_replies(env, tid)) == 1
        assert not env.runtime.engine._lock(row["topic_session"]).locked()
        await send(env, tid, "다음", ["mira"])  # 다음 질문은 평소대로 답을 받는다
        await env.idle()
        assert (await agent_replies(env, tid))[-1]["text"].endswith("다음")


@async_test
async def test_silent_turn_restores_a_status_that_was_announced_meanwhile(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        gate = Gate()
        env.fake.auto_turn(sid, Wait(gate), Complete(text="NO_REPLY"))
        row = await row_made(env)
        env.runtime.announcer.agent(row["project_id"], "mira", tid)
        env.runtime.announcer.topic(tid)
        seq = last_seq(env)
        gate.open()
        await env.idle()
        assert_no_trace(env, seq)
        assert [(e["type"], e["data"].get("status") or e["data"]["topic"]["status"]) for e in events_after(env, seq)] == [
            ("agent.status", "STANDBY"), ("topic.updated", "DEPARTED")]


@async_test
async def test_silence_after_shown_text_keeps_the_text_without_the_marker(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        env.fake.auto_turn(sid, Delta("확인해 볼게요."), ToolStart("t1", "terminal"), ToolEnd("t1", "terminal"),
                           Delta("NO_REPLY"), Complete(text="NO_REPLY"))
        await env.idle()
        reply = (await agent_replies(env, tid))[-1]
        assert (reply["text"], reply["state"]) == ("확인해 볼게요.", "completed")


# -- 버리는 차례 -------------------------------------------------------------------------------------------------------
@async_test
async def test_unknown_ambiguous_and_customer_sessions_are_read_and_dropped(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        other_tid, _, _ = await answered(env)
        _, customer = await _customer_topic(env)
        env.fake.script("mira", Complete(text="고객 답"))
        await send(env, customer, "승인")
        await env.idle()
        env.fake.bind_session("unknown", "mira")
        env.runtime.store.run("UPDATE topic_sessions SET hermes_session_id = ? WHERE topic_id = ?", (sid, other_tid))  # 두 주제에 묶임
        seq = last_seq(env)
        for session in ("unknown", sid, customer_sid(1)):
            turn = env.fake.auto_turn(session, Delta("보이면 안 됨"), Complete())
            await env.idle()
            assert turn.events.ag_frame is None  # 끝까지 읽었다
        env.fake.auto_turn("unknown", Raise(HermesError("끊김")))
        await env.idle()
        assert_no_trace(env, seq)


@async_test
async def test_session_without_a_finished_delivery_is_dropped(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete(text="답"))
        mine = (await send(env, tid, "첫 질문", ["mira"]))["deliveries"][0]["id"]
        await wait_running(env, mine)
        turn = env.fake.auto_turn(env.fake.calls_of("run_turn")[-1]["session"], Complete(text="자동"))
        await wait_for(lambda: turn.events.ag_frame is None)  # 끝까지 읽었다
        assert follow_rows(env) == []
        gate.open()
        await env.idle()
        assert [m["text"] for m in await agent_replies(env, tid)] == ["답"]


# -- 겹침(AC2·AC5) ----------------------------------------------------------------------------------------------------
@async_test
async def test_follow_up_approval_can_be_answered_while_my_question_waits(hermes_home):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        mine, gate = await overlapped(env, tid, sid, ToolStart("t1", "terminal"), Approval(request_id="auto-1"),
                                      ToolEnd("t1", "terminal"), Delta("자동 답"), Complete())
        pending = await pending_of(env, tid)
        auto = follow_rows(env)[0]
        assert pending["delivery_id"] == auto["id"] and auto["follow_up_of"] == base
        assert env.runtime.store.executing_turn_of("mira", sid).id == auto["id"]
        kinds = [e["type"] for e in stored_events(env)]
        assert kinds.index("approval.requested") > len(kinds) - 1 - kinds[::-1].index("message.created")
        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "allow_once"}))
        await wait_for(lambda: delivery_state(env, auto["id"]) == "done")
        assert env.fake.calls_of("respond_approval")[-1]["request_id"] == "auto-1"
        assert delivery_state(env, mine) == "running"
        assert env.runtime.store.executing_turn_of("mira", sid).id == mine
        env.fake.script("mira", Complete(text="셋째 답"))
        third = (await send(env, tid, "셋째", ["mira"]))["deliveries"][0]["id"]
        gate.open()
        await env.idle()
        texts = {m["delivery_id"]: (m["text"], len(m["activities"])) for m in await agent_replies(env, tid)}
        assert texts[auto["id"]] == ("자동 답", 1)  # 활동도 서로 섞이지 않는다
        assert texts[mine] == ("내 답", 0) and texts[third] == ("셋째 답", 0)
        assert [delivery_state(env, d) for d in (mine, third)] == ["done", "done"]


@async_test
async def test_follow_up_question_while_idle_and_my_next_question_waits_its_turn(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        env.fake.auto_turn(sid, Question(request_id="auto-q"), Delta("골랐어요"), Complete())
        pending = await pending_of(env, tid)
        assert pending["kind"] == "question"
        mine = (await send(env, tid, "둘째", ["mira"]))["deliveries"][0]["id"]
        assert delivery_state(env, mine) == "queued"  # 후속 답이 세션 잠금을 잡고 있다
        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"answers": {pending["questions"][0]["qid"]: "월별"}}))
        await env.idle()
        assert [m["text"] for m in await agent_replies(env, tid)] == ["첫 답", "골랐어요", "mira의 답: 둘째"]


@async_test
async def test_steer_joins_the_follow_up_reply(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        gate = Gate()
        env.fake.auto_turn(sid, Delta("진행 중"), Wait(gate), Complete(text="반영했어요"))
        row = await row_made(env)
        await wait_for(lambda: follow_rows(env)[0]["reply_message_id"] is not None)
        steered = (await ok_message(env, tid, text="이것도", to=["mira"], mode="steer"))["deliveries"][0]["id"]
        await wait_for(lambda: bool(env.fake.calls_of("steer")))
        assert env.runtime.store.scalar("SELECT steer_of FROM deliveries WHERE id = ?", (steered,)) == row["id"]
        gate.open()
        await env.idle()
        assert delivery_state(env, steered) == delivery_state(env, row["id"]) == "done"
        assert [m["text"] for m in await agent_replies(env, tid)] == ["첫 답", "반영했어요"]


@async_test
async def test_steer_moves_only_the_follow_up_reply_not_the_question_waiting_behind_it(hermes_home):
    """후속 답이 진행 중이고 내 질문이 그 뒤에서 기다릴 때 끼워 넣으면, 후속 답만 그 글 아래로 간다."""
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        auto_gate = Gate()
        mine, gate = await overlapped(env, tid, sid, Delta("진행 중"), Wait(auto_gate), Complete(text="반영했어요"))
        await wait_for(lambda: bool(follow_rows(env)) and follow_rows(env)[0]["reply_message_id"] is not None)
        sent = await ok_message(env, tid, text="이것도", to=["mira"], mode="steer")
        follow_reply = follow_rows(env)[0]["reply_message_id"]
        assert sent["moved"] == [{"message_id": follow_reply, "seq": sent["message"]["seq"] + 1}]
        await wait_for(lambda: bool(env.fake.calls_of("steer")))
        auto_gate.open()
        gate.open()
        await env.idle()
        items = await messages(env, tid)
        assert [m["text"] for m in items] == ["시작", "첫 답", "둘째", "내 답", "이것도", "반영했어요"]
        assert items[3]["delivery_id"] == mine and items[5]["id"] == follow_reply


# -- 중단·재시작·종료 ---------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("visible", [False, True])
@async_test
async def test_interrupt_stops_both_the_follow_up_and_my_waiting_question(hermes_home, visible):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        mine, _gate = await overlapped(env, tid, sid, *([Delta("하다가")] if visible else [Think()]), Wait(Gate()))
        auto = await row_made(env)
        if visible:
            await wait_for(lambda: follow_rows(env)[0]["reply_message_id"] is not None)
        await wait_for(lambda: sid in env.fake._auto_intr)
        stopped = (await env.ok(await env.post(f"/topics/{tid}/interrupt", {})))["interrupted"]
        await env.idle()
        assert len(env.fake.calls_of("interrupt")) == 1  # 한 세션에 한 번
        assert delivery_state(env, mine) == "failed"
        if visible:
            assert set(stopped) == {mine, auto["id"]}
            assert {m["state"] for m in (await agent_replies(env, tid))[1:]} == {"cancelled"}
        else:
            assert stopped == [mine] and follow_rows(env) == []
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'running'") == 0


@pytest.mark.parametrize("visible", [False, True])
@async_test
async def test_restart_closes_follow_ups(hermes_home, visible):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        tid, _, sid = await answered(env)
        env.fake.auto_turn(sid, *([Delta("하다가")] if visible else [Think()]), Wait(Gate()))
        await row_made(env)
        if visible:
            await wait_for(lambda: follow_rows(env)[0]["reply_message_id"] is not None)
        await env.runtime.engine.shutdown()
        assert [r["state"] for r in follow_rows(env)] == ["running"]  # 꺼질 때는 적지 않는다
    async with make_env(hermes_home, fake=fake) as env:
        replies = await agent_replies(env, tid)
        if visible:
            (row,) = follow_rows(env)
            assert (row["state"], row["error_code"]) == ("failed", "interrupted")
            assert [(m["text"], m["state"]) for m in replies[1:]] == [("하다가", "cancelled")]
        else:
            assert follow_rows(env) == [] and len(replies) == 1
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'running'") == 0


@pytest.mark.parametrize("ending,why", [
    ((), "Hermes 스트림이 완료 이벤트 없이 끝났습니다."), ((Complete(status="interrupted"),), "Hermes가 작업을 멈췄습니다")])
@async_test
async def test_visible_follow_up_that_breaks_is_closed_as_failed(hermes_home, ending, why):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        env.fake.auto_turn(sid, Delta("하다가"), *ending)
        await env.idle()
        assert [(m["text"], m["state"]) for m in await agent_replies(env, tid)] == [("첫 답", "completed"), ("하다가", "failed")]
        (row,) = follow_rows(env)
        assert (row["state"], row["error_code"], row["error_message"]) == ("failed", "hermes_error", why)


@async_test
async def test_restart_listens_again_without_a_new_question(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        tid, _, sid = await answered(env)
        listener = fake.auto_turn_listener
    assert fake.auto_turn_listener is None  # 종료하면 떼어 낸다
    async with make_env(hermes_home, fake=fake) as env:
        assert [(r.profile, r.hermes_session_id) for r in fake.watched[-1]] == [("mira", sid)]
        assert fake.auto_turn_listener != listener
        turns = len(fake.calls_of("run_turn"))
        fake.auto_turn(sid, Complete(text="재시작 뒤 결과"))
        await env.idle()
        assert [m["text"] for m in await agent_replies(env, tid)] == ["첫 답", "재시작 뒤 결과"]
        assert len(fake.calls_of("run_turn")) == turns


def test_turns_that_arrive_before_the_web_loop_is_known_are_kept(hermes_home):
    """실행 환경이 루프 밖에서 만들어졌거나 루프가 바뀌어도 잃지 않는다."""
    fake = FakeHermes.with_team()

    async def prepare():
        async with make_env(hermes_home, fake=fake) as env:
            return (await answered(env))[::2]

    tid, sid = asyncio.run(prepare())
    runtime = rt_mod.build_runtime(hermes_home, fake, fake)
    fake.auto_turn(sid, Complete(text="기다린 결과"))
    assert not runtime.store.all("SELECT 1 FROM deliveries WHERE follow_up_of IS NOT NULL")

    async def first_request():
        runtime.ensure_background()  # 첫 요청의 `get_runtime()`이 부른다
        await asyncio.wait_for(runtime.engine.idle(), 10)

    asyncio.run(first_request())
    fake.auto_turn(sid, Complete(text="닫힌 루프 뒤 결과"))

    async def next_loop():
        await first_request()
        await runtime.shutdown()

    texts = lambda: [r["text"] for r in runtime.store.all(  # noqa: E731
        "SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'agent' ORDER BY seq", (tid,))]
    assert texts() == ["첫 답", "기다린 결과"]
    close, runtime.store.close = runtime.store.close, lambda: None
    asyncio.run(next_loop())
    assert texts() == ["첫 답", "기다린 결과", "닫힌 루프 뒤 결과"]
    close()


@async_test
async def test_watch_list_is_recent_first_capped_and_without_customer_topics(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, _, old = await answered(env)
        _, customer = await _customer_topic(env)
        env.clock.advance(FOLLOW_UP_WATCH_HOURS * 3600 + 60)
        env.fake.script("mira", Complete(text="고객 답"))
        await send(env, customer, "승인")
        await env.idle()
        recent = [(await answered(env))[::2] for _ in range(FOLLOW_UP_WATCH_MAX_SESSIONS + 1)]
        await env.ok(await env.post(f"/topics/{recent[-1][0]}/archive", {}))
        sessions = [s for _, s in recent]
        clock = env.clock
    async with make_env(hermes_home, fake=fake, clock=clock):
        watched = [r.hermes_session_id for r in fake.watched[-1]]
    assert watched == sessions[:0:-1] and old not in watched and customer_sid(1) not in watched


# -- 도구 판정(AC9, R8) ------------------------------------------------------------------------------------------------
DEVICE_ARGS = {"op": "command", "payload": {"name": "date"}}
UNAVAILABLE = {"ok": False, "error": "unavailable"}


@async_test
async def test_device_tool_belongs_to_the_follow_up_until_it_closes(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        channel, auto_gate = secrets.token_hex(32), Gate()
        mine, gate = await overlapped(env, tid, sid, Wait(auto_gate), Complete(text="NO_REPLY"), device_channel=channel)
        # R8의 한계: 행이 생기기 전 짧은 틈에는 기다리는 내 전달로 판정된다(아직 이벤트 루프에 제어를 넘기지 않았다)
        assert env.runtime.store.executing_turn_of("mira", sid).id == mine
        auto = await row_made(env)
        assert env.runtime.store.executing_turn_of("mira", sid).id == auto["id"]

        def call():
            return asyncio.wait_for(asyncio.to_thread(rt_mod.dispatch_device, "mira", sid, DEVICE_ARGS), 5)

        poll = {"action": "poll", "profiles": ["mira"], "channel": channel, "workspace": "auto"}
        assert json.loads(await call()) == UNAVAILABLE
        assert (await env.ok(await env.post("/device", poll)))["request"] is None
        auto_gate.open()
        await wait_for(lambda: not follow_rows(env))
        assert env.runtime.store.executing_turn_of("mira", sid).id == mine

        running = asyncio.create_task(call())
        request = None
        async with asyncio.timeout(5):
            while request is None:
                request = (await env.ok(await env.post("/device", poll)))["request"]
                await asyncio.sleep(0)
        await env.post("/device", {"action": "result", "id": request["id"], "ok": True, "output": "now", "error": "", "channel": channel})
        assert json.loads(await running)["ok"] is True
        gate.open()
        await env.idle()
        await env.post("/device", {"action": "close", "channel": channel})


@async_test
async def test_tool_call_before_the_row_exists_is_refused_when_nothing_waits(hermes_home):
    async with make_env(hermes_home) as env:
        _, _, sid = await answered(env)
        gate = Gate()
        env.fake.auto_turn(sid, Wait(gate), Complete(text="끝"))
        # `auto_turn`은 연결 스레드가 넘기기를 마친 뒤 돌아오고, 아직 await가 없어 행이 없다
        assert follow_rows(env) == [] and env.runtime.store.executing_turn_of("mira", sid) is None
        assert json.loads(rt_mod.dispatch_device("mira", sid, DEVICE_ARGS)) == UNAVAILABLE
        await asyncio.sleep(0)
        await asyncio.sleep(0)  # 넘겨받은 차례가 시작되는 즉시(콜백 하나, 작업 하나) 판정이 바뀐다
        (row,) = follow_rows(env)
        assert env.runtime.store.executing_turn_of("mira", sid).id == row["id"]
        assert json.loads(rt_mod.dispatch_device("mira", sid, DEVICE_ARGS)) == UNAVAILABLE
        gate.open()
        await env.idle()


# -- 헤드 정산 --------------------------------------------------------------------------------------------------------
@async_test
async def test_head_is_told_like_any_reply_only_when_something_was_shown(hermes_home):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        env.runtime.store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (base,))
        head, finished, completed = env.runtime.head, [], []
        head.finished, head.completed = finished.append, completed.append
        env.fake.auto_turn(sid, Usage(1234), Complete(text="NO_REPLY"), after=base)
        await env.idle()
        assert finished == completed == []
        assert env.runtime.store.scalar("SELECT context_used FROM topic_sessions WHERE hermes_session_id = ?", (sid,)) == 1234
        gate = Gate()
        env.fake.auto_turn(sid, Wait(gate), Complete(text="결과"), after=base)
        row = await row_made(env)
        assert env.runtime.store.executing_turn_of("mira", sid).wake_id == "wake_1"
        gate.open()
        await env.idle()
        assert finished == [row["id"]] and completed == [tid]
        assert follow_rows(env)[0]["head_wake"] is None  # 깨우기 정산(`head_wake`로 찾는다)에 걸리지 않는다


@async_test
async def test_removed_member_and_previous_head_session_do_not_speak(hermes_home, monkeypatch):
    """새 질문을 받을 수 없는 직원과 세션은 스스로 이어서 답하지도 않는다."""
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        head = env.runtime.engine.head
        with monkeypatch.context() as patch:
            patch.setattr(head.mem, "protected", lambda key: key.startswith("session."))
            env.fake.auto_turn(sid, Approval(request_id="a", tool_name="terminal", command="x", offers=("once", "deny")),
                               Question(request_id="q"), Complete(text="이전 헤드"))
            await env.idle()  # 아무도 볼 수 없는 요청은 거절해 차례가 끝난다
        assert [c["choice"] for c in env.fake.calls_of("respond_approval")] == ["deny"]
        assert [c["answers"] for c in env.fake.calls_of("answer_question")] == [{}]
        project = env.runtime.store.one("SELECT project_id FROM topics WHERE id = ?", (tid,))["project_id"]
        env.runtime.store.run("DELETE FROM project_members WHERE project_id = ? AND profile = 'mira'", (project,))
        env.fake.auto_turn(sid, Complete(text="해제 뒤"))
        await env.idle()
        assert [m["text"] for m in await agent_replies(env, tid)] == ["첫 답"] and not follow_rows(env)


@async_test
async def test_payment_request_of_a_follow_up_opens_no_card_consent(hermes_home):
    async with make_env(hermes_home) as env:
        tid, _, sid = await answered(env)
        calls = []

        async def consent(*args):
            calls.append(args)

        env.runtime.engine.vault_consent = consent
        env.fake.auto_turn(sid, Approval(request_id="pay", tool_name="browser_vault", command="x", pattern_key="vault-payment",
                                         offers=("once", "deny")), Complete(text="끝"))
        pending = await pending_of(env, tid)
        assert not calls
        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "deny"}))
        await env.idle()


# -- 자동 차례의 대기와 원래 대화(계약 5절 `Pending.origin`) ----------------------------------------------------------------
HOURS = FOLLOW_UP_WATCH_HOURS * 3600


async def handed_over(env, project, text="맡긴 일", tid=None):
    """헤드가 넘긴 글을 mira가 끝낸 상태. (직원 주제 id, Hermes 세션 id, 기대하는 `origin`). `project`는 원래 대화의 프로젝트다."""
    origin_tid = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "헤드 대화"}), 201))["id"]
    if tid is None:
        tid, base, sid = await answered(env)
    else:
        base = (await send(env, tid, text, ["mira"]))["deliveries"][0]["id"]
        await env.idle()
        sid = env.fake.calls_of("run_turn")[-1]["session"]
    route = {"head_profile": "head", "origin_topic_id": origin_tid, "origin_message_id": f"msg_{origin_tid}", "new_topic": False}
    env.runtime.store.run("UPDATE messages SET head_route = ? WHERE id = (SELECT message_id FROM deliveries WHERE id = ?)",
                          (json.dumps(route), base))
    return tid, sid, {"topic_id": origin_tid, "project_id": project, "message_id": f"msg_{origin_tid}"}


async def origin_of(env, tid):
    """지금 하나 떠 있는 대기의 `origin`. 목록과 이벤트가 같은지 보고, 거절해 차례를 끝낸다."""
    pending = await pending_of(env, tid)
    event = stored_events(env, "approval.requested")[-1]["data"]["pending"]
    assert event == pending
    await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "deny"}))
    await env.idle()
    return pending.get("origin")


async def auto_origin(env, tid, sid, request_id="auto"):
    env.fake.auto_turn(sid, Approval(request_id=request_id), Complete(text="끝"))
    return await origin_of(env, tid)


@async_test
async def test_origin_of_a_follow_up_is_the_latest_handed_over_message(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, ("nova",))
        tid, sid, first = await handed_over(env, project)
        assert await auto_origin(env, tid, sid, "a1") == first
        # 사용자가 직접 쓴 글의 차례에는 없고, 그 뒤에 자동으로 이어진 차례에는 있다
        env.fake.script("mira", Approval(request_id="mine"), Complete(text="내 답"))
        await send(env, tid, "직접 쓴 글", ["mira"])
        assert await origin_of(env, tid) is None
        assert await auto_origin(env, tid, sid, "a2") == first
        _, _, second = await handed_over(env, project, "또 맡긴 일", tid)
        assert await auto_origin(env, tid, sid, "a3") == second != first


@async_test
async def test_origin_of_a_follow_up_needs_a_handed_over_message_within_the_window(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, ("nova",))
        plain, _, plain_sid = await answered(env)
        assert await auto_origin(env, plain, plain_sid, "none") is None  # 맡긴 글이 없다(다른 주제의 것도 아직 없다)
        tid, sid, origin = await handed_over(env, project)
        assert await auto_origin(env, plain, plain_sid, "other") is None  # 다른 세션의 맡긴 글은 쓰지 않는다
        env.clock.advance(HOURS)
        assert await auto_origin(env, tid, sid, "edge") == origin
        env.clock.advance(1)
        assert await auto_origin(env, tid, sid, "late") is None  # 바로 앞 전달이 맡긴 글이어도 같다
        await send(env, tid, "직접 쓴 글", ["mira"])
        await env.idle()
        assert await auto_origin(env, tid, sid, "late2") is None


@async_test
async def test_origin_of_a_follow_up_ignores_a_handed_over_message_still_waiting(hermes_home):
    """Hermes에서 차례를 기다리는 글은 아직 아무 작업도 시작하지 않았으므로 이 자동 차례의 원래 대화가 아니다."""
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, ("nova",))
        for handed in (False, True):  # 앞에 끝난 글이 사용자의 글일 때와 헤드가 맡긴 글일 때
            tid, sid, expected = await handed_over(env, project)
            if not handed:
                env.runtime.store.run("UPDATE messages SET head_route = NULL WHERE topic_id = ?", (tid,))
            gate = Gate()
            env.fake.script("mira", Wait(gate), Complete(text="맡긴 일 끝"))
            waiting = await send(env, tid, "새로 맡긴 일", ["mira"])
            route = {"head_profile": "head", "origin_topic_id": (await env.ok(await env.post(
                f"/projects/{project}/topics", {"title": "다른 헤드 대화"}), 201))["id"], "origin_message_id": "msg_other", "new_topic": False}
            env.runtime.store.run("UPDATE messages SET head_route = ? WHERE id = (SELECT message_id FROM deliveries WHERE id = ?)",
                                  (json.dumps(route), waiting["deliveries"][0]["id"]))
            env.fake.auto_turn(sid, Approval(request_id=f"auto{handed}"), Complete(text="끝"))
            pending = await pending_of(env, tid)
            assert pending.get("origin") == (expected if handed else None)
            await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "deny"}))
            gate.open()
            await env.idle()


@async_test
async def test_origin_of_a_follow_up_does_not_change_when_read_later(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, ("nova",))
        tid, sid, origin = await handed_over(env, project)
        env.fake.auto_turn(sid, Approval(request_id="auto"), Complete(text="끝"))
        assert (await pending_of(env, tid))["origin"] == origin
        env.clock.advance(HOURS * 2)
        assert await origin_of(env, tid) == origin


@pytest.mark.parametrize("gone", ["archived", "deleted"])
@async_test
async def test_origin_of_a_follow_up_is_dropped_with_its_topic(hermes_home, gone):
    """원래 주제가 없어지면 더 앞의 맡긴 글로 넘어가지 않고 직원 대화로 간다."""
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, ("nova",))
        tid, sid, _ = await handed_over(env, project)
        _, _, latest = await handed_over(env, project, "또 맡긴 일", tid)
        await env.ok(await env.post(f"/topics/{latest['topic_id']}/archive"))
        if gone == "deleted":
            await env.ok(await env.delete(f"/topics/{latest['topic_id']}"))
        assert await auto_origin(env, tid, sid) is None


@async_test
async def test_declined_request_is_logged_without_its_content(hermes_home, caplog):
    """보일 곳이 없어 거절한 요청은 종류와 직원 이름만 남긴다."""
    caplog.set_level("INFO", logger="hejo_app")
    async with make_env(hermes_home) as env:
        env.fake.bind_session("unknown", "mira")
        env.fake.auto_turn(
            "unknown", Approval(request_id="비밀요청", tool_name="비밀도구", command="비밀명령", description="비밀설명", pattern_key="비밀키"),
            Question(request_id="비밀질문", questions=[{"qid": "q1", "question": "비밀물음", "choices": ["비밀답"]}]), Complete(text="비밀글"))
        await wait_for(lambda: len(env.fake.calls_of("answer_question")) == 1)
        await env.idle()
        lines = [r.getMessage() for r in caplog.records if "거절했습니다" in r.getMessage()]
        assert len(lines) == 2 and all("mira" in line for line in lines)
        assert "approval" in lines[0] and "question" in lines[1]
        assert "비밀" not in caplog.text


@async_test
async def test_result_lost_to_an_error_is_logged_without_its_text(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        _, _, sid = await answered(env)
        env.fake.auto_turn(sid, Complete(text="", status="error", error="비밀 오류"))
        await env.idle()
        assert not follow_rows(env)
        assert "보일 내용 없이 오류로" in caplog.text and "비밀" not in caplog.text
