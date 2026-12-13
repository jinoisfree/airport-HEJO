"""계좌 등록·수정과 알림의 자동 연결 경계."""

import pytest

from hejo_app.finance_accounts import resolve, save


BASE = dict(name="생활비", kind="bank", opening="0", opened_at="2026-01-01T09:00:00+09:00")
AT = "2026-01-01T00:00:00Z"


def test_unique_exact_source_and_opening_boundary():
    state = dict(accounts=[])
    first = save(state, dict(BASE, source="가상은행"))
    second = save(state, dict(BASE, name="예금"))
    assert first["id"] != second["id"]
    assert resolve(state, "", AT) is None
    assert resolve(state, "가상", AT) is None
    assert resolve(state, "가상은행", "2025-12-31T23:59:59Z") is None
    assert resolve(state, "가상은행", AT) == first
    save(state, dict(id=second["id"], source="가상은행"))
    assert resolve(state, "가상은행", AT) is None


def test_switch_debit_bank_preserves_recorded_peer():
    state = dict(accounts=[], movements=[])
    old = save(state, BASE)
    new = save(state, dict(BASE, name="새 은행", opened_at="2026-01-02T00:00:00Z"))
    card = save(state, dict(BASE, kind="debit", source="체크", linked_id=old["id"]))
    state["movements"].append(dict(account_id=card["id"], peer_id=old["id"]))
    save(state, dict(id=card["id"], linked_id=new["id"]))
    assert resolve(state, "체크", AT) is None
    assert resolve(state, "체크", new["opened_at"])["linked_id"] == new["id"]
    assert state["movements"] == [dict(account_id=card["id"], peer_id=old["id"])]


@pytest.mark.parametrize("fields", [
    dict(id="missing"), dict(kind="unknown"), dict(name=" "), dict(opening="1.2"),
    dict(opening=0), dict(opened_at="2026-01-01"), dict(kind="debit"),
    dict(kind="credit", close_day="31", due_day="0"),
    dict(kind="credit", close_day="32", due_day="1"),
    dict(kind="credit", close_day="31", due_day="1", opening="-1"),
    dict(kind="wallet", opening="-1"), dict(kind="points", opening="-1"),
    dict(name="예금 123-456-789"), dict(source="가상은행\n"), dict(name="\x00"),
])
def test_invalid_registration_is_atomic(fields):
    state = dict(accounts=[])
    with pytest.raises(ValueError):
        save(state, BASE | fields)
    assert state["accounts"] == []


def test_debit_has_no_own_balance():
    state = dict(accounts=[])
    bank = save(state, BASE)
    with pytest.raises(ValueError):
        save(state, dict(BASE, kind="debit", linked_id=bank["id"], opening="1"))
    assert state["accounts"] == [bank]


def test_credit_edits_preserve_opening_and_validate_link():
    state = dict(accounts=[])
    card = save(state, dict(BASE, kind="credit", close_day="31", due_day="1"))
    updated = save(state, dict(id=card["id"], name="카드", due_day="15"))
    assert updated == dict(card, name="카드", due_day="15")
    for change in (dict(opening="1"), dict(opened_at=AT), dict(kind="bank"), dict(linked_id=card["id"])):
        with pytest.raises(ValueError):
            save(state, dict(change, id=card["id"]))
    assert state["accounts"] == [updated]
