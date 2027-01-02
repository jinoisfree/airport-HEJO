"""T12/T13: offline decisions over supplied evidence. No discovery or execution."""
from __future__ import annotations

import re
from collections import Counter
from dataclasses import dataclass
from typing import Iterable


CHECKS = ("base", "vault", "vault-rpc-only", "agent-tools", "bridge-events", "devroom-profile",
          "learning", "skills", "follow-up", "schedule", "secret-rpc-only", "secret")


def _present(value: object) -> bool:
    return isinstance(value, str) and bool(value.strip())


def _known(value: object) -> bool:
    return _present(value) and value.strip().casefold() != "unknown"


@dataclass(frozen=True)
class Version:
    tag: str
    commit: str | None

    def identified(self) -> bool:
        return (_known(self.tag) and isinstance(self.commit, str)
                and re.fullmatch(r"[0-9a-f]{40}", self.commit) is not None)

    def release(self) -> tuple[int, int, int] | None:
        match = re.fullmatch(r"v?(0|[1-9][0-9]*)(?:\.(0|[1-9][0-9]*))?(?:\.(0|[1-9][0-9]*))?", self.tag)
        if match:
            try:
                major, minor, patch = match.groups(default="0")
                return int(major), int(minor), int(patch)
            except ValueError:
                return None
        return None


@dataclass(frozen=True)
class Check:
    name: str
    candidate: Version | None
    ran: bool
    exit_code: int | None
    interrupted: str | None
    availability: str | None = None


@dataclass(frozen=True)
class Summary:
    candidate: Version | None
    rows: tuple[Check, ...]
    completed: bool
    vault_scope: bool
    fixture: str | None = None

    def _outcomes(self) -> dict[str, str]:
        counts = Counter(row.name for row in self.rows)
        outcomes = dict.fromkeys(CHECKS, "missing")
        for row in self.rows:
            if row.name not in CHECKS:
                outcome = "unexpected"
            elif counts[row.name] != 1:
                outcome = "duplicate"
            elif self.candidate is None or not self.candidate.identified() or row.candidate != self.candidate:
                outcome = "unverified-version"
            elif row.interrupted is not None:
                outcome = "interrupted"
            elif row.ran is False and row.exit_code is None and row.availability in ("unsupported", "retired"):
                outcome = row.availability
            elif row.availability is not None:
                outcome = "invalid-evidence"
            elif row.ran is not True:
                outcome = "not-run"
            elif type(row.exit_code) is not int:
                outcome = "missing-result"
            else:
                outcome = "passed" if row.exit_code == 0 else "failed"
            outcomes[row.name] = outcome
        return outcomes

    @property
    def issues(self) -> tuple[str, ...]:
        """Names with missing, repeated or unsuccessful evidence, plus global blockers."""
        issues = []
        if self.candidate is None or not self.candidate.identified():
            issues.append("candidate")
        if self.completed is not True:
            issues.append("completion")
        if self.vault_scope is not True:
            issues.append("vault-scope")
        issues.extend(name for name, outcome in self._outcomes().items() if outcome != "passed")
        return tuple(dict.fromkeys(issues))

    @property
    def passed(self) -> bool:
        return not self.issues


def summarize(rows: Iterable[Check], candidate: Version | None, *, completed: bool, vault_scope: bool,
              fixture: str | None = None) -> Summary:
    """Materialize the ledger once, retaining duplicates and individual failure details."""
    return Summary(candidate, tuple(rows), completed, vault_scope, fixture)


@dataclass(frozen=True)
class CheckComparison:
    name: str
    baseline: str
    candidate: str
    same_fixture: bool


def compare_checks(baseline: Summary, candidate: Summary) -> tuple[CheckComparison, ...]:
    """Put both outcomes for the fixed check list side by side, including missing rows."""
    old = baseline._outcomes()
    new = candidate._outcomes()
    same_fixture = _known(baseline.fixture) and baseline.fixture == candidate.fixture
    return tuple(
        CheckComparison(name, old.get(name, "missing"), new.get(name, "missing"), same_fixture)
        for name in dict.fromkeys((*old, *new)))


