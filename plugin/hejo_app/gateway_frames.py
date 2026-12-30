"""Hermes 공유 게이트웨이(`hermes-gateway-v1`) 이벤트 프레임 → `TurnEvent` 변환(순수 함수, Hermes import 없음).

계약 1.5·2절의 대응을 한 곳에 둔다. 실제 어댑터(`adapter.py`)와 시험용 `FakeHermes`가 같은 변환을 쓰므로
`docs/api-examples/hermes/ws-push-*.json`의 프레임으로 이 변환을 시험할 수 있다.
"""

from __future__ import annotations

from typing import Any, Callable

from .runner import TurnEvent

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
    """Hermes `usage`의 `total`(세션 에이전트의 누적 토큰). 0 이상의 정수가 아니면 `None`. 세부 항목은 읽지 않는다."""
    if not isinstance(usage, dict):
        return None
    total = usage.get("total")
    return total if isinstance(total, int) and not isinstance(total, bool) and total >= 0 else None


def usage_total_from_info(info: Any) -> int | None:
    """`session.resume` 스냅숏 `info.usage.total`(계약 2절 '턴 토큰 측정' 규칙 2). 없으면 `None`(모름)."""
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
    """`tool.complete`가 오류 결과를 담았는지. `is_error`(공유 게이트웨이)와 오류 표시 키만 본다(`args`·결과 원문은 저장하지 않는다)."""
    if payload.get("is_error") is True or payload.get("error"):
        return True
    result = payload.get("result")
    if isinstance(result, dict):
        return bool(result.get("error")) or result.get("success") is False or result.get("status") == "error"
    return False


_PRIVATE_TOOLS = ("hejo_choice", "hejo_device", "hejo_vault_request", "hejo_vault_wait", "hejo_secure_input", "hejo_browser")


def _context(payload: dict[str, Any]) -> str | None:
    value = payload.get("context")
    return value if isinstance(value, str) and value.strip() else None


APPROVAL_CHOICES = ("once", "session", "always", "deny")
SINGLE_QUESTION_ID = "q1"  # `clarify.request` 하나는 문항 하나다. 앱이 보는 문항 id는 늘 이것이다


