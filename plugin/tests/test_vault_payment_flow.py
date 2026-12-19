"""직원 결제 요청부터 헤드 결정·원 직원 실행·결과까지 실제 VaultRequests·Store로 확인한다.

주문 제공자만 가상이다. 실결제·실제 브라우저·실제 기기 인증은 쓰지 않는다.
"""

import asyncio
import base64
import json
import time

import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

from fake_order_provider import FakeOrderProvider
from hejo_app.clock import SystemClock
from hejo_app.head import vault_requests
from hejo_app.head.vault_order import TRADE_FIELDS
from hejo_app.head.vault_payment import PaymentTarget
from hejo_app.head.vault_relay import PaymentCall, VaultRelay
from hejo_app.vault_types import signing_data_v2
from test_vault_approval import _payment
from test_vault_requests import _reject, env, staff  # noqa: F401  (pytest 고정물)

TARGET = PaymentTarget("staff", "window", "tab", "doc", 1, "https://example.com:8443/checkout", "confirm")


class Provider(FakeOrderProvider):
    def __init__(self, order):
        super().__init__(order, SystemClock())
        self.fail_after_submit = False

    def target(self):
        return TARGET

    def submit(self, key, expected, deadline):
        result = super().submit(key, expected, deadline)
        if self.fail_after_submit:
            # 제공자는 확정했지만 응답이 유실된 경우
            raise TimeoutError
        return result


@pytest.fixture
def pay(env, staff):
    values = _payment()
    values["targetDigest"] = TARGET.digest(values["origin"])
    order = dict({k: values[k] for k in TRADE_FIELDS}, order_id="order-1", version=1, expires=int(time.time()) + 90)
    provider = Provider(order)
    env.requests.payment_provider = lambda profile: provider if profile == "staff" else None
    env.provider = provider
    return env


def _evidence(start="execute", complete=None, request="a", call="original-call", generation=3, session="worker-session"):
    turn = VaultRelay().begin(session, "epoch", 0, {"admission_id": "receipt"})
    context = dict(session_id=session, replay_epoch="epoch", admission_id="receipt", execution_generation=generation)

    def tool(operation):
        args = {"manager": "bitwarden", "action": "payment.use"}
        if operation is not None:
            args["operation"] = operation
        return dict(name="hejo_vault_request", tool_id=call, args=args)

    assert turn.accept(dict(context, type="message.start", seq=1, payload={})) is None
    assert turn.accept(dict(context, type="tool.start", seq=2, payload=tool(start))) is None
    result = dict(ok=False, request=request * 64)
    return turn.accept(dict(context, type="tool.complete", seq=3,
                            payload=dict(tool(start if complete is None else complete), is_error=False, result=result)))


def _accept(env, evidence=None, connected=lambda conn=None: True):
    evidence = evidence if evidence is not None else _evidence()
    accept = env.requests.staff_turn("staff", "worker-session", "d")
    return accept is not None and accept(evidence, connected)


def _items(env):
    body = dict(profile="chief", action="approval.pending.v2", params=dict(device=env.device))
    return asyncio.run(env.requests.handle("login-cookie", body))


def _decide(env, item, decision="approve"):
    signature = env.key.sign(signing_data_v2(item, decision), ec.ECDSA(hashes.SHA256()))
    params = dict(id=item["id"], decision=decision, device=env.device, signature=base64.b64encode(signature).decode())
    return dict(profile="chief", action="approval.decide.v2", params=params)


def _run(env, body):
    return asyncio.run(env.requests.handle("login-cookie", body))


def _pending_rows(env):
    return env.service.store.all("SELECT id, state, payload FROM pending WHERE kind='approval'")


def test_relay_binds_action_and_operation_between_start_and_complete():
    assert _evidence() == PaymentCall("bitwarden", "worker-session", 3, "original-call", "a" * 64, "execute")
    assert _evidence("fill") == PaymentCall("bitwarden", "worker-session", 3, "original-call", "a" * 64, "fill")
    # 시작과 완료 사이에 실행·입력이 바뀌면 받지 않는다.
    assert _evidence("execute", "fill") is None
    assert _evidence("fill", "execute") is None
    # operation이 없는 결제 인자를 잠금 해제로 오분류하지 않는다.
    assert _evidence(None) is None


def test_other_call_result_is_not_reused(pay):
    turn = VaultRelay().begin("worker-session", "epoch", 0, {"admission_id": "receipt"})
    context = dict(session_id="worker-session", replay_epoch="epoch", admission_id="receipt", execution_generation=3)
    args = {"manager": "bitwarden", "action": "payment.use", "operation": "execute"}
    turn.accept(dict(context, type="message.start", seq=1, payload={}))
    turn.accept(dict(context, type="tool.start", seq=2, payload=dict(name="hejo_vault_request", tool_id="one", args=args)))
    done = dict(name="hejo_vault_request", tool_id="two", args=args, is_error=False, result=dict(ok=False, request="a" * 64))
    assert turn.accept(dict(context, type="tool.complete", seq=3, payload=done)) is None


def test_execute_once_after_head_approval(pay):
    assert _accept(pay)
    # 같은 원 호출은 새 요청 번호여도 다시 접수하지 않는다.
    assert not _accept(pay, _evidence(request="b"))
    item, = _items(pay)["items"]
    assert item["action"] == "payment.use" and item["operation"] == "execute"
    assert (item["amountMinor"], item["currency"], item["last4"]) == ("49000", "KRW", "1234")
    assert "original-call" not in json.dumps(item)
    row, = _pending_rows(pay)
    payload = json.loads(row["state"] == "pending" and row["payload"])
    # 결정 원본 행에는 거래 내용이 없다.
    assert payload["hejo_vault"]["request"] == item["id"] and "49000" not in row["payload"]
    pay.service.store.run("UPDATE deliveries SET state='done'")
    body = _decide(pay, item)
    result = _run(pay, body)
    assert (result["decision"], result["state"]) == ("approved", "succeeded")
    assert (pay.provider.submissions, pay.provider.confirmations) == (1, 1)
    assert _pending_rows(pay)[0]["state"] == "resolved"
    # 같은 서명 재전송은 추가 제출이 없다.
    _reject(pay, body)
    assert pay.provider.submissions == 1


