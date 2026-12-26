"""아이폰 알림의 종류와 문구. 원본은 맥 앱의 `NotificationPolicy.swift`와 `SilentReply.swift`이고 `test_push.py`가 둘을 읽어 대조한다."""

from __future__ import annotations

import secrets
from dataclasses import dataclass
from typing import Any

TITLES = {
    "approval": "허락이 필요해요",
    "question": "질문이 있어요",
    "completed": "답이 끝났어요",
    "failed": "답하지 못했어요",
}
KINDS = tuple(TITLES)
SCHEDULE_TITLES = {"completed": "예약 결과가 왔어요", "failed": "예약을 마치지 못했어요"}
OPEN_BODY = "대화를 열어 확인하세요"

# 조용한 답(Hermes의 '답하지 않음' 표시)
SILENT_MARKERS = frozenset({"[silent]", "silent", "no_reply", "no reply"})
SILENT_MAX_BYTES = 64
# Swift의 `.whitespacesAndNewlines`. 파이썬의 `strip()`은 폭 없는 공백(U+200B)을 남기고 U+001C~U+001F를 떼어 맥과 달라진다.
_BLANK = "\t\n\x0b\x0c\r \x85\xa0\u1680" + "".join(map(chr, range(0x2000, 0x200C))) + "\u2028\u2029\u202f\u205f\u3000"


@dataclass(frozen=True)
class Notice:
    id: str
    kind: str
    title: str
    body: str
    topic_id: str | None
    pending_id: str | None = None  # 허락·질문이면 보내기 직전에 아직 대기 중인지 본다

    @property
    def ttl(self) -> int:
        return 3600 if self.pending_id else 24 * 3600

    @property
    def urgency(self) -> str:
        return "high" if self.pending_id else "normal"


def silent(message: dict[str, Any]) -> bool:
    """맥이 말풍선도 알림도 만들지 않는 답. 실패한 답과 카드가 붙은 답은 숨기지 않는다."""
    if message["state"] == "failed" or message["author_kind"] != "agent" or message["card"] is not None or message.get("sms_cards"):
        return False
    text = message["text"]
    return len(text.encode("utf-8", "replace")) <= SILENT_MAX_BYTES and text.strip(_BLANK).lower() in SILENT_MARKERS


def notice(event_type: str, data: dict[str, Any]) -> Notice | None:
    """이벤트 → 알림. 알림거리가 아니면 `None`. 대화 내용과 주제 제목은 담지 않는다. 허락·질문은 답할 주제(계약 5절 `origin`)를 연다."""
    if event_type in ("approval.requested", "question.requested"):
        pending = data["pending"]
        if pending["state"] != "pending":
            return None
        kind = event_type.partition(".")[0]
        answer_topic = (pending.get("origin") or {}).get("topic_id") or pending["topic_id"]
        return Notice(f"{kind}:{pending['id']}", kind, f"{pending['profile']} · {TITLES[kind]}", pending["flight_code"],
                      answer_topic, pending["id"])
    if event_type == "message.created":
        message = data["message"]
        schedule = message.get("schedule")
        if schedule is None:
            return None
        kind = "completed" if schedule["ok"] else "failed"
        return Notice(f"schedule:{message['id']}", kind, f"{schedule['profile']} · {SCHEDULE_TITLES[kind]}", OPEN_BODY, data["topic_id"])
    if event_type != "message.completed":
        return None
    message = data["message"]
    kind = message["state"]
    if kind not in ("completed", "failed") or silent(message):
        return None
    profile = message["author_profile"] or data["delivery"]["recipient_profile"]
    return Notice(f"{kind}:{message['id']}", kind, f"{profile} · {TITLES[kind]}", OPEN_BODY, data["topic_id"])


def test_notice() -> Notice:
    return Notice(f"test:{secrets.token_hex(8)}", "test", "HEJO · 시험 알림", "알림이 켜져 있어요", None)
