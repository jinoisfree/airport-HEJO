"""직원별 일회용 티켓을 소비한 뒤에만 호출하는 Vault 선택 RPC 경계."""
from __future__ import annotations

import re
import time
from threading import Lock

from . import errors
from .hermes_gateway import RpcError
from .runner import HermesUnavailable, HermesUnsupported


_TIMEOUT = 45
_MANAGERS = {"onepassword": "op:", "bitwarden": "bw:"}
_LOCAL_ID = re.compile(r"vault_[0-9a-f]{12}")
_FIELDS = {
    "login": {"identifier_type", "identifier", "password", "otp_secret"},
    "payment": {"card_number", "cardholder_name", "exp_month", "exp_year", "cvc", "billing_postal_code"},
    "address": {"address_line1", "address_line2", "city", "state", "postal_code", "country"},
}
# 필수 필드와 선택 필드. 메서드 이름도 이 목록에서만 결정한다.
_PARAMS = {
    "list": (set(), set()),
    "sources": (set(), set()),
    "add": ({"kind", "label", "secret"}, {"origin"}),
    "update": ({"id"}, {"label", "origin", "secret"}),
    "remove": ({"id"}, set()),
    "source.set": ({"name", "enabled"}, set()),
    "unlock": ({"name", "password"}, set()),
    "lock": ({"name"}, set()),
}
ACTIONS = frozenset(_PARAMS)
MANAGER_CHANGES = frozenset({"lock", "unlock", "source.set"})


class ManagerChanges:
    """한 서비스에서 같은 직원·관리자의 변경만 배타적으로 실행한다."""

    def __init__(self):
        self._lock = Lock()
        self._active: set[tuple[str, str]] = set()

    def begin(self, profile: str, manager: str) -> bool:
        with self._lock:
            target = (profile, manager)
            if target in self._active:
                return False
            self._active.add(target)
            return True

    def finish(self, profile: str, manager: str):
        with self._lock:
            self._active.remove((profile, manager))


def _revision(value) -> bool:
    return type(value) is int and 0 <= value <= 2**63 - 1


def _valid(action: str, params: dict, revisions: bool) -> bool:
    if not isinstance(action, str) or action not in ACTIONS or not isinstance(params, dict):
        return False
    required, optional = _PARAMS[action]
    if revisions and action == "update":
        required = required | {"expected_revision"}
    if not required <= params.keys() <= required | optional:
        return False
    if action == "update" and not optional.intersection(params):
        return False
    for key, value in params.items():
        if key == "expected_revision":
            if not _revision(value):
                return False
        elif key == "enabled":
            if type(value) is not bool:
                return False
        elif key == "secret":
            if not isinstance(value, dict) or not value or not all(isinstance(v, str) and v for v in value.values()):
                return False
            # update에는 종류가 없다. 추가 조회 없이 같은 종류에 속하는 필드만 보내고
            # 실제 항목의 종류와 프로필 소유권은 해당 직원의 Hermes가 최종 확인한다.
            if not any(value.keys() <= fields and (action == "update" or params["kind"] == kind)
                       for kind, fields in _FIELDS.items()):
                return False
        elif not isinstance(value, str) or (key != "origin" and not value.strip()):
            return False
        elif key == "id" and not _LOCAL_ID.fullmatch(value):
            return False
        elif key == "name" and value not in _MANAGERS:
            return False
    return True


def _items(rows: list, revisions: bool) -> list:
    items = []
    for row in rows:
        backend, item_id = row["backend"], row["id"]
        if backend == "local":
            # 설치 버전과 직원 게이트웨이가 다르면 구버전 수정으로 낮추지 않는다.
            if not revisions and "revision" in row:
                raise ValueError
            if not _LOCAL_ID.fullmatch(item_id):
                continue
        elif backend in _MANAGERS:
            prefix = _MANAGERS[backend]
            if not item_id.startswith(prefix) or not item_id[len(prefix):].strip():
                continue
        else:
            continue
        kind, label, origin = row["kind"], row["label"], row.get("origin")
        if kind not in _FIELDS:
            continue
        if not isinstance(label, str) or (origin is not None and not isinstance(origin, str)):
            raise ValueError
        item = dict(id=item_id, backend=backend, kind=kind, label=label, origin=origin or "")
        if revisions and backend == "local":
            if not _revision(row.get("revision")):
                raise ValueError
            item["revision"] = row["revision"]
        items.append(item)
    return items


