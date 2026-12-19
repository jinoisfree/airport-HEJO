"""T09b. 임시 홈에서 실제 Unix 소켓의 양쪽과 실패 경계를 확인한다."""

import multiprocessing
import os
import socket
import stat
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest

from hejo_app.head import secure_input_ipc as ipc

_CALL = ("sample-profile", "sample-session", {"mode": "text", "label": "sample-label"})
_FAILED = '{"status":"failed"}'
_DONE = '{"status":"entered","length":64}'
_UNKNOWN = '{"status":"unconfirmed"}'


def _client(root, ready, output):
    check = ipc._directories

    def observing(*args):
        try:
            return check(*args)
        finally:
            ready.set()

    with pytest.MonkeyPatch.context() as patch, output:
        patch.setattr(ipc, "_directories", observing)
        output.send(ipc.request(root, *_CALL))


def _listen(root):
    folder = root / "hejo_app" / "si"
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        for path in folder.glob("*"):
            if stat.S_IMODE(path.stat().st_mode) == 0o600:
                assert path.is_socket() and stat.S_IMODE(folder.stat().st_mode) == 0o700
                return path
        time.sleep(0.005)
    pytest.fail("socket unavailable")


@pytest.mark.parametrize("client_first", [True, False])
def test_two_processes(client_first, hermes_home):
    ctx = multiprocessing.get_context("spawn")
    ready = ctx.Event()
    reader, writer = ctx.Pipe(duplex=False)
    with tempfile.TemporaryDirectory(dir="/tmp") as short, ThreadPoolExecutor(1) as pool:
        root = hermes_home / ("x" * 110) if client_first else Path(short)
        root.mkdir(exist_ok=True)
        executed = []

        def perform(connected):
            executed.append(connected())
            return _DONE

        proc = ctx.Process(target=_client, args=(root, ready, writer))
        if not client_first:
            job = pool.submit(ipc.serve, root, *_CALL, lambda: True, perform)
            _listen(root)
        proc.start()
        try:
            assert ready.wait(5)
            if client_first:
                job = pool.submit(ipc.serve, root, *_CALL, lambda: True, perform)
            assert reader.poll(5) and reader.recv() == _DONE
            job.result(timeout=5)
            assert executed == [True]
            assert not list((root / "hejo_app" / "si").iterdir())
            proc.join(5)
            assert proc.exitcode == 0
        finally:
            if proc.is_alive():
                proc.terminate()
                proc.join()
            reader.close()
            writer.close()


def _exchange(root, perform, caller=_CALL, event=_CALL):
    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(ipc.serve, root, *event, lambda: True, perform)
        reply = ipc.request(root, *caller)
        job.result(timeout=5)
        return reply


@pytest.mark.parametrize("raw, wire", [
    (_FAILED, (0, 0)), ('{"status":"cancelled"}', (1, 0)), ('{"status":"expired"}', (2, 0)),
    (_DONE, (3, 64)), (_UNKNOWN, (4, 0)),
])
def test_result_preserves_existing_wire_numbers_and_length(hermes_home, monkeypatch, raw, wire):
    sent = []
    original = socket.socket.sendall

    def record(channel, data, *args):
        if len(data) == 34:
            sent.append(data[:2])
        return original(channel, data, *args)

    monkeypatch.setattr(socket.socket, "sendall", record)
    assert _exchange(hermes_home, lambda _: raw) == raw
    assert sent == [bytes(wire)]


@pytest.mark.parametrize("raw", [
    '{"status":"entered","length":true}', '{"status":"entered","length":0}',
    '{"status":"entered","length":13}', '{"status":"cancelled","length":2}',
    '{"status":"cancelled","status":"entered","length":2}', '{"status":"entered"}',
    '{"status":"entered","length":2,"value":"sample-private"}', '{"status":"unknown"}',
    '{"status":"unconfirmed","length":0}', '{"status":"unconfirmed","value":"sample-private"}',
    '[]', '{}', '{"status":"unconfirmed","status":"unconfirmed"}',
])
def test_invalid_response_is_never_sent(raw, hermes_home, monkeypatch, caplog):
    sent = []
    original = socket.socket.sendall

    def record(channel, data, *args):
        sent.append(data)
        return original(channel, data, *args)

    monkeypatch.setattr(socket.socket, "sendall", record)
    call = (*_CALL[:2], dict(_CALL[2], mode="keypad"))
    assert _exchange(hermes_home, lambda _: raw, call, call) == _UNKNOWN
    assert [len(part) for part in sent] == [32, 64, 32]
    assert b"sample-" not in b"".join(sent) and "sample-" not in caplog.text
    assert all("sample-" not in path.name and path.is_dir() for path in hermes_home.rglob("*"))


@pytest.mark.parametrize("caller", [
    ("other", *_CALL[1:]), (_CALL[0], "other", _CALL[2]),
    (*_CALL[:2], dict(_CALL[2], label=" sample-label")), (*_CALL[:2], dict(_CALL[2], mode="keypad")),
    (*_CALL[:2], dict(_CALL[2], tool_id="sample-id")),
])
def test_identity_args_and_timeout(caller, hermes_home, monkeypatch):
    monkeypatch.setattr(ipc, "_JOIN_SECONDS", 0.2)
    called = []
    assert _exchange(hermes_home, called.append, caller) == _FAILED
    assert not called
    assert not list((hermes_home / "hejo_app" / "si").iterdir())


