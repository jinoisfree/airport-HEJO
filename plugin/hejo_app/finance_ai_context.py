"""동의 화면과 외부 분석에 공통으로 쓰는 원화 집계 및 최소 거래 자료."""

import json
import re
import unicodedata
from collections import defaultdict
from datetime import date, timedelta
from fractions import Fraction

from . import finance_budget, finance_chat_context, finance_summary
from .finance_accounts import _instant
from .finance_chat_runner import select


# 원장에 직접 쓴 이름·규칙은 신뢰하지 않는다. 부분 일치나 지점명 추출도 하지 않는다.
_MERCHANTS = {name.lower(): name for name in (
    "스타벅스", "이디야커피", "메가커피", "투썸플레이스", "쿠팡", "배달의민족",
    "마켓컬리", "이마트", "홈플러스", "롯데마트", "다이소", "올리브영", "CU", "GS25",
    "넷플릭스", "유튜브 프리미엄", "디즈니플러스", "티빙", "웨이브", "스포티파이",
)}
_MERCHANTS.update(netflix="넷플릭스", starbucks="스타벅스", spotify="스포티파이", coupang="쿠팡")
_CATEGORIES = {
    "미분류", "식비", "카페", "외식", "교통", "교통비", "주거", "생활", "생활비",
    "쇼핑", "의료", "교육", "문화", "여가", "통신", "통신비", "구독", "고정비", "기타",
}
_METRICS = {
    "assets", "debt", "net", "inflow", "outflow", "salary", "other_income",
    "income", "unclassified", "due", "spending", "budget", "budget_used",
    "benefit_count", "benefit_remaining", *finance_budget.BUCKETS,
    *(key + "_used" for key in finance_budget.BUCKETS),
}
_MAX_TRANSACTIONS = 60
_MAX_BYTES = 16 * 1024


def _merchant(query: str) -> str | None:
    compact = "".join(query.lower().split())
    for key, name in _MERCHANTS.items():
        if key.isascii():
            if re.search(r"(?<![a-z0-9])" + re.escape(key) + r"(?![a-z0-9])", compact):
                return name
        elif key.replace(" ", "") in compact:
            return name
    return None


def mentions_merchant(query: str) -> bool:
    return _merchant(query) is not None


def _periods(start: date, query: str, recurring: bool) -> list[str]:
    count = re.search(r"([0-9]+)개월", query)
    compare = re.search(r"비교|대비|추이|증감|변화|늘었|줄었", query)
    previous = re.search(r"지난달|전월|저번달", query)
    if count:
        size = int(count[1])
        if not 1 <= size <= 3:
            raise ValueError("unsupported month range")
    elif previous and not compare and "이번달" not in query:
        if start == date.min:
            raise ValueError("no previous month")
        start = (start - timedelta(days=1)).replace(day=1)
        size = 1
    else:
        size = 3 if recurring else 2 if compare or previous else 1
    months = [start.isoformat()[:7]]
    while len(months) < size and start > date.min:
        start = (start - timedelta(days=1)).replace(day=1)
        months.append(start.isoformat()[:7])
    return months


def _cashflow(state: dict, months: dict, query: str) -> list[dict]:
    banks = {a["id"] for a in state["accounts"] if a["kind"] == "bank"}
    incoming = "입금" in query or "입출금" in query
    outgoing = "출금" in query
    items = []
    for row in finance_summary._movements(state):
        # 직접 기록한 이체와 은행 입금·출금 두 건을 본인 이체로 연결한 경우 모두 제외한다.
        if row["kind"] == "transfer" or (row["kind"] in ("deposit", "withdraw") and row.get("link_id")):
            continue
        day = _instant(row["occurred_at"]).date().isoformat()
        if day[:7] not in months:
            continue
        for account, field in (("account_id", "delta"), ("peer_id", "peer_delta")):
            if row.get(account) not in banks:
                continue
            delta = int(row[field])
            if (delta > 0 and incoming) or (delta < 0 and outgoing):
                items.append(dict(date=day, amount=str(abs(delta)),
                                  kind="inflow" if delta > 0 else "outflow"))
    return items


