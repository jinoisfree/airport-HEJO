"""Bounded runner for isolated direct handoff with an injected recipient."""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
import time
from datetime import date
from pathlib import Path
from uuid import uuid4

if __package__:
    from .paseo_evidence import PaseoEvidenceError, assess_runner_start, runner_receipt, runner_start
else:
    from paseo_evidence import PaseoEvidenceError, assess_runner_start, runner_receipt, runner_start


IDENTITY = ("task", "lane", "stage", "revision", "agent", "workspace", "cwd", "request_id")
CONTROLS = {"blocked", "approval", "question", "stop", "transfer", "end", "cancelled",
            "paused", "closed", "needs_input", "requires_approval", "handoff", "stopped",
            "terminate", "ended", "cancel"}
FIELDS = set(IDENTITY) | CONTROLS | {"enabled", "routes", "prompt", "result_path",
                                     "artifact_path", "assigned", "previous_request_id",
                                     "previous_snapshot_sha256", "origin"}
OUTCOMES = {"done", "pass", "fail"}
MAX_STEPS = 64
MAX_JSON = 1024 * 1024
DEFAULT_ROUNDS = 120
DEFAULT_TIMEOUT = 3
_ACCEPTANCE_GRACE = 0.25
_OBSERVATION_REVISION = "synthetic-observation-v1"
_OBSERVATION_VALUES = ("turn_id", "epoch", "command_at")
_COMMAND_TIMESTAMP = re.compile(
    r"(?P<day>[0-9]{4}(?P<dsep>-?)[0-9]{2}(?P=dsep)[0-9]{2})T"
    r"(?:[01][0-9]|2[0-3])(?:(?P<tsep>:?)[0-5][0-9](?:(?P=tsep)[0-5][0-9])?)?"
    r"(?:[.,][0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3])(?::?[0-5][0-9])?)"
)


class Blocked(Exception):
    """A stable reason code, safe to include in the local report."""


class _BeforeSendBlocked(Blocked):
    """A local reservation check failed before the synthetic effect."""


def require(condition, reason):
    if not condition:
        raise Blocked(reason)


def clear(obj):
    require(isinstance(obj, dict) and obj.get("enabled", True) is True
            and all(obj.get(k, False) is False for k in CONTROLS),
            "control")


def text(value):
    return isinstance(value, str) and bool(value.strip()) and "\x00" not in value


def _valid_observation(value):
    # Use the same exact shape and calendar timestamp grammar as read-bound-20.
    if (not isinstance(value, dict) or value.keys() != {"version", *_OBSERVATION_VALUES}
            or type(value["version"]) is not int or value["version"] != 1
            or not text(value["turn_id"]) or type(value["epoch"]) is not int or value["epoch"] < 0):
        return False
    stamp = value["command_at"]
    match = _COMMAND_TIMESTAMP.fullmatch(stamp) if isinstance(stamp, str) else None
    if match is None:
        return False
    day = match.group("day").replace("-", "")
    try:
        date(int(day[:4]), int(day[4:6]), int(day[6:]))
    except ValueError:
        return False
    return True


def unique(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs), "duplicate_field")
    return obj


def fingerprint(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def dispatch_intent(plan, source):
    if "origin" not in plan:
        return {}
    predecessor = [source["request_id"], source["digest"]] if source else None
    effect = fingerprint([plan["task"], plan["lane"], plan["agent"], plan["origin"], predecessor])
    return dict(request_id=plan["request_id"], effect=effect)


def read_file(path, *, artifact=False):
    """Only regular, single-link files in the trusted directory tree."""
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
        before = os.fstat(f.fileno())
        require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1, "file_type")
        if artifact:
            digest = hashlib.sha256()
            remaining = before.st_size
            while remaining:
                chunk = f.read(min(65536, remaining))
                require(chunk, "file_changed")
                digest.update(chunk)
                remaining -= len(chunk)
            value = digest.hexdigest()
        else:
            value = f.read(MAX_JSON + 1)
            require(len(value) <= MAX_JSON, "oversize")
        after = path.lstat()
        require(os.path.samestat(before, after) and before.st_ctime_ns == after.st_ctime_ns,
                "file_changed")
        return value


def directory(path):
    require(path.is_absolute() and path.resolve(strict=True) == path and path.is_dir(),
            "directory")


