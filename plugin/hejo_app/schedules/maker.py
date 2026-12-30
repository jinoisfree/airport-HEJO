"""예약 생성과 중단 복구(계약 6절 예약), 옛 매일 예약 넘겨받기.

등록 → 멈춘 채 만들기 → 사유로 확인 → 번호 기록 → 켜기. 차례를 기다리거나 켜는 동안의
복구는 Timing, 실행과 전달은 신호·결과 처리기가 맡는다. Hermes 호출 중 DB 잠금을 잡지 않는다.

옛 매일 예약은 넘어간 것이 확인될 때까지 옛 실행기(`Service.tick_daily`)가 계속 돌린다. 일반 예약은 예정 시각에서
떨어져 있을 때 번호를 적으며 넘기고(`_move`), 금융·아티팩트는 Hermes 예약이 켜진 것을 본 뒤에 넘긴다(`_take_over`).
"""

from __future__ import annotations

import logging
import os
import re
import sqlite3
import threading
from collections import defaultdict
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import asdict, dataclass, fields
from datetime import datetime, timedelta
from typing import Any

from .. import choice_cards
from ..clock import Clock, format_ts, in_zone, normalize_ts, parse_ts
from ..constants import FINANCE_PROJECT_KIND, HEAD_TIMEZONE, SCHEDULE_MOVE_GUARD_MINUTES
from ..hermes_cron import CronConflict, CronDraft, CronJob, CronNotFound, CronRun, HermesCron
from ..runner import HermesError, HermesUnavailable, HermesUnsupported
from ..store import Store
from .book import MOVE_KEY, Book, Row, signal_name
from .timing import Timing, same_schedule

log = logging.getLogger("hejo_app")

_DAY = timedelta(days=1)
_GUARD = timedelta(minutes=SCHEDULE_MOVE_GUARD_MINUTES)
_LOST = timedelta(minutes=5)              # 만들어졌는지 모르는 예약을 목록에서 찾아보는 시간. 그동안은 다시 만들지 않는다
_SWEEP = timedelta(minutes=10)            # 사라진 예약을 찾는 간격, Hermes가 거절한 옮기기를 다시 해 보는 간격
_FIRST_RUNS = 20                         # 예약 하나에서 처음 읽는 실행 수
_FAILURES = (HermesError, HermesUnavailable, CronNotFound, CronConflict)
_SOURCE_LINE = "웹 검색으로 확인하고 출처 링크를 함께 적어 줘"
LEAD_NOTICE = "금융 총괄이 바뀌어 이 금융 예약을 멈췄어요. 새 총괄에게 자동으로 옮기지 않아요. 계속 쓰려면 헤드에게 말해 주세요."


@dataclass(frozen=True)
class Made:
    job_id: str
    next_run_at: str | None  # 첫 실행 시각. 첫 실행일을 기다리면 그 시각이다
    created: bool            # 같은 `key`로 이미 만든 것이면 거짓


@dataclass(frozen=True)
class Notice:
    key: str                 # 이 말을 남긴 예약. 대화에 넣으면 `book.told`로 지운다
    topic_id: str
    profile: str
    text: str


class Busy(CronConflict):
    """예약을 옮기거나 고치거나 정리하는 중이다. 잠시 뒤에는 된다."""


class MakeUnconfirmed(HermesUnavailable):
    """Hermes에 만들어졌는지 확인하지 못했다. 행은 남아 다음 점검이 같은 예약을 찾는다(새로 만들지는 않는다)."""


def daily_draft(prompt: str, at: datetime, workdir: str | None) -> CronDraft:
    """매일 `at`의 서울 시·분에 실행하는 예약의 내용. 늦으면 그날 자정까지만 실행한다(옛 실행기와 같은 규칙)."""
    local = in_zone(at, HEAD_TIMEZONE)
    text = f"{prompt}\n\n{_SOURCE_LINE}" if re.search("검색|뉴스|기사", prompt) else prompt
    return CronDraft(" ".join(prompt.split())[:40], text, f"{local.minute} {local.hour} * * *", timezone=HEAD_TIMEZONE,
                     workdir=workdir, grace_minutes=24 * 60 - (local.hour * 60 + local.minute))


