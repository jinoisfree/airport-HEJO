"""Compare synthetic rehearsal inputs and report readiness for the offline check."""

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Literal


STAGES = ("build", "review", "close")
REQUIRED_OUTCOMES = {"build": "done", "review": "pass"}
REQUIRED_CONTROLS = {"approval", "stop", "question"}


@dataclass(frozen=True)
class Observation:
    """Supply identities and state from a source separate from the plan."""

    identity: Mapping[str, str]
    generation: str | None
    controls: dict[str, bool | None]
    waiting_instruction: bool | None
    predecessor: tuple[str, str] | None  # Source request ID and artifact digest.


@dataclass(frozen=True)
class CompletionBinding:
    """Independent completion provenance for both sides of a planned handoff."""

    predecessor: tuple[str, str]  # Source request ID and artifact digest.
    source_generation: str
    successor_request_id: str
    successor_generation: str


@dataclass(frozen=True)
class RehearsalResult:
    state: Literal["checked", "held", "resume"]
    reason: str | None = None
    stage: str | None = None


@dataclass(frozen=True)
class OwnClaim:
    """Witness from the fixture's successful claim in this still-unsent attempt."""

    key: str
    at_ns: int


class _Hold(Exception):
    def __init__(self, reason, stage=None):
        self.result = RehearsalResult("held", reason, stage)


def _plan_chain(runner, load_plans):
    try:
        plans = load_plans()
    except (runner.Blocked, OSError, ValueError, TypeError) as exc:
        raise _Hold("plan_check") from exc
    if len(plans) != 1:
        raise _Hold("stage_chain")

    plan = plans[0]
    chain = []
    for stage in STAGES:
        if plan["stage"] != stage:
            raise _Hold("stage_chain", stage)
        chain.append(plan)
        routes = plan.get("routes", {})
        outcome = REQUIRED_OUTCOMES.get(stage)
        if routes.keys() != ({outcome} if outcome else set()):
            raise _Hold("stage_chain", stage)
        if outcome:
            plan = routes[outcome]
    return chain


def _check_observation(runner, plan, observed, generation):
    stage = plan["stage"]
    if not isinstance(observed, Observation):
        raise _Hold("stage_evidence", stage)
    if observed.identity != {key: plan[key] for key in runner.IDENTITY}:
        raise _Hold("identity", stage)
    if not runner.text(generation) or observed.generation != generation:
        raise _Hold("generation", stage)
    try:
        runner.clear(observed.controls)
    except runner.Blocked as exc:
        raise _Hold("control", stage) from exc
    if not REQUIRED_CONTROLS <= observed.controls.keys() <= runner.CONTROLS:
        raise _Hold("control", stage)
    if observed.waiting_instruction is not False:
        raise _Hold("waiting_instruction", stage)


def _check_prefix(runner, chain, read_result, generations, observations, bindings):
    if not isinstance(observations, Mapping) or not isinstance(generations, Mapping):
        raise _Hold("stage_evidence")
    for plan in chain:
        stage = plan["stage"]
        _check_observation(runner, plan, observations.get(stage), generations.get(stage))

    if observations[STAGES[0]].predecessor is not None:
        raise _Hold("predecessor", STAGES[0])
    completions = []
    for source, target in zip(chain, chain[1:]):
        stage, successor = source["stage"], target["stage"]
        try:
            completed = read_result(source)
        except (runner.Blocked, OSError, ValueError, TypeError) as exc:
            raise _Hold("result_check", stage) from exc
        if completed["outcome"] != REQUIRED_OUTCOMES[stage]:
            raise _Hold("result_route", stage)
        predecessor = (completed["request_id"], completed["digest"])
        if observations[successor].predecessor != predecessor:
            raise _Hold("predecessor", successor)
        binding = bindings.get(successor) if isinstance(bindings, Mapping) else None
        if (not isinstance(binding, CompletionBinding) or binding.predecessor != predecessor
                or binding.source_generation != generations[stage]
                or binding.successor_request_id != target["request_id"]
                or binding.successor_generation != generations[successor]):
            raise _Hold("generation_binding", successor)
        completions.append(completed)
    return completions


