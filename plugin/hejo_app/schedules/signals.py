"""Hermes에서 받은 실행 시각을 등록된 차례와 대조하고, 원래 대화에 한 번만 보낸다."""

from __future__ import annotations

import asyncio
import logging
import sqlite3
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import TYPE_CHECKING

from .. import finance_lead, finance_space
from ..clock import format_ts, in_zone, parse_ts
from ..constants import HEAD_TIMEZONE
from ..finance_store import state_for
from ..hermes_cron import CronConflict, CronJob, CronNotFound, HermesCron
from ..store import Store
from .book import Book, Row, artifact_text
from .timing import interval, next_due, same_schedule

if TYPE_CHECKING:
    from ..service import Service
    from .maker import Maker

log = logging.getLogger("hejo_app")

_SKEW = timedelta(seconds=60)  # Hermes의 FIRE_CLAIM_SKEW_SECONDS
_STOPPED = ("paused", "lead_stopped", "missing", "moving", "restored_at", "transfer", "transferring_to")
_MISSED = "예약 시각이 지나 이번 차례를 실행하지 못했어요."


@dataclass(frozen=True)
class SignalStep:
    deliver: bool
    next_due: datetime | None  # 한 번짜리를 소비하면 None


def signal_step(*, due: datetime, last_run_at: datetime | None, consumed_at: datetime | None, now: datetime,
                cron: str | None = None, interval: timedelta | None = None, zone: str = HEAD_TIMEZONE) -> SignalStep | None:
    """미처리 신호가 없으면 None. 있으면 가장 최근 차례 한 건의 전달 여부와 다음 차례를 준다.

    due는 HEJO의 첫 미처리 차례다. 1분 간격에서는 방금 쓴 신호가 다음 차례의 허용 범위에도
    걸리므로, 직전에 소비한 last_run_at도 함께 대조한다. 일찍 온 신호는 예정 시각까지 기다린다.
    """
    if any(t.utcoffset() is None for t in (now, due, last_run_at, consumed_at) if t is not None):
        raise ValueError("신호 시각에 시간대가 필요합니다.")
    if interval is not None and (interval <= timedelta(0) or cron is not None):
        raise ValueError("반복 일정은 cron식 또는 양수인 주기 하나여야 합니다.")
    if cron is not None and len(cron.split()) != 5:
        raise ValueError("cron식은 다섯 칸이어야 합니다.")
    if last_run_at is None:
        return None
    now, due, ran = (t.astimezone(timezone.utc) for t in (now, due, last_run_at))
    if now < due or ran > now or due - ran > _SKEW or (consumed_at is not None and ran <= consumed_at):
        return None

    midnight = in_zone(now, HEAD_TIMEZONE).replace(hour=0, minute=0, second=0, microsecond=0)
    cutoff = min(midnight.astimezone(timezone.utc), now - timedelta(hours=1))
    through = max(due, ran)
    if interval is not None:
        # Hermes는 완료 시각에 주기를 더한다. 이른 신호로 다음 차례를 앞당기지는 않는다.
        return SignalStep(through >= cutoff, through + interval)
    if cron is not None:
        # 긴 중단에도 매분 순회하지 않는다. 허용 구간 안에 차례가 하나라도 있으면 마지막 것만 전달한다.
        # 경계가 정각에서 1㎲라도 지났으면 직전 정각은 허용하지 않는다.
        before = (cutoff - timedelta.resolution).replace(microsecond=0)
        deliver = due >= cutoff or (through >= cutoff and next_due(before, cron, zone) <= through)
        return SignalStep(deliver, next_due(through, cron, zone))
    return SignalStep(due >= cutoff, None)


def artifact_prompt(artifact: sqlite3.Row) -> str:
    return artifact_text(artifact["id"], artifact["title"])