def approved(root, pin):
    directory(root)
    raw = read_file(root / "plan.json")
    require(hashlib.sha256(raw).hexdigest() == pin, "plan_changed")
    doc = json.loads(raw.decode(), object_pairs_hook=unique)
    clear(doc)
    require(doc.get("enabled") is True and not doc.keys() - CONTROLS - {"plans", "enabled"},
            "inactive")
    plans = doc.get("plans")
    require(isinstance(plans, list) and 0 < len(plans) <= MAX_STEPS, "plans")
    directory(root / "evidence")
    paths, requests, scopes, owners = set(), set(), set(), {}

    def check(plan, parent, stages):
        clear(plan)
        require(plan.get("enabled") is True and plan.keys() <= FIELDS, "inactive")
        require(all(text(plan.get(k)) for k in (*IDENTITY, "prompt", "result_path",
                                                "artifact_path")), "identity")
        if "origin" in plan:
            origin = plan["origin"]
            require(isinstance(origin, dict) and origin.keys() == {"server_id", "session_id", "generation"}
                    and all(text(v) for v in origin.values()) and not plan.get("assigned"),
                    "origin_scope")
        require(plan["stage"] not in stages and plan["request_id"] not in requests
                and len(requests) < MAX_STEPS, "duplicate_or_limit")
        requests.add(plan["request_id"])
        scope = plan["task"], plan["lane"]
        require(owners.setdefault(plan["agent"], scope) == scope, "agent_conflict")
        if "previous_request_id" in plan:
            require(text(plan["previous_request_id"]) and
                    plan["previous_request_id"] != plan["request_id"], "previous_request")
        if "previous_snapshot_sha256" in plan:
            digest = plan["previous_snapshot_sha256"]
            require("previous_request_id" in plan and "assigned" not in plan
                    and isinstance(digest, str) and re.fullmatch(r"[0-9a-f]{64}", digest),
                    "previous_snapshot")
        if parent:
            require(all(plan[k] == parent[k] for k in ("task", "lane", "revision"))
                    and plan["agent"] != parent["agent"] and "assigned" not in plan, "scope")
            require(("origin" in plan) == ("origin" in parent)
                    and ("origin" not in plan
                         or plan["origin"]["server_id"] == parent["origin"]["server_id"]),
                    "origin_scope")
        else:
            require(scope not in scopes and type(plan.get("assigned", False)) is bool, "scope")
            scopes.add(scope)
        directory(Path(plan["cwd"]))
        for kind in ("result_path", "artifact_path"):
            path = Path(plan[kind])
            require(path.parent == root / "evidence" and path.name != ".."
                    and path not in paths and not path.is_symlink(), "evidence_path")
            paths.add(path)
        routes = plan.get("routes", {})
        require(isinstance(routes, dict) and routes.keys() <= OUTCOMES, "routes")
        for child in routes.values():
            check(child, plan, stages | {plan["stage"]})

    for plan in plans:
        check(plan, None, set())
    return plans


def evidence(plan, event):
    """No file contents can authorize a delivery without the bridge observation."""
    clear(event)
    require(event.get("verified") is True, "unverified")
    result = json.loads(read_file(Path(plan["result_path"])).decode(), object_pairs_hook=unique)
    clear(result)
    require(result.keys() <= set(IDENTITY) | CONTROLS | {"finished", "outcome", "verified", "digest"},
            "result_fields")
    for item in (event, result):
        require(all(item.get(k) == plan[k] for k in IDENTITY)
                and item.get("finished") is True and item.get("blocked") is False
                and item.get("verified", True) is True and item.get("outcome") in OUTCOMES,
                "result")
    require(result["outcome"] == event["outcome"] and
            result.get("digest") == event.get("digest") ==
            read_file(Path(plan["artifact_path"]), artifact=True), "digest")
    return {k: event[k] for k in (*IDENTITY, "finished", "blocked", "verified", "outcome", "digest")}


