"""예약 경로 처리(계약 6절 **예약**). 등록과 오류 모양·no-store는 `hejo_app/api.py`가 맡는다.

`service.schedules`가 `Schedules`다. Hermes 호출은 작업 스레드에서 한다."""

from __future__ import annotations

from typing import Any

from fastapi import Request, Response

from .. import errors


async def get_schedules(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def put_schedule(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def get_notepad(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def put_notepad(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def cancel(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def rearm(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def get_incidents(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()


async def ack_incident(request: Request, service: Any) -> Response:
    raise errors.hermes_unavailable()
