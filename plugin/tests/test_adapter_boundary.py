"""어댑터 경계(계약 2절·13절 U3): Hermes 모듈은 `adapter.py`의 함수 안에서만 지연 import하고, 나머지 모듈은 인터페이스(`runner.py`) 뒤에 있다.

어댑터 자체의 실제 Hermes 동작은 `[미확인 U3]`이라 여기서는 (1) import 경계, (2) Hermes가 없을 때의 실패 방식, (3) 가짜 게이트웨이를 끼운
기계적 동작(프레임 분배·스레드↔이벤트 루프 전달·`session.resume` 되살리기)만 본다."""

from __future__ import annotations

import ast
import asyncio
import sys
import threading
import types
from pathlib import Path

import pytest

from hejo_app import adapter as adapter_mod
from hejo_app.adapter import GatewayAdapter, _Sink, process_hermes_home
from hejo_app.runner import HermesError, HermesUnavailable, RunnerSettings, SessionRef, TurnRequest, ModelRef
from harness import async_test

PACKAGE = Path(adapter_mod.__file__).parent
HERMES_ROOTS = {"hermes_cli", "tui_gateway", "hermes_constants", "hermes_state", "agent", "hermes", "tools", "gateway"}


def imported_roots(node: ast.AST) -> set[str]:
    roots: set[str] = set()
    for sub in ast.walk(node):
        if isinstance(sub, ast.Import):
            roots |= {a.name.split(".")[0] for a in sub.names}
        elif isinstance(sub, ast.ImportFrom) and sub.level == 0 and sub.module:
            roots.add(sub.module.split(".")[0])
    return roots


def test_only_the_adapter_imports_hermes_and_only_inside_functions():
    for path in sorted(PACKAGE.glob("*.py")):
        tree = ast.parse(path.read_text(encoding="utf-8"))
        module_level = set()
        for node in tree.body:  # 모듈 최상위(함수·클래스 본문 밖)의 import
            if isinstance(node, (ast.Import, ast.ImportFrom)):
                module_level |= imported_roots(node)
        assert not (module_level & HERMES_ROOTS), f"{path.name}: 모듈 최상위에서 Hermes를 import한다"
        if path.name != "adapter.py":
            assert not (imported_roots(tree) & HERMES_ROOTS), f"{path.name}: 어댑터 밖에서 Hermes를 import한다"
    inner = imported_roots(ast.parse((PACKAGE / "adapter.py").read_text(encoding="utf-8")))
    assert {"hermes_constants", "tui_gateway", "hermes_cli", "hermes_state"} <= inner  # 어댑터 안(함수 본문)에는 있다


def test_without_hermes_adapter_calls_fail_as_hermes_unavailable_not_import_errors():
    adapter = GatewayAdapter()
    for call in (adapter.list_profiles, lambda: adapter.list_models("x"), lambda: adapter.create_profile("x", description=None),
                 lambda: adapter.list_toolsets("x"), lambda: adapter.open_session("x", idempotency_key="k")):
        with pytest.raises(HermesUnavailable):
            call()


def test_process_hermes_home_uses_env_without_hermes_and_never_guesses(monkeypatch, hermes_home):
    assert process_hermes_home() == hermes_home
    monkeypatch.delenv("HERMES_HOME")
    with pytest.raises(HermesUnavailable):  # 추측해서 임의의 홈에 DB를 만들지 않는다
        process_hermes_home()


@async_test
async def test_sink_routes_responses_to_waiters_and_events_to_turn_channels_across_threads():
    sink = _Sink()
    event, box = sink.expect("rpc-1")
    queue = sink.open_channel("rt-1", asyncio.get_running_loop())
    frames = [
        {"jsonrpc": "2.0", "id": "rpc-1", "result": {"ok": True}},
        {"jsonrpc": "2.0", "method": "event", "params": {"type": "message.delta", "session_id": "rt-1", "payload": {"text": "a"}}},
        {"jsonrpc": "2.0", "method": "event", "params": {"type": "message.delta", "session_id": "other", "payload": {"text": "b"}}},
        {"jsonrpc": "2.0", "id": "srv-1", "method": "approval", "params": {"session_id": "rt-1", "request_id": "r"}},
    ]
    thread = threading.Thread(target=lambda: [sink.write(f) for f in frames])  # Hermes 작업 스레드 흉내
    thread.start()
    thread.join()
    assert event.is_set() and box["result"] == {"ok": True}
    got = [await asyncio.wait_for(queue.get(), 1), await asyncio.wait_for(queue.get(), 1)]
    assert [g["params"]["payload"]["text"] if g.get("method") == "event" else g["method"] for g in got] == ["a", "approval"]
    assert queue.empty()  # 다른 세션의 프레임은 오지 않는다