def _expenses(state: dict, months: dict, intent: str, merchant: str | None) -> list[dict]:
    groups = defaultdict(Fraction)
    candidates = []
    days = defaultdict(set)
    for row in finance_summary.expense_rows(state):
        day = _instant(row["occurred_at"]).date().isoformat()
        month = day[:7]
        name = _MERCHANTS.get(row.get("merchant", "").lower())
        if month not in months or (merchant and name != merchant):
            continue
        currency, amount = finance_summary.money(row)
        if currency != "KRW":
            continue
        category = row.get("category")
        if intent == "merchants":
            if name:
                groups[month, name] += amount
            continue
        if intent == "categories":
            if category in _CATEGORIES:
                groups[month, category] += amount
            continue

        item = dict(date=day, amount=finance_summary.rounded(abs(amount)),
                    kind="outflow" if amount > 0 else "inflow")
        if name:
            item["merchant"] = name
        if category in _CATEGORIES:
            item["category"] = category
        # 결산과 같이 환율 적용 전의 승인 통화·금액으로 서로 다른 날짜의 반복을 찾는다.
        key = (name, row["currency"], row["amount"])
        if intent == "recurring":
            if not name:
                continue
            if amount > 0:
                days[key].add(day)
        candidates.append((row.get("id"), row.get("original_id"), key, item))

    if intent in ("merchants", "categories"):
        field = "merchant_totals" if intent == "merchants" else "category_totals"
        for month, summary in months.items():
            summary[field] = {label: finance_summary.rounded(total)
                              for (period, label), total in groups.items() if month == period}
        return []
    if intent == "recurring":
        repeated = {key for key, dates in days.items() if len(dates) >= 2}
        approvals = {uid for uid, _, key, item in candidates
                     if uid and key in repeated and item["kind"] == "outflow"}
        return [item for uid, original, _, item in candidates
                if uid in approvals or original in approvals]
    return [item for _, _, _, item in candidates]


def build(state: dict, month: str, question: str) -> dict:
    query = "".join(unicodedata.normalize("NFKC", question).split())
    recurring = bool(re.search(r"구독|반복|정기결제|자동결제", query))
    periods = _periods(finance_summary._month(month), query, recurring)
    merchant = _merchant(query)
    topics, buckets = select(re.sub("분석|정리|요약|현황", "", query))
    details = re.search("내역|상세|건별|거래별", query)
    if recurring:
        intent = "recurring"
    elif details and re.search("입금|출금", query):
        intent = "cashflow"
    elif details and topics <= {"spending", "due", "benefit"} and not re.search("실적|혜택", query):
        intent = "transactions"
    elif merchant or re.search("가맹점|상점별|사용처", query):
        intent = "merchants"
    elif re.search("분류별|카테고리|항목별", query):
        intent = "categories"
    else:
        intent = "comparison" if len(periods) > 1 else "summary"

    months = {period: {"month": period} for period in periods}
    transactions = []
    if intent in ("summary", "comparison"):
        if not topics and not buckets:
            if re.search("잔액|통장|대출", query):
                query = "자산"
            else:
                query = "수입 지출" if re.search("금융|가계부|저축", query) else "지출"
        for period, summary in months.items():
            values = finance_chat_context.build(state, period, query)
            summary.update({k: str(int(v)) for k, v in values.items() if k in _METRICS})
    else:
        if intent == "cashflow":
            transactions = _cashflow(state, months, query)
        else:
            transactions = _expenses(state, months, intent, merchant)
        transactions.sort(key=lambda item: item["date"], reverse=True)

    result = dict(intent=intent, months=list(months.values()),
                  transactions=transactions[:_MAX_TRANSACTIONS],
                  truncated=len(transactions) > _MAX_TRANSACTIONS)
    if len(json.dumps(result, ensure_ascii=False).encode()) > _MAX_BYTES:
        raise ValueError("analysis payload too large")
    return result
