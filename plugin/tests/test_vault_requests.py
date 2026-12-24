"""임시 기기 서명과 HEJO 주제 세션으로 승인 경계를 확인한다."""

import asyncio
import base64
import hashlib
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from hejo_app import errors
from hejo_app.clock import SystemClock
from hejo_app.head import vault_requests
from hejo_app.head.memory_store import MemoryStore
from hejo_app.head.scope import Scope
from hejo_app.head.vault_request_tool import make_handler
from hejo_app.store import Store
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_staff_sync import VaultStaffSync
from hejo_app.vault_types import signing_data
from test_vault_staff_sync import team


@pytest.fixture
def env(hermes_home):
    directory = hermes_home / "hejo_app"
    store = Store(directory / "hejo.db", SystemClock())
    store.run("INSERT INTO projects(id,name,created_at,updated_at) VALUES ('p','test','','')")
    store.run("INSERT INTO project_members(project_id,profile,display_name,joined_at) VALUES ('p','staff','test','')")
    store.run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) VALUES ('t','p',1,'test','','')")
    store.run("INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at) "
              "VALUES ('s','t','staff','worker-session','')")
    key = ec.generate_private_key(ec.SECP256R1())
    raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    device = hashlib.sha256(raw).hexdigest()
    devices = VaultDevices(directory)
    devices.register(base64.b64encode(raw).decode(), device)
    scope = SimpleNamespace(head=Mock(return_value="chief"), is_managed=Mock(return_value=True), approval_epoch=0)
    pool = Mock()
    pool.call.return_value = {"locked": True}
    service = SimpleNamespace(store=store, head=SimpleNamespace(scope=scope), runner=SimpleNamespace(pool=pool),
                              _known_profile=AsyncMock(), _profiles=AsyncMock(return_value={"chief": None, "staff": None}))
    requests = vault_requests.VaultRequests(service)
    pending = dict(profile="chief", action="approval.pending", params=dict(device=device))
    yield SimpleNamespace(requests=requests, key=key, device=device, devices=devices, service=service,
                          pending=pending, scope=scope, pool=pool)
    store.close()


def _card(env):
    assert env.requests.create("staff", "worker-session", "bitwarden")
    item, = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    assert "login-cookie" not in str(item) and "worker-session" not in str(item)
    return item


def _signed(env, item, decision="approve"):
    signature = env.key.sign(signing_data(item, decision), ec.ECDSA(hashes.SHA256()))
    return dict(profile="chief", action="approval.decide", params=dict(
        device=env.device, id=item["id"], decision=decision, signature=base64.b64encode(signature).decode()))


def _reject(env, body, cookie="login-cookie"):
    with pytest.raises(errors.ApiError) as failure:
        asyncio.run(env.requests.handle(cookie, body))
    assert failure.value.status == 400 and failure.value.code == "invalid_request"


@pytest.fixture
def staff(env):
    env.service.store.run("INSERT INTO messages(id,topic_id,seq,author_kind,state,created_at) "
                          "VALUES ('m','t',1,'user','done','')")
    env.service.store.run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,"
                          "topic_session,state,created_at) VALUES ('d','m','t','p','staff','s','running','')")
    env.service.vault_staff = SimpleNamespace(
        allowed=Mock(return_value=True), status=lambda: {"staff": "installed", "other": "blocked"})
    return env.service.vault_staff


@pytest.mark.parametrize("decision", ["approve", "deny"])
def test_staff_turn_observed_only_after_receipt_and_decided_after_turn(env, staff, decision):
    def pending():
        return asyncio.run(env.requests.handle("login-cookie", env.pending))

    assert env.requests.staff_turn("staff", "worker-session", "other") is None
    accept = env.requests.staff_turn("staff", "worker-session", "d")
    assert pending()["staff"] == {"staff": "installed", "other": "blocked"}
    assert accept("bitwarden", lambda: True)
    env.service.store.run("UPDATE deliveries SET state='done'")
    response = pending()
    assert response["staff"] == {"staff": "observed", "other": "blocked"}
    item, = response["items"]
    signed = _signed(env, item, decision)
    assert asyncio.run(env.requests.handle("login-cookie", signed)) == {
        "decision": decision, "locked": decision == "approve"}
    _reject(env, signed)
    assert pending()["staff"]["staff"] == "observed"
    env.scope.approval_epoch += 1
    assert pending()["staff"]["staff"] == "installed"
    env.devices.revoke(env.device)
    assert pending() == {"registered": False, "items": []}
    assert env.pool.call.call_count == (1 if decision == "approve" else 0)