class _RunTrace:
    """Opt-in local observations for synthetic tests.

    A send attempt records reaching the bridge call boundary. A receipt or
    start observation records what the bridge reported. Reused observations
    describe stored state. A trace without a continuous run_begin to run_return
    sequence, or with any trace_lost marker, is incomplete. Even a complete
    trace is not evidence of actual delivery or execution.
    """

    def __init__(self, records, mode, pin):
        self.records = records
        self.run_id, self.mode, self.pin = uuid4().hex, mode, pin
        self.seq = 0
        self.lost = False

    @staticmethod
    def identifier(value, pattern=r"[A-Za-z0-9_.:-]{1,128}"):
        return value if type(value) is str and re.fullmatch(pattern, value) else None

    def observe(self, event, plan=None, key=None, response_id=None):
        if self.lost:
            return
        try:
            self.emit(event, plan, key, response_id)
        except Exception:
            self.lost = True
            # Best effort. If even this marker is lost, no run_return is emitted.
            try:
                self.emit("trace_lost")
            except Exception:
                pass

    def emit(self, event, plan=None, key=None, response_id=None):
        self.seq += 1
        record = dict(run_id=self.run_id, mode=self.mode, plan_sha256=self.pin,
                      seq=self.seq, at_ns=time.time_ns(), event=event)
        if plan is not None:
            # Allow only bounded identifiers, never arbitrary payload or exception text.
            request = self.identifier(plan["request_id"], r"[A-Za-z0-9_.:-]{1,512}")
            record.update(
                task=self.identifier(plan["task"]), lane=self.identifier(plan["lane"]),
                stage=self.identifier(plan["stage"]),
                key=self.identifier(key, r"(?:initial:)?[0-9a-f]{64}"), request_id=request,
            )
            if event in ("acceptance_observed", "receipt_unknown", "receipt_unsent"):
                response = self.identifier(response_id, r"[A-Za-z0-9_.:-]{1,512}")
                record.update(planned_request_id=request, response_request_id=response,
                              request_id=response if event == "acceptance_observed" else None)
        self.records.append(record)


