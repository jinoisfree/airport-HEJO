"""결제 실행기. 거래 원본은 직원 프로필에 결속된 OrderProvider만 만든다.

승인 트랜잭션(pending 행 조건부 갱신·order_key 선점·감사 running)은 호출자가
먼저 커밋한다. 이 모듈은 커밋 뒤의 재조회·재검증과 한 번의 제출, 재시작 뒤
조회만 맡는다. 거래 내용과 실행 키는 저장하지 않는다(실행 키는 유도한다).
"""

import hashlib
import json
import re
import unicodedata
from typing import Callable, Protocol

from ..vault_types import _https_origin
from .vault_payment import PaymentTarget, matches_execution

TRADE_FIELDS = ("origin", "instrumentRef", "last4", "targetDigest", "payee", "product", "currency", "amountMinor")
FILL_TARGET_FIELDS = ("origin", "instrumentRef", "last4", "targetDigest")
FILL_BLANK_FIELDS = ("pendingRef", "payee", "product", "currency", "amountMinor")

_ORDER_PREFIX = "HEJO-pay-order-v1"
_ATTEMPT_PREFIX = "HEJO-pay-attempt-v1"
_HEX64 = re.compile("[0-9a-f]{64}")
_RESULTS = {"confirmed": "succeeded", "changed": "failed", "expired": "failed"}


class OrderProvider(Protocol):
    def snapshot(self) -> dict:
        """{order_id, version, expires, *TRADE_FIELDS}. 실패하면 TimeoutError."""

    def target(self) -> PaymentTarget:
        """지금 관측한 브라우저 대상."""

    def submit(self, key: str, order: dict, deadline: int) -> str:
        """"confirmed"·"changed"·"expired". 같은 키의 재제출은 원래 결과(멱등). 응답 없으면 TimeoutError."""

    def lookup(self, key: str) -> str:
        """"confirmed"·"changed"·"expired"·"unknown"."""


