"""03A~C 가상 주문 실험. 제품 API·운영 DB·실제 결제 수단과 연결하지 않는다."""

import base64
import json
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from dataclasses import replace
from threading import Barrier
from types import SimpleNamespace
from uuid import uuid4

import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

from fake_order_provider import FakeOrderProvider
from harness import TestClock
from hejo_app.head.vault_order import (
    TRADE_FIELDS, PaymentExecutor, attempt_key, order_key, order_key_hash, order_ref,
)
from hejo_app.head.vault_payment import PaymentTarget, matches_execution
from hejo_app.store import Store
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2
from seed import Seeder
from test_vault_approval import _payment
from test_vault_devices import _key


TARGET = PaymentTarget("staff", "window", "tab", "doc", 1, "https://example.com:8443/checkout", "confirm")


class _TrialProvider:
    """시험 제공자에 관측 대상을 붙이고, 제품 실행 키를 시험 기록의 시도 키로 바꿔 보낸다.

    제품 실행 키는 거래 키(주문 ID)에서 유도되므로 같은 주문 ID의 새 버전도 같은 키다.
    기존 시험은 버전이 바뀐 같은 주문 ID를 새 결정으로 다시 보내는 의미를 유지하므로
    시도마다 새 키를 쓴다. 제품 키 자체는 test_vault_order_product.py가 확인한다.
    """

    def __init__(self, trial, attempt, product_key):
        self.trial, self.attempt, self.product_key = trial, attempt, product_key

    def snapshot(self):
        return self.trial.provider.snapshot()

    def target(self):
        return self.trial.target

    def submit(self, key, order, deadline):
        assert key == self.product_key
        return self.trial.provider.submit(self.attempt, order, deadline)

    def lookup(self, key):
        return self.trial.provider.lookup(key)


class TrialExecutor:
    """임시 DB에서 결정과 실행 키를 함께 선점하고 제품 실행기로 별도 제공자에게 한 번만 보낸다."""

    def __init__(self, home, provider, clock):
        self.path = home / "trial.db"
        self.devices = VaultDevices(home / "hejo_app")
        self.provider = provider
        self.clock = clock
        self.target = TARGET
        self.source = _payment()
        self.executor = PaymentExecutor()

    def open(self):
        return closing(Store(self.path, self.clock))

    def issue(self, device):
        order = self.provider.snapshot()
        nonce = uuid4().hex
        ref = order_ref(order, nonce)
        item = dict(_payment(), server=self.devices.server_id, device=device, pendingRef=ref,
                    id=uuid4().hex, nonce=nonce, expires=min(order["expires"], int(self.clock.now().timestamp()) + 60))
        for field in TRADE_FIELDS:
            item[field] = order[field]
        with self.open() as db:
            db.run("""INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile,
                      hermes_request_id, payload, state, created_at)
                      VALUES (?, 'approval', 'project', ?, ?, ?, ?, ?, 'pending', ?)""",
                   (ref, item["topicRef"], item["deliveryRef"], item["profile"], item["sourceRef"],
                    json.dumps(dict(item=item, order=order)), db.now_ts()))
        return item

    def decide(self, ref, decision, signature, *, before_commit=None):
        with self.open() as db, db.txn():
            row = db.one("SELECT * FROM pending WHERE id=? AND state='pending' AND kind='approval'", (ref,))
            if not row:
                return "closed"
            payload = json.loads(row["payload"])
            item, order = payload["item"], payload["order"]
            if (item["operation"] != "execute" or item["pendingRef"] != ref
                    or order_ref(order, item["nonce"]) != ref
                    or any(item[field] != order[field] for field in TRADE_FIELDS)
                    or any(row[column] != item[field] for column, field in (
                        ("profile", "profile"), ("delivery_id", "deliveryRef"), ("topic_id", "topicRef"),
                        ("hermes_request_id", "sourceRef")))):
                return "invalid"
            with self.devices.registration(item["server"], item["device"]) as active:
                if (not active or not self.devices.verify(item["device"], signing_data_v2(item, decision), signature)
                        or self.clock.now().timestamp() >= item["expires"]):
                    return "invalid"
                changed = db.run("""UPDATE pending SET state='resolved', resolution=?, resolved_by='user',
                                    resolved_at=? WHERE id=? AND state='pending'""",
                                 (json.dumps({"choice": decision}), db.now_ts(), ref))
                if not changed.rowcount:
                    return "closed"
                if decision == "deny":
                    return "denied"
                if order != self.provider.snapshot():
                    return "changed"
                key = uuid4().hex
                if not db.run("""INSERT INTO trial_attempts VALUES (?, ?, ?, 'unknown')
                                 ON CONFLICT DO NOTHING""", (ref, order["order_id"], key)).rowcount:
                    return "blocked"
                if before_commit is not None:
                    before_commit()

        # 이 시점에 실행기가 사라져도 다음 실행기는 조회만 한다.
        expected = order_key_hash(order_key(item["server"], item["profile"], item["origin"], order["order_id"]))
        try:
            result = self.executor.attempt(
                item, signature, _TrialProvider(self, key, attempt_key(expected)), self.devices,
                source=self.source, now_fn=lambda: self.clock.now().timestamp(), expected_hash=expected,
            )
        except TimeoutError:
            return "unknown"
        return self.record(key, result)

    def record(self, key, result):
        if result not in ("confirmed", "changed", "expired"):
            return "unknown"
        with self.open() as db:
            db.run("UPDATE trial_attempts SET state=? WHERE attempt=? AND state='unknown'", (result, key))
        return result

    def reconcile(self, ref):
        with self.open() as db:
            row = db.one("SELECT * FROM trial_attempts WHERE ref=?", (ref,))
        if not row or row["state"] != "unknown":
            return row["state"] if row else "absent"
        return self.record(row["attempt"], self.provider.lookup(row["attempt"]))


