"""원화·포인트 이동의 증감액을 확정하고 저장 전에 원장 무결성을 검증한다."""

from __future__ import annotations

import re
import secrets

from .finance_accounts import _instant

_FIELDS = ("account_id", "kind", "amount", "occurred_at", "peer_id", "merchant",
           "installments", "original_id", "points_id", "points_amount", "inbox_id")
_DESTINATION = {"transfer": "bank", "topup": "wallet", "payment": "credit"}
_LEGS = (("account_id", "delta"), ("peer_id", "peer_delta"), ("points_id", "points_delta"))


def _integer(value: str) -> int:
    if not re.fullmatch(r"[0-9]{1,18}", value):
        raise ValueError("invalid integer")
    return int(value)


def _manual(rows: list[dict], key: str) -> dict:
    row = next((item for item in rows if item["id"] == key), None)
    if not row or row.get("link_id") or row.get("inbox_id") or row["kind"] == "adjustment":
        raise ValueError("expected unlinked manual movement")
    return row


def _refund(row: dict, rows: list[dict]) -> dict:
    original = next((item for item in rows if item["id"] == row["original_id"]), None)
    if not original or original["kind"] != "purchase" or original["account_id"] != row["account_id"]:
        raise ValueError("invalid original purchase")
    # 부분 취소 시 포인트 반환액은 명시한다. 마지막 취소에서는 남은 포인트도 복구한다.
    previous = [item for item in rows if item.get("original_id") == original["id"]
                and item["id"] != row["id"]]
    paid = sum(int(item["amount"]) for item in previous) + int(row["amount"])
    if paid == int(original["amount"]) and not int(row["points_amount"]):
        restored = sum(int(item["points_amount"]) for item in previous)
        row["points_amount"] = str(int(original["points_amount"]) - restored)
    if int(row["points_amount"]) and not row["points_id"]:
        row["points_id"] = original["points_id"]
    if not row["merchant"]:
        row["merchant"] = original["merchant"]
    return original


def _post(row: dict, account: dict, accounts: dict, prior: dict) -> None:
    kind, source = row["kind"], account["kind"]
    amount, points = int(row["amount"]), int(row["points_amount"])
    delta = peer_delta = spending = points_delta = 0
    if kind in ("purchase", "refund") and source in ("bank", "credit", "debit", "wallet"):
        sign = 1 if kind == "purchase" else -1
        spending = sign * amount
        points_delta = -sign * points
        if source == "debit":
            # 카드 연결 변경 후에도 수정과 취소는 기록 당시의 출금 은행을 따른다.
            bank = prior.get("peer_id") or account["linked_id"]
            if row["peer_id"] and row["peer_id"] != bank:
                raise ValueError("invalid debit bank")
            row["peer_id"] = bank
            peer_delta = -spending
        else:
            delta = spending if source == "credit" else -spending
    elif kind in _DESTINATION and source == "bank":
        if accounts.get(row["peer_id"], {}).get("kind") != _DESTINATION[kind]:
            raise ValueError("invalid destination")
        delta = -amount
        peer_delta = -amount if kind == "payment" else amount
    elif kind in ("deposit", "withdraw") and source == "bank":
        delta = amount if kind == "deposit" else -amount
    elif kind in ("earn", "redeem", "expire") and source == "points":
        delta = amount if kind == "earn" else -amount
    else:
        raise ValueError("invalid movement for account")

    if row["peer_id"] == row["account_id"] or (row["peer_id"] and not peer_delta):
        raise ValueError("invalid peer")
    if bool(points) != bool(row["points_id"]) or (points and (
            not points_delta or accounts.get(row["points_id"], {}).get("kind") != "points")):
        raise ValueError("invalid points account")
    row.update(delta=str(delta), peer_delta=str(peer_delta), spending=str(spending),
               points_delta=str(points_delta))


