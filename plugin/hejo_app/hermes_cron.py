"""직원별 Hermes 예약(cron)에 닿는 유일한 곳(계약 1.1절, 6절 **예약**).

- 목록은 게이트웨이 `cron.manage`의 `list`, 쓰기와 메모장·문제 기록은 공식 명령 `hermes cron …`, 끝난 실행은 공개 저장 읽기다.
  모두 선택 표면이라 없으면 그 기능만 `HermesUnsupported`로 끝난다.
- 명령에는 `--json`이 없다. 종료 코드만으로 성공으로 보지 않고 정해진 문구나 다시 읽은 목록으로 확인한다.
  읽는 문구는 `hermes_cli/cron.py`의 출력문이며 `v1.0.2`와 `v1.0.6`이 같다.
- 모든 함수는 막히는 호출이다. 웹 루프에서는 `asyncio.to_thread`로 부른다. 명령의 출력, 할 일, 메모 내용은 로그에 남기지 않는다.
"""

from __future__ import annotations

import errno
import inspect
import logging
import os
import re
import signal
import stat
import subprocess
import threading
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, NoReturn

from .clock import format_ts
from .hermes_gateway import load_surface, profile_home, unavailable
from .machines import _kill_group
from .runner import HermesError, HermesUnavailable, HermesUnsupported

COMMAND_SECONDS = 60.0        # 명령 하나(메모장 읽기는 전체)의 제한. Hermes는 예약 파일의 잠금을 30초까지 기다린다
RUN_LIMIT_SECONDS = 3 * 3600  # 떼어 띄운 실행의 최대 시간
RUN_STOP_SECONDS = 10.0       # 넘긴 실행에 끝낼 틈을 주는 시간
STATUS_ROWS = 100             # 실행 하나의 장부 상태를 찾으려고 읽는 행
ANSWER_ROWS = 20              # 마지막 답을 찾으려고 읽는 대화의 끝부분

log = logging.getLogger("hejo_app")

_JOB_ID = re.compile(r"[0-9a-f]{12}")  # 명령은 번호가 없으면 이름으로도 찾으므로 번호 모양만 보낸다
_UPDATED = re.compile(rb"\n    updated: ([^\n]*)(?=\n)")
_INCIDENT_HEAD = re.compile(r"  (\S+)  (\S+)")
_INCIDENT_ROW = re.compile(r"    (Job|Type|First seen|Last seen|Error): *(.*)")
_SIGNAL_SCRIPT = "hejo-signal.py"
_SIGNAL_NAMES = {"finance": "금융 예약", "artifact": "아티팩트 새로 만들기"}


@dataclass(frozen=True)
class CronJob:
    """예약 한 개. 시각은 API 시각(`…Z`)이고 없으면 `None`이다."""

    id: str
    name: str
    schedule: str                      # Hermes가 보여 주는 일정 글자
    enabled: bool = True
    state: str | None = None           # scheduled | paused | completed | error …(Hermes 값 그대로)
    next_run_at: str | None = None
    last_run_at: str | None = None
    last_status: str | None = None
    paused_at: str | None = None
    paused_reason: str | None = None
    prompt_preview: str | None = None
    timezone: str | None = None
    script: str | None = None
    no_agent: bool | None = None  # 목록에서 생략한 판과 명시적으로 모델 실행을 켠 예약을 구별한다.
    repeat: int | None = None
    completed: int = 0

    @property
    def conflicts_with_signal(self) -> bool:
        """등록된 신호가 다른 스크립트나 모델을 실행하게 바뀐 것이 확인되는가."""
        return self.script not in (None, _SIGNAL_SCRIPT) or self.no_agent is False


@dataclass(frozen=True)
class CronDraft:
    """명령에 쓰는 내용. 직원 이전 때 보존하지 못하는 설정은 값 대신 항목 이름만 남긴다."""

    name: str
    prompt: str
    schedule: str                      # cron식 다섯 칸 | ISO-8601 시각 | `every 3h`
    timezone: str | None = None
    workdir: str | None = None
    grace_minutes: int | None = None   # cron식에만 쓴다
    signal: str | None = None
    catch_up: bool | None = None
    repeat: int | None = None          # 총횟수. None이면 무제한
    completed: int = 0
    skills: tuple[str, ...] = ()
    model: str | None = None
    provider: str | None = None
    reasoning_effort: str | None = None
    deliver: str = "local"
    continuity: bool | None = None
    unsupported: tuple[str, ...] = ()


@dataclass(frozen=True)
class CronNote:
    key: str
    value: str
    updated_at: str | None = None
    editable: bool = True              # 거짓이면 값을 정확히 되돌려 쓸 수 없다