@dataclass(frozen=True)
class Method:
    """Caller-supplied semantic descriptions, not inferred from a method name."""
    name: str
    inputs: str | None
    outputs: str | None
    permission: str | None
    effect: str | None

    @property
    def meaning(self) -> tuple[str | None, ...]:
        return self.inputs, self.outputs, self.permission, self.effect


def compare_methods(previous: Method, proposed: Method) -> str:
    for method in (previous, proposed):
        if not _known(method.name) or method.name != method.name.strip() or not all(map(_known, method.meaning)):
            return "hold"
    if previous.meaning != proposed.meaning:
        return "exclude"
    return "unchanged" if previous.name == proposed.name else "duplicate-candidate"


@dataclass(frozen=True)
class Recovery:
    version: Version
    fixture: str
    started: bool
    readable: bool
    duplicates: int | None


SCENARIOS = ("normal", "failure", "recovery")


@dataclass(frozen=True)
class ScenarioResult:
    version: Version
    method: str
    case: str
    fixture: str
    outcome: str | None
    quality: str | None
    permission: str | None
    data: str | None
    met_expectation: bool


@dataclass(frozen=True)
class ScenarioComparison:
    previous: str
    proposed: str
    case: str
    outcome: str
    differences: tuple[str, ...] = ()


def compare_scenarios(previous: tuple[ScenarioResult, ...], proposed: tuple[ScenarioResult, ...], *,
                      baseline: Version, candidate: Version,
                      pairs: tuple[tuple[str, str], ...]) -> tuple[ScenarioComparison, ...]:
    """Compare sanitized observations for exactly the same cases and fixture identifiers."""
    def index(rows: tuple[ScenarioResult, ...]) -> dict[tuple[str, str], list[ScenarioResult]]:
        by_case: dict[tuple[str, str], list[ScenarioResult]] = {}
        for row in rows:
            by_case.setdefault((row.method, row.case), []).append(row)
        return by_case

    old, new = index(previous), index(proposed)
    comparisons = []
    for left, right in pairs:
        for case in SCENARIOS:
            before, after = old.get((left, case), ()), new.get((right, case), ())
            status, differences = "missing", ()
            if len(before) > 1 or len(after) > 1:
                status = "duplicate"
            elif before and after:
                first, second = before[0], after[0]
                fields = ("outcome", "quality", "permission", "data")
                if (not baseline.identified() or not candidate.identified()
                        or first.version != baseline or second.version != candidate):
                    status = "unverified-version"
                elif not _known(first.fixture) or first.fixture != second.fixture:
                    status = "different-fixture"
                elif any(not _known(getattr(row, field)) for row in (first, second) for field in fields):
                    status = "unobserved"
                else:
                    differences = tuple(field for field in fields if getattr(first, field) != getattr(second, field))
                    if first.met_expectation is not True or second.met_expectation is not True:
                        status = "unexpected-outcome"
                    else:
                        status = "different" if differences else "equivalent"
            comparisons.append(ScenarioComparison(left, right, case, status, differences))
    return tuple(comparisons)


@dataclass(frozen=True)
class Recommendation:
    decision: str
    reasons: tuple[str, ...] = ()
    duplicates: tuple[tuple[str, str], ...] = ()
    new_features: tuple[str, ...] = ()
    scenarios: tuple[ScenarioComparison, ...] = ()


