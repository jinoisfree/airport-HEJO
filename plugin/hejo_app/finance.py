"""개인 가계부의 저장 경계. 수신기와 대시보드는 같은 Store 트랜잭션을 사용한다.

`command`는 화면(`POST /finance`)과 금융 총괄 도구(hejo_finance)가 함께 쓰는 단일 장부 경로다. 도구가 부를 때만 `actor`(호출
프로필)가 있고, 그때는 같은 트랜잭션에서 호출자가 금융 총괄인지 다시 보고 장부가 바뀌면 변경 기록을 남긴다.
"""
from __future__ import annotations

import asyncio
import logging
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone

from .finance_store import authenticated_state, state_for
from .finance_bank import is_bank
from .finance_pay import is_pay
from . import finance_income, finance_duplicates, finance_changes as changes, finance_lead
from . import finance_budget, finance_benefits, finance_questions, finance_import_review
from . import finance_accounts as accounts, finance_journal as journal
from . import finance_matching as matching, finance_reconciliation as reconciliation
from . import finance_billing as billing
from . import finance_ingress as ingress, finance_ledger as ledger
from . import finance_inbox as inbox, finance_summary as summary, finance_reports as reports

KST = timezone(timedelta(hours=9))


def accept(store, token: str, body: dict) -> dict:
    with authenticated_state(store, token) as (state, device):
        result = inbox.ingest(state, device, body)
        source = body["source"].strip()
        if result["status"] != "test":
            state.setdefault("connections", {})[source] = dict(
                type="connection", source=source, last_received=store.clock.now().astimezone(KST).isoformat(),
                status="received" if result["status"] == "posted" else "review")
        return result


def _snapshot(state, month, now):
    if datetime.strptime(month, "%Y-%m").strftime("%Y-%m") != month:
        raise ValueError

    rows = summary.summarize(state, month, now)
    if state["accounts"]:
        balances = journal.balances(state)
        dues = billing.schedule(state, month)
        rows.extend(dict(a, balance=str(balances[a["id"]])) for a in state["accounts"])
        rows.extend(sorted(state["movements"], key=lambda r: datetime.fromisoformat(r["occurred_at"]), reverse=True))
        rows.extend(matching.candidates(state))
        rows.extend(finance_duplicates.candidates(state))
        rows.extend(dues)
        rows.append(summary.asset_summary(state, month, balances, dues))
    rows.append(dict(type="settings", **state["settings"]))
    rows.extend(dict(type="device", id=d["id"], name=d["name"], revoked=d["revoked"]) for d in state["devices"])
    rows.extend(dict(type="rule", merchant=m, category=c) for m, c in state["rules"].items())
    def instant(row):
        return datetime.fromisoformat(row["occurred_at"])

    rows.extend(sorted(state["inbox"], key=instant, reverse=True))
    rows.extend(reversed(state["reports"]))
    selected = (t for t in state["transactions"] if instant(t).astimezone(KST).strftime("%Y-%m") == month)
    rows.extend(sorted(selected, key=instant, reverse=True))
    rows.extend(finance_budget.rows(state, month))
    rows.extend(finance_benefits.rows(state, month))
    rows.extend(finance_questions.rows(state))
    rows.extend(state.get("connections", {}).values())
    return rows


def _save(state, cmd):
    item = None
    if cmd.get("id"):
        # 편집으로 수신 기록의 연결을 바꿀 수 없다.
        cmd.pop("inbox_id", None)
    elif cmd.get("inbox_id"):
        item = next((i for i in state["inbox"] if i["id"] == cmd["inbox_id"]), None)
        # 은행 입출금은 승인·취소 전용 원장으로 확정하지 않는다. 구버전 앱도 동일하다.
        if (not item or item["status"] not in ("review", "failed") or is_bank(item["source"])
                or is_pay(item["source"]) or (item.get("currency", "KRW") == "KRW" and
                any(a["source"] == item["source"] for a in state["accounts"]))):
            raise ValueError
    if not cmd.get("category") and not cmd.get("id") and cmd.get("kind") != "cancel":
        cmd["category"] = state["rules"].get(cmd.get("merchant"), "미분류")
    row = ledger.save(state["transactions"], cmd)
    if item:
        item.update(status="posted", transaction_id=row["id"], reason="")
    return [row]