@dataclass(frozen=True)
class CronIncident:
    id: str
    state: str                         # detected | alerted | resolved | closed
    job_id: str
    failure_type: str
    first_seen_at: str | None
    last_seen_at: str | None
    error: str


@dataclass(frozen=True)
class CronRun:
    """실행 세션 한 개. `key`는 실행 번호(없으면 세션 id), `text`는 마지막 직원 답이다."""

    key: str
    session_id: str
    started_at: str
    ended_at: str | None
    end_reason: str | None
    text: str
    stopped: bool = False              # 사용자가 중지했다(`HermesCron.run_status`로 알아낸다)
    tip_session_id: str | None = None  # 압축 뒤 이어진 세션. 실행 번호·원래 세션은 바꾸지 않는다


class CronNotFound(Exception):
    """그 직원에게 그 예약(또는 문제 기록)이 없다. HTTP 404 `not_found`."""


class CronConflict(Exception):
    """지금 상태에서 할 수 없다(반복 예약을 되살리기 등). HTTP 409 `conflict`."""


class CronPast(HermesError):
    """한 번짜리의 시각이 지나 Hermes가 켜거나 만들지 않았다."""


class SignalScriptMissing(HermesUnsupported):
    """직원 폴더에 신호 스크립트가 없거나 그대로 믿을 수 없다. 설치하면 된다."""


