"""5A RUN. Only projections, recorded callbacks and in-memory turn history."""
import asyncio
import json
import sqlite3
import unittest
from contextlib import nullcontext
from types import SimpleNamespace
from unittest.mock import Mock, patch

from hejo_app.auto_turns import AutoTurns, finished_turns
from hejo_app.engine import Engine
from hejo_app.events import EventBus, encode_data
from hejo_app.studio.development.jobs import JobService
from hejo_app.studio.paseo.connector import PaseoConnector
from hejo_app.views import Views


SESSION = "00000000-0000-4000-8000-000000000001"
AT = 1800000000


def snapshot(agent):
    def request(message, response):
        if message["type"] == "fetch_agent_request":
            return {"agent": agent}
        if message["type"] == "fetch_agent_timeline_request":
            return {"entries": []}
        raise AssertionError("unexpected request")

    connector = PaseoConnector()
    connector._read = lambda read: read(SimpleNamespace(request=request))
    return connector.snapshot(SESSION)


def render(snap):
    jobs = JobService.__new__(JobService)
    jobs._observe = lambda view: (None, None, None, [])
    jobs._tabs = lambda *args: []
    jobs._offer_delete = lambda *args: False
    jobs._compactable = lambda: False
    jobs._confirmed = lambda *args: False
    row = dict(job_id="sample", request_id="req", revision=1, mode="develop", runtime="paseo",
               model="configured", reasoning="low", state="running", session=SESSION,
               developer="worker", beneficiary="worker", target="public", title="sample",
               preview="", scope=None, access="approve", over="no", updated_at="now", snapshot=snap)
    return jobs._render(row, [])


def turn(key, status="complete", at=AT):
    answer = dict(role="assistant", content="answer", timestamp=at)
    if status == "interrupted":
        answer.update(content="", finish_reason="interrupted")
    elif status == "error":
        answer.update(content="", display_kind="failed_turn")
    return [dict(role="user", message_id=key, display_kind="automation"), answer]


