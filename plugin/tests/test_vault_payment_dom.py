"""Synthetic head decision → original worker → isolated button → virtual provider."""

import json
import os
import re
import select
import subprocess
import sys
from pathlib import Path

import pytest

from hejo_app.head.vault_payment import PaymentTarget
from test_vault_order import trial  # noqa: F401 - shared isolated executor


WEBVIEW = Path(__file__).resolve().parents[2] / "scripts/vault/ego/webview"


def receive(child, kind):
    assert select.select([child.stdout], [], [], 10)[0], "renderer timed out"
    line = child.stdout.readline(1024)
    if not line.startswith(kind.encode() + b" ") or not line.endswith(b"\n"):
        pytest.fail("invalid fixture response: " + kind)
    return json.loads(line.split(b" ", 1)[1])


@pytest.mark.skipif(sys.platform != "darwin", reason="requires macOS WebKit")
def test_signed_checkout_button(trial, hermes_home, tmp_path, monkeypatch):
    executor, _, _ = trial
    env = dict(PATH="/usr/bin:/bin", HOME=os.environ["HOME"], HERMES_HOME=str(hermes_home),
               CFFIXED_USER_HOME=os.environ["HOME"], TMPDIR=str(tmp_path))
    renderer = tmp_path / "renderer"
    subprocess.run(["/usr/bin/swiftc", "-parse-as-library", "renderer.swift", "-o", renderer,
                    "-module-cache-path", tmp_path / "cache"], cwd=WEBVIEW, env=env, check=True, timeout=90)
    models = WEBVIEW.parents[3] / "apps/macos/HejoCore/Sources/HejoCore/Models"
    signer = tmp_path / "signer"
    subprocess.run(["/usr/bin/swiftc", "-swift-version", "6", "-parse-as-library", "TrialDecision.swift",
                    models / "Vault.swift", models / "JSONValue.swift", "-o", signer,
                    "-module-cache-path", tmp_path / "cache"], cwd=WEBVIEW, env=env, check=True, timeout=90)
    pipes = dict(cwd=WEBVIEW, env=env, bufsize=0, stdin=subprocess.PIPE,
                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    with subprocess.Popen([signer], **pipes) as mac, subprocess.Popen([renderer, "--payment-only"], **pipes) as child:
        try:
            device = receive(mac, "device")
            executor.devices.register(device["public"], device["device"])
            for number, case in enumerate(("approved", "denied", "changed", "replaced", "reinserted",
                                           "disabled", "covered", "reload"), 1):
                request = receive(child, "pay-" + case)
                nonce = request["nonce"]
                assert set(request) == {"nonce"} and re.fullmatch("[0-9a-f]{32}", nonce)
                # Only the local scheme is mapped to an HTTPS test origin. No network traffic.
                target = PaymentTarget("staff", "window", "tab", nonce, number,
                                       "https://example.com/hejo-document-fixture", "button#pay")
                executor.target = target
                provider = executor.provider
                provider.change(order_id=f"order-{number}", origin="https://example.com",
                                targetDigest=target.digest("https://example.com"), amountMinor="49000")
                item = executor.issue(device["device"])
                pending = dict(registered=True, items=[item], results=[])
                mac.stdin.write((json.dumps(pending) + "\n").encode())
                assert receive(mac, "review") == dict(id=item["id"], summary="수취인 merchant\n상품 item\n금액 49,000 KRW")
                decision = "deny" if case == "denied" else "approve"
                mac.stdin.write((decision + "\n").encode())
                params = receive(mac, "decision")
                signature = params.pop("signature")
                assert params == dict(id=item["id"], device=item["device"], decision=decision)
                if case == "changed":
                    provider.change(amountMinor="49001")
                submit = provider.submit
                sent = []

                def deliver(value):
                    assert not sent
                    sent.append(value)
                    child.stdin.write((value + "\n").encode())
                    clicks = receive(child, "pay-result-" + case)
                    assert clicks == {"clicks": int(case == "approved")}
                    return clicks["clicks"]

                def click_then_submit(key, order, deadline):
                    if not deliver(target.document):
                        return "changed"
                    return submit(key, order, deadline)

                with monkeypatch.context() as patch:
                    patch.setattr(provider, "submit", click_then_submit)
                    result = executor.decide(item["pendingRef"], decision, signature)
                    assert executor.decide(item["pendingRef"], decision, signature) == "closed"
                if case in ("changed", "denied"):
                    deliver("false")
                assert sent == ["false" if case in ("changed", "denied") else nonce]
                assert result == {"approved": "confirmed", "denied": "denied"}.get(case, "changed")
                assert provider.submissions == provider.confirmations == 1
                if result == "confirmed":
                    assert executor.reconcile(item["pendingRef"]) == "confirmed"
                state = {"confirmed": "succeeded", "denied": "not_started", "changed": "failed"}[result]
                choice = "denied" if decision == "deny" else "approved"
                reply = dict(id=item["id"], profile=item["profile"], action=item["action"],
                             decision=choice, state=state, at=int(executor.clock.now().timestamp()))
                mac.stdin.write((json.dumps(reply) + "\n").encode())
                assert receive(mac, "received") == dict(decision=choice, state=state)
            mac.stdin.close()
            assert mac.wait(timeout=10) == 0
            assert child.wait(timeout=10) == 0
        finally:
            if mac.poll() is None:
                mac.kill()
            if child.poll() is None:
                child.kill()