def project_folder(store: Store, topic_id: str) -> str | None:
    """그 대화의 프로젝트 작업 폴더. 관제실에는 없고, 디스크에 없는 폴더는 Hermes가 거절하므로 뺀다."""
    path = store.scalar("SELECT p.workspace_path FROM projects p JOIN topics t ON t.project_id = p.id WHERE t.id = ?", (topic_id,))
    return path if path and os.path.isdir(path) else None


def _reason(row: Row) -> str:
    # 금융·아티팩트는 요청 본문에서 만든 중복 방지 키도 Hermes에 내보내지 않는다.
    return "HEJO " + (_draft(row)["request_id"] if row.signal else row.key)


def _draft(row: Row) -> dict[str, Any]:
    return row.draft or {}


def _busy_elsewhere(row: Row) -> bool:
    saved = _draft(row)
    return any(saved.get(k) is not None for k in ("transfer", "transferring_to", "restored_at", "moving"))


def linked_runs(cron: HermesCron, row: Row, through: str | None = None) -> list[CronRun]:
    """연결 뒤의 실행을 최근 것부터 읽는다. 예전에 처리한 한 건만으로 그 앞까지 모두 처리했다고 볼 수 없다."""
    limit = _FIRST_RUNS
    while True:
        runs = cron.runs(row.profile, row.job_id, limit)
        if len(runs) < limit or any(run.started_at < row.since or run.key == through for run in runs):
            return [run for run in runs if run.started_at >= row.since]
        limit *= 5


def _untouched(row: Row, job: CronJob) -> bool:
    """우리가 만든 그대로 멈춰 있다. 아니면 사용자가 다룬 예약이다."""
    return not job.enabled and job.paused_reason == _reason(row)