def test_new_staff_needs_fresh_delivery_after_request_service_restart(env, staff, team):
    service = env.service
    service._internal_profiles = set
    profiles = {"chief": SimpleNamespace(name="chief")}
    service._profiles.return_value = profiles
    service.vault_staff = VaultStaffSync(service, all_managed=True)
    asyncio.run(service.vault_staff.reconcile())
    assert service.vault_staff.status() == {}

    home = team.root / "profiles" / "staff"
    home.mkdir()
    (home / "config.yaml").write_text('{"toolsets":["terminal"]}')
    profiles["staff"] = SimpleNamespace(name="staff")
    asyncio.run(service.vault_staff.reconcile())

    def pending():
        return asyncio.run(env.requests.handle("login-cookie", env.pending))

    assert pending()["staff"] == {"staff": "installed"}
    assert env.requests.staff_turn("staff", "worker-session", "d")("bitwarden", lambda: True)
    assert pending()["staff"] == {"staff": "observed"}
    service.store.run("UPDATE deliveries SET state='done' WHERE id='d'")

    # 설치 파일과 등록 기기는 남아도 이전 실행의 전달 사실은 새 실행으로 넘기지 않는다.
    service.vault_staff = VaultStaffSync(service, all_managed=True)
    env.requests = vault_requests.VaultRequests(service)
    asyncio.run(service.vault_staff.reconcile())
    assert team.writes == ["staff"]
    assert pending() == {"registered": True, "items": [], "staff": {"staff": "installed"}}
    assert env.requests.staff_turn("staff", "worker-session", "d") is None
    service.store.run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,"
                      "topic_session,state,created_at) VALUES ('fresh','m','t','p','staff','s','running','')")
    assert env.requests.staff_turn("staff", "worker-session", "fresh")("bitwarden", lambda: True)
    assert pending()["staff"] == {"staff": "observed"}
    env.pool.call.assert_not_called()


@pytest.mark.parametrize("change", ["finished", "steer", "scope", "binding", "disabled", "disconnect", "registry"])
def test_staff_turn_rechecks_submission_before_receipt(env, staff, change):
    turn = env.requests.staff_turn
    accept = turn("staff", "worker-session", "d")
    if change == "finished":
        env.service.store.run("UPDATE deliveries SET state='done'")
    elif change == "steer":
        env.service.store.run("UPDATE deliveries SET steer_of='other'")
    elif change == "scope":
        env.scope.approval_epoch += 1
    elif change == "binding":
        env.service.store.run("UPDATE topic_sessions SET hermes_session_id='other'")
        env.service.store.run("UPDATE topic_sessions SET hermes_session_id='worker-session'")
    elif change == "disabled":
        staff.allowed.return_value = False
    elif change == "registry":
        key = ec.generate_private_key(ec.SECP256R1())
        raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        env.devices.register(base64.b64encode(raw).decode(), hashlib.sha256(raw).hexdigest())
    assert not accept("bitwarden", lambda: change != "disconnect")
    if change in ("finished", "steer", "disabled"):
        assert turn("staff", "worker-session", "d") is None
    assert asyncio.run(env.requests.handle("login-cookie", env.pending)) == {
        "registered": True, "items": [], "staff": staff.status()}
    env.pool.call.assert_not_called()


def test_staff_permission_rechecked_at_decision_only_for_independent_tool(env, staff):
    accept = env.requests.staff_turn("staff", "worker-session", "d")
    assert accept("onepassword", lambda: True)
    item, = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    staff.allowed.return_value = False
    _reject(env, _signed(env, item))
    env.pool.call.assert_not_called()
    direct = _card(env)
    assert asyncio.run(env.requests.handle("login-cookie", _signed(env, direct)))["locked"]
    env.pool.call.assert_called_once()


def test_tool_identity_and_fixed_response(env):
    ctx = SimpleNamespace(profile_name="staff")
    home = Mock(return_value="staff")
    handler = make_handler(ctx, home, env.requests.create)
    args = {"manager": "onepassword"}
    assert handler(args, session_id="other") == '{"ok":false}'
    assert handler(dict(args, profile="staff"), session_id="worker-session") == '{"ok":false}'
    assert handler({"manager": "local"}, session_id="worker-session") == '{"ok":false}'
    ctx.profile_name = "other"
    assert handler(args, session_id="worker-session") == '{"ok":false}'
    ctx.profile_name = "staff"
    home.return_value = "other"
    assert handler(args, session_id="worker-session") == '{"ok":false}'
    home.return_value = "staff"
    assert handler(args, session_id="worker-session") == '{"ok":true}'
    item, = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    assert item["manager"] == "onepassword"
    env.pool.call.assert_not_called()


