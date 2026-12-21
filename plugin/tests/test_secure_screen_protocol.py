"""격리 탭을 인계하고 카드 종료 사유에 따라 복귀하거나 폐기한다."""

from concurrent.futures import ThreadPoolExecutor
from threading import Event

import pytest

from hejo_app.head import secure_browser_session
from hejo_app.head.secure_input import SecureInputs
from hejo_app.head.secure_screen_protocol import ScreenStale, SecureScreens
from test_secure_browser_broker import Pipe


KEY = ("atlas", "session", "topic", 1)
URL = "https://example.com/cart"
CONTROL = "ab" * 32


@pytest.fixture
def opened(monkeypatch):
    pipe = Pipe()
    launch = secure_browser_session.secure_screen_launch
    monkeypatch.setattr(launch, "public_addresses", lambda host: [])
    monkeypatch.setattr(launch, "browser_executable", lambda: "isolated")
    monkeypatch.setattr(secure_browser_session, "SecureBrowserRuntime", lambda executable: pipe)
    sessions = secure_browser_session.SecureBrowserSessions()
    screens = SecureScreens()
    try:
        sessions.execute(KEY, {"action": "open", "url": URL}, lambda: True)
        yield sessions, screens, pipe
    finally:
        sessions.shutdown()
        screens.shutdown()


def test_transfer_existing_redirect_once_and_close_on_done(opened):
    sessions, screens, pipe = opened
    pipe.frame.update(url="https://login.example.com/", securityOrigin="https://login.example.com")
    screen = screens.handoff(sessions, KEY, lambda: True)
    assert screens.blocks_preview("atlas", "topic")
    assert not screens.blocks_preview("atlas", "other")
    with pytest.raises(PermissionError):
        screens.handoff(sessions, KEY, lambda: True)
    store = SecureInputs()
    req = store.create(profile=KEY[0], session=KEY[1], topic_id=KEY[2], label="인증",
                       mode="screen", focus=screen, live=lambda: True)
    assert req.item()["origin"] == "격리 창"
    confirm = store.screen_action(req, None, control=CONTROL)
    assert confirm == {"state": "confirm", "origin": "https://login.example.com",
                       "confirmation_id": confirm["confirmation_id"]}
    assert store.screen_action(req, {"confirmation_id": confirm["confirmation_id"]},
                               control=CONTROL) == {"applied": True}
    assert not req.screen_sent
    assert store.list(KEY[2])[0]["origin"] == "격리 창"
    with pytest.raises(ScreenStale):
        screen.apply({"start": URL})
    assert [args for method, args, _ in pipe.calls if method == "Target.createTarget"] == [{"url": URL}]
    assert store.finish(store.claim(req.id, control=CONTROL), "done") == "done"
    assert not pipe.alive and not screens.blocks_preview("atlas", "topic")
    with pytest.raises(PermissionError):
        screen.capture()
    with pytest.raises(PermissionError):
        sessions.execute(KEY, {"action": "read"}, lambda: True)


@pytest.mark.parametrize("revoke_at_resume", [False, True])
def test_done_rechecks_delivery_and_returns_same_tab(opened, monkeypatch, revoke_at_resume):
    sessions, screens, pipe = opened
    store = SecureInputs()
    req = None
    revoked = Event()

    def authorized():
        return not revoked.is_set()

    screen = screens.handoff(sessions, KEY, lambda: req is None or store.screen_live(req),
                             resume_live=authorized)
    req = store.create(profile=KEY[0], session=KEY[1], topic_id=KEY[2], label="인증",
                       mode="screen", focus=screen, live=authorized)
    call = pipe.call

    def result_page(method, params=None, session_id=None):
        if method == "Page.createIsolatedWorld" and params.get("worldName"):
            return {"executionContextId": 9}
        if method == "Runtime.evaluate":
            return {"result": {"value": True if params.get("returnByValue") else None}}
        if method == "Page.getLayoutMetrics":
            return {"cssVisualViewport": {"clientWidth": 1, "clientHeight": 1}}
        if method == "Page.captureScreenshot":
            return {"data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB"}
        if method == "Target.detachFromTarget" and revoke_at_resume:
            revoked.set()
        return call(method, params, session_id)

    monkeypatch.setattr(pipe, "call", result_page)
    pipe.frame.update(loaderId="result", url="https://example.com/result")
    assert store.screen_action(req, None, control=CONTROL)["frame_id"]
    for action in ({"action": "read"}, {"action": "open", "url": URL}):
        with pytest.raises(PermissionError):
            sessions.execute(KEY, action, authorized)
    assert store.finish(store.claim(req.id, control=CONTROL), "done") == "done"
    assert not screens.blocks_preview("atlas", "topic")
    with pytest.raises(PermissionError):
        screen.capture()
    if revoke_at_resume:
        assert revoked.is_set() and not pipe.alive
        assert not sessions.blocks_preview("atlas", "topic")
        with pytest.raises(PermissionError):
            sessions.execute(KEY, {"action": "read"}, lambda: True)
    else:
        assert sessions.blocks_preview("atlas", "topic")
        assert sessions.execute(KEY, {"action": "read"}, authorized)["text"] == "Next"
        assert [m for m, _, _ in pipe.calls].count("Target.createTarget") == 1


