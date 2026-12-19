"""임시 P-256 키와 격리한 서버 홈에서만 등록·폐기·검증을 시험한다."""

import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import re
import runpy
import select
import stat
import subprocess
import sys
import termios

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
    assert not devices.revision
    assert not devices.active_revision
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
    assert not devices.revision
    assert not devices.registered(fingerprint)
    with pytest.raises(ValueError):
        devices.register(public, fingerprint)
    assert path.read_bytes() == b"{"


def test_replace_is_atomic_and_permanently_retires_lost_key(hermes_home, monkeypatch):
    devices = VaultDevices(hermes_home)
    old, lost = _key()[1:]
    new, replacement = _key()[1:]
    other, retained = _key()[1:]
    assert not devices.revision
    with pytest.raises(FileNotFoundError):
        devices.replace(lost, new, replacement)
    devices.register(old, lost)
    devices.register(other, retained)
    server = devices.server_id
    before = devices.revision
    assert before == hashlib.sha256((hermes_home / "vault-devices.json").read_bytes()).hexdigest()
    for args in ((replacement, new, replacement), (lost, new, retained),
                 (lost, old, lost), (lost, other, retained)):
        with pytest.raises(ValueError):
            devices.replace(*args)
        assert devices.revision == before
    with monkeypatch.context() as context:
        def fail(*args):
            raise OSError("write failure")

        context.setattr(os, "replace", fail)
        with pytest.raises(OSError):
            devices.replace(lost, new, replacement)
    assert devices.revision == before
    devices.replace(lost, new, replacement)
    restarted = VaultDevices(hermes_home)
    assert restarted.revision and restarted.revision != before
    assert restarted.server_id == server
    assert restarted.registered(retained) and restarted.registered(replacement)
    assert not restarted.registered(lost)
    with pytest.raises(ValueError):
        restarted.register(old, lost)
    with pytest.raises(ValueError):
        restarted.replace(replacement, old, lost)
    assert restarted.registered(replacement)
    assert restarted.active_revision == restarted.revision
    restarted.revoke(replacement)
    assert restarted.active_revision == restarted.revision
    restarted.revoke(retained)
    assert restarted.revision and not restarted.active_revision


def test_only_one_replacement_can_retire_same_device(hermes_home):
    devices = VaultDevices(hermes_home)
    old, lost = _key()[1:]
    devices.register(old, lost)
    candidates = [_key()[1:] for _ in range(2)]

    def attempt(pair):
        try:
            VaultDevices(hermes_home).replace(lost, *pair)
        except ValueError:
            return False
        return True

    with ThreadPoolExecutor(max_workers=2) as pool:
        outcomes = list(pool.map(attempt, candidates))
    assert outcomes.count(True) == 1
    assert [devices.registered(device) for _, device in candidates] == outcomes
    assert not devices.registered(lost)


def _owner_prompt(main, monkeypatch, key, fingerprint):
    def sign(nonce, deadline):
        payload = f"HEJO-Vault-device-enroll-v1\n{fingerprint}\n{nonce}".encode()
        return base64.b64encode(key.sign(payload, ec.ECDSA(hashes.SHA256()))).decode()

    monkeypatch.setitem(main.__globals__, "require_owner_terminal", lambda: None)
    monkeypatch.setitem(main.__globals__, "read_signature", sign)


def test_owner_terminal_requires_replace_confirmation(hermes_home, monkeypatch):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    monkeypatch.syspath_prepend(str(script.parents[2] / "plugin"))
    main = runpy.run_path(str(script))["main"]
    devices = VaultDevices(hermes_home / "hejo_app")
    old, lost = _key()[1:]
    private, new, replacement = _key()
    _owner_prompt(main, monkeypatch, private, replacement)
    devices.register(old, lost)
    monkeypatch.setattr(sys, "argv", [str(script), "replace"])
    monkeypatch.setattr(sys.stdin, "isatty", lambda: True)
    monkeypatch.setattr(sys.stdout, "isatty", lambda: True)
    answers = iter([lost, new, replacement, "", lost, new, replacement, "REPLACE"])
    monkeypatch.setattr("builtins.input", lambda prompt: next(answers))
    with pytest.raises(SystemExit):
        main()
    assert devices.registered(lost) and not devices.registered(replacement)
    main()
    assert devices.registered(replacement) and not devices.registered(lost)


