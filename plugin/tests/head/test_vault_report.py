"""결정만으로 위임을 닫지 않고 원 전달 종료에서만 보고 한 건을 만든다."""

import asyncio
import base64
import hashlib
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from fake_hermes import Approval, Complete, Gate, ToolEnd, ToolStart, Wait
from harness import async_test, make_env, send, wait_for
from hejo_app import errors
from hejo_app.adapter import GatewayRunner
from hejo_app.head.vault_relay import UnlockCall
from hejo_app.hermes_gateway import Connection, GatewayPool
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2
from test_vault_devices import _key
from .test_acceptance_delegation import HEAD, delegate, delegations, reports, stage, turns


@pytest.mark.parametrize("profile", [HEAD, "atlas"])
@pytest.mark.parametrize("decision", ["approve", "deny"])
@async_test
async def test_card_input_only_answers_original_turn_once(hermes_home, monkeypatch, profile, decision):
    capture = AsyncMock(return_value=b"\xff\xd8\xff\xe0screen")  # 카드 입력 허용 화면(확인 카드에 싣는다)
    monkeypatch.setattr("hejo_app.head.result_photo.capture_origin", capture)
    # 결제 후 화면 사진(7일 보관)은 찍힌 문서와 함께 받고 인증 화면 보호(설계 4.6)를 거친다.
    document = AsyncMock(return_value=(b"\xff\xd8\xff\xe0screen", ("http://127.0.0.1:9", "P1", "L1")))
    monkeypatch.setattr("hejo_app.head.browser_cdp.capture_profile_document", document)
    monkeypatch.setattr("hejo_app.head.browser_cdp.cdp_url_for", lambda _profile: "http://127.0.0.1:9")
    monkeypatch.setattr("hejo_app.head.auth_watch.open_documents", AsyncMock(return_value=frozenset()))
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        svc = env.runtime.service
        key, public, device = _key()
        VaultDevices(svc.store.path.parent).register(public, device)
        gate = Gate()
        env.fake.script(profile, Approval(request_id="card", tool_name="browser_vault",
                                          command="Fill payment card 'sample' on https://example.com",
                                          offers=("once", "deny")), Wait(gate), Complete())
        if profile == HEAD:
            await send(env, topic, "입력 확인", to=[HEAD])
        else:
            await delegate(env, topic, project, instruction="입력 확인")
        requests = svc.vault_requests
        pending = dict(profile=HEAD, action="approval.pending.v2", params=dict(device=device))
        try:
            # 화면을 찍은 뒤 활성 프로필을 다시 확인하므로 카드 등록이 끝날 때까지 기다린다.
            await wait_for(lambda: bool(requests._consents))
            capture.assert_awaited_once_with(profile, "https://example.com")
            item, = (await requests.handle("cookie", pending))["items"]
            assert (item["profile"], item["head"], item["action"], item["manager"]) == (
                profile, HEAD, "vault.consent", "local")
            pid = svc.store.scalar("SELECT id FROM pending WHERE hermes_request_id='card'")
            for choice in ("allow_once", "allow_always_topic"):
                assert (await env.post(f"/pending/{pid}/respond", {"choice": choice})).status_code == 400
            assert not env.fake.calls_of("respond_approval")
            signed = {k: v for k, v in item.items() if k not in ("screen", "capturedAt")}
            sig = key.sign(signing_data_v2(signed, decision), ec.ECDSA(hashes.SHA256()))
            params = dict(device=device, id=item["id"], decision=decision, signature=base64.b64encode(sig).decode())
            body = dict(profile=HEAD, action="approval.decide.v2", params=params)
            replies = await asyncio.gather(requests.handle("cookie", body), requests.handle("cookie", body),
                                           return_exceptions=True)
            result, = [r for r in replies if isinstance(r, dict)]
            failure, = [r for r in replies if isinstance(r, errors.ApiError)]
            assert failure.code == "invalid_request"
            assert result["state"] == ("succeeded" if decision == "approve" else "not_started")
            assert await requests.handle("cookie", pending) == {"registered": True, "items": [], "results": [result]}
            with pytest.raises(errors.ApiError):
                await requests.handle("cookie", body)
        finally:
            gate.open()
        await env.idle()
        reply, = env.fake.calls_of("respond_approval")
        assert (reply["profile"], reply["session"], reply["request_id"], reply["choice"]) == (
            profile, turns(env, profile)[0]["session"], "card", "once" if decision == "approve" else "deny")
        photo = profile != HEAD and decision == "approve"
        assert capture.await_count == 1 and document.await_count == int(photo)
        assert all(call.args == (profile,) for call in document.await_args_list)
        assert svc.store.scalar("SELECT COUNT(*) FROM attachments WHERE topic_id=? AND name LIKE 'vault-screen-%'",
                                (topic,)) == int(photo)
        assert len(reports(env)) == int(profile != HEAD)


