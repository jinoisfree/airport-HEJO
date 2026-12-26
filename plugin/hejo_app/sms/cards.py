"""문자 확인 카드. 표 `head_sms_cards`(계약 10절)의 유일한 읽기·쓰기 주체이고, 문자를 보내는 유일한 곳이다.

문자는 되돌릴 수 없으므로 한 카드는 많아야 한 번 나간다.
- `waiting` → `sending`을 DB에 확정한 스레드만 도우미를 부른다. 그 밖의 부름은 지금 상태만 받는다.
- `sending`에서 `waiting`으로 돌아가는 길은 없다. 결과를 모르면 `unconfirmed`로 끝내고 다시 보내지 않는다.
- 만료와 `stale`은 `waiting`만 닫는다.
"""

from __future__ import annotations

import json
import logging
from datetime import timedelta
from typing import Any, Callable

from .. import errors
from ..clock import format_ts
from ..constants import HEAD_SMS_CARD_HOURS
from ..ids import new_id
from ..store import Store
from . import CHANGED, HELP
from .client import Link, LinkError

log = logging.getLogger("hejo_app")


def _view(card: dict[str, Any]) -> dict[str, Any]:
    """`SmsCard`(계약 5절)."""
    view = {name: card[name] for name in ("id", "name", "handle", "text", "state", "created_at", "resolved_at")}
    view["is_group"] = bool(card["is_group"])
    if card["note"]:
        view["note"] = card["note"]
    return view


def target_of(chat: dict[str, Any]) -> dict[str, Any]:
    """도우미의 대화 → 카드의 받는 사람."""
    handles = chat["handles"]
    handle = f"{len(handles)}명" if chat["is_group"] else (handles[0] if handles else chat["name"])
    return {"chat_id": chat["chat_id"], "name": chat["name"], "handle": handle, "is_group": chat["is_group"]}


