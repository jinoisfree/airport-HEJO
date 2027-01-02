"""5A CUST. Synthetic channel records only. No send, approval or close operation."""
import json
import sqlite3
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import Mock

from hejo_app import routing, status
from hejo_app.clock import format_ts
from hejo_app.customer_channel import Channel, CustomerChannelSync, CycleStats
from hejo_app.engine import _is_card_button
from hejo_app.errors import ApiError
from hejo_app.runner import CustomerRow
from hejo_app.service import Service


NOW = datetime(2026, 1, 10, tzinfo=timezone.utc)
CHANNEL = Channel("worker", ("sample",), None, format_ts(NOW), NOW.timestamp())


def board(key, buttons):
    # The reference is part of the synthetic source, not a HEJO authority grant.
    return dict(cards=[{"ref": key}], markdown="sample", next=buttons)


def incoming(index, uid, key, buttons, offset=0):
    call = {"function": {"name": "customer_card_show", "arguments": board(key, buttons)}}
    return CustomerRow(index, "assistant", message_uid=uid, tool_calls=(call,),
                       display_metadata={"customer_delivery_id": f"record{index}"},
                       timestamp=NOW.timestamp() + offset)


class TestInquiryBaseline(unittest.TestCase):
    def fixture(self, records, *, age=0, archived=False, writable=False):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript("""
            CREATE TABLE topics(id, project_id, archived, created_at, origin_session_id, origin, last_message_at);
            CREATE TABLE messages(topic_id, seq, hermes_message_uid, card, author_profile,
                                  created_at, completed_ord, id, author_kind, delivery_id, text, state, completed_at, customer_card_id);
            CREATE TABLE deliveries(topic_id, state, finished_ord, finished_at, message_id);
            CREATE TABLE customer_deleted_messages(profile, origin_session_id, hermes_message_uid);
            CREATE TABLE project_members(project_id, profile);
            INSERT INTO project_members VALUES ('p','worker');
        """)
        for topic, entries in records.items():
            db.execute("INSERT INTO topics(id, project_id, archived, created_at, origin_session_id) VALUES (?, 'p', ?, ?, 'root')",
                       (topic, int(archived), format_ts(NOW)))
            for seq, uid, card in entries:
                db.execute("INSERT INTO messages(topic_id, seq, hermes_message_uid, card, author_profile, created_at, completed_ord, id) "
                           "VALUES (?, ?, ?, ?, 'worker', ?, ?, ?)",
                           (topic, seq, uid, json.dumps(card) if card else None, format_ts(NOW), seq, f"{topic}-{seq}"))
        if not writable:
            db.execute("PRAGMA query_only=ON")
        return SimpleNamespace(
            clock=SimpleNamespace(now=lambda: NOW + timedelta(seconds=age)),
            now_ts=lambda: format_ts(NOW),
            txn=lambda: db,
            run=db.execute,
            next_ord=lambda: db.execute("SELECT COALESCE(MAX(completed_ord), 0) + 1 FROM messages").fetchone()[0],
            one=lambda sql, args: db.execute(sql, args).fetchone(),
            all=lambda sql, args: db.execute(sql, args).fetchall(),
            scalar=lambda sql, args: db.execute(sql, args).fetchone()[0],
        )

    def test_t17_channel_import_preserves_order_and_distinct_followups(self):
        store = Mock(spec=["one", "all", "clock"])
        store.clock.now.return_value = NOW
        store.one.return_value = dict(archived=False, project_id="p")
        store.all.return_value = []
        sync = CustomerChannelSync(store, None, None, Mock(), None, store.clock)
        sync._insert_message = Mock()
        source = [
            incoming(1, "old", "old", ["의견"], -1),
            incoming(2, "a", "A", ["의견"]),
            incoming(3, "b", "B", ["의견"]),
            incoming(4, "a", "A", ["의견"]),
            incoming(5, "result", "A", []),
            incoming(6, None, None, ["의견"]),
        ]
        stats = CycleStats()
        sync._import("topic", CHANNEL, "root", source, stats)
        actual = [(call.args[2], call.args[5]["cards"][0]["ref"])
                  for call in sync._insert_message.call_args_list]
        self.assertEqual(actual, [("a", "A"), ("b", "B"), ("result", "A"), ("id:6", None)])
        self.assertEqual(stats.messages, 4)

    def test_t17_tied_topics_sorted_once_and_archive_excluded(self):
        entries = [(1, "a", board("A", ["승인"])), (2, "b", board("B", ["의견"]))]
        for archived, expected in ((False, ["alpha", "beta"]), (True, [])):
            with self.subTest(archived=archived):
                store = self.fixture({"beta": entries, "alpha": entries}, archived=archived)
                self.assertEqual([r["topic_id"] for r in status.pending_card_topics(store)], expected)

    def test_t17_grace_and_return_window(self):
        for ref in (None, "A"):
            records = {"topic": [(1, "a", board(ref, ["의견"])), (2, None, None)]}
            for seconds, expected in ((59, 0), (60, 1), (604799, 1), (604800, 0)):
                with self.subTest(ref=ref, seconds=seconds):
                    store = self.fixture(records, age=seconds, writable=bool(ref))
                    if ref:
                        store.run("UPDATE messages SET customer_card_id = 'topic-1' WHERE id = 'topic-2'")
                    self.assertEqual(len(status.card_waits(store)), expected)

    def test_t18_nonmember_is_refused_even_in_mixed_list(self):
        store = self.fixture({})
        project, topic = {"id": "p"}, {"id": "topic"}
        self.assertEqual(routing.resolve_recipients(store, topic, project, ["worker"]), (["worker"], "mention"))
        for recipients in (["outside"], ["worker", "outside"]):
            with self.subTest(recipients=recipients):
                with self.assertRaises(ApiError) as denied:
                    routing.resolve_recipients(store, topic, project, recipients)
                self.assertEqual((denied.exception.status, denied.exception.code), (422, "not_a_member"))

    def test_t18_channel_revocation_and_reassignment(self):
        store = Mock(spec=["one"])
        sync = CustomerChannelSync(store, None, None, None, None, None)
        for profile, allowed in (("worker", True), ("other", False), (None, False)):
            with self.subTest(profile=profile):
                store.one.return_value = dict(
                    customer_channel=json.dumps(dict(profile=profile, sources=["sample"])) if profile else None,
                    customer_connected_at=CHANNEL.connected_at, workspace_path=None)
                self.assertIs(sync._still("p", CHANNEL), allowed)

    def test_t18_card_text_recognition_depends_on_direct_user_origin(self):
        store = self.fixture({"topic": [(1, "a", board("A", ["의견", "종결"]))]})
        direct = dict(topic_id="topic", seq=2, author_kind="user", head_route=None, text="종결")
        # Recognition controls context formatting only. Never invoke delivery.
        self.assertTrue(_is_card_button(store, direct))
        for change in (dict(author_kind="agent"), dict(head_route="relay"), dict(text="종결하지 마")):
            with self.subTest(change=change):
                self.assertFalse(_is_card_button(store, dict(direct, **change)))

    def test_t18_card_button_request_cannot_send_to_nonmember(self):
        store = self.fixture({"topic": [(1, "a", board("A", ["종결"]))]})
        store.run = Mock()  # Record the client-key housekeeping call without running a DELETE.
        store.txn = Mock()
        service = Service.__new__(Service)
        service.store, service.clock = store, store.clock
        service.artifacts = None
        service.engine = Mock()
        service._topic_row = lambda key: dict(id=key, project_id="p", secret=False, archived=False)
        service._project_row = lambda key: dict(id=key, kind="default")
        service._insert_user_message = Mock()
        for recipients in (["outside"], ["worker", "outside"]):
            with self.subTest(recipients=recipients):
                with self.assertRaises(ApiError) as denied:
                    service.send_message("topic", dict(text="종결", to=recipients), written_by="user", direct_input=True)
                self.assertEqual((denied.exception.status, denied.exception.code), (422, "not_a_member"))
        store.txn.assert_not_called()
        service._insert_user_message.assert_not_called()
        service.engine.schedule_after_send.assert_not_called()
        self.assertEqual(store.scalar("SELECT COUNT(*) FROM messages", ()), 1)

    def test_t17_new_inquiry_remains_pending_after_previous_result(self):
        records = {"topic": [(1, "a", board("A", ["의견"])), (2, "result", board("A", [])),
                             (3, "b", board("B", ["승인"]))]}
        store = self.fixture(records)
        waiting = status.pending_card_topics(store, project_id="p")
        self.assertEqual([row["topic_id"] for row in waiting], ["topic"])


