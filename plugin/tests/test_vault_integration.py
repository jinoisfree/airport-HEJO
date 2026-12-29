"""실제 플러그인 라우팅·티켓·어댑터를 통과하고 Hermes 전송만 대체한다."""
import asyncio
import base64
import secrets
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from harness import async_test
from hejo_app import api, vault_gateway
from hejo_app.hermes_gateway import GatewayPool, HermesCompat, RpcError, unavailable
from hejo_app.runner import SessionRef, TurnRequest


@pytest.mark.parametrize("scenario", ["live", "unlock_live", "disconnect", "replay", "wrong_session", "wrong_receipt",
                                      "epoch_change", "generation_change", "missing_cursor"])
@async_test
async def test_staff_live_turn_only(scenario):
    from hejo_app.adapter import GatewayRunner
    from hejo_app.head.vault_relay import VaultRelay

    class Pool:
        async def wait(self, task):
            return await task

        async def subscribe(self, profile, stored, sink):
            self.send = sink
            self.state = SimpleNamespace(effective_id=stored, replay_epoch="epoch", last_seq=3,
                                         generation=1, subscribed=True, vault_cursor=scenario != "missing_cursor")
            return self.state, None

        async def unsubscribe(self, *args):
            pass

        async def rpc(self, profile, method, params):
            assert method == "prompt.submit" and params["submission_id"] == "delivery"
            tool = dict(name="hejo_vault_request", args={"manager": "bitwarden"}, tool_id="call")
            if scenario == "unlock_live":
                tool["args"]["action"] = "vault.unlock"
            payloads = [("message.start", {}), ("tool.start", tool),
                        ("tool.complete", dict(tool, is_error=False, result={"ok": False, "request": "a"*64})),
                        ("message.complete", {"status": "complete", "text": "done"})]
            if scenario in ("epoch_change", "generation_change"):
                payloads.insert(2, ("session.info", {"execution_generation": 2 if scenario == "generation_change" else 1}))
            for seq, (kind, payload) in enumerate(payloads, 1 if scenario == "replay" else 4):
                epoch = "other" if scenario == "epoch_change" and kind == "session.info" else "epoch"
                self.send(dict(type=kind, payload=payload, replay_epoch=epoch, seq=seq,
                               session_id="other" if scenario == "wrong_session" else "worker",
                               execution_generation=1, admission_id="current"))
            if scenario == "wrong_receipt":  # 다른 접수의 완료로는 닫히지 않으므로 이 접수의 완료를 따로 준다
                self.send(dict(type="message.complete", payload={"status": "complete", "text": "own"}, replay_epoch="epoch", seq=8,
                               session_id="worker", execution_generation=2, admission_id="old"))
            if scenario == "disconnect":
                self.send({"type": "_disconnected"})
            return {"admission_id": "old" if scenario == "wrong_receipt" else "current",
                    "status": "queued", "ref": {"session_id": "worker"}}

    runner = GatewayRunner(Pool())
    runner.vault_relay = VaultRelay()
    accepted = []
    runner.vault_requests = Mock()
    runner.vault_requests.staff_turn.return_value = lambda name, live, **kwargs: accepted.append((name, live))
    request = TurnRequest(session=SessionRef(profile="mira", hermes_session_id="worker"),
                          delivery_id="delivery", attachments=(), context_block="", text="test", voice_turn=False, resumed=False)
    events = [event async for event in runner.run_turn(request)]
    assert events[-1]["type"] == "completed"
    if scenario == "wrong_receipt":
        assert [event["text"] for event in events] == ["own"]
    if scenario == "missing_cursor":
        runner.vault_requests.staff_turn.assert_not_called()
    else:
        runner.vault_requests.staff_turn.assert_called_once_with("mira", "worker", "delivery")
    if scenario == "unlock_live":
        (request, connected), = accepted
        assert request.generation == 1 and connected()
        runner.pool.state.generation = 2
        assert not connected()
        runner.pool.state.generation = 1
        runner.pool.state.subscribed = False
        assert not connected()
    else:
        assert [(name, live()) for name, live in accepted] == ([("bitwarden", True)] if scenario == "live" else [])


