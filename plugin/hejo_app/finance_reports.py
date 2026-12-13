"""계약 17절. 거래 원문과 자유 입력 필드는 집계 단계 밖으로 내보내지 않는다."""

import asyncio
import secrets
from collections import defaultdict
from contextlib import aclosing, suppress
from datetime import datetime, timedelta, timezone
from fractions import Fraction
from statistics import median

from .finance_parser import MINOR_DIGITS
from .finance_summary import money, rounded
from .ids import new_id
from .runner import HermesError, HermesRunner, HermesUnavailable, RunnerSettings, SessionRef, TurnRequest

_KST = timezone(timedelta(hours=9))
_TIMEOUT = 60


def _display(currency: str, amount: Fraction) -> str:
    minor = int(rounded(amount))
    if currency == "KRW":
        return f"{minor:,}원"
    digits = MINOR_DIGITS[currency]
    whole, part = divmod(abs(minor), 10**digits)
    decimal = f".{part:0{digits}d}" if digits else ""
    return f"{currency} {'-' if minor < 0 else ''}{whole:,}{decimal}"


def _aggregate(transactions: list[dict], period: str, now: datetime, budget: str) -> str:
    today = now.date()
    month = today.replace(day=1)
    title, start = {
        "daily": ("오늘", today),
        "weekly": ("이번 주", today - timedelta(days=today.weekday())),
        "monthly": ("이번 달", month),
    }[period]
    baseline = start - timedelta(days=90)
    spent = Fraction()
    totals = defaultdict(Fraction)
    categories = defaultdict(set)
    history = defaultdict(list)
    approvals = defaultdict(list)
    first_day = {}
    for row in transactions:
        at = datetime.fromisoformat(row["occurred_at"]).astimezone(_KST)
        day = at.date()
        if day < baseline or at > now:
            continue
        currency, amount = money(row)
        if day >= month and currency == "KRW":
            spent += amount
        if day >= start:
            totals[currency] += amount
        if amount < 0:
            continue
        # 환율이 달라도 원래 통화와 금액이 같은 승인을 비교한다.
        key = (row["merchant"], row["currency"], row["amount"])
        first_day[key] = min(day, first_day.get(key, day))
        if day < start:
            history[currency].append(amount)
        else:
            categories[currency].add(row.get("category", ""))
            approvals[currency].append((day, key, amount))

    lines = [f"{title} 순지출 ({start} ~ {today}, 한국 시간)"]
    for currency in sorted(totals):
        purchases = approvals[currency]
        repeated = sum(first_day[key] < day for day, key, _ in purchases)
        lines.append(f"{_display(currency, totals[currency])} · 승인 {len(purchases)}건 "
                     f"· 분류 {len(categories[currency])}개 · 반복 결제 후보 {repeated}건")
        if len(history[currency]) >= 3:
            threshold = median(history[currency]) * 3
            unusual = sum(amount >= threshold for _, _, amount in purchases)
            lines.append(f"이상 지출 후보 {unusual}건 (직전 90일 승인 중앙값의 3배 이상)")
        elif purchases:
            lines.append("이상 지출 비교 자료 부족 (직전 90일 승인 3건 미만)")
    if not totals:
        lines.append("거래 없음")
    if any(approvals.values()):
        lines.append("반복 결제 후보는 기간 시작 90일 전부터 같은 가맹점·통화·금액의 승인이 앞선 날짜에 있는 건입니다.")
    if int(budget):
        remaining = int(budget) - spent
        label = "초과" if remaining < 0 else "잔액"
        lines.append(f"월 예산 {_display('KRW', Fraction(budget))} · {label} {_display('KRW', abs(remaining))}")
    else:
        lines.append("월 예산 미설정")
    return "\n".join(lines)


def _asset_text(summary: dict[str, str]) -> str:
    def won(field: str) -> str:
        return f"{int(summary[field]):,}원"

    return (
        f"현재 자산 {won('assets')} · 부채 {won('debt')} · 순자산 {won('net')}\n"
        f"포인트 {int(summary['points']):,}P (순자산 제외)\n"
        f"{summary['month']} 은행 현금흐름 · 입금 {won('inflow')} · 출금 {won('outflow')}\n"
        f"같은 달 수입 합계 {won('income')} · 급여 {won('salary')} · 기타 수입 {won('other_income')}\n"
        f"미분류 입금 {won('unclassified')} (수입 합계 제외)\n"
        f"같은 달 순소비 {won('spending')} · 카드 결제 예정 {won('due')}"
    )


async def _analyze(runner: HermesRunner, profile: str, key: str, text: str) -> str:
    opened = await asyncio.to_thread(runner.open_session, profile, idempotency_key=key)
    session = SessionRef(profile, opened.hermes_session_id)
    settings = await asyncio.to_thread(runner.apply_settings, session, RunnerSettings(yolo=False))
    if not settings.yolo or not settings.yolo.applied:
        return ""
    prompt = "도구나 추가 질문 없이 다음 집계만으로 소비 패턴과 예산을 간단히 분석하세요.\n" + text
    request = TurnRequest(session, new_id("delivery"), prompt)
    completed = False
    try:
        async with aclosing(runner.run_turn(request)) as events:
            async for event in events:
                if event["type"] in ("approval", "question"):
                    return ""
                if event["type"] == "completed":
                    completed = True
                    if event["status"] == "complete" and not event.get("error"):
                        return (event.get("text") or "").strip()
                    return ""
        return ""
    finally:
        if not completed:
            with suppress(HermesError, HermesUnavailable, TimeoutError):
                await asyncio.wait_for(asyncio.to_thread(runner.interrupt, session), timeout=5)


async def generate(runner: HermesRunner, transactions: list[dict], profile: str, period: str,
                   now: datetime, budget: str, *, assets: dict[str, str] | None = None) -> dict[str, str]:
    now = now.astimezone(_KST)
    spending = _aggregate(transactions, period, now, budget)
    text = spending
    if assets is not None:
        text += "\n\n" + _asset_text(assets)
    key = secrets.token_hex(16)
    status = "local"
    if profile:
        try:
            async with asyncio.timeout(_TIMEOUT):
                analysis = await _analyze(runner, profile, key, spending)
        except (HermesError, HermesUnavailable, TimeoutError):
            analysis = ""
        status = "analyzed" if analysis else "failed"
        text += "\n\n직원 분석\n" + analysis if analysis else "\n\n직원 분석을 받지 못했습니다."
    return dict(type="report", id=key, period=period, created_at=now.isoformat(),
                text=text, profile=profile, status=status)
