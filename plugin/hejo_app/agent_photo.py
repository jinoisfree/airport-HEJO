"""직원 사진 전용 본문 검사. 접근값은 해시로만 DB에 전달한다."""

from __future__ import annotations

import base64
import hashlib
import json
from typing import Any

from . import errors

MAX_BODY_BYTES = 720896
MAX_SEALED_BYTES = 512 * 1024
MIN_SEALED_BYTES = 12 + 1 + 16  # nonce, 암호문, 인증 태그
ACCESS_BYTES = 32


def invalid(field: str) -> errors.ApiError:
    return errors.invalid_value("사진 필드가 올바르지 않습니다.", field)


def _object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise invalid("body")
    return obj


def _decode(body: dict[str, Any], field: str, minimum: int, maximum: int) -> bytes:
    value = body.get(field)
    if not isinstance(value, str):
        raise invalid(field)
    try:
        data = base64.b64decode(value, validate=True)
    except ValueError:
        raise invalid(field) from None
    if not minimum <= len(data) <= maximum or base64.b64encode(data).decode("ascii") != value:
        raise invalid(field)
    return data


def parse(raw: bytearray, *, upload: bool) -> tuple[bytes, bytes | None]:
    try:
        body = json.loads(raw.decode("utf-8"), object_pairs_hook=_object)
    except (ValueError, RecursionError):
        raise invalid("body") from None
    allowed = {"access", "sealed"} if upload else {"access"}
    if not isinstance(body, dict) or body.keys() - allowed:
        raise invalid("body")
    access = _decode(body, "access", ACCESS_BYTES, ACCESS_BYTES)
    sealed = _decode(body, "sealed", MIN_SEALED_BYTES, MAX_SEALED_BYTES) if upload else None
    return hashlib.sha256(access).digest(), sealed
