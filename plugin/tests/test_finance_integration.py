"""계약 17절. 대시보드와 별도 HTTP 수신기가 같은 임시 장부를 사용하는지 확인한다."""

import asyncio
import hashlib
import json
import socket
import sqlite3
import stat
from contextlib import closing

import httpx

from harness import Env, async_test, make_env
from hejo_app import finance_ingress
from hejo_app.runtime import db_path_for
from hejo_app.finance import tick


# 시험 시계는 한국 기준 1월 1일 09시다.
APPROVAL = dict(event_id="demo-1", source="현대카드", occurred_at="2025-12-31T15:00:00Z",
                text="현대카드 승인 8,400원 일시불 구름별문구 누적 98,765원")


async def command(env: Env, action, **fields):
    response = await env.post("/finance", {"action": action, **fields})
    assert response.status_code == 200
    assert "no-store" in response.headers["cache-control"]
    payload = response.json()
    assert set(payload) == {"rows"} and isinstance(payload["rows"], list)
    for row in payload["rows"]:
        assert row["type"] and all(isinstance(value, str) for value in row.values())
        if action not in ("device_add", "device_rotate"):
            assert row["type"] != "secret" and not {"hash", "token"} & row.keys()
    return payload["rows"]


def select(rows, kind):
    return [row for row in rows if row["type"] == kind]


def finance_meta(path):
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        return {key: json.loads(value) for key, value in db.execute("SELECT key,value FROM meta")}


async def ingest(env, token, body, expected=200):
    host, port = env.runtime.receiver.server_address
    assert host == "127.0.0.1"
    async with httpx.AsyncClient(trust_env=False) as client:
        response = await client.post(f"http://{host}:{port}/ingest", json=body,
                                     headers={"Authorization": f"Bearer {token}"})
    assert response.status_code == expected
    assert "no-store" in response.headers["cache-control"]
    result = response.json()
    if expected == 200:
        assert set(result) == {"id", "status"} and result["id"]
    else:
        assert token not in response.text
        if "text" in body:
            assert body["text"] not in str(result)
    return result


@async_test
async def test_receipt_survives_restart_rotation_dismissal_and_revocation(hermes_home, monkeypatch, caplog):
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    sensitive = "로그인 인증번호 000000"
    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        device, = await command(env, "device_add", name="시험 기기")
        assert device["type"] == "secret"
        token = device["token"]
        await ingest(env, token, dict(APPROVAL, text=sensitive), 400)
        await ingest(env, token, dict(APPROVAL, occurred_at="2026-01-01"), 400)
        assert not select(await command(env, "snapshot"), "inbox")
        receipt = await ingest(env, token, APPROVAL)
        assert receipt["status"] == "posted"
        assert await ingest(env, token, APPROVAL) == receipt
        await ingest(env, token, dict(APPROVAL, text="승인 900원 다른가게"), 409)
        rows = await command(env, "snapshot")
        item, = select(rows, "inbox")
        transaction, = select(rows, "transaction")
        assert receipt["id"] == item["id"] == transaction["inbox_id"]
        assert item["transaction_id"] == transaction["id"]
        assert transaction["amount"] == "8400"
        await command(env, "dismiss", id=item["id"])

    # 교체로 원키가 덮어쓰기 전에 SQLite를 닫고 실제 저장 내용을 검사한다.
    main = db_path_for(hermes_home)
    folder = main.parent / "finance"
    assert stat.S_IMODE(folder.stat().st_mode) == 0o700
    ledger, devices = folder / "ledger.db", folder / "devices.db"
    with closing(sqlite3.connect(main.as_uri() + "?mode=ro", uri=True)) as db:
        assert not db.execute("SELECT key FROM meta WHERE key GLOB 'finance:*'").fetchall()
    state = finance_meta(ledger)
    assert state["transactions"] == [transaction]
    assert "devices" not in state
    keys = finance_meta(devices)
    assert set(keys) == {"devices"}
    digest = hashlib.sha256(f"hejo_app/finance/device/v2\0{device['id']}\0{token}".encode()).hexdigest()
    assert keys["devices"] == [dict(id=device["id"], name="시험 기기", revoked="false",
                                    scheme="sha256-v2", hash=digest)]
    data = main.read_bytes() + ledger.read_bytes()
    assert digest.encode() not in data
    data += devices.read_bytes()
    for private in (token, sensitive, "98,765"):
        assert private.encode() not in data and private not in str(rows) and private not in caplog.text

    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        await command(env, "snapshot")
        assert await ingest(env, token, APPROVAL) == receipt
        replacement, = await command(env, "device_rotate", id=device["id"])
        assert replacement["id"] == device["id"] and replacement["token"] != token
        await ingest(env, token, APPROVAL, 401)
        assert await ingest(env, replacement["token"], APPROVAL) == receipt
        await command(env, "device_revoke", id=device["id"])
        await ingest(env, replacement["token"], APPROVAL, 401)
        rows = await command(env, "snapshot")
        assert select(rows, "device") == [dict(type="device", id=device["id"], name="시험 기기", revoked="true")]
        assert not select(rows, "inbox")
        assert select(rows, "transaction") == [transaction]


