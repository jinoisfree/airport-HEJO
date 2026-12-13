"""가계부 수신기의 기기 권한 수명과 실제 루프백 HTTP 경계."""

import hashlib
import json
import secrets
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


def test_legacy_key_upgrades_only_on_rotation():
    token = secrets.token_urlsafe(32)
    device = dict(id=secrets.token_hex(16), name="기존", revoked="false",
                  hash=hashlib.sha256(token.encode()).hexdigest())
    assert ingress.authenticate([device], token) == device["id"]
    assert "scheme" not in device
    new, = ingress.device_command([device], {"action": "device_rotate", "id": device["id"]})
    assert device["scheme"] == "sha256-v2"
    assert device["hash"] != hashlib.sha256(new["token"].encode()).hexdigest()
    assert ingress.authenticate([device], new["token"]) == device["id"]
    with pytest.raises(PermissionError):
        ingress.authenticate([device], token)


def test_device_binding_and_invalid_credentials():
    devices, other = [], []
    token = register(devices)["token"]
    register(other)
    assert devices[0]["scheme"] == "sha256-v2"
    for record in (other[0], dict(other[0], hash=devices[0]["hash"]),
                   dict(devices[0], scheme="unknown"), dict(devices[0], hash=None),
                   dict(devices[0], id=None), {}):
        with pytest.raises(PermissionError):
            ingress.authenticate([record], token)
    for invalid in (None, "", "한" * 43, "x" * 8192, devices[0]["hash"]):
        with pytest.raises(PermissionError):
            ingress.authenticate(devices, invalid)


@pytest.mark.parametrize("cmd", [
    None,
    {"action": "device_add", "name": "x" * 1025},
    {"action": "device_add", "name": "기기\n"},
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
    assert post(receiver, b"broken", headers={"Authorization": "Bearer " + "x" * 8192}) == (401, {})
    for data in (b"[]", b"null", b"broken", b'{"a":1}', b'{"a":"x","a":"y"}',
                 b'{"a":"\\ud800"}', b'{"text":"' + b"x" * 16384 + b'"}'):
        assert post(receiver, data) == (400, {})
    for headers in ({"Transfer-Encoding": "chunked"}, {"X-Forwarded-Proto": "http"},
                    {"Content-Type": "text/plain"}):
        assert post(receiver, b"{}", headers=headers) == (400, {})
    assert not receiver[2]


def test_failure_keeps_credentials_out_of_logs(monkeypatch, caplog, capsys):
    devices = []
    token = register(devices)["token"]
    digest = devices[0]["hash"]

    def fail(key, body):
        raise RuntimeError(key, digest)

    monkeypatch.setenv("HEJO_FINANCE_PORT", "0")
    server = ingress.start(fail)
    try:
        assert post((server.server_address, token, []), b"{}") == (500, {})
    finally:
        ingress.stop(server)
    output = caplog.text + "".join(capsys.readouterr())
    assert "finance ingestion failed" in output
    assert token not in output and digest not in output


def test_stalled_request_releases_listener(receiver, monkeypatch):
    monkeypatch.setattr(ingress, "_READ_SECONDS", 0.1)
    with socket.create_connection(receiver[0], timeout=2) as stalled:
        stalled.sendall(b"POST /ingest HTTP/1.1\r\n")
        assert stalled.recv(1) == b""
    assert post(receiver, b'{"event_id":"next"}')[0] == 200
