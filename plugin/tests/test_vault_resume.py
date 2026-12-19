"""원래 호출의 승인과 관리자 실행만 허용하고, 확인하지 못한 업무 재개는 막는다."""

import asyncio
import base64
from contextlib import closing
from unittest.mock import ANY, AsyncMock, Mock, call

import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

from hejo_app import errors
from hejo_app.head import vault_requests
from hejo_app.head.vault_relay import VaultRelay
from hejo_app.store import Store
from hejo_app.vault_service import VaultService
from hejo_app.vault_types import signing_data_v2
from test_vault_devices import _key
from test_vault_requests import env, staff, _card, _reject, _signed


def _locked(**changes):
    return dict(dict(name="bitwarden", installed=True, enabled=True, unlocked=False), **changes)


def _accept(env, request="a", session="worker-session", connected=lambda conn=None: True, delivery="d"):
    turn = VaultRelay().begin(session, "epoch", 0, {"admission_id": "receipt"})
    context = dict(session_id=session, replay_epoch="epoch", admission_id="receipt", execution_generation=3)
    tool = dict(name="hejo_vault_request", tool_id="original-call",
                args={"manager": "bitwarden", "action": "vault.unlock"})
    assert turn.accept(dict(context, type="message.start", seq=1, payload={})) is None
    assert turn.accept(dict(context, type="tool.start", seq=2, payload=tool)) is None
    result = dict(ok=False, request=request * 64)
    evidence = turn.accept(dict(context, type="tool.complete", seq=3,
                                payload=dict(tool, is_error=False, result=result)))
    return env.requests.staff_turn("staff", "worker-session", delivery)(evidence, connected)


def _pending(env):
    return asyncio.run(env.requests.handle("login-cookie", dict(env.pending, action="approval.pending.v2")))


def _decide(env, item, decision="approve"):
    signature = env.key.sign(signing_data_v2(item, decision), ec.ECDSA(hashes.SHA256()))
    params = dict(id=item["id"], decision=decision, device=env.device,
                  signature=base64.b64encode(signature).decode())
    if decision == "approve":
        params["password"] = "protected-marker"
    return dict(profile="chief", action="approval.decide.v2", params=params)


@pytest.mark.parametrize("decision,state", [("approve", "succeeded"), ("approve", "failed"), ("deny", "not_started")])
def test_one_verified_outcome_without_synthetic_turn(env, staff, decision, state):
    assert not _accept(env, session="another")
    assert _accept(env)
    assert not _accept(env, "b")
    assert not asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    item, = _pending(env)["items"]
    assert (item["generation"], item["scope"], item["leaseSeconds"]) == (3, "profile", 0)
    assert "original-call" not in str(item) and "worker-session" not in str(item)
    _reject(env, _decide(env, dict(item, generation=4)))
    body = _decide(env, item, decision)
    _reject(env, body, "another-login")
    _reject(env, dict(body, action="approval.decide"))
    bad = dict(body["params"], password="marker")
    if decision == "approve":
        del bad["password"]
    _reject(env, dict(body, params=bad))
    env.service.runner.run_turn = Mock()
    env.service.store.run("UPDATE deliveries SET state='done'")
    env.pool.call.side_effect = [
        dict(sources=[_locked()]),
        dict(name="bitwarden", unlocked=True),
        dict(sources=[dict(name="bitwarden", installed=True, enabled=True, unlocked=state == "succeeded")]),
    ]

    async def race():
        return await asyncio.gather(*(env.requests.handle("login-cookie", body) for _ in range(2)),
                                    return_exceptions=True)

    outcomes = asyncio.run(race())
    failure, = [v for v in outcomes if isinstance(v, errors.ApiError)]
    assert failure.status == 400
    result, = [v for v in outcomes if isinstance(v, dict)]
    assert result == dict(id=item["id"], profile="staff", action="vault.unlock",
                          decision="approved" if decision == "approve" else "denied",
                          state=state, at=result["at"])
    assert _pending(env) == {"registered": True, "items": [], "results": [result]}
    assert env.pool.call.call_args_list == ([] if decision == "deny" else [
        call("staff", "vault.sources", {}, timeout=45, vault_guard=ANY),
        call("staff", "vault.unlock", {"name": "bitwarden", "password": "protected-marker"}, timeout=45, vault_guard=ANY),
        call("staff", "vault.sources", {}, timeout=45, vault_guard=ANY),
    ])
    if decision == "approve":
        guards = [c.kwargs["vault_guard"] for c in env.pool.call.call_args_list]
        assert guards[0] is guards[1] is guards[2] and callable(guards[0])
    env.service.runner.run_turn.assert_not_called()
    env.scope.is_managed.return_value = False
    assert _pending(env)["results"] == []

    # 연결과 요청 큐를 모두 교체해 메모리에 남은 응답을 읽지 않는다.
    original = env.service.store
    original.close()
    with closing(Store(original.path, original.clock)) as reopened:
        env.service.store = reopened
        env.requests = vault_requests.VaultRequests(env.service)
        row, = reopened.all("SELECT * FROM vault_audit")
        assert dict(row) == result
        assert _pending(env)["results"] == []
        env.scope.is_managed.return_value = True
        assert _pending(env) == {"registered": True, "items": [], "results": [result]}
        _reject(env, body)
        assert env.pool.call.call_count == (0 if decision == "deny" else 3)


