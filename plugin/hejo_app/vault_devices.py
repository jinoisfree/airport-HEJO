"""서버 소유자가 로컬에서 관리하는 HEJO 금고 승인 기기. 웹 요청은 읽기만 한다."""

from __future__ import annotations

import base64
import fcntl
import hashlib
import json
import os
import re
import secrets
import stat
import tempfile
from collections.abc import Callable
from contextlib import contextmanager
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

_ID = re.compile("[0-9a-f]{64}")


def _decode(value: str) -> bytes:
    if not isinstance(value, str):
        raise ValueError("Base64")
    raw = base64.b64decode(value, validate=True)
    if base64.b64encode(raw).decode("ascii") != value:
        raise ValueError("Base64")
    return raw


def _public_key(encoded: str, fingerprint: str) -> ec.EllipticCurvePublicKey:
    raw = _decode(encoded)
    if len(raw) != 65 or raw[0] != 4 or hashlib.sha256(raw).hexdigest() != fingerprint:
        raise ValueError("기기 공개키와 지문을 확인하세요.")
    return ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), raw)


def _check_owner(info: os.stat_result, *, directory: bool) -> None:
    if directory:
        safe = stat.S_ISDIR(info.st_mode) and not info.st_mode & 0o022
    else:
        safe = stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and not info.st_mode & 0o077
    if not safe or info.st_uid != os.geteuid():
        raise PermissionError("기기 등록 경로의 소유자와 권한을 확인하세요.")


def _unique_fields(pairs: list[tuple[str, object]]) -> dict[str, object]:
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("중복된 기기 등록 정보")
    return fields