@async_test
async def test_installations_keep_separate_ledgers_and_device_keys(hermes_home, monkeypatch):
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    other = hermes_home.parent / "other_home"
    other.mkdir()
    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        first, = await command(env, "device_add", name="첫 기기")
        receipt = await ingest(env, first["token"], APPROVAL)

    with monkeypatch.context() as local:
        local.setenv("HERMES_HOME", str(other))
        async with make_env(other) as env:
            env.runtime.auto_poll = True
            rows = await command(env, "snapshot")
            assert not select(rows, "device") and not select(rows, "transaction")
            second, = await command(env, "device_add", name="둘째 기기")
            await ingest(env, first["token"], APPROVAL, 401)
            other_receipt = await ingest(env, second["token"], APPROVAL)
            assert other_receipt["status"] == "posted" and other_receipt["id"] != receipt["id"]

    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        rows = await command(env, "snapshot")
        assert [d["id"] for d in select(rows, "device")] == [first["id"]]
        assert [t["inbox_id"] for t in select(rows, "transaction")] == [receipt["id"]]
        await ingest(env, second["token"], APPROVAL, 401)
        assert await ingest(env, first["token"], APPROVAL) == receipt


@async_test
async def test_net_spending_review_and_opt_in_report(hermes_home, monkeypatch):
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        device, = await command(env, "device_add", name="시험 기기")
        token = device["token"]
        await command(env, "rule", merchant="구름별문구", category="학용품")
        await command(env, "budget", month="2026-01", amount="10000")
        await ingest(env, token, APPROVAL)
        approval, = select(await command(env, "snapshot"), "transaction")
        assert approval["category"] == "학용품" and approval["kind"] == "approve"
        duplicate = await ingest(env, token, dict(APPROVAL, event_id="demo-2"))
        assert duplicate["status"] == "review"
        cancel = dict(event_id="demo-3", source="현대카드", occurred_at="2026-01-01T08:00:00+09:00",
                      kind="cancel", original_id=approval["id"], amount="2000")
        assert (await ingest(env, token, cancel))["status"] == "posted"
        excess = await ingest(env, token, dict(cancel, event_id="demo-4", amount="6401"))
        assert excess["status"] == "review"
        for invalid in [dict(action="delete", id=approval["id"]), dict(action="save", id=approval["id"], amount="1"),
                        dict(action="budget", month="2026-01", amount=0)]:
            response = await env.post("/finance", invalid)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"

        rows = await command(env, "snapshot", month="2026-01")
        transactions = select(rows, "transaction")
        assert len(transactions) == 2 and approval in transactions
        refund, = [row for row in transactions if row["kind"] == "cancel"]
        assert refund["original_id"] == approval["id"] and refund["amount"] == "2000"
        assert select(rows, "summary") == [dict(type="summary", month="2026-01", currency="KRW",
                                               total="6400", today="6400", previous="0", budget="10000")]
        for kind, name in [("category", "학용품"), ("card", "현대카드")]:
            assert select(rows, kind) == [dict(type=kind, name=name, currency="KRW", total="6400")]
        following = await command(env, "snapshot", month="2026-02")
        assert not select(following, "transaction")
        assert select(following, "summary")[0]["previous"] == "6400"

        local, = await command(env, "report", period="monthly")
        assert local["status"] == "local" and "6,400원" in local["text"] and "3,600원" in local["text"]
        assert not env.fake.calls_of("run_turn")
        await command(env, "configure", profile="nova")
        report, = await command(env, "report", period="daily")
        assert not env.fake.calls_of("run_turn")
        assert "6,400원" in report["text"]
        for private in (token, approval["id"], "구름별문구", "현대카드", "학용품"):
            assert private not in report["text"]
        snapshot = await command(env, "snapshot")
        assert local in select(snapshot, "report") and report in select(snapshot, "report")
        assert select(snapshot, "inbox") == select(rows, "inbox")
        assert not env.runtime.store.all("SELECT * FROM messages")
        assert not env.runtime.store.all("SELECT * FROM events")