class Maker:
    def __init__(self, store: Store, book: Book, cron: HermesCron, clock: Clock) -> None:
        self.store, self.book, self.cron, self.clock = store, book, cron, clock
        self.timing = Timing(book, cron, clock)
        self._turn = threading.Condition()
        self._busy: set[str] = set()             # 지금 다루는 `key`
        self._missing: dict[str, tuple[str, str]] = {}  # 직전 목록에 없던 (직원, 예약 번호)
        self._retry: dict[str, datetime] = {}    # Hermes가 거절한 옮기기를 다시 해 볼 시각
        self._swept: datetime | None = None
        self._closed_choices: set[str] = set()

    # -- 부르는 쪽 ----------------------------------------------------------------------------------------------
    def make(self, key: str, *, profile: str, draft: CronDraft, topic_id: str | None, owner: str,
             first: str | None = None, start: str | None = None) -> Made:
        with self._hold(key):
            row = self.book.by_key(key)
            fresh = row is None or row.job_id is None
            if row is None:
                if draft.signal:
                    if draft.signal != "finance" or not topic_id or not first:
                        raise CronConflict("금융 예약의 주제와 첫 실행 시각을 확인해 주세요.")
                    self.cron.check_signal(profile)  # 준비되지 않은 직원이면 행을 남기지 않고 거절한다
                    name = signal_name(draft.signal)
                    saved = dict(signal_name=draft.name, signal_prompt=draft.prompt,
                                 schedule=draft.schedule, timezone=draft.timezone,
                                 repeat=draft.repeat, completed=draft.completed)
                else:
                    name, saved = draft.name, asdict(draft)
                    saved.pop("signal")
                saved.update(first=first, start=start, attempted=False)
                row = self.book.begin(key, profile=profile, owner=owner, name=name, draft=saved, topic_id=topic_id,
                                      signal=draft.signal, due=first if draft.signal else None)
                self._created(row, self._find_or_create(row, began=True))
            elif (row.profile != profile or row.signal != draft.signal or _busy_elsewhere(row)
                  or self.book.orphan(row) or _draft(row).get("missing")):
                raise CronConflict("이미 처리 중이거나 종료된 예약입니다.")
            elif fresh:
                self._created(row, self._find_or_create(row, began=False))
            row = self.book.by_key(key)
            if row is None or row.job_id is None:
                raise CronConflict("예약이 취소되었습니다.")
            job = None
            try:
                job = self._job(row) if row.state == "ready" else self._start(row)
            except _FAILURES as exc:  # 예약은 있다. 켜기는 다음 점검이 이어 간다
                log.warning("예약 켜기 실패: %s", type(exc).__name__)
            return Made(row.job_id, self._next_run(row, job), fresh)

    @contextmanager
    def changing(self, profile: str, job_id: str) -> Iterator[None]:
        """고치기·멈추기·다시 켜기는 같은 예약의 점검·전달과 겹치지 않게 한다."""
        row = self.book.get(profile, job_id)
        key = row.key if row else f"job:{profile}:{job_id}"
        with self._hold(key):
            current = self.book.get(profile, job_id)
            if (row and not current) or (current and current.key != key):
                raise Busy("예약이 바뀌었습니다.")
            if current and _draft(current).get("missing"):
                raise CronConflict("Hermes에서 사라진 예약입니다.")
            if current and (_busy_elsewhere(current) or self.book.orphan(current)):
                raise Busy("예약을 변경하거나 정리하는 중입니다.")
            yield

    def resume(self, profile: str, job_id: str) -> str:
        with self.changing(profile, job_id):
            return self.timing.resume(profile, job_id)

    def cancel(self, row: Row) -> None:
        """신호는 먼저 실행 자격을 거둔다. 일반 예약은 미전달 결과가 남았으면 연결을 유지한다."""
        with self._hold(row.key):
            now = self.book.by_key(row.key)
            if now is None:
                return
            # 넘기는 중인 옛 예약은 옛 행까지 함께 거둔다
            if (_busy_elsewhere(now) and not _draft(now).get("moving")) or now.profile != row.profile or now.job_id != row.job_id:
                raise Busy("예약이 바뀌었습니다.")
            if now.signal:
                if _draft(now).get("missing"):
                    self._drop_link(now.key)
                    return
                if not self.book.detach(now):
                    raise CronConflict("예약이 바뀌었습니다.")
                self._drop_orphan(now.key)
                return
            found = self._find(now) if now.job_id is None else None
            self._remove(now, found.id if found else now.job_id)

    def moving(self) -> int:
        """아직 옮기지 못한 매일 예약의 수. 신호로 넘어가는 것(아티팩트 예약, 금융 공간의 예약)은 빼고 센다."""
        return int(self.store.scalar(
            "SELECT COUNT(*) FROM daily_jobs d JOIN topics t ON t.id = d.topic_id JOIN projects p ON p.id = t.project_id "
            "WHERE d.artifact_id IS NULL AND p.kind <> ?", (FINANCE_PROJECT_KIND,), default=0))

    def step(self) -> list[Notice]:
        """점검 한 번: 끝나지 않은 만들기 이어 가기, 옮기기, 대화가 지워진 예약과 사라진 예약 정리.
        대화에 알릴 말을 돌려준다. 부르는 쪽이 대화에 넣고 `book.told`로 지울 때까지 같은 말을 다시 돌려준다."""
        now = self.clock.now()
        sweep = self._swept is None or now - self._swept >= _SWEEP
        down: set[str] = set()  # 이번 점검에서 닿지 못한 직원. 남은 일은 다음 점검으로 넘긴다
        for row in self.book.orphans():
            if not _busy_elsewhere(row) or _draft(row).get("moving"):
                self._attempt(row.key, row.profile, down, self._drop_orphan)
        for row in self.book.unfinished():
            if self.book.orphan(row) or _busy_elsewhere(row) or self._retry.get(row.key, now) > now:
                continue
            self._retry.pop(row.key, None)
            if not self._attempt(row.key, row.profile, down, lambda key: self._settle(key, sweep)):
                current = self.book.by_key(row.key)
                if current and not current.job_id and row.profile not in down:
                    self._retry[row.key] = now + _SWEEP
        moves = [(old, self._move) for old in self._movable() if self._open(old["due"])]
        for old, work in [*moves, *((old, self._take_over) for old in self.book.signal_dailies())]:
            key = MOVE_KEY + old["id"]
            if (self._retry.get(key, now) <= now and not self._attempt(key, old["profile"], down, work) and old["profile"] not in down
                    and self._old(key)):  # 이미 넘어갔으면 켜기만 남았다
                self._retry[key] = now + _SWEEP
        if sweep:
            self._swept = now
            self._sweep(down)
        return [Notice(row.key, row.topic_id, row.profile, _draft(row)["tell"]) for row in self.book.untold() if row.topic_id]

    # -- 같은 `key`를 하나씩 --------------------------------------------------------------------------------------
    @contextmanager
    def _hold(self, key: str, *, wait: bool = True) -> Iterator[bool]:
        """`key`를 혼자 다룬다. `wait`가 거짓이면 다른 쪽이 다루는 중일 때 기다리지 않고 거짓을 준다."""
        with self._turn:
            free = self._turn.wait_for(lambda: key not in self._busy, timeout=None if wait else 0)
            if free:
                self._busy.add(key)
        try:
            yield free
        finally:
            if free:
                with self._turn:
                    self._busy.discard(key)
                    self._turn.notify_all()

    def _attempt(self, key: str, profile: str, down: set[str], work: Callable[[str], None]) -> bool:
        """점검의 일 하나. 실패해도 다음 일로 넘어간다. 실패했을 때만 거짓."""
        if profile in down:
            return True
        with self._hold(key, wait=False) as free:
            if not free:
                return True
            try:
                work(key)
                return True
            except Exception as exc:  # noqa: BLE001 - 직원 하나의 실패가 다른 직원을 막지 않는다
                if isinstance(exc, HermesUnavailable):
                    down.add(profile)
                log.warning("예약 이어 가기 실패: %s", type(exc).__name__)
                return False

    # -- 목록에서 찾기 --------------------------------------------------------------------------------------------
    def _find(self, row: Row) -> CronJob | None:
        """번호를 적기 전의 예약을 멈춘 이유로 찾는다."""
        reason = _reason(row)
        return next((j for j in self.cron.jobs(row.profile) if j.paused_reason == reason), None)

    def _job(self, row: Row) -> CronJob | None:
        return next((j for j in self.cron.jobs(row.profile) if j.id == row.job_id), None)

    # -- 만들기 단계 ----------------------------------------------------------------------------------------------
    def _create(self, row: Row) -> str:
        """멈춘 채 만들고 다시 읽어 확인한다."""
        saved = _draft(row)
        if row.signal:
            # 신호의 외부 명령은 이 자리에서 허용 필드만 쓴다. 일반 예약의 옵션은 복사하지 않는다.
            command = CronDraft(signal_name(row.signal), "", saved["schedule"], signal=row.signal,
                                timezone=saved.get("timezone") or HEAD_TIMEZONE,
                                repeat=saved.get("repeat"), completed=saved.get("completed", 0))
        else:
            if "signal_prompt" in saved or "signal_name" in saved or saved.get("signal") or "request_id" in saved:
                raise CronConflict("신호 예약의 종류를 확인하지 못했습니다.")
            options = {f.name: saved[f.name] for f in fields(CronDraft) if f.name in saved and f.name != "signal"}
            for field in ("skills", "unsupported"):
                options[field] = tuple(options.get(field) or ())
            command = CronDraft(**options)
        reason = _reason(row)
        with self.store.txn():
            if self.book.by_key(row.key) != row or row.job_id or self.book.orphan(row) or saved.get("restored_at"):
                raise CronConflict("예약이 바뀌었습니다.")
            self.book.patch(row.key, attempted=True, attempted_at=format_ts(self.clock.now()))
        job_id = self.cron.create(row.profile, command, reason)
        found = self._find(row)
        if found is None or found.id != job_id:
            # 이유로 찾을 수 없는 예약을 남기면 다음에 또 만들게 된다
            self._delete(row.profile, job_id)
            raise HermesError("만든 예약을 확인하지 못했습니다.")
        return found.id

    def _find_or_create(self, row: Row, *, began: bool) -> str:
        """`make`의 만들기. `began`은 행을 방금 적었다는 뜻이다. 없음이 확인되면 행을 지우고 원래 예외를, 모르면 `MakeUnconfirmed`를 낸다."""
        try:
            found = self._find(row)
        except _FAILURES as exc:
            if not began:
                raise MakeUnconfirmed("예약이 만들어졌는지 확인하지 못했습니다.") from exc
            self.book.drop(row.key)  # 만들기를 시작하지 않았으므로 Hermes에 없다
            raise
        if found is not None:
            return found.id
        if not began and _draft(row).get("attempted", True) and self._fresh(row):
            raise MakeUnconfirmed("예약이 만들어졌는지 확인하지 못했습니다.")
        try:
            return self._create(row)
        except _FAILURES as exc:
            try:
                found = self._find(row)
            except _FAILURES:
                raise MakeUnconfirmed("예약이 만들어졌는지 확인하지 못했습니다.") from exc
            if found is None:
                self.book.drop(row.key)
                raise exc
            return found.id

    def _fresh(self, row: Row) -> bool:
        """만들기를 시작한 지 얼마 되지 않았다. HEJO가 그사이 꺼졌어도 Hermes의 만들기 명령은 아직 돌고 있을 수 있다."""
        return self.clock.now() - parse_ts(_draft(row).get("attempted_at") or row.since) <= _LOST

    def _created(self, row: Row, job_id: str) -> None:
        with self.store.txn():
            self.book.created(row.key, job_id)
            current = self.book.by_key(row.key)
        if current is None:
            self._delete(row.profile, job_id)
        elif self.book.orphan(current):
            self._remove(current, job_id)

    def _start(self, row: Row, job: CronJob | None = None) -> CronJob | None:
        """멈춘 채 만든 것을 켜되, 직접 멈춘 상태나 옮길 때 보류된 상태는 그대로 둔다."""
        job = job or self._job(row)
        if job is None:
            return None
        current = self.book.by_key(row.key)
        if current != row or self.book.orphan(row) or _busy_elsewhere(row):
            return None
        saved = _draft(row)
        if saved.get("hold"):
            self.book.ready(row.key)
            return job
        if saved.get("resume") or saved.get("auto_wait") or (saved.get("first") and _untouched(row, job)):
            return self.timing.start(row, job)
        if _untouched(row, job):
            try:
                self.cron.resume(row.profile, job.id, signal=bool(row.signal))
            except (HermesError, CronConflict):
                if not self._expired(row):
                    raise
                # 지난 한 번짜리는 다시 해도 켜지지 않는다
                self.book.ready(row.key, tell="정한 시각이 지나서 예약을 실행하지 못했어요. 새 시각을 정해 주세요.")
                return job
            job = self._job(row)
            if job is None:
                return None
            if _untouched(row, job):
                raise HermesError("예약이 켜지지 않았습니다.")
        self.book.ready(row.key)
        return job

    def _expired(self, row: Row) -> bool:
        saved = _draft(row)
        once = normalize_ts(saved.get("schedule"), saved.get("timezone") or HEAD_TIMEZONE)  # 반복 일정이면 `None`
        return once is not None and parse_ts(once) <= self.clock.now()

    def _next_run(self, row: Row, job: CronJob | None) -> str | None:
        if job is not None and not _untouched(row, job):
            return job.next_run_at if job.enabled else None
        first = _draft(row).get("first")
        return first if first and parse_ts(first) > self.clock.now() else None

    # -- 점검이 하는 일 -------------------------------------------------------------------------------------------
    def _settle(self, key: str, sweep: bool) -> None:
        """번호 없는 행은 멈춘 사유로 찾기만 하고 새로 만들지 않는다. 거절되거나 끊긴 요청이 뒤늦게 예약이 되지 않는다."""
        row = self.book.by_key(key)
        if row is None or _busy_elsewhere(row) or self.book.orphan(row):
            return
        saved = _draft(row)
        if saved.get("resume"):
            self.timing.recover(row)
            return
        if row.state == "ready" or saved.get("missing"):
            return
        if row.job_id:
            # 먼 첫 차례는 점검 때마다 목록을 읽지 않는다. _sweep의 직원별 목록으로 수동 변경을 확인한다.
            if not saved.get("waiting") or not self.timing.waits(row) or (sweep and row.signal):
                self._start(row)
            return
        move = key.startswith(MOVE_KEY)
        if move and self._old(key):
            return  # 아직 옛 실행기의 것이다. `_move`가 다시 한다
        found = self._find(row)
        if found is None:
            if not self._fresh(row):
                self.book.drop(key)
            return
        if move:
            self._remove(row, found.id)  # 그사이 옛 예약을 취소했다
            return
        self._created(row, found.id)
        current = self.book.by_key(key)
        if current is not None and current.job_id:
            self._start(current)

    # -- 옛 매일 예약 ---------------------------------------------------------------------------------------------
    def _old(self, key: str) -> bool:
        return self.store.one("SELECT 1 FROM daily_jobs WHERE id = ?", (key.removeprefix(MOVE_KEY),)) is not None

    def _movable(self, old_id: str | None = None) -> list[sqlite3.Row]:
        """옮길 수 있는 일반 매일 예약. 보관한 주제, 고객 주제, 빠진 직원의 것은 옛 실행기도 건너뛰므로 그대로 둔다."""
        return self.store.all(
            "SELECT d.* FROM daily_jobs d JOIN topics t ON t.id = d.topic_id "
            "JOIN projects p ON p.id = t.project_id AND p.kind <> ? "
            "JOIN project_members m ON m.project_id = t.project_id AND m.profile = d.profile "
            "WHERE d.artifact_id IS NULL AND t.archived = 0 AND COALESCE(t.origin, '') = '' AND d.id = COALESCE(?, d.id) ORDER BY d.due",
            (FINANCE_PROJECT_KIND, old_id))

    def _open(self, due: str) -> bool:
        """지금 옮겨도 되는가: `due`가 바로 다음 차례이고, 앞뒤 차례의 `SCHEDULE_MOVE_GUARD_MINUTES`분 밖이다."""
        return _GUARD < parse_ts(due) - self.clock.now() < _DAY - _GUARD

    def _move(self, key: str) -> None:
        old = next(iter(self._movable(key.removeprefix(MOVE_KEY))), None)
        if old is None or not self._open(old["due"]):
            return
        draft = daily_draft(old["prompt"], parse_ts(old["due"]), project_folder(self.store, old["topic_id"]))
        before = self.book.by_key(key)
        if before is not None and self._fresh(before) and self._find(before) is None:
            return  # 앞서 시작한 만들기가 아직 돌고 있을 수 있다. 지금 또 만들면 예약이 둘이 된다
        with self.store.txn():
            self.book.drop(key)  # 번호를 적기 전에 끊긴 행이면 그사이 넘어간 `due`로 새로 적는다
            row = self.book.begin(key, profile=old["profile"], owner="chat", name=draft.name,
                                  draft={**asdict(draft), "first": old["due"], "moved": dict(old), "attempted": False},
                                  topic_id=old["topic_id"])
        found = self._find(row)
        job_id = found.id if found else self._create(row)
        with self.store.txn():
            # 옛 행이 그대로이고 아직 옮겨도 되는 때에만 옛 행을 지우며 번호를 적는다
            if not any(now["due"] == old["due"] and self._open(now["due"]) for now in self._movable(old["id"])):
                return
            self.store.run("DELETE FROM daily_jobs WHERE id = ?", (old["id"],))
            self._created(row, job_id)
        row = self.book.by_key(key)
        if row is not None:
            self._start(row)

    def _take_over(self, key: str) -> None:
        """금융·아티팩트의 매일 예약을 신호로 넘긴다. 어느 단계에서 끊기거나 거절돼도 옛 실행기가 그대로 돌린다."""
        from .signals import signal_target

        old = next(iter(self.book.signal_dailies(key.removeprefix(MOVE_KEY))), None)
        row = self.book.by_key(key)
        if old is None or (row is not None and not _draft(row).get("moving")):
            return
        probe = row or Row(key, old["profile"], None, "chat", "making", "", {"approved_topic_id": old["topic_id"]}, True, old["topic_id"],
                           "", None, None, None, "artifact" if old["artifact_id"] else "finance", old["due"], old["artifact_id"])
        if signal_target(self.store, probe) is None:
            self._left(old, row)
            return
        if row is None:
            self.cron.check_signal(old["profile"])
            row = self.book.begin_move(old)
        elif _draft(row).get("lead_stopped"):
            row = self.book.patch(key, lead_stopped=None, tell=None)
        if row.job_id is None:
            found = self._find(row)
            if found is None and _draft(row).get("attempted") and self._fresh(row):
                return
            self._created(row, found.id if found else self._create(row))
            row = self.book.by_key(key)
            if row is None or self.book.orphan(row):
                return
        job = self._job(row)
        if job is None:
            self.book.drop(key)  # 만든 예약을 사용자가 지웠다. 옛 실행기가 돌리고 나중에 새로 만든다
            raise CronNotFound(row.job_id)
        if job.conflicts_with_signal or same_schedule(job, _draft(row)["schedule"]) is not True:
            raise CronConflict(job.id)
        if not job.enabled:
            if not _untouched(row, job):
                raise CronConflict(job.id)
            self.cron.resume(row.profile, job.id, signal=True)
            job = self._job(row)
            if job is None or not job.enabled:
                raise HermesError("예약이 켜지지 않았습니다.")
        self.book.hand_over(row, next_run_at=job.next_run_at, last_run_at=job.last_run_at)

    def _left(self, old: sqlite3.Row, row: Row | None) -> None:
        """금융 총괄에서 빠진 직원의 옛 예약은 옛 실행기도 건너뛴다. 멈춘 까닭을 한 번만 알린다."""
        if old["artifact_id"] or (row and _draft(row).get("lead_stopped")) or self.store.one(
                "SELECT 1 FROM project_members m JOIN topics t ON t.project_id = m.project_id WHERE t.id = ? AND m.profile = ?",
                (old["topic_id"], old["profile"])):
            return
        with self.store.txn():
            row = row or self.book.begin_move(old)
            self.book.patch(row.key, lead_stopped=True, tell=LEAD_NOTICE)

    def _drop_orphan(self, key: str) -> None:
        row = self.book.by_key(key)
        if row is None or (_busy_elsewhere(row) and not _draft(row).get("moving")) or not self.book.orphan(row):
            return
        job_id = row.job_id
        if not job_id and _draft(row).get("attempted", True):
            found = self._find(row)
            if not found and self._fresh(row):
                return  # 지우기 전에 보낸 만들기가 아직 끝나지 않았을 수 있다.
            job_id = found.id if found else None
        self._remove(row, job_id)

    def _delete(self, profile: str, job_id: str) -> None:
        try:
            self.cron.remove(profile, job_id)
        except CronNotFound:
            pass

    def _drop_link(self, key: str) -> None:
        closed = self.book.drop(key)
        self._missing.pop(key, None)
        self._retry.pop(key, None)
        self.note_closed_choices(closed)

    def link(self, profile: str, job_id: str, changes: dict[str, Any]) -> Row:
        """연결을 저장한다. 고르기 전용 연결을 끄거나 다른 대화로 바꾸면 앞서 물은 카드도 닫는다."""
        with self.store.txn():
            old = self.book.get(profile, job_id)
            saved = self.book.put(profile, job_id, changes)
            closed = []
            if old and old.choice_only and (not saved.choice_only or saved.topic_id != old.topic_id):
                closed = choice_cards.expire_link(self.store, profile, job_id)
        self.note_closed_choices(closed)
        return saved

    def note_closed_choices(self, topic_ids: list[str]) -> None:
        with self._turn:
            self._closed_choices.update(topic_ids)

    def take_closed_choices(self) -> set[str]:
        """작업 스레드에서 예약을 거두며 닫은 주제들. 이벤트는 웹 루프에 돌아와서 낸다."""
        with self._turn:
            closed, self._closed_choices = self._closed_choices, set()
            return closed

    def _remove(self, row: Row, job_id: str | None) -> None:
        if job_id:
            self._delete(row.profile, job_id)
        if row.key.startswith(MOVE_KEY) and not row.signal:
            self.store.run("DELETE FROM daily_jobs WHERE id = ?", (row.key.removeprefix(MOVE_KEY),))
        try:
            keep = not row.signal and self._has_result(row)
        except _FAILURES:
            keep = True  # 예약은 지웠다. 남은 결과가 있는지는 다음 정리 때 다시 본다
        if not keep:
            self._drop_link(row.key)

    def _absent_twice(self, row: Row, present: dict[str, CronJob]) -> bool:
        if not row.job_id or row.job_id in present:
            self._missing.pop(row.key, None)
            return False
        ident = (row.profile, row.job_id)
        previous = self._missing.get(row.key)
        self._missing[row.key] = ident
        return previous == ident

    def check_signals(self, profile: str, jobs: list[CronJob], rows: list[Row] | None = None) -> None:
        """신호 처리기가 읽은 멈춤·완료 포함 전체 목록이다. 일반 예약의 자동 정리와 분리한다."""
        from .signals import signal_target

        present = {job.id: job for job in jobs}
        for row in self.book.signals() if rows is None else rows:
            if row.profile != profile or not self._absent_twice(row, present):
                continue
            with self._hold(row.key, wait=False) as free:
                if not free:
                    continue
                with self.store.txn():
                    if self.book.by_key(row.key) != row:
                        continue
                    saved = _draft(row)
                    if saved.get("tell"):
                        continue
                    allowed = signal_target(self.store, row) is not None
                    consumed = not row.due and saved.get("consumed_at") and self._expired(row)
                    if consumed or (not allowed and row.signal == "artifact"):
                        self._drop_link(row.key)
                        continue
                    missing = dict(saved, missing=True)
                    missing.pop("supplement", None)
                    if row.artifact_id:
                        missing["missing_artifact_id"] = row.artifact_id
                    if allowed:
                        missing["tell"] = "예약이 Hermes에서 사라져 실행이 멈췄어요."
                    self.book.update(row.key, due=None, artifact_id=None, draft=missing)
                    self._missing.pop(row.key, None)

    def _sweep(self, down: set[str]) -> None:
        """일반 예약의 행을 지운다. 완전한 목록에서 두 번 연속 없고 넣지 않은 결과도 없을 때."""
        mine: dict[str, list[Row]] = defaultdict(list)
        for row in self.book.links():
            if not row.signal and not _busy_elsewhere(row) and not self.book.orphan(row):
                mine[row.profile].append(row)
        for profile, rows in mine.items():
            if profile in down:
                continue
            try:
                present = {job.id: job for job in self.cron.jobs(profile)}
            except _FAILURES as exc:
                log.warning("예약 목록 읽기 실패: %s", type(exc).__name__)
                continue
            for row in rows:
                if self._absent_twice(row, present):
                    self._attempt(row.key, profile, down, self._forget)
                elif row.state == "created" and _draft(row).get("waiting") and row.job_id in present:
                    self._attempt(row.key, profile, down, lambda _: self._start(row, present[row.job_id]))

    def _forget(self, key: str) -> None:
        row = self.book.by_key(key)
        if (row is not None and not row.signal and not _busy_elsewhere(row)
                and self._missing.get(key) == (row.profile, row.job_id) and not self._has_result(row)):
            self._drop_link(key)

    def _has_result(self, row: Row) -> bool:
        """대화에 아직 넣지 않은 실행이 있다. 하루 넘게 끝나지 않은 실행은 기다리지 않는다."""
        if row.topic_id is None or row.job_id is None:
            return False
        try:
            runs = linked_runs(self.cron, row)
        except (CronNotFound, HermesUnsupported):
            return False
        recent = format_ts(self.clock.now() - _DAY)
        return any(run.started_at > recent if run.ended_at is None else not self.book.seen_run(row.profile, run.key)
                   for run in runs)