def _movement(state, cmd):
    # 전화 수신과의 연결은 서버에서만 설정한다. 내부 계산 필드를 클라이언트에서 받지 않는다.
    allowed = {"action", "id", "kind", "account_id", "amount", "occurred_at", "peer_id",
               "merchant", "installments", "original_id", "points_id", "points_amount", "inbox_id",
               "bucket", "eligible"}
    if cmd.keys() - allowed:
        raise ValueError
    item = None
    if cmd.get("inbox_id"):
        item = next((i for i in state["inbox"] if i["id"] == cmd["inbox_id"]), None)
        if cmd.get("id") or not item or item["status"] != "review" or item["transaction_id"]:
            raise ValueError
        if item.get("amount") and item["amount"] != cmd.get("amount"):
            raise ValueError
        if item.get("currency", "KRW") != "KRW":
            raise ValueError
        if is_bank(item["source"]):
            if item.get("bank") and not any(
                a["id"] == cmd.get("account_id") and a["kind"] == "bank"
                and a["source"] in ("", item["bank"]) for a in state["accounts"]
            ):
                raise ValueError
            direction = item["reason"].split(" ")[0]
            allowed = {"withdraw", "payment", "transfer", "topup"}
            if direction == "입금":
                allowed = {"deposit"}
            elif direction != "출금":
                allowed.add("deposit")
            if cmd.get("kind") not in allowed:
                raise ValueError
        cmd = dict(cmd, occurred_at=item["occurred_at"])
    row = journal.save(state, cmd)
    if item:
        if row["kind"] == "deposit":
            row["income_kind"] = item.get("income_kind") or "unclassified"
        if item.get("funding") == "card":
            row["pay_via"] = "true"
        item.update(transaction_id=row["id"], status="posted", reason="")
        matching.auto_link(state, row)


def _asset_command(state, cmd, now):
    action = cmd["action"]
    key = cmd.get("id", "")
    if action in ("movement", "movement_delete") and key and any(
            i.get("duplicate_id") == key for i in state["inbox"]):
        raise ValueError
    if action == "account":
        accounts.save(state, cmd)
    elif action == "movement":
        _movement(state, cmd)
    elif action == "movement_delete":
        journal.delete(state, key)
    elif action == "link":
        matching.link(state, key, cmd.get("peer_id", ""))
    elif action == "deposit_transfer":
        if set(cmd) != {"action", "id", "account_id"}:
            raise ValueError
        matching.deposit_transfer(state, key, cmd["account_id"])
    elif action == "unlink":
        matching.unlink(state, key)
    elif action == "reconcile":
        if any(a["id"] == cmd.get("account_id") and a.get("archived") == "true" for a in state["accounts"]):
            raise ValueError("inactive account")
        reconciliation.reconcile(state, cmd, now)
    elif action == "income":
        finance_income.change(state, cmd)
    elif action in ("duplicate", "unduplicate"):
        finance_duplicates.change(state, cmd)
    journal.validate(state)
    return []


def _validate_books(state):
    """행을 통째로 되돌린 장부의 검증: 승인·취소 거래와 자산 원장 둘 다 본다."""
    ledger.validate(state["transactions"])
    journal.validate(state)


@contextmanager
def _ledger(store, cmd, now, actor, *, read_only=False):
    """명령 하나의 장부 트랜잭션. 도구 호출(`actor`)이면 호출자가 지금의 금융 총괄인지 같은 트랜잭션에서 확인하고,
    명령이 성공해 장부 자료가 실제로 바뀌었을 때 변경 기록 한 건을 함께 저장한다. 화면 경로(`actor` 없음)는 기록하지 않는다."""
    with state_for(store, read_only=read_only) as state:
        if actor is not None:
            finance_lead.require(state, actor)
        recording = actor is not None and not read_only and cmd["action"] != "change_undo"
        before = changes.snapshot(state) if recording else None
        yield state
        if recording:
            changes.record(state, before, actor=actor, cmd=cmd, at=now.replace(microsecond=0).isoformat())


