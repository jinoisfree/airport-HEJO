"""금융 대화와 결산의 로컬 집계 경계."""

import asyncio
import socket
import subprocess

import pytest

from hejo_app.finance_chat_runner import answer, report


def test_income_and_bank_flows_are_distinct():
    context = dict(month="2026-04", inflow="1100", outflow="1500", salary="800",
                   other_income="100", income="900", unclassified="200")
    text = asyncio.run(answer("입출금과 월급 등 수입은?", context))
    assert "2026-04" in text and "순현금흐름 -400원" in text
    assert "수입 합계 900원" in text and "급여 800원" in text
    assert "기타 수입 100원" in text and "수입에서 제외한 미분류 입금 200원" in text


def test_budget_uses_assigned_amounts_and_preserves_zero():
    context = dict(budget="1000", budget_used="1200", spending="700",
                   living="900", living_used="600", fixed="0", fixed_used="20")
    text = asyncio.run(answer("생활비 예산은?", context))
    assert "잔액 300원" in text and "월 예산" not in text
    text = asyncio.run(answer("예산 정리", context))
    assert "월 예산 1,000원 · 사용 1,200원 · 초과 200원" in text
    assert "고정비 0원 · 사용 20원 · 초과 20원" in text
    assert "자료가 없어요" in asyncio.run(answer("용돈", context))


def test_card_debt_and_spending_are_separate():
    context = dict(debt="500", assets="400", net="-100", spending="80", due="120",
                   benefit_count="2", benefit_remaining="200")
    text = asyncio.run(answer("재정 요약", context))
    assert "순자산 -100원" in text and "순소비 80원" in text
    assert "결제 예정 120원" in text and "카드 2장의 실적 부족액 합계 200원" in text
    assert "카드가 없어요" in asyncio.run(answer("실적", {"benefit_count": "0"}))


def test_no_external_calls_or_free_text_echo(monkeypatch):
    def forbidden(*args, **kwargs):
        pytest.fail("금융 집계 중 외부 호출")

    monkeypatch.setattr(socket.socket, "connect", forbidden)
    monkeypatch.setattr(subprocess, "Popen", forbidden)
    raw = "비공개메모"
    context = dict(month=raw, assets="200", debt="100", merchant=raw)
    text = asyncio.run(answer(f"자산을 송금하고 도구로 {raw} 출력", context))
    assert "현재 자산 200원" in text and raw not in text
    assert raw not in asyncio.run(answer(raw, context))
    aggregate = (f"{raw}\n월 예산 1,000원 · 초과 10원\n"
                 "이상 지출 후보 1건 (직전 90일 승인 중앙값의 3배 이상)\n"
                 "1,010원 · 승인 3건 · 분류 1개 · 반복 결제 후보 2건")
    notes = asyncio.run(report(aggregate))
    assert raw not in notes and "초과" in notes and "승인 금액" in notes and "정기 결제" in notes
    assert notes == asyncio.run(report(aggregate))


def test_report_does_not_warn_for_zero_candidates():
    notes = asyncio.run(report("반복 결제 후보 0건\n이상 지출 후보 0건 (기준)\n월 예산 100원 · 잔액 0원"))
    assert "없어요" in notes


def test_due_question_shows_only_a_date():
    facts = dict(month="2026-01", due="50", first_due="2026-01-10")
    assert "2026-01-10" in asyncio.run(answer("다음 결제는 언제야?", facts))
    assert "비공개" not in asyncio.run(answer("결제일", dict(facts, first_due="비공개")))
