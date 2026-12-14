"""계약 17절의 자산 원장을 대시보드와 임시 HTTP 수신기에서 함께 검증한다."""

from contextlib import asynccontextmanager

import pytest

from harness import async_test, make_env
from test_finance_integration import APPROVAL, command, ingest, select


AT = "2026-01-01T08:30:00+09:00"
BANK = dict(source="가상은행", occurred_at=AT)


@asynccontextmanager
async def receiver(hermes_home, monkeypatch):
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        device, = await command(env, "device_add", name="시험 기기")
        yield env, device["token"]


async def account(env, kind, source, opening="0", **fields):
    if kind == "credit":
        fields.update(close_day="20", due_day="15")
    assert await command(env, "account", name=kind, kind=kind, source=source,
                         opening=opening, opened_at="2026-01-01T08:00:00+09:00", **fields) == []
    rows = await command(env, "snapshot")
    row, = [a for a in select(rows, "account") if a["kind"] == kind and a["source"] == source]
    return row["id"]


async def reject(env, action, **fields):
    response = await env.post("/finance", dict(action=action, **fields))
    assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"


@async_test
async def test_opening_keeps_previous_transactions_and_review_after_restart(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        await ingest(env, token, APPROVAL)
        await command(env, "save", kind="approve", amount="350", currency="USD",
                      merchant="가상서점", occurred_at=AT)
        old = select(await command(env, "snapshot"), "transaction")
        assert len(old) == 2
        notice = dict(BANK, event_id="bank", text="입금 3,000원")
        receipt = await ingest(env, token, notice)
        assert receipt["status"] == "review"
        await account(env, "bank", BANK["source"], "9000")
        await account(env, "credit", APPROVAL["source"])
        await command(env, "retry", id=receipt["id"])
        assert await ingest(env, token, notice) == receipt
        late = dict(notice, event_id="before", occurred_at="2026-01-01T07:59:59+09:00")
        assert (await ingest(env, token, late))["status"] == "review"

    async with make_env(hermes_home) as env:
        rows = await command(env, "snapshot")
        assert select(rows, "transaction") == old
        assert {r["currency"]: r["total"] for r in select(rows, "summary")} == {"KRW": "8400", "USD": "350"}
        assert not select(rows, "movement")
        summary, = select(rows, "asset_summary")
        assert (summary["assets"], summary["debt"]) == ("9000", "0")


@async_test
async def test_reconcile_rejects_stale_balance_after_deposit(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        bank = await account(env, "bank", BANK["source"], "10000")
        notice = dict(BANK, event_id="deposit", text="입금 3,000원")
        assert (await ingest(env, token, notice))["status"] == "posted"
        before = await command(env, "snapshot")
        await reject(env, "reconcile", account_id=bank, actual="12800", expected="10000")
        assert await command(env, "snapshot") == before
        assert await command(env, "reconcile", account_id=bank, actual="12800", expected="13000") == []
        rows = await command(env, "snapshot")
        assert {(m["kind"], m["delta"]) for m in select(rows, "movement")} == {
            ("deposit", "3000"), ("adjustment", "-200"),
        }
        summary, = select(rows, "asset_summary")
        assert (summary["net"], summary["inflow"], summary["outflow"], summary["spending"]) == (
            "12800", "3000", "0", "0",
        )


@async_test
async def test_deposit_transfer_retry_and_unlink_restore_income(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        source = await account(env, "bank", "신한은행", "10000")
        target = await account(env, "bank", "카카오뱅크")
        notice = dict(source="카카오뱅크", occurred_at=AT, event_id="deposit", text="입금 3,000원")
        assert (await ingest(env, token, notice))["status"] == "posted"
        deposit, = select(await command(env, "snapshot"), "movement")
        key = deposit["id"]
        await command(env, "income", id=key, income_kind="other")
        before = await command(env, "snapshot")
        summary, = select(before, "asset_summary")
        assert summary["income"] == "3000"
        await reject(env, "deposit_transfer", id=key, account_id=target)
        await reject(env, "deposit_transfer", id=key, account_id=source, amount="1000")
        assert await command(env, "snapshot") == before
        assert await command(env, "deposit_transfer", id=key, account_id=source) == []
        linked = await command(env, "snapshot")
        incoming, = [m for m in select(linked, "movement") if m["id"] == key]
        outgoing, = [m for m in select(linked, "movement") if m["id"] != key]
        assert (outgoing["kind"], outgoing["account_id"], outgoing["delta"], outgoing["occurred_at"]) == (
            "withdraw", source, "-3000", AT,
        )
        assert (incoming["link_id"], outgoing["link_id"], outgoing["generated_from"]) == (
            outgoing["id"], key, key,
        )
        assert {a["id"]: a["balance"] for a in select(linked, "account")} == {
            source: "7000", target: "3000",
        }
        summary, = select(linked, "asset_summary")
        assert (summary["net"], summary["income"], summary["unclassified"]) == ("10000", "0", "0")
        assert await command(env, "deposit_transfer", id=key, account_id=source) == []
        assert await command(env, "snapshot") == linked
        assert await command(env, "unlink", id=key) == []
        assert await command(env, "snapshot") == before


@async_test
async def test_deposit_transfer_rejects_existing_withdrawal_at_five_minutes(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        source = await account(env, "bank", "신한은행", "10000")
        await account(env, "bank", "카카오뱅크")
        withdrawal = dict(source="신한은행", event_id="out", text="출금 3,000원", occurred_at=AT)
        incoming = dict(source="카카오뱅크", event_id="in", text="입금 3,000원",
                        occurred_at="2026-01-01T08:35:00+09:00")
        for notice in (withdrawal, incoming):
            assert (await ingest(env, token, notice))["status"] == "posted"
        before = await command(env, "snapshot")
        pair, = select(before, "candidate")
        await reject(env, "deposit_transfer", id=pair["peer_id"], account_id=source)
        assert await command(env, "snapshot") == before


@async_test
async def test_payment_and_topup_bank_duplicates_are_reversible(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        bank = await account(env, "bank", BANK["source"], "40000")
        card = await account(env, "credit", "KB국민카드", "9000", linked_id=bank)
        wallet = await account(env, "wallet", "카카오페이", linked_id=bank)
        for body in (
            dict(BANK, event_id="payment", text="출금 6,000원 KB국민카드 대금"),
            dict(BANK, event_id="withdraw", text="출금 5,000원"),
            dict(source="카카오페이", occurred_at=AT, event_id="topup", text="카카오페이머니 충전 5,000원"),
        ):
            assert (await ingest(env, token, body))["status"] == "posted"
        before = await command(env, "snapshot")
        pair, = select(before, "candidate")
        ids = dict(id=pair["id"], peer_id=pair["peer_id"])
        assert await command(env, "link", **ids) == []
        rows = await command(env, "snapshot")
        assert not select(rows, "candidate")
        assert {a["id"]: a["balance"] for a in select(rows, "account")} == {
            bank: "29000", card: "3000", wallet: "5000",
        }
        summary, = select(rows, "asset_summary")
        assert (summary["net"], summary["outflow"], summary["spending"], summary["due"]) == (
            "31000", "11000", "0", "3000",
        )
        await reject(env, "link", **ids)
        await reject(env, "movement_delete", id=pair["id"])
        assert await command(env, "snapshot") == rows
        assert await command(env, "unlink", id=pair["peer_id"]) == []
        restored = await command(env, "snapshot")
        assert select(restored, "asset_summary") == select(before, "asset_summary")
        assert select(restored, "account") == select(before, "account")


@pytest.mark.parametrize("pay_first", [True, False])
@async_test
async def test_card_and_pay_count_once_in_either_order(hermes_home, monkeypatch, pay_first):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        card = await account(env, "credit", "KB국민카드")
        await account(env, "points", "네이버페이", "1000")
        pay = dict(source="네이버페이", event_id="pay", occurred_at=AT,
                   text="네이버페이 국민카드 결제 8,400원 가맹점: 서점\n포인트 400P 사용")
        approval = dict(source="KB국민카드", event_id="card", occurred_at=AT,
                        kind="approve", merchant="서점", amount="8400", currency="KRW")
        for body in ((pay, approval) if pay_first else (approval, pay)):
            receipt = await ingest(env, token, body)
            assert receipt["status"] == "posted"
            assert await ingest(env, token, body) == receipt
        rows = await command(env, "snapshot")
        first, second = select(rows, "movement")
        assert (first["link_id"], second["link_id"]) == (second["id"], first["id"])
        summary, = select(rows, "asset_summary")
        assert (summary["debt"], summary["spending"], summary["points"], summary["net"]) == (
            "8400", "8400", "600", "-8400",
        )
        assert select(rows, "summary")[0]["total"] == "8400"
        following = await command(env, "snapshot", month="2026-02")
        due, = select(following, "due")
        assert (due["account_id"], due["date"], due["amount"]) == (card, "2026-02-15", "8400")
