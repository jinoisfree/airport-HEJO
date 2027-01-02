"""Exercise the integrated validators with in-memory synthetic records."""

import hashlib
import json
from contextlib import contextmanager
from dataclasses import replace
from pathlib import Path
import unittest
from unittest.mock import patch

from rehearsal_check import CompletionBinding, Observation, OwnClaim, RehearsalResult, check, check_step
import runner
import test_paseo_recovery


ROOT = Path("/rehearsal")
IMPLEMENTED = hashlib.sha256(b"synthetic implementation result").hexdigest()
VERIFIED = hashlib.sha256(b"synthetic verification result").hexdigest()


class RehearsalTests(unittest.TestCase):
    def setUp(self):
        # Define the registration and observed identities separately from the plan.
        self.generations = {"build": "gen-a", "review": "gen-b", "close": "gen-c"}
        self.completion_bindings = {
            "review": CompletionBinding(("build-1", IMPLEMENTED), "gen-a", "review-1", "gen-b"),
            "close": CompletionBinding(("review-1", VERIFIED), "gen-b", "close-1", "gen-c"),
        }
        self.observations = {
            "build": self.observation("build", "builder", "work-a", "build-1", "gen-a"),
            "review": self.observation("review", "reviewer", "work-b", "review-1", "gen-b",
                                       ("build-1", IMPLEMENTED)),
            "close": self.observation("close", "closer", "work-c", "close-1", "gen-c",
                                      ("review-1", VERIFIED)),
        }
        self.nodes = {
            stage: dict(task="synthetic-task", lane="lane-c", revision="plan-r1", stage=stage,
                        agent=agent, workspace=workspace, cwd=f"/{workspace}", request_id=request,
                        prompt="synthetic fixture", enabled=True,
                        result_path=str(ROOT / "evidence" / f"{request}.json"),
                        artifact_path=str(ROOT / "evidence" / f"{request}.artifact"))
            for stage, agent, workspace, request in (
                ("build", "builder", "work-a", "build-1"),
                ("review", "reviewer", "work-b", "review-1"),
                ("close", "closer", "work-c", "close-1"),
            )
        }
        self.nodes["build"]["routes"] = {"done": self.nodes["review"]}
        self.nodes["review"]["routes"] = {"pass": self.nodes["close"]}
        self.events = {
            stage: dict(self.observations[stage].identity, finished=True, verified=True,
                        blocked=False, outcome=outcome, digest=digest)
            for stage, outcome, digest in (
                ("build", "done", IMPLEMENTED), ("review", "pass", VERIFIED),
            )
        }
        self.files = {
            ROOT / "evidence" / "build-1.artifact": b"synthetic implementation result",
            ROOT / "evidence" / "review-1.artifact": b"synthetic verification result",
        }
        for stage, record in self.events.items():
            result_path = Path(self.nodes[stage]["result_path"])
            self.files[result_path] = json.dumps(record).encode()
        self.result_reads = []

    @staticmethod
    def observation(stage, agent, workspace, request, generation, predecessor=None):
        return Observation(
            identity=dict(task="synthetic-task", lane="lane-c", revision="plan-r1", stage=stage,
                          agent=agent, workspace=workspace, cwd=f"/{workspace}", request_id=request),
            generation=generation,
            controls=dict(approval=False, stop=False, question=False),
            waiting_instruction=False,
            predecessor=predecessor,
        )

    def read_file(self, path, *, artifact=False):
        if path.parent == ROOT / "evidence":
            self.result_reads.append(path.name)
        if path not in self.files:
            raise FileNotFoundError
        payload = self.files[path]
        return hashlib.sha256(payload).hexdigest() if artifact else payload

    def allow_fixture_directory(self, path):
        self.assertIn(str(path), ("/rehearsal", "/rehearsal/evidence", "/work-a",
                                  "/work-b", "/work-c"))

    @contextmanager
    def plan_fixture(self, *, stale_pin=False):
        raw = json.dumps(dict(enabled=True, plans=[self.nodes["build"]])).encode()
        self.files[ROOT / "plan.json"] = raw
        pin = hashlib.sha256(raw if not stale_pin else b"previous plan bytes").hexdigest()
        with (patch.object(runner, "read_file", self.read_file),
              patch.object(runner, "directory", self.allow_fixture_directory),
              patch.object(Path, "is_symlink", return_value=False)):
            yield pin, dict(
                load_plans=lambda: runner.approved(ROOT, pin),
                read_result=lambda plan: runner.evidence(plan, self.events.get(plan["stage"])),
                planned_generations=self.generations,
                observations=self.observations,
                completion_bindings=self.completion_bindings,
            )

    def run_check(self, *, stale_pin=False):
        with self.plan_fixture(stale_pin=stale_pin) as (_, inputs):
            return check(runner, **inputs)

    def test_checked_three_stage_chain(self):
        self.assertEqual(self.run_check(), RehearsalResult("checked"))
        self.assertEqual(self.result_reads, [
            "build-1.json", "build-1.artifact", "review-1.json", "review-1.artifact",
        ])

    def test_existing_plan_check_blocks_stale_pin(self):
        self.assertEqual(self.run_check(stale_pin=True), RehearsalResult("held", "plan_check"))
        self.assertEqual(self.result_reads, [])

    def test_plan_must_end_after_followup(self):
        fourth = dict(self.nodes["close"], stage="fourth", agent="other", request_id="fourth-1",
                      result_path=str(ROOT / "evidence" / "fourth.json"),
                      artifact_path=str(ROOT / "evidence" / "fourth.artifact"))
        self.nodes["close"]["routes"] = {"done": fourth}
        self.assertEqual(self.run_check(), RehearsalResult("held", "stage_chain", "close"))

    def test_missing_review_stage_is_not_a_two_stage_rehearsal(self):
        self.nodes["build"]["routes"]["done"] = self.nodes["close"]
        self.assertEqual(self.run_check(), RehearsalResult("held", "stage_chain", "review"))

    def test_independent_identity_must_match_all_fields(self):
        original = self.observations["review"]
        for field in ("agent", "workspace", "cwd", "revision", "request_id", "task", "lane", "stage"):
            with self.subTest(field=field):
                self.observations["review"] = replace(
                    original, identity=dict(original.identity, **{field: "different"}),
                )
                self.assertEqual(self.run_check(), RehearsalResult("held", "identity", "review"))

    def test_both_generation_sources_are_required(self):
        original = self.observations["review"]
        for generation in ("gen-reassigned", None, ""):
            with self.subTest(generation=generation):
                self.observations["review"] = replace(original, generation=generation)
                self.assertEqual(self.run_check(), RehearsalResult("held", "generation", "review"))
        self.observations["review"] = original
        self.generations["review"] = ""
        self.assertEqual(self.run_check(), RehearsalResult("held", "generation", "review"))

    def test_controls_and_unknown_control_states_hold_before_result_reads(self):
        original = self.observations["review"]
        for flag in ("approval", "stop", "question"):
            for state in (True, None):
                with self.subTest(flag=flag, state=state):
                    self.observations["review"] = replace(
                        original, controls=dict(original.controls, **{flag: state}),
                    )
                    self.assertEqual(self.run_check(), RehearsalResult("held", "control", "review"))
        self.observations["review"] = replace(original, controls={"stop": False, "question": False})
        self.assertEqual(self.run_check(), RehearsalResult("held", "control", "review"))
        self.assertEqual(self.result_reads, [])

    def test_existing_waiting_instruction_or_unknown_queue_holds(self):
        original = self.observations["close"]
        for waiting in (True, None):
            with self.subTest(waiting=waiting):
                self.observations["close"] = replace(original, waiting_instruction=waiting)
                self.assertEqual(self.run_check(),
                                 RehearsalResult("held", "waiting_instruction", "close"))
        self.assertEqual(self.result_reads, [])

    def test_missing_observation_holds(self):
        self.observations.pop("review")
        self.assertEqual(self.run_check(), RehearsalResult("held", "stage_evidence"))

    def test_links_must_match_exact_predecessor_request_and_digest(self):
        original = self.observations["close"]
        for predecessor in (None, ("build-1", VERIFIED), ("review-1", IMPLEMENTED)):
            with self.subTest(predecessor=predecessor):
                self.observations["close"] = replace(original, predecessor=predecessor)
                self.assertEqual(self.run_check(), RehearsalResult("held", "predecessor", "close"))

    def test_unverified_predecessor_cannot_be_replaced_by_a_matching_link(self):
        self.files[ROOT / "evidence" / "build-1.artifact"] = b"changed result"
        self.assertEqual(self.run_check(), RehearsalResult("held", "result_check", "build"))

    def test_missing_completion_event_holds_even_with_result_and_artifact(self):
        self.events.pop("build")
        self.assertEqual(self.run_check(), RehearsalResult("held", "result_check", "build"))
        self.assertEqual(self.result_reads, [])

    def test_checked_result_must_match_fixed_route(self):
        self.events["review"]["outcome"] = "done"
        self.files[ROOT / "evidence" / "review-1.json"] = json.dumps(self.events["review"]).encode()
        self.assertEqual(self.run_check(), RehearsalResult("held", "result_route", "review"))

    def test_changing_both_live_generations_cannot_rebind_the_same_completion(self):
        self.generations["review"] = "gen-reassigned"
        self.observations["review"] = replace(
            self.observations["review"], generation="gen-reassigned",
        )
        self.assertEqual(self.run_check(), RehearsalResult("held", "generation_binding", "review"))

    def test_completion_binding_must_name_the_result_and_both_assignments(self):
        original = self.completion_bindings["close"]
        for binding in (
            None,
            [],
            replace(original, predecessor=("other-result", VERIFIED)),
            replace(original, source_generation="old-review"),
            replace(original, successor_request_id="other-close"),
            replace(original, successor_generation="old-close"),
        ):
            with self.subTest(binding=binding):
                self.completion_bindings["close"] = binding
                self.assertEqual(self.run_check(),
                                 RehearsalResult("held", "generation_binding", "close"))
        self.completion_bindings.pop("close")
        self.assertEqual(self.run_check(), RehearsalResult("held", "generation_binding", "close"))

    def test_wrong_success_outcome_holds_even_when_plan_and_result_agree(self):
        for stage, successor, expected, wrong in (
            ("build", "review", "done", "pass"),
            ("review", "close", "pass", "done"),
        ):
            with self.subTest(stage=stage):
                self.nodes[stage]["routes"] = {wrong: self.nodes[successor]}
                self.events[stage]["outcome"] = wrong
                path = Path(self.nodes[stage]["result_path"])
                self.files[path] = json.dumps(self.events[stage]).encode()
                self.assertEqual(self.run_check(), RehearsalResult("held", "stage_chain", stage))
                self.nodes[stage]["routes"] = {expected: self.nodes[successor]}
                self.events[stage]["outcome"] = expected
                self.files[path] = json.dumps(self.events[stage]).encode()

    def test_malformed_outcome_holds_for_either_legacy_evidence_input(self):
        event = self.events["review"]
        path = Path(self.nodes["review"]["result_path"])
        for outcome in ([], {}):
            with self.subTest(outcome=outcome, source="event"):
                event["outcome"] = outcome
                self.assertEqual(self.run_check(), RehearsalResult("held", "result_check", "review"))
            event["outcome"] = "pass"
            with self.subTest(outcome=outcome, source="result"):
                self.files[path] = json.dumps(dict(event, outcome=outcome)).encode()
                self.assertEqual(self.run_check(), RehearsalResult("held", "result_check", "review"))
            self.files[path] = json.dumps(event).encode()


