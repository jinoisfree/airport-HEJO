"""시작 기준과 실제 첫 차례, 첫 차례 대기와 사용자가 멈춘 기간을 구별한다.

사용자가 다시 켤 때만 지나간 차례를 비운다. Hermes 명령 중단에 대비해 원복할 값과
진행 단계는 먼저 등록 행에 남기고, 명령의 성공은 직원별 목록을 다시 읽어 확인한다.
"""

from __future__ import annotations

import re
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from typing import Any

from ..clock import Clock, format_ts, in_zone, next_cron, next_daily, normalize_ts, parse_ts
from ..constants import HEAD_TIMEZONE
from ..hermes_cron import CronConflict, CronJob, CronNotFound, CronPast, HermesCron
from ..runner import HermesError, HermesUnsupported
from .book import Book, Row

_EVERY = re.compile(r"every ([1-9][0-9]*)([mhd])", re.I)
_DAILY = re.compile(r"(\d{1,2}) (\d{1,2}) \* \* \*")
_DATE = re.compile(r"\d{4}-\d{2}-\d{2}")
_AT = re.compile(r"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}.*")
_UNSET = object()
_SECOND = timedelta(seconds=1)
_MINUTE = timedelta(minutes=1)
_ONCE_GRACE = timedelta(seconds=120)
_UNREAD = "첫 실행일이 되었지만 원래 설정을 확인하지 못해 예약을 멈춰 두었어요. 예약 화면에서 다시 켜 주세요."


def _minutes(schedule: str) -> int | None:
    every = _EVERY.fullmatch(schedule)
    return int(every[1]) * {"m": 1, "h": 60, "d": 1440}[every[2].lower()] if every else None


def interval(schedule: str) -> timedelta | None:
    minutes = _minutes(schedule)
    return timedelta(minutes=minutes) if minutes else None


def _cron(schedule: str) -> bool:
    return len(schedule.split()) == 5


def same_schedule(job: CronJob, schedule: str, zone: str = HEAD_TIMEZONE) -> bool | None:
    """표시값만으로 실제 시각을 판정할 수 없으면 None. 멈춘 행의 다음 시각은 옛 일정일 수 있다."""
    shown = " ".join(job.schedule.split())
    if not shown:
        return None
    minutes = _minutes(schedule)
    if minutes is not None:
        return _minutes(shown) == minutes
    if _cron(schedule):
        if job.timezone is not None and job.timezone != zone:
            return False
        return shown.casefold() == " ".join(schedule.split()).casefold()
    at = normalize_ts(schedule, zone)
    if not at:
        return None
    if _minutes(shown) or _cron(shown):
        return False
    if shown.startswith("once at "):
        return at == job.next_run_at if job.enabled and job.next_run_at else None
    exact = normalize_ts(shown, zone)
    return at == exact if exact else None


def next_due(after: datetime, schedule: str, zone: str = HEAD_TIMEZONE) -> datetime | None:
    """기준 뒤의 첫 차례. 지나간 한 번짜리만 None."""
    if after.utcoffset() is None:
        raise ValueError("시간대가 필요합니다.")
    after = after.astimezone(timezone.utc)
    period = interval(schedule)
    if period is not None:
        return after + period
    if _cron(schedule):
        daily = _DAILY.fullmatch(schedule)
        if daily and zone == HEAD_TIMEZONE:
            return next_daily(after, f"{daily[2]}:{daily[1]}", zone).astimezone(timezone.utc)
        return next_cron(after, schedule, zone).astimezone(timezone.utc)
    value = normalize_ts(schedule, zone) if _AT.fullmatch(schedule) else None
    if not value:
        raise ValueError("일정을 읽을 수 없습니다.")
    when = parse_ts(value)
    return when if when > after else None


def normalize_start(text: str) -> str:
    """재시도에서 이미 지난 시작 기준도 비교할 수 있도록 입력 형식과 값만 확인한다."""
    if isinstance(text, str) and (_DATE.fullmatch(text) or _AT.fullmatch(text)):
        stamp = normalize_ts(text, HEAD_TIMEZONE)
        if stamp:
            return stamp
    raise ValueError("시작 날짜와 시각을 확인하세요.")