@pytest.fixture
def trial(hermes_home):
    values = _payment()
    values["targetDigest"] = TARGET.digest(values["origin"])
    order = {k: values[k] for k in TRADE_FIELDS}
    clock = TestClock()
    provider = FakeOrderProvider(dict(order, order_id="order", version=1, expires=int(clock.now().timestamp()) + 90), clock)
    executor = TrialExecutor(hermes_home, provider, clock)
    key, public, device = _key()
    executor.devices.register(public, device)
    with executor.open() as db:
        seed = Seeder(SimpleNamespace(store=db))
        seed.project("project", "test")
        seed.topic("t", "project", 1, "test")
        db.run("CREATE TABLE trial_attempts(ref TEXT PRIMARY KEY, order_id TEXT, attempt TEXT UNIQUE, state TEXT)")
        db.run("CREATE UNIQUE INDEX one_order ON trial_attempts(order_id) WHERE state IN ('unknown','confirmed')")

    def sign(item, decision="approve"):
        der = key.sign(signing_data_v2(item, decision), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(der).decode()

    return executor, executor.issue(device), sign


@pytest.mark.parametrize("changes", [
    {"amountMinor": "49001"}, {"currency": "USD"}, {"origin": "https://example.com"},
    {"instrumentRef": "second"}, {"payee": "other"}, {"product": "other"},
    {"targetDigest": "b" * 64}, {},  # 표시가 같아도 주문 버전이 바뀌었다.
])
def test_changed_order_requires_new_decision(trial, changes):
    executor, item, sign = trial
    provider = executor.provider
    old = sign(item)
    if "origin" in changes:
        executor.target = replace(TARGET, url=changes["origin"] + "/checkout")
        changes = dict(changes, targetDigest=executor.target.digest(changes["origin"]))
    if "targetDigest" in changes and "origin" not in changes:
        executor.target = replace(TARGET, document="new")
        changes = dict(changes, targetDigest=executor.target.digest(item["origin"]))
    provider.change(**changes)
    assert executor.decide(item["pendingRef"], "approve", old) == "changed"
    assert executor.decide(item["pendingRef"], "approve", old) == "closed"
    new = executor.issue(item["device"])
    assert executor.decide(new["pendingRef"], "approve", old) == "invalid"
    assert provider.submissions == provider.confirmations == 0
    assert executor.decide(new["pendingRef"], "approve", sign(new)) == "confirmed"
    assert provider.submissions == provider.confirmations == 1


@pytest.mark.parametrize("change,expected", [
    ("amount", "changed"), ("target", "changed"), ("version", "changed"),
    ("approval_deadline", "expired"), ("order_deadline", "expired"),
    ("before_deadline", "confirmed"),
])
def test_recheck_after_claim_without_another_approval_event(trial, change, expected):
    executor, item, sign = trial
    provider = executor.provider
    if change == "order_deadline":
        provider.change(expires=int(executor.clock.now().timestamp()) + 5)
        item = executor.issue(item["device"])
    ref, signature = item["pendingRef"], sign(item)

    def after_first_check():
        if change == "amount":
            provider.change(amountMinor="49001")
        elif change == "target":
            provider.change(targetDigest="b" * 64)
        elif change == "version":
            provider.change()
        else:
            executor.clock.advance({"approval_deadline": 60, "order_deadline": 5, "before_deadline": 59}[change])

    assert executor.decide(ref, "approve", signature, before_commit=after_first_check) == expected
    assert executor.decide(ref, "approve", signature) == "closed"
    assert executor.reconcile(ref) == expected
    assert provider.submissions == provider.confirmations == int(expected == "confirmed")
    assert provider.lookups == 0


@pytest.mark.parametrize("changes", [
    {"profile": "other"}, {"window": "w2"}, {"tab": "t2"}, {"document": "d2"},
    {"navigation": 2}, {"navigation": True}, {"url": TARGET.url + "?changed"},
    {"url": "https://example.com/checkout"}, {"field": "other"}, {"field": ""},
])
def test_live_browser_change_without_order_change(trial, changes):
    executor, item, sign = trial
    def change_target():
        executor.target = replace(TARGET, **changes)

    assert executor.decide(item["pendingRef"], "approve", sign(item), before_commit=change_target) == "changed"
    assert executor.provider.submissions == 0


@pytest.mark.parametrize("field", [
    "head", "profile", "session", "requester", "topicRef", "deliveryRef", "generation", "sourceRef", "manager",
])
def test_source_change_after_claim_stops_submission(trial, field):
    executor, item, sign = trial
    def change_source():
        executor.source[field] = True if field == "generation" else "other"

    assert executor.decide(item["pendingRef"], "approve", sign(item), before_commit=change_source) == "changed"
    assert executor.provider.submissions == 0


def test_no_event_or_topic_grant_can_replace_an_execution_signature(trial):
    executor, item, sign = trial
    fill = dict(item, operation="fill", pendingRef="", payee="", product="", currency="", amountMinor="")
    with executor.open() as db:
        db.run("INSERT INTO topic_grants VALUES (?, ?, ?)", (item["topicRef"], "vault-payment", db.now_ts()))
    for signature in (None, "", sign(fill), sign(item, "deny")):
        assert executor.decide(item["pendingRef"], "approve", signature) == "invalid"
        assert not matches_execution(item, target=TARGET, current=executor.provider.snapshot(),
                                     pending_ref=item["pendingRef"], source=executor.source,
                                     now=executor.clock.now().timestamp(), devices=executor.devices,
                                     signature=signature)
    assert executor.provider.submissions == 0


def test_final_snapshot_timeout_is_not_retried(trial, monkeypatch):
    executor, item, sign = trial
    ref = item["pendingRef"]

    def unavailable():
        raise TimeoutError

    def after_claim():
        monkeypatch.setattr(executor.provider, "snapshot", unavailable)

    assert executor.decide(ref, "approve", sign(item), before_commit=after_claim) == "unknown"
    assert executor.decide(ref, "approve", sign(item)) == "closed"
    assert executor.reconcile(ref) == "unknown"
    assert executor.provider.lookups == 1
    assert executor.provider.submissions == 0


def test_device_revoked_on_final_order_read_blocks_submission(trial, monkeypatch):
    executor, item, sign = trial
    snapshot = executor.provider.snapshot

    def revoke():
        executor.devices.revoke(item["device"])
        return snapshot()

    def after_claim():
        monkeypatch.setattr(executor.provider, "snapshot", revoke)

    assert executor.decide(item["pendingRef"], "approve", sign(item), before_commit=after_claim) == "changed"
    assert executor.provider.submissions == 0


def test_provider_rechecks_after_last_read(trial, monkeypatch):
    executor, item, sign = trial
    provider = executor.provider
    submit = provider.submit

    def race(key, expected, deadline):
        provider.change(amountMinor="50000")
        return submit(key, expected, deadline)

    monkeypatch.setattr(provider, "submit", race)
    assert executor.decide(item["pendingRef"], "approve", sign(item)) == "changed"
    assert (provider.submissions, provider.confirmations) == (1, 0)


@pytest.mark.parametrize("short_order", [False, True])
def test_expiry_during_submission(trial, monkeypatch, short_order):
    executor, item, sign = trial
    provider = executor.provider
    if short_order:
        provider.change(expires=int(executor.clock.now().timestamp()) + 5)
        item = executor.issue(item["device"])
    submit = provider.submit

    def delayed(key, expected, deadline):
        executor.clock.advance(5 if short_order else 60)
        return submit(key, expected, deadline)

    monkeypatch.setattr(provider, "submit", delayed)
    assert executor.decide(item["pendingRef"], "approve", sign(item)) == "expired"
    assert (provider.submissions, provider.confirmations) == (1, 0)


@pytest.mark.parametrize("fault", ["missing", "expired", "revoked", "tampered", "employee", "deny"])
def test_no_submission_without_valid_decision(trial, fault):
    executor, item, sign = trial
    ref = item["pendingRef"]
    choice = "deny" if fault == "deny" else "approve"
    signature = sign(item, choice)
    if fault == "expired":
        executor.clock.advance(60)
    if fault == "revoked":
        executor.devices.revoke(item["device"])
    if fault == "tampered":
        signature = sign(dict(item, amountMinor="1"))
    if fault == "employee":
        with executor.open() as db:
            db.run("UPDATE pending SET profile='other' WHERE id=?", (ref,))
    if fault == "missing":
        ref = "absent"
    expected = {"missing": "closed", "deny": "denied"}.get(fault, "invalid")
    assert executor.decide(ref, choice, signature) == expected
    assert executor.provider.submissions == executor.provider.confirmations == 0


def test_replaced_snapshot_cannot_reuse_signature(trial):
    executor, item, sign = trial
    ref = item["pendingRef"]
    signature = sign(item)
    executor.provider.change()
    with executor.open() as db:
        payload = json.dumps(dict(item=item, order=executor.provider.snapshot()))
        db.run("UPDATE pending SET payload=? WHERE id=?", (payload, ref))
    assert executor.decide(ref, "approve", signature) == "invalid"
    assert executor.provider.submissions == 0


@pytest.mark.parametrize("second", ["approve", "deny"])
def test_concurrent_decisions_share_one_pending(trial, second):
    executor, item, sign = trial
    barrier = Barrier(2, timeout=5)

    def decide(choice):
        signature = sign(item, choice)
        barrier.wait()
        return executor.decide(item["pendingRef"], choice, signature)

    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(decide, ["approve", second]))
    assert results.count("closed") == 1
    with executor.open() as db:
        assert db.scalar("SELECT count(*) FROM pending WHERE state='resolved'") == 1
        winner = json.loads(db.scalar("SELECT resolution FROM pending"))["choice"]
    assert ("confirmed" if winner == "approve" else "denied") in results
    assert executor.provider.submissions == executor.provider.confirmations == int(winner == "approve")


