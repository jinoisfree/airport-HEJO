"""은행 알림 중복 후보와 수신함 상태 전환."""

from copy import deepcopy

import pytest

from hejo_app import finance_accounts, finance_journal
from hejo_app.finance_duplicates import candidates, change


@pytest.fixture
def state():
    item = dict(id="pending", status="review", bank="가상은행", direction="deposit",
                amount="500", occurred_at="2026-01-01T09:05:00+09:00", transaction_id="")
    data = dict(accounts=[], movements=[], inbox=[item])
    account = finance_accounts.save(data, dict(name="생활비", source="가상은행", kind="bank",
                                               opening="0", opened_at="2026-01-01T00:00:00Z"))
    finance_journal.save(data, dict(kind="deposit", account_id=account["id"], amount="500",
                                    occurred_at="2026-01-01T00:00:00Z"))
    return data


def test_choose_one_of_two_at_five_minutes_and_restore(state):
    first = state["movements"][0]
    second = finance_journal.save(state, dict(kind="deposit", account_id=first["account_id"],
                                              amount="500", occurred_at="2026-01-01T00:10:00Z"))
    before = deepcopy(state)
    assert candidates(state) == [dict(type="duplicate_candidate", id="pending", peer_id=r["id"])
                                 for r in (first, second)]
    cmd = dict(action="duplicate", id="pending", peer_id=second["id"])
    assert change(state, cmd) == []
    assert state["inbox"][0] == dict(before["inbox"][0], status="duplicate", duplicate_id=second["id"])
    assert candidates(state) == []
    assert finance_journal.balances(state) == {first["account_id"]: 1000}
    with pytest.raises(ValueError):
        change(state, cmd)
    assert change(state, dict(action="unduplicate", id="pending")) == []
    assert state == before
    with pytest.raises(ValueError):
        change(state, dict(action="unduplicate", id="pending"))


@pytest.mark.parametrize("group,fields", [
    ("accounts", dict(source="다른은행")), ("inbox", dict(bank="")),
    ("inbox", dict(direction="withdraw")), ("inbox", dict(direction="")),
    ("inbox", dict(status="posted")), ("inbox", dict(amount="501")),
    ("inbox", dict(occurred_at="2026-01-01T00:05:01Z")),
    ("movements", dict(suppressed="true")), ("movements", dict(kind="adjustment")),
])
def test_recheck_after_snapshot(state, group, fields):
    peer = candidates(state)[0]["peer_id"]
    state[group][0].update(fields)
    before = deepcopy(state)
    assert candidates(state) == []
    with pytest.raises(ValueError):
        change(state, dict(action="duplicate", id="pending", peer_id=peer))
    assert state == before


def test_wrong_peer_and_deleted_movement(state):
    peer = candidates(state)[0]["peer_id"]
    with pytest.raises(ValueError):
        change(state, dict(action="duplicate", id="pending", peer_id="unknown"))
    finance_journal.delete(state, peer)
    with pytest.raises(ValueError):
        change(state, dict(action="duplicate", id="pending", peer_id=peer))
    assert state["inbox"][0]["status"] == "review"


def test_transfer_matches_each_banks_direction(state):
    target = state["accounts"][0]["id"]
    source = finance_accounts.save(state, dict(name="급여", source="다른은행", kind="bank",
                                                opening="500", opened_at="2026-01-01T00:00:00Z"))
    move = finance_journal.save(state, dict(id=state["movements"][0]["id"], kind="transfer",
                                           account_id=source["id"], peer_id=target))
    state["inbox"].append(dict(state["inbox"][0], id="sent", bank="다른은행", direction="withdraw"))
    assert {(r["id"], r["peer_id"]) for r in candidates(state)} == {
        ("sent", move["id"]), ("pending", move["id"])}