@pytest.mark.parametrize("tool,recovery", [
    ("hejo_vault_request", "snapshot"), ("hejo_vault_wait", "snapshot"),
    ("hejo_vault_wait", "unreachable"), ("hejo_vault_wait", "replay"), ("read_file", "snapshot"),
    *[("hejo_vault_wait", case) for case in (
        "missing", "session_id", "admission_id", "execution_generation", "replay_epoch", "seq",
        "nested", "no_start", "bad_receipt", "empty", "status", "late", "delayed_tool",
        "foreign_then_current", "generation_changed", "contradiction",
    )],
])
@async_test
async def test_disconnect_cannot_complete_vault_turn_from_old_reply(monkeypatch, tool, recovery):
    from hejo_app.adapter import GatewayRunner

    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0,))
    identity = dict(session_id="worker", admission_id="original", execution_generation=2, replay_epoch="epoch")

    class Pool:
        submissions = recoveries = 0

        async def wait(self, task):
            return await task

        async def subscribe(self, profile, stored, sink):
            self.send = sink
            from hejo_app.hermes_gateway import SessionState
            return SessionState(stored, replay_epoch="epoch", last_seq=1, vault_cursor=True, sinks=[sink]), None

        async def unsubscribe(self, *args):
            pass

        async def rpc(self, profile, method, params):
            assert method == "prompt.submit"
            self.submissions += 1
            if recovery != "no_start":
                self.send(dict(identity, type="message.start", seq=2, payload={}))
            if recovery != "delayed_tool":
                self.send(dict(identity, type="tool.start", seq=3, payload=dict(name=tool, tool_id="call")))
            self.send(dict(type="_disconnected"))
            return dict(admission_id="original", execution_generation=None, status="queued",
                        ref=dict(session_id="other" if recovery == "bad_receipt" else "worker"))

        async def recover(self, profile, stored, state):
            self.recoveries += 1
            if recovery == "unreachable":
                raise unavailable("끊김", "gateway_disconnected")
            if recovery == "snapshot":
                # 금고 도구의 차례는 끝난 기록이 없고 앞 질문의 답만 남아 있다.
                answers = [("dlv_previous", "previous"), ("dlv_current", "current" if tool == "read_file" else "")]
                return dict(running=False, pending=[], messages=[row for delivery, text in answers for row in (
                    dict(role="user", content="q", message_id=delivery, display_metadata=dict(submission_id=delivery)),
                    dict(role="assistant", content=text, finish_reason="stop", timestamp=1.0))])
            else:
                from hejo_app.hermes_gateway import Connection
                end = dict(identity, type="message.complete", seq=4, payload=dict(status="complete", text="previous"))
                if recovery == "foreign_then_current":
                    self.send(dict(end, admission_id="other"))
                    end.update(seq=5, payload=dict(status="complete", text="current"))
                elif recovery == "generation_changed":
                    self.send(dict(identity, type="session.info", seq=4, payload=dict(execution_generation=3)))
                    end["seq"] = 5
                elif recovery == "contradiction":
                    end["payload"]["outcome"] = "failed"
                elif recovery in ("replay", "late"):
                    end["payload"]["text"] = "current"
                elif recovery in ("session_id", "admission_id", "replay_epoch"):
                    end[recovery] = "other"
                elif recovery == "execution_generation":
                    end[recovery] = True
                elif recovery == "seq":
                    end["seq"] = 3
                elif recovery == "nested":
                    end["payload"]["admission_id"] = "other"
                elif recovery == "status":
                    del end["payload"]["status"]
                elif recovery == "empty":
                    end["payload"]["text"] = ""
                elif recovery == "delayed_tool":
                    self.send(dict(identity, type="tool.start", seq=3, payload=dict(name=tool, tool_id="call")))
                    end.pop("admission_id")
                if recovery == "late":
                    asyncio.get_running_loop().call_soon(self.send, end)
                    return dict(running=True, pending=[dict(admission_id="original", status="started", input_id="dlv_current")])
                gateway = Mock()
                gateway.connection = AsyncMock(return_value=Connection(profile, None))
                gateway.rpc = AsyncMock(side_effect=[
                    dict(snapshot_required=False, events=[] if recovery == "missing" else [end]),
                    dict(session_id=stored, stored_session_id=stored, replay_epoch="epoch",
                         last_sequence=4, execution_generation=2, running=False),
                ])
                return await GatewayPool.recover(gateway, profile, stored, state)

    runner = GatewayRunner(Pool())
    request = TurnRequest(session=SessionRef(profile="mira", hermes_session_id="worker"),
                          delivery_id="dlv_current", attachments=(), context_block="", text="test", voice_turn=False, resumed=False)
    async with asyncio.timeout(2):
        events = [event async for event in runner.run_turn(request)]
    end, = [event for event in events if event["type"] == "completed"]
    assert runner.pool.submissions == runner.pool.recoveries == 1  # 금고 도구를 쓴 답은 다시 붙기를 되풀이하지 않는다
    if recovery in ("replay", "late", "foreign_then_current") or tool == "read_file":
        assert end["status"] == "complete" and end["text"] == "current"
    else:
        assert end["status"] == "error" and "업무 결과를 확인할 수 없습니다" in end["text"]
        assert "previous" not in str(end)


