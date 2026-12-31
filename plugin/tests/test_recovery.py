"""플러그인이 꺼졌다 켜져도 끝나지 않은 전달은 닫지 않고 같은 번호로 이어 듣는다(계약 10절 **재시작과 전달**).

다시 시작은 같은 DB·가짜 Hermes로 실행 환경을 새로 만드는 것이다. 가짜 Hermes의 차례는 플러그인이 꺼진 동안에도 이어진다.
모든 시험은 같은 글·같은 직원의 새 실행이 한 번뿐인지 함께 본다(`run_counts`)."""

from __future__ import annotations

import asyncio
import sqlite3
import threading

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, ToolEnd, ToolStart, Wait
from harness import attached, async_test, make_env, new_topic, run_counts, settle, wait_for
from hejo_app.events import EventBus
from hejo_app.runner import HermesUnavailable
from seed import Seeder, contract_world
from stage6_util import agent_replies, delivery_state, ok_message, stored_events, wait_running


def delivery(env, delivery_id):
    return env.runtime.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))


async def shown(env, tid) -> list[tuple[str, str]]:
    return [(m["text"], m["state"]) for m in await agent_replies(env, tid)]


async def ask(env, tid, text, to="mira", **body) -> str:
    return (await ok_message(env, tid, text=text, to=[to], **body))["deliveries"][0]["id"]


def pending(env) -> list[dict]:
    return [dict(row) for row in env.runtime.store.all("SELECT * FROM pending ORDER BY seq")]


def never_received(fake, monkeypatch) -> None:
    """Hermes에 닿기 전에 꺼지게 한다: 보낸 접수가 끝내 도착하지 않는다."""
    async def lost(request):
        await asyncio.Event().wait()
        yield {}

    monkeypatch.setattr(fake, "run_turn", lost)


# -- 저장된 상태 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_shutdown_leaves_the_delivery_and_its_reply_as_they_are(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("하다가"), Wait(Gate()))
        mine = await ask(env, tid, "오래 걸리는 일")
        await wait_running(env, mine)
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE delivery_id = ?", (mine,)) == "하다가")
        await env.runtime.engine.shutdown()
        assert (delivery(env, mine)["state"], delivery(env, mine)["error_code"]) == ("running", None)
        assert await shown(env, tid) == [("하다가", "streaming")]
        assert fake.active_turns == 0  # 스트림은 닫았다


