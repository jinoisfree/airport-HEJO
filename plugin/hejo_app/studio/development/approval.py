"""푸시 승인 기록의 모양과 규칙(계약 6절 **푸시 승인**).

작업 행의 approval 열은 보여 준 기록 하나와 그때의 revision을 {"record", "revision"}으로 갖는다. 헤드 대화에 보여 준 기록이면 그 글의
id(message)도 있다. consumed 열은 쓴 승인 번호와, 말로 지시한 푸시가 쓴 글의 표시(said)를 갖는다.
"""

from __future__ import annotations

import json
import secrets

from ...errors import ApiError
from .. import consent
from ..guard import require

SECONDS = 24 * 3600
# 보내기 직전의 재검사가 기록과 다시 맞춰 보는 값. 보내는 주소는 그 지문이 checks_sha256에 들어 있다(JobService._review).
CHECKED = ("target", "remote", "branch", "commit", "base", "checks_sha256")


def signed(record: dict, message_id: str | None = None) -> dict:
    """기기가 서명하는 내용(`consent.fingerprint`의 본문). message_id는 말로 지시한 푸시의 글이다."""
    return {"approval": record, "message_id": message_id}


def said(message_id: str) -> str:
    """푸시를 지시한 글을 쓴 것으로 적는 표시."""
    return f"msg:{message_id}"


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


def _shaped(record) -> bool:
    """계약 모양의 기록인지. 이전 판이 남긴 모양은 아니다."""
    if not isinstance(record, dict):
        return False
    try:
        _check(record)
    except ApiError:
        return False
    return True


def valid(record, now: float) -> bool:
    """지금 서명을 받을 수 있는 기록인지."""
    return _shaped(record) and now < expires(record)


def usable(stored, revision: int, now: float) -> dict | None:
    """작업 행의 approval 값에서 지금 쓸 수 있는 기록. 그사이 작업의 revision이 바뀌었으면 None이다."""
    if not isinstance(stored, dict) or stored.get("revision") != revision:
        return None
    record = stored.get("record")
    return record if valid(record, now) else None


def _same(stored, fields: dict) -> bool:
    """보여 준 때 말고는 내용이 같은 기록인지."""
    record = stored.get("record") if isinstance(stored, dict) else None
    return _shaped(record) and all(record[k] == v for k, v in fields.items() if k != "shown_at")


def lapsed(stored, fields: dict) -> bool:
    """같은 내용을 보여 준 지 24시간이 지났는지."""
    return _same(stored, fields) and fields["shown_at"] >= expires(stored["record"])


def show(stored, revision: int, fields: dict) -> dict:
    """보여 줄 approval 값. 지금 것이 유효하고 내용이 같으면 그대로이고, 아니면 새 번호다. 새 번호의 글(message)은 아직 없다. 다만 내용이
    같고 revision만 바뀌었으면 앞서 보여 준 글이 그대로 이 번호의 글이다."""
    if not _same(stored, fields) or lapsed(stored, fields):
        return {"record": make(fields), "revision": revision}
    if stored["revision"] == revision:
        return stored
    return dict(stored, record=make(fields), revision=revision)


def hidden(stored) -> dict | None:
    """원격을 읽지 못한 동안의 approval 값. 쓸 수 없지만 내용이 바뀐 것은 아니므로, 다시 읽히면 같은 글을 되풀이하지 않게 남긴다."""
    return dict(stored, revision=None) if isinstance(stored, dict) and stored.get("message") else None


def owner(db, server_id: str, approval_id: str) -> str | None:
    """그 번호를 보여 주고 있거나 이미 쓴 작업."""
    row = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND (
        json_extract(approval, '$.record.approval_id')=? OR EXISTS (SELECT 1 FROM json_each(consumed) WHERE value=?))""",
                     (server_id, approval_id, approval_id)).fetchone()
    return row["job_id"] if row is not None else None


def used(db, mark: str) -> bool:
    """어느 작업에서든 이미 쓴 승인 번호나 글의 표시(said)인지."""
    return db.execute("SELECT 1 FROM studio_jobs, json_each(studio_jobs.consumed) WHERE json_each.value=? LIMIT 1",
                      (mark,)).fetchone() is not None


def spend(db, server_id: str, stored: dict, message_id: str | None = None) -> None:
    """부르는 쪽의 트랜잭션 안에서 기록을 비우고 번호를 쓴 것으로 적는다. 그사이 바뀌었거나 이미 쓴 기록이면 409다.

    말로 지시한 푸시면 그 글도 함께 적는다. 쓰기 트랜잭션은 한 번에 하나라서, 서로 다른 작업의 승인이 같은 글로 함께 와도 먼저 온
    하나만 된다."""
    record = stored["record"]
    row = db.execute("SELECT approval, consumed, revision FROM studio_jobs WHERE server_id=? AND job_id=?",
                     (server_id, record["job_id"])).fetchone()
    # 보여 준 글의 id는 뒤늦게 적힐 수 있으므로 기록만 맞춰 본다.
    require(row is not None and row["approval"] is not None and json.loads(row["approval"]).get("record") == record
            and row["revision"] == stored["revision"], 409)
    marks = [record["approval_id"], *([said(message_id)] if message_id is not None else [])]
    require(not any(used(db, mark) for mark in marks), 409)
    db.execute("UPDATE studio_jobs SET approval=NULL, consumed=? WHERE server_id=? AND job_id=?",
               (json.dumps([*json.loads(row["consumed"]), *marks]), server_id, record["job_id"]))