def test_repeated_tool_preserves_first_card(env):
    from concurrent.futures import ThreadPoolExecutor

    def request(_):
        return env.requests.create("staff", "worker-session", "bitwarden")

    with ThreadPoolExecutor(max_workers=4) as pool:
        assert sum(pool.map(request, range(8))) == 1
    first, = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    assert not request(None)
    assert asyncio.run(env.requests.handle("login-cookie", env.pending))["items"] == [first]
    assert env.requests.create("staff", "worker-session", "onepassword")
    env.scope.approval_epoch += 1
    assert request(None)
    current, = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    assert current["id"] != first["id"]
    _reject(env, _signed(env, first))
    env.pool.call.assert_not_called()


def test_request_cannot_switch_identity_during_handoff(env):
    original = env.requests._identity("staff", "worker-session")
    env.scope.approval_epoch += 1
    assert not env.requests.create("staff", "worker-session", "bitwarden", expected_identity=original)
    assert not asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    env.pool.call.assert_not_called()


@pytest.mark.parametrize("change", ["management", "head"])
def test_restored_scope_cannot_restore_an_old_signature(env, change):
    scope = Scope(MemoryStore(env.service.store), external=Mock())
    env.service.head.scope = scope
    scope.assign("chief", "")
    signed = _signed(env, _card(env))
    if change == "management":
        scope.set_managed("staff", False)
        scope.set_managed("staff", True)
    else:
        scope.assign("other", "")
        scope.assign("chief", "")
    _reject(env, signed)
    env.pool.call.assert_not_called()
    assert env.requests.create("staff", "worker-session", "bitwarden")


def test_builtin_rejoin_same_timestamp_and_other_member_isolation(env):
    from hejo_app import builtin_space

    store = env.service.store
    old = _card(env)
    store.run("INSERT INTO project_members(project_id,profile,display_name,joined_at) "
              "VALUES ('p','peer','test','')")
    store.run("DELETE FROM project_members WHERE profile='peer'")
    assert asyncio.run(env.requests.handle("login-cookie", env.pending))["items"] == [old]
    assert builtin_space.follow(store, "p", "", None)
    assert builtin_space.follow(store, "p", "staff", {"display_name": "test", "role": None})
    store.run("UPDATE project_members SET joined_at=''")
    _reject(env, _signed(env, old))
    assert _card(env)["requester"] != old["requester"]
    env.pool.call.assert_not_called()


def test_rejoining_project_cannot_restore_an_old_signature_or_receipt(env):
    original = env.requests._identity("staff", "worker-session")
    old = _card(env)
    env.service.store.run("DELETE FROM project_members")
    env.service.store.run("INSERT INTO project_members(project_id,profile,display_name,joined_at) "
                          "VALUES ('p','staff','test','later')")
    assert not env.requests.create("staff", "worker-session", "onepassword", expected_identity=original)
    _reject(env, _signed(env, old))
    fresh = _card(env)
    assert fresh["requester"] != old["requester"]
    env.pool.call.assert_not_called()


@pytest.mark.parametrize("change", ["archive", "session"])
def test_restoring_topic_does_not_restore_old_receipt_or_signature(env, change):
    original = env.requests._identity("staff", "worker-session")
    old = _card(env)
    decision = _signed(env, old)
    store = env.service.store
    if change == "archive":
        store.run("UPDATE topics SET archived=1")
        store.run("UPDATE topics SET archived=0")
    else:
        store.run("UPDATE topic_sessions SET hermes_session_id='next'")
        store.run("UPDATE topic_sessions SET hermes_session_id='worker-session'")
    assert not env.requests.create("staff", "worker-session", "onepassword", expected_identity=original)
    assert asyncio.run(env.requests.handle("login-cookie", env.pending))["items"] == []
    _reject(env, decision)
    assert _card(env)["requester"] != old["requester"]
    env.pool.call.assert_not_called()


def test_inherited_runtime_cannot_accept_or_consume_in_another_process(env, monkeypatch):
    import os

    decision = _signed(env, _card(env))
    monkeypatch.setattr(os, "getpid", Mock(return_value=os.getpid() + 1))
    assert not env.requests.create("staff", "worker-session", "onepassword")
    _reject(env, decision)
    env.pool.call.assert_not_called()


def test_ambiguous_topic_cannot_request_or_execute(env):
    body = _signed(env, _card(env))
    env.service.store.run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) "
                          "VALUES ('t2','p',2,'other','','')")
    env.service.store.run("INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at) "
                          "VALUES ('s2','t2','staff','worker-session','')")
    assert not env.requests.create("staff", "worker-session", "onepassword")
    assert asyncio.run(env.requests.handle("login-cookie", env.pending))["items"] == []
    _reject(env, body)
    env.pool.call.assert_not_called()


