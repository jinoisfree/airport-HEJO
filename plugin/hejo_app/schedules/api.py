"""예약 경로 처리(계약 6절 **예약**). 등록과 오류 모양·no-store는 `hejo_app/api.py`가 맡는다.

`service.schedules`가 `Schedules`다. Hermes 호출은 작업 스레드에서 한다. 이유·메모 내용은 로그에 남기지 않는다."""

from __future__ import annotations

import re
from dataclasses import asdict
from datetime import datetime
from typing import Any, Callable

from fastapi import Request, Response
from fastapi.responses import JSONResponse

from .. import errors, routing
from ..builtin_space import kind_of
from ..clock import format_ts
from ..constants import (FINANCE_PROJECT_KIND, HEAD_PROJECT_KIND, SCHEDULE_NOTE_KEY_MAX_CHARS, SCHEDULE_NOTE_MAX_BYTES,
                         SCHEDULE_REASON_MAX_CHARS)
from ..dev_announce import emit_dev
from ..format_guide import _customer_topic
from ..hermes_cron import CronConflict, CronNotFound
from ..request_body import required_body
from .maker import Busy
from .timing import PastOneShot

_JOB_ID = re.compile(r"[0-9a-f]{12}")
_UNSAFE = re.compile("[\x00\ud800-\udfff]")  # DB와 명령 인자에 넣을 수 없는 글자
_LINK_FIELDS = {"name", "topic_id", "pause_note", "paused_at", "seen_execution_id", "choice_only"}


# -- 요청 읽기 ---------------------------------------------------------------------------------------------------------
async def _fields(request: Request, allowed: set[str]) -> dict[str, Any]:
    body = await required_body(request)
    if not isinstance(body, dict):
        raise errors.invalid_request("요청 본문은 JSON 객체여야 합니다.")
    for key in body:
        if key not in allowed:
            raise errors.invalid_request("알 수 없는 필드입니다.", key)
    return body


def _text(value: Any, field: str, *, blank: bool = False) -> str:
    if not isinstance(value, str) or _UNSAFE.search(value) or not (blank or value.strip()):
        raise errors.invalid_request(f"{field}는 {'' if blank else '비어 있지 않은 '}문자열이어야 합니다.", field)
    return value


def _reason(value: Any, field: str) -> str:
    text = _text(value, field, blank=True)
    if len(text) > SCHEDULE_REASON_MAX_CHARS:
        raise errors.invalid_request(f"이유는 {SCHEDULE_REASON_MAX_CHARS}자 이하로 적어 주세요.", field)
    return text


def _moment(value: Any) -> datetime | None:
    """시간대가 붙은 ISO-8601 시각(초 아래는 버린다). 그렇게 읽을 수 없으면 `None`."""
    try:
        moment = datetime.fromisoformat(value).replace(microsecond=0)
        format_ts(moment)  # UTC로 바꿀 수 없는 끝자락의 시각을 거른다
    except (TypeError, ValueError, OverflowError):
        return None
    return moment if moment.tzinfo is not None else None


def _job_id(job_id: str) -> str:
    """Hermes 명령은 이름도 받으므로 번호 모양이 아니면 여기서 없는 예약으로 끝낸다."""
    if not _JOB_ID.fullmatch(job_id):
        raise errors.not_found("예약을 찾을 수 없습니다.")
    return job_id


def _target(request: Request) -> tuple[str, str]:
    return request.path_params["agent_profile"], _job_id(request.path_params["job_id"])


def _plain_only(service: Any, profile: str, job_id: str, refused: str) -> None:
    """금융·아티팩트 신호의 실행과 내용은 원래 대화에 있다. Hermes 쪽 실행·메모·한 번짜리 되살리기로 다루지 않는다."""
    row = service.schedules.book.get(profile, job_id)
    if row and row.signal:
        raise errors.conflict(refused)


async def _hermes(service: Any, profile: str, work: Callable[..., Any], *args: Any, missing: str = "예약을 찾을 수 없습니다.",
                  refused: str = "지금 상태에서는 할 수 없습니다.") -> Any:
    """직원을 확인하고 `HermesCron`을 작업 스레드에서 부른다. 503·502는 `service._hermes`가 맡는다."""
    await service._known_profile(profile)
    try:
        return await service._hermes(work, profile, *args)
    except CronNotFound:
        raise errors.not_found(missing) from None
    except PastOneShot:
        raise errors.conflict("지난 한 번짜리 예약은 켤 수 없습니다.") from None
    except Busy:
        raise errors.conflict("예약을 옮기거나 정리하는 중입니다. 잠시 뒤 다시 시도해 주세요.") from None
    except CronConflict:
        raise errors.conflict(refused) from None


