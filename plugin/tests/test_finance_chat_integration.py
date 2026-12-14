"""금융 대화의 담당자 전환과 재시도, 처리 중 취소를 HTTP 경계에서 확인한다."""

import asyncio
import threading
from contextlib import closing, contextmanager

import pytest

from harness import async_test, make_env
from hejo_app import finance_chat_runner
from hejo_app import finance_chat
from hejo_app.store import Store
from test_finance_integration import command, select


ASK = dict(action="chat_ask", revision="1", request_id="demo-ask",
           month="2026-01", text="이번 달 예산은?")


async def invalid(env, **body):
    response = await env.post("/finance", body)
    assert response.status_code == 400
    assert response.json()["error"]["code"] == "invalid_request"


@async_test
async def test_topics_survive_completion_switch_and_restart(hermes_home):
    async with make_env(hermes_home) as env:
        await command(env, "chat_assign", revision="0", profile="nova")
        first, = await command(env, "chat_topics", revision="1")
        topic = first["topic_id"]
        await command(env, **ASK, topic_id=topic)
        messages = select(await command(env, "chat_state"), "chat_message")
        await command(env, "chat_complete", revision="1", topic_id=topic)
        await invalid(env, **dict(ASK, revision="2", topic_id=topic, request_id="closed"))
        await command(env, "chat_new", revision="2")
        rows = await command(env, "chat_topics", revision="3")
        assert len(rows) == 2
        assert [r["topic_id"] for r in rows if r["completed"] == "true"] == [topic]
        await invalid(env, **dict(ASK, revision="3", topic_id=topic))
        await command(env, "chat_select", revision="3", topic_id=topic)
    async with make_env(hermes_home) as env:
        assert select(await command(env, "chat_state"), "chat_message") == messages
        await command(env, "chat_reopen", revision="4", topic_id=topic)
        await command(env, "chat_assign", revision="5", profile="mira")
        assert all(r["topic_id"] != topic for r in await command(env, "chat_topics", revision="6"))
        await invalid(env, action="chat_select", revision="6", topic_id=topic)
        await command(env, "chat_assign", revision="6", profile="nova")
        assert select(await command(env, "chat_state"), "chat_message") == messages


@pytest.mark.parametrize("first", ["cancel", "confirm", "both"])
@async_test
async def test_concurrent_proposal_resolution(hermes_home, monkeypatch, first):
    """두 연결을 쓰고 쓰기 잠금 획득 순서만 제어한다."""
    async with make_env(hermes_home) as env:
        await command(env, "budget", month="2026-01", amount="350000")
        await command(env, "chat_assign", revision="0", profile="nova")
        topic, = await command(env, "chat_topics", revision="1")
        key = dict(topic_id=topic["topic_id"], revision="1", request_id="coffee")
        preview, = await command(env, "chat_entry_preview", **key, month="2026-01", text="커피 4,500원 기록해 줘")
        assert preview["amount"] == "4500" and preview["direction"] == "expense"
        assert not select(await command(env, "snapshot"), "transaction")
        confirm = dict(key, action="chat_entry_confirm", digest=preview["digest"], confirm="true")
        cancel = dict(key, action="chat_entry_cancel", digest=preview["digest"])
        main = env.runtime.store
        barrier = threading.Barrier(2, timeout=10)
        locked = threading.Event()
        contender = threading.Event()
        original = finance_chat.state_for

        with closing(Store(main.path, main.clock)) as second:
            @contextmanager
            def synchronized(store, **options):
                if options.get("read_only"):
                    with original(store, **options) as state:
                        yield state
                    return
                barrier.wait()
                if store is second:
                    assert locked.wait(10)
                    contender.set()
                with original(store, **options) as state:
                    if store is main:
                        locked.set()
                        assert contender.wait(10)
                    yield state

            def submit(store, body):
                try:
                    return asyncio.run(finance_chat.command(store, env.fake, body))
                except ValueError:
                    return None

            with monkeypatch.context() as patch:
                patch.setattr(finance_chat, "state_for", synchronized)
                a, b = await asyncio.gather(
                    asyncio.to_thread(submit, main, cancel if first == "cancel" else confirm),
                    asyncio.to_thread(submit, second, cancel if first == "confirm" else confirm))
        if first == "cancel":
            assert a == [] and b is None
        else:
            assert a[0]["type"] == "chat_entry_result"
            if first == "both":
                assert a == b
        assert not env.fake.sessions
    async with make_env(hermes_home) as env:
        if first != "cancel":
            assert await command(env, **confirm) == a
        rows = await command(env, "snapshot", month="2026-01")
        transactions = select(rows, "transaction")
        assert len(transactions) == (0 if first == "cancel" else 1)
        if transactions:
            assert transactions[0]["id"] == a[0]["transaction_id"]
        summary, = select(rows, "summary")
        assert int(summary["budget"]) - int(summary["total"]) == (350000 if first == "cancel" else 345500)


