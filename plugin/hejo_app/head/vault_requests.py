"""관리 직원의 금고 요청을 메모리에 보관하고 기기 서명 한 건을 소비한다."""

import asyncio
import hashlib
import hmac
import json
import os
import re
import secrets
from dataclasses import dataclass, field
from collections.abc import Callable
from threading import Event, Lock
from time import monotonic, time
from typing import Protocol

from .. import errors, vault_gateway
from ..ids import new_id
from ..runner import HermesUnavailable
from ..vault_types import signing_data, signing_data_v2
from .vault_relay import PaymentCall, UnlockCall
from .vault_request_tool import MANAGERS, PAYMENT, UNLOCK

_TTL = 60
_MAX_PENDING = 128


class _LiveConnection(Protocol):
    def __call__(self, conn: object | None = None, /) -> bool: ...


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
    unlock: UnlockCall | None
    delivery: str
    connected: _LiveConnection | None
    payment: PaymentCall | None = None
    # 서명할 결제 필드와 거래 키는 메모리에만 둔다. DB에는 해시만 남긴다.
    fields: dict | None = field(default=None, compare=False, repr=False)
    order_key: str | None = field(default=None, compare=False, repr=False)
    pending_id: str | None = None
    provider: object | None = field(default=None, compare=False, repr=False)
    settled: Event = field(default_factory=Event, compare=False, repr=False)
    wait_started: Event = field(default_factory=Event, compare=False, repr=False)

    @property
    def call(self):
        return self.unlock or self.payment

    @property
    def action(self):
        if self.payment:
            return PAYMENT
        return UNLOCK if self.unlock else "lock"

    def live(self):
        return time() < self.expires and monotonic() < self.deadline


