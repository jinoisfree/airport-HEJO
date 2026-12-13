"""은행 파일 선택과 늦게 도착한 알림이 같은 원장을 중복 변경하지 않는다."""

from harness import async_test, make_env
from hejo_app.runtime import db_path_for
from test_finance_cashflow import AT, BANK, account, receiver, reject
from test_finance_import import command as encode_file
from test_finance_integration import command, ingest, select


@async_test
async def test_import_rechecks_selection_atomically_and_discards_original(hermes_home):
    content = encode_file(("거래일시,구분,금액,메모\n"
                           "2026-01-01 08:30,입금,1000,가상파일메모\n"
                           "2026-01-01 08:45,출금,250,가상파일메모").encode())
    async with make_env(hermes_home) as env:
        bank = await account(env, "bank", BANK["source"])
        fields = dict(account_id=bank, **content)
        before = await command(env, "snapshot")
        preview = await command(env, "import_preview", **fields)
        assert preview == [
            dict(type="import", index="0", occurred_at=AT, kind="deposit", amount="1000", status="new"),
            dict(type="import", index="1", occurred_at="2026-01-01T08:45:00+09:00",
                 kind="withdraw", amount="250", status="new")]
        assert await command(env, "snapshot") == before
        assert await command(env, "import_apply", **fields, indices="0") == []

    async with make_env(hermes_home) as env:
        after = await command(env, "snapshot")
        assert select(after, "account")[0]["balance"] == "1000"
        await reject(env, "import_apply", **fields, indices="1,0")
        assert await command(env, "snapshot") == after
        assert await command(env, "import_preview", **fields) == [dict(preview[0], status="duplicate"), preview[1]]
        await command(env, "import_apply", **fields, indices="1")
        rows = await command(env, "snapshot")
        assert select(rows, "account")[0]["balance"] == "750"
        assert len(select(rows, "movement")) == 2
        assert await command(env, "question_count") == [dict(type="question_count", count="1")]
        assert not env.fake.calls_of("run_turn")
        assert not env.runtime.store.all("SELECT * FROM messages")

    ledger = db_path_for(hermes_home).parent / "finance" / "ledger.db"
    data = ledger.read_bytes()
    for private in ("가상파일메모", content["content"]):
        assert private.encode() not in data and private not in str(rows)


@async_test
async def test_late_notifications_after_import_and_manual_entry_are_held(hermes_home, monkeypatch):
    async with receiver(hermes_home, monkeypatch) as (env, token):
        bank = await account(env, "bank", BANK["source"], "2000")
        fields = dict(account_id=bank, **encode_file("거래일시,구분,금액\n2026-01-01 08:30,입금,1000".encode()))
        await command(env, "import_apply", **fields, indices="0")
        await command(env, "movement", account_id=bank, kind="withdraw", amount="500", occurred_at=AT)
        before = await command(env, "snapshot")
        for direction, amount in (("입금", "1,000"), ("출금", "500")):
            notice = dict(BANK, event_id=direction, text=f"{direction} {amount}원",
                          occurred_at="2026-01-01T08:32:00+09:00")
            assert (await ingest(env, token, notice))["status"] == "review"
        rows = await command(env, "snapshot")
        assert select(rows, "movement") == select(before, "movement")
        assert select(rows, "account") == select(before, "account")
        connection, = select(rows, "connection")
        assert connection["source"] == BANK["source"] and connection["status"] == "review"
        assert connection["last_received"]
        assert not env.fake.calls_of("run_turn")
