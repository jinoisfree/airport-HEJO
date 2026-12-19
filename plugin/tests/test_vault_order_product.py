"""제품 결제 실행기(vault_order.py) 단독 시험. 임시 HERMES_HOME과 가상 제공자만 쓴다."""

import base64
import hashlib
import multiprocessing
from concurrent.futures import ProcessPoolExecutor
from contextlib import closing
from dataclasses import replace

import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

from fake_order_provider import FakeOrderProvider
from harness import TestClock
from hejo_app.head.vault_order import (
    TRADE_FIELDS, PaymentExecutor, attempt_key, order_key, order_key_hash, order_ref,
)
from hejo_app.head.vault_payment import PaymentTarget
from hejo_app.store import Store
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2
from test_vault_approval import _payment
from test_vault_devices import _key

TARGET = PaymentTarget("staff", "window", "tab", "doc", 1, "https://example.com:8443/checkout", "confirm")


class Provider(FakeOrderProvider):
    def __init__(self, order, clock):
        super().__init__(order, clock)
        self.observed = TARGET
        self.snapshots = 0

    def snapshot(self):
        self.snapshots += 1
        return super().snapshot()

    def target(self):
        return self.observed


class ClaimStore:
    """주 담당의 store.vault_claimed 대역. 실제 Store의 vault_consumption만 읽는다."""

    def __init__(self, store):
        self.store = store

    def vault_claimed(self, key):
        claimed = getattr(self.store, "vault_claimed", None)
        if claimed is not None:
            return claimed(key)
        digest = hashlib.sha256(key.encode()).digest()
        return self.store.scalar("SELECT 1 FROM vault_consumption WHERE digest=?", (digest,)) is not None


