"""금융 총괄 도구 hejo_finance(수락 시험 T3·T4).

보호하는 계약: 1.9.1절 **금융 총괄 도구 hejo_finance**(등록 이름·툴셋, 인자 `{"command": {...}}` 하나, 결과 JSON 문자열, rows는
같은 명령의 `POST /finance` 결과와 같음, 화면과 같은 단일 장부 경로, 제외 명령 거절, 신원 = 지금의 금융 총괄 + 금융 공간 주제의
그 직원 세션, 사유에 경로·토큰·내부 id 없음). 도구는 플러그인 루트의 `register(ctx)`가 등록한 핸들러로만 부른다.
"""

from __future__ import annotations

from contextlib import asynccontextmanager

import pytest

from finance_agent_util import AT, assign, change_log, finance, finance_session, ledger, without_ids
from harness import async_test, make_env, new_topic, send
from hejo_app import finance_tool, runtime
from test_finance_cashflow import account
from test_finance_integration import ingest, select

SAVE = dict(action="save", kind="approve", amount="8400", currency="KRW", merchant="구름별문구", occurred_at=AT)


@asynccontextmanager
async def lead_env(home, monkeypatch, profile: str = "nova"):
    """금융 총괄이 지정되고 그 직원의 금융 주제 세션이 열린 환경. (env, Hermes 세션 id)."""
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    async with make_env(home) as env:
        await assign(env, profile)
        _, session = await finance_session(env, profile)
        yield env, session


async def deposit(env) -> tuple[str, str]:
    """은행 계좌 둘과 휴대폰으로 받은 입금 한 건. (입금 movement id, 출금 은행 계좌 id)."""
    env.runtime.auto_poll = True
    env.runtime.ensure_background()
    device, = await finance(env, "device_add", name="시험 기기")
    source = await account(env, "bank", "신한은행", "10000")
    await account(env, "bank", "카카오뱅크")
    notice = dict(source="카카오뱅크", occurred_at=AT, event_id="deposit", text="입금 3,000원")
    assert (await ingest(env, device["token"], notice))["status"] == "posted"
    movement, = select(await finance(env, "snapshot"), "movement")
    return movement["id"], source


# -- 등록 --------------------------------------------------------------------------------------------------------
def test_root_register_registers_the_tool_in_its_own_toolset(finance_tools):
    tools = finance_tools.context("nova").tools
    assert {"hejo_studio", "hejo_devroom", "hejo_finance"} <= set(tools)
    entry = tools["hejo_finance"]
    assert entry["toolset"] == "hejo_finance" and entry["schema"]["name"] == "hejo_finance"
    params = entry["schema"]["parameters"]
    assert params["required"] == ["command"] and set(params["properties"]) == {"command"} and params["additionalProperties"] is False
    assert params["properties"]["command"]["additionalProperties"] == {"type": "string"}