class HermesCron:
    """실패는 `HermesError`(거절), `HermesUnsupported`(이 Hermes에 없음), `HermesUnavailable`(닿지 못함·응답 없음),
    `CronNotFound`, `CronConflict` 가운데 하나다."""

    def __init__(self, pool: Any) -> None:
        self._pool = pool  # `hermes_gateway.GatewayPool`. `None`이면 언제나 `HermesUnavailable`
        self._lock = threading.Lock()
        self._running: set[tuple[str, str]] = set()  # 떼어 띄워 아직 도는 (직원, 예약)

    # -- 목록 ----------------------------------------------------------------------------------------------------
    def jobs(self, profile: str) -> list[CronJob]:
        """멈춘 것과 끝난 것까지 모두. 다른 직원의 목록이거나 잘렸으면 `HermesError`."""
        self._connected()
        try:
            data = self._pool.call(profile, "cron.manage", {"action": "list", "include_disabled": True, "profile": profile})
        except TimeoutError as exc:
            raise unavailable("Hermes 응답 시간 초과: cron.manage", "rpc_timeout") from exc
        rows = data.get("jobs") if isinstance(data, dict) and data.get("success") is True else None
        # `scoped`가 없으면 게이트웨이를 띄운 직원의 목록일 수 있다
        if not isinstance(rows, list) or data.get("scoped") != profile or data.get("count") != len(rows):
            raise HermesError("Hermes 예약 목록을 확인하지 못했습니다.")
        return [_job(row) for row in rows]

    def _job(self, profile: str, job_id: str) -> CronJob:
        """목록에서 찾은 예약. 메모장처럼 예약이 있는지 스스로 보지 않는 명령의 앞에서 쓴다."""
        found = next((job for job in self.jobs(profile) if job.id == job_id), None)
        if found is None or not _JOB_ID.fullmatch(job_id):
            raise CronNotFound(job_id)
        return found

    def detail(self, profile: str, job_id: str) -> CronDraft:
        """잘린 전문이나 원래 설정이 필요한 일반 예약만, 검증한 판에서만 조회한다."""
        jobs = self.jobs(profile)
        job = next((item for item in jobs if item.id == job_id), None)
        if not job or not _JOB_ID.fullmatch(job_id):
            raise CronNotFound(job_id)
        if not job.name.strip() or job.script == _SIGNAL_SCRIPT:
            raise HermesUnsupported("신호 또는 이름 없는 예약의 전문을 읽을 수 없습니다.")
        if sum(item.name == job.name for item in jobs) != 1:
            raise HermesUnsupported("같은 이름의 예약이 여러 개입니다. 이름을 구별해 주세요.")
        try:
            if _detail_allowed(profile, job.enabled):
                row = _named_job(profile, job.name)
                if (isinstance(row, dict) and row.get("id") == job_id and row.get("name") == job.name
                        and row.get("profile", profile) == profile and row.get("script") != _SIGNAL_SCRIPT):
                    return _draft(row, job)
        except Exception:  # 선택 표면의 오류에는 이름·전문 등이 포함될 수 있다
            pass
        raise HermesUnsupported("이 Hermes에서 예약의 전문과 설정을 안전하게 확인할 수 없습니다.")

    # -- 쓰기 ----------------------------------------------------------------------------------------------------
    def check_signal(self, profile: str) -> None:
        """신호 예약을 만들 수 있는 직원인지 만들기 전에 본다. 아니면 `SignalScriptMissing`."""
        self._connected()
        _check_signal_script(profile)

    def create(self, profile: str, draft: CronDraft, reason: str) -> str:
        """언제나 멈춘 채 만든다(`reason`이 멈춘 이유로 남는다). 예약 번호를 돌려준다."""
        if draft.unsupported:
            raise HermesUnsupported("이 Hermes에서 그대로 만들 수 없는 예약 설정이 있습니다.")
        args = ["create", f"--name={draft.name}", f"--deliver={draft.deliver}", "--paused", f"--paused-reason={reason}"]
        if draft.timezone:
            args.append(f"--timezone={draft.timezone}")
        if draft.signal is not None:
            if (draft.name != _SIGNAL_NAMES.get(draft.signal) or draft.prompt != "" or draft.workdir
                    or draft.deliver != "local" or draft.skills or draft.model or draft.provider
                    or draft.reasoning_effort or draft.continuity):
                raise HermesUnsupported("신호에 허용되지 않은 내용이 있습니다.")
            _check_signal_script(profile)
            args.extend(("--no-agent", f"--script={_SIGNAL_SCRIPT}", "--catch-up=on"))
        else:
            for field in ("workdir", "model", "provider", "reasoning_effort"):
                if value := getattr(draft, field):
                    args.append(f"--{field.replace('_', '-')}={value}")
            args.extend(f"--skill={skill}" for skill in draft.skills)
            if draft.continuity:
                args.append("--continuity")  # 값을 받지 않는다. 끔은 기본값이라 보낼 것이 없다
            if draft.catch_up is not None:
                args.append(f"--catch-up={_switch(draft.catch_up)}")
            if draft.grace_minutes is not None and _is_cron(draft.schedule):
                args.append(f"--grace-minutes={draft.grace_minutes}")
        if draft.repeat is not None:
            args.append(_repeat_option(draft.repeat))
        code, out = self._command(profile, [*args, "--", draft.schedule, draft.prompt])
        made = re.search(r"^Created job: (\S+)$", out, re.M)
        if code != 0 or made is None:
            _refuse(out)
        return made[1]

    def _guard_signal(self, profile: str, job_id: str, registered: bool) -> bool:
        """등록 여부는 HEJO에서 받는다. 목록에 스크립트만 보여도 일반 글을 덮어쓰지 않는다."""
        job = self._job(profile, job_id)
        if registered and job.conflicts_with_signal:
            raise CronConflict(job_id)
        return registered or job.script == _SIGNAL_SCRIPT

    def edit(self, profile: str, job_id: str, changes: dict[str, Any], *, signal: bool = False) -> None:
        """바꿀 값만 보낸다. 임시 일정에서 돌아올 때 원래 횟수와 놓침 설정도 복원한다."""
        is_signal = self._guard_signal(profile, job_id, signal)
        if is_signal and ({"name", "prompt", "grace_minutes"}.intersection(changes)
                          or changes.get("catch_up", True) not in (True, "on")):
            raise HermesUnsupported("신호의 내용이나 놓친 차례 설정은 바꿀 수 없습니다.")
        args = [f"--{field}={changes[field]}" for field in ("name", "prompt", "schedule", "timezone") if field in changes]
        if not is_signal and "schedule" in changes and not _is_cron(changes["schedule"]):
            args.append("--grace-minutes=")  # cron식에만 있는 값이라 함께 비운다
        elif "grace_minutes" in changes:
            grace = changes["grace_minutes"]
            args.append(f"--grace-minutes={grace if grace is not None else ''}")
        if changes.get("repeat") is not None:
            args.append(_repeat_option(changes["repeat"]))
        if changes.get("catch_up") is not None:
            args.append(f"--catch-up={_switch(changes['catch_up'])}")
        self._job_command(profile, job_id, ["edit", *args], rf"^Updated job: {job_id}$")

    def pause(self, profile: str, job_id: str) -> None:
        self._job_command(profile, job_id, ["pause"], rf"^Paused job: .*\({job_id}\)$")

    def resume(self, profile: str, job_id: str, *, signal: bool = False) -> None:
        if self._guard_signal(profile, job_id, signal):
            _check_signal_script(profile)
        self._job_command(profile, job_id, ["resume"], rf"^Resumed job: .*\({job_id}\)$")

    def remove(self, profile: str, job_id: str) -> None:
        self._job_command(profile, job_id, ["remove"], rf"^Removed job: .*\({job_id}\)$")

    def cancel(self, profile: str, job_id: str, reason: str) -> bool:
        """실행 중이 아니면 거짓."""
        args = ["cancel", f"--reason={reason}"] if reason.strip() else ["cancel"]
        out = self._job_command(profile, job_id, args, rf"^(Cancel requested|Nothing to cancel) for .*\({job_id}\)$")
        return out.startswith("Cancel requested")

    def rearm(self, profile: str, job_id: str, at: str) -> str:
        """끝난 한 번짜리를 새 시각으로 되살리고 다음 실행 시각을 돌려준다."""
        if self._job(profile, job_id).state != "completed":  # 명령은 아직 끝나지 않은 한 번짜리도 받는다
            raise CronConflict(job_id)
        out = self._job_command(profile, job_id, ["resume", f"--at={at}"], rf"^Re-armed job: .*\({job_id}\)$")
        due = _api_time(out.rpartition("\n  Next run: ")[2].strip())
        if due is None:
            raise HermesError("Hermes가 예약의 다음 실행 시각을 주지 않았습니다.")
        return due

    # -- 지금 실행 -------------------------------------------------------------------------------------------------
    def run(self, profile: str, job_id: str) -> None:
        """실행을 따로 떼어 시작만 한다. 같은 예약이 이미 떼어 실행 중이면 새로 띄우지 않는다."""
        if not self._job(profile, job_id).enabled:  # 멈춘 예약이면 명령은 실행하지 않고 조용히 끝난다
            raise CronConflict(job_id)
        key = (profile, job_id)
        with self._lock:
            if key in self._running:
                return
            process = _spawn(profile, ["run", "--", job_id], subprocess.DEVNULL)
            self._running.add(key)
        threading.Thread(target=self._watch, args=(key, process), name="hejo-cron-run", daemon=True).start()

    def _watch(self, key: tuple[str, str], process: subprocess.Popen) -> None:
        """실행이 끝나면 프로세스를 거둔다. 제한을 넘기면 끝낸다."""
        try:
            process.wait(RUN_LIMIT_SECONDS)
        except subprocess.TimeoutExpired:
            log.warning("예약 실행이 제한 시간을 넘어 끝냅니다: %s", key[1])
            _stop(process)
        finally:
            with self._lock:
                self._running.discard(key)

    # -- 메모장 ---------------------------------------------------------------------------------------------------
    def notes(self, profile: str, job_id: str) -> list[CronNote]:
        """목록은 여러 줄 값의 경계가 모호하므로 이름만 얻고, 값은 하나씩 따로 읽어 목록의 글자와 맞춰 본다."""
        self._job(profile, job_id)
        deadline = time.monotonic() + COMMAND_SECONDS
        code, listed = self._raw(profile, ["notepad", "--", job_id, "list"], deadline)
        if code != 0:
            _refuse(_text(listed))
        found: dict[str, CronNote] = {}
        done = 0
        for start in (0, *(match.end() + 1 for match in _UPDATED.finditer(listed))):
            if start < done or not listed.startswith(b"  ", start):
                continue
            for key in _note_keys(listed, start):
                value = None if key in found else self._note(profile, job_id, key, deadline)
                if value is None:
                    continue
                entry = b"  " + key.encode() + b" = " + value + b"\n    updated: "
                exact = listed.startswith(entry, start)
                stamp = listed[start + len(entry):].partition(b"\n")[0] if exact else b""
                done = start + len(entry) if exact else done
                found[key] = CronNote(key, _text(value), _api_time(_text(stamp)), exact and _sendable(value))
                break
        return list(found.values())

    def _note(self, profile: str, job_id: str, key: str, deadline: float) -> bytes | None:
        """메모 하나의 값. 그런 이름이 없으면 `None`."""
        code, out = self._raw(profile, ["notepad", "--", job_id, "get", key], deadline)
        if code == 0 and out.endswith(b"\n"):
            return out[:-1]  # 명령이 붙인 줄바꿈 하나
        if code == 1 and out.startswith(b"No notepad key "):
            return None
        _refuse(_text(out))

    def set_note(self, profile: str, job_id: str, key: str, value: str | None) -> None:
        """`value`가 `None`이면 지운다."""
        self._job(profile, job_id)
        if value is None:
            args, done = ["delete", key], (f"Deleted notepad key '{key}' for job {job_id}.", f"No notepad key '{key}' for job {job_id}.")
        else:
            args, done = ["set", key, value], (f"Set notepad key '{key}' for job {job_id}.",)
        _, out = self._command(profile, ["notepad", "--", job_id, *args])
        if not any(line in out for line in done):  # 이미 없는 메모를 지우면 종료 코드가 1이다
            _refuse(out)

    # -- 문제 기록 -------------------------------------------------------------------------------------------------
    def incidents(self, profile: str) -> list[CronIncident]:
        code, out = self._command(profile, ["incidents", "list"])
        if code != 0:
            _refuse(out)
        return _incidents(out)

    def ack(self, profile: str, incident_id: str) -> None:
        _, out = self._command(profile, ["incidents", "ack", "--", incident_id])
        if f"Incident {incident_id} not found or already closed." in out:  # 종료 코드는 0이다
            raise CronNotFound(incident_id)
        if f"Incident {incident_id} acknowledged (closed)." not in out:
            _refuse(out)
        if not any(row.id == incident_id and row.state == "closed" for row in self.incidents(profile)):
            raise HermesError("문제 기록이 확인함으로 바뀌지 않았습니다.")

    # -- 끝난 실행 -------------------------------------------------------------------------------------------------
    def runs(self, profile: str, job_id: str, limit: int = 20) -> list[CronRun]:
        """최근 것부터. 아직 끝나지 않은 실행은 `ended_at`이 `None`이다."""
        self._connected()
        home = profile_home(profile)
        try:
            import persistence  # type: ignore[import-not-found]
            from persistence.conversation import messages as msgs, sessions as sess  # type: ignore[import-not-found]
            from persistence_assembly import open_persistence_reader, profile_scope, store_exists  # type: ignore[import-not-found]
        except ImportError as exc:
            raise unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed") from exc
        try:
            if not store_exists(profile_scope(home=home)):
                return []  # 아직 아무 실행도 없다
            with open_persistence_reader(home) as store:
                tail = msgs.TranscriptRead(view=msgs.TranscriptView.ACTIVE, limit=ANSWER_ROWS, latest=True)
                return [_run(store, entry, tail) for entry in store.sessions.list_cron_job_runs(job_id, sess.SessionWindow(limit=limit))]
        except (AttributeError, TypeError) as exc:  # 공개 이름·서명이 다른 Hermes
            raise HermesUnsupported("이 Hermes에서는 예약의 실행을 읽을 수 없습니다.") from exc
        except persistence.PersistenceError as exc:
            raise unavailable("Hermes의 예약 실행을 읽지 못했습니다.", "db_error") from exc
        except Exception as exc:  # noqa: BLE001 - 읽기 실패는 종류만 남긴다(메시지에 경로가 섞일 수 있다)
            raise unavailable("Hermes의 예약 실행을 읽지 못했습니다.", f"read_{type(exc).__name__}") from exc

    def run_status(self, profile: str, job_id: str, key: str) -> str | None:
        """실행 하나의 장부 상태(`completed`·`failed`·`cancelled`·`running` …). 장부에 없으면 `None`.
        사용자가 중지한 실행도 세션은 실패한 실행과 똑같이 끝난다. 둘은 장부에서만 갈린다."""
        code, out = self._command(profile, ["runs", f"--limit={STATUS_ROWS}", "--", job_id])
        if code != 0:
            _refuse(out, job_id)
        found = re.search(rf"^{re.escape(key)} +(\w+) ", out, re.M)
        return found[1] if found else None

    # -- 명령 실행 -------------------------------------------------------------------------------------------------
    def _connected(self) -> None:
        if self._pool is None:
            raise HermesUnavailable("Hermes 예약에 연결할 수 없습니다.")

    def _job_command(self, profile: str, job_id: str, args: list[str], done: str) -> str:
        """예약 하나를 다루는 명령. 성공 문구(`done`)부터의 출력을 돌려준다. 이름에는 줄바꿈이 있을 수 있다."""
        self._connected()
        if not _JOB_ID.fullmatch(job_id):
            raise CronNotFound(job_id)
        code, out = self._command(profile, [*args, "--", job_id])
        match = re.search(done, out, re.M | re.S)
        if code != 0 or match is None:
            _refuse(out, job_id)
        return out[match.start():]

    def _command(self, profile: str, args: list[str]) -> tuple[int, str]:
        code, out = self._raw(profile, args, time.monotonic() + COMMAND_SECONDS)
        return code, _text(out)

    def _raw(self, profile: str, args: list[str], deadline: float) -> tuple[int, bytes]:
        """`hermes -p <직원> cron <args>`의 종료 코드와 stdout. 시간을 넘기면 자식까지 끝낸다."""
        self._connected()
        process = _spawn(profile, args, subprocess.PIPE)
        try:
            out = process.communicate(timeout=max(0.0, deadline - time.monotonic()))[0]
        except BaseException as exc:
            _kill_group(process)
            if isinstance(exc, subprocess.TimeoutExpired):
                raise unavailable("Hermes 예약 명령의 응답 시간이 지났습니다.", "command_timeout") from None
            raise
        if process.returncode < 0:
            raise unavailable("Hermes 예약 명령이 도중에 끝났습니다.", "command_killed")
        if process.returncode == 2 or out.startswith(b"Unknown cron command"):  # 2는 argparse가 모르는 명령·옵션을 거절한 것
            raise HermesUnsupported("이 Hermes에서 지원하지 않는 예약 명령입니다.")
        return process.returncode, out


