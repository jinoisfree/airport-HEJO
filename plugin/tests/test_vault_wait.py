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
from hejo_app.head.vault_relay import VaultRelay
from hejo_app.head.vault_request_tool import register_staff
from hejo_app.head.vault_wait import serve_wait
from test_vault_requests import env, staff, _signed
from test_vault_resume import _decide


@pytest.fixture
def hermes_home(monkeypatch):
    # macOS의 소켓 주소 길이 제한 안에서 별도 DB·직원 홈을 사용한다.
    with TemporaryDirectory(dir="/tmp") as directory:
        root = Path(directory).resolve()
        monkeypatch.setenv("HERMES_HOME", str(root))
        yield root


@pytest.mark.parametrize("unlock,decision,state", [
    (False, "approve", "succeeded"),
    (True, "approve", "succeeded"),
    (True, "approve", "failed"),
    (True, "approve", "unknown"),
    (True, "deny", "not_started"),
])
def test_worker_gets_one_result_within_the_original_turn(
        env, staff, hermes_home, monkeypatch, unlock, decision, state):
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

    class Pool:
        seq = 0
        submissions = 0

        async def wait(self, task):
            return await task

        async def subscribe(self, profile, stored, sink):
            self.sink = sink
            return SimpleNamespace(effective_id=stored, replay_epoch="e", last_seq=0, generation=2,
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
            self.emit("tool.start", name="hejo_vault_wait", tool_id="second", args=reference)
            return {"admission_id": "original", "ref": {"session_id": session}}

    pool = Pool()
    runner = GatewayRunner(pool)
    runner.vault_relay = VaultRelay()
    runner.vault_requests = env.requests
    request = SimpleNamespace(session=SimpleNamespace(profile="staff", hermes_session_id=session),
                              delivery_id="d", attachments=(), context_block="", text="test")

    async def run():
        stream = runner.run_turn(request)
        async for event in stream:
            if event.get("name") != "hejo_vault_wait" or event.get("state") != "running":
                continue
            assert event.get("context") is None
            pending = dict(env.pending, action="approval.pending.v2") if unlock else env.pending
            item, = (await env.requests.handle("login-cookie", pending))["items"]
            signed = (_decide if unlock else _signed)(env, item, decision)
            result = asyncio.create_task(asyncio.to_thread(wait, reference, session_id=session))
            if state == "unknown":
                with pytest.raises(errors.ApiError) as failure:
                    await env.requests.handle("login-cookie", signed)
                assert failure.value.status == 502
            else:
                await env.requests.handle("login-cookie", signed)
            outcome = json.loads(await result)
            assert outcome == dict(ok=state == "succeeded", state=state,
                                   decision="approved" if decision == "approve" else "denied")
            with pytest.raises(errors.ApiError) as replay:
                await env.requests.handle("login-cookie", signed)
            assert replay.value.status == 400
            assert wait(reference, session_id=session) == '{"ok":false}'
            pool.emit("tool.complete", name="hejo_vault_wait", tool_id="second", args=reference, result=outcome)
            pool.emit("message.complete", status="complete", text="done")
        assert event["type"] == "completed" and pool.submissions == 1

    asyncio.run(asyncio.wait_for(run(), timeout=5))
    if unlock:
        expected = {"succeeded": ["vault.sources", "vault.unlock", "vault.sources"],
                    "failed": ["vault.sources", "vault.unlock", "vault.sources"],
                    "unknown": ["vault.sources", "vault.unlock"], "not_started": []}
        assert [call.args[1] for call in env.pool.call.call_args_list] == expected[state]
    else:
        env.pool.call.assert_called_once()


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
    monkeypatch.setattr("hejo_app.head.vault_wait.start_wait", lambda *args: callbacks.append(args[-1]))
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
