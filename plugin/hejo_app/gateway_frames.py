"""Hermes `tui_gateway` JSON-RPC 프레임 ↔ `TurnEvent`·설정 호출 변환(순수 함수, Hermes import 없음).

계약 1.5·1.6·2절의 대응을 한 곳에 둔다. 실제 어댑터(`adapter.py`)와 시험용 `FakeHermes`가 같은 변환을 쓰므로
`docs/api-examples/hermes/`의 프레임으로 이 변환을 시험할 수 있다. 실제 Hermes에서의 동작은 `[미확인 U3]`이다.
"""

from __future__ import annotations

from typing import Any

from .runner import RunnerSettings, TurnEvent

# 계약 1.6절: HEJO 추론 수준 → Hermes `reasoning` 값
REASONING_TO_HERMES = {"low": "low", "medium": "medium", "high": "high", "max": "max"}


def usage_from_payload(usage: Any) -> dict[str, int | None] | None:
    """Hermes `usage`(`context_used`·`context_max`는 선택 항목) → `{used, limit}`. 둘 다 없으면 `None`."""
    if not isinstance(usage, dict):
        return None
    used = usage.get("context_used")
    limit = usage.get("context_max")
    used = used if isinstance(used, int) and not isinstance(used, bool) else None
    limit = limit if isinstance(limit, int) and not isinstance(limit, bool) and limit > 0 else None
    if used is None and limit is None:
        return None
    return {"used": used, "limit": limit}


def _usage_total(usage: Any) -> int | None:
    """Hermes `usage`의 `total`(런타임 세션의 누적 토큰). 0 이상의 정수가 아니면 `None`. 세부 항목은 읽지 않는다."""
    if not isinstance(usage, dict):
        return None
    total = usage.get("total")
    return total if isinstance(total, int) and not isinstance(total, bool) and total >= 0 else None


def usage_total_from_info(info: Any) -> int | None:
    """`session.resume` 응답 `info.usage.total`(계약 2절 '턴 토큰 측정' 규칙 2). 없으면 `None`(모름)."""
    return _usage_total(info.get("usage")) if isinstance(info, dict) else None


def usage_total_from_frame(frame: Any) -> int | None:
    """`message.complete` 이벤트 프레임의 `usage.total`(턴 끝의 누적값, 끝값). 다른 프레임이거나 값이 없으면 `None`."""
    if not isinstance(frame, dict) or frame.get("method") != "event":
        return None
    params = frame.get("params") if isinstance(frame.get("params"), dict) else {}
    if params.get("type") != "message.complete":
        return None
    payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
    return _usage_total(payload.get("usage"))


def activity_kind(name: str) -> str:
    """도구 이름이 `skill`로 시작하면(`skill_view` 등) 스킬, 아니면 도구(SPEC 4절)."""
    return "skill" if name.startswith("skill") else "tool"


def _tool_failed(payload: dict[str, Any]) -> bool:
    """`tool.complete`가 오류 결과를 담았는지. 결과 원문은 보지 않고 오류 표시 키만 본다(`args`·결과는 저장하지 않는다)."""
    if payload.get("error"):
        return True
    result = payload.get("result")
    if isinstance(result, dict):
        return bool(result.get("error")) or result.get("success") is False or result.get("status") == "error"
    return False


def _context(payload: dict[str, Any]) -> str | None:
    value = payload.get("context")
    return value if isinstance(value, str) and value.strip() else None


