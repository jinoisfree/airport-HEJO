"""서명할 변경 하나를 지문으로 만든다. 앱과 서버가 각각 같은 규칙으로 계산한다(계약 6절 **기기 서명**의 `digest`)."""

import copy
import hashlib
import json

from ..constants import PROFILE_NAME_PATTERN
from .guard import require
from .service import NAME, identity, matches, strings


RECORD_FIELDS = frozenset({"approval_id", "kind", "job_id", "developer", "flight", "topic_id", "title", "target",
                           "remote", "branch", "commit", "base", "checks_sha256", "shown_at"})
PUSH_TARGETS = ("tool", "skill", "public")
IDENTIFIER = r"[A-Za-z0-9][A-Za-z0-9_-]{0,127}"
BRANCH = r"(?!.*\.\.)(?!.*//)[A-Za-z0-9][A-Za-z0-9._/-]{0,199}(?<![./])"
OBJECT = r"[a-f0-9]{40}|[a-f0-9]{64}"


def _push(profile: str, body: dict) -> None:
    """푸시의 내용은 보여 준 승인 기록과 지시한 글뿐이다. 다른 필드가 하나라도 있으면 지문을 만들지 않는다."""
    require(body.keys() == {"approval", "message_id"})
    require(body["message_id"] is None or matches(body["message_id"], IDENTIFIER))
    record = body["approval"]
    require(isinstance(record, dict) and record.keys() == RECORD_FIELDS)
    require(record["kind"] == "push" and record["developer"] == profile)
    require(all(matches(record[k], IDENTIFIER) for k in ("approval_id", "job_id")))
    require(all(record[k] is None or matches(record[k], IDENTIFIER) for k in ("flight", "topic_id")))
    require(matches(record["title"], r"[^\ud800-\udfff]*"))  # 짝이 없는 서로게이트는 UTF-8로 쓸 수 없다
    require(record["target"] in PUSH_TARGETS and matches(record["remote"], NAME))
    require(matches(record["branch"], BRANCH) and matches(record["commit"], OBJECT))
    require(record["base"] is None or matches(record["base"], OBJECT))
    require(matches(record["checks_sha256"], r"[a-f0-9]{64}"))
    require(type(record["shown_at"]) is int and 0 <= record["shown_at"] < 2**63)


def _change(operation: str, body: dict) -> None:
    require(type(body.get("revision")) is int and 0 <= body["revision"] < 2**63)
    if operation == "grants":
        identity(body, {"action", "revision"})
        require(body["action"] in ("grant", "update", "rollback", "revoke"))
        return
    fields = {"service", "revision", "scopes"} if operation == "connections" else {"service", "revision"}
    require(body.keys() == fields and matches(body["service"], NAME))
    if operation == "connections":
        strings(body["scopes"], NAME)


def fingerprint(profile: str, operation: str, body: dict) -> str:
    require(matches(profile, PROFILE_NAME_PATTERN))
    require(operation in ("grants", "connections", "disconnect", "push"))
    require(isinstance(body, dict))
    body = copy.deepcopy(body)
    if operation == "push":
        _push(profile, body)
    else:
        _change(operation, body)
    change = dict(profile=profile, operation=operation, body=body)
    data = json.dumps(change, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(data.encode()).hexdigest()
