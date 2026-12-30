"""`hermes_cron.HermesCron`의 메모리 대역. 시험 시계로 다음 실행 시각을 계산하고, 호출 앞뒤의 실패를 넣을 수 있다.

- `fail(name, exc, after=False)`: 다음 `name` 호출 한 번이 `exc`로 끝난다. `after=True`면 일은 된 뒤에 답만 잃는다.
- `finish(profile, job_id, text, …)`: 실행 하나가 끝난 것처럼 적는다. `start(…)`은 도는 중인 실행이다.
- `calls`: 부른 순서 그대로의 `(이름, 직원, 예약 번호)`.
- `verified`: 전문 조회(`detail`)를 확인한 판인가. 배포본의 `cron_detail_verified`가 비어 있어 기본은 거짓이고, 그때 조회는 거절된다.
- `no_script`: 신호 스크립트가 아직 없는 직원.
- `fire_due`는 지난 차례를 한 번 실행한다. 놓친 차례 정책과 바뀐 cron식에 맞지 않는 차례의 재계산은 흉내 내지 않는다.
"""

from __future__ import annotations

import re
import secrets
from collections import defaultdict
from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from hejo_app.clock import format_ts, parse_ts
from hejo_app.hermes_cron import (CronConflict, CronDraft, CronIncident, CronJob, CronNotFound, CronNote, CronPast, CronRun,
                                  SignalScriptMissing)
from hejo_app.runner import HermesError, HermesUnsupported

_EVERY = re.compile(r"every (\d+)([mhd])")
_UNIT = {"m": 60, "h": 3600, "d": 86400}
_ONESHOT_GRACE = timedelta(seconds=120)  # Hermes cron/jobs.py의 ONESHOT_GRACE_SECONDS


def _recurring(schedule: str) -> bool:
    return _EVERY.fullmatch(schedule) is not None or len(schedule.split()) == 5


def _preview(prompt: str) -> str:
    return prompt[:100] + ("..." if len(prompt) > 100 else "")


def _listed(job: CronJob) -> CronJob:
    """Hermes 목록의 schedule은 표시용이다. 계산에는 초와 오프셋을 포함한 원본을 쓴다."""
    every = _EVERY.fullmatch(job.schedule)
    if every:
        minutes = int(every[1]) * _UNIT[every[2]] // 60
        return replace(job, schedule=f"every {minutes}m")
    if len(job.schedule.split()) == 5:
        return job
    at = datetime.fromisoformat(job.schedule)
    return replace(job, schedule=f"once at {at:%Y-%m-%d %H:%M}")


def _field(text: str, low: int, high: int) -> set[int]:
    out: set[int] = set()
    for part in text.split(","):
        body, _, step = part.partition("/")
        first, _, last = (f"{low}-{high}" if body == "*" else body).partition("-")
        out |= set(range(int(first), int(last or (high if step else first)) + 1, int(step or 1)))
    return out


def next_run(schedule: str, zone: str | None, now: datetime) -> datetime | None:
    """생성·켜진 채 수정·재개의 다음 시각. 미실행 한 번짜리에는 120초 유예가 있다."""
    every = _EVERY.fullmatch(schedule)
    if every:
        return now + timedelta(seconds=int(every[1]) * _UNIT[every[2]])
    tz = ZoneInfo(zone) if zone else timezone.utc
    if len(schedule.split()) != 5:
        at = datetime.fromisoformat(schedule.replace("Z", "+00:00"))
        at = at if at.tzinfo else at.replace(tzinfo=tz)
        return at if now - at <= _ONESHOT_GRACE else None
    minute, hour, day, month, week = schedule.split()
    minutes, hours = _field(minute, 0, 59), _field(hour, 0, 23)
    days, months, weeks = _field(day, 1, 31), _field(month, 1, 12), {d % 7 for d in _field(week, 0, 7)}
    local = now.astimezone(tz)
    for offset in range(0, 4 * 366):
        date = (local + timedelta(days=offset)).date()
        on_day, on_week = date.day in days, date.isoweekday() % 7 in weeks
        if date.month not in months or not (on_day or on_week if day != "*" and week != "*" else on_day and on_week):
            continue
        for h in sorted(hours):
            for m in sorted(minutes):
                at = datetime(date.year, date.month, date.day, h, m, tzinfo=tz)
                if at > now:
                    return at
    return None


