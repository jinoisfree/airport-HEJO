"""기기별 재전송을 식별하고, 추출된 거래만 수신함과 장부에 반영한다."""

import hashlib
import json
import secrets
from datetime import datetime, timedelta

from . import finance_bank, finance_ledger, finance_parser
from . import finance_accounts, finance_journal, finance_matching, finance_pay
from . import finance_duplicates


_TRADE = {"kind", "merchant", "amount", "currency", "card", "installments", "original_id"}
_REQUIRED = {"event_id", "source", "occurred_at"}


def _digest(value) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def _item(source, occurred_at):
    return dict(type="inbox", id=secrets.token_hex(16), source=source, occurred_at=occurred_at,
                status="test", read="false", reason="", transaction_id="")


def _duplicate(transactions, item):
    instant = datetime.fromisoformat(item["occurred_at"])
    for row in transactions:
        if row["kind"] != item["kind"] or row["amount"] != item["amount"].lstrip("0"):
            continue
        if item.get("currency") and row["currency"] != item["currency"]:
            continue
        if item.get("original_id") and row["original_id"] != item["original_id"]:
            continue
        if abs(instant - datetime.fromisoformat(row["occurred_at"])) <= timedelta(minutes=1):
            return True
    return False


def _post(state, item):
    # 재시도에도 원문 없이 추출 필드만 쓴다. 불완전한 거래를 장부 기본값으로 채우지 않는다.
    if (not item.get("kind") or not item.get("amount") or item.get("installments") == ""
            or not item.get("original_id") and not (item.get("merchant") and item.get("currency"))):
        return
    if _duplicate(state["transactions"], item):
        item.update(status="review", reason="같은 금액의 거래가 1분 이내에 있습니다.")
        return
    fields = {k: item[k] for k in _TRADE if k in item}
    fields.update(occurred_at=item["occurred_at"], inbox_id=item["id"])
    if fields["kind"] == "approve":
        fields["category"] = state["rules"].get(fields["merchant"], "미분류")
    try:
        row = finance_ledger.save(state["transactions"], fields)
    except ValueError:
        if fields["kind"] != "cancel":
            raise
        item.update(status="review", reason="취소할 원거래와 잔액을 확인해 주세요.")
    else:
        item.update(status="posted", reason="", transaction_id=row["id"])


def _account(state, source, instant, kinds):
    # 같은 앱에서 페이머니와 포인트를 별도로 운용할 수 있다.
    choices = [a for a in state["accounts"] if a["kind"] in kinds or a["source"] != source]
    account = finance_accounts.resolve({"accounts": choices}, source, instant)
    if not account:
        raise ValueError
    return account


def _record(state, item, kind, account, via):
    fields = dict(account_id=account["id"], occurred_at=item["occurred_at"], inbox_id=item["id"],
                  amount=item["amount"], kind=kind, merchant=item.get("merchant", ""),
                  installments=item.get("installments", "1"))
    if kind == "topup":
        fields.update(account_id=account["linked_id"], peer_id=account["id"])
    if item.get("points_amount", "0") != "0":
        points = _account(state, item["source"], item["occurred_at"], {"points"})
        fields.update(points_amount=item["points_amount"], points_id=points["id"])
    rows = state["movements"]
    instant = datetime.fromisoformat(item["occurred_at"])
    if kind == "withdraw" and item.get("card"):
        if any(r["kind"] == "payment" and r["account_id"] == account["id"]
               and r["amount"] == fields["amount"]
               and abs(instant - datetime.fromisoformat(r["occurred_at"])) <= timedelta(minutes=1)
               for r in rows):
            raise ValueError
        cards = [a for a in state["accounts"] if a["kind"] == "credit" and a.get("archived") != "true"
                 and a["source"] == item["card"] and a["linked_id"] == account["id"]
                 and finance_accounts._instant(a["opened_at"]) <= finance_accounts._instant(item["occurred_at"])]
        if len(cards) == 1 and finance_journal.balances(state)[cards[0]["id"]] >= int(item["amount"]):
            kind = "payment"
            fields.update(kind=kind, peer_id=cards[0]["id"])
    if kind == "refund":
        key = item.get("original_id")
        originals = [r for r in rows if r["kind"] == "purchase" and r["account_id"] == account["id"]
                     and r["suppressed"] != "true" and (r["id"] == key if key else
                     (fields["merchant"] and r["merchant"] == fields["merchant"]
                      and r["amount"] == fields["amount"]))]
        if len(originals) != 1:
            raise ValueError
        fields["original_id"] = originals[0]["id"]
    for r in rows:
        # 수동·파일 기록과 겹치는 지연 알림은 자동 기장하지 않는다.
        if (not r.get("inbox_id") and r["kind"] != "adjustment" and r.get("suppressed") != "true"
                and r["amount"] == fields["amount"].lstrip("0")
                and abs(instant - datetime.fromisoformat(r["occurred_at"])) <= timedelta(minutes=10)):
            same = r["account_id"] == fields["account_id"]
            if ((same and r["kind"] == kind)
                    or (same and kind == "withdraw" and int(r["delta"]) < 0)
                    or (kind == "withdraw" and r["peer_id"] == fields["account_id"] and int(r["peer_delta"]) < 0)
                    or (kind == "deposit" and r["kind"] == "transfer"
                        and r["peer_id"] == fields["account_id"])):
                raise ValueError
        if (r["account_id"] == fields["account_id"] and r["kind"] == kind
                and r["amount"] == fields["amount"].lstrip("0")
                and (r.get("pay_via") == "true") == via
                and abs(instant - datetime.fromisoformat(r["occurred_at"])) <= timedelta(minutes=1)):
            raise ValueError
    # 연결로 기존 행까지 바뀔 수 있으므로 검증이 끝날 때까지 격리한다.
    proposed = dict(state, movements=[r.copy() for r in rows])
    row = finance_journal.save(proposed, fields)
    if kind == "deposit":
        row["income_kind"] = item.get("income_kind", "unclassified")
    if via:
        row["pay_via"] = "true"
    finance_matching.auto_link(proposed, row)
    finance_journal.validate(proposed)
    state["movements"] = proposed["movements"]
    item.update(status="posted", reason="", transaction_id=row["id"])


