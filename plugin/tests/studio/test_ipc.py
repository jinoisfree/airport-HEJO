"""임시 Unix 소켓 양끝에서 운영체제 PID와 주입한 서명 정책을 대조한다."""

import os
import socket
import stat
import struct
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.dispatch import Dispatcher
from hejo_app.studio.ipc import AuditTokenPolicy, StudioListener, UnixRelay, peer, receive


@pytest.fixture
def path():
    # macOS의 짧은 sun_path 제한을 지킨다.
    with TemporaryDirectory(dir="/tmp") as directory:
        yield Path(directory) / "relay" / "studio.sock"


def signed(pid):
    return pid == os.getpid()


def gateway(pid):
    return "atlas" if signed(pid) else None


@pytest.mark.skipif(sys.platform != "darwin", reason="macOS LOCAL_PEERTOKEN")
def test_socket_audit_token(path):
    studio = Dispatcher(None, None)
    studio.dispatch = Mock(return_value={"items": []})
    verify = Mock(return_value=True)
    identify = Mock(return_value="atlas")
    listener = StudioListener(path, studio, AuditTokenPolicy(identify)).start()
    try:
        relay = UnixRelay(path, AuditTokenPolicy(verify))
        assert relay("atlas", "active", {"action": "list"}) == {"items": []}
        pid, token = verify.call_args.args
        assert pid == os.getpid() and len(token) == 32 and any(token)
        identify.assert_called_once_with(pid, token)
        verify.return_value = False
        with pytest.raises(ApiError) as exc:
            relay("atlas", "active", {"action": "list"})
        assert exc.value.status == 403
        studio.dispatch.assert_called_once()
    finally:
        listener.close()


@pytest.mark.parametrize("token", [OSError(), b"", bytes(32), b"x" * 31])
def test_missing_audit_token_rejected(monkeypatch, token):
    monkeypatch.setattr(sys, "platform", "darwin")
    sock = Mock(family=socket.AF_UNIX)
    sock.getsockopt.side_effect = [os.getpid(), struct.pack("=II", 0, os.getuid()), token]
    verify = Mock(return_value=True)
    with pytest.raises(ApiError) as exc:
        peer(sock, AuditTokenPolicy(verify))
    assert exc.value.status == 403
    sock.getsockopt.assert_called_with(0, 6, 32)
    verify.assert_not_called()


def test_separate_gateway_process(path):
    studio = Dispatcher(None, None)
    studio.dispatch = Mock(return_value={"items": []})
    # 자식이 연결하기 전에 부모가 생성한 PID를 확정한다.
    client = """
import os, sys
from hejo_app.studio.ipc import UnixRelay
assert sys.stdin.readline().strip() == 'ready'
relay = UnixRelay(sys.argv[1], lambda pid: pid == os.getppid())
assert relay('atlas', 'active', {'action': 'list'}) == {'items': []}
"""
    with subprocess.Popen([sys.executable, "-c", client, str(path)],
                          cwd=Path(__file__).resolve().parents[2], stdin=subprocess.PIPE) as child:
        policy = Mock(side_effect=lambda pid: "atlas" if pid == child.pid else None)
        listener = StudioListener(path, studio, policy)
        try:
            listener.start()
            child.communicate(b"ready\n", timeout=10)
            assert child.returncode == 0
            policy.assert_called_once_with(child.pid)
            studio.dispatch.assert_called_once_with("atlas", "active", {"action": "list"})
        finally:
            if child.poll() is None:
                child.kill()
            listener.close()


def test_local_relay(path):
    studio = Dispatcher(None, None)
    studio.dispatch = Mock(return_value={"items": []})
    policy = Mock(side_effect=gateway)
    verify = Mock(side_effect=signed)
    listener = StudioListener(path, studio, policy).start()
    args = {"action": "list"}
    try:
        assert listener.start() is listener
        assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
        relay = UnixRelay(path, verify)
        assert relay("atlas", "active", args) == {"items": []}
        policy.assert_called_once_with(os.getpid())
        verify.assert_called_once_with(os.getpid())
        with pytest.raises(ApiError) as exc:
            relay("mira", "active", args)
        assert exc.value.status == 403
        with pytest.raises(ApiError) as exc:
            UnixRelay(path, lambda pid: False)("atlas", "active", args)
        assert exc.value.status == 403
        studio.dispatch.assert_called_once_with("atlas", "active", args)
    finally:
        listener.close()
    listener.close()
    assert not path.exists()


def test_server_rejects_unverified_peer(path):
    studio = Dispatcher(None, None)
    studio.dispatch = Mock()
    with pytest.raises(ApiError) as exc:
        StudioListener(path, studio, None).start()
    assert exc.value.status == 403
    assert not path.exists()
    listener = StudioListener(path, studio, lambda pid: None).start()
    try:
        with socket.socket(socket.AF_UNIX) as client:
            client.connect(str(path))
            assert receive(client)["status"] == 403
        studio.dispatch.assert_not_called()
    finally:
        listener.close()


def test_path_ownership(path):
    path.parent.mkdir(mode=0o700)
    path.parent.chmod(0o755)
    listener = StudioListener(path, Dispatcher(None, None), gateway)
    with pytest.raises(ApiError) as exc:
        listener.start()
    assert exc.value.status == 403
    path.parent.chmod(0o700)
    path.write_text("existing")
    with pytest.raises(OSError):
        listener.start()
    assert path.read_text() == "existing"
    path.unlink()
    listener.start()
    try:
        path.unlink()
        path.write_text("replacement")
    finally:
        listener.close()
    assert path.read_text() == "replacement"