def _spawn(profile: str, args: list[str], stdout: int) -> subprocess.Popen:
    """셸 없이 새 세션으로 띄운다. 사용자 글은 `--옵션=값`이나 `--` 뒤에 두어 `-`로 시작해도 옵션으로 읽히지 않는다."""
    try:
        from hermes_cli.chat_launch import hermes_command  # type: ignore[import-not-found]
    except ImportError as exc:
        raise unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed") from exc
    env = {**os.environ, "HERMES_HOME": str(profile_home(profile))}
    try:
        return subprocess.Popen(hermes_command(["-p", profile, "cron", *args]), stdin=subprocess.DEVNULL, stdout=stdout,
                                stderr=subprocess.DEVNULL, env=env, start_new_session=True)
    except ValueError:  # NUL이나 짝 없는 서로게이트. 예외가 글을 담고 있어 잇지 않는다
        raise HermesError("Hermes에 보낼 수 없는 글자가 있습니다.") from None
    except OSError as exc:
        if exc.errno == errno.E2BIG:
            raise HermesError("내용이 너무 길어 Hermes에 보낼 수 없습니다.") from None
        raise unavailable("Hermes 예약 명령을 실행하지 못했습니다.", f"command_{type(exc).__name__}") from exc


def _stop(process: subprocess.Popen) -> None:
    """Hermes가 실행 기록을 정리할 틈을 준 뒤 남은 자식까지 끝낸다."""
    try:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(RUN_STOP_SECONDS)
    except (ProcessLookupError, PermissionError, subprocess.TimeoutExpired):
        pass
    _kill_group(process)