@pytest.mark.parametrize("cursor", [None, True, -1, "0", 0])
def test_staff_cursor_requires_snapshot_evidence(cursor):
    from hejo_app.hermes_gateway import Connection
    snapshot = dict(session_id="s", stored_session_id="s", replay_epoch="epoch")
    if cursor is not None:
        snapshot["last_sequence"] = cursor
    state = Connection("staff", None).bind("s", snapshot)
    assert state.vault_cursor is (type(cursor) is int and cursor == 0)


def test_staff_deployment_requires_private_opt_in(tmp_path):
    from hejo_app.runtime import _attach_staff

    runtime = SimpleNamespace(store=SimpleNamespace(path=tmp_path / "hejo.db"),
                              service=SimpleNamespace(vault_requests=object()), runner=SimpleNamespace())
    path = tmp_path / "vault-staff-mode"
    _attach_staff(runtime)
    assert not hasattr(runtime.service, "vault_staff")
    for mode, permissions in [("managed", 0o644), ("pilot:", 0o600), ("managed extra", 0o600)]:
        path.write_text(mode)
        path.chmod(permissions)
        _attach_staff(runtime)
        assert not hasattr(runtime.service, "vault_staff")
    path.write_text("pilot:mira\n")
    _attach_staff(runtime)
    assert runtime.service.vault_staff._pilot == "mira"
    assert runtime.runner.vault_requests is runtime.service.vault_requests


