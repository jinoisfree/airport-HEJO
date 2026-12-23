"""`Store.executing_turn`: 지금 실행 중인 차례의 권위 판정(계약 6절 **후속 답**, AC9·AC10)."""

from __future__ import annotations

import pytest

from hejo_app.clock import SystemClock
from hejo_app.store import Store

TS = "2026-01-01T00:00:00Z"


@pytest.fixture
def store(tmp_path):
    s = Store(tmp_path / "hejo.db", SystemClock())
    s.run("INSERT INTO projects(id, name, description, workspace_path, created_at, updated_at) VALUES ('p','p','','/x',?,?)", (TS, TS))
    for topic, session, hermes in (("t", "s", "h"), ("t2", "s2", "h2")):
        s.run("INSERT INTO topics(id, project_id, title, flight_no, created_at, updated_at) VALUES (?,'p','t',?,?,?)", (topic, topic, TS, TS))
        s.run("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) VALUES (?,?,'mira',?,?)",
              (session, topic, hermes, TS))
        s.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES (?,?,1,'user','q','completed',?)",
              ("m-" + topic, topic, TS))
    yield s
    s.close()


def add(store, id_, state="running", *, topic="t", session="s", **cols):
    names = ["id", "message_id", "topic_id", "project_id", "recipient_profile", "topic_session", "state", "created_at", *cols]
    store.run(f"INSERT INTO deliveries({', '.join(names)}) VALUES ({', '.join('?' * len(names))})",
              (id_, "m-" + topic, topic, "p", "mira", session, state, TS, *cols.values()))


def test_single_ordinary_delivery(store):
    assert store.executing_turn("s") is None
    add(store, "d1", head_relay="r1")
    turn = store.executing_turn("s")
    assert (turn.id, turn.follow_up_of, turn.relay_id, turn.wake_id) == ("d1", None, "r1", None)
    assert store.executing_turn_of("mira", "h") == turn
    assert store.executing_turn("s2") is None


def test_follow_up_wins_over_waiting_question_in_either_order(store):
    add(store, "base", "done")
    add(store, "waiting-before")
    add(store, "auto", follow_up_of="base")
    assert store.executing_turn("s").id == "auto"
    store.run("UPDATE deliveries SET state='done' WHERE id='waiting-before'")
    add(store, "waiting-after")
    assert store.executing_turn("s").id == "auto"
    store.run("UPDATE deliveries SET state='done' WHERE id='auto'")
    assert store.executing_turn("s").id == "waiting-after"


@pytest.mark.parametrize("column,field", [("head_wake", "wake_id"), ("head_relay", "relay_id")])
def test_follow_up_inherits_only_from_its_base(store, column, field):
    add(store, "base", "done", **{column: "x1"})
    add(store, "waiting", **{column: "x2"})
    add(store, "auto", follow_up_of="base")
    assert getattr(store.executing_turn("s"), field) == "x1"
    store.run(f"UPDATE deliveries SET {column}=NULL WHERE id='base'")
    assert getattr(store.executing_turn("s"), field) is None


def test_ambiguous_or_unrelated_rows_are_not_chosen(store):
    add(store, "d1")
    add(store, "steered", steer_of="d1")
    assert store.executing_turn("s").id == "d1"
    add(store, "d2")
    assert store.executing_turn("s") is None  # 후속 전달 없이 일반 전달 둘
    store.run("UPDATE deliveries SET state='done' WHERE id='d2'")
    store.run("UPDATE topic_sessions SET hermes_session_id='h' WHERE id='s2'")
    assert store.executing_turn_of("mira", "h") is None  # 한 Hermes 세션이 두 주제 세션에 묶임
    assert store.executing_turn_of("mira", "") is None and store.executing_turn_of("", "h") is None


def test_missing_base_row_leaves_no_restriction_but_still_wins(store):
    add(store, "auto", follow_up_of="gone")
    turn = store.executing_turn("s")
    assert (turn.id, turn.follow_up_of, turn.relay_id, turn.wake_id) == ("auto", "gone", None, None)


def test_column_is_added_to_existing_database(tmp_path):
    path = tmp_path / "old.db"
    Store(path, SystemClock()).close()
    import sqlite3
    raw = sqlite3.connect(path)
    raw.execute("ALTER TABLE deliveries DROP COLUMN follow_up_of")
    raw.commit()
    raw.close()
    store = Store(path, SystemClock())
    assert "follow_up_of" in {r["name"] for r in store.all("PRAGMA table_info(deliveries)")}
    store.close()