def _refuse(out: str, job_id: str = "") -> NoReturn:
    """실패한 명령의 출력을 예외로 바꾼다. 출력에는 할 일이 섞일 수 있어 예외에 담지 않는다."""
    if job_id and any(text in out for text in (f"Job not found: {job_id}", f"Job with ID or name '{job_id}' not found",
                                               f"Job '{job_id}' not found", f"Failed to remove job '{job_id}'")):
        raise CronNotFound(job_id)
    if any(text in out for text in ("it has finished and has no scheduled", "Cannot activate terminal cron job", "Cannot re-arm ")):
        raise CronConflict(job_id)
    if "in the past" in out:
        raise CronPast("이미 지난 시각입니다.")
    if any(text in out for text in ("Invalid schedule", "Invalid timestamp", "Invalid duration", "Invalid cron expression")):
        raise HermesError("Hermes가 일정을 읽지 못했습니다.")
    raise HermesError("Hermes가 예약 명령을 끝내지 못했습니다.")


def _switch(value: Any) -> str:
    if value is True or value == "on":
        return "on"
    if value is False or value == "off":
        return "off"
    raise HermesError("예약 설정의 켜짐 여부를 읽을 수 없습니다.")


def _repeat_option(value: Any) -> str:
    if not re.fullmatch("[1-9][0-9]*", str(value)):
        raise HermesError("예약의 반복 횟수를 읽을 수 없습니다.")
    return f"--repeat={value}"


