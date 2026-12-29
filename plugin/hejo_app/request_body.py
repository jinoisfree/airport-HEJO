"""일반 JSON 요청 본문을 읽는다. 필드와 값의 검사는 각 경로가 맡는다."""

from __future__ import annotations

import json
from typing import Any

from fastapi import Request

from . import errors


def _unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def _decode(raw: bytes, *, required: bool, unique: bool = False) -> Any:
    if not raw.strip():
        if required:
            raise errors.invalid_request("요청 본문이 필요합니다.")
        return None
    try:
        return json.loads(raw, object_pairs_hook=_unique if unique else None)
    except (ValueError, RecursionError):
        raise errors.invalid_request("요청 본문이 올바른 JSON이 아닙니다.") from None


async def required_body(request: Request, *, unique: bool = False) -> Any:
    return _decode(await request.body(), required=True, unique=unique)


async def optional_body(request: Request) -> Any:
    return _decode(await request.body(), required=False)
