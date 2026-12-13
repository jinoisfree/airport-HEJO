"""한국 시간 결산과 선택한 직원에게 전달되는 집계 경계."""

import asyncio
from datetime import datetime

import pytest

from fake_hermes import Approval, Complete, FakeHermes, Gate, Question, Wait
from hejo_app import finance_reports
from hejo_app.runner import AppliedItem

NOW = datetime.fromisoformat("2026-04-01T16:00:00Z")  # 한국 목요일 새벽


def purchase(instant, amount, **fields):
    return dict(occurred_at=instant, amount=str(amount), kind="approve", currency="KRW",
                merchant="비공개상점", card="비공개카드", category="비공개분류",
                memo="비공개메모") | fields


def report(runner, rows, profile="", period="daily", budget="0"):
    return asyncio.run(finance_reports.generate(runner, rows, profile, period, NOW, budget))


@pytest.mark.parametrize(("period", "total"), [
    ("daily", "1,000원"), ("weekly", "1,110원"), ("monthly", "1,100원"),
])
def test_period_and_month_budget(period, total):
    runner = FakeHermes.with_team()
    rows = [purchase("2026-03-29T14:59:59Z", 1), purchase("2026-03-29T15:00:00Z", 10),
            purchase("2026-03-31T15:00:00Z", 100), purchase("2026-04-01T15:00:00Z", 1200),
            purchase("2026-04-01T15:01:00Z", 200, kind="cancel"),
            purchase("2026-04-01T16:00:01Z", 9000)]
    row = report(runner, rows, period=period, budget="1050")
    assert row["status"] == "local" and not runner.calls
    assert f"\n{total} ·" in row["text"]
    assert "월 예산 1,050원 · 초과 50원" in row["text"]
    assert all(isinstance(value, str) for value in row.values())


def test_only_aggregates_reach_selected_profile():
    runner = FakeHermes.with_team()
    runner.script("nova", Complete("분석 결과"))
    rows = [purchase(f"2026-03-{day}T00:00:00Z", amount)
            for day, amount in [(21, 100), (22, 150), (23, 450)]]
    rows.extend([purchase(NOW.isoformat(), 450), purchase(NOW.isoformat(), 125, currency="USD")])
    row = report(runner, rows[::-1], "nova")
    assert row["status"] == "analyzed" and row["text"].endswith("분석 결과")
    call, = runner.calls_of("run_turn")
    assert call["profile"] == "nova" and not call["context_block"] and not call["attachments"]
    assert runner.calls_of("apply_settings")[0]["settings"].yolo is False
    assert "비공개" not in call["text"]
    for phrase in ("반복 결제 후보 1건", "이상 지출 후보 1건", "USD 1.25"):
        assert phrase in call["text"]


@pytest.mark.parametrize("profile", ["", "nova"])
def test_assets_and_monthly_cash_flow_stay_local(profile):
    runner = FakeHermes.with_team()
    runner.script("nova", Complete("분석 결과"))
    assets = dict(month="2026-04", assets="8900", debt="9000", net="-100", points="1234",
                  inflow="7654", outflow="5432", spending="1357", due="2345", name="비공개계좌",
                  salary="3200", other_income="1478", income="4678", unclassified="1123")
    rows = [purchase(NOW.isoformat(), 450)]
    row = asyncio.run(finance_reports.generate(runner, rows, profile, "daily", NOW, "500", assets=assets))
    assert "오늘 순지출" in row["text"] and "잔액 50원" in row["text"]
    assert "현재 자산 8,900원 · 부채 9,000원 · 순자산 -100원" in row["text"]
    assert "포인트 1,234P (순자산 제외)" in row["text"]
    assert "2026-04 은행 현금흐름 · 입금 7,654원 · 출금 5,432원" in row["text"]
    assert "같은 달 수입 합계 4,678원 · 급여 3,200원 · 기타 수입 1,478원" in row["text"]
    assert "미분류 입금 1,123원 (수입 합계 제외)" in row["text"]
    assert "같은 달 순소비 1,357원 · 카드 결제 예정 2,345원" in row["text"]
    assert "비공개" not in row["text"]
    if profile:
        call, = runner.calls_of("run_turn")
        baseline = report(None, rows, budget="500")["text"]
        assert call["text"].split("\n", 1)[1] == baseline
        assert not call["context_block"] and not call["attachments"]
    else:
        assert not runner.calls


def test_round_once_after_currency_conversion():
    rows = [purchase(NOW.isoformat(), 1, currency="USD", rate="1250") for _ in range(2)]
    assert "잔액 5원" in report(None, rows, budget="30")["text"]


@pytest.mark.parametrize("step", [Approval(), Question(), Complete("비공개", status="error")])
def test_no_automatic_answer_or_error_content(step):
    runner = FakeHermes.with_team()
    runner.script("nova", step)
    row = report(runner, [purchase(NOW.isoformat(), 500)], "nova")
    assert row["status"] == "failed" and "500원" in row["text"] and "비공개" not in row["text"]
    assert not runner.calls_of("answer_question") and not runner.calls_of("respond_approval")
    if not isinstance(step, Complete):
        assert runner.calls_of("interrupt")


def test_unavailable_or_unsafe_session():
    runner = FakeHermes.with_team()
    runner.unavailable = True
    assert report(runner, [], "nova")["status"] == "failed"
    runner.unavailable = False
    runner.apply_overrides["yolo"] = AppliedItem(False)
    assert report(runner, [], "nova")["status"] == "failed"
    assert not runner.calls_of("run_turn")


def test_timeout_preserves_aggregate(monkeypatch):
    runner = FakeHermes.with_team()
    runner.script("nova", Wait(Gate()))
    monkeypatch.setattr(finance_reports, "_TIMEOUT", 0.2)
    row = report(runner, [], "nova")
    assert row["status"] == "failed" and "거래 없음" in row["text"]
    assert runner.calls_of("interrupt") and not runner.active_turns
