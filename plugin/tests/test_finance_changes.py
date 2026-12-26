"""금융 총괄 도구의 변경 기록과 되돌리기(수락 시험 T9·T9b), 옛 금융 채팅 제거와 저장 호환(T5·T5b).

보호하는 계약: 17절 **변경 기록과 되돌리기**(도구로 장부가 실제로 바뀐 때만 한 건, 장부 변경과 같은 트랜잭션, changes 모양·순서,
change_undo는 그 변경이 건드린 자료만 되돌리고 status만 undone, 뒤에 바뀐 자료면 거절·장부 불변, 관련 없는 변경 뒤에는 되돌림,
최근 20건만 되돌릴 수 있고 넘친 기록은 locked, 200건 상한, 화면 경로 변경은 기록하지 않음), 17절 **금융 총괄 대화**의 없어진 명령
(400), 10절 스키마 3 안의 열 추가(번호 그대로, 기존 행은 general·NULL·NULL). 도구는 루트 `register(ctx)`가 등록한 핸들러로만 부른다.
"""

from __future__ import annotations

import sqlite3
from contextlib import closing

import pytest

from finance_agent_util import AT, change_log, finance, ledger, rejected
from harness import TestClock, async_test, make_env
from hejo_app import finance_changes, finance_store, finance_tool, store as store_mod
from hejo_app.constants import FINANCE_CHANGE_LOG_MAX, FINANCE_CHANGE_UNDO_MAX
from hejo_app.finance_store import state_for
from hejo_app.store import Store
from test_finance_cashflow import account
from test_finance_tool import SAVE, deposit, lead_env

CONFLICT = "그 뒤에 바뀐 내용이 있어 자동으로 되돌릴 수 없어요"


def books(env) -> dict:
    """장부 자료만(판 번호 제외). 되돌린 뒤 '변경 전과 같다'를 견줄 때 쓴다."""
    return {key: value for key, value in ledger(env).items() if key != "ledger_version"}


async def ok(tools, session, **command) -> list[dict]:
    body = await tools.call("nova", session, command)
    assert body["ok"] is True, body
    return body["rows"]


async def refused(tools, session, **command) -> str:
    body = await tools.call("nova", session, command)
    assert body["ok"] is False, body
    return body["error"]


def test_limits_live_in_one_place():
    assert (FINANCE_CHANGE_UNDO_MAX, FINANCE_CHANGE_LOG_MAX) == (20, 200)
    assert finance_changes.CONFLICT == CONFLICT and finance_changes.KEY in finance_store.NON_LEDGER


# -- T9: 기록과 되돌리기 -------------------------------------------------------------------------------------------
@pytest.mark.parametrize("case", ["save", "account", "deposit_transfer", "account_delete", "allocation"])
@async_test
async def test_tool_change_is_logged_once_and_undo_restores_the_books(hermes_home, monkeypatch, finance_tools, case):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        key, source = await deposit(env)
        spare = await account(env, "bank", "토스뱅크")
        command = {
            "save": dict(SAVE),
            "account": dict(action="account", name="비상금", kind="bank", source="우리은행", opening="5000",
                            opened_at="2026-01-01T08:00:00+09:00"),
            "deposit_transfer": dict(action="deposit_transfer", id=key, account_id=source),
            "account_delete": dict(action="account_delete", id=spare),
            "allocation": dict(action="allocation", month="2026-01", salary="100", allowance="100",
                               living="0", fixed="0", investment="0"),
        }[case]
        before = books(env)
        await ok(finance_tools, session, **command)
        assert books(env) != before

        (row,) = await ok(finance_tools, session, action="changes")
        assert set(row) == {"type", "id", "at", "profile", "action", "summary", "status"}
        assert (row["type"], row["profile"], row["action"], row["status"]) == ("change", "nova", case, "undoable")
        assert row["summary"] and "\n" not in row["summary"] and row["at"].endswith("+09:00")
        assert await finance(env, "changes") == [row]  # 화면 경로와 같은 행

        assert await finance(env, "change_undo", id=row["id"]) == []
        assert books(env) == before
        (after,) = await finance(env, "changes")
        assert after == dict(row, status="undone")
        assert await refused(finance_tools, session, action="change_undo", id=row["id"]) == "이미 되돌린 변경이에요"
        await rejected(env, "change_undo", id=row["id"])
        assert books(env) == before


