"""RFC 6455 최소 클라이언트 단위 시험(소켓 쌍, 네트워크 없음)."""

from __future__ import annotations

import socket
import struct
import threading

import pytest

from hejo_app.studio.paseo.ws import (
    OP_PING, OP_PONG, OP_TEXT, WebSocket, WebSocketClosed, WebSocketError, encode_frame, mask_payload,
    parse_endpoint,
)
from paseo_fake_daemon import FakeDaemon, server_frame


def _pair(max_message: int = 1 << 20):
    a, b = socket.socketpair()
    return WebSocket(a, max_message=max_message, timeout=2.0), b


def _read_client_frame(sock: socket.socket):
    def exact(n):
        out = b""
        while len(out) < n:
            chunk = sock.recv(n - len(out))
            assert chunk
            out += chunk
        return out
    b0, b1 = exact(2)
    assert b1 & 0x80, "client frames must be masked"
    n = b1 & 0x7F
    if n == 126:
        (n,) = struct.unpack("!H", exact(2))
    elif n == 127:
        (n,) = struct.unpack("!Q", exact(8))
    key = exact(4)
    return b0 & 0x0F, mask_payload(key, exact(n))


def test_mask_rfc_example():
    # RFC 6455 5.7: "Hello" with mask 37 fa 21 3d
    assert mask_payload(bytes.fromhex("37fa213d"), b"Hello") == bytes.fromhex("7f9f4d5158")
    assert encode_frame(OP_TEXT, b"Hello", key=bytes.fromhex("37fa213d")) == bytes.fromhex("818537fa213d7f9f4d5158")
    data = bytes(range(256)) * 3
    key = b"\x01\x02\x03\x04"
    assert mask_payload(key, mask_payload(key, data)) == data


def test_length_encodings():
    assert encode_frame(OP_TEXT, b"a" * 125, mask=False)[1] == 125
    f = encode_frame(OP_TEXT, b"a" * 126, mask=False)
    assert f[1] == 126 and struct.unpack("!H", f[2:4])[0] == 126
    f = encode_frame(OP_TEXT, b"a" * 70000, mask=False)
    assert f[1] == 127 and struct.unpack("!Q", f[2:10])[0] == 70000


def test_client_sends_masked_text():
    ws, peer = _pair()
    ws.send_text("안녕")
    op, payload = _read_client_frame(peer)
    assert op == OP_TEXT and payload.decode() == "안녕"


def test_fragmented_message_with_interleaved_ping():
    ws, peer = _pair()
    peer.sendall(server_frame(0x1, b'{"a":', fin=False) + server_frame(0x9, b"hb")
                 + server_frame(0x0, b'1', fin=False) + server_frame(0x0, b"}", fin=True))
    assert ws.recv() == '{"a":1}'
    op, payload = _read_client_frame(peer)
    assert (op, payload) == (OP_PONG, b"hb")


def test_binary_and_pong_ignored():
    ws, peer = _pair()
    peer.sendall(server_frame(0xA, b"") + server_frame(0x2, b"\x00\x01"))
    assert ws.recv() == b"\x00\x01"


def test_ping_sent():
    ws, peer = _pair()
    ws.ping(b"x")
    assert _read_client_frame(peer) == (OP_PING, b"x")


def test_close_frame_echoed():
    ws, peer = _pair()
    peer.sendall(server_frame(0x8, struct.pack("!H", 4401) + b"Incorrect password"))
    with pytest.raises(WebSocketClosed) as exc:
        ws.recv()
    assert exc.value.code == 4401 and exc.value.reason == "Incorrect password"
    op, payload = _read_client_frame(peer)
    assert op == 0x8 and struct.unpack("!H", payload[:2])[0] == 4401
    assert ws.closed


def test_oversize_refused():
    ws, peer = _pair(max_message=64)
    peer.sendall(server_frame(0x1, b"x" * 65))
    with pytest.raises(WebSocketError):
        ws.recv()
    ws, peer = _pair(max_message=64)
    peer.sendall(server_frame(0x1, b"x" * 40, fin=False) + server_frame(0x0, b"y" * 40))
    with pytest.raises(WebSocketError):
        ws.recv()
    ws, _ = _pair(max_message=8)
    with pytest.raises(WebSocketError):
        ws.send_text("x" * 9)