def test_topic_replaced_during_receipt_never_creates_a_card(env, monkeypatch):
    revision = VaultDevices.active_revision.fget

    def replace_session(devices):
        env.service.store.run("UPDATE topic_sessions SET hermes_session_id='other'")
        return revision(devices)

    monkeypatch.setattr(VaultDevices, "active_revision", property(replace_session))
    assert not env.requests.create("staff", "worker-session", "bitwarden")
    env.service.store.run("UPDATE topic_sessions SET hermes_session_id='worker-session'")
    assert not asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    env.pool.call.assert_not_called()


def test_revoke_during_final_staff_check_rejects_tool_receipt(env, monkeypatch):
    current = env.requests._current

    def revoke(req):
        valid = current(req)
        env.devices.revoke(env.device)
        return valid

    monkeypatch.setattr(env.requests, "_current", revoke)
    handler = make_handler(SimpleNamespace(profile_name="staff"), lambda: "staff", env.requests.create)
    assert handler({"manager": "bitwarden"}, session_id="worker-session") == '{"ok":false}'
    env.pool.call.assert_not_called()


def test_same_session_name_in_two_profiles_does_not_share_requester(env):
    first = _card(env)
    env.service.store.run("INSERT INTO project_members(project_id,profile,display_name,joined_at) "
                          "VALUES ('p','other','test','')")
    env.service.store.run("INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at) "
                          "VALUES ('s2','t','other','worker-session','')")
    assert env.requests.create("other", "worker-session", "bitwarden")
    cards = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    second, = [card for card in cards if card["profile"] == "other"]
    assert first["requester"] != second["requester"]
    _reject(env, _signed(env, dict(second, requester=first["requester"])))
    env.pool.call.assert_not_called()


def test_pending_drops_consumed_card_during_lookup(env, monkeypatch):
    _card(env)
    current = env.requests._current

    def consume(req):
        valid = current(req)
        with env.requests._lock:
            env.requests._pending.pop(req.id)
        return valid

    monkeypatch.setattr(env.requests, "_current", consume)
    assert asyncio.run(env.requests.handle("login-cookie", env.pending))["items"] == []


@pytest.mark.parametrize("change", ["rebind", "revoke"])
def test_pending_rechecks_identity_after_waiting_for_queue(env, monkeypatch, change):
    from contextlib import nullcontext
    body = _signed(env, _card(env))

    class QueueLock(nullcontext):
        acquired = 0

        def __enter__(self):
            self.acquired += 1
            if self.acquired == 2:
                if change == "rebind":
                    env.service.store.run("UPDATE topic_sessions SET hermes_session_id='other'")
                    env.service.store.run("UPDATE topic_sessions SET hermes_session_id='worker-session'")
                else:
                    env.devices.revoke(env.device)

    with monkeypatch.context() as patch:
        patch.setattr(env.requests, "_lock", QueueLock())
        assert asyncio.run(env.requests.handle("login-cookie", env.pending)) == {
            "registered": change != "revoke", "items": []}
    _reject(env, body)
    env.pool.call.assert_not_called()


def test_concurrent_single_use(env):
    body = _signed(env, _card(env))

    async def race():
        return await asyncio.gather(*(env.requests.handle("login-cookie", body) for _ in range(8)),
                                    return_exceptions=True)

    results = asyncio.run(race())
    assert results.count({"decision": "approve", "locked": True}) == 1
    assert sum(isinstance(r, errors.ApiError) and r.status == 400 for r in results) == 7
    env.pool.call.assert_called_once()
    assert env.pool.call.call_args.args == ("staff", "vault.lock", {"name": "bitwarden"})


def test_deny_and_forgery(env):
    item = _card(env)
    body = _signed(env, item, "deny")
    _reject(env, body, "changed-cookie")
    _reject(env, dict(body, ticket="unrelated"))
    _reject(env, dict(body, params=dict(body["params"], decision="approve")))
    _reject(env, _signed(env, dict(item, manager="onepassword")))
    assert asyncio.run(env.requests.handle("login-cookie", body)) == {"decision": "deny", "locked": False}
    _reject(env, _signed(env, item))
    env.pool.call.assert_not_called()