def known_gaps():
    """Run the original inquiry requirement against the current product."""
    class InquiryRequirement(unittest.TestCase):
        fixture = TestInquiryBaseline.fixture

        def test_t17_t18_result_for_a_must_leave_b_pending_after_import(self):
            a = incoming(1, "a", "A", ["의견"])
            b = incoming(2, "b", "B", ["의견"])
            result = incoming(3, "result", "A", [])
            for source, expected in (((a,), [1]), ((a, result), [1, 0]), ((a, b, result), [1, 1, 1])):
                with self.subTest(source=[row.message_uid for row in source]):
                    store = self.fixture({"topic": []}, writable=True)
                    sync = CustomerChannelSync(store, Mock(), Mock(), Mock(), None, store.clock)
                    stats = CycleStats()
                    observed = []
                    for row in source:
                        sync._import("topic", CHANNEL, "root", [row], stats)
                        observed.append(len(status.pending_card_topics(store, project_id="p")))
                    imported = store.all("SELECT hermes_message_uid, card FROM messages ORDER BY seq", ())
                    self.assertEqual(stats.messages, len(source))
                    self.assertEqual([row["hermes_message_uid"] for row in imported],
                                     [row.message_uid for row in source])
                    if b in source:
                        self.assertEqual(json.loads(imported[1]["card"])["cards"][0]["ref"], "B")
                    self.assertEqual(observed, expected, "pending inquiry vanished after an unrelated result")

    return unittest.defaultTestLoader.loadTestsFromTestCase(InquiryRequirement)
