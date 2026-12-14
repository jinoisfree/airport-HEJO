"""AT08. 미리보기는 읽기 전용이고 첫 확인·취소만 효력이 있다."""

import asyncio
import re
import secrets
import socket
from copy import deepcopy
from datetime import datetime, timedelta

import pytest

from hejo_app import finance_ai, finance_chat_commands as commands
from hejo_app.finance_chat_context import build
from hejo_app.finance_chat_runner import answer


NOW = datetime.fromisoformat("2026-05-31T15:00:00+00:00")
SCOPE = dict(request_id="entry-a", revision="2", topic_id="current")
PREVIEW = dict(SCOPE, action="chat_entry_preview", month="2026-06", text="커피 4,500원 기록해 줘")


@pytest.fixture
def state():
    return dict(ledger_version=0, finance_topics=dict(ledger_id=secrets.token_hex(16)),
                finance_chat=dict(profile="nova"), budgets={"2026-06": "350000"},
                accounts=[], movements=[], transactions=[], rules={})


def _confirm(state):
    row, = commands.command(state, PREVIEW, NOW)
    return dict(SCOPE, action="chat_entry_confirm", digest=row["digest"], confirm="true")


def _balance(state):
    question = "남은 예산 알려줘"
    return asyncio.run(answer(question, build(state, "2026-06", question)))


def test_confirm_twice(state, monkeypatch):
    monkeypatch.setattr(socket.socket, "connect", lambda *_: pytest.fail("unexpected connection"))
    before = deepcopy(state)
    assert "잔액 350,000원" in _balance(state)
    confirm = _confirm(state)
    assert re.fullmatch("[0-9a-f]{64}", confirm["digest"])
    assert commands.command(state, PREVIEW, NOW) == [dict(
        type="chat_entry_preview", amount="4500", currency="KRW", date="2026-06-01",
        merchant="커피", category="식비", direction="expense", digest=confirm["digest"])]
    assert state == before
    result = commands.command(state, confirm, NOW + timedelta(seconds=299))
    assert "잔액 345,500원" in _balance(state)
    monkeypatch.setattr(commands, "_KEY", secrets.token_bytes(32))
    state["ledger_version"] += 1
    assert commands.command(state, confirm, NOW + timedelta(days=1)) == result
    transaction, = state["transactions"]
    assert result == [dict(type="chat_entry_result", transaction_id=transaction["id"])]
    assert PREVIEW["text"] not in str(state)
    with pytest.raises(ValueError):
        commands.command(state, dict(confirm, digest="0" * 64), NOW)


@pytest.mark.parametrize("cancel_first", [True, False])
def test_cancel_confirm_order(state, cancel_first):
    confirm = _confirm(state)
    cancel = dict(SCOPE, action="chat_entry_cancel", digest=confirm["digest"])
    first, second = (cancel, confirm) if cancel_first else (confirm, cancel)
    commands.command(state, first, NOW)
    with pytest.raises(ValueError):
        commands.command(state, second, NOW)
    assert len(state["transactions"]) == (0 if cancel_first else 1)


@pytest.mark.parametrize("text", [
    "커피 4500원", "커피 4500원 2000원 추가", "커피 4,50원 추가", "커피 0원 기록",
    "커피 -4500원 기록", "커피 4.5원 기록", "커피 4500달러 추가", "커피 4500원 삭제",
    "커피 4500원 송금해줘", "월급 4500원 추가", "커피 약 4500원 기록해", "어제 4500원 기록",
    "2026-05-31 커피 4500원 기록", "2026-06-02 커피 4500원 추가", "커피 4500원 추가하지마",
])
def test_ambiguous_or_unsupported(state, text):
    with pytest.raises(ValueError):
        commands.command(state, dict(PREVIEW, text=text), NOW)
    assert not state["transactions"]


def test_wrong_scope_and_external_digest(state):
    confirm = _confirm(state)
    external = finance_ai._digest(PREVIEW, dict(profile="nova", provider="dummy", model="demo"), "{}", 1)
    for change in (dict(topic_id="other"), dict(request_id="other"), dict(revision="3"),
                   dict(digest=external), dict(confirm="false")):
        with pytest.raises(ValueError):
            commands.command(state, dict(confirm, **change), NOW)
    with pytest.raises(ValueError):
        commands.command(state, dict(PREVIEW, text="커피 9000원 추가"), NOW)
    state["finance_chat"]["profile"] = "other"
    with pytest.raises(ValueError):
        commands.command(state, confirm, NOW)
    assert not state["transactions"]


def test_idle_proposal_is_discarded(state, monkeypatch):
    from unittest.mock import Mock

    timer = Mock()
    monkeypatch.setattr(commands, "Timer", timer)
    monkeypatch.setattr(commands, "_TIMER", None)
    monkeypatch.setattr(commands, "_PENDING", {})
    clock = Mock()
    monkeypatch.setattr(commands, "time", clock)
    clock.monotonic.return_value = 1
    confirm = _confirm(state)
    delay, expire = timer.call_args.args
    assert delay == 300
    timer.return_value.start.assert_called_once()
    clock.monotonic.return_value = 301
    expire()
    assert not commands._PENDING
    with pytest.raises(ValueError):
        commands.command(state, confirm, NOW)


@pytest.mark.parametrize("cause", ["expiry", "restart", "ledger", "tamper"])
def test_stale_proposal(state, monkeypatch, cause):
    confirm = _confirm(state)
    now = NOW
    if cause == "expiry":
        now += timedelta(minutes=5)
    elif cause == "restart":
        monkeypatch.setattr(commands, "_KEY", secrets.token_bytes(32))
    elif cause == "ledger":
        state["ledger_version"] += 1
    else:
        key = (state["finance_topics"]["ledger_id"], SCOPE["request_id"])
        commands._PENDING[key][0]["fields"]["amount"] = "9000"
    with pytest.raises(ValueError):
        commands.command(state, confirm, now)
    assert not state["transactions"]
