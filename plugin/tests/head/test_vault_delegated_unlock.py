"""T01C·T02A. 실제 위임과 직원 도구에 호환 시험의 모의 모델·합성 금고를 연결한다."""

import asyncio
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import socket
import sys
from threading import Event
from time import monotonic
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from harness import async_test, make_env, wait_for
from hejo_app import errors
from hejo_app.adapter import GatewayRunner
from hejo_app.head.vault_relay import VaultRelay
from hejo_app.head.vault_request_tool import register_staff
from hejo_app.hermes_gateway import Connection
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2
from test_vault_wait import hermes_home  # 짧은 격리 소켓 경로
from .test_acceptance_delegation import HEAD, delegate, delegations, reports, stage, turns


class WorkerPool:
    """제출과 금고 RPC만 대체한다. 이벤트 순번과 세대는 Connection이 관리한다."""

    def __init__(self, case):
        self.case = case
        self.conn = Connection("atlas", None)
        self.submits = []
        self.calls = []
        self.messages = []
        self.unlocked = False

    async def wait(self, task):
        return await task

    async def subscribe(self, profile, stored, sink):
        assert profile == "atlas"
        self.session = stored
        self.state = self.conn.bind(stored, dict(session_id=stored, stored_session_id=stored,
                                                replay_epoch="epoch", last_sequence=0, execution_generation=2))
        self.state.sinks.append(sink)
        return self.state, None

    async def unsubscribe(self, profile, stored, sink):
        self.state.sinks.remove(sink)

    def emit(self, kind, **payload):
        self.conn.accept_event(dict(type=kind, session_id=self.session, admission_id="original",
                                    execution_generation=payload.get("execution_generation", self.state.generation),
                                    replay_epoch="epoch", seq=self.state.last_seq + 1, payload=payload))

    async def rpc(self, profile, method, params):
        assert method == "prompt.submit" and profile == "atlas" and params["session_id"] == self.session
        self.submits.append(params["submission_id"])
        self.messages.append(dict(role="user", content=params["text"]))
        self.emit("message.start")
        return dict(admission_id="original", ref=dict(session_id=self.session))

    def call(self, profile, method, params, *, vault_guard, timeout):
        assert profile == "atlas" and vault_guard(self.conn)
        self.calls.append(method)
        if method == "vault.sources":
            return dict(sources=[dict(name="bitwarden", installed=True, enabled=True, unlocked=self.unlocked)])
        assert method == "vault.unlock" and params["name"] == "bitwarden"
        self.unlocked = True
        if self.case == "unknown":
            raise TimeoutError()
        return dict(name="bitwarden", unlocked=True)

    def listing(self):
        self.calls.append("list")
        if self.unlocked:
            return dict(success=True, items=[dict(backend="bitwarden", origin="https://example.com")], locked=[])
        return dict(success=True, items=[], locked=[dict(backend="bitwarden")])


def staff_tools(root, monkeypatch):
    home = root / "profiles" / "atlas"
    home.mkdir(parents=True, exist_ok=True)
    monkeypatch.setitem(sys.modules, "hermes_constants", SimpleNamespace(
        PROFILE_ID_RE=re.compile("atlas"), get_default_hermes_root=lambda: root,
        get_process_hermes_home=lambda: home, get_hermes_home=lambda: home))
    tools = {}

    def register_tool(name, handler, **kwargs):
        tools[name] = handler

    register_staff(SimpleNamespace(profile_name="atlas", register_tool=register_tool))
    return tools


