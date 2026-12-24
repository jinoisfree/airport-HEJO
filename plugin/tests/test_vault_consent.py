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
from hejo_app.runner import SessionRef
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2
from test_vault_devices import _key
from test_vault_requests import _reject, env, staff  # noqa: F401  (pytest 고정물)

JPEG = b"\xff\xd8\xff\xe0" + b"screen" * 10
COMMAND = "Fill payment card '개인 카드' on https://example.com"


DOCUMENT = ("http://127.0.0.1:9", "P1", "L1")  # 결제 후 화면을 찍은 문서(인증 카드가 뜬 적 없는 문서)


@pytest.fixture
def consent(env, staff, monkeypatch):
    from hejo_app.head import browser_cdp
    from hejo_app.head.secure_input import SecureInputs

    async def no_open_documents(cdp_url):
        return frozenset()

    # 결제 후 화면 사진(7일 보관)은 인증 화면 보호(설계 4.6)를 거친다. 이 시험의 브라우저에는 보호할 문서가 없다.
    env.service.secure_inputs = SecureInputs(open_documents=no_open_documents)
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _profile: DOCUMENT[0])
    env.service.store.run("INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, "
                          "payload, state, created_at) VALUES ('pnd', 'approval', 'p', 't', 'd', 'staff', 'req-1', "
                          "?, 'pending', '')", (json.dumps({"pattern_key": "vault-payment"}),))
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
        from hejo_app.head import result_photo
        original = result_photo.capture_origin
        env.capture = result_photo.capture_origin = AsyncMock(return_value=screen)
        try:
            ref = SessionRef(profile, "worker-session")
            return await env.requests.consent_from_hermes("pnd", ref, "req-1", "t", "d", command)
        finally:
            result_photo.capture_origin = original
    return asyncio.run(run())


def _items(env):
    body = dict(profile="chief", action="approval.pending.v2", params=dict(device=env.device))
    return asyncio.run(env.requests.handle("login-cookie", body))["items"]


def _decide(env, item, decision="approve"):
    signed = {k: v for k, v in item.items() if k not in ("screen", "capturedAt")}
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
    # 서명한 동의는 이번 한 번뿐이다. 다음 결제를 자동으로 허락할 주제·직원 단위 허용을 남기지 않는다.
    for table in ("topic_grants", "agent_grants"):
        assert consent.service.store.scalar(f"SELECT COUNT(*) FROM {table}") == 0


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
    assert consent.requests.payment_finished("d") is None


@pytest.mark.parametrize("origin", ["https://example.com", "https://pay.example.com:8443"])
def test_card_screen_is_captured_by_prompt_origin(consent, origin):
    assert _create(consent, command=f"Fill payment card '개인 카드' on {origin}")
    consent.capture.assert_awaited_once_with("staff", origin)
    item, = _items(consent)
    assert item["origin"] == origin and item["screenDigest"] == hashlib.sha256(JPEG).hexdigest()


def test_without_screen_card_still_shows_none(consent, monkeypatch):
    # 결제 사이트의 탭이 확정되지 않으면(None) 다른 탭을 대신 찍지 않는다.
    other = AsyncMock(return_value=(JPEG, DOCUMENT))
    monkeypatch.setattr("hejo_app.head.browser_cdp.capture_profile_document", other)
    assert _create(consent, screen=None)
    consent.capture.assert_awaited_once_with("staff", "https://example.com")
    other.assert_not_awaited()
    item, = _items(consent)
    assert item["screenDigest"] == "none" and item["screen"] is None
    assert _run(consent, _decide(consent, item))["state"] == "succeeded"


@pytest.mark.parametrize("command", [
    "", "Fill payment card 'x' on http://example.com", "rm -rf /", "Fill payment card '' on https://example.com",
])
def test_unrecognised_prompt_is_not_raised_to_head(consent, command):
    assert not _create(consent, command=command)
    assert _items(consent) == []


def test_unmanaged_or_mismatched_profile_is_not_raised(consent):
    consent.scope.is_managed.return_value = False
    assert not _create(consent)
    consent.scope.is_managed.return_value = True
    assert not _create(consent, profile="chief")


