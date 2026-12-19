"""비밀 입력 실행기(계획 3절 3·4번). 기본은 거부다.

비밀이 문서에 있는 동안 실행기 밖의 모든 읽기와 승인 없는 제출을 브라우저가
배타 기능으로 막는다고 공개 인터페이스로 보증한 어댑터만 ``exclusive_fill``
능력을 선언한다. 이 능력이 없으면 비밀을 읽기 전에 ``"blocked"``를 반환한다.

현재 판정: 설치된 Ego Lite 공개 SDK와 Hermes 미리보기에는 그런 기능이 없다.
그래서 Ego 어댑터는 이 능력을 선언하지 않으며 실사용 입력은 차단된다.

어댑터 규약(시험 전용 대역만 ``exclusive_fill``을 선언한다):

- ``capabilities``: frozenset[str]
- ``current(spec) -> PaymentTarget``: 입력 직전 직원·창·탭·문서·탐색 세대·전체 URL·필드를 다시 읽는다.
- ``fill_field(target, secret) -> bool``: 배타 상태에서 해당 필드에 한 번 입력한다. 제출하지 않는다.

이 모듈은 제출 함수를 부르지 않는다. ``"filled"``는 입력 성공일 뿐 로그인 성공이 아니다.
비밀 바이트는 로그·예외·반환값·repr에 넣지 않고 사용 직후 0으로 덮어쓴다.
"""

from __future__ import annotations

import hmac
import logging
import re
import threading
from dataclasses import dataclass, field
from typing import Callable, Optional

from ..vault_types import _https_origin
from .vault_payment import PaymentTarget

log = logging.getLogger("hejo_app")

EXCLUSIVE_FILL = "exclusive_fill"
FILLED = "filled"
BLOCKED = "blocked"

_DIGEST = re.compile("[0-9a-f]{64}")


@dataclass(frozen=True, repr=False)
class FillSpec:
    """승인 시 고정한 입력 대상. approved는 PaymentTarget.digest(origin) 값이다."""

    staff: str
    window: str
    tab: str
    document: str
    navigation: int
    url: str
    field: str
    origin: str
    approved: str
    _claim: list = field(default_factory=list, compare=False)

    def target(self) -> PaymentTarget:
        return PaymentTarget(self.staff, self.window, self.tab, self.document,
                             self.navigation, self.url, self.field)

    def __repr__(self) -> str:  # URL 원문도 로그에 남기지 않는다.
        return "FillSpec(<redacted>)"


_claim_lock = threading.Lock()


def _claim_once(spec: FillSpec) -> bool:
    with _claim_lock:
        if spec._claim:
            return False
        spec._claim.append(True)
        return True


def _wipe(secret) -> None:
    if isinstance(secret, bytearray):
        for i in range(len(secret)):
            secret[i] = 0


def _matches(spec: FillSpec, target) -> bool:
    """HTTPS 정확한 출처와 승인 해시 일치를 확인한다. 실패 사유는 반환하지 않는다."""
    if not isinstance(target, PaymentTarget):
        return False
    try:
        digest = target.digest(spec.origin)
    except (ValueError, TypeError, AttributeError):
        return False
    return hmac.compare_digest(digest, spec.approved)


def _has_exclusive(adapter) -> bool:
    caps = getattr(adapter, "capabilities", None)
    return isinstance(caps, frozenset) and EXCLUSIVE_FILL in caps


def fill(adapter, target_spec: FillSpec, read_secret: Callable[[], Optional[bytearray]]) -> str:
    """승인된 대상에 비밀을 한 번 입력한다. 반환은 "filled" 또는 "blocked"뿐이다.

    read_secret은 vault_cli.read_field(manager, profile, item_ref, field)를 감싼
    인자 없는 콜러블이며 bytearray 또는 None을 돌려준다.
    """
    # 1) 배타 기능이 없으면 비밀을 읽기 전에 거부한다(read_field 0, 입력 0).
    if not _has_exclusive(adapter):
        log.info("vault_fill blocked: no_exclusive_fill")
        return BLOCKED
    if (not isinstance(target_spec, FillSpec) or not _https_origin(target_spec.origin)
            or not isinstance(target_spec.approved, str) or not _DIGEST.fullmatch(target_spec.approved)
            or not _matches(target_spec, target_spec.target())):
        log.info("vault_fill blocked: spec")
        return BLOCKED
    if not _claim_once(target_spec):
        log.info("vault_fill blocked: reused")
        return BLOCKED

    # 2) 비밀을 읽기 전에 현재 대상을 한 번 확인한다(불일치면 read_field 0).
    try:
        if not _matches(target_spec, adapter.current(target_spec)):
            log.info("vault_fill blocked: target")
            return BLOCKED
    except Exception as exc:  # noqa: BLE001 - 어댑터 메시지는 남기지 않는다
        log.info("vault_fill blocked: current %s", type(exc).__name__)
        return BLOCKED

    secret = None
    try:
        try:
            secret = read_secret()
        except Exception as exc:  # noqa: BLE001
            log.info("vault_fill blocked: read %s", type(exc).__name__)
            return BLOCKED
        if not isinstance(secret, bytearray) or not secret:
            log.info("vault_fill blocked: secret")
            return BLOCKED
        # 3) 입력 직전 다시 읽어 대조한다.
        try:
            current = adapter.current(target_spec)
        except Exception as exc:  # noqa: BLE001
            log.info("vault_fill blocked: current %s", type(exc).__name__)
            return BLOCKED
        if not _matches(target_spec, current):
            log.info("vault_fill blocked: target")
            return BLOCKED
        # 4) 한 번만 입력한다. 제출은 하지 않는다.
        try:
            done = adapter.fill_field(current, secret) is True
        except Exception as exc:  # noqa: BLE001
            log.info("vault_fill blocked: fill %s", type(exc).__name__)
            return BLOCKED
        log.info("vault_fill %s", FILLED if done else BLOCKED)
        return FILLED if done else BLOCKED
    finally:
        _wipe(secret)