@pytest.mark.parametrize("isolated_worker,rotate", [(False, False), (True, False), (False, True)])
@async_test
async def test_head_device_round_trip(isolated_home, monkeypatch, caplog, isolated_worker, rotate):
    import hashlib
    import json
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from harness import make_env, new_topic, send
    from hejo_app import runtime
    from hejo_app.head.vault_request_tool import make_handler
    from hejo_app.vault_devices import VaultDevices
    from hejo_app.vault_types import signing_data

    async with make_env(isolated_home) as env:
        @env.app.middleware("http")
        async def authenticate(request, call_next):
            request.state.session = object()
            return await call_next(request)

        svc = env.runtime.service
        key = ec.generate_private_key(ec.SECP256R1())
        raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        device = hashlib.sha256(raw).hexdigest()
        devices = VaultDevices(isolated_home / "hejo_app")
        def respond(nonce):
            payload = f"HEJO-Vault-device-enroll-v1\n{device}\n{nonce}".encode()
            return base64.b64encode(key.sign(payload, ec.ECDSA(hashes.SHA256()))).decode()

        devices.enroll(base64.b64encode(raw).decode(), device, respond, check_time=lambda: None)
        svc.head.scope.assign("nova", "")
        svc.head.scope.set_managed("mira", True)
        project, topic = await new_topic(env, members=("mira",))
        await send(env, topic, "test", to=["mira"])
        await env.idle()
        session = env.fake.calls_of("run_turn")[-1]["session"]
        tool = make_handler(SimpleNamespace(profile_name="mira"), lambda: "mira", runtime.dispatch_vault_request)
        if isolated_worker:
            from harness import REPO_ROOT
            monkeypatch.syspath_prepend(str(REPO_ROOT))
            from scripts.vault.relay.worker import Receipt, employee

            target = ("mira", session, "bitwarden")
            with employee(*target) as channel:
                receipt = Receipt(svc.vault_requests, channel, *target)
                assert receipt.accept(svc.vault_requests, channel)
                assert channel[0].wait(timeout=5) == 0
                assert not receipt.accept(svc.vault_requests, channel)
        else:
            assert json.loads(tool({"manager": "bitwarden"}, session_id=session)) == {"ok": True}
        assert json.loads(tool({"manager": "bitwarden"}, session_id=session)) == {"ok": False}
        pool = Mock()
        pool.call.return_value = {"locked": True}
        monkeypatch.setattr(svc.runner, "pool", pool, raising=False)
        monkeypatch.setattr(svc.runner, "compat_report", lambda: {"version": "1.0.6"}, raising=False)

        async def post(action, **params):
            return await env.request("POST", "/vault", headers={"Cookie": "sample=test", "X-Hejo-Vault": "1"},
                                     body=dict(profile="nova", action=action, params=dict(device=device, **params)))

        pending = await post("approval.pending")
        assert pending.status_code == 200
        item, = pending.json()["items"]
        assert item["profile"] == "mira" and item["requester"] != session
        assert (await post("approval.decide", decision="approve", id=item["id"])).status_code == 400
        assert (await post("approval.decide", decision="approve", id=item["id"], signature="")).status_code == 400
        pool.call.assert_not_called()
        sig = key.sign(signing_data(item, "approve"), ec.ECDSA(hashes.SHA256()))
        args = dict(id=item["id"], signature=base64.b64encode(sig).decode())
        if rotate:
            replacement = ec.generate_private_key(ec.SECP256R1())
            public = replacement.public_key().public_bytes(
                serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
            fingerprint = hashlib.sha256(public).hexdigest()
            devices.replace(device, base64.b64encode(public).decode(), fingerprint)
            assert (await post("approval.pending")).json() == {"registered": False, "items": []}
            assert (await post("approval.decide", decision="approve", **args)).status_code == 400
            device = fingerprint
            assert (await post("approval.pending")).json() == {"registered": True, "items": []}
            assert (await post("approval.decide", decision="approve", **args)).status_code == 400
            assert json.loads(tool({"manager": "bitwarden"}, session_id=session)) == {"ok": True}
            fresh, = (await post("approval.pending")).json()["items"]
            assert fresh["id"] != item["id"]
            payload = signing_data(fresh, "approve")
            stale = key.sign(payload, ec.ECDSA(hashes.SHA256()))
            assert (await post("approval.decide", decision="approve", id=fresh["id"],
                               signature=base64.b64encode(stale).decode())).status_code == 400
            pool.call.assert_not_called()
            key = replacement
            sig = key.sign(payload, ec.ECDSA(hashes.SHA256()))
            args = dict(id=fresh["id"], signature=base64.b64encode(sig).decode())
        assert (await post("approval.decide", decision="deny", **args)).status_code == 400
        pool.call.assert_not_called()
        result = await post("approval.decide", decision="approve", **args)
        assert result.json() == {"decision": "approve", "locked": True}
        assert (await post("approval.decide", decision="approve", **args)).status_code == 400
        pool.call.assert_called_once_with("mira", "vault.lock", {"name": "bitwarden"}, timeout=45)
        assert args["signature"] not in caplog.text
        assert json.loads(tool({"manager": "onepassword"}, session_id=session)) == {"ok": True}
        next_item, = (await post("approval.pending")).json()["items"]
        signed = key.sign(signing_data(next_item, "approve"), ec.ECDSA(hashes.SHA256()))
        if not isolated_worker and not rotate:
            # 같은 가입 시각까지 복원해도 프로젝트에서 나가기 전의 서명은 살아나지 않는다.
            member = dict(svc.store.all("SELECT * FROM project_members WHERE project_id=? AND profile=?",
                                        (project, "mira"))[0])
            svc.remove_member(project, "mira")
            svc.store.run("INSERT INTO project_members(project_id,profile,display_name,joined_at) VALUES (?,?,?,?)",
                          (project, "mira", member["display_name"], member["joined_at"]))
            assert (await post("approval.pending")).json()["items"] == []
            assert (await post("approval.decide", decision="approve", id=next_item["id"],
                               signature=base64.b64encode(signed).decode())).status_code == 400
            pool.call.assert_called_once()
            return
        svc.head.scope.set_managed("mira", False)
        assert (await post("approval.pending")).json()["items"] == []
        denied = await post("approval.decide", decision="approve", id=next_item["id"],
                            signature=base64.b64encode(signed).decode())
        assert denied.status_code == 400
        pool.call.assert_called_once()
        if rotate:
            svc.head.scope.set_managed("mira", True)
            devices.revoke(device)
            assert json.loads(tool({"manager": "bitwarden"}, session_id=session)) == {"ok": False}
            pool.call.assert_called_once()


@pytest.mark.parametrize("version,revision", [
    ("1.0.2", False), ("v1.0.2", False), ("1.0.6", True), ("v1.0.6", True),
    ("1.0.7", True), ("v1.0.7", True), ("1.0.70", None), ("1.0.7-rc1", None),
    ("1.0.8", None), (None, None), (["1.0.7"], None),
])
def test_version_controls_revision_before_rpc(monkeypatch, version, revision):
    item = "vault_0123456789ab"
    pool = Mock()
    pool.call.return_value = {"id": item}
    runner = SimpleNamespace(pool=pool, compat_report=lambda: {"version": version})
    svc = SimpleNamespace(runner=runner, _known_profile=AsyncMock())
    monkeypatch.setattr(api, "_svc", lambda: svc)
    app = FastAPI()

    @app.middleware("http")
    async def authenticate(request, call_next):
        request.state.session = object()
        return await call_next(request)

    app.include_router(api.router)
    with TestClient(app, base_url="https://example.com", headers={
        "Cookie": "hermes_session_at=test", "X-Hejo-Vault": "1",
    }) as client:
        for supplied in (False, True):
            prepare = dict(profile="atlas", action="prepare", params={"action": "update"})
            receipt = client.post("/vault", json=prepare)
            if revision is None:
                assert receipt.status_code == 502
                pool.call.assert_not_called()
                svc._known_profile.assert_not_awaited()
                return
            params = dict(id=item, label="updated")
            if supplied:
                params["expected_revision"] = 0
            result = client.post("/vault", json=dict(profile="atlas", action="update",
                                                      params=params, ticket=receipt.json()["ticket"]))
            if supplied == revision:
                assert result.status_code == 200
                pool.call.assert_called_once_with("atlas", "vault.update", params, timeout=45)
            else:
                assert result.status_code == 400
        assert pool.call.call_count == 1


@pytest.mark.parametrize("version", ["1.0.2", "1.0.6", "1.0.7", "v1.0.7"])
def test_secret_canaries(monkeypatch, caplog, version):
    marker = secrets.token_hex(24)
    pool = Mock()
    pool.call.side_effect = RuntimeError(marker)
    runner = SimpleNamespace(pool=pool, compat_report=lambda: {"version": version})
    svc = SimpleNamespace(runner=runner, _known_profile=AsyncMock(),
                          vault_requests=SimpleNamespace(changes=vault_gateway.ManagerChanges()))
    monkeypatch.setattr(api, "_svc", lambda: svc)
    app = FastAPI()

    @app.middleware("http")
    async def authenticate(request, call_next):
        if request.cookies.get("__Host-hermes_session_at_0000000000000000") == "test":
            request.state.session = object()
        return await call_next(request)

    app.include_router(api.router)
    with TestClient(app, base_url="https://example.com", headers={
        "Cookie": "__Host-hermes_session_at_0000000000000000=test", "X-Hejo-Vault": "1",
    }) as client:
        prepare = dict(profile="atlas", action="prepare", params={"action": "unlock"})
        for headers in ({"Origin": "https://example.com"}, {"Cookie": "hermes_session_at=other"},
                        {"Authorization": "Bearer example"}, {"X-Hejo-Vault": "0"}):
            assert client.post("/vault", json=prepare, headers=headers).status_code == 400
        duplicate = [("Cookie", "__Host-hermes_session_at_0000000000000000=test"), ("Cookie", "other=value")]
        assert client.post("/vault", json=prepare, headers=duplicate).status_code == 400
        ticket = client.post("/vault", json=prepare).json()["ticket"]
        body = dict(profile="atlas", action="unlock", ticket=ticket,
                    params={"name": "bitwarden", "password": marker})
        failed = client.post("/vault", json=body)
        assert failed.status_code == 502
        replay = client.post("/vault", json=body)
        malformed = client.post("/vault", content=marker, headers={"Content-Type": "application/json"})
        assert replay.status_code == malformed.status_code == 400
        assert pool.call.call_count == 1
        for response in (failed, replay, malformed):
            assert response.headers["cache-control"] == "no-store"
            for value in (marker, base64.b64encode(marker.encode()).decode(), marker.encode().hex()):
                assert value not in response.text + caplog.text


@pytest.mark.parametrize("reason", ["send_failed", "runtime_draining"])
@async_test
async def test_no_gateway_resend(reason):
    failure = (unavailable("failed", reason) if reason == "send_failed"
               else RpcError("vault.add", -1, reason, "restart"))
    conn = Mock(request=AsyncMock(side_effect=failure))
    pool = SimpleNamespace(connection=AsyncMock(return_value=conn), compat=HermesCompat())
    pool.compat.note_version("v1.0.7")
    pool.compat.note_version("1.0.7")
    with pytest.raises(type(failure)):
        await GatewayPool.rpc(pool, "atlas", "vault.add", {})
    conn.request.assert_awaited_once()


@pytest.mark.parametrize("first,other", [("1.0.2", "1.0.7"), ("1.0.7", "1.0.2")])
@async_test
async def test_mixed_versions_stay_blocked(first, other):
    conn = Mock(request=AsyncMock())
    pool = SimpleNamespace(connection=AsyncMock(return_value=conn), compat=HermesCompat())
    pool.compat.note_version(first)
    for version in (other, first):
        pool.compat.note_version(version)
        with pytest.raises(type(unavailable("failed", "hermes_incompatible"))):
            await GatewayPool.rpc(pool, "atlas", "vault.update", {})
    conn.request.assert_not_awaited()
