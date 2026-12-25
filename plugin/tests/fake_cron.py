"""`hermes_cron.HermesCron`의 메모리 대역. 시험 시계로 다음 실행 시각을 계산하고, 호출 앞뒤의 실패를 넣을 수 있다.

- `fail(name, exc, after=False)`: 다음 `name` 호출 한 번이 `exc`로 끝난다. `after=True`면 일은 된 뒤에 답만 잃는다.
- `finish(profile, job_id, text, …)`: 실행 하나가 끝난 것처럼 적는다. `start(…)`은 도는 중인 실행이다.
- `calls`: 부른 순서 그대로의 `(이름, 직원, 예약 번호)`.
"""

from __future__ import annotations

import re
import secrets
from collections import defaultdict
from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from hejo_app.clock import format_ts, parse_ts
from hejo_app.hermes_cron import CronConflict, CronDraft, CronIncident, CronJob, CronNotFound, CronNote, CronRun
from hejo_app.runner import HermesError

_EVERY = re.compile(r"every (\d+)([mhd])")
_UNIT = {"m": 60, "h": 3600, "d": 86400}


def _field(text: str, low: int, high: int) -> set[int]:
    out: set[int] = set()
    for part in text.split(","):
        body, _, step = part.partition("/")
        first, _, last = (f"{low}-{high}" if body == "*" else body).partition("-")
        out |= set(range(int(first), int(last or (high if step else first)) + 1, int(step or 1)))
    return out


def next_run(schedule: str, zone: str | None, now: datetime) -> datetime | None:
    """`now` 뒤의 첫 실행 시각. 지난 한 번짜리면 `None`."""
    every = _EVERY.fullmatch(schedule)
    if every:
        return now + timedelta(seconds=int(every[1]) * _UNIT[every[2]])
    tz = ZoneInfo(zone) if zone else timezone.utc
    if len(schedule.split()) != 5:
        at = datetime.fromisoformat(schedule.replace("Z", "+00:00"))
        at = at if at.tzinfo else at.replace(tzinfo=tz)
        return at if at > now else None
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
        entry.runs[entry.runs.index(found)] = replace(found, ended_at=format_ts(self.clock.now()), end_reason=end_reason, text=text)
        return found.key

    def fire_due(self, text: str = "정리했어요") -> list[tuple[str, str]]:
        """때가 된 켜진 예약을 모두 한 번씩 실행해 끝낸다(하루 한 번 실행되는지 세는 시험용)."""
        fired = []
        for (profile, job_id), entry in self.stored.items():
            job = entry.job
            if job.enabled and job.next_run_at and parse_ts(job.next_run_at) <= self.clock.now():
                self.finish(profile, job_id, text)
                after = next_run(job.schedule, entry.draft.timezone, self.clock.now())
                entry.job = replace(job, last_run_at=format_ts(self.clock.now()), last_status="ok", enabled=after is not None,
                                    state="scheduled" if after else "completed", next_run_at=format_ts(after) if after else None)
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
        return self._call("jobs", profile, None, lambda: [e.job for (p, _), e in self.stored.items() if p == profile])

    def create(self, profile, draft, reason):
        def work():
            try:
                due = next_run(draft.schedule, draft.timezone, self.clock.now())
            except ValueError:
                raise HermesError("일정을 읽을 수 없습니다.") from None
            if due is None:
                raise HermesError("지난 시각입니다.")
            job_id = secrets.token_hex(6)
            job = CronJob(job_id, draft.name, draft.schedule, enabled=False, state="paused",
                          paused_at=format_ts(self.clock.now()), paused_reason=reason)
            self.stored[profile, job_id] = Stored(job, draft)
            return job_id

        return self._call("create", profile, None, work)

    def edit(self, profile, job_id, changes):
        def work():
            entry = self._get(profile, job_id)
            entry.draft = replace(entry.draft, **changes)
            job = replace(entry.job, name=entry.draft.name, schedule=entry.draft.schedule)
            if "schedule" in changes and job.enabled:
                due = next_run(job.schedule, entry.draft.timezone, self.clock.now())
                job = replace(job, next_run_at=format_ts(due) if due else None)
            entry.job = job

        return self._call("edit", profile, job_id, work)

    def pause(self, profile, job_id):
        def work():
            entry = self._get(profile, job_id)
            entry.job = replace(entry.job, enabled=False, state="paused", paused_at=format_ts(self.clock.now()), paused_reason=None,
                                next_run_at=None)

        return self._call("pause", profile, job_id, work)

    def resume(self, profile, job_id):
        def work():
            entry = self._get(profile, job_id)
            due = next_run(entry.job.schedule, entry.draft.timezone, self.clock.now())
            if due is None:
                raise HermesError("지난 시각입니다.")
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
            if entry.job.state != "completed":
                raise CronConflict(job_id)
            when = format_ts(datetime.fromisoformat(at.replace("Z", "+00:00")))
            entry.job = replace(entry.job, enabled=True, state="scheduled", schedule=at, next_run_at=when)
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