def _by_currency(state, item):
    # 계좌 원장은 원화만 받는다. 은행·페이가 아닌 알림이 외화이거나 계좌로 등록하지 않은 출처면 통화별 장부에 적는다.
    source = item["source"]
    return (not finance_bank.is_bank(source) and not finance_pay.is_pay(source)
            and (item.get("currency", "KRW") != "KRW"
                 or not any(a["source"] == source for a in state.get("accounts", []))))


def _route(state, item):
    if _by_currency(state, item):
        _post(state, item)
        return
    source = item["source"]
    bank, pay = finance_bank.is_bank(source), finance_pay.is_pay(source)
    item["status"] = "review"
    if not bank and not item["reason"]:
        item["reason"] = "계좌와 중복 거래를 확인해 주세요."
    if not state.get("accounts") or item.get("currency", "KRW") != "KRW" or not item.get("amount"):
        return
    via = pay and item.get("funding") == "card"
    if bank:
        if item.get("indirect") == "true" or not item.get("bank"):
            return
        # 타행 알림을 먼저 수동 기장한 경우 늦게 도착한 직접 알림을 다시 기장하지 않는다.
        manual = {i["transaction_id"] for i in state["inbox"]
                  if i.get("indirect") == "true" and i.get("transaction_id")}
        # 입금에서 생성한 출금과 겹치면 실제 출금 알림도 확인 전까지 보류한다.
        manual.update(r["id"] for r in state["movements"] if r.get("generated_from"))
        if manual and any(c["peer_id"] in manual for c in
                          finance_duplicates.candidates(dict(state, inbox=[item]))):
            return
        source = item["bank"]
        kind = {"입금": "deposit", "출금": "withdraw"}.get(item["reason"].split(" ")[0])
        kinds = {"bank"}
    elif pay:
        kind = item.get("kind")
        if via:
            source = item.get("card", "")
            kinds = {"credit", "debit"}
        else:
            kinds = {"points"} if item.get("funding") == "points" else {"wallet"}
    else:
        kind = {"approve": "purchase", "cancel": "refund"}.get(item.get("kind"))
        kinds = {"credit", "debit"}
    if kind:
        try:
            account = _account(state, source, item["occurred_at"], kinds)
            _record(state, item, kind, account, via)
        except ValueError:
            # 계좌가 모호하거나 취소·중복·잔액을 확인해야 하면 수신함에 남긴다.
            return


def ingest(state, device: str, body: dict) -> dict:
    if (not isinstance(body, dict) or not _REQUIRED <= body.keys()
            or body.keys() - _REQUIRED - _TRADE - {"text"}
            or not all(isinstance(v, str) for v in body.values())
            or not all(body[k].strip() and body[k].isprintable() for k in _REQUIRED)):
        raise ValueError
    key = _digest([device, body["event_id"]])
    fingerprint = _digest(body)
    previous = state["receipts"].get(key)
    if previous:
        if previous["fingerprint"] != fingerprint:
            raise FileExistsError
        return {"id": previous["id"], "status": previous["status"]}
    finance_accounts._instant(body["occurred_at"])
    if len(body["source"]) > 100:
        raise ValueError
    item = _item(body["source"].strip(), body["occurred_at"])
    if finance_bank.is_bank(item["source"]):
        parsed = finance_bank.parse(body)
        item.update(parsed, status="review")
        item.update(finance_bank.metadata(body, parsed))
        _route(state, item)
    elif finance_pay.is_pay(item["source"]):
        item.update(finance_pay.parse(body), status="review")
        if not item["reason"]:
            _route(state, item)
    else:
        fields = finance_parser.parse(body)
        item.update(fields)
        if item["reason"]:
            item["status"] = "review" if fields.keys() & {"kind", "amount", "merchant"} else "failed"
        else:
            _route(state, item)
    state["inbox"].append(item)
    # 수신함에서 삭제한 뒤에도 최초 응답을 재현한다.
    result = {"id": item["id"], "status": item["status"]}
    state["receipts"][key] = dict(result, fingerprint=fingerprint)
    return result


def change(state, cmd: dict, now_ts: str) -> list[dict]:
    action = cmd["action"]
    if action == "test":
        item = _item("가상 수신", now_ts)
        state["inbox"].append(item)
        return [item]
    item = next((i for i in state["inbox"] if i["id"] == cmd.get("id")), None)
    if item is None:
        raise ValueError
    if action == "dismiss":
        state["inbox"].remove(item)
        return []
    if action == "read" and cmd.get("read") in ("true", "false"):
        item["read"] = cmd["read"]
    elif action == "retry" and item["status"] in ("failed", "review"):
        if _by_currency(state, item):
            _post(state, item)
    else:
        raise ValueError
    return [item]
