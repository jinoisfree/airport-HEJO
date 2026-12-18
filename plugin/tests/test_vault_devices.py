"""임시 P-256 키와 격리한 서버 홈에서만 등록·폐기·검증을 시험한다."""

import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import runpy
import stat
import sys

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from hejo_app.vault_devices import VaultDevices


def _key():
    key = ec.generate_private_key(ec.SECP256R1())
    point = key.public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint,
    )
    return key, base64.b64encode(point).decode(), hashlib.sha256(point).hexdigest()


def test_persistent_registration_and_revocation(hermes_home):
    directory = hermes_home / "hejo_app"
    devices = VaultDevices(directory)
    key, public, fingerprint = _key()
    other, other_public, other_id = _key()
    assert not devices.registered(fingerprint)
    assert not devices.server_id
    assert not directory.exists()
    devices.register(public, fingerprint)
    server = devices.server_id
    assert server
    restarted = VaultDevices(directory)
    assert restarted.registered(fingerprint)
    assert not restarted.registered(other_id)
    restarted.register(other_public, other_id)
    assert restarted.server_id == server
    second = VaultDevices(hermes_home / "other")
    second.register(public, fingerprint)
    assert second.server_id and second.server_id != server

    def sign(private):
        der = private.sign(server.encode(), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(der).decode()

    signature = sign(key)
    assert devices.verify(fingerprint, server.encode(), signature)
    assert not second.verify(fingerprint, second.server_id.encode(), signature)
    for bad in (signature + "\n", signature + "=", "%%%", "AAAA", sign(other)):
        assert not devices.verify(fingerprint, server.encode(), bad)
    restarted.revoke(fingerprint)
    assert not devices.registered(fingerprint)
    assert not devices.verify(fingerprint, server.encode(), signature)
    with pytest.raises(ValueError):
        VaultDevices(directory).register(public, fingerprint)
    assert devices.registered(other_id)
    assert devices.server_id == server


def test_require_matching_uncompressed_curve_point(hermes_home):
    devices = VaultDevices(hermes_home)
    key, public, fingerprint = _key()
    with pytest.raises(ValueError):
        devices.register(public, "X" + fingerprint[1:])
    compressed = key.public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.CompressedPoint,
    )
    for point in (compressed, bytes([4]) + bytes(64)):
        with pytest.raises(ValueError):
            devices.register(base64.b64encode(point).decode(), hashlib.sha256(point).hexdigest())
    assert not devices.server_id


def test_corrupt_or_insecure_registry_fails_closed(hermes_home):
    devices = VaultDevices(hermes_home)
    _, public, fingerprint = _key()
    devices.register(public, fingerprint)
    path = hermes_home / "vault-devices.json"
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    path.chmod(0o644)
    assert not devices.registered(fingerprint)
    path.chmod(0o600)
    target = path.rename(hermes_home / "other")
    path.symlink_to(target)
    assert not devices.registered(fingerprint)
    with pytest.raises(OSError):
        devices.revoke(fingerprint)
    path.unlink()
    target.rename(path)
    duplicate = f'"{fingerprint}": null, "{fingerprint}"'
    path.write_text(path.read_text().replace(f'"{fingerprint}"', duplicate))
    assert not devices.registered(fingerprint)
    path.write_bytes(b"{")
    assert not devices.registered(fingerprint)
    with pytest.raises(ValueError):
        devices.register(public, fingerprint)
    assert path.read_bytes() == b"{"


def test_atomic_update_and_concurrent_owners(hermes_home, monkeypatch):
    devices = VaultDevices(hermes_home)
    keys = [_key()[1:] for _ in range(4)]
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda pair: VaultDevices(hermes_home).register(*pair), keys))
    assert all(devices.registered(device) for _, device in keys)

    def fail(*args):
        raise OSError("write failure")

    monkeypatch.setattr(os, "replace", fail)
    with pytest.raises(OSError):
        devices.revoke(keys[0][1])
    assert all(devices.registered(device) for _, device in keys)


def test_owner_terminal_requires_direct_comparison_and_revocation_confirmation(hermes_home, monkeypatch):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    monkeypatch.syspath_prepend(str(script.parents[2] / "plugin"))
    main = runpy.run_path(str(script))["main"]
    _, public, fingerprint = _key()
    devices = VaultDevices(hermes_home / "hejo_app")
    monkeypatch.setattr(sys, "argv", [str(script), "register"])
    monkeypatch.setattr(sys.stdin, "isatty", lambda: False)
    with pytest.raises(SystemExit):
        main()
    monkeypatch.setattr(sys.stdin, "isatty", lambda: True)
    monkeypatch.setattr(sys.stdout, "isatty", lambda: True)
    answers = iter([public, _key()[2], public, fingerprint, fingerprint, "", fingerprint, "REVOKE"])
    monkeypatch.setattr("builtins.input", lambda prompt: next(answers))
    with pytest.raises(SystemExit):
        main()
    assert not devices.server_id
    main()
    assert devices.registered(fingerprint)
    monkeypatch.setattr(sys, "argv", [str(script), "revoke"])
    with pytest.raises(SystemExit):
        main()
    assert devices.registered(fingerprint)
    main()
    assert not devices.registered(fingerprint)
