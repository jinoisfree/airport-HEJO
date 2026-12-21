"""독점권 전환 전후에 실제 pipe에 전달될 호출을 검사한다."""

import threading
from concurrent.futures import ThreadPoolExecutor

import pytest

from hejo_app.head.secure_browser_broker import SecureBrowserBroker
from hejo_app.head.secure_screen import SecureScreen
from hejo_app.head.secure_screen_protocol import ScreenStale


_ORIGIN = "https://example.com"


class Pipe:
    def __init__(self):
        self.alive = True
        self.calls = []
        self.frame = {
            "id": "page", "loaderId": "doc", "url": _ORIGIN + "/login", "securityOrigin": _ORIGIN,
        }
        self.targets = [{"type": "page", "targetId": "page", "url": _ORIGIN}]

    def call(self, method, params=None, session_id=None):
        assert self.alive
        self.calls.append((method, params, session_id))
        if method == "Target.createTarget":
            return {"targetId": "page"}
        if method == "Target.getTargets":
            return {"targetInfos": self.targets}
        if method == "Target.getTargetInfo":
            return {"targetInfo": self.targets[0]}
        if method == "Target.attachToTarget":
            assert params == {"targetId": "page", "flatten": True}
            return {"sessionId": "session"}
        if method == "Page.getFrameTree":
            assert session_id == "session"
            return {"frameTree": {"frame": self.frame}}
        if method == "Target.detachFromTarget":
            assert params == {"sessionId": "session"}
            return {}
        if method == "Page.captureScreenshot":
            return {"data": "private"}
        raise RuntimeError

    def close(self):
        self.alive = False


def test_no_raw_commands_or_subscriptions_and_no_reentry():
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    other = broker.connect_ai()
    page = ai.open(_ORIGIN)
    assert ai.tabs() == ["page"]
    assert {name for name in dir(ai) if not name.startswith("_")} == {"open", "tabs", "binding"}
    binding = ai.binding(page)
    assert binding == ("page", "doc")
    token = broker.acquire(binding)
    assert [method for method, _, _ in pipe.calls].count("Target.detachFromTarget") == 2
    before = len(pipe.calls)
    for action in (ai.tabs, other.tabs, broker.connect_ai, lambda: ai.binding(page),
                   lambda: ai.open(_ORIGIN), lambda: broker.acquire(binding),
                   lambda: broker.user_cdp("wrong", "Page.captureScreenshot"),
                   lambda: broker.close("wrong")):
        with pytest.raises(PermissionError):
            action()
    assert len(pipe.calls) == before
    assert broker.user_cdp(token, "Page.captureScreenshot", {}, "session") == {"data": "private"}
    broker.close(token)
    assert not pipe.alive
    with pytest.raises(PermissionError):
        broker.user_cdp(token, "Page.captureScreenshot")
    with pytest.raises(PermissionError):
        broker.connect_ai()


@pytest.mark.parametrize("url", [
    "javascript:void(0)", "file://example.com", "http://example.com", "https://user@example.com",
    "https://example.com\\@example.com", "https://example.com\n", "http://127.0.0.1:12345",
])
def test_invalid_open_never_reaches_pipe(url):
    pipe = Pipe()
    with pytest.raises(PermissionError):
        SecureBrowserBroker(pipe).connect_ai().open(url)
    assert not pipe.calls


def test_loopback_test_origin_exact_match_only():
    origin = "http://127.0.0.1:12345"
    pipe = Pipe()
    with pytest.raises(ValueError):
        SecureBrowserBroker(pipe, test_origin="http://example.com")
    with pytest.raises(PermissionError):
        SecureBrowserBroker(pipe, test_origin=origin).connect_ai().open("http://127.0.0.1:12346")
    assert not pipe.calls
    pipe.frame.update(url=origin + "/login", securityOrigin=origin)
    ai = SecureBrowserBroker(pipe, test_origin=origin).connect_ai()
    assert ai.binding(ai.open(origin)) == ("page", "doc")


