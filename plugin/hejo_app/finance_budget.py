"""월별 실수령액 배분과 항목별 사용액."""

import re
from fractions import Fraction

from .finance_accounts import _instant
from .finance_summary import _month, _movements, money, rounded

BUCKETS = ("allowance", "living", "fixed", "investment")


def change(state: dict, cmd: dict) -> None:
    if not all(isinstance(value, str) for value in cmd.values()):
        raise ValueError("expected strings")
    month = cmd.get("month", "")
    start = _month(month)
    if cmd.get("action") == "allocation_copy":
        if cmd.keys() != {"action", "month"}:
            raise ValueError("expected month only")
        previous = (f"{start.year - 1:04d}-12" if start.month == 1
                    else f"{start.year:04d}-{start.month - 1:02d}")
        source = state.get("allocations", {}).get(previous)
        if source is None:
            raise ValueError("missing previous allocation")
        amounts = source.copy()
    elif cmd.get("action") == "allocation":
        fields = ("salary", *BUCKETS)
        if cmd.keys() != {"action", "month", *fields} or any(
                not re.fullmatch("[0-9]+", cmd[key]) for key in fields):
            raise ValueError("invalid allocation")
        values = {key: int(cmd[key]) for key in fields}
        if not values["salary"] or sum(values[key] for key in BUCKETS) != values["salary"]:
            raise ValueError("allocation must equal positive salary")
        amounts = {key: str(value) for key, value in values.items()}
    else:
        raise ValueError("invalid allocation action")
    state.setdefault("allocations", {})[month] = amounts


def rows(state: dict, month: str) -> list[dict]:
    amounts = state.get("allocations", {}).get(month)
    if amounts is None:
        return []
    start = _month(month)
    used = dict.fromkeys(BUCKETS, 0)
    unassigned = Fraction()
    for transaction in state.get("transactions", []):
        if _instant(transaction["occurred_at"]).date().replace(day=1) == start:
            currency, amount = money(transaction)
            if currency == "KRW":
                unassigned += amount

    purchases = {row["id"]: row.get("bucket", "") for row in _movements(state)
                 if row["kind"] == "purchase"}
    for row in _movements(state):
        if _instant(row["occurred_at"]).date().replace(day=1) != start:
            continue
        bucket = row.get("bucket", "")
        if row["kind"] == "refund":
            bucket = purchases.get(row["original_id"], "")
        if bucket:
            # 배정한 출금과 투자 이체는 원장의 순소비와 별개로 사용액에 반영한다.
            field = "amount" if row["kind"] in ("withdraw", "transfer") else "spending"
            used[bucket] += int(row[field])
        else:
            unassigned += int(row["spending"])
    return [dict(type="allocation", month=month, **amounts, unassigned=rounded(unassigned),
                 **{key + "_used": str(value) for key, value in used.items()})]
