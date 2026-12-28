"""푸시 승인 기록의 모양과 규칙(계약 6절 **푸시 승인**).

작업 행의 approval 열은 보여 준 기록 하나와 그때의 revision을 {"record", "revision"}으로 갖고, consumed 열은 쓴 승인 번호를 갖는다.
"""

from __future__ import annotations

import json
import secrets

from ...errors import ApiError
from .. import consent
from ..guard import require

SECONDS = 24 * 3600
# 보내기 직전의 재검사가 기록과 다시 맞춰 보는 값.
CHECKED = ("target", "remote", "branch", "commit", "base", "checks_sha256")


def signed(record: dict) -> dict:
    """기기가 서명하는 내용(`consent.fingerprint`의 본문)."""
    return {"approval": record, "message_id": None}


def _check(record: dict) -> None:
    """열네 키의 모양. 규칙은 서명할 지문을 내는 `consent.fingerprint`가 갖고 있다."""
    consent.fingerprint(record.get("developer"), "push", signed(record))


def make(fields: dict) -> dict:
    """새 번호의 승인 기록. fields는 번호와 종류를 뺀 열두 값이다. 모르는 값이 있거나 shown_at이 정수 초가 아니면 422다."""
    record = dict(fields, approval_id="apr_" + secrets.token_hex(16), kind="push")
    _check(record)
    return record


def expires(record: dict) -> int:
    return record["shown_at"] + SECONDS


def valid(record, now: float) -> bool:
    """지금 서명을 받을 수 있는 기록인지. 이전 판이 남긴 모양과 24시간이 지난 것은 아니다."""
    if not isinstance(record, dict):
        return False
    try:
        _check(record)
    except ApiError:
        return False
    return now < expires(record)


def usable(stored, revision: int, now: float) -> dict | None:
    """작업 행의 approval 값에서 지금 쓸 수 있는 기록. 그사이 작업의 revision이 바뀌었으면 None이다."""
    if not isinstance(stored, dict) or stored.get("revision") != revision:
        return None
    record = stored.get("record")
    return record if valid(record, now) else None


def show(stored, revision: int, fields: dict) -> dict:
    """보여 줄 approval 값. 지금 것이 유효하고 내용이 같으면 그대로이고, 아니면 새 번호다."""
    record = usable(stored, revision, fields["shown_at"])
    if record is not None and all(record[k] == v for k, v in fields.items() if k != "shown_at"):
        return stored
    return {"record": make(fields), "revision": revision}


def owner(db, server_id: str, approval_id: str) -> str | None:
    """그 번호를 보여 주고 있거나 이미 쓴 작업."""
    row = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND (
        json_extract(approval, '$.record.approval_id')=? OR EXISTS (SELECT 1 FROM json_each(consumed) WHERE value=?))""",
                     (server_id, approval_id, approval_id)).fetchone()
    return row["job_id"] if row is not None else None


def spend(db, server_id: str, stored: dict) -> None:
    """부르는 쪽의 트랜잭션 안에서 기록을 비우고 번호를 쓴 것으로 적는다. 그사이 바뀌었거나 이미 쓴 기록이면 409다."""
    record = stored["record"]
    row = db.execute("SELECT approval, consumed, revision FROM studio_jobs WHERE server_id=? AND job_id=?",
                     (server_id, record["job_id"])).fetchone()
    require(row is not None and row["approval"] is not None and json.loads(row["approval"]) == stored
            and row["revision"] == stored["revision"], 409)
    used = json.loads(row["consumed"])
    require(record["approval_id"] not in used, 409)
    db.execute("UPDATE studio_jobs SET approval=NULL, consumed=? WHERE server_id=? AND job_id=?",
               (json.dumps([*used, record["approval_id"]]), server_id, record["job_id"]))