def test_shutdown_revokes_issued_card(opened):
    sessions, screens, pipe = opened
    with pytest.raises(PermissionError):
        screens.handoff(sessions, KEY, lambda: False)
    assert not screens.blocks_preview("atlas", "topic")
    screen = screens.handoff(sessions, KEY, lambda: True)
    screens.shutdown()
    assert not pipe.alive
    with pytest.raises(PermissionError):
        screen.capture()
    with pytest.raises(PermissionError):
        screens.handoff(sessions, KEY, lambda: True)


@pytest.mark.parametrize("reason", ["cancelled", "expired", "failed"])
def test_card_termination_discards_transferred_browser(opened, reason):
    sessions, screens, pipe = opened
    now = 0
    revoked = Event()
    store = SecureInputs(clock=lambda: now)
    screen = screens.handoff(sessions, KEY, lambda: not revoked.is_set())
    req = store.create(profile=KEY[0], session=KEY[1], topic_id=KEY[2], label="인증",
                       mode="screen", focus=screen, live=lambda: not revoked.is_set())
    if reason == "cancelled":
        assert store.cancel(req.id)
    elif reason == "expired":
        now = req.expires
    else:
        revoked.set()
    assert store.get(req.id) is None
    assert store.wait(req) == {"status": reason}
    assert not pipe.alive and not screens.blocks_preview("atlas", "topic")
    assert not sessions.blocks_preview("atlas", "topic")


def test_revocation_after_take_discards_browser(opened, monkeypatch):
    sessions, screens, pipe = opened
    revoked = Event()
    take = sessions.take

    def revoke(key, live):
        assert screens.blocks_preview("atlas", "topic")
        result = take(key, live)
        revoked.set()
        return result

    monkeypatch.setattr(sessions, "take", revoke)
    with pytest.raises(PermissionError):
        screens.handoff(sessions, KEY, lambda: not revoked.is_set())
    assert not pipe.alive and not screens.blocks_preview("atlas", "topic")
    assert not sessions.blocks_preview("atlas", "topic")


@pytest.mark.parametrize("when", ["before", "after"])
def test_ambiguous_tab_cannot_issue_or_confirm(opened, when):
    sessions, screens, pipe = opened
    pipe.frame.update(url="https://login.example.com/", securityOrigin="https://login.example.com")
    if when == "after":
        screen = screens.handoff(sessions, KEY, lambda: True)
        prompt = screen.capture()
    pipe.targets.append({"type": "page", "targetId": "popup"})
    with pytest.raises(PermissionError):
        if when == "before":
            screens.handoff(sessions, KEY, lambda: True)
        else:
            screen.apply({"confirmation_id": prompt["confirmation_id"]})
    assert not pipe.alive


def test_shutdown_interrupts_handoff(opened, monkeypatch):
    sessions, screens, pipe = opened
    attaching, stopped = Event(), Event()
    call = pipe.call

    def block(method, *args):
        if method == "Target.getTargetInfo":
            attaching.set()
            if not stopped.wait(2):
                raise TimeoutError
            raise PermissionError
        return call(method, *args)

    monkeypatch.setattr(pipe, "call", block)
    monkeypatch.setattr(pipe, "close", stopped.set)
    with ThreadPoolExecutor() as pool:
        handoff = pool.submit(screens.handoff, sessions, KEY, lambda: True)
        assert attaching.wait(2)
        screens.shutdown()
        assert stopped.is_set()
        with pytest.raises(PermissionError):
            handoff.result()
    assert not screens.blocks_preview("atlas", "topic")
