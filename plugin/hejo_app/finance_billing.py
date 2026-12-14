"""신용카드별로 납부액을 기일 순으로 차감하고 선택 월의 남은 청구액을 구한다."""

from calendar import FRIDAY, monthrange
from collections import defaultdict
from datetime import date, timedelta

from .finance_accounts import _instant


def _due_date(card: dict, month: date) -> date:
    due = month.replace(day=min(int(card["due_day"]), monthrange(month.year, month.month)[1]))
    if card.get("weekend_early") == "true" and due.weekday() > FRIDAY:
        due -= timedelta(days=due.weekday() - FRIDAY)
    return due


def _next_month(day: date) -> date | None:
    if day >= date.max.replace(day=1):
        return None
    return day + timedelta(days=monthrange(day.year, day.month)[1] - day.day + 1)


def _card_schedule(card: dict, movements: list[dict], target: date) -> list[dict]:
    # 회차와 납부 차감은 원래 청구월 기준이고, 표시 월만 실제 납부일을 따른다.
    rows = []
    due = _due_date(card, target)
    if due >= target:
        rows.extend(_cycle_schedule(card, movements, target, due))
    following = _next_month(target)
    if following and card.get("weekend_early") == "true" and int(card["due_day"]) <= 2:
        due = _due_date(card, following)
        if due < following:
            rows.extend(_cycle_schedule(card, movements, following, due))
    return rows


def _cycle_schedule(card: dict, movements: list[dict], target: date, due: date) -> list[dict]:
    refunded = defaultdict(int)
    paid = 0
    charges = []
    if int(card["opening"]):
        charges.append((_instant(card["opened_at"]), "", int(card["opening"]), 1, False))
    for row in movements:
        kind = row["kind"]
        if kind == "payment":
            paid -= int(row["peer_delta"])
        elif kind == "refund":
            refunded[row["original_id"]] += int(row["amount"])
        elif kind == "adjustment" and int(row["delta"]) < 0:
            paid -= int(row["delta"])
        else:
            charges.append((_instant(row["occurred_at"]), row["id"], int(row["delta"]),
                            int(row.get("installments") or "1"), kind == "purchase"))

    rows = []
    # 같은 기일에는 발생 순으로 납부한다. 앞선 달의 청구액은 회차별 행 없이 합산한다.
    for at, key, amount, count, purchase in sorted(charges, key=lambda charge: charge[0]):
        elapsed = (target.year - at.year) * 12 + target.month - at.month
        if purchase:
            first = 1 if at.day <= int(card["close_day"]) else 2
        else:
            # 기초 미결제와 대조 증가액은 기준일 당일부터 가장 가까운 납부일에 배정한다.
            day = at.date()
            first = 0
            if day > _due_date(card, day):
                first = 1
                following = _next_month(day)
                if following and day > _due_date(card, following):
                    first = 2
        index = elapsed - first
        if index < 0:
            continue
        # 환불 후 원금을 균등 분할하고 남는 원은 앞 회차부터 1원씩 배분한다.
        unit, extra = divmod(amount - refunded[key], count)
        paid -= unit * min(index, count) + min(index, extra)
        if index < count:
            rows.append((key, index + 1, unit + (index < extra)))

    remaining = max(0, paid)
    result = []
    for key, installment, amount in rows:
        covered = min(remaining, amount)
        remaining -= covered
        if amount > covered:
            result.append(dict(type="due", account_id=card["id"], date=due.isoformat(),
                               amount=str(amount - covered), movement_id=key,
                               installment=str(installment)))
    return result


def schedule(state: dict, month: str) -> list[dict[str, str]]:
    target = date.fromisoformat(month + "-01")
    cards = {a["id"]: a for a in state["accounts"] if a["kind"] == "credit"}
    movements = defaultdict(list)
    for row in state["movements"]:
        if row.get("suppressed") == "true":
            continue
        key = row["peer_id"] if row["kind"] == "payment" else row["account_id"]
        if key in cards:
            movements[key].append(row)
    rows = [row for key, card in cards.items()
            for row in _card_schedule(card, movements[key], target)]
    return sorted(rows, key=lambda row: row["date"])
