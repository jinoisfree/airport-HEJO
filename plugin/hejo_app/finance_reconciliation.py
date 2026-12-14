"""화면의 잔액과 현재 원장을 대조해 실제 잔액과의 차이만 기록한다."""

import re
import secrets
from datetime import datetime

from .finance_accounts import _instant
from .finance_journal import balances


def reconcile(state: dict, cmd: dict, now: datetime) -> None:
    if not isinstance(cmd, dict) or not all(isinstance(v, str) for v in cmd.values()):
        raise ValueError("expected strings")
    key = cmd.get("account_id")
    account = next((a for a in state["accounts"] if a["id"] == key), None)
    if not account or account["kind"] == "debit":
        raise ValueError("expected account with its own balance")
    if now.tzinfo is None or now < _instant(account["opened_at"]):
        raise ValueError("invalid reconciliation time")
    if not re.fullmatch(r"-?[0-9]{1,18}", cmd.get("actual", "")):
        raise ValueError("invalid actual balance")
    actual = int(cmd["actual"])
    if actual < 0 and account["kind"] != "bank":
        raise ValueError("negative actual balance")
    current = balances(state)[key]
    if cmd.get("expected") != str(current):
        raise ValueError("balance changed")
    delta = actual - current
    if not delta:
        return
    state["movements"].append({
        "type": "movement", "id": secrets.token_hex(16), "kind": "adjustment",
        "account_id": key, "occurred_at": now.isoformat(), "amount": str(abs(delta)),
        "delta": str(delta), "peer_id": "", "peer_delta": "0", "spending": "0",
        "points_id": "", "points_amount": "0", "points_delta": "0",
        "merchant": "", "installments": "1", "original_id": "", "inbox_id": "",
        "link_id": "", "suppressed": "false",
    })
