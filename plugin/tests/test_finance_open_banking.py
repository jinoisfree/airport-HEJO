"""가상 은행 알림을 HTTP로 보내고 대시보드에서 중복과 수입을 확인한다."""

import pytest

from harness import async_test
from hejo_app.runtime import db_path_for
from test_finance_cashflow import AT, account, receiver, reject
from test_finance_integration import command, ingest, select


SALARY = dict(event_id="direct", source="신한은행", occurred_at=AT, text="급여 입금 300,000원")
RELAY = dict(event_id="relay", source="토스", occurred_at="2026-01-01T08:35:00+09:00",
             text="신한은행 급여 입금 300,000원")
OWN = dict(event_id="own", source="토스", occurred_at=AT, text="토스뱅크 입금 500원")


@pytest.mark.parametrize("relay_first", [True, False])
@async_test
async def test_salary_and_relay_count_once_in_either_order(hermes_home, monkeypatch, relay_first):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        bank = await account(env, "bank", "신한은행")
        toss = await account(env, "bank", "토스뱅크")
        for notice in ((RELAY, SALARY) if relay_first else (SALARY, RELAY)):
            receipt = await ingest(env, token, notice)
            assert receipt["status"] == ("posted" if notice == SALARY else "review")
        before = await command(env, "snapshot")
        relay, = [i for i in select(before, "inbox") if i["source"] == "토스"]
        assert (relay["bank"], relay["direction"], relay["status"]) == ("신한은행", "deposit", "review")
        deposit, = select(before, "movement")
        assert (deposit["account_id"], deposit["income_kind"]) == (bank, "salary")
        ids = dict(id=relay["id"], peer_id=deposit["id"])
        assert select(before, "duplicate_candidate") == [dict(type="duplicate_candidate", **ids)]
        summary, = select(before, "asset_summary")
        assert (summary["salary"], summary["income"], summary["unclassified"]) == ("300000", "300000", "0")
        await reject(env, "movement", inbox_id=relay["id"], account_id=toss, kind="deposit", amount="300000")
        assert await command(env, "duplicate", **ids) == []
        await reject(env, "movement_delete", id=deposit["id"])
        assert await ingest(env, token, RELAY) == dict(id=relay["id"], status="review")
        rows = await command(env, "snapshot")
        assert not select(rows, "duplicate_candidate")
        marked, = [i for i in select(rows, "inbox") if i["id"] == relay["id"]]
        assert (marked["status"], marked["duplicate_id"]) == ("duplicate", deposit["id"])
        assert select(rows, "asset_summary") == [summary]
        assert select(rows, "account") == select(before, "account")
        assert await command(env, "unduplicate", id=relay["id"]) == []
        assert await command(env, "snapshot") == before