def signal_target(store: Store, row: Row) -> tuple[str, sqlite3.Row | None] | None:
    """글을 넣는 트랜잭션 안에서 승인 당시의 주제와 현재 자격을 확인한다. 안내 글도 같은 검사를 거친다."""
    from ..artifacts.repo import ArtifactRepo

    draft = row.draft or {}
    if not row.topic_id or row.topic_id != draft.get("approved_topic_id"):
        return None
    project = store.scalar(
        "SELECT p.id FROM topics t JOIN projects p ON p.id=t.project_id "
        "JOIN project_members m ON m.project_id=p.id AND m.profile=? "
        "WHERE t.id=? AND t.archived=0 AND t.secret=0 AND t.origin IS NULL AND t.origin_session_id IS NULL",
        (row.profile, row.topic_id))
    if project is None:
        return None
    if row.signal == "finance" and not row.artifact_id and finance_space.is_finance(store, project):
        with state_for(store, read_only=True) as state:
            if finance_lead.current(state)[0] == row.profile:
                return project, None
    if row.signal == "artifact":
        # 사라짐 안내는 실행 자격을 거두고 연결을 끊은 뒤에도 원래 아티팩트를 확인한다.
        artifact_id = row.artifact_id or (draft.get("missing") and draft.get("missing_artifact_id"))
        artifact = ArtifactRepo(store).row(artifact_id) if artifact_id else None
        if (artifact is not None and artifact["topic_id"] == row.topic_id and artifact["profile"] == row.profile
                and artifact["trashed_at"] is None):
            return project, artifact
    return None


