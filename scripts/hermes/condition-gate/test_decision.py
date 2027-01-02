"""파일·프로세스를 만들지 않으며 메모리의 입력과 상태만 쓰는 시험."""

import json
import unittest
from datetime import timedelta
from itertools import product

from decision import FAILED, NORMAL, STALE, WARNING, assess, parse_policy, slot, timestamp
from delivery import (
    ACKNOWLEDGED, CONFIRMED_FAILED, PENDING, UNKNOWN, ReceiptSource, evaluate, evaluate_snapshot, new_state,
    output_line, parse_receipts, status_view, validate_state,
)
from paseo_usage import normalize, policy_bindings

NOW = timestamp("2030-01-01T00:00:00Z")
IDENTITY = {"task": "task", "stage": "stage", "version": "edition", "request_id": "request"}
AVAILABLE = ReceiptSource()
UNREADABLE = ReceiptSource(handoffs_available=False, deliveries_available=False)


def at(seconds):
    return NOW + timedelta(seconds=seconds)


def policy(**rules):
    return parse_policy({
        "schema": 1, "max_age_seconds": 60, "delivery_grace_seconds": 10, "max_retries": 2,
        "items": rules or {"dev": {"kind": "development", "idle_seconds": 30}},
    })


def item(key="dev", kind="development", at_time=NOW, **fields):
    return {"key": key, "kind": kind, "observed_at": at_time.isoformat(), "evidence": f"fixture/{key}", **fields}


def snapshot(*rows, observed_at=NOW, errors=()):
    return {"schema": 1, "collected_at": observed_at.isoformat(), "items": list(rows), "errors": list(errors)}


def receipt(event, result, time, attempt=None):
    return {"event_id": event["event_id"], "item": event["item"], "at": time.isoformat(), "result": result, "attempt": attempt}