@pytest.mark.parametrize("change", [
    {"loaderId": "other"}, {"id": "other"}, {"parentId": "page"},
    {"url": "https://other.example.com/"}, {"securityOrigin": "null"},
    {"unreachableUrl": _ORIGIN},
])
def test_acquisition_rechecks_top_document_and_discards_uncertain_browser(change):
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    binding = ai.binding(ai.open(_ORIGIN))
    pipe.frame.update(change)
    with pytest.raises(PermissionError):
        broker.acquire(binding)
    assert not pipe.alive
    with pytest.raises(PermissionError):
        ai.tabs()


@pytest.mark.parametrize("blank", ["about:blank", ":", ""])
def test_blank_document_can_be_checked_again(blank):
    pipe = Pipe()
    ai = SecureBrowserBroker(pipe).connect_ai()
    page = ai.open(_ORIGIN)
    pipe.frame.update(url=blank)
    with pytest.raises(RuntimeError):
        ai.binding(page)
    pipe.frame.update(url=_ORIGIN)
    assert ai.binding(page) == ("page", "doc")


def test_acquisition_waits_for_outstanding_detach(monkeypatch):
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    page = ai.open(_ORIGIN)
    waiting = threading.Event()
    release = threading.Event()
    call = pipe.call

    def delayed(method, *args):
        if method == "Target.detachFromTarget":
            waiting.set()
            assert release.wait(3)
        return call(method, *args)

    monkeypatch.setattr(pipe, "call", delayed)
    with ThreadPoolExecutor(2) as pool:
        pending = pool.submit(ai.binding, page)
        assert waiting.wait(2)
        acquired = pool.submit(broker.acquire, ("page", "doc"))
        try:
            assert broker._revoked.wait(2)
            with pytest.raises(PermissionError):
                broker.connect_ai()
            assert not acquired.done()
        finally:
            release.set()
        assert pending.result() == ("page", "doc")
        broker.close(acquired.result())


def test_failed_user_call_is_terminal():
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    token = broker.acquire(ai.binding(ai.open(_ORIGIN)))
    with pytest.raises(RuntimeError):
        broker.user_cdp(token, "unavailable")
    assert not pipe.alive
    with pytest.raises(PermissionError):
        broker.user_cdp(token, "Page.captureScreenshot")


def test_initial_redirect_locks_until_latest_document_is_confirmed():
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    page = ai.open(_ORIGIN)
    other = "https://other.example.com"
    pipe.frame.update(url=other + "/login?private", securityOrigin=other)
    screen = SecureScreen(broker, ai.binding(page), lambda: True, approved_origin=_ORIGIN)
    first = screen.capture()
    assert first == {"state": "confirm", "origin": other, "confirmation_id": first["confirmation_id"]}
    with pytest.raises(ScreenStale):
        screen.apply({"frame_id": first["confirmation_id"], "scroll": 100})
    current = screen.capture()
    with pytest.raises(ScreenStale):
        screen.apply({"confirmation_id": first["confirmation_id"]})
    pipe.frame["loaderId"] = "reload"
    with pytest.raises(ScreenStale):
        screen.apply({"confirmation_id": current["confirmation_id"]})
    assert screen.origin == _ORIGIN
    confirmation = {"confirmation_id": screen.capture()["confirmation_id"]}
    screen.apply(confirmation)
    assert screen.origin == other
    with pytest.raises(ScreenStale):
        screen.apply(confirmation)
    pipe.frame.update(url=_ORIGIN, securityOrigin=_ORIGIN, loaderId="return")
    assert screen.capture()["state"] == "confirm"
    pipe.frame.update(url="http://example.com/", securityOrigin="http://example.com")
    with pytest.raises(PermissionError):
        screen.capture()
    assert not any(method.startswith("Input.") or method == "Page.captureScreenshot"
                   for method, _, _ in pipe.calls)
    screen.close()
