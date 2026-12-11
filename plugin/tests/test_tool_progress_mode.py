"""REQ-HV11-03 도구 진행 이벤트 보장(계약 2절 '도구 진행 이벤트 보장(hejo-v1-1)').

가짜 `tui_gateway.server`는 읽은 소스의 모양만 흉내 낸다: 세션 기록은 `_sessions[<런타임 id>]`(`_sessions_lock` 아래)에 있고, 만들 때
사용자 설정 `display.tool_progress`에서 `tool_progress_mode`를 읽으며(`methods_session.py:442`, `server.py:1960-1964`), 그 값이 `off`면
`tool.start`·`tool.complete`를 보내지 않는다(`server.py:2110-2127`, `agent_callbacks.py:76-85`). 사용자 설정 파일은 임시 `HERMES_HOME` 안에 있다.
엔진·HTTP 경로는 가짜 Hermes(`FakeHermes`)를 쓰되 세션 열기·턴 실행만 실제 `GatewayAdapter`로 보낸다.
"""

from __future__ import annotations

import json
import logging
import sys
import threading
import types
from pathlib import Path
from typing import Any, AsyncIterator

import pytest

from fake_hermes import FakeHermes
from harness import async_test, make_env, new_topic
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import OpenedSession, SessionRef, TurnEvent, TurnRequest
from stage6_util import ok_message, stored_events

SECRET_ARG = "인자-비밀-값"
USER_TEXT = "본문-비밀-글"
CONFIG_TEXT = "display:\n  tool_progress: off\n"


class _ProgressGateway:
    """`tui_gateway.server`의 가짜. `structure`가 `ok`면 실제처럼 `_sessions`·`_sessions_lock`을 드러내고,
    `no_attrs`면 그 이름이 없고(구조가 바뀐 Hermes), `record_missing`이면 `_sessions`에 그 세션 기록이 없다."""

    def __init__(self, home: Path, structure: str = "ok") -> None:
        self.config = home / "config.yaml"
        self.requests: list[dict] = []
        self.structure = structure
        self._ids = iter(range(1, 1000))
        self._hidden: dict[str, dict[str, Any]] = {}  # 구조가 다를 때 Hermes가 실제로 쓰는 곳(어댑터가 모른다)
        self.module = types.ModuleType("tui_gateway.server")
        self.module.dispatch = self.dispatch
        self.sessions: dict[str, dict[str, Any]] = {"rt_other": {"tool_progress_mode": "off"}}  # HEJO와 무관한 다른 세션
        if structure != "no_attrs":
            self.module._sessions = self.sessions
            self.module._sessions_lock = threading.RLock()

    def _load_tool_progress_mode(self) -> str:
        for line in self.config.read_text(encoding="utf-8").splitlines():
            if line.strip().startswith("tool_progress:"):
                return line.split(":", 1)[1].strip()
        return "all"

    def _store(self, sid: str) -> dict[str, dict[str, Any]]:
        return self.sessions if self.structure == "ok" else self._hidden

    def mode(self, sid: str) -> str:
        return str(self._store(sid).get(sid, {}).get("tool_progress_mode", "all"))

    def _register(self, sid: str) -> None:
        self._store(sid)[sid] = {"tool_progress_mode": self._load_tool_progress_mode(), "agent": None}

    def dispatch(self, req: dict, transport: Any) -> dict:
        self.requests.append(req)
        method, params, rid = req["method"], req["params"], req["id"]
        ok = lambda result: {"jsonrpc": "2.0", "id": rid, "result": result}  # noqa: E731
        if method == "client.capabilities":
            return ok({})
        if method == "session.create":
            n = next(self._ids)
            sid = f"rt_{n}"
            self._register(sid)
            return ok({"session_id": sid, "stored_session_id": f"stored_{n}"})
        if method == "session.resume":
            sid = f"rt_{next(self._ids)}"
            self._register(sid)
            return ok({"session_id": sid})
        if method == "config.set":  # 실제 Hermes처럼 사용자 설정 파일을 쓴다(어댑터는 부르면 안 된다)
            self.config.write_text(f"display:\n  tool_progress: {params.get('value')}\n", encoding="utf-8")
            return ok({"key": params.get("key"), "value": params.get("value")})
        if method == "prompt.submit":
            sid = params["session_id"]
            enabled = self.mode(sid) != "off"  # Hermes `_tool_progress_enabled`

            def push() -> None:
                frames: list[tuple[str, dict]] = [("message.start", {})]
                if enabled:
                    frames += [
                        ("tool.start", {"tool_id": "call_1", "name": "terminal", "context": "ls", "args": {"cmd": SECRET_ARG}}),
                        ("tool.complete", {"tool_id": "call_1", "name": "terminal", "args": {"cmd": SECRET_ARG}, "result": {"ok": True}}),
                        ("tool.start", {"tool_id": "call_2", "name": "skill_view", "context": "alpha", "args": {"name": SECRET_ARG}}),
                        ("tool.complete", {"tool_id": "call_2", "name": "skill_view", "args": {"name": SECRET_ARG}, "result": {"ok": True}}),
                    ]
                frames += [("message.delta", {"text": "끝"}), ("message.complete", {"text": "끝", "status": "complete"})]
                for event_type, payload in frames:
                    transport.write({"jsonrpc": "2.0", "method": "event", "params": {"type": event_type, "session_id": sid, "payload": payload}})

            threading.Thread(target=push).start()
            return ok({"status": "streaming"})
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "unknown"}}