class TestDeliveryBaseline(unittest.TestCase):
    def test_t3_effective_precedence_and_next_turn(self):
        first = render(snapshot(dict(model="observed", effectiveThinkingOptionId="high",
                                     thinkingOptionId="low", status="running")))
        next_turn = render(snapshot(dict(model="next", effectiveThinkingOptionId="medium")))
        self.assertEqual((first["model"], first["reasoning"]), ("observed", "high"))
        self.assertEqual((next_turn["model"], next_turn["reasoning"]), ("next", "medium"))

    def test_t3_legacy_settings_fallback_when_snapshot_lacks_model_and_reasoning(self):
        observed = snapshot({})
        self.assertIsNone(observed["model"])
        self.assertIsNone(observed["reasoning"])
        projected = render(observed)
        self.assertEqual((projected["model"], projected["reasoning"]), ("configured", "low"))

    def recovered_turns(self, *histories):
        received = []
        turns = AutoTurns(SimpleNamespace(auto_turn_listener=received.append))
        session = turns.session("worker", "sample")
        with patch("hejo_app.auto_turns.time.time", return_value=AT + 10):
            for history in histories:
                turns._fill(session, {"messages": history}, [])
        return received

    def replay(self, *histories):
        return [item.input_id for item in self.recovered_turns(*histories)]

    def test_t5_out_of_order_then_duplicate(self):
        history = turn("later", at=AT + 1) + turn("earlier")
        self.assertEqual(self.replay(history, history), ["earlier", "later"])

    def test_t5_same_time_and_duplicate_recovery(self):
        first = turn("one")
        pair = first + turn("two")
        for histories, expected in (
            ((first, pair, pair), ["one", "two"]),
            ((first + first,), ["one"]),
        ):
            with self.subTest(history_count=len(histories)):
                self.assertEqual(self.replay(*histories), expected)

    def test_t5_terminal_snapshot_does_not_pass_as_a_successful_reply(self):
        for status in ("error", "interrupted"):
            with self.subTest(status=status):
                history = turn("auto", status)
                self.assertEqual(finished_turns({"messages": history})[0].status, status)

    def test_t5_unfinished_or_unidentified_is_not_a_success(self):
        history = turn("busy")
        snap = dict(messages=history, pending=[dict(admission_id="a", input_id="busy", status="started")])
        self.assertEqual(finished_turns(snap), [])
        self.assertEqual(self.replay(turn(None)), [])

    def queue_fixture(self, entries):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript("""
            CREATE TABLE deliveries (
                id, seq INTEGER, topic_session, topic_id, state, message_id, recipient_profile,
                head_relay, head_wake, follow_up_of, choice_card_id, reply_message_id, error_code, error_message
            );
            CREATE TABLE messages (
                id, text, recipients, author_kind, written_by, attachment_ids, voice,
                finance_context, head_route, head_brief
            );
            CREATE TABLE artifact_requests (message_id);
        """)
        for key, seq, session, state, recipients in entries:
            db.execute("INSERT INTO deliveries(id, seq, topic_session, topic_id, state, message_id, recipient_profile) "
                       "VALUES (?, ?, ?, 'topic', ?, ?, 'worker')",
                       (key, seq, session, state, key))
            db.execute("INSERT INTO messages VALUES (?, 'sample', ?, 'user', 'user', NULL, NULL, NULL, NULL, NULL)",
                       (key, json.dumps(recipients)))
        return db

    def test_t14_queued_group_follows_sequence_and_stops_at_recipient_boundary(self):
        db = self.queue_fixture((
            ("last", 90, "same", "queued", ["worker"]),
            ("other", 10, "different", "queued", ["worker"]),
            ("running", 11, "same", "running", ["worker"]),
            ("first", 20, "same", "queued", ["worker"]),
            ("boundary", 50, "same", "queued", ["other"]),
            ("second", 40, "same", "queued", ["worker"]),
        ))
        db.execute("PRAGMA query_only=ON")
        engine = Engine.__new__(Engine)
        engine.store = SimpleNamespace(
            one=lambda *_: None,
            all=lambda sql, args: db.execute(sql, args).fetchall(),
        )
        engine.is_control = lambda *_: False
        group = engine._next_group(dict(id="last", topic_session="same", topic_id="topic"))
        self.assertEqual([row["id"] for row in group], ["first", "second"])

    def activity_fixture(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript("""
            CREATE TABLE message_activities (
                ord INTEGER PRIMARY KEY, id, message_id, kind, name, label, context, state, started_at, ended_at
            );
            CREATE TABLE events (seq INTEGER PRIMARY KEY AUTOINCREMENT, type, data, created_at);
        """)

        def scalar(sql, args=(), default=None):
            row = db.execute(sql, args).fetchone()
            return row[0] if row is not None and row[0] is not None else default

        store = SimpleNamespace(epoch="sample", now_ts=lambda: "2026-01-01T00:00:00Z", txn=nullcontext,
                                scalar=scalar, run=db.execute,
                                one=lambda sql, args: db.execute(sql, args).fetchone(),
                                all=lambda sql, args: db.execute(sql, args).fetchall())
        engine = Engine.__new__(Engine)
        engine.store = store
        engine.views = Views(store)
        engine.bus = EventBus(store)
        engine._acts = {}
        engine._streams = {}
        delivery = dict(id="d", topic_id="topic", recipient_profile="worker")
        return engine, delivery

    def test_t16_thinking_marker_does_not_reach_storage_or_activity_replay(self):
        engine, delivery = self.activity_fixture()
        marker = "SYNTHETIC_ACTIVITY_MARKER"

        event = dict(kind="thinking", key="sample", name=marker, context=marker, state="running")
        engine._on_activity(delivery, "message", event)
        engine._on_activity(delivery, "message", event)
        stored = engine.store.all("SELECT name, context FROM message_activities", ())
        self.assertEqual([(row["name"], row["context"]) for row in stored], [("thinking", None)])
        events = engine.bus.replay_after(0)
        self.assertEqual([(event.type, event.data["activity"]["name"]) for event in events],
                         [("message.activity", "thinking")])
        self.assertNotIn(marker, encode_data(events[0].data))


def known_gaps():
    """Exercise the original delivery requirements with the unmodified runtime."""
    class DeliveryRequirement(unittest.TestCase):
        recovered_turns = TestDeliveryBaseline.recovered_turns
        replay = TestDeliveryBaseline.replay
        queue_fixture = TestDeliveryBaseline.queue_fixture
        activity_fixture = TestDeliveryBaseline.activity_fixture

        def test_t3_configured_fallback_cannot_stand_in_for_observed_values(self):
            observed = dict(model="configured", effectiveThinkingOptionId="low")
            confirmed = render(snapshot(observed))
            for unobserved in ({}, dict(model="configured", thinkingOptionId="low")):
                with self.subTest(unobserved=unobserved):
                    self.assertNotEqual(render(snapshot(unobserved)), confirmed)

        def test_t5_failed_and_interrupted_recovery_deliver_one_notice_each(self):
            async def notices(turns):
                return [(item.input_id, event["status"]) for item in turns
                        async for event in item.events if event["type"] == "completed"]

            first = turn("failed", "error")
            both = first + turn("stopped", "interrupted", AT + 1)
            received = self.recovered_turns(first, both, both)
            self.assertEqual(asyncio.run(notices(received)), [("failed", "error"), ("stopped", "interrupted")])

        def test_t14_waiting_positions_change_within_the_same_queue(self):
            db = self.queue_fixture((
                ("first", 4, "same", "queued", ["worker"]),
                ("next", 9, "same", "done", ["worker"]),
                ("outside", 8, "other", "queued", ["worker"]),
            ))
            views = Views(SimpleNamespace(one=lambda sql, args: db.execute(sql, args).fetchone(),
                                          all=lambda sql, args: db.execute(sql, args).fetchall()))
            for states, expected in (
                (("queued", "done"), {"first": 1, "outside": 1}),
                (("queued", "queued"), {"first": 1, "next": 2, "outside": 1}),
                (("running", "queued"), {"next": 1, "outside": 1}),
                (("done", "done"), {"outside": 1}),
            ):
                with self.subTest(states=states):
                    db.executemany("UPDATE deliveries SET state=? WHERE id=?", zip(states, ("first", "next")))
                    rows = db.execute("SELECT * FROM deliveries ORDER BY seq").fetchall()
                    projected = [views.delivery(row) for row in rows]
                    positions = {delivery["id"]: queue["position"] for delivery in projected
                                 if (queue := delivery.get("queue")) and queue.get("position") is not None}
                    self.assertEqual(positions, expected)

        def test_t16_unregistered_tool_marker_is_absent_at_storage_view_and_replay(self):
            marker = "SYNTHETIC_ACTIVITY_MARKER"
            for kind in ("tool", "skill"):
                engine, delivery = self.activity_fixture()
                frame = dict(kind=kind, key="sample", name="unregistered_" + marker, context=marker, state="running")
                engine._on_activity(delivery, "message", frame)
                engine._on_activity(delivery, "message", dict(frame, state="done"))
                stored = [dict(row) for row in engine.store.all("SELECT * FROM message_activities", ())]
                view = engine.views.activities("message")
                replay = [event.data["activity"] for event in engine.bus.replay_after(0)
                          if event.type == "message.activity"]
                self.assertEqual([row["state"] for row in stored], ["done"])
                self.assertEqual([row["state"] for row in view], ["done"])
                self.assertEqual([row["state"] for row in replay], ["running", "done"])
                for path, rows in (("storage", stored), ("view", view), ("replay", replay)):
                    with self.subTest(kind=kind, path=path):
                        self.assertNotIn(marker, json.dumps(rows))

    return unittest.defaultTestLoader.loadTestsFromTestCase(DeliveryRequirement)