@pytest.fixture
def own(consent):
    for table, field in (("topic_sessions", "profile"), ("deliveries", "recipient_profile"), ("pending", "profile")):
        consent.service.store.run(f"UPDATE {table} SET {field}='chief'")
    return consent


@pytest.mark.parametrize("change", ["head", "epoch", "inactive", "revoked", "registry", "expired", "closed", "request",
                                    "session", "profile", "payload", "delivery"])
def test_head_card_invalidated_before_decision(own, change, monkeypatch):
    assert _create(own, profile="chief")
    item, = _items(own)
    body = _decide(own, item)
    if change == "head":
        own.scope.head.return_value = "staff"
        assert not _run(own, dict(own.pending, profile="staff", action="approval.pending.v2"))["items"]
    elif change == "epoch":
        own.scope.approval_epoch += 1
    elif change == "inactive":
        own.service._profiles.return_value = {"staff": None}
    elif change == "revoked":
        own.devices.revoke(own.device)
    elif change == "registry":
        _, public, other = _key()
        own.devices.register(public, other)
    elif change == "expired":
        monkeypatch.setattr(vault_requests, "time", lambda: item["expires"])
    else:
        own.service.store.run({
            "closed": "UPDATE pending SET state='resolved'",
            "request": "UPDATE pending SET hermes_request_id='other'",
            "session": "UPDATE topic_sessions SET hermes_session_id='other'",
            "profile": "UPDATE pending SET profile='staff'",
            "payload": "UPDATE pending SET payload='{}'",
            "delivery": "UPDATE deliveries SET state='done'",
        }[change])
    _reject(own, body)
    assert not own.sent
    if change not in ("head", "inactive"):
        assert not _items(own)


@pytest.mark.parametrize("change", ["reassigned", "inactive"])
def test_head_changed_while_capturing_is_not_reclassified(own, monkeypatch, change):
    async def capture(profile, origin):
        if change == "reassigned":
            own.scope.head.return_value = "staff"
        else:
            own.service._profiles.return_value = {"staff": None}
        return JPEG

    monkeypatch.setattr("hejo_app.head.result_photo.capture_origin", capture)
    assert not asyncio.run(own.requests.consent_from_hermes(
        "pnd", SessionRef("chief", "worker-session"), "req-1", "t", "d", COMMAND))


def test_original_request_checked_after_verification(own, monkeypatch):
    assert _create(own, profile="chief")
    item, = _items(own)
    verify = VaultDevices.verify

    def rebind(*args):
        valid = verify(*args)
        own.service.store.run("UPDATE pending SET hermes_request_id='changed'")
        return valid

    monkeypatch.setattr(VaultDevices, "verify", rebind)
    _reject(own, _decide(own, item))
    assert _row(own)["state"] == "pending" and not own.sent


def test_inactive_or_unmanaged_staff_cannot_approve(consent):
    consent.service._profiles.return_value = {"chief": None}
    assert not _create(consent)
    consent.service._profiles.return_value["staff"] = None
    assert _create(consent)
    item, = _items(consent)
    consent.scope.is_managed.return_value = False
    assert not _items(consent)
    _reject(consent, _decide(consent, item))
    assert not consent.sent


def test_results_filter_before_limit_and_preserve_staff(own):
    store = own.service.store
    body = dict(own.pending, action="approval.pending.v2")
    head = store.vault_record("a" * 64, "chief", "vault.consent", "denied", "not_started")
    assert _run(own, body)["results"] == [head]
    worker = store.vault_record("b" * 64, "staff", "vault.unlock", "approved", "succeeded")
    for n in range(101):
        store.vault_record(f"{n:064x}", "chief", "payment.use", "denied", "not_started")
    assert _run(own, body)["results"] == [worker, head]
    own.scope.is_managed.return_value = False
    assert _run(own, body)["results"] == [head]


def test_head_approval_never_schedules_report(own):
    assert _create(own, profile="chief")
    item, = _items(own)
    body = _decide(own, item)
    _reject(own, body, cookie="other")
    _reject(own, _decide(own, dict(item, nonce="0" * 64)))
    assert not own.sent
    assert _run(own, body)["state"] == "succeeded"
    assert own.requests.payment_finished("d") is None


def test_restart_drops_cards(consent):
    assert _create(consent)
    consent.requests = vault_requests.VaultRequests(consent.service)
    assert _items(consent) == []