@pytest.mark.parametrize("change", ["restart", "head", "managed", "epoch", "archive", "session", "revoke", "expiry"])
def test_invalidated_request(env, monkeypatch, change):
    item = _card(env)
    body = _signed(env, item)
    if change == "restart":
        env.requests = vault_requests.VaultRequests(env.service)
    elif change == "head":
        env.scope.head.return_value = "other"
    elif change == "managed":
        env.scope.is_managed.return_value = False
    elif change == "epoch":
        env.scope.approval_epoch += 1
    elif change == "archive":
        env.service.store.run("UPDATE topics SET archived=1")
    elif change == "session":
        env.service.store.run("UPDATE topic_sessions SET hermes_session_id='changed'")
    elif change == "revoke":
        env.devices.revoke(env.device)
        assert asyncio.run(env.requests.handle("login-cookie", env.pending)) == {"registered": False, "items": []}
    elif change == "expiry":
        async def expire_in_queue(fn):
            monkeypatch.setattr(vault_requests, "time", lambda: item["expires"])
            return fn()
        monkeypatch.setattr(asyncio, "to_thread", expire_in_queue)
    _reject(env, body)
    env.pool.call.assert_not_called()


def test_cancel_during_final_identity_check_preserves_card(env, monkeypatch):
    from threading import Event
    body = _signed(env, _card(env))
    current = env.requests._current
    checking, release = Event(), Event()

    def pause(req):
        valid = current(req)
        if env.requests._lock.locked():
            checking.set()
            release.wait(3)
        return valid

    async def attempt():
        task = asyncio.create_task(env.requests.handle("login-cookie", body))
        try:
            assert await asyncio.to_thread(checking.wait, 3)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        finally:
            release.set()

    with monkeypatch.context() as patch:
        patch.setattr(env.requests, "_current", pause)
        asyncio.run(attempt())
    env.pool.call.assert_not_called()
    assert asyncio.run(env.requests.handle("login-cookie", body))["locked"]


def test_cancelled_attempt_preserves_card(env, monkeypatch):
    body = _signed(env, _card(env))

    async def cancel(fn):
        raise asyncio.CancelledError()

    with monkeypatch.context() as patch:
        patch.setattr(asyncio, "to_thread", cancel)
        with pytest.raises(asyncio.CancelledError):
            asyncio.run(env.requests.handle("login-cookie", body))
    env.pool.call.assert_not_called()
    assert asyncio.run(env.requests.handle("login-cookie", body))["locked"]


@pytest.mark.parametrize("pending", [True, False])
def test_revoke_while_checking_scope(env, monkeypatch, pending):
    body = _signed(env, _card(env))
    current = env.requests._current

    def revoke(req):
        valid = current(req)
        env.devices.revoke(env.device)
        return valid

    monkeypatch.setattr(env.requests, "_current", revoke)
    if pending:
        assert asyncio.run(env.requests.handle("login-cookie", env.pending)) == {"registered": False, "items": []}
    else:
        _reject(env, body)
    env.pool.call.assert_not_called()


def test_archive_during_registry_lock_wait_blocks_consumption(env, monkeypatch):
    from contextlib import contextmanager
    original = VaultDevices.registration
    body = _signed(env, _card(env))

    @contextmanager
    def archive(devices, server, device):
        env.service.store.run("UPDATE topics SET archived=1")
        with original(devices, server, device) as active:
            yield active

    monkeypatch.setattr(VaultDevices, "registration", archive)
    _reject(env, body)
    env.pool.call.assert_not_called()


def test_topic_deleted_after_signature_check_does_not_execute(env, monkeypatch):
    from hejo_app.topic_delete import commit_delete

    body = _signed(env, _card(env))
    verify = VaultDevices.verify
    store = env.service.store
    env.service.vault_requests = env.requests
    env.service.clear_topic_offers = Mock()

    def delete(topic):
        store.run("DELETE FROM topics WHERE id = ?", (topic,))
        return []

    env.service.delete_topic_in_transaction = delete

    def delete_after_check(*args):
        assert verify(*args)
        commit_delete(env.service, topic_id="t")
        return True

    monkeypatch.setattr(VaultDevices, "verify", delete_after_check)
    _reject(env, body)
    assert not store.one("SELECT id FROM topics WHERE id = 't'")
    assert not env.requests._pending
    env.pool.call.assert_not_called()


def test_topic_restored_while_waiting_to_consume_invalidates_signature(env, monkeypatch):
    from contextlib import nullcontext
    body = _signed(env, _card(env))

    class QueueLock(nullcontext):
        acquired = 0
        def __enter__(self):
            self.acquired += 1
            if self.acquired == 2:
                env.service.store.run("UPDATE topics SET archived=1")
                env.service.store.run("UPDATE topics SET archived=0")

    guard = QueueLock()
    monkeypatch.setattr(env.requests, "_lock", guard)
    _reject(env, body)
    assert guard.acquired == 2
    env.pool.call.assert_not_called()


