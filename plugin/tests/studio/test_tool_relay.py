"""임시 도구 소켓에서 신뢰 철회와 프레임 경계를 시험한다."""

import hashlib
import json
import socket
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio import tool_relay


@pytest.fixture
def relay(monkeypatch):
    # macOS의 짧은 소켓 경로 한도 안에서 독립적인 임시 디렉터리를 쓴다.
    with TemporaryDirectory(dir="/tmp") as root, socket.socket(socket.AF_UNIX) as server:
        directory = Path(root)
        endpoint = directory / "IPC" / "tool.sock"
        endpoint.parent.mkdir(mode=0o700)
        server.bind(str(endpoint))
        endpoint.chmod(0o600)
        server.listen()
        server.settimeout(2)
        monkeypatch.setattr(tool_relay, "peer", Mock(return_value=True))
        trust = Mock(return_value=True)
        packages = tool_relay.tool_packages(directory, (b"x" * 32, "a" * 40), trust)
        record = dict(kind="tool", version="1.0.0", service="", scopes=[], dependencies=[],
                      commit="a" * 40, sha256=hashlib.sha256(b'{"demo":"eA=="}').hexdigest())

        check_access = Mock(return_value=record)

        def invoke():
            return packages.run_verified(record, {"demo": b"x"}, dict(action="invoke", input="입력"),
                                         check_access)

        yield server, invoke, trust, endpoint, check_access
        server.setblocking(False)
        with pytest.raises(BlockingIOError):
            server.accept()  # 거부 뒤 재연결하지 않는다.


@pytest.mark.parametrize("target", ["root", "ipc", "socket", "trust"])
def test_refuse_before_connect(relay, target):
    server, invoke, trust, path, _ = relay
    if target == "trust":
        trust.return_value = 1
    else:
        {"root": path.parent.parent, "ipc": path.parent, "socket": path}[target].chmod(0o750)
    with pytest.raises(ApiError) as error:
        invoke()
    assert error.value.status == 403


@pytest.mark.parametrize("failure", ["peer", "ready", "revoked", "changed_peer", "grant_revoked"])
def test_refuse_before_send(relay, failure):
    server, invoke, trust, _, check_access = relay
    if failure == "peer":
        tool_relay.peer.return_value = False
    elif failure == "changed_peer":
        tool_relay.peer.side_effect = [True, False]
    elif failure == "revoked":
        trust.side_effect = [True, True, False]
    with ThreadPoolExecutor(1) as pool:
        future = pool.submit(invoke)
        with server.accept()[0] as conn:
            conn.settimeout(2)
            if failure == "grant_revoked":
                check_access.return_value = None
            if failure != "peer":
                conn.sendall(b"HEJOTO00" if failure == "ready" else b"HEJOTO01")
            assert conn.recv(1) == b""
        with pytest.raises(ApiError) as error:
            future.result()
        assert error.value.status == 403


@pytest.mark.parametrize("case", ["ok", "revoked", "changed_peer", "oversize", "truncated", "expired"])
def test_exchange(relay, case, monkeypatch):
    server, invoke, trust, endpoint, _ = relay
    now = Mock(return_value=0)
    monkeypatch.setattr(tool_relay, "monotonic", now)
    if case == "expired":
        def expire():
            now.return_value = 104
            return True

    with ThreadPoolExecutor(1) as pool:
        future = pool.submit(invoke)
        with server.accept()[0] as conn, conn.makefile("rb") as stream:
            conn.settimeout(2)
            conn.sendall(b"HEJOTO01")
            data = stream.read(int.from_bytes(stream.read(4), "big"))
            request = json.loads(data)
            assert request["input"] == "입력" and request["files"] == {"demo": "eA=="}
            assert data == json.dumps(request, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()
            reply = json.dumps(dict(id=request["id"], commit=request["commit"], sha256=request["sha256"],
                                    writersStopped=True, exitCode=0, output="done",
                                    outputSHA256=hashlib.sha256(b"done").hexdigest())).encode()
            if case == "ok":
                endpoint.unlink()
            elif case == "revoked":
                trust.return_value = False
            elif case == "changed_peer":
                tool_relay.peer.return_value = False
            elif case == "expired":
                trust.side_effect = expire
            if case == "oversize":
                conn.sendall((512 * 1024 + 1).to_bytes(4, "big"))
            else:
                conn.sendall(len(reply).to_bytes(4, "big") + (reply[:-1] if case == "truncated" else reply))
                if case == "truncated":
                    conn.shutdown(socket.SHUT_WR)
            if case == "ok":
                assert future.result(timeout=2) == dict(version="1.0.0", output="done")
                assert stream.read() == b"\x01"
            else:
                with pytest.raises(ApiError) as error:
                    future.result(timeout=2)
                assert error.value.status == (403 if case in ("revoked", "changed_peer") else 503)
                assert stream.read() == b""