def test_card_lasts_one_hour_and_shows_capture_time(consent):
    import time as _time

    before = int(_time.time())
    assert _create(consent)
    item, = _items(consent)
    assert before + 3600 - 5 <= item["expires"] <= before + 3600 + 5
    assert before - 5 <= item["capturedAt"] <= before + 5
    # 수명 3600초 안의 서명은 받는다.
    assert _run(consent, _decide(consent, item))["state"] == "succeeded"


def test_expired_card_is_rejected(consent, monkeypatch):
    assert _create(consent)
    item, = _items(consent)
    consent_entry, = consent.requests._consents.values()
    expired = vault_requests._Consent(**{**consent_entry.__dict__, "expires": 0, "deadline": 0.0})
    consent.requests._consents[consent_entry.id] = expired
    _reject(consent, _decide(consent, item))
    assert consent.sent == []


def _after(env, screen=JPEG, delegation=True):
    from types import SimpleNamespace

    link = SimpleNamespace(id="dlg_1", target_profile="staff", origin_topic_id="t")
    env.service.head.mem = SimpleNamespace(delegation_by_target=lambda delivery: link if delegation else None)

    async def run():
        from hejo_app.head import browser_cdp
        original = browser_cdp.capture_profile_document
        browser_cdp.capture_profile_document = AsyncMock(return_value=None if screen is None else (screen, DOCUMENT))
        try:
            job = env.requests.payment_finished("d")
            return None if job is None else await job
        finally:
            browser_cdp.capture_profile_document = original
    return asyncio.run(run())


def test_payment_screen_saved_once_after_approved_card(consent, payment_delegation):
    payment_delegation(consent.service.store, "dlg_1", "t", "t")
    assert _create(consent)
    item, = _items(consent)
    assert _run(consent, _decide(consent, item))["state"] == "succeeded"
    attachment = _after(consent)
    row = consent.service.store.one("SELECT topic_id, name, mime, kind FROM attachments WHERE id=?", (attachment,))
    assert dict(row) == {"topic_id": "t", "name": "vault-screen-dlg_1.jpg", "mime": "image/jpeg", "kind": "image"}
    # 같은 전달이 다시 끝나도 두 번 찍지 않는다.
    assert consent.requests.payment_finished("d") is None


@pytest.mark.parametrize("decision", ["deny", None])
def test_no_payment_screen_without_approval(consent, decision):
    assert _create(consent)
    if decision:
        item, = _items(consent)
        _run(consent, _decide(consent, item, decision))
    assert consent.requests.payment_finished("d") is None


@pytest.mark.parametrize("sent", [True, False])
def test_delivery_ends_before_approval_response(consent, payment_delegation, monkeypatch, sent):
    from types import SimpleNamespace
    from hejo_app.head import browser_cdp

    payment_delegation(consent.service.store, "dlg_1", "t", "t")
    assert _create(consent)
    item, = _items(consent)
    link = SimpleNamespace(id="dlg_1", target_profile="staff", origin_topic_id="t")
    consent.service.head.mem = SimpleNamespace(delegation_by_target=lambda delivery: link)
    capture = AsyncMock(return_value=(JPEG, DOCUMENT))
    monkeypatch.setattr(browser_cdp, "capture_profile_document", capture)
    jobs = []

    async def finish_first(fn, *args):
        jobs.append(asyncio.create_task(consent.requests.payment_finished("d")))
        await asyncio.sleep(0)
        if not sent:
            raise RuntimeError("closed")

    async def run():
        consent.service._hermes = finish_first
        result = await consent.requests.handle("login-cookie", _decide(consent, item))
        assert result["state"] == ("succeeded" if sent else "failed")
        assert bool(await jobs[0]) is sent
        assert consent.requests.payment_finished("d") is None

    asyncio.run(run())
    assert capture.await_count == int(sent)


@pytest.mark.parametrize("screen, delegation", [(None, True), (JPEG, False)])
def test_payment_screen_skipped_without_capture_or_delegation(consent, screen, delegation):
    assert _create(consent)
    item, = _items(consent)
    _run(consent, _decide(consent, item))
    assert _after(consent, screen=screen, delegation=delegation) is None
    assert consent.service.store.one("SELECT 1 FROM attachments") is None
