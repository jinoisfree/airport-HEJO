"""표 `head_setting_changes`(계약 10절)의 유일한 읽기·쓰기 주체. 값 검사와 적용은 하지 않는다(`desk.py`의 일).

변경 하나는 dict로 다룬다: 표의 열 그대로이고 `at`은 `At`, `before`·`after`는 값(모르는 이전 값은 `UNKNOWN`)이다. 바꾸는 메서드는 바뀐
dict를 돌려준다. 주제가 지워져 행이 사라졌어도 마지막 상태를 답할 수 있다.
"""

from __future__ import annotations

import json
from dataclasses import asdict
from typing import Any, Callable, Iterable

from ..ids import new_id
from ..store import Store
from .row import UNKNOWN, At

FINAL_STATES = ("applied", "denied", "expired", "stale", "failed", "undone")
HEAD_KEY = "head.profile"  # 헤드를 바꾼 줄. 헤드가 바뀐 뒤에도 그 줄만 되돌릴 수 있다

# 열 `undoable`
NO_UNDO, CAN_UNDO, UNDOING = 0, 1, 2  # UNDOING: 이전 값을 맥에 보냈고 결과를 기다린다


def _dump(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True)


def dump_at(at: At) -> str:
    """같은 대상이면 글자까지 같은 JSON."""
    return _dump({name: value for name, value in asdict(at).items() if value})