def _two_unlocks(env, profile="staff", manager="bitwarden"):
    from hejo_app.head.vault_relay import UnlockCall

    assert _accept(env)
    first, = _pending(env)["items"]
    run = env.service.store.run
    if profile != "staff":
        env.service._profiles.return_value[profile] = None
        run("INSERT INTO project_members(project_id,profile,display_name,joined_at) VALUES ('p',?,'other','')",
            (profile,))
    run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) VALUES ('t2','p',2,'test','','')")
    run("INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at) "
        "VALUES ('s2','t2',?,'second-session','')", (profile,))
    run("INSERT INTO messages(id,topic_id,seq,author_kind,state,created_at) VALUES ('m2','t2',1,'user','done','')")
    run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,topic_session,state,created_at) "
        "VALUES ('d2','m2','t2','p',?,'s2','running','')", (profile,))
    accept = env.requests.staff_turn(profile, "second-session", "d2")
    assert accept(UnlockCall(manager, "second-session", 1, "other-call", "b" * 64), lambda conn=None: True)
    second, = [item for item in _pending(env)["items"] if item["id"] != first["id"]]
    return first, second


@pytest.mark.parametrize("pause_at", ["vault.sources", "vault.unlock", "postflight"])
def test_same_manager_unlock_across_two_sessions_runs_once(env, staff, pause_at):
    from threading import Event

    first, second = _two_unlocks(env)
    bodies = [_decide(env, item) for item in (first, second)]
    entered, release = Event(), Event()
    unlocked = False

    def rpc(profile, method, params, **kwargs):
        nonlocal unlocked
        # 첫 조회가 본 잠김 상태는 다른 세션이 그 사이 해제해도 변하지 않는다.
        observed = unlocked
        stage = "postflight" if observed and method == "vault.sources" else method
        if stage == pause_at and not entered.is_set():
            entered.set()
            assert release.wait(8)
        if method == "vault.sources":
            return dict(sources=[_locked(unlocked=observed)])
        assert method == "vault.unlock" and params["name"] == "bitwarden"
        unlocked = True
        return dict(name="bitwarden", unlocked=True)

    async def race():
        task = asyncio.create_task(env.requests.handle("login-cookie", bodies[0]))
        try:
            assert await asyncio.to_thread(entered.wait, 3)
            other = await asyncio.wait_for(env.requests.handle("login-cookie", bodies[1]), 3)
        finally:
            release.set()
        return await task, other

    env.pool.call.side_effect = rpc
    results = asyncio.run(race())
    assert [(r["id"], r["decision"], r["state"]) for r in results] == [
        (first["id"], "approved", "succeeded"), (second["id"], "approved", "failed")]
    for body in bodies:
        _reject(env, body)
    pending = _pending(env)
    assert not pending["items"] and len(pending["results"]) == 2
    assert all(result in pending["results"] for result in results)
    assert [c.args[1] for c in env.pool.call.call_args_list] == ["vault.sources", "vault.unlock", "vault.sources"]


