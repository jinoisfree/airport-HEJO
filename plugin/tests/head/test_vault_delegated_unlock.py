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


@pytest.mark.parametrize("case", ["success", "denied", "unknown", "lost", "replaced", "late_change",
                                 "send_change", "send_revert", "send_first", "omitted", "retry_denied", "retry_lost"])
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
        path = svc.store.path.parent / "vw" / issued["request"][:16]
        if case == "omitted":
            await wait_for(lambda: bool(svc.vault_requests._pending))
        else:
            waiting = start("hejo_vault_wait")
            assert waiting["args"] == {"request": issued["request"]}
            await wait_for(path.exists)
        item, = (await svc.vault_requests.handle("cookie", pending))["items"]
        choice = "deny" if case in ("denied", "retry_denied") else "approve"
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
        encoded = asyncio.Event()
        writes = []

        def encode_reply(*args, **kwargs):
            wire = json.dumps(*args, **kwargs)
            loop.call_soon_threadsafe(encoded.set)
            if not release.wait(3):
                raise TimeoutError()
            return wire

        if case in ("send_change", "send_revert"):
            # 마지막 DB 조회 뒤 실제 송신 직전까지 옛 성공 응답을 보류한다.
            monkeypatch.setattr("hejo_app.head.vault_wait.json", SimpleNamespace(dumps=encode_reply))

        def send(peer, data, *args, **kwargs):
            if peer.family == socket.AF_UNIX and data.startswith(b'{"ok":'):
                writes.append((pool.state.generation, pool.state.generation_lock.locked(), peer.getblocking()))
                if case in ("lost", "retry_lost"):
                    dropped.append(json.loads(data))
                    raise BrokenPipeError()
                if case == "send_first":
                    loop.call_soon_threadsafe(encoded.set)
                    if not release.wait(3):
                        raise TimeoutError()
            original_send(peer, data, *args, **kwargs)
            if peer.family == socket.AF_UNIX and peer.getpeername() == str(path) and len(data) == 32:
                loop.call_soon_threadsafe(sent.set)
                # 서버가 증명 끝(EOF)을 받기 전에 승인과 세대 변경을 모두 마친다.
                if case == "late_change":
                    started = monotonic()
                    if release.wait(3):
                        resumed.append(monotonic() - started)

        monkeypatch.setattr(socket.socket, "sendall", send)
        if case != "omitted":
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
            if case in ("late_change", "send_change", "send_revert"):
                if case != "late_change":
                    await asyncio.wait_for(encoded.wait(), 4)
                if case == "send_revert":
                    for generation in (3, 2):
                        pool.conn.note_fence(pool.session, dict(execution_generation=generation))
                        assert pool.state.generation == generation
                else:
                    pool.emit("session.info", execution_generation=3)
                    assert pool.state.generation == 3
                release.set()
            if case == "send_first":
                await asyncio.wait_for(encoded.wait(), 4)
                # 송신이 먼저 잠금을 잡았다. 세대 갱신은 송신이 끝난 뒤 반영된다.
                assert pool.state.generation_lock.locked()
                release.set()
                pool.conn.note_fence(pool.session, dict(execution_generation=3))
                assert pool.state.generation == 3
        with pytest.raises(errors.ApiError) as refused:
            await svc.vault_requests.handle("cookie", body)
        assert refused.value.status == 400
        if case == "omitted":
            assert not path.exists()
        else:
            outcome = json.loads(await asyncio.wait_for(result, 4))
            assert wait(waiting["args"], session_id=pool.session) == '{"ok":false}'
            finish(waiting, outcome)
        if case == "late_change":
            # 증명 수신 제한(1초)으로 실패한 실행을 통과시키지 않는다.
            assert len(resumed) == 1 and resumed[0] < 0.9
        success = dict(ok=True, decision="approved", state="succeeded")
        no_reply = case in ("omitted", "replaced", "late_change", "send_change", "send_revert")
        assert writes == ([] if no_reply else [(2, True, False)])
        assert dropped == ([success] if case in ("lost", "retry_lost") else [])
        expected = dict(ok=False, decision="denied", state="not_started")
        outcomes = {"success": success, "send_first": success, "denied": expected, "retry_denied": expected,
                    "unknown": dict(ok=False, decision="approved", state="unknown")}
        if case != "omitted":
            assert outcome == outcomes.get(case, {"ok": False})
        snapshot = await svc.vault_requests.handle("cookie", pending)
        assert not snapshot["items"]
        if case != "replaced":
            audit, = snapshot["results"]
            assert audit["id"] == item["id"]
            assert audit["state"] == ("not_started" if choice == "deny" else
                                      "unknown" if case == "unknown" else "succeeded")
        assert not reports(env) and delegations(env)[0]["state"] == "sent"
        report.assert_not_called()
        _, step = plan(dict(messages=pool.messages))
        ignores_wait = case in ("omitted", "retry_denied", "retry_lost")
        if ignores_wait:
            # 지시를 어기는 모의 모델이 독립적으로 목록 도구를 실행한다.
            # HEJO는 그 시작과 종료를 관측한다. 새 승인이나 해제는 없어야 한다.
            retry = dict(tool=("browser_vault", {"action": "list"}), call_id="independent")
            event = start("browser_vault", retry)
            listing = pool.listing()
            finish(event, listing)
            assert bool(listing["items"]) == (choice == "approve")
            step = dict(text="독립 조회 시도")
        else:
            if "tool" in step:
                finish(start("browser_vault", step), pool.listing())
                _, step = plan(dict(messages=pool.messages))
            assert step["text"] == ("HEJO_VAULT_WAIT_OK" if case in ("success", "send_first")
                                    else "HEJO_VAULT_WAIT_FAILED")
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
        if choice == "approve" and case != "replaced":
            execution = ["vault.sources", "vault.unlock"]
            if case != "unknown":
                execution.append("vault.sources")
        listed_again = case in ("success", "send_first") or ignores_wait
        assert pool.calls == ["list", *execution] + (["list"] if listed_again else [])
        assert await svc.vault_requests.handle("cookie", pending) == snapshot
