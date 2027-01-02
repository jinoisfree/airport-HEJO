"""Pure handoff decisions and durable, at-most-once reservations.

The caller supplies the current approved plan, checks files and live permissions,
and normalizes control requests to blocked=True. Only a fresh successful claim
permits a send. Pending records are for inspection, never a retry queue.
"""

from __future__ import annotations

import hashlib
import json
import re
import sqlite3
import time
from contextlib import closing
from copy import deepcopy
from pathlib import Path


_STEP = ("task", "lane", "stage", "revision")
_IDENTITY = _STEP + ("agent", "workspace", "cwd", "request_id")
_VETO = ("blocked", "approval", "question", "stop", "transfer", "end")


def _text(value):
    return isinstance(value, str) and bool(value.strip()) and "\x00" not in value


def _clear(record):
    return all(record.get(name, False) is False for name in _VETO)


def _enabled(plan):
    return (isinstance(plan, dict) and plan.get("enabled") is True and _clear(plan)
            and all(_text(plan.get(name)) for name in _IDENTITY))


def decide(plan: dict, event: dict) -> dict | None:
    """Select one fixed route from verified evidence, independent of idle edges.

    Consume the source step once even if its agent, result or destination changes.
    Independent reviews need distinct logical lanes or stages in the approved plan.
    """
    if not _enabled(plan) or not isinstance(event, dict) or not _clear(event):
        return None
    if (event.get("finished") is not True or event.get("blocked") is not False
            or event.get("verified") is not True
            or any(event.get(name) != plan[name] for name in _IDENTITY)):
        return None
    digest = event.get("digest")
    if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
        return None
    routes, outcome = plan.get("routes"), event.get("outcome")
    if not isinstance(routes, dict) or outcome not in ("done", "pass", "fail"):
        return None
    target = routes.get(outcome)
    if (not _enabled(target) or not _text(target.get("prompt"))
            or target["task"] != plan["task"] or target["agent"] == plan["agent"]
            or all(target[name] == plan[name] for name in _STEP)):
        return None

    source = json.dumps([plan[name] for name in _STEP], separators=(",", ":"))
    selected = deepcopy(target)
    selected["key"] = hashlib.sha256(source.encode("ascii")).hexdigest()
    return selected


# A start can be observed directly or confirmed later without sending again.
_NEXT = {
    "claimed": {"accepted", "unknown", "unsent", "started", "blocked"},
    "accepted": {"started", "unknown"},
    "unknown": {"started"},
    "unsent": set(),
    "blocked": set(),
    "started": set(),
}


