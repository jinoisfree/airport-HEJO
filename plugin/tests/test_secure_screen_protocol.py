"""사용자가 지정한 출처에서만 격리 창을 시작하고 카드와 함께 폐기한다."""

from concurrent.futures import ThreadPoolExecutor
from threading import Event

import pytest

from hejo_app.head import secure_browser_runtime, secure_screen_launch
from hejo_app.head.secure_input import SecureInputs
from hejo_app.head.secure_screen_protocol import ScreenInvalidOrigin, ScreenStale, SecureScreens
from test_secure_browser_broker import Pipe


KEY = ("atlas", "session", "delivery")
START = {"start": "https://example.com"}


@pytest.fixture
def pipe(monkeypatch):
    pipe = Pipe()
    monkeypatch.setattr(secure_screen_launch, "public_addresses", lambda host: [])
    monkeypatch.setattr(secure_screen_launch, "browser_executable", lambda: "isolated")
    monkeypatch.setattr(secure_browser_runtime, "SecureBrowserRuntime", lambda executable: pipe)
    return pipe


def test_start_once_and_keep_until_done(pipe):
    screens = SecureScreens()
    store = SecureInputs()
    screen = screens.prepare(*KEY, lambda: True)
    req = store.create(profile=KEY[0], session=KEY[1], topic_id="topic", label="인증",
                       mode="screen", focus=screen, live=lambda: True)
    assert req.item()["origin"] == "격리 창"
    assert store.screen_action(req, None) == {"state": "start"}
    with pytest.raises(ScreenStale):
        store.claim(req.id)
    for body in ({"frame_id": "fake", "text": "x"}, {"confirmation_id": "fake"}):
        with pytest.raises(ScreenStale):
            store.screen_action(req, body)
    with pytest.raises(ScreenInvalidOrigin):
        store.screen_action(req, {"start": "https://example.com/path"})
    assert not pipe.calls
    assert store.screen_action(req, START) == {"applied": True}
    assert pipe.alive and not req.screen_sent
    with pytest.raises(ScreenStale):
        store.screen_action(req, START)
    assert [args for method, args, _ in pipe.calls if method == "Target.createTarget"] == [
        {"url": START["start"]},
    ]
    pipe.frame.update(url="https://login.example.com/", securityOrigin="https://login.example.com")
    confirm = store.screen_action(req, None)
    assert confirm["state"] == "confirm"
    assert store.screen_action(req, {"confirmation_id": confirm["confirmation_id"]}) == {"applied": True}
    assert not req.screen_sent
    assert store.finish(store.claim(req.id), "done") == "done"
    assert not pipe.alive
    with pytest.raises(PermissionError):
        screen.capture()


@pytest.mark.parametrize("started", [True, False])
def test_shutdown_revokes_issued_card(pipe, started):
    screens = SecureScreens()
    with pytest.raises(PermissionError):
        screens.prepare(*KEY, lambda: False)
    screen = screens.prepare(*KEY, lambda: True)
    with pytest.raises(PermissionError):
        screens.prepare(*KEY, lambda: True)
    if started:
        screen.apply(START)
    screens.shutdown()
    with pytest.raises(PermissionError):
        screen.apply(START)
    with pytest.raises(PermissionError):
        screens.prepare(*KEY, lambda: True)
    if started:
        assert not pipe.alive
    else:
        assert not pipe.calls


def test_revocation_during_validation_never_launches(pipe, monkeypatch):
    screens = SecureScreens()
    screen = screens.prepare(*KEY, lambda: True)

    def revoke(origin):
        screen.close()
        return origin

    monkeypatch.setattr(secure_screen_launch, "validate_public_origin", revoke)
    with pytest.raises(PermissionError):
        screen.apply(START)
    assert not pipe.calls


def test_launch_failure_releases_pipe(pipe):
    screens = SecureScreens()
    screen = screens.prepare(*KEY, lambda: True)
    pipe.frame["securityOrigin"] = "null"
    with pytest.raises(PermissionError):
        screen.apply(START)
    assert not pipe.alive
    screen.close()


def test_cancel_during_first_load_interrupts_browser(pipe, monkeypatch):
    loading, stopped = Event(), Event()
    call = pipe.call

    def block(method, *args):
        if method == "Target.createTarget":
            loading.set()
            if not stopped.wait(2):
                raise TimeoutError
            raise PermissionError
        return call(method, *args)

    monkeypatch.setattr(pipe, "call", block)
    monkeypatch.setattr(pipe, "close", stopped.set)
    screens = SecureScreens()
    store = SecureInputs()
    screen = screens.prepare(*KEY, lambda: True)
    req = store.create(profile=KEY[0], session=KEY[1], topic_id="topic", label="인증",
                       mode="screen", focus=screen, live=lambda: True)
    with ThreadPoolExecutor() as pool:
        start = pool.submit(store.screen_action, req, START)
        assert loading.wait(2)
        with pytest.raises(ScreenStale):
            store.screen_action(req, START)
        cancel = pool.submit(store.cancel, req.id)
        assert stopped.wait(1)
        assert cancel.result() and start.result() is None
    assert store.wait(req) == {"status": "cancelled"}
