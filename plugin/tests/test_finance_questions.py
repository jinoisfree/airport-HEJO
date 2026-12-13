"""미분류 입금 질문의 노출 범위와 중복 답변 방지."""

from copy import deepcopy

import pytest

from hejo_app import finance_journal as journal, finance_questions as questions


@pytest.fixture
def state():
    accounts = [dict(id=key, kind="bank", opening="1000", opened_at="2026-01-01T00:00:00Z")
                for key in ("a", "b")]
    state = dict(accounts=accounts, movements=[])
    journal.save(state, dict(kind="deposit", account_id="b", amount="100",
                             occurred_at="2026-02-01T05:00:00Z"))
    return state


def test_only_unclassified_deposits_and_question_fields(state):
    deposit = state["movements"][0]
    del deposit["income_kind"]
    for fields in (dict(kind="withdraw"), dict(link_id="peer"), dict(suppressed="true"),
                   dict(income_kind="salary")):
        state["movements"].append(dict(deposit, id="excluded", **fields))
    assert questions.rows(state) == [
        dict(type="question", id=deposit["id"], account_id="b", amount="100",
             occurred_at="2026-02-01T05:00:00Z")]


@pytest.mark.parametrize("choice", ["salary", "other", "refund", "transfer"])
def test_answer_once(state, choice):
    deposit = state["movements"][0]
    cmd = dict(id=deposit["id"], answer=choice)
    if choice == "transfer":
        cmd["account_id"] = "a"
    questions.answer(state, cmd)
    assert questions.rows(state) == []
    if choice == "transfer":
        assert journal.balances(state) == {"a": 900, "b": 1100}
    else:
        assert deposit["income_kind"] == choice
    before = deepcopy(state)
    with pytest.raises(ValueError):
        questions.answer(state, cmd)
    assert state == before


@pytest.mark.parametrize("fields", [
    dict(answer="transfer"), dict(answer="transfer", account_id="b"),
    dict(answer="unclassified"), dict(id="unknown", answer="salary"),
])
def test_failed_answer_leaves_deposit_pending(state, fields):
    before = deepcopy(state)
    with pytest.raises(ValueError):
        questions.answer(state, {"id": state["movements"][0]["id"]} | fields)
    assert state == before