def test_owner_status_after_replacement_is_read_only(hermes_home, monkeypatch, capsys):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    monkeypatch.syspath_prepend(str(script.parents[2] / "plugin"))
    main = runpy.run_path(str(script))["main"]
    monkeypatch.setattr(sys, "argv", [str(script), "status"])
    monkeypatch.setitem(main.__globals__, "require_owner_terminal", lambda: None)
    monkeypatch.setattr(sys.stdin, "isatty", lambda: True)
    monkeypatch.setattr(sys.stdout, "isatty", lambda: True)
    directory = hermes_home / "hejo_app"
    path = directory / "vault-devices.json"
    devices = VaultDevices(directory)
    old, lost = _key()[1:]
    new, replacement = _key()[1:]
    unknown = _key()[2]

    def reject(fingerprint):
        monkeypatch.setattr("builtins.input", lambda prompt: fingerprint)
        with pytest.raises(SystemExit) as error:
            main()
        assert error.value.code == 2
        output = capsys.readouterr()
        assert not output.out
        assert all(value not in output.err for value in (old, new, fingerprint))

    reject(lost)
    assert not directory.exists()
    devices.register(old, lost)
    devices.replace(lost, new, replacement)
    before = path.read_bytes()
    for fingerprint, status in ((lost, "revoked"), (replacement, "active"), (unknown, "unknown")):
        monkeypatch.setattr("builtins.input", lambda prompt: fingerprint)
        main()
        assert capsys.readouterr() == (status + "\n", "")
    for invalid in (lost[:-1], "G" + lost[1:], lost + " "):
        reject(invalid)
    with monkeypatch.context() as context:
        context.setattr(sys.stdout, "isatty", lambda: False)
        reject(replacement)
    path.chmod(0o644)
    reject(replacement)
    path.chmod(0o600)
    with pytest.raises(ValueError):
        devices.replace(lost, *_key()[1:])
    assert path.read_bytes() == before
    damaged = before.replace(new.encode(), old.encode())
    path.write_bytes(damaged)
    reject(lost)
    with pytest.raises(ValueError):
        devices.replace(replacement, *_key()[1:])
    assert path.read_bytes() == damaged


def test_device_rejects_misplaced_value_without_echo(monkeypatch, capsys):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    main = runpy.run_path(str(script))["main"]
    for args in (["sample-input"], ["--help=sample-input"], ["register", "sample-input"]):
        monkeypatch.setattr(sys, "argv", [str(script), *args])
        with pytest.raises(SystemExit) as error:
            main()
        assert error.value.code == 2
        output = capsys.readouterr()
        assert "sample-input" not in output.out + output.err


def test_register_explains_rejection_without_repeating_inputs(hermes_home, monkeypatch, capsys):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    main = runpy.run_path(str(script))["main"]
    monkeypatch.setattr(sys, "argv", [str(script), "register"])
    monkeypatch.setattr(sys.stdin, "isatty", lambda: True)
    monkeypatch.setattr(sys.stdout, "isatty", lambda: True)
    monkeypatch.setitem(main.__globals__, "require_owner_terminal", lambda: None)
    devices = VaultDevices(hermes_home / "hejo_app")
    _, public, fingerprint = _key()

    def reject(key, device, reason):
        before = devices.revision
        answers = iter([key, device])
        monkeypatch.setattr("builtins.input", lambda prompt: next(answers))
        with pytest.raises(SystemExit) as error:
            main()
        assert error.value.code == 2
        output = capsys.readouterr()
        assert reason in output.err
        assert all(value not in output.err + output.out for value in (key, device, str(hermes_home)))
        assert devices.revision == before

    reject(public + " ", fingerprint, "공개키 형식")
    reject(public, fingerprint[:-1], "64자")
    reject(public, _key()[2], "일치하지 않습니다")
    devices.register(public, fingerprint)
    reject(public, fingerprint, "이미 등록")
    devices.revoke(fingerprint)
    reject(public, fingerprint, "이미 폐기")