def save(state: dict, cmd: dict) -> dict:
    if not isinstance(cmd, dict) or not all(isinstance(v, str) for v in cmd.values()):
        raise ValueError("expected strings")
    if cmd.get("currency", "KRW") != "KRW":
        raise ValueError("unsupported currency")
    rows = state["movements"]
    old = _manual(rows, cmd["id"]) if cmd.get("id") else {}
    row = {key: cmd.get(key, old.get(key, "")).strip() for key in _FIELDS}
    row.update(type="movement", id=old.get("id") or secrets.token_hex(16),
               suppressed="false", link_id="")
    bucket = cmd.get("bucket", old.get("bucket", ""))
    eligible = cmd.get("eligible", old.get("eligible", "true"))
    if eligible not in ("true", "false"):
        raise ValueError("invalid benefit eligibility")
    if bucket == "investment":
        if row["kind"] != "transfer":
            raise ValueError("expected investment transfer")
    elif bucket and (bucket not in ("allowance", "living", "fixed")
                     or row["kind"] not in ("purchase", "withdraw")):
        raise ValueError("invalid allocation")
    if bucket:
        row["bucket"] = bucket
    if eligible == "false":
        row["eligible"] = eligible
    if row["kind"] == "deposit":
        row["income_kind"] = old.get("income_kind", "unclassified")
    accounts = {item["id"]: item for item in state["accounts"]}
    account = accounts.get(row["account_id"])
    if not account or (old and row["inbox_id"]):
        raise ValueError("invalid account or inbox")
    row["amount"] = str(_integer(row["amount"]))
    row["points_amount"] = str(_integer(row["points_amount"] or "0"))
    months = _integer(row["installments"] or "1")
    if not int(row["amount"]) or not 1 <= months <= 120:
        raise ValueError("invalid amount or installments")
    row["installments"] = str(months)
    if months > 1 and (account["kind"] != "credit" or row["kind"] not in ("purchase", "refund")):
        raise ValueError("invalid installments")
    if bool(row["original_id"]) != (row["kind"] == "refund"):
        raise ValueError("invalid original id")
    prior = old if old.get("account_id") == row["account_id"] else {}
    if old and not prior and old["kind"] in ("purchase", "refund") and "peer_id" not in cmd:
        row["peer_id"] = ""
    if row["kind"] == "refund":
        prior = _refund(row, rows)
    _post(row, account, accounts, prior)
    instant = _instant(row["occurred_at"])
    for field, _ in _LEGS:
        if row[field] and accounts[row[field]].get("archived") == "true":
            raise ValueError("inactive account")
        if row[field] and instant < _instant(accounts[row[field]]["opened_at"]):
            raise ValueError("movement before opening")
    proposed = rows.copy()
    if old:
        proposed[rows.index(old)] = row
    else:
        proposed.append(row)
    validate({**state, "movements": proposed})
    rows[:] = proposed
    return row


def delete(state: dict, id: str) -> None:
    rows = state["movements"]
    old = _manual(rows, id)
    proposed = [item for item in rows if item is not old]
    validate({**state, "movements": proposed})
    rows[:] = proposed


def balances(state: dict) -> dict[str, int]:
    totals = {a["id"]: int(a["opening"]) for a in state["accounts"]}
    for row in state["movements"]:
        if row.get("link_id") and row.get("suppressed") == "true":
            continue
        for field, change in _LEGS:
            if row.get(field):
                totals[row[field]] += int(row[change])
    for account in state["accounts"]:
        if account["kind"] == "debit":
            totals[account["id"]] = totals[account["linked_id"]]
    return totals


def validate(state: dict) -> None:
    # 되돌리기로 복원한 행은 저장 당시 참조하던 계좌가 이미 삭제됐을 수 있다.
    accounts = {a["id"] for a in state["accounts"]}
    active_banks = {a["id"] for a in state["accounts"] if a["kind"] == "bank" and a.get("archived") != "true"}
    if any(a.get("linked_id") and a["linked_id"] not in active_banks for a in state["accounts"]):
        raise ValueError("invalid linked bank")
    purchases = {m["id"]: m for m in state["movements"] if m["kind"] == "purchase"}
    refunded: dict[str, tuple[int, int]] = {}
    inbox_ids = set()
    for row in state["movements"]:
        if any(row.get(field) and row[field] not in accounts for field, _ in _LEGS):
            raise ValueError("unknown movement account")
        if row.get("inbox_id"):
            if row["inbox_id"] in inbox_ids:
                raise ValueError("duplicate inbox movement")
            inbox_ids.add(row["inbox_id"])
        if row["kind"] != "refund":
            continue
        key = row["original_id"]
        original = purchases.get(key)
        if (not original or original.get("suppressed") == "true"
                or original["account_id"] != row["account_id"] or original["peer_id"] != row["peer_id"]
                or (row["points_id"] and row["points_id"] != original["points_id"])
                or _instant(original["occurred_at"]) > _instant(row["occurred_at"])):
            raise ValueError("conflicting refund")
        paid, points = refunded.get(key, (0, 0))
        refunded[key] = paid + int(row["amount"]), points + int(row["points_amount"])
    for key, (paid, points) in refunded.items():
        original = purchases[key]
        remaining = int(original["amount"]) - paid
        unused = int(original["points_amount"]) - points
        if remaining < 0 or unused < 0 or (remaining == 0 and unused):
            raise ValueError("invalid refund total")
    totals = balances(state)
    for account in state["accounts"]:
        if account["kind"] in ("credit", "points") and totals[account["id"]] < 0:
            raise ValueError("negative debt or points")
