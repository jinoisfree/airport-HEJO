"""Offline tests using synthetic records in the runner and Bridge shapes."""

import unittest
from dataclasses import replace

from decision import Assignment, EventOrder, Work, WorkKey, assess
from paseo_evidence import PaseoBinding, PaseoEvidenceError, PaseoHistory, adapt


class MemoryHistory:
    def __init__(self):
        self.records = {}

    def write_once(self, key, record):
        if self.records.setdefault(key, record) != record:
            raise PaseoEvidenceError("evidence_conflict")


class PaseoEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.key = WorkKey("paseo-server", "lane-a", "ready-a")
        self.target = Assignment(self.key, "agent-a", "assignment-a", "request-a", "session-a")
        self.order = EventOrder("common-ledger", "causal")
        self.work = Work(self.key, 10, self.target, 1, last_attempt_seq=20, order=self.order)
        self.binding = PaseoBinding("reservation-a", "a" * 64, "paseo-server", "agent-a",
                                    "session-a", "assignment-a")
        detail = {"request_id": "request-a", "plan_sha256": "a" * 64}
        self.command_at = "2027-01-01T01:00:00Z"
        self.accepted = {"key": "reservation-a", "state": "accepted", "detail": detail}
        self.started = {"key": "reservation-a", "state": "started",
                        "detail": {**detail, "v1_turn_id": "turn-a"}}
        self.receipt = {"agentId": "agent-a", "messageId": "request-a",
                        "accepted": True, "error": None}
        self.entry = {"turnId": "turn-a", "timestamp": self.command_at,
                      "seqStart": 100, "seqEnd": 100,
                      "item": {"type": "user_message", "clientMessageId": "request-a",
                               "messageId": "request-a"}}
        self.snapshot = {"server_id": "paseo-server", "request_id": "request-a", "epoch": 0,
                         "turn_id": "turn-a", "seq": 120, "matched": True, "blocked": False,
                         "idle": False, "executed": True, "finished": False,
                         "command_at": self.command_at}

    def acceptance(self, **overrides):
        return adapt(self.work, **({"row": self.accepted, "binding": self.binding,
                                      "order": self.order, "seq": 30, "receipt": self.receipt,
                                      "user_entry": self.entry, "entry_epoch": 0} | overrides))

    def start(self, **overrides):
        return adapt(self.work, **({"row": self.started, "binding": self.binding,
                                      "order": self.order, "seq": 40,
                                      "snapshot": self.snapshot} | overrides))

    def state(self, *records):
        return assess([self.work], records).states[self.key]

    def test_matching_receipt_and_start(self):
        start = self.start()
        self.assertEqual(self.state(start, self.acceptance()), "started")
        self.assertEqual(start.seq, 40)
        self.assertEqual(start.origin.epoch, 0)
        observation = {"version": 1, "turn_id": "turn-a", "epoch": 0,
                       "command_at": "2027-01-01T01:00:00Z"}
        row = dict(self.started, detail={**self.accepted["detail"], "observation": observation})
        snapshot = dict(self.snapshot, command_at=observation["command_at"])
        self.assertEqual(self.state(self.acceptance(), self.start(row=row, snapshot=snapshot)),
                         "started")

    def test_receipt_alone_is_waiting_and_cannot_borrow_start_turn(self):
        accepted = self.acceptance(user_entry=None)
        self.assertEqual(self.state(accepted), "awaiting_start")
        self.assertEqual(self.state(accepted, self.start()), "evidence_unverified")
        self.assertEqual(self.state(self.start()), "receipt_unknown")

    def test_missing_origin_or_common_position(self):
        for overrides in (
            dict(receipt=None), dict(receipt={"agentId": "agent-a", "accepted": True, "error": None}),
            dict(binding=replace(self.binding, session_id="")),
            dict(binding=replace(self.binding, generation="")), dict(seq=None),
            dict(entry_epoch=None),
        ):
            with self.subTest(overrides=overrides):
                with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
                    self.acceptance(**overrides)
        for row, snapshot in (
            (dict(self.started, detail=self.accepted["detail"]), self.snapshot),
            (self.started, dict(self.snapshot, epoch=" ")),
            (self.started, dict(self.snapshot, executed=False, finished=False)),
        ):
            with self.subTest(row=row, snapshot=snapshot):
                with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
                    self.start(row=row, snapshot=snapshot)
        self.assertEqual(self.state(self.acceptance(order=None)), "evidence_unverified")
        self.assertEqual(self.state(self.acceptance(order=EventOrder("bridge", "event_seq"))),
                         "evidence_unverified")

    def test_conflicting_source_or_order(self):
        for run, overrides in (
            (self.acceptance, dict(binding=replace(self.binding, generation="assignment-b"))),
            (self.acceptance, dict(binding=replace(self.binding, session_id="session-b"))),
            (self.acceptance, dict(binding=replace(self.binding, agent_id="agent-b"))),
            (self.acceptance, dict(receipt=dict(self.receipt, messageId="request-b"))),
            (self.acceptance, dict(row=dict(self.accepted, key="reservation-b"))),
            (self.acceptance, dict(row=dict(self.accepted, detail={**self.accepted["detail"],
                                                                 "plan_sha256": "b" * 64}))),
            (self.acceptance, dict(user_entry=dict(self.entry, item=dict(self.entry["item"],
                                                                        messageId="request-b")))),
            (self.start, dict(snapshot=dict(self.snapshot, request_id="request-b"))),
            (self.start, dict(snapshot=dict(self.snapshot, turn_id="turn-b"))),
        ):
            with self.subTest(overrides=overrides):
                with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_conflict$"):
                    run(**overrides)
        other_turn = dict(self.entry, turnId="turn-b")
        self.assertEqual(self.state(self.acceptance(user_entry=other_turn), self.start()),
                         "evidence_conflict")
        self.assertEqual(self.state(self.acceptance(entry_epoch=1), self.start()), "evidence_conflict")
        separate_start = self.start(row=dict(self.started, key="reservation-b"),
                                    binding=replace(self.binding, ledger_key="reservation-b"))
        self.assertEqual(self.state(self.acceptance(), separate_start), "evidence_conflict")
        self.assertEqual(self.state(self.acceptance(), self.start(seq=29)), "evidence_conflict")

    def test_native_epoch_preserves_text_and_type(self):
        for epoch in ("paseo-epoch:4", "004", "4"):
            with self.subTest(epoch=epoch):
                accepted = self.acceptance(entry_epoch=epoch)
                started = self.start(snapshot=dict(self.snapshot, epoch=epoch))
                self.assertEqual(accepted.origin.epoch, epoch)
                self.assertEqual(started.origin.epoch, epoch)
                self.assertEqual(self.state(accepted, started), "started")
        for other_epoch in ("004", 4):
            with self.subTest(other_epoch=other_epoch):
                self.assertEqual(self.state(self.acceptance(entry_epoch="4"),
                                            self.start(snapshot=dict(self.snapshot, epoch=other_epoch))),
                                 "evidence_conflict")

    def test_same_reservation_cannot_join_different_plans(self):
        changed_pin = "b" * 64
        row = dict(self.started, detail=dict(self.started["detail"], plan_sha256=changed_pin))
        self.assertEqual(self.state(self.acceptance(), self.start(
            row=row, binding=replace(self.binding, plan_sha256=changed_pin))), "evidence_conflict")

    def test_start_without_attempt_position_is_unverified(self):
        self.work = replace(self.work, last_attempt_seq=None)
        accepted = self.acceptance()
        self.assertEqual(self.state(accepted), "awaiting_start")
        with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
            self.start()

    def test_user_timestamp_must_match_start_command(self):
        accepted = self.acceptance(user_entry=dict(self.entry, timestamp="2027-01-01T01:00:01Z"))
        self.assertEqual(self.state(accepted, self.start()), "evidence_conflict")
        with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
            self.start(snapshot=dict(self.snapshot, command_at=None))

    def test_bridge_send_result_is_unverified_as_receipt(self):
        with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
            self.acceptance(receipt={"state": "accepted", "request_id": "request-a"})

    def history(self):
        return PaseoHistory(self.store.records.get, self.store.write_once)

    def send_double(self, on_response):
        # Bridge.send's correlated RPC return, before the public result is built.
        on_response(dict(self.receipt, text="synthetic body", token="synthetic secret"))
        return {"state": "accepted", "request_id": "request-a"}

    def record_acceptance(self, history, row, seq=30, order=None):
        history.capture_acceptance(self.work, self.binding, row, seq=seq, order=order)

    def record_start(self, history):
        # Runner's persisted started transition and the matching Bridge observation.
        entry = dict(self.entry, item=dict(self.entry["item"], text="synthetic body"))
        snapshot = dict(self.snapshot, epoch="wire-epoch-1", _binding="synthetic secret")
        history.capture_start(self.work, self.binding, self.started, seq=40, order=self.order,
                              snapshot=snapshot, user_entry=entry, entry_epoch="wire-epoch-1")

    def test_history_recovers_while_latest_row_is_only_start(self):
        self.assertEqual(self.state(self.start()), "receipt_unknown")
        self.store = MemoryHistory()
        history = self.history()
        summary = self.send_double(lambda raw: history.capture_receipt(self.work, self.binding, raw))
        self.assertEqual(summary, {"state": "accepted", "request_id": "request-a"})
        row = dict(self.accepted, detail=dict(self.accepted["detail"], observation="synthetic secret"))
        self.record_acceptance(history, row, order=self.order)
        self.record_start(history)
        self.record_start(self.history())
        recovered = self.history().recover(self.work, self.binding)
        self.assertEqual([(row.kind, row.seq) for row in recovered], [("accepted", 30), ("started", 40)])
        self.assertEqual(self.state(*recovered), "started")
        self.assertNotIn("synthetic body", repr(self.store.records))
        self.assertNotIn("synthetic secret", repr(self.store.records))

    def test_history_resumes_after_receipt_without_replaying_send(self):
        self.store = MemoryHistory()
        history = self.history()
        self.send_double(lambda raw: history.capture_receipt(self.work, self.binding, raw))
        resumed = self.history()
        self.assertEqual(self.state(*resumed.recover(self.work, self.binding)), "receipt_unknown")
        # On resume, the latest runner row is still accepted. The separate causal
        # position is supplied by the test's independent common ledger fixture.
        self.record_acceptance(resumed, self.accepted, order=self.order)
        self.assertEqual(self.state(*self.history().recover(self.work, self.binding)), "awaiting_start")
        self.record_start(self.history())
        self.assertEqual(self.state(*self.history().recover(self.work, self.binding)), "started")

    def test_history_withholds_summary_or_unbound_observations(self):
        self.store = MemoryHistory()
        history = self.history()
        summary = self.send_double(lambda raw: None)
        with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
            history.capture_receipt(self.work, self.binding, summary)
        with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
            self.record_acceptance(history, self.accepted, order=self.order)
        self.assertEqual(self.state(*history.recover(self.work, self.binding)), "receipt_unknown")

        history.capture_receipt(self.work, self.binding, self.receipt)
        for seq, order in ((None, self.order), (30, None), (30, EventOrder("bridge", "event_seq"))):
            with self.subTest(seq=seq, order=order):
                with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
                    self.record_acceptance(history, self.accepted, seq=seq, order=order)
        self.record_acceptance(history, self.accepted, order=self.order)
        with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
            history.capture_start(self.work, self.binding, self.started, seq=40, order=self.order,
                                  snapshot=self.snapshot, user_entry={}, entry_epoch=0)
        self.assertEqual(self.state(*history.recover(self.work, self.binding)), "awaiting_start")
        for field in ("session_id", "generation"):
            with self.subTest(field=field):
                with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_unverified$"):
                    history.recover(self.work, replace(self.binding, **{field: ""}))
                target = replace(self.target, **{field: "other"})
                with self.assertRaisesRegex(PaseoEvidenceError, "^evidence_conflict$"):
                    history.recover(replace(self.work, successor=target),
                                    replace(self.binding, **{field: "other"}))
