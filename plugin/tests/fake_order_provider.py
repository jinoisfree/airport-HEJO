"""주문 버전 대조와 일회 확정을 같은 잠금에서 수행하는 시험 대역."""

import json
import sqlite3
from threading import Lock


def _same(left: dict, right: dict) -> bool:
    # 평면 주문의 버전 1과 True처럼 값만 같은 다른 타입도 구분한다.
    return left == right and all(type(left[k]) is type(right[k]) for k in left)


class FakeOrderProvider:
    def __init__(self, order: dict, clock):
        self.clock = clock
        self._order = order.copy()
        self._lock = Lock()
        self._results: dict[str, tuple[dict, str]] = {}
        self._confirmed = set()
        self.submissions = self.confirmations = self.lookups = 0

    def snapshot(self) -> dict:
        with self._lock:
            return self._order.copy()

    def change(self, **changes) -> None:
        with self._lock:
            self._order.update(changes, version=self._order["version"] + 1)

    def submit(self, key: str, expected: dict, deadline: int) -> str:
        with self._lock:
            self.submissions += 1
            expected = expected.copy()
            if key in self._results:
                previous, result = self._results[key]
                return result if _same(previous, expected) else "conflict"
            if expected.get("order_id") in self._confirmed:
                result = "conflict"
            elif self.clock.now().timestamp() >= min(self._order["expires"], deadline):
                result = "expired"
            elif not _same(self._order, expected):
                result = "changed"
            else:
                self._confirmed.add(expected["order_id"])
                self.confirmations += 1
                result = "confirmed"
            self._results[key] = (expected, result)
            return result

    def lookup(self, key: str) -> str:
        with self._lock:
            self.lookups += 1
            return self._results[key][1] if key in self._results else "unknown"


class SQLiteOrderProvider:
    """실행기와 별개의 임시 DB에 가상 주문과 키별 확정 결과를 보존한다."""

    def __init__(self, path, clock):
        self.clock = clock
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.executescript("""
            PRAGMA synchronous = FULL;
            CREATE TABLE IF NOT EXISTS source(id INTEGER PRIMARY KEY CHECK(id=1), body TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS results(
                attempt TEXT PRIMARY KEY NOT NULL, order_id TEXT, body TEXT NOT NULL, state TEXT NOT NULL
            );
            CREATE UNIQUE INDEX IF NOT EXISTS one_confirmation ON results(order_id) WHERE state='confirmed';
        """)

    def seed(self, order: dict) -> None:
        self.db.execute("INSERT INTO source VALUES (1, ?)", (json.dumps(order),))

    def snapshot(self) -> dict:
        return json.loads(self.db.execute("SELECT body FROM source WHERE id=1").fetchone()[0])

    def submit(self, key: str, expected: dict, deadline: int, before_commit=None) -> str:
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute("SELECT body, state FROM results WHERE attempt=?", (key,)).fetchone()
            if prior:
                return prior[1] if _same(json.loads(prior[0]), expected) else "conflict"
            order = self.snapshot()
            order_id = expected.get("order_id")
            if self.db.execute("SELECT 1 FROM results WHERE order_id=? AND state='confirmed'", (order_id,)).fetchone():
                state = "conflict"
            elif self.clock.now().timestamp() >= min(order["expires"], deadline):
                state = "expired"
            elif not _same(order, expected):
                state = "changed"
            else:
                state = "confirmed"
            self.db.execute("INSERT INTO results VALUES (?, ?, ?, ?)", (key, order_id, json.dumps(expected), state))
            if before_commit is not None:
                before_commit()
        return state

    def lookup(self, key: str) -> str:
        row = self.db.execute("SELECT state FROM results WHERE attempt=?", (key,)).fetchone()
        return row[0] if row else "unknown"

    def confirmed_keys(self) -> list[str]:
        return [row[0] for row in self.db.execute("SELECT attempt FROM results WHERE state='confirmed' ORDER BY attempt")]

    def close(self) -> None:
        self.db.close()
