"""분류가 필요한 입금만 질문으로 표시하고 현재 상태에서 답변을 검증한다."""

from . import finance_income as income, finance_matching as matching


def _pending(state: dict):
    for deposit in income._deposits(state):
        if deposit.get("income_kind", "unclassified") == "unclassified":
            yield deposit


def rows(state: dict) -> list[dict[str, str]]:
    return [
        dict(type="question", id=row["id"], account_id=row["account_id"],
             amount=row["amount"], occurred_at=row["occurred_at"])
        for row in _pending(state)
    ]


def answer(state: dict, cmd: dict) -> None:
    deposit = next((row for row in _pending(state) if row["id"] == cmd.get("id")), None)
    if deposit is None:
        raise ValueError("expected pending deposit")
    choice = cmd.get("answer")
    if choice == "transfer":
        matching.deposit_transfer(state, deposit["id"], cmd.get("account_id", ""))
    elif choice in ("salary", "other"):
        income.change(state, dict(id=deposit["id"], income_kind=choice))
    elif choice == "refund":
        deposit["income_kind"] = "refund"
    else:
        raise ValueError("invalid deposit answer")