@pytest.mark.parametrize("status, tool, shot", [
    ("complete", "browser_navigate", True), ("error", "browser_navigate", False), ("complete", "read_file", False),
])
@async_test
async def test_result_photo_is_taken_after_the_delegated_turn_is_done(hermes_home, status, tool, shot):
    """실제 엔진이 직원 전달을 끝낸 뒤에만 찍고, 보고의 위임 줄에 사진이 붙는다. 촬영만 대역이다."""
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        svc = env.runtime.service
        asked, seen = set(), []

        def requested(delivery_id):
            found = delivery_id in asked
            asked.discard(delivery_id)
            return found

        async def capture_only_tab(profile):
            seen.append((profile, svc.store.scalar("SELECT state FROM deliveries WHERE id=?", (target,))))
            return b"\xff\xd8\xff\xe0result", lambda: True

        svc.result_photos = SimpleNamespace(requested=requested, capture_only_tab=capture_only_tab)
        gate = Gate()
        env.fake.script("atlas", ToolStart("c", tool), ToolEnd("c", tool), Wait(gate), Complete(text="끝", status=status))
        await delegate(env, topic, project, instruction="예약 화면을 남겨 줘")
        target = delegations(env)[0]["target_delivery_id"]
        asked.add(target)
        gate.open()
        await env.idle()
        assert seen == ([("atlas", "done")] if shot else []) and asked == set()
        report, = reports(env)
        assert report["state"] == "done"
        line, = svc.views.message_by_id(report["reply_message_id"])["delegations"]
        assert line["role"] == "report"
        assert line.get("screen_attachment_id") == svc.store.scalar("SELECT attachment_id FROM payment_screens")
        assert ("screen_attachment_id" in line) is shot


@pytest.mark.parametrize("completion", ["current", "missing", "foreign"])
@async_test
async def test_recovered_worker_turn_reports_once(hermes_home, monkeypatch, completion):
    """직원 연결 종료부터 재생 판정과 위임 보고까지 연결한다. 게이트웨이 응답만 대체한다."""
    monkeypatch.setattr("hejo_app.adapter.RECONNECT_BACKOFF_SECONDS", (0,))
    original, replacement = Connection("atlas", None), Connection("atlas", None)
    methods = []
    tool = dict(name="hejo_vault_wait", tool_id="w")

    class Pool:
        recover = GatewayPool.recover

        async def wait(self, task):
            return await task

        async def subscribe(self, profile, stored, sink):
            self.snapshot = dict(session_id=stored, stored_session_id=stored, replay_epoch="epoch", last_sequence=1)
            self.identity = dict(session_id=stored, replay_epoch="epoch", admission_id="original", execution_generation=2)
            state = original.bind(stored, self.snapshot)
            state.sinks.append(sink)
            return state, None

        async def unsubscribe(self, profile, stored, sink):
            replacement.state(stored).sinks.remove(sink)

        async def connection(self, profile):
            assert not original.alive
            return replacement

        async def rpc(self, profile, method, params):
            methods.append(method)
            if method == "prompt.submit":
                self.delivery = params["submission_id"]
                original.accept_event(dict(self.identity, type="message.start", seq=2, payload={}))
                original.accept_event(dict(self.identity, type="tool.start", seq=3, payload=tool))
                original.close_now()
                return dict(admission_id="original", status="queued", ref=dict(session_id=params["session_id"]))
            if method == "session.events.since":
                assert params["last_sequence"] == 3
                events = [dict(self.identity, type="tool.complete", seq=4, payload=tool)]
                if completion != "missing":
                    events.append(dict(self.identity, type="message.complete", seq=5,
                                       admission_id="other" if completion == "foreign" else "original",
                                       payload=dict(status="complete", text="재생된 답변")))
                return dict(snapshot_required=False, events=events)
            assert method == "session.resume"
            return dict(self.snapshot, running=False, last_sequence=4 if completion == "missing" else 5)

    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        pool = Pool()
        worker = GatewayRunner(pool)
        fake_turn = env.fake.run_turn

        def run_turn(request):
            return worker.run_turn(request) if request.session.profile == "atlas" else fake_turn(request)

        monkeypatch.setattr(env.fake, "run_turn", run_turn)
        origin, _ = await delegate(env, topic, project, instruction="금고 확인")
        await env.idle()
        env.runtime.head.relay.completed(pool.delivery)
        env.runtime.head.relay.catch_up()
        await env.idle()
        assert methods == ["prompt.submit", "session.events.since", "session.resume"]
        report, = reports(env)
        assert report["message_id"] == origin["id"] and report["state"] == "done"
        assert delegations(env)[0]["state"] == "reported"
        assert len(turns(env, HEAD)) == 2
        text = turns(env, HEAD)[-1]["text"]
        assert "자동으로 다시 실행하지 마세요" in text
        state = env.runtime.service.store.scalar("SELECT state FROM deliveries WHERE id=?", (pool.delivery,))
        if completion == "current":
            assert state == "done" and "상태: 직원 응답 종료" in text and "재생된 답변" in text
        else:
            assert state == "failed" and "업무 결과를 확인할 수 없습니다" in text
            assert "재생된 답변" not in text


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
