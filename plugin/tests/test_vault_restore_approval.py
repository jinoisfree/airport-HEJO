"""06C Head decisions across a synthetic local restore and temporary key rotation."""
import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data, signing_data_v2
from test_vault_devices import _key
from test_vault_requests import _card, _reject, _signed, env, staff
from test_vault_resume import _accept, _decide, _locked, _pending


@pytest.fixture
def hermes_home(tmp_path, monkeypatch):
    root = tmp_path / "hejo-restore-approval"
    root.mkdir(mode=0o700)
    directory = root / "fixture"
    directory.mkdir(mode=0o700)
    monkeypatch.setenv("HOME", str(root))
    monkeypatch.setenv("HERMES_HOME", str(directory))
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[2] / "scripts/vault/recovery"))
    return directory


@pytest.mark.parametrize("unlock", [False, True], ids=["lock-v1", "unlock-v2"])
@pytest.mark.parametrize("rotation", ["replace", "revoke_then_register"])
def test_local_restore_cannot_reactivate_lost_device(env, staff, hermes_home, unlock, rotation):
    from restore_fixture import local_binding, restore
    from test_copy import encrypt_fixture

    key = AESGCM.generate_key(bit_length=256)
    archive = encrypt_fixture(key, local_binding(b"staff"), b'["local-item"]')
    sign = _decide if unlock else _signed
    encode = signing_data_v2 if unlock else signing_data
    if unlock:
        assert _accept(env)
        original, = _pending(env)["items"]
    else:
        original = _card(env)
    lost, lost_key = env.device, env.key
    signed = sign(env, original)
    payload = encode(original, "approve")
    signature = signed["params"]["signature"]
    assert env.devices.verify(lost, payload, signature)
    new_key, public, replacement = _key()
    if rotation == "replace":
        env.devices.replace(lost, public, replacement)
    else:
        env.devices.revoke(lost)
        _reject(env, signed)
        env.devices.register(public, replacement)
    revision = env.devices.revision
    env.pending["params"]["device"] = env.device = replacement
    env.key = new_key

    def check_registry():
        devices = VaultDevices(hermes_home / "hejo_app")
        assert devices.revision == revision
        assert devices.status(lost) == "revoked"
        assert devices.status(replacement) == "active"
        assert not devices.verify(lost, payload, signature)
        assert not devices.verify(replacement, payload, signature)
        _reject(env, signed)
        _reject(env, sign(env, dict(original, device=replacement)))
        env.pool.call.assert_not_called()

    check_registry()
    restore(hermes_home.parent, archive, key, b"staff", ["local-item"], source="local")
    check_registry()
    if unlock:
        env.service.store.run("UPDATE deliveries SET id='next' WHERE id='d'")
        assert _accept(env, "b", delivery="next")
        fresh, = _pending(env)["items"]
        env.pool.call.side_effect = [
            dict(sources=[_locked()]), dict(name="bitwarden", unlocked=True),
            dict(sources=[_locked(unlocked=True)]),
        ]
    else:
        fresh = _card(env)
    assert fresh["id"] != original["id"]
    assert fresh["device"] == replacement
    _reject(env, sign(SimpleNamespace(device=replacement, key=lost_key), fresh))
    env.pool.call.assert_not_called()
    decision = sign(env, fresh)
    result = asyncio.run(env.requests.handle("login-cookie", decision))
    if unlock:
        assert result["decision"] == "approved" and result["state"] == "succeeded"
    else:
        assert result["locked"] is True
    _reject(env, decision)
    assert env.pool.call.call_count == (3 if unlock else 1)