@async_test
async def test_kb_bank_notifications_cannot_duplicate_card_spending(hermes_home, monkeypatch, caplog):
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    async with make_env(hermes_home) as env:
        env.runtime.auto_poll = True
        device, = await command(env, "device_add", name="시험 기기")
        token = device["token"]
        approval = dict(APPROVAL, source="KB국민카드", text="[KB Pay] 승인 8,400원 일시불 구름별문구")
        cancel = dict(approval, event_id="demo-2", occurred_at="2026-01-01T09:02:00+09:00",
                      text="KB국민카드 승인취소 2,000원 구름별문구")
        for body in (approval, cancel):
            assert (await ingest(env, token, body))["status"] == "posted"

        bank = dict(source="KB국민은행", occurred_at=approval["occurred_at"])
        await ingest(env, token, dict(bank, event_id="auth", text="출금 8,400원 인증번호 000000"), 400)
        for direction, amount in [("출금", "8,400"), ("입금", "2,000"), ("이체", "3,000")]:
            notice = dict(bank, event_id=direction, text=f"{direction} {amount}원 잔액 9,876,543,210원")
            receipt = await ingest(env, token, notice)
            assert receipt["status"] == "review"
            assert await ingest(env, token, notice) == receipt
            item, = await command(env, "retry", id=receipt["id"])
            assert item["status"] == "review" and item["transaction_id"] == ""
            assert item["reason"] == f"{direction} · 자동 합산 제외"
            assert item["amount"] == amount.replace(",", "") and item["currency"] == "KRW"
            response = await env.post("/finance", dict(
                action="save", inbox_id=item["id"], kind="approve", merchant="구름별문구",
                amount=item["amount"], currency="KRW", occurred_at=item["occurred_at"],
            ))
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"

        rows = await command(env, "snapshot")
        assert len(select(rows, "inbox")) == 5
        refund, purchase = select(rows, "transaction")
        assert purchase["card"] == refund["card"] == "KB국민카드"
        assert purchase["kind"] == "approve" and refund["kind"] == "cancel"
        assert refund["original_id"] == purchase["id"]
        assert select(rows, "summary")[0]["total"] == "6400"

    ledger = db_path_for(hermes_home).parent / "finance" / "ledger.db"
    data = ledger.read_bytes()
    for private in ("9,876,543,210", "9876543210", "인증번호"):
        assert private.encode() not in data and private not in str(rows) and private not in caplog.text


@async_test
async def test_scheduler_time_and_repeated_ticks(hermes_home):
    async with make_env(hermes_home) as env:
        await command(env, "configure", daily="true", weekly="true", monthly="true")
        env.clock.advance(12 * 3600 - 1)
        await tick(env.runtime.store, env.fake)
        assert not select(await command(env, "snapshot"), "report")
        env.clock.advance(1)
        for _ in range(2):
            await tick(env.runtime.store, env.fake)
        assert [r["period"] for r in select(await command(env, "snapshot"), "report")] == ["daily"]
        env.clock.advance(3 * 86400)  # 일요일
        await tick(env.runtime.store, env.fake)
        env.clock.advance(27 * 86400)  # 1월 말일
        await tick(env.runtime.store, env.fake)
        rows = select(await command(env, "snapshot"), "report")
        assert [r["period"] for r in rows] == ["monthly", "daily", "weekly", "daily", "daily"]
        assert not env.fake.calls_of("run_turn")


@async_test
async def test_receiver_opens_on_the_next_cycle_once_the_port_is_free(hermes_home, monkeypatch):
    """R-02: 켤 때 포트를 못 잡아도 5분마다 도는 가계부 작업이 다시 연다. 열려 있으면 그대로 둔다."""
    sleep, waiting, cycle = asyncio.sleep, asyncio.Event(), asyncio.Event()

    async def next_cycle(seconds, *result):
        if seconds != 300:
            return await sleep(seconds, *result)
        waiting.set()
        await cycle.wait()
        cycle.clear()

    async def pass_cycle():
        waiting.clear()
        cycle.set()
        await asyncio.wait_for(waiting.wait(), 5)

    monkeypatch.setattr(asyncio, "sleep", next_cycle)
    with socket.create_server(("127.0.0.1", 0)) as busy:
        port = busy.getsockname()[1]
        monkeypatch.setenv("HEJO_FINANCE_PORT", str(port))
        async with make_env(hermes_home) as env:
            env.runtime.auto_poll = True
            device, = await command(env, "device_add", name="시험 기기")
            await asyncio.wait_for(waiting.wait(), 5)
            await pass_cycle()
            assert env.runtime.receiver is None  # 아직 다른 프로그램이 쓰고 있다
            busy.close()
            await pass_cycle()
            opened = env.runtime.receiver
            assert opened.server_address == ("127.0.0.1", port)
            assert (await ingest(env, device["token"], APPROVAL))["status"] == "posted"


@async_test
async def test_open_receiver_is_kept_and_closed_only_after_the_finance_work_has_stopped(hermes_home, monkeypatch):
    """R-02: 열려 있으면 다시 열지 않는다. 가계부 작업이 도는 채로 닫으면 그 작업이 다시 열 수 있으므로 멈춘 뒤에 닫는다."""
    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    async with make_env(hermes_home) as env:
        rt, stop, closed = env.runtime, finance_ingress.stop, []
        rt.auto_poll = True
        await command(env, "snapshot")
        tasks, receiver = list(rt.tasks), rt.receiver
        assert receiver is not None and any(t.get_coro().__name__ == "scheduler" and not t.done() for t in tasks)
        rt.open_receiver()
        assert rt.receiver is receiver

        def watched(handle):
            closed.append((handle, all(t.done() for t in tasks)))
            stop(handle)

        monkeypatch.setattr(finance_ingress, "stop", watched)
        await rt.shutdown()
        assert closed == [(receiver, True)]
        assert rt.receiver is None and rt.tasks == []