@pytest.mark.parametrize("action", ["lock", "unlock", "source.set"])
@pytest.mark.parametrize("direct_first", [True, False])
@pytest.mark.parametrize("head_action", ["lock", "unlock"])
def test_direct_change_and_head_approval_share_one_manager(env, staff, action, direct_first, head_action):
    from threading import Event

    env.service.vault_requests = env.requests
    vault = VaultService()
    if head_action == "lock":
        item = _card(env)
        body = _signed(env, item)
    else:
        assert _accept(env)
        item, = _pending(env)["items"]
        body = _decide(env, item)
    params = {"name": "bitwarden"}
    if action == "unlock":
        params["password"] = "direct-marker"
    if action == "source.set":
        params["enabled"] = False
    prepare = dict(profile="staff", action="prepare", params={"action": action})
    ticket = asyncio.run(vault.handle(env.service, "direct-cookie", prepare))
    direct = dict(profile="staff", action=action, params=params, **ticket)
    entered, release = Event(), Event()
    unlocked = False

    def rpc(profile, method, fields, **kwargs):
        nonlocal unlocked
        if not entered.is_set():
            entered.set()
            assert release.wait(8)
        if method == "vault.sources":
            return dict(sources=[_locked(unlocked=unlocked)])
        if method == "vault.lock":
            return {"locked": True}
        if method == "vault.source.set":
            return {"name": "bitwarden", "enabled": False}
        assert method == "vault.unlock"
        unlocked = True
        return {"name": "bitwarden", "unlocked": True}

    async def race():
        def change():
            return vault.handle(env.service, "direct-cookie", direct)

        def approve():
            return env.requests.handle("login-cookie", body)

        first = asyncio.create_task(change() if direct_first else approve())
        try:
            assert await asyncio.to_thread(entered.wait, 3)
            if direct_first and head_action == "unlock":
                result = await asyncio.wait_for(approve(), 3)
                assert result["state"] == "failed"
            else:
                with pytest.raises(errors.ApiError) as failure:
                    await asyncio.wait_for(approve() if direct_first else change(), 3)
                assert (failure.value.status, failure.value.code) == (502, "hermes_error")
            assert env.pool.call.call_count == 1
        finally:
            release.set()
        response = await first
        if not direct_first:
            if head_action == "lock":
                assert response == {"decision": "approve", "locked": True}
            else:
                assert response["state"] == "succeeded"

    env.pool.call.side_effect = rpc
    asyncio.run(race())
    result, = _pending(env)["results"]
    assert result["id"] == item["id"] and result["decision"] == "approved"
    assert result["state"] == ("failed" if direct_first else "succeeded")
    _reject(env, body)
    with pytest.raises(errors.ApiError) as reused:
        asyncio.run(vault.handle(env.service, "direct-cookie", direct))
    assert (reused.value.status, reused.value.code) == (400, "invalid_request")
    assert _pending(env) == {"registered": True, "items": [], "results": [result]}
    expected = ["vault.lock"] if head_action == "lock" else ["vault.sources", "vault.unlock", "vault.sources"]
    if direct_first:
        expected = ["vault." + action]
    assert [c.args[1] for c in env.pool.call.call_args_list] == expected


