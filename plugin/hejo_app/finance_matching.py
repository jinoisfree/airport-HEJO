"""자금 이동의 한쪽을 다시 보고한 알림을 찾고, 원래 증감액을 보존해 연결한다."""

from collections import defaultdict
from datetime import datetime, timedelta

from . import finance_journal as journal


def _legs(row):
    """(계좌, 방향, 금액)이 같은 원거래와 중복 알림만 비교한다."""
    account, kind, amount = row["account_id"], row["kind"], row["amount"]
    peer = row.get("peer_id")
    if kind in {"transfer", "topup", "payment"}:
        yield (account, "withdraw", amount)
        if kind == "transfer":
            yield (peer, "deposit", amount)
    elif kind == "purchase":
        yield (account, "purchase", amount)
        if peer and row["peer_delta"] == "-" + amount:
            yield (peer, "withdraw", amount)


def _nearby(main, extra):
    return abs(datetime.fromisoformat(main["occurred_at"]) -
               datetime.fromisoformat(extra["occurred_at"])) <= timedelta(days=3)


def _pairs(state, *, ids=None, purchase=None):
    rows = state["movements"]
    originals = {r["original_id"] for r in rows if r.get("original_id")}
    referenced = {i["duplicate_id"] for i in state.get("inbox", ()) if i.get("duplicate_id")}
    duplicates = defaultdict(list)
    deposits = defaultdict(list)
    primary = []
    for row in rows:
        if row.get("link_id") or (ids is not None and row["id"] not in ids):
            continue
        if purchase and any(row[k] != purchase[k] for k in ("kind", "account_id", "amount")):
            continue
        kind = row["kind"]
        if kind in {"deposit", "withdraw"} or (kind == "purchase" and row.get("pay_via") == "true"):
            if row["id"] not in originals:
                duplicates[row["account_id"], kind, row["amount"]].append(row)
                if kind == "deposit":
                    deposits[row["amount"]].append(row)
                elif kind == "withdraw":
                    primary.append(row)
        else:
            primary.append(row)
    for main in primary:
        if main["kind"] == "withdraw":
            for deposit in deposits[main["amount"]]:
                if main["account_id"] != deposit["account_id"] and (ids is not None or _nearby(main, deposit)):
                    yield main, deposit
            continue
        for leg in _legs(main):
            for extra in duplicates.get(leg, ()):
                if ids is None and not _nearby(main, extra):
                    continue
                # 페이 쪽에만 있는 포인트 차감이나 다른 결제 계좌를 없애지 않는다.
                if extra["kind"] == "purchase":
                    if extra.get("peer_id", "") != main.get("peer_id", ""):
                        continue
                    if extra.get("points_id") and not main.get("points_id"):
                        if (main["id"] not in originals and main["id"] not in referenced
                                and main["installments"] == extra["installments"]):
                            yield extra, main
                        continue
                    if extra.get("points_id") and any(
                        extra.get(k) != main.get(k) for k in ("points_id", "points_amount")
                    ):
                        continue
                # 중복 알림이 참조하는 원거래는 잔액에서 제거할 수 없다.
                if extra["id"] not in referenced:
                    yield main, extra


def candidates(state):
    return [
        {"type": "candidate", "id": main["id"], "peer_id": extra["id"],
         "reason": "다른 계좌에 같은 금액 입금" if main["kind"] == "withdraw" else "계좌·방향·금액 일치"}
        for main, extra in _pairs(state)
    ]


def _connect(main, extra):
    main["link_id"] = extra["id"]
    # 은행 간 출금과 입금을 직접 연결하면 양쪽 모두 실제 잔액 변동이다.
    extra.update(link_id=main["id"], suppressed="false" if main["kind"] == "withdraw" else "true")


def link(state, id, peer_id):
    for main, extra in _pairs(state, ids=(id, peer_id)):
        _connect(main, extra)
        return
    raise ValueError("incompatible movements")


def _has_withdrawal(state, account_id, deposit):
    instant = datetime.fromisoformat(deposit["occurred_at"])
    debit = "-" + deposit["amount"]
    for row in state["movements"]:
        if row["kind"] == "adjustment" or row.get("suppressed") == "true":
            continue
        # 체크카드 결제는 상대 은행 계좌에서 출금된다.
        if ((row["account_id"] == account_id and row["delta"] == debit)
                or (row.get("peer_id") == account_id and row["peer_delta"] == debit)):
            if abs(datetime.fromisoformat(row["occurred_at"]) - instant) <= timedelta(minutes=5):
                return True
    return False


def deposit_transfer(state, id, account_id):
    rows = {r["id"]: r for r in state["movements"]}
    deposit = rows.get(id)
    if (not deposit or deposit["kind"] != "deposit" or deposit["account_id"] == account_id
            or not any(a["id"] == account_id and a["kind"] == "bank" for a in state["accounts"])):
        raise ValueError("expected deposit and another bank")
    if deposit.get("link_id"):
        peer = rows.get(deposit["link_id"])
        if (peer and peer.get("generated_from") == id and peer.get("link_id") == id
                and peer["account_id"] == account_id):
            return
        raise ValueError("deposit already linked")
    if _has_withdrawal(state, account_id, deposit):
        raise ValueError("withdrawal already recorded")
    outgoing = journal.save(state, dict(kind="withdraw", account_id=account_id,
                                        amount=deposit["amount"], occurred_at=deposit["occurred_at"]))
    outgoing["generated_from"] = id
    _connect(outgoing, deposit)


def unlink(state, id):
    rows = {r["id"]: r for r in state["movements"]}
    row = rows.get(id)
    peer = rows.get(row.get("link_id")) if row else None
    if not peer or peer.get("link_id") != id:
        raise ValueError("movements not linked")
    for outgoing, deposit in ((row, peer), (peer, row)):
        if outgoing.get("generated_from") == deposit["id"]:
            if any(i.get("duplicate_id") == outgoing["id"] for i in state.get("inbox", ())):
                raise ValueError("withdrawal referenced by duplicate")
            state["movements"].remove(outgoing)
            deposit.update(link_id="", suppressed="false")
            return
    for item in (row, peer):
        item.update(link_id="", auto_blocked="true", suppressed="false")


def auto_link(state, row):
    """새로 들어온 알림만 처리한다. 양쪽에서 유일한 일치가 필요하다."""
    if row["kind"] != "purchase" or not row.get("inbox_id") or not row.get("merchant", "").strip():
        return
    moment = datetime.fromisoformat(row["occurred_at"])
    match = None
    for main, extra in _pairs(state, purchase=row):
        if not all(
            r.get("inbox_id") and r.get("merchant") == row["merchant"]
            and datetime.fromisoformat(r["occurred_at"]) == moment
            for r in (main, extra)
        ):
            continue
        if match is not None:
            return
        match = (main, extra)
    if match and row in match and not any(r.get("auto_blocked") for r in match):
        _connect(*match)