def _check_signal_script(profile: str) -> None:
    """설치 때 넣은 파일만 쓴다. 각 폴더부터 링크를 따라가지 않고 연다."""
    home = profile_home(profile)
    source = Path(__file__).parent / "schedules" / _SIGNAL_SCRIPT
    parts = [home] if profile == "default" else [home.parent.parent, "profiles", home.name]
    error = "직원 폴더에서 안전한 예약 신호 파일을 확인할 수 없습니다. 설치 상태를 확인해 주세요."
    fd = None
    try:
        expected = source.read_bytes()
        for part in [*parts, "scripts", _SIGNAL_SCRIPT]:
            is_file = part == _SIGNAL_SCRIPT
            flags = os.O_RDONLY | os.O_NOFOLLOW | (os.O_NONBLOCK if is_file else os.O_DIRECTORY)
            opened = os.open(part, flags, dir_fd=fd)
            if fd is not None:
                os.close(fd)
            fd = opened
            info = os.fstat(fd)
            if (info.st_uid != os.getuid() or info.st_mode & 0o022
                    or (is_file and (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1))):
                raise SignalScriptMissing(error)
        if os.read(fd, len(expected) + 1) == expected:
            return
    except OSError:
        pass
    finally:
        if fd is not None:
            os.close(fd)
    raise SignalScriptMissing(error)