def test_no_pending_acceptance_after_last_device_revoked(env):
    env.devices.revoke(env.device)
    assert not env.requests.create("staff", "worker-session", "bitwarden")
    env.pool.call.assert_not_called()


def test_replacement_invalidates_old_cards_and_requires_new_request(env):
    original = _card(env)
    old = _signed(env, original)
    key = ec.generate_private_key(ec.SECP256R1())
    raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    device = hashlib.sha256(raw).hexdigest()
    env.devices.replace(env.device, base64.b64encode(raw).decode(), device)
    env.key, env.device = key, device
    env.pending["params"]["device"] = device
    assert asyncio.run(env.requests.handle("login-cookie", env.pending)) == {"registered": True, "items": []}
    _reject(env, old)
    _reject(env, _signed(env, dict(original, device=device)))
    env.pool.call.assert_not_called()
    fresh = _card(env)
    assert fresh["id"] != original["id"]
    assert asyncio.run(env.requests.handle("login-cookie", _signed(env, fresh)))["locked"]
    env.pool.call.assert_called_once()


def test_unknown_result_consumes_once(env):
    body = _signed(env, _card(env))
    env.pool.call.side_effect = TimeoutError("private detail")
    with pytest.raises(errors.ApiError) as failure:
        asyncio.run(env.requests.handle("login-cookie", body))
    assert failure.value.status == 502 and failure.value.__context__ is None
    _reject(env, body)
    env.pool.call.assert_called_once()


# -- 결제 화면 사진과 인증 화면의 분리(통합 인증 설계 4.6, AC-UA-10·27·28) ------------------------------------------
SCREEN = b"\xff\xd8\xffsynthetic-payment-screen\xff\xd9"
CDP = "http://127.0.0.1:9"


class _Docs:
    """auth_watch.open_documents 대역."""

    def __init__(self, documents=frozenset()):
        self.documents = documents

    async def __call__(self, cdp_url):
        return self.documents


@pytest.fixture
def screens(env, monkeypatch, payment_delegation):
    """위임 dlg_1(직원 staff → 원래 헤드 주제 t)의 결제 후 화면 저장 경로. 화면 캡처만 대역이다."""
    from hejo_app.head import browser_cdp
    from hejo_app.head.secure_input import SecureInputs

    payment_delegation(env.service.store, "dlg_1", "t", "t")
    link = SimpleNamespace(id="dlg_1", target_profile="staff", origin_topic_id="t")
    env.service.head = SimpleNamespace(scope=env.scope, mem=SimpleNamespace(delegation_by_target=lambda d: link))
    docs = _Docs()
    store = env.service.secure_inputs = SecureInputs(open_documents=docs)
    state = SimpleNamespace(store=store, docs=docs, document=(CDP, "P1", "L1"), captures=0, during=None)

    async def capture(profile):
        assert profile == "staff"
        state.captures += 1
        if state.during is not None:
            state.during()
        return None if state.document is None else (SCREEN, state.document)

    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: CDP)
    monkeypatch.setattr(browser_cdp, "capture_profile_document", capture, raising=False)

    def save():
        async def run():
            response = asyncio.get_running_loop().create_future()
            response.set_result(True)
            return await env.requests._save_payment_screen("d", [response])
        return asyncio.run(run())

    def saved():
        db = env.service.store
        files = list((db.path.parent / "attachments").glob("*"))
        return (db.scalar("SELECT COUNT(*) FROM attachments"), db.scalar("SELECT COUNT(*) FROM payment_screens"),
                len(files))

    state.save, state.saved = save, saved
    return state


def _secure_card(store, document, *, close=True, session="s"):
    from hejo_app.head.browser_cdp import Focus

    focus = Focus(CDP, document[1], "ws://127.0.0.1:9/devtools/page/x", "https://example.com", 7)
    card = store.create(profile="chief", session=session, topic_id="t", mode="text", label="인증", focus=focus,
                        live=lambda: True, document=document)
    if close:
        store.cancel(card.id)
    return card


def test_payment_screen_saved_when_no_auth_document_is_shot(env, screens):
    attachment = screens.save()
    assert attachment and screens.saved() == (1, 1, 1)
    row = env.service.store.one("SELECT attachment_id FROM payment_screens")
    assert row["attachment_id"] == attachment