@async_test
async def test_same_amount_is_separate_when_confirmed(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        bank = await account(env, "bank", "토스뱅크")
        assert (await ingest(env, token, OWN))["status"] == "posted"
        second = await ingest(env, token, dict(OWN, event_id="second"))
        assert second["status"] == "review"
        rows = await command(env, "snapshot")
        pair, = select(rows, "duplicate_candidate")
        assert pair["id"] == second["id"]
        assert await command(env, "movement", inbox_id=second["id"], account_id=bank,
                             kind="deposit", amount="500") == []
        await reject(env, "duplicate", id=second["id"], peer_id=pair["peer_id"])
        rows = await command(env, "snapshot")
        assert not select(rows, "duplicate_candidate")
        assert len(select(rows, "movement")) == 2
        summary, = select(rows, "asset_summary")
        assert (summary["assets"], summary["income"], summary["unclassified"]) == ("1000", "0", "1000")


@async_test
async def test_income_excludes_linked_transfer_and_restores_choice(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        await account(env, "bank", "신한은행", "500")
        await account(env, "bank", "토스뱅크")
        await ingest(env, token, OWN)
        await ingest(env, token, dict(SALARY, event_id="out", text="출금 500원"))
        rows = await command(env, "snapshot")
        pair, = select(rows, "candidate")
        deposit = pair["peer_id"]
        await reject(env, "income", id=pair["id"], income_kind="salary")
        await reject(env, "income", id=deposit, income_kind="invalid")
        assert await command(env, "income", id=deposit, income_kind="other") == []
        before = await command(env, "snapshot")
        summary, = select(before, "asset_summary")
        assert (summary["other_income"], summary["income"], summary["unclassified"]) == ("500", "500", "0")
        assert await command(env, "link", id=pair["id"], peer_id=deposit) == []
        await reject(env, "income", id=deposit, income_kind="salary")
        linked, = select(await command(env, "snapshot"), "asset_summary")
        assert (linked["assets"], linked["income"], linked["unclassified"]) == ("500", "0", "0")
        assert await command(env, "unlink", id=deposit) == []
        assert select(await command(env, "snapshot"), "asset_summary") == [summary]


@async_test
async def test_late_withdrawal_requires_unduplicate_before_unlink(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        source = await account(env, "bank", "신한은행", "1000")
        target = await account(env, "bank", "카카오뱅크")
        receipt = await ingest(env, token, dict(OWN, text="입금 500원"))
        assert receipt["status"] == "review"
        assert await command(env, "movement", inbox_id=receipt["id"], account_id=target,
                             kind="deposit", amount="500") == []
        before = await command(env, "snapshot")
        deposit, = select(before, "movement")
        assert await command(env, "deposit_transfer", id=deposit["id"], account_id=source) == []
        linked = await command(env, "snapshot")
        outgoing, = [m for m in select(linked, "movement") if m.get("generated_from") == deposit["id"]]
        late = dict(SALARY, occurred_at=RELAY["occurred_at"], text="출금 500원")
        held = await ingest(env, token, late)
        assert held["status"] == "review"
        rows = await command(env, "snapshot")
        ids = dict(id=held["id"], peer_id=outgoing["id"])
        assert select(rows, "duplicate_candidate") == [dict(type="duplicate_candidate", **ids)]
        assert select(rows, "movement") == select(linked, "movement")
        assert await command(env, "duplicate", **ids) == []
        await reject(env, "unlink", id=deposit["id"])
        await reject(env, "unlink", id=outgoing["id"])
        marked = await command(env, "snapshot")
        item, = [i for i in select(marked, "inbox") if i["id"] == held["id"]]
        assert (item["status"], item["duplicate_id"]) == ("duplicate", outgoing["id"])
        assert select(marked, "account") == select(linked, "account")
        assert await command(env, "unduplicate", id=held["id"]) == []
        assert await command(env, "unlink", id=outgoing["id"]) == []
        restored = await command(env, "snapshot")
        assert not select(restored, "duplicate_candidate")
        for kind in ("movement", "account", "asset_summary"):
            assert select(restored, kind) == select(before, kind)


@async_test
async def test_unknown_bank_and_sensitive_notifications(hermes_home, monkeypatch, caplog):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        await account(env, "bank", "토스뱅크")
        sensitive = "신한은행 급여 입금 300,000원 로그인 인증번호 000000"
        await ingest(env, token, dict(RELAY, text=sensitive), 400)
        await ingest(env, token, dict(RELAY, bank="토스뱅크"), 400)
        notice = dict(OWN, text="입금 500원 가상송금인 잔액 98,765원")
        assert (await ingest(env, token, notice))["status"] == "review"
        rows = await command(env, "snapshot")
        item, = select(rows, "inbox")
        assert (item["bank"], item["direction"]) == ("", "deposit")
        assert not select(rows, "movement") and not select(rows, "duplicate_candidate")
    ledger = db_path_for(hermes_home).parent / "finance" / "ledger.db"
    data = ledger.read_bytes()
    for private in (token, sensitive, "가상송금인", "98,765"):
        assert private.encode() not in data and private not in str(rows) and private not in caplog.text