@pytest.mark.parametrize("which", ["web", "tool"])
def test_wrong_uid_on_either_side(which, hermes_home, monkeypatch):
    called = []
    main = threading.current_thread()

    def peer(_):
        check_web = threading.current_thread() is main
        return os.geteuid() + int(check_web == (which == "web"))

    monkeypatch.setattr(ipc, "_peer_uid", peer)
    assert _exchange(hermes_home, called.append) == _FAILED
    assert not called


@pytest.mark.parametrize("fault", ["replacement", "duplicate", "mode", "directory", "disconnect"])
def test_invalidate_wait(fault, hermes_home, monkeypatch):
    checked = []
    if fault == "disconnect":
        monkeypatch.setattr(ipc, "_RESULT_SECONDS", 0.1)

    def perform(connected):
        path = _listen(hermes_home)
        checked.append(connected())
        with socket.socket(socket.AF_UNIX) as extra:
            if fault == "replacement":
                path.unlink()
                path.touch()
            elif fault == "duplicate":
                with ipc._address(path) as address:
                    extra.connect(address)
            elif fault == "mode":
                path.chmod(0o666)
            elif fault == "directory":
                path.parent.chmod(0o755)
            else:
                time.sleep(0.2)
            checked.append(connected())
        return _DONE

    assert _exchange(hermes_home, perform) == _UNKNOWN
    assert checked == [True, False]
    if fault == "replacement":
        assert next((hermes_home / "hejo_app" / "si").iterdir()).is_file()
    else:
        assert not list((hermes_home / "hejo_app" / "si").iterdir())


@pytest.mark.parametrize("fault", ["duplicate", "disconnect", "revoked"])
def test_cancel_before_card(fault, hermes_home, monkeypatch):
    called = []
    active = threading.Event()
    active.set()
    original = socket.socket.sendall
    with socket.socket(socket.AF_UNIX) as duplicate:
        injected = False

        def intercept(channel, data, *args):
            nonlocal injected
            if threading.current_thread() is threading.main_thread() and not injected:
                injected = True
                if fault == "duplicate":
                    with ipc._address(_listen(hermes_home)) as address:
                        duplicate.connect(address)
                elif fault == "disconnect":
                    channel.close()
                else:
                    active.clear()
            return original(channel, data, *args)

        monkeypatch.setattr(socket.socket, "sendall", intercept)
        with ThreadPoolExecutor(1) as pool:
            job = pool.submit(ipc.serve, hermes_home, *_CALL, active.is_set, called.append)
            assert ipc.request(hermes_home, *_CALL) == _FAILED
            job.result(timeout=5)
    assert injected and not called
    assert not list((hermes_home / "hejo_app" / "si").iterdir())


@pytest.mark.parametrize("part", ["tool", "reply", "partial", "extra"])
def test_replay_or_corrupt_channel(part, hermes_home, monkeypatch):
    previous, called = [], []
    original = socket.socket.sendall

    def record(channel, data, *args):
        previous.append(data)
        return original(channel, data, *args)

    def perform(connected):
        called.append(connected())
        return _DONE

    monkeypatch.setattr(socket.socket, "sendall", record)
    assert _exchange(hermes_home, perform) == _DONE
    assert b"sample-" not in b"".join(previous)
    index = 0

    def corrupt(channel, data, *args):
        nonlocal index
        index += 1
        if part == "tool" and index == 3:
            data = previous[2]
        elif part == "reply" and index == 4:
            data = previous[3]
        elif part == "partial" and index == 4:
            data = data[:-1]
        elif part == "extra" and index == 3:
            data += b"!"
        return original(channel, data, *args)

    monkeypatch.setattr(socket.socket, "sendall", corrupt)
    # 최종 대조값을 보낸 쪽은 중계가 요청을 실행했는지 단정할 수 없다.
    assert _exchange(hermes_home, perform) == _UNKNOWN
    assert called == ([True] if part in ("tool", "extra") else [True, True])


@pytest.mark.parametrize("break_at, expected", [(1, _FAILED), (2, _FAILED), (3, _UNKNOWN), (4, _UNKNOWN)])
def test_disconnection_before_or_after_authorization_is_never_retried(hermes_home, monkeypatch, break_at, expected):
    calls = []
    writes = []
    original = socket.socket.sendall

    def drop(channel, data, *args):
        writes.append(len(data))
        if len(writes) == break_at:
            raise ConnectionResetError()
        return original(channel, data, *args)

    def perform(connected):
        calls.append(connected())
        return _DONE

    monkeypatch.setattr(socket.socket, "sendall", drop)
    assert _exchange(hermes_home, perform) == expected
    assert writes == [32, 64, 32, 34][:break_at]
    assert calls == ([True] if break_at == 4 else [])
    assert not list((hermes_home / "hejo_app" / "si").iterdir())
