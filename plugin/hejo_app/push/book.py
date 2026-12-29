"""알림 등록 표(`push_subscriptions`)와 `gate`(`meta.push_gate`). 이 둘에 닿는 모듈은 여기뿐이다(계약 10절 **아이폰 알림 등록**)."""

from __future__ import annotations

import json
import secrets
from dataclasses import dataclass
from datetime import timedelta
from typing import Any

from ..clock import Clock, format_ts
from ..store import Store

GATE_META_KEY = "push_gate"
MAX_DEVICES = 10
UNSEEN_LIFE = timedelta(days=90)


@dataclass(frozen=True, repr=False)  # 주소와 열쇠가 기록에 찍히지 않게 `repr`을 만들지 않는다
class Device:
    id: str
    endpoint: str
    p256dh: str
    auth: str
    kinds: tuple[str, ...]
    rev: int


class Book:
    def __init__(self, store: Store, clock: Clock):
        self.store = store
        self.clock = clock

    def _now(self) -> str:
        return format_ts(self.clock.now())

    # -- 읽기 -----------------------------------------------------------------------------------------------------
    def devices(self) -> list[Device]:
        return self._select("1")

    def get(self, id: str) -> Device | None:
        return next(iter(self._select("id = ?", id)), None)

    def _select(self, where: str, *params: Any) -> list[Device]:
        """90일 동안 열지 않은 등록은 읽기 전에 지운다. 그래서 어떤 요청도 그 등록을 되살리지 못한다."""
        limit = format_ts(self.clock.now() - UNSEEN_LIFE)
        if self.store.one("SELECT 1 FROM push_subscriptions WHERE seen_at <= ?", (limit,)):
            self.store.run("DELETE FROM push_subscriptions WHERE seen_at <= ?", (limit,))
        rows = self.store.all(
            f"SELECT id, endpoint, p256dh, auth, kinds, rev FROM push_subscriptions WHERE {where} ORDER BY rowid", params)
        return [Device(**{**dict(row), "kinds": tuple(json.loads(row["kinds"]))}) for row in rows]

    # -- 켜기 요청을 가리는 값 ------------------------------------------------------------------------------------
    def gate(self) -> str:
        """전체 끄기 때마다 바뀌는 무작위 값. 앞에 서명 열쇠의 지문을 붙인 것이 계약의 `gate`다."""
        read = "SELECT value FROM meta WHERE key = ?"
        value = self.store.scalar(read, (GATE_META_KEY,))
        if value is None:
            self.store.run("INSERT OR IGNORE INTO meta(key, value) VALUES (?, ?)", (GATE_META_KEY, secrets.token_urlsafe(16)))
            value = self.store.scalar(read, (GATE_META_KEY,))
        return value

    # -- 만들기와 바꾸기 ------------------------------------------------------------------------------------------
    def add(self, gate: str, key_id: str, endpoint: str, p256dh: str, auth: str, kinds: list[str]) -> Device | None:
        """켜기. 등록이 생기는 유일한 길이다. `gate`가 지금 값과 다르면(끄기 전에 떠난 요청) 만들지 않는다."""
        id, now = "push_" + secrets.token_hex(12), self._now()
        with self.store.txn():
            if gate != self.gate():
                return None
            self.remove(endpoint)
            self.store.run(
                "INSERT INTO push_subscriptions(id, endpoint, p256dh, auth, key_id, kinds, created_at, seen_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (id, endpoint, p256dh, auth, key_id, json.dumps(kinds), now, now))
            self.store.run(
                "DELETE FROM push_subscriptions WHERE id != ? AND id NOT IN (SELECT id FROM push_subscriptions WHERE id != ? "
                "ORDER BY seen_at DESC, rowid DESC LIMIT ?)", (id, id, MAX_DEVICES - 1))
        return self.get(id)

    def change(self, id: str, rev: int, kinds: list[str]) -> Device | None:
        """종류 바꾸기. `rev`가 다르면(늦게 온 요청) 바꾸지 않고 저장된 값을 준다."""
        with self.store.txn():
            device = self.get(id)
            if device is None or device.rev != rev:
                return device
            self.store.run("UPDATE push_subscriptions SET kinds = ?, rev = rev + 1 WHERE id = ?", (json.dumps(kinds), id))
            return self.get(id)

    def seen(self, endpoint: str) -> Device | None:
        device = next(iter(self._select("endpoint = ?", endpoint)), None)
        if device is not None:
            self.store.run("UPDATE push_subscriptions SET seen_at = ? WHERE id = ?", (self._now(), device.id))
        return device

    def sent(self, id: str) -> None:
        self.store.run("UPDATE push_subscriptions SET last_ok_at = ?, last_error = NULL WHERE id = ?", (self._now(), id))

    def failed(self, id: str, word: str) -> None:
        """이유를 적는다. 바로 앞의 이유도 거절이면 등록을 지운다. 그 사이 보냈거나 닿지 못했으면 적힌 이유가 달라 새로 센다."""
        if word == "rejected":
            self.store.run("DELETE FROM push_subscriptions WHERE id = ? AND last_error = ?", (id, word))
        self.store.run("UPDATE push_subscriptions SET last_error = ? WHERE id = ?", (word, id))

    # -- 지우기 ---------------------------------------------------------------------------------------------------
    def remove(self, endpoint: str) -> int:
        return self.store.run("DELETE FROM push_subscriptions WHERE endpoint = ?", (endpoint,)).rowcount

    def drop(self, id: str) -> None:
        """주소가 아니라 `id`로 지운다. 보내는 사이 같은 주소로 다시 켠 등록은 남아야 한다."""
        self.store.run("DELETE FROM push_subscriptions WHERE id = ?", (id,))

    def clear(self) -> int:
        """모든 기기 끄기. 지울 줄이 없어도 `gate`를 바꿔 이미 떠난 켜기 요청을 막는다."""
        with self.store.txn():
            removed = self.store.run("DELETE FROM push_subscriptions").rowcount
            self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           (GATE_META_KEY, secrets.token_urlsafe(16)))
        return removed

    def keep_key(self, key_id: str) -> None:
        """다른 서명 열쇠로 만든 등록을 지운다. Apple이 더는 받지 않는다."""
        self.store.run("DELETE FROM push_subscriptions WHERE key_id != ?", (key_id,))
