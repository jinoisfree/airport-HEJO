"""결정만으로 위임을 닫지 않고 원 전달 종료에서만 보고 한 건을 만든다."""

import base64
import hashlib
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from fake_hermes import Complete, Gate, ToolEnd, ToolStart, Wait
from harness import async_test, make_env, wait_for
from hejo_app import errors
from hejo_app.head.vault_relay import UnlockCall
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2
from .test_acceptance_delegation import HEAD, delegate, delegations, reports, stage, turns


@async_test
async def test_vault_guidance_is_scoped_to_the_reply_tool_activity(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        for tool in ("hejo_vault_request", "hejo_vault_wait", "read_file"):
            env.fake.script("atlas", ToolStart("c", tool), ToolEnd("c", tool),
                            Complete(text="hejo_vault_request 사용법"))
            before = len(reports(env))
            origin, _ = await delegate(env, topic, project, instruction="도구 확인")
            await env.idle()
            assert len(reports(env)) == before + 1
            assert sum(r["message_id"] == origin["id"] for r in reports(env)) == 1
            assert len(turns(env, "atlas")) == before + 1
            text = turns(env, HEAD)[-1]["text"]
            assert "hejo_vault_request 사용법" in text
            if tool == "read_file":
                assert "상태: 완료" in text and "금고 도구 활동" not in text
            else:
                assert "상태: 직원 응답 종료" in text and "금고 도구 활동" in text


@async_test
async def test_evicted_vault_activity_does_not_imply_success(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        events = []
        for index in range(51):
            name = "hejo_vault_request" if index == 0 else "read_file"
            events.extend([ToolStart(str(index), name), ToolEnd(str(index), name)])
        env.fake.script("atlas", *events, Complete(text="확인 중단"))
        await delegate(env, topic, project, instruction="도구 확인")
        await env.idle()
        text = turns(env, HEAD)[-1]["text"]
        assert "상태: 직원 응답 종료" in text and "활동 기록 일부" in text
        assert "금고 도구 활동" not in text


@pytest.mark.parametrize("outcome,turn_status", [
    ("denied", "complete"), ("failed", "complete"), ("unknown", "complete"),
    ("succeeded", "complete"), ("failed", "error"), ("succeeded", "error"),
])
@async_test
async def test_vault_result_does_not_post_a_report_or_repeat_work(hermes_home, outcome, turn_status):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        svc = env.runtime.service
        key = ec.generate_private_key(ec.SECP256R1())
        raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        device = hashlib.sha256(raw).hexdigest()
        VaultDevices(svc.store.path.parent).register(base64.b64encode(raw).decode(), device)
        svc.vault_staff = SimpleNamespace(allowed=lambda profile: profile == "atlas")
        pool = svc.runner.pool = Mock()
        pool.call.side_effect = [
            dict(sources=[dict(name="bitwarden", installed=True, enabled=True, unlocked=False)]),
            TimeoutError() if outcome == "unknown" else dict(name="bitwarden", unlocked=outcome == "succeeded"),
            dict(sources=[dict(name="bitwarden", installed=True, enabled=True, unlocked=True)])]
        gate = Gate()
        answer = {"denied": "거절되어 중단했습니다.", "failed": "해제에 실패했습니다.",
                  "unknown": "실행 결과를 확인하지 못했습니다.", "succeeded": "다음 작업을 진행했습니다."}[outcome]
        if turn_status == "error" and outcome == "succeeded":
            answer = "연결이 끊겨 직원의 업무 결과를 확인할 수 없습니다."
        env.fake.script("atlas", ToolStart("c", "hejo_vault_request"), ToolEnd("c", "hejo_vault_request"),
                        ToolStart("w", "hejo_vault_wait"), Wait(gate), ToolEnd("w", "hejo_vault_wait"),
                        Complete(text=answer, status=turn_status))
        origin, _ = await delegate(env, topic, project, instruction="금고 확인")
        await wait_for(lambda: bool(turns(env, "atlas")))
        worker, = turns(env, "atlas")
        target = worker["delivery_id"]
        session = worker["session"]
        requests = svc.vault_requests
        try:
            accept = requests.staff_turn("atlas", session, target)
            assert accept(UnlockCall("bitwarden", session, 1, "c", "a" * 64), lambda: True)
            pending = dict(profile=HEAD, action="approval.pending.v2", params=dict(device=device))
            item, = (await requests.handle("cookie", pending))["items"]
            choice = "deny" if outcome == "denied" else "approve"
            sig = key.sign(signing_data_v2(item, choice), ec.ECDSA(hashes.SHA256()))
            params = dict(device=device, id=item["id"], decision=choice, signature=base64.b64encode(sig).decode())
            if choice == "approve":
                params["password"] = "protected-marker"
            body = dict(profile=HEAD, action="approval.decide.v2", params=params)
            if outcome == "unknown":
                with pytest.raises(errors.ApiError):
                    await requests.handle("cookie", body)
            else:
                await requests.handle("cookie", body)
            audit, = (await requests.handle("cookie", pending))["results"]
            assert audit["state"] == ("not_started" if outcome == "denied" else outcome)
            assert audit["decision"] == ("denied" if outcome == "denied" else "approved")
            assert not reports(env) and delegations(env)[0]["state"] == "sent"
            assert svc.store.scalar("SELECT state FROM deliveries WHERE id=?", (target,)) == "running"
            assert len(turns(env, HEAD)) == 1
        finally:
            gate.open()
        await env.idle()
        env.runtime.head.relay.completed(target)
        env.runtime.head.relay.catch_up()
        await env.idle()
        report, = reports(env)
        assert report["message_id"] == origin["id"] and report["topic_id"] == topic
        assert delegations(env)[0]["state"] == "reported"
        assert len(turns(env, "atlas")) == 1 and len(turns(env, HEAD)) == 2
        text = turns(env, HEAD)[-1]["text"]
        assert answer in text and "protected-marker" not in text and item["id"] not in text
        assert "금고 도구 활동만으로 승인이나 실행을 판단하지 마세요." in text
        assert "업무 성공" in text
        assert "자동으로 다시 실행하지 마세요" in text
        assert (await requests.handle("cookie", pending))["results"] == [audit]
        target_state = svc.store.scalar("SELECT state FROM deliveries WHERE id=?", (target,))
        if turn_status == "error":
            assert target_state == "failed" and "실패(hermes_error)" in text
        else:
            assert target_state == "done" and "상태: 직원 응답 종료" in text
        assert report["state"] == "done"
        count = {"denied": 0, "failed": 2, "unknown": 2, "succeeded": 3}[outcome]
        assert [call.args[1] for call in pool.call.call_args_list] == ["vault.sources", "vault.unlock", "vault.sources"][:count]