class Changes:
    def __init__(self, store: Store, head: Callable[[], str] = lambda: ""):
        self.store, self.head = store, head  # `head`: 지금 헤드의 프로필(없으면 "")

    # -- 읽기 -----------------------------------------------------------------------------------------------------------
    def _all(self, where: str, params: tuple = ()) -> list[dict[str, Any]]:
        return [self._load(row) for row in self.store.all(f"SELECT * FROM head_setting_changes WHERE {where} ORDER BY seq", params)]

    def _one(self, where: str, params: tuple) -> dict[str, Any] | None:
        return next(iter(self._all(where, params)), None)

    @staticmethod
    def _load(row: Any) -> dict[str, Any]:
        change = dict(row)
        before, after = change.pop("before_value"), change.pop("after_value")
        return {**change, "at": At(**json.loads(change["at"])), "after": json.loads(after),
                "before": UNKNOWN if before is None else json.loads(before)}

    def get(self, change_id: str) -> dict[str, Any] | None:
        return self._one("id = ?", (change_id,))

    def find(self, topic_id: str, origin_key: str, digest: str) -> dict[str, Any] | None:
        """같은 사용자 글의 같은 부탁."""
        return self._one("topic_id = ? AND origin_key = ? AND digest = ?", (topic_id, origin_key, digest))

    def is_replaced(self, change: dict[str, Any]) -> bool:
        """같은 항목·대상을 그 뒤에 다시 바꾼 줄이 있는가."""
        return self._one("key = ? AND at = ? AND seq > ? AND state IN ('applied', 'sent')",
                         (change["key"], dump_at(change["at"]), change["seq"])) is not None

    def card(self, card_id: str) -> list[dict[str, Any]]:
        return self._all("card_id = ?", (card_id,))

    def open_of(self, key: str, at: At) -> list[dict[str, Any]]:
        """같은 항목·대상에서 아직 끝나지 않은 줄(카드 대기, 맥에 보냄, 되돌리는 중)."""
        return self._all("key = ? AND at = ? AND (state IN ('waiting', 'sent') OR (state = 'applied' AND undoable = ?))",
                         (key, dump_at(at), UNDOING))

    def old_mac_runs(self, cutoff: str) -> list[dict[str, Any]]:
        """보낸 지 오래됐는데 결과가 없는 맥 전용 실행."""
        return self._all("state = 'sent' AND mac_only = 1 AND sent_at <= ?", (cutoff,))

    def can_undo(self, change: dict[str, Any]) -> bool:
        return (change["state"] == "applied" and change["undoable"] == CAN_UNDO
                and (change["key"] == HEAD_KEY or change["head_profile"] == self.head()))

    def view(self, change: dict[str, Any]) -> dict[str, Any]:
        """`SettingChange`(계약 5절)."""
        view = {name: change[name] for name in ("id", "card_id", "key", "label", "target_label", "before_label", "after_label")}
        view |= {"area": "app" if change["area"] == "app" else "server", "state": change["state"], "can_undo": self.can_undo(change)}
        if change["mac_only"]:
            view["mac_only"] = True
        if change["note"]:
            view["note"] = change["note"]
        return view | {"created_at": change["created_at"], "resolved_at": change["resolved_at"]}

    def views_of(self, delivery_id: str) -> list[dict[str, Any]]:
        """그 전달의 답에 붙는 `SettingChange[]`(계약 5절, 만든 순서)."""
        return [self.view(change) for change in self._all("delivery_id = ?", (delivery_id,))]

    def _topics(self, where: str, params: tuple = ()) -> list[str]:
        return [row["topic_id"] for row in
                self.store.all(f"SELECT DISTINCT topic_id FROM head_setting_changes WHERE {where}", params)]

    def waiting_topics(self) -> list[str]:
        """기다리는 카드가 있는 주제들."""
        return self._topics("state = 'waiting'")

    def requesting_topics(self) -> list[str]:
        """맥 앱에 보냈고 결과를 기다리는 줄(`sent`, 되돌리는 중)이 있는 주제들."""
        return self._topics("state = 'sent' OR (state = 'applied' AND undoable = ?)", (UNDOING,))

    # -- 쓰기 -----------------------------------------------------------------------------------------------------------
    def _card_of(self, delivery_id: str) -> str | None:
        """그 전달의 카드 id. 한 전달의 카드 줄은 모두 같은 카드에 묶인다."""
        return self.store.scalar("SELECT card_id FROM head_setting_changes WHERE delivery_id = ? AND card_id IS NOT NULL "
                                 "ORDER BY seq LIMIT 1", (delivery_id,))

    def add(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, digest: str, key: str, area: str, at: At,
            label: str, target_label: str, before: Any, after: Any, before_label: str, after_label: str, note: str | None,
            mac_only: bool, undoable: bool, state: str) -> dict[str, Any]:
        now = self.store.now_ts()
        values = {
            "id": new_id("setting_change"),
            "card_id": (self._card_of(delivery_id) or new_id("setting_card")) if state == "waiting" else None,
            "head_profile": head_profile, "topic_id": topic_id, "delivery_id": delivery_id, "origin_key": origin_key, "digest": digest,
            "key": key, "area": area, "at": dump_at(at), "label": label, "target_label": target_label,
            "before_value": None if before is UNKNOWN else _dump(before), "after_value": _dump(after),
            "before_label": before_label, "after_label": after_label, "note": note, "mac_only": int(mac_only),
            "undoable": CAN_UNDO if undoable else NO_UNDO, "state": state, "created_at": now,
            "sent_at": now if state == "sent" else None,
        }
        self.store.run(f"INSERT INTO head_setting_changes ({', '.join(values)}) VALUES ({', '.join('?' * len(values))})",
                       tuple(values.values()))
        return self.get(values["id"])

    def _update(self, change: dict[str, Any], **fields: Any) -> dict[str, Any]:
        self.store.run(f"UPDATE head_setting_changes SET {', '.join(f'{name} = ?' for name in fields)} WHERE id = ?",
                       (*fields.values(), change["id"]))
        return {**change, **fields}

    def set_state(self, change: dict[str, Any], state: str, **fields: Any) -> dict[str, Any]:
        """상태를 바꾼다. `fields`는 함께 바꿀 `note`·`undoable`."""
        now = self.store.now_ts()
        if state == "sent":
            fields["sent_at"] = now
        if state == "waiting":
            fields["card_id"] = self._card_of(change["delivery_id"]) or new_id("setting_card")
        return self._update(change, state=state, resolved_at=now if state in FINAL_STATES else None, **fields)

    def set_undo(self, change: dict[str, Any], undoable: int, **fields: Any) -> dict[str, Any]:
        return self._update(change, undoable=undoable, **fields)

    def move(self, change: dict[str, Any], delivery_id: str) -> dict[str, Any]:
        """재시도: 줄을 지금 전달의 답으로 옮긴다. 그 답에 이미 다른 카드가 있으면 그 카드에 합친다."""
        if change["delivery_id"] == delivery_id:
            return change
        card_id = change["card_id"] and (self._card_of(delivery_id) or change["card_id"])
        return self._update(change, delivery_id=delivery_id, card_id=card_id)

    def expire(self, where: str, params: tuple, *, keep: Iterable[str]) -> list[str]:
        """조건에 맞는 `waiting`을 `expired`로 닫고 바뀐 주제들을 돌려준다. `keep`은 지금 적용 중인 줄이다."""
        kept = set(keep)
        closed = [self.set_state(change, "expired") for change in self._all(f"state = 'waiting' AND {where}", params)
                  if change["id"] not in kept]
        return list(dict.fromkeys(change["topic_id"] for change in closed))

    def expire_older(self, cutoff: str, *, keep: Iterable[str]) -> list[str]:
        return self.expire("created_at <= ?", (cutoff,), keep=keep)

    def expire_topic(self, topic_id: str, *, keep: Iterable[str]) -> list[str]:
        return self.expire("topic_id = ?", (topic_id,), keep=keep)

    def leave_head(self, previous: str, *, keep: Iterable[str]) -> list[str]:
        """헤드가 바뀌었다: 이전 헤드의 카드를 닫고 되돌리기를 없앤다. 헤드를 바꾸는 중인 그 줄만 되돌리기가 남는다."""
        kept = tuple(keep)
        with self.store.txn():
            topics = self.expire("head_profile = ?", (previous,), keep=kept)
            self.store.run("UPDATE head_setting_changes SET undoable = ? WHERE undoable = ? AND (head_profile = ? OR key = ?) "
                           f"AND NOT (key = ? AND id IN ({', '.join('?' * len(kept))}))",
                           (NO_UNDO, CAN_UNDO, previous, HEAD_KEY, HEAD_KEY, *kept))
        return topics