class VaultRequests:
    def __init__(self, service):
        self._service = service
        self._owner_pid = os.getpid()
        self._pending: dict[str, _Request] = {}
        self.changes = vault_gateway.ManagerChanges()
        self._observed: dict[str, tuple[object, int]] = {}
        self._lock = Lock()
        self._key = secrets.token_bytes(32)
        # 직원 프로필의 주문 제공자를 돌려준다. 구성되지 않으면 결제 요청을 접수하지 않는다.
        self.payment_provider: Callable[[str], object | None] | None = None
        from .vault_order import PaymentExecutor
        self.payments = PaymentExecutor()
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
            # 이전 프로세스의 결제 대기 행은 메모리의 서명 필드가 사라져 결정할 수 없다.
            service.store.run(
                "UPDATE pending SET state='resolved', resolution=?, resolved_by='auto', resolved_at=? "
                "WHERE state='pending' AND kind='approval' AND json_extract(payload,'$.hejo_vault.request') IS NOT NULL",
                (json.dumps({"choice": "deny"}), service.store.now_ts()))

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
        for key, req in list(self._pending.items()):
            if not req.live() or req.registry != registry:
                self._close_pending(req, "deny", "auto")
                self._record(req, "expired", "not_started")
                del self._pending[key]

    def _close_pending(self, req, choice, by):
        """결제 결정 원본 행을 대기 상태에서만 한 번 닫는다. 닫았으면 True."""
        if not req.pending_id:
            return True
        store = self._service.store
        changed = store.run(
            "UPDATE pending SET state='resolved', resolution=?, resolved_by=?, resolved_at=? "
            "WHERE id=? AND state='pending'",
            (json.dumps({"choice": choice}), by, store.now_ts(), req.pending_id)).rowcount == 1
        if changed:
            self._emit(req.pending_id, resolved=True)
        return changed

    def _emit(self, pending_id, *, resolved):
        try:
            if resolved:
                self._service.engine.emit_resolved(pending_id)
            else:
                self._service.bus.emit("approval.requested", {"pending": self._service.views.pending_by_id(pending_id)})
        except Exception:
            pass  # 알림 실패가 결정 원본을 바꾸지 않는다.

    def staff_denied(self, pending_id):
        """직원 화면에서 같은 행을 거절한 뒤 호출된다. 메모리 요청을 거절로 마감한다."""
        with self._lock:
            for key, req in list(self._pending.items()):
                if req.pending_id == pending_id:
                    del self._pending[key]
                    self._record(req, "denied", "not_started")

    def _record(self, req, decision, state):
        result = self._service.store.vault_record(req.id, req.profile, req.action, decision, state)
        if state != "running":
            req.settled.set()
        return result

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
                   ) -> Callable[[str | UnlockCall, _LiveConnection], bool] | None:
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

        def accept(manager: str | UnlockCall | PaymentCall, still_connected: _LiveConnection, *,
                   capture=None) -> bool:
            unlock = manager if isinstance(manager, UnlockCall) else None
            payment = manager if isinstance(manager, PaymentCall) else None
            call = unlock or payment
            if call:
                if call.session != stored_session_id or not 0 < call.generation < 2**53:
                    return False
                manager = call.manager
            return callable(still_connected) and self.create(
                profile, stored_session_id, manager, expected_identity=identity,
                still_connected=still_connected, staff_turn=turn, unlock=unlock, payment=payment, capture=capture)

        return accept

    def create(self, profile: str, session_id: str, manager: str, *,
               expected_identity: tuple[str, tuple[str, str, str, str], int] | None = None,
               still_connected: _LiveConnection | None = None,
               staff_turn: _StaffTurn | None = None, unlock: UnlockCall | None = None,
               payment: PaymentCall | None = None, capture=None) -> bool:
        if (unlock or payment) and not staff_turn:
            return False
        if unlock and payment:
            return False
        if manager not in MANAGERS or not all(isinstance(s, str) and s.strip() for s in (profile, session_id)):
            return False
        identity = self._identity(profile, session_id)
        if not identity or (expected_identity is not None and identity != expected_identity):
            return False
        head, topic_session, epoch = identity
        prepared = provider = None
        nonce = secrets.token_hex(32)
        if payment:
            # 주문 조회는 외부 입출력이므로 대기열 잠금 밖에서 한다. 안에서 선점 여부를 다시 본다.
            prepared, provider = self._prepare_payment(profile, payment, nonce)
            if prepared is None:
                return False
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
            if len(self._pending) >= _MAX_PENDING:
                return False
            if not unlock and not payment and any(
                not r.call and (r.profile, r.session, r.topic_session, r.manager, r.epoch, r.head)
                == (profile, session_id, topic_session, manager, epoch, head)
                for r in self._pending.values()
            ):
                return False
            key = secrets.token_hex(16)
            call = unlock or payment
            ttl = _TTL
            if prepared:
                # 주문 기한을 넘겨 승인할 수 없게 한다.
                ttl = min(_TTL, int(prepared["expires"]) - int(time()))
                if ttl <= 0 or self._service.store.vault_claimed(prepared["order_key"]):
                    return False
            req = _Request(key, head, profile, session_id, topic_session, epoch, manager,
                           nonce, int(time()) + ttl, monotonic() + ttl, registry,
                           staff_turn.scope if staff_turn else None, unlock,
                           staff_turn.delivery_id if staff_turn else "", still_connected if call else None,
                           payment=payment, fields=prepared["fields"] if prepared else None,
                           order_key=prepared["order_key"] if prepared else None,
                           pending_id=new_id("pending") if payment else None, provider=provider)
            # 주제 세션을 확인하는 동안 기기가 폐기되면 접수를 알리지 않는다.
            if (not self._current(req) or devices.revision != registry
                    or (still_connected is not None and still_connected() is not True)):
                return False
            if call:
                # 새 요청 번호로 같은 원 호출을 재생해도 이전 대기·거절·실행을 되살리지 않는다.
                # 결제는 접수 키에 동작 종류(execute·fill)를 넣는다. 승인 때 다시 선점하지 않는다.
                original = (devices.server_id, profile, topic_session[0], req.delivery,
                            session_id, str(call.generation), call.call,
                            f"{req.action}:{payment.operation}" if payment else req.action)
                if not original[0] or devices.revision != registry:
                    return False
                identity_key = "".join(f"{len(s.encode())}:{s}" for s in original)
                if not self._service.store.vault_claim(identity_key):
                    return False
                # 같은 전달에서 호출 번호만 바꾼 중복 요청도 원 카드를 공유하지 않는다.
                # 거절 뒤 중복 호출이 재생되지 않도록 위의 원본 선점은 유지한다.
                if any(r.call and type(r.call) is type(call) and r.delivery == req.delivery and r.profile == profile
                       and r.session == session_id and r.topic_session == topic_session
                       and r.manager == manager and r.call.generation == call.generation
                       and r.epoch == epoch and r.head == head for r in self._pending.values()):
                    return False
            if payment:
                # 결제 결정 원본은 pending 한 행이다. 거래 내용은 넣지 않고 해시만 둔다.
                digest = hashlib.sha256(json.dumps(req.fields, sort_keys=True).encode()).hexdigest()
                vault = {"request": req.id, "operation": payment.operation, "item": digest,
                         "order": prepared["order_key_hash"]}
                topic = self._service.store.one("SELECT project_id FROM topics WHERE id=("
                                                "SELECT topic_id FROM topic_sessions WHERE id=?)", (topic_session[0],))
                topic_id = self._service.store.scalar("SELECT topic_id FROM topic_sessions WHERE id=?",
                                                      (topic_session[0],))
                if not topic or not topic_id:
                    return False
                self._service.store.run(
                    "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, "
                    "payload, state, created_at) VALUES (?, 'approval', ?, ?, ?, ?, NULL, ?, 'pending', ?)",
                    (req.pending_id, topic["project_id"], topic_id, req.delivery, profile,
                     json.dumps({"tool_name": "browser_vault", "pattern_key": "vault-payment", "command": "",
                                 "description": "결제 승인 요청 · 헤드 대화에서 결정", "offers": ["once", "deny"],
                                 "hejo_vault": vault}),
                     self._service.store.now_ts()))
            self._pending[key] = req
            if staff_turn:
                self._observed[profile] = staff_turn.scope, epoch
                if capture is not None:
                    capture(req)
        if req.pending_id:
            self._emit(req.pending_id, resolved=False)
        return True

    def _prepare_payment(self, profile, payment, nonce):
        """거래 원본은 직원 프로필의 주문 제공자만 정한다. 모델 인자는 쓰지 않는다."""
        from ..vault_devices import VaultDevices

        # 배타 입력을 보장하는 브라우저가 없으므로 카드 입력(fill)은 접수하지 않는다.
        if payment.operation != "execute" or self.payment_provider is None:
            return None, None
        try:
            provider = self.payment_provider(profile)
        except Exception:
            return None, None
        if provider is None or not self._settle_unknown(profile, provider):
            return None, None
        server = VaultDevices(self._service.store.path.parent).server_id
        if not server:
            return None, None
        prepared = self.payments.prepare_execute({"profile": profile}, provider, store=self._service.store,
                                                 server_id=server, nonce=nonce)
        return prepared, provider

    def _settle_unknown(self, profile, provider):
        """같은 직원의 결과 불명 결제가 남아 있으면 조회만 하고, 풀리지 않으면 새 결제를 받지 않는다."""
        store = self._service.store
        rows = store.all("SELECT id FROM vault_audit WHERE profile=? AND action=? AND state='unknown'",
                         (profile, PAYMENT))
        for row in rows:
            pending = store.one("SELECT payload FROM pending WHERE kind='approval' "
                                "AND json_extract(payload,'$.hejo_vault.request')=?", (row["id"],))
            vault = json.loads(pending["payload"]).get("hejo_vault") if pending else None
            key_hash = vault.get("order") if isinstance(vault, dict) else None
            if not isinstance(key_hash, str):
                return False
            state = self.payments.reconcile(key_hash, provider)
            if state == "unknown" or not store.vault_settle(row["id"], state):
                return False
        return True

    def wait_for_result(self, req, reference, active, generation_lock=None):
        from ..vault_devices import VaultDevices
        from .vault_wait import start_wait

        if (not isinstance(reference, str) or not re.fullmatch("[0-9a-f]{64}", reference)
                or (req.call and req.call.request != reference) or not active()):
            return
        with self._lock:
            if req.wait_started.is_set() or not req.live():
                return
            req.wait_started.set()

        store = self._service.store
        devices = VaultDevices(store.path.parent)

        def read():
            if not active() or not req.live():
                return False
            # 대기 중 직원 설치 파일과 DB를 반복해서 열지 않는다. 결정 원본은 아래에서 대조한다.
            if not req.settled.is_set():
                return None
            if devices.revision != req.registry:
                return False
            with store.txn():
                if not self._running(req.delivery, req.profile, req.topic_session[0]) or not self._current(req):
                    return False
                row = store.one("SELECT decision,state FROM vault_audit WHERE id=? AND profile=? AND action=?",
                                (req.id, req.profile, req.action))
            if not row or row["state"] == "running":
                return False
            if not active() or not req.live() or devices.revision != req.registry:
                return False
            return row["decision"], row["state"]

        start_wait(store.path.parent, req.profile, req.session, reference, req.deadline, read,
                   active, generation_lock)

    def _current(self, req):
        if req.call and (req.connected is None or req.connected() is not True):
            return False
        if req.call and not self._service.store.one(
            "SELECT 1 FROM deliveries d JOIN topic_sessions s ON d.topic_session=s.id "
            "WHERE d.id=? AND d.recipient_profile=? AND s.id=? AND d.topic_id=s.topic_id "
            "AND d.state IN ('running','done') AND d.steer_of IS NULL "
            "AND NOT EXISTS (SELECT 1 FROM deliveries newer WHERE newer.topic_session=s.id "
            "AND newer.seq>d.seq AND newer.steer_of IS NULL)",
            (req.delivery, req.profile, req.topic_session[0]),
        ):
            return False
        return ((req.staff_scope is None or self._allowed(req.profile, req.staff_scope))
                and self._identity(req.profile, req.session) == (req.head, req.topic_session, req.epoch)
                and req.live())

    def _item(self, req, server, device, cookie):
        def opaque(kind, value):
            return hmac.digest(self._key, (kind + value).encode(), "sha256").hex()

        # 가입 시점·주제 세션이 바뀌면 같은 직원의 같은 Hermes 세션도 구분한다.
        context = "".join(f"{len(part)}:{part}" for part in (req.profile, *req.topic_session))
        requester = opaque("staff:" + context, req.session)
        item = dict(server=server, device=device, session=opaque("login:", cookie), head=req.head,
                    profile=req.profile, requester=requester, action=req.action,
                    manager=req.manager, id=req.id, nonce=req.nonce, expires=req.expires)
        if req.call:
            item.update(topicRef=opaque("topic:", req.topic_session[0]), deliveryRef=opaque("delivery:", req.delivery),
                        generation=req.call.generation, sourceRef=opaque("call:" + req.call.request, req.call.call))
        if req.unlock:
            item.update(scope="profile", leaseSeconds=0)
        if req.payment:
            item.update(req.fields)
        return item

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
                or action not in ("approval.pending", "approval.decide", "approval.pending.v2", "approval.decide.v2")
                or not isinstance(params.get("device"), str) or not re.fullmatch("[0-9a-f]{64}", params["device"])):
            raise _invalid()
        device = params["device"]
        devices = VaultDevices(self._service.store.path.parent)
        v2 = action.endswith(".v2")
        if action in ("approval.pending", "approval.pending.v2"):
            empty = {"registered": False, "items": []}
            if v2:
                empty["results"] = []
            if params.keys() != {"device"}:
                raise _invalid()
            if not devices.registered(device):
                return empty
            if self._service.head is None or head != self._service.head.scope.head():
                raise _invalid()
            if v2:
                active = await self._service._profiles()
                if head not in active:
                    raise _invalid()
            else:
                await self._service._known_profile(head)
            server = devices.server_id
            if not server:
                raise _invalid()
            with self._lock:
                registry = devices.revision
                if not registry:
                    raise _invalid()
                self._prune(registry)
                requests = [req for req in self._pending.values() if bool(req.call) == v2]
            valid = [req for req in requests if req.head == head and (not v2 or req.profile in active) and self._current(req)]
            # 대기열을 다시 얻기 전 기기가 폐기되거나 주제가 다른 세션에
            # 연결될 수 있다. 같은 DB 시점에서 남아 있는 카드만 다시 확인한다.
            with self._lock, self._service.store.txn():
                if devices.server_id != server or not devices.registered(device) or devices.revision != registry:
                    return empty
                items = [self._item(req, server, device, cookie) for req in valid
                         if self._pending.get(req.id) is req and self._current(req)]
                result = {"registered": True, "items": items}
                staff = getattr(self._service, "vault_staff", None)
                scope = self._service.head.scope
                if head != scope.head():
                    raise _invalid()
                if v2:
                    members = self._service.store.all("SELECT DISTINCT profile FROM project_members")
                    profiles = {row["profile"] for row in members
                                if row["profile"] in active and row["profile"] != head and scope.is_managed(row["profile"])}
                    result["results"] = self._service.store.vault_results(profiles)
                elif staff is not None:
                    states = staff.status().copy()
                    for profile, state in states.items():
                        observed, epoch = self._observed.get(profile, (None, None))
                        if state == "installed" and observed is scope and epoch == scope.approval_epoch:
                            states[profile] = "observed"
                    result["staff"] = states
                if not devices.registered(device) or devices.revision != registry:
                    return empty
                return result

        fields = {"device", "id", "decision", "signature"}
        with self._lock:
            target = self._pending.get(params.get("id")) if isinstance(params.get("id"), str) else None
        if v2 and params.get("decision") == "approve" and not (target and target.payment):
            fields.add("password")
            if not isinstance(params.get("password"), str) or not params["password"].strip():
                raise _invalid()
        if (params.keys() != fields
                or not all(isinstance(v, str) for v in params.values())
                or params["decision"] not in ("approve", "deny")):
            raise _invalid()
        decision, signature = params["decision"], params["signature"]
        with self._lock:
            self._prune(devices.revision)
            req = self._pending.get(params["id"])
        if (not req or bool(req.call) != v2 or req is not target or not req.registry or head != req.head
                or not devices.registered(device)):
            raise _invalid()
        await self._service._known_profile(head)
        await self._service._known_profile(req.profile)

        cancelled = False
        consumption = Lock()

        def vault_guard(conn):
            # 송신 대기 중 바뀐 전달·관리 권한과 세션도 검사한다.
            if not self._current(req) or devices.revision != req.registry:
                return False
            with consumption:
                return (not cancelled and req.connected is not None
                        and req.connected(conn) is True and req.live())

        reserved = False

        def consume_and_execute():
            nonlocal reserved
            # 풀에서 기다리는 동안에도 폐기·세션 교체·만료가 일어날 수 있다.
            server = devices.server_id
            if not server:
                raise _invalid()
            item = self._item(req, server, device, cookie)
            signing = signing_data_v2 if v2 else signing_data
            if not devices.verify(device, signing(item, decision), signature) or not self._current(req):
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
                        if cancelled or self._pending.get(req.id) is not req:
                            raise _invalid()
                        if req.payment:
                            # 결정 원본 행을 대기에서 한 번만 닫는다. 직원 화면 거절이 먼저면 0행이다.
                            if not self._close_pending(req, "allow_once" if decision == "approve" else "deny", "user"):
                                raise _invalid()
                            if decision == "approve" and not self._service.store.vault_claim(req.order_key):
                                # 같은 거래가 이미 실행 선점됐다. 트랜잭션 전체를 되돌린다.
                                raise _invalid()
                        if decision == "deny":
                            result = self._record(req, "denied", "not_started")
                        elif req.payment:
                            result = self._record(req, "approved", "running")
                        else:
                            # 직접 관리와 헤드 승인이 겹치면 기다리거나 다른 실행의 결과를 공유하지 않는다.
                            reserved = self.changes.begin(req.profile, req.manager)
                            result = self._record(req, "approved", "running" if reserved else "failed")
                        del self._pending[req.id]
            if decision == "deny":
                return result if v2 else {"decision": decision, "locked": False}
            if req.payment:
                # 승인 커밋 뒤에만 주문을 다시 읽고 결속된 버튼을 한 번 누른다. 재시도하지 않는다.
                key_hash = hashlib.sha256(req.order_key.encode()).hexdigest()
                state = self.payments.execute(item, signature, req.provider, devices, source=item,
                                              now_fn=time, expected_hash=key_hash)
                return self._record(req, "approved", state)
            if not reserved:
                if not v2:
                    raise errors.hermes_error()
                return result
            if v2:
                # 비밀번호를 보내기 전에 원 연결에서 잠김을 확인한다.
                # 조회 중 요청이 만료되거나 권한이 바뀌어도 실행하지 않는다.
                try:
                    locked = self._unlocked(req, vault_guard) is False
                    ready = locked and self._current(req) and devices.revision == req.registry
                except Exception:
                    self._record(req, "approved", "failed")
                    raise
                with consumption:
                    ready = ready and not cancelled and req.live()
                if not ready:
                    return self._record(req, "approved", "failed")
            try:
                if v2:
                    state = self._unlock(req, params["password"], vault_guard)
                else:
                    locked = vault_gateway.execute(self._service.runner.pool, req.profile, "lock", {"name": req.manager})
                    state = "succeeded" if locked["locked"] else "failed"
            except Exception:
                self._record(req, "approved", "unknown")
                raise
            result = self._record(req, "approved", state)
            if v2:
                return result
            if state != "succeeded":
                raise errors.hermes_error()
            return {"decision": decision, "locked": True}

        def decide():
            # 호출자가 취소돼도 실행 스레드가 관리자 재조회와 감사 기록을 마칠 때까지 유지한다.
            try:
                return consume_and_execute()
            finally:
                if reserved:
                    self.changes.finish(req.profile, req.manager)

        try:
            return await asyncio.to_thread(decide)
        except asyncio.CancelledError:
            with consumption:
                cancelled = True
            raise

    def _unlock(self, req, password, vault_guard):
        # 해제 응답과 재조회 결과가 일치해야 후속 호출에도 성공을 전달한다.
        pool = self._service.runner.pool
        outcome = vault_gateway.execute(pool, req.profile, "unlock", {"name": req.manager, "password": password},
                                        vault_guard=vault_guard)
        if not outcome["unlocked"]:
            return "failed"
        unlocked = self._unlocked(req, vault_guard)
        if unlocked is None:
            return "unknown"
        return "succeeded" if unlocked else "failed"

    def _unlocked(self, req, vault_guard):
        sources = vault_gateway.execute(self._service.runner.pool, req.profile, "sources", {},
                                        vault_guard=vault_guard)
        for source in sources["sources"]:
            if source["name"] == req.manager and source["installed"] and source["enabled"]:
                return source["unlocked"]
        return None
