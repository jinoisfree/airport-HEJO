"""헤드 도구(`hejo_head`의 `schedule_*`)가 Hermes 예약에 닿는 창구(계약 1.9.1절 **예약 다루기**, 6절 **예약**).

턴 조건과 헤드 관리 범위는 헤드 도구가 먼저 본다. 여기서는 일정 글자와 결과 받을 주제를 확인하고 `service.schedules`를 부른다.
모두 막히는 호출이라 도구 스레드에서만 부른다. 거절은 `Refused`이고 문장은 아래 것만 쓴다(Hermes의 문장에는 할 일이 섞일 수 있다).
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from typing import Any

from .clock import in_zone, normalize_ts, parse_ts
from .constants import HEAD_TIMEZONE
from .errors import ApiError
from .head.types import Refused
from .hermes_cron import CronConflict, CronDraft, CronJob, CronNotFound
from .runner import HermesError, HermesUnavailable, HermesUnsupported
from .schedules import MakeUnconfirmed
from .schedules.api import check_topic
from .schedules.maker import project_folder

log = logging.getLogger("hejo_app")

INTERNAL_NAME = "hejo-recall"  # HEJO가 쓰는 예약의 이름 앞머리
NO_HEAD_TOOL = "이 예약에서는 hejo_head 도구를 쓸 수 없으니 쓰지 말고 하세요."

BAD_WHEN = ("일정은 cron식 다섯 칸(0 9 * * 1-5), ISO-8601 날짜와 시각(2026-01-05T09:00), 주기(every 3h) 가운데 하나로 적어야 "
            "합니다.")
PAST = "이미 지난 시각입니다. 지금 이후의 시각을 정해야 합니다."
INTERNAL = f"이름이 {INTERNAL_NAME}로 시작하는 예약은 HEJO가 쓰는 것이라 만들거나 바꾸거나 지울 수 없습니다."
NOT_FOUND = "그 직원에게 그런 예약이 없습니다. schedule_list에서 job_id와 profile을 확인하세요."
PAUSED = "멈춘 예약은 실행할 수 없습니다. 먼저 schedule_resume으로 켜야 합니다."
FINISHED = "이미 끝난 예약이라 실행할 수 없습니다. 새 시각으로 다시 예약하세요."
CONFLICT = "예약의 지금 상태에서는 할 수 없습니다. schedule_list로 상태를 확인하세요."
REJECTED = "Hermes가 이 요청을 받지 않았습니다. 일정과 내용을 확인하세요."
LIST_FAILED = "직원 '{profile}'의 예약 목록을 읽지 못했습니다. 다른 직원의 예약은 profile을 지정해 따로 볼 수 있습니다."
UNREACHABLE = "Hermes 예약에 연결하지 못해 아무것도 바꾸지 않았습니다. 잠시 뒤 다시 시도하세요."
UNSUPPORTED = "이 Hermes에서는 예약을 다룰 수 없습니다."
UNCONFIRMED = "결과를 확인하지 못했습니다. 이미 반영됐을 수 있으니 다시 하기 전에 schedule_list로 확인하세요."
MAKE_UNCONFIRMED = ("예약이 만들어졌는지 확인하지 못했습니다. schedule_add를 다시 부르지 마세요. 만들어졌으면 HEJO가 이어서 켭니다. "
                    "잠시 뒤 schedule_list로 확인하세요.")
# `check_topic`의 오류 코드 → 사유
TOPIC_REASONS = {
    "topic_not_found": "결과를 받을 주제를 찾을 수 없습니다.",
    "topic_archived": "보관된 주제로는 예약 결과를 받을 수 없습니다.",
    "conflict": "고객 채널, 금융 공간, 시크릿 대화의 주제로는 예약 결과를 받을 수 없습니다. 다른 주제의 topic_id를 주세요.",
    "invalid_value": "그 직원이 이 프로젝트의 구성원이 아니라 이 주제로 결과를 받을 수 없습니다. 그 직원이 있는 프로젝트나 관제실 주제의 "
                     "topic_id를 주세요.",
}

_VALUE = r"(?:[0-9]{1,2}|[a-z]{3})"  # 숫자 또는 요일·달 이름(mon, jan)
_PART = rf"(?:\*|{_VALUE}(?:-{_VALUE})?)(?:/[0-9]{{1,2}})?"
_CRON = re.compile(rf"{_PART}(?:,{_PART})*(?: {_PART}(?:,{_PART})*){{4}}", re.I)
_EVERY = re.compile(r"every ([1-9][0-9]{0,4}) ?([mhd])", re.I)
_AT = re.compile(r"20[0-9]{2}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}.*")


def read_when(when: str) -> tuple[str, str | None]:
    """(Hermes에 보낼 일정, 한 번짜리면 그 API 시각). 시각은 한국 시간으로 보낸다(Hermes가 보여 주는 일정 글자도 그 시각이다)."""
    text = " ".join(when.split())
    if _CRON.fullmatch(text):
        return text, None
    every = _EVERY.fullmatch(text)
    if every:
        return f"every {every[1]}{every[2].lower()}", None
    at = normalize_ts(text, HEAD_TIMEZONE) if _AT.fullmatch(text) else None
    if at is None:
        raise Refused(BAD_WHEN)
    return in_zone(parse_ts(at), HEAD_TIMEZONE).isoformat(), at


def _with_note(prompt: str) -> str:
    """예약은 주제 세션이 아니라서 헤드 도구가 거절된다(계약 1.12절). 할 일 끝에 그 안내를 한 번만 붙인다."""
    return prompt if NO_HEAD_TOOL in prompt else f"{prompt}\n\n{NO_HEAD_TOOL}"


@contextmanager
def _refusals(step: str, *, unavailable: str = UNREACHABLE, error: str = REJECTED) -> Iterator[None]:
    """Hermes 쪽 실패를 정해 둔 사유로 바꾼다."""
    try:
        yield
    except (HermesError, HermesUnavailable, CronNotFound, CronConflict) as exc:
        log.warning("헤드 예약 실패(%s): %s", step, type(exc).__name__)
        reasons = ((MakeUnconfirmed, MAKE_UNCONFIRMED), (HermesUnavailable, unavailable), (HermesUnsupported, UNSUPPORTED),
                   (CronNotFound, NOT_FOUND), (CronConflict, CONFLICT))
        raise Refused(next((text for kind, text in reasons if isinstance(exc, kind)), error)) from None


def _check_name(name: str) -> None:
    if name.lower().startswith(INTERNAL_NAME):
        raise Refused(INTERNAL)


class HeadSchedule:
    """`head.types.ScheduleP`."""

    def __init__(self, service: Any) -> None:
        self.service = service

    @property
    def _cron(self) -> Any:
        return self.service.schedules.cron

    # -- 읽기 --------------------------------------------------------------------------------------------------
    def staff(self) -> list[str]:
        with _refusals("staff"):
            known = {p.name: p for p in self.service.runner.list_profiles()}
        hidden = self.service._internal_profiles(known)
        return [name for name in known if name not in hidden]

    def authored(self, message_id: str) -> bool:
        route = self.service.store.scalar("SELECT head_route FROM messages WHERE id = ?", (message_id,))
        return bool(route) and json.loads(route).get("authored") == "head"

    def jobs(self, profiles: list[str]) -> list[dict[str, Any]]:
        return [self._row(profile, job) for profile in profiles for job in self._listed(profile)]

    def _listed(self, profile: str) -> list[CronJob]:
        with _refusals("list", error=LIST_FAILED.format(profile=profile)):
            return self._cron.jobs(profile)

    def _job(self, profile: str, job_id: str) -> CronJob:
        found = next((job for job in self._listed(profile) if job.id == job_id), None)
        if found is None:
            raise Refused(NOT_FOUND)
        return found

    def _row(self, profile: str, job: CronJob) -> dict[str, Any]:
        link = self.service.schedules.book.get(profile, job.id)
        return {"job_id": job.id, "profile": profile, "name": job.name, "when": job.schedule, "next_run_at": job.next_run_at,
                "state": job.state, "last_status": job.last_status, "topic_id": link.topic_id if link else None}

    # -- 만들기 ------------------------------------------------------------------------------------------------
    def add(self, *, origin_key: str, profile: str, topic_id: str, name: str, prompt: str, when: str) -> dict[str, Any]:
        _check_name(name)
        schedule, at = read_when(when)
        schedules = self.service.schedules
        same = json.dumps([profile, schedule.lower(), " ".join(prompt.split())], ensure_ascii=False)
        key = f"msg:{origin_key}:{hashlib.sha256(same.encode()).hexdigest()[:16]}"
        if schedules.book.by_key(key) is None:  # 이미 만든 예약이면 그사이 시각이 지났거나 주제를 보관했어도 그대로 돌려준다
            self._check_future(at)
            try:
                check_topic(self.service, topic_id, profile)
            except ApiError as exc:
                raise Refused(TOPIC_REASONS.get(exc.code, REJECTED)) from None
        draft = CronDraft(name, _with_note(prompt), schedule, timezone=HEAD_TIMEZONE, workdir=project_folder(self.service.store, topic_id))
        with _refusals("add"):
            made = schedules.make(key, profile=profile, draft=draft, topic_id=topic_id, owner="head")
        row = schedules.book.by_key(key)
        return {"job_id": made.job_id, "profile": profile, "name": row.name if row else name, "when": schedule,
                "next_run_at": made.next_run_at, "topic_id": row.topic_id if row else topic_id, "created": made.created}

    def _check_future(self, at: str | None) -> None:
        if at is not None and parse_ts(at) <= self.service.clock.now():
            raise Refused(PAST)

    # -- 고치기·멈추기·켜기·지우기(HEJO가 쓰는 예약은 거절) -------------------------------------------------------------
    def change(self, profile: str, job_id: str, *, name: str | None, prompt: str | None, when: str | None) -> dict[str, Any]:
        changes: dict[str, str] = {}
        if name is not None:
            _check_name(name)
            changes["name"] = name
        if prompt is not None:
            changes["prompt"] = _with_note(prompt)
        if when is not None:
            changes["schedule"], at = read_when(when)
            changes["timezone"] = HEAD_TIMEZONE  # 다른 시간대로 만든 예약도 말한 시각(한국 시간)에 돌게 한다
            self._check_future(at)

        def edit(profile: str, job_id: str) -> None:
            self._cron.edit(profile, job_id, changes)
            if name is not None:
                self.service.schedules.book.rename(profile, job_id, name)

        return self._changed("change", edit, profile, job_id)

    def pause(self, profile: str, job_id: str) -> dict[str, Any]:
        return self._changed("pause", self._cron.pause, profile, job_id)

    def resume(self, profile: str, job_id: str) -> dict[str, Any]:
        return self._changed("resume", self._cron.resume, profile, job_id)

    def remove(self, profile: str, job_id: str) -> dict[str, Any]:
        _check_name(self._job(profile, job_id).name)
        link = self.service.schedules.book.get(profile, job_id)
        with _refusals("remove", unavailable=UNCONFIRMED):
            if link is not None:
                self.service.schedules.cancel(link)
            else:
                self._cron.remove(profile, job_id)
        return {"job_id": job_id, "profile": profile, "status": "removed"}

    def _changed(self, step: str, work: Callable[[str, str], None], profile: str, job_id: str) -> dict[str, Any]:
        """바꾼 뒤 다시 읽은 예약."""
        _check_name(self._job(profile, job_id).name)
        with _refusals(step, unavailable=UNCONFIRMED):
            work(profile, job_id)
        try:
            return self._row(profile, self._job(profile, job_id))
        except Refused:
            raise Refused(UNCONFIRMED) from None

    # -- 지금 실행·중지 -------------------------------------------------------------------------------------------
    def run(self, profile: str, job_id: str) -> dict[str, Any]:
        job = self._job(profile, job_id)
        if not job.enabled:
            raise Refused(FINISHED if job.state == "completed" else PAUSED)
        with _refusals("run", unavailable=UNCONFIRMED):
            self._cron.run(profile, job_id)
        return {"job_id": job_id, "profile": profile, "started": True}

    def stop(self, profile: str, job_id: str, reason: str) -> dict[str, Any]:
        self._job(profile, job_id)
        with _refusals("stop", unavailable=UNCONFIRMED):
            cancelled = self._cron.cancel(profile, job_id, reason)
        return {"job_id": job_id, "profile": profile, "cancelled": cancelled}
