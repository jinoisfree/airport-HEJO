"""관리 직원의 금고 요청과 헤드의 카드 입력 확인을 메모리에 보관하고 기기 서명 한 건을 소비한다."""

import asyncio
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
from dataclasses import dataclass, field, replace
from collections.abc import Callable
from threading import Event, Lock
from time import monotonic, time
from typing import Protocol

from .. import errors, vault_gateway
from ..runner import HermesUnavailable, SessionRef
from ..vault_types import signing_data, signing_data_v2
from .vault_relay import UnlockCall
from .vault_request_tool import MANAGERS, UNLOCK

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
    settled: Event = field(default_factory=Event, compare=False, repr=False)
    wait_started: Event = field(default_factory=Event, compare=False, repr=False)

    @property
    def call(self):
        return self.unlock

    @property
    def action(self):
        return UNLOCK if self.unlock else "lock"

    def live(self):
        return time() < self.expires and monotonic() < self.deadline


CONSENT = "vault.consent"
# Hermes browser_vault._confirm_payment_fill의 확인 문구. 다른 형식은 헤드 카드로 올리지 않는다.
_CONSENT_COMMAND = re.compile(r"Fill payment card '(?P<label>[^'\n]{1,200})' on (?P<origin>https://[^\s/]+)")
_SCREEN_MAX = 512 * 1024
# 사용자 결정(2026-12-19): 카드 입력 허용 카드는 1시간 동안 결정할 수 있다.
_CONSENT_TTL = 3600


@dataclass(frozen=True)
class _Consent:
    """Hermes 카드 입력 확인 한 건. 결정 원본은 pending 행이고 화면은 메모리에만 둔다."""

    id: str
    pending_id: str
    head: str
    epoch: int
    ref: SessionRef
    request_id: str
    topic_id: str
    delivery: str
    origin: str
    label: str
    screen_digest: str
    nonce: str
    expires: int
    deadline: float
    registry: str
    screen: bytes | None = field(default=None, compare=False, repr=False)
    captured_at: int = 0

    @property
    def profile(self):
        return self.ref.profile

    def live(self):
        return time() < self.expires and monotonic() < self.deadline


def payment_screen_name(delegation_id: str) -> str:
    """위임에 붙는 화면(결제 후 화면·결과 사진) 첨부의 표시 이름."""
    return f"vault-screen-{delegation_id}.jpg"


