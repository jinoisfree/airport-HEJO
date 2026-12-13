"""은행 알림과 기장된 이동을 대조한다. 중복 표시는 수신함만 바꾼다."""

from collections import defaultdict
from datetime import datetime, timedelta


def _pairs(state, items):
    pending = defaultdict(list)
    for item in items:
        if (item["status"] != "review" or item.get("transaction_id") or not item.get("bank")
                or item.get("direction") not in ("deposit", "withdraw") or not item.get("amount")
                or item.get("currency", "KRW") != "KRW"):
            continue
        key = item["bank"], item["direction"], item["amount"].lstrip("0")
        pending[key].append((item, datetime.fromisoformat(item["occurred_at"])))
    if not pending:
        return
    banks = {a["id"]: a["source"] for a in state["accounts"] if a["kind"] == "bank"}
    for row in state["movements"]:
        if row["kind"] == "adjustment" or row.get("suppressed") == "true":
            continue
        # 이체의 수취 계좌도 실제 입금이므로 양쪽 은행 증감을 각각 대조한다.
        for account, delta in (("account_id", "delta"), ("peer_id", "peer_delta")):
            bank = banks.get(row.get(account))
            if not bank:
                continue
            change = int(row[delta])
            key = bank, "deposit" if change > 0 else "withdraw", str(abs(change))
            for item, instant in pending.get(key, ()):
                if (row.get("inbox_id") != item["id"]
                        and abs(instant - datetime.fromisoformat(row["occurred_at"])) <= timedelta(minutes=5)):
                    yield item, row


def candidates(state):
    return [dict(type="duplicate_candidate", id=item["id"], peer_id=row["id"])
            for item, row in _pairs(state, state["inbox"])]


def change(state, cmd):
    item = next((i for i in state["inbox"] if i["id"] == cmd.get("id")), None)
    if item is None:
        raise ValueError("unknown inbox item")
    if cmd["action"] == "duplicate" and any(
            row["id"] == cmd.get("peer_id") for _, row in _pairs(state, [item])):
        item.update(status="duplicate", duplicate_id=cmd["peer_id"])
    elif cmd["action"] == "unduplicate" and item["status"] == "duplicate" and item.get("duplicate_id"):
        item["status"] = "review"
        del item["duplicate_id"]
    else:
        raise ValueError("invalid duplicate")
    return []