@async_test
async def test_restart_closes_the_cards_and_keeps_the_deliveries(hermes_home):
    """허락·질문 카드는 `timeout`으로 닫히고(Hermes가 아직 기다리면 다시 온다) 전달과 답은 진행 중으로 남는다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        contract_world(Seeder(env.runtime))
    fake.unavailable = True
    async with make_env(hermes_home, fake=fake) as env:
        store = env.runtime.store
        assert store.scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'running'") == 3
        assert store.scalar("SELECT state FROM messages WHERE id = 'msg_example_6'") == "streaming"
        assert {row["id"]: row["resolved_by"] for row in pending(env)} == {
            "pnd_example_1": "timeout", "pnd_example_2": "timeout", "pnd_example_3": "user"}
        kinds = [e["type"] for e in stored_events(env) if e["seq"] > 105]
        assert "approval.resolved" in kinds and "question.resolved" in kinds and "message.completed" not in kinds


# -- 이어 듣기 -----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("ended", [False, True], ids=["running", "ended while off"])
@async_test
async def test_answer_is_completed_in_the_same_reply_after_a_restart(hermes_home, monkeypatch, ended):
    fake, gate, sent, emit = FakeHermes.with_team(), Gate(), [], EventBus.emit
    monkeypatch.setattr(EventBus, "emit", lambda bus, kind, data, **more: (sent.append(kind), emit(bus, kind, data, **more))[1])
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("앞"), ToolStart("t1", "terminal"), Wait(gate), ToolEnd("t1", "terminal"),
                    ToolStart("t2", "web_search"), ToolEnd("t2", "web_search"), Delta("뒤"), Complete())
        mine = await ask(env, tid, "오래 걸리는 일")
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities") == 1)
    assert "message.delta" in sent
    sent.clear()
    if ended:
        gate.open()
        await settle(env)
    async with make_env(hermes_home, fake=fake) as env:
        if not ended:
            await wait_for(lambda: len(fake.calls_of("resume_turn")) == 1)
            assert await shown(env, tid) == [("앞", "streaming")]
            gate.open()
        await env.idle()
        assert await shown(env, tid) == [("앞뒤", "completed")]
        assert delivery(env, mine)["state"] == "done" and run_counts(env) == [1]
        # 새 답 메시지도 글 조각도 없이 한 번에 바뀐다. 활동은 계속 나온다
        assert not {"message.created", "message.delta"} & set(sent) and sent.count("message.completed") == 1
        assert ended or "message.activity" in sent


@async_test
async def test_answer_survives_three_restarts(hermes_home):
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("앞"), Wait(gate), Complete(text="앞뒤"))
        mine = await ask(env, tid, "오래 걸리는 일")
        await wait_running(env, mine)
    for heard in (1, 2, 3):
        async with make_env(hermes_home, fake=fake) as env:
            await wait_for(lambda: len(fake.calls_of("resume_turn")) == heard)
            assert delivery_state(env, mine) == "running"
            if heard == 3:
                gate.open()
                await env.idle()
                assert await shown(env, tid) == [("앞뒤", "completed")] and run_counts(env) == [1]


@async_test
async def test_answer_without_a_final_text_keeps_what_was_heard_before_the_restart(hermes_home):
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("앞"), Wait(gate), Complete(text="", status="error", error="한도 초과"))
        mine = await ask(env, tid, "오래 걸리는 일")
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE delivery_id = ?", (mine,)) == "앞")
    gate.open()
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert await shown(env, tid) == [("앞", "failed")]
        assert (delivery(env, mine)["error_code"], delivery(env, mine)["error_message"]) == ("hermes_error", "한도 초과")


@async_test
async def test_waiting_messages_keep_their_order_and_run_once(hermes_home):
    """돌던 글을 먼저 잇고, 줄 선 글은 그 뒤에 보낸 순서대로 처음 보낸다."""
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(gate), Complete(text="하나"))
        await wait_running(env, await ask(env, tid, "첫째"))
        waiting = [await ask(env, tid, text) for text in ("둘째", "셋째")]
        assert [delivery_state(env, d) for d in waiting] == ["queued", "queued"]
    async with make_env(hermes_home, fake=fake) as env:
        await wait_for(lambda: len(fake.calls_of("resume_turn")) == 1)
        assert [delivery_state(env, d) for d in waiting] == ["queued", "queued"]
        gate.open()
        await env.idle()
        assert await shown(env, tid) == [("하나", "completed"), ("mira의 답: 둘째\n\n셋째", "completed")]
        assert [c["text"] for c in fake.calls_of("run_turn")] == ["첫째", "둘째\n\n셋째"] and run_counts(env) == [1, 1]


@pytest.mark.parametrize("opened", [True, False], ids=["session opened", "no session yet"])
@async_test
async def test_message_hermes_never_received_is_sent_after_the_restart(hermes_home, monkeypatch, opened):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        with monkeypatch.context() as patch:
            never_received(fake, patch)
            mine = await ask(env, tid, "닿지 못한 글")
            await wait_for(lambda: env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions") is not None)
            await settle(env)
            await env.runtime.engine.shutdown()
        if not opened:
            env.runtime.store.run("UPDATE topic_sessions SET hermes_session_id = NULL")
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert await shown(env, tid) == [("mira의 답: 닿지 못한 글", "completed")]
        assert [c["delivery_id"] for c in fake.calls_of("run_turn")] == [mine] and run_counts(env) == [1]


@async_test
async def test_answers_wait_for_a_gateway_that_starts_late(hermes_home):
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(gate), Complete(text="하나"))
        await wait_running(env, await ask(env, tid, "첫째"))
        await ask(env, tid, "둘째")
    fake.unavailable = True
    gate.open()
    async with make_env(hermes_home, fake=fake) as env:
        await ask(env, tid, "켜기 전에 보낸 글")
        await settle(env)
        assert [m["state"] for m in await agent_replies(env, tid)] == ["streaming"]
        fake.unavailable = False
        await env.idle()
        assert [text for text, _ in await shown(env, tid)] == ["하나", "mira의 답: 둘째\n\n켜기 전에 보낸 글"]
        assert run_counts(env) == [1, 1]


@async_test
async def test_request_waiting_for_the_user_is_asked_again(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Approval("req_1"), Question("req_2"), Complete(text="지웠어요"))
        mine = await ask(env, tid, "지워 줘")
        await wait_for(lambda: len(pending(env)) == 1)
    async with make_env(hermes_home, fake=fake) as env:
        await wait_for(lambda: len(pending(env)) == 2)
        old, new = pending(env)
        assert (old["state"], old["resolved_by"], new["state"], new["hermes_request_id"]) == ("resolved", "timeout", "pending", "req_1")
        assert not fake.calls_of("respond_approval")  # 닫은 카드가 Hermes에 거절로 가지 않는다
        await env.ok(await env.post(f"/pending/{new['id']}/respond", {"choice": "allow_once"}))
        await wait_for(lambda: len(pending(env)) == 3)
        await env.ok(await env.post(f"/pending/{pending(env)[-1]['id']}/respond", {"answers": {"q1": "월별"}}))
        await env.idle()
        assert await shown(env, tid) == [("지웠어요", "completed")]
        assert delivery(env, mine)["state"] == "done" and run_counts(env) == [1]
        assert [c["choice"] for c in fake.calls_of("respond_approval")] == ["once"]
        assert env.runtime.head.mem.reply_of(mine).timed_out == 0  # 다시 물어 답한 것은 '답하지 않음'이 아니다


@async_test
async def test_other_agents_answer_is_not_marked_as_seen_by_the_resumed_one(hermes_home):
    """둘에게 보낸 글에서 하나가 먼저 끝난 뒤 다시 시작했다: 이어 들은 직원은 그 답을 받은 적이 없으므로 다음 글에 붙는다."""
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        fake.script("mira", Wait(gate), Complete(text="늦은 답"))
        fake.script("atlas", Complete(text="먼저 끝난 답"))
        sent = await ok_message(env, tid, text="둘이서", to=["atlas", "mira"])
        await wait_for(lambda: [delivery_state(env, d["id"]) for d in sent["deliveries"]] == ["done", "running"])
        await wait_for(lambda: len(fake.calls_of("run_turn")) == 2)
        assert [(r["author_profile"], r["text"]) for r in await agent_replies(env, tid)] == [("atlas", "먼저 끝난 답"), ("mira", "")]
    gate.open()
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert run_counts(env) == [1, 1]
        await ask(env, tid, "이어서")
        await env.idle()
        assert "먼저 끝난 답" in attached(fake.calls_of("run_turn")[-1]["context_block"])


# -- 중단 ----------------------------------------------------------------------------------------------------------------
@async_test
async def test_answer_stopped_after_a_restart_stays_stopped(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("하다가"), Wait(Gate()))
        mine = await ask(env, tid, "오래 걸리는 일")
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE delivery_id = ?", (mine,)) == "하다가")
    async with make_env(hermes_home, fake=fake) as env:
        await wait_for(lambda: len(fake.calls_of("resume_turn")) == 1)
        assert (await env.ok(await env.post(f"/topics/{tid}/interrupt", {})))["interrupted"] == [mine]
        await env.idle()
        assert await shown(env, tid) == [("하다가", "cancelled")] and len(fake.calls_of("interrupt")) == 1
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert await shown(env, tid) == [("하다가", "cancelled")]
        assert len(fake.calls_of("resume_turn")) == 1 and run_counts(env) == [1]


@pytest.mark.parametrize("restarted", [True, False])
@async_test
async def test_stop_without_a_connection_closes_the_screen_and_frees_the_next_message(hermes_home, restarted):
    """Hermes에 닿지 않는 동안 멈추면 화면에서만 닫고, 기다리던 작업이 다음 글을 막지 않는다."""
    fake = FakeHermes.with_team()

    async def stop(env):
        fake.unavailable = True
        reply = await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        assert reply["interrupted"] == [mine]
        row = delivery(env, mine)
        assert (row["state"], row["error_code"], row["error_message"]) == (
            "failed", "interrupted", "Hermes에 연결되지 않아 화면에서만 멈췄습니다.")
        assert await shown(env, tid) == [("하다가", "cancelled")]
        await env.idle()  # 이 전달의 작업이 남지 않았다
        fake.unavailable = False
        await ask(env, tid, "다음 글")
        await env.idle()
        assert await shown(env, tid) == [("하다가", "cancelled"), ("mira의 답: 다음 글", "completed")]
        assert run_counts(env) == [1, 1]

    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("하다가"), Wait(Gate()))
        mine = await ask(env, tid, "오래 걸리는 일")
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE delivery_id = ?", (mine,)) == "하다가")
        if not restarted:
            await stop(env)
    if restarted:
        fake.unavailable = True
        async with make_env(hermes_home, fake=fake) as env:
            await stop(env)


# -- 끼워 넣은 글 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_steer_that_was_not_sent_becomes_an_ordinary_message(hermes_home, monkeypatch):
    """앞 답의 차례가 시작되기를 기다리던 끼워 넣기는 다시 시작하면 그 답 뒤에 보낸다."""
    fake, opening = FakeHermes.with_team(), threading.Event()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        with monkeypatch.context() as patch:
            patch.setattr(fake, "open_session", lambda *a, **k: opening.wait(5))
            first = await ask(env, tid, "첫째")
            await wait_for(lambda: delivery_state(env, first) == "running")
            steered = await ask(env, tid, "이것도", mode="steer")
            assert (delivery(env, steered)["steer_of"], delivery(env, steered)["started_at"]) == (first, None)
            await env.runtime.engine.shutdown()
            opening.set()
    async with make_env(hermes_home, fake=fake) as env:
        assert (delivery(env, steered)["state"], delivery(env, steered)["steer_of"]) == ("queued", first)  # 자기 차례가 시작될 때까지 앞 답과의 연결이 남는다
        await env.idle()
        assert await shown(env, tid) == [("mira의 답: 첫째", "completed"), ("mira의 답: 이것도", "completed")]
        assert not fake.calls_of("steer") and run_counts(env) == [1, 1]


@pytest.mark.parametrize("cut", ["sending", "closing", "old_reply"])
@async_test
async def test_unconfirmed_steer_never_inherits_success_after_restart(hermes_home, monkeypatch, cut):
    """발송 직전·연결 오류 처리 중 종료와, 이미 별도 말풍선이 남은 DB. 앞 답과 별개로 실패하고 자동 재전송하지 않는다."""
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(gate), Complete(text="첫 답"))
        first = await ask(env, tid, "첫째")
        await wait_running(env, first)
        engine = env.runtime.engine
        stopped = threading.Event()

        def cut_before_rpc(session, text, files, sending):
            if cut != "old_reply":
                sending()
            stopped.set()
            raise asyncio.CancelledError

        def cut_before_finish(*args, **kwargs):
            stopped.set()
            raise asyncio.CancelledError

        with monkeypatch.context() as patch:
            if cut == "closing":
                fake.steer_error = HermesUnavailable("끊김")
                patch.setattr(engine, "_finish", cut_before_finish)
            else:
                patch.setattr(fake, "steer", cut_before_rpc)
            steered = await ask(env, tid, "이것도", mode="steer")
            await wait_for(stopped.is_set)
            await engine.shutdown()
        if cut == "old_reply":
            engine._open_reply(delivery(env, steered))  # 예전 실패 처리 도중 남은 별도 답
        else:
            assert delivery(env, steered)["reply_message_id"] == delivery(env, first)["reply_message_id"]
    gate.open()
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        row = delivery(env, steered)
        assert (row["state"], row["error_code"], row["steer_of"]) == ("failed", "hermes_unavailable", first)
        assert delivery_state(env, first) == "done"
        # 먼저 접수 불명이 표시되고, 이어 듣던 첫 답은 그 뒤에 본문이 도착한다.
        assert [(m["delivery_id"], m["state"]) for m in await agent_replies(env, tid)] == [(steered, "failed"), (first, "completed")]
        assert not fake.calls_of("steer") and run_counts(env) == [1]


@pytest.mark.parametrize("failure", ["before_send", "still_locked", "after_acceptance"])
@async_test
async def test_steer_receipt_write_failure_does_not_lose_the_outcome(hermes_home, monkeypatch, failure):
    after = failure == "after_acceptance"
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(gate), Complete(text="첫 답"))
        first = await ask(env, tid, "첫째")
        await wait_running(env, first)
        store, steer = env.runtime.store, fake.steer
        run = store.run
        failed, release = threading.Event(), threading.Event()

        def broken(sql, params=()):
            if (not failed.is_set() and params and str(params[-1]).startswith("steer_receipt.")
                    and ("'accepted'" if after else "'sending'") in sql):
                failed.set()
                raise sqlite3.OperationalError("쓰기 실패")
            if failure == "still_locked" and failed.is_set() and sql.startswith("INSERT INTO messages"):
                raise sqlite3.OperationalError("잠김")
            return run(sql, params)

        def delayed(*args):
            steer(*args)
            assert release.wait(10)

        monkeypatch.setattr(store, "run", broken)
        monkeypatch.setattr(fake, "steer", delayed)
        second = await ask(env, tid, "둘째", mode="steer")
        await wait_for(lambda: fake.calls_of("steer") if after else failed.is_set())
        if failure == "still_locked":
            await wait_for(lambda: second not in env.runtime.engine._steer_pending)
            monkeypatch.setattr(store, "run", run)
        gate.open()
        await wait_for(lambda: delivery_state(env, first) == "done")
        release.set()
        await env.idle()
        assert failed.is_set() and len(fake.calls_of("steer")) == int(after)
        assert delivery_state(env, second) == ("done" if after else "failed")
        assert delivery(env, second)["steer_of"] == first and run_counts(env) == [1]
        assert not store.scalar("SELECT 1 FROM messages WHERE state='streaming'")


@async_test
async def test_restart_during_interrupt_never_sends_waiting_steer(hermes_home, monkeypatch):
    """중단한 앞 답은 닫혔지만 아직 파일 준비 중인 글을 닫기 전에 꺼졌다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(Gate()), Complete())
        first = await ask(env, tid, "첫째")
        await wait_running(env, first)
        monkeypatch.setattr(env.runtime.engine, "_run_steer", lambda _: asyncio.Event().wait())
        monkeypatch.setattr(env.runtime.engine, "_close_steered", lambda *args: None)
        steered = await ask(env, tid, "이것도", mode="steer")
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        assert delivery(env, first)["error_code"] == "interrupted" and delivery_state(env, steered) == "running"
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert delivery(env, steered)["error_code"] == "interrupted"
        assert not fake.calls_of("steer") and run_counts(env) == [1]


