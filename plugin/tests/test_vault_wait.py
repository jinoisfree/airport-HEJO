"""직원 도구와 승인 서비스 사이의 실제 로컬 소켓, 서명, 원 턴 확인."""

import asyncio
import json
from pathlib import Path
import re
import secrets
import socket
import sys
from tempfile import TemporaryDirectory
from time import monotonic
from types import SimpleNamespace

import pytest

from hejo_app import errors
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import SessionState
from hejo_app.head.vault_relay import UnlockCall, VaultRelay
from hejo_app.head.vault_request_tool import register_staff
from hejo_app.head.vault_wait import serve_wait
from hejo_app.runner import SessionRef, TurnRequest
from test_vault_requests import env, staff, _signed
from test_vault_resume import _decide


@pytest.fixture
def hermes_home(monkeypatch):
    # macOS의 소켓 주소 길이 제한 안에서 별도 DB·직원 홈을 사용한다.
    with TemporaryDirectory(dir="/tmp") as directory:
        root = Path(directory).resolve()
        monkeypatch.setenv("HERMES_HOME", str(root))
        yield root


def test_late_wait_at_original_deadline_cannot_open_socket_or_extend_card(env, staff, monkeypatch):
    session = "worker-session"
    captured = []
    accept = env.requests.staff_turn("staff", session, "d")
    ref = "a" * 64
    assert accept(UnlockCall("bitwarden", session, 2, "first", ref), lambda: True, capture=captured.append)
    req, = captured
    pending = dict(env.pending, action="approval.pending.v2")
    item, = asyncio.run(env.requests.handle("login-cookie", pending))["items"]
    monkeypatch.setattr("hejo_app.head.vault_wait.start_wait", lambda *args: pytest.fail("expired listener"))
    monkeypatch.setattr("hejo_app.head.vault_requests.monotonic", lambda: req.deadline)
    env.requests.wait_for_result(req, ref, lambda: True)
    with pytest.raises(errors.ApiError) as expired:
        asyncio.run(env.requests.handle("login-cookie", _decide(env, item)))
    assert expired.value.status == 400
    snapshot = asyncio.run(env.requests.handle("login-cookie", pending))
    assert not snapshot["items"]
    result, = snapshot["results"]
    assert (result["id"], result["decision"], result["state"]) == (item["id"], "expired", "not_started")
    env.pool.call.assert_not_called()


def test_duplicate_unlock_never_inherits_card_or_wait(env, staff, monkeypatch):
    session = "worker-session"
    accept = env.requests.staff_turn("staff", session, "d")
    captured, listeners = [], []
    monkeypatch.setattr("hejo_app.head.vault_wait.start_wait", lambda *args: listeners.append(args))

    def send(manager, call, ref):
        return accept(UnlockCall(manager, session, 2, call, ref * 64), lambda: True, capture=captured.append)

    def cards():
        return asyncio.run(env.requests.handle("login-cookie", dict(env.pending, action="approval.pending.v2")))["items"]

    assert send("bitwarden", "first", "a")
    item, = cards()
    assert not send("bitwarden", "duplicate", "b")
    assert cards() == [item] and len(captured) == 1
    assert send("onepassword", "other", "c")
    assert len(cards()) == 2
    req = captured[0]
    env.requests.wait_for_result(req, "b" * 64, lambda: True)
    assert not listeners
    for _ in range(2):
        env.requests.wait_for_result(req, "a" * 64, lambda: True)
    listener, = listeners
    assert listener[3:5] == ("a" * 64, req.deadline)
    asyncio.run(env.requests.handle("login-cookie", _decide(env, item, "deny")))
    assert listener[5]() == ("denied", "not_started")
    assert not send("bitwarden", "duplicate", "d")
    remaining, = cards()
    assert remaining["manager"] == "onepassword"
    env.pool.call.assert_not_called()


