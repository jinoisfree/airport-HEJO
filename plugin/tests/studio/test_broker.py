"""macOS에서 실제 서명과 소켓으로 소비 경로를 검사한다. 신뢰 기준은 시험 프로세스에 한정한다."""
import os
import re
import socket
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.bridge import StudioBridge
from hejo_app.studio.broker import ConsentBroker
from hejo_app.studio.identity import _matches, pinned_peer
from hejo_app.studio.ipc import peer


@pytest.fixture
def signed_process():
    if sys.platform != "darwin":
        pytest.skip("macOS Security.framework 필요")
    result = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", os.path.realpath(sys.executable)],
                            capture_output=True, text=True, check=True)
    digest = re.search(r"(?m)^CDHash=([a-f0-9]{40})$", result.stderr)[1]
    with TemporaryDirectory(dir="/tmp") as tmp, socket.socket(socket.AF_UNIX) as server:
        path = tmp + "/fixture.sock"
        server.bind(path)
        server.listen()
        with socket.socket(socket.AF_UNIX) as client:
            client.connect(path)
            with server.accept()[0] as sock:
                token = sock.getsockopt(0, 6, 32)
                yield Path(tmp), token, digest, sock


def test_code_and_instance_must_both_match(signed_process):
    _, token, digest, sock = signed_process
    assert not _matches(token, digest, leaf_hash="1" * 40)
    assert not _matches(token, digest, leaf_hash='x" or true')
    assert peer(sock, pinned_peer(token, digest, profile="atlas")) == "atlas"
    changed = token[:-1] + bytes([token[-1] ^ 1])
    for policy in (pinned_peer(changed, digest), pinned_peer(token, "0" * 40)):
        with pytest.raises(ApiError) as exc:
            peer(sock, policy)
        assert exc.value.status == 403


def test_signed_consumption_cannot_issue_or_execute(signed_process):
    directory, token, digest, _ = signed_process
    bridge = StudioBridge(directory, pinned_peer(token, digest), pinned_peer(token, digest, profile="atlas"))
    body = dict(service="reports", scopes=["read"], revision=0)
    with ConsentBroker(directory, token, digest) as broker:
        for action in ("approve", "invoke", "verification"):
            with pytest.raises(ApiError) as exc:
                bridge._request(action, {})
            assert exc.value.status == 503
        with pytest.raises(ApiError):
            bridge.consent("atlas", "connections", body)
        broker.consent.approve("atlas", "connections", body)
        with pytest.raises(ApiError):
            bridge.consent("atlas", "connections", dict(body, revision=1))
        assert bridge.consent("atlas", "connections", body)
        with pytest.raises(ApiError):
            bridge.consent("atlas", "connections", body)
        remaining = broker.consent.approve("atlas", "connections", body)
    assert not broker.consent.consume(remaining)
    assert not (directory / "IPC/helper.sock").exists()


def test_pinned_app_does_not_fall_back_to_helper(signed_process):
    directory, token, digest, _ = signed_process
    bridge = StudioBridge(directory, pinned_peer(token, digest), pinned_peer(token, digest, profile="atlas"),
                          consent_pin=(token, digest))
    body = dict(service="reports", scopes=["read"], revision=0)
    with ConsentBroker(directory, token, digest) as broker:
        key = broker.consent.approve("atlas", "connections", body)
        with pytest.raises(ApiError) as exc:
            bridge.consent("atlas", "connections", body)
        assert exc.value.status == 503
        assert broker.consent.consume(key)
