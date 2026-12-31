"""아이폰 알림의 종류와 문구. 원본은 맥 앱의 `NotificationPolicy.swift`와 `SilentReply.swift`이고 `test_push.py`가 둘을 읽어 대조한다.

고객 카드와 고르기 카드의 아이폰 알림은 웹앱의 `push.js`와 같이 판정한다(계약 6절)."""

from __future__ import annotations

import re
import secrets
from dataclasses import dataclass
from typing import Any

from ..constants import CUSTOMER_ALERT_MAX_CHARS, CUSTOMER_CARD_ALERT_BADGES, CUSTOMER_CARD_ASK_LABELS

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
_BLANKS = re.compile(f"[{_BLANK}]+")

CARD_KINDS = dict(zip(CUSTOMER_CARD_ASK_LABELS, ("approval", "question")))  # 답을 기다리는 고객 카드의 버튼 글자 → 알림 종류
CARD_TITLE = "고객 카드"


@dataclass(frozen=True)
class Notice:
    id: str
    kind: str
    title: str
    body: str
    topic_id: str | None
    pending_id: str | None = None  # 허락·질문이면 보내기 직전에 아직 대기 중인지 본다
    card_id: str | None = None  # 답을 기다리는 고객 카드의 글이면 보내기 직전에 아직 주제의 마지막 글인지 본다
    choice_message_id: str | None = None  # 이 글에 유효한 고르기 대기가 하나라도 있어야 보낸다

    @property
    def ttl(self) -> int:
        return 3600 if self.pending_id else 24 * 3600

    @property
    def urgency(self) -> str:
        return "high" if self.kind in ("approval", "question") else "normal"  # 사용자의 답을 기다린다


def silent(message: dict[str, Any]) -> bool:
    """맥이 말풍선도 알림도 만들지 않는 답. 실패한 답과 카드가 붙은 답은 숨기지 않는다."""
    if (message["state"] == "failed" or message["author_kind"] != "agent" or message["card"] is not None
            or message.get("sms_cards") or message.get("choice_cards")):
        return False
    text = message["text"]
    return len(text.encode("utf-8", "replace")) <= SILENT_MAX_BYTES and text.strip(_BLANK).lower() in SILENT_MARKERS


def _brief(text: str) -> str:
    return _BLANKS.sub(" ", text).strip(" ")[:CUSTOMER_ALERT_MAX_CHARS]


def _children(parent: dict[str, Any], key: str) -> list[dict[str, Any]]:
    found = parent.get(key)
    return [child for child in found if isinstance(child, dict)] if isinstance(found, list) else []


def _read_card(card: dict[str, Any]) -> tuple[str, str]:
    """(첫 표지, 앞부분). 없으면 빈 글이다. 카드는 고객 채널이 쓴 그대로 오므로 모르는 모양은 건너뛴다."""
    badge = caption = customer = ""
    in_customer = False
    for item in (item for block in _children(card, "cards") for section in _children(block, "sections") for item in _children(section, "items")):
        text, role = item.get("text"), item.get("role")
        if not isinstance(text, str):
            continue
        if item.get("kind") == "badge":
            badge = badge or text
        elif role == "caption":
            in_customer = in_customer or text == "고객" or text.startswith("고객 (")
            if badge:
                caption = caption or _brief(text)
        elif role == "body" and in_customer:
            customer = customer or _brief(text)
    return badge, customer or caption


def _card_notice(message: dict[str, Any], topic_id: str, topic_title: str | None) -> Notice | None:
    """고객 채널에서 가져온 카드 → 알림(계약 6절의 표). 고객 이름과 글이 들어 있으므로 기록하지 않는다."""
    card = message.get("card")
    if not isinstance(card, dict) or message["author_kind"] != "agent" or message["delivery_id"] is not None:
        return None
    badge, front = _read_card(card)
    buttons = card.get("next") if isinstance(card.get("next"), list) else []
    asked = next((kind for label, kind in CARD_KINDS.items() if label in buttons), None)
    kind = asked or CUSTOMER_CARD_ALERT_BADGES.get(badge)
    if kind is None:
        return None
    return Notice(f"card:{message['id']}", kind, f"{message['author_profile']} · {_brief(badge) or CARD_TITLE}",
                  ": ".join(filter(None, (topic_title, front))) or OPEN_BODY, topic_id, card_id=message["id"] if asked else None)


def notice(event_type: str, data: dict[str, Any], topic_title: str | None = None) -> Notice | None:
    """이벤트 → 알림. 알림거리가 아니면 `None`. 대화 내용과 주제 제목은 고객 채널의 카드에만 담는다. 허락·질문은 답할 주제(계약 5절 `origin`)를 연다."""
    if event_type in ("approval.requested", "question.requested"):
        pending = data["pending"]
        if pending["state"] != "pending":
            return None
        kind = event_type.partition(".")[0]
        answer_topic = (pending.get("origin") or {}).get("topic_id") or pending["topic_id"]
        return Notice(f"{kind}:{pending['id']}", kind, f"{pending['profile']} · {TITLES[kind]}", pending["flight_code"],
                      answer_topic, pending["id"])
    if event_type not in ("message.created", "message.completed"):
        return None
    message = data["message"]
    if message.get("reply_part"):
        return None
    schedule = message.get("schedule")
    if message.get("choice_cards"):
        # 예약은 생성 때, 대화는 완료 때만. 같은 글의 일반 알림이나 카드 내용은 내보내지 않는다.
        if (event_type != ("message.created" if schedule else "message.completed")
                or message.get("author_kind") != "agent" or message.get("state") != "completed"
                or not any(card.get("state") == "waiting" for card in _children(message, "choice_cards"))):
            return None
        profile = message.get("author_profile") or (schedule or {}).get("profile") or data["delivery"]["recipient_profile"]
        return Notice(f"choice:{message['id']}", "question", f"{profile} · {TITLES['question']}", OPEN_BODY,
                      data["topic_id"], choice_message_id=message["id"])
    if event_type == "message.created":
        if schedule is None:
            return _card_notice(message, data["topic_id"], topic_title)
        kind = "completed" if schedule["ok"] else "failed"
        return Notice(f"schedule:{message['id']}", kind, f"{schedule['profile']} · {SCHEDULE_TITLES[kind]}", OPEN_BODY, data["topic_id"])
    kind = message["state"]
    if kind not in ("completed", "failed") or silent(message):
        return None
    profile = message["author_profile"] or data["delivery"]["recipient_profile"]
    return Notice(f"{kind}:{message['id']}", kind, f"{profile} · {TITLES[kind]}", OPEN_BODY, data["topic_id"])


def test_notice() -> Notice:
    return Notice(f"test:{secrets.token_hex(8)}", "test", "HEJO · 시험 알림", "알림이 켜져 있어요", None)
