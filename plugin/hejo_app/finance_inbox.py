"""기기별 재전송을 식별하고, 추출된 거래만 수신함과 장부에 반영한다."""

import hashlib
import json
import secrets
from datetime import datetime, timedelta

from . import finance_bank, finance_ledger, finance_parser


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
    if datetime.fromisoformat(body["occurred_at"]).tzinfo is None or len(body["source"]) > 100:
        raise ValueError
    item = _item(body["source"].strip(), body["occurred_at"])
    if finance_bank.is_bank(item["source"]):
        item.update(finance_bank.parse(body), status="review")
    else:
        fields = finance_parser.parse(body)
        item.update(fields)
        if item["reason"]:
            item["status"] = "review" if fields.keys() & {"kind", "amount", "merchant"} else "failed"
        else:
            _post(state, item)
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
        if not finance_bank.is_bank(item["source"]):
            _post(state, item)
    else:
        raise ValueError
    return [item]
