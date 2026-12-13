"""가계부 월별 집계와 원화 예산·가맹점 분류 설정."""

import re
from collections import defaultdict
from datetime import date, datetime
from fractions import Fraction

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


def summarize(state: dict, month: str, now: datetime) -> list[dict[str, str]]:
    start = _month(month)
    previous_month = (start.year - 1, 12) if start.month == 1 else (start.year, start.month - 1)
    totals = defaultdict(Fraction)
    today = defaultdict(Fraction)
    previous = defaultdict(Fraction)
    groups = defaultdict(Fraction)
    for transaction in state["transactions"]:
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
