"""가계부 거래의 추가·수정·삭제와 취소 잔액 검증. 저장은 호출자가 맡는다."""

from __future__ import annotations

import re
import secrets
from datetime import datetime, timedelta, timezone
from decimal import Decimal

from .finance_parser import MINOR_DIGITS

_DEFAULTS = {
    "kind": "approve", "merchant": "", "card": "", "amount": "", "currency": "KRW",
    "occurred_at": "", "category": "미분류", "memo": "", "installments": "1",
    "rate": "", "original_id": "", "inbox_id": "",
}


def _index(transactions: list[dict], key: str) -> int:
    for i, row in enumerate(transactions):
        if row["id"] == key:
            return i
    raise ValueError("unknown transaction")


def _positive(value: str) -> str:
    if not re.fullmatch("[0-9]{1,18}", value) or int(value) == 0:
        raise ValueError("expected a positive integer")
    return str(int(value))


def _matches(approval: dict, cancel: dict) -> bool:
    return (
        approval["kind"] == "approve"
        and all(approval[k] == cancel[k] for k in ("merchant", "card", "currency"))
        and datetime.fromisoformat(approval["occurred_at"]) <= datetime.fromisoformat(cancel["occurred_at"])
    )


def _link(transactions: list[dict], row: dict, supplied: dict) -> None:
    # 수정하는 취소 건의 종전 금액을 제외하고, 원거래별로 이미 취소된 금액을 센다.
    used: dict[str, int] = {}
    for item in transactions:
        if item["kind"] == "cancel" and item["id"] != row["id"]:
            key = item["original_id"]
            used[key] = used.get(key, 0) + int(item["amount"])

    if row["original_id"]:
        original = transactions[_index(transactions, row["original_id"])]
        for field in ("merchant", "card", "currency"):
            if not supplied.get(field):
                row[field] = original[field]
        if original["id"] == row["id"] or not _matches(original, row):
            raise ValueError("invalid original")
    else:
        matches = [
            item for item in transactions
            if item["id"] != row["id"] and _matches(item, row)
            and int(item["amount"]) - used.get(item["id"], 0) >= int(row["amount"])
        ]
        if len(matches) != 1:
            raise ValueError("ambiguous original")
        original = matches[0]
        row["original_id"] = original["id"]
    if used.get(original["id"], 0) + int(row["amount"]) > int(original["amount"]):
        raise ValueError("insufficient balance")
    for field in ("rate", "installments", "category"):
        if not supplied.get(field):
            row[field] = original[field]
    if row["rate"] != original["rate"]:
        raise ValueError("conflicting rate")


def save(transactions: list[dict], fields: dict) -> dict:
    """변경할 행과 모든 관련 취소를 먼저 검증하고 성공한 경우에만 반영한다."""
    if not isinstance(fields, dict) or not all(isinstance(v, str) for v in fields.values()):
        raise ValueError("expected strings")
    key = fields.get("id")
    index = _index(transactions, key) if key else None
    old = transactions[index] if index is not None else {}
    supplied = {k: fields[k].strip() for k in _DEFAULTS if k in fields}
    row = {**_DEFAULTS, **old, **supplied, "type": "transaction", "id": key or secrets.token_hex(16)}
    instant = datetime.fromisoformat(row["occurred_at"])
    if instant.tzinfo is None:
        raise ValueError("missing timezone")
    try:
        instant.astimezone(timezone(timedelta(hours=9)))
    except OverflowError as exc:
        raise ValueError("timestamp outside Korean calendar") from exc
    row["amount"] = _positive(row["amount"])
    row["installments"] = _positive(row["installments"] or "1")
    row["category"] = row["category"] or "미분류"
    if row["kind"] == "cancel":
        _link(transactions, row, {**old, **supplied})
    elif row["kind"] != "approve" or row["original_id"]:
        raise ValueError("invalid kind or original")
    if not row["merchant"] or row["currency"] not in MINOR_DIGITS:
        raise ValueError("missing merchant or invalid currency")
    rate = row["rate"]
    if rate and (row["currency"] == "KRW" or not re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,12})?", rate)
                 or Decimal(rate) <= 0):
        raise ValueError("invalid rate")
    if index is None:
        transactions.append(row)
    else:
        linked = [item for item in transactions if item["original_id"] == key]
        if (any(not _matches(row, c) or c["rate"] != rate for c in linked)
                or sum(int(c["amount"]) for c in linked) > int(row["amount"])):
            raise ValueError("conflicting cancellations")
        transactions[index] = row
    return row


def validate(transactions: list[dict]) -> None:
    """취소가 가리키는 원거래가 있고 서로 맞으며 취소 합계가 원거래 금액을 넘지 않는지. 행을 통째로 되돌린 뒤에 쓴다."""
    by_id = {row["id"]: row for row in transactions}
    used: dict[str, int] = {}
    for row in transactions:
        if row["kind"] != "cancel":
            continue
        original = by_id.get(row["original_id"])
        if original is None or not _matches(original, row) or original["rate"] != row["rate"]:
            raise ValueError("invalid original")
        used[original["id"]] = used.get(original["id"], 0) + int(row["amount"])
        if used[original["id"]] > int(original["amount"]):
            raise ValueError("insufficient balance")


def delete(transactions: list[dict], id: str) -> None:
    index = _index(transactions, id)
    if any(row["original_id"] == id for row in transactions):
        raise ValueError("linked cancellations")
    del transactions[index]
