"""턴 토큰 측정 시험용 가짜 `tui_gateway.server`(계약 2절 '턴 토큰 측정').

읽은 소스의 모양만 흉내 낸다(`~/.hermes/hermes-agent/`, 읽기만):
- `session.create`는 `session_id`(런타임 id)·`stored_session_id`·`message_count`를 돌려주고 `usage`는 싣지 않는다. 같은 생성 키로 다시 부르면
  살아 있는 런타임을 돌려준다(`tui_gateway/methods_session.py` `_create_session`).
- `session.resume`은 살아 있는 런타임을 다시 쓰거나(응답 `info.usage.total` = 그 런타임의 누적값) 새 런타임을 만든다. 새 런타임의 응답에
  `info.usage`가 없을 수 있다(지연 생성, `tui_gateway/server.py` `_lazy_resume_info`).
- `message.complete`의 `usage.total`은 그 런타임의 누적값이다(`_get_usage`가 `session_total_tokens`를 읽는다).
- 사라진 런타임에 `prompt.submit`을 보내면 4001.

이 모듈은 `hejo_app`을 import하지 않는다. 기준 커밋의 플러그인 코드(하위 프로세스)도 같은 가짜를 쓴다.
"""

from __future__ import annotations

import itertools
import json
import threading
import types
from typing import Any

DETAIL_INPUT = 7770001  # 사용량 세부 항목(저장·로그에 나오면 안 되는 값)
DETAIL_OUTPUT = 7770002
DETAIL_COST = "0.4242"


class UsageGateway:
    def __init__(self, state: dict[str, Any] | None = None) -> None:
        self.requests: list[dict] = []
        self.runtimes: dict[str, dict[str, Any]] = {}  # 런타임 id → {total, count, dead, running}
        self.by_key: dict[str, str] = {}  # 저장 id 또는 생성 키 → 런타임 id
        self._ids = itertools.count(1)
        self.resume_mode = "reuse"  # reuse: 살아 있으면 그 런타임을 다시 쓴다 / new: 늘 새 런타임
        self.new_runtime_total = 0  # 새로 만든 런타임의 누적값(새 에이전트는 0에서 시작)
        self.resume_usage = True  # False면 resume 응답에 info.usage가 없다
        self.create_count: int | None = None  # 모르는 런타임을 돌려주는 create 흉내(message_count 덮어쓰기)
        self.turns: list[tuple[int, str]] = []  # 다음 턴들의 (쓸 토큰, 끝 모양: ok·no_total·silent)
        self.auto_complete = True
        self._transport: Any = None
        self._lock = threading.Lock()
        if state:
            self.load(state)
        self.module = types.ModuleType("tui_gateway.server")
        self.module.dispatch = self.dispatch
        self.module._sessions = {rid: {"tool_progress_mode": "all"} for rid in self.runtimes}  # 어댑터가 진행 모드를 두는 곳
        self.module._sessions_lock = threading.RLock()

    # -- 상태 넘기기(하위 프로세스와 같은 Hermes를 이어 쓰기) -------------------------------------------------------------
    def dump(self) -> dict[str, Any]:
        return {"runtimes": self.runtimes, "by_key": self.by_key, "next": next(self._ids)}

    def load(self, state: dict[str, Any]) -> None:
        self.runtimes = {k: dict(v) for k, v in state["runtimes"].items()}
        self.by_key = dict(state["by_key"])
        self._ids = itertools.count(int(state["next"]))

    # -- 조회 ----------------------------------------------------------------------------------------------------
    def methods(self) -> list[str]:
        return [r["method"] for r in self.requests]

    def kill(self, runtime_id: str) -> None:
        self.runtimes[runtime_id]["dead"] = True

    def _new_runtime(self, total: int) -> str:
        rid = f"rt_{next(self._ids)}"
        self.runtimes[rid] = {"total": total, "count": 0, "dead": False, "running": False}
        self.module._sessions[rid] = {"tool_progress_mode": "all"}
        return rid

    def _usage(self, total: int) -> dict[str, Any]:
        return {"model": "model-example-1", "input": DETAIL_INPUT, "output": DETAIL_OUTPUT, "total": total, "calls": 3,
                "cost_usd": DETAIL_COST, "context_used": 1000, "context_max": 200000}

    def _event(self, kind: str, sid: str, payload: dict[str, Any]) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "method": "event", "params": {"type": kind, "session_id": sid, "payload": payload}}

    def finish(self, runtime_id: str, extra: int = 0, mode: str = "ok") -> None:
        """진행 중인 턴을 끝낸다(`auto_complete`가 꺼져 있을 때). `extra`만큼 더 쓴 뒤 끝난다."""
        rt = self.runtimes[runtime_id]
        rt["total"] += rt.pop("pending_spend", 0) + extra
        rt["running"] = False
        if mode == "silent":
            return
        payload: dict[str, Any] = {"text": "끝", "status": "complete"}
        if mode == "ok":
            payload["usage"] = self._usage(rt["total"])
        self._transport.write(self._event("message.complete", runtime_id, payload))

    # -- dispatch ------------------------------------------------------------------------------------------------
    def dispatch(self, req: dict, transport: Any) -> dict:
        with self._lock:
            self.requests.append(req)
        method, params, rid = req["method"], req.get("params") or {}, req["id"]

        def ok(result: dict[str, Any]) -> dict:
            return {"jsonrpc": "2.0", "id": rid, "result": result}

        def err(code: int, message: str) -> dict:
            return {"jsonrpc": "2.0", "id": rid, "error": {"code": code, "message": message}}

        if method == "client.capabilities":
            return ok({})
        if method == "session.create":
            key = str(params["idempotency_key"])
            stored = f"stored_{key}"
            live = self.by_key.get(key)
            if live is not None and not self.runtimes[live]["dead"]:
                count = self.runtimes[live]["count"]
                return ok({"session_id": live, "stored_session_id": stored, "message_count": count, "messages": [],
                           "info": {"usage": None}})
            runtime_id = self._new_runtime(0)
            self.by_key[key] = runtime_id
            self.by_key[stored] = runtime_id
            count = 0 if self.create_count is None else self.create_count
            return ok({"session_id": runtime_id, "stored_session_id": stored, "message_count": count, "messages": [],
                       "info": {"usage": None}})
        if method == "session.resume":
            stored = str(params["session_id"])
            live = self.by_key.get(stored)
            if self.resume_mode == "reuse" and live is not None and not self.runtimes[live]["dead"]:
                runtime_id = live
            else:
                runtime_id = self._new_runtime(self.new_runtime_total)
                self.by_key[stored] = runtime_id
            info: dict[str, Any] = {"model": "model-example-1"}
            if self.resume_usage:
                info["usage"] = self._usage(self.runtimes[runtime_id]["total"])
            return ok({"session_id": runtime_id, "resumed": stored, "message_count": self.runtimes[runtime_id]["count"],
                       "messages": [], "info": info})
        if method == "prompt.submit":
            runtime_id = str(params["session_id"])
            rt = self.runtimes.get(runtime_id)
            if rt is None or rt["dead"]:
                return err(4001, "session not found")
            if rt["running"]:  # 진행 중인 턴에 끼워 넣기(steer): 그 턴의 끝값에 합쳐진다
                return ok({"status": "steered"})
            spend, mode = self.turns.pop(0) if self.turns else (10, "ok")
            rt["running"] = True
            rt["count"] += 2
            self._transport = transport
            transport.write(self._event("message.start", runtime_id, {}))
            if self.auto_complete and mode == "silent":  # 완료 이벤트가 오지 않는 턴(Hermes 쪽에서는 끝났다)
                rt["total"] += spend
                rt["running"] = False
            elif self.auto_complete:
                def push() -> None:
                    self.finish(runtime_id, spend, mode)
                threading.Thread(target=push).start()
            else:
                rt["pending_spend"] = spend
            return ok({"status": "streaming"})
        return err(-32601, f"unknown method {method}")