class VaultDevices:
    def __init__(self, directory: Path):
        self._path = directory / "vault-devices.json"

    def _read(self) -> tuple[str, dict[str, str | None], bytes]:
        _check_owner(self._path.parent.lstat(), directory=True)
        fd = os.open(self._path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            _check_owner(os.fstat(fd), directory=False)
            raw = stream.read()
            data = json.loads(raw, object_pairs_hook=_unique_fields)
        if not isinstance(data, dict) or data.keys() != {"server", "devices"}:
            raise ValueError("기기 등록 파일 형식 오류")
        server, devices = data["server"], data["devices"]
        if not isinstance(server, str) or not _ID.fullmatch(server) or not isinstance(devices, dict):
            raise ValueError("기기 등록 정보 오류")
        for device, encoded in devices.items():
            if not _ID.fullmatch(device):
                raise ValueError("기기 식별자 오류")
            if encoded is not None:
                _public_key(encoded, device)
        return server, devices, raw

    @property
    def revision(self) -> str:
        return self._revision(require_active=False)

    @property
    def active_revision(self) -> str:
        return self._revision(require_active=True)

    def _revision(self, *, require_active: bool) -> str:
        try:
            _, devices, raw = self._read()
        except (OSError, ValueError, RecursionError):
            return ""
        if require_active and not any(devices.values()):
            return ""
        return hashlib.sha256(raw).hexdigest()

    @property
    def server_id(self) -> str:
        try:
            return self._read()[0]
        except (OSError, ValueError, RecursionError):
            return ""

    def _lookup(self, device: str) -> ec.EllipticCurvePublicKey | None:
        if not isinstance(device, str) or not _ID.fullmatch(device):
            return None
        try:
            encoded = self._read()[1].get(device)
            return _public_key(encoded, device) if encoded else None
        except (OSError, ValueError, RecursionError):
            return None

    def registered(self, device: str) -> bool:
        return self._lookup(device) is not None

    def registration_summary(self) -> tuple[bool, bool]:
        """한 번 검증한 등록부에서 활성 기기와 폐기 이력 유무만 반환한다."""
        _, devices, _ = self._read()
        return any(devices.values()), None in devices.values()

    def status(self, fingerprint: str) -> str:
        """소유자 조회용. 등록부를 검증할 수 없으면 미등록으로 간주하지 않는다."""
        if not isinstance(fingerprint, str) or not _ID.fullmatch(fingerprint):
            raise ValueError("기기 지문을 확인하세요.")
        _, devices, _ = self._read()
        if fingerprint not in devices:
            return "unknown"
        return "revoked" if devices[fingerprint] is None else "active"

    @contextmanager
    def registration(self, server: str, device: str):
        """등록 변경과 승인 소비 순서를 같은 디렉터리 잠금으로 정한다."""
        fd = os.open(self._path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_SH)
            yield self.server_id == server and self.registered(device)
        finally:
            os.close(fd)

    @staticmethod
    def _verify(key: ec.EllipticCurvePublicKey | None, payload: bytes, signature: str) -> bool:
        if key is None:
            return False
        try:
            key.verify(_decode(signature), payload, ec.ECDSA(hashes.SHA256()))
        except (ValueError, InvalidSignature):
            return False
        return True

    def verify(self, device: str, payload: bytes, signature: str) -> bool:
        return self._verify(self._lookup(device), payload, signature)

    def enroll(self, public_key: str, fingerprint: str, respond: Callable[[str], str],
               *, retire: str | None = None, check_time: Callable[[], None]) -> None:
        """사용자 응답을 기다리는 동안 쓰기 잠금을 잡지 않는다."""
        key = _public_key(public_key, fingerprint)
        try:
            _, devices, raw = self._read()
        except FileNotFoundError:
            devices, raw = {}, b""
        if fingerprint in devices or (retire is not None and not devices.get(retire)):
            raise ValueError("등록 또는 폐기 대상을 확인하세요.")
        nonce = secrets.token_hex(32)
        message = f"HEJO-Vault-device-enroll-v1\n{fingerprint}\n{nonce}".encode()
        if not self._verify(key, message, respond(nonce)):
            raise ValueError("기기 등록 서명을 확인하세요.")
        check_time()

        def guard(current: bytes) -> None:
            if current != raw:
                raise ValueError("기기 등록부가 변경되었습니다.")
            check_time()

        self._change(fingerprint, public_key, retire=retire, guard=guard)

    def register(self, public_key: str, fingerprint: str) -> None:
        _public_key(public_key, fingerprint)
        self._change(fingerprint, public_key)

    def revoke(self, fingerprint: str) -> None:
        self._change(fingerprint, None)

    def replace(self, old_fingerprint: str, public_key: str, fingerprint: str) -> None:
        if not isinstance(old_fingerprint, str) or not _ID.fullmatch(old_fingerprint):
            raise ValueError("폐기 대상의 지문을 확인하세요.")
        _public_key(public_key, fingerprint)
        self._change(fingerprint, public_key, retire=old_fingerprint)

    def _change(self, device: str, encoded: str | None,
                *, retire: str | None = None, guard: Callable[[bytes], None] | None = None) -> None:
        directory = self._path.parent
        can_create = encoded is not None and retire is None
        if can_create:
            directory.mkdir(mode=0o700, exist_ok=True)
        # 상태 파일 자체는 교체되므로 고정된 상위 디렉터리에서 쓰기를 직렬화한다.
        fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            _check_owner(os.fstat(fd), directory=True)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                server, devices, raw = self._read()
            except FileNotFoundError:
                if not can_create:
                    raise
                server, devices, raw = secrets.token_hex(32), {}, b""
            if guard is not None:
                guard(raw)
            if encoded is None or retire is not None:
                target = device if encoded is None else retire
                if target is None or not devices.get(target):
                    raise ValueError("등록된 기기가 없습니다.")
                # 폐기 지문은 남겨 두고 같은 키를 다시 등록하지 못하게 한다.
                devices[target] = None
            if encoded is not None:
                if device in devices:
                    raise ValueError("이미 등록 또는 폐기한 기기입니다.")
                devices[device] = encoded
            with tempfile.NamedTemporaryFile(dir=directory, mode="w", delete=False) as stream:
                temporary = Path(stream.name)
                try:
                    json.dump({"server": server, "devices": devices}, stream)
                    stream.flush()
                    os.fsync(stream.fileno())
                    os.replace(temporary, self._path)
                    os.fsync(fd)
                    # 배타 잠금을 풀기 전에 서버와 폐기 이력을 포함한 전체 상태를 대조한다.
                    saved_server, saved_devices, _ = self._read()
                    if (saved_server, saved_devices) != (server, devices):
                        raise OSError("기기 등록 변경 결과를 확인할 수 없습니다.")
                finally:
                    temporary.unlink(missing_ok=True)
        finally:
            os.close(fd)
