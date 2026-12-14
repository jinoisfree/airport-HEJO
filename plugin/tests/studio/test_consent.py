import hashlib
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.consent import OneTimeConsent, fingerprint


GRANT = dict(action="grant", kind="skill", name="demo", version="1.0.0", revision=0)


def test_bridge_digest_bound_to_exact_change():
    store = OneTimeConsent()
    body = dict(service="calendar", scopes=["read"], revision=2)
    data = (b'{"body":{"revision":2,"scopes":["read"],"service":"calendar"},'
            b'"operation":"connections","profile":"atlas"}')
    original = hashlib.sha256(data).hexdigest()
    assert store.approve("atlas", "connections", body) == original
    assert not store.consume(fingerprint("nova", "connections", body))
    assert not store.consume(fingerprint("atlas", "connections", dict(body, revision=3)))
    assert not store.consume(fingerprint("atlas", "disconnect", dict(service="calendar", revision=2)))
    body["scopes"].append("write")
    assert not store.consume(fingerprint("atlas", "connections", body))
    assert store.consume(original)


@pytest.mark.parametrize("operation,body", [
    ("grant", GRANT),
    ("grants", dict(GRANT, approved=True)),
    ("grants", dict(GRANT, action="approve")),
    ("grants", dict(GRANT, version="latest")),
    ("grants", dict(GRANT, revision=True)),
    ("grants", dict(GRANT, revision=-1)),
    ("connections", dict(service="demo", revision=0)),
    ("connections", dict(service="demo", revision=0, scopes=["read", "read"])),
    ("disconnect", dict(service="demo", revision=0, scopes=[])),
])
def test_invalid_change_cannot_be_approved(operation, body):
    with pytest.raises(ApiError):
        OneTimeConsent().approve("atlas", operation, body)


PUSH = dict(job_id="job_example_1", request_id="req_example_2", approval_id="apr_example_1", target="tool",
            remote="origin", branch="main", commit="b" * 40, base="c" * 40, checks_sha256="a" * 64, revision=3)


def test_push_digest_bound_to_exact_target():
    data = ('{"body":{"approval_id":"apr_example_1","base":"' + "c" * 40 + '","branch":"main",'
            '"checks_sha256":"' + "a" * 64 + '","commit":"' + "b" * 40 + '","job_id":"job_example_1",'
            '"remote":"origin","request_id":"req_example_2","revision":3,"target":"tool"},'
            '"operation":"push","profile":"dev"}').encode()
    original = hashlib.sha256(data).hexdigest()
    store = OneTimeConsent()
    assert store.approve("dev", "push", PUSH) == original == fingerprint("dev", "push", dict(PUSH))
    for field, value in (("approval_id", "apr_other"), ("commit", "d" * 40), ("revision", 4), ("target", "skill"),
                         ("branch", "release"), ("base", ""), ("checks_sha256", "f" * 64), ("remote", "mirror"),
                         ("job_id", "job_other"), ("request_id", "req_other")):
        assert not store.consume(fingerprint("dev", "push", dict(PUSH, **{field: value})))
    assert not store.consume(fingerprint("helper", "push", PUSH))
    assert store.consume(original)
    assert not store.consume(original)


def test_push_base_may_be_empty_for_first_commit():
    assert fingerprint("dev", "push", dict(PUSH, base="")) != fingerprint("dev", "push", PUSH)


@pytest.mark.parametrize("body", [
    dict(PUSH, approved=True),
    {k: v for k, v in PUSH.items() if k != "base"},
    dict(PUSH, target="docs"),
    dict(PUSH, commit="B" * 40),
    dict(PUSH, commit="b" * 39),
    dict(PUSH, base="main"),
    dict(PUSH, checks_sha256="a" * 63),
    dict(PUSH, revision=True),
    dict(PUSH, branch="../main"),
    dict(PUSH, branch="a..b"),
    dict(PUSH, approval_id=""),
    dict(PUSH, remote="https://example.com/x"),
])
def test_invalid_push_cannot_be_approved(body):
    with pytest.raises(ApiError):
        OneTimeConsent().approve("dev", "push", body)


def test_existing_operations_unchanged():
    grants = (b'{"body":{"action":"grant","kind":"skill","name":"demo","revision":0,"version":"1.0.0"},'
              b'"operation":"grants","profile":"atlas"}')
    assert fingerprint("atlas", "grants", GRANT) == hashlib.sha256(grants).hexdigest()
    disconnect = b'{"body":{"revision":1,"service":"calendar"},"operation":"disconnect","profile":"atlas"}'
    assert fingerprint("atlas", "disconnect", dict(service="calendar", revision=1)) == hashlib.sha256(
        disconnect).hexdigest()
    with pytest.raises(ApiError):
        fingerprint("atlas", "grants", dict(PUSH))


def test_invalid_profile_and_digest():
    store = OneTimeConsent()
    with pytest.raises(ApiError):
        store.approve("../atlas", "grants", GRANT)
    digest = store.approve("atlas", "grants", GRANT)
    assert not store.consume([digest])
    assert not store.consume(digest.upper())
    assert store.consume(digest)


def test_duplicate_approval_allows_one_concurrent_consumer():
    store = OneTimeConsent()
    digest = store.approve("atlas", "grants", GRANT)
    store.approve("atlas", "grants", GRANT)
    ready = Barrier(8, timeout=5)

    def consume(_):
        ready.wait()
        return store.consume(digest)

    with ThreadPoolExecutor(max_workers=8) as pool:
        assert sum(pool.map(consume, range(8))) == 1


def test_capacity_expiry_and_clear(monkeypatch):
    now = 100
    monkeypatch.setattr("hejo_app.studio.consent.monotonic", lambda: now)
    store = OneTimeConsent()
    body = dict(service="calendar", revision=0)
    keys = [store.approve("atlas", "disconnect", dict(body, revision=i)) for i in range(64)]
    with pytest.raises(ApiError):
        store.approve("atlas", "grants", GRANT)
    now += 30
    assert not store.consume(keys[0])
    digest = store.approve("atlas", "grants", GRANT)
    store.approve("atlas", "disconnect", body)
    store.clear()
    assert not store.consume(digest)
    assert not store.consume(keys[0])
