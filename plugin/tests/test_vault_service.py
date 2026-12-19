"""직접 조작의 권한·동의·실패 경계를 게이트웨이 전송 직전까지 확인한다."""

import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from hejo_app import errors, vault_gateway
from hejo_app.head import vault_approval
from hejo_app.vault_service import VaultService


@pytest.fixture
def svc():
    return SimpleNamespace(_known_profile=AsyncMock(), runner=SimpleNamespace(pool=Mock()),
                           vault_requests=SimpleNamespace(changes=vault_gateway.ManagerChanges()))


def request(vault, svc, action, params, *, revisions=False, **extra):
    body = dict(profile="atlas", action=action, params=params, **extra)
    return asyncio.run(vault.handle(svc, "session-a", body, revisions=revisions))


def test_list_consent_and_local_only(svc):
    vault = VaultService()
    call = svc.runner.pool.call
    call.return_value = {"items": []}
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "list", {})
    consent = request(vault, svc, "prepare", {"action": "list"})
    call.assert_not_called()
    assert request(vault, svc, "list", {}, **consent) == {"items": []}
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "list", {}, **consent)
    for action, params in [("remove", {"id": "bw:external"}), ("update", {"id": "op:external", "label": "x"})]:
        ticket = request(vault, svc, "prepare", {"action": action})
        with pytest.raises(errors.ApiError, match="invalid_request"):
            request(vault, svc, action, params, **ticket)
    call.assert_called_once_with("atlas", "vault.list", {}, timeout=45)


def test_profile_revoked_after_prepare(svc):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "list"})
    svc._known_profile.side_effect = errors.profile_not_found(["private-marker"])
    with pytest.raises(errors.ApiError, match="profile_not_found") as failure:
        request(vault, svc, "list", {}, **ticket)
    assert failure.value.status == 404
    assert "private-marker" not in str(failure.value.body())
    svc._known_profile.side_effect = None
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "list", {}, **ticket)
    svc.runner.pool.call.assert_not_called()


@pytest.mark.parametrize("fault,expected", [
    (errors.hermes_unavailable(), errors.ApiError),
    (asyncio.CancelledError(), asyncio.CancelledError),
])
def test_aborted_profile_check_invalidates_ticket(svc, fault, expected):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "list"})
    svc.runner.pool.call.return_value = {"items": []}
    svc._known_profile.side_effect = fault
    with pytest.raises(expected):
        request(vault, svc, "list", {}, **ticket)
    svc._known_profile.side_effect = None
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "list", {}, **ticket)
    svc.runner.pool.call.assert_not_called()


def test_replay_during_profile_check_cannot_execute(svc):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "list"})
    body = dict(profile="atlas", action="list", params={}, **ticket)
    svc.runner.pool.call.return_value = {"items": []}

    async def race():
        started, release = asyncio.Event(), asyncio.Event()

        async def pause_lookup(profile):
            started.set()
            await release.wait()

        svc._known_profile.side_effect = pause_lookup
        first = asyncio.create_task(vault.handle(svc, "session-a", body))
        await asyncio.wait_for(started.wait(), timeout=2)
        svc._known_profile.side_effect = None
        try:
            with pytest.raises(errors.ApiError, match="invalid_request"):
                await vault.handle(svc, "session-a", body)
        finally:
            release.set()
            assert await first == {"items": []}

    asyncio.run(race())
    svc.runner.pool.call.assert_called_once()


def test_cancelled_direct_change_keeps_exclusion_until_worker_finishes(svc):
    from threading import Event

    vault = VaultService()
    entered, release = Event(), Event()

    def rpc(profile, method, params, **kwargs):
        if method == "vault.unlock":
            entered.set()
            assert release.wait(8)
            raise TimeoutError
        if method == "vault.sources":
            return {"sources": []}
        assert method == "vault.lock"
        return {"locked": True}

    svc.runner.pool.call.side_effect = rpc

    async def race():
        async def change(action, **params):
            prepare = dict(profile="atlas", action="prepare", params={"action": action})
            ticket = await vault.handle(svc, "session-a", prepare)
            body = dict(profile="atlas", action=action, params=params, **ticket)
            return await vault.handle(svc, "session-a", body)

        first = asyncio.create_task(change("unlock", name="bitwarden", password="direct-marker"))
        try:
            assert await asyncio.to_thread(entered.wait, 3)
            first.cancel()
            with pytest.raises(asyncio.CancelledError):
                await first
            with pytest.raises(errors.ApiError, match="hermes_error") as failure:
                await change("lock", name="bitwarden")
            assert failure.value.status == 502
            assert svc.runner.pool.call.call_count == 1
            assert await change("lock", name="onepassword") == {"locked": True}
            assert await change("sources") == {"sources": []}
        finally:
            release.set()

    asyncio.run(race())
    ticket = request(vault, svc, "prepare", {"action": "lock"})
    assert request(vault, svc, "lock", {"name": "bitwarden"}, **ticket) == {"locked": True}