@dataclass
class Stored:
    job: CronJob
    draft: CronDraft
    runs: list[CronRun] = field(default_factory=list)
    notes: dict[str, CronNote] = field(default_factory=dict)


class FakeCron:
    def __init__(self, clock) -> None:
        self.clock = clock
        self.stored: dict[tuple[str, str], Stored] = {}
        self.left: dict[tuple[str, str], list[CronRun]] = {}  # 지운 예약의 실행 기록
        self.incident_rows: dict[str, list[CronIncident]] = defaultdict(list)
        self.calls: list[tuple[str, str, str | None]] = []
        self.cancelled: list[tuple[str, str, str]] = []
        self.statuses: dict[str, str] = {}  # 실행 번호 → 장부 상태. 없으면 `completed`
        self.verified = False
        self.no_script: set[str] = set()
        self._failures: dict[str, list[tuple[Exception, bool]]] = defaultdict(list)

    # -- 시험이 쓰는 것 ------------------------------------------------------------------------------------------
    def fail(self, name: str, exc: Exception, *, after: bool = False, times: int = 1) -> None:
        self._failures[name] += [(exc, after)] * times

    def names(self) -> list[str]:
        return [name for name, _, _ in self.calls]

    def start(self, profile: str, job_id: str, *, key: str | None = None) -> str:
        key = key or f"exec_{secrets.token_hex(4)}"
        self.stored[profile, job_id].runs.insert(0, CronRun(key, f"cron_{key}", format_ts(self.clock.now()), None, None, ""))
        return key

    def finish(self, profile: str, job_id: str, text: str, *, key: str | None = None, end_reason: str | None = "cron_complete") -> str:
        entry = self.stored[profile, job_id]
        found = next((r for r in entry.runs if r.key == key), None) if key else None
        if found is None:
            key = self.start(profile, job_id, key=key)
            found = entry.runs[0]
        now = self.clock.now()
        entry.runs[entry.runs.index(found)] = replace(found, ended_at=format_ts(now), end_reason=end_reason, text=text)
        job = entry.job
        at = job.next_run_at
        # extra_fire.settle은 수동 실행이 끝날 때까지 지나간 차례만 다시 잡는다.
        if job.enabled and at and parse_ts(at) <= now:
            at = format_ts(next_run(job.schedule, entry.draft.timezone, now) if _recurring(job.schedule) else now)
        entry.job = replace(job, next_run_at=at, last_run_at=format_ts(now), last_status="ok" if end_reason == "cron_complete" else "error")
        return found.key

    def fire_due(self, text: str = "정리했어요") -> list[tuple[str, str]]:
        """때가 된 켜진 예약을 모두 한 번씩 실행해 끝낸다(하루 한 번 실행되는지 세는 시험용)."""
        fired = []
        for (profile, job_id), entry in self.stored.items():
            job = entry.job
            if job.enabled and job.next_run_at and parse_ts(job.next_run_at) <= self.clock.now():
                self.finish(profile, job_id, text)
                completed = job.completed + 1
                active = _recurring(job.schedule) and (job.repeat is None or completed < job.repeat)
                entry.job = replace(entry.job, completed=completed, enabled=active, state="scheduled" if active else "completed",
                                    next_run_at=entry.job.next_run_at if active else None)
                entry.draft = replace(entry.draft, completed=completed)
                fired.append((profile, job_id))
        return fired

    # -- HermesCron과 같은 이름 -----------------------------------------------------------------------------------
    def _call(self, name: str, profile: str, job_id: str | None, work):
        self.calls.append((name, profile, job_id))
        failure = self._failures[name].pop(0) if self._failures[name] else None
        if failure and not failure[1]:
            raise failure[0]
        value = work()
        if failure:
            raise failure[0]
        return value

    def _get(self, profile: str, job_id: str) -> Stored:
        entry = self.stored.get((profile, job_id))
        if entry is None:
            raise CronNotFound(job_id)
        return entry

    def jobs(self, profile):
        return self._call("jobs", profile, None, lambda: [_listed(e.job) for (p, _), e in self.stored.items() if p == profile])

    def detail(self, profile, job_id):
        def work():
            entry = self._get(profile, job_id)
            if not self.verified:
                raise HermesUnsupported("전문 조회를 확인하지 않은 판입니다.")
            if entry.draft.signal:
                raise HermesUnsupported("신호 예약은 전문을 읽지 않습니다.")
            if sum(e.job.name == entry.job.name for (p, _), e in self.stored.items() if p == profile) != 1:
                raise HermesUnsupported("같은 이름의 예약이 여럿입니다.")
            return entry.draft

        return self._call("detail", profile, job_id, work)

    def check_signal(self, profile):
        def work():
            if profile in self.no_script:
                raise SignalScriptMissing("신호 스크립트가 없습니다.")

        return self._call("check_signal", profile, None, work)

    def create(self, profile, draft, reason):
        def work():
            if draft.signal and profile in self.no_script:
                raise SignalScriptMissing("신호 스크립트가 없습니다.")
            try:
                due = next_run(draft.schedule, draft.timezone, self.clock.now())
            except ValueError:
                raise HermesError("일정을 읽을 수 없습니다.") from None
            if due is None:
                raise CronPast("지난 시각입니다.")
            job_id = secrets.token_hex(6)
            if draft.signal and (draft.prompt or draft.workdir or draft.name != {"finance": "금융 예약", "artifact": "아티팩트 새로 만들기"}.get(draft.signal)):
                raise HermesError("신호 예약 설정이 올바르지 않습니다.")
            total = draft.repeat if _recurring(draft.schedule) else 1
            job = CronJob(job_id, draft.name, draft.schedule, enabled=False, state="paused",
                          paused_at=format_ts(self.clock.now()), paused_reason=reason, prompt_preview=_preview(draft.prompt),
                          timezone=draft.timezone, no_agent=bool(draft.signal), script="hejo-signal.py" if draft.signal else None,
                          repeat=total, completed=draft.completed)
            self.stored[profile, job_id] = Stored(job, replace(draft, repeat=total, catch_up=True if draft.signal else draft.catch_up))
            return job_id

        return self._call("create", profile, None, work)

    def edit(self, profile, job_id, changes, *, signal=False):
        def work():
            entry = self._get(profile, job_id)
            if signal and entry.job.conflicts_with_signal:
                raise CronConflict(job_id)
            updates = dict(changes)
            if (signal or entry.draft.signal) and ({"name", "prompt", "grace_minutes"}.intersection(updates)
                                       or updates.get("catch_up", True) not in (True, "on")):
                raise HermesUnsupported("신호의 내용이나 놓친 차례 설정은 바꿀 수 없습니다.")
            if updates.get("grace_minutes") not in (None, "") and len(entry.job.schedule.split()) != 5:
                raise HermesError("Failed to update job: grace_minutes only applies to cron schedules.")
            if "schedule" in updates:
                self._check_active(entry.job)
                if len(updates["schedule"].split()) != 5:
                    updates["grace_minutes"] = None
                if not _recurring(updates["schedule"]):
                    updates.setdefault("repeat", 1)
                elif not _recurring(entry.job.schedule) and entry.job.repeat == 1:
                    updates.setdefault("repeat", None)
            try:
                for key in ("repeat", "grace_minutes"):
                    if key in updates:
                        updates[key] = None if updates[key] in (None, "") else int(updates[key])
                if "catch_up" in updates and isinstance(updates["catch_up"], str):
                    updates["catch_up"] = {"on": True, "off": False, "": None}[updates["catch_up"]]
                draft = replace(entry.draft, **updates)
                job = replace(entry.job, name=draft.name, schedule=draft.schedule, timezone=draft.timezone,
                              prompt_preview=_preview(draft.prompt), repeat=draft.repeat)
                if "schedule" in updates:
                    due = next_run(job.schedule, draft.timezone, self.clock.now())
                    if job.enabled:
                        if due is None:
                            raise HermesError("지난 시각입니다.")
                        job = replace(job, next_run_at=format_ts(due))
            except (KeyError, ValueError):
                raise HermesError("일정을 읽을 수 없습니다.") from None
            entry.draft, entry.job = draft, job

        return self._call("edit", profile, job_id, work)

    @staticmethod
    def _check_active(job: CronJob) -> None:
        if job.state == "completed" or (job.state == "error" and not _recurring(job.schedule)):
            raise CronConflict(job.id)

    def pause(self, profile, job_id):
        def work():
            entry = self._get(profile, job_id)
            self._check_active(entry.job)
            entry.job = replace(entry.job, enabled=False, state="paused", paused_at=format_ts(self.clock.now()), paused_reason=None)

        return self._call("pause", profile, job_id, work)

    def resume(self, profile, job_id, *, signal=False):
        def work():
            entry = self._get(profile, job_id)
            if signal and entry.job.conflicts_with_signal:
                raise CronConflict(job_id)
            if (signal or entry.draft.signal) and profile in self.no_script:
                raise SignalScriptMissing("신호 스크립트가 없습니다.")
            # Hermes resume_job은 반복 예약의 지난 차례를 보존한다. 실행 여부는 그 뒤의 점검이 정한다.
            now, job = self.clock.now(), entry.job
            due = parse_ts(job.next_run_at) if _recurring(job.schedule) and job.next_run_at else None
            if due is None or due > now:
                due = next_run(job.schedule, entry.draft.timezone, now)
            if due is None:
                raise CronPast("지난 시각입니다.")
            # resume_job은 한 번짜리 유예를 먼저 검사하고 update_job에서 완료 상태를 거절한다.
            self._check_active(job)
            entry.job = replace(entry.job, enabled=True, state="scheduled", paused_at=None, paused_reason=None, next_run_at=format_ts(due))

        return self._call("resume", profile, job_id, work)

    def remove(self, profile, job_id):
        def work():
            self.left[profile, job_id] = self._get(profile, job_id).runs
            del self.stored[profile, job_id]

        return self._call("remove", profile, job_id, work)

    def run(self, profile, job_id):
        def work():
            if not self._get(profile, job_id).job.enabled:
                raise CronConflict(job_id)
            self.start(profile, job_id)

        return self._call("run", profile, job_id, work)

    def cancel(self, profile, job_id, reason):
        def work():
            running = [r for r in self._get(profile, job_id).runs if r.ended_at is None]
            if not running:
                return False
            self.cancelled.append((profile, job_id, reason))
            return True

        return self._call("cancel", profile, job_id, work)

    def rearm(self, profile, job_id, at):
        def work():
            entry = self._get(profile, job_id)
            if entry.job.state != "completed" or _recurring(entry.job.schedule):
                raise CronConflict(job_id)
            when = format_ts(datetime.fromisoformat(at.replace("Z", "+00:00")))
            entry.draft = replace(entry.draft, schedule=at, repeat=1, completed=0)
            entry.job = replace(entry.job, enabled=True, state="scheduled", schedule=at, next_run_at=when, repeat=1, completed=0)
            return when

        return self._call("rearm", profile, job_id, work)

    def notes(self, profile, job_id):
        return self._call("notes", profile, job_id, lambda: list(self._get(profile, job_id).notes.values()))

    def set_note(self, profile, job_id, key, value):
        def work():
            notes = self._get(profile, job_id).notes
            if value is None:
                notes.pop(key, None)
            else:
                notes[key] = CronNote(key, value, format_ts(self.clock.now()))

        return self._call("set_note", profile, job_id, work)

    def incidents(self, profile):
        return self._call("incidents", profile, None, lambda: list(self.incident_rows[profile]))

    def ack(self, profile, incident_id):
        def work():
            rows = self.incident_rows[profile]
            for index, row in enumerate(rows):
                if row.id == incident_id and row.state != "closed":
                    rows[index] = replace(row, state="closed")
                    return
            raise CronNotFound(incident_id)

        return self._call("ack", profile, None, work)

    def run_status(self, profile, job_id, key):
        return self._call("run_status", profile, job_id, lambda: self.statuses.get(key, "completed"))

    def runs(self, profile, job_id, limit=20):
        """실제처럼 지운 예약의 실행도 남아 있고, 모르는 예약에는 빈 목록을 준다."""
        entry = self.stored.get((profile, job_id))
        kept = entry.runs if entry else self.left.get((profile, job_id), [])
        return self._call("runs", profile, job_id, lambda: list(kept[:limit]))
