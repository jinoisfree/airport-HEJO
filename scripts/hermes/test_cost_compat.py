"""Pure fixture and observation rules. No server, subprocess, database, or file writes."""

import io
import json
import sys
import unittest
from contextlib import nullcontext, redirect_stdout
from types import SimpleNamespace
from unittest.mock import Mock, patch

import compat_cost as cost
import fake_model_server as model


def planned(*messages, tools=(), **body):
    scenario, plan, fields = model._learning_plan({"messages": messages, "tools": tools, **body}, "")
    return scenario, plan, dict(word.split("=", 1) for word in fields.split())


def message(role, content):
    return {"role": role, "content": content}


def unchanged_skill(name=model.COST_SKILL, file="SKILL.md"):
    return {"success": True, "name": name, "file": file, "status": "unchanged", "dedup": True,
            "content_returned": False}


def token_row(scene, stage):
    _, plan, row = planned(message("user", cost.fixture(scene, stage)))
    return model._usage(plan), row


def compression_rows(scene, stage, size):
    messages = [message("user", cost.fixture(scene, stage, size))]
    tools = [{"function": {"name": "skill_view"}}]
    scenario, plan, fields = planned(*messages, tools=tools)
    rows = [{"scenario": scenario, **fields}]
    if "tool" in plan:
        full = {"success": True, "name": model.COST_SKILL, "file": "SKILL.md", "content": model.COST_SKILL_DOCUMENT}
        view = unchanged_skill() if stage == 2 else full
        messages.append(message("tool", json.dumps(view)))
        scenario, _, fields = planned(*messages, tools=tools)
        rows.append({"scenario": scenario, **fields})
    return rows