@pytest.mark.parametrize("profile,manager", [("other", "bitwarden"), ("staff", "onepassword")])
def test_independent_unlocks_can_overlap(env, staff, profile, manager):
    from threading import Barrier

    bodies = [_decide(env, item) for item in _two_unlocks(env, profile, manager)]
    both = Barrier(2)
    opened = set()

    def rpc(owner, method, params, **kwargs):
        if method == "vault.sources":
            return dict(sources=[_locked(name=m, unlocked=(owner, m) in opened)
                                 for m in ("bitwarden", "onepassword")])
        assert method == "vault.unlock"
        both.wait(timeout=3)
        opened.add((owner, params["name"]))
        return dict(name=params["name"], unlocked=True)

    async def race():
        return await asyncio.gather(*(env.requests.handle("login-cookie", b) for b in bodies))

    env.pool.call.side_effect = rpc
    assert [r["state"] for r in asyncio.run(race())] == ["succeeded", "succeeded"]
    assert opened == {("staff", "bitwarden"), (profile, manager)}


@pytest.mark.parametrize("manager,other", [("onepassword", "bitwarden"), ("bitwarden", "onepassword")])
@pytest.mark.parametrize("failure", ["authentication", "expired_after_unlock"])
def test_manager_recovery_requires_fresh_approval(env, staff, manager, other, failure):
    from hejo_app.head.vault_relay import UnlockCall

    def issue(delivery, ref):
        accept = env.requests.staff_turn("staff", "worker-session", delivery)
        assert accept(UnlockCall(manager, "worker-session", 3, "unlock", ref * 64), lambda conn=None: True)
        item, = _pending(env)["items"]
        assert (item["manager"], item["scope"]) == (manager, "profile")
        return item

    def sources(opened):
        # 다른 관리자는 계속 열려 있어도 이번 요청을 성공으로 판정할 근거가 아니다.
        return dict(sources=[_locked(name=other, unlocked=True), _locked(name=manager, unlocked=opened)])

    failed = issue("d", "a")
    previous = _decide(env, failed)
    expired = failure == "expired_after_unlock"
    responses = [sources(False), dict(name=manager, unlocked=expired)]
    if expired:
        responses.append(sources(False))
    env.pool.call.side_effect = responses
    result = asyncio.run(env.requests.handle("login-cookie", previous))
    assert (result["decision"], result["state"]) == ("approved", "failed")
    assert not _pending(env)["items"]
    assert env.pool.call.call_count == (3 if expired else 2)

    env.service.store.run("UPDATE deliveries SET state='done' WHERE id='d'")
    env.service.store.run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,"
                          "topic_session,state,created_at) VALUES ('d2','m','t','p','staff','s','running','')")
    fresh = issue("d2", "b")
    assert fresh["id"] != failed["id"]
    _reject(env, previous)
    assert _pending(env)["items"] == [fresh]
    env.pool.call.side_effect = [sources(False), dict(name=manager, unlocked=True), sources(True)]
    recovered = asyncio.run(env.requests.handle("login-cookie", _decide(env, fresh)))
    assert recovered["state"] == "succeeded"
    assert {r["id"]: r["state"] for r in _pending(env)["results"]} == {
        failed["id"]: "failed", fresh["id"]: "succeeded"}
    assert [(c.args[0], c.args[2]["name"]) for c in env.pool.call.call_args_list
            if c.args[1] == "vault.unlock"] == [("staff", manager)] * 2


def test_fresh_approval_rechecks_manager_after_lost_response(env, staff):
    first, second = _two_unlocks(env)
    env.pool.call.side_effect = [dict(sources=[_locked()]), TimeoutError(), dict(sources=[_locked(unlocked=True)])]
    with pytest.raises(errors.ApiError):
        asyncio.run(env.requests.handle("login-cookie", _decide(env, first)))
    result = asyncio.run(env.requests.handle("login-cookie", _decide(env, second)))
    assert result["state"] == "failed"
    assert [c.args[1] for c in env.pool.call.call_args_list] == ["vault.sources", "vault.unlock", "vault.sources"]
    assert {r["id"]: r["state"] for r in _pending(env)["results"]} == {
        first["id"]: "unknown", second["id"]: "failed"}


