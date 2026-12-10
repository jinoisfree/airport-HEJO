"""id 접두 + 짧은 임의 문자열(계약 3절). 클라이언트는 id를 불투명한 문자열로 다룬다."""

from __future__ import annotations

import secrets

PREFIXES = {
    "project": "proj_",
    "topic": "topic_",
    "message": "msg_",
    "delivery": "dlv_",
    "topic_session": "tsess_",
    "pending": "pnd_",
}


def new_id(kind: str) -> str:
    return PREFIXES[kind] + secrets.token_hex(6)
