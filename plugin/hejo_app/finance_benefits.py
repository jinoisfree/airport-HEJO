"""신용카드의 승인월 구매와 취소월 환불로 월 실적을 계산한다."""

from .finance_accounts import _instant
from .finance_summary import _month, _movements


def rows(state: dict, month: str) -> list[dict[str, str]]:
    start = _month(month)
    thresholds = {a["id"]: int(a.get("threshold") or 0) for a in state["accounts"]
                  if a["kind"] == "credit"}
    actual = {key: 0 for key, threshold in thresholds.items() if threshold > 0}
    if not actual:
        return []

    # 전월 구매의 취소도 원승인의 실적 인정 여부를 따른다.
    eligible = {(row["account_id"], row["id"]) for row in _movements(state)
                if row["kind"] == "purchase" and row["account_id"] in actual
                and row.get("eligible", "true") == "true"}
    for row in _movements(state):
        key = row["account_id"]
        if key not in actual or row["kind"] not in ("purchase", "refund"):
            continue
        refund = row["kind"] == "refund"
        purchase = row["original_id"] if refund else row["id"]
        if (key, purchase) not in eligible:
            continue
        if _instant(row["occurred_at"]).date().replace(day=1) == start:
            actual[key] += -int(row["amount"]) if refund else int(row["amount"])

    return [dict(type="benefit", account_id=key, month=month, threshold=str(thresholds[key]),
                 actual=str(value), remaining=str(max(0, thresholds[key] - value)))
            for key, value in actual.items()]