@pytest.mark.parametrize("case", ["success", "denied", "unknown", "lost", "replaced", "late_change"])
@async_test
async def test_delegated_unlock(hermes_home, monkeypatch, case):
    plan = runpy.run_path(str(Path(__file__).resolve().parents[3] / "scripts/hermes/fake_model_server.py"))["_plan"]
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        svc = env.runtime.service
        tools = staff_tools(hermes_home, monkeypatch)
        pool = WorkerPool(case)
        svc.runner.pool = pool
        svc.vault_staff = SimpleNamespace(allowed=lambda profile: profile == "atlas")
        worker = GatewayRunner(pool)
        worker.vault_requests = svc.vault_requests
        worker.vault_relay = VaultRelay()
        fake_turn = env.fake.run_turn
        monkeypatch.setattr(env.fake, "run_turn", lambda req: (
            worker.run_turn(req) if req.session.profile == "atlas" else fake_turn(req)))
        report = Mock(wraps=svc.head_desk.report)
        monkeypatch.setattr(svc.head_desk, "report", report)
        key = ec.generate_private_key(ec.SECP256R1())
        raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        device = hashlib.sha256(raw).hexdigest()
        VaultDevices(svc.store.path.parent).register(base64.b64encode(raw).decode(), device)
        pending = dict(profile=HEAD, action="approval.pending.v2", params=dict(device=device))
        origin, _ = await delegate(env, topic, project, instruction="목록 확인 [[discover-bitwarden]]")
        await wait_for(lambda: bool(pool.submits))
        delivery, = pool.submits

        def start(name, step=None):
            if step is None:
                _, step = plan(dict(messages=pool.messages))
            actual, args = step["tool"]
            assert actual == name
            event = dict(name=name, tool_id=step["call_id"], args=args)
            pool.emit("tool.start", **event)
            return event

        def finish(event, result):
            pool.emit("tool.complete", **event, result=result, is_error=False)
            pool.messages.append(dict(role="tool", tool_call_id=event["tool_id"], content=json.dumps(result)))

        finish(start("browser_vault"), pool.listing())
        request = start("hejo_vault_request")
        issued = json.loads(tools[request["name"]](request["args"], session_id=pool.session))
        finish(request, issued)
        waiting = start("hejo_vault_wait")
        assert waiting["args"] == {"request": issued["request"]}
        path = svc.store.path.parent / "vw" / issued["request"][:16]
        await wait_for(path.exists)
        item, = (await svc.vault_requests.handle("cookie", pending))["items"]
        choice = "deny" if case == "denied" else "approve"
        sig = key.sign(signing_data_v2(item, choice), ec.ECDSA(hashes.SHA256()))
        params = dict(device=device, id=item["id"], decision=choice, signature=base64.b64encode(sig).decode())
        if choice == "approve":
            params["password"] = "protected-marker"
        body = dict(profile=HEAD, action="approval.decide.v2", params=params)

        sent = asyncio.Event()
        release = Event()
        resumed = []
        loop = asyncio.get_running_loop()
        original_send = socket.socket.sendall
        dropped = []

        def send(peer, data, *args, **kwargs):
            if peer.family == socket.AF_UNIX and case == "lost" and data.startswith(b'{"ok":'):
                dropped.append(json.loads(data))
                raise BrokenPipeError()
            original_send(peer, data, *args, **kwargs)
            if peer.family == socket.AF_UNIX and peer.getpeername() == str(path) and len(data) == 32:
                loop.call_soon_threadsafe(sent.set)
                # 서버가 증명 끝(EOF)을 받기 전에 승인과 세대 변경을 모두 마친다.
                if case == "late_change":
                    started = monotonic()
                    if release.wait(3):
                        resumed.append(monotonic() - started)

        monkeypatch.setattr(socket.socket, "sendall", send)
        wait = tools[waiting["name"]]
        result = asyncio.create_task(asyncio.to_thread(wait, waiting["args"], session_id=pool.session))
        await asyncio.wait_for(sent.wait(), 4)
        if case == "replaced":
            pool.emit("session.info", execution_generation=3)
            assert pool.state.generation == 3
        elif case == "unknown":
            with pytest.raises(errors.ApiError) as unknown:
                await svc.vault_requests.handle("cookie", body)
            assert unknown.value.status == 502
        else:
            await svc.vault_requests.handle("cookie", body)
            if case == "late_change":
                pool.emit("session.info", execution_generation=3)
                release.set()
        with pytest.raises(errors.ApiError) as refused:
            await svc.vault_requests.handle("cookie", body)
        assert refused.value.status == 400
        outcome = json.loads(await asyncio.wait_for(result, 4))
        if case == "late_change":
            # 증명 수신 제한(1초)으로 실패한 실행을 통과시키지 않는다.
            assert len(resumed) == 1 and resumed[0] < 0.9
        assert wait(waiting["args"], session_id=pool.session) == '{"ok":false}'
        success = dict(ok=True, decision="approved", state="succeeded")
        assert dropped == ([success] if case == "lost" else [])
        expected = dict(ok=False, decision="denied", state="not_started")
        outcomes = {"success": success, "denied": expected,
                    "unknown": dict(ok=False, decision="approved", state="unknown")}
        assert outcome == outcomes.get(case, {"ok": False})
        snapshot = await svc.vault_requests.handle("cookie", pending)
        assert not snapshot["items"]
        if case != "replaced":
            audit, = snapshot["results"]
            assert audit["id"] == item["id"]
            assert audit["state"] == {"denied": "not_started", "unknown": "unknown"}.get(case, "succeeded")
        assert not reports(env) and delegations(env)[0]["state"] == "sent"
        report.assert_not_called()
        finish(waiting, outcome)
        _, step = plan(dict(messages=pool.messages))
        if "tool" in step:
            finish(start("browser_vault", step), pool.listing())
            _, step = plan(dict(messages=pool.messages))
        assert step["text"] == ("HEJO_VAULT_WAIT_OK" if case == "success" else "HEJO_VAULT_WAIT_FAILED")
        pool.emit("message.complete", status="complete", text=step["text"])
        await env.idle()
        env.runtime.head.relay.completed(delivery)
        env.runtime.head.relay.catch_up()
        await env.idle()
        row, = reports(env)
        report.assert_called_once()
        assert row["state"] == "done" and row["message_id"] == origin["id"] and row["topic_id"] == topic
        assert delegations(env)[0]["state"] == "reported" and len(turns(env, HEAD)) == 2
        text = turns(env, HEAD)[-1]["text"]
        assert step["text"] in text and "protected-marker" not in text and issued["request"] not in text
        assert pool.submits == [delivery]
        execution = []
        if case not in ("denied", "replaced"):
            execution = ["vault.sources", "vault.unlock"]
            if case != "unknown":
                execution.append("vault.sources")
        assert pool.calls == ["list", *execution] + (["list"] if case == "success" else [])
