"""Hermes 예약 접점(T5): 명령 인자, 출력 해석, 종료 0인데 실패, 시간 초과, 다른 직원 목록 거절, 떼어 실행, 끝난 실행 읽기.

명령은 임시 폴더의 가짜 실행 파일이다. 옵션 정의는 Hermes `hermes_cli/subcommands/cron.py`, 출력문은 `hermes_cli/cron.py`(와 그것이
옮기는 `cron/jobs.py`·`tools/cronjob_tools.py`의 오류 글)에서 옮겼다. 이 출력문은 `v1.0.2`와 `v1.0.6`이 같다."""

from __future__ import annotations

import enum
import json
import logging
import os
import re
import runpy
import sys
import time
import types
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path

import pytest

import fake_gateway as gateway_module
from hejo_app import hermes_cron
from hejo_app.hermes_cron import CronConflict, CronDraft, CronIncident, CronNotFound, HermesCron
from hejo_app.runner import HermesError, HermesUnavailable, HermesUnsupported

JOB = "a1b2c3d4e5f6"
OTHER = "0123456789ab"
DAILY = CronDraft("아침 정리", "어제 소식을 정리해 줘", "0 9 * * *", timezone="Asia/Seoul", workdir="/example/workspace", grace_minutes=899)

FAKE_HERMES = r'''
import argparse, json, os, pathlib, re, signal, subprocess, sys, time

root = pathlib.Path(os.environ["FAKE_CRON"])
argv = sys.argv[1:]
with open(root / "calls.jsonl", "a", encoding="utf-8") as log:
    log.write(json.dumps({"argv": argv, "home": os.environ.get("HERMES_HOME")}) + "\n")
assert argv[0] == "-p"  # main._apply_profile_override가 argparse 앞에서 떼어 낸다
argv = argv[2:]

canned = root / "canned.json"
if canned.exists():
    said = json.loads(canned.read_text(encoding="utf-8"))
    if said.get("hang"):
        child = subprocess.Popen(["sleep", "60"])
        (root / "pids").write_text(f"{os.getpid()} {child.pid}")
        child.wait()
    sys.stdout.buffer.write(said["out"].encode())
    sys.stdout.flush()
    if said["code"] < 0:
        os.kill(os.getpid(), -said["code"])
    sys.exit(said["code"])

top = argparse.ArgumentParser(prog="hermes")
top.add_argument("--continue", "-c", dest="continue_last", nargs="?")
top.add_argument("--model", "-m")
top.add_argument("--provider")
cron = top.add_subparsers(dest="command").add_parser("cron")
commands = cron.add_subparsers(dest="cron_command")

def command(name, options=(), positionals=()):
    parser = commands.add_parser(name)
    for option in options:
        parser.add_argument(option)
    for positional, kw in positionals:
        parser.add_argument(positional, **kw)
    return parser

ID = [("job_id", {})]
OPTIONAL = {"nargs": "?"}
create = command("create", ["--name", "--deliver", "--timezone", "--workdir", "--grace-minutes", "--paused-reason",
                            "--catch-up", "--script", "--repeat", "--model", "--provider", "--reasoning-effort"],
                 [("schedule", {}), ("prompt", OPTIONAL)])
create.add_argument("--paused", action="store_true")
create.add_argument("--no-agent", action="store_true")
create.add_argument("--continuity", action="store_const", const=True)  # 값을 받지 않는다(hermes_cli/subcommands/cron.py)
create.add_argument("--skill", action="append")
command("edit", ["--schedule", "--prompt", "--name", "--timezone", "--grace-minutes", "--repeat", "--catch-up"], ID)
command("pause", (), ID)
command("resume", ["--at"], ID)
command("run", (), ID)
command("cancel", ["--reason"], ID)
command("remove", (), ID)
command("runs", ["--limit"], [("job_id", OPTIONAL)])
command("incidents", ["--state"], [("action", {"nargs": "?", "default": "list", "choices": ["list", "ack"]}), ("incident_id", OPTIONAL)])
command("notepad", (), ID + [("action", {"nargs": "?", "default": "list", "choices": ["get", "set", "delete", "list"]}),
                             ("key", OPTIONAL), ("value", OPTIONAL)])
args = top.parse_args(argv)
state_file = root / "state.json"
state = json.loads(state_file.read_text(encoding="utf-8"))
jobs, notes, incidents = state["jobs"], state["notes"], state["incidents"]
name = args.cron_command

def finish(code=0):
    state_file.write_text(json.dumps(state), encoding="utf-8")
    sys.exit(code)

def fail(text):
    print(text)
    finish(1)

if name == "create":
    job = {"job_id": "a1b2c3d4e5f6", "name": args.name, "schedule": args.schedule, "enabled": not args.paused, "options": vars(args)}
    jobs.append(job)
    print(f"Created job: {job['job_id']}\n  Name: {args.name}\n  Schedule: {args.schedule}")
    print("  Created PAUSED — resume to schedule, or explicitly run now." if args.paused else "  Next run: ?")
elif name == "incidents":
    if args.action == "ack":
        row = next((r for r in incidents if r["id"] == args.incident_id and r["state"] != "closed"), None)
        if row is None:
            print(f"Incident {args.incident_id} not found or already closed.")
            finish(0)
        if not state.get("ack_is_lost"):
            row["state"] = "closed"
        print(f"✓ Incident {args.incident_id} acknowledged (closed).")
        finish(0)
    if not incidents:
        print("No cron failure incidents recorded.")
        finish(0)
    rule = "─" * 73
    print(f"\n┌{rule}┐\n│" + " " * 25 + "Cron Failure Incidents".ljust(48) + f"│\n└{rule}┘\n")
    for inc in incidents:
        error = re.sub(r"\s+", " ", inc["error"]).strip()
        error = error[:157].rstrip() + "..." if len(error) > 160 else error
        rows = [("Job", inc["job_id"]), ("Type", inc["failure_type"]), ("First seen", inc["first_seen_at"]),
                ("Last seen", inc["last_seen_at"]), ("Error", error), ("Output", inc.get("output_file"))]
        print(f"  {inc['id']}  {inc['state']}")
        for label, value in rows:
            if label != "Output" or value:
                print(f"    {label + ':':<12}{value}")
        print()
    print(f"  {len(incidents)} incident(s)  |  ack one with: hermes cron incidents ack <id>")
elif name == "runs":
    rows = [r for r in state.get("executions", []) if args.job_id in (None, r["job_id"])][:int(args.limit)]
    if not rows:
        print("No cron execution attempts recorded.")
    for r in rows:
        print(f"{r['id']}  {r['status']:<9}  delivery=-  job={r['job_id']}  source=manual  2026-01-02T09:01:00+09:00")
        if r.get("error"):
            print(f"    {r['error']}")
elif name == "notepad":
    mine = notes.setdefault(args.job_id, {})
    if args.action == "list":
        if not mine:
            print(f"Notepad for job {args.job_id} is empty.")
        for key in sorted(mine):
            print(f"  {key} = {mine[key]}\n    updated: 2026-01-02T09:01:00+09:00")
    elif args.key is None or (args.action == "set" and args.value is None):
        fail("Usage: hermes cron notepad <job_id>")
    elif args.action == "set":
        if len(args.value.encode()) > 16384:
            fail("Notepad error: value too large (max 16384 bytes per key)")
        mine[args.key] = args.value
        print(f"Set notepad key '{args.key}' for job {args.job_id}.")
    elif args.key not in mine:
        fail(f"No notepad key '{args.key}' for job {args.job_id}.")
    elif args.action == "get":
        print(state.get("changed", mine[args.key]))
    else:
        del mine[args.key]
        print(f"Deleted notepad key '{args.key}' for job {args.job_id}.")
else:
    job = next((j for j in jobs if args.job_id in (j["job_id"], j["name"])), None)
    missing = f"Job with ID or name '{args.job_id}' not found. Use cronjob(action='list') to inspect jobs."
    label = job and f"{job['name']} ({args.job_id})"
    if name == "edit":
        if job is None:
            fail(f"Job not found: {args.job_id}")
        if args.grace_minutes not in (None, "") and len(job["schedule"].split()) != 5:
            fail("Failed to update job: grace_minutes only applies to cron schedules.")
        job["schedule"] = args.schedule or job["schedule"]
        job["options"] = vars(args)
        job["name"] = args.name or job["name"]
        print(f"Updated job: {job['job_id']}\n  Name: {job['name']}\n  Schedule: {job['schedule']}\n  Skills: none")
    elif name == "resume" and args.at:
        if job is None:
            fail(f"Job not found: {args.job_id}")
        if not job["schedule"].startswith("once"):
            fail("Failed to re-arm job: Cannot re-arm recurring jobs: re-arm is one-shot-only; use plain resume or cron run.")
        print(f"Re-armed job: {label}\n  Next run: {args.at}")
    elif job is None:
        fail(f"Failed to {'cancel run' if name == 'cancel' else name + ' job'}: {missing}")
    elif name == "cancel":
        job["reason"] = args.reason
        if job.get("live"):
            print(f"Cancel requested for {label}\n  Execution: exec_1 (pid 123)\n  Cancel requested; the run stops at its next cancel check.")
        else:
            print(f"Nothing to cancel for {label}")
    elif name == "run":
        if os.environ.get("FAKE_RUN_STUBBORN"):
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            child = subprocess.Popen(["sleep", "60"])
        else:
            child = None
        mark = root / f"run-{os.getpid()}"
        mark.with_suffix(".tmp").write_text(f"{os.getpgid(0)} {child.pid if child else 0}")
        mark.with_suffix(".tmp").rename(mark)
        while not (root / "release").exists():
            time.sleep(0.01)
        print("x" * 200000)  # 버리지 않으면 여기서 막힌다
    else:
        if name == "remove":
            jobs.remove(job)
        else:
            job["enabled"] = name == "resume"
        print(f"{ {'pause': 'Paused', 'resume': 'Resumed', 'remove': 'Removed'}[name] } job: {label}")
        if name == "resume":
            print("  Next run: 2026-01-02T09:00:00+09:00")
finish(0)
'''