class Cards:
    def __init__(self, store: Store, link: Link, head: Callable[[], str], enabled: Callable[[], bool]):
        self.store, self.link = store, link
        self.head, self.enabled = head, enabled  # 지금 헤드의 프로필(없으면 ""), 문자 사용이 켜져 있는가

    # -- 읽기 -----------------------------------------------------------------------------------------------------------
    def _all(self, where: str, params: tuple = ()) -> list[dict[str, Any]]:
        return [dict(row) for row in self.store.all(f"SELECT * FROM head_sms_cards WHERE {where} ORDER BY seq", params)]

    def _get(self, card_id: str) -> dict[str, Any] | None:
        return next(iter(self._all("id = ?", (card_id,))), None)

    def views_of(self, delivery_id: str) -> list[dict[str, Any]]:
        """그 전달의 답에 붙는 `SmsCard[]`(만든 순서)."""
        return [_view(card) for card in self._all("delivery_id = ?", (delivery_id,))]

    def waiting_topics(self) -> list[str]:
        """기다리는 카드가 있는 주제들."""
        return list(dict.fromkeys(card["topic_id"] for card in self._all("state = 'waiting'")))

    # -- 만들기 ---------------------------------------------------------------------------------------------------------
    def add(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, target: dict[str, Any], text: str,
            note: str | None) -> dict[str, Any]:
        """카드만 만든다. `target`은 `{"chat_id"}` 또는 `{"to"}`에 도우미가 준 `name`·`handle`·`is_group`을 더한 것이다."""
        key = "chat_id" if "chat_id" in target else "to"
        where = json.dumps({key: target[key]}, sort_keys=True)
        with self.store.txn():
            same = self._all("topic_id = ? AND origin_key = ? AND target = ? AND text = ? AND state != 'stale'",
                             (topic_id, origin_key, where, text))
            if same:  # 같은 부탁의 재시도. 이미 보냈거나 취소한 카드도 그대로 준다. 답을 다시 시도했으면 새 답으로 옮긴다
                self.store.run("UPDATE head_sms_cards SET delivery_id = ? WHERE id = ?", (delivery_id, same[0]["id"]))
                return _view(same[0])
            self._close("stale", "state = 'waiting' AND topic_id = ? AND origin_key = ? AND target = ?", (topic_id, origin_key, where))
            values = {
                "id": new_id("sms_card"), "head_profile": head_profile, "topic_id": topic_id, "delivery_id": delivery_id,
                "origin_key": origin_key, "target": where, "name": target["name"], "handle": target["handle"],
                "is_group": int(target["is_group"]), "text": text, "note": note, "state": "waiting",
                "created_at": self.store.now_ts(),
            }
            self.store.run(f"INSERT INTO head_sms_cards ({', '.join(values)}) VALUES ({', '.join('?' * len(values))})",
                           tuple(values.values()))
            return _view(self._get(values["id"]))

    # -- 답하기 ---------------------------------------------------------------------------------------------------------
    def answer(self, card_id: str, action: str) -> dict[str, Any]:
        """카드의 단추. 도우미를 기다리는 막히는 호출이다. 바깥 트랜잭션 안에서 부르지 않는다."""
        if action not in ("send", "deny"):
            raise errors.invalid_request("action은 send, deny 중 하나여야 합니다.", "action")
        with self.store.txn():
            card = self._get(card_id)
            if card is None:
                raise errors.sms_card_not_found()
            claimed = False
            if card["state"] == "waiting":
                if action == "deny":
                    state = "denied"
                else:
                    claimed = self._can_send(card)
                    state = "sending" if claimed else "expired"
                card = self._move(card, "waiting", state)
        if claimed:  # 여기서는 `sending`이 이미 확정돼 있다
            state, note = self._send(card)
            card = self._move(card, "sending", state, note)
        return {"card": _view(card), "topic_id": card["topic_id"]}

    def _can_send(self, card: dict[str, Any]) -> bool:
        return card["created_at"] > self._cutoff() and card["head_profile"] == self.head() and self.enabled()

    def _send(self, card: dict[str, Any]) -> tuple[str, str | None]:
        """도우미로 한 번 보내고 (상태, 바꿀 note)를 준다. 보내지 못한 것이 확실할 때만 `failed`다."""
        target = json.loads(card["target"])
        refused = self._refusal(card, target)
        if refused is not None:
            return "failed", refused
        try:
            if self.link.call("send", **target, text=card["text"]).get("sent") is True:
                return "sent", None
            log.warning("문자 보내기 결과를 확인하지 못했습니다: 모르는 답")
        except LinkError as exc:
            log.warning("문자를 보내지 못했습니다: %s", exc.code)
            if not exc.maybe_sent:
                return "failed", HELP.get(exc.code, HELP["failed"])
        except Exception as exc:  # noqa: BLE001 - 보냈는지 모른다. 오류 글에는 문자 내용이 있을 수 있어 종류만 적는다
            log.warning("문자 보내기 결과를 확인하지 못했습니다: %s", type(exc).__name__)
        return "unconfirmed", None

    def _refusal(self, card: dict[str, Any], target: dict[str, Any]) -> str | None:
        """보내면 안 되는 까닭. 메시지 앱의 기록이 새로 만들어지면 대화 번호가 다른 사람의 것이 되므로 보내기 직전에 상대를 다시 본다."""
        if "chat_id" not in target:
            return None
        try:
            now = target_of(self.link.call("chats", limit=1, unread_only=False, **target)["chats"][0])
        except LinkError as exc:
            log.warning("문자를 보내지 못했습니다: %s", exc.code)
            return HELP.get(exc.code, HELP["failed"])
        except Exception as exc:  # noqa: BLE001 - 아직 보내지 않았다. 오류 글에는 문자 내용이 있을 수 있어 종류만 적는다
            log.warning("문자를 보낼 대화를 확인하지 못했습니다: %s", type(exc).__name__)
            return HELP["failed"]
        same = now["handle"] == card["handle"] and now["is_group"] == bool(card["is_group"])
        if now["is_group"]:  # 단체의 `handle`은 사람 수뿐이다
            same = same and now["name"] == card["name"]
        return None if same else CHANGED

    def _move(self, card: dict[str, Any], before: str, state: str, note: str | None = None) -> dict[str, Any]:
        """상태가 아직 `before`인 행만 바꾸고 지금 카드를 준다. 그 사이 주제가 지워져 행이 없으면 마지막 상태를 준다."""
        after = {"state": state, "note": note or card["note"], "resolved_at": None if state == "sending" else self.store.now_ts()}
        self.store.run("UPDATE head_sms_cards SET state = ?, note = ?, resolved_at = ? WHERE id = ? AND state = ?",
                       (*after.values(), card["id"], before))
        return self._get(card["id"]) or {**card, **after}

    # -- 닫기(바뀐 주제 id를 준다) ----------------------------------------------------------------------------------------
    def _close(self, state: str, where: str, params: tuple = ()) -> list[str]:
        with self.store.txn():
            topics = list(dict.fromkeys(card["topic_id"] for card in self._all(where, params)))
            if topics:
                self.store.run(f"UPDATE head_sms_cards SET state = ?, resolved_at = ? WHERE {where}",
                               (state, self.store.now_ts(), *params))
        return topics

    def _cutoff(self) -> str:
        """이때까지 만든 카드는 기한이 지났다."""
        return format_ts(self.store.clock.now() - timedelta(hours=HEAD_SMS_CARD_HOURS))

    def expire_topic(self, topic_id: str) -> list[str]:
        """주제 보관."""
        return self._close("expired", "state = 'waiting' AND topic_id = ?", (topic_id,))

    def expire_all(self) -> list[str]:
        """헤드 교체, 문자 사용 끔."""
        return self._close("expired", "state = 'waiting'")

    def tick(self) -> list[str]:
        """기한이 지난 카드."""
        return self._close("expired", "state = 'waiting' AND created_at <= ?", (self._cutoff(),))

    def recover(self) -> list[str]:
        """서버가 시작될 때 한 번: 보내는 중에 꺼진 카드는 보냈는지 모른다."""
        return self._close("unconfirmed", "state = 'sending'")
