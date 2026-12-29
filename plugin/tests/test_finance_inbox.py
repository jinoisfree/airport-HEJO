"""가상 수신부터 실제 파서와 장부까지의 경계."""

import copy
import json

import pytest

from finance_agent_util import finance, ledger, rejected
from harness import async_test, make_env
from hejo_app.finance_inbox import change, ingest
from hejo_app.finance_store import state_for


NOW = "2026-01-01T03:00:00Z"
DEMO = dict(event_id="demo-event", source="현대카드", occurred_at=NOW,
            text="현대카드 승인 8,400원 일시불 구름별문구")
FOREIGN = dict(DEMO, text="현대카드 해외 승인 USD 12.34 구름별문구")
CARD = dict(name="카드", kind="credit", source=DEMO["source"], opening="0", opened_at=NOW, close_day="20", due_day="5")


@pytest.fixture
def state():
    return dict(inbox=[], transactions=[], rules={"구름별문구": "문구"}, receipts={})


def booked(state):
    """거래마다 다른 번호를 뺀 장부. 취소가 가리키는 원거래는 줄 순서로 적는다."""
    ids = [row["id"] for row in state["transactions"]]
    return [dict(row, id="", inbox_id="", original_id=row["original_id"] and ids.index(row["original_id"]))
            for row in state["transactions"]]


def test_registration_never_backfills_ambiguous_or_old_receipts(state):
    from hejo_app.finance_accounts import save

    state.update(accounts=[], movements=[])
    bank = dict(DEMO, source="국민은행", text="입금 500원")
    prior = ingest(state, "phone", bank)
    account = dict(kind="bank", source=bank["source"], opening="0", opened_at=NOW)
    save(state, dict(account, name="은행 하나"))
    change(state, dict(action="retry", id=prior["id"]), NOW)
    assert not state["movements"]
    assert ingest(state, "phone", dict(bank, event_id="old", occurred_at="2025-12-31T12:00:00Z"))["status"] == "review"
    assert ingest(state, "phone", dict(bank, event_id="new"))["status"] == "posted"
    save(state, dict(account, name="은행 둘"))
    assert ingest(state, "phone", dict(bank, event_id="ambiguous", text="출금 800원"))["status"] == "review"
    assert [row["delta"] for row in state["movements"]] == ["500"]


def test_direct_after_manual_open_banking_confirmation(state):
    from hejo_app.finance import _movement
    from hejo_app.finance_accounts import save

    state.update(accounts=[], movements=[])
    bank = save(state, dict(kind="bank", name="은행", source="신한은행", opening="0", opened_at=NOW))
    receipt = ingest(state, "phone", dict(DEMO, source="토스", text="신한은행 급여 입금 500원"))
    _movement(state, dict(account_id=bank["id"], kind="deposit", amount="500", inbox_id=receipt["id"]))
    direct = dict(DEMO, source="신한은행", event_id="late", text="급여 입금 500원",
                  occurred_at="2026-01-01T03:04:00Z")
    assert ingest(state, "phone", direct)["status"] == "review"
    assert [r["income_kind"] for r in state["movements"]] == ["salary"]


def test_card_movement_and_refund_without_legacy_duplicate(state):
    from hejo_app.finance_accounts import save

    state.update(accounts=[], movements=[])
    save(state, CARD)
    assert ingest(state, "phone", DEMO)["status"] == "posted"
    again = ingest(state, "phone", dict(DEMO, event_id="again"))
    assert again["status"] == "review"
    assert change(state, dict(action="retry", id=again["id"]), NOW)[0]["status"] == "review"
    refund = dict(DEMO, event_id="refund", text="현대카드 취소 8,400원 구름별문구")
    assert ingest(state, "phone", refund)["status"] == "posted"
    assert [m["delta"] for m in state["movements"]] == ["8400", "-8400"]
    assert not state["transactions"]


