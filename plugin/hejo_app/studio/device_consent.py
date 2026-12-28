"""등록된 기기의 서명으로 변경 하나를 승인한다(계약 6절 **기기 서명**). 서버는 서명을 만들지 않고 확인만 한다."""
import base64
import os
import secrets
import time
from threading import Lock
from typing import Callable

from ..errors import ApiError
from . import device_check
from .consent import fingerprint
from .guard import require
from .service import matches

_SECONDS = 60
_MAX_TICKETS = 64
_HEX = r"[a-f0-9]{64}"
_SIGNATURE = r"[A-Za-z0-9+/]{1,128}={0,2}"


def _check(condition) -> None:
    if not condition:
        raise ApiError(403, "forbidden", "이 기기의 서명을 확인하지 못했습니다.", {})


def signed_text(device: str, digest: str, nonce: str, expires: int) -> str:
    return f"HEJO-Studio-consent-v1\n{device}\n{digest}\n{nonce}\n{expires}"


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
        return [dict(id=device, kind="mac") for device in self._registry().devices]

    def problem(self) -> str | None:
        """지금 어느 기기로도 서명을 받을 수 없는 까닭."""
        registry = self._registry()
        if registry.too_many:
            return "too_many_devices"
        return None if registry.devices else "no_device"

    def verify(self, profile: str, operation: str, body: dict, proof: dict | None) -> bool:
        """그 변경에 대한 서명이면 True다. 모양이 틀리면 422, 그 밖은 모두 403이다."""
        _check(proof is not None)
        require(isinstance(proof, dict) and proof.keys() == {"device", "nonce", "expires", "signature"})
        require(matches(proof["device"], _HEX) and matches(proof["nonce"], _HEX))
        require(type(proof["expires"]) is int and matches(proof["signature"], _SIGNATURE))
        digest = fingerprint(profile, operation, body)
        with self._lock:
            # 뒤의 확인에서 거절돼도 이 번호는 이미 쓴 것이다.
            expires = self._tickets.pop(proof["nonce"], None)
        _check(expires is not None and proof["expires"] == expires and self._clock() < expires)
        registry = self._registry()
        key = registry.devices.get(proof["device"])
        _check(not registry.too_many and key is not None)
        try:
            signature = base64.b64decode(proof["signature"], validate=True)
        except ValueError:
            signature = b""
        text = signed_text(proof["device"], digest, proof["nonce"], expires)
        _check(device_check.verify(key, text.encode(), signature))
        return True
