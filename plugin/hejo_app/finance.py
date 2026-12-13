"""개인 가계부의 저장 경계. 수신기와 대시보드는 같은 Store 트랜잭션을 사용한다."""
from __future__ import annotations

import asyncio
import json
import logging
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone

from . import finance_ingress as ingress, finance_ledger as ledger
from . import finance_inbox as inbox, finance_summary as summary, finance_reports as reports

KST = timezone(timedelta(hours=9))


@contextmanager
def state_for(store, *, read_only=False):
    # 기존 meta 키 공간에 구획별로 보관한다. 읽기와 쓰기 사이에 await하지 않는다.
    with store.txn():
        state = dict(devices=[], inbox=[], transactions=[], rules={}, budgets={}, receipts={},
                     reports=[], settings=dict(profile="", daily="false", weekly="false",
                                               monthly="false", budget_alert="false"))
        old = {}
        for r in store.all("SELECT key,value FROM meta WHERE key GLOB 'finance:*'"):
            name = r["key"].split(":", 1)[1]
            old[name] = r["value"]
            state[name] = json.loads(r["value"])
        yield state
        if read_only:
            return
        for key, value in state.items():
            encoded = json.dumps(value, ensure_ascii=False, separators=(",", ":"))
            if old.get(key) != encoded:
                store.run("INSERT OR REPLACE INTO meta(key,value) VALUES (?,?)", ("finance:" + key, encoded))


def accept(store, token: str, body: dict) -> dict:
    with store.txn():
        # 잘못된 기기 키 요청은 거래 내역 전체를 읽기 전에 거부한다.
        devices = store.scalar("SELECT value FROM meta WHERE key='finance:devices'", default="[]")
        device = ingress.authenticate(json.loads(devices), token)
        with state_for(store) as state:
            return inbox.ingest(state, device, body)


def _snapshot(state, month, now):
    if datetime.strptime(month, "%Y-%m").strftime("%Y-%m") != month:
        raise ValueError

    rows = summary.summarize(state, month, now)
    rows.append(dict(type="settings", **state["settings"]))
    rows.extend(dict(type="device", id=d["id"], name=d["name"], revoked=d["revoked"]) for d in state["devices"])
    rows.extend(dict(type="rule", merchant=m, category=c) for m, c in state["rules"].items())
    def instant(row):
        return datetime.fromisoformat(row["occurred_at"])

    rows.extend(sorted(state["inbox"], key=instant, reverse=True))
    rows.extend(reversed(state["reports"]))
    selected = (t for t in state["transactions"] if instant(t).astimezone(KST).strftime("%Y-%m") == month)
    rows.extend(sorted(selected, key=instant, reverse=True))
    return rows


def _save(state, cmd):
    item = None
    if cmd.get("id"):
        # 편집으로 수신 기록의 연결을 바꿀 수 없다.
        cmd.pop("inbox_id", None)
    elif cmd.get("inbox_id"):
        item = next((i for i in state["inbox"] if i["id"] == cmd["inbox_id"]), None)
        if not item or item["status"] not in ("review", "failed"):
            raise ValueError
    if not cmd.get("category") and not cmd.get("id") and cmd.get("kind") != "cancel":
        cmd["category"] = state["rules"].get(cmd.get("merchant"), "미분류")
    row = ledger.save(state["transactions"], cmd)
    if item:
        item.update(status="posted", transaction_id=row["id"], reason="")
    return [row]


async def command(store, runner, cmd):
    if not isinstance(cmd, dict) or not all(isinstance(v, str) and len(v) <= 1024 for v in cmd.values()):
        raise ValueError
    action = cmd.get("action", "")
    now = store.clock.now().astimezone(KST)
    if action == "report":
        return await make_report(store, runner, cmd.get("period", ""), now)
    if action == "configure" and cmd.get("profile"):
        profiles = await asyncio.to_thread(runner.list_profiles)
        if not any(p.name == cmd["profile"] for p in profiles):
            raise ValueError
    with state_for(store, read_only=action == "snapshot") as state:
        if action == "snapshot":
            return _snapshot(state, cmd.get("month", now.strftime("%Y-%m")), now)
        if action in ("device_add", "device_rotate", "device_revoke"):
            return ingress.device_command(state["devices"], cmd)
        if action in ("test", "read", "retry", "dismiss"):
            return inbox.change(state, cmd, store.now_ts())
        if action == "save":
            return _save(state, cmd.copy())
        if action == "delete":
            key = cmd.get("id", "")
            ledger.delete(state["transactions"], key)
            for item in state["inbox"]:
                if item.get("transaction_id") == key:
                    item.update(status="review", transaction_id="", reason="기장한 거래를 삭제했습니다.")
            return []
        if action in ("budget", "rule", "unrule"):
            summary.change(state, cmd)
            return []
        if action == "configure":
            updated = {k: cmd.get(k, v) for k, v in state["settings"].items()}
            if any(v not in ("true", "false") for k,v in updated.items() if k != "profile"):
                raise ValueError
            state["settings"] = updated
            return []
        raise ValueError


async def make_report(store, runner, period, now, *, scheduled=False):
    if period not in ("daily", "weekly", "monthly"):
        raise ValueError
    with state_for(store, read_only=True) as state:
        if scheduled and (state["settings"][period] != "true" or any(
            r["period"] == period and datetime.fromisoformat(r["created_at"]).astimezone(KST).date() == now.date()
            for r in state["reports"]
        )):
            return []
        profile = state["settings"]["profile"]
        transactions = state["transactions"]
        budget = state["budgets"].get(now.strftime("%Y-%m"), "0")
    # Hermes 호출 중에는 SQLite 트랜잭션을 열어 두지 않는다.
    row = await reports.generate(runner, transactions, profile, period, now, budget)
    with state_for(store) as state:
        state["reports"].append(row)
    return [row]


async def tick(store, runner):
    now = store.clock.now().astimezone(KST)
    if now.hour >= 21:
        periods = ["daily"]
        if now.weekday() == 6:
            periods.append("weekly")
        if (now + timedelta(days=1)).day == 1:
            periods.append("monthly")
        for period in periods:
            await make_report(store, runner, period, now, scheduled=True)


async def scheduler(store, runner):
    while True:
        try:
            await tick(store, runner)
        except Exception:
            logging.getLogger(__name__).warning("가계부 결산을 완료하지 못했습니다.")
        await asyncio.sleep(300)