def _row(job_id: str = JOB, **over) -> dict:
    """`cron/job_args.py`의 `_format_job` 모양(쓰는 칸)."""
    return {"job_id": job_id, "name": "아침 정리", "prompt_preview": "비밀 할 일", "schedule": "0 9 * * *", "repeat": "forever", "deliver": "local",
            "next_run_at": "2026-01-02T09:00:00+09:00", "last_run_at": None, "last_status": None, "enabled": True, "state": "scheduled",
            "paused_at": None, "paused_reason": None, **over}


class Hermes:
    """가짜 실행 파일과 가짜 게이트웨이가 함께 보는 예약 저장소. `pool`은 `GatewayPool.call`만 흉내 낸다."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.rpc: list[tuple] = []
        self.answer: object = None  # 목록 대신 줄 응답이나 올릴 예외
        self.save(jobs=[_row()], notes={}, incidents=[])

    @property
    def state(self) -> dict:
        return json.loads((self.root / "state.json").read_text(encoding="utf-8"))

    def save(self, **parts) -> None:
        state = self.state if (self.root / "state.json").exists() else {}
        (self.root / "state.json").write_text(json.dumps({**state, **parts}), encoding="utf-8")

    def say(self, out: str = "", code: int = 0, **extra) -> None:
        """다음 명령부터 정해진 출력만 낸다."""
        (self.root / "canned.json").write_text(json.dumps({"out": out, "code": code, **extra}), encoding="utf-8")

    @property
    def calls(self) -> list[dict]:
        path = self.root / "calls.jsonl"
        return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []

    @property
    def args(self) -> list[list[str]]:
        return [call["argv"][3:] for call in self.calls]

    def call(self, profile, method, params):
        self.rpc.append((profile, method, params))
        if isinstance(self.answer, Exception):
            raise self.answer
        rows = self.state["jobs"]
        return self.answer or {"success": True, "count": len(rows), "jobs": rows, "scoped": params["profile"]}


def _hermes_modules(monkeypatch, root: Path, command=None) -> None:
    launch = types.ModuleType("hermes_cli.chat_launch")
    launch.hermes_command = command
    constants = types.ModuleType("hermes_constants")
    constants.PROFILE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
    constants.get_default_hermes_root = lambda: root
    package = types.ModuleType("hermes_cli")
    package.chat_launch = launch
    for name, module in {"hermes_cli": package, "hermes_cli.chat_launch": launch, "hermes_constants": constants}.items():
        monkeypatch.setitem(sys.modules, name, module)


@pytest.fixture
def hermes(tmp_path, monkeypatch) -> Hermes:
    root = tmp_path / "fake"
    root.mkdir()
    script = root / "hermes.py"
    script.write_text(FAKE_HERMES, encoding="utf-8")
    monkeypatch.setenv("FAKE_CRON", str(root))
    _hermes_modules(monkeypatch, tmp_path / "hroot", lambda args=(): [sys.executable, str(script), *args])
    return Hermes(root)


@pytest.fixture
def cron(hermes) -> HermesCron:
    return HermesCron(hermes)


def _until(done, seconds: float = 20.0) -> None:
    end = time.monotonic() + seconds
    while not done():
        assert time.monotonic() < end, "기다리던 상태가 오지 않았다"
        time.sleep(0.01)


def _gone(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


# -- 목록 ------------------------------------------------------------------------------------------------------------
def test_jobs_asks_for_every_job_of_that_agent_and_converts_the_times(hermes, cron):
    hermes.save(jobs=[_row(), _row(OTHER, enabled=False, state="paused", next_run_at=None, last_run_at="2026-01-01T00:00:00.5+00:00",
                                   last_status="ok", paused_at="2026-01-01T09:30:00+09:00", paused_reason="HEJO msg:1")])
    first, second = cron.jobs("mira")
    assert hermes.rpc == [("mira", "cron.manage", {"action": "list", "include_disabled": True, "profile": "mira"})]
    assert (first.id, first.name, first.schedule, first.enabled, first.state) == (JOB, "아침 정리", "0 9 * * *", True, "scheduled")
    assert first.next_run_at == "2026-01-02T00:00:00Z"
    assert (second.enabled, second.state, second.next_run_at) == (False, "paused", None)
    assert (second.last_run_at, second.last_status) == ("2026-01-01T00:00:00Z", "ok")
    assert (second.paused_at, second.paused_reason) == ("2026-01-01T00:30:00Z", "HEJO msg:1")


def test_list_keeps_preview_timezone_and_signal_configuration(hermes, cron):
    hermes.save(jobs=[_row(prompt_preview="가" * 100 + "...", timezone="Asia/Seoul", script="hejo-signal.py",
                           no_agent=True, repeat="2/3")])
    job, = cron.jobs("mira")
    assert job.prompt_preview == "가" * 100 + "..."
    assert (job.timezone, job.no_agent, job.script, job.completed, job.repeat) == ("Asia/Seoul", True, "hejo-signal.py", 2, 3)


def test_signal_checks_distinguish_omitted_fields_from_a_confirmed_change():
    assert not hermes_cron._job(_row()).conflicts_with_signal
    assert hermes_cron._job(_row(no_agent=False)).conflicts_with_signal
    assert hermes_cron._job(_row(script="other.py")).conflicts_with_signal


def _verify_detail(monkeypatch, lookup):
    api = types.ModuleType("cron.plugin_api")
    api.ensure_named_job = lookup
    monkeypatch.setitem(sys.modules, "cron.plugin_api", api)
    monkeypatch.setattr(hermes_cron, "_detail_allowed", lambda profile, enabled: True)


def test_detail_only_reads_same_job_and_preserves_original_settings(cron, hermes, monkeypatch, tmp_path):
    calls = []

    def lookup(*, home, name, schedule, prompt):
        calls.append((Path(home), name, schedule, prompt))
        return {"id": JOB, "name": name, "prompt": "가" * 101, "schedule": {"kind": "interval", "minutes": 180},
                "repeat": {"times": 9, "completed": 3}, "skills": ["news"], "deliver": "local", "catch_up": False,
                "timezone": "Asia/Seoul", "workdir": "/example/workspace", "context_from": ["self"], "model": "example"}

    _verify_detail(monkeypatch, lookup)
    hermes.save(jobs=[_row(schedule="every 180m", prompt_preview="가" * 100 + "...")])
    detail = cron.detail("mira", JOB)
    assert calls == [(tmp_path / "hroot" / "profiles" / "mira", "아침 정리", "", "")]
    assert (detail.name, detail.schedule, detail.prompt) == ("아침 정리", "every 180m", "가" * 101)
    assert (detail.repeat, detail.completed, detail.catch_up, detail.continuity) == (9, 3, False, True)
    assert (detail.skills, detail.timezone, detail.workdir, detail.model) == (("news",), "Asia/Seoul", "/example/workspace", "example")
    assert hermes.calls == []


@pytest.mark.parametrize("case", ["unverified", "duplicate", "mismatch", "removed", "signal", "import", "registration"])
def test_detail_fails_closed_when_lookup_cannot_be_proven(monkeypatch, hermes, cron, case):
    calls = []

    def lookup(**kwargs):
        calls.append(kwargs)
        if case == "registration":
            raise ValueError("노출 금지")
        if case == "removed":
            return None
        return {"id": OTHER, "name": "아침 정리", "prompt": "노출 금지"}

    if case != "unverified":
        _verify_detail(monkeypatch, lookup)
    if case == "import":
        monkeypatch.setitem(sys.modules, "cron.plugin_api", None)
    if case == "duplicate":
        hermes.save(jobs=[_row(), _row(OTHER)])
    if case == "signal":
        hermes.save(jobs=[_row(no_agent=True, script="hejo-signal.py")])
    with pytest.raises(HermesError) as error:
        cron.detail("mira", JOB)
    assert "노출 금지" not in str(error.value)
    assert len(calls) == int(case in {"registration", "removed", "mismatch"})
    assert hermes.calls == []


@pytest.mark.parametrize("schedule", ["every 3h", "2026-01-05T09:00:00+09:00"])
def test_signal_is_always_local_empty_and_catches_up(cron, hermes, tmp_path, schedule):
    script = tmp_path / "hroot" / "profiles" / "mira" / "scripts" / "hejo-signal.py"
    script.parent.mkdir(parents=True)
    script.write_bytes((Path(hermes_cron.__file__).parent / "schedules" / script.name).read_bytes())
    hermes.save(jobs=[])
    cron.create("mira", CronDraft("금융 예약", "", schedule, "Asia/Seoul", signal="finance"), "HEJO req")
    opts = hermes.state["jobs"][0]["options"]
    assert (opts["script"], opts["no_agent"], opts["catch_up"], opts["deliver"]) == (script.name, True, "on", "local")
    assert (opts["name"], opts["prompt"], opts["workdir"], opts["grace_minutes"]) == ("금융 예약", "", None, None)
    assert opts["paused"]


@pytest.mark.parametrize("case", ["missing", "different", "symlink", "hardlink", "unsafe", "profile", "content"])
def test_signal_never_overwrites_or_executes_untrusted_files(hermes, cron, tmp_path, case):
    script = tmp_path / "hroot" / "profiles" / "mira" / "scripts" / "hejo-signal.py"
    script.parent.mkdir(parents=True)
    source = Path(hermes_cron.__file__).parent / "schedules" / script.name
    if case == "different":
        script.write_text("비밀")
    elif case == "symlink":
        script.symlink_to(source)
    elif case != "missing":
        script.write_bytes(source.read_bytes())
    if case == "unsafe":
        script.parent.chmod(0o777)
    if case == "profile":
        script.parent.parent.chmod(0o777)
    if case == "hardlink":
        (script.parent / "copy").hardlink_to(script)
    with pytest.raises(HermesError):
        cron.create("mira", CronDraft("금융 예약", "비밀" if case == "content" else "", "every 1h", signal="finance"), "HEJO req")
    assert hermes.calls == [] and script.exists() == (case != "missing")
    if case == "different":
        assert script.read_text() == "비밀"


@pytest.mark.parametrize("old", ["once at 2026-01-03 12:34", "every 60m"])
def test_grace_is_checked_against_previous_schedule(hermes, cron, old):
    hermes.save(jobs=[_row(schedule=old)])
    with pytest.raises(HermesError):
        cron.edit("mira", JOB, {"schedule": "0 8 * * *", "grace_minutes": 0})
    cron.edit("mira", JOB, {"schedule": "0 8 * * *"})
    cron.edit("mira", JOB, {"grace_minutes": 0})
    assert hermes.state["jobs"][0]["options"]["grace_minutes"] == "0"


def test_preserves_repeat_and_catch_up_when_reinstating_cron(hermes, cron):
    cron.edit("mira", JOB, {"schedule": "0 8 * * *", "repeat": 3, "grace_minutes": 10, "catch_up": False})
    fields = hermes.state["jobs"][0]["options"]
    assert (fields["repeat"], fields["grace_minutes"], fields["catch_up"]) == ("3", "10", "off")


def test_signal_cannot_be_enabled_after_the_installed_script_disappears(hermes, cron):
    hermes.save(jobs=[_row(enabled=False, no_agent=True, script="hejo-signal.py")])
    with pytest.raises(HermesUnsupported):
        cron.resume("mira", JOB)
    assert hermes.calls == []


def test_registered_signal_keeps_its_guards_if_the_gateway_omits_script(hermes, cron):
    hermes.save(jobs=[_row(enabled=False)])
    with pytest.raises(HermesUnsupported):
        cron.resume("mira", JOB, signal=True)
    with pytest.raises(HermesUnsupported):
        cron.edit("mira", JOB, {"prompt": "보내지 말 것"}, signal=True)
    assert hermes.calls == []
    cron.edit("mira", JOB, {"schedule": "every 2h"}, signal=True)
    assert hermes.state["jobs"][0]["options"]["grace_minutes"] is None


def test_signal_script_does_not_print_anything(capsys):
    runpy.run_path(str(Path(hermes_cron.__file__).parent / "schedules" / "hejo-signal.py"), run_name="__main__")
    assert capsys.readouterr() == ("", "")


def test_signal_schedule_edit_does_not_set_grace(hermes, cron):
    hermes.save(jobs=[_row(enabled=False, no_agent=True, script="hejo-signal.py")])
    cron.edit("mira", JOB, {"schedule": "every 2h"})
    assert hermes.state["jobs"][0]["options"]["grace_minutes"] is None
    with pytest.raises(HermesUnsupported):
        cron.edit("mira", JOB, {"catch_up": False})
    assert len(hermes.calls) == 1


@pytest.mark.parametrize("field", ["name", "prompt"])
def test_signal_cannot_be_edited_to_include_actual_content(hermes, cron, field):
    hermes.save(jobs=[_row(enabled=False, no_agent=True, script="hejo-signal.py")])
    with pytest.raises(HermesUnsupported):
        cron.edit("mira", JOB, {field: "허용 안 됨"})
    assert hermes.calls == []


def test_preserves_settings_on_recreation(hermes, cron):
    hermes.save(jobs=[])
    draft = CronDraft("정리", "긴 글", "0 8 * * *", "Asia/Seoul", "/example/workspace", 15, catch_up=False,
                      repeat=5, skills=("news", "review"), model="example-model", provider="example-provider",
                      reasoning_effort="high", continuity=True)
    cron.create("mira", draft, "HEJO test")
    opts = hermes.state["jobs"][0]["options"]
    assert (opts["repeat"], opts["grace_minutes"], opts["catch_up"], opts["continuity"]) == ("5", "15", "off", True)
    assert (opts["skill"], opts["model"], opts["provider"], opts["reasoning_effort"]) == (
        ["news", "review"], "example-model", "example-provider", "high")


@pytest.mark.parametrize("continuity", [None, False])
def test_continuity_that_is_off_is_not_sent(hermes, cron, continuity):
    hermes.save(jobs=[])
    cron.create("mira", CronDraft("정리", "글", "0 8 * * *", continuity=continuity), "HEJO test")
    assert hermes.state["jobs"][0]["options"]["continuity"] is None


@pytest.mark.parametrize("shown, expected", [
    ("forever", (0, None)), ("once", (0, 1)), ("1/1", (1, 1)), ("5 times", (0, 5)), ("2/5", (2, 5)), (None, (0, None))])
def test_every_repeat_text_of_hermes_is_read(shown, expected):
    job = hermes_cron._job(_row(repeat=shown))
    assert (job.completed, job.repeat) == expected


def test_a_past_one_shot_is_told_apart_from_other_refusals(hermes, cron):
    hermes.say("Failed to resume job: Cannot resume: one-shot time 2026-01-01T09:00:00+09:00 is in the past", 1)
    with pytest.raises(hermes_cron.CronPast):
        cron.resume("mira", JOB)


def test_a_missing_signal_script_is_known_before_anything_is_made(hermes, cron, tmp_path):
    with pytest.raises(hermes_cron.SignalScriptMissing):
        cron.check_signal("mira")
    script = tmp_path / "hroot" / "profiles" / "mira" / "scripts" / "hejo-signal.py"
    script.parent.mkdir(parents=True)
    script.write_bytes((Path(hermes_cron.__file__).parent / "schedules" / script.name).read_bytes())
    cron.check_signal("mira")
    assert hermes.calls == []


def test_detail_limits_verified_versions_to_known_schedulers(hermes, monkeypatch):
    version = types.ModuleType("hermes_cli.version_info")
    version.hermes_user_agent = lambda: "hermes/v1.0.2"
    config = types.ModuleType("hermes_cli.config")
    config.read_user_config_raw = lambda path: {}
    monkeypatch.setitem(sys.modules, "hermes_cli.version_info", version)
    monkeypatch.setitem(sys.modules, "hermes_cli.config", config)
    monkeypatch.setattr(hermes_cron, "load_surface", lambda: {"cron_detail_verified": ["1.0.3"]})
    assert not hermes_cron._detail_allowed("mira", False)
    version.hermes_user_agent = lambda: "hermes/v1.0.3"
    assert hermes_cron._detail_allowed("mira", False)
    # 실행기를 고르는 키는 cron.provider다(cron/scheduler_provider.py의 resolve_cron_scheduler)
    for builtin in ({}, {"cron": None}, {"cron": {}}, {"cron": {"provider": ""}}, {"cron": {"provider": "builtin"}},
                    {"cron": {"provider": " in-process "}}, {"cron": {"provider": "inprocess"}}):
        config.read_user_config_raw = lambda path: builtin
        assert hermes_cron._detail_allowed("mira", True)
    config.read_user_config_raw = lambda path: {"cron": {"provider": "external", "scheduler": "default"}}
    assert not hermes_cron._detail_allowed("mira", True) and hermes_cron._detail_allowed("mira", False)


def test_detail_reports_untransferable_setting_names_only(cron, hermes, monkeypatch):
    _verify_detail(monkeypatch, lambda **kw: {
        "id": JOB, "name": "아침 정리", "prompt": "비밀 할 일", "schedule": {"kind": "cron", "expr": "0 9 * * *"},
        "repeat": {"times": None, "completed": 5}, "monitor_url": "https://example.com", "base_url": "예시"})
    draft = cron.detail("mira", JOB)
    assert set(draft.unsupported) == {"monitor_url", "base_url"}
    assert "example.com" not in repr(draft)


def test_detail_keeps_seconds_and_offset_missing_from_the_preview(cron, hermes, monkeypatch):
    when = "2026-01-03T12:34:56+09:00"
    hermes.save(jobs=[_row(schedule="once at 2026-01-03 12:34", next_run_at=when)])
    _verify_detail(monkeypatch, lambda **kw: {
        "id": JOB, "name": "아침 정리", "prompt": "비밀 할 일", "schedule": {"kind": "once", "run_at": when},
        "repeat": {"times": 1, "completed": 0}})
    assert cron.detail("mira", JOB).schedule == when


@pytest.mark.parametrize("answer", [
    {"success": True, "count": 1, "jobs": [_row()], "scoped": "kai"},      # 다른 직원의 목록
    {"success": True, "count": 1, "jobs": [_row()]},                       # 직원을 가리지 않는 옛 게이트웨이
    {"success": True, "count": 2, "jobs": [_row()], "scoped": "mira"},     # 잘린 목록
    {"success": False, "error": "비밀 오류", "scoped": "mira"},
    {"success": True, "count": 1, "jobs": [{"name": "번호 없음"}], "scoped": "mira"},
    ["모양이 다름"],
])
def test_an_unproven_list_is_refused(hermes, cron, answer):
    hermes.answer = answer
    with pytest.raises(HermesError) as caught:
        cron.jobs("mira")
    assert "비밀" not in str(caught.value)


def test_a_silent_gateway_is_unavailable(hermes, cron):
    hermes.answer = TimeoutError()
    with pytest.raises(HermesUnavailable):
        cron.jobs("mira")


def test_the_list_goes_through_the_real_connection_layer(monkeypatch, fake_gateway, gateway_pool):
    cron = HermesCron(gateway_pool)
    with pytest.raises(HermesUnsupported):  # 이 메서드가 없는 Hermes(-32601)
        cron.jobs("mira")
    # 키는 Hermes OpenRPC의 `CronManageParams`(tui_gateway/contracts/tools_commands.py)
    monkeypatch.setitem(gateway_module.PARAMS, "cron.manage", (
        {"action", "name", "include_disabled", "schedule", "prompt", "repeat", "continuity", "deliver", "profile"}, set()))
    known = fake_gateway._call

    async def answer(ws, profile, method, params):
        result = {"success": True, "count": 1, "jobs": [_row()], "scoped": params.get("profile")}
        return result if method == "cron.manage" else await known(ws, profile, method, params)

    monkeypatch.setattr(fake_gateway, "_call", answer)
    assert [job.id for job in cron.jobs("mira")] == [JOB]


# -- 명령 인자 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("prompt", ["어제 소식을 정리해 줘", "- 첫째\n- 둘째", "--paused", "-p kai", "-h", "따옴표 ' \" ` $HOME ; rm && \\n", "끝에 빈 줄\n\n"])
def test_create_passes_every_character_and_is_always_paused(hermes, cron, prompt, tmp_path):
    hermes.save(jobs=[])
    draft = CronDraft("-이름 = '값'", prompt, "0 9 * * *", timezone="Asia/Seoul", workdir="/example/work space", grace_minutes=0)
    assert cron.create("mira", draft, "HEJO msg:1") == JOB
    made = hermes.state["jobs"][0]["options"]
    assert {k: made[k] for k in ("schedule", "prompt", "name", "deliver", "paused", "paused_reason", "timezone", "workdir", "grace_minutes")} == {
        "schedule": "0 9 * * *", "prompt": prompt, "name": "-이름 = '값'", "deliver": "local", "paused": True, "paused_reason": "HEJO msg:1",
        "timezone": "Asia/Seoul", "workdir": "/example/work space", "grace_minutes": "0"}
    call = hermes.calls[0]
    assert call["argv"][:3] == ["-p", "mira", "cron"] and call["home"] == str(tmp_path / "hroot" / "profiles" / "mira")


def test_the_default_agent_is_named_explicitly(hermes, cron, tmp_path):
    cron.pause("default", JOB)  # 이름을 빼면 Hermes는 저장된 active_profile을 따른다
    assert hermes.calls[0]["argv"][:3] == ["-p", "default", "cron"] and hermes.calls[0]["home"] == str(tmp_path / "hroot")


@pytest.mark.parametrize("schedule", ["2026-01-05T09:00:00+09:00", "every 3h"])
def test_grace_is_sent_only_with_a_cron_schedule(hermes, cron, schedule):
    hermes.save(jobs=[])
    cron.create("mira", CronDraft("한 번", "할 일", schedule, grace_minutes=30), "r")  # Hermes는 cron식이 아니면 거절한다
    made = hermes.state["jobs"][0]["options"]
    assert (made["schedule"], made["grace_minutes"], made["timezone"], made["workdir"]) == (schedule, None, None, None)


def test_edit_sends_only_the_changed_fields(hermes, cron):
    cron.edit("mira", JOB, {"prompt": "-첫 줄\n둘째 '줄'"})
    options = hermes.state["jobs"][0]["options"]
    assert options["prompt"] == "-첫 줄\n둘째 '줄'"
    assert [options[k] for k in ("name", "schedule", "grace_minutes")] == [None, None, None]
    cron.edit("mira", JOB, {"schedule": "30 8 * * 1-5"})
    assert hermes.state["jobs"][0]["options"]["grace_minutes"] is None
    cron.edit("mira", JOB, {"schedule": "every 3h", "name": "새 이름"})  # cron식이 아니면 grace_minutes를 비운다(계약 6절)
    options = hermes.state["jobs"][0]["options"]
    assert (options["schedule"], options["name"], options["grace_minutes"]) == ("every 3h", "새 이름", "")
    cron.edit("mira", JOB, {"schedule": "0 9 * * *", "timezone": "Asia/Seoul"})
    assert hermes.state["jobs"][0]["options"]["timezone"] == "Asia/Seoul"


def test_state_commands_succeed_even_when_the_name_has_line_breaks(hermes, cron):
    hermes.save(jobs=[_row(name="두 줄\n이름 (x)")])
    cron.pause("mira", JOB)
    assert hermes.state["jobs"][0]["enabled"] is False
    cron.resume("mira", JOB)
    assert hermes.state["jobs"][0]["enabled"] is True
    cron.remove("mira", JOB)
    assert hermes.state["jobs"] == []


def test_a_name_is_never_used_as_a_reference(hermes, cron):
    """명령은 번호가 없으면 이름으로 찾는다. 번호 모양이 아니면 아예 보내지 않는다."""
    hermes.save(jobs=[_row(name="아침")])
    for call in (cron.pause, cron.resume, cron.remove, cron.run, lambda p, j: cron.cancel(p, j, ""), lambda p, j: cron.edit(p, j, {"name": "x"})):
        with pytest.raises(CronNotFound):
            call("mira", "아침")
    assert hermes.calls == []


@pytest.mark.parametrize("text", ["앞\0뒤", "짝 없는 \ud800"])
def test_characters_that_cannot_be_sent_are_refused(hermes, cron, text):
    with pytest.raises(HermesError) as caught:
        cron.edit("mira", JOB, {"prompt": text})
    assert text not in str(caught.value) and hermes.calls == []


def test_a_prompt_longer_than_the_argument_limit_is_refused(hermes, cron):
    with pytest.raises(HermesError) as caught:
        cron.create("mira", CronDraft("긴 글", "가" * os.sysconf("SC_ARG_MAX"), "0 9 * * *"), "r")
    assert not isinstance(caught.value, HermesUnsupported) and "너무 길" in str(caught.value)


# -- 거절과 실패 -------------------------------------------------------------------------------------------------------
def _attempt(cron: HermesCron, name: str):
    calls = {"create": lambda: cron.create("mira", DAILY, "r"), "edit": lambda: cron.edit("mira", JOB, {"schedule": "0 8 * * *"}),
             "pause": lambda: cron.pause("mira", JOB), "resume": lambda: cron.resume("mira", JOB), "remove": lambda: cron.remove("mira", JOB),
             "cancel": lambda: cron.cancel("mira", JOB, "그만"), "rearm": lambda: cron.rearm("mira", JOB, "2026-01-05T09:00:00+09:00"),
             "notes": lambda: cron.notes("mira", JOB), "set_note": lambda: cron.set_note("mira", JOB, "k", "v"),
             "incidents": lambda: cron.incidents("mira"), "ack": lambda: cron.ack("mira", "a1b2c3_0011")}
    return calls[name]()


EVERY = ["create", "edit", "pause", "resume", "remove", "cancel", "rearm", "notes", "set_note", "incidents", "ack"]


@pytest.mark.parametrize("name, out, expected", [
    ("create", "Failed to create job: Requested one-shot time 2020-01-01T00:00:00+00:00 is more than 120s in the past and cannot be scheduled.",
     hermes_cron.CronPast),
    ("create", "Failed to create job: Invalid schedule '비밀'. Use:\n  - Interval: '30m', 'every 30m', 'every 2h' (recurring)", HermesError),
    ("edit", f"Job not found: {JOB}", CronNotFound),
    ("edit", "Failed to update job: Cannot activate terminal cron job '비밀' through update_job; use cron resume --run-now or --at.", CronConflict),
    ("edit", "Failed to update job: Invalid cron expression '비밀': x", HermesError),
    ("pause", f"Failed to pause job: Job with ID or name '{JOB}' not found. Use cronjob(action='list') to inspect jobs.", CronNotFound),
    ("pause", f"Failed to pause job: Job '{JOB}' not found.", CronNotFound),
    ("pause", "Failed to pause job: Cannot pause '비밀': it has finished and has no scheduled runs left.", CronConflict),
    ("resume", "Failed to resume job: Cannot resume: one-shot time 2020-01-01T00:00:00+00:00 is in the past (grace window: 120s) and will never fire.",
     hermes_cron.CronPast),
    ("remove", f"Failed to remove job: Failed to remove job '{JOB}'", CronNotFound),
    ("cancel", f"Failed to cancel run: Job with ID or name '{JOB}' not found. Use cronjob(action='list') to inspect jobs.", CronNotFound),
    ("rearm", f"Job not found: {JOB}", CronNotFound),
    ("rearm", "Failed to re-arm job: Cannot re-arm recurring jobs: re-arm is one-shot-only; use plain resume or cron run.", CronConflict),
    ("rearm", "Failed to re-arm job: Cannot re-arm one-shot over a live run claim.", CronConflict),
    ("set_note", "Notepad error: notepad full: job 'x' would exceed 65536 bytes total; delete unused keys first", HermesError),
])
def test_refusals_become_the_matching_error(hermes, cron, name, out, expected):
    hermes.save(jobs=[_row(state="completed", enabled=False)] if name == "rearm" else [_row()])
    hermes.say(out + "\n", 1)
    with pytest.raises(expected) as caught:
        _attempt(cron, name)
    assert caught.type is expected and "비밀" not in str(caught.value)


@pytest.mark.parametrize("name", [n for n in EVERY if n != "notes"])
def test_exit_zero_without_the_known_words_is_not_success(hermes, cron, name):
    hermes.save(jobs=[_row(state="completed", enabled=False)])
    hermes.say("뭔가 다른 말\n", 0)
    with pytest.raises(HermesError):
        _attempt(cron, name)


@pytest.mark.parametrize("name", EVERY)
def test_a_missing_command_or_option_is_unsupported(hermes, cron, name):
    hermes.save(jobs=[_row(state="completed", enabled=False)])
    hermes.say("", 2)  # argparse: unrecognized arguments / invalid choice
    with pytest.raises(HermesUnsupported):
        _attempt(cron, name)
    hermes.say("Unknown cron command: notepad\nUsage: hermes cron [list|create]\n", 1)
    with pytest.raises(HermesUnsupported):
        _attempt(cron, name)


def test_a_real_parser_refusal_is_unsupported(hermes, cron):
    script = hermes.root / "hermes.py"
    script.write_text(FAKE_HERMES.replace('.add_argument("--paused", action="store_true")', ""), encoding="utf-8")
    with pytest.raises(HermesUnsupported):
        cron.create("mira", DAILY, "r")


def test_a_command_that_does_not_answer_is_stopped_with_its_children(hermes, cron, monkeypatch):
    monkeypatch.setattr(hermes_cron, "COMMAND_SECONDS", 4.0)
    hermes.say(hang=True)
    with pytest.raises(HermesUnavailable):
        cron.pause("mira", JOB)
    command, child = map(int, (hermes.root / "pids").read_text().split())
    assert _gone(command)
    _until(lambda: _gone(child))


def test_a_killed_command_is_unavailable_not_refused(hermes, cron):
    hermes.say("", -9)
    with pytest.raises(HermesUnavailable):
        cron.pause("mira", JOB)


def test_without_hermes_or_a_pool_everything_is_unavailable(hermes, cron, monkeypatch):
    for name in EVERY:
        with pytest.raises(HermesUnavailable):
            _attempt(HermesCron(None), name)
    for call in (HermesCron(None).run, HermesCron(None).runs):
        with pytest.raises(HermesUnavailable):
            call("mira", JOB)
    monkeypatch.setitem(sys.modules, "hermes_cli.chat_launch", None)
    with pytest.raises(HermesUnavailable):
        cron.pause("mira", JOB)
    _hermes_modules(monkeypatch, hermes.root, lambda args=(): [str(hermes.root / "none"), *args])
    with pytest.raises(HermesUnavailable):
        cron.pause("mira", JOB)


def test_nothing_private_reaches_the_log_or_the_error(hermes, cron, caplog, capfd):
    caplog.set_level(logging.DEBUG)
    hermes.say("Failed to create job: 비밀 출력\n", 1)
    for name in EVERY:
        with pytest.raises((HermesError, CronConflict)) as caught:
            _attempt(cron, name)
        assert "비밀" not in str(caught.value)
    shown = capfd.readouterr()
    assert not [word for word in ("비밀", DAILY.prompt, "그만") if word in caplog.text + shown.out + shown.err]


# -- 중지와 되살리기 ----------------------------------------------------------------------------------------------------
def test_cancel_tells_whether_a_run_was_live(hermes, cron):
    assert cron.cancel("mira", JOB, "- 잘못 눌렀어요") is False
    hermes.save(jobs=[_row(live=True, name="두 줄\n이름")])
    assert cron.cancel("mira", JOB, "- 잘못 눌렀어요") is True
    assert hermes.state["jobs"][0]["reason"] == "- 잘못 눌렀어요"
    cron.cancel("mira", JOB, " ")  # 비우면 Hermes의 기본 이유를 쓴다
    assert hermes.state["jobs"][0]["reason"] is None


def test_rearm_returns_the_next_run_in_api_time(hermes, cron):
    hermes.save(jobs=[_row(schedule="once at 2026-01-01 09:00", state="completed", enabled=False, name="한 번\n  Next run: 가짜")])
    assert cron.rearm("mira", JOB, "2026-01-05T09:00:00+09:00") == "2026-01-05T00:00:00Z"
    assert hermes.args == [["resume", "--at=2026-01-05T09:00:00+09:00", "--", JOB]]


@pytest.mark.parametrize("over", [{}, {"schedule": "once at 2026-01-05 09:00"}, {"state": "paused", "enabled": False}])
def test_only_a_finished_job_can_be_rearmed(hermes, cron, over):
    """Hermes의 명령은 아직 끝나지 않은 한 번짜리도 받아 시각을 바꾼다. 계약은 끝난 것만 허용한다."""
    hermes.save(jobs=[_row(**over)])
    with pytest.raises(CronConflict):
        cron.rearm("mira", JOB, "2026-01-05T09:00:00+09:00")
    assert hermes.calls == []


def test_a_finished_recurring_job_cannot_be_rearmed(hermes, cron):
    hermes.save(jobs=[_row(state="completed", enabled=False)])
    with pytest.raises(CronConflict):
        cron.rearm("mira", JOB, "2026-01-05T09:00:00+09:00")


# -- 지금 실행 ---------------------------------------------------------------------------------------------------------
def _marks(hermes: Hermes) -> list[Path]:
    return [p for p in hermes.root.glob("run-*") if p.suffix != ".tmp"]


def test_run_is_detached_runs_once_at_a_time_and_is_reaped(hermes, cron):
    hermes.save(jobs=[_row(), _row(OTHER)])
    cron.run("mira", JOB)
    _until(lambda: len(_marks(hermes)) == 1)
    pid = int(_marks(hermes)[0].name.removeprefix("run-"))
    assert int(_marks(hermes)[0].read_text().split()[0]) == pid != os.getpgid(0)  # 새 세션의 첫 프로세스
    cron.run("mira", JOB)
    cron.run("mira", OTHER)  # 다른 예약은 막지 않는다
    _until(lambda: len(_marks(hermes)) == 2)
    assert hermes.args == [["run", "--", JOB], ["run", "--", OTHER]]
    (hermes.root / "release").touch()
    _until(lambda: _gone(pid))  # 좀비가 남으면 끝나지 않는다
    _until(lambda: not cron._running)
    cron.run("mira", JOB)
    _until(lambda: len(_marks(hermes)) == 3)
    _until(lambda: not cron._running)


def test_a_run_over_the_limit_is_stopped_with_its_children(hermes, cron, monkeypatch, caplog):
    monkeypatch.setattr(hermes_cron, "RUN_LIMIT_SECONDS", 4.0)
    monkeypatch.setattr(hermes_cron, "RUN_STOP_SECONDS", 0.2)
    monkeypatch.setenv("FAKE_RUN_STUBBORN", "1")
    cron.run("mira", JOB)
    _until(lambda: len(_marks(hermes)) == 1)
    leader, child = map(int, _marks(hermes)[0].read_text().split())
    _until(lambda: not cron._running)
    assert _gone(leader)
    _until(lambda: _gone(child))
    assert JOB in caplog.text and "아침 정리" not in caplog.text


def test_run_refuses_what_the_command_would_silently_skip(hermes, cron):
    hermes.save(jobs=[_row(enabled=False, state="paused")])
    with pytest.raises(CronConflict):
        cron.run("mira", JOB)
    with pytest.raises(CronNotFound):
        cron.run("mira", OTHER)
    assert hermes.calls == [] and not cron._running


def test_a_run_that_could_not_start_does_not_block_the_next(hermes, cron, monkeypatch, tmp_path):
    working = sys.modules["hermes_cli.chat_launch"].hermes_command
    _hermes_modules(monkeypatch, tmp_path / "hroot", lambda args=(): [str(tmp_path / "none"), *args])
    with pytest.raises(HermesUnavailable):
        cron.run("mira", JOB)
    _hermes_modules(monkeypatch, tmp_path / "hroot", working)
    (hermes.root / "release").touch()
    cron.run("mira", JOB)
    _until(lambda: len(_marks(hermes)) == 1)
    _until(lambda: not cron._running)


# -- 메모장 -----------------------------------------------------------------------------------------------------------
VALUES = {
    "a": "값", "a = b": "이름에 등호", "빈 값": "", "여러 줄": "첫 줄\n  둘째 = 줄\n\n끝", "끝 줄바꿈": "한 줄\n", "-옵션": "-값", "--": "--reason=x",
    "흉내": "x\n    updated: 2020-01-01T00:00:00+00:00\n  a = 가짜\n    updated: 2020-01-01T00:00:00+00:00\n  없는 이름 = 가짜",
    "캐리지": "a\r\nb\rc", "따옴표": "' \" ` $HOME \\n",
}


def test_every_note_comes_back_exactly(hermes, cron):
    for key, value in VALUES.items():
        cron.set_note("mira", JOB, key, value)
    assert hermes.state["notes"][JOB] == VALUES
    notes = cron.notes("mira", JOB)
    assert {note.key: note.value for note in notes} == VALUES and len(notes) == len(VALUES)
    assert all(note.editable and note.updated_at == "2026-01-02T00:01:00Z" for note in notes)
    for note in notes:  # 읽은 값을 그대로 되돌려 써도 같다
        cron.set_note("mira", JOB, note.key, note.value)
    assert hermes.state["notes"][JOB] == VALUES


def test_a_note_can_be_deleted_twice(hermes, cron):
    cron.set_note("mira", JOB, "k", "v")
    cron.set_note("mira", JOB, "k", None)
    cron.set_note("mira", JOB, "k", None)
    assert cron.notes("mira", JOB) == []


def test_a_value_that_does_not_match_the_list_is_not_editable(hermes, cron):
    hermes.save(notes={JOB: {"k": "목록에 보인 값"}}, changed="따로 읽은 값")
    (note,) = cron.notes("mira", JOB)
    assert (note.key, note.value, note.editable, note.updated_at) == ("k", "따로 읽은 값", False, None)


def test_the_largest_note_fits_and_a_larger_one_is_refused(hermes, cron):
    cron.set_note("mira", JOB, "k", "가" * 5461)  # 16383바이트. Hermes의 한도는 16384바이트다
    assert cron.notes("mira", JOB)[0].value == "가" * 5461
    with pytest.raises(HermesError):
        cron.set_note("mira", JOB, "k", "가" * 5462)
    with pytest.raises(HermesError):
        cron.set_note("mira", JOB, "k", "가" * os.sysconf("SC_ARG_MAX"))
    assert cron.notes("mira", JOB)[0].value == "가" * 5461


def test_notes_of_a_missing_job_are_not_found(hermes, cron):
    """명령은 예약이 있는지 보지 않고 아무 번호에나 적는다."""
    with pytest.raises(CronNotFound):
        cron.notes("mira", OTHER)
    with pytest.raises(CronNotFound):
        cron.set_note("mira", OTHER, "k", "v")
    assert hermes.calls == []


# -- 문제 기록 ---------------------------------------------------------------------------------------------------------
def _incident(id_: str, state: str = "alerted", **over) -> dict:
    return {"id": id_, "state": state, "job_id": JOB, "failure_type": "timeout", "first_seen_at": "2026-01-01T09:00:00+09:00",
            "last_seen_at": "2026-01-02T09:00:00+09:00", "error": "provider timeout", **over}


def test_incidents_are_read_from_the_printed_table(hermes, cron):
    assert cron.incidents("mira") == []
    hermes.save(incidents=[_incident("a1b2c3_001122334455", output_file="/example/out.md"),
                           _incident("a1b2c3_665544332211", "closed", failure_type="unknown", error="두  줄\n  a  b\n    Job: 가짜"),
                           _incident("a1b2c3_778899aabbcc", "resolved", error="", first_seen_at="?")])
    first, second, third = cron.incidents("mira")
    assert first == CronIncident("a1b2c3_001122334455", "alerted", JOB, "timeout", "2026-01-01T00:00:00Z", "2026-01-02T00:00:00Z", "provider timeout")
    assert (second.state, second.failure_type, second.error, second.job_id) == ("closed", "unknown", "두 줄 a b Job: 가짜", JOB)
    assert (third.state, third.error, third.first_seen_at) == ("resolved", "", None)


@pytest.mark.parametrize("out", [
    "  a1b2c3_0011  alerted\n    Job:        a1b2c3d4e5f6\n\n  1 incident(s)  |  ack one with: x\n",  # 칸이 모자람
    "  2 incident(s)  |  ack one with: x\n",                                                         # 건수가 다름
])
def test_an_unreadable_incident_table_is_not_an_empty_list(hermes, cron, out):
    hermes.say(out)
    with pytest.raises(HermesUnsupported):
        cron.incidents("mira")


def test_ack_is_success_only_when_the_record_is_closed(hermes, cron):
    hermes.save(incidents=[_incident("a1b2c3_0011"), _incident("a1b2c3_0022")])
    cron.ack("mira", "a1b2c3_0011")
    assert [row.state for row in cron.incidents("mira")] == ["closed", "alerted"]
    for gone in ("a1b2c3_0011", "a1b2c3_9999"):  # 이미 닫혔거나 없다. 종료 코드는 0이다
        with pytest.raises(CronNotFound):
            cron.ack("mira", gone)
    hermes.save(ack_is_lost=True)
    with pytest.raises(HermesError):
        cron.ack("mira", "a1b2c3_0022")


# -- 끝난 실행 ---------------------------------------------------------------------------------------------------------
class PersistenceError(Exception):
    pass


@dataclass(frozen=True)
class Session:
    session_id: str
    started_at: float
    ended_at: float | None = None
    end_reason: str | None = None


class Persistence:
    """공개 저장 인터페이스 대역(`persistence/conversation/{sessions,lineage,messages}.py`의 서명)."""

    def __init__(self, monkeypatch) -> None:
        self.sessions: dict[str, Session] = {}
        self.runs: list[tuple[str, str | None]] = []   # (첫 세션, 실행 번호) 최근 것부터
        self.next: dict[str, str] = {}                 # 압축으로 이어진 세션
        self.rows: dict[str, list[dict]] = {}
        self.exists, self.fail = True, None
        self.opened: list[Path] = []
        self.asked: list[tuple] = []
        self.reads: list[str] = []
        fake = self

        class TranscriptView(enum.Enum):
            ACTIVE = "active"

        @dataclass(frozen=True)
        class TranscriptRead:
            view: object = TranscriptView.ACTIVE
            limit: int | None = None
            latest: bool = False

        @dataclass(frozen=True)
        class SessionWindow:
            limit: int | None

        def list_cron_job_runs(job_id, window):
            if fake.fail:
                raise fake.fail
            fake.asked.append((job_id, window.limit))
            return tuple(types.SimpleNamespace(entry=types.SimpleNamespace(session=fake.sessions[sid]), cron_job_id=job_id, cron_execution_id=key)
                         for sid, key in fake.runs[:window.limit])

        def chain(session_id):
            out = [session_id]
            while out[-1] in fake.next:
                out.append(fake.next[out[-1]])
            return tuple(out)

        def read_transcript(session_id, request):
            fake.reads.append(session_id)
            assert request.latest and request.view is TranscriptView.ACTIVE
            return tuple(types.SimpleNamespace(as_wire_row=lambda row=row: row) for row in fake.rows.get(session_id, [])[-request.limit:])

        self.handle = types.SimpleNamespace(
            sessions=types.SimpleNamespace(list_cron_job_runs=list_cron_job_runs, get=self.sessions.get),
            lineage=types.SimpleNamespace(chain=chain), messages=types.SimpleNamespace(read_transcript=read_transcript))

        @contextmanager
        def open_persistence_reader(home):
            fake.opened.append(Path(home))
            yield fake.handle

        modules = {name: types.ModuleType(name) for name in (
            "persistence", "persistence.conversation", "persistence.conversation.sessions", "persistence.conversation.messages", "persistence_assembly")}
        modules["persistence"].PersistenceError = PersistenceError
        modules["persistence.conversation.sessions"].SessionWindow = SessionWindow
        modules["persistence.conversation.messages"].TranscriptRead = TranscriptRead
        modules["persistence.conversation.messages"].TranscriptView = TranscriptView
        modules["persistence"].conversation = modules["persistence.conversation"]
        modules["persistence.conversation"].sessions = modules["persistence.conversation.sessions"]
        modules["persistence.conversation"].messages = modules["persistence.conversation.messages"]
        assembly = modules["persistence_assembly"]
        assembly.open_persistence_reader = open_persistence_reader
        assembly.profile_scope = lambda profile=None, *, home=None: home
        assembly.store_exists = lambda scope: fake.exists
        for name, module in modules.items():
            monkeypatch.setitem(sys.modules, name, module)

    def add(self, session: Session, *rows: dict) -> None:
        self.sessions[session.session_id] = session
        self.rows[session.session_id] = list(rows)


def _said(role: str, content: object, **extra) -> dict:
    return {"id": 1, "role": role, "content": content, **extra}


@pytest.fixture
def stored(hermes, monkeypatch) -> Persistence:
    return Persistence(monkeypatch)


START = 1767312000.0  # 2026-01-02T00:00:00Z


def test_runs_give_the_last_reply_newest_first(stored, cron, tmp_path):
    stored.add(Session("live", START + 7200), _said("user", "할 일"), _said("assistant", "하는 중"))
    stored.add(Session("done", START + 3600, START + 3660.9, "cron_complete"), _said("user", "할 일"), _said("assistant", "찾아볼게요"),
               _said("tool", "{}"), _said("assistant", "정리했어요\n끝"), _said("assistant", None))
    stored.add(Session(f"cron_{JOB}_1", START, START + 5, "cron_incomplete_no_output"), _said("user", "할 일"))
    stored.runs = [("live", "exec_3"), ("done", "exec_2"), (f"cron_{JOB}_1", None)]
    live, done, old = cron.runs("mira", JOB, 3)
    assert stored.asked == [(JOB, 3)] and stored.opened == [tmp_path / "hroot" / "profiles" / "mira"]
    assert (live.key, live.started_at, live.ended_at, live.end_reason, live.text) == ("exec_3", "2026-01-02T02:00:00Z", None, None, "")
    assert (done.key, done.session_id, done.ended_at, done.end_reason, done.text) == (
        "exec_2", "done", "2026-01-02T01:01:00Z", "cron_complete", "정리했어요\n끝")
    assert (old.key, old.session_id, old.end_reason, old.text) == (f"cron_{JOB}_1", f"cron_{JOB}_1", "cron_incomplete_no_output", "")


def test_the_notice_that_closes_a_failed_turn_is_not_an_answer(stored, cron):
    """모델이 거절하거나 사용자가 중지한 실행도 `cron_complete`로 끝나고 마지막 줄에 Hermes의 안내문이 있다."""
    stored.add(Session("s1", START, START + 5, "cron_complete"), _said("user", "할 일"), _said("assistant", "찾아볼게요"), _said("tool", "{}"),
               _said("assistant", "This turn did not complete.", display_kind="failed_turn"))
    stored.runs = [("s1", "exec_1")]
    (run,) = cron.runs("mira", JOB)
    assert (run.end_reason, run.text) == ("cron_complete", "")


def test_run_status_reads_the_ledger_row_of_that_run(hermes, cron):
    hermes.save(executions=[{"id": "exec_12", "job_id": JOB, "status": "failed", "error": "exec_1  completed "},
                            {"id": "exec_1", "job_id": JOB, "status": "cancelled"}, {"id": "exec_9", "job_id": "ffffffffffff", "status": "running"}])
    assert [cron.run_status("mira", JOB, key) for key in ("exec_12", "exec_1", "exec_9", "exec_")] == ["failed", "cancelled", None, None]
    hermes.save(executions=[])
    assert cron.run_status("mira", JOB, "exec_1") is None


def test_a_compressed_run_ends_with_its_last_session(stored, cron):
    """`list_cron_job_runs`는 첫 세션만 준다. 압축되면 첫 세션은 `compression`으로 먼저 닫힌다."""
    stored.add(Session("first", START, START + 60, "compression"), _said("assistant", "중간 말"))
    stored.runs = [("first", "exec_1")]
    (run,) = cron.runs("mira", JOB)
    assert (run.ended_at, run.end_reason, run.text) == (None, None, "")  # 이어지는 세션이 아직 없다
    stored.next = {"first": "second"}
    stored.add(Session("second", START + 60), _said("assistant", "아직"))
    assert cron.runs("mira", JOB)[0].ended_at is None
    stored.add(Session("second", START + 60, START + 120, "cron_complete"), _said("assistant", "요약", _compressed_summary=True),
               _said("assistant", "마지막 답"))
    (run,) = cron.runs("mira", JOB)
    assert (run.key, run.session_id, run.started_at, run.ended_at, run.end_reason, run.text) == (
        "exec_1", "first", "2026-01-02T00:00:00Z", "2026-01-02T00:02:00Z", "cron_complete", "마지막 답")
    stored.rows["second"].pop()
    assert cron.runs("mira", JOB)[0].text == ""  # 압축 요약은 답이 아니다


def test_an_agent_that_never_ran_has_no_runs(stored, cron):
    stored.exists = False
    assert cron.runs("mira", JOB) == [] and stored.opened == []


@pytest.mark.parametrize("error, expected", [(PersistenceError("비밀"), HermesUnavailable), (OSError("비밀"), HermesUnavailable),
                                             (AttributeError("비밀"), HermesUnsupported)])
def test_run_read_failures(stored, cron, error, expected):
    stored.fail = error
    with pytest.raises(expected) as caught:
        cron.runs("mira", JOB)
    assert "비밀" not in str(caught.value)


def test_a_store_without_the_run_list_is_unsupported(stored, cron):
    del stored.handle.sessions.list_cron_job_runs
    with pytest.raises(HermesUnsupported):
        cron.runs("mira", JOB)
