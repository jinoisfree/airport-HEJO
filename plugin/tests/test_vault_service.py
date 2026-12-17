"""직접 조작의 권한·동의·실패 경계를 게이트웨이 전송 직전까지 확인한다."""

import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from hejo_app import errors
from hejo_app.vault_service import VaultService


@pytest.fixture
def svc():
    return SimpleNamespace(_known_profile=AsyncMock(), runner=SimpleNamespace(pool=Mock()))


def request(vault, svc, action, params, **extra):
    body = dict(profile="atlas", action=action, params=params, **extra)
    return asyncio.run(vault.handle(svc, "session-a", body))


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


def test_no_delegation_or_fill(svc):
    vault = VaultService()
    for action in ["approval.respond", "approve", "reject", "preview.fill", "prepare", []]:
        with pytest.raises(errors.ApiError, match="invalid_request"):
            request(vault, svc, "prepare", {"action": action})
    with pytest.raises(errors.ApiError, match="invalid_request"):
        request(vault, svc, "prepare", {"action": "list"}, head="atlas")
    svc._known_profile.assert_not_called()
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