class FrameTranslator:
    """서버가 보낸 프레임 하나를 0개 이상의 `TurnEvent`로 바꾼다.

    서버 요청 프레임의 JSON-RPC `id`와 허락의 `request_id`가 다르므로(`request.cancel`은 RPC id를 가리킴)
    둘의 대응을 기억한다.
    """

    def __init__(self) -> None:
        self._rpc_to_request: dict[str, str] = {}

    def translate(self, frame: dict[str, Any]) -> list[TurnEvent]:
        method = frame.get("method")
        params = frame.get("params") if isinstance(frame.get("params"), dict) else {}
        if method == "event":
            return self._event(params)
        if method == "approval" and "id" in frame:
            request_id = str(params.get("request_id") or frame["id"])
            self._rpc_to_request[str(frame["id"])] = request_id
            return [{
                "type": "approval",
                "request_id": request_id,
                "tool_name": params.get("tool_name"),
                "command": params.get("command") or "",
                "description": params.get("description") or "",
                "pattern_key": params.get("pattern_key"),
                "offers": [c for c in (params.get("choices") or []) if c in ("once", "session", "always", "deny")],
            }]
        if method == "clarify" and "id" in frame:
            request_id = str(frame["id"])
            self._rpc_to_request[request_id] = request_id
            return [{
                "type": "question",
                "request_id": request_id,
                "questions": [
                    {
                        "qid": str(q.get("qid")),
                        "question": str(q.get("question", "")),
                        "choices": list(q["choices"]) if isinstance(q.get("choices"), list) else None,
                        "multi_select": bool(q.get("multi_select", False)),
                    }
                    for q in (params.get("questions") or [])
                    if isinstance(q, dict)
                ],
            }]
        return []

    def _event(self, params: dict[str, Any]) -> list[TurnEvent]:
        kind = params.get("type")
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        if kind == "message.start":
            return [{"type": "started"}]
        if kind == "message.delta":
            return [{"type": "delta", "text": str(payload.get("text", ""))}]
        if kind in ("tool.start", "tool.complete"):
            name = str(payload.get("name") or "tool")
            key = str(payload.get("tool_id") or f"anon:{name}")
            if kind == "tool.start":
                state, context = "running", _context(payload)
            else:
                state, context = ("failed" if _tool_failed(payload) else "done"), None
            # `args`와 결과 원문은 읽지 않는다(SPEC 4절: 저장·전송하지 않는다).
            return [{"type": "activity", "key": key, "kind": activity_kind(name), "name": name, "context": context, "state": state}]
        if kind == "tool.generating":
            name = str(payload.get("name") or "tool")
            return [{"type": "activity", "key": f"gen:{name}", "kind": activity_kind(name), "name": name, "context": None, "state": "running"}]
        if kind in ("thinking.delta", "reasoning.available"):
            return [{"type": "activity", "key": "thinking", "kind": "thinking", "name": "thinking", "context": None, "state": "running"}]
        if kind == "request.cancel":
            rpc_id = str(payload.get("id", ""))
            return [{
                "type": "request_cancelled",
                "request_id": self._rpc_to_request.get(rpc_id, rpc_id),
                "reason": str(payload.get("reason") or "cancelled"),
            }]
        if kind == "session.usage":
            usage = usage_from_payload(payload.get("usage"))
            if usage is None:
                return []
            return [{"type": "usage", **usage}]
        if kind == "message.complete":
            status = payload.get("status")
            if status not in ("complete", "error", "interrupted"):
                status = "complete"
            error = payload.get("error")
            return [{
                "type": "completed",
                "status": status,
                "text": str(payload.get("text", "")),
                "error": str(error) if error else None,
                "usage": usage_from_payload(payload.get("usage")),
            }]
        return []


def config_set_calls(settings: RunnerSettings) -> list[tuple[str, str]]:
    """`RunnerSettings` → Hermes `config.set`의 (key, value) 목록(계약 1.6절). `None` 항목은 부르지 않는다."""
    calls: list[tuple[str, str]] = []
    if settings.model is not None:
        calls.append(("model", f"{settings.model.id} --provider {settings.model.provider}"))
    if settings.reasoning is not None:
        calls.append(("reasoning", REASONING_TO_HERMES[settings.reasoning]))
    if settings.yolo is not None:
        calls.append(("yolo", "on" if settings.yolo else "off"))
    return calls