def _flag(row: dict, field: str) -> bool:
    value = row[field]
    if type(value) is not bool:
        raise ValueError
    return value


def _result(action: str, params: dict, result: dict, revisions: bool) -> dict:
    if action == "list" and isinstance(result["items"], list):
        return {"items": _items(result["items"], revisions)}
    if action == "sources" and isinstance(result["sources"], list):
        sources = [
            dict(name=row["name"], enabled=_flag(row, "enabled"), installed=_flag(row, "installed"),
                 unlocked=_flag(row, "unlocked"))
            for row in result["sources"] if row["name"] == "local" or row["name"] in _MANAGERS
        ]
        if len({row["name"] for row in sources}) != len(sources):
            raise ValueError
        return {"sources": sources}
    if action in ("add", "update") and _LOCAL_ID.fullmatch(result["id"]):
        if action == "add" or result["id"] == params["id"]:
            return {"id": result["id"]}
    if action == "remove":
        return {"removed": _flag(result, "removed")}
    if action == "lock":
        return {"locked": _flag(result, "locked")}
    if action == "source.set" and result["name"] == params["name"] and result["enabled"] is params["enabled"]:
        return {"name": params["name"], "enabled": params["enabled"]}
    if action == "unlock" and result["name"] == params["name"]:
        return {"name": params["name"], "unlocked": _flag(result, "unlocked")}
    raise ValueError


def execute(pool, profile: str, action: str, params: dict, *, revisions=False, vault_guard=None,
            changes: ManagerChanges | None = None) -> dict:
    if not _valid(action, params, revisions):
        raise errors.invalid_request("금고 요청을 확인해 주세요.")
    if changes is not None and action in MANAGER_CHANGES:
        manager = params["name"]
        if not changes.begin(profile, manager):
            raise errors.hermes_error()
        try:
            return _execute(pool, profile, action, params, revisions, vault_guard)
        finally:
            changes.finish(profile, manager)
    return _execute(pool, profile, action, params, revisions, vault_guard)


def _execute(pool, profile, action, params, revisions, vault_guard):
    deadline = time.monotonic() + _TIMEOUT
    try:
        guard = {} if vault_guard is None else {"vault_guard": vault_guard}
        result = pool.call(profile, "vault." + action, params, timeout=_TIMEOUT, **guard)
        if time.monotonic() >= deadline:
            raise TimeoutError
        # 일부 응답에는 대상이 생략된다. 명시된 대상이 다르면 성공 플래그를 신뢰하지 않는다.
        if not isinstance(result, dict) or result.get("profile", profile) != profile:
            raise ValueError
        if "name" in params and result.get("name", params["name"]) != params["name"]:
            raise ValueError
        return _result(action, params, result, revisions)
    except (HermesUnavailable, ConnectionError):
        failure = errors.hermes_unavailable()
    except RpcError as exc:
        if revisions and action == "update" and exc.method == "vault.update" and exc.code == 5195:
            failure = errors.ApiError(409, "vault_revision_conflict", "항목이 변경되었습니다. 목록을 다시 조회해 주세요.")
        else:
            failure = errors.hermes_error("금고 작업 결과를 확인할 수 없습니다.")
    except HermesUnsupported:
        failure = errors.hermes_error("이 Hermes에서는 해당 금고 작업을 지원하지 않습니다.")
    except Exception:
        # 외부 예외·응답에는 비밀이 포함될 수 있다. 오류 체인에도 남기지 않는다.
        failure = errors.hermes_error("금고 작업 결과를 확인할 수 없습니다.")
    raise failure