class FakeGateway:
    """`tui_gateway.server.dispatch(요청, 전송기)`의 가짜. 우리가 읽은 소스의 시그니처만 흉내 낸다(실제 동작은 [미확인 U3])."""

    def __init__(self) -> None:
        self.requests: list[dict] = []
        self.runtime_alive = True

    def dispatch(self, req: dict, transport) -> dict | None:
        self.requests.append(req)
        method, params, rid = req["method"], req["params"], req["id"]
        if method == "client.capabilities":
            return {"jsonrpc": "2.0", "id": rid, "result": {"server_requests": ["clarify", "approval"]}}
        if method == "session.create":
            return {"jsonrpc": "2.0", "id": rid, "result": {"session_id": "rt_1", "stored_session_id": "stored_1"}}
        if method == "session.resume":
            if not params.get("profile"):  # 실제 Hermes: profile이 없으면 시작 프로필 DB에서만 찾는다 → 그 밖의 프로필 세션은 못 찾는다(4007)
                return {"jsonrpc": "2.0", "id": rid, "error": {"code": 4007, "message": "session not found"}}
            self.runtime_alive = True
            return {"jsonrpc": "2.0", "id": rid, "result": {"session_id": "rt_2"}}
        if method == "prompt.submit":
            if not self.runtime_alive or params["session_id"] == "rt_1" and getattr(self, "kill_rt1", False):
                return {"jsonrpc": "2.0", "id": rid, "error": {"code": 4001, "message": "session not found"}}

            def push() -> None:  # 긴 핸들러처럼 작업 스레드에서 이벤트를 쓴다
                sid = params["session_id"]
                for payload_type, payload in [("message.start", {}), ("message.delta", {"text": params["text"]}),
                                              ("message.complete", {"text": "끝: " + params["text"], "status": "complete"})]:
                    transport.write({"jsonrpc": "2.0", "method": "event", "params": {"type": payload_type, "session_id": sid, "payload": payload}})

            threading.Thread(target=push).start()
            return {"jsonrpc": "2.0", "id": rid, "result": {"status": "streaming"}}
        if method == "config.set":
            if params["key"] == "reasoning" and params["value"] == "max":
                return {"jsonrpc": "2.0", "id": rid, "error": {"code": 4002, "message": "unsupported"}}
            return {"jsonrpc": "2.0", "id": rid, "result": {"key": params["key"]}}
        if method in ("approval.respond", "request.answer", "session.interrupt"):
            return {"jsonrpc": "2.0", "id": rid, "result": {"resolved": 1}}
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "unknown"}}


@pytest.fixture
def gateway(monkeypatch):
    fake = FakeGateway()
    server = types.ModuleType("tui_gateway.server")
    server.dispatch = fake.dispatch
    package = types.ModuleType("tui_gateway")
    package.server = server
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", server)
    return fake


@async_test
async def test_adapter_mechanics_with_a_stub_gateway(gateway):
    adapter = GatewayAdapter()
    opened = await asyncio.to_thread(adapter.open_session, "atlas", idempotency_key="tsess_1", title="HJ001")
    assert opened.hermes_session_id == "stored_1"  # 저장용 id를 돌려준다
    methods = [r["method"] for r in gateway.requests]
    assert methods[:2] == ["client.capabilities", "session.create"]  # 허락·질문을 받으려면 capabilities가 먼저
    assert gateway.requests[0]["params"] == {"server_requests": True}
    assert gateway.requests[1]["params"] == {"profile": "atlas", "idempotency_key": "tsess_1", "title": "HJ001"}

    ref = SessionRef("atlas", "stored_1")
    events = [e async for e in adapter.run_turn(TurnRequest(ref, "dlv_1", "안녕", context_block="mira: 먼저 한 말"))]
    assert [e["type"] for e in events] == ["started", "delta", "completed"]
    submit = [r for r in gateway.requests if r["method"] == "prompt.submit"][0]
    assert submit["params"] == {"session_id": "rt_1", "text": "mira: 먼저 한 말\n\n안녕"}  # 맥락 블록이 본문 앞에 붙는다
    assert events[-1]["text"] == "끝: mira: 먼저 한 말\n\n안녕"

    # 런타임 세션이 사라지면(4001) 저장 id로 `session.resume`해 한 번 다시 보낸다 — idempotency_key에 기대지 않는다
    gateway.runtime_alive = False
    again = [e async for e in adapter.run_turn(TurnRequest(ref, "dlv_2", "다시"))]
    assert again[-1]["type"] == "completed"
    resumes = [r for r in gateway.requests if r["method"] == "session.resume"]
    assert resumes and resumes[-1]["params"] == {"session_id": "stored_1", "profile": "atlas"}  # 10단계: profile을 함께 넘긴다(계약 1.9절)
    assert [r["params"]["session_id"] for r in gateway.requests if r["method"] == "prompt.submit"][-1] == "rt_2"

    await asyncio.to_thread(adapter.respond_approval, ref, "req_1", "once")
    await asyncio.to_thread(adapter.answer_question, ref, "srv_1", {"q1": "월별"})
    sent = {r["method"]: r["params"] for r in gateway.requests}
    assert sent["approval.respond"] == {"session_id": "rt_2", "request_id": "req_1", "choice": "once"}
    assert sent["request.answer"] == {"id": "srv_1", "result": {"answers": {"q1": "월별"}}}

    applied = await asyncio.to_thread(adapter.apply_settings, ref, RunnerSettings(model=ModelRef("p", "m"), reasoning="max", yolo=False))
    assert applied.model.applied and applied.yolo.applied and applied.reasoning.applied is False
    assert applied.reasoning.reason and "unsupported" in applied.reasoning.reason
    model_call = [r for r in gateway.requests if r["method"] == "config.set" and r["params"]["key"] == "model"][0]
    assert model_call["params"]["value"] == "m --provider p"