# -- T3: 화면과 같은 결과 ------------------------------------------------------------------------------------------
@async_test
async def test_tool_snapshot_returns_the_same_rows_as_the_screen(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await deposit(env)
        await finance(env, **SAVE)
        for command in ({"action": "snapshot"}, {"action": "snapshot", "month": "2025-12"}, {"action": "question_count"},
                        {"action": "changes"}):
            body = await finance_tools.call("nova", session, command)
            assert body == {"ok": True, "rows": await finance(env, **command)}
        assert select((await finance_tools.call("nova", session, {"action": "snapshot"}))["rows"], "transaction")


@pytest.mark.parametrize("case", ["save", "deposit_transfer"])
@async_test
async def test_tool_change_leaves_the_same_ledger_as_the_screen_path(tmp_path, monkeypatch, finance_tools, case):
    results = {}
    for path in ("tool", "screen"):
        async with lead_env(tmp_path / f"home_{path}", monkeypatch) as (env, session):
            key, source = await deposit(env)
            command = dict(SAVE) if case == "save" else dict(action="deposit_transfer", id=key, account_id=source)
            if path == "tool":
                body = await finance_tools.call("nova", session, command)
                assert body["ok"] is True
                rows = body["rows"]
            else:
                rows = await finance(env, **command)
            state = ledger(env)
            results[path] = without_ids([rows, await finance(env, "snapshot"),
                                         {k: v for k, v in state.items() if k not in ("devices", "finance_chat")}])
        runtime.reset()
    assert results["tool"] == results["screen"]
    if case == "save":
        assert results["tool"][0][0]["merchant"] == "구름별문구"


@pytest.mark.parametrize("command", [
    dict(SAVE, amount="0"),
    dict(SAVE, occurred_at="2026-01-01T08:30:00"),
    dict(action="deposit_transfer", id="missing", account_id="missing"),
    dict(action="delete", id="missing"),
    dict(action="unknown_action"),
    dict(action="snapshot", month="2026-13"),
    dict(SAVE, memo="x" * 1025),
])
@async_test
async def test_invalid_tool_input_is_refused_by_the_same_rules_and_the_ledger_is_untouched(hermes_home, monkeypatch, finance_tools, command):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await finance(env, **SAVE)
        before = ledger(env)
        body = await finance_tools.call("nova", session, command)
        assert body == {"ok": False, "error": finance_tool.INVALID}
        response = await env.post("/finance", command)  # 화면 경로도 같은 입력을 거절한다
        assert response.status_code == 400
        assert ledger(env) == before and change_log(env) == []


@pytest.mark.parametrize("args", [
    {}, {"command": "snapshot"}, {"command": {}}, {"command": {"action": 3}}, {"action": "snapshot"},
    {"command": {"action": "snapshot"}, "profile": "nova"}, {"command": {"action": "snapshot"}, "session_id": "x"}, [], None,
])
@async_test
async def test_tool_takes_exactly_one_command_argument(hermes_home, monkeypatch, finance_tools, args):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        body = await finance_tools.call("nova", session, None, raw_args=args if args is not None else "none")
        assert body["ok"] is False


# -- T4: 제외 명령과 신원 ------------------------------------------------------------------------------------------
@pytest.mark.parametrize("command", [
    dict(action="device_add", name="새 기기"),
    dict(action="device_rotate", id="x"),
    dict(action="device_revoke", id="x"),
    dict(action="import_preview", account_id="a", format="csv", content="YWJj"),
    dict(action="import_apply", account_id="a", format="csv", content="YWJj", indices="0"),
    dict(action="test", source="현대카드", text="현대카드 승인 1,000원"),
    dict(action="chat_state"),
    dict(action="chat_assign", revision="1", profile="mira"),
    dict(action="chat_ask", revision="1", request_id="r", month="2026-01", text="예산"),
])
@async_test
async def test_excluded_commands_are_refused_without_running(hermes_home, monkeypatch, finance_tools, command):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await finance(env, "device_add", name="있던 기기")
        before = ledger(env)
        body = await finance_tools.call("nova", session, command)
        assert body == {"ok": False, "error": finance_tool.EXCLUDED} and "화면" in body["error"]
        assert ledger(env) == before and change_log(env) == []
        assert (await finance(env, "chat_state"))[0]["profile"] == "nova"


@async_test
async def test_only_the_current_lead_in_a_finance_topic_session_can_use_the_tool(hermes_home, monkeypatch, finance_tools):
    refused = {"ok": False, "error": finance_tool.NOT_ALLOWED}
    snapshot = {"action": "snapshot"}
    async with lead_env(hermes_home, monkeypatch, "mira") as (env, mira_session):
        assert (await finance_tools.call("mira", mira_session, snapshot))["ok"] is True
        await assign(env, "nova")  # 총괄 교체: 이전 총괄의 금융 세션은 더 이상 쓸 수 없다
        _, nova_session = await finance_session(env, "nova")
        before = ledger(env)
        assert (await finance_tools.call("nova", nova_session, snapshot))["ok"] is True

        assert await finance_tools.call("mira", mira_session, dict(SAVE)) == refused           # 금융 총괄이 아닌 직원
        assert await finance_tools.call("mira", nova_session, dict(SAVE)) == refused           # 남의 세션
        assert await finance_tools.call("nova", mira_session, dict(SAVE)) == refused           # 그 직원의 세션이 아니다
        _, general = await new_topic(env, ("nova",), lead="nova")                             # 금융 프로젝트가 아닌 세션
        await send(env, general, "일반 주제")
        await env.idle()
        general_session = env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (general,))
        assert general_session and general_session != nova_session
        assert await finance_tools.call("nova", general_session, dict(SAVE)) == refused
        for missing in (None, "", "   ", "sess_unknown", 7):                                   # 세션 없음
            assert await finance_tools.call("nova", missing, dict(SAVE)) == refused

        await assign(env, "")  # 총괄 미지정
        assert await finance_tools.call("nova", nova_session, snapshot) == refused
        assert ledger(env)["transactions"] == before["transactions"] == [] and change_log(env) == []


@async_test
async def test_handler_refuses_when_the_registered_profile_is_not_the_calling_home_profile(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        handler = finance_tools.context("nova").tools["hejo_finance"]["handler"]
        finance_tools.home = finance_tools._home("mira")  # 다른 프로필의 홈에서 불린 핸들러
        import asyncio
        import json
        out = json.loads(await asyncio.to_thread(handler, {"command": {"action": "snapshot"}}, session_id=session))
        assert out == {"ok": False, "error": finance_tool.NOT_ALLOWED}


@async_test
async def test_tool_errors_never_carry_paths_tokens_or_internal_ids(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        from hejo_app import finance

        async def broken(*args, **kwargs):
            raise RuntimeError(f"{hermes_home}/finance/ledger.db token=abc")

        monkeypatch.setattr(finance, "command", broken)
        body = await finance_tools.call("nova", session, {"action": "snapshot"})
        assert body == {"ok": False, "error": finance_tool.UNAVAILABLE}
    for text in (finance_tool.NOT_ALLOWED, finance_tool.EXCLUDED, finance_tool.INVALID, finance_tool.INVALID_ARGS, finance_tool.UNAVAILABLE):
        assert "/" not in text and "token" not in text and "sess" not in text


def test_tool_is_unavailable_without_a_dashboard_runtime(finance_tools):
    handler = finance_tools.context("nova").tools["hejo_finance"]["handler"]
    import json
    assert json.loads(handler({"command": {"action": "snapshot"}}, session_id="sess_1"))["ok"] is False
