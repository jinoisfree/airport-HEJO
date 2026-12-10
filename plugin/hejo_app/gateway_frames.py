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
