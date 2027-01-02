"""Run the native record parser, handoff runner and SQLite ledger on synthetic data."""

from contextlib import closing, contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import os
from pathlib import Path
import sqlite3
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from uuid import UUID

from bridge import Paseo
from core import Ledger, decide
from runner import IDENTITY, Runner


COMMAND_AT = "2027-01-01T00:00:00Z"
FINISHED_AT = "2027-01-01T00:00:02Z"
FILE_TIME = 1798761601
STAGES = ("build", "review", "close")


class Interrupted(BaseException):
    pass


class History:
    def __init__(self, plans, ledger):
        self.plans = {plan["agent"]: plan for plan in plans}
        self.registrations = {plan["agent"]: plan["origin"].copy() for plan in plans}
        self.ledger = ledger
        self.rows = {plan["agent"]: [] for plan in plans}
        self.deliveries = []
        self.waits = []
        self.lose_receipt = None

    @contextmanager
    def connect(self, deadline, *, sending=False):
        def send_if_current(origin, verify_reservation, **args):
            assert sending
            return self.request("send_agent_message", sending,
                                dict(args, guard=(origin, verify_reservation)))

        yield SimpleNamespace(
            server="fake-server", deadline=deadline, assignment=self.registrations.__getitem__,
            request=lambda name, **args: self.request(name, sending, args),
            send_if_current=send_if_current,
        )

    def agent(self, owner):
        plan = self.plans[owner]
        rows = self.rows[owner]
        running = bool(rows and len(rows) == 1)
        return dict(id=owner, workspaceId=plan["workspace"], cwd=plan["cwd"],
                    status="running" if running else "idle", pendingPermissions=[], waitingOn=0,
                    requiresAttention=False, attentionReason=None,
                    lastUserMessageAt=COMMAND_AT if rows else None,
                    activeTurn=dict(turnId=rows[0]["turnId"], startedAt=COMMAND_AT) if running else None)

    def request(self, name, sending, args):
        if name == "fetch_workspace":
            plan, = (p for p in self.plans.values() if p["workspace"] == args["workspaceId"])
            return dict(workspace=dict(id=plan["workspace"], workspaceDirectory=plan["cwd"],
                                       status="running"))
        if name == "agent.queue.sync":
            return dict(sync=dict(mode="snapshot"), snapshot=dict(items=[], meta=dict(held=False)))
        owner = args["agentId"]
        plan = self.plans[owner]
        stage, request = plan["stage"], plan["request_id"]
        rows = self.rows[owner]
        turn = f"turn-{stage}"
        if name == "fetch_agent_timeline":
            return dict(epoch=1, agent=self.agent(owner), agentId=owner, direction="tail", gap=False,
                        reset=False, staleCursor=False, hasNewer=False, hasOlder=False,
                        entries=deepcopy(rows))
        if name == "send_agent_message":
            assert sending and not rows and args["messageId"] == request
            assert args["text"] == plan["prompt"] and args["activeTurnBehavior"] == "queue"
            expected_origin, verify_reservation = args["guard"]
            verify_reservation()
            if self.registrations[owner] != expected_origin:
                return None
            pending, = self.ledger.pending()
            assert pending["state"] == "claimed", pending
            self.deliveries.append(request)
            rows.append(dict(timestamp=COMMAND_AT, seqStart=1, seqEnd=1, turnId=turn,
                             item=dict(type="user_message", messageId=request, text=plan["prompt"])))
            return dict(agentId=owner, accepted=True, error=None, activeTurnBehavior="queue",
                        **({} if stage == self.lose_receipt else {"messageId": request}))
        if name == "wait_for_finish":
            assert args["timeoutMs"] > 0 and len(rows) == 1
            self.waits.append(request)
            rows.append(dict(timestamp=FINISHED_AT, seqStart=2, seqEnd=2, turnId=turn,
                             item=dict(type="assistant_message", text="Synthetic result")))
            return dict(status="idle", final=self.agent(owner))
        raise AssertionError(name)


