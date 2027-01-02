"""Synthetic N10 cases. All sequence numbers and identifiers are fixtures."""

import unittest
from copy import deepcopy
from dataclasses import replace

from decision import Assignment, EventOrder, Evidence, Origin, Work, WorkKey, assess


KEY = WorkKey("server", "build", "finished-build")
NEXT = Assignment(KEY, "reviewer", "generation-1", "review-request", "review-session")
ORDER = EventOrder("journal", "causal")
WORK = Work(KEY, ready_seq=10, successor=NEXT, retry_limit=2, order=ORDER)
QUEUED_ORIGIN = Origin("admission-1", "review-session", "reviewer", "generation-1", "review-request")
# The recovered receipt fixture includes a turn binding read from the source ledger.
RECEIPT_ORIGIN = replace(QUEUED_ORIGIN, turn_id="review-turn", execution_generation=1)
START_ORIGIN = Origin("admission-1", "review-session", "reviewer", "generation-1", "review-request",
                      turn_id="review-turn", execution_generation=1)
RECEIPT = Evidence("accepted", NEXT, 12, ORDER, RECEIPT_ORIGIN)
QUEUED_RECEIPT = replace(RECEIPT, origin=QUEUED_ORIGIN)
START = Evidence("started", NEXT, 13, ORDER, START_ORIGIN)
SECOND_RECEIPT = replace(QUEUED_RECEIPT, seq=14, origin=replace(QUEUED_ORIGIN,
                                                               admission_id="admission-2"))