def test_cancelled_caller_cannot_release_running_preflight(env, staff):
    from threading import Event

    first, second = [_decide(env, item) for item in _two_unlocks(env)]
    checking, release = Event(), Event()

    def pause(*args, **kwargs):
        checking.set()
        assert release.wait(8)
        return dict(sources=[_locked()])

    async def race():
        task = asyncio.create_task(env.requests.handle("login-cookie", first))
        try:
            assert await asyncio.to_thread(checking.wait, 3)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            result = await asyncio.wait_for(env.requests.handle("login-cookie", second), 3)
            assert result["state"] == "failed"
        finally:
            release.set()

    env.pool.call.side_effect = pause
    asyncio.run(race())
    env.pool.call.assert_called_once_with("staff", "vault.sources", {}, timeout=45, vault_guard=ANY)
    assert [r["state"] for r in _pending(env)["results"]] == ["failed", "failed"]


@pytest.mark.parametrize("cause", ["expiry", "loss", "restart", "replacement", "revoked", "failed"])
def test_no_reexecution_or_stale_decision(env, staff, cause, monkeypatch):
    assert _accept(env)
    item, = _pending(env)["items"]
    body = _decide(env, item)
    if cause == "expiry":
        monkeypatch.setattr(vault_requests, "time", lambda: item["expires"])
        assert _pending(env)["results"][0]["decision"] == "expired"
    elif cause == "loss":
        env.pool.call.side_effect = [dict(sources=[_locked()]), TimeoutError("protected-marker")]
        with pytest.raises(errors.ApiError) as failure:
            asyncio.run(env.requests.handle("login-cookie", body))
        assert failure.value.status == 502 and failure.value.__context__ is None
        assert _pending(env)["results"][0]["state"] == "unknown"
    elif cause == "restart":
        env.requests = vault_requests.VaultRequests(env.service)
        assert not _accept(env, "b")
    elif cause == "replacement":
        env.service.store.run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,"
                              "topic_session,state,created_at) VALUES ('d2','m','t','p','staff','s','running','')")
    elif cause == "revoked":
        env.devices.revoke(env.device)
        assert _pending(env) == dict(registered=False, items=[], results=[])
    else:
        env.service.store.run("UPDATE deliveries SET state='failed'")
    _reject(env, body)
    assert not _pending(env)["items"]
    assert env.pool.call.call_count == 2 * int(cause == "loss")
    assert "protected-marker" not in str(_pending(env))


@pytest.mark.parametrize("rows", [[], [_locked(name="onepassword")], [_locked(enabled=False)],
                                  [_locked(installed=False)], [_locked(unlocked=True)]])
def test_preflight_requires_locked_active_manager(env, staff, rows):
    assert _accept(env)
    body = _decide(env, _pending(env)["items"][0])
    env.pool.call.return_value = dict(sources=rows)
    result = asyncio.run(env.requests.handle("login-cookie", body))
    assert (result["decision"], result["state"]) == ("approved", "failed")
    _reject(env, body)
    env.pool.call.assert_called_once_with("staff", "vault.sources", {}, timeout=45, vault_guard=ANY)


@pytest.mark.parametrize("response", [TimeoutError(), dict(profile="other", sources=[_locked()]),
                                      dict(sources=[_locked(), _locked()]), dict(sources=[_locked(unlocked=0)])])
def test_preflight_error_never_sends_password(env, staff, response):
    assert _accept(env)
    body = _decide(env, _pending(env)["items"][0])
    env.pool.call.side_effect = [response]
    with pytest.raises(errors.ApiError) as failure:
        asyncio.run(env.requests.handle("login-cookie", body))
    assert failure.value.status == 502
    assert _pending(env)["results"][0]["state"] == "failed"
    _reject(env, body)
    env.pool.call.assert_called_once_with("staff", "vault.sources", {}, timeout=45, vault_guard=ANY)


