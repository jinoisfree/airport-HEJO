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
from hejo_app.head.secure_input import ScreenResult

_CALL = ("sample-profile", "sample-session", {"mode": "text", "label": "sample-label"})
_FAILED = '{"status":"failed"}'
_DONE = '{"status":"entered","length":64}'
_UNKNOWN = '{"status":"unconfirmed"}'
_DISCONNECTED = '{"status":"disconnected"}'


def _client(root, started, go, ready, output):
    check = ipc._directories

    def observing(*args):
        try:
            return check(*args)
        finally:
            ready.set()

    with pytest.MonkeyPatch.context() as patch, output:
        patch.setattr(ipc, "_directories", observing)
        started.set()
        assert go.wait(30)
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
    started, go, ready = ctx.Event(), ctx.Event(), ctx.Event()
    reader, writer = ctx.Pipe(duplex=False)
    with tempfile.TemporaryDirectory(dir="/tmp") as short, ThreadPoolExecutor(1) as pool:
        root = hermes_home / ("x" * 110) if client_first else Path(short)
        root.mkdir(exist_ok=True)
        executed = []

        def perform(connected):
            executed.append(connected())
            return _DONE

        proc = ctx.Process(target=_client, args=(root, started, go, ready, writer))
        proc.start()
        try:
            assert started.wait(30)  # 프로세스가 뜨는 시간은 서로를 기다리는 3초에 넣지 않는다.
            if not client_first:
                job = pool.submit(ipc.serve, root, *_CALL, lambda: True, perform)
                _listen(root)
            go.set()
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


def _exchange(root, perform, caller=_CALL, event=_CALL, *, effective_mode=None):
    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(ipc.serve, root, *event, lambda: True, perform, effective_mode=effective_mode)
        reply = ipc.request(root, *caller)
        job.result(timeout=5)
        return reply


@pytest.mark.parametrize("result", [_DONE, "invalid"])
def test_session_path_released_before_reply_eof(hermes_home, monkeypatch, result):
    """도구가 EOF 직후 같은 세션으로 다시 요청해도 이전 소켓을 보지 않아야 한다."""
    path, _ = ipc._endpoint(hermes_home, *_CALL)
    accepted = []
    at_close = []
    accept, close = socket.socket.accept, socket.socket.close

    def observe_accept(listener):
        channel, peer = accept(listener)
        accepted.append(channel)
        return channel, peer

    def observe_close(channel):
        if channel in accepted:
            at_close.append(path.exists())
        close(channel)

    monkeypatch.setattr(socket.socket, "accept", observe_accept)
    monkeypatch.setattr(socket.socket, "close", observe_close)
    assert _exchange(hermes_home, lambda _: result) == (_DONE if result == _DONE else _UNKNOWN)
    assert at_close == [False]


@pytest.mark.parametrize("mode", ["text", "keypad"])
@pytest.mark.parametrize("raw", [
    '{"status":"done"}', _FAILED, _UNKNOWN, '{"status":"expired"}', '{"status":"cancelled"}', _DISCONNECTED,
])
def test_redirect_uses_original_call_and_authenticated_screen_result(hermes_home, mode, raw):
    call = (*_CALL[:2], dict(_CALL[2], mode=mode))
    result = _exchange(hermes_home, lambda _: raw, call, call, effective_mode="screen")
    assert isinstance(result, ScreenResult) and result == raw


@pytest.mark.parametrize("requested", ["screen", "text", "keypad"])
@pytest.mark.parametrize("revoked", [False, True])
def test_screen_wait_outlives_card_timeout_but_still_checks_authority(
        hermes_home, monkeypatch, requested, revoked):
    monkeypatch.setattr(ipc, "_RESULT_SECONDS", 0.1)
    call = (*_CALL[:2], dict(_CALL[2], mode=requested))
    active = True
    checks = []

    def perform(connected):
        nonlocal active
        time.sleep(0.2)
        checks.append(connected())
        active = not revoked
        return '{"status":"done"}'

    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(ipc.serve, hermes_home, *call, lambda: active, perform, effective_mode="screen")
        reply = ipc.request(hermes_home, *call)
        job.result(timeout=5)
    assert checks == [True]
    assert reply == (_UNKNOWN if revoked else '{"status":"done"}')
    assert isinstance(reply, ScreenResult) == (requested != "screen" and not revoked)


def test_redirect_rejects_entered_and_does_not_authenticate_rewritten_args(hermes_home):
    result = _exchange(hermes_home, lambda _: '{"status":"entered","length":1}', effective_mode="screen")
    assert type(result) is str and result == _UNKNOWN
    screen = (*_CALL[:2], dict(_CALL[2], mode="screen"))
    called = []
    assert _exchange(hermes_home, called.append, screen, effective_mode="screen") == _FAILED
    assert not called


@pytest.mark.parametrize("mode", ["screen", "text"])
def test_redirect_marker_is_authenticated(hermes_home, monkeypatch, mode):
    original = socket.socket.sendall

    def corrupt(channel, data, *args):
        if len(data) == 34:
            data = bytes([data[0] ^ ipc._SCREEN_REDIRECT]) + data[1:]
        return original(channel, data, *args)

    monkeypatch.setattr(socket.socket, "sendall", corrupt)
    result = _exchange(hermes_home, lambda _: _FAILED, effective_mode=mode)
    assert type(result) is str and result == _UNKNOWN