def _detail_allowed(profile: str, enabled: bool) -> bool:
    """AC-C13을 통과한 판만 허용한다. 켜진 예약이면 기본 실행기 확인도 필요하다."""
    from hermes_cli.version_info import hermes_user_agent  # type: ignore[import-not-found]

    version = str(hermes_user_agent()).partition("/")[2].strip().removeprefix("v")
    if not version or version not in load_surface()["cron_detail_verified"]:
        return False
    if not enabled:
        return True
    from hermes_cli.config import read_user_config_raw  # type: ignore[import-not-found]

    config = read_user_config_raw(profile_home(profile) / "config.yaml")
    cron = config.get("cron") if isinstance(config, dict) else None
    provider = cron.get("provider") if isinstance(cron, dict) else None
    # Hermes `cron/scheduler_provider.py`의 `resolve_cron_scheduler`가 내장 실행기로 읽는 값
    return str(provider or "").strip() in ("", "builtin", "in-process", "inprocess")


def _named_job(profile: str, name: str) -> Any:
    """그 직원의 홈을 지정한다. 빈 일정은 조회 사이의 삭제가 생성으로 이어지지 않게 한다."""
    from cron.plugin_api import ensure_named_job  # type: ignore[import-not-found]

    params = inspect.signature(ensure_named_job).parameters
    key = next((k for k in ("hermes_home", "profile_home", "home") if k in params), "home")
    return ensure_named_job(**{key: profile_home(profile)}, name=name, schedule="", prompt="")


def _draft(row: dict[str, Any], job: CronJob) -> CronDraft:
    """표시에 잘린 초·오프셋은 원본에서만 읽는다. 복사할 수 없는 값은 이름만 보낸다."""
    prompt = row["prompt"]
    if not isinstance(prompt, str) or (job.prompt_preview is not None and
            job.prompt_preview != prompt[:100] + ("..." if len(prompt) > 100 else "")):
        raise ValueError
    source, repeat = row["schedule"], row["repeat"]
    if source["kind"] == "interval":
        schedule = f"every {int(source['minutes'])}m"
    elif source["kind"] == "once":
        schedule = source["run_at"]
    elif source["kind"] == "cron":
        schedule = source["expr"]
    else:
        raise ValueError
    total, completed = repeat["times"], repeat["completed"]
    if ((total is not None and (type(total) is not int or total <= 0))
            or type(completed) is not int or completed < 0 or not isinstance(schedule, str) or not schedule):
        raise ValueError
    unsupported = [field for field in ("script", "no_agent", "monitor_script", "monitor_url", "interpreter",
                                        "failure_deliver", "base_url", "origin", "attach_to_session")
                   if row.get(field)]
    if row.get("enabled_toolsets") is not None:
        unsupported.append("enabled_toolsets")
    context = row.get("context_from")
    if context and context != ["self"]:
        unsupported.append("context_from")
    skills = row.get("skills") or ([row["skill"]] if row.get("skill") else [])
    deliver = row.get("deliver", "local")
    if isinstance(deliver, list):
        deliver = ",".join(deliver)
    if (not isinstance(skills, list) or not all(isinstance(skill, str) for skill in skills)
            or not isinstance(deliver, str) or not deliver):
        raise ValueError
    return CronDraft(job.name, prompt, schedule, timezone=row.get("timezone"), workdir=row.get("workdir"),
                     grace_minutes=row.get("grace_minutes"), catch_up=row.get("catch_up"), repeat=total, completed=completed,
                     skills=tuple(skills), model=row.get("model"), provider=row.get("provider"),
                     reasoning_effort=row.get("reasoning_effort"), deliver=deliver,
                     continuity=True if context == ["self"] else None, unsupported=tuple(unsupported))


def _is_cron(schedule: str) -> bool:
    return len(schedule.split()) == 5


def _text(data: bytes) -> str:
    return data.decode("utf-8", "replace")


def _sendable(value: bytes) -> bool:
    """명령의 인자로 똑같이 다시 보낼 수 있는 값인가."""
    try:
        return "\0" not in value.decode("utf-8")
    except UnicodeDecodeError:
        return False