def test_ticket_expires_while_checking_profile(svc, monkeypatch):
    now = 100.0
    monkeypatch.setattr(vault_approval, "monotonic", lambda: now)
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "list"})

    async def delayed_lookup(profile):
        nonlocal now
        now += 60

    svc._known_profile.side_effect = delayed_lookup
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "list", {}, **ticket)
    svc.runner.pool.call.assert_not_called()


def test_no_delegation_or_fill(svc):
    vault = VaultService()
    for action in ["approval.respond", "approve", "reject", "preview.fill", "prepare", []]:
        with pytest.raises(errors.ApiError, match="invalid_request"):
            request(vault, svc, "prepare", {"action": action})
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "prepare", {"action": "list"}, head="atlas")
    svc._known_profile.assert_not_called()
    svc.runner.pool.call.assert_not_called()


def test_direct_ticket_cannot_authorize_head_request(svc):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "list"})
    forged = {"head": "atlas", "request_id": "request-a", "approved": True, "proof": ticket["ticket"]}
    for action, params, extra in [
        ("approval.respond", forged, {}),
        ("list", {}, forged),
        ("list", forged, {}),
    ]:
        with pytest.raises(errors.ApiError, match="invalid_request"):
            request(vault, svc, action, params, **ticket, **extra)
    # 마지막 요청은 실행 단계까지 도달해 잘못된 매개변수로 거부돼도 티켓을 소진한다.
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "list", {}, **ticket)
    svc.runner.pool.call.assert_not_called()


@pytest.mark.parametrize("fault,status", [(ConnectionError, 503), (ValueError, 502)])
def test_no_replay_or_exception_leak(svc, fault, status):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "unlock"})
    svc.runner.pool.call.side_effect = fault("private-marker")
    params = {"name": "bitwarden", "password": "private-marker"}
    with pytest.raises(errors.ApiError) as failure:
        request(vault, svc, "unlock", params, **ticket)
    assert failure.value.status == status
    assert failure.value.__context__ is None
    assert "private-marker" not in str(failure.value.body())
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "unlock", params, **ticket)
    svc.runner.pool.call.assert_called_once()


def test_profile_lookup_error_cannot_report_update_conflict(svc):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": "update"}, revisions=True)
    svc._known_profile.side_effect = errors.ApiError(409, "vault_revision_conflict", "private-marker")
    params = {"id": "vault_0123456789ab", "label": "새 이름", "expected_revision": 1}
    with pytest.raises(errors.ApiError, match="hermes_error") as failure:
        request(vault, svc, "update", params, revisions=True, **ticket)
    assert failure.value.status == 502
    svc.runner.pool.call.assert_not_called()


@pytest.mark.parametrize("action,revisions,status,code,expected", [
    ("update", True, 409, "vault_revision_conflict", 409),
    ("update", True, 409, "revision_conflict", 502),
    ("update", True, 500, "vault_revision_conflict", 502),
    ("update", False, 409, "vault_revision_conflict", 502),
    ("remove", True, 409, "vault_revision_conflict", 502),
])
def test_update_conflict_is_sanitized_and_never_retried(svc, monkeypatch, action, revisions, status, code, expected):
    vault = VaultService()
    ticket = request(vault, svc, "prepare", {"action": action}, revisions=revisions)
    params = {"id": "vault_0123456789ab"}
    if action == "update":
        params["label"] = "새 이름"
        if revisions:
            params["expected_revision"] = 1
    execute = Mock(side_effect=errors.ApiError(status, code, "private-marker", {"field": "private-marker"}))
    monkeypatch.setattr(vault_gateway, "execute", execute)
    with pytest.raises(errors.ApiError) as failure:
        request(vault, svc, action, params, revisions=revisions, **ticket)
    assert failure.value.status == expected
    assert failure.value.__context__ is None
    assert "private-marker" not in str(failure.value.body())
    if expected == 409:
        assert failure.value.body() == {"error": {
            "code": "vault_revision_conflict", "message": "항목이 변경되었습니다. 목록을 다시 조회해 주세요."
        }}
    else:
        assert failure.value.code == "hermes_error"
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, action, params, revisions=revisions, **ticket)
    execute.assert_called_once_with(svc.runner.pool, "atlas", action, params, revisions=revisions)