class Signals:
    def __init__(self, service: Service, book: Book, cron: HermesCron, *, maker: Maker) -> None:
        self.service, self.book, self.cron, self.maker = service, book, cron, maker
        self.store = book.store

    async def tick(self) -> None:
        await asyncio.to_thread(self._stop_former_lead)
        staff: dict[str, list[Row]] = {}
        for row in self.book.signals():
            staff.setdefault(row.profile, []).append(row)
        for profile, rows in staff.items():
            try:
                jobs = await asyncio.to_thread(self.cron.jobs, profile)
                await asyncio.to_thread(self.maker.check_signals, profile, jobs, rows)
            except Exception as exc:  # noqa: BLE001 - 다른 직원은 계속 확인한다
                log.warning("예약 신호 목록 확인 실패: %s", type(exc).__name__)
                continue
            by_id = {job.id: job for job in jobs}
            for row in rows:
                job = by_id.get(row.job_id)
                if job is None or not row.due or not self._ready(row):
                    continue
                try:
                    with self.maker._hold(row.key, wait=False) as free:
                        if free and row == self.book.by_key(row.key):
                            await self._check(row, job)
                except Exception as exc:  # noqa: BLE001 - 다음 점검에서 같은 차례를 다시 확인한다
                    log.warning("예약 신호 처리 실패: %s", type(exc).__name__)

    def _stop_former_lead(self) -> None:
        """금융 총괄이 바뀌면 그 직원의 금융 예약을 새 총괄로 옮기지 않고 멈춘다. 사용자가 이미 멈춘 것은 그대로 둔다."""
        from .maker import LEAD_NOTICE

        rows = [row for row in self.book.all_signals() if row.signal == "finance" and row.job_id and row.state != "making"
                and not Book.orphan(row) and not any((row.draft or {}).get(k) for k in _STOPPED)]
        if not rows:
            return
        with state_for(self.store, read_only=True) as state:
            lead = finance_lead.current(state)[0]
        for row in rows:
            if row.profile == lead:
                continue
            try:
                with self.maker._hold(row.key, wait=False) as free:
                    if free and row == self.book.by_key(row.key):
                        self.maker.timing.stop(row, LEAD_NOTICE)
            except Exception as exc:  # noqa: BLE001 - 멈추기 전에도 `signal_target`이 전달을 막는다. 다음 점검에서 다시 한다
                log.warning("총괄이 바뀐 금융 예약을 멈추지 못함(예약 %s): %s", row.job_id, type(exc).__name__)

    @staticmethod
    def _ready(row: Row) -> bool:
        draft = row.draft or {}
        return (row.state == "ready" and row.signal in ("finance", "artifact") and not Book.orphan(row)
                and not any(draft.get(k) for k in ("hold", "missing", "resume", "restored_at", "transfer", "transferring_to")))

    async def _check(self, row: Row, job: CronJob) -> None:
        if job.conflicts_with_signal:
            log.warning("등록된 예약과 실행 설정이 다른 신호를 보류함")
            return
        draft = row.draft
        schedule, zone = draft["schedule"], draft.get("timezone") or HEAD_TIMEZONE
        period = interval(schedule)
        cron = schedule if len(schedule.split()) == 5 else None
        # 완료된 한 번짜리는 목록에 다음 시각이 없어도 마지막 실행 시각을 한 번 확인한다.
        completed = not period and not cron and job.state == "completed"
        if not completed and (not job.enabled or job.state in ("paused", "completed")):
            return
        same = same_schedule(job, schedule, zone)
        if same is False:
            if not completed:
                await asyncio.to_thread(self.cron.edit, row.profile, job.id, {"schedule": schedule, "timezone": zone}, signal=True)
            return
        if same is None and not completed:
            log.warning("예약 신호의 실제 일정을 확인할 수 없어 보류함")
            return
        stamp = max(job.last_run_at or "", draft.get("supplement") or "")
        if not stamp or draft.get("tell"):
            return
        previous = draft.get("consumed_at")
        step = signal_step(due=parse_ts(row.due), last_run_at=parse_ts(stamp), consumed_at=parse_ts(previous) if previous else None,
                           now=self.service.clock.now(), cron=cron, interval=period, zone=zone)
        if step:
            self._deliver(row, step, stamp)

    def run(self, profile: str, job_id: str) -> None:
        """헤드 도구 스레드에서 부른다. 사용자의 즉시 요청은 정기 차례를 소비하지 않는다."""
        row = self.book.get(profile, job_id)
        if not row:
            raise CronNotFound(job_id)
        with self.maker._hold(row.key, wait=False) as free:
            if not free or not self._ready(row):
                raise CronConflict(job_id)
            job = next((j for j in self.cron.jobs(profile) if j.id == job_id), None)
            if not job:
                raise CronNotFound(job_id)
            if not job.enabled or job.state in ("paused", "completed") or job.conflicts_with_signal:
                raise CronConflict(job_id)
            self._deliver(row)

    def _deliver(self, row: Row, step: SignalStep | None = None, stamp: str | None = None) -> None:
        from ..artifacts.repo import ArtifactContext
        from .maker import Notice

        try:
            asyncio.get_running_loop()
            caller = None
        except RuntimeError:
            caller = self.service.head_desk.loop
            if caller is None or caller.is_closed():
                raise CronConflict(row.job_id) from None

        missed = step is not None and not step.deliver
        with self.store.txn():
            if step is not None:
                if not self.book.advance(row, consumed_at=stamp, next_due=format_ts(step.next_due) if step.next_due else None,
                                         tell=_MISSED if missed else None):
                    return
            elif self.book.by_key(row.key) != row:
                raise CronConflict(row.job_id)
            if not missed:
                target = signal_target(self.store, row)
                if not target:
                    if step is not None:
                        return  # 자격이 없어진 정기 차례는 넘긴다.
                    raise CronConflict(row.job_id)
                project, artifact = target
                prompt = artifact_prompt(artifact) if artifact is not None else row.draft["signal_prompt"]
                message, deliveries = self.service._insert_user_message(
                    row.topic_id, project, f"[HEJO 매일 실행 {row.job_id}] {prompt}", [row.profile], [], "queue",
                    self.store.now_ts(), written_by="system")
                if artifact is not None:
                    context = ArtifactContext("revise", artifact["id"], artifact["version"])
                    self.service.artifacts.add_request(message, row.topic_id, context)

        # 커밋 뒤에만 전달한다. 안내 글 저장 실패는 draft.tell로, 전달 중단은 기존 대화 복구로 이어진다.
        if missed:
            self.service.schedules.results.say(Notice(row.key, row.topic_id, row.profile, _MISSED))
        elif caller is not None:
            caller.call_soon_threadsafe(self.service.engine.schedule_after_send, message, deliveries)
        else:
            self.service.engine.schedule_after_send(message, deliveries)
