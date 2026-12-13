"""가상 은행 거래를 이용한 파일 대조와 일괄 반영 시험."""

import base64
from copy import deepcopy

import pytest

from hejo_app import finance_journal as journal
from hejo_app.finance_import_review import command


@pytest.fixture
def ledger():
    return dict(accounts=[dict(id=key, kind="bank", opening="0", opened_at="2026-01-01T00:00:00Z")
                          for key in ("demo-a", "demo-b")], movements=[])


def preview(*lines, bank="demo-a"):
    csv = "occurred_at,kind,amount,description\n" + "\n".join(lines)
    return dict(action="import_preview", account_id=bank, format="csv",
                content=base64.b64encode(csv.encode()).decode())


@pytest.mark.parametrize("bank,kind,opposite", [
    ("demo-a", "withdraw", "deposit"), ("demo-b", "deposit", "withdraw"),
])
def test_transfer_legs_match_signed_amount_and_inclusive_window(ledger, bank, kind, opposite):
    journal.save(ledger, dict(kind="transfer", account_id="demo-a", peer_id="demo-b",
                              amount="70", occurred_at="2026-01-01T03:00:00Z"))
    cmd = preview(f"2026-01-01 11:49:59,{kind},70", f"2026-01-01 11:50,{kind},70",
                  f"2026-01-01 12:00,{kind},70", f"2026-01-01 12:10,{kind},70",
                  f"2026-01-01 12:10:01,{kind},70", f"2026-01-01 12:00,{opposite},70",
                  f"2026-01-01 12:00,{kind},71", bank=bank)
    assert [r["status"] for r in command(ledger, cmd)] == [
        "new", "review", "duplicate", "review", "new", "new", "new"]


def test_preview_and_selected_apply_do_not_keep_file_fields(ledger):
    cmd = preview("2026-01-01 12:00,deposit,70,ignored", "2026-01-01T03:00:00Z,deposit,070",
                  "2026-01-01 12:05,withdraw,80", "2026-01-01 12:10,deposit,90")
    before = deepcopy(ledger)
    rows = command(ledger, cmd)
    assert ledger == before
    assert rows[0] == dict(type="import", index="0", amount="70", kind="deposit",
                           occurred_at="2026-01-01T12:00:00+09:00", status="new")
    assert rows[1]["status"] == "duplicate"
    assert command(ledger, dict(cmd, action="import_apply", indices="0,2")) == []
    assert journal.balances(ledger) == {"demo-a": -10, "demo-b": 0}
    assert ledger["movements"][0]["income_kind"] == "unclassified"
    assert "ignored" not in str(ledger) and cmd["content"] not in str(ledger)
    assert [r["status"] for r in command(ledger, cmd)] == ["duplicate"] * 3 + ["new"]


@pytest.mark.parametrize("indices", ["", "0,0", "0,1", "0,2", "0,3", "-1", "00", "0,", None])
def test_rejects_whole_invalid_or_stale_selection(ledger, indices):
    cmd = preview("2026-01-01 12:00,deposit,70", "2026-01-01 12:05,withdraw,80",
                  "2026-01-01 12:00,deposit,70")
    assert [r["status"] for r in command(ledger, cmd)] == ["new", "new", "duplicate"]
    journal.save(ledger, dict(account_id="demo-a", kind="withdraw", amount="80",
                              occurred_at="2026-01-01T03:06:00Z"))
    before = deepcopy(ledger)
    with pytest.raises(ValueError):
        command(ledger, dict(cmd, action="import_apply", indices=indices))
    assert ledger == before


def test_opening_and_archive_limits(ledger):
    cmd = preview("2026-01-01 08:59,withdraw,80", "2026-01-01 09:00,deposit,70")
    assert [r["status"] for r in command(ledger, cmd)] == ["review", "new"]
    ledger["accounts"][0]["archived"] = "true"
    with pytest.raises(ValueError):
        command(ledger, cmd)
    with pytest.raises(ValueError):
        command(ledger, dict(cmd, action="import_apply", indices="1"))
    assert ledger["movements"] == []