# -- 연결 정보 ---------------------------------------------------------------------------------------------------------
def _link(schedules: Any, row: Any) -> dict[str, Any]:
    """계약 5절 **ScheduleLink**. `unread_since`는 결과를 30분 넘게 읽지 못했을 때만 있다."""
    since = None if row.signal else schedules.results.unread_since(row.profile, row.job_id)
    return {**row.link(), **({"unread_since": since} if since else {})}


async def get_schedules(request: Request, service: Any) -> Response:
    schedules = service.schedules
    rows = [row for row in schedules.book.links() if not (row.draft or {}).get("moving")]  # 아직 옛 실행기가 돌린다
    return JSONResponse({"schedules": [_link(schedules, row) for row in rows],
                         "moving": schedules.maker.moving(), "choice_supported": True})


def check_topic(service: Any, topic_id: str, profile: str, *, finance: bool = False, choice_only: bool = False) -> None:
    """결과를 받을 수 있는 대화인지(계약 6절 **연결 정보**). 관제실은 어느 직원의 결과든 받는다."""
    topic = service._topic_row(topic_id)
    kind = kind_of(service.store, topic["project_id"])
    if finance and kind != FINANCE_PROJECT_KIND:
        raise errors.conflict("금융 예약은 금융 공간에서만 처리할 수 있습니다.")
    if (not finance and kind == FINANCE_PROJECT_KIND) or _customer_topic(service.store, topic_id):
        raise errors.conflict("고객 채널과 금융 공간의 대화로는 예약 결과를 받을 수 없습니다.")
    if topic["secret"]:
        raise errors.conflict("시크릿 대화로는 예약 결과를 받을 수 없습니다.")
    if choice_only and (kind != "general" or topic["origin"] is not None):
        raise errors.conflict("고르기 카드는 직원이 참여하는 일반 대화에서만 받을 수 있습니다.")
    if kind != HEAD_PROJECT_KIND and profile not in routing.project_members(service.store, topic["project_id"]):
        raise errors.invalid_value("이 직원이 구성원인 프로젝트의 대화를 골라 주세요.", "topic_id")
    if topic["archived"]:
        raise errors.topic_archived(topic_id)


async def put_schedule(request: Request, service: Any) -> Response:
    """Hermes를 부르지 않으므로 직원과 예약이 실제로 있는지는 보지 않는다(계약 6절)."""
    profile, job_id = _target(request)
    changes = await _fields(request, _LINK_FIELDS)
    if not changes:
        raise errors.invalid_request("바꿀 값을 하나 이상 보내 주세요.")
    schedules = service.schedules
    with service.store.txn():
        row = schedules.book.get(profile, job_id)
        if row and row.signal and changes.keys() & {"name", "topic_id"}:
            raise errors.conflict("신호 예약의 이름과 결과 주제는 여기서 바꿀 수 없습니다.")
        if row and "choice_only" in changes:
            if row.signal:
                raise errors.conflict("신호 예약은 고르기 카드 전용으로 쓸 수 없습니다.")
            if any((row.draft or {}).get(k) for k in ("transfer", "transferring_to")):
                # 옛 예약과 새 예약의 설정이 갈리면 전용 예약의 원문이 일반 글로 공개될 수 있다.
                raise errors.conflict("예약을 옮기거나 정리하는 중입니다. 잠시 뒤 다시 시도해 주세요.")
        _validate_link(service, profile, changes, row)
        saved = schedules.maker.link(profile, job_id, changes)
    for previous in schedules.maker.take_closed_choices():
        emit_dev(service.bus, service.views, previous)
    return JSONResponse(_link(service.schedules, saved))


def _validate_link(service: Any, profile: str, changes: dict[str, Any], old: Any) -> None:
    if "name" in changes:
        _text(changes["name"], "name")
    if changes.get("pause_note") is not None:
        _reason(changes["pause_note"], "pause_note")
    if changes.get("paused_at") is not None:
        paused_at = _moment(changes["paused_at"])
        if paused_at is None:
            raise errors.invalid_request("paused_at은 시간대가 있는 ISO 8601 시각이어야 합니다.", "paused_at")
        changes["paused_at"] = format_ts(paused_at)
    if changes.get("seen_execution_id") is not None:
        _text(changes["seen_execution_id"], "seen_execution_id")
    if "choice_only" in changes and not isinstance(changes["choice_only"], bool):
        raise errors.invalid_request("choice_only는 참 또는 거짓이어야 합니다.", "choice_only")
    topic_id = changes.get("topic_id", old.topic_id if old else None)
    if changes.get("choice_only") and topic_id is None:
        raise errors.invalid_value("고르기 카드를 받을 대화를 골라 주세요.", "topic_id")
    if topic_id is not None and ("topic_id" in changes or changes.get("choice_only")):
        choice_only = changes.get("choice_only", old.choice_only if old else False)
        check_topic(service, _text(topic_id, "topic_id"), profile, choice_only=choice_only)


