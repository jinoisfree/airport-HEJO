"""문자 도우미 소켓 약속: 한 줄 요청과 답, 오류 구별, `maybe_sent`. 임시 폴더의 가짜 도우미에 붙는다."""

import json
import logging
import socket
import threading
import time
import traceback
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest

from hejo_app.sms import HELP, client
from hejo_app.sms.client import Link, LinkError

SEND = {"to": "+821000000000", "text": "비밀 글"}
NOT_SERVICE = b'{"id": null, "error": {"code": "not_service"}}\n'


@pytest.fixture
def path():
    # macOS의 짧은 소켓 경로 제한을 지킨다.
    with TemporaryDirectory(dir="/tmp") as directory:
        yield Path(directory) / "m.sock"


@pytest.fixture
def serve(path):
    """연결마다 `handler(conn)`를 새 스레드에서 부르는 가짜 도우미."""
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    threads = []

    def start(handler):
        def one(conn):
            with conn:
                try:
                    handler(conn)
                except OSError:
                    pass  # 시험 대상이 먼저 끊은 연결

        def loop():
            while True:
                try:
                    conn, _ = server.accept()
                except OSError:
                    return
                conn.settimeout(5)
                threads.append(threading.Thread(target=one, args=(conn,), daemon=True))
                threads[-1].start()

        server.bind(str(path))
        server.listen(64)
        threading.Thread(target=loop, daemon=True).start()
        return Link(path, timeout=2.0)

    yield start
    server.close()
    for thread in threads:
        thread.join(5)


def read_request(conn):
    with conn.makefile("rb") as lines:
        return json.loads(lines.readline())


def replying(**body):
    """요청을 읽고 같은 id로 `body`를 답하는 도우미."""
    def handler(conn):
        conn.sendall(json.dumps({"id": read_request(conn)["id"], **body}).encode() + b"\n")
    return handler


def raw(answer):
    """요청을 읽고 `answer`를 그대로 쓴 뒤 끊는 도우미. `ID` 자리에는 요청의 id를 넣는다."""
    def handler(conn):
        conn.sendall(answer.replace(b"ID", read_request(conn)["id"].encode()))
    return handler


def fails(link, method, **params):
    with pytest.raises(LinkError) as caught:
        link.call(method, **params)
    assert caught.value.code in HELP
    return caught.value.code, caught.value.maybe_sent


def test_request_and_result(serve):
    seen = []

    def handler(conn):
        seen.append(read_request(conn))
        conn.sendall(json.dumps({"id": seen[-1]["id"], "result": {"messages": [{"text": "안녕\n하세요"}]}}).encode() + b"\n")

    link = serve(handler)
    assert link.call("history", chat_id=1, limit=20) == {"messages": [{"text": "안녕\n하세요"}]}
    link.call("status")
    assert (seen[0]["method"], seen[0]["params"]) == ("history", {"chat_id": 1, "limit": 20})
    assert (seen[1]["method"], seen[1]["params"]) == ("status", {})
    assert seen[0]["id"] != seen[1]["id"]


def test_send_result(serve):
    assert serve(replying(result={"sent": True})).call("send", **SEND) == {"sent": True}


def test_answer_in_pieces(serve):
    def handler(conn):
        answer = json.dumps({"id": read_request(conn)["id"], "result": {"rowid": 7}}).encode() + b"\n"
        for start in range(0, len(answer), 20):
            conn.sendall(answer[start:start + 20])
            time.sleep(0.005)

    assert serve(handler).call("latest") == {"rowid": 7}


@pytest.mark.parametrize("method,params", [("status", {}), ("send", SEND)])
def test_cannot_connect(path, method, params):
    assert fails(Link(path), method, **params) == ("unavailable", False)  # 소켓이 없다
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stale:
        stale.bind(str(path))
    assert fails(Link(path), method, **params) == ("unavailable", False)  # 파일만 남고 듣는 쪽이 없다
    assert fails(Link(path.parent / ("x" * 200)), method, **params) == ("unavailable", False)  # 경로가 너무 길다


@pytest.mark.parametrize("answer", [b"", b'{"id": "ID", "result": {"sent": true}}'])
def test_closed_without_full_line(serve, answer):
    link = serve(raw(answer))
    assert fails(link, "status") == ("unavailable", False)
    assert fails(link, "send", **SEND) == ("unavailable", True)


def test_closed_while_writing(serve):
    """요청의 일부만 읽고 답 없이 끊으면 보냈는지 모른다."""
    link = serve(lambda conn: conn.recv(1))
    big = {"to": "+821000000000", "text": "a" * 4_000_000}
    assert fails(link, "send", **big) == ("unavailable", True)
    assert fails(link, "search", query=big["text"]) == ("unavailable", False)


@pytest.mark.parametrize("size", [1, 4_000_000])
def test_not_service(serve, size):
    """도우미가 요청을 읽지 않고 끊어도(큰 요청은 쓰는 중에 끊긴다) 이미 온 답으로 구별한다."""
    link = serve(lambda conn: conn.sendall(NOT_SERVICE))
    for _ in range(20 if size == 1 else 3):
        assert fails(link, "status", pad="a" * size) == ("not_service", False)
        assert fails(link, "send", to="+821000000000", text="a" * size) == ("not_service", False)


def test_not_service_before_any_write(serve, monkeypatch):
    """한 글자도 쓰기 전에 끊긴 연결에서도 온 답을 읽는다."""
    closed = threading.Event()

    def handler(conn):
        conn.sendall(NOT_SERVICE)
        conn.close()
        closed.set()

    link = serve(handler)
    limit = client._limit
    calls = []

    def after_close(sock, deadline):
        calls.append(None)
        if len(calls) == 2:  # 첫 번째는 연결 앞, 두 번째는 첫 쓰기 앞
            assert closed.wait(5)
        limit(sock, deadline)

    monkeypatch.setattr(client, "_limit", after_close)
    assert fails(link, "send", **SEND) == ("not_service", False)


