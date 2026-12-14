"""로컬 사용자 확인과 브리지 요청을 같은 변경의 지문으로 연결한다."""

import copy
import hashlib
import json
from threading import Lock
from time import monotonic

from ..constants import PROFILE_NAME_PATTERN
from .guard import require
from .service import NAME, identity, matches, strings


PUSH_FIELDS = frozenset({"job_id", "request_id", "approval_id", "target", "remote", "branch",
                         "commit", "base", "checks_sha256", "revision"})
PUSH_TARGETS = ("tool", "skill", "public")
IDENTIFIER = r"[A-Za-z0-9][A-Za-z0-9_-]{0,127}"
BRANCH = r"(?!.*\.\.)(?!.*//)[A-Za-z0-9][A-Za-z0-9._/-]{0,199}(?<![./])"
OBJECT = r"[a-f0-9]{40}|[a-f0-9]{64}"


def _push(body: dict) -> None:
    """푸시 지문 본문은 정확히 이 필드만 갖는다. 승인 여부 같은 필드가 있으면 지문을 만들지 않는다."""
    require(body.keys() == PUSH_FIELDS)
    require(all(matches(body[k], IDENTIFIER) for k in ("job_id", "request_id", "approval_id")))
    require(body["target"] in PUSH_TARGETS and matches(body["remote"], NAME))
    require(matches(body["branch"], BRANCH) and matches(body["commit"], OBJECT))
    require(body["base"] == "" or matches(body["base"], OBJECT))
    require(matches(body["checks_sha256"], r"[a-f0-9]{64}"))


def fingerprint(profile: str, operation: str, body: dict) -> str:
    require(matches(profile, PROFILE_NAME_PATTERN))
    require(operation in ("grants", "connections", "disconnect", "push"))
    require(isinstance(body, dict))
    body = copy.deepcopy(body)
    require(type(body.get("revision")) is int and 0 <= body["revision"] < 2**63)
    if operation == "push":
        _push(body)
    elif operation == "grants":
        identity(body, {"action", "revision"})
        require(body["action"] in ("grant", "update", "rollback", "revoke"))
    else:
        fields = {"service", "revision", "scopes"} if operation == "connections" else {"service", "revision"}
        require(body.keys() == fields and matches(body["service"], NAME))
        if operation == "connections":
            strings(body["scopes"], NAME)
    change = dict(profile=profile, operation=operation, body=body)
    data = json.dumps(change, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(data.encode()).hexdigest()


class OneTimeConsent:
    """승인 원문은 보관하지 않는다. 외부 요청에는 소비만 허용한다."""

    def __init__(self):
        self._expires: dict[str, float] = {}
        self._lock = Lock()

    def approve(self, profile: str, operation: str, body: dict) -> str:
        """신뢰된 로컬 사용자 확인 이벤트에서만 호출한다."""
        digest = fingerprint(profile, operation, body)
        with self._lock:
            now = monotonic()
            self._expires = {key: end for key, end in self._expires.items() if end > now}
            require(digest in self._expires or len(self._expires) < 64, 503)
            self._expires[digest] = now + 30
        return digest

    def consume(self, sha256: str) -> bool:
        if not matches(sha256, r"[a-f0-9]{64}"):
            return False
        with self._lock:
            end = self._expires.pop(sha256, None)
            return end is not None and monotonic() < end

    def clear(self) -> None:
        with self._lock:
            self._expires.clear()
