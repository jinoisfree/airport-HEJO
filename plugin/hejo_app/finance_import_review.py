"""은행 파일을 현재 원장과 대조하고 선택한 신규 행만 한 번에 반영한다."""

from bisect import bisect_left
from collections import defaultdict
from datetime import timedelta

from . import finance_import, finance_journal as journal
from .finance_accounts import _instant

_WINDOW = timedelta(minutes=10)


def _bank_times(state, bank_id):
    times = defaultdict(list)
    for movement in state["movements"]:
        if movement["kind"] == "adjustment" or movement.get("suppressed") == "true":
            continue
        for field, delta in (("account_id", "delta"), ("peer_id", "peer_delta")):
            if movement.get(field) == bank_id:
                times[int(movement[delta])].append(_instant(movement["occurred_at"]))
    for entries in times.values():
        entries.sort()
    return times


def _preview(state, bank, rows):
    times = _bank_times(state, bank["id"])
    opened = _instant(bank["opened_at"])
    seen = set()
    for row in rows:
        instant = _instant(row["occurred_at"])
        change = int(row["amount"]) * (1 if row["kind"] == "deposit" else -1)
        entries = times.get(change, ())
        pos = bisect_left(entries, instant)
        if (change, instant) in seen or (pos < len(entries) and entries[pos] == instant):
            status = "duplicate"
        elif instant < opened or any(abs(t - instant) <= _WINDOW
                                     for t in entries[max(0, pos - 1):pos + 1]):
            status = "review"
        else:
            status = "new"
        seen.add((change, instant))
        row.update(type="import", status=status)
    return rows


def command(state: dict, cmd: dict) -> list[dict[str, str]]:
    bank = next((a for a in state["accounts"] if a["id"] == cmd.get("account_id")), None)
    if not bank or bank["kind"] != "bank" or bank.get("archived") == "true":
        raise ValueError("expected active bank")
    rows = _preview(state, bank, finance_import.parse(cmd))
    if cmd.get("action") == "import_preview":
        return rows
    indices = cmd.get("indices")
    if cmd.get("action") != "import_apply" or not isinstance(indices, str):
        raise ValueError("expected import selection")
    selected = indices.split(",")
    available = {r["index"] for r in rows if r["status"] == "new"}
    if len(set(selected)) != len(selected) or not available.issuperset(selected):
        raise ValueError("invalid or stale import selection")

    # 입출금은 다른 거래를 참조하지 않는다. 각 행을 독립 기장하고 전체 원장은 한 번 검사한다.
    additions = []
    for index in selected:
        row = rows[int(index)]
        additions.append(journal.save({"accounts": [bank], "movements": []}, dict(
            account_id=bank["id"], occurred_at=row["occurred_at"],
            kind=row["kind"], amount=row["amount"])))
    journal.validate({**state, "movements": state["movements"] + additions})
    state["movements"].extend(additions)
    return []
