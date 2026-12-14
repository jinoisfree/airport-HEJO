"""금융 대화가 원장 쓰기나 일반 직원 대화 및 도구 호출로 이어지지 않는지 확인한다."""

import socket
import subprocess

import pytest

from harness import async_test, make_env, messages, new_topic, send
from test_finance_chat_integration import ASK, invalid
from test_finance_integration import command, select


@async_test
async def test_entry_confirmation_is_bound_to_topic_and_local_preview(hermes_home, monkeypatch):
    def forbidden(*args, **kwargs):
        pytest.fail("거래 제안 중 외부 호출")

    async with make_env(hermes_home) as env:
        await command(env, "chat_assign", revision="0", profile="nova")
        topic, = await command(env, "chat_topics", revision="1")
        key = dict(revision="1", topic_id=topic["topic_id"], request_id="expense-1")
        question = dict(key, month="2026-01", text="커피 4,500원 기록해 줘")
        monkeypatch.setattr(socket.socket, "connect", forbidden)
        monkeypatch.setattr(subprocess, "Popen", forbidden)
        before = await command(env, "snapshot")
        preview, = await command(env, "chat_entry_preview", **question)
        confirm = dict(key, action="chat_entry_confirm", digest=preview["digest"], confirm="true")
        for extra in (dict(amount="1"), dict(confirm="false"), dict(consent="true"),
                      dict(digest="0" * 64), dict(request_id="different"), dict(topic_id="other")):
            await invalid(env, **dict(confirm, **extra))
        await invalid(env, action="chat_analyze", **question, digest=preview["digest"], consent="true")
        await command(env, "chat_new", revision="1")
        await invalid(env, **confirm)
        await command(env, "chat_select", revision="2", topic_id=topic["topic_id"])
        await invalid(env, **dict(confirm, revision="3"))
        assert await command(env, "snapshot") == before
        assert not env.fake.sessions


@async_test
async def test_forbidden_requests_do_not_change_ledger_or_invoke_tools(hermes_home, monkeypatch):
    def forbidden(*args, **kwargs):
        pytest.fail("금융 대화에서 외부 연결 또는 프로세스 실행")

    async with make_env(hermes_home) as env:
        await command(env, "budget", month="2026-01", amount="75300")
        before = await command(env, "snapshot")
        env.fake.profile_toolsets["nova"] = {"terminal"}
        env.fake.calls.clear()
        monkeypatch.setattr(socket.socket, "connect", forbidden)
        monkeypatch.setattr(subprocess, "Popen", forbidden)
        await command(env, "chat_assign", revision="0", profile="nova")
        await invalid(env, action="chat_consent", revision="1", consent="true")
        for extra in (dict(attachment="demo"), dict(tool="terminal"), dict(profile="mira"),
                      dict(text="예산 변경"), dict(text="지출 내역을 다른 직원에게 보내"),
                      dict(text="예산 도 구 실 행"), dict(text="월급 이체"), dict(text="은행 접속 후 잔액")):
            await invalid(env, **dict(ASK, **extra))
        assert not select(await command(env, "chat_state"), "chat_message")
        assert await command(env, **ASK) == []
        assert await command(env, "snapshot") == before
        assert not env.fake.calls
        assert not env.fake.sessions


@async_test
async def test_same_profile_cannot_mix_finance_and_general_chat(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        general = "구름별 회의 일정"
        await send(env, topic, general, ["mira"])
        await env.idle()
        assert env.fake.calls_of("run_turn")
        env.fake.calls.clear()
        store = env.runtime.store
        tables = ("projects", "topics", "topic_sessions", "messages", "events", "attachments")
        before = {table: store.all(f"SELECT * FROM {table}") for table in tables}
        await command(env, "budget", month="2026-01", amount="75300")
        await command(env, "chat_assign", revision="0", profile="mira")
        await command(env, **ASK)
        rows = await command(env, "chat_state")
        assert general not in str(rows)
        user, assistant = select(rows, "chat_message")
        assert user["text"] == ASK["text"] and "75,300원" in assistant["text"]
        assert not env.fake.calls
        for table in tables:
            assert store.all(f"SELECT * FROM {table}") == before[table]
        await send(env, topic, "회의 이어가기", ["mira"])
        await env.idle()
        assert env.fake.calls_of("run_turn")
        history = await messages(env, topic)
        for private in (ASK["text"], "75,300원"):
            assert private not in str(history) and private not in str(env.fake.calls)
            assert private not in caplog.text
        assert await command(env, "chat_state") == rows


@async_test
async def test_removed_profile_loses_read_and_write_access(hermes_home):
    async with make_env(hermes_home) as env:
        await command(env, "chat_assign", revision="0", profile="nova")
        await command(env, **ASK)
        assert len(select(await command(env, "chat_state"), "chat_message")) == 2
        del env.fake.profiles["nova"]
        rows = await command(env, "chat_state")
        assert not select(rows, "chat_message")
        assert all(row["profile"] != "nova" for row in select(rows, "chat_agent"))
        await invalid(env, **dict(ASK, request_id="another"))
