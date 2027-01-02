"""5A STATE. Read-only projections of synthetic topic lists and instructions."""
import json
import sqlite3
import unittest
from itertools import groupby
from types import SimpleNamespace
from unittest.mock import Mock, patch

from hejo_app.errors import ApiError
from hejo_app.events import EventBus
from hejo_app.service import Service
from hejo_app.studio.development.subtasks import Observation, observe, payload, public_item
from hejo_app.studio.paseo.hub import Unreadable, summary
from hejo_app.subtask_watch import SubtaskWatch


AT = "2026-01-01T00:00:00Z"
NEXT_AT = "2026-01-01T00:00:01Z"
SAME_TIME_PATTERNS = ("AAAA", "AABB", "ABCD")
BRANCH = dict(title="work", implementation="worker", state="open",
              checkout=dict(root="workspace", branch="feature"))


def source_instruction_count(ledger):
    """Only the source ledger can identify a replay versus a distinct instruction."""
    source_ids = [source_id for source_id, _ in ledger]
    return len(set(source_ids)) if all(source_ids) else None


class TestActivityBaseline(unittest.TestCase):
    def test_t1_list_order_archive_and_active_to_done(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript("""
            CREATE TABLE topics(id, project_id, archived, flight_no);
            INSERT INTO topics VALUES ('idle','p',0,1), ('hidden','p',1,4),
                                      ('working','p',0,2), ('approval','p',0,3);
        """)
        db.execute("PRAGMA query_only=ON")
        service = Service.__new__(Service)
        service.store = SimpleNamespace(epoch="sample", all=lambda sql, args: db.execute(sql, args).fetchall())
        service._project_row = lambda key: {"id": key}
        service._now_epoch = lambda: 100
        service._developing_topics = lambda: set()
        service.views = SimpleNamespace(waiting_on=lambda ids: {},
                                        topic=lambda row, *_: row["id"])
        states = dict(idle="DEPARTED", hidden="BOARDING", working="BOARDING", approval="HOLDING")
        with patch("hejo_app.service.status.topic_status_map", return_value=states), \
                patch("hejo_app.service.topic_groups.memberships", return_value={}):
            page = service.list_topics("p", {})
            self.assertEqual(page["items"], ["approval", "working", "idle"])
            self.assertEqual(page["counts"], dict(all=3, active=2, done=1))
            states["working"] = "DEPARTED"
            active = service.list_topics("p", {"filter": "active"})
            self.assertEqual(active["items"], ["approval"])
            self.assertEqual(active["counts"], dict(all=3, active=1, done=2))
            self.assertEqual(service.list_topics("p", {"filter": "done"})["items"], ["working", "idle"])

    def test_t1_link_and_delegation_but_not_subtask_alone(self):
        service = SimpleNamespace(_developing_topics=lambda: {"paired"})
        rows = [dict(id="paired"), dict(id="delegated"), dict(id="idle", subtasks=["child"])]
        active = Service._active_topics(service, rows, lambda row: "DEPARTED", {"delegated": ["worker"]})
        self.assertEqual(active, {"paired", "delegated"})

    def test_t8_monitor_distinguishes_running_from_permission_and_disconnect(self):
        agent = dict(id="00000000-0000-4000-8000-000000000001", labels={}, title="sample",
                     updatedAt=AT, pendingPermissions=[], status="idle")
        for change, expected in (
            ({"status": "running", "activeTurn": {"turnId": "t", "startedAt": AT}}, "running"),
            ({"status": "running", "pendingPermissions": [{"id": "q", "kind": "question"}]}, "waiting"),
            ({"status": "running", "providerUnavailable": True}, "disconnected"),
        ):
            with self.subTest(change=change):
                _, shown = summary("lab", dict(agent, **change))
                self.assertEqual(shown["state"], expected)

    def test_t8_branch_blocked_or_waiting_despite_previous_execution(self):
        for obs, expected in (
            (Observation("running", has_active_turn=True, started_at=AT), "working"),
            (Observation("running", pending=True, has_active_turn=True), "blocked"),
            (Observation("idle"), "waiting"),
        ):
            with self.subTest(obs=obs):
                item = public_item("branch", BRANCH, {"worker": obs})
                self.assertEqual(item["state"], expected)
        self.assertIsNone(public_item("branch", BRANCH, {}))

    def test_t8_unconfirmed_running_is_distinguished_from_queue_and_failure(self):
        self.assertIsNone(public_item("branch", BRANCH, {"worker": Observation("running")}))
        queued = public_item("branch", BRANCH, {"worker": Observation("running", next_turn_pending=True)})
        failed = public_item("branch", BRANCH, {"worker": Observation("error")})
        self.assertEqual((queued["state"], failed["state"]), ("waiting", "blocked"))
        self.assertNotIn("started_at", queued)

    def test_t9_known_instruction_does_not_move_backwards(self):
        original = public_item("branch", BRANCH, {"worker": Observation("idle", instructed_at=NEXT_AT)})
        delayed = public_item("branch", BRANCH, {"worker": Observation("idle", instructed_at=AT)}, original)
        self.assertEqual(payload([delayed]), payload([original]))

    def test_t9_repeated_snapshot_does_not_duplicate_distinct_timestamp_updates(self):
        self.assert_timestamp_trace([AT, AT, NEXT_AT, NEXT_AT])

    def test_t9_same_time_source_patterns_without_ids_have_identical_public_traces(self):
        def trace_for(source_ids):
            ledger = [(source_id, AT) for source_id in source_ids]
            return self.assert_timestamp_trace([timestamp for _, timestamp in ledger])

        replay_only = trace_for(SAME_TIME_PATTERNS[0])
        for source_ids in SAME_TIME_PATTERNS[1:]:
            with self.subTest(source_ids=source_ids):
                self.assertEqual(trace_for(source_ids), replay_only)

    def test_t9_missing_timestamps_are_unobserved_and_omitted_from_delivery(self):
        for timestamps in (
            [AT, None, AT], [None, AT], [AT, None], [AT, None, None, AT],
            [None, None], [AT, None, NEXT_AT],
        ):
            for omit_missing in (False, True):
                with self.subTest(timestamps=timestamps, omit_missing=omit_missing):
                    self.assert_timestamp_trace(timestamps, omit_missing=omit_missing)

    def test_t9_missing_source_ids_leave_identity_unconfirmed(self):
        timestamps = [AT, None, AT, NEXT_AT]
        complete_ledger = list(zip("AAAB", timestamps))
        trace = self.assert_timestamp_trace([timestamp for _, timestamp in complete_ledger])
        for source_ids in ((None, "A", "A", "B"), ("A", "A", "A", None), ("A", None, "", "B")):
            with self.subTest(source_ids=source_ids):
                ledger = list(zip(source_ids, timestamps))
                self.assertIsNone(source_instruction_count(ledger))
                self.assertEqual(self.assert_timestamp_trace([timestamp for _, timestamp in ledger]), trace)

    def test_t9_same_time_distinct_source_messages_are_published_once(self):
        for source_ids in (*SAME_TIME_PATTERNS, "ABAB"):
            with self.subTest(source_ids=source_ids):
                ledger = [(source_id, AT) for source_id in source_ids]
                _, delivered = self.instruction_trace([t for _, t in ledger], source_ids=source_ids)
                ids = [item["instruction_id"] for item in delivered]
                self.assertEqual(len(ids), source_instruction_count(ledger))
                self.assertEqual(len(ids), len(set(ids)))
                self.assertTrue(all(item["instructed_at"] == AT for item in delivered))

    def test_t9_automatic_report_and_source_replay_do_not_hide_same_time_instruction(self):
        _, delivered = self.instruction_trace(
            [AT, AT, AT, AT, NEXT_AT, NEXT_AT], source_ids=("A", "hejo-auto", "B", "A", "hejo-auto-2", "C"))
        ids = [item["instruction_id"] for item in delivered]
        self.assertEqual(len(set(ids)), 3)
        self.assertEqual([item["instructed_at"] for item in delivered], [AT, AT, NEXT_AT])

    def test_t9_partial_history_and_missing_id_produce_only_the_actual_timestamp(self):
        for source, gap in ((None, False), ("real-id", True)):
            with self.subTest(source=source, gap=gap):
                _, delivered = self.instruction_trace([AT], source_ids=[source], gap=gap)
                self.assertEqual(delivered, [dict(id="branch", title="work", state="waiting", instructed_at=AT)])

    def test_t9_source_id_is_stable_and_scoped_to_branch_and_assignee(self):
        obs = Observation("idle", instructed_at=AT, instruction_source="original-id")
        same = public_item("branch", BRANCH, {"worker": obs})
        self.assertNotIn(obs.instruction_source, json.dumps(same))
        self.assertEqual(public_item("branch", BRANCH, {"worker": obs}), same)
        other_branch = public_item("other", BRANCH, {"worker": obs})
        other_assignee = public_item("branch", dict(BRANCH, implementation="other"), {"other": obs})
        self.assertEqual(len({item["instruction_id"] for item in (same, other_branch, other_assignee)}), 3)

    def test_t8_monitor_queue_and_initialization_do_not_evidence_execution(self):
        agent = dict(id="00000000-0000-4000-8000-000000000001", labels={}, title="sample",
                     updatedAt=AT, pendingPermissions=[], status="idle")
        for change in (dict(nextTurnPending=True), dict(status="initializing"), dict(waitingOn=1)):
            with self.subTest(change=change):
                _, shown = summary("lab", dict(agent, **change))
                self.assertEqual((shown["state"], shown["permissions"], shown["questions"]), ("waiting", 0, 0))
        with self.assertRaises(Unreadable):
            summary("lab", dict(agent, status="running"))

    def assert_timestamp_trace(self, timestamps, *, omit_missing=False):
        observed, delivered = self.instruction_trace(timestamps, omit_missing=omit_missing)
        self.assertEqual([obs.instructed_at for obs in observed], timestamps)
        # The fixture only changes the timestamp, so consecutive identical views collapse.
        expected = [timestamp for timestamp, _ in groupby(timestamps)]
        self.assertEqual([item.get("instructed_at") for item in delivered], expected)
        self.assertEqual(["instructed_at" in item for item in delivered], [timestamp is not None for timestamp in expected])
        return observed, delivered

    def instruction_trace(self, timestamps, *, omit_missing=False, source_ids=None, gap=False):
        observed = []
        service = SimpleNamespace(studio_jobs=SimpleNamespace(), bus=Mock(), views=Mock())
        watch = SubtaskWatch(service)
        service.views.store.one.return_value = {"id": "topic"}
        service.views.topic.side_effect = lambda row: dict(status="BOARDING", subtasks=watch.cache["topic"][2])
        session = "00000000-0000-4000-8000-000000000001"
        connection = Mock(spec=["request"])
        port = SimpleNamespace(_read=lambda read: read(connection))
        history = []
        for index, timestamp in enumerate(timestamps):
            agent = dict(id=session, cwd="workspace", status="idle", pendingPermissions=[])
            if timestamp is not None or not omit_missing:
                agent["lastUserMessageAt"] = timestamp
            if source_ids is not None and timestamp is not None:
                user = dict(type="user_message", text="private synthetic text")
                if source_ids[index] is not None:
                    user["messageId"] = source_ids[index]
                history.append(dict(seqStart=index, timestamp=timestamp, item=user))
            connection.request.side_effect = lambda request, response, **kwargs: (
                dict(agentId=session, entries=history.copy(), gap=gap) if request["type"] == "fetch_agent_timeline_request"
                else {"agent": agent})
            obs = observe(port, session, "workspace")
            self.assertIsNotNone(obs)
            observed.append(obs)
            item = public_item("branch", BRANCH, {"worker": obs})
            watch._publish({"topic": ("head", "lead", payload([item]))}, {})
        delivered = []
        for call in service.bus.emit.call_args_list:
            name, event = call.args
            self.assertEqual(name, "topic.updated")
            (item,) = event["topic"]["subtasks"]["items"]
            self.assertEqual(item["id"], "branch")
            delivered.append(item)
        return observed, delivered

    def test_t9_cursor_order_gap_and_retention(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.execute("CREATE TABLE events(seq INTEGER PRIMARY KEY AUTOINCREMENT, type, data)")
        # Sequence 4 is a transient delta and should not be invented on replay.
        for seq, key in ((5, "second"), (3, "first")):
            db.execute("INSERT INTO events VALUES (?, 'topic.updated', ?)", (seq, json.dumps({"id": key})))
        db.execute("PRAGMA query_only=ON")
        store = SimpleNamespace(epoch="sample", scalar=lambda sql, default=None: db.execute(sql).fetchone()[0],
                                all=lambda sql, args: db.execute(sql, args).fetchall())
        bus = EventBus(store)
        events = bus.replay_after(bus.parse_since("sample-2"))
        self.assertEqual([(e.id, e.data["id"]) for e in events], [("sample-3", "first"), ("sample-5", "second")])
        self.assertEqual(bus.replay_after(bus.parse_since("sample-5")), [])
        with self.assertRaises(ApiError) as rejected:
            bus.parse_since("sample-1")
        self.assertEqual(rejected.exception.status, 410)


def known_gaps():
    """The T8/T9 acceptance checks are also collected in the regular test run."""
    return unittest.TestSuite(TestActivityBaseline(name) for name in (
        "test_t8_monitor_queue_and_initialization_do_not_evidence_execution",
        "test_t8_unconfirmed_running_is_distinguished_from_queue_and_failure",
        "test_t9_same_time_distinct_source_messages_are_published_once",
    ))
