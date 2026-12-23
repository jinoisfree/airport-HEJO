"""도구 통로(`tool_relay`). 임시 홈의 실제 Unix 소켓으로 왕복과 거부·끊김의 경계를 확인한다."""

import json
import logging
import os
import socket
import stat
import struct
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, suppress

import pytest

from harness import PLUGIN_ROOT
from hejo_app import tool_relay as relay
from hejo_app.studio.ipc import LIMIT, receive, send

_CALL = ("sample-profile", "sample-session", {"text": "sample-args"})
_BODY = {"tool": "echo", "profile": "p", "session": "s", "args": {}}


class Desk:
    """처리 함수 대역. 불린 인자를 기록한다."""

    def __init__(self):
        self.calls = []
        self.entered = threading.Semaphore(0)
        self.release = threading.Event()

    def echo(self, profile, session, args):
        self.calls.append((profile, session, args))
        return json.dumps([profile, session, args], ensure_ascii=False)

    def wait(self, profile, session, args):
        self.calls.append((profile, session, args))
        self.entered.release()
        assert self.release.wait(5)
        return "끝"

    def fail(self, profile, session, args):
        self.calls.append((profile, session, args))
        raise RuntimeError("sample-secret")

    def number(self, profile, session, args):
        return 1

    def huge(self, profile, session, args):
        return "x" * LIMIT


@pytest.fixture
def desk():
    desk = Desk()
    yield desk
    desk.release.set()


@pytest.fixture
def listener(hermes_home, desk):
    names = ("echo", "wait", "fail", "number", "huge")
    listener = relay.Listener(hermes_home, {name: getattr(desk, name) for name in names}).start()
    yield listener
    desk.release.set()
    listener.close()


def _refused(home, tool="echo", call=_CALL, **options):
    with pytest.raises(relay.RelayError) as caught:
        relay.request(home, tool, *call, **options)
    # 원래 예외(경로가 있을 수 있다)를 매달지 않는다.
    assert caught.value.__context__ is None and caught.value.__cause__ is None
    return caught.value.sent


@contextmanager
def _raw(home, ready=True):
    with socket.socket(socket.AF_UNIX) as channel:
        channel.settimeout(3)
        with relay._address(home / relay.SOCKET) as address:
            channel.connect(address)
        if ready:
            assert receive(channel, 3) == {"status": "ready"}
        yield channel


@contextmanager
def _fake_body(home, serve):
    """정해진 대로 답하는 본체 대역. 연결마다 serve를 부르고 그 결과를 모은다."""
    path = home / relay.SOCKET
    path.parent.mkdir(mode=0o700, exist_ok=True)
    seen, server = [], socket.socket(socket.AF_UNIX)
    with relay._address(path) as address:
        server.bind(address)
    path.chmod(0o600)
    server.listen()
    server.settimeout(0.05)
    done = threading.Event()

    def loop():
        while not done.is_set():
            try:
                channel, _ = server.accept()
            except TimeoutError:
                continue
            with channel:
                channel.settimeout(3)
                seen.append(serve(channel))

    thread = threading.Thread(target=loop, daemon=True)
    thread.start()
    try:
        yield seen
    finally:
        time.sleep(0.1)  # 다시 연결하는 도구가 있으면 seen에 남는다
        done.set()
        thread.join(5)
        server.close()
        path.unlink()


def test_round_trip_keeps_text(hermes_home, desk, listener):
    path = hermes_home / relay.SOCKET
    assert stat.S_IMODE(path.lstat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.lstat().st_mode) == 0o700
    call = ("헤드", "세션-1", {"글": "안녕하세요\n둘째 줄", "목록": [1, None, True]})
    assert relay.request(hermes_home, "echo", *call) == json.dumps(list(call), ensure_ascii=False)
    assert desk.calls == [call]


def test_round_trip_from_another_process(hermes_home, desk, listener):
    script = (
        "import sys\n"
        "from hejo_app import tool_relay\n"
        "out = tool_relay.request(sys.argv[1], 'echo', '헤드', 's', {'글': '안녕'}, timeout=10)\n"
        "assert 'hejo_app.runtime' not in sys.modules\n"
        "sys.stdout.buffer.write(out.encode())\n"
    )
    env = {"HOME": os.environ["HOME"], "HERMES_HOME": str(hermes_home), "PYTHONDONTWRITEBYTECODE": "1"}
    done = subprocess.run([sys.executable, "-c", script, str(hermes_home)], cwd=PLUGIN_ROOT, env=env,
                          capture_output=True, timeout=30)
    assert done.returncode == 0, done.stderr.decode()[-2000:]
    assert json.loads(done.stdout) == ["헤드", "s", {"글": "안녕"}]
    assert len(desk.calls) == 1


