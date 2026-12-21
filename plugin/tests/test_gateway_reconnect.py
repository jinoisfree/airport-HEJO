"""게이트웨이 재시작 뒤 연결 계층(`GatewayPool`)이 웹 서비스 재시작 없이 새 티켓으로 다시 붙는지(계약 1.5절 '재연결').

실제 운영에서 `hermes gateway restart` 뒤 옛 연결을 붙잡아 503(`hermes_unavailable`)만 내던 문제의 회귀 시험이다. 가짜 게이트웨이
(`fake_gateway.py`)를 감싸 연결 닫기, 답 없는 연결(반쯤 열림), 재시작 중 연결 거부, 물러난 주인의 `runtime_retired` 거절을 흉내 낸다.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import threading
import time

import pytest
import websockets

from fake_gateway import _SERVER_LOG, FakeGateway, Refusal
from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import GatewayPool, HermesCompat, RpcError
from hejo_app.runner import HermesUnavailable, SessionRef, TurnRequest
from test_secure_input_relay import probe

LIST = ("profiles.list", {"include_sessions": False})


class RestartingGateway(FakeGateway):
    """재시작 장면을 흉내 내는 가짜 게이트웨이."""

    def __init__(self) -> None:
        super().__init__()
        self.stalled: set[int] = set()   # 요청을 받기만 하고 답하지 않는 소켓(반쯤 열린 연결, 멈춘 옛 게이트웨이)
        self.retired: set[int] = set()   # 모든 요청을 `runtime_retired`로 거절하는 소켓(물러난 주인)

    def _current(self) -> set[int]:
        async def ids() -> set[int]:
            return {id(ws) for ws in self._conns}

        return asyncio.run_coroutine_threadsafe(ids(), self._loop).result(10)

    def stall_current(self) -> None:
        self.stalled |= self._current()

    def retire_current(self) -> None:
        self.retired |= self._current()

    async def _dispatch(self, ws, profile, frame):  # type: ignore[override]
        if id(ws) in self.stalled:
            self.calls.append((profile, frame.get("method"), frame.get("params") or {}))
            return  # 답하지 않는다
        if id(ws) in self.retired:
            self.calls.append((profile, frame.get("method"), frame.get("params") or {}))
            reply = {"jsonrpc": "2.0", "id": frame.get("id"), "error": Refusal(4001, "runtime_retired", message="runtime_retired").wire()}
            await ws.send(json.dumps(reply))
            return
        await super()._dispatch(ws, profile, frame)

    async def _call(self, ws, profile, method, params):
        if method == "vault.sources":
            return {"sources": [{"name": "bitwarden", "installed": True, "enabled": True, "unlocked": False}]}
        return await super()._call(ws, profile, method, params)

    def go_down(self) -> None:
        """게이트웨이 프로세스가 내려감: 연결을 닫고 듣기도 멈춘다(그 포트로 붙으면 연결 거부)."""
        async def down() -> None:
            for ws in list(self._conns):
                await ws.close()
            self._server.close()
            await self._server.wait_closed()

        asyncio.run_coroutine_threadsafe(down(), self._loop).result(10)

    def come_up(self) -> None:
        """같은 포트로 다시 뜸."""
        async def up() -> None:
            self._server = await websockets.serve(self._handle, "127.0.0.1", self.port, select_subprotocol=self._select,
                                                  max_size=None, logger=_SERVER_LOG)

        asyncio.run_coroutine_threadsafe(up(), self._loop).result(10)


@pytest.fixture
def gateway():
    gw = RestartingGateway().start()
    yield gw
    gw.stop()


@pytest.fixture
def pool(gateway):
    p = GatewayPool(attach=gateway.attach, compat=HermesCompat())
    p.connect_timeout = 2.0
    yield p
    p.close()


def _list(pool: GatewayPool, timeout: float = 5.0):
    return pool.call("mira", *LIST, timeout=timeout)


def test_next_rpc_reopens_after_gateway_closed_the_socket(gateway, pool):
    assert _list(pool)["profiles"]
    assert gateway.attach_count == 1
    gateway.drop_all()  # 게이트웨이가 연결을 닫음(재시작)
    assert _list(pool)["profiles"]  # 다음 호출이 새 티켓으로 다시 연다(첫 호출부터 성공)
    assert gateway.attach_count == 2
    assert gateway.violations == []


def test_silent_connection_times_out_then_next_call_uses_a_new_connection(gateway, pool):
    assert _list(pool)["profiles"]
    gateway.stall_current()  # 옛 연결은 살아 있는 것처럼 보이지만 답하지 않는다
    with pytest.raises(HermesUnavailable) as caught:
        _list(pool, timeout=0.3)
    assert caught.value.reason == "rpc_timeout"  # 사유 이름은 그대로
    started = time.monotonic()
    assert _list(pool)["profiles"]  # 같은 연결을 붙잡고 시간 초과를 되풀이하지 않는다
    assert time.monotonic() - started < 2.0
    assert gateway.attach_count == 2


def test_refused_while_restarting_then_recovers_when_gateway_is_back(gateway, pool):
    assert _list(pool)["profiles"]
    gateway.go_down()
    for _ in range(2):  # 실패는 상태로 남지 않고 매번 다시 시도한다
        with pytest.raises(HermesUnavailable) as caught:
            _list(pool)
        assert str(caught.value.reason).startswith(("connect_", "ready_"))
    gateway.attach_fail = True  # 재시작 중에는 attach 자체가 실패하기도 한다
    with pytest.raises(HermesUnavailable) as caught:
        _list(pool)
    assert caught.value.reason == "gateway_absent"
    gateway.attach_fail = False
    gateway.come_up()
    assert _list(pool)["profiles"]
    assert gateway.attach_count == 5
    assert gateway.violations == []


def test_retired_owner_refusal_reattaches_and_resends_sessionless_request(gateway, pool):
    assert _list(pool)["profiles"]
    gateway.retire_current()  # 물러난 주인: Hermes는 "다시 붙어라"(runtime_retired)로 답한다
    assert _list(pool)["profiles"]  # 새 연결로 한 번 다시 보내 성공한다
    assert gateway.attach_count == 2


@pytest.mark.parametrize("reason", ["rpc_timeout", "runtime_retired"])
def test_vault_lock_is_not_replayed_when_fresh_read_reconnects(gateway, pool, reason):
    pool.compat.note_version("1.0.7")
    assert _list(pool)["profiles"]
    if reason == "rpc_timeout":
        gateway.stall_current()
    else:
        gateway.retire_current()
    with pytest.raises(HermesUnavailable if reason == "rpc_timeout" else RpcError) as caught:
        pool.call("mira", "vault.lock", {"name": "bitwarden"}, timeout=0.3)
    assert caught.value.reason == reason
    assert gateway.attach_count == 1

    result = pool.call("mira", "vault.sources", {}, timeout=5)
    assert result["sources"][0]["unlocked"] is False
    assert gateway.attach_count == 2
    assert [call for call in gateway.calls if call[1].startswith("vault.")] == [
        ("mira", "vault.lock", {"name": "bitwarden"}),
        ("mira", "vault.sources", {}),
    ]
    assert gateway.violations == []


def test_callers_waiting_on_a_failed_open_share_that_failure(gateway, pool):
    gateway.attach_fail = True
    original = gateway.attach

    def slow_attach(profile):
        time.sleep(0.2)
        return original(profile)

    pool._attach = slow_attach  # noqa: SLF001 - 시험에서 attach를 늦춘다
    futures = [pool.submit(pool.rpc("mira", *LIST)) for _ in range(5)]
    for fut in futures:
        with pytest.raises(HermesUnavailable):
            fut.result(10)
    assert gateway.attach_count == 1  # 동시에 몰린 호출이 attach를 줄줄이 다시 부르지 않는다
    gateway.attach_fail = False
    assert _list(pool)["profiles"]  # 그 뒤 호출은 다시 시도한다
    assert gateway.attach_count == 2


def test_subscribed_session_is_told_to_reconnect_when_a_silent_connection_is_dropped(gateway, pool):
    """시간 초과로 버린 연결의 구독자에게도 끊김을 알린다(진행 중인 턴은 어댑터가 새 연결로 이어 받는다)."""
    seen: list[dict] = []
    got = threading.Event()

    def sink(params):
        seen.append(params)
        if params.get("type") == "_disconnected":
            got.set()

    stored, _ = pool.run(pool.create_session("mira", "tsess_r", None))
    pool.run(pool.subscribe("mira", stored, sink))
    gateway.stall_current()
    with pytest.raises(HermesUnavailable):
        _list(pool, timeout=0.3)
    assert got.wait(2)


@async_test
async def test_replay_after_disconnect_cannot_open_secure_input(gateway, pool, monkeypatch):
    original = gateway._call
    tool = dict(name="hejo_secure_input", tool_id="first", args={"mode": "keypad", "label": "인증"})

    async def submit(ws, profile, method, params):
        if method != "prompt.submit":
            return await original(ws, profile, method, params)
        session = gateway._session(ws, profile, params["session_id"])
        session.generation += 1
        await gateway._emit(session, "message.start", {})
        start, done = probe()
        await gateway._emit(session, "tool.start", start)
        await gateway._emit(session, "tool.complete", done)
        await gateway._emit(session, "tool.start", tool)
        return {"admission_id": "adm", "status": "queued", "ref": {"session_id": session.id}}

    async def missed(session):
        # 성공과 새 탭 근거가 있어도 끊긴 뒤 재생된 호출에는 권한이 없다.
        await gateway._emit(session, "tool.complete", dict(tool, is_error=False, result='{"status":"entered","length":1}'))
        start, done = probe("again")
        await gateway._emit(session, "tool.start", start)
        await gateway._emit(session, "tool.complete", done)
        await gateway._emit(session, "tool.start", dict(tool, tool_id="second"))
        await gateway._emit(session, "message.complete", {"status": "complete", "text": "done"})

    monkeypatch.setattr(gateway, "_call", submit)
    runner = GatewayRunner(pool)
    calls = []
    def listener(profile, session, delivery, args, binding, live):
        calls.append(live)
        return args["mode"]

    runner.secure_input_listener = listener
    stored, _ = await pool.wait(pool.create_session("mira", "request", None))
    turn = runner.run_turn(TurnRequest(SessionRef("mira", stored), "delivery", "test"))
    async with asyncio.timeout(5):
        assert (await anext(turn))["type"] == "started"
        for _ in range(3):
            assert (await anext(turn))["type"] == "activity"
        (live,) = calls
        assert live()
        gateway.drop_all()
        asyncio.run_coroutine_threadsafe(missed(gateway.sessions[stored]), gateway._loop).result(2)
        events = [item async for item in turn]
    assert not live() and len(calls) == 1
    assert events[-1]["text"] == "done" and gateway.attach_count == 2
    assert any(item.get("key") == "second" for item in events)


@pytest.mark.parametrize("disconnect", [False, True])
@async_test
async def test_search_evidence_requires_unbroken_live_subscription(gateway, pool, monkeypatch, disconnect):
    url = "https://search.naver.com/search.naver?query=shoes"
    tool = dict(name="browser_exec", tool_id="search", args={"code": f"new_tab('{url}')"})
    result = json.dumps(dict(success=True, exit_code=0, output=""))
    original = gateway._call

    async def submit(ws, profile, method, params):
        if method != "prompt.submit":
            return await original(ws, profile, method, params)
        session = gateway._session(ws, profile, params["session_id"])
        session.generation += 1
        await gateway._emit(session, "message.start", {})
        await gateway._emit(session, "tool.start", tool)
        return {"admission_id": "adm", "status": "queued", "ref": {"session_id": session.id}}

    async def finish(session):
        await gateway._emit(session, "tool.complete", dict(tool, is_error=False, result=result))
        await gateway._emit(session, "message.complete", {"status": "complete", "text": "done"})

    monkeypatch.setattr(gateway, "_call", submit)
    stored, _ = await pool.wait(pool.create_session("mira", "request", None))
    stream = GatewayRunner(pool).run_turn(TurnRequest(SessionRef("mira", stored), "delivery", "test"))
    async with asyncio.timeout(5):
        assert (await anext(stream))["type"] == "started"
        assert (await anext(stream))["state"] == "running"
        if disconnect:
            gateway.drop_all()
        asyncio.run_coroutine_threadsafe(finish(gateway.sessions[stored]), gateway._loop).result(2)
        activity, done = [item async for item in stream]
    assert activity["state"] == "done" and done["text"] == "done"
    if disconnect:
        assert gateway.attach_count == 2 and "search_url_sha256" not in done
    else:
        assert done["search_url_sha256"] == hashlib.sha256(url.encode()).hexdigest()