def test_concurrent_distinct_pending_for_same_order(trial):
    executor, item, sign = trial
    other = executor.issue(item["device"])
    barrier = Barrier(2, timeout=5)

    def decide(request):
        signature = sign(request)
        barrier.wait()
        return executor.decide(request["pendingRef"], "approve", signature)

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(decide, [item, other])) == ["blocked", "confirmed"]
    assert executor.provider.submissions == executor.provider.confirmations == 1


@pytest.mark.parametrize("phase", ["before_send", "lost_response", "before_record"])
def test_restart_only_looks_up_existing_attempt(trial, hermes_home, monkeypatch, phase):
    executor, item, sign = trial
    ref, provider = item["pendingRef"], executor.provider
    submit = provider.submit
    sent = phase != "before_send"

    def interrupted(key, expected, deadline):
        with executor.open() as db:
            assert db.scalar("SELECT attempt FROM trial_attempts WHERE state='unknown'") == key
        if sent:
            assert submit(key, expected, deadline) == "confirmed"
        if phase == "lost_response":
            raise TimeoutError
        raise InterruptedError

    with monkeypatch.context() as patch:
        patch.setattr(provider, "submit", interrupted)
        if phase == "lost_response":
            assert executor.decide(ref, "approve", sign(item)) == "unknown"
        else:
            with pytest.raises(InterruptedError):
                executor.decide(ref, "approve", sign(item))

    restarted = TrialExecutor(hermes_home, provider, executor.clock)
    assert restarted.decide(ref, "approve", sign(item)) == "closed"
    other = restarted.issue(item["device"])
    assert restarted.decide(other["pendingRef"], "approve", sign(other)) == "blocked"
    assert restarted.reconcile(ref) == ("confirmed" if sent else "unknown")
    assert restarted.reconcile(ref) == ("confirmed" if sent else "unknown")
    assert provider.lookups == (1 if sent else 2)
    assert provider.submissions == provider.confirmations == int(sent)
    with restarted.open() as db:
        assert db.scalar("SELECT count(*) FROM trial_attempts") == 1


def test_provider_replay_and_conflict(trial):
    executor, _, _ = trial
    provider = executor.provider
    original = provider.snapshot()
    deadline = original["expires"]
    assert provider.submit("first", original, deadline) == "confirmed"
    assert provider.submit("first", original, deadline) == "confirmed"
    assert provider.submit("first", dict(original, currency="USD"), deadline) == "conflict"
    assert provider.submit("second", original, deadline) == "conflict"
    assert provider.lookup("first") == "confirmed"
    assert (provider.submissions, provider.confirmations) == (4, 1)