def install(sys_modules: dict, gateway: UsageGateway) -> None:
    package = types.ModuleType("tui_gateway")
    package.server = gateway.module
    sys_modules["tui_gateway"] = package
    sys_modules["tui_gateway.server"] = gateway.module


async def drive_turn(adapter: Any, session_ref: Any, turn_request_cls: Any, delivery_id: str, *, stop_after_start: bool = False) -> Any:
    """턴 하나를 끝까지 받는다. 완료 이벤트의 `tokens`(없으면 `"absent"`)를 돌려준다. `stop_after_start`면 시작만 받고 스트림을 닫는다
    (완료 이벤트를 받지 못한 경우: 연결 끊김·엔진이 먼저 끝냄)."""
    stream = adapter.run_turn(turn_request_cls(session_ref, delivery_id, "일"))
    try:
        async for event in stream:
            if stop_after_start and event["type"] == "started":
                return "stopped"
            if event["type"] == "completed":
                return event.get("tokens", "absent")
    finally:
        await stream.aclose()
    return "no-completion"


async def call_order_scenarios(adapter_cls: Any, session_ref_cls: Any, turn_request_cls: Any) -> dict[str, Any]:
    """호출 순서 비교용 시나리오(같은 가짜 위에서 새 판과 기준 커밋 판을 각각 돌린다): 보통 턴, 시작값을 모르는 턴, 4001 턴."""
    import sys

    out: dict[str, Any] = {}
    # 보통: create(새 런타임) 뒤 턴 둘
    gw = UsageGateway()
    install(sys.modules, gw)
    adapter = adapter_cls()
    opened = adapter.open_session("mira", idempotency_key="tsess_a")
    ref = session_ref_cls("mira", opened.hermes_session_id)
    gw.turns = [(100, "ok"), (150, "ok")]
    tokens = [await drive_turn(adapter, ref, turn_request_cls, "dlv_1"), await drive_turn(adapter, ref, turn_request_cls, "dlv_2")]
    out["normal"] = {"methods": gw.methods(), "tokens": tokens}
    # 시작값 모름: info.usage가 없는 resume
    gw = UsageGateway()
    gw.resume_usage = False
    install(sys.modules, gw)
    adapter = adapter_cls()
    ref = session_ref_cls("mira", "stored_saved")
    gw.turns = [(40, "ok"), (25, "ok")]
    tokens = [await drive_turn(adapter, ref, turn_request_cls, "dlv_1"), await drive_turn(adapter, ref, turn_request_cls, "dlv_2")]
    out["unknown"] = {"methods": gw.methods(), "tokens": tokens}
    # 4001: 첫 턴 뒤 런타임이 사라짐 → 다음 턴은 옛 런타임 거절 1회 + 되살린 런타임 성공 1회
    gw = UsageGateway()
    gw.resume_mode = "new"
    install(sys.modules, gw)
    adapter = adapter_cls()
    ref = session_ref_cls("mira", "stored_saved")
    gw.turns = [(100, "ok"), (70, "ok")]
    first = await drive_turn(adapter, ref, turn_request_cls, "dlv_1")
    gw.kill("rt_1")
    gw.new_runtime_total = 0
    second = await drive_turn(adapter, ref, turn_request_cls, "dlv_2")
    out["4001"] = {"methods": gw.methods(), "tokens": [first, second],
                   "submits": [r["params"]["session_id"] for r in gw.requests if r["method"] == "prompt.submit"]}
    return out


def dumps(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True)