def test_deny_and_fill_never_submit(pay):
    assert not _accept(pay, _evidence("fill"))  # 배타 입력 브라우저가 없어 카드 입력은 접수하지 않는다.
    assert _accept(pay)
    item, = _items(pay)["items"]
    result = _run(pay, _decide(pay, item, "deny"))
    assert (result["decision"], result["state"]) == ("denied", "not_started")
    assert pay.provider.submissions == 0
    _reject(pay, _decide(pay, item))
    assert pay.provider.submissions == 0


def test_fill_signature_cannot_execute(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    fill = dict(item, operation="fill", pendingRef="", payee="", product="", currency="", amountMinor="")
    _reject(pay, _decide(pay, fill))
    assert pay.provider.submissions == 0


def test_staff_deny_wins_over_later_head_approval(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    row, = _pending_rows(pay)
    # 직원 화면 거절(service.respond_pending)과 같은 조건부 갱신
    changed = pay.service.store.run(
        "UPDATE pending SET state='resolved', resolution=?, resolved_by='user' WHERE id=? AND state='pending'",
        (json.dumps({"choice": "deny"}), row["id"])).rowcount
    assert changed == 1
    pay.requests.staff_denied(row["id"])
    _reject(pay, _decide(pay, item))
    assert pay.provider.submissions == 0
    audit = pay.service.store.one("SELECT decision, state FROM vault_audit WHERE id=?", (item["id"],))
    assert (audit["decision"], audit["state"]) == ("denied", "not_started")


def test_head_approval_first_then_staff_deny_finds_resolved_row(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    assert _run(pay, _decide(pay, item))["state"] == "succeeded"
    row, = _pending_rows(pay)
    assert pay.service.store.run(
        "UPDATE pending SET state='resolved' WHERE id=? AND state='pending'", (row["id"],)).rowcount == 0
    assert pay.provider.submissions == 1


@pytest.mark.parametrize("change", ["amount", "newer_delivery", "revoked"])
def test_changes_after_card_stop_submission(pay, change):
    assert _accept(pay)
    item, = _items(pay)["items"]
    if change == "amount":
        pay.provider.change(amountMinor="99000")
        result = _run(pay, _decide(pay, item))
        assert (result["decision"], result["state"]) == ("approved", "failed")
    else:
        if change == "newer_delivery":
            pay.service.store.run("INSERT INTO messages(id,topic_id,seq,author_kind,state,created_at) "
                                  "VALUES ('m2','t',2,'user','done','')")
            pay.service.store.run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,"
                                  "topic_session,state,created_at) VALUES ('d2','m2','t','p','staff','s','running','')")
        else:
            pay.devices.revoke(pay.device)
        _reject(pay, _decide(pay, item))
    assert pay.provider.confirmations == 0


def test_lost_response_is_unknown_and_only_looked_up(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    pay.provider.fail_after_submit = True
    assert _run(pay, _decide(pay, item))["state"] == "unknown"
    assert (pay.provider.submissions, pay.provider.confirmations) == (1, 1)
    pay.provider.fail_after_submit = False
    # 같은 주문을 새 호출로 다시 요청하면 조회만 해 확정하고, 이미 선점된 거래라 카드를 만들지 않는다.
    assert not _accept(pay, _evidence(request="c", call="second-call"))
    assert pay.provider.lookups == 1 and pay.provider.submissions == 1
    audit = pay.service.store.one("SELECT state FROM vault_audit WHERE id=?", (item["id"],))
    assert audit["state"] == "succeeded"


def test_unknown_blocks_new_payment_until_lookup_resolves(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    original = pay.provider.submit

    def silent(key, expected, deadline):
        raise TimeoutError  # 제공자에도 결과가 남지 않았다.

    pay.provider.submit = silent
    assert _run(pay, _decide(pay, item))["state"] == "unknown"
    pay.provider.submit = original
    pay.provider.change(order_id="order-2")
    assert not _accept(pay, _evidence(request="c", call="second-call"))
    assert pay.provider.confirmations == 0


def test_same_order_never_reexecutes_after_audit_retention(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    assert _run(pay, _decide(pay, item))["state"] == "succeeded"
    store = pay.service.store
    store.run("UPDATE vault_audit SET at=at-31*86400")
    store.expire_vault_history()
    assert store.one("SELECT 1 FROM vault_audit WHERE id=?", (item["id"],)) is None
    assert not _accept(pay, _evidence(request="d", call="third-call"))
    assert pay.provider.submissions == 1


def test_restart_closes_open_payment_rows(pay):
    assert _accept(pay)
    item, = _items(pay)["items"]
    pay.requests = vault_requests.VaultRequests(pay.service)
    row, = _pending_rows(pay)
    assert row["state"] == "resolved"
    # 재시작 뒤 이전 카드는 결정할 수 없다.
    _reject(pay, _decide(pay, item))
    assert pay.provider.submissions == 0


def test_no_provider_or_other_staff_is_not_accepted(env, staff):
    assert not _accept(env)
    env.requests.payment_provider = lambda profile: None
    assert not _accept(env)