def order_ref(order: dict, nonce: str) -> str:
    """주문 ID·버전까지 포함한 거래 원본을 서명 대상 pendingRef에 결속한다."""
    data = json.dumps([nonce, order], sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(data).hexdigest()


def _text(value, *, limit: int = 1024) -> bool:
    return (isinstance(value, str) and bool(value.strip()) and value.isprintable()
            and unicodedata.is_normalized("NFC", value) and len(value.encode()) <= limit)


def order_key(server_id: str, profile: str, origin: str, order_id: str) -> str:
    """거래 키. 각 값을 4바이트 빅엔디언 길이 접두로 이은 바이트의 16진수다."""
    result = bytearray()
    for part in (_ORDER_PREFIX, server_id, profile, origin, order_id):
        if not _text(part):
            raise ValueError
        data = part.encode()
        result.extend(len(data).to_bytes(4, "big"))
        result.extend(data)
    return bytes(result).hex()


def order_key_hash(key: str) -> str:
    if not isinstance(key, str) or not key:
        raise ValueError
    return hashlib.sha256(key.encode()).hexdigest()


def attempt_key(key_hash: str) -> str:
    """제공자 실행 키. 저장하지 않고 거래 키 해시에서 다시 유도한다."""
    if not isinstance(key_hash, str) or not _HEX64.fullmatch(key_hash):
        raise ValueError
    return hashlib.sha256((_ATTEMPT_PREFIX + key_hash).encode()).hexdigest()


def _valid_order(order) -> bool:
    if not isinstance(order, dict):
        return False
    if not _text(order.get("order_id")) or order["order_id"] != order["order_id"].strip():
        return False
    for field in ("version", "expires"):
        if type(order.get(field)) is not int or not 0 < order[field] < 2**53:
            return False
    return _valid_trade({k: order.get(k) for k in TRADE_FIELDS}, execute=True)


def _valid_trade(fields: dict, *, execute: bool) -> bool:
    if not _https_origin(fields.get("origin")) or not _text(fields.get("instrumentRef")):
        return False
    if not isinstance(fields.get("last4"), str) or not re.fullmatch("[0-9]{4}", fields["last4"]):
        return False
    if not isinstance(fields.get("targetDigest"), str) or not _HEX64.fullmatch(fields["targetDigest"]):
        return False
    if not execute:
        return True
    amount = fields.get("amountMinor")
    return (all(_text(fields.get(k)) for k in ("payee", "product", "currency"))
            and isinstance(amount, str) and re.fullmatch("[1-9][0-9]*", amount) is not None
            and len(amount) <= 1024)


class PaymentExecutor:
    def prepare_execute(self, identity: dict, provider: OrderProvider, *, store, server_id: str,
                        nonce: str) -> dict | None:
        """요청 발행 전 거래 필드를 제공자 원본으로만 확정한다. 표시할 수 없으면 None.

        반환: {fields(서명 필드), order(스냅샷), order_key, order_key_hash, expires(주문 기한)}.
        """
        try:
            profile = identity["profile"]
            if not _text(profile) or not _text(nonce):
                return None
            order = provider.snapshot()
            if not _valid_order(order):
                return None
            target = provider.target()
            if (not isinstance(target, PaymentTarget) or target.profile != profile
                    or target.digest(order["origin"]) != order["targetDigest"]):
                return None
            key = order_key(server_id, profile, order["origin"], order["order_id"])
            if store.vault_claimed(key):
                return None
        except Exception:
            return None
        fields = {k: order[k] for k in TRADE_FIELDS}
        fields.update(operation="execute", pendingRef=order_ref(order, nonce))
        return dict(fields=fields, order=dict(order), order_key=key, order_key_hash=order_key_hash(key),
                    expires=order["expires"])

    def prepare_fill(self, target_fields: dict) -> dict | None:
        """fill 서명 필드. 거래 필드는 빈 문자열이며 OrderProvider를 쓰지 않는다."""
        if not isinstance(target_fields, dict):
            return None
        fields = {k: target_fields.get(k) for k in FILL_TARGET_FIELDS}
        if not _valid_trade(fields, execute=False):
            return None
        fields.update({k: "" for k in FILL_BLANK_FIELDS}, operation="fill")
        return fields

    def attempt(self, item: dict, signature: str, provider: OrderProvider, devices, *, source: dict,
                now_fn: Callable[[], float], expected_hash: str | None = None) -> str:
        """재조회·재검증 뒤 일치할 때만 한 번 제출하고 제공자 결과를 그대로 돌려준다.

        검증 실패는 "changed", 기한 경과는 "expired"(둘 다 제출 0). 제공자 예외는 전파한다.
        expected_hash(승인 때 pending payload "order"에 넣은 거래 키 해시)가 있으면
        재조회한 주문의 거래 키 해시와 같아야 한다.
        """
        if not isinstance(item, dict) or item.get("operation") != "execute":
            return "changed"
        current = provider.snapshot()
        target = provider.target()
        with devices.registration(item["server"], item["device"]) as active:
            now = now_fn()
            if now >= item["expires"]:
                return "expired"
            if not active or not isinstance(current, dict) or not _valid_order(current):
                return "changed"
            if not matches_execution(item, target=target, current=current, source=source, devices=devices,
                                     signature=signature, pending_ref=order_ref(current, item["nonce"]), now=now):
                return "changed"
            key_hash = order_key_hash(order_key(item["server"], item["profile"], item["origin"], current["order_id"]))
            if expected_hash is not None and key_hash != expected_hash:
                return "changed"
            return provider.submit(attempt_key(key_hash), current, item["expires"])

    def execute(self, item: dict, signature: str, provider: OrderProvider, devices, *, source: dict,
                now_fn: Callable[[], float], expected_hash: str | None = None) -> str:
        """승인 트랜잭션 커밋 뒤 호출한다. 재시도하지 않는다."""
        if not isinstance(item, dict) or item.get("operation") != "execute":
            return "failed"
        try:
            result = self.attempt(item, signature, provider, devices, source=source, now_fn=now_fn,
                                  expected_hash=expected_hash)
        except Exception:
            return "unknown"
        return _RESULTS.get(result, "unknown") if isinstance(result, str) else "unknown"

    def reconcile(self, key_hash: str, provider: OrderProvider) -> str:
        """재시작 뒤 같은 실행 키로 조회만 한다. 제출하지 않는다."""
        try:
            result = provider.lookup(attempt_key(key_hash))
        except Exception:
            return "unknown"
        return _RESULTS.get(result, "unknown") if isinstance(result, str) else "unknown"