@pytest.mark.parametrize("change", ["expiry", "delivery", "device"])
def test_preflight_rechecks_authority(env, staff, monkeypatch, change):
    assert _accept(env)
    item, = _pending(env)["items"]

    def invalidate(*args, **kwargs):
        if change == "device":
            env.devices.revoke(env.device)
        elif change == "delivery":
            env.service.store.run("UPDATE deliveries SET state='failed'")
        else:
            monkeypatch.setattr(vault_requests, "time", lambda: item["expires"])
        return dict(sources=[_locked()])

    env.pool.call.side_effect = invalidate
    assert asyncio.run(env.requests.handle("login-cookie", _decide(env, item)))["state"] == "failed"
    env.pool.call.assert_called_once_with("staff", "vault.sources", {}, timeout=45, vault_guard=ANY)


def test_replacement_never_inherits_pending_unlock(env, staff):
    assert _accept(env)
    old, = _pending(env)["items"]
    signed = _decide(env, old)
    lost = env.device
    key, public, replacement = _key()
    env.devices.replace(lost, public, replacement)
    assert not _pending(env)["registered"]
    _reject(env, signed)
    env.pending["params"]["device"] = env.device = replacement
    env.key = key
    assert not _pending(env)["items"]
    env.pool.call.assert_not_called()
    # 교체 이후 새 원 호출만 새 기기로 결정할 수 있다.
    env.service.store.run("UPDATE deliveries SET id='next' WHERE id='d'")
    assert _accept(env, "b", delivery="next")
    fresh, = _pending(env)["items"]
    assert fresh["id"] != old["id"]
    env.pool.call.side_effect = [
        dict(sources=[_locked()]), dict(name="bitwarden", unlocked=True),
        dict(sources=[_locked(unlocked=True)]),
    ]
    result = asyncio.run(env.requests.handle("login-cookie", _decide(env, fresh)))
    assert result["state"] == "succeeded"
    assert env.devices.status(lost) == "revoked"
    _reject(env, signed)


@pytest.mark.parametrize("change", ["replace", "expiry", "delivery", "scope", "session", "unchanged"])
def test_unlock_rechecks_authority_after_gateway_queue(env, staff, monkeypatch, change):
    from hejo_app.hermes_gateway import GatewayPool

    original = Mock(request=AsyncMock(side_effect=[
        dict(sources=[_locked()]), dict(name="bitwarden", unlocked=True),
        dict(sources=[_locked(unlocked=True)]),
    ]))
    env.pool._conns = {"staff": original}
    assert _accept(env, connected=lambda conn=None: conn is None or conn is original)
    item, = _pending(env)["items"]
    body = _decide(env, item)

    def queued(profile, method, params, **kwargs):
        # 사전 조회가 끝나고 게이트웨이 루프가 해제 RPC를 처리하기 직전이다.
        if method == "vault.unlock":
            if change == "replace":
                _, public, fingerprint = _key()
                env.devices.replace(env.device, public, fingerprint)
            elif change == "expiry":
                monkeypatch.setattr(vault_requests, "time", lambda: item["expires"])
            elif change == "delivery":
                env.service.store.run("UPDATE deliveries SET state='failed'")
            elif change == "scope":
                env.scope.approval_epoch += 1
            elif change == "session":
                env.service.store.run("UPDATE topic_sessions SET hermes_session_id='new'")
        return asyncio.run(GatewayPool.rpc(env.pool, profile, method, params, **kwargs))

    env.pool.call.side_effect = queued
    if change == "unchanged":
        assert asyncio.run(env.requests.handle("login-cookie", body))["state"] == "succeeded"
        assert [c.args[0] for c in original.request.await_args_list] == ["vault.sources", "vault.unlock", "vault.sources"]
    else:
        with pytest.raises(errors.ApiError) as failure:
            asyncio.run(env.requests.handle("login-cookie", body))
        assert failure.value.status == 503
        original.request.assert_awaited_once_with("vault.sources", {}, 45)
        _reject(env, body)