@pytest.mark.parametrize("timing", ["waiting", "late", "omitted", "broken_pipe"])
@pytest.mark.parametrize("unlock,decision,state", [
    (False, "approve", "succeeded"),
    (True, "approve", "succeeded"),
    (True, "approve", "failed"),
    (True, "approve", "unknown"),
    (True, "deny", "not_started"),
])
def test_worker_gets_one_result_within_the_original_turn(
        env, staff, hermes_home, monkeypatch, unlock, decision, state, timing):
    home = hermes_home / "profiles" / "staff"
    home.mkdir(parents=True)
    monkeypatch.setitem(sys.modules, "hermes_constants", SimpleNamespace(
        PROFILE_ID_RE=re.compile("staff"), get_default_hermes_root=lambda: hermes_home,
        get_process_hermes_home=lambda: home, get_hermes_home=lambda: home))
    handlers = {}
    def register_tool(name, handler, **kwargs):
        handlers[name] = handler
    register_staff(SimpleNamespace(profile_name="staff", register_tool=register_tool))
    session = "worker-session"
    args = {"manager": "bitwarden"}
    if unlock:
        args["action"] = "vault.unlock"
        env.pool.call.side_effect = [
            dict(sources=[dict(name="bitwarden", installed=True, enabled=True, unlocked=False)]),
            TimeoutError() if state == "unknown" else dict(name="bitwarden", unlocked=True),
            dict(sources=[dict(name="bitwarden", installed=True, enabled=True, unlocked=state == "succeeded")]),
        ]
    issued = json.loads(handlers["hejo_vault_request"](args, session_id=session))
    reference = {"request": issued["request"]}
    wait = handlers["hejo_vault_wait"]
    assert wait(reference, session_id="other") == '{"ok":false}'
    failed_sends = []
    if timing == "broken_pipe":
        send = socket.socket.sendall

        def lose_reply(peer, data, *args, **kwargs):
            if peer.family == socket.AF_UNIX and data.startswith(b'{"ok":'):
                failed_sends.append(json.loads(data))
                raise BrokenPipeError()
            return send(peer, data, *args, **kwargs)

        monkeypatch.setattr(socket.socket, "sendall", lose_reply)

    class Pool:
        seq = 0
        submissions = 0

        async def wait(self, task):
            return await task

        async def subscribe(self, profile, stored, sink):
            self.sink = sink
            return SessionState(stored, replay_epoch="e", last_seq=0, generation=2,
                                subscribed=True, vault_cursor=True), None

        async def unsubscribe(self, *args):
            pass

        def emit(self, kind, **payload):
            self.seq += 1
            self.sink(dict(type=kind, session_id=session, replay_epoch="e", seq=self.seq,
                           execution_generation=2, admission_id="original", payload=payload))

        async def rpc(self, profile, method, params):
            assert method == "prompt.submit"
            self.submissions += 1
            self.emit("message.start")
            tool = dict(name="hejo_vault_request", tool_id="first", args=args)
            self.emit("tool.start", **tool)
            self.emit("tool.complete", **tool, is_error=False, result=issued)
            if timing in ("waiting", "broken_pipe"):
                self.emit("tool.start", name="hejo_vault_wait", tool_id="second", args=reference)
            elif timing == "omitted":
                self.emit("message.complete", status="complete", text="stopped")
            return {"admission_id": "original", "ref": {"session_id": session}}

    pool = Pool()
    runner = GatewayRunner(pool)
    runner.vault_relay = VaultRelay()
    runner.vault_requests = env.requests
    request = TurnRequest(session=SessionRef(profile="staff", hermes_session_id=session),
                          delivery_id="d", attachments=(), context_block="", text="test", voice_turn=False,
                          resumed=False)

    pending = dict(env.pending, action="approval.pending.v2") if unlock else env.pending

    async def decide(item):
        signed = (_decide if unlock else _signed)(env, item, decision)
        if state == "unknown":
            with pytest.raises(errors.ApiError) as failure:
                await env.requests.handle("login-cookie", signed)
            assert failure.value.status == 502
        else:
            await env.requests.handle("login-cookie", signed)
        with pytest.raises(errors.ApiError) as replay:
            await env.requests.handle("login-cookie", signed)
        assert replay.value.status == 400
        assert not (await env.requests.handle("login-cookie", pending))["items"]

    async def run():
        stream = runner.run_turn(request)
        item = None
        delivered = 0
        async for event in stream:
            if event.get("name") == "hejo_vault_request" and event.get("state") != "running":
                item, = (await env.requests.handle("login-cookie", pending))["items"]
                if timing == "late":
                    await decide(item)
                    pool.emit("tool.start", name="hejo_vault_wait", tool_id="second", args=reference)
            if event.get("name") != "hejo_vault_wait" or event.get("state") != "running":
                continue
            assert event.get("context") is None
            result = asyncio.create_task(asyncio.to_thread(wait, reference, session_id=session))
            if timing in ("waiting", "broken_pipe"):
                await decide(item)
            outcome = json.loads(await result)
            delivered += 1
            expected = dict(ok=state == "succeeded", state=state,
                            decision="approved" if decision == "approve" else "denied")
            if timing == "broken_pipe":
                assert outcome == {"ok": False} and failed_sends == [expected]
                if unlock:
                    audit, = (await env.requests.handle("login-cookie", pending))["results"]
                    assert (audit["id"], audit["decision"], audit["state"]) == (item["id"], expected["decision"], state)
            else:
                assert outcome == expected
            assert wait(reference, session_id=session) == '{"ok":false}'
            pool.emit("tool.complete", name="hejo_vault_wait", tool_id="second", args=reference, result=outcome)
            pool.emit("message.complete", status="complete", text="done")
        assert event["type"] == "completed" and item is not None
        if timing == "omitted":
            env.service.store.run("UPDATE deliveries SET state='done'")
            assert (await env.requests.handle("login-cookie", pending))["items"] == [item]
            await decide(item)
            assert not (hermes_home / "hejo_app/vw").exists()
        assert pool.submissions == 1 and delivered == int(timing != "omitted")

    asyncio.run(asyncio.wait_for(run(), timeout=5))
    if unlock:
        expected = {"succeeded": ["vault.sources", "vault.unlock", "vault.sources"],
                    "failed": ["vault.sources", "vault.unlock", "vault.sources"],
                    "unknown": ["vault.sources", "vault.unlock"], "not_started": []}
        assert [call.args[1] for call in env.pool.call.call_args_list] == expected[state]
    else:
        env.pool.call.assert_called_once()