def test_without_body_nothing_was_sent(hermes_home):
    assert _refused(hermes_home) is False  # 폴더도 없다
    (hermes_home / "hejo_app").mkdir(mode=0o700)
    assert _refused(hermes_home) is False
    assert _refused(hermes_home / "missing") is False


@pytest.mark.parametrize("tool,call", [
    ("unknown", _CALL),
    ("echo", (None, "s", {})),
    ("echo", ("p", " ", {})),
    ("echo", ("p", "s", {"x": "y" * LIMIT})),
    ("echo", ("p", "s", {"x": object()})),
    ("echo", ("p", "s", float("nan"))),
])
def test_refused_before_handler(hermes_home, desk, listener, tool, call):
    assert _refused(hermes_home, tool, call) is False
    assert desk.calls == []


@pytest.mark.parametrize("payload", [
    b"{broken",
    b"\xff\xfe",
    b"[]",
    b"[" * 100_000,
    json.dumps({**_BODY, "tool": ["echo"]}).encode(),
    json.dumps({**_BODY, "session": 1}).encode(),
    json.dumps({k: v for k, v in _BODY.items() if k != "args"}).encode(),
])
def test_malformed_request_is_refused(hermes_home, desk, listener, payload):
    with _raw(hermes_home) as channel:
        channel.sendall(struct.pack(">I", len(payload)) + payload)
        assert receive(channel, 3) == {"status": "refused"}
    assert desk.calls == []
    assert relay.request(hermes_home, "echo", *_CALL)  # 통로는 계속 산다


@pytest.mark.parametrize("size", [0, LIMIT + 1, 2**32 - 1])
def test_declared_size_is_refused_without_reading(hermes_home, desk, listener, size):
    with _raw(hermes_home) as channel:
        channel.sendall(struct.pack(">I", size))
        assert receive(channel, 1) == {"status": "refused"}
    assert desk.calls == []


def test_handler_failure_does_not_leak(hermes_home, desk, listener, caplog, capfd):
    caplog.set_level(logging.DEBUG)
    assert _refused(hermes_home, "fail") is True
    assert len(desk.calls) == 1
    assert "RuntimeError" in caplog.text
    for private in ("sample-", str(hermes_home), relay.SOCKET):
        assert private not in caplog.text
    assert not any(record.exc_info for record in caplog.records)
    assert "sample-" not in "".join(capfd.readouterr())
    with _raw(hermes_home) as channel:
        send(channel, {**_BODY, "tool": "fail"})
        assert receive(channel, 3) == {"status": "failed"}


@pytest.mark.parametrize("tool", ["number", "huge"])
def test_unusable_result_is_unknown(hermes_home, listener, tool):
    assert _refused(hermes_home, tool) is True


def test_timeout_is_unknown_and_runs_once(hermes_home, desk, listener):
    started = time.monotonic()
    assert _refused(hermes_home, "wait", timeout=0.3) is True
    assert time.monotonic() - started < 2
    desk.release.set()
    time.sleep(0.1)
    assert len(desk.calls) == 1


def test_disconnect_after_sending_is_unknown_and_not_retried(hermes_home):
    def serve(channel):
        send(channel, {"status": "ready"})
        return receive(channel, 3)

    with _fake_body(hermes_home, serve) as seen:
        assert _refused(hermes_home) is True
    assert [body["session"] for body in seen] == ["sample-session"]


@pytest.mark.parametrize("greeting", [None, {"status": "other"}])
def test_nothing_is_sent_before_ready(hermes_home, monkeypatch, greeting):
    monkeypatch.setattr(relay, "IO_SECONDS", 0.2)

    def serve(channel):
        if greeting:
            send(channel, greeting)
        return channel.recv(1)  # 도구가 아무것도 보내지 않고 끊으면 b""

    with _fake_body(hermes_home, serve) as seen:
        assert _refused(hermes_home) is False
    assert seen == [b""]


def test_body_rejects_other_user(hermes_home, desk, listener, monkeypatch):
    monkeypatch.setattr(relay, "_peer_uid", lambda channel: os.geteuid() + 1)
    with _raw(hermes_home, ready=False) as channel:
        assert channel.recv(1) == b""  # 준비 신호도 받지 못한다
    assert desk.calls == []


