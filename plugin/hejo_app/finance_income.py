"""이체나 중복 거래와 연결되지 않은 입금의 수입 분류와 월별 합계."""

from .finance_accounts import _instant


_KINDS = ("salary", "other", "unclassified")


def _deposits(state: dict):
    for row in state.get("movements", []):
        if row["kind"] == "deposit" and not row.get("link_id") and row.get("suppressed") != "true":
            yield row


def change(state: dict, cmd: dict) -> None:
    kind = cmd.get("income_kind")
    if kind not in _KINDS:
        raise ValueError("invalid income classification")
    for row in _deposits(state):
        if row["id"] == cmd.get("id"):
            row["income_kind"] = kind
            return
    raise ValueError("expected unlinked deposit")


def totals(state: dict, month: str) -> dict[str, str]:
    amounts = dict.fromkeys(_KINDS, 0)
    for row in _deposits(state):
        if _instant(row["occurred_at"]).date().isoformat()[:7] == month:
            amounts[row.get("income_kind", "unclassified")] += int(row["amount"])
    return dict(salary=str(amounts["salary"]), other_income=str(amounts["other"]),
                income=str(amounts["salary"] + amounts["other"]),
                unclassified=str(amounts["unclassified"]))
