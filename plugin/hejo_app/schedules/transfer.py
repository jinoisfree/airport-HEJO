"""헤드의 직원 변경(계약 6절). 한 예약의 원본과 멈춘 사본을 같은 잠금으로 다룬다.

사본에 복사·멈춤·인계 단계를 기록한다. 인계가 끝나면 원본에 결과 대기만 남긴다.
결과 쓰기와 이벤트는 기존 Results.tick이 웹 루프에서 맡는다.
"""

from __future__ import annotations

import logging
from dataclasses import asdict, replace
from typing import Any

from .. import choice_cards, finance_lead
from ..errors import ApiError
from ..finance_store import state_for
from ..head.types import Refused
from ..hermes_cron import CronConflict, CronDraft, CronJob, CronNotFound
from ..runner import HermesError
from .api import check_topic
from .book import Row, signal_name
from .maker import Maker, MakeUnconfirmed, _untouched, linked_runs

log = logging.getLogger("hejo_app")


class Transfer:
    def __init__(self, maker: Maker, service: Any):
        self.maker, self.service = maker, service
        self.cron, self.book = maker.cron, maker.book

    def _job(self, profile: str, job_id: str) -> CronJob:
        job = next((j for j in self.cron.jobs(profile) if j.id == job_id), None)
        if job is None:
            raise CronNotFound(job_id)
        return job

    def _allowed(self, profile: str, to_profile: str) -> str:
        scope = self.service.head.scope
        if profile == to_profile or not scope.is_managed(profile) or not scope.is_managed(to_profile):
            raise Refused("직원을 바꿀 수 없습니다. 두 직원의 관리 범위를 확인하세요.")
        return scope.head()

    def _topic(self, profile: str, topic_id: str | None, signal: str | None, choice_only: bool) -> None:
        if not topic_id:
            if signal:
                raise Refused("금융 예약을 받을 금융 주제를 정해 주세요.")
            return
        try:
            check_topic(self.service, topic_id, profile, finance=signal == "finance", choice_only=choice_only)
            if signal == "finance":
                with state_for(self.maker.store, read_only=True) as state:
                    lead = finance_lead.current(state)[0]
                if lead != profile:
                    raise Refused("금융 예약은 금융 공간의 현재 금융 총괄에게만 옮길 수 있습니다.")
        except ApiError:
            raise Refused("새 직원이 예약 결과를 받을 수 있는 주제를 정해 주세요.") from None

    def _notes(self, profile: str, job_id: str) -> dict[str, str]:
        notes = self.cron.notes(profile, job_id)
        if any(not n.editable or n.value is None for n in notes):
            raise Refused("읽어서 그대로 옮길 수 없는 메모가 있습니다.")
        return {n.key: n.value for n in notes}

    def _settings(self, profile: str, job_id: str, target: str) -> CronDraft:
        job = self._job(profile, job_id)
        row = self.book.get(profile, job_id)
        saved = (row.draft or {}) if row else {}
        if (job.name.lower().startswith("hejo-recall") or job.state == "completed"
                or any(saved.get(k) for k in ("missing", "restored_at", "resume", "tell"))):
            raise CronConflict(job_id)
        if row and row.signal:
            if (row.signal != "finance" or not row.topic_id or not row.due
                    or saved.get("approved_topic_id") != row.topic_id):
                raise CronConflict(job_id)
            draft = CronDraft(signal_name(row.signal), "", saved["schedule"], saved.get("timezone"),
                              signal=row.signal, catch_up=True, repeat=job.repeat, completed=job.completed)
        else:
            draft = self.cron.detail(profile, job_id)
            if draft.unsupported:
                raise Refused("그대로 옮길 수 없는 설정이 있습니다. " + ", ".join(draft.unsupported))
            if draft.skills:
                enabled = {s.name for s in self.service.admin.list_skills(target) if s.enabled}
                if not enabled.issuperset(draft.skills):
                    raise Refused("새 직원에게 없는 스킬이 있습니다.")
        if draft.repeat is not None and draft.repeat <= draft.completed:
            raise CronConflict(job_id)
        remaining = draft.repeat - draft.completed if draft.repeat is not None else None
        return replace(draft, repeat=remaining, completed=0)

    def preflight(self, profile: str, job_id: str, to_profile: str, *, name: str | None = None) -> CronDraft:
        """한 요청에 함께 든 다른 변경도 쓰기 전에 거절할 수 있어야 한다."""
        self._allowed(profile, to_profile)
        draft = self._settings(profile, job_id, to_profile)
        if not draft.signal:
            if name and any(job.id != job_id and job.name == name for job in self.cron.jobs(profile)):
                raise Refused("현재 직원에게 같은 이름의 예약이 있어 설정을 확인할 수 없습니다.")
            if any(job.name == (name or draft.name) for job in self.cron.jobs(to_profile)):
                raise Refused("새 직원에게 같은 이름의 예약이 있어 설정을 확인할 수 없습니다.")
        self._notes(profile, job_id)
        return draft

    def change(self, profile: str, job_id: str, to_profile: str, *, topic_id: str | None) -> CronJob:
        key = f"staff:{profile}:{job_id}"
        with self.maker._hold(key):
            head = self._allowed(profile, to_profile)
            row = self.book.by_key(key)
            if row is None:
                row = self._begin(key, profile, job_id, to_profile, topic_id, head)
            if row.profile != to_profile or row.topic_id != topic_id:
                raise CronConflict(job_id)
            if not (row.draft or {}).get("transfer"):
                return self._job(row.profile, row.job_id)
            return self._step(row)

    def _begin(self, key: str, profile: str, job_id: str, target: str, topic_id: str | None, head: str) -> Row:
        draft = self.preflight(profile, job_id, target)
        with self.maker.store.txn():
            old = self.book.get(profile, job_id) or self.book.put(profile, job_id, {"name": draft.name})
            self._topic(target, topic_id, draft.signal, old.choice_only)
            saved = old.draft or {}
            if old.signal != draft.signal or any(saved.get(k) for k in ("transfer", "transferring_to", "tell")):
                raise CronConflict(job_id)
            state = {"profile": profile, "job_id": job_id, "head": head, "topic": topic_id, "stage": "copy"}
            data = asdict(draft)
            data.pop("signal")
            data.update(transfer=state, start=saved.get("start"), first=saved.get("first"))
            if old.signal:
                data.update(signal_name=saved["signal_name"], signal_prompt=saved["signal_prompt"],
                            approved_topic_id=topic_id, consumed_at=saved.get("consumed_at"))
            self.book.patch(old.key, transferring_to=key)
            return self.book.begin(key, profile=target, owner=old.owner, name=draft.name, draft=data,
                                   topic_id=topic_id, signal=old.signal, due=old.due, choice_only=old.choice_only)

    def recover(self) -> None:
        for item in self.book.transfers():
            state = item.draft["transfer"]
            key = state.get("target_key", item.key)
            with self.maker._hold(key, wait=False) as free:
                if not free:
                    continue
                row = self.book.by_key(item.key)
                if row is None or not (row.draft or {}).get("transfer"):
                    continue
                try:
                    if row.draft["transfer"]["stage"] == "drain":
                        self._drain(row)
                    else:
                        self._step(row)
                except Exception as exc:  # 다음 점검 때 진행 기록으로 이어 간다. 설정과 메모는 남기지 않는다.
                    log.warning("예약 직원 변경을 마치지 못함: %s", type(exc).__name__)

    def _copy(self, row: Row, old: Row) -> Row:
        if row.job_id is None:
            found = self.maker._find(row)
            if not found and row.draft.get("attempted") and self.maker._fresh(row):
                raise MakeUnconfirmed("직원 변경 중 예약 생성을 확인하고 있습니다.")
            job_id = found.id if found else self.maker._create(row)
            self.book.created(row.key, job_id)
            row = self.book.by_key(row.key)
        copy = self._job(row.profile, row.job_id)
        if not _untouched(row, copy) or copy.name != row.name or (row.signal and copy.conflicts_with_signal):
            raise CronConflict(row.job_id)
        if not row.signal:
            expected = self._settings(old.profile, old.job_id, row.profile)
            if self.cron.detail(row.profile, row.job_id) != expected:
                raise Refused("예약 설정을 그대로 옮겼는지 확인할 수 없습니다.")
        notes = self._notes(old.profile, old.job_id)
        current = self._notes(row.profile, row.job_id)
        for name, value in notes.items():
            if current.get(name) != value:
                self.cron.set_note(row.profile, row.job_id, name, value)
        if self._notes(row.profile, row.job_id) != notes:
            raise HermesError("메모장 복사를 확인하지 못했습니다.")
        source = self._job(old.profile, old.job_id)
        state = dict(row.draft["transfer"], stage="pause")
        state.setdefault("enabled", source.enabled)
        return self.book.patch(row.key, transfer=state)

    def _cancel_copy(self, row: Row, old: Row | None) -> None:
        row = self.book.patch(row.key, transfer=dict(row.draft["transfer"], stage="cancel"))
        copy = self.maker._job(row) if row.job_id else self.maker._find(row)
        if copy:
            if not _untouched(row, copy):
                raise CronConflict(copy.id)
            self.maker._delete(row.profile, copy.id)
        elif not row.job_id and row.draft.get("attempted") and self.maker._fresh(row):
            return  # 호출 결과를 잃은 만들기가 아직 끝나지 않았을 수 있다.
        with self.maker.store.txn():
            if old:
                self.book.patch(old.key, transferring_to=None)
            self.maker._drop_link(row.key)

    def _check(self, row: Row, old: Row | None) -> None:
        """외부 호출 중 바뀔 수 있는 주제·자격·안내를 원본을 멈추기 직전에도 확인한다."""
        state = row.draft["transfer"]
        if self._allowed(state["profile"], row.profile) != state["head"] or row.topic_id != state["topic"]:
            raise CronConflict(state["job_id"])
        self._topic(row.profile, row.topic_id, row.signal, row.choice_only)
        if old and (old.choice_only != row.choice_only or (old.draft or {}).get("transferring_to") != row.key or old.draft.get("tell")
                    or self.book.by_key(old.key) != old):
            raise CronConflict(state["job_id"])

    def _step(self, row: Row) -> CronJob:
        state = row.draft["transfer"]
        profile, job_id = state["profile"], state["job_id"]
        old = self.book.get(profile, job_id)
        if state["stage"] == "activate":
            return self._activate(row, old)
        source = self.maker._job(old) if old else None
        if state["stage"] == "cancel" or not source:
            self._cancel_copy(row, old)
            raise CronNotFound(job_id)
        try:
            self._check(row, old)
            # 멈춤 전후에 중단된 경우에도 설정과 메모를 다시 대조한다.
            row = self._copy(row, old)
            state = row.draft["transfer"]
            self._check(row, old)
        except (Refused, CronConflict):
            if state["stage"] == "copy" or (state["stage"] == "pause" and source.enabled):
                self._cancel_copy(row, old)
            raise
        if self._job(profile, job_id).enabled:
            self.cron.pause(profile, job_id)
        stopped = self._job(profile, job_id)
        if stopped.enabled:
            raise CronConflict(job_id)
        saved = old.draft or {}
        waiting = saved.get("auto_wait") or (old.state == "created" and _untouched(old, stopped))
        first = (old.due or stopped.next_run_at) if state["enabled"] else row.draft.get("first")
        state = dict(state, stage="activate", activate=state["enabled"] or waiting)
        row = self.book.patch(row.key, transfer=state, first=first)
        return self._activate(row, old)

    def _activate(self, row: Row, old: Row | None) -> CronJob:
        state = row.draft["transfer"]
        copy = self._job(row.profile, row.job_id)
        # 멈춤을 확인한 직후 끊긴 사이 원본을 지우거나 다시 켰으면 그 선택을 우선한다.
        source = self.maker._job(old) if old else None
        if not copy.enabled and (source is None or source.enabled):
            self._cancel_copy(row, old)
            raise CronConflict(state["job_id"])
        self._check(row, old)
        if state["activate"] and row.state != "ready":
            # 켜기 응답만 잃었을 때도 저장한 복원 단계와 차례로 마무리한다.
            copy = self.maker.timing.start(row, copy)
        elif not state["activate"]:
            if copy.enabled:
                raise CronConflict(row.job_id)
            self.book.update(row.key, state="ready", draft=dict(row.draft, paused=True),
                             pause_note=old.pause_note, paused_at=old.paused_at)
        with self.maker.store.txn():
            self.book.patch(row.key, transfer=None)
            if old and old.choice_only:
                self.maker.note_closed_choices(choice_cards.hand_over(
                    self.maker.store, (old.profile, old.job_id), (row.profile, row.job_id)))
            if old:
                old = self.book.patch(old.key, transfer={"stage": "drain", "target_key": row.key}, transferring_to=None)
        if old:
            self._drain(old)
        return copy

    def _drain(self, old: Row) -> None:
        """옛 실행과 연결 이후의 미처리 결과가 없을 때만 옛 예약을 지운다."""
        if not old.signal:
            if any(run.ended_at is None for run in self.cron.runs(old.profile, old.job_id)):
                return
            if old.topic_id and any(run.end_reason != "compression" and not self.book.seen_run(old.profile, run.key)
                                    for run in linked_runs(self.cron, old)):
                return
        self.maker._delete(old.profile, old.job_id)
        self.maker._drop_link(old.key)
