"""관리 직원의 잠금 요청을 메모리에만 보관하고 기기 서명 한 건을 소비한다."""

import asyncio
import hmac
import os
import re
import secrets
from dataclasses import dataclass
from collections.abc import Callable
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
class _StaffTurn:
    delivery_id: str
    scope: object
    registry: str


@dataclass(frozen=True)
class _Request:
    id: str
    head: str
    profile: str
    session: str
    topic_session: tuple[str, str, str, str]
    epoch: int
    manager: str
    nonce: str
    expires: int
    deadline: float
    registry: str
    staff_scope: object | None

    def live(self):
        return time() < self.expires and monotonic() < self.deadline


class VaultRequests:
    def __init__(self, service):
        self._service = service
        self._owner_pid = os.getpid()
        self._pending: dict[str, _Request] = {}
        self._observed: dict[str, tuple[object, int]] = {}
        self._lock = Lock()
        self._key = secrets.token_bytes(32)
        # 같은 초의 재가입은 가입 시각과 SQLite rowid까지 재사용할 수 있다.
        # 일반·내장 공간의 모든 가입을 같은 트랜잭션에서 구별한다. 연결 종료 시
        # 대기 요청과 함께 사라지며 기존 회원은 최초 교체 전까지 빈 표식을 쓴다.
        with service.store.txn():
            service.store.run("CREATE TEMP TABLE IF NOT EXISTS vault_membership "
                              "(member INTEGER PRIMARY KEY, tag TEXT NOT NULL)")
            service.store.run("CREATE TEMP TRIGGER IF NOT EXISTS vault_join AFTER INSERT ON main.project_members "
                              "BEGIN INSERT INTO vault_membership VALUES (NEW.rowid, hex(randomblob(16))); END")
            service.store.run("CREATE TEMP TRIGGER IF NOT EXISTS vault_leave AFTER DELETE ON main.project_members "
                              "BEGIN DELETE FROM vault_membership WHERE member=OLD.rowid; END")
            # 보관 후 복귀하거나 세션 이름이 원래대로 돌아와도 이전 서명을 되살리지 않는다.
            service.store.run("CREATE TEMP TABLE IF NOT EXISTS vault_session "
                              "(session TEXT PRIMARY KEY, tag TEXT NOT NULL)")
            service.store.run("CREATE TEMP TRIGGER IF NOT EXISTS vault_archive AFTER UPDATE OF archived ON main.topics "
                              "WHEN NEW.archived=1 AND OLD.archived=0 BEGIN "
                              "INSERT OR REPLACE INTO vault_session SELECT id, hex(randomblob(16)) "
                              "FROM topic_sessions WHERE topic_id=NEW.id; END")
            service.store.run("CREATE TEMP TRIGGER IF NOT EXISTS vault_rebind AFTER UPDATE OF "
                              "hermes_session_id, topic_id, profile ON main.topic_sessions "
                              "WHEN OLD.hermes_session_id IS NOT NEW.hermes_session_id "
                              "OR OLD.topic_id IS NOT NEW.topic_id OR OLD.profile IS NOT NEW.profile BEGIN "
                              "INSERT OR REPLACE INTO vault_session VALUES (NEW.id, hex(randomblob(16))); END")
            service.store.run("CREATE TEMP TRIGGER IF NOT EXISTS vault_new_session AFTER INSERT ON main.topic_sessions "
                              "BEGIN INSERT OR REPLACE INTO vault_session VALUES (NEW.id, hex(randomblob(16))); END")
            service.store.run("CREATE TEMP TRIGGER IF NOT EXISTS vault_drop_session AFTER DELETE ON main.topic_sessions "
                              "BEGIN DELETE FROM vault_session WHERE session=OLD.id; END")

    def _identity(self, profile, session):
        if os.getpid() != self._owner_pid or self._service.head is None:
            return None
        scope = self._service.head.scope
        epoch = scope.approval_epoch
        head = scope.head()
        if not head or profile == head or not scope.is_managed(profile):
            return None
        rows = self._service.store.all(
            "SELECT s.id, m.joined_at, coalesce(v.tag,'') AS membership, coalesce(b.tag,'') AS binding "
            "FROM topic_sessions s JOIN topics t ON s.topic_id=t.id "
            "JOIN project_members m ON m.project_id=t.project_id AND m.profile=s.profile "
            "LEFT JOIN temp.vault_membership v ON v.member=m.rowid "
            "LEFT JOIN temp.vault_session b ON b.session=s.id "
            "WHERE s.profile=? AND s.hermes_session_id=? AND t.archived=0 LIMIT 2",
            (profile, session),
        )
        # 한 직원의 세션이 두 주제에 연결되면 요청 주체를 확정할 수 없다.
        if len(rows) == 1 and epoch == scope.approval_epoch:
            # 프로젝트에서 나갔다가 재가입해도 기존 주제 세션이 남는다.
            row = rows[0]
            return head, (row["id"], row["joined_at"], row["membership"], row["binding"]), epoch
        return None

    def _prune(self, registry):
        self._pending = {key: req for key, req in self._pending.items()
                         if req.live() and req.registry == registry}

    def _running(self, delivery_id, profile, topic_session):
        return self._service.store.one(
            "SELECT 1 FROM deliveries d JOIN topic_sessions s ON s.id=d.topic_session "
            "JOIN topics t ON t.id=s.topic_id AND t.id=d.topic_id AND t.project_id=d.project_id "
            "WHERE d.id=? AND d.recipient_profile=? AND s.id=? AND d.state='running' AND d.steer_of IS NULL",
            (delivery_id, profile, topic_session),
        ) is not None

    def _allowed(self, profile, scope):
        staff = getattr(self._service, "vault_staff", None)
        return (staff is not None and staff.allowed(profile) is True
                and self._service.head is not None and self._service.head.scope is scope)

    def staff_turn(self, profile: str, stored_session_id: str, delivery_id: str
                   ) -> Callable[[str, Callable[[], bool]], bool] | None:
        """제출 직전 확인한 직원·주제·기기 등록을 이 전달의 접수에만 사용한다."""
        from ..vault_devices import VaultDevices

        if (os.getpid() != self._owner_pid or self._service.head is None
                or not all(isinstance(s, str) and s.strip() for s in (profile, stored_session_id, delivery_id))):
            return None
        scope = self._service.head.scope
        with self._service.store.txn():
            identity = self._identity(profile, stored_session_id)
            if (not identity or not self._running(delivery_id, profile, identity[1][0])
                    or not self._allowed(profile, scope)):
                return None
            registry = VaultDevices(self._service.store.path.parent).active_revision
            if not registry:
                return None
        turn = _StaffTurn(delivery_id, scope, registry)

        def accept(manager: str, still_connected: Callable[[], bool]) -> bool:
            return callable(still_connected) and self.create(
                profile, stored_session_id, manager, expected_identity=identity,
                still_connected=still_connected, staff_turn=turn)

        return accept

    def create(self, profile: str, session_id: str, manager: str, *,
               expected_identity: tuple[str, tuple[str, str, str, str], int] | None = None,
               still_connected: Callable[[], bool] | None = None,
               staff_turn: _StaffTurn | None = None) -> bool:
        if manager not in MANAGERS or not all(isinstance(s, str) and s.strip() for s in (profile, session_id)):
            return False
        identity = self._identity(profile, session_id)
        if not identity or (expected_identity is not None and identity != expected_identity):
            return False
        head, topic_session, epoch = identity
        from ..vault_devices import VaultDevices
        devices = VaultDevices(self._service.store.path.parent)
        with self._lock, self._service.store.txn():
            registry = devices.active_revision
            self._prune(registry)
            if not registry:
                return False
            if staff_turn and (registry != staff_turn.registry
                               or not self._running(staff_turn.delivery_id, profile, topic_session[0])):
                return False
            # 같은 도구 호출이 반복돼도 원래 카드와 만료 시각을 유지한다.
            if len(self._pending) >= _MAX_PENDING or any(
                (r.profile, r.session, r.topic_session, r.manager, r.epoch, r.head)
                == (profile, session_id, topic_session, manager, epoch, head)
                for r in self._pending.values()
            ):
                return False
            key = secrets.token_hex(16)
            req = _Request(key, head, profile, session_id, topic_session, epoch, manager,
                           secrets.token_hex(32), int(time()) + _TTL, monotonic() + _TTL, registry,
                           staff_turn.scope if staff_turn else None)
            # 주제 세션을 확인하는 동안 기기가 폐기되면 접수를 알리지 않는다.
            if (not self._current(req) or devices.revision != registry
                    or (still_connected is not None and still_connected() is not True)):
                return False
            self._pending[key] = req
            if staff_turn:
                self._observed[profile] = staff_turn.scope, epoch
            return True

    def _current(self, req):
        return ((req.staff_scope is None or self._allowed(req.profile, req.staff_scope))
                and self._identity(req.profile, req.session) == (req.head, req.topic_session, req.epoch)
                and req.live())

    def _item(self, req, server, device, cookie):
        def opaque(kind, value):
            return hmac.digest(self._key, (kind + value).encode(), "sha256").hex()

        # 가입 시점·주제 세션이 바뀌면 같은 직원의 같은 Hermes 세션도 구분한다.
        context = "".join(f"{len(part)}:{part}" for part in (req.profile, *req.topic_session))
        requester = opaque("staff:" + context, req.session)
        return dict(server=server, device=device, session=opaque("login:", cookie), head=req.head,
                    profile=req.profile, requester=requester, action="lock",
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

        # fork로 복사된 대기열과 잠금은 원래 프로세스와 공유되지 않는다.
        if os.getpid() != self._owner_pid:
            raise _invalid()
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
                registry = devices.revision
                if not registry:
                    raise _invalid()
                self._prune(registry)
                requests = list(self._pending.values())
            valid = [req for req in requests if req.head == head and self._current(req)]
            # 대기열을 다시 얻기 전 기기가 폐기되거나 주제가 다른 세션에
            # 연결될 수 있다. 같은 DB 시점에서 남아 있는 카드만 다시 확인한다.
            with self._lock, self._service.store.txn():
                if devices.server_id != server or not devices.registered(device) or devices.revision != registry:
                    return {"registered": False, "items": []}
                items = [self._item(req, server, device, cookie) for req in valid
                         if self._pending.get(req.id) is req and self._current(req)]
                result = {"registered": True, "items": items}
                staff = getattr(self._service, "vault_staff", None)
                if staff is not None:
                    scope = self._service.head.scope
                    if head != scope.head():
                        raise _invalid()
                    states = staff.status().copy()
                    for profile, state in states.items():
                        observed, epoch = self._observed.get(profile, (None, None))
                        if state == "installed" and observed is scope and epoch == scope.approval_epoch:
                            states[profile] = "observed"
                    result["staff"] = states
                if not devices.registered(device) or devices.revision != registry:
                    return {"registered": False, "items": []}
                return result

        if (params.keys() != {"device", "id", "decision", "signature"}
                or not all(isinstance(v, str) for v in params.values())
                or params["decision"] not in ("approve", "deny")):
            raise _invalid()
        decision, signature = params["decision"], params["signature"]
        with self._lock:
            self._prune(devices.revision)
            req = self._pending.get(params["id"])
        if not req or not req.registry or head != req.head or not devices.registered(device):
            raise _invalid()
        await self._service._known_profile(head)
        await self._service._known_profile(req.profile)

        cancelled = False
        consumption = Lock()

        def decide():
            # 풀에서 기다리는 동안에도 폐기·세션 교체·만료가 일어날 수 있다.
            server = devices.server_id
            if not server:
                raise _invalid()
            item = self._item(req, server, device, cookie)
            if not devices.verify(device, signing_data(item, decision), signature) or not self._current(req):
                raise _invalid()
            # 주제와 관리 범위를 읽느라 기다린 사이 등록 파일이 교체될 수 있다.
            with devices.registration(server, device) as active:
                if not active or devices.revision != req.registry:
                    raise _invalid()
                # 대기열 잠금을 기다리는 동안 바뀐 주제까지 반영한다.
                # 최종 검사와 소비 사이에는 같은 저장소의 쓰기가 끼어들 수 없다.
                with self._lock, self._service.store.txn():
                    if not self._current(req):
                        raise _invalid()
                    # 이벤트 루프의 취소 처리는 DB 대기를 공유하지 않는다.
                    with consumption:
                        if cancelled or self._pending.pop(req.id, None) is not req:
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
            with consumption:
                cancelled = True
            raise