@async_test
async def test_reads_failures_and_screen_changes_are_not_logged(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await deposit(env)
        for command in (dict(action="snapshot"), dict(action="question_count"), dict(action="changes"),
                        dict(action="snapshot", month="2025-12")):
            await ok(finance_tools, session, **command)
        await refused(finance_tools, session, **dict(SAVE, amount="0"))
        await refused(finance_tools, session, action="delete", id="missing")
        await refused(finance_tools, session, action="device_add", name="새 기기")
        assert change_log(env) == []

        # 화면에서 사람이 직접 한 변경은 기록하지 않는다
        before = books(env)
        await finance(env, **SAVE)
        assert books(env) != before and change_log(env) == [] and await finance(env, "changes") == []


@async_test
async def test_undo_is_refused_when_the_same_record_changed_later_and_the_books_stay(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        (saved,) = await ok(finance_tools, session, **SAVE)
        (row,) = await finance(env, "changes")
        await finance(env, **dict(SAVE, id=saved["id"], merchant="바뀐 가게"))  # 화면에서 같은 거래를 고쳤다
        edited = books(env)

        assert await refused(finance_tools, session, action="change_undo", id=row["id"]) == CONFLICT
        await rejected(env, "change_undo", id=row["id"])
        assert books(env) == edited
        assert (await finance(env, "changes"))[0]["status"] == "undoable"


LATER = "2026-01-02T08:30:00+09:00"


@pytest.mark.parametrize("case", ["cancel_of_added_purchase", "movement_on_added_account",
                                  "cancel_above_restored_amount", "deleted_movement_account", "deleted_linked_bank"])
@async_test
async def test_undo_is_refused_when_later_records_depend_on_the_change(hermes_home, monkeypatch, finance_tools, case):
    """되돌릴 행 자체는 그대로여도, 그 뒤에 생긴 다른 자료가 그 행에 기대면 거절하고 장부는 그대로다."""
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        if case == "cancel_of_added_purchase":  # 도구가 추가한 거래를 화면에서 취소했다
            (saved,) = await ok(finance_tools, session, **SAVE)
            await finance(env, "save", kind="cancel", original_id=saved["id"], amount="400", occurred_at=LATER)
        elif case == "movement_on_added_account":  # 도구가 등록한 계좌에 화면에서 출금을 기록했다
            await ok(finance_tools, session, action="account", name="비상금", kind="bank", source="우리은행", opening="5000",
                     opened_at="2026-01-01T08:00:00+09:00")
            (added,) = [a for a in books(env)["accounts"] if a["name"] == "비상금"]
            await finance(env, "movement", account_id=added["id"], kind="withdraw", amount="500", occurred_at=LATER)
        elif case == "deleted_linked_bank":
            bank = await account(env, "bank", "우리은행")
            card = await account(env, "credit", "가상카드", linked_id=bank)
            await ok(finance_tools, session, action="account", id=card, linked_id="")
            await finance(env, "account_delete", id=bank)
        elif case == "deleted_movement_account":
            bank = await account(env, "bank", "우리은행")
            await finance(env, "movement", kind="deposit", account_id=bank, amount="500", occurred_at=LATER)
            await ok(finance_tools, session, action="movement_delete", id=books(env)["movements"][0]["id"])
            await finance(env, "account_delete", id=bank)
        else:  # 도구가 금액을 올린 거래를 화면에서 올린 금액만큼 취소했다(이전 금액으로는 취소가 넘친다)
            (saved,) = await finance(env, **SAVE)
            await ok(finance_tools, session, **dict(SAVE, id=saved["id"], amount="9000"))
            await finance(env, "save", kind="cancel", original_id=saved["id"], amount="9000", occurred_at=LATER)
        (row,) = await finance(env, "changes")
        later = books(env)

        assert await refused(finance_tools, session, action="change_undo", id=row["id"]) == CONFLICT
        await rejected(env, "change_undo", id=row["id"])
        assert books(env) == later
        assert (await finance(env, "changes"))[0]["status"] == "undoable"


@async_test
async def test_first_allocation_undo_keeps_other_months(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        amounts = dict(salary="100", allowance="100", living="0", fixed="0", investment="0")
        await ok(finance_tools, session, action="allocation", month="2026-01", **amounts)
        (row,) = await finance(env, "changes")
        await finance(env, "allocation", month="2026-02", **amounts)
        february = books(env)["allocations"]["2026-02"]
        await finance(env, "change_undo", id=row["id"])
        assert books(env)["allocations"] == {"2026-02": february}


@async_test
async def test_undo_still_works_after_unrelated_changes(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        before = books(env)
        (first,) = await ok(finance_tools, session, **SAVE)
        (row,) = await finance(env, "changes")
        (other,) = await finance(env, **dict(SAVE, merchant="다른 가게", amount="1200"))  # 화면에서 다른 거래 추가
        await ok(finance_tools, session, action="account", name="비상금", kind="bank", source="우리은행", opening="0",
                 opened_at="2026-01-01T08:00:00+09:00")  # 도구로 계좌 추가(관련 없는 자료)

        assert await ok(finance_tools, session, action="change_undo", id=row["id"]) == []
        ids = [t["id"] for t in books(env)["transactions"]]
        assert first["id"] not in ids and other["id"] in ids
        assert len(books(env)["accounts"]) == len(before["accounts"]) + 1
        statuses = [r["status"] for r in await finance(env, "changes")]
        assert statuses == ["undoable", "undone"]


@async_test
async def test_unknown_id_is_refused_on_both_paths(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await ok(finance_tools, session, **SAVE)
        before = books(env)
        assert await refused(finance_tools, session, action="change_undo", id="chg_missing") == "그 변경 기록을 찾을 수 없어요"
        await rejected(env, "change_undo", id="chg_missing")
        await rejected(env, "change_undo")
        await rejected(env, "changes", id="x")
        assert books(env) == before


@async_test
async def test_only_the_latest_twenty_stay_undoable_and_the_overflow_is_locked(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        for number in range(FINANCE_CHANGE_UNDO_MAX + 1):
            await ok(finance_tools, session, **dict(SAVE, amount=str(1000 + number)))
        rows = await ok(finance_tools, session, action="changes")
        assert len(rows) == FINANCE_CHANGE_UNDO_MAX + 1
        assert [r["status"] for r in rows] == ["undoable"] * FINANCE_CHANGE_UNDO_MAX + ["locked"]
        oldest = change_log(env)[0]
        assert oldest["id"] == rows[-1]["id"] and "diff" not in oldest  # 바뀌기 전 값을 버렸다
        assert all("diff" in item for item in change_log(env)[1:])

        before = books(env)
        assert await refused(finance_tools, session, action="change_undo", id=oldest["id"]) == "오래된 변경이라 자동으로 되돌릴 수 없어요"
        await rejected(env, "change_undo", id=oldest["id"])
        assert books(env) == before and (await finance(env, "changes"))[-1]["status"] == "locked"


@async_test
async def test_the_log_keeps_at_most_two_hundred_records(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await ok(finance_tools, session, **SAVE)
        first = change_log(env)[0]["id"]
        for number in range(FINANCE_CHANGE_LOG_MAX):
            await ok(finance_tools, session, **dict(SAVE, amount=str(1000 + number)))
        log = change_log(env)
        assert len(log) == FINANCE_CHANGE_LOG_MAX and first not in {item["id"] for item in log}
        assert len(await finance(env, "changes")) == FINANCE_CHANGE_LOG_MAX


# -- T9b: 한 트랜잭션, 바뀌지 않은 명령, 도구의 changes·change_undo ----------------------------------------------------
@async_test
async def test_a_failed_log_write_leaves_neither_the_change_nor_the_record(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await ok(finance_tools, session, **SAVE)
        before, log = books(env), change_log(env)
        save = finance_store._save

        def failing(db, key, encoded):
            if key == finance_changes.KEY:
                raise sqlite3.OperationalError("disk full")
            return save(db, key, encoded)

        monkeypatch.setattr(finance_store, "_save", failing)
        assert await refused(finance_tools, session, **dict(SAVE, merchant="저장 안 될 가게")) == finance_tool.UNAVAILABLE
        monkeypatch.setattr(finance_store, "_save", save)

        with closing(Store(env.runtime.store.path, TestClock())) as reopened, state_for(reopened, read_only=True) as state:
            assert {k: v for k, v in state.items() if k not in ("ledger_version", finance_changes.KEY)} == before
            assert state[finance_changes.KEY] == log


@async_test
async def test_successful_commands_that_change_nothing_add_no_record(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        key, source = await deposit(env)
        transfer = dict(action="deposit_transfer", id=key, account_id=source)
        await ok(finance_tools, session, **transfer)
        assert len(change_log(env)) == 1
        await ok(finance_tools, session, **transfer)  # 같은 요청 재시도: 성공이지만 장부는 그대로
        assert len(change_log(env)) == 1

        (item,) = await finance(env, "test", source="현대카드", text="현대카드 승인 1,000원")  # 화면의 가상 수신(기록 없음)
        assert item["read"] == "false" and len(change_log(env)) == 1
        await ok(finance_tools, session, action="read", id=item["id"], read="false")  # 이미 같은 값
        assert len(change_log(env)) == 1
        await ok(finance_tools, session, action="read", id=item["id"], read="true")
        assert [r["action"] for r in await finance(env, "changes")] == ["read", "deposit_transfer"]


@async_test
async def test_tool_changes_match_the_screen_and_tool_undo_only_flips_that_record(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        await ok(finance_tools, session, **SAVE)
        await ok(finance_tools, session, **dict(SAVE, merchant="두 번째 가게"))
        await ok(finance_tools, session, **dict(SAVE, merchant="세 번째 가게"))
        rows = await ok(finance_tools, session, action="changes")
        assert rows == await finance(env, "changes") and len(rows) == 3
        assert [r["summary"] for r in rows] == ["거래 추가: 세 번째 가게 8,400원", "거래 추가: 두 번째 가게 8,400원",
                                              "거래 추가: 구름별문구 8,400원"]

        assert await ok(finance_tools, session, action="change_undo", id=rows[1]["id"]) == []
        after = await ok(finance_tools, session, action="changes")
        assert after == [rows[0], dict(rows[1], status="undone"), rows[2]]
        assert [t["merchant"] for t in books(env)["transactions"]] == ["구름별문구", "세 번째 가게"]


# -- 요약의 금액 표시: 결산 보고와 같은 규칙 ----------------------------------------------------------------------------
async def summaries(env) -> list[str]:
    """오래된 것부터."""
    return [row["summary"] for row in reversed(await finance(env, "changes"))]


@pytest.mark.parametrize("fields, added, edited, canceled", [
    (dict(currency="USD", amount="1250"), "USD 12.50", "USD 1,234.05", "USD 0.05"),
    (dict(currency="USD", amount="1250", rate="1300"), "USD 12.50", "USD 1,234.05", "USD 0.05"),  # 환율이 있어도 원래 통화로
    (dict(currency="JPY", amount="1250"), "JPY 1,250", "JPY 123,405", "JPY 5"),
    (dict(currency="KRW", amount="1250"), "1,250원", "123,405원", "5원"),
], ids=["usd", "usd_rate", "jpy", "krw"])
@async_test
async def test_transaction_summaries_show_the_amount_in_the_currency_unit(hermes_home, monkeypatch, finance_tools,
                                                                         fields, added, edited, canceled):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        purchase = dict(SAVE, **fields)
        (saved,) = await ok(finance_tools, session, **purchase)
        assert saved["amount"] == "1250"  # 저장은 최소 단위 그대로
        await ok(finance_tools, session, **dict(purchase, id=saved["id"], amount="123405"))
        (cancel,) = await ok(finance_tools, session, action="save", kind="cancel", original_id=saved["id"], amount="5",
                             occurred_at=LATER)
        before = books(env)
        await ok(finance_tools, session, action="delete", id=cancel["id"])
        expected = [f"거래 추가: 구름별문구 {added}", f"거래 수정: 구름별문구 {edited}", f"취소 기록: 구름별문구 {canceled}",
                    f"거래 삭제: 구름별문구 {canceled}"]
        assert await summaries(env) == expected

        # 되돌리기는 요약 글이 아니라 보관한 전 값을 쓰고 요약을 고치지 않는다
        await finance(env, "change_undo", id=(await finance(env, "changes"))[0]["id"])
        assert books(env) == before and await summaries(env) == expected


@async_test
async def test_point_movement_summaries_show_points_and_bank_movements_stay_in_won(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        points, bank = await account(env, "points", "네이버페이", "1000"), await account(env, "bank", "우리은행", "5000")
        for account_id, kind in ((points, "earn"), (bank, "deposit")):
            known = {row["id"] for row in books(env)["movements"]}
            await ok(finance_tools, session, action="movement", account_id=account_id, kind=kind, amount="50", occurred_at=AT)
            (key,) = {row["id"] for row in books(env)["movements"]} - known
            await ok(finance_tools, session, action="movement", id=key, amount="1200")
            await ok(finance_tools, session, action="movement_delete", id=key)
        amounts = [summary.rsplit(" ", 1)[1] for summary in await summaries(env)]
        assert amounts == ["50P", "1,200P", "1,200P", "50원", "1,200원", "1,200원"]


@async_test
async def test_answered_and_transferred_deposits_keep_the_won_summary(hermes_home, monkeypatch, finance_tools):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        key, source = await deposit(env)
        await ok(finance_tools, session, action="answer", id=key, answer="other")
        await finance(env, "change_undo", id=(await finance(env, "changes"))[0]["id"])
        await ok(finance_tools, session, action="deposit_transfer", id=key, account_id=source)
        assert await summaries(env) == ["미분류 입금 3,000원 응답: 기타 수입", "입금 3,000원을 내 계좌 간 이체로 처리"]


@pytest.mark.parametrize("fields, shown", [
    (dict(currency="USD", amount="-1250"), " USD -12.50"), (dict(currency="USD", amount="-5"), " USD -0.05"),
    (dict(currency="USD", amount="0"), " USD 0.00"), (dict(currency="JPY", amount="-1250"), " JPY -1,250"),
    (dict(currency="KRW", amount="-1250"), " -1,250원"), (dict(currency="KRW", amount="0"), " 0원"),
    (dict(amount="1250"), " 1,250원"), (dict(currency="", amount="1250"), " 1,250원"),  # 통화 칸이 없던 행은 원화
    (dict(currency="XXX", amount="1250"), ""),  # 소수 자리를 모르는 통화는 틀린 금액 대신 비우고, 명령은 막지 않는다
    (dict(currency="USD", amount=""), ""),
])
def test_summary_amount_edge_values_follow_the_report_display(fields, shown):
    before, state = {"transactions": [dict(id="t1", merchant="가게", **fields)]}, {"transactions": []}
    finance_changes.record(state, before, actor="nova", cmd=dict(action="delete", id="t1"), at=AT)
    (item,) = state[finance_changes.KEY]
    assert item["summary"] == f"거래 삭제: 가게{shown}"


# -- T5: 옛 금융 채팅 명령은 없다 -----------------------------------------------------------------------------------
REMOVED = {
    "chat_new": dict(revision="0"),
    "chat_topics": dict(revision="0"),
    "chat_select": dict(revision="0", topic_id="t1"),
    "chat_complete": dict(revision="0", topic_id="t1"),
    "chat_reopen": dict(revision="0", topic_id="t1"),
    "chat_entry_preview": dict(revision="0", topic_id="t1", request_id="r1", month="2026-01", text="커피 4500원"),
    "chat_entry_confirm": dict(revision="0", topic_id="t1", request_id="r1", digest="a" * 64, confirm="true"),
    "chat_entry_cancel": dict(revision="0", topic_id="t1", request_id="r1", digest="a" * 64),
    "chat_ask": dict(revision="0", request_id="r1", month="2026-01", text="이번 달 어때?"),
    "chat_stop": dict(revision="0", request_id="r1"),
    "chat_consent": dict(revision="0", consent="false"),
    "chat_capabilities": dict(revision="0"),
    "chat_preview": dict(revision="0", request_id="r1", month="2026-01", text="이번 달 어때?"),
    "chat_analyze": dict(revision="0", request_id="r1", month="2026-01", text="이번 달 어때?", digest="a" * 64, consent="true"),
}


@async_test
async def test_removed_finance_chat_actions_are_invalid_requests(hermes_home):
    async with make_env(hermes_home) as env:
        await finance(env, "chat_state")
        before = ledger(env)
        for action, fields in REMOVED.items():
            await rejected(env, action, **fields)
            await rejected(env, action)
        assert ledger(env) == before
        assert (await finance(env, "chat_state"))[0]["type"] == "chat_state"  # 남은 두 명령은 그대로


# -- T5b: 스키마 3 안의 열 추가 --------------------------------------------------------------------------------------
def test_schema_3_database_without_the_finance_columns_gets_them_without_a_new_version(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    path.parent.mkdir(parents=True)
    with closing(sqlite3.connect(path)) as raw:
        for version, sql in store_mod.MIGRATIONS:
            for statement in [s.strip() for s in sql.split(";") if s.strip()]:
                raw.execute(statement)
            raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (?, 't')", (version,))
        raw.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', 'beef0003')")
        raw.execute("INSERT INTO meta(key, value) VALUES ('ord', '0')")
        raw.execute("INSERT INTO projects(id, name, lead_profile, next_flight_no, workspace_path, created_at, updated_at) "
                    "VALUES ('proj_v3', '3판', 'mira', 2, '/tmp/ws', 't', 't')")
        raw.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) "
                    "VALUES ('topic_v3', 'proj_v3', 1, '주제', 't', 't')")
        raw.execute("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) "
                    "VALUES ('tsess_v3', 'topic_v3', 'mira', 'hs_v3', 't')")
        raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at) "
                    "VALUES ('msg_v3', 'topic_v3', 1, 'user', '안녕', 'completed', '[\"mira\"]', 't')")
        raw.commit()
        columns = {t: {r[1] for r in raw.execute(f"PRAGMA table_info({t})")} for t in ("projects", "topic_sessions", "messages")}
        assert "kind" not in columns["projects"] and "finance_guide_sent_at" not in columns["topic_sessions"]
        assert "finance_context" not in columns["messages"]
        counts = {t: raw.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in ("projects", "topics", "topic_sessions", "messages")}

    store = Store(path, TestClock())
    try:
        assert store.schema_version == 4 and store.scalar("SELECT COUNT(*) FROM schema_version") == 4
        assert store.scalar("SELECT kind FROM projects WHERE id = 'proj_v3'") == "general"
        assert store.scalar("SELECT finance_guide_sent_at FROM topic_sessions WHERE id = 'tsess_v3'") is None
        assert store.scalar("SELECT finance_context FROM messages WHERE id = 'msg_v3'") is None
        assert {t: store.scalar(f"SELECT COUNT(*) FROM {t}") for t in counts} == counts
        assert store.epoch == "beef0003"
    finally:
        store.conn.close()
    with closing(Store(path, TestClock())) as again:  # 두 번째 시작은 아무것도 바꾸지 않는다
        assert again.scalar("SELECT COUNT(*) FROM schema_version") == 4
        assert {t: again.scalar(f"SELECT COUNT(*) FROM {t}") for t in counts} == counts