@async_test
async def test_assignment_is_separate_from_reporting_and_scopes_history(hermes_home):
    async with make_env(hermes_home) as env:
        await command(env, "configure", profile="nova")
        status, *agents = await command(env, "chat_state")
        assert status == dict(type="chat_state", profile="", revision="0", consent="false", engine="local")
        assert all(row["type"] == "chat_agent" for row in agents)
        assert dict(type="chat_agent", profile="nova", name="Nova") in agents
        await invalid(env, **dict(ASK, revision="0"))
        await invalid(env, action="chat_assign", revision="0", profile="missing")
        assert await command(env, "chat_assign", revision="0", profile="nova") == []
        assert await command(env, **ASK) == []
        assert len(select(await command(env, "chat_state"), "chat_message")) == 2
        assert await command(env, "chat_assign", revision="1", profile="mira") == []
        assert await command(env, "chat_state") == [dict(status, profile="mira", revision="2"), *agents]
        await invalid(env, **ASK)
        assert await command(env, **dict(ASK, revision="2")) == []
        assert await command(env, "chat_new", revision="2") == []
        assert await command(env, "chat_state") == [dict(status, profile="mira", revision="3"), *agents]
        assert await command(env, "chat_assign", revision="3", profile="") == []
        assert await command(env, "chat_state") == [dict(status, revision="4"), *agents]
        await invalid(env, **dict(ASK, revision="4"))


@async_test
async def test_concurrent_retry_restart_and_stop_after_commit(hermes_home):
    async with make_env(hermes_home) as env:
        await command(env, "budget", month="2026-01", amount="75300")
        await command(env, "chat_assign", revision="0", profile="nova")
        assert await asyncio.gather(command(env, **ASK), command(env, **ASK)) == [[], []]
        rows = await command(env, "chat_state")
        user, assistant = select(rows, "chat_message")
        assert user["role"] == "user" and user["text"] == ASK["text"]
        assert assistant["role"] == "assistant" and "75,300원" in assistant["text"]
        assert user["month"] == assistant["month"] == ASK["month"]
        assert user["id"] != assistant["id"]

    async with make_env(hermes_home) as env:
        assert await command(env, **ASK) == []
        await invalid(env, **dict(ASK, text="카드 실적은?"))
        await invalid(env, **dict(ASK, month="2026-02"))
        assert await command(env, "chat_stop", revision="1", request_id=ASK["request_id"]) == []
        assert await command(env, "chat_state") == rows


@pytest.mark.parametrize("change", [
    dict(action="chat_stop", request_id=ASK["request_id"]),
    dict(action="chat_assign", profile="mira"),
    dict(action="chat_assign", profile=""),
    dict(action="chat_new"),
    dict(action="chat_consent", consent="false"),
])
@async_test
async def test_delayed_answer_cannot_commit_after_change(hermes_home, monkeypatch, change):
    started, release = asyncio.Event(), asyncio.Event()
    answer = finance_chat_runner.answer

    async def delayed(question, facts):
        started.set()
        await release.wait()
        return await answer(question, facts)

    async with make_env(hermes_home) as env:
        await command(env, "chat_assign", revision="0", profile="nova")
        monkeypatch.setattr(finance_chat_runner, "answer", delayed)
        pending = asyncio.create_task(env.post("/finance", ASK))
        try:
            await asyncio.wait_for(started.wait(), 5)
            assert await asyncio.wait_for(command(env, revision="1", **change), 5) == []
        finally:
            release.set()
            response = await asyncio.wait_for(pending, 5)
        if change["action"] == "chat_stop":
            assert response.status_code == 200 and response.json() == {"rows": []}
            assert await command(env, **ASK) == []
        else:
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        rows = await command(env, "chat_state")
        assert not select(rows, "chat_message")
        assert rows[0]["consent"] == "false"
        assert rows[0]["profile"] == change.get("profile", "nova")