# -- 메모장 ------------------------------------------------------------------------------------------------------------
async def read_notes(service: Any, profile: str, job_id: str) -> list[Any]:
    return await _hermes(service, profile, service.schedules.cron.notes, _job_id(job_id))


async def get_notepad(request: Request, service: Any) -> Response:
    notes = await read_notes(service, request.path_params["agent_profile"], request.path_params["job_id"])
    return JSONResponse({"notes": [asdict(note) for note in notes]})


async def put_notepad(request: Request, service: Any) -> Response:
    profile, job_id = _target(request)
    body = await _fields(request, {"key", "value"})
    key, value = body.get("key"), body.get("value")
    if not isinstance(key, str) or not 1 <= len(key) <= SCHEDULE_NOTE_KEY_MAX_CHARS:
        raise errors.invalid_request(f"메모 이름을 1~{SCHEDULE_NOTE_KEY_MAX_CHARS}자로 적어 주세요.", "key")
    if _UNSAFE.search(key) or key.splitlines() != [key]:
        raise errors.invalid_request("메모 이름에는 줄바꿈을 넣을 수 없습니다.", "key")
    if "value" not in body:
        raise errors.invalid_request("value가 필요합니다. 지우려면 null을 보내 주세요.", "value")
    if value is not None and len(_text(value, "value", blank=True).encode()) > SCHEDULE_NOTE_MAX_BYTES:
        raise errors.invalid_request(f"메모는 {SCHEDULE_NOTE_MAX_BYTES}바이트까지 적을 수 있습니다.", "value")
    _plain_only(service, profile, job_id, "금융·아티팩트 예약에는 메모를 적을 수 없습니다.")
    cron = service.schedules.cron

    def write(profile: str) -> list[Any]:
        cron.set_note(profile, job_id, key, value)
        return cron.notes(profile, job_id)

    return JSONResponse({"notes": [asdict(note) for note in await _hermes(service, profile, write)]})


# -- 다시 켜기·중지·되살리기 ----------------------------------------------------------------------------------------------
async def resume(request: Request, service: Any) -> Response:
    profile, job_id = _target(request)
    if await request.body():
        raise errors.invalid_request("다시 켜기에는 본문을 보내지 않습니다.")
    schedules = service.schedules

    def start(profile: str, job_id: str) -> str:
        row = schedules.book.get(profile, job_id)
        if row and row.signal == "finance":
            raise errors.conflict("금융 예약은 헤드에게 다시 켜 달라고 요청해 주세요.")
        return schedules.maker.resume(profile, job_id)

    next_run_at = await _hermes(service, profile, start, job_id, refused="지금 상태에서는 예약을 켤 수 없습니다.")
    return JSONResponse({"next_run_at": next_run_at})


async def cancel(request: Request, service: Any) -> Response:
    profile, job_id = _target(request)
    reason = _reason((await _fields(request, {"reason"})).get("reason", ""), "reason")
    _plain_only(service, profile, job_id, "이미 시작한 금융·아티팩트 작업은 결과를 받는 대화에서 멈춰 주세요.")
    return JSONResponse({"cancelled": await _hermes(service, profile, service.schedules.cron.cancel, job_id, reason)})


async def rearm(request: Request, service: Any) -> Response:
    profile, job_id = _target(request)
    at = _moment((await _fields(request, {"at"})).get("at"))
    if at is None or at <= service.clock.now():
        raise errors.invalid_value("at은 시간대가 있는 지금 이후의 시각이어야 합니다.", "at")
    _plain_only(service, profile, job_id, "금융·아티팩트 예약은 여기서 되살릴 수 없습니다.")
    next_run_at = await _hermes(service, profile, service.schedules.cron.rearm, job_id, at.isoformat(),
                                refused="끝난 한 번짜리 예약만 되살릴 수 있습니다.")
    return JSONResponse({"next_run_at": next_run_at})


# -- 문제 기록 ----------------------------------------------------------------------------------------------------------
async def get_incidents(request: Request, service: Any) -> Response:
    incidents = await _hermes(service, request.path_params["agent_profile"], service.schedules.cron.incidents)
    return JSONResponse({"incidents": [asdict(incident) for incident in incidents]})


async def ack_incident(request: Request, service: Any) -> Response:
    incident_id = request.path_params["incident_id"]
    await _hermes(service, request.path_params["agent_profile"], service.schedules.cron.ack, incident_id,
                  missing="문제 기록을 찾을 수 없거나 이미 확인했습니다.")
    return JSONResponse({"id": incident_id, "state": "closed"})