def test_cancel_during_preflight_consumes_approval_without_unlock(env, staff):
    from threading import Event
    assert _accept(env)
    body = _decide(env, _pending(env)["items"][0])
    checking, release = Event(), Event()

    def pause(*args, **kwargs):
        checking.set()
        assert release.wait(5)
        return dict(sources=[_locked()])

    async def attempt():
        task = asyncio.create_task(env.requests.handle("login-cookie", body))
        try:
            assert await asyncio.to_thread(checking.wait, 3)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        finally:
            release.set()

    env.pool.call.side_effect = pause
    asyncio.run(attempt())
    assert _pending(env)["results"][0]["state"] == "failed"
    _reject(env, body)
    env.pool.call.assert_called_once_with("staff", "vault.sources", {}, timeout=45, vault_guard=ANY)


def test_postflight_lost_manager_is_not_success(env, staff):
    assert _accept(env)
    body = _decide(env, _pending(env)["items"][0])
    env.pool.call.side_effect = [dict(sources=[_locked()]), dict(name="bitwarden", unlocked=True),
                                 dict(sources=[_locked(enabled=False, unlocked=True)])]
    assert asyncio.run(env.requests.handle("login-cookie", body))["state"] == "unknown"
    _reject(env, body)


def test_connection_loss_after_signing_rejects_unlock(env, staff):
    from hejo_app.head.vault_relay import UnlockCall
    connected = Mock(return_value=True)
    accept = env.requests.staff_turn("staff", "worker-session", "d")
    assert accept(UnlockCall("bitwarden", "worker-session", 3, "call", "a" * 64), connected)
    body = _decide(env, _pending(env)["items"][0])
    connected.return_value = False
    _reject(env, body)
    env.pool.call.assert_not_called()


def test_removed_employee_has_no_history(env, staff):
    assert _accept(env)
    item, = _pending(env)["items"]
    asyncio.run(env.requests.handle("login-cookie", _decide(env, item, "deny")))
    assert _pending(env)["results"]
    env.service._profiles.return_value = {"chief": None}
    assert not _pending(env)["results"]


@pytest.mark.parametrize("method", ["vault.unlock", "vault.sources"])
def test_bound_rpc_never_reconnects_or_sends_on_replacement(method):
    from hejo_app.hermes_gateway import GatewayPool
    from hejo_app.runner import HermesUnavailable

    pool = Mock(connection=AsyncMock())
    original = Mock(request=AsyncMock(return_value={}))
    other = Mock(request=AsyncMock())
    pool._conns = {}
    def invoke():
        return asyncio.run(GatewayPool.rpc(pool, "staff", method, {}, vault_guard=lambda c: c is original))

    with pytest.raises(HermesUnavailable):
        invoke()
    pool._conns["staff"] = other
    with pytest.raises(HermesUnavailable):
        invoke()
    other.request.assert_not_called()
    pool._conns["staff"] = original
    assert invoke() == {}
    original.request.assert_awaited_once()
    pool.connection.assert_not_called()


@pytest.mark.parametrize("reason", ["runtime_draining", "runtime_retired"])
def test_restart_discards_old_connection_and_allows_fresh_read_only(reason):
    from hejo_app.hermes_gateway import GatewayPool, RpcError

    old = Mock(request=AsyncMock(side_effect=RpcError("vault.unlock", -1, reason, "")))
    new = Mock(request=AsyncMock(return_value=dict(sources=[_locked()])))
    pool = Mock(connection=AsyncMock(return_value=new))
    pool._conns = {"staff": old}
    with pytest.raises(RpcError):
        asyncio.run(GatewayPool.rpc(pool, "staff", "vault.unlock", {}, vault_guard=lambda c: c is old))
    old.discard.assert_called_once_with()
    old.request.assert_awaited_once()
    pool.connection.assert_not_called()
    new.request.assert_not_awaited()
    result = asyncio.run(GatewayPool.rpc(pool, "staff", "vault.sources", {}, timeout=45))
    assert result == dict(sources=[_locked()])
    pool.connection.assert_awaited_once_with("staff")
    new.request.assert_awaited_once_with("vault.sources", {}, 45)