def check(runner, *, load_plans, read_result,
          planned_generations: Mapping[str, str],
          observations: Mapping[str, Observation],
          completion_bindings: Mapping[str, CompletionBinding]) -> RehearsalResult:
    """Use HJ108 runner.approved and runner.evidence through synthetic readers.

    The offline caller binds load_plans to approved with the pinned fixture,
    and read_result to evidence with a separately supplied completion event.
    Supply completion_bindings by successor stage from independent completion
    provenance captured for the handoff. Current registration is a comparison
    input only.
    A checked result applies only to these rehearsal inputs.
    """
    try:
        chain = _plan_chain(runner, load_plans)
        if (not isinstance(observations, Mapping) or not isinstance(planned_generations, Mapping)
                or observations.keys() != set(STAGES) or planned_generations.keys() != set(STAGES)):
            raise _Hold("stage_evidence")
        _check_prefix(runner, chain, read_result, planned_generations, observations, completion_bindings)
    except _Hold as exc:
        return exc.result
    return RehearsalResult("checked")


def _ledger_row(read_row, key, stage):
    try:
        row = read_row(key)
    except (OSError, ValueError, TypeError, KeyError) as exc:
        raise _Hold("ledger_read", stage) from exc
    if row is not None and (not isinstance(row, Mapping) or row.get("key") != key
                            or not isinstance(row.get("detail"), Mapping)):
        raise _Hold("ledger_row", stage)
    return row


def _ledger_binding(runner, target, previous):
    binding = dict(plan_sha256=runner.fingerprint(target))
    if previous is not None:
        binding.update(source_sha256=runner.fingerprint(previous), digest=previous["digest"])
    return binding


def _matches_binding(row, binding):
    return row is not None and all(row["detail"].get(key) == value for key, value in binding.items())


def check_step(runner, *, stage, phase, load_plans, read_result, decide, read_row,
               planned_generations: Mapping[str, str], observations: Mapping[str, Observation],
               completion_bindings: Mapping[str, CompletionBinding],
               own_claim: OwnClaim | None = None) -> RehearsalResult:
    """Compare a fresh synthetic snapshot at the runner's claim or send boundary.

    Each call rechecks the approved chain and the independent prefix for this
    stage. The fixture supplies core.decide and current ledger.get observations.
    Only the fixture that just won claim() can supply own_claim before its first
    send attempt. A ledger read or a restarted invocation supplies no witness.
    Results are rehearsal observations. The HJ108 runner owns all transitions.
    """
    try:
        chain = _plan_chain(runner, load_plans)
        if stage not in STAGES or phase not in ("before_claim", "before_send"):
            raise _Hold("step")
        prefix = chain[:STAGES.index(stage) + 1]
        completions = _check_prefix(
            runner, prefix, read_result, planned_generations, observations, completion_bindings,
        )
        key = "initial:" + runner.fingerprint(
            [prefix[0][field] for field in ("task", "lane", "revision")],
        )
        previous = None
        for source, target, completed in zip(prefix, prefix[1:], completions):
            source_stage = source["stage"]
            row = _ledger_row(read_row, key, source_stage)
            saved = _ledger_row(read_row, "result:" + key, source_stage)
            source_binding = _ledger_binding(runner, source, previous)
            request = completed["request_id"]
            if (not _matches_binding(row, source_binding) or row.get("state") != "started"
                    or row["detail"].get("request_id") != request
                    or saved is None or saved.get("state") != "started"
                    or saved["detail"].get("request_id") != request
                    or saved["detail"].get("event") != completed):
                raise _Hold("completion_ledger", source_stage)
            selection = decide(source, completed)
            if (not isinstance(selection, dict) or not runner.text(selection.get("key"))
                    or selection != dict(target, key=selection["key"])):
                raise _Hold("result_route", source_stage)
            key, previous = selection["key"], completed

        target = prefix[-1]
        row = _ledger_row(read_row, key, stage)
        saved = _ledger_row(read_row, "result:" + key, stage)
        if phase == "before_claim":
            if row is None and saved is None:
                return RehearsalResult("checked", stage=stage)
            if (row is not None and row.get("state") in ("accepted", "started")
                    and _matches_binding(row, _ledger_binding(runner, target, previous))
                    and runner.text(row["detail"].get("request_id"))):
                return RehearsalResult("resume", stage=stage)
        elif (row is not None and row.get("state") == "claimed"
              and row["detail"] == runner.dispatch_intent(target, previous)
              and saved is None and not target.get("assigned") and isinstance(own_claim, OwnClaim)
              and own_claim.key == key and type(own_claim.at_ns) is int and own_claim.at_ns > 0
              and row.get("at_ns") == own_claim.at_ns):
            return RehearsalResult("checked", stage=stage)
        return RehearsalResult("held", "reservation", stage)
    except _Hold as exc:
        return exc.result