def first_run(schedule: str, start: str | None, now: datetime, zone: str = HEAD_TIMEZONE) -> tuple[str | None, str]:
    """도구에 돌려줄 시작 기준과 첫 차례를 각각 UTC 시각으로 만든다."""
    if start is None:
        first = next_due(now, schedule, zone)
        if first is None:
            raise ValueError("이미 지난 시각입니다.")
        return None, format_ts(first)
    stamp = normalize_start(start)
    if not (_minutes(schedule) or _cron(schedule)):
        raise ValueError("반복 일정과 시작 날짜를 확인하세요.")
    bound = parse_ts(stamp)
    if _DATE.fullmatch(start):
        if in_zone(bound, HEAD_TIMEZONE).date() < in_zone(now, HEAD_TIMEZONE).date():
            raise ValueError("이미 지난 날짜입니다.")
    elif bound <= now:
        raise ValueError("이미 지난 시작 시각입니다.")
    if _minutes(schedule):
        return stamp, stamp
    first = next_due(max(now, bound - _SECOND), schedule, zone)
    assert first is not None
    return stamp, format_ts(first)


def _when(stamp: str) -> str:
    return f"{in_zone(parse_ts(stamp), HEAD_TIMEZONE):%Y-%m-%d %H:%M} (한국)"


class PastOneShot(CronConflict):
    """실행 전 멈춘 한 번짜리의 시각이 지났다."""


class Unreadable(CronConflict):
    """원래 설정을 읽지 못해, 지난 차례를 비우거나 시작일까지 안전하게 기다리게 할 수 없다."""