def test_restart_marks_block_payment_screen_until_the_tab_moves(env, screens):
    """AC-UA-27: 새 프로세스의 첫 목록에 있던 문서는 사진을 저장하지 않고, 그 탭이 이동한 뒤에는 저장한다."""
    screens.docs.documents = None  # 열린 문서 목록을 읽지 못하는 동안은 찍지도 않는다
    assert screens.save() is None and screens.captures == 0
    screens.docs.documents = frozenset({("P1", "L1")})
    assert screens.save() is None and screens.captures == 1 and screens.saved() == (0, 0, 0)
    screens.docs.documents = frozenset({("P1", "L2")})
    screens.document = (CDP, "P1", "L2")
    assert screens.save() and screens.saved() == (1, 1, 1)


@pytest.mark.parametrize("case", ["closed_card", "waiting_card", "other_tab"])
def test_payment_screen_skips_auth_document(env, screens, case):
    """AC-UA-10: 카드가 떴던 문서는 카드가 닫혀도 저장하지 않는다. 대기 중이면 찍지 않는다. 다른 탭은 저장한다."""
    assert screens.store._generation == 0
    asyncio.run(screens.store.screen_ticket(CDP))  # 시작 표식(빈 목록)
    screens.docs.documents = frozenset({("P1", "L1"), ("P2", "L1")})  # 그 뒤 두 탭이 열려 있다
    _secure_card(screens.store, (CDP, "P2" if case == "other_tab" else "P1", "L1"), close=case != "waiting_card")
    result = screens.save()
    if case == "other_tab":
        assert result and screens.saved() == (1, 1, 1)
    else:
        assert result is None and screens.saved() == (0, 0, 0)
        assert screens.captures == int(case == "closed_card")


@pytest.mark.parametrize("case", ["issued", "issued_and_closed", "navigated", "other_browser"])
def test_payment_screen_discarded_when_auth_starts_during_capture(env, screens, case):
    """AC-UA-28: 캡처 도중 카드가 발급되거나(곧바로 닫혀도) 찍던 문서가 바뀌면 첨부가 없다."""
    if case in ("issued", "issued_and_closed"):
        screens.during = lambda: _secure_card(screens.store, (CDP, "P9", "L9"), close=case == "issued_and_closed")
    elif case == "navigated":
        screens.document = None  # 스크린샷 전후 문서가 다르면 캡처 함수가 그림을 주지 않는다
    else:
        screens.document = ("http://127.0.0.1:8", "P1", "L1")
    assert screens.save() is None and screens.saved() == (0, 0, 0) and screens.captures == 1


@pytest.mark.parametrize("spelling", ["http://localhost:9", "http://localhost:9/", "HTTP://127.0.0.1:9/",
                                      "http://[::1]:9", "ws://127.0.0.1:9/devtools/browser/x"])
def test_payment_screen_blocked_for_same_browser_spelled_differently(env, screens, spelling):
    """F9: 헤드 프로필과 직원 프로필이 같은 브라우저를 다른 철자로 가리켜도 카드가 떴던 문서는 저장하지 않는다."""
    asyncio.run(screens.store.screen_ticket(spelling))
    screens.docs.documents = frozenset({("P1", "L1")})
    _secure_card(screens.store, (spelling, "P1", "L1"))
    assert screens.save() is None and screens.saved() == (0, 0, 0) and screens.captures == 1


def test_browser_key_merges_loopback_spellings():
    from hejo_app.head.secure_input import browser_key

    same = {browser_key(u) for u in ("http://127.0.0.1:9", "http://localhost:9/", "ws://[::1]:9/x", "HTTP://LOCALHOST:9")}
    assert same == {"loopback:9"}
    assert browser_key("http://127.0.0.1:8") != "loopback:9"
    assert browser_key("http://example.com:9") is None and browser_key(None) is None


@pytest.mark.parametrize("close", [False, True])
def test_payment_screen_deleted_when_card_issued_while_saving(env, screens, monkeypatch, close):
    """AC-UA-28: 저장(다른 스레드)하는 사이 카드가 발급되면 방금 만든 첨부·위임 연결·파일을 지운다."""
    from hejo_app import attachments

    original = attachments.save

    def save(*args, **kwargs):
        saved = original(*args, **kwargs)
        _secure_card(screens.store, (CDP, "P9", "L9"), close=close)
        return saved

    monkeypatch.setattr(attachments, "save", save)
    assert screens.save() is None
    assert screens.saved() == (0, 0, 0)


# -- 위임의 결과 사진(계약 1.9.1절 **결과 사진**) ------------------------------------------------------------------
PHOTO = b"\xff\xd8\xffsynthetic-result-photo\xff\xd9"


class _Photos:
    """ResultPhotos 대역. `checks`는 확인 함수가 차례로 돌려줄 값이고, None이면 찍을 탭이 확정되지 않은 것이다."""

    def __init__(self):
        self.asked, self.profiles, self.checks = {"d"}, [], [True, True]

    def requested(self, delivery_id):
        found = delivery_id in self.asked
        self.asked.discard(delivery_id)
        return found

    async def capture_only_tab(self, profile):
        self.profiles.append(profile)
        return None if self.checks is None else (PHOTO, lambda: self.checks.pop(0))