class _AdapterBackedHermes(FakeHermes):
    """관리·설정 호출은 가짜 Hermes 그대로, 세션 열기와 턴 실행만 실제 어댑터(가짜 `tui_gateway` 위)로 보낸다."""

    def __init__(self) -> None:
        super().__init__()
        self.adapter = GatewayAdapter()

    def open_session(self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None) -> OpenedSession:
        self._record("open_session", profile=profile)
        return self.adapter.open_session(profile, idempotency_key=idempotency_key, title=title, cwd=cwd)

    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        self._record("run_turn", profile=request.session.profile, delivery_id=request.delivery_id)
        async for event in self.adapter.run_turn(request):
            yield event


def _install(monkeypatch: pytest.MonkeyPatch, gateway: _ProgressGateway) -> None:
    package = types.ModuleType("tui_gateway")
    package.server = gateway.module
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", gateway.module)


def _team() -> _AdapterBackedHermes:
    fake = _AdapterBackedHermes()
    fake.add_profile("mira", "Mira", "writer")
    return fake


def _progress_warnings(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [r for r in caplog.records if r.name == "hejo_app" and r.levelno == logging.WARNING and "진행 모드" in r.getMessage()]


@async_test
async def test_session_starting_with_progress_off_still_yields_tool_and_skill_activities(hermes_home, monkeypatch, caplog):
    caplog.set_level(logging.WARNING, logger="hejo_app")
    config = hermes_home / "config.yaml"
    config.write_text(CONFIG_TEXT, encoding="utf-8")
    gateway = _ProgressGateway(hermes_home)
    _install(monkeypatch, gateway)
    async with make_env(hermes_home / "h", fake=_team()) as env:
        _, tid = await new_topic(env)
        await ok_message(env, tid, text=USER_TEXT, to=["mira"])
        await env.idle()

        created = [r for r in gateway.requests if r["method"] == "session.create"]
        assert len(created) == 1
        runtime_id = "rt_1"
        assert gateway.mode(runtime_id) == "all"  # 세션은 off로 만들어졌지만 HEJO가 열자마자 all로 두었다
        assert gateway.sessions["rt_other"]["tool_progress_mode"] == "off"  # 다른 세션은 그대로
        assert config.read_text(encoding="utf-8") == CONFIG_TEXT  # 사용자 설정 파일은 쓰지 않는다
        assert not [r for r in gateway.requests if r["method"] == "config.set"]

        activities = [e["data"]["activity"] for e in stored_events(env, "message.activity")]
        assert [(a["kind"], a["name"], a["state"]) for a in activities] == [
            ("tool", "terminal", "running"), ("tool", "terminal", "done"),
            ("skill", "skill_view", "running"), ("skill", "skill_view", "done")]
        assert SECRET_ARG not in json.dumps(stored_events(env), ensure_ascii=False)
        assert _progress_warnings(caplog) == []


@async_test
async def test_resumed_session_also_gets_progress_mode_all_and_tool_frames(hermes_home, monkeypatch):
    config = hermes_home / "config.yaml"
    config.write_text(CONFIG_TEXT, encoding="utf-8")
    gateway = _ProgressGateway(hermes_home)
    _install(monkeypatch, gateway)
    adapter = GatewayAdapter()
    events = [e async for e in adapter.run_turn(TurnRequest(SessionRef("mira", "stored_saved"), "dlv_1", "이어서"))]
    assert [r["method"] for r in gateway.requests if r["method"].startswith("session.")] == ["session.resume"]
    assert gateway.mode("rt_1") == "all" and gateway.sessions["rt_other"]["tool_progress_mode"] == "off"
    assert [(e["kind"], e["state"]) for e in events if e["type"] == "activity"] == [
        ("tool", "running"), ("tool", "done"), ("skill", "running"), ("skill", "done")]
    assert config.read_text(encoding="utf-8") == CONFIG_TEXT


@pytest.mark.parametrize("structure", ["no_attrs", "record_missing"])
@async_test
async def test_structure_mismatch_keeps_delivering_warns_once_and_leaves_config_alone(hermes_home, monkeypatch, caplog, structure):
    caplog.set_level(logging.WARNING, logger="hejo_app")
    config = hermes_home / "config.yaml"
    config.write_text(CONFIG_TEXT, encoding="utf-8")
    gateway = _ProgressGateway(hermes_home, structure)
    _install(monkeypatch, gateway)
    async with make_env(hermes_home / "h", fake=_team()) as env:
        _, tid = await new_topic(env)
        sent = await ok_message(env, tid, text=USER_TEXT, to=["mira", "atlas"])  # 세션 두 개
        await env.idle()
        again = await ok_message(env, tid, text=USER_TEXT, to=["mira"])
        await env.idle()

        states = env.runtime.store.all("SELECT state FROM deliveries")
        assert [r["state"] for r in states] == ["done", "done", "done"]  # 전달은 그대로 진행한다
        assert len(sent["deliveries"]) == 2 and len(again["deliveries"]) == 1
        assert len([r for r in gateway.requests if r["method"] == "session.create"]) == 2
        assert stored_events(env, "message.activity") == []  # 모드를 못 둬 사용자 설정(off)대로 활동은 오지 않는다
        warnings = _progress_warnings(caplog)
        assert len(warnings) == 1  # 경고는 한 번만
        text = warnings[0].getMessage()
        assert USER_TEXT not in text and SECRET_ARG not in text and "rt_" not in text
        assert config.read_text(encoding="utf-8") == CONFIG_TEXT
        assert not [r for r in gateway.requests if r["method"] == "config.set"]
        assert gateway.mode("rt_1") == "off" and gateway.sessions["rt_other"]["tool_progress_mode"] == "off"
