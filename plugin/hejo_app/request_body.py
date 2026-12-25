"""일반 JSON 요청 본문을 읽는다. 필드와 값의 검사는 각 경로가 맡는다."""

from __future__ import annotations

import json
from typing import Any

from fastapi import Request

from . import errors


def _decode(raw: bytes, *, required: bool) -> Any:
    if not raw.strip():
        if required:
            raise errors.invalid_request("요청 본문이 필요합니다.")
        return None
    try:
        return json.loads(raw)
    except (ValueError, RecursionError):
        raise errors.invalid_request("요청 본문이 올바른 JSON이 아닙니다.") from None


async def required_body(request: Request) -> Any:
    return _decode(await request.body(), required=True)


async def optional_body(request: Request) -> Any:
    return _decode(await request.body(), required=False)
