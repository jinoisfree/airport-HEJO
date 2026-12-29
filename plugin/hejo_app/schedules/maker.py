"""예약 만들기와 이전 매일 예약 옮기기(계약 6절 **예약**의 만들기 순서, 1.12절).

헤드의 예약과 옮기기가 같은 순서를 쓰고 같은 `key`는 예약 하나만 만든다. 모든 함수는 막히는 호출이라 작업 스레드에서 부른다.
이벤트는 내지 않는다. 대화에 알릴 말은 `Notice`로 돌려준다.

순서: `making` 행 → Hermes에 멈춘 채 만들기(이유 `HEJO <key>`) → 목록에서 확인 → `created`(옮기기면 같은 트랜잭션에서 옛 행 삭제)
→ 켜기 → `ready`. 어디서 끊겨도 그 이유로 같은 예약을 다시 찾는다."""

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

from ..clock import Clock, format_ts, in_zone, normalize_ts, parse_ts
from ..constants import FINANCE_PROJECT_KIND, HEAD_TIMEZONE, SCHEDULE_MOVE_GUARD_MINUTES
from ..hermes_cron import CronConflict, CronDraft, CronJob, CronNotFound, CronRun, HermesCron
from ..runner import HermesError, HermesUnavailable, HermesUnsupported
from ..store import Store
from .book import Book, Row

log = logging.getLogger("hejo_app")

_MOVE = "daily:"                          # 옮기기 `key`의 앞머리. 뒤는 `daily_jobs.id`
_DAY = timedelta(days=1)
_GUARD = timedelta(minutes=SCHEDULE_MOVE_GUARD_MINUTES)
_LOST = timedelta(minutes=5)              # 만들어졌는지 모르는 예약을 목록에서 찾아보는 시간. 그동안은 다시 만들지 않는다
_SWEEP = timedelta(minutes=10)            # 사라진 예약을 찾는 간격, Hermes가 거절한 옮기기를 다시 해 보는 간격
_FIRST_RUNS = 20                         # 예약 하나에서 처음 읽는 실행 수
_FAILURES = (HermesError, HermesUnavailable, CronNotFound, CronConflict)
_DAILY = re.compile(r"(\d{1,2}) (\d{1,2}) \* \* \*")
_SOURCE_LINE = "웹 검색으로 확인하고 출처 링크를 함께 적어 줘"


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


def _reason(key: str) -> str:
    return f"HEJO {key}"


def _draft(row: Row) -> dict[str, Any]:
    return row.draft or {}


def _daily(row: Row) -> bool:
    return _DAILY.fullmatch(_draft(row)["schedule"]) is not None


def _when(ts: str) -> str:
    return f"{in_zone(parse_ts(ts), HEAD_TIMEZONE):%Y-%m-%d %H:%M} (한국)"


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
    return not job.enabled and job.paused_reason == _reason(row.key)


