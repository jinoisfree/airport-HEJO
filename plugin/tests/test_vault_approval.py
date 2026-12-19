"""앱의 확인을 다른 직원·작업·세션으로 옮기거나 여러 번 쓸 수 없다."""

from concurrent.futures import ThreadPoolExecutor

from hejo_app.head import vault_approval


def test_tampered_ticket_cannot_consume_real_ticket():
    tickets = vault_approval.VaultTickets()
    binding = ("session-a", "atlas", "unlock")
    ticket = tickets.issue(*binding)
    forged = ("A" if ticket[0] != "A" else "B") + ticket[1:]
    assert not tickets.consume(forged, *binding)
    assert tickets.consume(ticket, *binding)
    assert not tickets.consume(ticket, *binding)


def test_single_use_and_revocation(monkeypatch):
    now = 100.0
    monkeypatch.setattr(vault_approval, "monotonic", lambda: now)
    tickets = vault_approval.VaultTickets()
    binding = ("session-a", "atlas", "list")
    for other in [("session-b", "atlas", "list"), ("session-a", "nova", "list"),
                  ("session-a", "atlas", "remove")]:
        ticket = tickets.issue(*binding)
        assert not tickets.consume(ticket, *other)
        assert not tickets.consume(ticket, *binding)

    ticket = tickets.issue(*binding)
    assert not vault_approval.VaultTickets().consume(ticket, *binding)
    now += 60
    assert not tickets.consume(ticket, *binding)

    ticket = tickets.issue(*binding)
    now += 59.99
    with ThreadPoolExecutor(max_workers=8) as workers:
        assert sum(workers.map(lambda _: tickets.consume(ticket, *binding), range(32))) == 1


def test_v2_shared_vector():
    import json
    import hashlib
    from pathlib import Path
    import pytest
    from hejo_app.vault_types import signing_data_v2

    path = Path(__file__).resolve().parents[2] / "docs/api-examples/plugin/vault-v2-signing.json"
    example = json.loads(path.read_text())
    item = example["response"]["items"][0]
    vector = example["vector"]
    payload = signing_data_v2(item, vector["decision"])
    assert payload.hex() == vector["hex"]
    assert hashlib.sha256(payload).hexdigest() == vector["sha256"]
    assert signing_data_v2(item, "deny") != payload
    for change in [vector["reject"], {"action": "lock"}, {"extra": "other"}, {"leaseSeconds": False},
                   {"leaseSeconds": 60}, {"scope": "session"}]:
        with pytest.raises(ValueError):
            signing_data_v2(item | change, "approve")


def test_payment_signing_requires_origin_and_positive_minor_units():
    import pytest
    from hejo_app.vault_types import signing_data_v2

    item = dict(server="s", device="d", session="session", head="head", profile="staff", requester="r",
                topicRef="t", deliveryRef="delivery", generation=1, sourceRef="source", action="payment.use",
                manager="local", id="id", nonce="n", expires=1, origin="https://example.com:8443",
                instrumentRef="card", last4="1234", operation="execute", targetDigest="a" * 64,
                pendingRef="pending", payee="merchant", product="item", currency="KRW", amountMinor="49000")
    assert signing_data_v2(item, "approve")
    for amount in ("0", "-1", "1.0", "１", "1e2", " 1", "01", 1):
        with pytest.raises(ValueError):
            signing_data_v2(dict(item, amountMinor=amount), "approve")
    fill = dict(item, operation="fill", pendingRef="", payee="", product="", currency="", amountMinor="")
    assert signing_data_v2(fill, "approve")
    for origin in ("http://example.com", "https://user@example.com", "https://example.com/",
                   "https://example.com?", "https://example.com#x", "https://example.com:65536",
                   "https://example.com:443", "https://example..com", "https://example.com%2f"):
        for challenge in (item, fill):
            with pytest.raises(ValueError):
                signing_data_v2(dict(challenge, origin=origin), "approve")