class Timing:
    def __init__(self, book: Book, cron: HermesCron, clock: Clock) -> None:
        self.book, self.cron, self.clock = book, cron, clock

    def _job(self, profile: str, job_id: str, *, pausing: bool = False) -> CronJob:
        job = next((j for j in self.cron.jobs(profile) if j.id == job_id), None)
        if not job:
            raise CronNotFound(job_id)
        if job.state == "completed" or job.name.lower().startswith("hejo-recall"):
            raise CronConflict(job_id)
        if not pausing and job.conflicts_with_signal:
            row = self.book.get(profile, job_id)
            if row and row.signal:
                raise CronConflict(job_id)
        return job

    def _row(self, profile: str, job: CronJob) -> Row:
        row = self.book.get(profile, job.id)
        if not row:
            row = self.book.put(profile, job.id, {"name": job.name})
        if (row.draft or {}).get("missing"):
            raise CronConflict(job.id)
        return row

    def _save(self, row: Row, *, due=_UNSET, state=None, **items: Any) -> Row:
        """다른 경로에서 바꾼 대상·안내는 살리고, 지워진 등록을 되살리지 않는다."""
        with self.book.store.txn():
            current = self.book.by_key(row.key)
            if (current is None or current.job_id != row.job_id or current.profile != row.profile
                    or (current.signal and self.book.orphan(current))):
                raise CronNotFound(row.job_id)
            draft = dict(current.draft or {})
            # 백업 복원으로 제외한 차례는 진행 중이던 켜기가 끝나도 되살리지 않는다.
            consumed = draft.get("consumed_at")
            if current.signal and consumed:
                if (items.get("consumed_at") or "") <= consumed:
                    items.pop("consumed_at", None)
                if items.get("supplement") and items["supplement"] <= consumed:
                    items["supplement"] = None
                if due is not _UNSET and due and due <= consumed:
                    due = _UNSET
            for name, value in items.items():
                if value is None:
                    draft.pop(name, None)
                else:
                    draft[name] = value
            changes: dict[str, Any] = {"draft": draft}
            if current.signal and due is not _UNSET:
                changes["due"] = due
            if state:
                changes["state"] = state
            updated = self.book.update(row.key, **changes)
            if updated is None:
                raise CronNotFound(row.job_id)
            return updated

    def _ready(self, row: Row, *, tell: str | None = None, **items: Any) -> None:
        with self.book.store.txn():
            self.book.ready(row.key, tell=tell)
            self._save(row, resume=None, auto_wait=None, waiting=None, bound_only=None, wait_date=None, **items)

    def pause(self, profile: str, job_id: str) -> None:
        self._job(profile, job_id, pausing=True)
        row = self.book.get(profile, job_id)
        if row and (row.draft or {}).get("resume"):
            raise CronConflict(job_id)
        self.cron.pause(profile, job_id)
        if row:
            self._ready(row, paused=True, supplement=None)

    def stop(self, row: Row, tell: str) -> None:
        """금융 총괄이 바뀐 예약을 멈추고 한 번 알린다. 멈춘 것을 확인한 뒤에 적는다."""
        if self._job(row.profile, row.job_id, pausing=True).enabled:
            self.cron.pause(row.profile, row.job_id)
        self._ready(row, tell=tell, paused=True, supplement=None, lead_stopped=True)

    def resume(self, profile: str, job_id: str) -> str:
        """명시적 켜기. 생성 도중의 켜기나 첫 차례 대기와 달리 이전 차례를 버린다.
        원래 설정을 읽을 수 없는 Hermes에서는 0.8.19처럼 그대로 켠다(`_plain`)."""
        job = self._job(profile, job_id)
        row = self.book.get(profile, job_id)
        if row and (row.draft or {}).get("resume"):
            self.recover(row)
            job = self._job(profile, job_id)
            row = self.book.get(profile, job_id)
        try:
            once = None
            if not (_minutes(job.schedule) or _cron(job.schedule)):
                if job.enabled:
                    once = job.next_run_at
                else:
                    original = self._settings(row, profile, job)
                    once = normalize_ts(original["schedule"], original.get("timezone") or HEAD_TIMEZONE)
                if not once:
                    raise CronConflict(job_id)
                if parse_ts(once) <= self.clock.now():
                    raise PastOneShot(job_id)
            if not job.enabled:
                row = self._row(profile, job)
                job = self._activate(row, job, manual=True, once=once)
        except Unreadable:
            if row and (row.draft or {}).get("resume"):
                raise  # 임시 일정에 묶인 채일 수 있어 그대로 켜지 않는다
            job = self._plain(row, profile, job)
        if not job.next_run_at:
            raise CronConflict(job_id)
        return job.next_run_at

    def _plain(self, row: Row | None, profile: str, job: CronJob) -> CronJob:
        """0.8.19의 켜기. Hermes는 멈춘 동안 지난 반복 차례를 한 번으로 합치고, 지난 한 번짜리는 스스로 거절한다."""
        try:
            self.cron.resume(profile, job.id)
        except CronPast:
            raise PastOneShot(job.id) from None
        job = self._job(profile, job.id)
        if not job.enabled:
            raise HermesError("예약이 켜졌는지 확인하지 못했습니다.")
        if row:
            self._ready(row, paused=None, start=None, first=None)
        return job

    def _settings(self, row: Row | None, profile: str, job: CronJob, *, known: bool = False) -> dict[str, Any]:
        """일정 변경으로 사라질 수 있는 설정만 복구 기록에 둔다. 내용이나 실행 인자는 저장하지 않는다.
        `known`이면 전문을 읽을 수 없는 Hermes에서 HEJO가 만들 때 적어 둔 설정을 쓴다."""
        if row and row.signal:
            saved = row.draft or {}
            return {"schedule": saved["schedule"], "timezone": saved.get("timezone") or HEAD_TIMEZONE,
                    "repeat": job.repeat, "catch_up": True}
        try:
            draft = self.cron.detail(profile, job.id)
        except HermesUnsupported as exc:
            saved = (row.draft or {}) if row and known else {}
            if ("grace_minutes" in saved and "catch_up" in saved
                    and same_schedule(job, saved["schedule"], saved.get("timezone") or HEAD_TIMEZONE)):
                return {"repeat": job.repeat, **{k: saved[k] for k in ("schedule", "timezone", "grace_minutes", "catch_up")
                                                 if saved.get(k) is not None}}
            raise Unreadable(job.id) from exc
        result = {"schedule": draft.schedule, "repeat": job.repeat}
        if draft.timezone:
            result["timezone"] = draft.timezone
        if draft.grace_minutes is not None:
            result["grace_minutes"] = draft.grace_minutes
        if draft.catch_up is not None:
            result["catch_up"] = draft.catch_up
        return result

    def _activate(self, row: Row, job: CronJob, *, manual: bool, once: str | None = None) -> CronJob:
        saved = row.draft or {}
        first = None if manual or saved.get("bound_only") else saved.get("first")
        op = {"manual": manual, "stage": "enable", "first": first, "reason": job.paused_reason,
              "once": once if manual else (first if job.schedule.startswith("once at ") else None)}
        return self._continue(row, job, op)

    def recover(self, row: Row) -> None:
        op = (row.draft or {}).get("resume")
        if not op or not row.job_id:
            return
        job = self._job(row.profile, row.job_id)
        if op["stage"] == "change":
            self._change(row, job, op)
        else:
            self._continue(row, job, op)

    def _continue(self, row: Row, job: CronJob, op: dict[str, Any]) -> CronJob:
        """각 단계의 명령 전후에 중단될 수 있다. 이미 켰거나 복원한 일정을 다시 고치지 않는다."""
        profile = row.profile
        if not job.enabled and "temporary" not in op:
            if not op["manual"] and job.paused_reason != op["reason"]:
                self._ready(row, paused=True)
                return job
            # 중단된 사이에도 차례가 지난다. 최초 자동 실행은 이미 걸린 차례를 보존한다.
            now = self.clock.now()
            if op.get("once"):
                late = now - parse_ts(op["once"])
                if op["manual"] and late >= timedelta(0):
                    self._ready(row, paused=True)
                    raise PastOneShot(job.id)
                if late > _ONCE_GRACE:
                    tell = ("예약 시각이 지나 이번 차례를 실행하지 못했어요." if row.signal
                            else "정한 시각이 지나서 예약을 실행하지 못했어요. 새 시각을 정해 주세요.")
                    self._ready(row, tell=tell, due=None)
                    return job
            if (job.next_run_at and parse_ts(job.next_run_at) <= now + _MINUTE
                    and job.next_run_at != op["first"] and (_minutes(job.schedule) or _cron(job.schedule))):
                try:
                    original = self._settings(row, profile, job, known=not op["manual"])
                except Unreadable:
                    if op["manual"]:
                        raise
                    # 그대로 켜면 첫 차례 전에 돌 수 있고, 다시 해도 읽히지 않는다.
                    self._ready(row, tell=_UNREAD, paused=True)
                    return job
                if same_schedule(job, original["schedule"], original.get("timezone") or HEAD_TIMEZONE) is not True:
                    raise CronConflict(job.id)
                temporary = format_ts((now + timedelta(days=36500)).replace(second=0, microsecond=0))
                op.update(stage="hold", temporary=temporary, original=original, completed=job.completed)
            self._save(row, resume=op)
        if "temporary" in op:
            job = self._restore(row, job, op)
        elif not job.enabled:
            self.cron.resume(profile, job.id, signal=bool(row.signal))
            job = self._job(profile, job.id)
        if not job.enabled or not job.next_run_at:
            raise HermesError("켜진 예약의 다음 시각을 확인하지 못했습니다.")

        if op["manual"]:
            self._ready(row, paused=None, start=None, first=None, due=job.next_run_at,
                        supplement=None, lead_stopped=None, **({"consumed_at": job.last_run_at} if row.signal else {}))
        else:
            self._first(row, job, op)
        return job

    def _restore(self, row: Row, job: CronJob, op: dict[str, Any]) -> CronJob:
        """멈춘 반복 일정의 지난 차례만 비운다. 복구 중 다른 일정이 보이면 덮어쓰지 않는다."""
        profile = row.profile
        original, temporary = op["original"], op["temporary"]
        zone = original.get("timezone") or HEAD_TIMEZONE
        if not job.enabled:
            if op["stage"] == "restore" or job.paused_reason != op["reason"]:
                raise CronConflict(job.id)
            if op["stage"] == "hold" and same_schedule(job, original["schedule"], zone) is True:
                self.cron.edit(profile, job.id, {"schedule": temporary}, signal=bool(row.signal))
            else:
                # 응답을 잃었으면 목록의 분 단위 표시나 옛 차례만으로 임시 일정이라고 판단할 수 없다.
                if row.signal:
                    raise CronConflict(job.id)
                try:
                    actual = self._settings(row, profile, job)
                    if normalize_ts(actual["schedule"], actual.get("timezone") or zone) != temporary:
                        raise CronConflict(job.id)
                except Unreadable:
                    # 백 년 뒤의 그 분으로 보이면 우리가 넣은 임시 일정이다.
                    if job.schedule not in {f"once at {in_zone(parse_ts(temporary), z):%Y-%m-%d %H:%M}" for z in ("UTC", zone)}:
                        raise
            op["stage"] = "enable"
            self._save(row, resume=op)
            self.cron.resume(profile, job.id, signal=bool(row.signal))
            job = self._job(profile, job.id)
        if same_schedule(job, temporary, zone) is True:
            op["stage"] = "restore"
            self._save(row, resume=op)
            # Hermes는 새 일정 적용 전에 기존 일정으로 유예를 검사한다.
            settings = {k: v for k, v in original.items() if k != "grace_minutes"}
            self.cron.edit(profile, job.id, settings, signal=bool(row.signal))
            job = self._job(profile, job.id)
        if (same_schedule(job, original["schedule"], zone) is not True
                or job.repeat != original["repeat"] or job.completed < op["completed"]):
            raise CronConflict(job.id)
        grace = original.get("grace_minutes")
        if grace is not None and _cron(original["schedule"]):
            # 일정만 복구한 뒤 끊겼다면 다음 시각을 다시 계산하지 않고 유예만 넣는다.
            try:
                actual_grace = self.cron.detail(profile, job.id).grace_minutes
            except HermesUnsupported:
                if op["manual"]:
                    raise
                # 전문 조회가 없는 판의 첫 차례 대기는 명령 성공 응답으로 확인한다.
                self.cron.edit(profile, job.id, {"grace_minutes": grace})
            else:
                if actual_grace != grace:
                    self.cron.edit(profile, job.id, {"grace_minutes": grace})
                    if self.cron.detail(profile, job.id).grace_minutes != grace:
                        raise CronConflict(job.id)
            job = self._job(profile, job.id)
        return job

    def _first(self, row: Row, job: CronJob, op: dict[str, Any]) -> None:
        first = op["first"]
        if not first or job.next_run_at <= first or parse_ts(first) > self.clock.now():
            self._ready(row, paused=None, due=job.next_run_at)
            return
        if row.signal:
            # 시각 판정과 글 삽입은 신호 처리기 하나에서 한다.
            self._ready(row, paused=None, due=first, supplement=first)
            return
        if ((job.last_run_at and job.last_run_at >= first)
                or any(run.started_at >= first for run in self.cron.runs(row.profile, job.id))):
            self._ready(row, paused=None)
            return
        now, onset = self.clock.now(), parse_ts(first)
        same_day = in_zone(onset, HEAD_TIMEZONE).date() == in_zone(now, HEAD_TIMEZONE).date()
        saved = row.draft or {}
        grace = saved.get("grace_minutes")
        eligible = (same_day or saved.get("catch_up") is True) and saved.get("catch_up") is not False
        if grace is not None and now - onset > timedelta(minutes=grace):
            eligible = False
        if op.get("requested"):
            tell = "첫 실행 요청의 결과를 확인하지 못했어요. 예약 기록을 확인해 주세요."
        elif eligible and not job.repeat:
            # 실행을 이미 요청한 경우 응답만 잃어도 재요청하지 않는다.
            self._save(row, resume={**op, "requested": True})
            self.cron.run(row.profile, job.id)
            tell = None
        else:
            tell = f"{'오늘' if same_day else '그동안의'} 예약은 건너뛰었어요. 다음 실행은 {_when(job.next_run_at)}이에요."
        self._ready(row, tell=tell, paused=None)

    def waits(self, row: Row) -> bool:
        """임시 월·일 일정을 만들지 않고, 원래 일정의 다음 차례가 첫 차례가 될 때까지 기다린다."""
        saved = row.draft or {}
        if not saved.get("first"):
            return False
        first, now = parse_ts(saved["first"]), self.clock.now()
        if now >= first:
            return False
        schedule = saved["schedule"]
        zone = saved.get("timezone") or HEAD_TIMEZONE
        if period := interval(schedule):
            # 생성·조회 명령이 걸린 만큼 다음 차례가 조금 늦어져도 한 주기 내내 기다리지 않는다.
            delay = now + period - first
            return not timedelta(0) <= delay <= _MINUTE
        if zone == HEAD_TIMEZONE and _DAILY.fullmatch(schedule):
            return first - now >= timedelta(days=1)
        try:
            return next_due(now, schedule, zone) != first
        except RuntimeError:
            # 예전 매일 예약을 대기 중 외부에서 다른 식으로 고친 경우에는 시작일 이후에만 켠다.
            return now < first

    def start(self, row: Row, job: CronJob) -> CronJob:
        if row.signal and job.conflicts_with_signal:
            raise CronConflict(job.id)
        saved = row.draft or {}
        if saved.get("resume"):
            self.recover(row)
            return self._job(row.profile, job.id)
        if job.enabled:
            self._ready(row, due=job.next_run_at)
            return job
        schedule = saved["schedule"]
        zone = saved.get("timezone") or HEAD_TIMEZONE
        if not row.signal and same_schedule(job, schedule, zone) is False and saved.get("first"):
            schedule = job.schedule
            zone = job.timezone or zone
            bound = parse_ts(saved.get("start") or saved.get("wait_date") or saved["first"])
            if not saved.get("start"):
                bound = in_zone(bound, zone).replace(hour=0, minute=0, second=0, microsecond=0)
            bound_only = None
            try:
                first = bound if interval(schedule) else next_due(bound - _SECOND, schedule, zone)
            except RuntimeError:
                # croniter 없이 옛 예약을 읽으면 시작일만 알 수 있다. 자정을 실행 차례로 쓰지 않는다.
                bound_only = True
                first = bound
            if first is None:
                raise CronConflict(job.id)
            row = self._save(row, schedule=schedule, timezone=zone, first=format_ts(first),
                             wait_date=format_ts(bound), bound_only=bound_only)
            saved = row.draft or {}
        if self.waits(row):
            day = _when(saved.get("wait_date") or saved.get("start") or saved["first"]).split()[0]
            note = (f"첫 실행은 {_when(saved['first'])}이에요." if _DAILY.fullmatch(schedule)
                    else f"{day}부터 실행해요.")
            self.book.waiting(row.key, "첫 실행일을 기다리고 있어요. " + note)
            return job
        return self._activate(row, job, manual=False)

    def change(self, profile: str, job_id: str, *, schedule: str, start: str | None | object = _UNSET,
               zone: str = HEAD_TIMEZONE) -> CronJob:
        """변경 전에 입력 전체를 검사한다. 사용자가 직접 멈춘 예약은 대기 상태로 전환하지 않는다."""
        job = self._job(profile, job_id)
        row = self.book.get(profile, job_id)
        saved = (row.draft or {}) if row else {}
        if saved.get("resume"):
            raise CronConflict(job_id)
        now = self.clock.now()
        if start is _UNSET and saved.get("start") and parse_ts(saved["start"]) <= now:
            if not (_minutes(schedule) or _cron(schedule)):
                raise ValueError("한 번짜리로 바꾸려면 시작 기준을 없애세요.")
            _, first = first_run(schedule, None, now, zone)
            bound = saved["start"]
        else:
            bound, first = first_run(schedule, saved.get("start") if start is _UNSET else start, now, zone)
        row = self._row(profile, job)
        op = {"stage": "change", "schedule": schedule, "start": bound, "first": first, "timezone": zone,
              "active": job.enabled or (row.state == "created" and not saved.get("paused"))}
        if op["active"] and job.next_run_at and bound:
            planned = replace(row, draft={"schedule": schedule, "first": first, "timezone": zone})
            if self.waits(planned):
                self._settings(row, profile, job, known=True)  # 기다린 뒤 지난 차례를 비울 수 없으면 바꾸기 전에 거절한다
        self._save(row, resume=op)
        return self._change(row, job, op)

    def _change(self, row: Row, job: CronJob, op: dict[str, Any]) -> CronJob:
        schedule, profile, first = op["schedule"], row.profile, op["first"]
        zone = op["timezone"]
        if job.enabled and op["start"] and parse_ts(first) > self.clock.now():
            self.cron.pause(profile, job.id)
            job = self._job(profile, job.id)
        if same_schedule(job, schedule, zone) is not True:
            self.cron.edit(profile, job.id, {"schedule": schedule, "timezone": zone}, signal=bool(row.signal))
            job = self._job(profile, job.id)
        waiting = op["active"] and not job.enabled
        updated = self._save(row, resume=None, state="created" if waiting else "ready",
                             schedule=schedule, first=first, start=op["start"], timezone=zone,
                             wait_date=None, bound_only=None,
                             due=first, auto_wait=True if waiting else None, paused=None if op["active"] else True,
                             **({"consumed_at": job.last_run_at, "supplement": None} if row.signal else {}))
        if waiting:
            return self.start(updated, job)
        if job.enabled:
            self._ready(updated, due=job.next_run_at)
        return job