class GateTest(unittest.TestCase):
    def setUp(self):
        self.policy = policy()
        self.state = new_state("original")

    def tick(self, *items, seconds=0, source=AVAILABLE):
        now = at(seconds)
        payload = snapshot(*items, observed_at=now)
        assessment = assess(payload, self.policy, now, self.state["items"], source.handoffs, handoffs_available=source.handoffs_available)
        self.state, emitted = evaluate(self.state, assessment, self.policy, source, now)
        validate_state(self.state)
        return emitted

    def restore(self, state, assessed, source, now):
        result, emitted = evaluate(state, assessed, self.policy, source, now, state_lost=True)
        validate_state(result)
        return result, emitted

    def test_normal_output_for_one_hundred_ticks(self):
        for seconds in range(100):
            result = self.tick(item(state="active", at_time=at(seconds)), seconds=seconds)
            self.assertEqual(output_line(result), '{"wakeAgent": false}')

    def test_stalled_and_failed_are_distinct_but_waiting_is_normal(self):
        stalled, = self.tick(item(state="active", activity_at=at(-31).isoformat()))
        failed, = self.tick(item(state="failed"))
        recovery, = self.tick(item(state="waiting_user", activity_at=at(-3600).isoformat()))
        self.assertEqual([stalled["item"]["reason"], failed["item"]["reason"], recovery["type"]], ["stalled", "failed", "recovered"])
        self.assertTrue(json.loads(output_line([failed]))["wakeAgent"])

    def test_missing_malformed_stale_and_timeout_are_not_normal(self):
        cases = [
            (None, "missing", FAILED, "missing"),
            ([], None, FAILED, "malformed"),
            (snapshot(), None, FAILED, "missing_item"),
            (snapshot(item(state="active", at_time=at(-61))), None, STALE, "stale"),
            (snapshot(errors=[{"source": "dev", "reason": "timeout"}]), None, FAILED, "timeout"),
            (None, "unreadable", FAILED, "unreadable"),
            (snapshot(item(state="active", at_time=at(1))), None, FAILED, "malformed"),
            (snapshot(item(state="active"), item(state="failed")), None, FAILED, "malformed"),
        ]
        for document, input_issue, status, reason in cases:
            with self.subTest(reason=reason):
                result, = assess(document, self.policy, NOW, {}, input_issue=input_issue)
                self.assertEqual((result["state"], result["reason"]), (status, reason))

    def test_hysteresis_and_recurrence_after_recovery(self):
        self.policy = policy(disk={"kind": "disk", "direction": "above", "threshold": 80, "recovery_margin": 5, "unit": "percent"})
        def reading(value):
            return item("disk", "disk", value=value, unit="percent")

        original, = self.tick(reading(81))
        for value in (79, 80, 81, 76):
            self.assertEqual(self.tick(reading(value)), [])
        recovery, = self.tick(reading(75))
        recurrence, = self.tick(reading(81))
        self.assertEqual(recovery["type"], "recovered")
        self.assertEqual(recurrence["item"]["occurrence"], original["item"]["occurrence"] + 1)
        self.assertNotEqual(recurrence["event_id"], original["event_id"])

    def test_input_failure_cannot_reset_an_active_domain_condition(self):
        abnormal, = self.tick(item(state="failed"))
        missing, = self.tick()
        self.assertEqual(missing["item"]["reason"], "missing_item")
        recovery, = self.tick(item(state="failed"))
        self.assertEqual(recovery["type"], "recovered")
        self.assertIn(abnormal["event_id"], self.state["active"].values())

    def test_new_error_kinds_are_separate_from_count_increase(self):
        self.policy = policy(errors={"kind": "errors", "direction": "above", "threshold": 3, "recovery_margin": 0, "unit": "count"})
        def reading(value, **fields):
            return item("errors", "errors", value=value, unit="count", **fields)

        first, = self.tick(reading(1, state="new_kind", error_kind="first"))
        self.assertEqual(self.tick(reading(1, state="new_kind", error_kind="first")), [])
        second, = self.tick(reading(1, state="new_kind", error_kind="second"))
        increase, = self.tick(reading(4))
        self.assertEqual([event["item"]["reason"] for event in (first, second, increase)], ["new_error.first", "new_error.second", "threshold"])

    def test_handoff_early_late_and_absent(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        def ended(seconds):
            return item("handoffs", "handoff", at_time=at(seconds), state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)

        immediate = {"key": "handoffs", "identity": IDENTITY, "at": at(1).isoformat()}
        self.assertEqual(self.tick(ended(0)), [])
        self.assertEqual(self.tick(ended(8), seconds=8, source=ReceiptSource(handoffs=[immediate])), [])
        self.state = new_state("missing-handoff")
        missing, = self.tick(ended(8), seconds=8)
        self.assertEqual(missing["item"]["reason"], "handoff_missing")
        late = dict(immediate, at=at(9).isoformat())
        self.assertEqual(self.tick(ended(9), seconds=9, source=ReceiptSource(handoffs=[late])), [])
        self.assertTrue(self.state["events"][missing["event_id"]]["superseded"])
        self.assertEqual(self.state["events"][missing["event_id"]]["delivery"], PENDING)
        self.assertEqual(self.tick(ended(10), seconds=10, source=UNREADABLE), [])

    def test_late_handoff_receipt_closes_the_request_even_if_input_is_idle(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        missing, = self.tick(ended, seconds=6)
        failure = receipt(missing, "failure", at(6), 1)
        accepted = {"key": "handoffs", "identity": IDENTITY, "at": at(7).isoformat()}
        idle = item("handoffs", "handoff", state="idle")
        self.assertEqual(self.tick(idle, seconds=8, source=ReceiptSource([accepted], [failure])), [])
        self.assertEqual(self.tick(ended, seconds=9, source=ReceiptSource(deliveries=[failure])), [])

    def test_handoff_receipt_also_stops_retry_of_the_ongoing_notice(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        self.policy["repeat_seconds"] = 1
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        missing, = self.tick(ended, seconds=6)
        accepted_alert = receipt(missing, "success", at(6), 1)
        ongoing, = self.tick(ended, seconds=7, source=ReceiptSource(deliveries=[accepted_alert]))
        self.assertEqual(ongoing["type"], "ongoing")

        accepted_handoff = {"key": "handoffs", "identity": IDENTITY, "at": at(8).isoformat()}
        failed_ongoing = receipt(ongoing, "failure", at(8), 1)
        self.assertEqual(self.tick(ended, seconds=9, source=ReceiptSource([accepted_handoff], [accepted_alert, failed_ongoing])), [])

    def test_handoff_receipt_closes_the_confirmation_request_and_keeps_its_delivery(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        missing, = self.tick(ended, seconds=6)
        notice, = self.tick(ended, seconds=16)
        self.assertEqual(notice["type"], "delivery_check")
        accepted = {"key": "handoffs", "identity": IDENTITY, "at": at(17).isoformat()}
        confirmed_notice = receipt(notice, "success", at(17), 1)
        idle = item("handoffs", "handoff", state="idle")
        self.assertEqual(self.tick(idle, seconds=17, source=ReceiptSource([accepted], [confirmed_notice])), [])
        deliveries = {event["event_id"]: event for event in status_view(self.state)["deliveries"]}
        self.assertTrue(deliveries[missing["event_id"]]["superseded"])
        self.assertTrue(deliveries[notice["event_id"]]["superseded"])
        self.assertEqual(deliveries[notice["event_id"]]["delivery"], ACKNOWLEDGED)

    def test_handoff_receipt_before_termination_stays_unconfirmed_when_state_is_lost(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        early = {"key": "handoffs", "identity": IDENTITY, "at": at(-1).isoformat()}
        source = ReceiptSource(handoffs=[early])
        missing, = self.tick(ended, seconds=6, source=source)
        self.assertEqual(missing["item"]["reason"], "handoff_missing")
        assessment = assess(snapshot(ended), self.policy, at(7), {}, source.handoffs)
        _, (notice,) = self.restore(new_state("restored"), assessment, source, at(7))
        self.assertEqual(notice["value"]["items"][0]["delivery"], UNKNOWN)
        self.assertEqual(notice["value"]["items"][0]["records"], [])

    def test_token_baseline_and_increase_are_distinguished(self):
        self.policy = policy(tokens={"kind": "tokens"})
        def signal(status):
            return item("tokens", "tokens", state=status, unit="tokens", value=1)

        self.assertEqual(self.tick(signal("normal")), [])
        self.assertEqual(self.tick(signal("insufficient_baseline")), [])
        baseline, = status_view(self.state)["items"]
        self.assertEqual(baseline["reason"], "insufficient_baseline")
        increase, = self.tick(signal("increase"))
        self.assertEqual(increase["item"]["state"], WARNING)
        self.assertEqual(self.tick(signal("normal")), [])

    def test_token_normal_without_recovery_still_allows_confirmed_retry(self):
        self.policy = policy(tokens={"kind": "tokens"})
        increase, = self.tick(item("tokens", "tokens", state="increase", unit="tokens"))
        failure = receipt(increase, "failure", at(1), 1)
        retry, = self.tick(item("tokens", "tokens", state="normal", unit="tokens"), seconds=1, source=ReceiptSource(deliveries=[failure]))
        self.assertEqual((retry["type"], retry["event_id"], retry["attempt"]), ("condition", increase["event_id"], 2))

    def test_recovery_replaces_all_earlier_condition_bodies_for_that_item(self):
        stalled, = self.tick(item(state="active", activity_at=at(-31).isoformat()))
        failed, = self.tick(item(state="failed"), seconds=1)
        old_failure = receipt(stalled, "failure", at(2), 1)
        resolved, = self.tick(item(state="active"), seconds=2, source=ReceiptSource(deliveries=[old_failure]))
        self.assertEqual((resolved["type"], resolved["before"]["reason"]), ("recovered", "failed"))

        latest_failure = receipt(failed, "failure", at(3), 1)
        self.assertEqual(self.tick(item(state="active"), seconds=3, source=ReceiptSource(deliveries=[old_failure, latest_failure])), [])
        for original in (stalled, failed):
            delivery = self.state["events"][original["event_id"]]
            self.assertEqual(delivery["attempt"], 1)
            self.assertEqual(delivery["confirmed_failures"], 1)

    def test_recovery_replaces_an_ongoing_notice_body(self):
        self.policy["repeat_seconds"] = 2
        condition, = self.tick(item(state="failed"))
        received = receipt(condition, "success", at(1), 1)
        ongoing, = self.tick(item(state="failed"), seconds=2, source=ReceiptSource(deliveries=[received]))
        self.assertEqual(ongoing["type"], "ongoing")
        failure = receipt(ongoing, "failure", at(3), 1)
        recovery, = self.tick(item(state="active"), seconds=3, source=ReceiptSource(deliveries=[received, failure]))
        self.assertEqual(recovery["type"], "recovered")

    def test_recurrence_suppresses_failed_recovery_deliveries_now_and_later(self):
        failed = item(state="failed")
        for failure_seconds in (2, 3):
            with self.subTest(failure_seconds=failure_seconds):
                self.state = new_state("recurred")
                first, = self.tick(failed)
                first_ack = receipt(first, "success", NOW, 1)
                recovery, = self.tick(item(state="active"), seconds=1, source=ReceiptSource(deliveries=[first_ack]))
                recovery_failure = receipt(recovery, "failure", at(failure_seconds), 1)
                records = [first_ack, recovery_failure] if failure_seconds == 2 else [first_ack]
                recurring, = self.tick(failed, seconds=2, source=ReceiptSource(deliveries=records))
                self.assertEqual(recurring["type"], "condition")
                new_ack = receipt(recurring, "success", at(3), 1)
                self.assertEqual(self.tick(failed, seconds=3, source=ReceiptSource(deliveries=[first_ack, new_ack, recovery_failure])), [])
                old_delivery = self.state["events"][recovery["event_id"]]
                self.assertEqual(old_delivery["attempt"], 1)
                self.assertEqual(old_delivery["confirmed_failures"], 1)

    def test_old_failure_waits_then_becomes_unknown(self):
        original, = self.tick(item(state="failed"))
        first_failure = receipt(original, "failure", at(1), 1)
        again, = self.tick(item(state="failed"), seconds=1, source=ReceiptSource(deliveries=[first_failure]))
        self.assertEqual(again["event_id"], original["event_id"])
        self.assertEqual(again["attempt"], 2)
        self.assertEqual(self.tick(item(state="failed"), seconds=4, source=ReceiptSource(deliveries=[first_failure])), [])
        self.assertEqual(self.state["events"][again["event_id"]]["delivery"], PENDING)
        review, = self.tick(item(state="failed"), seconds=11, source=ReceiptSource(deliveries=[first_failure]))
        self.assertEqual(review["type"], "delivery_check")
        self.assertEqual(review["value"], {"event_id": original["event_id"]})
        self.assertEqual(self.state["events"][again["event_id"]]["delivery"], UNKNOWN)
        self.assertEqual(self.tick(item(state="failed"), seconds=12, source=ReceiptSource(deliveries=[first_failure])), [])

    def test_confirmed_failure_of_last_attempt_is_only_retried_to_limit(self):
        record, = self.tick(item(state="failed"))
        for attempt in (1, 2):
            current_failure = receipt(record, "failure", at(attempt), attempt)
            again, = self.tick(item(state="failed"), seconds=attempt, source=ReceiptSource(deliveries=[current_failure]))
            self.assertEqual(again["event_id"], record["event_id"])
            self.assertEqual(again["attempt"], attempt + 1)
        limit = receipt(record, "failure", at(3), 3)
        notice, = self.tick(item(state="failed"), seconds=3, source=ReceiptSource(deliveries=[limit]))
        self.assertEqual(notice["type"], "delivery_check")
        self.assertEqual(status_view(self.state)["counters"]["failed"], {
            "emitted": 1, "acknowledged": 0, "confirmed_failed": 1, "unknown": 1, "duplicates": 0,
        })

    def test_attemptless_failure_and_unreadable_source_have_no_retry(self):
        for readable in (True, False):
            with self.subTest(readable=readable):
                self.state = new_state("unknown-delivery")
                original, = self.tick(item(state="failed"))
                record = receipt(original, "failure", at(1))
                if readable:
                    source = parse_receipts({"schema": 1, "handoffs": [], "deliveries": [record]}, at(1))
                else:
                    source = UNREADABLE
                check, = self.tick(item(state="failed"), seconds=1, source=source)
                self.assertEqual(check["type"], "delivery_check")
                self.assertEqual(self.tick(item(state="failed"), seconds=12, source=source), [])

    def test_i4_can_be_read_when_i6_is_unavailable(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ack = {"key": "handoffs", "identity": IDENTITY, "at": at(1).isoformat()}
        source = parse_receipts({"schema": 1, "handoffs": [ack], "deliveries": [], "deliveries_available": False}, at(8))
        ended = item("handoffs", "handoff", at_time=at(8), state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        self.assertEqual(self.tick(ended, seconds=8, source=source), [])

    def test_invalid_i6_rows_leave_valid_i4_available_and_prevent_unsafe_retry(self):
        self.policy = policy(dev={"kind": "development", "idle_seconds": 30}, handoffs={"kind": "handoff", "grace_seconds": 5})
        failed = item(state="failed")
        idle = item("handoffs", "handoff", state="idle")
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        acknowledged = {"key": "handoffs", "identity": IDENTITY, "at": at(7).isoformat()}
        for bad_result, bad_metadata in (("bad", None), ("failure", {"event_type": "invalid"})):
            with self.subTest(bad_result=bad_result, bad_metadata=bad_metadata):
                self.state = new_state("mixed-receipts")
                dev, = self.tick(failed, idle)
                known_failure = receipt(dev, "failure", at(1), 1)
                invalid = dict(known_failure, event_id="unrelated", result=bad_result)
                if bad_metadata is not None:
                    invalid["item"] = dict(invalid["item"], **bad_metadata)
                source = parse_receipts({"schema": 1, "handoffs": [acknowledged], "deliveries": [known_failure, invalid]}, at(8))
                self.assertFalse(source.deliveries_available)
                notice, = self.tick(failed, ended, seconds=8, source=source)
                self.assertEqual((notice["type"], notice["item"]["key"]), ("delivery_check", "dev"))

    def test_invalid_i4_does_not_discard_valid_i6(self):
        failed = item(state="failed")
        event, = self.tick(failed)
        accepted = receipt(event, "success", at(1), 1)
        source = parse_receipts({"schema": 1, "handoffs": [{"at": "invalid"}], "deliveries": [accepted]}, at(1))
        self.assertEqual(self.tick(failed, seconds=1, source=source), [])
        self.assertEqual(self.state["events"][event["event_id"]]["delivery"], ACKNOWLEDGED)

    def test_unreadable_i4_is_not_an_empty_receipt_list(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        accepted = {"key": "handoffs", "identity": IDENTITY, "at": at(7).isoformat()}
        invalid = dict(accepted, at="invalid")
        cases = [([], "handoff_missing"), ([invalid], "handoff_receipts_unreadable"),
                 ({}, "handoff_receipts_unreadable"), ([accepted], None), ([invalid, accepted], None)]
        for handoffs, reason in cases:
            with self.subTest(handoffs=handoffs):
                self.state = new_state("handoff-receipt-reading")
                source = parse_receipts({"schema": 1, "handoffs": handoffs, "deliveries": []}, at(8))
                emitted = self.tick(ended, seconds=8, source=source)
                self.assertEqual([event["item"]["reason"] for event in emitted], [] if reason is None else [reason])

    def test_unreadable_i4_does_not_allow_retry_or_reminder_of_a_handoff(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        self.policy["repeat_seconds"] = 1
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        for result in ("success", "failure"):
            with self.subTest(result=result):
                self.state = new_state("unreadable-handoff-retry")
                missing, = self.tick(ended, seconds=6)
                known_result = receipt(missing, result, at(7), 1)
                source = parse_receipts({"schema": 1, "handoffs": [{"at": "invalid"}], "deliveries": [known_result]}, at(8))
                notice, = self.tick(ended, seconds=8, source=source)
                self.assertEqual(notice["item"]["reason"], "handoff_receipts_unreadable")
                original = self.state["events"][missing["event_id"]]
                self.assertEqual(original["attempt"], 1)
                self.assertEqual(original["delivery"], ACKNOWLEDGED if result == "success" else CONFIRMED_FAILED)

    def test_success_from_any_attempt_and_repeat_is_opt_in(self):
        record, = self.tick(item(state="failed"))
        failure = receipt(record, "failure", at(1), 1)
        self.tick(item(state="failed"), seconds=1, source=ReceiptSource(deliveries=[failure]))
        success = receipt(record, "success", at(2), 1)
        source = ReceiptSource(deliveries=[failure, success])
        self.assertEqual(self.tick(item(state="failed"), seconds=2, source=source), [])
        self.assertEqual(self.state["events"][record["event_id"]]["delivery"], ACKNOWLEDGED)
        self.assertEqual(self.tick(item(state="failed"), seconds=20, source=source), [])
        self.policy["repeat_seconds"] = 10
        reminder, = self.tick(item(state="failed"), seconds=21, source=source)
        self.assertEqual(reminder["type"], "ongoing")
        self.assertNotEqual(reminder["event_id"], record["event_id"])

    def test_loss_does_not_retry_pending_acknowledged_or_unknown(self):
        original, = self.tick(item(state="failed"))
        failure = receipt(original, "failure", at(1), 1)
        assessment = assess(snapshot(item(state="failed")), self.policy, at(4), {})
        for outcome, deliveries in (
            (PENDING, [failure]), (ACKNOWLEDGED, [receipt(original, "success", at(2), 1)]), (UNKNOWN, []),
        ):
            for damage in ("missing", "corrupt"):
                for available in (True, False):
                    with self.subTest(outcome=outcome, damage=damage, available=available):
                        source = ReceiptSource(deliveries=deliveries if available else [], deliveries_available=available)
                        recovered, events = self.restore(new_state(f"recovered-{damage}"), assessment, source, at(4))
                        self.assertEqual([e["type"] for e in events], ["state_lost"])
                        notice = events[0]
                        self.assertEqual(len(notice["value"]["items"]), 1)
                        expected = ACKNOWLEDGED if outcome == ACKNOWLEDGED and available else UNKNOWN
                        self.assertEqual(notice["value"]["items"][0]["delivery"], expected)
                        self.assertNotIn(original["event_id"], [e["event_id"] for e in events])
                        _, subsequent = evaluate(validate_state(recovered), assessment, self.policy, source, at(5))
                        self.assertEqual(subsequent, [])

    def test_recovery_notice_dedup_and_new_event_after_actual_recovery(self):
        original, = self.tick(item(state="failed"))
        assessment = assess(snapshot(item(state="failed")), self.policy, at(4), {})
        original_ack = receipt(original, "success", at(3), 1)
        self.state, events = self.restore(new_state("second"), assessment, ReceiptSource(deliveries=[original_ack]), at(4))
        notice, = events
        deliveries = [original_ack, receipt(notice, "failure", at(4), 1)]
        _, repeated = self.restore(new_state("third"), assessment, ReceiptSource(deliveries=deliveries), at(4))
        self.assertEqual(repeated, [])
        malformed_i6 = dict(receipt(notice, "failure", at(4), 1), result="invalid")
        source = parse_receipts({"schema": 1, "handoffs": [], "deliveries": deliveries + [malformed_i6]}, at(4))
        self.assertFalse(source.deliveries_available)
        _, repeated = self.restore(new_state("fourth"), assessment, source, at(4))
        self.assertEqual(repeated, [])
        self.tick(item(state="active"), seconds=5)
        latest, = self.tick(item(state="failed"), seconds=6)
        self.assertNotEqual(latest["event_id"], original["event_id"])
        self.assertEqual(latest["item"]["occurrence"], 2)

    def test_confirmation_notice_receipt_cannot_confirm_the_original_after_state_loss(self):
        failed = item(state="failed")
        original, = self.tick(failed)
        check, = self.tick(failed, seconds=11)
        self.assertEqual(check["type"], "delivery_check")
        confirmed_check = receipt(check, "success", at(12), 1)
        self.assertEqual(self.tick(failed, seconds=12, source=ReceiptSource(deliveries=[confirmed_check])), [])

        assessment = assess(snapshot(failed), self.policy, at(13), {})
        recovered, (notice,) = self.restore(new_state("restored"), assessment, ReceiptSource(deliveries=[confirmed_check]), at(13))
        self.assertEqual(notice["value"]["items"][0]["delivery"], UNKNOWN)
        self.assertNotIn(check["event_id"], recovered["active"].values())

        confirmed_original = receipt(original, "success", at(12), 1)
        recovered, (notice,) = self.restore(new_state("other"), assessment, ReceiptSource(deliveries=[confirmed_check, confirmed_original]), at(13))
        self.assertEqual(notice["value"]["items"][0]["delivery"], ACKNOWLEDGED)
        self.assertIn(original["event_id"], recovered["active"].values())

    def test_state_loss_and_unreadable_i4_preserve_the_same_handoff_episode(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        original, = self.tick(ended, seconds=6)
        for known_result in ("success", "failure", None):
            with self.subTest(known_result=known_result):
                previous = [receipt(original, known_result, at(7), 1)] if known_result else []
                source = ReceiptSource(deliveries=previous, handoffs_available=False)
                assessed = assess(snapshot(ended), self.policy, at(8), {}, handoffs_available=False)
                self.state, (notice,) = self.restore(new_state("restored"), assessed, source, at(8))
                self.assertEqual(notice["type"], "state_lost")
                self.state = json.loads(json.dumps(self.state))
                notices = self.tick(ended, seconds=10, source=ReceiptSource(deliveries=previous))
                late, = [event for event in notices if event["type"] == "state_lost"]
                self.assertEqual(late["value"]["items"][0]["identity"], IDENTITY)
                self.assertEqual(late["value"]["items"][0]["delivery"], ACKNOWLEDGED if known_result == "success" else UNKNOWN)
                self.assertFalse(any(event["type"] == "condition" for event in notices))
                if known_result == "success":
                    self.assertIn(original["event_id"], self.state["active"].values())

    def test_history_of_recovery_does_not_turn_first_abnormal_observation_into_a_body(self):
        failed = item(state="failed")
        prior, = self.tick(failed)
        prior_receipt = receipt(prior, "success", NOW, 1)
        recovered, = self.tick(item(state="active"), seconds=1, source=ReceiptSource(deliveries=[prior_receipt]))
        source = ReceiptSource(deliveries=[prior_receipt, receipt(recovered, "success", at(1), 1)])
        assessed = assess(None, self.policy, at(2), {}, input_issue="missing")
        self.state, _ = self.restore(new_state("restored"), assessed, source, at(2))
        alerts = self.tick(failed, seconds=3, source=source)
        self.assertEqual([event["type"] for event in alerts], ["recovered", "state_lost"])
        self.assertEqual(alerts[-1]["value"]["items"][0]["delivery"], UNKNOWN)

    def test_i6_outage_does_not_hold_a_readable_target_or_replay_its_body(self):
        failed = item(state="failed")
        assessed = assess(snapshot(failed), self.policy, at(2), {})
        self.state, (notice,) = self.restore(new_state("restored"), assessed, UNREADABLE, at(2))
        self.assertEqual(notice["value"]["items"][0]["key"], "dev")
        self.assertEqual(notice["value"]["items"][0]["delivery"], UNKNOWN)
        self.assertEqual(self.state["unseen"], {"sources": [], "targets": []})
        self.assertEqual(self.tick(failed, seconds=3, source=UNREADABLE), [])
        self.assertEqual(self.tick(failed, seconds=4), [])

    def test_late_success_confirms_the_identified_restored_incident_without_resending(self):
        failed = item(state="failed")
        original, = self.tick(failed)
        failed_first = receipt(original, "failure", at(1), 1)
        retry, = self.tick(failed, seconds=1, source=ReceiptSource(deliveries=[failed_first]))
        self.assertEqual((retry["event_id"], retry["attempt"]), (original["event_id"], 2))
        assessed = assess(snapshot(failed), self.policy, at(2), {})
        self.state, (notice,) = self.restore(new_state("restored"), assessed, ReceiptSource(deliveries=[failed_first]), at(2))
        self.assertEqual(notice["value"]["items"][0]["delivery"], UNKNOWN)

        other_success = dict(receipt(retry, "success", at(3), 2), event_id="unrelated")
        last_failure = receipt(retry, "failure", at(3), 2)
        records = [failed_first, receipt(notice, "success", at(2), 1), other_success, last_failure]
        self.assertEqual(self.tick(failed, seconds=3, source=ReceiptSource(deliveries=records)), [])
        self.assertEqual(self.state["events"][original["event_id"]]["delivery"], UNKNOWN)

        records.append(receipt(retry, "success", at(4), 2))
        for seconds in (4, 38):
            self.assertEqual(self.tick(item(state="failed", at_time=at(seconds)), seconds=seconds, source=ReceiptSource(deliveries=records)), [])
        view = status_view(self.state)
        event, = [event for event in view["deliveries"] if event["event_id"] == original["event_id"]]
        self.assertEqual((event["attempt"], event["delivery"]), (0, ACKNOWLEDGED))
        counts = view["counters"]["failed"]
        self.assertEqual((counts["acknowledged"], counts["unknown"]), (1, 0))

    def test_unknown_restored_incident_does_not_accept_an_unproven_event_number(self):
        failed = item(state="failed")
        assessed = assess(snapshot(failed), self.policy, NOW, {})
        self.state, (notice,) = self.restore(new_state("unidentified"), assessed, AVAILABLE, NOW)
        incident_id, = self.state["active"].values()
        supposed = receipt(self.state["events"][incident_id], "success", at(1), 1)
        notices_ack = receipt(notice, "success", at(1), 1)
        self.assertEqual(self.tick(failed, seconds=1, source=ReceiptSource(deliveries=[supposed, notices_ack])), [])
        self.assertEqual(self.state["events"][incident_id]["delivery"], UNKNOWN)

    def test_equal_local_and_i6_numbers_do_not_prove_a_restored_incident_identity(self):
        failed = item(state="failed")
        prior, = self.tick(failed)
        earlier_failure = receipt(prior, "failure", NOW, 1)
        assessed = assess(snapshot(failed), self.policy, at(1), {})
        # Two deliberately identical generations exercise the conservative fallback.
        self.state, _ = self.restore(new_state("original"), assessed, ReceiptSource(deliveries=[earlier_failure]), at(1))
        incident_id, = self.state["active"].values()
        self.assertEqual(incident_id, prior["event_id"])
        source = ReceiptSource(deliveries=[earlier_failure, receipt(prior, "success", at(2), 1)])
        self.assertEqual(self.tick(failed, seconds=2, source=source), [])
        self.assertEqual(self.state["events"][incident_id]["delivery"], UNKNOWN)

    def test_stale_sibling_does_not_hold_a_readable_target_of_the_same_source(self):
        first = item(state="failed", identity={"task": "a"})
        second = item(state="failed", identity={"task": "b"})
        first_alarm, second_alarm = self.tick(first, second)
        received = ReceiptSource(deliveries=[receipt(first_alarm, "success", NOW, 1), receipt(second_alarm, "success", NOW, 1)])
        unavailable = assess(None, self.policy, at(1), {}, input_issue="missing")
        self.state, _ = self.restore(new_state("restored"), unavailable, UNREADABLE, at(1))

        partial = self.tick(first, dict(second, observed_at=at(-120).isoformat()), seconds=2, source=received)
        first_notice, = [event for event in partial if event["type"] == "state_lost"]
        self.assertEqual(first_notice["value"]["items"][0]["identity"], {"task": "a"})
        self.assertFalse(any(event["type"] == "condition" and event["item"]["kind"] == "development" for event in partial))
        self.assertEqual(self.state["unseen"]["sources"], [])
        self.assertEqual(len(self.state["unseen"]["targets"]), 1)
        complete = self.tick(first, second, seconds=3, source=received)
        second_notice, = [event for event in complete if event["type"] == "state_lost"]
        self.assertEqual(second_notice["value"]["items"][0]["identity"], {"task": "b"})
        self.assertEqual(set(self.state["active"].values()), {first_alarm["event_id"], second_alarm["event_id"]})

    def test_new_failure_after_a_valid_read_is_sent_while_a_sibling_is_unseen(self):
        normal = item(state="active", identity={"task": "a"})
        stale = item(state="failed", identity={"task": "b"}, at_time=at(-120))
        assessed = assess(snapshot(normal, stale), self.policy, NOW, {})
        self.state, (notice,) = self.restore(new_state("restored"), assessed, AVAILABLE, NOW)
        self.assertEqual(notice["type"], "state_lost")
        alarm, = self.tick(dict(normal, state="failed"), stale, seconds=1, source=UNREADABLE)
        self.assertEqual((alarm["type"], alarm["item"]["identity"]), ("condition", {"task": "a"}))
        self.assertEqual(self.state["unseen"]["targets"], [slot(stale)])

    def test_first_normal_observation_after_loss_retains_the_latest_occurrence(self):
        failed = item(state="failed")
        original, = self.tick(failed)
        delivered = ReceiptSource(deliveries=[receipt(original, "success", NOW, 1)])
        unavailable = assess(None, self.policy, at(1), {}, input_issue="missing")
        self.state, _ = self.restore(new_state("restored"), unavailable, delivered, at(1))
        self.assertEqual([event["type"] for event in self.tick(item(state="active"), seconds=2, source=delivered)], ["recovered"])
        recurrence, = self.tick(failed, seconds=3, source=delivered)
        self.assertNotEqual(recurrence["event_id"], original["event_id"])
        self.assertEqual(recurrence["item"]["occurrence"], original["item"]["occurrence"] + 1)

    def test_first_abnormal_observation_after_a_recorded_recovery_starts_the_next_occurrence_silently(self):
        failed, normal = item(state="failed"), item(state="active")
        for closed in (1, 2):
            with self.subTest(closed=closed):
                self.state = new_state("original")
                records = []
                for i in range(closed):
                    original, = self.tick(failed, seconds=2 * i, source=ReceiptSource(deliveries=records))
                    records.append(receipt(original, "success", at(2 * i), 1))
                    recovered, = self.tick(normal, seconds=2 * i + 1, source=ReceiptSource(deliveries=records))
                    records.append(receipt(recovered, "success", at(2 * i + 1), 1))

                assessed = assess(snapshot(failed), self.policy, at(4), {})
                self.state, (notice,) = self.restore(new_state("restored"), assessed, ReceiptSource(deliveries=records), at(4))
                self.assertEqual(notice["type"], "state_lost")
                silent_id, = self.state["active"].values()
                self.assertNotIn(silent_id, {row["event_id"] for row in records})
                silent = self.state["events"][silent_id]
                self.assertEqual((silent["item"]["occurrence"], silent["attempt"], silent["delivery"]), (closed + 1, 0, UNKNOWN))

                records.append(receipt(notice, "success", at(4), 1))
                source = ReceiptSource(deliveries=records)
                self.assertEqual(self.tick(failed, seconds=5, source=source), [])
                next_recovery, = self.tick(normal, seconds=6, source=source)
                following, = self.tick(failed, seconds=7, source=ReceiptSource(deliveries=records + [receipt(next_recovery, "success", at(6), 1)]))
                self.assertEqual([next_recovery["item"]["occurrence"], following["item"]["occurrence"]], [closed + 1, closed + 2])

    def test_short_transition_sequences_recover_with_the_same_occurrences_as_an_intact_state(self):
        target = slot(item(identity={}))

        def step(state, signal, seconds, receipts, *, loss=False):
            now = at(seconds)
            row = item(state="failed" if signal == "b" else "active", at_time=now)
            if signal == "a":
                row["activity_at"] = at(seconds - 31).isoformat()
            document = snapshot(row, observed_at=now)
            assessed = assess(document, self.policy, now, state["items"])
            state, events = evaluate(state, assessed, self.policy, ReceiptSource(deliveries=receipts), now, state_lost=loss)
            receipts = receipts + [receipt(event, "success", now, event["attempt"]) for event in events]
            state, settled = evaluate(state, assessed, self.policy, ReceiptSource(deliveries=receipts), now)
            self.assertEqual(settled, [])
            return validate_state(state), events, receipts

        def active(state):
            return state["events"].get(state["active"].get(target))

        def events_with_occurrences(events):
            return [(event["type"], event["item"]["occurrence"]) for event in events]

        for length in range(1, 5):
            for signals in product(("normal", "a", "b"), repeat=length):
                intact = new_state("intact")
                receipts = []
                trail = []
                for point, signal in enumerate(signals):
                    intact, events, receipts = step(intact, signal, point, receipts)
                    trail.append((intact, events, receipts))

                for point, signal in enumerate(signals):
                    for damage, already_recorded in product(("missing", "damaged"), (False, True)):
                        with self.subTest(signals=signals, point=point, damage=damage, recorded=already_recorded):
                            known = trail[point][2] if already_recorded else trail[point - 1][2] if point else []
                            restored, alarms, evidence = step(new_state(damage), signal, point, known, loss=True)
                            self.assertEqual([event["type"] for event in alarms], ["state_lost"])
                            before = trail[point][0]
                            self.assertEqual(restored["occurrences"], before["occurrences"])
                            baseline_incident, restored_incident = active(before), active(restored)
                            if baseline_incident:
                                known_ids = {row["event_id"] for row in known}
                                if baseline_incident["event_id"] in known_ids:
                                    self.assertEqual(restored_incident["event_id"], baseline_incident["event_id"])
                                    self.assertEqual(restored_incident["delivery"], ACKNOWLEDGED)
                                else:
                                    self.assertEqual(restored_incident["delivery"], UNKNOWN)
                            else:
                                self.assertIsNone(restored_incident)

                            for following in range(point + 1, length):
                                restored, alarms, evidence = step(restored, signals[following], following, evidence)
                                expected, expected_alarms, _ = trail[following]
                                self.assertEqual(events_with_occurrences(alarms), events_with_occurrences(expected_alarms))
                                self.assertEqual(restored["occurrences"], expected["occurrences"])
                                if alarms and active(expected):
                                    self.assertEqual(active(restored)["delivery"], active(expected)["delivery"])

    def test_unrecorded_recovery_does_not_prove_another_occurrence_after_state_loss(self):
        failed = item(state="failed")
        original, = self.tick(failed)
        i6 = ReceiptSource(deliveries=[receipt(original, "success", NOW, 1)])
        recovered, = self.tick(item(state="active"), seconds=1, source=i6)
        self.assertEqual(recovered["type"], "recovered")
        assessed = assess(snapshot(failed), self.policy, at(2), {})
        self.state, (notice,) = self.restore(new_state("restored"), assessed, i6, at(2))
        self.assertEqual(notice["type"], "state_lost")
        self.assertEqual(self.state["active"][slot(dict(failed, identity={}))], original["event_id"])
        self.assertEqual(self.state["events"][original["event_id"]]["item"]["occurrence"], 1)

    def test_numeric_recovery_sequences_match_intact_state(self):
        target = slot(item("ram", "memory", identity={"task": "main"}))

        def tick(state, now, document, records, *, lost=False):
            state, events = evaluate_snapshot(state, document, self.policy, ReceiptSource(deliveries=records), now,
                                              state_lost=lost)
            records = records + [receipt(event, "success", now, event["attempt"]) for event in events]
            state, settled = evaluate_snapshot(state, document, self.policy, ReceiptSource(deliveries=records), now)
            self.assertEqual(settled, [])
            return validate_state(state), events, records

        def reading(value, now, task="main"):
            value = value if direction == "above" else 160 - value
            return item("ram", "memory", now, value=value, unit="pct", identity={"task": task})

        def compare_state(actual, expected):
            self.assertEqual(actual["items"][target], expected["items"][target])
            self.assertEqual(actual["occurrences"].get(target), expected["occurrences"].get(target))

        def domain_events(events):
            return [(event["type"], event["item"]["occurrence"]) for event in events if slot(event["item"]) == target]

        for direction in ("above", "below"):
            self.policy = policy(ram={"kind": "memory", "direction": direction, "threshold": 80,
                                      "recovery_margin": 5, "unit": "pct"})
            for length in range(1, 5):
                for values in product((81, 79, 75), repeat=length):
                    intact, records, trail = new_state("intact"), [], []
                    for point, value in enumerate(values):
                        now = at(point)
                        document = snapshot(reading(value, now), observed_at=now)
                        intact, events, records = tick(intact, now, document, records)
                        trail.append((intact, domain_events(events), records))

                    for point, (value, expected) in enumerate(zip(values, trail)):
                        for delay in ("none", "source", "target"):
                            with self.subTest(direction=direction, values=values, point=point, delay=delay):
                                known = trail[point - 1][2] if point else []
                                restored = new_state("restored")
                                now = at(point)
                                if delay != "none":
                                    pending = (snapshot(observed_at=now, errors=[{"source": "ram", "reason": "timeout"}])
                                               if delay == "source" else snapshot(reading(79, now, "sibling"), observed_at=now))
                                    restored, initial, known = tick(restored, now, pending, known, lost=True)
                                    self.assertEqual([event["type"] for event in initial], ["state_lost"])
                                    if delay == "target":
                                        self.assertEqual(restored["items"][slot(reading(79, now, "sibling"))]["state"], NORMAL)
                                document = snapshot(reading(value, now), observed_at=now)
                                restored, alarms, known = tick(restored, now, document, known, lost=delay == "none")
                                known_target = point > 0 and target in trail[point - 1][0]["occurrences"]
                                first_after_loss = delay != "target" or known_target
                                self.assertEqual(domain_events(alarms), [] if first_after_loss else expected[1])
                                compare_state(restored, expected[0])
                                active = restored["active"].get(target)
                                if active and first_after_loss:
                                    notice, = [event for event in alarms if event["type"] == "state_lost"]
                                    self.assertEqual([entry["identity"] for entry in notice["value"]["items"]], [{"task": "main"}])
                                    original = expected[0]["active"][target]
                                    if any(record["event_id"] == original for record in known):
                                        self.assertEqual(active, original)
                                        self.assertEqual(restored["events"][active]["delivery"], ACKNOWLEDGED)

                                for following in range(point + 1, length):
                                    now = at(following)
                                    document = snapshot(reading(values[following], now), observed_at=now)
                                    restored, alarms, known = tick(restored, now, document, known)
                                    self.assertEqual(domain_events(alarms), trail[following][1])
                                    compare_state(restored, trail[following][0])

    def test_restored_numeric_history_does_not_change_i4_handoff_boundary(self):
        self.policy = policy(ram={"kind": "memory", "direction": "above", "threshold": 80, "recovery_margin": 5, "unit": "pct"},
                             handoffs={"kind": "handoff", "grace_seconds": 5})
        ram = item("ram", "memory", value=81, unit="pct")
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        events = self.tick(ram, ended, seconds=5)
        deliveries = [receipt(event, "success", at(5), 1) for event in events]
        document = snapshot(dict(ram, value=79), ended)
        restored, (notice,) = evaluate_snapshot(new_state("restored"), document, self.policy,
                                                ReceiptSource(deliveries=deliveries, handoffs_available=False),
                                                at(6), state_lost=True)
        self.assertEqual({row["key"]: row["state"] for row in notice["value"]["items"]},
                         {"handoffs": FAILED, "ram": WARNING})
        self.assertEqual(notice["value"]["unreadable"],
                         [{"key": "handoffs", "identity": IDENTITY, "reason": "handoff_receipts_unreadable"}])
        self.assertEqual(restored["items"][slot(dict(ram, identity={}))]["state"], WARNING)
        self.assertNotIn(slot(ended), restored["items"])
        i4 = {"key": "handoffs", "identity": IDENTITY, "at": at(6).isoformat()}
        restored, _ = evaluate_snapshot(restored, document, self.policy, ReceiptSource([i4], deliveries), at(7))
        self.assertEqual((restored["items"][slot(ended)]["state"], restored["items"][slot(ended)]["reason"]),
                         (NORMAL, "handoff_acknowledged"))

    def test_numeric_recovery_uses_failed_i6_evidence_and_can_have_no_evidence(self):
        self.policy = policy(ram={"kind": "memory", "direction": "above", "threshold": 80, "recovery_margin": 5, "unit": "pct"})
        reading = item("ram", "memory", value=81, unit="pct", identity={})
        original, = self.tick(reading)
        document = snapshot(dict(reading, value=79))
        failure = receipt(original, "failure", NOW, 1)
        for deliveries, expected in (([failure], WARNING), ([], NORMAL)):
            with self.subTest(evidence=bool(deliveries)):
                source = ReceiptSource(deliveries=deliveries, deliveries_available=False)
                restored, (notice,) = evaluate_snapshot(new_state("restored"), document, self.policy, source, at(1), state_lost=True)
                self.assertEqual(notice["type"], "state_lost")
                self.assertEqual(restored["items"][slot(reading)]["state"], expected)
                if deliveries:
                    self.assertEqual(restored["active"][slot(reading)], original["event_id"])
                    self.assertEqual(restored["events"][original["event_id"]]["delivery"], UNKNOWN)
                else:
                    self.assertEqual(notice["value"]["items"], [])

    def test_readable_handoff_remains_observed_while_its_grace_period_runs(self):
        self.policy = policy(handoffs={"kind": "handoff", "grace_seconds": 5})
        ended = item("handoffs", "handoff", state="ended", ended_at=NOW.isoformat(), identity=IDENTITY)
        other = dict(ended, identity=dict(IDENTITY, request_id="other"))
        acknowledged = {"key": "handoffs", "identity": other["identity"], "at": at(1).isoformat()}
        for companion in (False, True):
            with self.subTest(companion=companion):
                rows = [ended, other] if companion else [ended]
                source = ReceiptSource(handoffs=[acknowledged]) if companion else AVAILABLE
                assessed = assess(snapshot(*rows), self.policy, at(1), {}, source.handoffs)
                self.state, (notice,) = self.restore(new_state("grace"), assessed, source, at(1))
                self.assertEqual(notice["type"], "state_lost")
                self.assertEqual(self.tick(*rows, seconds=4, source=source), [])
                alarm, = self.tick(*rows, seconds=5, source=source)
                self.assertEqual((alarm["type"], alarm["item"]["reason"], alarm["item"]["identity"]),
                                 ("condition", "handoff_missing", IDENTITY))

    def test_readable_insufficient_token_baseline_does_not_hide_a_later_increase(self):
        self.policy = policy(tokens={"kind": "tokens"})
        insufficient = item("tokens", "tokens", state="insufficient_baseline", unit="tokens", identity={"task": "a"})
        assessed = assess(snapshot(insufficient), self.policy, at(1), {})
        for task in ("a", "b"):
            with self.subTest(task=task):
                self.state, (notice,) = self.restore(new_state("baseline"), assessed, AVAILABLE, at(1))
                self.assertEqual(notice["type"], "state_lost")
                increase = dict(insufficient, state="increase", identity={"task": task})
                alarm, = self.tick(increase, seconds=2)
                self.assertEqual((alarm["type"], alarm["item"]["reason"]), ("condition", "token_increase"))

    def test_late_success_from_an_old_occurrence_does_not_rewind_recovery(self):
        failed = item(state="failed")
        for delayed in (False, True):
            with self.subTest(delayed=delayed):
                self.state = new_state("original")
                first, = self.tick(failed)
                recovered, = self.tick(item(state="active"), seconds=1)
                recovery_ack = receipt(recovered, "success", at(1), 1)
                second, = self.tick(failed, seconds=2, source=ReceiptSource(deliveries=[recovery_ack]))
                known = ReceiptSource(deliveries=[receipt(first, "success", at(4 if delayed else 0), 1), recovery_ack,
                                                  receipt(second, "success", at(3), 1)])
                self.assertEqual(self.tick(failed, seconds=5, source=known), [])
                assessed = assess(snapshot(item(state="active")), self.policy, at(6), {})
                self.state, (notice,) = self.restore(new_state("restored"), assessed, known, at(6))
                self.assertEqual(notice["type"], "state_lost")
                current, = self.tick(failed, seconds=7, source=known)
                self.assertEqual([event["item"]["occurrence"] for event in (first, second, current)], [1, 2, 3])

    def test_receipt_generation_chooses_the_latest_series_only_when_known(self):
        failed, normal = item(state="failed"), item(state="active")
        earlier, = self.tick(failed)
        recovered, = self.tick(normal, seconds=1)
        old_latest, = self.tick(failed, seconds=2, source=ReceiptSource(deliveries=[receipt(recovered, "success", at(1), 1)]))
        self.assertEqual(old_latest["item"]["occurrence"], earlier["item"]["occurrence"] + 1)
        self.state = new_state("newer")
        new_first, = self.tick(failed, seconds=4)
        self.assertEqual(new_first["item"]["occurrence"], 1)

        for mode in ("known", "legacy", "mixed"):
            with self.subTest(mode=mode):
                older = receipt(old_latest, "success", at(3), 1)
                newer = receipt(new_first, "success", at(5), 1)
                if mode != "known":
                    older["item"] = dict(older["item"])
                    older["item"].pop("generation")
                if mode == "legacy":
                    newer["item"] = dict(newer["item"])
                    newer["item"].pop("generation")
                source = parse_receipts({"schema": 1, "handoffs": [], "deliveries": [older, newer]}, at(6))
                self.assertTrue(source.deliveries_available)
                assessed = assess(snapshot(normal), self.policy, at(6), {})
                self.state, _ = self.restore(new_state("restored"), assessed, source, at(6))
                current, = self.tick(failed, seconds=7, source=source)
                self.assertEqual(current["item"]["occurrence"], 2 if mode == "known" else 3)

    def test_recovery_wins_within_the_same_occurrence_despite_a_late_condition_receipt(self):
        failed = item(state="failed")
        original, = self.tick(failed)
        recovered, = self.tick(item(state="active"), seconds=1)
        deliveries = [receipt(recovered, "success", at(1), 1), receipt(original, "success", at(2), 1)]
        assessed = assess(snapshot(failed), self.policy, at(3), {})
        state, (notice,) = self.restore(new_state("restored"), assessed, ReceiptSource(deliveries=deliveries), at(3))
        self.assertEqual(notice["value"]["items"][0]["delivery"], UNKNOWN)
        self.assertNotIn(original["event_id"], state["active"].values())

    def test_missing_target_with_a_recovery_record_retains_its_occurrence(self):
        first = item(state="active", identity={"task": "a"})
        second_failed = item(state="failed", identity={"task": "b"})
        second_normal = dict(second_failed, state="active")
        original, = self.tick(first, second_failed)
        alert_received = receipt(original, "success", NOW, 1)
        recovered, = self.tick(first, second_normal, seconds=1, source=ReceiptSource(deliveries=[alert_received]))
        known = ReceiptSource(deliveries=[alert_received, receipt(recovered, "success", at(1), 1)])
        assessed = assess(snapshot(first), self.policy, at(2), {})
        self.state, _ = self.restore(new_state("restored"), assessed, known, at(2))
        self.assertEqual(self.tick(first, second_normal, seconds=3, source=known), [])
        recurrence, = self.tick(first, second_failed, seconds=4, source=known)
        self.assertEqual(recurrence["item"]["occurrence"], 2)

    def test_recovery_matrix_with_history_availability_and_recurrence(self):
        normal_a = item(state="active", identity={"task": "a"})
        failed = item(state="failed", identity={"task": "b"})
        original, = self.tick(failed)
        recorded = receipt(original, "success", NOW, 1)
        for receipt_mode, input_mode, observed_normal in product(("success", "empty", "unreadable"),
                                                                  ("all", "source", "target"), (False, True)):
            with self.subTest(i6=receipt_mode, input=input_mode, normal=observed_normal):
                source = ReceiptSource(deliveries=[recorded]) if receipt_mode == "success" else AVAILABLE
                if receipt_mode == "unreadable":
                    source = UNREADABLE
                current = dict(failed, state="active") if observed_normal else failed
                initial = dict(current, observed_at=at(-120).isoformat()) if input_mode == "target" else current
                assessed = assess(snapshot(normal_a, initial), self.policy, at(1), {}, input_issue="missing" if input_mode == "source" else None)
                self.state, events = self.restore(new_state("matrix"), assessed, source, at(1))
                events += self.tick(normal_a, current, seconds=2, source=source)
                recovered = [affected for event in events if event["type"] == "state_lost"
                             for affected in event["value"]["items"] if affected["identity"] == {"task": "b"}
                             and affected["state"] == WARNING]
                self.assertEqual(len(recovered), int(not observed_normal))
                if recovered:
                    expected = ACKNOWLEDGED if receipt_mode == "success" else UNKNOWN
                    self.assertEqual(recovered[0]["delivery"], expected)
                self.assertEqual(self.state["unseen"], {"sources": [], "targets": []})
                self.assertFalse(any(event["type"] == "condition" for event in events))
                self.assertEqual(self.tick(normal_a, current, seconds=3, source=AVAILABLE), [])
                if observed_normal:
                    alerts = self.tick(normal_a, failed, seconds=4, source=source)
                    recurrence, = [event for event in alerts if event["type"] == "condition"]
                    self.assertEqual(recurrence["item"]["occurrence"], 2 if receipt_mode == "success" else 1)

    def test_missing_target_does_not_replay_other_target_on_fourth_or_later_run(self):
        first = item(state="failed", identity={"task": "a"})
        second = item(state="failed", identity={"task": "b"})
        original, = self.tick(first)
        source = ReceiptSource(deliveries=[receipt(original, "success", NOW, 1)])
        partial = [first, dict(second, observed_at=at(-120).isoformat())]
        assessed = assess(snapshot(*partial), self.policy, at(1), {})
        self.state, initial = self.restore(new_state("restored"), assessed, source, at(1))
        self.assertEqual([event["type"] for event in initial], ["state_lost"])
        for seconds in range(2, 8):
            self.assertEqual(self.tick(*partial, seconds=seconds, source=source), [])
        self.assertEqual(status_view(self.state)["unseen"]["targets"], [slot(dict(second, identity={"task": "b"}))])
        self.assertIn(original["event_id"], self.state["active"].values())

    def test_collection_failure_becomes_an_ordinary_change_after_initial_loss(self):
        initial = assess(None, self.policy, NOW, {}, input_issue="malformed")
        self.state, (notice,) = self.restore(new_state("restored"), initial, AVAILABLE, NOW)
        self.assertEqual(notice["type"], "state_lost")
        self.state, repeated = evaluate(self.state, initial, self.policy, AVAILABLE, at(1))
        self.assertEqual(repeated, [])
        stale = assess(None, self.policy, at(2), {}, input_issue="stale")
        self.state, (changed,) = evaluate(self.state, stale, self.policy, AVAILABLE, at(2))
        self.assertEqual(changed["type"], "condition")
        self.assertEqual((changed["before"]["state"], changed["before"]["reason"]), (FAILED, "malformed"))
        self.assertEqual((changed["item"]["state"], changed["item"]["reason"]), (STALE, "stale"))

    def test_recovery_after_state_loss_never_uses_a_previous_recovery_receipt(self):
        failed = item(state="failed")
        first, = self.tick(failed)
        deliveries = [receipt(first, "success", NOW, 1)]
        recovered, = self.tick(item(state="active"), seconds=1, source=ReceiptSource(deliveries=deliveries))
        deliveries.append(receipt(recovered, "success", at(1), 1))
        recurrent, = self.tick(failed, seconds=2, source=ReceiptSource(deliveries=deliveries))
        deliveries.append(receipt(recurrent, "failure", at(2), 1))

        assessment = assess(snapshot(failed), self.policy, at(3), {})
        self.state, (notice,) = self.restore(new_state("restored"), assessment, ReceiptSource(deliveries=deliveries), at(3))
        deliveries.append(receipt(notice, "success", at(3), 1))
        second_recovery, = self.tick(item(state="active"), seconds=4, source=ReceiptSource(deliveries=deliveries))
        self.assertEqual(second_recovery["type"], "recovered")
        self.assertNotEqual(second_recovery["event_id"], recovered["event_id"])
        self.assertEqual(self.tick(item(state="active"), seconds=5, source=ReceiptSource(deliveries=deliveries)), [])
        self.assertEqual(self.state["events"][second_recovery["event_id"]]["delivery"], PENDING)

    def test_changed_abnormal_reasons_after_state_loss_emit_once(self):
        self.policy = policy(
            dev={"kind": "development", "idle_seconds": 30},
            errors={"kind": "errors", "direction": "above", "threshold": 3, "recovery_margin": 0, "unit": "count"},
        )
        stalled = item(state="active", activity_at=at(-31).isoformat())
        error_a = item("errors", "errors", state="new_kind", error_kind="A", value=1, unit="count")
        assessment = assess(snapshot(stalled, error_a), self.policy, NOW, {})
        self.state, notices = self.restore(new_state("restored"), assessment, AVAILABLE, NOW)
        self.assertEqual([notice["type"] for notice in notices], ["state_lost"])
        self.assertEqual(self.tick(stalled, error_a, seconds=1), [])

        failed = item(state="failed")
        error_b = dict(error_a, error_kind="B")
        changes = self.tick(failed, error_b, seconds=2)
        self.assertEqual([(e["before"]["reason"], e["item"]["reason"], e["attempt"]) for e in changes], [
            ("stalled", "failed", 1), ("new_error.A", "new_error.B", 1),
        ])
        self.assertEqual(self.tick(failed, error_b, seconds=3), [])

    def test_state_nested_damage_is_detected(self):
        record, = self.tick(item(state="failed"))
        del self.state["events"][record["event_id"]]
        with self.assertRaises(KeyError):
            validate_state(self.state)

    def test_paseo_available_and_nonavailable_do_not_leak_account_data(self):
        self.policy = policy(quota={"kind": "limit", "direction": "above", "threshold": 80, "recovery_margin": 5, "unit": "percent"})
        self.policy["paseo_usage"] = {"quota": {"report_id": "report", "entry_id": "daily", "field": "usedPct"}}
        bindings = policy_bindings(self.policy)
        window = {"id": "daily", "usedPct": 86, "remainingPct": 14, "label": "label"}
        raw = {"id": "report", "account": {"label": "private example"}, "fetchedAt": NOW.isoformat()}
        available = dict(raw, report={"status": "available", "windows": [window]})
        document = normalize([available], bindings, self.policy, NOW)
        observed, = assess(document, self.policy, NOW, {})
        self.assertEqual((observed["state"], observed["value"]), (WARNING, 86))
        self.assertNotIn("private example", json.dumps(document))
        unavailable = dict(raw, report={"status": "error", "error": "private source"}, lastSuccessful=available)
        document = normalize([unavailable], bindings, self.policy, NOW)
        self.assertEqual(document["items"], [])
        self.assertEqual(document["errors"], [{"source": "quota", "reason": "unreadable"}])
        self.assertNotIn("private source", json.dumps(document))

    def test_paseo_windows_preserve_metric_reset_and_observation_independently(self):
        self.policy = policy(
            short_used={"kind": "limit", "direction": "above", "threshold": 95, "recovery_margin": 5, "unit": "percent"},
            weekly_remaining={"kind": "limit", "direction": "below", "threshold": 10, "recovery_margin": 5, "unit": "percent"},
        )
        self.policy["paseo_usage"] = {
            "short_used": {"report_id": "private-report", "entry_id": "private-short", "field": "usedPct"},
            "weekly_remaining": {"report_id": "private-report", "entry_id": "private-week", "field": "remainingPct"},
        }
        bindings = policy_bindings(self.policy)
        windows = [
            {"id": "private-short", "usedPct": 80, "remainingPct": 20, "resetsAt": at(2).isoformat()},
            {"id": "private-week", "usedPct": 85, "remainingPct": 12, "resetsAt": at(3600).isoformat()},
        ]
        row = {"id": "private-report", "fetchedAt": NOW.isoformat(), "successfulAt": at(-5).isoformat(),
               "report": {"status": "available", "windows": windows}}
        document = normalize([row], bindings, self.policy, NOW)
        self.state, events = evaluate_snapshot(self.state, document, self.policy, AVAILABLE, NOW)
        self.assertEqual(output_line(events), '{"wakeAgent": false}')
        items = {item["key"]: item for item in status_view(self.state)["items"]}
        self.assertEqual({key: (item["metric"], item["value"], item["unit"], item["observed_at"], item["resets_at"])
                          for key, item in items.items()}, {
            "short_used": ("usedPct", 80, "percent", "2029-12-31T23:59:55+00:00", "2030-01-01T00:00:02+00:00"),
            "weekly_remaining": ("remainingPct", 12, "percent", "2029-12-31T23:59:55+00:00", "2030-01-01T01:00:00+00:00"),
        })
        self.assertNotIn("private-", json.dumps(items))

        document = normalize([dict(row, fetchedAt=at(2).isoformat())], bindings, self.policy, at(2))
        self.state, (notice,) = evaluate_snapshot(self.state, document, self.policy, AVAILABLE, at(2))
        self.assertEqual((notice["item"]["key"], notice["item"]["reason"]), ("short_used", "stale"))
        self.assertEqual([(item["key"], item["value"]) for item in status_view(self.state)["items"]
                          if item["kind"] == "limit"], [("weekly_remaining", 12)])

    def test_paseo_missing_or_failed_quota_never_displays_previous_value(self):
        self.policy = policy(quota={"kind": "limit", "direction": "below", "threshold": 10, "recovery_margin": 5, "unit": "percent"})
        self.policy["paseo_usage"] = {"quota": {"report_id": "report", "entry_id": "daily", "field": "remainingPct"}}
        bindings = policy_bindings(self.policy)
        unknown = {"id": "daily", "usedPct": 98, "remainingPct": None}
        row = {"id": "report", "fetchedAt": NOW.isoformat()}
        known = dict(row, report={"status": "available", "windows": [dict(unknown, remainingPct=0)]})
        document = normalize([known], bindings, self.policy, NOW)
        self.state, (notice,) = evaluate_snapshot(self.state, document, self.policy, AVAILABLE, NOW)
        self.assertEqual(notice["value"], 0)
        delivery = ReceiptSource(deliveries=[receipt(notice, "success", NOW, 1)])

        cases = (
            ([dict(row, report={"status": "available", "windows": [unknown]})], "missing_item"),
            ([dict(row, report={"status": "error"}, lastSuccessful=known)], "unreadable"),
            ([], "missing_item"),
        )
        for rows, reason in cases:
            with self.subTest(reason=reason, rows=rows):
                document = normalize(rows, bindings, self.policy, at(1))
                state, (issue,) = evaluate_snapshot(self.state, document, self.policy, delivery, at(1))
                self.assertEqual((issue["item"]["reason"], issue["value"]), (reason, None))
                self.assertEqual([(item["kind"], item["value"]) for item in status_view(state)["items"]],
                                 [("collection", None)])
                restored = normalize([known], bindings, self.policy, at(2))
                state, events = evaluate_snapshot(state, restored, self.policy, delivery, at(2))
                self.assertEqual([(event["type"], event["item"]["kind"]) for event in events],
                                 [("recovered", "collection")])
                self.assertEqual([item["value"] for item in status_view(state)["items"] if item["kind"] == "limit"], [0])

    def test_late_quota_observation_cannot_recover_or_reopen_a_newer_warning(self):
        self.policy = policy(quota={"kind": "limit", "direction": "below", "threshold": 10, "recovery_margin": 5, "unit": "percent"})

        def sample(value, observed):
            return item("quota", "limit", at_time=at(observed), unit="percent", metric="remainingPct", value=value)

        warning, = self.tick(sample(0, 0))
        acknowledged = ReceiptSource(deliveries=[receipt(warning, "success", NOW, 1)])
        self.assertEqual(self.tick(sample(60, -2), seconds=1, source=acknowledged), [])
        visible, = status_view(self.state)["items"]
        self.assertEqual((visible["value"], visible["observed_at"]), (0, NOW.isoformat()))
        self.assertEqual(self.tick(sample(0, 0), seconds=2, source=acknowledged), [])

        recovered, = self.tick(sample(60, 3), seconds=3, source=acknowledged)
        self.assertEqual((recovered["type"], recovered["value"]), ("recovered", 60))

    def test_late_quota_observation_does_not_refresh_an_expired_or_unreadable_window(self):
        self.policy = policy(quota={"kind": "limit", "direction": "below", "threshold": 10, "recovery_margin": 5, "unit": "percent"})
        initial = item("quota", "limit", unit="percent", metric="remainingPct", value=50, resets_at=at(2).isoformat())
        late = dict(initial, observed_at=at(-5).isoformat(), value=60)
        self.assertEqual(self.tick(initial), [])

        for now, current in (
            (at(1), evaluate_snapshot(self.state, None, self.policy, AVAILABLE, at(1), input_issue="timeout")[0]),
            (at(2), self.state),
        ):
            with self.subTest(now=now):
                state, events = evaluate_snapshot(current, snapshot(late, observed_at=now), self.policy, AVAILABLE, now)
                self.assertTrue(all(event["item"]["kind"] == "collection" for event in events))
                stale, = [item for item in status_view(state)["items"] if item["key"] == "quota"]
                self.assertEqual((stale["kind"], stale["reason"], stale["value"]), ("collection", "stale", None))

    def test_paseo_remaining_out_of_range_is_a_collection_error(self):
        self.policy = policy(quota={"kind": "limit", "direction": "below", "threshold": 10, "recovery_margin": 5, "unit": "percent"})
        self.policy["paseo_usage"] = {"quota": {"report_id": "report", "entry_id": "daily", "field": "remainingPct"}}
        bindings = policy_bindings(self.policy)
        for value in (-1, 110):
            with self.subTest(value=value):
                row = {"id": "report", "fetchedAt": NOW.isoformat(), "report": {"status": "available", "windows": [
                    {"id": "daily", "remainingPct": value},
                ]}}
                document = normalize([row], bindings, self.policy, NOW)
                state, (issue,) = evaluate_snapshot(self.state, document, self.policy, AVAILABLE, NOW)
                self.assertEqual((issue["item"]["kind"], issue["item"]["reason"], issue["value"]),
                                 ("collection", "malformed", None))
                self.assertEqual([item["kind"] for item in status_view(state)["items"]], ["collection"])


if __name__ == "__main__":
    unittest.main()