def test_recovery_check_on_owner_terminal_is_read_only(hermes_home):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    directory = hermes_home / "hejo_app"
    path = directory / "vault-devices.json"
    devices = VaultDevices(directory)
    original = hermes_home / "source"
    original.write_bytes(b"synthetic vault marker")
    old, lost = _key()[1:]
    new, replacement = _key()[1:]

    def snapshot():
        return {file: (file.stat().st_ino, file.stat().st_mtime_ns, file.stat().st_mode,
                       file.read_bytes() if file.is_file() else None)
                for file in hermes_home.rglob("*")}

    def check(code, *lines, extra=(), reason=None):
        before = snapshot()
        master, slave = os.openpty()
        try:
            result = subprocess.run([sys.executable, "-I", str(script), "recovery-check", *extra],
                                    stdin=slave, stdout=slave, stderr=subprocess.PIPE, timeout=5)
            output = b""
            while select.select([master], [], [], 0)[0]:
                output += os.read(master, 4096)
        finally:
            os.close(master)
            os.close(slave)
        assert result.returncode == code
        assert snapshot() == before
        assert all(value.encode() not in output + result.stderr
                   for value in (old, lost, new, replacement, str(hermes_home), "synthetic"))
        if extra:
            assert not output
            return
        assert output.decode().splitlines() == ["HEJO는 금고 원본 복원을 지원하지 않습니다.", *lines]
        if code == 2:
            assert "기기 등록부 읽기 실패" in result.stderr.decode()
            assert reason in result.stderr.decode()
        else:
            assert not result.stderr

    check(2, reason="찾지 못했습니다")
    assert not directory.exists()
    devices.register(old, lost)
    check(2, extra=(lost,))
    verify = "사용할 Mac의 서명은 verify로 별도 확인하세요."
    check(0, "활성 기기 있음", "폐기 이력 없음", verify)
    devices.replace(lost, new, replacement)
    check(0, "활성 기기 있음", "폐기 이력 있음", verify)
    devices.revoke(replacement)
    check(1, "활성 기기 없음", "폐기 이력 있음")
    path.chmod(0o644)
    check(2, reason="권한")
    path.chmod(0o600)
    path.write_text("{" + lost)
    check(2, reason="등록부 형식")


def test_readback_failure_never_rolls_back_revocation(hermes_home, monkeypatch):
    devices = VaultDevices(hermes_home)
    public, fingerprint = _key()[1:]
    devices.register(public, fingerprint)
    stale = devices._read()
    with monkeypatch.context() as context:
        context.setattr(devices, "_read", lambda: (stale[0], stale[1].copy(), stale[2]))
        with pytest.raises(OSError):
            devices.revoke(fingerprint)
    assert devices.status(fingerprint) == "revoked"


def test_verify_registration_on_owner_terminal(hermes_home):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    directory = hermes_home / "hejo_app"
    devices = VaultDevices(directory)
    old, previous, lost = _key()
    key, public, fingerprint = _key()
    path = directory / "vault-devices.json"
    responses = []

    def change(action, *answers):
        master, slave = os.openpty()
        try:
            os.write(master, ("\n".join(answers) + "\n").encode())
            result = subprocess.run([sys.executable, "-I", str(script), action],
                                    stdin=slave, stdout=slave, stderr=subprocess.PIPE, timeout=5)
            assert result.returncode == 0
        finally:
            os.close(master)
            os.close(slave)

    def check(action, device=fingerprint, retired=None, enrolling=None):
        master, slave = os.openpty()
        try:
            original = termios.tcgetattr(slave)
            command = "verify-replacement" if retired is not None else "verify"
            if enrolling:
                command = "replace" if retired is not None else "register"
            proc = subprocess.Popen([sys.executable, "-I", str(script), command],
                                    stdin=slave, stdout=slave, stderr=subprocess.PIPE)
            try:
                answers = [retired, device] if retired is not None else [device]
                if enrolling:
                    answers = [enrolling, device]
                    if retired is not None:
                        answers = [retired, *answers, "REPLACE"]
                os.write(master, ("\n".join(answers) + "\n").encode())
                if action in ("revoked", "unknown", "still-active"):
                    assert proc.wait(timeout=5) == 2
                    assert b"(Base64)" not in os.read(master, 4096)
                    return
                output = b""
                while not (match := re.search(rb"\(Base64\)[^\n]*\n([0-9a-f]{64})\r?\n", output)):
                    assert select.select([master], [], [], 5)[0]
                    output += os.read(master, 4096)
                assert "60초" in output.decode() and "서명 응답 복사" in output.decode()
                assert re.search(r"서버 시각 \d\d:\d\d:\d\d", output.decode())
                domain = b"enroll" if enrolling and action != "check-only" else b"check"
                message = b"HEJO-Vault-device-" + domain + b"-v1\n" + device.encode() + b"\n" + match[1]
                private = old if device == lost else key
                if action == "old":
                    private = key if device == lost else old
                signature = private.sign(message, ec.ECDSA(hashes.SHA256()))
                responses.append(base64.b64encode(signature))
                if action == "change":
                    devices.register(*_key()[1:])
                elif action == "revoke":
                    devices.revoke(fingerprint)
                snapshot = path.read_bytes() if path.exists() else None
                response = responses[-2] if action == "replay" else responses[-1]
                if action == "malformed":
                    response = base64.b64encode(b"invalid signature")
                assert not termios.tcgetattr(slave)[3] & (termios.ECHO | termios.ECHONL)
                os.write(master, response + b"\n")
                assert proc.wait(timeout=5) == (0 if action == "valid" else 2)
                assert termios.tcgetattr(slave) == original
                while select.select([master], [], [], 0)[0]:
                    output += os.read(master, 4096)
                assert response not in output
                diagnostic = proc.stderr.read()
                assert all(value not in diagnostic for value in (response, match[1], device.encode()))
                if action == "malformed":
                    assert "서명 형식" in diagnostic.decode()
                if action in ("old", "check-only", "replay"):
                    assert "서명이 일치하지 않습니다" in diagnostic.decode()
                if enrolling and action == "valid":
                    assert devices.registered(device)
                    if retired is not None:
                        assert devices.status(retired) == "revoked"
                elif snapshot is None:
                    assert not directory.exists()
                else:
                    assert path.read_bytes() == snapshot
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.communicate()
        finally:
            os.close(master)
            os.close(slave)

    for action in ("malformed", "old", "check-only", "replay", "valid"):
        check(action, lost, enrolling=previous)
    check("valid", lost)
    check("still-active", lost, lost)
    for action in ("old", "check-only", "replay", "change", "valid"):
        check(action, retired=lost, enrolling=public)
    before = path.read_bytes()
    check("revoked", lost)
    check("unknown", fingerprint, _key()[2])
    for action in ("valid", "replay", "old"):
        check(action, retired=lost)
        assert path.read_bytes() == before
    check("change", retired=lost)
    check("revoke")
    assert devices.status(lost) == devices.status(fingerprint) == "revoked"
    check("revoked", fingerprint, lost)
    other, retained = _key()[1:]
    devices.register(other, retained)
    change("revoke", retained, "REVOKE")
    check("revoked", retained)