class _Lane:
    def __init__(self, runner, trace):
        self.root, self.pin = runner.root, runner.pin
        self.ledger, self.bridge, self.decide = runner.ledger, runner.bridge_factory(), runner.decide
        self.trace = trace
        self.observed_turns = {}
        self.unbound_v1_results = set()
        self.live_observations = {}
        self.started_observations = {}
        self.native_observations = {}

    def note(self, event, key, plan, response_id=None):
        if self.trace is not None:
            self.trace.observe(event, plan, key, response_id)

    def current(self):
        directory(self.root)
        directory(self.root / "evidence")
        require(hashlib.sha256(read_file(self.root / "plan.json")).hexdigest() == self.pin,
                "plan_changed")

    def snapshot(self, plan, *, sending=False, finished=False):
        self.current()
        directory(Path(plan["cwd"]))
        snap = self.bridge.snapshot(plan)
        clear(snap)
        require(snap.get("matched") is True and snap.get("blocked") is False
                and type(snap.get("idle")) is bool, "snapshot")
        require(all(snap.get(k, plan[k]) == plan[k] for k in IDENTITY[:-1]), "mismatch")
        if "origin" in plan:
            require(all(snap.get(name) == value for name, value in plan["origin"].items()),
                    "origin_scope")
            stored = self.native_observations.get(self.turn_identity(plan))
            if stored is not None:
                require(all(snap.get(name) == stored[name] for name in
                            ("epoch", "request_id", "turn_id", "command_at", "source_entry")),
                        "native_turn_changed")
        if sending:
            require(snap.get("request_id") != plan["request_id"], "already_assigned")
        elif plan["revision"] == _OBSERVATION_REVISION:
            self.check_observation(plan, snap)
        else:
            self.check_observed_turn(plan, snap)
        if finished:
            require(snap["idle"] and snap.get("request_id", plan["request_id"]) == plan["request_id"]
                    and snap.get("finished", True) is True, "source_changed")
        return snap

    @staticmethod
    def turn_identity(plan):
        return tuple(plan[name] for name in IDENTITY)

    def check_observed_turn(self, plan, snapshot):
        identity = self.turn_identity(plan)
        request, turn = snapshot.get("request_id"), snapshot.get("turn_id")
        if identity in self.observed_turns:
            require(request == plan["request_id"], "request_changed")
            previous = self.observed_turns[identity]
            require(previous is None or turn == previous, "turn_changed")
        if request == plan["request_id"]:
            require(turn is None or text(turn), "turn_changed")
            self.observed_turns[identity] = turn

    def v1_turn_detail(self, plan):
        if plan["revision"] == "v1":
            turn = self.observed_turns.get(self.turn_identity(plan))
            if turn is not None:
                return {"v1_turn_id": turn}
        return {}

    @staticmethod
    def saved_v1_turn(plan, record):
        detail = record["detail"]
        if "v1_turn_id" not in detail:
            return None
        turn = detail["v1_turn_id"]
        require(text(turn) and detail.get("request_id") == plan["request_id"], "v1_turn_invalid")
        return turn

    def restore_v1_turn(self, plan, row, saved):
        identity = self.turn_identity(plan)
        started = self.saved_v1_turn(plan, row)
        if saved is None:
            require(started is not None, "v1_turn_unavailable")
            turn = started
        else:
            if saved["state"] != "started":
                return  # The existing proof check rejects a partial reservation.
            turn = self.saved_v1_turn(plan, saved)
            require(started is None or started == turn, "v1_turn_conflict")
        if turn is None:
            # Old completed rows can be read, but cannot authorize a fresh send.
            self.unbound_v1_results.add(identity)
        else:
            self.observed_turns[identity] = turn

    def check_observation(self, plan, snapshot):
        request = plan["request_id"]
        prior = self.started_observations.get(request, self.live_observations.get(request))
        if snapshot.get("request_id") != request:
            require(prior is None, "request_changed")
            return
        observation = dict(version=1, **{field: snapshot.get(field) for field in _OBSERVATION_VALUES})
        require(_valid_observation(observation), "observation_invalid")
        require(prior is None or observation == prior, "observation_changed")
        self.live_observations[request] = observation

    def restore_start_observation(self, plan, row):
        observation = row["detail"].get("observation")
        if not _valid_observation(observation):
            return
        request = plan["request_id"]
        prior = self.live_observations.get(request)
        require(prior is None or observation == prior, "observation_changed")
        self.started_observations[request] = dict(observation)

    def require_start_observation(self, plan):
        if plan["revision"] == _OBSERVATION_REVISION:
            require(plan["request_id"] in self.started_observations, "started_observation_unavailable")

    def require_source_observation(self, plan):
        self.require_start_observation(plan)
        if plan["revision"] == "v1":
            require(self.turn_identity(plan) not in self.unbound_v1_results, "v1_turn_unavailable")

    def verify_previous(self, target, previous, timeout):
        require("previous_snapshot_sha256" not in target, "previous_snapshot_conflict")
        plan, saved = previous
        require(all(target[k] == plan[k] for k in
                    ("task", "lane", "revision", "agent", "workspace", "cwd")), "reuse_scope")
        request_id = plan["request_id"]
        require(target.get("previous_request_id", request_id) == request_id,
                "previous_request_conflict")
        self.require_source_observation(plan)
        snap = self.snapshot(plan, finished=True)
        require(snap.get("request_id") == request_id and snap.get("finished") is True,
                "reuse_history")
        live = self.bridge.wait(plan, timeout)
        require(live is not None and evidence(plan, live) == saved, "reuse_evidence")
        self.snapshot(plan, finished=True)
        self.current()
        # The bridge has verified the exact prior turn. Require that observation
        # at send time even when the approval also supplies a matching ID hint.
        delivery = dict(target)
        delivery.pop("previous_request_id", None)
        return delivery

    def dispatch(self, key, target, binding, source, previous, timeout):
        """The only send site. A crash after claim also consumes the reservation."""
        proof_key = "result:" + key
        require(self.ledger.get(proof_key) is None, "orphan_result")
        if source:
            self.require_source_observation(source[0])
        delivery = self.verify_previous(target, previous, timeout) if previous else target
        if not target.get("assigned") and not self.snapshot(delivery, sending=True)["idle"]:
            return False
        self.current()
        intent = dispatch_intent(target, source[1] if source else None)
        if intent:
            claimed = self.ledger.claim(key, independent_ready=source is None, intent=intent)
        else:
            claimed = self.ledger.claim(key)
        require(claimed is True, "reserved")
        reservation = self.ledger.get(key)
        require(reservation is not None and reservation["state"] == "claimed"
                and reservation["detail"] == intent, "reservation_changed")
        self.note("reservation_created", key, target)

        def verify_reservation():
            try:
                self.current()
                require(self.ledger.get(proof_key) is None, "orphan_result")
                require(self.ledger.get(key) == reservation, "reservation_changed")
            except Exception as exc:
                reason = str(exc) if isinstance(exc, Blocked) else type(exc).__name__
                raise _BeforeSendBlocked(reason) from exc

        def block_reservation():
            if self.ledger.get(key) == reservation:
                self.ledger.mark(key, "blocked", binding)
            self.note("pre_send_blocked", key, target)

        if target.get("assigned"):
            receipt = dict(state="accepted", request_id=target["request_id"])
        else:
            try:
                require(self.snapshot(delivery, sending=True)["idle"], "busy")
                if source:
                    plan, event = source
                    self.snapshot(plan, finished=True)
                    require(self.bridge.started(plan) is True, "source_changed")
                    evidence(plan, event)
                    self.snapshot(plan, finished=True)
                if previous and (target["revision"] == _OBSERVATION_REVISION
                                 or self.v1_turn_detail(previous[0])):
                    self.snapshot(previous[0], finished=True)
                self.note("send_attempt", key, target)
                verify_reservation()
            except Exception:
                block_reservation()
                raise
            try:
                if intent:
                    receipt = self.bridge.send(delivery, verify_reservation=verify_reservation)
                else:
                    receipt = self.bridge.send(delivery)
            except _BeforeSendBlocked:
                block_reservation()
                raise
            except Exception as exc:
                self.ledger.mark(key, "unknown", binding)
                self.note("receipt_unknown", key, target)
                raise Blocked("send_unknown") from exc
        state = receipt.get("state") if isinstance(receipt, dict) else None
        if state == "accepted" and text(receipt.get("request_id")):
            try:
                clear(receipt)
                if "origin" in target:
                    require(receipt["request_id"] == target["request_id"], "receipt_request")
                    binding = dict(binding, native_receipt=runner_receipt(target, receipt.get("native_receipt")))
            except (Blocked, PaseoEvidenceError):
                request_id = intent.get("request_id", receipt["request_id"])
                self.ledger.mark(key, "unknown", dict(binding, request_id=request_id))
                self.note("receipt_unknown", key, target, receipt["request_id"])
                raise
            self.ledger.mark(key, state, dict(binding, request_id=receipt["request_id"]))
            if target.get("assigned"):
                self.note("assignment_observed", key, target)
            else:
                self.note("acceptance_observed", key, target, receipt["request_id"])
            return True
        state = "unsent" if state == "unsent" else "unknown"
        response_id = receipt.get("request_id") if isinstance(receipt, dict) else None
        if intent:
            response_id = intent["request_id"]
        if text(response_id):
            binding = dict(binding, request_id=response_id)
        self.ledger.mark(key, state, binding)
        self.note("receipt_unsent" if state == "unsent" else "receipt_unknown", key, target,
                  response_id)
        raise Blocked("send_" + state)

    @staticmethod
    def started_detail(key, row):
        if not isinstance(row, dict) or row.get("state") != "started" or row.get("key", key) != key:
            return None
        stored = row.get("detail")
        if not isinstance(stored, dict) or not _valid_observation(stored.get("observation")):
            return None
        first_ns = stored.get("started_ns")
        return stored if type(first_ns) is int and first_ns > 0 else None

    def reuse_start(self, key, plan, row):
        self.restore_start_observation(plan, row)
        self.snapshot(plan)
        require(self.bridge.started(plan) is True, "start_mismatch")
        self.snapshot(plan)
        self.note("start_reused", key, plan)
        return row

    def record_start(self, key, plan, detail, strict):
        attributed = strict and self.trace is not None
        if attributed:
            mark = getattr(self.ledger, "_mark_once", None)
            require(callable(mark), "start_ownership_unavailable")
        else:
            mark = self.ledger.mark
        try:
            inserted = mark(key, "started", detail)
        except ValueError as conflict:
            # The pinned Ledger has no separate exception type for a stale
            # started write. Match its exact transition error, then verify the row.
            if (not strict or type(conflict) is not ValueError
                    or conflict.args != ("invalid transition started -> started",)):
                raise
            row = self.ledger.get(key)
            stored = self.started_detail(key, row)
            if (stored is None or stored["started_ns"] == detail["started_ns"]
                    or stored != dict(detail, started_ns=stored["started_ns"])):
                raise
            return self.reuse_start(key, plan, row)
        if attributed:
            require(type(inserted) is bool, "start_ownership_unavailable")
        row = self.ledger.get(key)
        if attributed:
            require(self.started_detail(key, row) == detail, "started_row_mismatch")
            if inserted is False:
                return self.reuse_start(key, plan, row)
        if strict:
            self.restore_start_observation(plan, row)
            self.require_start_observation(plan)
        self.note("start_observed", key, plan)
        return row

    def observe(self, key, row, plan, report, timeout, source, fresh):
        # A separate immutable observation lets us resume after an earlier
        # agent has moved on. Never infer a finished turn from a file alone.
        proof = "result:" + key
        saved = self.ledger.get(proof)
        reused = saved is not None
        strict = plan["revision"] == _OBSERVATION_REVISION
        native = "origin" in plan
        if row["state"] == "started":
            if native:
                state = assess_runner_start(self.ledger, plan, row)
                require(state == "started", state)
                self.native_observations[self.turn_identity(plan)] = row["detail"]["native_start"]
            if strict:
                self.restore_start_observation(plan, row)
            elif plan["revision"] == "v1":
                self.restore_v1_turn(plan, row, saved)
            self.note("start_reused", key, plan)
        if not reused:
            if source:
                self.require_start_observation(source[0])
            if strict:
                if row["state"] == "started":
                    self.require_start_observation(plan)
                else:
                    require("observation" not in row["detail"], "unexpected_observation")
            wait_budget = timeout
            if fresh and row["state"] == "accepted" and timeout:
                # A receipt can precede the timeline. Never retry a failed probe.
                start = time.monotonic()
                time.sleep(min(_ACCEPTANCE_GRACE, timeout / 2))
                wait_budget -= time.monotonic() - start
                self.current()
                require(self.ledger.get(key) == row and self.ledger.get(proof) is None,
                        "reservation_changed")
                require(0 < wait_budget <= timeout, "start_timeout")
            while True:  # Each pending observation yields to the bounded scheduler.
                before = self.snapshot(plan)
                require(before.get("request_id") == plan["request_id"], "start_mismatch")
                started = self.bridge.started(plan)
                if started is not True:
                    # Only a clean, idle receipt can still be awaiting its first start.
                    require(started is False and row["state"] == "accepted" and before["idle"]
                            and before.get("executed", False) is False
                            and before.get("finished", False) is False, "start_mismatch")
                snap = self.snapshot(plan)
                require(snap.get("request_id") == plan["request_id"], "start_mismatch")
                if not started:
                    wait_budget = timeout
                    yield "awaiting_start"
                    continue
                if row["state"] == "accepted":
                    detail = dict(row["detail"], started_ns=time.time_ns(),
                                  **self.v1_turn_detail(plan))
                    if strict:
                        detail["observation"] = dict(self.live_observations[plan["request_id"]])
                    if native:
                        observation = runner_start(plan, row["detail"].get("native_receipt"), snap)
                        detail.update(native_start=observation, v1_turn_id=observation["turn_id"])
                    row = self.record_start(key, plan, detail, strict)
                    if native:
                        state = assess_runner_start(self.ledger, plan, row)
                        require(state == "started", state)
                        self.native_observations[self.turn_identity(plan)] = observation
                report.update(started=True)
                event = self.bridge.wait(plan, wait_budget)
                wait_budget = timeout
                if event is None:
                    self.snapshot(plan)
                    yield "waiting"
                    continue
                self.snapshot(plan, finished=True)
                try:
                    event = evidence(plan, event)
                except FileNotFoundError:
                    yield "awaiting_files"
                    continue
                break
            self.snapshot(plan, finished=True)
            self.current()
            saved = self.ledger.complete(key, row, dict(
                request_id=plan["request_id"], event=event, **self.v1_turn_detail(plan),
            ))
        require(row["state"] == saved["state"] == "started" and
                saved["detail"]["request_id"] == plan["request_id"], "incomplete_proof")
        event = saved["detail"]["event"]
        self.note("completion_reused" if reused else "completion_observed", key, plan)
        report.update(started=True)
        report["steps"].append(dict(stage=plan["stage"], key=key, request_id=plan["request_id"],
                                    digest=event["digest"], outcome=event["outcome"],
                                    started_ns=row["detail"]["started_ns"],
                                    at_ns=saved["detail"]["at_ns"]))
        return event

    def drive(self, target, mode, report, timeout):
        key = "initial:" + fingerprint([target[k] for k in ("task", "lane", "revision")])
        source = None
        source_key = None
        completed = {}
        for _ in range(MAX_STEPS):
            self.current()
            report.pop("request_id", None)
            report.update(stage=target["stage"], key=key, started=False)
            binding = dict(plan_sha256=fingerprint(target))
            if source:
                binding.update(source_sha256=fingerprint(source[1]), digest=source[1]["digest"])
                if "origin" in target:
                    binding["source_key"] = source_key
            row = self.ledger.get(key)
            reused = row is not None
            if not reused:
                require(source or mode == "primary" or target.get("assigned"), "unregistered")
                previous = completed.get(target["agent"])
                while not self.dispatch(key, target, binding, source, previous, timeout):
                    yield "busy"
                row = self.ledger.get(key)
            require(row["state"] in ("accepted", "started"), "unresolved_" + row["state"])
            detail = row["detail"]
            require(all(detail.get(k) == v for k, v in binding.items())
                    and text(detail.get("request_id")), "reservation_mismatch")
            plan = dict(target, request_id=detail["request_id"])
            # The ready history binds preflight and send only, never the new turn.
            plan.pop("previous_snapshot_sha256", None)
            require(not any(step["request_id"] == plan["request_id"] for step in report["steps"]),
                    "request_reused")
            if reused:
                self.note("reservation_reused", key, plan)
            report.update(request_id=plan["request_id"])
            event = yield from self.observe(key, row, plan, report, timeout, source,
                                            fresh=not reused and not target.get("assigned"))
            self.current()
            completed[plan["agent"]] = plan, event
            if not plan.get("routes"):
                report.update(state="failed" if event["outcome"] == "fail" else "finished")
                return
            selection = self.decide(plan, event)
            fixed = plan["routes"].get(event["outcome"])
            require(isinstance(selection, dict) and text(selection.get("key"))
                    and fixed is not None and selection == dict(fixed, key=selection["key"]),
                    "route")
            source, source_key = (plan, event), key
            target, key = fixed, selection["key"]
        raise Blocked("step_limit")