class Maker:
    def __init__(self, store: Store, book: Book, cron: HermesCron, clock: Clock) -> None:
        self.store, self.book, self.cron, self.clock = store, book, cron, clock
        self._turn = threading.Condition()
        self._busy: set[str] = set()             # 지금 다루는 `key`
        self._missing: dict[str, int] = {}       # 목록에 연속으로 없던 횟수
        self._retry: dict[str, datetime] = {}    # Hermes가 거절한 옮기기를 다시 해 볼 시각
        self._swept: datetime | None = None

    # -- 부르는 쪽 ----------------------------------------------------------------------------------------------
    def make(self, key: str, *, profile: str, draft: CronDraft, topic_id: str | None, owner: str, first: str | None = None) -> Made:
        with self._hold(key):
            row = self.book.by_key(key)
            fresh = row is None or row.job_id is None
            if row is None:
                row = self.book.begin(key, profile=profile, owner=owner, name=draft.name, draft={**asdict(draft), "first": first},
                                      topic_id=topic_id)
                self._created(row, self._find_or_create(row, began=True))
            elif fresh:
                self._created(row, self._find_or_create(row, began=False))
            row = self.book.by_key(key)
            assert row is not None and row.job_id is not None
            job = None
            try:
                job = self._job(row) if row.state == "ready" else self._start(row)
            except _FAILURES as exc:  # 예약은 있다. 켜기는 다음 점검이 이어 간다
                log.warning("예약 %s 켜기 실패: %s", key, type(exc).__name__)
            return Made(row.job_id, self._next_run(row, job), fresh)

    def cancel(self, row: Row) -> None:
        """Hermes에서 지우고(실행 중이면 그 실행도 멈춘다) 행도 지운다. Hermes에 이미 없으면 행만 지운다.
        대화에 아직 넣지 않은 결과가 있으면 행을 남긴다. 결과를 넣은 뒤 사라진 예약 정리가 지운다."""
        with self._hold(row.key):
            now = self.book.by_key(row.key)
            if now is None:
                return
            job_id = now.job_id
            if job_id is None:
                found = self._find(now)
                job_id = found.id if found else None
            self._remove(now, job_id)

    def moving(self) -> int:
        """아직 옮기지 못한 매일 예약의 수. 옮기지 않는 것(아티팩트 예약, 금융 공간의 예약)은 빼고 센다."""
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
            if row.job_id:
                self._attempt(row.key, row.profile, down, self._drop_orphan)
        for row in self.book.unfinished():
            self._attempt(row.key, row.profile, down, lambda key: self._settle(key, sweep))
        for old in self._movable():
            key = _MOVE + old["id"]
            if self._open(old["due"]) and self._retry.get(key, now) <= now:
                if not self._attempt(key, old["profile"], down, self._move) and old["profile"] not in down:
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
                log.warning("예약 %s 이어 가기 실패: %s", key, type(exc).__name__)
                return False

    # -- 목록에서 찾기 --------------------------------------------------------------------------------------------
    def _find(self, row: Row) -> CronJob | None:
        """번호를 적기 전의 예약을 멈춘 이유로 찾는다."""
        return next((j for j in self.cron.jobs(row.profile) if j.paused_reason == _reason(row.key)), None)

    def _job(self, row: Row) -> CronJob | None:
        return next((j for j in self.cron.jobs(row.profile) if j.id == row.job_id), None)

    # -- 만들기 단계 ----------------------------------------------------------------------------------------------
    def _create(self, row: Row) -> str:
        """멈춘 채 만들고 다시 읽어 확인한다."""
        saved = _draft(row)
        job_id = self.cron.create(row.profile, CronDraft(**{f.name: saved.get(f.name) for f in fields(CronDraft)}), _reason(row.key))
        found = self._find(row)
        if found is None:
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
        if not began and self._fresh(row):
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
        return self.clock.now() - parse_ts(row.since) <= _LOST

    def _created(self, row: Row, job_id: str) -> bool:
        """예약 번호를 적는다. 옮기기는 옛 행이 그대로이고 아직 옮겨도 되는 때에만 옛 행을 지우며 함께 적는다. 못 적었으면 거짓."""
        with self.store.txn():
            if row.key.startswith(_MOVE):
                old_id, first = row.key.removeprefix(_MOVE), _draft(row)["first"]
                if not any(old["due"] == first and self._open(first) for old in self._movable(old_id)):
                    return False
                self.store.run("DELETE FROM daily_jobs WHERE id = ?", (old_id,))
            self.book.created(row.key, job_id)
            return True

    def _start(self, row: Row) -> CronJob | None:
        """`created` 행의 예약을 켜고 `ready`로 바꾼다. 첫 실행일이 멀면 멈춘 채 까닭만 적는다. 지금 예약의 모습을 돌려준다."""
        job = self._job(row)
        if job is None:
            return None  # 사용자가 지웠다. 행은 사라진 예약 정리가 지운다
        row = self._retimed(row, job)
        waits = self._waits(row)
        if waits:
            first = _when(_draft(row)["first"])
            self.book.waiting(row.key, "첫 실행일을 기다리고 있어요. "
                              + (f"첫 실행은 {first}이에요." if _daily(row) else f"{first.split()[0]}부터 실행해요."))
        if _untouched(row, job):
            if waits:
                return job
            try:
                self.cron.resume(row.profile, job.id)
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
        self.book.ready(row.key, tell=self._skipped(row, job))
        return job

    def _retimed(self, row: Row, job: CronJob) -> Row:
        """첫 실행일을 기다리는 동안 사용자가 일정을 고쳤으면 첫 실행 시각도 그 일정에 맞춘다. 첫 실행일은 그대로다."""
        saved = _draft(row)
        if not saved.get("first") or job.schedule == saved["schedule"]:
            return row
        first = in_zone(parse_ts(saved["first"]), HEAD_TIMEZONE)
        daily = _DAILY.fullmatch(job.schedule)
        minute, hour = (int(daily[1]), int(daily[2])) if daily else (0, 0)
        self.book.retime(row.key, job.schedule, format_ts(first.replace(hour=hour, minute=minute, second=0, microsecond=0)))
        return self.book.by_key(row.key) or row

    def _waits(self, row: Row) -> bool:
        """첫 실행일이 다음 차례보다 뒤다. 매일 예약은 하루 앞의 차례가 지나야 다음 차례가 첫 실행일이 된다. 사용자가 다른 일정으로
        고친 것은 첫 실행일이 될 때까지 기다린다."""
        saved, now = _draft(row), self.clock.now()
        if not saved.get("first"):
            return False
        first = parse_ts(saved["first"])
        return now <= first - _DAY if _daily(row) else now < first

    def _expired(self, row: Row) -> bool:
        saved = _draft(row)
        once = normalize_ts(saved.get("schedule"), saved.get("timezone") or HEAD_TIMEZONE)  # 반복 일정이면 `None`
        return once is not None and parse_ts(once) <= self.clock.now()

    def _skipped(self, row: Row, job: CronJob) -> str | None:
        """켜기가 늦어 첫 실행을 놓쳤을 때의 안내."""
        first, now = _draft(row).get("first"), self.clock.now()
        if not first or not _daily(row) or not job.enabled or not job.next_run_at or parse_ts(first) > now or job.next_run_at <= first:
            return None
        try:
            if any(run.started_at >= first for run in self.cron.runs(row.profile, job.id)):
                return None  # 켠 것을 적지 못했을 뿐 제때 실행했다
        except (HermesError, CronNotFound):
            return None  # 실행했는지 모르면 건너뛰었다고 하지 않는다
        same_day = in_zone(parse_ts(first), HEAD_TIMEZONE).date() == in_zone(now, HEAD_TIMEZONE).date()
        return f"{'오늘' if same_day else '그동안의'} 예약은 건너뛰었어요. 다음 실행은 {_when(job.next_run_at)}이에요."

    def _next_run(self, row: Row, job: CronJob | None) -> str | None:
        if job is not None and not _untouched(row, job):
            return job.next_run_at if job.enabled else None
        first = _draft(row).get("first")
        return first if first and parse_ts(first) > self.clock.now() else None

    # -- 점검이 하는 일 -------------------------------------------------------------------------------------------
    def _settle(self, key: str, sweep: bool) -> None:
        """끝나지 않은 만들기 하나를 이어 간다. 새로 만들지는 않는다(옮기기는 `_move`가 다시 만든다)."""
        row = self.book.by_key(key)
        if row is None or row.state == "ready":
            return
        orphan = row.owner == "chat" and row.wants_topic and row.topic_id is None
        if row.job_id:
            # 첫 실행일을 기다리는 동안에는 사용자가 손댔는지만 가끔 본다
            if not orphan and (sweep or not self._waits(row) or not _draft(row).get("waiting")):
                self._start(row)
            return
        is_move = key.startswith(_MOVE)
        if is_move and self.store.one("SELECT 1 FROM daily_jobs WHERE id = ?", (key.removeprefix(_MOVE),)):
            return
        found = self._find(row)
        if found is None:
            if not self._fresh(row):
                self.book.drop(key)
        elif orphan or is_move:
            self._remove(row, found.id)  # 그사이 대화를 지웠거나 옛 예약을 취소했다
        else:
            self._created(row, found.id)
            row = self.book.by_key(key)
            assert row is not None
            self._start(row)

    def _movable(self, old_id: str | None = None) -> list[sqlite3.Row]:
        """옮길 수 있는 매일 예약. 보관한 주제, 고객 주제, 빠진 직원의 것은 옛 실행기도 건너뛰므로 그대로 둔다. 금융 공간의 것은
        옮기지 않는다: 가계부 도구는 그 주제의 세션에서만 되고 Hermes 예약은 새 세션에서 돈다(계약 1.9.1절)."""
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
        old = next(iter(self._movable(key.removeprefix(_MOVE))), None)
        if old is None or not self._open(old["due"]):
            return
        draft = daily_draft(old["prompt"], parse_ts(old["due"]), project_folder(self.store, old["topic_id"]))
        before = self.book.by_key(key)
        if before is not None and self._fresh(before) and self._find(before) is None:
            return  # 앞서 시작한 만들기가 아직 돌고 있을 수 있다. 지금 또 만들면 예약이 둘이 된다
        with self.store.txn():
            self.book.drop(key)  # 번호를 적기 전에 끊긴 행이면 그사이 넘어간 `due`로 새로 적는다
            row = self.book.begin(key, profile=old["profile"], owner="chat", name=draft.name,
                                  draft={**asdict(draft), "first": old["due"], "moved": dict(old)}, topic_id=old["topic_id"])
        found = self._find(row)
        if self._created(row, found.id if found else self._create(row)):
            row = self.book.by_key(key)
            assert row is not None
            self._start(row)

    def _drop_orphan(self, key: str) -> None:
        row = self.book.by_key(key)
        if row is not None and row.owner == "chat" and row.wants_topic and row.topic_id is None:
            self._remove(row, row.job_id)

    def _delete(self, profile: str, job_id: str) -> None:
        try:
            self.cron.remove(profile, job_id)
        except CronNotFound:
            pass

    def _remove(self, row: Row, job_id: str | None) -> None:
        if job_id:
            self._delete(row.profile, job_id)
        if row.key.startswith(_MOVE):
            self.store.run("DELETE FROM daily_jobs WHERE id = ?", (row.key.removeprefix(_MOVE),))
        try:
            keep = self._has_result(row)
        except _FAILURES:
            keep = True  # 예약은 지웠다. 남은 결과가 있는지는 다음 정리 때 다시 본다
        if not keep:
            self.book.drop(row.key)
            self._missing.pop(row.key, None)

    def _sweep(self, down: set[str]) -> None:
        """Hermes에서 사라진 예약의 행을 지운다: 완전한 목록에서 두 번 연속 없고 넣지 않은 결과도 없을 때."""
        mine: dict[str, list[Row]] = defaultdict(list)
        for row in self.book.links():  # 목록보다 먼저 읽는다(그사이 생긴 예약을 없다고 보지 않게)
            mine[row.profile].append(row)
        for profile, rows in mine.items():
            if profile in down:
                continue
            try:
                present = {job.id for job in self.cron.jobs(profile)}
            except _FAILURES as exc:
                log.warning("예약 목록 읽기 실패: %s", type(exc).__name__)
                continue
            for row in rows:
                if row.job_id in present:
                    self._missing.pop(row.key, None)
                    continue
                self._missing[row.key] = self._missing.get(row.key, 0) + 1
                if self._missing[row.key] >= 2:
                    self._attempt(row.key, profile, down, self._forget)

    def _forget(self, key: str) -> None:
        row = self.book.by_key(key)
        if row is None or not self._has_result(row):
            self.book.drop(key)
            self._missing.pop(key, None)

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