@pytest.fixture
def env(hermes_home):
    clock = TestClock()
    values = _payment()
    values["targetDigest"] = TARGET.digest(values["origin"])
    order = dict({k: values[k] for k in TRADE_FIELDS}, order_id="order", version=1,
                 expires=int(clock.now().timestamp()) + 90)
    provider = Provider(order, clock)
    devices = VaultDevices(hermes_home / "hejo_app")
    key, public, device = _key()
    devices.register(public, device)
    store = Store(hermes_home / "product.db", clock)
    executor = PaymentExecutor()

    def issue(nonce="nonce"):
        prepared = executor.prepare_execute({"profile": "staff"}, provider, store=ClaimStore(store),
                                            server_id=devices.server_id, nonce=nonce)
        assert prepared is not None
        item = dict(_payment(), server=devices.server_id, device=device, nonce=nonce,
                    expires=min(prepared["expires"], int(clock.now().timestamp()) + 60))
        item.update(prepared["fields"])
        return item, prepared

    def sign(item, decision="approve"):
        der = key.sign(signing_data_v2(item, decision), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(der).decode()

    def run(item, signature):
        return executor.execute(item, signature, provider, devices, source=_payment(),
                                now_fn=lambda: clock.now().timestamp())

    with closing(store):
        yield dict(clock=clock, provider=provider, devices=devices, store=store, executor=executor,
                   issue=issue, sign=sign, run=run)


def test_normal_submits_once_with_derived_key(env):
    item, prepared = env["issue"]()
    provider = env["provider"]
    assert prepared["fields"]["pendingRef"] == order_ref(prepared["order"], "nonce")
    assert prepared["order_key_hash"] == order_key_hash(prepared["order_key"])
    assert env["run"](item, env["sign"](item)) == "succeeded"
    assert (provider.submissions, provider.confirmations) == (1, 1)
    assert provider.lookup(attempt_key(prepared["order_key_hash"])) == "confirmed"


@pytest.mark.parametrize("change", ["amount", "target", "version"])
def test_changed_order_or_target_never_submits(env, change):
    item, _ = env["issue"]()
    provider = env["provider"]
    if change == "amount":
        provider.change(amountMinor="49001")
    elif change == "target":
        provider.observed = replace(TARGET, document="new")
    else:
        provider.change()
    assert env["run"](item, env["sign"](item)) == "failed"
    assert provider.submissions == 0


def test_fill_item_cannot_execute(env):
    item, _ = env["issue"]()
    fields = env["executor"].prepare_fill({k: item[k] for k in ("origin", "instrumentRef", "last4", "targetDigest")})
    assert fields == dict(origin=item["origin"], instrumentRef=item["instrumentRef"], last4=item["last4"],
                          targetDigest=item["targetDigest"], operation="fill",
                          pendingRef="", payee="", product="", currency="", amountMinor="")
    fill = dict(item, **fields)
    snapshots = env["provider"].snapshots
    assert env["run"](fill, env["sign"](fill)) == "failed"
    # 서명 원문 operation이 execute여도 fill 서명으로는 제출되지 않는다.
    assert env["run"](item, env["sign"](fill)) == "failed"
    assert env["provider"].submissions == 0
    assert env["provider"].snapshots == snapshots + 1


def test_prepare_fill_rejects_invalid_target_and_does_not_use_provider():
    executor = PaymentExecutor()
    good = dict(origin="https://example.com", instrumentRef="card", last4="1234", targetDigest="a" * 64)
    assert executor.prepare_fill(good)["operation"] == "fill"
    for bad in (dict(good, origin="http://example.com"), dict(good, last4="12"), dict(good, targetDigest=""),
                dict(good, instrumentRef=" "), {}, None):
        assert executor.prepare_fill(bad) is None


def test_timeout_is_unknown_after_one_submit(env, monkeypatch):
    item, prepared = env["issue"]()
    provider = env["provider"]
    submit = provider.submit

    def lost(key, order, deadline):
        submit(key, order, deadline)
        raise TimeoutError

    monkeypatch.setattr(provider, "submit", lost)
    assert env["run"](item, env["sign"](item)) == "unknown"
    assert provider.submissions == 1
    # 재조정은 같은 키로 조회만 한다.
    monkeypatch.setattr(provider, "submit", lambda *a: pytest.fail("submit after unknown"))
    assert env["executor"].reconcile(prepared["order_key_hash"], provider) == "succeeded"
    assert provider.lookups == 1


@pytest.mark.parametrize("error", [TimeoutError, RuntimeError, OSError])
def test_other_failures_are_unknown(env, monkeypatch, error):
    item, _ = env["issue"]()

    def fail(*_):
        raise error

    monkeypatch.setattr(env["provider"], "submit", fail)
    assert env["run"](item, env["sign"](item)) == "unknown"


def test_reconcile_only_looks_up(env, monkeypatch):
    _, prepared = env["issue"]()
    provider = env["provider"]
    monkeypatch.setattr(provider, "submit", lambda *a: pytest.fail("reconcile submitted"))
    assert env["executor"].reconcile(prepared["order_key_hash"], provider) == "unknown"
    assert env["executor"].reconcile("not-a-hash", provider) == "unknown"
    assert provider.lookups == 1

    def broken(_):
        raise ConnectionError

    monkeypatch.setattr(provider, "lookup", broken)
    assert env["executor"].reconcile(prepared["order_key_hash"], provider) == "unknown"
    assert provider.submissions == 0


@pytest.mark.parametrize("result,state", [("confirmed", "succeeded"), ("changed", "failed"),
                                          ("expired", "failed"), ("unknown", "unknown"), ("other", "unknown")])
def test_reconcile_maps_lookup(result, state):
    class Lookup:
        def lookup(self, key):
            return result

        def submit(self, *a):
            pytest.fail("submit")

    assert PaymentExecutor().reconcile("a" * 64, Lookup()) == state


def _derive(args):
    from hejo_app.head.vault_order import attempt_key, order_key, order_key_hash
    return attempt_key(order_key_hash(order_key(*args)))


def test_attempt_key_is_deterministic_across_processes():
    args = ("server", "staff", "https://example.com", "order-1")
    local = _derive(args)
    assert local == _derive(args)
    assert local != _derive(("server", "staff", "https://example.com", "order-2"))
    # 길이 접두라 경계 이동으로 같은 키가 되지 않는다.
    assert order_key("ab", "c", "https://example.com", "o") != order_key("a", "bc", "https://example.com", "o")
    with ProcessPoolExecutor(1, mp_context=multiprocessing.get_context("spawn")) as pool:
        assert pool.submit(_derive, args).result(timeout=60) == local
    for bad in (("", "staff", "https://example.com", "o"), ("s", "staff", "https://example.com", None)):
        with pytest.raises(ValueError):
            order_key(*bad)
    with pytest.raises(ValueError):
        attempt_key("A" * 64)


@pytest.mark.parametrize("changes", [
    {"order_id": ""}, {"order_id": " "}, {"order_id": None}, {"order_id": " order"},
    {"version": 0}, {"version": True}, {"version": "1"}, {"amountMinor": "0"}, {"amountMinor": ""},
    {"payee": ""}, {"currency": "\n"}, {"last4": "12a4"}, {"origin": "http://example.com"},
    {"targetDigest": "b" * 64},  # 관측 대상과 다르다.
])
def test_prepare_rejects_unstable_or_undisplayable_order(env, changes):
    env["provider"]._order.update(changes)
    prepared = env["executor"].prepare_execute({"profile": "staff"}, env["provider"], store=ClaimStore(env["store"]),
                                               server_id=env["devices"].server_id, nonce="n")
    assert prepared is None


def test_prepare_rejects_missing_order_id_timeout_and_other_profile(env, monkeypatch):
    executor, provider, store = env["executor"], env["provider"], ClaimStore(env["store"])
    server = env["devices"].server_id
    del provider._order["order_id"]
    assert executor.prepare_execute({"profile": "staff"}, provider, store=store, server_id=server, nonce="n") is None
    provider._order["order_id"] = "order"
    assert executor.prepare_execute({"profile": "other"}, provider, store=store, server_id=server, nonce="n") is None

    def timeout():
        raise TimeoutError

    monkeypatch.setattr(provider, "snapshot", timeout)
    assert executor.prepare_execute({"profile": "staff"}, provider, store=store, server_id=server, nonce="n") is None


def test_prepare_skips_claimed_order(env):
    _, prepared = env["issue"]()
    assert env["store"].vault_claim(prepared["order_key"])
    again = env["executor"].prepare_execute({"profile": "staff"}, env["provider"], store=ClaimStore(env["store"]),
                                            server_id=env["devices"].server_id, nonce="other")
    assert again is None
    # 새 버전이어도 같은 주문 ID면 같은 거래 키다.
    env["provider"].change(amountMinor="1000")
    assert env["executor"].prepare_execute({"profile": "staff"}, env["provider"], store=ClaimStore(env["store"]),
                                           server_id=env["devices"].server_id, nonce="n2") is None


def test_execute_rejects_mismatched_order_key_hash(env):
    item, _ = env["issue"]()
    result = env["executor"].execute(item, env["sign"](item), env["provider"], env["devices"], source=_payment(),
                                     now_fn=lambda: env["clock"].now().timestamp(), expected_hash="0" * 64)
    assert result == "failed"
    assert env["provider"].submissions == 0