def test_wait_listens_before_publishing_ready_mode(hermes_home, monkeypatch):
    base = hermes_home / "hejo_app"
    base.mkdir(mode=0o700)
    ref = "a" * 64
    address = base / "vw" / ref[:16]
    original = Path.chmod
    connected = []

    def publish(path, mode, **kwargs):
        original(path, mode, **kwargs)
        if path == address and mode == 0o600:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
                client.settimeout(1)
                client.connect(str(path))
                connected.append(True)

    monkeypatch.setattr(Path, "chmod", publish)
    assert not serve_wait(base, "staff", "session", ref, monotonic() + 3, lambda: False)
    assert connected == [True] and not address.exists()


def test_wait_cannot_replace_an_existing_socket(hermes_home):
    folder = hermes_home / "vw"
    folder.mkdir(mode=0o700)
    ref = secrets.token_hex(32)
    address = folder / ref[:16]
    with socket.socket(socket.AF_UNIX) as owner:
        owner.bind(str(address))
        assert not serve_wait(hermes_home, "staff", "session", ref, monotonic()+1, lambda: None)
        assert address.is_socket()


@pytest.mark.parametrize("change", ["ended", "revoke", "scope", "generation", "member", "removed"])
def test_settled_result_is_not_released_after_original_context_changes(env, staff, monkeypatch, change):
    captured = []
    accept = env.requests.staff_turn("staff", "worker-session", "d")
    assert accept("bitwarden", lambda: True, capture=captured.append)
    request, = captured
    active = True
    callbacks = []
    monkeypatch.setattr("hejo_app.head.vault_wait.start_wait", lambda *args: callbacks.append(args[5]))
    env.requests.wait_for_result(request, "a" * 64, lambda: active)
    read, = callbacks
    assert read() is None
    item, = asyncio.run(env.requests.handle("login-cookie", env.pending))["items"]
    asyncio.run(env.requests.handle("login-cookie", _signed(env, item)))
    assert read() == ("approved", "succeeded")
    store = env.service.store
    if change == "ended":
        store.run("UPDATE deliveries SET state='done'")
    elif change == "revoke":
        env.devices.revoke(env.device)
    elif change == "scope":
        env.scope.approval_epoch += 1
    elif change == "generation":
        active = False
    elif change == "member":
        store.run("DELETE FROM project_members WHERE profile='staff'")
    else:
        store.run("DELETE FROM vault_audit")
    assert read() is False