def test_replay_after_dismiss_and_conflict(state):
    result = ingest(state, "phone", DEMO)
    item, = state["inbox"]
    row, = state["transactions"]
    assert result == {"id": item["id"], "status": "posted"}
    assert item["transaction_id"] == row["id"] and row["inbox_id"] == item["id"]
    assert (row["category"], row["amount"]) == ("문구", "8400")
    assert item["type"] == "inbox" and all(isinstance(v, str) for v in item.values())
    stored = json.dumps(state, ensure_ascii=False)
    for raw in (DEMO["event_id"], DEMO["text"], "phone"):
        assert raw not in stored
    assert change(state, dict(action="dismiss", id=item["id"]), NOW) == []
    assert ingest(state, "phone", dict(reversed(list(DEMO.items())))) == result
    with pytest.raises(FileExistsError):
        ingest(state, "phone", dict(DEMO, text="변경된 내용"))
    assert state["inbox"] == [] and state["transactions"] == [row]


def test_named_payment_reduces_connected_debt_only_once(state):
    from hejo_app.finance_accounts import save
    from hejo_app.finance_journal import balances

    state.update(accounts=[], movements=[])
    bank = save(state, dict(kind="bank", name="결제", source="국민은행", opening="9000", opened_at=NOW))
    card = save(state, dict(kind="credit", name="소비", source="KB국민카드", opening="8400",
                            opened_at=NOW, close_day="12", due_day="5", linked_id=bank["id"]))
    body = dict(DEMO, source="국민은행", text="KB국민카드 결제대금 출금 8,400원")
    for _ in range(2):
        assert ingest(state, "phone", body)["status"] == "posted"
    assert balances(state) == {bank["id"]: 600, card["id"]: 0}
    assert state["movements"][0]["spending"] == "0"


@pytest.mark.parametrize("patch", [
    {"text": "로그인 인증번호 000000"}, {"source": "비밀번호"}, {"source": " "},
    {"event_id": ""}, {"occurred_at": "2026-01-01"}, {"text": 1}, {"memo": "별도 필드"},
])
def test_rejected_before_storage(state, patch):
    with pytest.raises(ValueError):
        ingest(state, "phone", dict(DEMO, **patch))
    assert not state["receipts"] and not state["transactions"] and not state["inbox"]


def test_near_duplicate_across_devices_and_time_zones(state):
    ingest(state, "phone", DEMO)
    event = dict(event_id="demo-event", source="가상", occurred_at="2026-01-01T12:01:00+09:00",
                 amount="08400", currency="KRW", kind="approve", merchant="구름별문구")
    suspect = ingest(state, "tablet", event)
    assert suspect["status"] == "review"
    assert change(state, dict(action="retry", id=suspect["id"]), NOW)[0]["status"] == "review"
    assert len(state["transactions"]) == 1
    later = dict(event, event_id="later", occurred_at="2026-01-01T03:01:01Z")
    assert ingest(state, "tablet", later)["status"] == "posted"


@pytest.mark.parametrize("bank_first", [True, False])
def test_bank_withdrawal_and_card_approval_count_once(state, bank_first):
    bank = dict(DEMO, event_id="bank", source="KB스타뱅킹", text="출금 8,400원 잔액 30,000원")
    events = (bank, DEMO) if bank_first else (DEMO, bank)
    results = {body["event_id"]: ingest(state, "phone", body) for body in events}
    receipt = results["bank"]
    assert receipt["status"] == "review"
    assert results[DEMO["event_id"]]["status"] == "posted"
    assert ingest(state, "phone", bank) == receipt
    item, = change(state, dict(action="retry", id=receipt["id"]), NOW)
    assert (item["status"], item["transaction_id"], item["amount"], item["currency"]) == (
        "review", "", "8400", "KRW")
    assert "kind" not in item and "출금" in item["reason"]
    row, = state["transactions"]
    assert (row["kind"], row["amount"], row["merchant"]) == ("approve", "8400", "구름별문구")


def test_bank_retry_does_not_post_existing_card_fields(state):
    item = dict(id="old", source="국민은행", status="review", reason="확인 필요",
                kind="approve", merchant="구름별문구", amount="8400", currency="KRW", occurred_at=NOW)
    state["inbox"].append(item.copy())
    assert change(state, dict(action="retry", id=item["id"]), NOW) == [item]
    assert not state["transactions"]


