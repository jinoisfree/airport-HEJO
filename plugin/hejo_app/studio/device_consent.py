"""등록된 기기의 서명으로 변경 하나를 승인한다(계약 6절 **기기 서명**). 서버는 서명을 만들지 않고 확인만 한다."""
import base64
import hashlib
import json
import os
import secrets
import time
from threading import Lock
from typing import Callable
from urllib.parse import urlsplit

from ..errors import ApiError
from . import device_check
from .consent import fingerprint
from .device_check import Passkey
from .guard import require
from .service import matches

_SECONDS = 60
_MAX_TICKETS = 64
_MAC_FIELDS = {"device", "nonce", "expires", "signature"}
_RESPONSE_FIELDS = {"authenticator_data", "client_data"}
_PASSKEY_FIELDS = _MAC_FIELDS | _RESPONSE_FIELDS
_HEX = r"[a-f0-9]{64}"
_SIGNATURE = r"[A-Za-z0-9+/]{1,128}={0,2}"
_RESPONSE = r"[A-Za-z0-9+/]{1,4096}={0,2}"
_AUTHENTICATOR_SIZE = 37    # 주소 이름의 해시 32바이트, 표시 1바이트, 서명 횟수 4바이트
_USER_VERIFIED = 0x01 | 0x04  # 사용자가 기기 앞에 있음(UP)과 Face ID 등으로 확인함(UV)


def _check(condition) -> None:
    if not condition:
        raise ApiError(403, "forbidden", "이 기기의 서명을 확인하지 못했습니다.", {})


def signed_text(device: str, digest: str, nonce: str, expires: int) -> str:
    return f"HEJO-Studio-consent-v1\n{device}\n{digest}\n{nonce}\n{expires}"


def _decoded(text: str) -> bytes:
    try:
        return base64.b64decode(text, validate=True)
    except ValueError:
        return b""


def _unique(pairs: list[tuple]) -> dict:
    found = dict(pairs)
    if len(found) != len(pairs):
        raise ValueError("같은 키가 두 번 있습니다.")
    return found


def _asserted(origin: str, text: str, proof: dict) -> bytes:
    """passkey가 서명한 바이트(WebAuthn). 이 글, 등록된 주소, 사용자 확인 가운데 하나라도 다르면 403이다.

    서명 횟수는 보지 않는다. 동기화되는 passkey는 늘 0이고, 재사용은 일회 번호가 막는다.
    """
    authenticator, client = _decoded(proof["authenticator_data"]), _decoded(proof["client_data"])
    try:
        said = json.loads(client.decode(), object_pairs_hook=_unique)
    except (ValueError, RecursionError):
        said = None
    challenge = base64.urlsafe_b64encode(hashlib.sha256(text.encode()).digest()).decode().rstrip("=")
    _check(isinstance(said, dict) and said.get("type") == "webauthn.get" and said.get("challenge") == challenge)
    _check(said.get("origin") == origin and not said.get("crossOrigin"))
    _check(len(authenticator) >= _AUTHENTICATOR_SIZE)
    _check(authenticator[:32] == hashlib.sha256(urlsplit(origin).hostname.encode()).digest())
    _check(authenticator[32] & _USER_VERIFIED == _USER_VERIFIED)
    return authenticator + hashlib.sha256(client).digest()


class DeviceConsent:
    """일회 번호는 메모리에만 둔다. 다시 시작하면 받아 둔 번호는 모두 무효다."""

    def __init__(self, *, clock: Callable[[], float] = time.time,
                 registry: Callable[[], device_check.Registry] = device_check.read_registry):
        self._clock = clock
        self._registry = registry
        self._tickets: dict[str, int] = {}
        self._lock = Lock()

    def issue(self) -> dict:
        now = self._clock()
        with self._lock:
            self._tickets = {nonce: end for nonce, end in self._tickets.items() if now < end}
            require(len(self._tickets) < _MAX_TICKETS, 503)
            nonce, expires = secrets.token_hex(32), int(now) + _SECONDS
            self._tickets[nonce] = expires
        return dict(nonce=nonce, expires=expires, devices=self.devices(), uid=os.geteuid(), gid=os.getegid())

    def devices(self) -> list[dict]:
        return [dict(id=name, kind="passkey", credential_id=device.credential_id, origin=device.origin)
                if isinstance(device, Passkey) else dict(id=name, kind="mac")
                for name, device in self._registry().devices.items()]

    def problem(self, *, passkey: bool = False) -> str | None:
        """지금 어느 기기로도 서명을 받을 수 없는 까닭. 버튼은 맥만 서명하므로 말로 지시한 푸시만 passkey=True로 묻는다."""
        registry = self._registry()
        if registry.too_many:
            return "too_many_devices"
        usable = any(passkey or not isinstance(device, Passkey) for device in registry.devices.values())
        return None if usable else "no_device"

    def verify(self, profile: str, operation: str, body: dict, proof: dict | None, *, passkey: bool = False) -> bool:
        """그 변경에 대한 서명이면 True다. 모양이 틀리면 422, 그 밖은 모두 403이다.

        passkey=True는 말로 지시한 푸시에서만 준다. 그때도 지시한 글의 id가 서명에 들어 있어야 passkey를 받는다.
        """
        _check(proof is not None)
        require(isinstance(proof, dict) and proof.keys() in (_MAC_FIELDS, _PASSKEY_FIELDS))
        require(matches(proof["device"], _HEX) and matches(proof["nonce"], _HEX))
        require(type(proof["expires"]) is int and matches(proof["signature"], _SIGNATURE))
        require(all(matches(proof[name], _RESPONSE) for name in proof.keys() & _RESPONSE_FIELDS))
        digest = fingerprint(profile, operation, body)
        with self._lock:
            # 뒤의 확인에서 거절돼도 이 번호는 이미 쓴 것이다.
            expires = self._tickets.pop(proof["nonce"], None)
        _check(expires is not None and proof["expires"] == expires and self._clock() < expires)
        registry = self._registry()
        device = registry.devices.get(proof["device"])
        _check(not registry.too_many and device is not None)
        if isinstance(device, Passkey):
            _check(passkey and operation == "push" and isinstance(body["message_id"], str))
            _check(proof.keys() == _PASSKEY_FIELDS)
            text = signed_text("passkey", digest, proof["nonce"], expires)
            key, message = device.key, _asserted(device.origin, text, proof)
        else:
            _check(proof.keys() == _MAC_FIELDS)
            key, message = device, signed_text(proof["device"], digest, proof["nonce"], expires).encode()
        _check(device_check.verify(key, message, _decoded(proof["signature"])))
        return True