class Ledger:
    """Append-only SQLite history at a caller-approved, persistent local path.

    Each operation owns its connection. Sequence determines observation order
    even if the wall clock moves backwards. Database errors propagate.
    """

    def __init__(self, db_path):
        if not db_path or str(db_path) == ":memory:":
            raise ValueError("persistent ledger path required")
        self._uri = Path(db_path).absolute().as_uri()
        with closing(sqlite3.connect(self._uri, uri=True)) as db, db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS handoffs (
                    seq INTEGER PRIMARY KEY,
                    key TEXT NOT NULL,
                    state TEXT NOT NULL,
                    detail TEXT NOT NULL,
                    at_ns INTEGER NOT NULL,
                    UNIQUE (key, state)
                )
            """)

    def _open(self):
        # Never create an empty replacement if the file disappears mid-run.
        return closing(sqlite3.connect(self._uri + "?mode=rw", uri=True))

    def claim(self, key: str, *, independent_ready: bool = False, intent: dict | None = None) -> bool:
        """Commit a permanent reservation before returning True to the winner."""
        if not _text(key):
            raise ValueError("nonempty key required")
        with self._open() as db, db:
            if intent is not None or independent_ready:
                db.execute("BEGIN IMMEDIATE")
                if self._latest(db, key) is not None:
                    return False
            if intent is not None:
                for (raw,) in db.execute("SELECT detail FROM handoffs WHERE state = 'claimed'"):
                    prior = json.loads(raw)
                    if (prior.get("request_id") == intent["request_id"]
                            or prior.get("effect") == intent["effect"]):
                        return False
            if independent_ready:
                db.execute("""
                    INSERT INTO handoffs (key, state, detail, at_ns)
                    VALUES (?, 'ready', '{}', ?) ON CONFLICT (key, state) DO NOTHING
                """, (key, time.time_ns()))
            inserted = db.execute("""
                INSERT INTO handoffs (key, state, detail, at_ns)
                VALUES (?, 'claimed', ?, ?) ON CONFLICT (key, state) DO NOTHING
            """, (key, json.dumps(intent or {}, allow_nan=False), time.time_ns()))
            return inserted.rowcount == 1

    @staticmethod
    def _record(row):
        key, state, detail, at_ns = row
        return dict(key=key, state=state, detail=json.loads(detail), at_ns=at_ns)

    def _latest(self, db, key):
        row = db.execute("""
            SELECT key, state, detail, at_ns FROM handoffs
            WHERE key = ? ORDER BY seq DESC LIMIT 1
        """, (key,)).fetchone()
        return self._record(row) if row else None

    def mark(self, key: str, state: str, detail: dict):
        """Append evidence atomically. Reject stale transitions and conflicting IDs."""
        self._mark_once(key, state, detail)

    def _mark_once(self, key: str, state: str, detail: dict) -> bool:
        """Return True for a committed append and False for a matching existing row."""
        if not _text(key) or not isinstance(detail, dict) or state not in _NEXT:
            raise ValueError("invalid handoff observation")
        with self._open() as db, db:
            db.execute("BEGIN IMMEDIATE")
            last = self._latest(db, key)
            if last is None:
                raise KeyError(key)
            request = last["detail"].get("request_id")
            if request:
                if detail.get("request_id", request) != request:
                    raise ValueError("request_id mismatch")
                detail = dict(detail, request_id=request)
            previous = last["state"]
            if previous == state and last["detail"] == detail:
                return False
            if state not in _NEXT[previous]:
                raise ValueError(f"invalid transition {previous} -> {state}")
            db.execute("""
                INSERT INTO handoffs (key, state, detail, at_ns) VALUES (?, ?, ?, ?)
            """, (key, state, json.dumps(detail, allow_nan=False), time.time_ns()))
        return True

    def get(self, key: str) -> dict | None:
        with self._open() as db:
            return self._latest(db, key)

    def complete(self, key: str, started: dict, detail: dict) -> dict:
        """Atomically bind one completion to its existing start reservation."""
        proof_key = "result:" + key
        body = {name: value for name, value in detail.items() if name != "at_ns"}
        with self._open() as db, db:
            db.execute("BEGIN IMMEDIATE")
            if (self._latest(db, key) != started or started["state"] != "started"
                    or started["detail"].get("request_id") != detail["request_id"]):
                raise ValueError("completion start mismatch")
            saved = self._latest(db, proof_key)
            if saved is not None:
                saved_body = {name: value for name, value in saved["detail"].items()
                              if name != "at_ns"}
                if saved["state"] != "started" or saved_body != body:
                    raise ValueError("completion proof conflict")
                return saved
            now = time.time_ns()
            db.executemany("""
                INSERT INTO handoffs (key, state, detail, at_ns) VALUES (?, ?, ?, ?)
            """, ((proof_key, "claimed", "{}", now),
                  (proof_key, "started", json.dumps(dict(body, at_ns=now), allow_nan=False), now)))
            return self._latest(db, proof_key)

    def transitions(self, key: str, *states: str) -> dict[str, int]:
        """Read causal positions from this ledger's single append order."""
        with self._open() as db:
            return {state: seq for state, seq in db.execute(
                "SELECT state, seq FROM handoffs WHERE key = ?", (key,)
            ) if state in states}

    def observation(self, key: str, state: str) -> dict | None:
        with self._open() as db:
            row = db.execute("""
                SELECT key, state, detail, at_ns FROM handoffs WHERE key = ? AND state = ?
            """, (key, state)).fetchone()
            return self._record(row) if row else None

    def pending(self) -> list[dict]:
        """Return latest unresolved observations in ledger order, including unsent."""
        with self._open() as db:
            return [self._record(row) for row in db.execute("""
                SELECT key, state, detail, at_ns FROM handoffs
                WHERE seq IN (SELECT MAX(seq) FROM handoffs GROUP BY key)
                  AND state != 'started'
                ORDER BY seq
            """)]
