"""직원 프로세스는 공개 문맥에서 요청 번호만 만들고 접수 여부를 판정하지 않는다."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from hejo_app.head.vault_request_tool import register_staff
from hejo_app.head import vault_request_tool


@pytest.fixture
def staff(isolated_home, monkeypatch):
    home = isolated_home / "profiles" / "mira"
    home.mkdir(parents=True)
    constants = SimpleNamespace(
        PROFILE_ID_RE=re.compile(r"mira|atlas"),
        get_default_hermes_root=Mock(return_value=isolated_home),
        get_process_hermes_home=Mock(return_value=home),
        get_hermes_home=Mock(return_value=home),
    )
    monkeypatch.setitem(sys.modules, "hermes_constants", constants)
    return SimpleNamespace(profile_name="mira", register_tool=Mock()), constants


def test_standalone_staff_process_only_issues_pending_requests(staff):
    _, constants = staff
    home = constants.get_process_hermes_home()
    script = Path(__file__).resolve().parents[2] / "scripts/vault/relay/detached.py"
    result = subprocess.run(
        [sys.executable, "-IB", str(script), "--staff"], check=True, timeout=10,
        env={"HOME": os.environ["HOME"], "HERMES_HOME": str(home)},
        input=json.dumps("session"), text=True, stdout=subprocess.PIPE,
    )
    first, second, forged = json.loads(result.stdout)
    assert forged == '{"ok":false}'
    for raw in (first, second):
        value = json.loads(raw)
        assert set(value) == {"ok", "request"} and value["ok"] is False
        assert re.fullmatch("[0-9a-f]{64}", value["request"])
    assert first != second
    assert not list(home.iterdir())


def test_staff_registration_requires_a_named_profile_home(staff, isolated_home):
    ctx, constants = staff
    ctx.profile_name = "atlas"
    register_staff(ctx)
    ctx.profile_name = "default"
    constants.get_process_hermes_home.return_value = isolated_home
    register_staff(ctx)
    ctx.profile_name = "atlas"
    alias = isolated_home / "profiles" / "atlas"
    alias.symlink_to(alias.parent / "mira")
    constants.get_process_hermes_home.return_value = alias
    register_staff(ctx)
    constants.get_process_hermes_home.side_effect = RuntimeError()
    register_staff(ctx)
    ctx.register_tool.assert_not_called()


def test_shared_gateway_requires_live_profile_scope(staff, isolated_home):
    ctx, constants = staff
    constants.get_process_hermes_home.return_value = isolated_home
    register_staff(ctx)
    handler = ctx.register_tool.call_args.kwargs["handler"]
    assert "request" in json.loads(handler({"manager": "bitwarden"}, session_id="active"))
    constants.get_hermes_home.return_value = isolated_home
    assert handler({"manager": "bitwarden"}, session_id="active") == '{"ok":false}'


def test_staff_guidance_limits_unlock_and_resumption(staff):
    ctx, _ = staff
    register_staff(ctx)
    descriptions = {call.kwargs["name"]: call.kwargs["schema"]["description"]
                    for call in ctx.register_tool.call_args_list}
    request = descriptions["hejo_vault_request"]
    assert "browser_vault" in request and "action=list" in request
    assert "locked[].backend" in request and "업무에 필요한 관리자만" in request
    assert "잠금을 추정하지" in request and "비밀번호를 입력하거나 요청하지" in request
    assert "ok=false여도 request가 있으면 같은 턴" in request
    assert "hejo_vault_wait를 한 번만" in request
    wait = descriptions["hejo_vault_wait"]
    assert "decision=approved" in wait and "state=succeeded" in wait and "ok=true" in wait
    assert "해당 업무만" in wait and "다른 동작" in wait
    assert "결과 불명" in wait and "재시도하지" in wait


def test_staff_rejects_invalid_session_or_manager(staff):
    ctx, _ = staff
    register_staff(ctx)
    wait, request = (call.kwargs for call in ctx.register_tool.call_args_list)
    assert wait["name"] == "hejo_vault_wait"
    assert wait["toolset"] == "hejo_vault_request"
    assert wait["schema"]["parameters"]["required"] == ["request"]
    assert wait["schema"]["parameters"]["additionalProperties"] is False
    assert "hejo_vault_wait" in request["schema"]["description"]
    tool = ctx.register_tool.call_args.kwargs
    assert tool["name"] == tool["toolset"] == "hejo_vault_request"
    params = tool["schema"]["parameters"]
    assert params["required"] == ["manager"]
    assert set(params["properties"]) == {"manager", "action", "operation"}
    assert params["properties"]["action"]["enum"] == ["vault.unlock", "payment.use"]
    assert params["properties"]["operation"]["enum"] == ["execute", "fill"]
    assert params["additionalProperties"] is False
    handler = tool["handler"]
    args = {"manager": "onepassword"}
    assert json.loads(handler(args, session_id="session"))["request"]
    unlock = dict(args, action="vault.unlock")
    assert re.fullmatch("[0-9a-f]{64}", json.loads(handler(unlock, session_id="session"))["request"])
    for extra in (dict(password="marker"), dict(action="lock"), dict(action="payment.use")):
        assert handler(dict(unlock, **extra), session_id="session") == '{"ok":false}'
    # 결제는 정확한 키 집합만 받는다. 거래 값 인자나 잘못된 동작은 번호를 만들지 않는다.
    for operation in ("execute", "fill"):
        payment = dict(args, action="payment.use", operation=operation)
        assert re.fullmatch("[0-9a-f]{64}", json.loads(handler(payment, session_id="session"))["request"])
        for extra in (dict(amountMinor="1000"), dict(origin="https://example.com")):
            assert handler(dict(payment, **extra), session_id="session") == '{"ok":false}'
    for bad in (dict(action="payment.use"), dict(action="payment.use", operation="submit"),
                dict(action="vault.unlock", operation="execute")):
        assert handler(dict(args, **bad), session_id="session") == '{"ok":false}'
    assert handler(args) == '{"ok":false}'
    for session in (None, 1, "", " ", " session", "s\nession"):
        assert handler(args, session_id=session) == '{"ok":false}'
    for invalid in (None, {}, {"manager": []}, {"manager": "other"}, dict(args, session_id="session")):
        assert handler(invalid, session_id="session") == '{"ok":false}'


def test_staff_rechecks_process_profile_and_home(staff, isolated_home, monkeypatch):
    ctx, constants = staff
    register_staff(ctx)
    handler = ctx.register_tool.call_args.kwargs["handler"]
    args = {"manager": "bitwarden"}
    ctx.profile_name = "atlas"
    assert handler(args, session_id="session") == '{"ok":false}'
    ctx.profile_name = "mira"
    other = isolated_home / "other"
    home = other / "profiles" / "mira"
    home.mkdir(parents=True)
    constants.get_default_hermes_root.return_value = other
    constants.get_process_hermes_home.return_value = home
    assert handler(args, session_id="session") == '{"ok":false}'
    constants.get_default_hermes_root.return_value = isolated_home
    constants.get_process_hermes_home.return_value = isolated_home / "profiles" / "mira"
    monkeypatch.setattr(os, "getpid", Mock(return_value=os.getpid() + 1))
    assert handler(args, session_id="session") == '{"ok":false}'


@pytest.fixture
def channel(staff, monkeypatch):
    ctx, constants = staff
    # macOS 소켓 경로는 104바이트 미만이어야 한다.
    with tempfile.TemporaryDirectory(dir="/tmp") as directory:
        root = Path(directory).resolve()
        home = root / "profiles" / "mira"
        home.mkdir(parents=True)
        monkeypatch.setenv("HERMES_HOME", str(home))
        constants.get_default_hermes_root.return_value = root
        constants.get_hermes_home.return_value = constants.get_process_hermes_home.return_value = home
        register_staff(ctx)
        wait, issue = (call.kwargs["handler"] for call in ctx.register_tool.call_args_list)
        reference = json.loads(issue({"manager": "bitwarden"}, session_id="session"))["request"]
        path = root / "hejo_app" / "vw" / reference[:16]
        path.parent.mkdir(mode=0o700, parents=True)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
            listener.bind(str(path))
            path.chmod(0o600)
            listener.listen()
            listener.settimeout(2)
            yield wait, {"request": reference}, listener, path


@pytest.mark.parametrize("raw, expected", [
    (b'{"ok":true,"decision":"approved","state":"succeeded"}', True),
    (b'{"ok":false,"decision":"denied","state":"not_started"}', True),
    (b'{"ok":false,"decision":"approved","state":"unknown"}', True),
    (b'{"ok":false,"decision":"approved","state":"failed"}', True),
    (b'{"ok":true,"decision":"approved","state":"failed"}', False),
    (b'{"ok":1,"decision":"approved","state":"succeeded"}', False),
    (b'{"ok":true,"decision":"approved","state":"succeeded","extra":1}', False),
    (b'{"ok":false,"ok":true,"decision":"approved","state":"succeeded"}', False),
    (b'{"ok":true,"decision":"approved","state":"succeeded"}'.ljust(129), False),
    (b'', False),
])
def test_wait_sends_one_proof_and_limits_the_reply(channel, raw, expected):
    wait, args, listener, _ = channel
    with ThreadPoolExecutor(max_workers=1) as pool:
        future = pool.submit(wait, args, session_id="session")
        with listener.accept()[0] as peer:
            peer.settimeout(2)
            with peer.makefile("rb") as reader:
                seed = reader.read(33)
            assert len(seed) == 32
            assert hashlib.sha256(b'["mira","session"]' + seed).hexdigest() == args["request"]
            peer.sendall(raw)
        assert json.loads(future.result(timeout=2)) == (json.loads(raw) if expected else {"ok": False})
    assert wait(args, session_id="session") == '{"ok":false}'


def test_wait_keeps_proof_for_original_registration_only(channel, staff, monkeypatch):
    wait, args, listener, path = channel
    ctx, constants = staff
    for invalid in (None, {}, {"request": []}, dict(args, extra=1), {"request": "b" * 64}):
        assert wait(invalid, session_id="session") == '{"ok":false}'
    assert wait(args, session_id="another") == '{"ok":false}'
    with monkeypatch.context() as patch:
        patch.setattr(os, "getpid", Mock(return_value=os.getpid() + 1))
        assert wait(args, session_id="session") == '{"ok":false}'
    with monkeypatch.context() as patch:
        patch.setattr(constants.get_hermes_home, "return_value", path.parent)
        assert wait(args, session_id="session") == '{"ok":false}'
    ctx.profile_name = "atlas"
    assert wait(args, session_id="session") == '{"ok":false}'
    ctx.profile_name = "mira"
    register_staff(ctx)
    new_wait = ctx.register_tool.call_args_list[-2].kwargs["handler"]
    assert new_wait(args, session_id="session") == '{"ok":false}'
    with ThreadPoolExecutor(max_workers=1) as pool:
        future = pool.submit(wait, args, session_id="session")
        with listener.accept()[0] as peer:
            assert wait(args, session_id="session") == '{"ok":false}'
            peer.recv(32)
            peer.sendall(b'{"ok":true,"decision":"approved","state":"succeeded"}')
        assert json.loads(future.result(timeout=2))["ok"] is True


@pytest.mark.parametrize("node", ["app", "directory", "socket", "link"])
def test_wait_rejects_unsafe_socket_before_connect(channel, node):
    wait, args, listener, path = channel
    if node == "link":
        path.symlink_to(path.rename(path.with_name("other")))
    else:
        {"app": path.parent.parent, "directory": path.parent, "socket": path}[node].chmod(0o770)
    assert wait(args, session_id="session") == '{"ok":false}'
    listener.setblocking(False)
    with pytest.raises(BlockingIOError):
        listener.accept()


def test_wait_discards_reply_after_profile_change(channel, staff):
    wait, args, listener, _ = channel
    ctx, _ = staff
    with ThreadPoolExecutor(max_workers=1) as pool:
        future = pool.submit(wait, args, session_id="session")
        with listener.accept()[0] as peer:
            peer.settimeout(2)
            assert peer.recv(32)
            ctx.profile_name = "atlas"
            peer.sendall(b'{"ok":true,"decision":"approved","state":"succeeded"}')
        assert future.result(timeout=2) == '{"ok":false}'


def test_staff_caps_pending_requests(staff):
    ctx, _ = staff
    register_staff(ctx)
    issue = ctx.register_tool.call_args.kwargs["handler"]
    for _ in range(128):
        assert "request" in json.loads(issue({"manager": "bitwarden"}, session_id="session"))
    assert issue({"manager": "bitwarden"}, session_id="session") == '{"ok":false}'


@pytest.mark.parametrize("cause", ["unaccepted", "capacity"])
def test_missing_listener_consumes_proof_without_waiting_for_decision(channel, monkeypatch, cause):
    from hejo_app.head import vault_wait

    wait, args, listener, path = channel
    listener.close()
    path.unlink()
    if cause == "capacity":
        limit = Mock()
        limit.acquire.return_value = False
        monkeypatch.setattr(vault_wait, "_LIMIT", limit)
        read = Mock()
        vault_wait.start_wait(path.parent.parent, "mira", "session", args["request"],
                              time.monotonic() + 60, read)
        limit.acquire.assert_called_once_with(blocking=False)
        read.assert_not_called()
        assert not path.exists()
    start = time.monotonic()
    now = [start]
    clock = SimpleNamespace(monotonic=lambda: now[0], sleep=lambda delta: now.__setitem__(0, now[0] + delta))
    monkeypatch.setattr(vault_request_tool, "time", clock)
    assert wait(args, session_id="session") == '{"ok":false}'
    assert now[0] - start == pytest.approx(3)
    assert wait(args, session_id="session") == '{"ok":false}'
    assert now[0] - start == pytest.approx(3)


def test_connected_worker_can_receive_decision_after_setup_window(channel):
    wait, args, listener, _ = channel
    with ThreadPoolExecutor(max_workers=1) as pool:
        result = pool.submit(wait, args, session_id="session")
        with listener.accept()[0] as peer:
            peer.settimeout(2)
            with peer.makefile("rb") as reader:
                assert len(reader.read()) == 32
            time.sleep(vault_request_tool._CONNECT_SECONDS + 0.2)
            peer.sendall(b'{"ok":true,"decision":"approved","state":"succeeded"}')
        assert json.loads(result.result(timeout=2)) == dict(ok=True, decision="approved", state="succeeded")


def test_setup_never_extends_original_deadline(monkeypatch):
    now = [10.0]
    clock = SimpleNamespace(monotonic=lambda: now[0], sleep=lambda delta: now.__setitem__(0, now[0] + delta))
    monkeypatch.setattr(vault_request_tool, "time", clock)
    monkeypatch.setattr(vault_request_tool, "_endpoint_ready", lambda path, deadline: False)
    with pytest.raises(TimeoutError):
        vault_request_tool._wait(Path("/tmp"), "a" * 64, 10.125, bytes(32), lambda: True)
    assert now[0] == 10.125


def test_wait_uses_request_deadline(staff, monkeypatch):
    ctx, _ = staff
    monkeypatch.setattr(vault_request_tool, "WAIT_SECONDS", 0.02)
    register_staff(ctx)
    wait, issue = (call.kwargs["handler"] for call in ctx.register_tool.call_args_list)
    args = json.loads(issue({"manager": "bitwarden"}, session_id="session"))
    time.sleep(0.04)
    monkeypatch.setattr(vault_request_tool, "_wait", Mock())
    assert wait({"request": args["request"]}, session_id="session") == '{"ok":false}'
    vault_request_tool._wait.assert_not_called()
