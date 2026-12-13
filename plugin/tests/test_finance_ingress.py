"""가계부 수신기의 기기 권한 수명과 실제 루프백 HTTP 경계."""

import json
import socket
from http.client import HTTPConnection

import pytest

from hejo_app import finance_ingress as ingress


def register(devices):
    secret, = ingress.device_command(devices, {"action": "device_add", "name": "시험 기기"})
    assert secret["type"] == "secret"
    assert secret["token"] not in json.dumps(devices)
    return secret


def test_key_lifecycle():
    devices = []
    first, second = register(devices), register(devices)
    assert ingress.authenticate(devices, first["token"]) == first["id"]
    new, = ingress.device_command(devices, {"action": "device_rotate", "id": first["id"]})
    assert ingress.authenticate(devices, new["token"]) == first["id"]
    assert new["token"] not in json.dumps(devices)
    with pytest.raises(PermissionError):
        ingress.authenticate(devices, first["token"])
    assert ingress.device_command(devices, {"action": "device_revoke", "id": first["id"]}) == []
    with pytest.raises(PermissionError):
        ingress.authenticate(devices, new["token"])
    with pytest.raises(ValueError):
        ingress.device_command(devices, {"action": "device_rotate", "id": first["id"]})
    assert ingress.authenticate(devices, second["token"]) == second["id"]


@pytest.mark.parametrize("cmd", [
    {"action": "device_add", "name": " "},
    {"action": "device_add", "name": 1},
    {"action": "device_rotate"},
    {"action": "device_revoke", "id": "missing"},
    {"action": "other"},
])
def test_invalid_command(cmd):
    devices = []
    with pytest.raises(ValueError):
        ingress.device_command(devices, cmd)
    assert not devices


def test_disabled_by_default(monkeypatch):
    monkeypatch.delenv("HEJO_FINANCE_PORT", raising=False)
    assert ingress.start(dict) is None
    ingress.stop(None)
    monkeypatch.setenv("HEJO_FINANCE_PORT", "65536")
    with pytest.raises(ValueError):
        ingress.start(dict)


@pytest.fixture
def receiver(monkeypatch):
    devices = []
    secret = register(devices)
    calls = []

    def accept(token, body):
        ingress.authenticate(devices, token)
        calls.append(body)
        if body.get("event_id") == "conflict":
            raise FileExistsError
        if not body.get("event_id"):
            raise ValueError
        return {"id": "item", "status": "review", "text": "private"}

    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    server = ingress.start(accept)
    try:
        assert server.server_address[0] == "127.0.0.1"
        yield server.server_address, secret["token"], calls
    finally:
        ingress.stop(server)
        assert server.fileno() == -1


def post(receiver, data, *, path="/ingest", headers=None):
    address, token, _ = receiver
    conn = HTTPConnection(*address, timeout=2)
    try:
        conn.request("POST", path, data, {
            "Content-Type": "application/json", "Authorization": f"Bearer {token}", **(headers or {}),
        })
        response = conn.getresponse()
        assert response.getheader("Cache-Control") == "no-store"
        return response.status, json.loads(response.read())
    finally:
        conn.close()


def test_ingest(receiver, capsys):
    data = {"event_id": "demo", "text": "가상 알림"}
    assert post(receiver, json.dumps(data)) == (200, {"id": "item", "status": "review"})
    assert receiver[2] == [data]
    assert post(receiver, b'{"event_id":"conflict"}') == (409, {})
    assert post(receiver, b"{}") == (400, {})
    assert post(receiver, b"{}", headers={"Authorization": "Bearer invalid"}) == (401, {})
    assert post(receiver, b"{}", path="/ingest?private") == (404, {})
    assert not capsys.readouterr().err


def test_rejected_before_callback(receiver):
    for data in (b"[]", b"null", b"broken", b'{"a":1}', b'{"a":"x","a":"y"}',
                 b'{"a":"\\ud800"}', b'{"text":"' + b"x" * 16384 + b'"}'):
        assert post(receiver, data) == (400, {})
    for headers in ({"Transfer-Encoding": "chunked"}, {"X-Forwarded-Proto": "http"},
                    {"Content-Type": "text/plain"}):
        assert post(receiver, b"{}", headers=headers) == (400, {})
    assert not receiver[2]


def test_stalled_request_releases_listener(receiver, monkeypatch):
    monkeypatch.setattr(ingress, "_READ_SECONDS", 0.1)
    with socket.create_connection(receiver[0], timeout=2) as stalled:
        stalled.sendall(b"POST /ingest HTTP/1.1\r\n")
        assert stalled.recv(1) == b""
    assert post(receiver, b'{"event_id":"next"}')[0] == 200