@pytest.fixture
def result(env, staff, screens):
    """브라우저를 쓴 위임 전달 d가 결과 사진을 부탁받은 상태. `finish`는 엔진처럼 작업을 받은 뒤에 전달을 닫는다."""
    photos = env.service.result_photos = _Photos()
    store = env.service.store
    store.run("UPDATE deliveries SET browser_used=1")

    def finish(state="done", *, paid=None):
        async def run():
            if paid is not None:
                response = asyncio.get_running_loop().create_future()
                response.set_result(paid)
                env.requests._payment_responses["d"] = [response]
            job = env.requests.payment_finished("d")
            store.run("UPDATE deliveries SET state=?", (state,))
            return None if job is None else await job
        return asyncio.run(run())

    def files():
        return [path.read_bytes() for path in (store.path.parent / "attachments").glob("*")]

    return SimpleNamespace(photos=photos, screens=screens, finish=finish, files=files)


def test_result_photo_saved_for_done_delegation(env, result):
    saved = result.finish()
    assert saved and result.photos.profiles == ["staff"] and result.files() == [PHOTO]
    row = env.service.store.one("SELECT p.delegation_id, a.id, a.topic_id, a.mime, a.kind FROM payment_screens p "
                                "JOIN attachments a ON a.id=p.attachment_id")
    assert dict(row) == dict(delegation_id="dlg_1", id=saved, topic_id="t", mime="image/jpeg", kind="image")
    assert env.requests.payment_finished("d") is None  # 요청은 한 번만 쓴다


@pytest.mark.parametrize("case", ["not_asked", "failed", "no_browser", "no_delegation", "no_tab", "capture_error"])
def test_result_photo_not_taken(env, result, case, monkeypatch):
    if case == "not_asked":
        result.photos.asked.clear()
    elif case == "no_browser":
        env.service.store.run("UPDATE deliveries SET browser_used=0")
    elif case == "no_delegation":
        env.service.head.mem.delegation_by_target = lambda d: None
    elif case == "no_tab":
        result.photos.checks = None
    elif case == "capture_error":
        monkeypatch.setattr(result.photos, "capture_only_tab", AsyncMock(side_effect=RuntimeError("private detail")))
    assert result.finish("failed" if case == "failed" else "done") is None
    assert result.screens.saved() == (0, 0, 0)
    assert result.photos.profiles == (["staff"] if case == "no_tab" else [])
    assert result.photos.asked == set()  # 찍지 않아도 요청은 지워진다


@pytest.mark.parametrize("checks, saves", [([False], 0), ([True, False], 1)])
def test_result_photo_dropped_when_check_fails(result, checks, saves, monkeypatch):
    from hejo_app import attachments

    save = Mock(side_effect=attachments.save)
    monkeypatch.setattr(attachments, "save", save)
    result.photos.checks = checks
    assert result.finish() is None and result.screens.saved() == (0, 0, 0)
    assert result.photos.checks == [] and save.call_count == saves


def test_payment_screen_comes_before_result_photo(result):
    assert result.finish(paid=True)
    assert result.files() == [SCREEN] and result.photos.profiles == [] and result.photos.asked == set()


@pytest.mark.parametrize("case", ["not_sent", "no_capture", "error"])
def test_result_photo_taken_when_payment_screen_is_missing(env, result, case, monkeypatch):
    if case == "no_capture":
        result.screens.document = None
    elif case == "error":
        monkeypatch.setattr(env.requests, "_save_payment_screen", AsyncMock(side_effect=OSError("private detail")))
    assert result.finish(paid=case != "not_sent")
    assert result.files() == [PHOTO] and result.screens.saved() == (1, 1, 1)


def test_lock_only_v1_but_results_visible_to_managing_head(env):
    v2 = dict(env.pending, action="approval.pending.v2")
    item = _card(env)
    assert asyncio.run(env.requests.handle("login-cookie", v2)) == {"registered": True, "items": [], "results": []}
    body = _signed(env, item, "deny")
    _reject(env, dict(body, action="approval.decide.v2"))
    assert asyncio.run(env.requests.handle("login-cookie", body)) == {"decision": "deny", "locked": False}
    row, = asyncio.run(env.requests.handle("login-cookie", v2))["results"]
    assert row == dict(id=item["id"], action="lock", profile="staff", decision="denied", state="not_started", at=row["at"])
    env.pool.call.assert_not_called()
