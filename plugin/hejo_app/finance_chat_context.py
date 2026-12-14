"""금융 대화에 필요한 월, 결제일과 원화 집계 숫자만 공개한다."""

from datetime import datetime, timedelta, timezone

from . import finance_benefits, finance_billing, finance_budget, finance_journal, finance_summary
from .finance_chat_runner import select


_ASSET_FIELDS = {
    "assets": ("assets", "debt", "net"),
    "flow": ("inflow", "outflow"),
    "income": ("salary", "other_income", "income", "unclassified"),
    "due": ("due",),
}


def build(state: dict, month: str, question: str) -> dict[str, str]:
    start = finance_summary._month(month)
    context = {"month": month}
    topics, buckets = select(question)
    fields = [key for topic, keys in _ASSET_FIELDS.items() if topic in topics for key in keys]
    if fields and state["accounts"]:
        dues = finance_billing.schedule(state, month)
        assets = finance_summary.asset_summary(state, month, finance_journal.balances(state), dues)
        if "due" in topics and any(word in question for word in ("다음", "언제", "결제일", "납부일")):
            if dues:
                context["first_due"] = dues[0]["date"]
        for key in fields:
            context[key] = str(int(assets[key]))

    # 월별 총액만 쓰므로 오늘 날짜가 결과에 영향을 주지 않는다.
    full_budget = "budget" in topics and not buckets
    if "spending" in topics or (full_budget and month in state["budgets"]):
        kst = timezone(timedelta(hours=9))
        reference = datetime.combine(start, datetime.min.time(), tzinfo=kst)
        totals = finance_summary.summarize(state, month, reference)[0]
        if "spending" in topics:
            context["spending"] = str(int(totals["total"]))
        if full_budget and month in state["budgets"]:
            context["budget"] = str(int(totals["budget"]))
            context["budget_used"] = str(int(totals["total"]))

    if full_budget or buckets:
        for plan in finance_budget.rows(state, month):
            for key in finance_budget.BUCKETS:
                if full_budget or key in buckets:
                    context[key] = str(int(plan[key]))
                    context[key + "_used"] = str(int(plan[key + "_used"]))

    if "benefit" in topics:
        cards = finance_benefits.rows(state, month)
        context["benefit_count"] = str(len(cards))
        if cards:
            context["benefit_remaining"] = str(sum(int(card["remaining"]) for card in cards))
    return context