def _api_time(value: Any) -> str | None:
    """Hermes의 ISO-8601 시각 → API 시각. 오프셋이 없으면 Hermes와 같이 이 컴퓨터의 시각으로 읽는다."""
    try:
        return format_ts(datetime.fromisoformat(value)) if isinstance(value, str) else None
    except (ValueError, OverflowError):
        return None


def _job(row: Any) -> CronJob:
    if not isinstance(row, dict) or not isinstance(row.get("job_id"), str):
        raise HermesError("Hermes 예약 목록을 확인하지 못했습니다.")
    completed, total = _repeat(str(row.get("repeat")))
    return CronJob(
        id=row["job_id"], name=str(row.get("name") or ""), schedule=str(row.get("schedule") or ""), enabled=row.get("enabled") is not False,
        state=row.get("state"), next_run_at=_api_time(row.get("next_run_at")), last_run_at=_api_time(row.get("last_run_at")),
        last_status=row.get("last_status"), paused_at=_api_time(row.get("paused_at")), paused_reason=row.get("paused_reason"),
        prompt_preview=row.get("prompt_preview"), timezone=row.get("timezone"), script=row.get("script"),
        no_agent=None if "no_agent" not in row else row["no_agent"] is True,
        repeat=total, completed=completed)


def _repeat(shown: str) -> tuple[int, int | None]:
    """목록의 반복 표시 → (실행한 횟수, 총횟수). Hermes `cron/job_args.py`의 `_repeat_display`와 같은 모양이다."""
    if shown == "once":
        return 0, 1
    if counts := re.fullmatch(r"(\d+)\s*/\s*(\d+)", shown):
        return int(counts[1]), int(counts[2])
    if times := re.fullmatch(r"(\d+) times", shown):
        return 0, int(times[1])
    return 0, None  # forever


def _note_keys(listed: bytes, start: int) -> list[str]:
    """`  이름 = 값` 줄에서 이름일 수 있는 것을 짧은 것부터. 이름에도 ` = `가 있을 수 있다."""
    line = listed[start + 2:].partition(b"\n")[0]
    return [_text(line[:match.start()]) for match in re.finditer(rb"(?= = )", line) if match.start()]


def _incidents(out: str) -> list[CronIncident]:
    """`hermes cron incidents`의 출력. 끝줄의 건수와 다르면 읽을 수 없는 모양이다."""
    if "No cron failure incidents recorded." in out:
        return []
    heads: list[tuple[str, str]] = []
    rows: list[dict[str, str]] = []
    for line in out.split("\n"):
        if head := _INCIDENT_HEAD.fullmatch(line):
            heads.append((head[1], head[2]))
            rows.append({})
        elif rows and (row := _INCIDENT_ROW.fullmatch(line)):
            rows[-1][row[1]] = row[2]
    total = re.search(r"^  (\d+) incident\(s\)", out, re.M)
    if total is None or int(total[1]) != len(rows) or any(len(row) != 5 for row in rows):
        raise HermesUnsupported("이 Hermes의 문제 기록을 읽을 수 없습니다.")
    return [CronIncident(id=head[0], state=head[1], job_id=row["Job"], failure_type=row["Type"], first_seen_at=_api_time(row["First seen"]),
                         last_seen_at=_api_time(row["Last seen"]), error=row["Error"]) for head, row in zip(heads, rows)]


def _run(store: Any, entry: Any, tail: Any) -> CronRun:
    """대화가 길어 압축되면 실행은 다음 세션으로 이어진다. 끝난 시각과 답은 마지막 세션에 있다."""
    first = entry.entry.session
    session_id = str(first.session_id)
    last_id = (store.lineage.chain(session_id) or (session_id,))[-1]
    last = store.sessions.get(last_id) or first
    ended = last.ended_at is not None and last.end_reason != "compression"  # 압축 직후에는 이어지는 세션이 아직 없을 수 있다
    return CronRun(
        key=str(entry.cron_execution_id or session_id), session_id=session_id, started_at=_epoch(first.started_at),
        ended_at=_epoch(last.ended_at) if ended else None, end_reason=last.end_reason if ended else None,
        text=_answer(store.messages.read_transcript(last_id, tail)) if ended else "", tip_session_id=str(last.session_id))


def _epoch(value: Any) -> str:
    return format_ts(datetime.fromtimestamp(float(value or 0), timezone.utc))


def _answer(rows: Any) -> str:
    for record in reversed(rows):
        row = record.as_wire_row()
        if row.get("display_kind") == "failed_turn":  # Hermes가 실패한 차례를 닫은 안내문이다. 그 앞의 글도 답이 아니다
            return ""
        text = row.get("content")
        if row.get("role") == "assistant" and isinstance(text, str) and text.strip() and not row.get("_compressed_summary"):
            return text
    return ""
