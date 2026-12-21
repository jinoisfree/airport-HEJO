"""독점권 전환 전후에 실제 pipe에 전달될 호출을 검사한다."""

import os
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest

from hejo_app.head.secure_browser_broker import SecureBrowserBroker
from hejo_app.head.secure_browser_runtime import SecureBrowserRuntime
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
        self.targets = []

    def call(self, method, params=None, session_id=None):
        assert self.alive
        self.calls.append((method, params, session_id))
        if method == "Target.createTarget":
            self.targets.append({"type": "page", "targetId": "page", "url": _ORIGIN})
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
        if method == "Page.createIsolatedWorld":
            assert params == {"frameId": "page"}
            return {"executionContextId": 7}
        if method == "Runtime.callFunctionOn":
            assert params["executionContextId"] == 7
            value = True if params["arguments"] else {"text": "Next", "labels": ["Next"]}
            return {"result": {"value": value}}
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
    assert {name for name in dir(ai) if not name.startswith("_")} == {"open", "tabs", "binding", "act"}
    binding = ai.binding(page)
    assert binding == ("page", "doc")
    token = broker.acquire(binding)
    assert [method for method, _, _ in pipe.calls].count("Target.detachFromTarget") == 2
    before = len(pipe.calls)
    for action in (ai.tabs, other.tabs, broker.connect_ai, lambda: ai.binding(page),
                   lambda: ai.act(page, {"action": "read"}),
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


def test_resume_grants_only_fresh_handles_and_controls():
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai, other = broker.connect_ai(), broker.connect_ai()
    page = ai.open(_ORIGIN)
    old = ai.act(page, {"action": "read"})["controls"][0]["ref"]
    token = broker.acquire(ai.binding(page))
    broker.user_cdp(token, "Target.attachToTarget", {"targetId": page, "flatten": True})
    pipe.frame["loaderId"] = "return"
    before = len(pipe.calls)
    broker.resume(token, (page, "return"))
    assert pipe.calls[before][0] == "Target.detachFromTarget"
    before = len(pipe.calls)
    for action in (ai.tabs, other.tabs, lambda: ai.binding(page), lambda: ai.open(_ORIGIN),
                   lambda: other.act(page, {"action": "read"}),
                   lambda: broker.user_cdp(token, "Page.captureScreenshot"),
                   lambda: broker.resume(token, (page, "return")), lambda: broker.close(token)):
        with pytest.raises(PermissionError):
            action()
    assert len(pipe.calls) == before
    fresh = broker.connect_ai()
    assert fresh.binding(page) == (page, "return")
    new = fresh.act(page, {"action": "read"})["controls"][0]["ref"]
    assert new != old
    before = len(pipe.calls)
    with pytest.raises(PermissionError):
        fresh.act(page, {"action": "click", "ref": old})
    assert len(pipe.calls) == before


@pytest.mark.parametrize("restored", ["doc", "other-auth"])
def test_restored_authentication_document_is_never_read(restored):
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    page = ai.open(_ORIGIN)
    token = broker.acquire(ai.binding(page))
    for document in ("other-auth", "return"):
        pipe.frame["loaderId"] = document
        broker.user_cdp(token, "Page.getFrameTree", None, "session")
    broker.resume(token, (page, "return"))
    fresh = broker.connect_ai()
    assert fresh.binding(page) == (page, "return")
    pipe.frame["loaderId"] = restored
    with pytest.raises(PermissionError):
        fresh.act(page, {"action": "read"})
    assert not any(method == "Runtime.callFunctionOn" for method, *_ in pipe.calls)


@pytest.mark.parametrize("change", ["same", "wrong", "popup", "different_tab", "detach"])
def test_resume_rejects_unverified_document_and_discards_browser(change, monkeypatch):
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    binding = ai.binding(ai.open(_ORIGIN))
    token = broker.acquire(binding)
    pipe.frame["loaderId"] = "return"
    expected = ("page", "return")
    if change == "same":
        pipe.frame["loaderId"] = "doc"
        expected = binding
    elif change == "wrong":
        pipe.frame["loaderId"] = "other"
    elif change == "popup":
        pipe.targets.append({"type": "page", "targetId": "popup"})
    elif change == "different_tab":
        expected = ("other", "return")
    else:
        broker.user_cdp(token, "Target.attachToTarget", {"targetId": "page", "flatten": True})

        def fail_detach(method, *args):
            assert method == "Target.detachFromTarget"
            raise PermissionError

        monkeypatch.setattr(pipe, "call", fail_detach)
    with pytest.raises(PermissionError):
        broker.resume(token, expected)
    assert not pipe.alive
    with pytest.raises(PermissionError):
        broker.connect_ai()
    with pytest.raises(PermissionError):
        broker.user_cdp(token, "Page.captureScreenshot")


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


@pytest.mark.parametrize("args", [
    {"action": "read", "expression": "document.cookie"}, {"action": "click", "ref": "button"},
    {"action": "Runtime.evaluate"}, {"action": "scroll", "delta": 801},
    {"action": "scroll", "delta": True}, {"action": "scroll", "delta": 0},
    {"action": "scroll", "delta": -1.5}, {"action": "scroll", "delta": 1, "x": 0},
])
def test_only_fixed_operations_reach_browser(args):
    pipe = Pipe()
    ai = SecureBrowserBroker(pipe).connect_ai()
    page = ai.open(_ORIGIN)
    before = len(pipe.calls)
    with pytest.raises(PermissionError):
        ai.act(page, args)
    assert len(pipe.calls) == before


@pytest.mark.parametrize("change", ["document", "popup", "read", "scroll", "click"])
def test_click_requires_latest_unused_control_in_unique_document(change):
    pipe = Pipe()
    ai = SecureBrowserBroker(pipe).connect_ai()
    page = ai.open(_ORIGIN)
    ref = ai.act(page, {"action": "read"})["controls"][0]["ref"]
    click = {"action": "click", "ref": ref}
    if change == "document":
        pipe.frame["loaderId"] = "replacement"
    elif change == "popup":
        pipe.targets.append({"type": "page", "targetId": "popup", "url": "about:blank"})
    elif change == "read":
        assert ai.act(page, {"action": "read"})["controls"][0]["ref"] != ref
    elif change == "scroll":
        assert ai.act(page, {"action": "scroll", "delta": -800}) == {"status": "ok"}
    else:
        assert ai.act(page, click) == {"status": "ok"}
    before = len(pipe.calls)
    with pytest.raises(PermissionError):
        ai.act(page, click)
    assert not any(method == "Runtime.callFunctionOn" for method, *_ in pipe.calls[before:])


def test_snapshot_detach_required_before_handoff(monkeypatch):
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    page = ai.open(_ORIGIN)
    binding = ai.binding(page)
    ai.act(page, {"action": "read"})
    call = pipe.call

    def fail_detach(method, *args):
        if method == "Target.detachFromTarget":
            raise RuntimeError
        assert method != "Target.attachToTarget"
        return call(method, *args)

    monkeypatch.setattr(pipe, "call", fail_detach)
    with pytest.raises(RuntimeError):
        broker.acquire(binding)
    assert not pipe.alive


@pytest.mark.parametrize("before", [True, False])
def test_popup_prevents_handoff_or_screen_access(before):
    pipe = Pipe()
    broker = SecureBrowserBroker(pipe)
    ai = broker.connect_ai()
    binding = ai.binding(ai.open(_ORIGIN))
    if not before:
        token = broker.acquire(binding)
    pipe.targets.append({"type": "page", "targetId": "popup", "url": "about:blank"})
    with pytest.raises(PermissionError):
        if before:
            broker.acquire(binding)
        else:
            broker.user_cdp(token, "Target.getTargets")
    assert not pipe.alive


@pytest.fixture
def local_browser():
    executable = os.environ.get("HEJO_TEST_BROWSER")
    if not executable:
        pytest.skip("시험용 Chromium 미지정")

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            if self.path == "/return":
                self.wfile.write(b"<p>Returned</p><button>Continue</button>")
                return
            self.wfile.write(b"""
                <input value=private><textarea>private</textarea><div contenteditable>private</div>
                <div hidden>private</div><pre>private</pre><p>OTP 123456</p>
                <form action="javascript:void(0)"><button>Bad</button></form>
                <p>This is an ordinary line of visible text.</p>
                <button onclick="this.textContent='Done'">Next</button>
                <a href="javascript:void(0)">Bad</a><a href="/path?private">Link</a>
                <div style="height:700px"></div><div>Bottom</div>
            """)

    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        origin = f"http://127.0.0.1:{server.server_port}"
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        runtime = SecureBrowserRuntime(executable)
        try:
            broker = SecureBrowserBroker(runtime, test_origin=origin)
            ai = broker.connect_ai()
            target = ai.open(origin)
            deadline = time.monotonic() + 5
            while True:
                try:
                    ai.binding(target)
                    break
                except RuntimeError:
                    if time.monotonic() > deadline:
                        raise
                    time.sleep(0.05)
            yield runtime, broker, ai, target
        finally:
            runtime.close()
            server.shutdown()
            worker.join()


def test_chromium_limited_read_click_scroll_and_revoke(local_browser):
    _, broker, ai, target = local_browser
    result = ai.act(target, {"action": "read"})
    assert [control["label"] for control in result["controls"]] == ["Next", "Link"]
    assert "ordinary line" in result["text"]
    assert "private" not in str(result) and "123456" not in result["text"]
    click = {"action": "click", "ref": result["controls"][0]["ref"]}
    assert ai.act(target, click) == {"status": "ok"}
    assert "Done" in ai.act(target, {"action": "read"})["text"]
    assert ai.act(target, {"action": "scroll", "delta": 800}) == {"status": "ok"}
    assert "Bottom" in ai.act(target, {"action": "read"})["text"]
    assert ai.act(target, {"action": "scroll", "delta": -800}) == {"status": "ok"}
    ai.act(target, {"action": "read"})
    token = broker.acquire(ai.binding(target))
    with pytest.raises(PermissionError):
        ai.act(target, {"action": "read"})
    broker.close(token)


def test_chromium_replaced_identical_button_denied(local_browser):
    runtime, _, ai, target = local_browser
    ref = ai.act(target, {"action": "read"})["controls"][0]["ref"]
    session = runtime.call("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]
    runtime.call("Runtime.evaluate", {
        "expression": "const b=document.querySelector('button[onclick]');b.replaceWith(b.cloneNode(true))",
    }, session)
    runtime.call("Target.detachFromTarget", {"sessionId": session})
    with pytest.raises(PermissionError):
        ai.act(target, {"action": "click", "ref": ref})


def test_chromium_resume_on_replaced_document(local_browser):
    _, broker, ai, target = local_browser
    ai.act(target, {"action": "read"})
    token = broker.acquire(ai.binding(target))
    session = broker.user_cdp(token, "Target.attachToTarget", {
        "targetId": target, "flatten": True,
    })["sessionId"]
    loader = broker.user_cdp(token, "Page.navigate", {
        "url": broker.requested_origin + "/return",
    }, session)["loaderId"]
    deadline = time.monotonic() + 5
    while True:
        frame = broker.user_cdp(token, "Page.getFrameTree", None, session)["frameTree"]["frame"]
        if frame["loaderId"] == loader and broker.user_cdp(token, "Runtime.evaluate", {
            "expression": "document.readyState",
        }, session)["result"]["value"] == "complete":
            break
        assert time.monotonic() < deadline
        time.sleep(0.05)
    broker.resume(token, (target, loader))
    with pytest.raises(PermissionError):
        ai.act(target, {"action": "read"})
    fresh = broker.connect_ai()
    assert fresh.tabs() == [target]
    assert "Returned" in fresh.act(target, {"action": "read"})["text"]