def _method_report(previous, proposed, comparisons):
    for methods in (previous, proposed):
        if (not methods or not all(_present(method.name) for method in methods)
                or len({method.name for method in methods}) != len(methods)):
            return ["method-list"], (), (), ()

    originals = {method.name for method in previous}
    candidates = {method.name for method in proposed}
    same_names = originals & candidates
    pairs = {(name, name) for name in same_names}
    confirmed = set()
    claimed_old, claimed_new = same_names.copy(), same_names.copy()
    reasons = []
    if not isinstance(comparisons, tuple):
        reasons.append("method-evidence")
    else:
        for pair in comparisons:
            if (not isinstance(pair, tuple) or len(pair) != 2 or not all(map(_known, pair))
                    or pair[0] not in originals or pair[1] not in candidates or pair in confirmed):
                reasons.append("method-evidence")
                continue
            confirmed.add(pair)
            old, new = pair
            if old != new and (old in claimed_old or new in claimed_new):
                reasons.append("method-evidence")
            pairs.add(pair)
            claimed_old.add(old)
            claimed_new.add(new)

    aliases = []
    unresolved = []
    previous_by_name = {method.name: method for method in previous}
    for old in previous:
        for new in proposed:
            pair = old.name, new.name
            match = compare_methods(old, new)
            if match == "hold":
                reasons.append("method-evidence")
            elif match == "exclude" and pair in pairs:
                reasons.append("method-mismatch")
            elif match == "duplicate-candidate":
                if previous_by_name.get(new.name) != new:
                    aliases.append(pair)
                if old.name not in claimed_old and new.name not in claimed_new:
                    unresolved.append(pair)

    # An unlisted rename is supported only by a unique, unused exact match on both sides.
    old_counts = Counter(old for old, _ in unresolved)
    new_counts = Counter(new for _, new in unresolved)
    for old, new in unresolved:
        if old_counts[old] == new_counts[new] == 1:
            claimed_old.add(old)
        else:
            reasons.append("method-evidence")
    if originals - claimed_old:
        reasons.append("method-missing")
    known_candidates = claimed_new | {name for _, name in aliases}
    new_features = tuple(method.name for method in proposed
                         if _known(method.name) and method.name not in known_candidates)
    observed_pairs = tuple(dict.fromkeys((*sorted(pairs), *aliases)))
    return reasons, tuple(aliases), new_features, observed_pairs


def recommend(*, baseline: Version | None, expected_base: Version, candidate: Version | None,
              checks: Summary | None, boundary: bool, fixture: str, recovery: Recovery | None,
              previous: tuple[Method, ...], proposed: tuple[Method, ...],
              comparisons: tuple[tuple[str, str], ...] | None = None,
              scenarios: tuple[tuple[ScenarioResult, ...], tuple[ScenarioResult, ...]] | None = None,
              baseline_checks: Summary | None = None) -> Recommendation:
    """Compare supplied versions. Same names always correspond.

    Supply (previous name, proposed name) pairs for additional intended matches.
    An explicit empty tuple leaves other names to unique, exact semantic matches.
    A newer candidate requires complete baseline and candidate ledgers for the same
    fixtures and equivalent evidence for every required scenario.
    """
    if baseline is None or not baseline.identified() or baseline != expected_base:
        return Recommendation("hold", ("baseline",))
    if candidate is None or not candidate.identified():
        return Recommendation("hold", ("candidate",))
    if candidate == baseline:
        return Recommendation("unnecessary")
    old_release, new_release = baseline.release(), candidate.release()
    if old_release is None or new_release is None or new_release == old_release or candidate.commit == baseline.commit:
        return Recommendation("hold", ("ambiguous-version",))
    if new_release < old_release:
        return Recommendation("hold", ("older-version",))

    reasons = []
    if boundary is not True:
        reasons.append("boundary")
    if checks is None or checks.candidate != candidate:
        reasons.append("checks")
    else:
        reasons.extend(checks.issues)
    if (baseline_checks is None or baseline_checks.candidate != baseline or not baseline_checks.passed
            or not _known(baseline_checks.fixture)
            or (checks is not None and baseline_checks.fixture != checks.fixture)):
        reasons.append("baseline-checks")
    if (recovery is None or recovery.version != baseline or not _known(fixture)
            or recovery.fixture != fixture or recovery.started is not True or recovery.readable is not True
            or type(recovery.duplicates) is not int or recovery.duplicates != 0):
        reasons.append("recovery")

    method_reasons, duplicates, new_features, pairs = _method_report(previous, proposed, comparisons)
    reasons.extend(method_reasons)
    scenario_rows = ()
    if (isinstance(scenarios, tuple) and len(scenarios) == 2
            and all(isinstance(side, tuple) and all(isinstance(row, ScenarioResult) for row in side)
                    for side in scenarios)):
        scenario_rows = compare_scenarios(*scenarios, baseline=baseline, candidate=candidate, pairs=pairs)
    if not scenario_rows or any(row.outcome != "equivalent" for row in scenario_rows):
        reasons.append("scenario-evidence")
    return Recommendation("hold" if reasons else "review", tuple(dict.fromkeys(reasons)), duplicates,
                          new_features, scenario_rows)