def test_not_service_ignores_maybe_sent(serve):
    link = serve(replying(error={"code": "not_service", "maybe_sent": True}))
    assert fails(link, "send", **SEND) == ("not_service", False)


@pytest.mark.parametrize("code", ["no_permission", "no_automation", "not_found", "bad_request", "failed"])
def test_helper_error(serve, code):
    link = serve(replying(error={"code": code}))
    assert fails(link, "history", chat_id=1) == (code, False)
    assert fails(link, "send", **SEND) == (code, False)


@pytest.mark.parametrize("code,expected", [("failed", "failed"), ("새 오류", "failed")])
@pytest.mark.parametrize("maybe_sent", [True, False])
def test_helper_maybe_sent(serve, code, expected, maybe_sent):
    link = serve(replying(error={"code": code, "maybe_sent": maybe_sent}))
    assert fails(link, "send", **SEND) == (expected, maybe_sent)
    assert fails(link, "status") == (expected, False)


@pytest.mark.parametrize("answer", [
    b"\n",
    b"not json\n",
    b"\xff\xfe\n",
    b"[" * 200_000 + b"\n",
    b"[]\n",
    b'{"id": "ID"}\n',
    b'{"id": "ID", "result": null}\n',
    b'{"id": "ID", "result": []}\n',
    b'{"id": "ID", "result": {"sent": true}, "error": {"code": "failed"}}\n',
    b'{"id": "other", "result": {"sent": true}}\n',
    b'{"id": null, "error": {"code": "failed"}}\n',
    b'{"id": "ID", "error": "failed"}\n',
    b'{"id": "ID", "error": {}}\n',
    b'{"id": "ID", "error": {"code": ["failed"]}}\n',
    b'{"id": "ID", "error": {"code": "unavailable"}}\n',
    b'{"id": "ID", "error": {"code": "failed", "maybe_sent": "no"}}\n',
])
def test_unknown_answer(serve, answer):
    link = serve(raw(answer))
    assert fails(link, "status") == ("failed", False)
    assert fails(link, "send", **SEND) == ("failed", True)


@pytest.mark.parametrize("result", [{}, {"sent": False}, {"sent": 1}])
def test_send_needs_sent_true(serve, result):
    assert fails(serve(replying(result=result)), "send", **SEND) == ("failed", True)


def test_answer_too_large(serve, monkeypatch):
    monkeypatch.setattr(client, "MAX_ANSWER", 100_000)

    def handler(conn):
        read_request(conn)
        while True:  # 줄을 끝내지 않는다. 받는 쪽이 끊어야 멈춘다
            conn.sendall(b"a" * 65536)

    link = serve(handler)
    assert fails(link, "status") == ("failed", False)
    assert fails(link, "send", **SEND) == ("failed", True)


def drip(conn):
    """제한 시간 안에 조금씩 계속 답하지만 줄을 끝내지 않는다."""
    read_request(conn)
    while True:
        conn.sendall(b" ")
        time.sleep(0.02)


def silent(conn):
    read_request(conn)
    conn.recv(1)


def unread(conn):
    """요청을 읽지 않는다. 큰 요청은 쓰는 중에 막힌다."""
    time.sleep(0.6)


@pytest.mark.parametrize("handler", [drip, silent, unread])
def test_total_time(serve, path, monkeypatch, handler):
    monkeypatch.setattr(client, "SEND_TIMEOUT", 0.3)
    serve(handler)
    text = "a" * 4_000_000 if handler is unread else "a"
    for link, method, expected in ((Link(path, timeout=0.3), "search", False), (Link(path, timeout=60), "send", True)):
        start = time.monotonic()
        assert fails(link, method, text=text) == ("unavailable", expected)
        assert 0.25 < time.monotonic() - start < 1.5


def test_send_has_its_own_limit(serve, path):
    def handler(conn):
        request = read_request(conn)
        time.sleep(0.3)
        conn.sendall(json.dumps({"id": request["id"], "result": {"sent": True}}).encode() + b"\n")

    serve(handler)
    link = Link(path, timeout=0.1)
    assert client.SEND_TIMEOUT == 30.0
    assert link.call("send", **SEND) == {"sent": True}
    assert fails(link, "status") == ("unavailable", False)


def test_concurrent_calls(serve):
    """한 `Link`를 함께 써도 서로 기다리지 않고 자기 답을 받는다."""
    together = threading.Barrier(16)

    def handler(conn):
        request = read_request(conn)
        together.wait(5)  # 16개가 동시에 열려 있어야 지나간다
        conn.sendall(json.dumps({"id": request["id"], "result": {"n": request["params"]["n"]}}).encode() + b"\n")

    link = serve(handler)
    with ThreadPoolExecutor(16) as pool:
        assert list(pool.map(lambda n: link.call("latest", n=n)["n"], range(16))) == list(range(16))


@pytest.mark.parametrize("answer", [
    b"",
    '깨진 답 "받은 글"\n'.encode(),
    '{"id": "ID", "error": {"code": "받은 글", "message": "받은 글"}}\n'.encode(),
])
def test_error_has_no_content(serve, caplog, answer):
    caplog.set_level(logging.DEBUG)
    with pytest.raises(LinkError) as caught:
        serve(raw(answer)).call("send", **SEND)
    error = caught.value
    shown = "".join(traceback.format_exception(error)) + repr(error) + caplog.text
    assert error.__context__ is None  # 답 전체를 담은 JSONDecodeError가 딸려 가지 않는다
    for secret in ("비밀 글", "+821000000000", "받은 글"):
        assert secret not in shown
