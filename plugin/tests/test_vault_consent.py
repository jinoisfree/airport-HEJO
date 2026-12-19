"""Hermes 카드 입력 확인 → 헤드 카드 → 기기 서명 → Hermes once/deny 응답을 실제 VaultRequests·Store로 확인한다.

브라우저 화면 캡처와 Hermes 응답만 가상이다. 실결제·실제 브라우저·실제 기기 인증은 쓰지 않는다.
"""

import asyncio
import base64
import hashlib
import json
from unittest.mock import AsyncMock, Mock

import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

from hejo_app.head import vault_requests
from hejo_app.vault_types import signing_data_v2
from test_vault_requests import _reject, env, staff  # noqa: F401  (pytest 고정물)

JPEG = b"\xff\xd8\xff\xe0" + b"screen" * 10
COMMAND = "Fill payment card '개인 카드' on https://example.com"


@pytest.fixture
def consent(env, staff):
    env.service.store.run("INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, "
                          "payload, state, created_at) VALUES ('pnd', 'approval', 'p', 't', 'd', 'staff', 'req-1', "
                          "'{}', 'pending', '')")
    env.service.runner.respond_approval = Mock()
    sent = []

    async def hermes(fn, *args):
        sent.append(args)
        return fn(*args)

    env.service._hermes = hermes
    env.service.engine = Mock()
    env.sent = sent
    return env


def _create(env, command=COMMAND, screen=JPEG, profile="staff"):
    async def run():
        from hejo_app.head import browser_cdp
        original = browser_cdp.capture_profile
        browser_cdp.capture_profile = AsyncMock(return_value=screen)
        try:
            return await env.requests.consent_from_hermes("pnd", profile, "t", "d", command)
        finally:
            browser_cdp.capture_profile = original
    return asyncio.run(run())


def _items(env):
    body = dict(profile="chief", action="approval.pending.v2", params=dict(device=env.device))
    return asyncio.run(env.requests.handle("login-cookie", body))["items"]


def _decide(env, item, decision="approve"):
    signed = {k: v for k, v in item.items() if k != "screen"}
    signature = env.key.sign(signing_data_v2(signed, decision), ec.ECDSA(hashes.SHA256()))
    params = dict(id=item["id"], decision=decision, device=env.device, signature=base64.b64encode(signature).decode())
    return dict(profile="chief", action="approval.decide.v2", params=params)


def _run(env, body):
    return asyncio.run(env.requests.handle("login-cookie", body))


def _row(env):
    return env.service.store.one("SELECT state, resolution, resolved_by FROM pending WHERE id='pnd'")


def test_card_carries_screen_bound_by_digest(consent):
    assert _create(consent)
    item, = _items(consent)
    assert (item["action"], item["manager"], item["origin"], item["label"]) == (
        "vault.consent", "local", "https://example.com", "개인 카드")
    assert item["screenDigest"] == hashlib.sha256(JPEG).hexdigest()
    assert item["screen"] == {"mime": "image/jpeg", "data": base64.b64encode(JPEG).decode()}
    assert "req-1" not in json.dumps(item) and "worker-session" not in json.dumps(item)


def test_approve_sends_once_exactly_once(consent):
    assert _create(consent)
    item, = _items(consent)
    body = _decide(consent, item)
    result = _run(consent, body)
    assert (result["decision"], result["state"]) == ("approved", "succeeded")
    assert [args[-1] for args in consent.sent] == ["once"]
    assert consent.sent[0][1] == "req-1" and consent.sent[0][0].hermes_session_id == "worker-session"
    row = _row(consent)
    assert (row["state"], json.loads(row["resolution"]), row["resolved_by"]) == ("resolved", {"choice": "allow_once"}, "user")
    # 같은 서명 재전송은 다시 응답하지 않는다.
    _reject(consent, body)
    assert len(consent.sent) == 1
    assert _items(consent) == []


def test_deny_sends_deny(consent):
    assert _create(consent)
    item, = _items(consent)
    result = _run(consent, _decide(consent, item, "deny"))
    assert (result["decision"], result["state"]) == ("denied", "not_started")
    assert [args[-1] for args in consent.sent] == ["deny"]


def test_changed_screen_or_fields_break_signature(consent):
    assert _create(consent)
    item, = _items(consent)
    for change in (dict(screenDigest="0" * 64), dict(label="다른 카드"), dict(origin="https://example.com:8443")):
        _reject(consent, _decide(consent, dict(item, **change)))
    assert consent.sent == []
    assert _row(consent)["state"] == "pending"


def test_staff_screen_deny_wins(consent):
    assert _create(consent)
    item, = _items(consent)
    consent.service.store.run("UPDATE pending SET state='resolved', resolution=? WHERE id='pnd' AND state='pending'",
                              (json.dumps({"choice": "deny"}),))
    consent.requests.staff_denied("pnd")
    _reject(consent, _decide(consent, item))
    assert consent.sent == []


def test_hermes_delivery_failure_is_reported(consent):
    assert _create(consent)
    item, = _items(consent)
    consent.service.runner.respond_approval.side_effect = RuntimeError("closed")
    assert _run(consent, _decide(consent, item))["state"] == "failed"


def test_without_screen_card_still_shows_none(consent):
    assert _create(consent, screen=None)
    item, = _items(consent)
    assert item["screenDigest"] == "none" and item["screen"] is None
    assert _run(consent, _decide(consent, item))["state"] == "succeeded"


@pytest.mark.parametrize("command", [
    "", "Fill payment card 'x' on http://example.com", "rm -rf /", "Fill payment card '' on https://example.com",
])
def test_unrecognised_prompt_is_not_raised_to_head(consent, command):
    assert not _create(consent, command=command)
    assert _items(consent) == []


def test_unmanaged_or_head_profile_is_not_raised(consent):
    consent.scope.is_managed.return_value = False
    assert not _create(consent)
    consent.scope.is_managed.return_value = True
    assert not _create(consent, profile="chief")


def test_restart_drops_cards(consent):
    assert _create(consent)
    consent.requests = vault_requests.VaultRequests(consent.service)
    assert _items(consent) == []