@pytest.mark.parametrize("raw", [
    bytes([0x81, 0x85]) + b"\x00\x00\x00\x00hello",   # 서버가 마스크함
    bytes([0xC1, 0x01]) + b"x",                       # RSV1(압축) 비트
    bytes([0x09 & 0x0F, 0x00]),                        # FIN 없는 제어 프레임
    bytes([0x80, 0x01]) + b"x",                        # 시작 없는 연속 프레임
    bytes([0x83, 0x00]),                               # 모르는 opcode
])
def test_protocol_violations(raw):
    ws, peer = _pair()
    peer.sendall(raw)
    with pytest.raises(WebSocketError):
        ws.recv()


def test_invalid_utf8_refused():
    ws, peer = _pair()
    peer.sendall(server_frame(0x1, b"\xff\xfe"))
    with pytest.raises(WebSocketError):
        ws.recv()


def test_recv_timeout():
    ws, _peer = _pair()
    with pytest.raises(TimeoutError):
        ws.recv(0.2)
    assert ws.closed


def test_peer_disconnect():
    ws, peer = _pair()
    peer.close()
    with pytest.raises(WebSocketClosed):
        ws.recv()


@pytest.mark.parametrize("value,expected", [
    ("127.0.0.1:6000", ("tcp", "127.0.0.1", 6000)),
    ("localhost:6000", ("tcp", "127.0.0.1", 6000)),
    ("[::1]:6000", ("tcp", "::1", 6000)),
    ("ws://127.0.0.1:6000/ws", ("tcp", "127.0.0.1", 6000)),
    ("tcp://127.0.0.2:6000", ("tcp", "127.0.0.2", 6000)),
])
def test_endpoint_loopback(value, expected):
    ep = parse_endpoint(value)
    assert (ep.kind, ep.host, ep.port) == expected


def test_endpoint_unix():
    assert parse_endpoint("unix:///tmp/x.sock").path == "/tmp/x.sock"
    assert parse_endpoint("/tmp/x.sock").kind == "unix"


@pytest.mark.parametrize("value", [
    "203.0.113.5:6000", "0.0.0.0:6000", "example.com:6000", "wss://127.0.0.1:6000", "ws://example.com:6000",
    "127.0.0.1", "127.0.0.1:0", "127.0.0.1:99999", "ws://user:pw@127.0.0.1:6000", "unix://relative", "",
])
def test_endpoint_refused(value):
    with pytest.raises(WebSocketError):
        parse_endpoint(value)


def test_handshake_against_fake_daemon():
    d = FakeDaemon("t")
    try:
        ws = WebSocket.connect(d.endpoint, timeout=2.0)
        ws.close()
    finally:
        d.stop()


def _one_shot_server(response: bytes):
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)

    def run():
        c, _ = srv.accept()
        c.recv(4096)
        c.sendall(response)
        c.close()
        srv.close()
    threading.Thread(target=run, daemon=True).start()
    return srv.getsockname()[1]


@pytest.mark.parametrize("response", [
    b"HTTP/1.1 403 Forbidden\r\n\r\n",
    b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: bad\r\n\r\n",
])
def test_handshake_refused(response):
    port = _one_shot_server(response)
    with pytest.raises(WebSocketError):
        WebSocket.connect(f"127.0.0.1:{port}", timeout=2.0)


def test_handshake_refuses_extension(monkeypatch):
    import base64
    import hashlib
    import os

    key = base64.b64encode(b"k" * 16).decode()
    monkeypatch.setattr(os, "urandom", lambda n: b"k" * n)
    accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
    port = _one_shot_server((
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        f"Sec-WebSocket-Accept: {accept}\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n").encode())
    with pytest.raises(WebSocketError, match="extension"):
        WebSocket.connect(f"127.0.0.1:{port}", timeout=2.0)
