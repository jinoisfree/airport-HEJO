"""계약 17절 거래 원장. 모든 금액은 최소 화폐 단위다."""

import pytest

from hejo_app.finance_ledger import delete, save

APPROVAL = {
    "kind": "approve", "occurred_at": "2026-01-01T03:00:00Z",
    "merchant": "구름별문구", "card": "가상카드", "amount": "8400",
}
CANCEL = {**APPROVAL, "kind": "cancel", "occurred_at": "2026-01-01T12:01:00+09:00"}


def test_partial_cancel_edit_and_delete_restore_balance():
    rows = []
    approval = save(rows, APPROVAL)
    first = save(rows, {**CANCEL, "amount": "2000"})
    assert first["original_id"] == approval["id"]
    assert approval["amount"] == "8400"
    second = save(rows, {**CANCEL, "amount": "6400"})
    save(rows, {"id": first["id"], "amount": "1999"})
    before = [row.copy() for row in rows]
    with pytest.raises(ValueError):
        save(rows, {"id": second["id"], "amount": "6402"})
    assert rows == before
    save(rows, {"id": second["id"], "amount": "6401"})
    with pytest.raises(ValueError):
        save(rows, {**CANCEL, "amount": "1", "original_id": approval["id"]})
    delete(rows, first["id"])
    delete(rows, second["id"])
    assert save(rows, CANCEL)["amount"] == "8400"


def test_ambiguous_and_missing_original_require_review():
    rows = []
    with pytest.raises(ValueError):
        save(rows, CANCEL)
    approval = save(rows, APPROVAL)
    save(rows, APPROVAL)
    with pytest.raises(ValueError):
        save(rows, CANCEL)
    linked = save(rows, {**CANCEL, "original_id": approval["id"]})
    assert linked["original_id"] == approval["id"]
    assert len(rows) == 3


@pytest.mark.parametrize("change", [
    {"merchant": "다른가게"}, {"card": "다른카드"}, {"currency": "USD"},
    {"occurred_at": "2026-01-01T11:59:59+09:00"}, {"amount": "8401"},
])
def test_explicit_reference_cannot_bypass_matching(change):
    rows = []
    approval = save(rows, APPROVAL)
    with pytest.raises(ValueError):
        save(rows, {**CANCEL, **change, "original_id": approval["id"]})
    assert rows == [approval]


def test_linked_approval_must_stay_valid():
    rows = []
    approval = save(rows, APPROVAL)
    save(rows, CANCEL)
    with pytest.raises(ValueError):
        delete(rows, approval["id"])
    for change in ({"amount": "8399"}, {"currency": "USD"}, {"card": "다른카드"}):
        with pytest.raises(ValueError):
            save(rows, {"id": approval["id"], **change})
    assert rows[0]["amount"] == "8400"
    assert len(rows) == 2


def test_foreign_installment_keeps_total_and_cancellation_inherits_rate():
    rows = []
    original = save(rows, {
        **APPROVAL, "currency": "USD", "rate": "1320.25", "category": "문구",
        "installments": "3", "action": "save", "text": "저장 제외",
    })
    assert len(rows) == 1 and original["amount"] == "8400"
    assert original["type"] == "transaction"
    assert "text" not in original and "action" not in original
    cancel = save(rows, {
        "kind": "cancel", "original_id": original["id"], "amount": "100",
        "occurred_at": CANCEL["occurred_at"],
    })
    assert cancel["currency"] == "USD" and cancel["rate"] == "1320.25"
    assert cancel["category"] == "문구" and cancel["installments"] == "3"
    save(rows, {"id": cancel["id"], "memo": "정정"})
    assert rows[1]["memo"] == "정정" and rows[1]["amount"] == "100"
    assert all(isinstance(v, str) for row in rows for v in row.values())


@pytest.mark.parametrize("invalid", [
    {"amount": "0"}, {"amount": "-1"}, {"amount": "1.1"}, {"amount": 1},
    {"installments": "0"}, {"installments": "3.5"}, {"merchant": " "},
    {"currency": "XXX"}, {"currency": "USD", "rate": "NaN"},
    {"currency": "JPY", "rate": "0"}, {"rate": "100"},
    {"occurred_at": "2026-01-01T03:00:00"}, {"occurred_at": "9999-12-31T23:00:00Z"},
    {"kind": "unknown"},
    {"original_id": "unknown"}, {"id": "unknown"},
])
def test_reject_invalid_fields_without_writing(invalid):
    rows = []
    with pytest.raises(ValueError):
        save(rows, {**APPROVAL, **invalid})
    assert rows == []