class Runner:
    def __init__(self, root, pin, ledger, bridge_factory, decide):
        self.root, self.pin = Path(root), pin
        self.ledger, self.bridge_factory, self.decide = ledger, bridge_factory, decide

    def run(self, mode="primary", *, rounds=DEFAULT_ROUNDS, timeout=DEFAULT_TIMEOUT,
            trace_records=None):
        require(mode in ("primary", "secondary") and type(rounds) is int and 1 <= rounds <= 256
                and type(timeout) in (int, float) and 0 <= timeout <= 30, "bounds")
        plans = approved(self.root, self.pin)
        trace = _RunTrace(trace_records, mode, self.pin) if trace_records is not None else None
        if trace is not None:
            trace.observe("run_begin")
        reports, active = [], []
        for plan in plans:
            report = {k: plan[k] for k in ("task", "lane", "revision")}
            report["steps"] = []
            reports.append(report)
            active.append((report, _Lane(self, trace).drive(plan, mode, report, timeout)))
        for turn in range(rounds):
            start = time.monotonic()
            pending = []
            for report, lane in active:
                try:
                    report["state"] = next(lane)
                    pending.append((report, lane))
                except StopIteration:
                    pass
                except Blocked as exc:
                    report.update(state="blocked", reason=str(exc))
                except PaseoEvidenceError as exc:
                    report.update(state="blocked", reason=exc.state)
                except Exception as exc:
                    report.update(state="blocked", reason=type(exc).__name__)
                report.update(at_ns=time.time_ns())
            active = pending
            if not active:
                break
            if turn + 1 < rounds and timeout:
                time.sleep(max(0, min(timeout, 0.25) - (time.monotonic() - start)))
        if trace is not None:
            trace.observe("run_return")
        return reports
