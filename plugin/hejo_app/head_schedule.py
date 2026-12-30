"""헤드 도구(`hejo_head`의 `schedule_*`)가 Hermes 예약에 닿는 창구(계약 1.9.1절 **예약 다루기**, 6절 **예약**).

턴 조건과 헤드 관리 범위는 헤드 도구가 먼저 본다. 여기서는 일정 글자와 결과 받을 주제를 확인하고 `service.schedules`를 부른다.
모두 막히는 호출이라 도구 스레드에서만 부른다. 거절은 `Refused`이고 문장은 아래 것만 쓴다(Hermes의 문장에는 할 일이 섞일 수 있다).
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
from collections.abc import Iterator
from contextlib import contextmanager
from typing import Any

from .clock import Clock, in_zone, normalize_ts, parse_ts
from .constants import HEAD_TIMEZONE
from .errors import ApiError
from .finance_lead import current
from .finance_store import state_for
from .head.types import INTERNAL as INTERNAL
from .head.types import SCHEDULE_UNSET, Refused, check_schedule_name
from .hermes_cron import CronConflict, CronDraft, CronJob, CronNotFound, SignalScriptMissing
from .runner import HermesError, HermesUnavailable, HermesUnsupported
from .schedules import MakeUnconfirmed, Row
from .schedules.api import check_topic
from .schedules.maker import Busy, project_folder
from .schedules.signals import artifact_prompt
from .schedules.timing import PastOneShot, Unreadable, first_run, normalize_start

log = logging.getLogger("hejo_app")

NO_HEAD_TOOL = "이 예약에서는 hejo_head 도구를 쓸 수 없으니 쓰지 말고 하세요."

BAD_WHEN = ("일정은 cron식 다섯 칸(0 9 * * 1-5), ISO-8601 날짜와 시각(2026-01-05T09:00), 주기(every 3h) 가운데 하나로 적어야 "
            "합니다.")
PAST = "이미 지난 시각입니다. 지금 이후의 시각을 정해야 합니다."
NOT_FOUND = "그 직원에게 그런 예약이 없습니다. schedule_list에서 job_id와 profile을 확인하세요."
PAUSED = "멈춘 예약은 실행할 수 없습니다. 먼저 schedule_resume으로 켜야 합니다."
FINISHED = "이미 끝난 예약이라 실행할 수 없습니다. 새 시각으로 다시 예약하세요."
CONFLICT = "예약의 지금 상태에서는 할 수 없습니다. schedule_list로 상태를 확인하세요."
REJECTED = "Hermes가 이 요청을 받지 않았습니다. 일정과 내용을 확인하세요."
LIST_FAILED = "직원 '{profile}'의 예약 목록을 읽지 못했습니다. 다른 직원의 예약은 profile을 지정해 따로 볼 수 있습니다."
UNREACHABLE = "Hermes 예약에 연결하지 못해 아무것도 바꾸지 않았습니다. 잠시 뒤 다시 시도하세요."
UNSUPPORTED = "이 Hermes에서는 예약을 다룰 수 없습니다."
BAD_START = "시작 기준은 반복 예약에만 지정할 수 있습니다. 날짜·시각과 일정을 확인하세요."
NO_CRONITER = "croniter가 없어 예약 시각을 계산할 수 없습니다."
NO_PROMPT = ("현재 할 일이 길어 전체를 읽지 못했습니다. 이 Hermes에서는 예약 화면에서만 볼 수 있습니다. "
             "새 할 일 전체를 schedule_change의 prompt로 주면 바꿀 수 있습니다.")
CUT_PROMPT = "새 할 일에 잘린 글(...)이 들어 있어 지금 할 일이 잘릴 수 있습니다. 할 일 전체를 다시 적어 주세요."
NO_COPY = "이 Hermes에서는 예약의 원래 설정을 확인할 수 없어 다른 직원에게 옮기지 않았습니다. 새 직원의 예약으로 다시 만들어 주세요."
NO_START = ("이 Hermes에서는 예약의 원래 설정을 확인할 수 없어, 시작일까지 기다리게 하면 그 전에 실행될 수 있습니다. "
            "바꾸지 않았습니다. 시작 날짜를 정해 새로 만들어 주세요.")
PAST_ONCE = "지난 한 번짜리 예약이라 켤 수 없습니다. 새 시각으로 다시 예약하세요."
BUSY = "이 예약을 옮기거나 정리하는 중입니다. 잠시 뒤 다시 시도하세요."
NO_SIGNAL = "그 직원에게 예약 신호 파일이 아직 설치되지 않아 금융 예약을 만들지 않았습니다. HEJO 플러그인 설치를 마친 뒤 다시 요청해 주세요."
RESTRICTED_ARTIFACT = "아티팩트의 이름·할 일·받을 대화·직원은 해당 아티팩트에서 정합니다."
SIGNAL_STOP = "이미 시작한 예약의 일은 결과를 받는 대화에서 중단하세요."
UNCONFIRMED = "결과를 확인하지 못했습니다. 이미 반영됐을 수 있으니 다시 하기 전에 schedule_list로 확인하세요."
MAKE_UNCONFIRMED = ("예약이 만들어졌는지 확인하지 못했습니다. schedule_add를 다시 부르지 마세요. 만들어졌으면 HEJO가 이어서 켭니다. "
                    "잠시 뒤 schedule_list로 확인하세요.")
# `check_topic`의 오류 코드 → 사유
TOPIC_REASONS = {
    "topic_not_found": "결과를 받을 주제를 찾을 수 없습니다.",
    "topic_archived": "보관된 주제로는 예약 결과를 받을 수 없습니다.",
    "conflict": "고객 채널, 금융 공간, 시크릿 대화의 주제로는 일반 예약 결과를 받을 수 없습니다. 다른 주제의 topic_id를 주세요.",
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
def _refusals(step: str, *, unavailable: str = UNREACHABLE, error: str = REJECTED, unsupported: str = UNSUPPORTED) -> Iterator[None]:
    """Hermes 쪽 실패를 정해 둔 사유로 바꾼다."""
    try:
        yield
    except (HermesError, HermesUnavailable, CronNotFound, CronConflict) as exc:
        log.warning("헤드 예약 실패(%s): %s", step, type(exc).__name__)
        reasons = ((MakeUnconfirmed, MAKE_UNCONFIRMED), (HermesUnavailable, unavailable), (SignalScriptMissing, NO_SIGNAL),
                   (HermesUnsupported, unsupported), (CronNotFound, NOT_FOUND), (PastOneShot, PAST_ONCE), (Unreadable, NO_START),
                   (Busy, BUSY), (CronConflict, CONFLICT))
        raise Refused(next((text for kind, text in reasons if isinstance(exc, kind)), error)) from None


def _request_key(origin_key: str, *values: Any) -> str:
    same = json.dumps(values, ensure_ascii=False)
    return f"msg:{origin_key}:{hashlib.sha256(same.encode()).hexdigest()[:16]}"


def _check_notice(link: Row | None, target: str, topic_id: str | None) -> None:
    if link and (link.draft or {}).get("tell") and (link.profile != target or link.topic_id != topic_id):
        raise Refused("원래 주제에 전달할 안내가 남아 있습니다. 안내가 전달된 뒤 직원이나 주제를 바꿔 주세요.")


def _first(schedule: str, start: str | None, clock: Clock) -> tuple[str | None, str]:
    try:
        return first_run(schedule, start, clock.now())
    except (ValueError, OverflowError):
        raise Refused(BAD_START if start else BAD_WHEN) from None
    except RuntimeError:
        raise Refused(NO_CRONITER) from None


class HeadSchedule:
    """`head.types.ScheduleP`."""

    def __init__(self, service: Any) -> None:
        self.service = service

    @property
    def _cron(self) -> Any:
        return self.service.schedules.cron

    @property
    def _book(self) -> Any:
        return self.service.schedules.book

    def is_finance(self, profile: str, job_id: str) -> bool:
        link = self._book.get(profile, job_id)
        return link is not None and link.signal == "finance"

    def finance_topic(self, profile: str, job_id: str) -> str | None:
        link = self._book.get(profile, job_id)
        if link and link.signal == "finance" and (link.draft or {}).get("approved_topic_id") == link.topic_id:
            return link.topic_id
        return None

    def finance_version(self, profile: str, job_id: str) -> str:
        """총괄에게 맡긴 뒤 예약이 바뀌었는지 확인한다. 매 차례마다 바뀌는 시각은 제외한다."""
        link = self._book.get(profile, job_id)
        if not link or link.signal != "finance":
            raise Refused(NOT_FOUND)
        draft = link.draft or {}
        fields = ("approved_topic_id", "signal_name", "signal_prompt", "schedule", "timezone", "start", "paused", "missing")
        values = [link.key, link.topic_id, profile, job_id, *(draft.get(k) for k in fields)]
        return hashlib.sha256(json.dumps(values, ensure_ascii=False).encode()).hexdigest()

    # -- 읽기 --------------------------------------------------------------------------------------------------
    def staff(self) -> list[str]:
        with _refusals("staff"):
            known = {p.name: p for p in self.service.runner.list_profiles()}
        hidden = self.service._internal_profiles(known)
        return [name for name in known if name not in hidden]

    def jobs(self, profiles: list[str], *, here: str = "") -> list[dict[str, Any]]:
        links = {(r.profile, r.job_id): r for r in self._book.links() if r.profile in profiles}
        rows = []
        for profile in profiles:
            for job in self._listed(profile):
                link = links.pop((profile, job.id), None)
                rows.append(self._row(profile, job, link))
        rows.extend(self._row(link.profile, None, link) for link in links.values()
                    if link.signal == "finance" and (link.draft or {}).get("missing"))
        return rows

    def job(self, profile: str, job_id: str, *, here: str = "") -> dict[str, Any]:
        link = self._book.get(profile, job_id)
        if link and link.signal == "finance" and (link.draft or {}).get("missing"):
            return self._row(profile, None, link, detail=True)
        return self._row(profile, self._job(profile, job_id), link, detail=True)

    def _listed(self, profile: str) -> list[CronJob]:
        with _refusals("list", error=LIST_FAILED.format(profile=profile)):
            return self._cron.jobs(profile)

    def _job(self, profile: str, job_id: str) -> CronJob:
        found = next((job for job in self._listed(profile) if job.id == job_id), None)
        if found is None:
            raise Refused(NOT_FOUND)
        return found

    def _prompt(self, profile: str, job: CronJob) -> str:
        preview = job.prompt_preview
        if isinstance(preview, str) and len(preview) <= 100:
            return preview
        try:
            return self._cron.detail(profile, job.id).prompt
        except (CronNotFound, CronConflict, HermesError, HermesUnavailable):
            raise Refused(NO_PROMPT) from None

    def _row(self, profile: str, job: CronJob | None, link: Row | None, *, detail: bool = False) -> dict[str, Any]:
        draft = (link.draft if link else None) or {}
        waiting = link and link.state == "created" and (draft.get("auto_wait") or draft.get("waiting"))
        row = {"profile": profile, "topic_id": link.topic_id if link else None, "start": draft.get("start"),
               "last_status": job.last_status if job else None}
        if job is not None:
            row.update(job_id=job.id, state=job.state, name=job.name, when=job.schedule, next_run_at=job.next_run_at)
        if link and link.signal:
            row.update(job_id=link.job_id, name=link.name, when=draft.get("schedule", row.get("when")))
            if draft.get("missing"):
                row.update(state="missing", next_run_at=None)
            elif job is None:  # 금융 이름·할 일만 변경했을 때는 Hermes를 호출하지 않는다.
                paused = draft.get("paused") or waiting or draft.get("hold")
                row.update(state="paused" if paused else "scheduled" if link.due else "completed", next_run_at=link.due)
            if link.signal == "finance" and link.topic_id and draft.get("approved_topic_id") == link.topic_id:
                row["name"] = draft["signal_name"]
                if detail:
                    row["prompt"] = draft["signal_prompt"]
            elif detail and link.signal == "artifact" and link.artifact_id:
                artifact = self.service.artifacts.row(link.artifact_id)
                if artifact is None:
                    raise Refused(NOT_FOUND)
                row["prompt"] = artifact_prompt(artifact)
            elif detail:
                raise Refused(NOT_FOUND)
        elif detail and job:
            row["prompt"] = self._prompt(profile, job)
        if waiting and not draft.get("missing") and not draft.get("bound_only"):
            row["next_run_at"] = draft["first"]
        return row

    # -- 만들기 ------------------------------------------------------------------------------------------------
    def _check_topic(self, profile: str, topic_id: str, finance: bool, choice_only: bool = False) -> None:
        try:
            check_topic(self.service, topic_id, profile, finance=finance, choice_only=choice_only)
        except ApiError as exc:
            if choice_only and exc.code == "conflict":
                raise Refused("고르기 카드 전용 예약은 그 직원이 참여하는 일반 주제에서만 받을 수 있습니다.") from None
            if finance and exc.code == "conflict":
                raise Refused("금융 예약 결과는 금융 공간의 일반 주제에서만 받을 수 있습니다.") from None
            raise Refused(TOPIC_REASONS.get(exc.code, REJECTED)) from None

    def _check_lead(self, profile: str) -> None:
        with state_for(self.service.store, read_only=True) as state:
            if current(state)[0] != profile:
                raise Refused(CONFLICT)

    def validate_schedule(self, *, when: str | None = None, start: Any = SCHEDULE_UNSET,
                          profile: str | None = None, job_id: str | None = None) -> None:
        """금융 요청을 맡기기 전에 검사한다. 처리할 때도 그 시점의 일정과 자격으로 다시 확인한다."""
        link = self._book.get(profile, job_id) if profile and job_id else None
        if when is None:
            if start is SCHEDULE_UNSET:
                return
            if not link or not link.draft or not link.draft.get("schedule"):
                raise Refused(NOT_FOUND)
            when = link.draft["schedule"]
        schedule, at = read_when(when)
        self._check_future(at)
        prior = (link.draft or {}).get("start") if link else None
        if at and (start is not None if prior else start is not SCHEDULE_UNSET):
            raise Refused(BAD_START)
        _first(schedule, None if start is SCHEDULE_UNSET else start, self.service.clock)

    def add(self, *, origin_key: str, profile: str, topic_id: str, name: str, prompt: str, when: str,
            here: str = "", start: str | None = None, finance: bool = False) -> dict[str, Any]:
        check_schedule_name(name)
        schedule, at = read_when(when)
        schedules = self.service.schedules
        if finance:
            self._check_lead(profile)
        if start is not None and at is not None:
            raise Refused(BAD_START)
        basis = None
        if start is not None:
            try:
                basis = normalize_start(start)
            except ValueError:
                raise Refused(BAD_START) from None
        same = (profile, schedule.lower(), " ".join(prompt.split()))
        key = _request_key(origin_key, *same, topic_id, basis, finance)
        existing = self._book.by_key(key)
        signal = "finance" if finance else None

        def matches(row: Row) -> bool:
            return (row.profile == profile and row.signal == signal and row.topic_id == topic_id
                    and (row.draft or {}).get("start") == basis)

        if existing is None:
            old = self._book.by_key(_request_key(origin_key, *same))
            if old and matches(old):
                key, existing = old.key, old
        first = None
        if existing:
            if not matches(existing) or (existing.draft or {}).get("missing"):
                raise Refused(CONFLICT)
        else:  # 같은 요청이면 그사이 시각이 지났어도 이전 번호를 돌려준다.
            self._check_future(at)
            self._check_topic(profile, topic_id, finance)
            if finance or start is not None:
                basis, first = _first(schedule, start, self.service.clock)
        draft = CronDraft(name, prompt if finance else _with_note(prompt), schedule, timezone=HEAD_TIMEZONE,
                          workdir=None if finance else project_folder(self.service.store, topic_id), signal=signal)
        with _refusals("add"):
            made = schedules.make(key, profile=profile, draft=draft, topic_id=topic_id, owner="head", start=basis, first=first)
        row = self._book.by_key(key)
        if row is None or not matches(row) or row.job_id != made.job_id:
            raise Refused(MAKE_UNCONFIRMED)
        if finance and self.finance_topic(profile, made.job_id) != topic_id:
            raise Refused(CONFLICT)
        return {"job_id": made.job_id, "profile": profile, "name": row.draft["signal_name"] if finance else row.name,
                "when": schedule, "start": basis, "next_run_at": made.next_run_at, "topic_id": row.topic_id, "created": made.created}

    def _check_future(self, at: str | None) -> None:
        if at is not None and parse_ts(at) <= self.service.clock.now():
            raise Refused(PAST)

    # -- 고치기·멈추기·켜기·지우기(HEJO가 쓰는 예약은 거절) -------------------------------------------------------------
    def _checked(self, profile: str, job_id: str, finance: bool, *, target: str | None = None, removing: bool = False,
                 former: bool = False) -> Row | None:
        """등록 행으로 종류를 정한다. 별도 위임 검사를 거친 금융 요청만 금융 신호를 다룬다.
        `former`(멈추기·지우기)는 총괄에서 빠진 직원의 예약에도 된다."""
        link = self._book.get(profile, job_id)
        if finance != bool(link and link.signal == "finance"):
            raise Refused(CONFLICT)
        if link:
            draft = link.draft or {}
            if self._book.orphan(link) or draft.get("transfer") or draft.get("restored_at"):
                raise Refused(CONFLICT)
            if not removing and (draft.get("transferring_to") or draft.get("missing")):
                raise Refused(CONFLICT)
            if finance:
                if not former:
                    self._check_lead(target or profile)
                if not link.topic_id or draft.get("approved_topic_id") != link.topic_id:
                    raise Refused(CONFLICT)
        return link

    def _finance_edit(self, profile: str, job_id: str, target: str, name: str | None, prompt: str | None,
                      topic_id: str | None) -> Row:
        with self.service.store.txn():
            link = self._checked(profile, job_id, True, target=target)
            assert link is not None
            draft = dict(link.draft or {})
            if name is not None:
                draft["signal_name"] = name
            if prompt is not None:
                draft["signal_prompt"] = prompt
            values: dict[str, Any] = {}
            if topic_id is not None and topic_id != link.topic_id:
                _check_notice(link, target, topic_id)
                self._check_topic(profile, topic_id, True)
                draft["approved_topic_id"] = topic_id
                values.update(topic_id=topic_id, since=self.service.store.now_ts())
            saved = self._book.update(link.key, draft=draft, **values)
            if not saved:
                raise Refused(NOT_FOUND)
            return saved

    def change(self, profile: str, job_id: str, *, here: str = "", name: str | None = None, prompt: str | None = None,
               when: str | None = None, start: Any = SCHEDULE_UNSET, topic_id: str | None = None,
               to_profile: str | None = None, finance: bool = False) -> dict[str, Any]:
        target = to_profile or profile
        moving = target != profile
        link = self._checked(profile, job_id, finance, target=target)
        draft = (link.draft if link else None) or {}
        if link and link.signal == "artifact" and any(x is not None for x in (name, prompt, topic_id, to_profile)):
            raise Refused(RESTRICTED_ARTIFACT)
        if name is not None:
            check_schedule_name(name)
        schedule = None
        if when is not None:
            schedule, at = read_when(when)
            self._check_future(at)
            if at and start is None and not draft.get("start"):
                raise Refused(BAD_START)
        destination = topic_id if topic_id is not None else link.topic_id if link else None
        _check_notice(link, target, destination)
        if (topic_id is not None or moving or finance) and destination is not None:
            self._check_topic(target, destination, finance, bool(link and link.choice_only))

        schedules = self.service.schedules
        if finance and not moving and schedule is None and start is SCHEDULE_UNSET and topic_id is None:
            with _refusals("change"), schedules.maker.changing(profile, job_id):
                saved = self._finance_edit(profile, job_id, target, name, prompt, topic_id)
                return self._row(profile, None, saved)

        job = self._job(profile, job_id)
        check_schedule_name(job.name)
        if prompt is not None and not finance:
            preview = job.prompt_preview or ""
            if len(preview) > 100 and preview in prompt:  # 앞부분만 본 글로 지금 할 일을 덮지 않는다
                raise Refused(CUT_PROMPT)
        if moving:
            with _refusals("transfer", unsupported=NO_COPY):
                schedules.transfer.preflight(profile, job_id, target, name=name)

        with _refusals("change", unavailable=UNCONFIRMED), schedules.maker.changing(profile, job_id):
            changes = {}
            if start is not SCHEDULE_UNSET or (schedule and (draft.get("start") or (link and link.signal))):
                original = draft["schedule"] if link and link.signal else job.schedule
                if not schedule and start is None and (original.startswith("once at ") or _AT.fullmatch(original)):
                    raise Refused(BAD_START)
                options = {} if start is SCHEDULE_UNSET else {"start": start}
                if schedule is None:  # 시작 기준만 바꾸면 원래 일정의 시간대를 유지한다.
                    options["zone"] = job.timezone or draft.get("timezone") or HEAD_TIMEZONE
                try:
                    schedules.maker.timing.change(profile, job_id, schedule=schedule or original, **options)
                except (ValueError, OverflowError):
                    raise Refused(BAD_START) from None
                except RuntimeError:
                    raise Refused(NO_CRONITER) from None
            elif schedule:
                changes.update(schedule=schedule, timezone=HEAD_TIMEZONE)
            if finance:
                if name is not None or prompt is not None or (topic_id and not moving):
                    self._finance_edit(profile, job_id, target, name, prompt, None if moving else topic_id)
            else:
                if name is not None:
                    changes["name"] = name
                if prompt is not None:
                    changes["prompt"] = _with_note(prompt)
                if changes:
                    self._cron.edit(profile, job_id, changes)
                if name is not None:
                    self._book.rename(profile, job_id, name)
                if topic_id is not None and not moving:
                    with self.service.store.txn():
                        link = self._book.get(profile, job_id)
                        _check_notice(link, profile, topic_id)
                        self._check_topic(profile, topic_id, False, bool(link and link.choice_only))
                        schedules.maker.link(profile, job_id, {"topic_id": topic_id, "name": name or job.name})
            if moving:
                new = schedules.transfer.change(profile, job_id, target, topic_id=destination)
                return self._row(target, new, self._book.get(target, new.id))
        return self._changed(profile, job_id)

    def pause(self, profile: str, job_id: str, *, here: str = "", finance: bool = False) -> dict[str, Any]:
        self._checked(profile, job_id, finance, former=True)
        check_schedule_name(self._job(profile, job_id).name)
        maker = self.service.schedules.maker
        with _refusals("pause", unavailable=UNCONFIRMED), maker.changing(profile, job_id):
            maker.timing.pause(profile, job_id)
        return self._changed(profile, job_id)

    def resume(self, profile: str, job_id: str, *, here: str = "", finance: bool = False) -> dict[str, Any]:
        self._checked(profile, job_id, finance)
        check_schedule_name(self._job(profile, job_id).name)
        with _refusals("resume", unavailable=UNCONFIRMED):
            self.service.schedules.maker.resume(profile, job_id)
        return self._changed(profile, job_id)

    def remove(self, profile: str, job_id: str, *, here: str = "", finance: bool = False) -> dict[str, Any]:
        link = self._checked(profile, job_id, finance, removing=True, former=True)
        if not link or not (link.draft or {}).get("missing"):
            check_schedule_name(self._job(profile, job_id).name)
        with _refusals("remove", unavailable=UNCONFIRMED):
            if link is not None:
                self.service.schedules.cancel(link)
            else:
                self._cron.remove(profile, job_id)
        return {"job_id": job_id, "profile": profile, "status": "removed"}

    def _changed(self, profile: str, job_id: str) -> dict[str, Any]:
        """바꾼 뒤 다시 읽은 예약."""
        try:
            return self._row(profile, self._job(profile, job_id), self._book.get(profile, job_id))
        except Refused:
            raise Refused(UNCONFIRMED) from None

    # -- 지금 실행·중지 -------------------------------------------------------------------------------------------
    def run(self, profile: str, job_id: str, *, here: str = "", finance: bool = False) -> dict[str, Any]:
        link = self._checked(profile, job_id, finance)
        job = self._job(profile, job_id)
        if not job.enabled:
            raise Refused(FINISHED if job.state == "completed" else PAUSED)
        with _refusals("run", unavailable=UNCONFIRMED):
            if link and link.signal:
                self.service.schedules.signals.run(profile, job_id)
            else:
                self._cron.run(profile, job_id)
        return {"job_id": job_id, "profile": profile, "started": True}

    def stop(self, profile: str, job_id: str, reason: str, *, here: str = "") -> dict[str, Any]:
        link = self._book.get(profile, job_id)
        if link and link.signal:
            raise Refused(SIGNAL_STOP)
        self._job(profile, job_id)
        with _refusals("stop", unavailable=UNCONFIRMED):
            cancelled = self._cron.cancel(profile, job_id, reason)
        return {"job_id": job_id, "profile": profile, "cancelled": cancelled}