def test_enrollment_expiry_after_waiting_for_write_lock_preserves_registry(hermes_home):
    devices = VaultDevices(hermes_home)
    old, lost = _key()[1:]
    devices.register(old, lost)
    before = devices.revision
    key, public, fingerprint = _key()

    def sign(nonce):
        payload = f"HEJO-Vault-device-enroll-v1\n{fingerprint}\n{nonce}".encode()
        return base64.b64encode(key.sign(payload, ec.ECDSA(hashes.SHA256()))).decode()

    remaining = iter([True, False])

    def check_time():
        if not next(remaining):
            raise TimeoutError

    with pytest.raises(TimeoutError):
        devices.enroll(public, fingerprint, sign, retire=lost, check_time=check_time)
    assert devices.revision == before
    assert devices.registered(lost)
    assert not devices.registered(fingerprint)


@pytest.mark.parametrize("action", ["status", "revoke"])
def test_device_requires_same_terminal_before_input(hermes_home, monkeypatch, action):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    main = runpy.run_path(str(script))["main"]
    devices = VaultDevices(hermes_home / "hejo_app")
    devices.register(*_key()[1:])
    before = devices.revision
    monkeypatch.setattr(sys, "argv", [str(script), action])
    monkeypatch.setattr("builtins.input", lambda prompt: pytest.fail("unexpected prompt"))
    master, slave = os.openpty()
    with os.fdopen(master, "w") as output, os.fdopen(slave) as terminal:
        monkeypatch.setattr(sys, "stdin", terminal)
        monkeypatch.setattr(sys, "stdout", output)
        with pytest.raises(SystemExit) as error:
            main()
        assert error.value.code == 2
    assert devices.revision == before


def test_verify_rejects_different_terminals_and_timeout(hermes_home, monkeypatch):
    script = Path(__file__).resolve().parents[2] / "scripts/vault/device"
    verify = runpy.run_path(str(script))["verify_registration"]
    devices = VaultDevices(hermes_home / "hejo_app")
    _, public, fingerprint = _key()
    devices.register(public, fingerprint)
    before = devices.revision
    master, slave = os.openpty()
    with os.fdopen(master, "w") as output, os.fdopen(slave) as terminal:
        monkeypatch.setattr(sys, "stdin", terminal)
        monkeypatch.setattr(sys, "stdout", output)
        with pytest.raises(PermissionError):
            verify(devices)
        with os.fdopen(os.dup(slave), "w") as same:
            monkeypatch.setattr(sys, "stdout", same)
            monkeypatch.setattr("builtins.input", lambda prompt: fingerprint)
            monkeypatch.setattr(select, "select", lambda *args: ([], [], []))
            original = termios.tcgetattr(slave)
            with pytest.raises(TimeoutError):
                verify(devices)
            assert termios.tcgetattr(slave) == original
    assert devices.revision == before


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
    private, public, fingerprint = _key()
    _owner_prompt(main, monkeypatch, private, fingerprint)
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