def test_retry_after_original_arrives(state):
    cancel = ingest(state, "phone", dict(DEMO, event_id="cancel", text="현대카드 취소 2,000원 구름별문구"))
    assert cancel["status"] == "review" and not state["transactions"]
    ingest(state, "phone", DEMO)
    cmd = dict(action="retry", id=cancel["id"])
    assert change(state, cmd, NOW)[0]["status"] == "posted"
    original, reversal = state["transactions"]
    assert reversal["original_id"] == original["id"] and reversal["category"] == "문구"
    with pytest.raises(ValueError):
        change(state, cmd, NOW)


def test_foreign_payment_on_a_registered_card_is_retried_like_the_first_time(state):
    from hejo_app.finance_accounts import save

    state.update(accounts=[], movements=[])
    save(state, CARD)
    first = copy.deepcopy(state)
    cancel = dict(FOREIGN, event_id="cancel", text="현대카드 해외 취소 USD 2.00 구름별문구")
    for body in (FOREIGN, cancel):
        assert ingest(first, "phone", body)["status"] == "posted"

    waiting = ingest(state, "phone", cancel)  # 취소가 원거래보다 먼저 왔다
    cmd = dict(action="retry", id=waiting["id"])
    for _ in range(2):
        assert change(state, cmd, NOW)[0]["status"] == "review" and not state["transactions"]
    assert ingest(state, "phone", FOREIGN)["status"] == "posted"
    item, = change(state, cmd, NOW)
    assert (item["status"], item["reason"]) == ("posted", "")
    assert item["transaction_id"] == state["transactions"][1]["id"]
    assert booked(state) == booked(first)
    assert [(r["kind"], r["amount"], r["currency"], r["category"]) for r in state["transactions"]] == [
        ("approve", "1234", "USD", "문구"), ("cancel", "200", "USD", "문구")]

    twin = ingest(state, "tablet", FOREIGN)  # 다른 기기가 같은 결제를 또 보냈다
    for _ in range(2):
        assert change(state, dict(action="retry", id=twin["id"]), NOW)[0]["status"] == "review"
    settled = copy.deepcopy(state)
    with pytest.raises(ValueError):
        change(state, cmd, NOW)
    assert ingest(state, "phone", cancel) == waiting
    assert state == settled and booked(state) == booked(first) and not state["movements"]


@async_test
async def test_deleted_foreign_payment_is_posted_again_only_once(hermes_home):
    async with make_env(hermes_home) as env:
        await finance(env, "account", **CARD)
        with state_for(env.runtime.store) as state:
            receipt = ingest(state, "phone", FOREIGN)
        before = ledger(env)
        await finance(env, "delete", id=before["transactions"][0]["id"])
        assert ledger(env)["transactions"] == []
        item, = await finance(env, "retry", id=receipt["id"])
        after = ledger(env)
        assert item["status"] == "posted" and item["transaction_id"] == after["transactions"][0]["id"]
        assert booked(after) == booked(before) and len(after["transactions"]) == 1 and after["movements"] == []
        await rejected(env, "retry", id=receipt["id"])
        assert ledger(env) == after


@pytest.mark.parametrize(("text", "status"), [("별도 알림", "failed"), ("승인 8,400원", "review")])
def test_unresolved_never_uses_ledger_defaults(state, text, status):
    result = ingest(state, "phone", dict(DEMO, text=text))
    assert result["status"] == status
    assert change(state, dict(action="retry", id=result["id"]), NOW)[0]["status"] == status
    assert not state["transactions"] and text not in json.dumps(state, ensure_ascii=False)


def test_test_and_read(state):
    item, = change(state, {"action": "test"}, NOW)
    assert (item["status"], item["read"], item["occurred_at"]) == ("test", "false", NOW)
    for value in ("true", "false"):
        change(state, dict(action="read", id=item["id"], read=value), NOW)
        assert state["inbox"][0]["read"] == value
    for action in ("retry", "read"):
        with pytest.raises(ValueError):
            change(state, dict(action=action, id=item["id"], read="yes"), NOW)
    assert not state["transactions"]
