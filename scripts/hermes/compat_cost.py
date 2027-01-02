"""`bash scripts/hermes/check-compat.sh --hermes-ref TAG --learning --learning-cost --report REPORT`.

The explicit cost option calls this module after M1–M6. Run it on both trees
with the same official tag and a fresh isolation root per run. Copy this probe,
its learning driver, fake endpoint, probe plug-ins and `scripts/usage/` to the
baseline and record their SHA-256 digests. Keep the `cost_*_meter` JSON lines
from both reports for `scripts/usage/meter.py report BASELINE CURRENT`.
The wire counts come from a fake server. Hook counts remain Hermes estimates.
Real provider usage and server-initiated compaction require separate evidence.
The H3 observations use the product runner's maintenance entry point when it
exists. A baseline without it reports the unobserved requirement and exits
nonzero. Worker routing and idle rotation need evidence from the integrated worker.
"""
from __future__ import annotations

import asyncio
import inspect
import json
import os
import re
import subprocess
import sys
import time
import uuid
from dataclasses import dataclass
from itertools import groupby
from pathlib import Path

from fake_model_server import COST_LOAD_SCALE, COST_MAINTENANCE, COST_SKILL, COST_SKILL_DOCUMENT, MODEL_IDS, cost_skill_reference


REVIEW_SECONDS = 30
MAINTENANCE_TURNS = 11
EXTRA_TURNS = 8
USAGE_KEYS = ("calls", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens")
TASKS = ("main", "background_review", "title_generation", "compression")
COMPACTION_REASONS = ("turn_start_threshold", "pre_api", "post_tool", "engine_preflight")
CACHE_FIXTURES = {
    "usage": (("positive", "zero"), ("zero", "zero"), ("absent", "absent")),
    "usagewrite": (("zero", "positive"), ("zero", "zero"), ("absent", "absent")),
    "readonly": (("positive", "absent"), ("zero", "absent")),
}


class CostFailure(Exception):
    """A fixed observation error that can appear in the public report."""


class CostUnobserved(CostFailure):
    """A required signal could not be observed."""


@dataclass(frozen=True)
class Compression:
    scene: str
    window: int
    percent: int
    reserved: int = 0
    target: float = 0.20

    @property
    def threshold(self):
        percent = max(75, self.percent) if self.window < 512_000 else self.percent
        usable = self.window - self.reserved
        return max(usable * percent // 100, min(64_000, usable * 85 // 100))


COMPRESSION = (
    Compression("claude", 1_000_000, 85),
    Compression("gpt6", 272_000, 85),
    Compression("codex900", 900_000, 40),
    Compression("compare20", 900_000, 20),
    Compression("reserve", 900_000, 40, reserved=32_768),
    Compression("target", 900_000, 40, target=0.35),
)


def fixture(scene, stage, tokens=0):
    large, small = divmod(tokens, COST_LOAD_SCALE)
    filler = "[[cost-load]]" + "x" * large + "y" * small + "[[/cost-load]]" if tokens else ""
    return f"[[cost:{scene}:{stage}]] Budget observation fixture {stage}.\n{filler}"


def model_requests(log):
    rows = []
    if log.is_file():
        for line in log.read_text(encoding="utf-8").splitlines():
            row = dict(field.split("=", 1) for field in line.split() if "=" in field)
            if " POST " in line:
                rows.append(row)
    return rows


def read_calls(log, scene):
    return [row for row in model_requests(log) if row.get("scene") == scene and row.get("scenario", "").startswith("cost_")]


def calls_for(rows, task, stage=None):
    return [row for row in rows if row["scenario"] == "cost_" + task
            and (stage is None or int(row["stage"]) == stage)]


def normalized_wire(rows):
    counts = dict.fromkeys(USAGE_KEYS, 0)
    for row in rows:
        read = 0 if row["cache_read_tokens"] == "none" else int(row["cache_read_tokens"])
        write = 0 if row["cache_write_tokens"] == "none" else int(row["cache_write_tokens"])
        counts["calls"] += 1
        # The chat-completions wire input includes the two cache buckets.
        counts["input_tokens"] += int(row["input_tokens"]) - read - write
        counts["output_tokens"] += int(row["output_tokens"])
        counts["cache_read_tokens"] += read
        counts["cache_write_tokens"] += write
    return counts


def evidence_for(rows, *, provider, model):
    return {"provider": provider, "model": model, **cache_presence(rows)}


def cache_presence(rows):
    return {"calls": len(rows),
            "cache_read_present": sum(row["cache_read_tokens"] != "none" for row in rows),
            "cache_write_present": sum(row["cache_write_tokens"] != "none" for row in rows)}


def aggregate_usage(rows, call_key="api_call_count"):
    return {key: sum(row[call_key if key == "calls" else key] for row in rows) for key in USAGE_KEYS}


def review_matches(before, after, *, manual=False):
    """All independent sources must be present, with the correct review scope."""
    hooks, requests, accounted = after
    return (before == (0, 0, 0) and hooks == (0 if manual else 1)
            and requests > 0 and accounted == requests)


def review_scope_matches(rows, scene, stage):
    expected = {"memory": ("memory",), "skills": ("skills",), "manual": ("memory", "combined")}[scene]
    for row in rows:
        scope = row.get("review_scope")
        if scope not in expected or int(row["stage"]) != stage:
            return False
        if scope in ("memory", "combined") and row.get("review_memory") != "1":
            return False
        if scope in ("skills", "combined") and row.get("review_skills") != "1":
            return False
    return bool(rows)


def skill_rounds(rows, stage):
    rounds = calls_for(rows, "main", stage)
    requested = sum(row.get("tool_requested") == "1" for row in rounds)
    completed = {int(row["tool_results"]) for row in rounds if row.get("tool_result") in ("full", "short")}
    return {"requested": requested, "completed": len(completed)}


def skill_checkpoints(rounds, iterations):
    checkpoints = []
    for index, target in enumerate((49, 50)):
        counts = rounds[:index + 1]
        checkpoints.append({"target_tool_uses": target,
                            "requested": sum(row["requested"] for row in counts),
                            "completed": sum(row["completed"] for row in counts),
                            "hermes_model_iterations": iterations[index] if index < len(iterations) else None})
    return checkpoints


def maintenance_requests(rows, scenes):
    expected = set(scenes)
    unmatched = sum(row.get("scenario") not in {"cost_main", "cost_background_review", "cost_title_generation"}
                    or row.get("scene") not in expected for row in rows)
    return ({scene: [row for row in rows if row.get("scene") == scene and "scenario" in row] for scene in scenes}, unmatched)


def maintenance_matches(rows, hooks, usage, turns, *, title_confirmed, controls_confirmed, unmatched):
    main = calls_for(rows, "main")
    return (controls_confirmed and title_confirmed and unmatched == 0
            and [int(row["stage"]) for row in main] == list(range(1, MAINTENANCE_TURNS + 1))
            and len(rows) == len(main)
            and all(row.get("tool_count") == "0" for row in main)
            and hooks == 0 and usage == {"background_review": 0, "title_generation": 0}
            and len(turns) == MAINTENANCE_TURNS
            and all(row["extra"].get("memory_review_due") is False
                    and row["extra"].get("skill_review_due") is False for row in turns))


def summarize_event(row):
    extra = row["extra"]
    reason = extra.get("reason")
    before = extra.get("before_tokens")
    after = extra.get("after_tokens")
    removed = extra.get("messages_removed")
    kind = extra.get("kind")
    return {"kind": kind if kind in ("summarize", "micro_summarize", "prune_tool_results", "provider_native") else "unknown",
            "reason": reason if reason in COMPACTION_REASONS else "unknown",
            "before_tokens": before, "after_tokens": after, "messages_removed": removed}


def valid_compaction(row):
    return (row["kind"] == "summarize" and row["reason"] in COMPACTION_REASONS
            and type(row["before_tokens"]) is int and type(row["after_tokens"]) is int
            and row["before_tokens"] > row["after_tokens"] >= 0
            and type(row["messages_removed"]) is int and row["messages_removed"] > 0)


def observe(key, value):
    print("OBSERVED learning cost_" + key + "=" + json.dumps(value, ensure_ascii=False, separators=(",", ":")), flush=True)


def wait_for(read, ready, seconds=REVIEW_SECONDS):
    deadline = time.monotonic() + seconds
    while True:
        value = read()
        remaining = deadline - time.monotonic()
        if ready(value) or remaining <= 0:
            return value
        time.sleep(min(remaining, 0.2))


class Cost:
    def __init__(self, driver):
        self.driver = driver
        self.log = driver.log.resolve()
        self.meter_cli = Path(__file__).resolve().parents[1] / "usage" / "meter.py"
        self.maintenance_wait = None
        root = driver.home.parent.parent
        if (self.log != root / "model.log" or Path(os.environ.get("HOME", "")).resolve() != driver.home.parent
                or driver.source.resolve() != root / "hermes"):
            raise CostFailure("fixture_outside_isolation")

    def setup(self, scene, *, title=False, skill=False, sections=None):
        profile = "hejo-cost-" + scene.replace("_", "-")
        config = {"memory": {"nudge_interval": 10}, "skills": {"creation_nudge_interval": 50},
                  "auxiliary": {"background_review": {"enabled": True},
                                "title_generation": {"enabled": title, "model_upgrade_enabled": title}}}
        for section, values in (sections or {}).items():
            config.setdefault(section, {}).update(values)
        self.driver.prepare(profile, sections=config)
        if skill:
            directory = self.driver.profile(profile) / "skills" / COST_SKILL
            directory.mkdir(parents=True, exist_ok=True)
            (directory / "SKILL.md").write_text(COST_SKILL_DOCUMENT, encoding="utf-8")
            if scene == "skills":
                references = directory / "references"
                references.mkdir()
                for index in range(1, 51):
                    (references / f"step-{index:02}.md").write_text(cost_skill_reference(index), encoding="utf-8")
        return profile

    def turn(self, session, scene, stage, tokens=0):
        if not self.driver.turn(session, fixture(scene, stage, tokens)):
            raise CostFailure("fixture_turn_failed")

    def events(self, profile, event):
        return self.driver.events("hook", event, profile)

    def usage(self, profile):
        from persistence_assembly import open_persistence_reader

        return open_persistence_reader(self.driver.profile(profile), patience_s=1.0, record_init_error=False)

    def review_counts(self, profile, scene):
        hooks = len(self.events(profile, "pre_background_review"))
        rows = read_calls(self.log, scene)
        with self.usage(profile) as store:
            account = store.usage_analytics.auxiliary_usage_by_model_task(started_after=0)
        return (hooks, len(calls_for(rows, "background_review")),
                sum(row["api_calls"] for row in account if row["task"] == "background_review"))

    def check_title(self, profile, scene):
        def read():
            with self.usage(profile) as store:
                billed = store.usage_analytics.auxiliary_usage_by_model_task(started_after=0)
            count = sum(row["api_calls"] for row in billed if row["task"] == "title_generation")
            requests = len(calls_for(read_calls(self.log, scene), "title_generation"))
            return requests, count

        return wait_for(read, lambda counts: min(counts) > 0 and counts[0] == counts[1])

    def review(self, scene):
        manual = scene == "manual"
        profile = self.setup(scene, title=scene == "memory", skill=scene == "skills")
        session = self.driver.open_session(profile)
        before_path = self.start_meter(scene, profile) if self.meter_cli.is_file() else None
        first_turn = time.monotonic()
        self.turn(session, scene, 1)
        title = self.check_title(profile, scene) if scene == "memory" else None
        title_latency = time.monotonic() - first_turn
        for stage in range(2, 10 if scene == "memory" else 2):
            self.turn(session, scene, stage)
        before = wait_for(lambda: self.review_counts(profile, scene), any, seconds=1.0)
        review_start = time.monotonic()
        if manual:
            self.driver.runner.pool.call(profile, "slash.exec", {"session_id": session.hermes_session_id, "command": "/refine"})
        else:
            self.turn(session, scene, 10 if scene == "memory" else 2)
        after = wait_for(lambda: self.review_counts(profile, scene),
                         lambda values: values[1] > 0 and values[1] == values[2]
                         and (manual or values[0] > 0))
        review_latency = time.monotonic() - review_start
        rows = read_calls(self.log, scene)
        reviews = calls_for(rows, "background_review")
        hooks = self.events(profile, "pre_background_review")
        counters = [row["extra"].get("tool_iterations_since_skill_review")
                    for row in self.events(profile, "post_llm_call") if row["session_id"] == session.hermes_session_id]
        tools = [skill_rounds(rows, stage) for stage in (1, 2)] if scene == "skills" else None
        checkpoints = None if tools is None else skill_checkpoints(tools, counters)
        stage_expected = 10 if scene == "memory" else 1 if manual else 2
        expected_scope = scene != "skills"
        coverage = {name: "observed" if seen else "unobserved"
                    for name, seen in zip(("hook", "model", "usage"), after)}
        if manual and not after[0]:
            coverage["hook"] = "manual_hook_not_expected"
        scope_matches = (all(row["extra"]["review_memory"] is expected_scope for row in hooks)
                         and review_scope_matches(reviews, scene, stage_expected))
        if (scene == "memory" and review_matches(before, after) and scope_matches and all(title)
                and title[0] == title[1] and not calls_for(rows, "unclassified")):
            self.maintenance_wait = max(REVIEW_SECONDS, 3 * max(review_latency, title_latency))
        observe(scene, {"before": before, "after": after, "coverage": coverage,
                        "title_model_usage": title, "tool_calls": tools,
                        "hermes_skill_iterations": counters, "skill_checkpoints": checkpoints,
                        "review_stage": [int(row["stage"]) for row in reviews],
                        "review_scope": [row.get("review_scope", "unobserved") for row in reviews]})
        metered = before_path is None or self.finish_meter(scene, profile, before_path, rows, MODEL_IDS[0])[0]
        if not review_matches(before, after, manual=manual) or calls_for(rows, "unclassified"):
            return False
        if any(row.get("review_scope") in (None, "unobserved") for row in reviews):
            raise CostUnobserved("review_scope_unobserved")
        if scene == "memory" and (title is None or not all(title) or title[0] != title[1]):
            return False
        if scene == "skills" and (tools != [{"requested": 49, "completed": 49}, {"requested": 1, "completed": 1}]
                                   or counters != [49, 50]):
            return False
        return metered and scope_matches

    def maintenance(self):
        if "maintenance" not in inspect.signature(self.driver.runner.open_session).parameters:
            raise CostUnobserved("baseline_runner_without_maintenance")

        from hejo_app.runner import HermesUnsupported

        start = len(model_requests(self.log))
        sessions = {}
        states = []
        for scene in COST_MAINTENANCE:
            try:
                profile = self.setup(scene, title=True)
                title = f"Synthetic maintenance {scene} {uuid.uuid4().hex}"
                session = self.driver.open_session(profile, scene, title=title, toolsets=[], maintenance=True)
                with self.usage(profile) as store:
                    title_at_open = store.sessions.get_title(session.hermes_session_id) == title
                for stage in range(1, MAINTENANCE_TURNS + 1):
                    self.turn(session, scene, stage)
            except HermesUnsupported:
                observe(scene, {"status": "unobserved", "reason": "maintenance_session_unavailable"})
                states.append("unobserved")
                continue
            except CostFailure as exc:
                observe(scene, {"status": "failed", "reason": str(exc)})
                states.append("failed")
                continue
            sessions[scene] = (profile, session.hermes_session_id, title, title_at_open)

        control_confirmed = self.maintenance_wait is not None
        delay = self.maintenance_wait if control_confirmed else REVIEW_SECONDS
        if sessions:
            time.sleep(delay)
        rows, unmatched = maintenance_requests(model_requests(self.log)[start:], sessions)
        for scene, (profile, session_id, title, title_at_open) in sessions.items():
            with self.usage(profile) as store:
                saved_title = store.sessions.get_title(session_id)
                billed = store.usage_analytics.auxiliary_usage_by_model_task(started_after=0)
                main_usage = store.usage_analytics.insight_model_usage(started_since=0)
            usage = {task: sum(row["api_calls"] for row in billed if row["task"] == task)
                     for task in ("background_review", "title_generation")}
            hooks = len(self.events(profile, "pre_background_review"))
            turns = [row for row in self.events(profile, "post_llm_call") if row["session_id"] == session_id]
            confirmed = maintenance_matches(rows[scene], hooks, usage, turns,
                                            title_confirmed=title_at_open and saved_title == title,
                                            controls_confirmed=control_confirmed, unmatched=unmatched)
            confirmed = confirmed and aggregate_usage(main_usage) == normalized_wire(rows[scene])
            failure_seen = unmatched or hooks or any(usage.values()) or len(rows[scene]) != MAINTENANCE_TURNS
            status = "observed" if confirmed else "failed" if control_confirmed or failure_seen else "unobserved"
            observe(scene, {"status": status, "entry": "product_runner_fixture", "worker_route": "unobserved",
                            "wait_seconds": round(delay, 3), "positive_control_confirmed": control_confirmed,
                            "title_at_open": title_at_open, "title_after_wait": saved_title == title, "turn_hooks": len(turns),
                            "review_hook": hooks, "review_model": len(calls_for(rows[scene], "background_review")),
                            "title_model": len(calls_for(rows[scene], "title_generation")), "usage": usage,
                            "main_model": len(calls_for(rows[scene], "main")), "unclassified": unmatched})
            states.append(status)
        if "failed" in states:
            return False
        if "unobserved" in states:
            raise CostUnobserved("maintenance_signals_unobserved")
        return states == ["observed"] * len(COST_MAINTENANCE)

    def compression(self, case):
        scene = case.scene
        threshold = case.threshold
        observe(scene + "_calculated", {"context_window": case.window, "threshold_percent": case.percent,
                                        "output_reservation": case.reserved, "target_ratio": case.target,
                                        "tail_mode": "legacy", "fixture_tokens_per_character": COST_LOAD_SCALE,
                                        "local_start_tokens": threshold, "operational": "unverified",
                                        "native_codex_start_calculated": threshold - 8_192 if scene in ("gpt6", "codex900") else None,
                                        "native_codex_start_observed": "unverified"})
        model = {"context_length": case.window}
        if case.reserved:
            model["max_tokens"] = case.reserved
        profile = self.setup(scene, skill=True, sections={
            "model": model, "agent": {"disabled_toolsets": ["memory"]},
            "auxiliary": {"compression": {"context_length": case.window}}, "compression": {
            "enabled": True, "threshold": case.percent / 100, "threshold_tokens": None,
            "target_ratio": case.target, "tail_mode": "legacy", "protect_first_n": 0,
            "protect_last_n": 2, "prepare_ahead": False, "in_place": True}})
        load = threshold // 4

        def seed(session):
            for stage in range(1, 8):
                self.turn(session, scene, stage, load if 3 <= stage <= 5 else 0)

        below = self.driver.open_session(profile, "below")
        before_path = self.start_meter(scene, profile) if self.meter_cli.is_file() and scene == "codex900" else None
        seed(below)
        self.turn(below, scene, 80, threshold - 1 - load * 3)
        self.turn(below, scene, 81)
        rows = read_calls(self.log, scene)
        below_trace, below_missing = compression_prompts(rows, (*range(1, 8), 80, 81))
        below_observed = below_trace[80][0] if below_trace else None
        below_followup = below_trace[81][0] if below_trace else None
        premature = self.events(profile, "post_compaction")
        observe(scene + "_below", {"prompt_tokens": below_observed, "followup_prompt_tokens": below_followup,
                                   "turns": 9, "compactions": len(premature), "missing_prompt_turns": below_missing,
                                   "prompt_trace_valid": below_trace is not None})

        above = self.driver.open_session(profile, "above")
        seed(above)
        seed_rows = read_calls(self.log, scene)[len(rows):]
        seed_events = self.events(profile, "post_compaction")[len(premature):]
        seed_trace, seed_missing = compression_prompts(seed_rows, range(1, 8))
        observe(scene + "_seed", {"missing_prompt_turns": seed_missing, "prompt_trace_valid": seed_trace is not None})
        offset = len(rows) + len(seed_rows)
        count = len(premature) + len(seed_events)
        self.turn(above, scene, 8, threshold + 1 - load * 3)
        at_first = 8 if self.events(profile, "post_compaction")[count:] else 9
        turns = 9
        self.turn(above, scene, turns)
        first = self.events(profile, "post_compaction")[count:]
        up_rows = read_calls(self.log, scene)[offset:]
        first_trace, first_missing = compression_prompts(up_rows, range(8, turns + 1))
        above_calls = calls_for(up_rows, "main", 8) if first_trace else []
        observed_above = first_trace[8][0] if first_trace else None
        reservation = [int(row["max_output"]) if row["max_output"].isdigit() else None for row in above_calls]
        first_event = summarize_event(first[0]) if first else None
        observe(scene + "_first", {"prompt_tokens": observed_above, "wire_max_output": reservation,
                                    "turn": at_first, "events": len(first), "event": first_event,
                                    "missing_prompt_turns": first_missing, "prompt_trace_valid": first_trace is not None})
        if (below_trace is None or seed_trace is None or first_trace is None
                or below_observed != threshold - 1 or below_followup != threshold - 1
                or observed_above != threshold + 1 or premature or seed_events
                or len(first) != 1 or not valid_compaction(first_event) or (case.reserved and case.reserved not in reservation)):
            observe(scene + "_second", {"status": "unobserved", "turns": 0, "growth_tokens": None})
            return False

        first_view, second_view = (last_view(seed_rows, stage) for stage in (1, 2))
        after_offset = offset + len(up_rows)
        turns += 1
        reload_turn = turns
        self.turn(above, scene, turns)
        second = self.events(profile, "post_compaction")[count + 1:]
        while not second and turns - at_first < EXTRA_TURNS:
            turns += 1
            self.turn(above, scene, turns, load)
            second = self.events(profile, "post_compaction")[count + 1:]
        after_rows = read_calls(self.log, scene)[after_offset:]
        repeat_trace, missing = compression_prompts(after_rows, range(reload_turn, turns + 1))
        post_prompt = repeat_trace[reload_turn][0] if repeat_trace else None
        repeat_prompt = repeat_trace[turns][0] if repeat_trace else None
        growth = None
        if repeat_trace:
            peak = max(max(tokens) for stage, tokens in (first_trace | repeat_trace).items() if stage > at_first)
            growth = peak - post_prompt
        second_event = summarize_event(second[0]) if second else None
        second_observed = bool(repeat_trace and len(second) == 1 and valid_compaction(second_event)
                               and growth is not None and growth > 0)
        observe(scene + "_second", {"status": "observed" if second_observed else "unobserved", "turns": turns - at_first,
                                     "after_first_prompt": post_prompt, "repeat_turn_prompt": repeat_prompt,
                                     "growth_tokens": growth, "missing_prompt_turns": missing,
                                     "prompt_trace_valid": repeat_trace is not None,
                                     "events": len(second), "event": second_event})
        if repeat_trace is None:
            return False
        reload_view = last_view(after_rows, reload_turn)
        observe(scene + "_skill_reuse", {"first": first_view, "second": second_view, "after_compaction": reload_view})
        all_rows = [*up_rows, *after_rows]
        observe(scene + "_wire_usage", {task: normalized_wire(calls_for(all_rows, task))
                                        for task in ("main", "compression")})
        metered = before_path is None or self.finish_meter(scene, profile, before_path, read_calls(self.log, scene), MODEL_IDS[0])[0]
        return (metered and second_observed and post_prompt is not None and post_prompt < threshold
                and valid_reuse(first_view, second_view, reload_view) and not calls_for(all_rows, "unclassified"))

    def meters(self):
        results = []
        for scene, model in (("usage", MODEL_IDS[0]), ("usagewrite", MODEL_IDS[0]), ("readonly", MODEL_IDS[1])):
            try:
                results.append(self.meter(scene, model))
            except CostFailure as exc:
                observe(scene + "_meter_result", {"status": "unobserved", "reason": str(exc)})
                results.append(False)
        return all(results)

    def hejo_workload(self):
        if not self.meter_cli.is_file():
            raise CostFailure("meter_source_missing")
        from hejo_app.runtime import build_runtime

        scene = "hejo"
        profile = self.setup(scene)
        # Reserve an empty session so the read-only pre-run snapshot has a store.
        self.driver.open_session(profile, "empty-baseline")

        async def run():
            runtime = build_runtime(self.driver.profile(profile), self.driver.runner, self.driver.admin,
                                    recover=False, poll=False)
            try:
                database = runtime.store.path
                before = self.start_meter(scene, profile, hejo=database)
                project = await runtime.service.create_project({"name": "Usage fixture", "members": [profile],
                                                                "workspace_path": str(self.driver.work)})
                topic = runtime.service.create_topic(project["id"], {"title": "Synthetic usage fixture"})
                for stage in range(1, 4):
                    sent = runtime.service.send_message(topic["id"], {"text": fixture(scene, stage), "to": [profile]},
                                                        written_by="user")
                    await asyncio.wait_for(runtime.engine.idle(), timeout=30)
                    replies = runtime.service.list_messages(topic["id"], {"limit": "50"})["items"]
                    completed = [m for m in replies if m["state"] == "completed" and m["author_kind"] == "agent"
                                 and m["delivery_id"] == sent["deliveries"][0]["id"]]
                    if len(completed) != 1 or "Synthetic fixture completed." not in completed[0]["text"]:
                        raise CostFailure("hejo_fixture_delivery_incomplete")
                rows = read_calls(self.log, scene)
                observed, diff = self.finish_meter(scene, profile, before, rows, MODEL_IDS[0], hejo=database)
                deliveries = diff.get("user_deliveries", {})
                return (observed and len(calls_for(rows, "main")) == 3 and deliveries.get("state") == "측정"
                        and deliveries.get("value") == {"done": 3, "failed": 0})
            finally:
                await runtime.shutdown()

        observe("hejo_workload_scope", {"user_delivery": "fixture", "source_recheck": "unobserved",
                                        "daily_consolidation": "unobserved", "scheduled": "WAKE"})
        return asyncio.run(run())

    def meter(self, scene, model):
        if not self.meter_cli.is_file():
            raise CostFailure("meter_source_missing")
        profile = self.setup(scene, sections={"model": {"default": model}})
        session = self.driver.open_session(profile)
        before_path = self.start_meter(scene, profile)
        expected_calls = len(CACHE_FIXTURES[scene])
        for stage in range(1, expected_calls + 1):
            self.turn(session, scene, stage)
        rows = read_calls(self.log, scene)
        main = calls_for(rows, "main")
        if len(main) != len(rows) or not cache_fixture_matches(main, scene):
            observe(scene + "_cache_fixture", {"status": "failed", "stages": cache_fixture_stages(main)})
            return False
        observed, diff = self.finish_meter(scene, profile, before_path, rows, model)
        return observed and check_meter(diff, scene, main)

    def invoke_meter(self, *args):
        env = {**os.environ, "PYTHONPATH": str(self.driver.source)}
        completed = subprocess.run([sys.executable, "-B", str(self.meter_cli), *map(str, args)],
                                   env=env, capture_output=True, timeout=20, check=False)
        if completed.returncode:
            raise CostFailure("meter_command_failed")
        return completed.stdout

    def start_meter(self, scene, profile, *, hejo=None):
        database = self.driver.profile(profile) / "state.db"
        before_path = self.driver.work.resolve() / f"cost-{scene}-before.json"
        self.take_snapshot(database, before_path, hejo)
        return before_path

    def take_snapshot(self, database, output, hejo):
        args = ("--hejo", hejo) if hejo is not None else ()
        self.invoke_meter("snapshot", "--hermes", database, "--output", output, *args)

    def finish_meter(self, scene, profile, before_path, rows, model, *, hejo=None):
        database = self.driver.profile(profile) / "state.db"
        after_path = before_path.with_name(f"cost-{scene}-after.json")
        evidence_path = before_path.with_name(f"cost-{scene}-evidence.json")

        def read():
            with self.usage(profile) as store:
                return store.usage_analytics.insight_model_usage(started_since=0)

        billed = wait_for(read, lambda accounted: aggregate_usage(accounted)["calls"] >= len(rows), seconds=10)
        totals = aggregate_usage(billed)
        wire = normalized_wire(rows)
        unknown = len(calls_for(rows, "unclassified"))
        if not rows or wire != totals or unknown:
            observe(scene + "_ledger", {"wire": wire, "hermes": totals, "unclassified": unknown})
            return False, {}
        routes = {(row["billing_provider"], row["model"]) for row in billed}
        if len(routes) != 1:
            raise CostFailure("meter_route_count_mismatch")
        (provider, recorded_model), = routes
        if recorded_model != model or not re.fullmatch(r"[a-z][a-z0-9_-]*", provider):
            raise CostFailure("meter_route_mismatch")
        self.take_snapshot(database, after_path, hejo)
        before = json.loads(before_path.read_text(encoding="utf-8"))
        after = json.loads(after_path.read_text(encoding="utf-8"))
        route = evidence_for(rows, provider=provider, model=model)
        with evidence_path.open("x", encoding="utf-8") as stream:
            json.dump({"schema": 1, "start": before["captured_at"], "end": after["captured_at"], "routes": [route]}, stream)
        diff = json.loads(self.invoke_meter("diff", before_path, after_path, "--cache-evidence", evidence_path))
        by_task = {task: normalized_wire(calls_for(rows, task)) for task in TASKS if calls_for(rows, task)}
        observe(scene + "_ledger", {"mock": True, "usage": wire, "evidence": route, "tasks": by_task})
        observe(scene + "_meter", diff)
        return cache_totals_match(diff, wire, route) and match_meter_tasks(diff, by_task), diff


def prompt_size(row):
    value = row.get("input_tokens")
    if type(value) is int and value > 0:
        return value
    if isinstance(value, str) and value.isascii() and value.isdecimal():
        return int(value) or None
    return None


def compression_prompts(rows, stages):
    """Return the observed token sequence only when every model request joins up."""
    stages = tuple(stages)
    expected = [str(stage) for stage in stages]
    groups = [(stage, list(requests)) for stage, requests in
              groupby(calls_for(rows, "main"), key=lambda row: str(row.get("stage")))]
    seen = [stage for stage, _ in groups]
    if seen != expected:
        return None, [stage for stage in stages if str(stage) not in seen]

    trace = {}
    for stage, requests in groups:
        tokens = []
        for index, row in enumerate(requests):
            size = prompt_size(row)
            tool_requested = "1" if index + 1 < len(requests) else "0"
            if (size is None or str(row.get("tool_results")) != str(index)
                    or str(row.get("tool_requested")) != tool_requested):
                return None, []
            tokens.append(size)
        trace[int(stage)] = tokens
    return trace, []


def last_view(rows, stage):
    views = [row for row in calls_for(rows, "main", stage) if row.get("tool_result") not in (None, "none")]
    if not views:
        return {"form": "unobserved", "chars": None}
    row = views[-1]
    return {"form": row["tool_result"], "chars": int(row["tool_chars"])}


def valid_reuse(first, second, reload):
    return (first["form"] == reload["form"] == "full" and second["form"] == "short"
            and 0 < second["chars"] < min(first["chars"], reload["chars"]))


def cache_bucket(value):
    if value == "none":
        return "absent"
    if isinstance(value, str) and value.isascii() and value.isdecimal():
        return "positive" if int(value) else "zero"
    return "unobserved"


def cache_fixture_stages(rows):
    return [(row.get("stage"), *(cache_bucket(row.get(key)) for key in USAGE_KEYS[3:])) for row in rows]


def cache_fixture_matches(rows, scene):
    expected = [(str(stage), read, write) for stage, (read, write) in enumerate(CACHE_FIXTURES[scene], 1)]
    return cache_fixture_stages(rows) == expected


def check_meter(diff, scene, rows):
    if not cache_fixture_matches(rows, scene):
        return False
    wire = normalized_wire(rows)
    usage = diff.get("usage", {})
    totals = usage.get("total", {})
    if usage.get("reconciliation") != [] or not all(totals.get(key, {}).get("value") == wire[key] for key in USAGE_KEYS[:3]):
        return False
    return cache_totals_match(diff, wire, cache_presence(rows))


def cache_cell_matches(metric, value, *, complete, supported=True):
    state = "미지원" if not supported else "측정" if complete else "부분 관측" if value > 0 else "미측정"
    expected = value if state in ("측정", "부분 관측") else None
    actual = metric.get("value")
    return ("value" in metric and metric.get("state") == state
            and (actual is None if expected is None else type(actual) is int and actual == expected))


def cache_totals_match(diff, wire, evidence):
    totals = diff.get("usage", {}).get("total", {})
    return all(cache_cell_matches(totals.get(key, {}), wire[key], complete=evidence["calls"] == evidence[presence])
               for key, presence in zip(USAGE_KEYS[3:], ("cache_read_present", "cache_write_present")))


def match_meter_tasks(diff, by_task):
    usage = diff.get("usage", {})
    expected = {(task if task == "main" else "aux:" + task): usage for task, usage in by_task.items()}
    tasks = usage.get("tasks", [])
    found = {row["task"]: row["metrics"] for row in tasks}
    totals = usage.get("total", {})
    cache_states = {key: totals.get(key, {}).get("state") for key in USAGE_KEYS[3:]}
    if any(state not in ("측정", "부분 관측", "미측정") for state in cache_states.values()):
        return False
    complete = {key: state == "측정" for key, state in cache_states.items()}
    return (usage.get("reconciliation") == [] and len(tasks) == len(found) and found.keys() == expected.keys()
            and all(task_metrics_match(found[task], values, complete=complete, sole_task=len(found) == 1)
                    for task, values in expected.items()))


def task_metrics_match(actual, wire, *, complete, sole_task):
    for key in USAGE_KEYS[:3]:
        metric = actual.get(key, {})
        if metric.get("state") != "측정" or metric.get("value") != wire[key]:
            return False
    return all(cache_cell_matches(actual.get(key, {}), wire[key], complete=complete[key],
                                  supported=sole_task or key == "cache_read_tokens") for key in USAGE_KEYS[3:])


def run_cost(driver):
    try:
        cost = Cost(driver)
    except CostFailure as exc:
        observe("init", {"status": "failed", "reason": str(exc)})
        return False
    work = [(scene, cost.review, scene) for scene in ("memory", "skills", "manual")]
    work.append(("maintenance", cost.maintenance, None))
    work += [(case.scene, cost.compression, case) for case in COMPRESSION]
    work.append(("meter", cost.meters, None))
    work.append(("hejo", cost.hejo_workload, None))
    results = []
    for scene, run, argument in work:
        try:
            result = run() if argument is None else run(argument)
            observe(scene + "_result", "observed" if result else "failed")
        except CostUnobserved as exc:
            result = False
            observe(scene + "_result", {"status": "unobserved", "reason": str(exc)})
        except CostFailure as exc:
            result = False
            observe(scene + "_result", {"status": "failed", "reason": str(exc)})
        except Exception:
            result = False
            observe(scene + "_result", {"status": "failed", "reason": "observation_error"})
        results.append(result)
    return all(results)