class RelayIntegration(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory(prefix="n10-"))
        self.root = Path(home).resolve() / "handoff"
        self.root.mkdir(mode=0o700)
        self.enterContext(patch.dict(os.environ, {"HOME": home, "HERMES_HOME": home,
                                                 "TMPDIR": home}, clear=True))
        self.enterContext(patch("socket.socket.connect", side_effect=AssertionError("network")))
        self.db_path = self.root / "ledger.sqlite"
        self.ledger = Ledger(self.db_path)
        (self.root / "evidence").mkdir()
        self.plans = {}
        for index, stage in enumerate(STAGES, 1):
            self.plans[stage] = self.make_plan(stage, str(UUID(int=index)))
        build, review, close = (self.plans[name] for name in STAGES)
        build["routes"] = {"done": review}
        review["routes"] = {"pass": close}
        raw = json.dumps(dict(enabled=True, plans=[build])).encode()
        (self.root / "plan.json").write_bytes(raw)
        self.pin = sha256(raw).hexdigest()
        self.history = History(self.plans.values(), self.ledger)

    def make_plan(self, stage, agent):
        evidence = self.root / "evidence"
        result, artifact = evidence / (stage + ".json"), evidence / (stage + ".bin")
        plan = dict(task="synthetic-task", lane="a", stage=stage, revision="v1",
                    agent=agent, workspace="workspace-" + stage, cwd=str(self.root),
                    request_id="request-" + stage, enabled=True, prompt="Fixture " + stage,
                    result_path=str(result), artifact_path=str(artifact),
                    origin=dict(server_id="fake-server", session_id="session-" + stage,
                                generation="generation-" + stage))
        data = stage.encode()
        artifact.write_bytes(data)
        result.write_text(json.dumps(dict(
            {key: plan[key] for key in IDENTITY}, finished=True, blocked=False, verified=True,
            outcome="pass" if stage == "review" else "done", digest=sha256(data).hexdigest(),
        )))
        os.utime(result, (FILE_TIME, FILE_TIME))
        return plan

    def drive(self, ledger=None, mode="primary", trace=None):
        ledger = ledger or Ledger(self.db_path)
        flow = Runner(self.root, self.pin, ledger, lambda: Paseo(self.history.connect), decide)
        report, = flow.run(mode, rounds=1, timeout=2, trace_records=trace)
        return report

    def finish_chain(self, mode="primary", trace=None):
        report = self.drive(mode=mode, trace=trace)
        self.assertEqual(report["state"], "finished", report)
        self.assertEqual([step["stage"] for step in report["steps"]], list(STAGES))
        requests = [self.plans[stage]["request_id"] for stage in STAGES]
        self.assertEqual(self.history.deliveries, requests)
        self.assertEqual(self.history.waits, requests)
        for step in report["steps"]:
            start = self.ledger.get(step["key"])
            self.assertEqual(start["detail"]["native_start"]["turn_id"], "turn-" + step["stage"])
            self.assertEqual(start["detail"]["native_receipt"]["messageId"], step["request_id"])
        return report

    def test_two_native_handoffs_and_read_only_replay(self):
        trace = []
        first = self.finish_chain(trace=trace)
        kinds = ["reservation_created", "send_attempt", "acceptance_observed", "start_observed",
                 "completion_observed"]
        self.assertEqual([row["event"] for row in trace], ["run_begin"] + kinds * 3 + ["run_return"])
        self.assertEqual([row["seq"] for row in trace], list(range(1, len(trace) + 1)))
        replay = self.finish_chain(mode="secondary")
        self.assertEqual(first["steps"], replay["steps"])

    def test_reserved_effect_cannot_get_a_second_request_after_plan_revision(self):
        first = self.finish_chain()
        receipt = self.ledger.observation(first["steps"][1]["key"], "claimed")
        replacement = dict(receipt["detail"], request_id="request-review-new")
        self.assertFalse(self.ledger.claim("different-revision", intent=replacement))
        self.assertIsNone(self.ledger.get("different-revision"))

    def interrupt_review_write(self, state, committed):
        original = self.ledger.mark

        def mark(key, transition, detail):
            if transition == state and detail.get("request_id") == "request-review":
                if committed:
                    original(key, transition, detail)
                raise Interrupted
            original(key, transition, detail)

        with patch.object(self.ledger, "mark", mark), self.assertRaises(Interrupted):
            self.drive(self.ledger)
        self.assertEqual(self.history.deliveries, ["request-build", "request-review"])

    def test_interrupted_before_acceptance_commit_stays_reserved(self):
        self.interrupt_review_write("accepted", False)
        report = self.drive(mode="secondary")
        self.assertEqual((report["stage"], report["state"], report["reason"]),
                         ("review", "blocked", "unresolved_claimed"))
        self.assertEqual(self.history.deliveries, ["request-build", "request-review"])

    def test_interrupted_after_acceptance_commit_resumes_from_receipt(self):
        self.interrupt_review_write("accepted", True)
        self.finish_chain(mode="secondary")

    def test_interrupted_after_start_commit_resumes_once(self):
        self.interrupt_review_write("started", True)
        self.finish_chain(mode="secondary")

    def test_interrupted_before_start_commit_reobserves_without_sending(self):
        self.interrupt_review_write("started", False)
        self.finish_chain(mode="secondary")

    def test_missing_native_receipt_does_not_authorize_later_turn(self):
        self.history.lose_receipt = "review"
        self.assertEqual(self.drive()["reason"], "send_unknown")
        review = self.plans["review"]
        self.history.waits.clear()
        self.history.request("wait_for_finish", False, dict(agentId=review["agent"], timeoutMs=100))
        report = self.drive(mode="secondary")
        self.assertEqual((report["stage"], report["state"], report["reason"]),
                         ("review", "blocked", "unresolved_unknown"))
        self.assertEqual(self.history.deliveries, ["request-build", "request-review"])

    def test_replaced_generation_after_acceptance_blocks_handoff(self):
        self.interrupt_review_write("accepted", True)
        self.history.registrations[self.plans["review"]["agent"]]["generation"] = "replacement"
        report = self.drive(mode="secondary")
        self.assertEqual((report["stage"], report["state"]), ("review", "blocked"))
        self.assertEqual(self.history.deliveries, ["request-build", "request-review"])

    def test_replacement_turn_after_start_does_not_consume_late_completion(self):
        self.interrupt_review_write("started", True)
        owner = self.plans["review"]["agent"]
        self.history.rows[owner][0]["turnId"] = "other-turn"
        report = self.drive(mode="secondary")
        self.assertEqual((report["stage"], report["reason"]), ("review", "native_turn_changed"))
        self.assertEqual(self.history.deliveries, ["request-build", "request-review"])

    def test_send_is_held_when_reservation_changes_after_claim(self):
        original = self.history.request

        def change_reservation(name, sending, args):
            if name == "fetch_agent_timeline" and self.history.deliveries == ["request-build"]:
                pending = self.ledger.pending()
                if pending and pending[0]["state"] == "claimed":
                    self.ledger.mark(pending[0]["key"], "blocked", {})
            return original(name, sending, args)

        with patch.object(self.history, "request", change_reservation):
            report = self.drive()
        self.assertEqual((report["stage"], report["reason"]), ("review", "reservation_changed"))
        self.assertEqual(self.history.deliveries, ["request-build"])

    def test_generation_replaced_on_sending_session_blocks_effect(self):
        original = self.history.request
        owner = self.plans["review"]["agent"]

        def replace_generation(name, sending, args):
            response = original(name, sending, args)
            if sending and name == "fetch_agent_timeline" and args["agentId"] == owner:
                self.history.registrations[owner]["generation"] = "replacement"
            return response

        with patch.object(self.history, "request", replace_generation):
            report = self.drive()
        self.assertEqual(self.history.deliveries, ["request-build"])
        self.assertEqual((report["stage"], report["reason"]), ("review", "send_unsent"))
        self.assertEqual(self.ledger.get(report["key"])["state"], "unsent")

    def test_reservation_changed_on_sending_session_blocks_effect(self):
        original = self.history.request
        owner = self.plans["review"]["agent"]

        def lose_reservation(name, sending, args):
            response = original(name, sending, args)
            if sending and name == "fetch_agent_timeline" and args["agentId"] == owner:
                pending, = self.ledger.pending()
                self.ledger.mark(pending["key"], "blocked", {})
            return response

        with patch.object(self.history, "request", lose_reservation):
            report = self.drive()
        self.assertEqual(self.history.deliveries, ["request-build"])
        self.assertEqual((report["stage"], report["reason"]), ("review", "reservation_changed"))
        self.assertEqual(self.ledger.get(report["key"])["state"], "blocked")

    def test_generation_replaced_at_recipient_effect_blocks_delivery(self):
        original = self.history.request
        owner = self.plans["review"]["agent"]

        def replace_generation(name, sending, args):
            if name == "send_agent_message" and args["agentId"] == owner:
                self.history.registrations[owner]["generation"] = "replacement"
            return original(name, sending, args)

        with patch.object(self.history, "request", replace_generation):
            report = self.drive()
        self.assertEqual((report["stage"], report["reason"]), ("review", "send_unsent"))
        self.assertEqual(self.history.deliveries, ["request-build"])

    def test_completion_write_rolls_back_both_rows_and_recovers(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute("""
                CREATE TRIGGER interrupt_result BEFORE INSERT ON handoffs
                WHEN NEW.key LIKE 'result:%' AND NEW.state = 'started'
                BEGIN SELECT RAISE(ABORT, 'injected write failure'); END
            """)
        report = self.drive()
        self.assertEqual((report["stage"], report["reason"]), ("build", "IntegrityError"))
        self.assertIsNone(self.ledger.get("result:" + report["key"]))
        self.assertEqual(self.history.deliveries, ["request-build"])
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute("DROP TRIGGER interrupt_result")
        self.finish_chain(mode="secondary")