@pytest.mark.parametrize("original,effective", [
    ("text", "keypad"), ("keypad", "wait"), ("screen", "text"), ("wait", "screen"), ("text", ""),
])
def test_invalid_transition_never_opens_socket(hermes_home, original, effective, monkeypatch):
    called = []
    monkeypatch.setattr(ipc, "_directories", lambda *a, **kw: called.append("directories"))
    call = (*_CALL[:2], dict(_CALL[2], mode=original))
    ipc.serve(hermes_home, *call, lambda: True, called.append, effective_mode=effective)
    assert not called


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


_WAIT = ("sample-profile", "sample-session", {"mode": "wait", "label": "sample-label", "show": "#sample-qr"})


@pytest.mark.parametrize("call", [_WAIT, (*_CALL[:2], dict(_CALL[2], mode="screen"))])
def test_done_wire_number_only_for_wait_and_screen(hermes_home, monkeypatch, call):
    """`done`은 기존 번호 뒤의 5번이고 길이가 없다. 글자·숫자판 호출에는 보낼 수 없다(결과 불명)."""
    sent = []
    original = socket.socket.sendall

    def record(channel, data, *args):
        if len(data) == 34:
            sent.append(data[:2])
        return original(channel, data, *args)

    monkeypatch.setattr(socket.socket, "sendall", record)
    assert _exchange(hermes_home, lambda _: '{"status":"done"}', call, call) == '{"status":"done"}'
    assert sent == [bytes((5, 0))]
    for raw in ('{"status":"entered","length":6}', '{"status":"done","length":1}'):
        assert _exchange(hermes_home, lambda _: raw, call, call) == _UNKNOWN
    assert _exchange(hermes_home, lambda _: '{"status":"done"}') == _UNKNOWN
    assert sent == [bytes((5, 0))]


def test_screen_cannot_use_same_label_text_channel(hermes_home):
    screen = (*_CALL[:2], dict(_CALL[2], mode="screen"))
    called = []
    assert _exchange(hermes_home, called.append, screen, _CALL) == _FAILED
    assert not called


def test_show_is_part_of_the_matched_call(hermes_home, monkeypatch):
    monkeypatch.setattr(ipc, "_JOIN_SECONDS", 0.2)
    called = []
    other = (*_WAIT[:2], dict(_WAIT[2], show="#other"))
    assert _exchange(hermes_home, called.append, other, _WAIT) == _FAILED
    assert not called


@pytest.mark.parametrize("raw", [_FAILED, '{"status":"cancelled"}', '{"status":"expired"}', _DISCONNECTED])
def test_not_entered_result_reaches_tool_even_after_authority_is_lost(hermes_home, raw):
    """AC-UA-11: 아무것도 넣지 않은 것이 확정된 결과는 권한·전달이 끝난 뒤에도 그대로 도구에 간다."""
    active = threading.Event()
    active.set()

    def perform(connected):
        assert connected()
        active.clear()  # 헤드 변경·전달 종료로 권한이 사라졌다
        assert not connected()
        return raw

    with ThreadPoolExecutor(1) as pool:
        call = (*_CALL[:2], dict(_CALL[2], mode="screen")) if raw == _DISCONNECTED else _CALL
        job = pool.submit(ipc.serve, hermes_home, *call, active.is_set, perform)
        assert ipc.request(hermes_home, *call) == raw
        job.result(timeout=5)


@pytest.mark.parametrize("raw", [_DONE, '{"status":"done"}', _UNKNOWN])
def test_possibly_entered_result_after_authority_is_lost_is_unconfirmed(hermes_home, raw):
    """입력이 시작됐을 수 있는 결과(그리고 done)는 권한을 잃은 뒤 보내지 않고 도구는 unconfirmed다."""
    active = threading.Event()
    active.set()
    call = _WAIT if "done" in raw else _CALL

    def perform(connected):
        active.clear()
        return raw

    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(ipc.serve, hermes_home, *call, active.is_set, perform)
        assert ipc.request(hermes_home, *call) == _UNKNOWN
        job.result(timeout=5)


def test_authority_lost_before_card_reports_failed_without_card(hermes_home, monkeypatch):
    """카드를 만들기 전에 권한이 사라지면 카드 없이 failed가 도구에 간다(미입력 확정)."""
    active = threading.Event()
    active.set()
    called = []
    original = ipc._read

    def read(channel, size, deadline):
        data = original(channel, size, deadline)
        if threading.current_thread() is not threading.main_thread() and size == ipc._SIZE and called == []:
            called.append("challenge")
        elif threading.current_thread() is not threading.main_thread() and called == ["challenge"]:
            active.clear()  # 마지막 대조값을 받은 직후, 카드 전
            called.append("revoked")
        return data

    monkeypatch.setattr(ipc, "_read", read)

    def perform(connected):
        called.append("perform")
        return _DONE

    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(ipc.serve, hermes_home, *_CALL, active.is_set, perform)
        assert ipc.request(hermes_home, *_CALL) == _FAILED
        job.result(timeout=5)
    assert called == ["challenge", "revoked"]


def test_damaged_channel_never_carries_even_a_not_entered_result(hermes_home):
    """통로가 변조되면(추가 연결) 미입력 결과도 보내지 않는다(도구는 결과 불명). 추가 데이터는 기존 `extra` 시험이 본다."""

    def perform(connected):
        path = _listen(hermes_home)
        extra = socket.socket(socket.AF_UNIX)
        with ipc._address(path) as address:
            extra.connect(address)
        perform.extra = extra
        return _FAILED

    try:
        assert _exchange(hermes_home, perform) == _UNKNOWN
    finally:
        perform.extra.close()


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