class HandoffDecisionTests(unittest.TestCase):
    def check(self, expected, work=WORK, evidence=()):
        self.assertEqual(assess((work,), evidence).states, {work.key: expected})

    def test_success_requires_matching_receipt_and_actual_start(self):
        self.check("unassigned")
        self.check("awaiting_start", evidence=(RECEIPT,))
        self.check("receipt_unknown", evidence=(START,))
        self.check("started", evidence=(START, RECEIPT))

    def test_receipt_without_a_bound_source_turn_cannot_confirm_start(self):
        self.check("awaiting_start", evidence=(QUEUED_RECEIPT,))
        for generation in (None, START_ORIGIN.execution_generation):
            with self.subTest(execution_generation=generation):
                receipt = replace(QUEUED_RECEIPT, origin=replace(QUEUED_ORIGIN,
                                                                 execution_generation=generation))
                self.check("evidence_unverified", evidence=(START, receipt))
        other_admission = replace(START, origin=replace(START_ORIGIN, admission_id="different"))
        self.check("evidence_conflict", evidence=(QUEUED_RECEIPT, other_admission))
        other_generation = replace(START, origin=replace(START_ORIGIN, execution_generation=2))
        known_generation = replace(QUEUED_RECEIPT, origin=replace(QUEUED_ORIGIN, execution_generation=1))
        self.check("evidence_conflict", evidence=(known_generation, other_generation))

    def test_flattened_observations_without_origin_or_order_proof_do_not_prove_start(self):
        attempted = replace(WORK, last_attempt_seq=11)
        # A consecutive pair alone cannot establish source identity or the order basis.
        self.check("evidence_unverified", attempted, (Evidence("accepted", NEXT, 12),
                                                      Evidence("started", NEXT, 13)))

    def test_incomplete_origin_cannot_supply_positive_evidence(self):
        for receipt, start in (
            (replace(RECEIPT, origin=replace(RECEIPT_ORIGIN, admission_id="")), START),
            (RECEIPT, replace(START, origin=replace(START_ORIGIN, admission_id=""))),
            (RECEIPT, replace(START, origin=replace(START_ORIGIN, turn_id=None))),
            (RECEIPT, replace(START, origin=replace(START_ORIGIN, execution_generation=None))),
        ):
            with self.subTest(receipt=receipt, start=start):
                self.check("evidence_unverified", evidence=(receipt, start))
        self.check("evidence_unverified", evidence=(replace(RECEIPT, origin=None),))
        unbound_target = replace(NEXT, session_id=None)
        self.check("evidence_unverified", replace(WORK, successor=unbound_target),
                   (replace(RECEIPT, assignment=unbound_target),
                    replace(START, assignment=unbound_target)))

    def test_origin_must_match_the_assignment_and_the_same_admitted_turn(self):
        for field, value in (("request_id", "other-request"), ("recipient", "other-reviewer"),
                             ("generation", "generation-2"), ("session_id", "other-session"),
                             ("admission_id", "other-admission")):
            with self.subTest(field=field):
                self.check("evidence_conflict", evidence=(RECEIPT, replace(
                    START, origin=replace(START_ORIGIN, **{field: value}))))
        wrong_receipt = replace(RECEIPT, origin=replace(RECEIPT_ORIGIN, request_id="other-request"))
        self.check("evidence_conflict", evidence=(wrong_receipt, START))
        self.check("started", evidence=(START, RECEIPT))
        for origin in (replace(START_ORIGIN, turn_id="other-turn"),
                       replace(START_ORIGIN, execution_generation=2)):
            self.check("evidence_conflict", evidence=(RECEIPT, replace(START, origin=origin)))

    def test_only_one_proven_causal_order_can_be_compared(self):
        read_order = EventOrder("journal", "read_order")
        for case, work_order, receipt_order, start_order in (
            ("read order", read_order, read_order, read_order),
            ("mixed native orders", ORDER, EventOrder("journal", "receipt_sequence"),
             EventOrder("journal", "event_seq")),
            ("separate causal timelines", ORDER, ORDER, EventOrder("another-journal", "causal")),
            ("missing work order", None, ORDER, ORDER),
        ):
            with self.subTest(case=case):
                self.check("evidence_unverified", replace(WORK, order=work_order, last_attempt_seq=11),
                           (replace(RECEIPT, order=receipt_order), replace(START, order=start_order)))
        self.check("evidence_unverified", replace(WORK, last_attempt_seq=11),
                   (Evidence("not_received", NEXT, 12, read_order),))
        self.check("started", evidence=(START, RECEIPT))

    def test_stale_or_misbound_start_cannot_complete_handoff(self):
        old_key = replace(KEY, source_id="older-build")
        self.check("awaiting_start", evidence=(RECEIPT, replace(
            START, assignment=replace(NEXT, key=old_key))))
        for assignment in (replace(NEXT, generation="generation-0"),
                           replace(NEXT, request_id="other-request"),
                           replace(NEXT, recipient="other-reviewer")):
            with self.subTest(assignment=assignment):
                self.check("evidence_conflict", evidence=(RECEIPT, replace(
                    START, assignment=assignment)))
        self.check("evidence_conflict", evidence=(replace(RECEIPT, seq=9), START))
        self.check("evidence_conflict", evidence=(RECEIPT, replace(START, seq=11)))
        self.check("evidence_conflict", replace(WORK, ready_seq=None), (RECEIPT, START))

    def test_attempt_boundary_rejects_pre_attempt_receipt_or_start_at_17_ms(self):
        # A fixture clock in milliseconds. Arriving late doesn't change the event order.
        attempted = replace(WORK, ready_seq=1000, last_attempt_seq=1034)
        early_receipt = replace(RECEIPT, seq=1017)
        early_start = replace(START, seq=1017)
        receipt = replace(RECEIPT, seq=1051)
        start = replace(START, seq=1068)
        for records in ((early_receipt, start), (early_start,),
                        (replace(RECEIPT, seq=1034), start),
                        (receipt, replace(START, seq=1034)),
                        (replace(RECEIPT, seq=1068), replace(START, seq=1051))):
            with self.subTest(records=records):
                self.check("evidence_conflict", attempted, records)
        self.check("started", attempted, (start, receipt))

    def test_same_assignment_with_two_distinct_receipt_start_pairs_is_duplicate(self):
        attempted = replace(WORK, last_attempt_seq=11)
        second_start = replace(START, seq=15, origin=replace(START_ORIGIN,
                                                            admission_id="admission-2",
                                                            turn_id="second-turn"))
        self.check("duplicate_acceptance", attempted, (second_start, RECEIPT, START,
                                                       SECOND_RECEIPT))
        self.check("duplicate_start", attempted, (RECEIPT, START, second_start))
        self.check("started", attempted, (START, RECEIPT, START, RECEIPT))

    def test_replayed_receipt_is_idempotent_and_second_recipient_is_duplicate(self):
        self.check("started", evidence=(RECEIPT, START, RECEIPT, START))
        second_receipt = replace(SECOND_RECEIPT, assignment=replace(NEXT, request_id="second-request"),
                                 origin=replace(SECOND_RECEIPT.origin, request_id="second-request"))
        self.check("duplicate_acceptance", evidence=(RECEIPT, START, second_receipt))

    def test_receipt_turn_enrichment_reuses_one_original_event(self):
        for records in ((QUEUED_RECEIPT, RECEIPT, START),
                        (START, RECEIPT, QUEUED_RECEIPT),
                        (RECEIPT, QUEUED_RECEIPT, START, RECEIPT, QUEUED_RECEIPT, START)):
            with self.subTest(records=records):
                self.check("started", evidence=records)
        self.check("awaiting_start", evidence=(QUEUED_RECEIPT, RECEIPT))
        self.check("evidence_unverified", evidence=(QUEUED_RECEIPT, START))
        self.check("duplicate_acceptance", evidence=(QUEUED_RECEIPT, RECEIPT, SECOND_RECEIPT, START))

    def test_receipt_turn_enrichment_requires_compatible_source_evidence(self):
        for field, value in (("turn_id", "other-turn"), ("execution_generation", 2)):
            with self.subTest(field=field):
                contradictory = replace(RECEIPT, origin=replace(RECEIPT_ORIGIN, **{field: value}))
                self.check("evidence_conflict", evidence=(QUEUED_RECEIPT, contradictory, RECEIPT, START))
        for field, value in (("request_id", "another-request"), ("generation", "generation-2")):
            with self.subTest(field=field):
                other = replace(RECEIPT, assignment=replace(NEXT, **{field: value}),
                                origin=replace(RECEIPT_ORIGIN, **{field: value}))
                self.check("duplicate_acceptance", evidence=(QUEUED_RECEIPT, other, START))
        another_position = replace(RECEIPT, seq=RECEIPT.seq + 1)
        self.check("duplicate_acceptance", evidence=(QUEUED_RECEIPT, another_position, START))
        self.check("evidence_unverified", evidence=(QUEUED_RECEIPT, replace(RECEIPT, order=None), START))
        turn_only = replace(RECEIPT, origin=replace(RECEIPT_ORIGIN, execution_generation=None))
        generation_only = replace(RECEIPT, origin=replace(RECEIPT_ORIGIN, turn_id=None))
        self.check("evidence_unverified", evidence=(turn_only, generation_only, START))

    def test_interrupted_handoff_is_reassessed_from_reread_ledger_evidence(self):
        attempted = replace(WORK, last_attempt_seq=11)
        for expected, saved_work, saved_records in (
            ("unassigned", WORK, ()),  # Predecessor completion saved, before attempting delivery.
            ("receipt_unknown", attempted, ()),  # Attempt saved, receipt lost.
            ("awaiting_start", attempted, (QUEUED_RECEIPT,)),
            ("started", attempted, (RECEIPT, START)),
            ("duplicate_acceptance", attempted, (RECEIPT, START, SECOND_RECEIPT)),
        ):
            with self.subTest(state=expected):
                before = assess((saved_work,), iter(saved_records))
                self.assertEqual(before.states, {KEY: expected})
                restored_work, restored_records = deepcopy((saved_work, saved_records))
                # The same ledger can also replay an event that was already read.
                replayed = (*reversed(restored_records), *saved_records)
                self.assertEqual(assess((restored_work,), iter(replayed)), before)

    def test_unknown_receipt_and_positive_record_delay_have_distinct_states(self):
        attempted = replace(WORK, last_attempt_seq=11, idle=True)
        unknown = Evidence("unknown", NEXT, 12, ORDER)
        self.check("receipt_unknown", attempted)
        self.check("receipt_unknown", attempted, (unknown,))
        delayed = replace(attempted, records_pending=True)
        self.check("record_delay", delayed, (RECEIPT,))
        self.check("record_delay", delayed, (START,))
        self.check("receipt_unknown", delayed, (unknown,))
        self.check("started", delayed, (unknown, START, RECEIPT))

    def test_retry_requires_current_nonreceipt_and_exhaustion_selects_redesign(self):
        failed = replace(WORK, last_attempt_seq=14, retries=1)
        absent = Evidence("not_received", NEXT, 15, ORDER)
        self.check("receipt_unknown", failed, (replace(absent, seq=12),))
        self.check("retry_possible", failed, (absent,))
        exhausted = replace(failed, retries=2)
        self.check("redesign", exhausted, (absent,))
        self.check("redesign", replace(failed, retries=0, retry_limit=0), (absent,))
        self.check("receipt_unknown", exhausted, (replace(absent, kind="unknown"),))
        self.check("evidence_conflict", failed, (RECEIPT, absent, START))
        self.check("receipt_unknown", failed, (absent, replace(absent, kind="unknown",
                                                               seq=16)))
        self.check("receipt_unknown", failed, (absent, replace(START, seq=16)))

    def test_pending_records_prevent_retry_and_redesign_until_delay_clears(self):
        absent = Evidence("not_received", NEXT, 15, ORDER)
        for retries, when_current in ((1, "retry_possible"), (2, "redesign")):
            with self.subTest(retries=retries):
                delayed = replace(WORK, last_attempt_seq=14, retries=retries, records_pending=True)
                self.check("record_delay", delayed, (absent,))
                self.check("receipt_unknown", delayed, (absent, replace(absent, kind="unknown",
                                                                        seq=16)))
                self.check(when_current, replace(delayed, records_pending=False), (absent,))

    def test_approval_stop_and_normal_completion_with_late_card(self):
        self.check("approval_pending", replace(WORK, approval_seq=11))
        self.check("stopped", replace(WORK, stopped=True, approval_seq=11), (RECEIPT, START))
        self.check("on_hold", replace(WORK, hold_reason="dependency decision"))
        closed = replace(WORK, successor=None, terminal=True)
        self.check("completed", closed)
        self.check("completed_with_late_card", replace(closed, approval_seq=11))
        self.check("approval_pending", replace(closed, approval_seq=9))
        self.check("approval_pending", replace(WORK, approval_seq=11), (RECEIPT, START))
        self.check("evidence_conflict", replace(closed, successor=NEXT))
        self.check("evidence_conflict", replace(closed, approval_seq=11), (RECEIPT,))

    def test_unresolved_question_outweighs_a_card_after_completion(self):
        closed = replace(WORK, successor=None, terminal=True, approval_seq=11)
        self.check("question_pending", replace(closed, question_pending=True))
        self.check("question_pending", replace(WORK, question_pending=True))
        self.check("completed_with_late_card", closed)

    def test_recorded_hold_outweighs_a_card_after_completion(self):
        closed = replace(WORK, successor=None, terminal=True, approval_seq=11)
        for reason in ("question", "dependency decision"):
            with self.subTest(reason=reason):
                self.check("on_hold", replace(closed, hold_reason=reason))
        self.check("completed_with_late_card", closed)
        self.check("completed_with_late_card", replace(closed, hold_reason="  "))
        self.check("approval_pending", replace(closed, approval_seq=9, hold_reason="question"))

    def test_missing_successor_is_immediate_even_with_another_active_lane(self):
        independent = WorkKey("server", "docs", "approved-docs")
        docs = Work(independent, ready_seq=4, successor=Assignment(
            independent, "writer", "generation-2", "docs-request"), retry_limit=0)
        missing = replace(WORK, successor=None, idle=True)
        result = assess((missing, docs))
        self.assertEqual(result.states, {KEY: "missing_successor", independent: "unassigned"})
        self.assertFalse(result.all_waiting_without_reason)

    def test_independent_candidate_survives_redesign_approval_or_unknown(self):
        independent = WorkKey("server", "docs", "approved-docs")
        docs = Work(independent, ready_seq=4, successor=Assignment(
            independent, "writer", "generation-2", "docs-request"), retry_limit=0)
        exhausted = replace(WORK, retries=2, last_attempt_seq=14)
        for blocked, evidence, state in (
            (exhausted, (Evidence("not_received", NEXT, 15, ORDER),), "redesign"),
            (replace(WORK, approval_seq=11), (), "approval_pending"),
            (exhausted, (), "receipt_unknown"),
            (replace(WORK, stopped=True), (), "stopped"),
        ):
            with self.subTest(state=state):
                self.assertEqual(assess((blocked, docs), evidence).states,
                                 {KEY: state, independent: "unassigned"})

    def test_all_idle_without_reason_is_detected_on_first_assessment(self):
        other = replace(KEY, lane="docs", source_id="approved-docs")
        idle = replace(WORK, idle=True)
        docs = Work(other, ready_seq=None, successor=None, retry_limit=0, idle=True)
        self.assertTrue(assess((idle, docs), (RECEIPT,)).all_waiting_without_reason)
        self.assertTrue(assess((replace(idle, hold_reason="   "), docs)).all_waiting_without_reason)
        self.assertFalse(assess((idle, replace(docs, idle=False))).all_waiting_without_reason)
        self.assertFalse(assess((replace(idle, records_pending=True),
                                 replace(docs, hold_reason="waiting for decision")),
                                (RECEIPT,)).all_waiting_without_reason)
        self.assertFalse(assess(()).all_waiting_without_reason)

    def test_started_is_historical_even_when_everyone_is_now_idle(self):
        idle = replace(WORK, idle=True, last_attempt_seq=11)
        records = (RECEIPT, START)
        result = assess((idle,), records)
        self.assertEqual(result.states, {KEY: "started"})
        self.assertTrue(result.all_waiting_without_reason)
        self.assertFalse(assess((replace(idle, idle=False),), records).all_waiting_without_reason)
        self.assertFalse(assess((replace(idle, hold_reason="review decision"),), records)
                         .all_waiting_without_reason)
        self.assertFalse(assess((replace(idle, records_pending=True),), records)
                         .all_waiting_without_reason)

    def test_invalid_bindings_and_budget_do_not_become_candidates(self):
        other = replace(KEY, lane="wrong-lane")
        self.check("evidence_conflict", replace(WORK, successor=replace(NEXT, key=other)))
        self.check("evidence_conflict", replace(WORK, retries=-1))
        self.check("evidence_conflict", replace(WORK, retries=1))
        self.check("evidence_conflict", replace(WORK, ready_seq=True))
        with self.assertRaisesRegex(ValueError, "duplicate work key"):
            assess((WORK, WORK))

    def test_matching_records_with_an_incomplete_assignment_do_not_prove_start(self):
        for field in ("recipient", "generation", "request_id"):
            with self.subTest(field=field):
                incomplete = replace(NEXT, **{field: ""})
                work = replace(WORK, successor=incomplete, last_attempt_seq=11)
                self.check("evidence_conflict", work, (replace(RECEIPT, assignment=incomplete),
                                                       replace(START, assignment=incomplete)))


if __name__ == "__main__":
    unittest.main()
