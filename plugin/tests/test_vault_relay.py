"""같은 실행 환경의 직접 접수와 독립 직원의 요청 의사를 구분한다."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

from harness import async_test, make_env, new_topic, send
from hejo_app import runtime
from hejo_app.head.vault_request_tool import make_handler


def test_inherited_handler_never_reaches_runtime(monkeypatch):
    import os

    relay = Mock(return_value=True)
    handler = make_handler(SimpleNamespace(profile_name="mira"), lambda: "mira", relay)
    monkeypatch.setattr(os, "getpid", Mock(return_value=os.getpid() + 1))
    assert handler({"manager": "bitwarden"}, session_id="session") == '{"ok":false}'
    relay.assert_not_called()


def test_profile_changed_during_home_lookup():
    ctx = SimpleNamespace(profile_name="mira")
    relay = Mock(return_value=True)

    def switch_profile():
        ctx.profile_name = "atlas"
        return "mira"

    home = Mock(return_value="mira")
    tool = make_handler(ctx, home, relay)
    home.side_effect = switch_profile
    assert tool({"manager": "bitwarden"}, session_id="session") == '{"ok":false}'
    relay.assert_not_called()


def test_only_validated_manager_reaches_relay():
    args = {"manager": "onepassword"}
    relay = Mock(return_value=True)
    home = Mock(return_value="mira")
    tool = make_handler(SimpleNamespace(profile_name="mira"), home, relay)
    assert tool(dict(args, action="vault.unlock"), session_id="session") == '{"ok":false}'
    relay.assert_not_called()

    def switch_manager():
        args["manager"] = "bitwarden"
        return "mira"

    home.side_effect = switch_manager
    assert tool(args, session_id="session") == '{"ok":true}'
    relay.assert_called_once_with("mira", "session", "onepassword")


def _register_test_device(home):
    import base64
    import hashlib
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from hejo_app.vault_devices import VaultDevices

    key = ec.generate_private_key(ec.SECP256R1())
    raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    device = hashlib.sha256(raw).hexdigest()
    VaultDevices(home / "hejo_app").register(base64.b64encode(raw).decode(), device)
    return key, device


def _detached_calls(home, profile, session, *, staff=False):
    import json
    import os
    import subprocess
    import sys

    employee = home / "profiles" / profile
    employee.mkdir(parents=True, exist_ok=True)
    script = Path(__file__).resolve().parents[2] / "scripts/vault/relay/detached.py"
    result = subprocess.run(
        [sys.executable, "-IB", str(script)] + (["--staff"] if staff else []),
        close_fds=True, check=True, timeout=10,
        env={"HOME": os.environ["HOME"], "HERMES_HOME": str(employee)},
        input=json.dumps(session), text=True, stdout=subprocess.PIPE,
    )
    return json.loads(result.stdout)


def test_detached_tool_needs_both_events_and_fresh_receipt(isolated_home):
    from hejo_app.head.vault_relay import VaultRelay

    relay = VaultRelay()
    first, second, rejected = _detached_calls(isolated_home, "mira", "session", staff=True)

    def collect(admission, result):
        receipt = dict(admission_id=admission, status="queued", ref={"session_id": "session"})
        turn = relay.begin("session", "epoch", 0, receipt)
        context = dict(session_id="session", replay_epoch="epoch", admission_id=admission, execution_generation=1)
        tool = dict(name="hejo_vault_request", tool_id="model", args={"manager": "bitwarden"})
        assert turn.accept(dict(context, type="message.start", seq=1, payload={})) is None
        assert turn.accept(dict(context, type="tool.start", seq=2, payload=tool)) is None
        return turn.accept(dict(context, type="tool.complete", seq=3,
                                payload=dict(tool, is_error=False, result=result)))

    assert collect("first", first) == "bitwarden"
    assert collect("again", first) is None
    assert collect("second", second) == "bitwarden"
    assert collect("bad", rejected) is None


@async_test
async def test_two_staff_decisions_are_bound_to_their_own_session(isolated_home, monkeypatch):
    import base64
    import pytest
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec
    from hejo_app import errors
    from hejo_app.vault_types import signing_data

    async with make_env(isolated_home) as env:
        key, device = _register_test_device(isolated_home)
        service = env.runtime.service
        scope = service.head.scope
        scope.assign("nova", "")
        pool = Mock()
        pool.call.return_value = {"locked": True}
        monkeypatch.setattr(service.runner, "pool", pool, raising=False)
        _, topic = await new_topic(env, members=("mira", "atlas"))
        sessions, tools = {}, {}
        for name in ("mira", "atlas"):
            scope.set_managed(name, True)
            await send(env, topic, "test", to=[name])
            await env.idle()
            sessions[name] = env.fake.calls_of("run_turn")[-1]["session"]
            tools[name] = make_handler(SimpleNamespace(profile_name=name), lambda n=name: n,
                                       runtime.dispatch_vault_request)
        args = {"manager": "bitwarden"}
        # 서버가 현재 세션을 확인해도 별도 프로세스의 호출 권한까지 입증하지 못한다.
        assert service.vault_requests._identity("mira", sessions["mira"])
        for profile in ("mira", "atlas", "mira"):
            assert _detached_calls(isolated_home, profile, sessions["mira"]) == ['{"ok":false}'] * 3
        assert await service.vault_requests.handle("login", dict(
            profile="nova", action="approval.pending", params=dict(device=device))) == {"registered": True, "items": []}
        pool.call.assert_not_called()
        for name, other in (("mira", "atlas"), ("atlas", "mira")):
            assert tools[name](args, session_id=sessions[other]) == '{"ok":false}'
            assert tools[name](args, session_id=sessions[name]) == '{"ok":true}'

        async def approval(action, **params):
            return await service.vault_requests.handle("login", dict(
                profile="nova", action="approval." + action, params=dict(device=device, **params)))

        def signed(item, decision):
            sig = key.sign(signing_data(item, decision), ec.ECDSA(hashes.SHA256()))
            return dict(id=item["id"], decision=decision, signature=base64.b64encode(sig).decode())

        cards = {item["profile"]: item for item in (await approval("pending"))["items"]}
        accept = signed(cards["mira"], "approve")
        with pytest.raises(errors.ApiError):
            await approval("decide", **dict(accept, id=cards["atlas"]["id"]))
        assert await approval("decide", **signed(cards["atlas"], "deny")) == {"decision": "deny", "locked": False}
        with pytest.raises(errors.ApiError):
            await approval("decide", **signed(cards["atlas"], "approve"))
        scope.set_managed("mira", False)
        scope.set_managed("mira", True)
        with pytest.raises(errors.ApiError):
            await approval("decide", **accept)
        pool.call.assert_not_called()
        assert tools["mira"](args, session_id=sessions["mira"]) == '{"ok":true}'
        fresh, = (await approval("pending"))["items"]
        accept = signed(fresh, "approve")
        assert await approval("decide", **accept) == {"decision": "approve", "locked": True}
        with pytest.raises(errors.ApiError):
            await approval("decide", **accept)
        pool.call.assert_called_once_with("mira", "vault.lock", {"name": "bitwarden"}, timeout=45)


@async_test
async def test_same_process_concurrent_requests(isolated_home):
    def handler(profile):
        return make_handler(SimpleNamespace(profile_name=profile), lambda: profile, runtime.dispatch_vault_request)

    tool = handler("mira")
    args = {"manager": "bitwarden"}
    assert tool(args, session_id="session") == '{"ok":false}'
    async with make_env(isolated_home) as env:
        scope = env.runtime.service.head.scope
        scope.assign("nova", "")
        for profile in ("mira", "atlas"):
            scope.set_managed(profile, True)
        _, topic = await new_topic(env, members=("mira", "atlas"))
        await send(env, topic, "test", to=["mira"])
        await env.idle()
        session = env.fake.calls_of("run_turn")[-1]["session"]
        assert tool(args, session_id=session) == '{"ok":false}'
        _register_test_device(isolated_home)
        assert handler("atlas")(args, session_id=session) == '{"ok":false}'
        with ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda _: tool(args, session_id=session), range(8)))
        assert results.count('{"ok":true}') == 1
        assert results.count('{"ok":false}') == 7
        assert tool({"manager": "onepassword"}, session_id=session) == '{"ok":true}'


@async_test
async def test_isolated_employee_receipt(isolated_home, monkeypatch):
    from hejo_app.head.vault_requests import VaultRequests

    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[2]))
    from scripts.vault.relay import worker

    async with make_env(isolated_home) as env:
        _register_test_device(isolated_home)
        service = env.runtime.service
        scope = service.head.scope
        scope.assign("nova", "")
        scope.set_managed("mira", True)
        scope.set_managed("atlas", True)
        _, topic = await new_topic(env, members=("mira", "atlas"))
        await send(env, topic, "test", to=["mira"])
        await env.idle()
        session = env.fake.calls_of("run_turn")[-1]["session"]
        args = "mira", session, "bitwarden"
        requests = service.vault_requests
        create = Mock(wraps=requests.create)
        monkeypatch.setattr(requests, "create", create)
        for wrong in (("atlas", session, "bitwarden"), ("mira", "other", "bitwarden"),
                      ("mira", session, "onepassword")):
            with worker.employee(*wrong) as channel:
                proof = worker.Receipt(requests, channel, *args)
                assert not proof.accept(requests, channel)
        with worker.employee(*args) as old, worker.employee(*args) as new:
            proof = worker.Receipt(requests, old, *args)
            assert not proof.accept(requests, new)
            assert not proof.accept(requests, old)
            proof = worker.Receipt(requests, new, *args)
            assert not proof.accept(VaultRequests(service), new)
        with worker.employee(*args) as channel, monkeypatch.context() as patch:
            # 일회용 난수 한 비트를 전송 중 변조해도 접수하지 않는다.
            original = worker.socket.socket.send

            def corrupt(sock, data):
                if sock is channel[1] and len(data) == 32:
                    data = bytes([data[0] ^ 1]) + data[1:]
                return original(sock, data)

            patch.setattr(worker.socket.socket, "send", corrupt)
            proof = worker.Receipt(requests, channel, *args)
            assert not proof.accept(requests, channel)
            assert channel[0].wait(timeout=5) == 1
        with worker.employee(*args) as channel:
            proof = worker.Receipt(requests, channel, *args)
            channel[0].terminate()
            channel[0].wait(timeout=5)
            assert not proof.accept(requests, channel)
        with worker.employee(*args) as channel, monkeypatch.context() as patch:
            clock = Mock(return_value=10)
            patch.setattr(worker, "monotonic", clock)
            proof = worker.Receipt(requests, channel, *args)
            clock.return_value = 15
            assert not proof.accept(requests, channel)
        with worker.employee(*args) as channel:
            proof = worker.Receipt(requests, channel, *args)
            scope.set_managed("mira", False)
            assert not proof.accept(requests, channel)
            scope.set_managed("mira", True)
        create.assert_not_called()
        with worker.employee(*args) as channel, monkeypatch.context() as patch:
            patch.setattr(worker, "monotonic", Mock(side_effect=[10, 11, 15]))
            proof = worker.Receipt(requests, channel, *args)
            assert not proof.accept(requests, channel)
            assert channel[0].wait(timeout=5) == 1
        create.reset_mock()
        with worker.employee(*args) as channel:
            proof = worker.Receipt(requests, channel, *args)
            with ThreadPoolExecutor(max_workers=4) as pool:
                results = list(pool.map(lambda _: proof.accept(requests, channel), range(4)))
            assert results.count(True) == 1
            create.assert_called_once()
            assert create.call_args.args == args
            assert create.call_args.kwargs["expected_identity"] == requests._identity(*args[:2])
            assert channel[0].wait(timeout=5) == 0