def test_tool_rejects_other_user(hermes_home, monkeypatch):
    monkeypatch.setattr(relay, "_peer_uid", lambda channel: os.geteuid() + 1)

    def serve(channel):
        with suppress(OSError):  # 도구가 먼저 끊었을 수 있다
            send(channel, {"status": "ready"})
        return channel.recv(1)

    with _fake_body(hermes_home, serve) as seen:
        assert _refused(hermes_home) is False
    assert seen == [b""]


@pytest.mark.parametrize("mode", [0o720, 0o702, 0o777])
def test_folder_others_can_write_is_rejected(hermes_home, desk, listener, mode):
    folder = hermes_home / "hejo_app"
    for target in (folder, hermes_home):
        before = stat.S_IMODE(target.stat().st_mode)
        target.chmod(mode)
        try:
            assert _refused(hermes_home) is False
            with pytest.raises(ValueError):
                relay.Listener(hermes_home, {}).start()
        finally:
            target.chmod(before)
    assert desk.calls == []
    assert relay.request(hermes_home, "echo", *_CALL)


def test_linked_folder_is_rejected(hermes_home, tmp_path):
    (tmp_path / "other").mkdir(mode=0o700)
    (hermes_home / "hejo_app").symlink_to(tmp_path / "other")
    with pytest.raises(ValueError):
        relay.Listener(hermes_home, {}).start()
    assert not list((tmp_path / "other").iterdir())


def test_loose_socket_is_rejected_by_tool(hermes_home, desk, listener):
    (hermes_home / relay.SOCKET).chmod(0o666)
    assert _refused(hermes_home) is False
    assert desk.calls == []


def test_existing_readable_folder_is_kept(hermes_home, desk):
    folder = hermes_home / "hejo_app"
    folder.mkdir()
    folder.chmod(0o755)
    listener = relay.Listener(hermes_home, {"echo": desk.echo}).start()
    try:
        assert relay.request(hermes_home, "echo", *_CALL)
        assert stat.S_IMODE(folder.stat().st_mode) == 0o755
    finally:
        listener.close()


def _leftover(home):
    path = home / relay.SOCKET
    path.parent.mkdir(mode=0o700, exist_ok=True)
    with socket.socket(socket.AF_UNIX) as dead, relay._address(path) as address:
        dead.bind(address)
    return path


def test_leftover_socket_is_replaced(hermes_home, desk):
    _leftover(hermes_home)
    started = time.monotonic()
    assert _refused(hermes_home, timeout=2) is False
    assert time.monotonic() - started < 0.5  # 본체가 없으면 기한까지 기다리지 않는다
    listener =relay.Listener(hermes_home, {"echo": desk.echo}).start()
    try:
        assert relay.request(hermes_home, "echo", *_CALL)
    finally:
        listener.close()


def test_other_files_are_not_removed(hermes_home):
    path = hermes_home / relay.SOCKET
    path.parent.mkdir(mode=0o700)
    path.write_text("x")
    with pytest.raises(ValueError):
        relay.Listener(hermes_home, {}).start()
    assert path.read_text() == "x"


def test_live_body_is_kept(hermes_home, desk, listener):
    before = (hermes_home / relay.SOCKET).lstat()
    other = relay.Listener(hermes_home, {})
    with pytest.raises(OSError):
        other.start()
    other.close()
    assert os.path.samestat(before, (hermes_home / relay.SOCKET).lstat())
    assert relay.request(hermes_home, "echo", *_CALL)


def test_live_socket_without_lock_is_kept(hermes_home):
    """폴더 잠금을 쥐지 않은 소켓이라도 연결되면 지우지 않는다."""
    with _fake_body(hermes_home, lambda channel: None):
        before = (hermes_home / relay.SOCKET).lstat()
        with pytest.raises(OSError):
            relay.Listener(hermes_home, {}).start()
        assert os.path.samestat(before, (hermes_home / relay.SOCKET).lstat())


