"""계좌 등록·수정과 알림의 자동 연결 경계."""

import pytest

from hejo_app.finance_accounts import change, resolve, save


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
    dict(threshold="10"), dict(weekend_early="true"),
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


def test_credit_settings_defaults_and_partial_edit():
    state = dict(accounts=[])
    card = save(state, dict(BASE, kind="credit", close_day="31", due_day="1"))
    assert (card["threshold"], card["weekend_early"]) == ("0", "false")
    save(state, dict(id=card["id"], threshold="500", weekend_early="true"))
    updated = save(state, dict(id=card["id"], name="새 별칭"))
    assert (updated["threshold"], updated["weekend_early"]) == ("500", "true")
    for fields in (dict(threshold="-1"), dict(threshold="1.2"), dict(weekend_early="1")):
        with pytest.raises(ValueError):
            save(state, dict(fields, id=card["id"]))
    assert state["accounts"] == [updated]


def test_archive_excludes_source_and_preserves_history_on_edit():
    state = dict(accounts=[], movements=[])
    bank = save(state, dict(BASE, source="은행"))
    key = bank["id"]
    state["movements"].append(dict(account_id=key))
    change(state, dict(action="account_archive", id=key))
    assert save(state, dict(id=key, name="보관"))["archived"] == "true"
    assert resolve(state, "은행", AT) is None
    for action in ("account_archive", "account_delete"):
        with pytest.raises(ValueError):
            change(state, dict(action=action, id=key))
    other = save(state, dict(BASE, source="은행"))
    assert resolve(state, "은행", AT) == other
    change(state, dict(action="account_restore", id=key))
    assert resolve(state, "은행", AT) is None
    assert state["movements"] == [dict(account_id=key)]


def test_linked_bank_must_be_detached_first():
    state = dict(accounts=[], movements=[])
    key = save(state, BASE)["id"]
    card = save(state, dict(BASE, kind="credit", close_day="10", due_day="5", linked_id=key))
    for action in ("account_archive", "account_delete"):
        with pytest.raises(ValueError):
            change(state, dict(action=action, id=key))
    save(state, dict(id=card["id"], linked_id=""))
    change(state, dict(action="account_archive", id=key))
    with pytest.raises(ValueError):
        save(state, dict(id=card["id"], linked_id=key))
    change(state, dict(action="account_delete", id=key))
    assert [a["id"] for a in state["accounts"]] == [card["id"]]


@pytest.mark.parametrize("field", ["account_id", "peer_id", "points_id"])
def test_delete_refuses_referenced_or_nonempty_account(field):
    state = dict(accounts=[], movements=[])
    key = save(state, BASE)["id"]
    state["movements"].append({field: key})
    funded = save(state, dict(BASE, opening="1"))
    for target in (key, funded["id"], "missing"):
        with pytest.raises(ValueError):
            change(state, dict(action="account_delete", id=target))
    assert len(state["accounts"]) == 2
