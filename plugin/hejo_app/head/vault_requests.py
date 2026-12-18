"""관리 직원의 잠금 요청을 메모리에만 보관하고 기기 서명 한 건을 소비한다."""

import asyncio
import hmac
import re
import secrets
from dataclasses import dataclass
from threading import Lock
from time import monotonic, time

from .. import errors, vault_gateway
from ..runner import HermesUnavailable
from ..vault_types import signing_data
from .vault_request_tool import MANAGERS

_TTL = 60
_MAX_PENDING = 128


def _invalid():
    return errors.invalid_request("금고 요청을 확인해 주세요.")


@dataclass(frozen=True)
class _Request:
    id: str
    head: str
    profile: str
    session: str
    topic_session: str
    epoch: int
    manager: str
    nonce: str
    expires: int
    deadline: float

    def live(self):
        return time() < self.expires and monotonic() < self.deadline


class VaultRequests:
    def __init__(self, service):
        self._service = service
        self._pending: dict[str, _Request] = {}
        self._lock = Lock()
        self._key = secrets.token_bytes(32)

    def _identity(self, profile, session):
        if self._service.head is None:
            return None
        scope = self._service.head.scope
        epoch = scope.approval_epoch
        head = scope.head()
        if not head or profile == head or not scope.is_managed(profile):
            return None
        row = self._service.store.one(
            "SELECT s.id FROM topic_sessions s JOIN topics t ON s.topic_id=t.id "
            "JOIN project_members m ON m.project_id=t.project_id AND m.profile=s.profile "
            "WHERE s.profile=? AND s.hermes_session_id=? AND t.archived=0",
            (profile, session),
        )
        if row and epoch == scope.approval_epoch:
            return head, row["id"], epoch
        return None

    def _prune(self):
        self._pending = {key: req for key, req in self._pending.items() if req.live()}

    def create(self, profile: str, session_id: str, manager: str) -> bool:
        if manager not in MANAGERS or not all(isinstance(s, str) and s.strip() for s in (profile, session_id)):
            return False
        identity = self._identity(profile, session_id)
        if not identity:
            return False
        head, topic_session, epoch = identity
        with self._lock:
            self._prune()
            # 같은 도구 호출이 반복돼도 원래 카드와 만료 시각을 유지한다.
            if len(self._pending) >= _MAX_PENDING or any(
                (r.profile, r.session, r.topic_session, r.manager, r.epoch, r.head)
                == (profile, session_id, topic_session, manager, epoch, head)
                for r in self._pending.values()
            ):
                return False
            key = secrets.token_hex(16)
            self._pending[key] = _Request(key, head, profile, session_id, topic_session, epoch, manager,
                                          secrets.token_hex(32), int(time()) + _TTL, monotonic() + _TTL)
            return True

    def _current(self, req):
        return (self._identity(req.profile, req.session) == (req.head, req.topic_session, req.epoch)
                and req.live())

    def _item(self, req, server, device, cookie):
        def opaque(kind, value):
            return hmac.digest(self._key, (kind + value).encode(), "sha256").hex()

        return dict(server=server, device=device, session=opaque("login:", cookie), head=req.head,
                    profile=req.profile, requester=opaque("staff:", req.session), action="lock",
                    manager=req.manager, id=req.id, nonce=req.nonce, expires=req.expires)

    async def handle(self, cookie: str, body: dict) -> dict:
        try:
            return await self._handle(cookie, body)
        except errors.ApiError as exc:
            if exc.code in ("invalid_request", "profile_not_found"):
                failure = _invalid()
            elif exc.code == "hermes_unavailable":
                failure = errors.hermes_unavailable()
            else:
                failure = errors.hermes_error()
        except (ImportError, HermesUnavailable):
            failure = errors.hermes_unavailable()
        except Exception:
            failure = errors.hermes_error()
        raise failure

    async def _handle(self, cookie, body):
        from ..vault_devices import VaultDevices

        if (not isinstance(cookie, str) or not cookie or not isinstance(body, dict)
                or body.keys() != {"profile", "action", "params"}):
            raise _invalid()
        head, action, params = body["profile"], body["action"], body["params"]
        if (not isinstance(head, str) or not head.strip() or not isinstance(params, dict)
                or action not in ("approval.pending", "approval.decide")
                or not isinstance(params.get("device"), str) or not re.fullmatch("[0-9a-f]{64}", params["device"])):
            raise _invalid()
        device = params["device"]
        devices = VaultDevices(self._service.store.path.parent)
        if action == "approval.pending":
            if params.keys() != {"device"}:
                raise _invalid()
            if not devices.registered(device):
                return {"registered": False, "items": []}
            if self._service.head is None or head != self._service.head.scope.head():
                raise _invalid()
            await self._service._known_profile(head)
            server = devices.server_id
            if not server:
                raise _invalid()
            with self._lock:
                self._prune()
                requests = list(self._pending.values())
            items = [self._item(req, server, device, cookie) for req in requests
                     if req.head == head and self._current(req)]
            if devices.server_id != server or not devices.registered(device):
                return {"registered": False, "items": []}
            return {"registered": True, "items": items}

        if (params.keys() != {"device", "id", "decision", "signature"}
                or not all(isinstance(v, str) for v in params.values())
                or params["decision"] not in ("approve", "deny")):
            raise _invalid()
        decision, signature = params["decision"], params["signature"]
        with self._lock:
            self._prune()
            req = self._pending.get(params["id"])
        if not req or head != req.head or not devices.registered(device):
            raise _invalid()
        await self._service._known_profile(head)
        await self._service._known_profile(req.profile)

        cancelled = False

        def decide():
            # 풀에서 기다리는 동안에도 폐기·세션 교체·만료가 일어날 수 있다.
            server = devices.server_id
            if not server:
                raise _invalid()
            item = self._item(req, server, device, cookie)
            if not devices.verify(device, signing_data(item, decision), signature) or not self._current(req):
                raise _invalid()
            # 주제와 관리 범위를 읽느라 기다린 사이 등록 파일이 교체될 수 있다.
            with devices.registration(server, device) as active, self._lock:
                if (not active or cancelled or not req.live()
                        or self._service.head.scope.approval_epoch != req.epoch
                        or self._pending.pop(req.id, None) is not req):
                    raise _invalid()
            if decision == "deny":
                return {"decision": decision, "locked": False}
            result = vault_gateway.execute(self._service.runner.pool, req.profile, "lock", {"name": req.manager})
            if result["locked"] is not True:
                raise errors.hermes_error()
            return {"decision": decision, "locked": True}

        try:
            return await asyncio.to_thread(decide)
        except asyncio.CancelledError:
            with self._lock:
                cancelled = True
            raise
