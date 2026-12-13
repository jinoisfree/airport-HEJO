"""가계부 월별 집계와 원화 예산·가맹점 분류 설정."""

import re
from collections import defaultdict
from datetime import date, datetime
from fractions import Fraction

from . import finance_income
from .finance_accounts import _instant
from .finance_parser import MINOR_DIGITS


def _month(value: str) -> date:
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}", value):
        raise ValueError("expected YYYY-MM")
    return date.fromisoformat(value + "-01")


def change(state: dict, cmd: dict) -> None:
    if not isinstance(cmd, dict) or not all(isinstance(v, str) for v in cmd.values()):
        raise ValueError("expected strings")
    action = cmd.get("action")
    if action == "budget":
        month = cmd.get("month", "")
        _month(month)
        amount = cmd.get("amount", "")
        if not re.fullmatch("[0-9]+", amount):
            raise ValueError("invalid budget")
        state["budgets"][month] = str(int(amount))
        return

    merchant = cmd.get("merchant", "").strip()
    category = cmd.get("category", "").strip()
    if action == "rule" and merchant and category:
        state["rules"][merchant] = category
    elif action == "unrule" and merchant in state["rules"]:
        del state["rules"][merchant]
    else:
        raise ValueError("invalid rule command")


def money(transaction: dict) -> tuple[str, Fraction]:
    currency = transaction["currency"]
    amount = Fraction(int(transaction["amount"]))
    if transaction.get("rate"):
        amount *= Fraction(transaction["rate"]) / 10 ** MINOR_DIGITS[currency]
        currency = "KRW"
    return currency, -amount if transaction["kind"] == "cancel" else amount


def rounded(amount: Fraction) -> str:
    # 부분 취소로 생기는 반올림 오차를 피하려고 합계를 표시할 때만 반올림한다.
    magnitude = int(abs(amount) + Fraction(1, 2))
    return str(-magnitude if amount < 0 else magnitude)


def _movements(state: dict):
    for row in state.get("movements", []):
        if row.get("suppressed") != "true" and row["kind"] != "adjustment":
            yield row


def asset_summary(state: dict, month: str, balances: dict[str, int],
                  dues: list[dict]) -> dict[str, str]:
    start = _month(month)
    kinds = {a["id"]: a["kind"] for a in state["accounts"]}
    totals = defaultdict(int)
    for key, kind in kinds.items():
        if kind != "debit":
            totals[kind] += balances[key]
    assets = totals["bank"] + totals["wallet"]
    debt = totals["credit"]
    inflow = outflow = 0
    spending = Fraction()
    for transaction in state.get("transactions", []):
        if _instant(transaction["occurred_at"]).date().replace(day=1) == start:
            currency, amount = money(transaction)
            if currency == "KRW":
                spending += amount
    for row in _movements(state):
        if _instant(row["occurred_at"]).date().replace(day=1) != start:
            continue
        spending += int(row["spending"])
        # 본인 이체는 양쪽 은행에, 체크카드 소비는 연결 은행에 증감이 기록된다.
        for key, change in (("account_id", "delta"), ("peer_id", "peer_delta")):
            if kinds.get(row[key]) == "bank":
                delta = int(row[change])
                inflow += max(delta, 0)
                outflow += max(-delta, 0)
    due = sum(int(row["amount"]) for row in dues if row["date"][:7] == month)
    return dict(type="asset_summary", month=month, assets=str(assets), debt=str(debt),
                net=str(assets - debt), points=str(totals["points"]), inflow=str(inflow),
                outflow=str(outflow), spending=rounded(spending), due=str(due),
                **finance_income.totals({"movements": [r for r in state.get("movements", [])
                                                      if r.get("income_kind") != "refund"]}, month))


def expense_rows(state: dict) -> list[dict]:
    """기존 장부는 그대로 두고 자산 원장의 순소비를 집계용 승인·취소로 변환한다."""
    rows = list(state["transactions"])
    names = {a["id"]: a["name"] for a in state.get("accounts", [])}
    for row in _movements(state):
        spending = int(row["spending"])
        if not spending:
            continue
        merchant = row["merchant"]
        rows.append(dict(type="transaction", id=row["id"], occurred_at=row["occurred_at"],
                         kind="approve" if spending > 0 else "cancel", amount=str(abs(spending)),
                         currency="KRW", rate="", card=names[row["account_id"]], merchant=merchant,
                         category=state["rules"].get(merchant, "미분류"), memo="",
                         installments=row["installments"], original_id=row["original_id"],
                         inbox_id=row["inbox_id"]))
    return rows


def summarize(state: dict, month: str, now: datetime) -> list[dict[str, str]]:
    start = _month(month)
    previous_month = (start.year - 1, 12) if start.month == 1 else (start.year, start.month - 1)
    totals = defaultdict(Fraction)
    today = defaultdict(Fraction)
    previous = defaultdict(Fraction)
    groups = defaultdict(Fraction)
    for transaction in expense_rows(state):
        day = datetime.fromisoformat(transaction["occurred_at"]).astimezone(now.tzinfo).date()
        period = (day.year, day.month)
        if period == previous_month:
            currency, amount = money(transaction)
            previous[currency] += amount
        elif period == (start.year, start.month):
            currency, amount = money(transaction)
            totals[currency] += amount
            if day == now.date():
                today[currency] += amount
            for field in ("category", "card"):
                groups[field, currency, transaction[field] or "미지정"] += amount

    rows = []
    for currency in ["KRW", *sorted((totals.keys() | previous.keys()) - {"KRW"})]:
        rows.append(dict(type="summary", month=month, currency=currency,
                         total=rounded(totals[currency]), today=rounded(today[currency]),
                         previous=rounded(previous[currency]),
                         budget=state["budgets"].get(month, "0") if currency == "KRW" else "0"))
    for (field, currency, name), amount in groups.items():
        rows.append(dict(type=field, name=name, currency=currency, total=rounded(amount)))
    return rows