class VaultRequests:
    def __init__(self, service):
        self._service = service
        self._owner_pid = os.getpid()
        self._pending: dict[str, _Request] = {}
        self.changes = vault_gateway.ManagerChanges()
        self._observed: dict[str, tuple[object, int]] = {}
        self._lock = Lock()
        self._key = secrets.token_bytes(32)
        self._consents: dict[str, _Consent] = {}
        self._payment_responses: dict[str, list[asyncio.Future[bool]]] = {}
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
            # 이전 판이 만든 HEJO 결제 결정 행은 더 쓰지 않는다.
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

    def blocks_desktop(self):
        with self._lock:
            return (any(req.live() for req in self._pending.values())
                    or any(req.live() for req in self._consents.values())
                    or bool(self._payment_responses))

    def _prune(self, registry):
        for key, req in list(self._pending.items()):
            if not req.live() or req.registry != registry:
                self._record(req, "expired", "not_started")
                del self._pending[key]
        for key, consent in list(self._consents.items()):
            # 만료된 카드는 헤드에서 내린다. Hermes 확인은 직원 화면 거절이나 Hermes 제한 시간으로 닫힌다.
            if not consent.live() or consent.registry != registry or not self._pending_open(consent.pending_id):
                del self._consents[key]
                if consent.registry == registry and self._pending_open(consent.pending_id):
                    self._service.store.vault_record(consent.id, consent.profile, CONSENT, "expired", "not_started")

    def _pending_open(self, pending_id):
        return self._service.store.one("SELECT 1 FROM pending WHERE id=? AND state='pending'", (pending_id,)) is not None

    def _emit(self, pending_id, *, resolved):
        try:
            if resolved:
                self._service.engine.emit_resolved(pending_id)
            else:
                self._service.bus.emit("approval.requested", {"pending": self._service.views.pending_by_id(pending_id)})
        except Exception:
            pass  # 알림 실패가 결정 원본을 바꾸지 않는다.

    def staff_denied(self, pending_id):
        """직원 화면에서 같은 카드 입력 확인을 거절한 뒤 호출된다. 헤드 카드를 거절로 마감한다."""
        with self._lock:
            for key, consent in list(self._consents.items()):
                if consent.pending_id == pending_id:
                    del self._consents[key]
                    self._service.store.vault_record(consent.id, consent.profile, CONSENT, "denied", "not_started")

    async def consent_from_hermes(self, pending_id: str, ref: SessionRef, request_id: str,
                                  topic_id: str, delivery_id: str, command: str) -> bool:
        """화면을 기다리는 사이에 헤드나 원래 요청이 바뀌면 카드를 만들지 않는다."""
        from ..vault_devices import VaultDevices
        from ..vault_types import _https_origin
        from .result_photo import capture_origin

        match = _CONSENT_COMMAND.fullmatch(command.strip()) if isinstance(command, str) else None
        if (match is None or not _https_origin(match["origin"]) or not match["label"].strip()
                or not match["label"].isprintable() or os.getpid() != self._owner_pid or self._service.head is None):
            return False
        scope = self._service.head.scope
        devices = VaultDevices(self._service.store.path.parent)
        registry = devices.active_revision
        if not registry:
            return False
        with self._service.store.txn():
            consent = _Consent(secrets.token_hex(32), pending_id, scope.head(), scope.approval_epoch, ref,
                               request_id, topic_id, delivery_id, match["origin"], match["label"].strip(),
                               "none", secrets.token_hex(32), int(time()) + _CONSENT_TTL,
                               monotonic() + _CONSENT_TTL, registry)
        active = await self._service._profiles()
        if not self._consent_current(consent, active):
            return False
        try:
            # 결제 사이트의 탭이 하나로 확정되지 않으면 다른 탭으로 대신하지 않고 화면 없이 카드를 만든다.
            screen = await capture_origin(ref.profile, consent.origin)
        except Exception:
            screen = None
        if screen is not None and (not isinstance(screen, bytes) or not 0 < len(screen) <= _SCREEN_MAX):
            screen = None
        digest = hashlib.sha256(screen).hexdigest() if screen else "none"
        consent = replace(consent, screen=screen, screen_digest=digest, captured_at=int(time()))
        active = await self._service._profiles()
        with self._lock, self._service.store.txn():
            if devices.revision != registry or not self._consent_current(consent, active):
                return False
            self._prune(registry)
            if len(self._consents) >= _MAX_PENDING or any(c.pending_id == pending_id for c in self._consents.values()):
                return False
            self._consents[consent.id] = consent
        return True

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

        def accept(manager: str | UnlockCall, still_connected: _LiveConnection, *,
                   capture=None) -> bool:
            unlock = manager if isinstance(manager, UnlockCall) else None
            call = unlock
            if call:
                if call.session != stored_session_id or not 0 < call.generation < 2**53:
                    return False
                manager = call.manager
            return callable(still_connected) and self.create(
                profile, stored_session_id, manager, expected_identity=identity,
                still_connected=still_connected, staff_turn=turn, unlock=unlock, capture=capture)

        return accept

    def invalidate_sessions(self, topic_session_ids: set[str]) -> None:
        """주제 삭제 커밋 뒤에만 호출한다. 소비 시점의 신원 검사는 별도로 유지한다."""
        with self._lock:
            self._pending = {key: req for key, req in self._pending.items()
                             if req.topic_session[0] not in topic_session_ids}

    def create(self, profile: str, session_id: str, manager: str, *,
               expected_identity: tuple[str, tuple[str, str, str, str], int] | None = None,
               still_connected: _LiveConnection | None = None,
               staff_turn: _StaffTurn | None = None, unlock: UnlockCall | None = None,
               capture=None) -> bool:
        if unlock and not staff_turn:
            return False
        if manager not in MANAGERS or not all(isinstance(s, str) and s.strip() for s in (profile, session_id)):
            return False
        identity = self._identity(profile, session_id)
        if not identity or (expected_identity is not None and identity != expected_identity):
            return False
        if not staff_turn:  # 후속 차례는 금고를 요청하지 못한다(계약 6절 **후속 답**)
            turn = self._service.store.executing_turn_of(profile, session_id)
            if turn is not None and turn.follow_up_of is not None:
                return False
        head, topic_session, epoch = identity
        nonce = secrets.token_hex(32)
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
            if not unlock and any(
                not r.call and (r.profile, r.session, r.topic_session, r.manager, r.epoch, r.head)
                == (profile, session_id, topic_session, manager, epoch, head)
                for r in self._pending.values()
            ):
                return False
            key = secrets.token_hex(16)
            call = unlock
            req = _Request(key, head, profile, session_id, topic_session, epoch, manager,
                           nonce, int(time()) + _TTL, monotonic() + _TTL, registry,
                           staff_turn.scope if staff_turn else None, unlock,
                           staff_turn.delivery_id if staff_turn else "", still_connected if call else None)
            # 주제 세션을 확인하는 동안 기기가 폐기되면 접수를 알리지 않는다.
            if (not self._current(req) or devices.revision != registry
                    or (still_connected is not None and still_connected() is not True)):
                return False
            if call:
                # 새 요청 번호로 같은 원 호출을 재생해도 이전 대기·거절·실행을 되살리지 않는다.
                original = (devices.server_id, profile, topic_session[0], req.delivery,
                            session_id, str(call.generation), call.call, req.action)
                if not original[0] or devices.revision != registry:
                    return False
                identity_key = "".join(f"{len(s.encode())}:{s}" for s in original)
                if not self._service.store.vault_claim(identity_key):
                    return False
                # 같은 전달에서 호출 번호만 바꾼 중복 요청도 원 카드를 공유하지 않는다.
                # 거절 뒤 중복 호출이 재생되지 않도록 위의 원본 선점은 유지한다.
                if any(r.call and r.delivery == req.delivery and r.profile == profile
                       and r.session == session_id and r.topic_session == topic_session
                       and r.manager == manager and r.call.generation == call.generation
                       and r.epoch == epoch and r.head == head for r in self._pending.values()):
                    return False
            self._pending[key] = req
            if staff_turn:
                self._observed[profile] = staff_turn.scope, epoch
                if capture is not None:
                    capture(req)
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
            "AND newer.seq>d.seq AND newer.steer_of IS NULL AND newer.follow_up_of IS NULL)",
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
        return item

    def _consent_item(self, consent, server, device, cookie):
        """서명 필드만 담는다. 화면은 _consent_view가 따로 붙인다."""
        def opaque(kind, value):
            return hmac.digest(self._key, (kind + value).encode(), "sha256").hex()

        return dict(server=server, device=device, session=opaque("login:", cookie), head=consent.head,
                    profile=consent.profile, requester=opaque("consent-staff:", consent.profile),
                    topicRef=opaque("topic:", consent.topic_id), deliveryRef=opaque("delivery:", consent.delivery),
                    generation=1, sourceRef=opaque("consent:", consent.pending_id), action=CONSENT,
                    manager="local", id=consent.id, origin=consent.origin, label=consent.label,
                    screenDigest=consent.screen_digest, nonce=consent.nonce, expires=consent.expires)

    def _consent_current(self, consent, active):
        scope = self._service.head.scope if self._service.head is not None else None
        if (scope is None or not consent.head or consent.head not in active or consent.profile not in active
                or scope.head() != consent.head or scope.approval_epoch != consent.epoch
                or not scope.is_managed(consent.profile)):
            return False
        return self._service.store.one(
            "SELECT 1 FROM pending p JOIN deliveries d ON d.id=p.delivery_id AND d.project_id=p.project_id "
            "AND d.topic_id=p.topic_id AND d.recipient_profile=p.profile "
            "JOIN topic_sessions s ON s.id=d.topic_session AND s.profile=p.profile AND s.topic_id=p.topic_id "
            "WHERE p.id=? AND p.kind='approval' AND p.state='pending' AND d.state='running' "
            "AND json_extract(p.payload,'$.pattern_key')='vault-payment' "
            "AND p.profile=? AND p.topic_id=? AND p.delivery_id=? AND p.hermes_request_id=? AND s.hermes_session_id=?",
            (consent.pending_id, consent.profile, consent.topic_id, consent.delivery, consent.request_id,
             consent.ref.hermes_session_id),
        ) is not None and consent.live()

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
                consents = list(self._consents.values()) if v2 else []
            valid = [req for req in requests if req.head == head and (not v2 or req.profile in active) and self._current(req)]
            # 대기열을 다시 얻기 전 기기가 폐기되거나 주제가 다른 세션에
            # 연결될 수 있다. 같은 DB 시점에서 남아 있는 카드만 다시 확인한다.
            with self._lock, self._service.store.txn():
                if devices.server_id != server or not devices.registered(device) or devices.revision != registry:
                    return empty
                items = [self._item(req, server, device, cookie) for req in valid
                         if self._pending.get(req.id) is req and self._current(req)]
                for consent in consents:
                    if (consent.head == head and self._consents.get(consent.id) is consent
                            and self._consent_current(consent, active)):
                        view = self._consent_item(consent, server, device, cookie)
                        view["screen"] = ({"mime": "image/jpeg", "data": base64.b64encode(consent.screen).decode()}
                                          if consent.screen else None)
                        view["capturedAt"] = consent.captured_at
                        items.append(view)
                result = {"registered": True, "items": items}
                staff = getattr(self._service, "vault_staff", None)
                scope = self._service.head.scope
                if head != scope.head():
                    raise _invalid()
                if v2:
                    members = self._service.store.all("SELECT DISTINCT profile FROM project_members")
                    profiles = {row["profile"] for row in members
                                if row["profile"] in active and row["profile"] != head and scope.is_managed(row["profile"])}
                    result["results"] = self._service.store.vault_results(profiles, head=head)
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
            consent = self._consents.get(params.get("id")) if v2 and isinstance(params.get("id"), str) else None
        if consent is not None:
            return await self._decide_consent(consent, head, params, cookie, devices)
        if v2 and params.get("decision") == "approve":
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
                        if decision == "deny":
                            result = self._record(req, "denied", "not_started")
                        else:
                            # 직접 관리와 헤드 승인이 겹치면 기다리거나 다른 실행의 결과를 공유하지 않는다.
                            reserved = self.changes.begin(req.profile, req.manager)
                            result = self._record(req, "approved", "running" if reserved else "failed")
                        del self._pending[req.id]
            if decision == "deny":
                return result if v2 else {"decision": decision, "locked": False}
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

    async def _decide_consent(self, consent, head, params, cookie, devices):
        """기기 서명 한 건으로 Hermes 카드 입력 확인에 한 번만 답한다. 화면은 서명 대상이 아니다."""
        if (params.keys() != {"device", "id", "decision", "signature"}
                or not all(isinstance(v, str) for v in params.values())
                or params["decision"] not in ("approve", "deny") or head != consent.head
                or not devices.registered(params["device"])):
            raise _invalid()
        profiles = await self._service._profiles()
        decision, device = params["decision"], params["device"]
        store = self._service.store
        server = devices.server_id
        if not server:
            raise _invalid()
        item = self._consent_item(consent, server, device, cookie)
        if (not consent.live() or devices.revision != consent.registry
                or not devices.verify(device, signing_data_v2(item, decision), params["signature"])):
            raise _invalid()
        choice = "allow_once" if decision == "approve" else "deny"
        with devices.registration(server, device) as active:
            if not active or devices.revision != consent.registry:
                raise _invalid()
            with self._lock, store.txn():
                if self._consents.get(consent.id) is not consent or not self._consent_current(consent, profiles):
                    raise _invalid()
                # 결정 원본은 pending 행이다. 직원 화면 거절이 먼저면 0행이므로 실행하지 않는다.
                claimed = store.run(
                    "UPDATE pending SET state='resolved', resolution=?, resolved_by='user', resolved_at=? "
                    "WHERE id=? AND state='pending'",
                    (json.dumps({"choice": choice}), store.now_ts(), consent.pending_id)).rowcount == 1
                if not claimed:
                    raise _invalid()
                del self._consents[consent.id]
                if decision == "deny":
                    result = store.vault_record(consent.id, consent.profile, CONSENT, "denied", "not_started")
                else:
                    result = store.vault_record(consent.id, consent.profile, CONSENT, "approved", "running")
        self._emit(consent.pending_id, resolved=True)
        # Hermes 응답을 보내는 스레드가 돌아오기 전에 직원 전달이 끝날 수 있다.
        response = None
        if decision == "approve" and consent.profile != consent.head:
            response = asyncio.get_running_loop().create_future()
            self._payment_responses.setdefault(consent.delivery, []).append(response)
        sent = False
        try:
            await self._service._hermes(self._service.runner.respond_approval, consent.ref, consent.request_id,
                                        "once" if decision == "approve" else "deny")
            sent = True
        except Exception:
            if decision == "deny":
                return result
            return store.vault_record(consent.id, consent.profile, CONSENT, "approved", "failed")
        finally:
            if response is not None:
                response.set_result(sent)
                if not sent and consent.delivery in self._payment_responses:
                    pending = self._payment_responses[consent.delivery]
                    pending.remove(response)
                    if not pending:
                        del self._payment_responses[consent.delivery]
        if decision == "deny":
            return result
        return store.vault_record(consent.id, consent.profile, CONSENT, "approved", "succeeded")

    def payment_finished(self, delivery_id: str):
        """카드 입력을 허용했거나 결과 사진을 부탁받은 전달이 끝났으면 화면 저장 작업(코루틴)을, 아니면 None을 돌려준다.

        엔진의 `_finish`가 전달을 닫기 전에 부른다. `_finish`는 중간에 기다리지 않으므로 이 작업은 끝난 상태가 저장된 뒤에 돈다."""
        responses = self._payment_responses.pop(delivery_id, None)
        photos = getattr(self._service, "result_photos", None)
        requested = photos is not None and photos.requested(delivery_id)
        return self._save_finished_screen(delivery_id, responses, requested) if responses or requested else None

    async def _save_finished_screen(self, delivery_id: str, responses: list[asyncio.Future[bool]] | None,
                                    requested: bool) -> str | None:
        """위임당 한 장: 결제 후 화면이 먼저고, 남기지 못했으면 부탁받은 결과 사진을 찍는다. 실패는 기록하지 않는다."""
        saved = None
        if responses:
            try:
                saved = await self._save_payment_screen(delivery_id, responses)
            except Exception:
                pass
        if saved is None and requested:
            try:
                saved = await self._save_result_photo(delivery_id)
            except Exception:
                pass
        return saved

    async def _save_result_photo(self, delivery_id: str) -> str | None:
        """정상 완료됐고 브라우저를 쓴 위임 전달의 결과 사진을 결제 후 화면과 같은 자리에 저장한다(계약 1.9.1절 **결과 사진**)."""
        delegation = self._service.head.mem.delegation_by_target(delivery_id)
        if delegation is None or self._service.store.one(
                "SELECT 1 FROM deliveries WHERE id=? AND state='done' AND browser_used=1", (delivery_id,)) is None:
            return None
        shot = await self._service.result_photos.capture_only_tab(delegation.target_profile)
        if shot is None:
            return None
        photo, allowed = shot
        if not allowed():
            return None
        saved = await asyncio.to_thread(self._save_screen, delegation, photo)
        if not allowed():
            await asyncio.to_thread(self._drop_screen, saved["id"])
            return None
        return saved["id"]

    async def _save_payment_screen(self, delivery_id: str, responses: list[asyncio.Future[bool]]) -> str | None:
        """위임의 원래 헤드 주제에 화면을 저장하고 해당 위임에 첨부 ID를 연결한다.

        인증 화면과 저장 사진의 분리(설계 4.6): 찍기 전에 발급 세대 표를 받고, 찍힌 문서와 함께 그림을 받아, 저장 직전에
        `screen_allowed`를 확인한다. 저장은 다른 스레드에서 기다리므로 저장 뒤 세대·대기 카드를 다시 보고 달라졌으면 지운다."""
        from . import browser_cdp
        from .secure_input import browser_key

        for response in responses:
            if await asyncio.shield(response):
                break
        else:
            return None
        head = self._service.head
        delegation = head.mem.delegation_by_target(delivery_id) if head is not None else None
        screens = getattr(self._service, "secure_inputs", None)
        if delegation is None or screens is None:
            return None
        try:
            url = await asyncio.to_thread(browser_cdp.cdp_url_for, delegation.target_profile)
            ticket = await screens.screen_ticket(url) if url else None
            if ticket is None:
                return None
            shot = await browser_cdp.capture_profile_document(delegation.target_profile)
        except Exception:
            shot = None
        if not (isinstance(shot, tuple) and len(shot) == 2):
            return None
        screen, document = shot
        if (not isinstance(screen, (bytes, bytearray)) or not screen or len(screen) > _SCREEN_MAX
                or not isinstance(document, tuple) or not document
                or browser_key(document[0]) is None or browser_key(document[0]) != browser_key(url)
                or not screens.screen_allowed(ticket, document)):
            return None
        saved = await asyncio.to_thread(self._save_screen, delegation, bytes(screen))
        if not screens.screen_allowed(ticket, document):
            # 저장하는 사이 카드가 발급됐다(곧바로 닫혔어도). 방금 만든 첨부를 남기지 않는다.
            await asyncio.to_thread(self._drop_screen, saved["id"])
            return None
        return saved["id"]

    def _save_screen(self, delegation, screen: bytes) -> dict:
        from .. import attachments

        return attachments.save(self._service.store, delegation.origin_topic_id, payment_screen_name(delegation.id),
                                "image/jpeg", screen, "image", payment_delegation_id=delegation.id)

    def _drop_screen(self, attachment_id: str) -> None:
        """저장 뒤 보호 조건이 어긋난 결제 후 화면·결과 사진 첨부를 행·위임 연결·파일까지 지운다."""
        from .. import attachments

        store = self._service.store
        with store.txn():
            store.run("DELETE FROM payment_screens WHERE attachment_id=?", (attachment_id,))
            store.run("DELETE FROM attachments WHERE id=?", (attachment_id,))
        attachments.remove_files(store, [attachment_id])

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
