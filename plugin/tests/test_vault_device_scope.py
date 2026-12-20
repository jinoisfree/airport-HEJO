"""07D: 임시 기기 간 조회 범위, 결정 경합과 등록부 교체 경계."""
import asyncio
from types import SimpleNamespace

import pytest

from hejo_app import errors
from hejo_app.vault_devices import VaultDevices
from test_vault_devices import _key
from test_vault_requests import _card, _reject, _signed, env, staff
from test_vault_resume import _accept, _decide, _locked, _pending


def _read(env, device, unlock):
    body = dict(env.pending, params=dict(device=device))
    if unlock:
        body["action"] = "approval.pending.v2"
    return asyncio.run(env.requests.handle("login-cookie", body))


@pytest.fixture(params=[False, True], ids=["lock-v1", "unlock-v2"])
def pair(env, staff, request):
    key, public, device = _key()
    env.devices.register(public, device)
    if request.param:
        assert _accept(env)
        first, = _pending(env)["items"]
    else:
        first = _card(env)
    second, = _read(env, device, request.param)["items"]
    assert second == dict(first, device=device)
    return SimpleNamespace(peer=SimpleNamespace(key=key, device=device), first=first, second=second,
                           unlock=request.param, sign=_decide if request.param else _signed)


def test_unregistered_device_cannot_view_or_decide(env, pair):
    key, _, device = _key()
    outsider = SimpleNamespace(key=key, device=device)
    env.service.store.vault_record("previous", "staff", "lock", "denied", "not_started")
    assert _pending(env)["results"]
    assert _read(env, device, False) == {"registered": False, "items": []}
    assert _read(env, device, True) == {"registered": False, "items": [], "results": []}
    _reject(env, pair.sign(outsider, dict(pair.first, device=device)))
    # 등록 지문을 제시해도 다른 키로 결정할 수 없다.
    _reject(env, pair.sign(SimpleNamespace(key=key, device=env.device), pair.first))
    _reject(env, pair.sign(pair.peer, pair.first))
    _reject(env, pair.sign(env, pair.second))
    assert _read(env, env.device, pair.unlock)["items"] == [pair.first]
    env.pool.call.assert_not_called()


def test_two_registered_devices_consume_one_request(env, pair):
    bodies = [pair.sign(env, pair.first), pair.sign(pair.peer, pair.second)]
    if pair.unlock:
        env.pool.call.side_effect = [
            dict(sources=[_locked()]), dict(name="bitwarden", unlocked=True),
            dict(sources=[_locked(unlocked=True)]),
        ]

    async def race():
        return await asyncio.gather(*(env.requests.handle("login-cookie", body) for body in bodies),
                                    return_exceptions=True)

    results = asyncio.run(race())
    failure, = [r for r in results if isinstance(r, errors.ApiError)]
    assert failure.status == 400 and failure.code == "invalid_request"
    result, = [r for r in results if isinstance(r, dict)]
    if pair.unlock:
        assert result["state"] == "succeeded"
    else:
        assert result["locked"] is True
    for body in bodies:
        _reject(env, body)
    assert [c.args[1] for c in env.pool.call.call_args_list] == (
        ["vault.sources", "vault.unlock", "vault.sources"] if pair.unlock else ["vault.lock"])
    row, = _pending(env)["results"]
    assert row["id"] == pair.first["id"] and row["state"] == "succeeded"
    assert _read(env, pair.peer.device, True)["results"] == [row]


def test_replace_after_verification_invalidates_both_old_cards(env, pair, monkeypatch):
    original = pair.sign(env, pair.first)
    peer = pair.sign(pair.peer, pair.second)
    _, public, replacement = _key()
    verify = VaultDevices.verify

    def rotate(devices, device, payload, signature):
        valid = verify(devices, device, payload, signature)
        if valid:
            env.devices.replace(env.device, public, replacement)
        return valid

    with monkeypatch.context() as patch:
        patch.setattr(VaultDevices, "verify", rotate)
        _reject(env, original)
    assert env.devices.status(env.device) == "revoked"
    assert env.devices.registered(pair.peer.device)
    assert env.devices.registered(replacement)
    _reject(env, peer)
    assert not _read(env, env.device, pair.unlock)["registered"]
    for device in (pair.peer.device, replacement):
        page = _read(env, device, pair.unlock)
        assert page["registered"] and page["items"] == []
    row, = _read(env, replacement, True)["results"]
    assert (row["id"], row["decision"], row["state"]) == (pair.first["id"], "expired", "not_started")
    env.pool.call.assert_not_called()