@async_test
async def test_adapter_reports_gateway_errors_as_hermes_error(gateway):
    adapter = GatewayAdapter()
    with pytest.raises(HermesError):
        await asyncio.to_thread(adapter._rpc, "nope", {})


def test_adapter_models_list_attaches_the_context_window_to_the_current_model_only(monkeypatch):
    """`/api/model/options` 응답(예시)과 `/api/model/info`(예시)를 REST 대역으로 돌려 변환만 본다."""
    from fake_hermes import example

    adapter = GatewayAdapter()
    responses = {"/api/model/options": example("hermes/model-options-ok.json")["response"],
                 "/api/model/info": example("hermes/model-info-ok.json")["response"]}
    monkeypatch.setattr(adapter, "_rest", lambda method, path, **kw: responses[path])
    options = adapter.list_models("atlas")
    assert [(o.id, o.context_window, o.current, o.provider_name) for o in options] == [
        ("model-example-1", 200000, True, "Example Provider"), ("model-example-2", None, False, "Example Provider")]
    responses["/api/model/info"] = {"effective_context_length": 0}  # 0이면 모름
    assert all(o.context_window is None for o in adapter.list_models("atlas"))

    def failing(method, path, **kw):
        if path == "/api/model/info":
            raise HermesError("404")
        return responses["/api/model/options"]

    monkeypatch.setattr(adapter, "_rest", failing)
    assert len(adapter.list_models("atlas")) == 2  # 보조 정보 실패는 목록을 막지 않는다


def test_adapter_profile_and_admin_calls_translate_rest_payloads(monkeypatch):
    from fake_hermes import example

    adapter = GatewayAdapter()
    calls: list[tuple] = []

    def rest(method, path, **kw):
        calls.append((method, path, kw))
        if path == "/api/profiles" and method == "GET":
            return example("hermes/profiles-list-ok.json")["response"]
        if path == "/api/tools/toolsets":
            return example("hermes/toolsets-list-ok.json")["response"]
        if path == "/api/skills":
            return example("hermes/skills-list-ok.json")["response"]
        return {"ok": True}

    monkeypatch.setattr(adapter, "_rest", rest)
    profiles = adapter.list_profiles()
    assert [(p.name, p.display_name, p.role) for p in profiles] == [("default", "default", None), ("atlas", "Atlas", "developer")]
    assert [(t.name, t.configured, t.enabled) for t in adapter.list_toolsets("atlas2")] == [("web", True, True), ("browser", False, False)]
    assert [s.name for s in adapter.list_skills("atlas2")] == ["example-skill-1"]
    adapter.create_profile("atlas2", description="설명")
    adapter.set_toolset("atlas2", "web", True)
    adapter.set_skill("atlas2", "example-skill-1", True)
    assert calls[-3:] == [
        ("POST", "/api/profiles", {"body": {"name": "atlas2", "clone_from_default": True, "description": "설명"}}),
        ("PUT", "/api/tools/toolsets/web", {"body": {"enabled": True, "profile": "atlas2"}}),
        ("PUT", "/api/skills/toggle", {"body": {"name": "example-skill-1", "enabled": True, "profile": "atlas2"}}),
    ]