class RehearsalStepTests(unittest.TestCase):
    def setUp(self):
        self.memory = test_paseo_recovery.PaseoRecovery()
        self.addCleanup(self.memory.doCleanups)
        self.memory.setUp()
        self.recipient = self.memory.recipient
        self.ledger = self.memory.ledger_class(self.memory.db_path)

        self.fixture = RehearsalTests()
        self.fixture.setUp()
        self.fixture.nodes["build"]["assigned"] = True
        self.recipient.observed.add("build-1")
        self.enterContext(patch.object(
            self.recipient, "wait", lambda plan, _: self.fixture.events.get(plan["stage"]),
        ))
        self.boundaries = []

    def stage_key(self, stage):
        source = {"review": "build", "close": "review"}[stage]
        return self.memory.decide(self.fixture.nodes[source], self.fixture.events[source])["key"]

    def step(self, stage, phase="before_claim", own_claim=None):
        with self.fixture.plan_fixture() as (_, inputs):
            return check_step(runner, **inputs, decide=self.memory.decide, read_row=self.ledger.get,
                              stage=stage, phase=phase, own_claim=own_claim)

    def drive(self, *, after_claim=None):
        original = runner._Lane.dispatch

        def dispatch(lane, key, target, *args):
            stage = target["stage"]
            claim, note = lane.ledger.claim, lane.note
            witness = None

            def gate(phase, own_claim=None):
                result = self.step(stage, phase, own_claim)
                self.boundaries.append((stage, phase, result.state))
                runner.require(result.state == "checked", result.reason)

            def claim_with_check(claim_key):
                nonlocal witness
                self.assertEqual(claim_key, key)
                gate("before_claim")
                won = claim(claim_key)
                if won:
                    witness = OwnClaim(key, lane.ledger.get(key)["at_ns"])
                    if after_claim:
                        after_claim(stage, witness)
                return won

            def note_with_check(event, note_key, plan, *note_args):
                if event == "send_attempt":
                    gate("before_send", witness)
                return note(event, note_key, plan, *note_args)

            with (patch.object(lane.ledger, "claim", claim_with_check),
                  patch.object(lane, "note", note_with_check)):
                return original(lane, key, target, *args)

        with (self.fixture.plan_fixture() as (pin, _),
              patch.object(runner._Lane, "dispatch", dispatch)):
            flow = runner.Runner(ROOT, pin, self.ledger, lambda: self.recipient, self.memory.decide)
            report, = flow.run("secondary", rounds=1, timeout=0)
            return report

    def test_step_review_ready_without_future_review_result_then_close_after_pass(self):
        review = self.fixture.events.pop("review")
        self.assertEqual(self.fixture.run_check().stage, "review")
        report = self.drive()
        self.assertEqual((report["stage"], report["state"]), ("review", "waiting"))
        self.assertEqual(self.recipient.sends, ["review-1"])
        self.assertIn(("review", "before_claim", "checked"), self.boundaries)
        self.assertIn(("review", "before_send", "checked"), self.boundaries)
        self.assertNotIn("review-1.json", self.fixture.result_reads)
        self.assertEqual(self.step("review"), RehearsalResult("resume", stage="review"))
        self.assertEqual(self.step("review", "before_send").state, "held")

        self.fixture.events["review"] = review
        report = self.drive()
        self.assertEqual((report["stage"], report["state"]), ("close", "waiting"))
        self.assertEqual(self.recipient.sends, ["review-1", "close-1"])
        self.assertIn(("close", "before_claim", "checked"), self.boundaries)
        self.assertIn(("close", "before_send", "checked"), self.boundaries)

    def test_step_unknown_close_stays_held_on_resume(self):
        send = self.recipient.send

        def lose_close_receipt(plan):
            receipt = send(plan)
            return dict(receipt, state="unknown") if plan["stage"] == "close" else receipt

        with patch.object(self.recipient, "send", lose_close_receipt):
            report = self.drive()
        self.assertEqual(report["reason"], "send_unknown")
        self.assertEqual(self.fixture.run_check().state, "checked")
        self.assertEqual(self.step("close"), RehearsalResult("held", "reservation", "close"))
        self.assertEqual(self.step("close", "before_send").state, "held")
        self.assertEqual(self.drive()["reason"], "unresolved_unknown")
        self.assertEqual(self.recipient.sends, ["review-1", "close-1"])

    def test_step_claimed_requires_same_unsent_attempt_at_send(self):
        def stop_after_claim(stage, witness):
            if stage == "review":
                self.assertEqual(self.step(stage).state, "held")
                self.assertEqual(self.step(stage, "before_send").state, "held")
                foreign = replace(witness, at_ns=witness.at_ns + 1)
                self.assertEqual(self.step(stage, "before_send", foreign).state, "held")
                self.assertEqual(self.step(stage, "before_send", witness).state, "checked")
                raise RuntimeError("synthetic interruption")

        self.assertEqual(self.drive(after_claim=stop_after_claim)["reason"], "RuntimeError")
        self.assertEqual(self.drive()["reason"], "unresolved_claimed")
        self.assertEqual(self.recipient.sends, [])

    def test_step_changed_waiting_state_after_claim_blocks_send(self):
        def pause_after_claim(stage, _):
            if stage == "review":
                observed = self.fixture.observations[stage]
                self.fixture.observations[stage] = replace(observed, waiting_instruction=True)

        report = self.drive(after_claim=pause_after_claim)
        self.assertEqual((report["stage"], report["reason"]), ("review", "waiting_instruction"))
        self.assertEqual(self.ledger.get(self.stage_key("review"))["state"], "blocked")
        self.assertEqual(self.recipient.sends, [])

    def test_step_independent_completion_must_match_ledger_at_send(self):
        def change_result(stage, witness):
            if stage == "review":
                fixture = self.fixture
                artifact = b"new synthetic implementation"
                digest = hashlib.sha256(artifact).hexdigest()
                fixture.events["build"] = dict(fixture.events["build"], digest=digest)
                fixture.files[Path(fixture.nodes["build"]["result_path"])] = (
                    json.dumps(fixture.events["build"]).encode()
                )
                fixture.files[Path(fixture.nodes["build"]["artifact_path"])] = artifact
                predecessor = ("build-1", digest)
                fixture.observations["review"] = replace(
                    fixture.observations["review"], predecessor=predecessor,
                )
                fixture.completion_bindings["review"] = replace(
                    fixture.completion_bindings["review"], predecessor=predecessor,
                )
                self.assertEqual(
                    self.step("review", "before_send", witness),
                    RehearsalResult("held", "completion_ledger", "build"),
                )

        report = self.drive(after_claim=change_result)
        self.assertEqual((report["stage"], report["reason"]), ("review", "digest"))
        self.assertEqual(self.recipient.sends, [])

    def test_step_existing_receipt_can_only_resume_observation(self):
        started = self.recipient.started
        snapshot = self.recipient.snapshot

        def awaiting_review_start(plan):
            result = snapshot(plan)
            if plan["stage"] == "review":
                result["finished"] = False
            return result

        with (patch.object(self.recipient, "started",
                           lambda plan: plan["stage"] != "review" and started(plan)),
              patch.object(self.recipient, "snapshot", awaiting_review_start)):
            self.assertEqual(self.drive()["state"], "awaiting_start")
            row = self.ledger.get(self.stage_key("review"))
            self.assertEqual(row["state"], "accepted")
            self.assertEqual(self.step("review"), RehearsalResult("resume", stage="review"))
            self.assertEqual(self.step("review", "before_send").state, "held")
            self.assertEqual(self.drive()["state"], "awaiting_start")
        self.assertEqual(self.recipient.sends, ["review-1"])

    def test_step_bad_future_plan_is_blocked_before_stage_evidence(self):
        self.fixture.nodes["review"]["routes"] = {"done": self.fixture.nodes["close"]}
        self.assertEqual(self.step("build"), RehearsalResult("held", "stage_chain", "review"))
        self.assertEqual(self.fixture.result_reads, [])


if __name__ == "__main__":
    unittest.main()