def test_two_bodies_starting_together(hermes_home, desk, monkeypatch):
    """bind와 listen 사이의 소켓은 연결이 거절된다. 그때 시작한 다른 본체가 남은 것으로 보고 지우면 안 된다."""
    _leftover(hermes_home)
    chmod, blocked = os.chmod, []

    def between(path, mode, **options):
        with monkeypatch.context() as patch:
            patch.setattr(os, "chmod", chmod)
            with pytest.raises(OSError) as caught:
                relay.Listener(hermes_home, {}).start()
            blocked.append(caught.type)
        chmod(path, mode, **options)

    with monkeypatch.context() as patch:
        patch.setattr(os, "chmod", between)
        listener = relay.Listener(hermes_home, {"echo": desk.echo}).start()
    try:
        assert blocked == [BlockingIOError]
        assert relay.request(hermes_home, "echo", *_CALL)
    finally:
        listener.close()


def test_concurrent_requests_up_to_limit(hermes_home, desk, monkeypatch):
    monkeypatch.setattr(relay, "MAX_ACTIVE", 3)
    listener = relay.Listener(hermes_home, {"wait": desk.wait, "echo": desk.echo}).start()
    try:
        with ThreadPoolExecutor(3) as pool:
            def wait(session):
                # 앞 연결이 자리를 돌려주는 중이면 거부될 수 있어 다시 부른다.
                job = pool.submit(_eventually, lambda: relay.request(hermes_home, "wait", "p", session, {}))
                assert desk.entered.acquire(timeout=3)
                return job

            jobs = [wait("0"), wait("1")]
            assert relay.request(hermes_home, "echo", *_CALL, timeout=2)  # 오래 걸리는 요청이 짧은 요청을 막지 않는다
            jobs.append(wait("2"))
            started = time.monotonic()
            assert _refused(hermes_home) is False
            assert time.monotonic() - started < 1  # 기다리지 않고 바로 거부한다
            desk.release.set()
            assert [job.result(5) for job in jobs] == ["끝"] * 3
        assert len(desk.calls) == 4  # 거부된 요청은 실행되지 않았다
        _eventually(lambda: relay.request(hermes_home, "echo", *_CALL))  # 자리를 돌려받는다
    finally:
        listener.close()


def _eventually(call):
    deadline = time.monotonic() + 3
    while True:
        try:
            return call()
        except relay.RelayError:
            assert time.monotonic() < deadline
            time.sleep(0.02)


@pytest.mark.parametrize("partial", [b"", b"\0\0", struct.pack(">I", 100) + b"{"])
def test_stalled_client_does_not_hold_the_relay(hermes_home, desk, monkeypatch, partial):
    monkeypatch.setattr(relay, "MAX_ACTIVE", 2)
    listener = relay.Listener(hermes_home, {"echo": desk.echo}).start()
    try:
        with _raw(hermes_home) as first:
            first.sendall(partial)
            assert relay.request(hermes_home, "echo", *_CALL)  # 다른 자리로 바로 처리된다
        monkeypatch.setattr(relay, "IO_SECONDS", 0.3)
        with _raw(hermes_home) as first, _raw(hermes_home) as second:
            first.sendall(partial)
            second.sendall(partial)
            _eventually(lambda: relay.request(hermes_home, "echo", *_CALL))  # 기한이 지나면 자리가 난다
            assert receive(first, 1) == {"status": "refused"}
    finally:
        listener.close()


def test_close_removes_socket_and_can_repeat(hermes_home, desk, listener):
    assert listener.start() is listener
    listener.close()
    listener.close()
    assert not (hermes_home / relay.SOCKET).exists()
    assert _refused(hermes_home) is False
    listener.start()  # 다시 열 수 있다
    assert relay.request(hermes_home, "echo", *_CALL)


def test_close_does_not_wait_for_handler(hermes_home, desk, listener):
    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(relay.request, hermes_home, "wait", *_CALL)
        assert desk.entered.acquire(timeout=3)
        started = time.monotonic()
        listener.close()
        assert time.monotonic() - started < 1
        desk.release.set()
        assert job.result(5) == "끝"


def test_request_arriving_after_close_is_not_run(hermes_home, desk, listener):
    with _raw(hermes_home) as channel:
        listener.close()
        send(channel, _BODY)
        assert receive(channel, 3) == {"status": "refused"}
    assert desk.calls == []


def test_close_keeps_a_socket_it_did_not_make(hermes_home, listener):
    path = hermes_home / relay.SOCKET
    # 원래 소켓을 옮겨 둬 같은 inode가 다시 쓰이지 않게 한다.
    path.rename(path.with_name("moved.sock"))
    _leftover(hermes_home)
    listener.close()
    assert path.is_socket()
