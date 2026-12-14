"""현재 주제의 로컬 지출 제안. 호출자가 금융 DB 쓰기 잠금과 커밋을 소유한다."""

import hashlib
import hmac
import json
import re
import secrets
import time
from datetime import date, timedelta, timezone
from threading import Lock, Timer

from . import finance_ledger


_KEY = secrets.token_bytes(32)
_PENDING = {}
_LOCK = Lock()
_TIMER = None
_KST = timezone(timedelta(hours=9))
_EXPENSE = re.compile(
    r"(?:(오늘|[0-9]{4}-[0-9]{2}-[0-9]{2}) +)?"
    r"([가-힣A-Za-z]{1,40}) +([1-9][0-9]{0,2}(?:,[0-9]{3}){1,5}|[1-9][0-9]{0,17}) *원"
    r" *(?:지출 *)?(?:기록|추가)(?:해 *(?:줘|주세요)?)?[.!]?"
)


def _expire(tick):
    # 발급 순서와 만료 순서가 같다. 후속 요청이 없어도 메모리에서 제거한다.
    while _PENDING:
        ref = next(iter(_PENDING))
        if _PENDING[ref][0]["expires"] > tick:
            break
        del _PENDING[ref]


def _schedule_expiry():
    global _TIMER
    if _PENDING and _TIMER is None:
        expiry = next(iter(_PENDING.values()))[0]["expires"]
        _TIMER = Timer(max(0, expiry - time.monotonic()), _cleanup)
        _TIMER.daemon = True
        _TIMER.start()


def _cleanup():
    global _TIMER
    with _LOCK:
        _TIMER = None
        _expire(time.monotonic())
        _schedule_expiry()


def _parse(state, cmd, now):
    match = _EXPENSE.fullmatch(cmd["text"].strip())
    if not match:
        raise ValueError
    day, merchant, amount = match.groups()
    if re.search(r"어제|내일|오늘|입금|수입|월급|이체|송금|취소|삭제|수정|환불|출금|"
                 r"달러|엔화|유로|지출|예산|약$|정도$|대략|대충|USD|EUR|JPY", merchant, re.I):
        raise ValueError
    today = now.astimezone(_KST).date()
    day = today if day in (None, "오늘") else date.fromisoformat(day)
    if day.isoformat()[:7] != cmd["month"] or day > today:
        raise ValueError
    category = state["rules"].get(merchant, "식비" if merchant == "커피" else "미분류")
    return dict(type="chat_entry_preview", amount=amount.replace(",", ""), currency="KRW",
                date=day.isoformat(), direction="expense", merchant=merchant, category=category)


def _encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()


def _sign(scope, proposal):
    return hmac.digest(_KEY, _encode([scope, proposal]), "sha256").hex()


def _preview(state, cmd, now, tick, key, scope):
    fields = _parse(state, cmd, now)
    fingerprint = hashlib.sha256(_encode([cmd["month"], cmd["text"]])).hexdigest()
    version = state.get("ledger_version", 0)
    if key in _PENDING:
        proposal, digest = _PENDING[key]
        if (proposal["request"] != fingerprint or proposal["version"] != version
                or not hmac.compare_digest(digest, _sign(scope, proposal))):
            raise ValueError
    else:
        proposal = dict(fields=fields, request=fingerprint, version=version,
                        issued=now.timestamp(), expires=tick + 300)
        digest = _sign(scope, proposal)
        _PENDING[key] = proposal, digest
        _schedule_expiry()
    return [dict(proposal["fields"], digest=digest)]


def command(state, cmd, now):
    """필드·담당·주제·revision 검사는 finance_chat에서 같은 트랜잭션 안에 마친다."""
    action = cmd["action"]
    confirm = action == "chat_entry_confirm" and cmd.get("confirm") == "true"
    request = cmd["request_id"]
    key = (state["finance_topics"]["ledger_id"], request)
    scope = [key, state["finance_chat"]["profile"], cmd["topic_id"], cmd["revision"]]
    result = state.get("finance_entry_results", {}).get(request)
    if result:
        if (not confirm or not result["transaction_id"]
                or result["scope"] != hashlib.sha256(_encode(scope)).hexdigest()
                or not hmac.compare_digest(cmd["digest"], result["digest"])):
            raise ValueError
        return [dict(type="chat_entry_result", transaction_id=result["transaction_id"])]

    # 다른 원장의 요청도 같은 프로세스 메모리를 쓰므로 캐시 접근만 짧게 직렬화한다.
    with _LOCK:
        tick = time.monotonic()
        _expire(tick)
        if action == "chat_entry_preview":
            return _preview(state, cmd, now, tick, key, scope)
        if key not in _PENDING or not (confirm or action == "chat_entry_cancel"):
            raise ValueError
        proposal, digest = _PENDING[key]
        if (not hmac.compare_digest(cmd["digest"], digest)
                or not hmac.compare_digest(digest, _sign(scope, proposal))
                or not 0 <= now.timestamp() - proposal["issued"] < 300
                or state.get("ledger_version", 0) != proposal["version"]):
            raise ValueError
        del _PENDING[key]

    transaction_id = ""
    if confirm:
        fields = proposal["fields"]
        row = finance_ledger.save(state["transactions"], dict(
            amount=fields["amount"], currency=fields["currency"], merchant=fields["merchant"],
            category=fields["category"], occurred_at=fields["date"] + "T00:00:00+09:00",
        ))
        transaction_id = row["id"]
    state.setdefault("finance_entry_results", {})[request] = dict(
        scope=hashlib.sha256(_encode(scope)).hexdigest(), digest=digest, transaction_id=transaction_id,
    )
    return [dict(type="chat_entry_result", transaction_id=transaction_id)] if confirm else []