class CostFixtures(unittest.TestCase):
    def test_thresholds_and_control_conditions(self):
        normal, gpt, large, previous, reserved, changed_target = cost.COMPRESSION
        self.assertEqual([case.threshold for case in (normal, gpt, large, previous)],
                         [850_000, 231_200, 360_000, 180_000])
        self.assertEqual(reserved.threshold, (900_000 - 32_768) * 40 // 100)
        self.assertNotEqual(changed_target.target, large.target)
        self.assertEqual(changed_target.threshold, large.threshold)
        self.assertEqual(cost.Compression("small", 200_000, 20).threshold, 150_000)

    def test_scaled_input_counts_only_payloads_in_this_request(self):
        limit = cost.COMPRESSION[0].threshold
        first = message("user", cost.fixture("claude", 3, limit // 2))
        below = message("user", cost.fixture("claude", 80, limit // 2 - 1))
        above = message("user", cost.fixture("claude", 8, limit // 2 + 1))
        self.assertEqual(planned(first, below)[1]["usage"]["prompt_tokens"], limit - 1)
        self.assertEqual(planned(first, above)[1]["usage"]["prompt_tokens"], limit + 1)
        self.assertEqual(planned(above)[1]["usage"]["prompt_tokens"], limit // 2 + 1)
        self.assertNotIn("tool", planned(first, below)[1])

    def test_boundary_followup_leaves_first_post_compaction_skill_read_for_next_turn(self):
        tools = [{"function": {"name": "skill_view"}}]
        self.assertNotIn("tool", planned(message("user", cost.fixture("claude", 9)), tools=tools)[1])
        self.assertEqual(planned(message("user", cost.fixture("claude", 10)), tools=tools)[1]["tool"][0], "skill_view")

    def test_auxiliary_requests_are_classified_before_the_current_user_turn(self):
        user = message("user", cost.fixture("memory", 10))
        self.assertEqual(planned(user)[0], "cost_main")
        self.assertEqual(planned(user, message("user", "Review the conversation above and consider saving to memory."))[0],
                         "cost_background_review")
        self.assertEqual(planned(message("system", "You name chat sessions."), user)[0], "cost_title_generation")
        self.assertEqual(planned(message("system", "You are a summarization agent creating a context checkpoint."),
                                 user)[0], "cost_compression")
        self.assertEqual(planned(user, message("user", "An unclassified auxiliary request."))[0], "cost_unclassified")
        self.assertEqual(planned(message("user", "[[learn:plain]]"))[0], "learn_plain")

    def test_user_delivery_keeps_its_fixture_id_after_hejo_context_is_added(self):
        user = message("user", "Synthetic HEJO instructions.\n\n" + cost.fixture("hejo", 2))
        self.assertEqual(planned(user)[0], "cost_main")
        atypical = message("user", user["content"] + "Another auxiliary instruction.")
        self.assertEqual(planned(atypical)[0], "cost_unclassified")

    def test_tool_result_forms_and_report_are_based_on_delivered_content(self):
        user = message("user", cost.fixture("claude", 1))
        tools = [{"function": {"name": "skill_view"}}]
        _, plan, row = planned(user, tools=tools)
        self.assertEqual(plan["tool"], ("skill_view", {"name": model.COST_SKILL}))
        self.assertEqual(row["tool_requested"], "1")
        full = {"success": True, "name": model.COST_SKILL, "content": model.COST_SKILL_DOCUMENT,
                "path": f"{model.COST_SKILL}/SKILL.md", "diagnostic": "private value"}
        short = unchanged_skill()
        failed = {"success": False, "error": model.COST_SKILL_BODY}
        for body, expected in ((full, "full"), (short, "short"), (failed, "other")):
            with self.subTest(expected=expected):
                result = message("tool", json.dumps(body))
                _, _, observed = planned(user, result, tools=tools, max_tokens="private value")
                self.assertEqual(observed["tool_result"], expected)
                self.assertEqual(observed["tool_chars"], str(len(result["content"])))
                self.assertEqual(observed["max_output"], "none")
                self.assertNotIn("private", repr(observed))

    def test_cost02_compression_requires_the_entire_restored_skill(self):
        document = model.COST_SKILL_CONTENT
        short = unchanged_skill()

        def view(stage, value):
            scenario, _, row = planned(message("user", cost.fixture("claude", stage)), message("tool", json.dumps(value)))
            return cost.last_view([{"scenario": scenario, **row}], stage)

        full = {"success": True, "name": model.COST_SKILL, "content": document}
        first, second = view(1, full), view(2, short)
        self.assertTrue(cost.valid_reuse(first, second, view(10, full)))
        for changed in (document[:len(document) // 2], document.replace("stable", "edited", 1)):
            self.assertIn(model.COST_SKILL_BODY, changed)
            self.assertFalse(cost.valid_reuse(first, second, view(10, {**full, "content": changed})))

    def test_cost08_reuse_requires_the_identical_skill_and_document(self):
        def view(stage, body):
            scenario, _, row = planned(message("user", cost.fixture("claude", stage)), message("tool", json.dumps(body)))
            return cost.last_view([{"scenario": scenario, **row}], stage)

        full = {"success": True, "name": model.COST_SKILL, "content": model.COST_SKILL_DOCUMENT}
        first, restored = view(1, full), view(10, full)
        self.assertTrue(cost.valid_reuse(first, view(2, unchanged_skill()), restored))
        for wrong in (unchanged_skill(name="other-skill"), unchanged_skill(file="references/other.md"),
                      unchanged_skill() | {"dedup": False}):
            self.assertFalse(cost.valid_reuse(first, view(2, wrong), restored))
        for wrong in (full | {"name": "other-skill"}, full | {"file": "references/other.md"},
                      full | {"path": "other-skill/SKILL.md"}):
            self.assertFalse(cost.valid_reuse(first, view(2, unchanged_skill()), view(10, wrong)))

    def test_cost03_review_scope_is_classified_from_prompt_markers(self):
        user = message("user", cost.fixture("skills", 2))
        tools = [{"function": {"name": "skill_manage"}}, {"function": {"name": "memory"}}]
        for prefix, scope in (
            (model.COST_REVIEW_PREFIXES["skills"], "skills"),
            (model.COST_REVIEW_PREFIXES["memory"], "memory"),
            ("Review the conversation above.", "unobserved"),
        ):
            scenario, _, fields = planned(user, message("user", prefix), tools=tools)
            self.assertEqual(scenario, "cost_background_review")
            self.assertEqual(fields["review_scope"], scope)

    def test_cadence_tool_offers_have_distinct_calls_and_limit(self):
        tools = [{"function": {"name": "skill_view"}}]
        user = message("user", cost.fixture("skills", 1))
        first = planned(user, tools=tools)[1]
        result = message("tool", '{"success":true}')
        last = planned(user, *([result] * 48), tools=tools)[1]
        self.assertEqual(first["tool"][1]["file_path"], "references/step-01.md")
        self.assertEqual(last["tool"][1]["file_path"], "references/step-49.md")
        self.assertNotEqual(first["call_id"], last["call_id"])
        self.assertNotIn("tool", planned(user, *([result] * 49), tools=tools)[1])
        final = planned(message("user", cost.fixture("skills", 2)), tools=tools)[1]
        self.assertEqual(final["tool"][1]["file_path"], "references/step-50.md")

    def test_cache_presence_is_same_as_response_wire(self):
        for scene, expected in (("usage", (2, 2)), ("usagewrite", (2, 2)), ("readonly", (2, 0))):
            with self.subTest(scene=scene):
                planned_rows = [token_row(scene, stage) for stage in range(1, 3 if scene == "readonly" else 4)]
                for payload, row in planned_rows:
                    fields = payload.get("prompt_tokens_details", {})
                    self.assertEqual(row["cache_read_tokens"], str(fields.get("cached_tokens", "none")))
                    self.assertEqual(row["cache_write_tokens"], str(fields.get("cache_write_tokens", "none")))
                rows = [row for _, row in planned_rows]
                evidence = cost.evidence_for(rows, provider="custom", model="hejo-fake")
                self.assertEqual(evidence["calls"], len(rows))
                self.assertEqual((evidence["cache_read_present"], evidence["cache_write_present"]), expected)
                counts = cost.normalized_wire(rows)
                self.assertEqual(sum(counts[key] for key in ("input_tokens", "cache_read_tokens", "cache_write_tokens")),
                                 sum(payload["prompt_tokens"] for payload, _ in planned_rows))


class ObservationRules(unittest.TestCase):
    def test_tool_uses_and_hermes_iterations_are_counted_independently(self):
        rounds = [{"requested": 49, "completed": 49}, {"requested": 1, "completed": 1}]
        checkpoints = cost.skill_checkpoints(rounds, [50, 2])
        self.assertEqual([row["completed"] for row in checkpoints], [49, 50])
        self.assertEqual([row["hermes_model_iterations"] for row in checkpoints], [50, 2])
        self.assertIsNone(cost.skill_checkpoints(rounds, [50])[1]["hermes_model_iterations"])

    def test_maintenance_controls_and_every_restricted_turn_are_required(self):
        rows = [dict(scenario="cost_main", scene="maint_dedicated", stage=str(stage), tool_count="0")
                for stage in range(1, cost.MAINTENANCE_TURNS + 1)]
        usage = {"background_review": 0, "title_generation": 0}
        turns = [{"extra": {"memory_review_due": False, "skill_review_due": False}} for _ in rows]

        def check(observed=rows, observed_usage=usage, turn_hooks=turns, hook_count=0, **data):
            options = {"title_confirmed": True, "controls_confirmed": True, "unmatched": 0} | data
            return cost.maintenance_matches(observed, hook_count, observed_usage, turn_hooks, **options)

        self.assertTrue(check())
        self.assertFalse(check(observed=rows[:-1]))
        self.assertFalse(check(observed=[*rows, dict(scenario="cost_title_generation")]))
        self.assertFalse(check(observed=[rows[0] | {"tool_count": "1"}, *rows[1:]]))
        self.assertFalse(check(observed_usage=usage | {"title_generation": 1}))
        self.assertFalse(check(turn_hooks=turns[1:]))
        self.assertFalse(check(hook_count=1))
        self.assertFalse(check(title_confirmed=False))
        self.assertFalse(check(controls_confirmed=False))
        self.assertFalse(check(unmatched=1))

    def test_unassociated_http_requests_are_reported_as_unclassified(self):
        intended = {"scenario": "cost_main", "scene": "maint_fallback"}
        wrong_scene = {"scenario": "cost_main", "scene": "memory"}
        self.assertEqual(cost.maintenance_requests([intended, wrong_scene, {}, {"scenario": "learn_other"}],
                                                   ("maint_fallback",)),
                         ({"maint_fallback": [intended]}, 3))

    def test_cost04_unsupported_maintenance_is_unobserved_and_unsuccessful(self):
        probe = cost.Cost.__new__(cost.Cost)
        probe.driver = SimpleNamespace(runner=SimpleNamespace(open_session=lambda profile: profile))
        probe.review = probe.compression = lambda _: True
        probe.meters = probe.hejo_workload = lambda: True
        with patch.object(cost, "Cost", return_value=probe), redirect_stdout(io.StringIO()) as output:
            self.assertFalse(cost.run_cost(None))
        rows = [line for line in output.getvalue().splitlines() if "cost_maintenance" in line]
        self.assertEqual(len(rows), 1)
        self.assertIn('"status":"unobserved","reason":"baseline_runner_without_maintenance"', rows[0])

    def test_maintenance_observes_each_route_with_the_same_wait_and_distinct_titles(self):
        probe = cost.Cost.__new__(cost.Cost)
        probe.log = Mock()
        probe.maintenance_wait = 36
        saved_titles = {}

        def contact(profile, *, maintenance=False):
            raise AssertionError("fixture driver must forward the call")

        def open_session(profile, label, *, title, toolsets, maintenance):
            self.assertEqual(profile, label)
            self.assertEqual(toolsets, [])
            self.assertIs(maintenance, True)
            saved_titles[profile] = title
            return SimpleNamespace(hermes_session_id=profile)

        probe.driver = SimpleNamespace(runner=SimpleNamespace(open_session=contact), open_session=open_session)
        probe.setup = Mock(side_effect=lambda scene, *, title: scene if title else None)
        probe.turn = Mock()
        rows = [dict(scenario="cost_main", scene=scene, stage=str(stage), tool_count="0", input_tokens="4",
                     output_tokens="2", cache_read_tokens="none", cache_write_tokens="none")
                for scene in cost.COST_MAINTENANCE for stage in range(1, cost.MAINTENANCE_TURNS + 1)]

        def read_usage(scene):
            wire = cost.normalized_wire([row for row in rows if row["scene"] == scene])
            wire["api_call_count"] = wire.pop("calls")
            analytics = SimpleNamespace(insight_model_usage=lambda **kw: [wire], auxiliary_usage_by_model_task=lambda **kw: [])
            return nullcontext(SimpleNamespace(sessions=SimpleNamespace(get_title=saved_titles.get), usage_analytics=analytics))

        def events(profile, event):
            turn = {"session_id": profile, "extra": {"memory_review_due": False, "skill_review_due": False}}
            return [turn] * cost.MAINTENANCE_TURNS if event == "post_llm_call" else []

        probe.usage, probe.events = read_usage, events
        runner_module = SimpleNamespace(HermesUnsupported=type("HermesUnsupported", (Exception,), {}))
        with patch.dict(sys.modules, {"hejo_app.runner": runner_module}), \
                patch.object(cost, "model_requests", side_effect=[[], rows]), \
                patch.object(cost.time, "sleep") as sleep, redirect_stdout(io.StringIO()) as output:
            self.assertTrue(probe.maintenance())
        self.assertEqual(len(set(saved_titles.values())), 2)
        self.assertEqual(probe.turn.call_count, 2 * cost.MAINTENANCE_TURNS)
        sleep.assert_called_once_with(36)
        self.assertEqual(output.getvalue().count('"worker_route":"unobserved"'), 2)
        self.assertTrue(all(title not in output.getvalue() for title in saved_titles.values()))

    def test_review_requires_all_positive_sources_and_manual_hook_is_absent(self):
        self.assertTrue(cost.review_matches((0, 0, 0), (1, 2, 2)))
        for sources in ((0, 2, 2), (1, 0, 0), (1, 2, 0), (1, 2, 3), (2, 2, 2)):
            self.assertFalse(cost.review_matches((0, 0, 0), sources))
        self.assertFalse(cost.review_matches((1, 0, 0), (1, 2, 2)))
        self.assertTrue(cost.review_matches((0, 0, 0), (0, 1, 1), manual=True))
        self.assertFalse(cost.review_matches((0, 0, 0), (1, 1, 1), manual=True))

    def test_reuse_requires_short_content_and_fresh_full_copy_after_compaction(self):
        whole = {"form": "full", "chars": 900}
        short = {"form": "short", "chars": 250}
        self.assertTrue(cost.valid_reuse(whole, short, whole))
        self.assertFalse(cost.valid_reuse(whole, short, short))
        self.assertFalse(cost.valid_reuse(whole, {**short, "chars": 900}, whole))

    def test_compaction_requires_automatic_hook_with_progress(self):
        valid = {"kind": "summarize", "reason": "post_tool", "before_tokens": 400, "after_tokens": 80,
                 "messages_removed": 8}
        self.assertTrue(cost.valid_compaction(cost.summarize_event({"extra": valid})))
        for changed in ({"reason": "manual"}, {"kind": "prune_tool_results"}, {"after_tokens": 400},
                        {"before_tokens": None}, {"messages_removed": 0}):
            self.assertFalse(cost.valid_compaction(cost.summarize_event({"extra": valid | changed})))

    def test_cost01_below_threshold_waits_for_next_turn_compaction(self):
        case = cost.COMPRESSION[0]
        for start_at in (case.threshold, case.threshold - 1):
            with self.subTest(start_at=start_at):
                self.verify_compaction_boundary(case, start_at)

    def test_cost09_missing_boundary_prompts_cannot_establish_growth(self):
        case = cost.COMPRESSION[0]
        for missing_turn in (9, 14, 15):
            with self.subTest(missing_turn=missing_turn):
                phase = "first" if missing_turn == 9 else "second"
                self.verify_compaction_boundary(case, case.threshold, change=("above", missing_turn, "drop_turn", phase))

    def test_cost09_validates_every_request_in_each_compression_phase(self):
        case = cost.COMPRESSION[0]
        self.verify_compaction_boundary(case, case.threshold)
        for phase, session, tool_turn, later_turn in (("below", "below", 2, 2), ("seed", "above", 2, 2),
                                                      ("first", "above", 8, 9), ("second", "above", 14, 14)):
            for defect in ("drop_first", "drop_last", "reverse_requests", "reverse_turns", "duplicate", "outside",
                           "drop_turn", "bad_input", "zero_input"):
                with self.subTest(phase=phase, defect=defect):
                    stage = later_turn if defect == "reverse_turns" else tool_turn
                    self.verify_compaction_boundary(case, case.threshold, change=(session, stage, defect, phase))

    def verify_compaction_boundary(self, case, start_at, *, change=None):
        probe = cost.Cost.__new__(cost.Cost)
        probe.setup = Mock(return_value="profile")
        probe.driver = SimpleNamespace(open_session=lambda profile, label: label)
        probe.log = Mock()
        probe.meter_cli = Mock()
        probe.meter_cli.is_file.return_value = False
        rows, events, prompts, previous_groups = [], [], {}, {}
        edits = {
            "drop_first": lambda group: group[1:],
            "drop_last": lambda group: group[:-1],
            "reverse_requests": lambda group: list(reversed(group)),
            "duplicate": lambda group: [group[0], *group],
            "outside": lambda group: [*group, *compression_rows(case.scene, 90, 990_000)],
            "drop_turn": lambda group: [],
            "bad_input": lambda group: [group[0] | {"input_tokens": "unknown"}, *group[1:]],
            "zero_input": lambda group: [group[0] | {"input_tokens": "0"}, *group[1:]],
        }

        def turn(session, scene, stage, tokens=0):
            previous = prompts.get(session, 0)
            if previous >= start_at:
                event = {"kind": "summarize", "reason": "turn_start_threshold", "before_tokens": previous,
                         "after_tokens": 1, "messages_removed": 6}
                events.append({"extra": event, "session": session, "stage": stage})
                previous = 0
            value = previous + tokens
            prompts[session] = value
            group = compression_rows(scene, stage, value)
            if change and (session, stage) == change[:2]:
                defect = change[2]
                if defect == "reverse_turns":
                    previous_group = previous_groups[session]
                    rows[-len(previous_group):] = group
                    group = previous_group
                else:
                    group = edits[defect](group)
            rows.extend(group)
            previous_groups[session] = group

        probe.turn = turn
        probe.events = lambda *_: events.copy()
        with patch.object(cost, "read_calls", side_effect=lambda *_: rows.copy()), redirect_stdout(io.StringIO()) as output:
            self.assertIs(probe.compression(case), start_at == case.threshold and change is None)
        below = [event for event in events if event["session"] == "below"]
        self.assertIn('"turns":9', output.getvalue())
        if start_at == case.threshold - 1:
            self.assertEqual((below[0]["stage"], below[0]["extra"]["before_tokens"]), (81, 849_999))
        else:
            self.assertEqual(below, [])
        observations = {key: json.loads(value) for line in output.getvalue().splitlines()
                        for key, value in [line.removeprefix("OBSERVED learning cost_").split("=", 1)]}
        second = observations[f"{case.scene}_second"]
        if change is not None:
            _, stage, defect, phase = change
            diagnostic = observations[f"{case.scene}_{phase}"]
            self.assertFalse(diagnostic["prompt_trace_valid"])
            if defect == "drop_turn":
                self.assertEqual(diagnostic["missing_prompt_turns"], [stage])
            self.assertEqual(second["status"], "unobserved")
            self.assertIsNone(second["growth_tokens"])
        elif start_at == case.threshold:
            self.assertTrue(second["prompt_trace_valid"])
            self.assertEqual(second["growth_tokens"], case.threshold - 1)

    def test_cost03_skill_review_requires_scope_and_advertised_skill_tool(self):
        probe = cost.Cost.__new__(cost.Cost)
        probe.log = Mock()
        probe.setup = Mock(return_value="profile")
        probe.driver = SimpleNamespace(open_session=lambda _: SimpleNamespace(hermes_session_id="session"))
        probe.meter_cli = Mock()
        probe.meter_cli.is_file.return_value = False
        probe.turn = Mock()
        probe.events = lambda _, event: ([{"extra": {"review_memory": False}}] if event == "pre_background_review" else [
            {"session_id": "session", "extra": {"tool_iterations_since_skill_review": n}} for n in (49, 50)])
        primary = [dict(scenario="cost_main", stage=str(stage), tool_requested="1", tool_result="full", tool_results=n)
                   for stage, count in ((1, 49), (2, 1)) for n in range(1, count + 1)]
        base = {"scenario": "cost_background_review", "stage": "2", "review_memory": "0", "review_skills": "1"}
        for scope, skill, expected in (("skills", "1", True), ("skills", "0", False), ("memory", "1", False),
                                       ("unobserved", "1", None)):
            with self.subTest(scope=scope, skill=skill), redirect_stdout(io.StringIO()):
                probe.review_counts = Mock(side_effect=[(0, 0, 0), (1, 1, 1)])
                rows = [*primary, base | {"review_scope": scope, "review_skills": skill}]
                with patch.object(cost, "read_calls", return_value=rows), \
                        patch.object(cost, "wait_for", side_effect=lambda read, *a, **kw: read()):
                    if expected is None:
                        with self.assertRaisesRegex(cost.CostUnobserved, "review_scope_unobserved"):
                            probe.review("skills")
                    else:
                        self.assertIs(probe.review("skills"), expected)

    def test_cost03_memory_review_advertising_skill_tools_still_needs_memory_prompt(self):
        offered = {"stage": "10", "review_memory": "1", "review_skills": "1"}
        self.assertTrue(cost.review_scope_matches([offered | {"review_scope": "memory"}], "memory", 10))
        for scope in ("skills", "combined", "unobserved"):
            self.assertFalse(cost.review_scope_matches([offered | {"review_scope": scope}], "memory", 10))

    def test_meter_claims_require_explicit_presence_and_matching_task_ledger(self):
        rows = [token_row("usage", stage)[1] for stage in range(1, 4)]
        wire = cost.normalized_wire(rows)
        totals = {key: {"value": wire[key], "state": "측정"} for key in cost.USAGE_KEYS[:3]}
        totals["cache_read_tokens"] = {"state": "부분 관측", "value": wire["cache_read_tokens"]}
        totals["cache_write_tokens"] = {"state": "미측정", "value": None}
        diff = {"usage": {"total": totals, "reconciliation": []}}
        self.assertTrue(cost.check_meter(diff, "usage", rows))
        self.assertFalse(cost.check_meter(diff, "readonly", rows))
        self.assertFalse(cost.check_meter({"usage": {**diff["usage"], "reconciliation": [{}]}}, "usage", rows))
        totals["cache_write_tokens"]["value"] = 0
        self.assertFalse(cost.check_meter(diff, "usage", rows))

    def test_cost05_each_fixture_needs_every_stage_and_explicit_zero(self):
        for scene, count in (("usage", 3), ("usagewrite", 3), ("readonly", 2)):
            with self.subTest(scene=scene):
                rows = [token_row(scene, stage)[1] for stage in range(1, count + 1)]
                self.assertTrue(cost.cache_fixture_matches(rows, scene))
                self.assertFalse(cost.cache_fixture_matches([rows[0], rows[0], *rows[2:]], scene))
                for field in cost.USAGE_KEYS[3:]:
                    original = rows[1][field]
                    changed = "none" if original == "0" else "0"
                    self.assertFalse(cost.cache_fixture_matches([rows[0], rows[1] | {field: changed}, *rows[2:]], scene))

    def test_cost05_invalid_stage_is_rejected_before_meter_aggregation(self):
        probe = cost.Cost.__new__(cost.Cost)
        probe.log = Mock()
        probe.setup = Mock(return_value="profile")
        probe.driver = Mock()
        probe.meter_cli = Mock()
        probe.start_meter, probe.turn, probe.finish_meter = Mock(), Mock(), Mock()
        scene = "usage"
        rows = [{"scenario": "cost_main", **token_row(scene, stage)[1]} for stage in (1, 1, 3)]
        with patch.object(cost, "read_calls", return_value=rows), redirect_stdout(io.StringIO()):
            self.assertFalse(probe.meter(scene, "model"))
        probe.finish_meter.assert_not_called()

    def test_meter_tasks_keep_user_and_auxiliary_work_distinct(self):
        main = {"calls": 10, "input_tokens": 100, "output_tokens": 10, "cache_read_tokens": 9, "cache_write_tokens": 1}
        review = {"calls": 1, "input_tokens": 35, "output_tokens": 2, "cache_read_tokens": 0, "cache_write_tokens": 0}
        expected = {"main": main, "background_review": review}
        tasks = [{"task": name, "metrics": {key: {"value": value, "state": "측정"} for key, value in counters.items()}}
                 for name, counters in (("main", main), ("aux:background_review", review))]
        for task in tasks:
            task["metrics"]["cache_write_tokens"] = {"state": "미지원", "value": None}
        totals = {"cache_read_tokens": {"state": "측정", "value": 9}, "cache_write_tokens": {"state": "측정", "value": 1}}
        diff = {"usage": {"tasks": tasks, "reconciliation": [], "total": totals}}
        self.assertTrue(cost.match_meter_tasks(diff, expected))
        self.assertFalse(cost.match_meter_tasks(diff, {"main": main}))
        self.assertFalse(cost.match_meter_tasks(diff, {"main": review, "background_review": main}))
        tasks[0]["metrics"]["cache_read_tokens"]["value"] += 1
        self.assertFalse(cost.match_meter_tasks(diff, expected))
        tasks[0]["metrics"]["cache_read_tokens"]["value"] -= 1
        tasks[0]["metrics"]["cache_write_tokens"]["value"] = 0
        self.assertFalse(cost.match_meter_tasks(diff, expected))

    def test_cost07_cache_state_must_match_evidence_even_when_values_match(self):
        for field, measured, alternative, count in (
            ("cache_read_tokens", "부분 관측", "측정", 6),
            ("cache_write_tokens", "부분 관측", "측정", 7),
            ("cache_read_tokens", "측정", "부분 관측", 7),
            ("cache_write_tokens", "미측정", "측정", 0),
            ("cache_write_tokens", "미측정", "미지원", 0),
        ):
            with self.subTest(field=field, expected=measured, alternative=alternative):
                wire = dict.fromkeys(cost.USAGE_KEYS, 0) | {"calls": 3, "input_tokens": 19, "output_tokens": 8, field: count}
                metrics = {key: {"state": "측정", "value": wire[key]} for key in cost.USAGE_KEYS[:3]}
                metrics.update({key: {"state": "미측정", "value": None} for key in cost.USAGE_KEYS[3:]})
                metrics[field] = {"state": measured, "value": None if measured == "미측정" else count}
                totals = {key: value.copy() for key, value in metrics.items()}
                diff = {"usage": {"tasks": [{"task": "main", "metrics": metrics}], "reconciliation": [], "total": totals}}
                self.assertTrue(cost.match_meter_tasks(diff, {"main": wire}))
                metrics[field] = {"state": alternative, "value": None if alternative == "미지원" else count}
                self.assertFalse(cost.match_meter_tasks(diff, {"main": wire}))

    def test_one_missing_observation_fails_without_echoing_an_exception(self):
        driver = Mock()
        with patch.object(cost, "Cost") as maker, redirect_stdout(io.StringIO()) as output:
            probe = maker.return_value
            probe.review.side_effect = [True, ValueError("private payload"), True]
            probe.maintenance.return_value = True
            probe.compression.return_value = True
            probe.meters.return_value = True
            probe.hejo_workload.return_value = True
            self.assertFalse(cost.run_cost(driver))
        self.assertEqual(probe.review.call_count, 3)
        self.assertEqual(probe.compression.call_count, len(cost.COMPRESSION))
        self.assertIn('cost_skills_result={"status":"failed","reason":"observation_error"}', output.getvalue())
        self.assertNotIn("private payload", output.getvalue())


if __name__ == "__main__":
    unittest.main()