class FrameTranslator:
    """서버가 보낸 이벤트 프레임 하나를 0개 이상의 `TurnEvent`로 바꾼다.

    허락·질문은 이벤트(`approval.request`·`clarify.request`)로 오고 `prompt_id`가 요청 id다. 풀림(`*.settled`)은 HEJO가 답하지 않은
    요청일 때만 `request_cancelled`가 된다(`answered(prompt_id)`가 참이면 HEJO가 답한 것이라 알릴 것이 없다).
    """

    def __init__(self, answered: Callable[[str], bool] | None = None) -> None:
        self._answered = answered or (lambda _prompt_id: False)
        self._open: set[str] = set()
        self._sealed: set[tuple[str, int]] = set()
        self._running_tool: str | None = None  # 마지막으로 시작했고 아직 끝나지 않은 도구 이름(허락 요청의 도구 이름)

    def translate(self, frame: dict[str, Any]) -> list[TurnEvent]:
        if frame.get("method") != "event":
            return []
        params = frame.get("params") if isinstance(frame.get("params"), dict) else {}
        kind = params.get("type")
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        if kind == "message.start":
            return [{"type": "started"}]
        if kind == "message.delta":
            text = payload.get("text")
            return [{"type": "delta", "text": text}] if isinstance(text, str) and text else []
        if kind == "message.interim":
            text = payload.get("text")
            if payload.get("already_streamed") is not False or not isinstance(text, str) or not text.strip():
                return []
            turn, segment = payload.get("turn_id"), payload.get("segment")
            if isinstance(turn, str) and type(segment) is int:
                if (turn, segment) in self._sealed:
                    return []
                self._sealed.add((turn, segment))
            return [{"type": "interim", "text": text}]
        if kind in ("tool.start", "tool.complete"):
            name = str(payload.get("name") or "tool")
            key = str(payload.get("tool_id") or f"anon:{name}")
            if kind == "tool.start":
                private = name in _PRIVATE_TOOLS
                if name in ("computer_use", "terminal", "tool_call") and payload.get("context"):
                    from .head.mac_motion import calls, contains_input
                    args = payload.get("args")
                    private = contains_input(name, args)
                    if name == "tool_call" and not private:
                        private = any(tool in _PRIVATE_TOOLS for tool, _ in calls(name, args))
                state, context = "running", None if private else _context(payload)
                self._running_tool = name
            else:
                state, context = ("failed" if _tool_failed(payload) else "done"), None
                self._running_tool = None
            # 비공개 도구와 입력 동작 구분에만 인자를 쓴다. 인자·결과 원문은 활동으로 넘기지 않는다.
            return [{"type": "activity", "key": key, "kind": activity_kind(name), "name": name, "context": context, "state": state}]
        if kind == "tool.generating":
            name = str(payload.get("name") or "tool")
            return [{"type": "activity", "key": f"gen:{name}", "kind": activity_kind(name), "name": name, "context": None, "state": "running"}]
        if kind in ("thinking.delta", "reasoning.available"):
            return [{"type": "activity", "key": "thinking", "kind": "thinking", "name": "thinking", "context": None, "state": "running"}]
        if kind == "approval.request":
            prompt_id = str(payload.get("prompt_id") or "")
            self._open.add(prompt_id)
            description = str(payload.get("description") or "")
            choices = payload.get("choices")
            return [{
                "type": "approval",
                "request_id": prompt_id,
                # 공유 게이트웨이의 허락 요청에는 도구 이름·패턴 키가 없다(계약 13절). 도구 이름은 바로 앞에 시작한 도구(`tool.start`)에서,
                # 패턴 키는 위험 패턴 설명(`description`)에서 온다(옛 Hermes도 이 값을 패턴 키로 보냈고 주제 허용 `allow_always_topic`이 이것으로 맞춘다).
                # Hermes가 두 값을 싣게 되면 그 값을 쓴다.
                "tool_name": payload.get("tool_name") or self._running_tool,
                "command": str(payload.get("command") or ""),
                "description": description,
                "pattern_key": payload.get("pattern_key") or description or None,
                "offers": [c for c in choices if c in APPROVAL_CHOICES] if isinstance(choices, list) else [],
            }]
        if kind == "clarify.request":
            prompt_id = str(payload.get("prompt_id") or "")
            self._open.add(prompt_id)
            choices = payload.get("choices")
            return [{
                "type": "question",
                "request_id": prompt_id,
                "questions": [{
                    "qid": SINGLE_QUESTION_ID,  # 한 이벤트에 한 문항이다(요청 id는 `prompt_id`)
                    "question": str(payload.get("question") or ""),
                    "choices": [str(c) for c in choices] if isinstance(choices, list) else None,
                    "multi_select": bool(payload.get("multi_select", False)),
                }],
            }]
        if kind in ("approval.settled", "clarify.settled"):
            prompt_id = str(payload.get("prompt_id") or "")
            if prompt_id not in self._open:
                return []
            self._open.discard(prompt_id)
            if self._answered(prompt_id):
                return []
            return [{"type": "request_cancelled", "request_id": prompt_id, "reason": "cancelled"}]
        if kind == "request.cancel":
            request_id = str(payload.get("id", ""))
            return [{"type": "request_cancelled", "request_id": request_id, "reason": str(payload.get("reason") or "cancelled")}]
        if kind == "session.usage":
            usage = usage_from_payload(payload.get("usage"))
            return [{"type": "usage", **usage}] if usage is not None else []
        if kind == "message.complete":
            status = payload.get("status")
            if status not in ("complete", "error", "interrupted"):
                # 시작 전에 끝난 접수의 완료에는 `status`가 없다. `steered`의 답은 실행 중이던 차례에 있다(계약 2절 **접수 구분**).
                status = "interrupted" if status is None and payload.get("outcome") == "cancelled" else "complete"
            error = payload.get("error") or payload.get("failure_reason") or (payload.get("warning") if status == "error" else None)
            return [{
                "type": "completed",
                "status": status,
                "text": str(payload.get("text") or ""),
                "error": str(error) if error else None,
                "usage": usage_from_payload(payload.get("usage")),
            }]
        return []