@async_test
async def test_steer_that_was_sent_ends_with_the_resumed_answer(hermes_home):
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(gate), Complete(text="둘 다 반영"))
        first = await ask(env, tid, "첫째")
        await wait_running(env, first)
        steered = await ask(env, tid, "이것도", mode="steer")
        await wait_for(lambda: len(fake.calls_of("steer")) == 1)
        assert delivery(env, steered)["started_at"] is not None
    gate.open()
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert await shown(env, tid) == [("둘 다 반영", "completed")]
        assert [delivery_state(env, d) for d in (first, steered)] == ["done", "done"]
        assert len(fake.calls_of("steer")) == 1 and run_counts(env) == [1]


@async_test
async def test_steer_left_behind_by_a_finished_answer_is_closed_with_it(hermes_home):
    """앞 답을 닫은 바로 뒤에 꺼졌다."""
    fake, gate = FakeHermes.with_team(), Gate()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Wait(gate), Complete(text="둘 다 반영"))
        first = await ask(env, tid, "첫째")
        await wait_running(env, first)
        steered = await ask(env, tid, "이것도", mode="steer")
        await wait_for(lambda: len(fake.calls_of("steer")) == 1)
        await settle(env)
        env.runtime.engine._close_steered = lambda *a, **k: None
        gate.open()
        await env.idle()
        assert [delivery_state(env, d) for d in (first, steered)] == ["done", "running"]
    async with make_env(hermes_home, fake=fake) as env:
        assert delivery_state(env, steered) == "done"
        await env.idle()
        assert await shown(env, tid) == [("둘 다 반영", "completed")]
        assert not fake.calls_of("resume_turn") and run_counts(env) == [1]
