"""계약 17절의 배분, 카드 실적, 보관과 입금 질문을 대시보드에서 검증한다."""

from harness import async_test, make_env
from test_finance_cashflow import AT, BANK, account, receiver, reject
from test_finance_integration import command, ingest, select


@async_test
async def test_allocation_and_credit_eligibility_survive_restart(hermes_home):
    amounts = dict(salary="1000", allowance="100", living="400", fixed="300", investment="200")
    async with make_env(hermes_home) as env:
        card = await account(env, "credit", "가상카드", threshold="500", weekend_early="true")
        bank = await account(env, "bank", "생활은행", "1000")
        savings = await account(env, "bank", "저축은행")
        await command(env, "budget", month="2026-01", amount="750")
        await command(env, "allocation", month="2026-01", **amounts)
        await reject(env, "allocation", month="2026-01", **dict(amounts, salary="999"))
        await command(env, "allocation_copy", month="2026-02")
        purchase = dict(kind="purchase", account_id=card, occurred_at=AT, amount="300")
        await reject(env, "movement", **purchase, bucket="investment")
        await command(env, "movement", **purchase, bucket="living", installments="2")
        original, = select(await command(env, "snapshot"), "movement")
        await command(env, "movement", kind="refund", original_id=original["id"], account_id=card,
                      amount="40", occurred_at="2026-01-02T09:00:00+09:00")
        await command(env, "movement", **dict(purchase, amount="50"), eligible="false")
        await command(env, "movement", kind="transfer", account_id=bank, peer_id=savings,
                      bucket="investment", amount="150", occurred_at=AT)

    async with make_env(hermes_home) as env:
        rows = await command(env, "snapshot", month="2026-01")
        assert select(rows, "summary")[0]["budget"] == "750"
        assert select(rows, "allocation") == [
            dict(type="allocation", month="2026-01", **amounts, allowance_used="0", fixed_used="0",
                 living_used="260", investment_used="150", unassigned="50")]
        assert select(rows, "benefit") == [
            dict(type="benefit", month="2026-01", account_id=card, threshold="500",
                 actual="260", remaining="240")]
        following = await command(env, "snapshot", month="2026-02")
        assert select(following, "allocation") == [
            dict(type="allocation", month="2026-02", **amounts, allowance_used="0", fixed_used="0",
                 living_used="0", investment_used="0", unassigned="0")]
        assert select(following, "benefit")[0]["actual"] == "0"
        assert sorted((r["date"], r["amount"]) for r in select(following, "due")) == [
            ("2026-02-13", "130"), ("2026-02-13", "50")]


@async_test
async def test_archive_preserves_history_and_stops_new_entries(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        bank = await account(env, "bank", BANK["source"])
        card = await account(env, "credit", "가상카드", linked_id=bank)
        await reject(env, "account_archive", id=bank)
        await command(env, "account", id=card, linked_id="")
        await command(env, "account_delete", id=card)
        deposit = dict(kind="deposit", account_id=bank, amount="100", occurred_at=AT)
        await command(env, "movement", **deposit)
        before = await command(env, "snapshot")
        await command(env, "account_archive", id=bank)
        await reject(env, "movement", **deposit)
        await reject(env, "account_delete", id=bank)
        notice = dict(BANK, event_id="archived", text="입금 500원")
        assert (await ingest(env, token, notice))["status"] == "review"
        rows = await command(env, "snapshot")
        row, = select(rows, "account")
        assert (row["archived"], row["balance"]) == ("true", "100")
        assert select(rows, "movement") == select(before, "movement")
        await command(env, "account_restore", id=bank)
        assert (await ingest(env, token, dict(notice, event_id="restored", text="입금 700원")))["status"] == "posted"
        assert select(await command(env, "snapshot"), "account")[0]["balance"] == "800"


@async_test
async def test_questions_answer_once_and_exclude_refund_and_transfer_from_income(hermes_home):
    async with make_env(hermes_home) as env:
        bank = await account(env, "bank", "입금은행")
        source = await account(env, "bank", "출금은행", "500")
        for amount in ("100", "200", "300", "400"):
            await command(env, "movement", account_id=bank, kind="deposit", amount=amount, occurred_at=AT)
        assert await command(env, "question_count") == [dict(type="question_count", count="4")]
        rows = await command(env, "snapshot")
        questions = {q["amount"]: q for q in select(rows, "question")}
        for row in select(rows, "movement"):
            assert questions[row["amount"]] == dict(type="question", id=row["id"], account_id=bank,
                                                    amount=row["amount"], occurred_at=row["occurred_at"])
        transfer = dict(id=questions["400"]["id"], answer="transfer")
        await reject(env, "answer", **transfer)
        await command(env, "answer", **transfer, account_id=source)
        for amount, choice in (("100", "salary"), ("200", "other"), ("300", "refund")):
            key = questions[amount]["id"]
            assert await command(env, "answer", id=key, answer=choice) == []
            await reject(env, "answer", id=key, answer="salary")
        assert await command(env, "question_count") == [dict(type="question_count", count="0")]
        after = await command(env, "snapshot")
        assert not select(after, "question")
        summary, = select(after, "asset_summary")
        assert (summary["salary"], summary["other_income"], summary["income"],
                summary["unclassified"], summary["assets"]) == ("100", "200", "300", "0", "1100")
        assert not env.fake.calls_of("run_turn")
        assert not env.runtime.store.all("SELECT * FROM messages")