async def command(store, runner, cmd, *, lead=None, actor=None):
    """`lead`는 금융 총괄 지정 명령(chat_state·chat_assign) 처리기(`finance_lead.FinanceLead`)이고 화면 경로만 준다."""
    if not isinstance(cmd, dict) or not isinstance(cmd.get("action"), str):
        raise ValueError
    action = cmd["action"]
    limits = {}
    if action in ("import_preview", "import_apply"):
        limits = {"content": 4 * ((1024 * 1024 + 2) // 3), "indices": 25000}
    if any(not isinstance(v, str) or len(v) > limits.get(k, 1024) for k, v in cmd.items()):
        raise ValueError
    if action.startswith("chat_"):
        if lead is None or action not in finance_lead.ACTIONS:
            raise ValueError
        return await lead.command(cmd)
    now = store.clock.now().astimezone(KST)
    if action == "report":
        return await make_report(store, runner, cmd.get("period", ""), now, cmd=cmd, actor=actor)
    if action == "configure" and cmd.get("profile"):
        profiles = await asyncio.to_thread(runner.list_profiles)
        if not any(p.name == cmd["profile"] for p in profiles):
            raise ValueError
    if action in ("import_preview", "import_apply"):
        # 압축 해제와 파일 대조가 웹앱 이벤트 루프를 막지 않게 한다.
        def review():
            with state_for(store, read_only=action == "import_preview") as state:
                return finance_import_review.command(state, cmd)
        return await asyncio.to_thread(review)
    with _ledger(store, cmd, now, actor, read_only=action in ("snapshot", "question_count", "changes")) as state:
        if action == "snapshot":
            return _snapshot(state, cmd.get("month", now.strftime("%Y-%m")), now)
        if action == "changes":
            if cmd.keys() != {"action"}:
                raise ValueError
            return changes.rows(state)
        if action == "change_undo":
            if cmd.keys() != {"action", "id"}:
                raise ValueError
            changes.undo(state, cmd["id"], _validate_books)
            return []
        if action == "question_count":
            return [dict(type="question_count", count=str(len(finance_questions.rows(state))))]
        if action == "answer":
            finance_questions.answer(state, cmd)
            journal.validate(state)
            return []
        if action in ("allocation", "allocation_copy"):
            finance_budget.change(state, cmd)
            return []
        if action in ("account_archive", "account_restore", "account_delete"):
            accounts.change(state, cmd)
            journal.validate(state)
            return []
        if action in ("account", "movement", "movement_delete", "link", "unlink", "reconcile",
                      "income", "duplicate", "unduplicate", "deposit_transfer"):
            return _asset_command(state, cmd, now)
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


async def make_report(store, runner, period, now, *, scheduled=False, cmd=None, actor=None):
    if period not in ("daily", "weekly", "monthly"):
        raise ValueError
    cmd = cmd or dict(action="report", period=period)
    with _ledger(store, cmd, now, actor, read_only=True) as state:
        if scheduled and (state["settings"][period] != "true" or any(
            r["period"] == period and datetime.fromisoformat(r["created_at"]).astimezone(KST).date() == now.date()
            for r in state["reports"]
        )):
            return []
        profile = state["settings"]["profile"]
        transactions = summary.expense_rows(state)
        month = now.strftime("%Y-%m")
        budget = state["budgets"].get(month, "0")
        options = {}
        if state["accounts"]:
            options["assets"] = summary.asset_summary(state, month, journal.balances(state),
                                                      billing.schedule(state, month))
    # Hermes 호출 중에는 SQLite 트랜잭션을 열어 두지 않는다.
    row = await reports.generate(runner, transactions, profile, period, now, budget, **options)
    with _ledger(store, cmd, now, actor) as state:  # 보고 행 추가만 이 트랜잭션에 들어 있다(도구가 만든 보고는 변경 기록 한 건)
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


async def scheduler(store, runner, open_receiver):
    while True:
        try:
            await tick(store, runner)
        except Exception:
            logging.getLogger(__name__).warning("가계부 결산을 완료하지 못했습니다.")
        await asyncio.sleep(300)
        open_receiver()  # 켤 때 포트를 못 잡은 수신기
