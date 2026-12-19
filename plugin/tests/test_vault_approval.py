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


def _payment():
    return dict(server="s", device="d", session="session", head="head", profile="staff", requester="r",
                topicRef="t", deliveryRef="delivery", generation=1, sourceRef="source", action="payment.use",
                manager="local", id="id", nonce="n", expires=1, origin="https://example.com:8443",
                instrumentRef="card", last4="1234", operation="execute", targetDigest="a" * 64,
                pendingRef="pending", payee="merchant", product="item", currency="KRW", amountMinor="49000")


def test_only_local_consent_accepts_head_signature():
    import hashlib
    import json
    from pathlib import Path
    import pytest
    from hejo_app.vault_types import signing_data, signing_data_v2

    examples = Path(__file__).resolve().parents[2] / "docs/api-examples/plugin"
    item, = json.loads((examples / "vault-consent-head.json").read_text())["response"]["items"]
    signed = {k: v for k, v in item.items() if k not in ("screen", "capturedAt")}
    assert signed["head"] == signed["profile"]
    assert hashlib.sha256(signing_data_v2(signed, "approve")).hexdigest() == (
        "6830119b46f3a87afa440ac14e4c8cf12a7f96b6707b3cc9566c49bdf3c3f558")
    assert hashlib.sha256(signing_data_v2(signed, "deny")).hexdigest() == (
        "1262b854a06a944a94d9a3f6c93d816c3b3bb84b522b171e6dc0854a8a0820d5")
    unlock, = json.loads((examples / "vault-v2-signing.json").read_text())["response"]["items"]
    for invalid in (dict(signed, manager="bitwarden"), dict(signed, manager="onepassword"),
                    dict(unlock, profile=unlock["head"]), dict(_payment(), profile="head")):
        with pytest.raises(ValueError):
            signing_data_v2(invalid, "approve")
    with pytest.raises(ValueError):
        signing_data(dict(signed, action="lock", manager="bitwarden"), "approve")


def test_payment_signature_binds_original_request_and_transaction(hermes_home):
    import base64
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec
    from hejo_app.vault_devices import VaultDevices
    from hejo_app.vault_types import signing_data_v2
    from test_vault_devices import _key

    devices = VaultDevices(hermes_home / "hejo_app")
    key, public, device = _key()
    devices.register(public, device)
    item = dict(_payment(), server=devices.server_id, device=device)
    fill = dict(item, operation="fill", pendingRef="", payee="", product="", currency="", amountMinor="")

    def sign(request):
        der = key.sign(signing_data_v2(request, "approve"), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(der).decode()

    signature = sign(item)
    assert devices.verify(device, signing_data_v2(item, "approve"), signature)
    assert not devices.verify(device, signing_data_v2(item, "deny"), signature)
    changes = dict(session="other", head="chief", profile="other", requester="other", topicRef="t2",
                   deliveryRef="d2", generation=2, sourceRef="s2", manager="bitwarden", id="id2",
                   nonce="n2", expires=2, origin="https://example.com", instrumentRef="card2",
                   last4="5678", targetDigest="b" * 64, pendingRef="pending2", payee="other",
                   product="other", currency="USD", amountMinor="49001")
    for field, value in changes.items():
        changed = signing_data_v2(item | {field: value}, "approve")
        assert not devices.verify(device, changed, signature), field
    assert not devices.verify(device, signing_data_v2(fill, "approve"), signature)
    assert not devices.verify(device, signing_data_v2(item, "approve"), sign(fill))


def test_payment_signing_requires_origin_and_positive_minor_units():
    import pytest
    from hejo_app.vault_types import signing_data_v2

    item = _payment()
    assert signing_data_v2(item, "approve")
    for amount in ("0", "-1", "1.0", "１", "1e2", " 1", "01", 1):
        with pytest.raises(ValueError):
            signing_data_v2(dict(item, amountMinor=amount), "approve")
    fill = dict(item, operation="fill", pendingRef="", payee="", product="", currency="", amountMinor="")
    assert signing_data_v2(fill, "approve")
    for field in ("pendingRef", "payee", "product", "currency"):
        with pytest.raises(ValueError):
            signing_data_v2(item | {field: "   "}, "approve")
    for challenge in (item, fill):
        for invalid in ({"last4": "１２３４"}, {"last4": "12345"}, {"last4": 1234}, {"instrumentRef": " "},
                        {"targetDigest": "a" * 63}, {"targetDigest": "A" * 64}, {"targetDigest": "g" * 64}):
            with pytest.raises(ValueError):
                signing_data_v2(challenge | invalid, "approve")
    for origin in ("http://example.com", "https://user@example.com", "https://example.com/",
                   "https://example.com?", "https://example.com#x", "https://example.com:65536",
                   "https://example.com:443", "https://example..com", "https://example.com%2f"):
        for challenge in (item, fill):
            with pytest.raises(ValueError):
                signing_data_v2(dict(challenge, origin=origin), "approve")
