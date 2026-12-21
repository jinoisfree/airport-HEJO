"""전달 간의 탭 소유권과 인증 화면 인계. DNS와 브라우저는 대역이다."""

import socket
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import Mock

import pytest

from hejo_app.head import secure_browser_session as sessions


KEY = ("head", "session", "topic", 1)
OPEN = {"action": "open", "url": "https://EXAMPLE.com:443/cart?item=1#step"}
READ = {"action": "read"}


def live():
    return True


@pytest.fixture
def tabs(monkeypatch):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **kw: [
        (socket.AF_INET, socket.SOCK_STREAM, 0, "", ("93.184.216.34", 443)),
    ])
    monkeypatch.setattr(sessions.secure_screen_launch, "browser_executable", lambda: "shell")
    monkeypatch.setattr(sessions, "SecureBrowserRuntime", Mock())
    broker = Mock()
    monkeypatch.setattr(sessions, "SecureBrowserBroker", Mock(return_value=broker))
    client = broker.connect_ai.return_value
    client.open.return_value = "tab"
    client.binding.return_value = ("tab", "initial")
    client.act.return_value = {"status": "ok", "text": "cart"}
    store = sessions.SecureBrowserSessions()
    try:
        yield store, broker, client
    finally:
        store.shutdown()


def test_transfer_current_document_once_across_deliveries(tabs):
    store, broker, client = tabs
    client.binding.side_effect = [RuntimeError(), ("tab", "initial"), ("tab", "current")]
    assert store.execute(KEY, OPEN, live) == {"status": "ok"}
    client.open.assert_called_once_with("https://example.com/cart?item=1#step")
    assert store.blocks_preview("head", "topic")
    assert not store.blocks_preview("head", "elsewhere")
    for index in range(4):
        other = list(KEY)
        other[index] = 2 if index == 3 else "other"
        with pytest.raises(PermissionError):
            store.take(tuple(other), live)
        with pytest.raises(PermissionError):
            store.execute(tuple(other), READ, live)
    with pytest.raises(PermissionError):
        store.execute(KEY, OPEN, live)
    for action in [READ, {"action": "click", "ref": "item"}, {"action": "scroll", "delta": 90}]:
        assert store.execute(KEY, action, lambda: True) == {"status": "ok", "text": "cart"}
        client.act.assert_called_with("tab", action)
    tab, binding = store.take(KEY, lambda: True)
    assert tab.broker is broker and binding == ("tab", "current")
    assert store.blocks_preview("head", "topic")
    with pytest.raises(PermissionError):
        store.take(KEY, live)
    for action in (OPEN, READ):
        with pytest.raises(PermissionError):
            store.execute(KEY, action, live)
    store.return_idle(KEY, tab)
    assert not store.release(KEY, tab)
    with pytest.raises(PermissionError):
        store.return_idle(KEY, tab)
    assert store.execute(KEY, READ, live)["text"] == "cart"
    client.act.assert_called_with("tab", READ)
    client.open.assert_called_once()
    store.shutdown()
    broker.shutdown.assert_called_once()


def test_return_after_shutdown_or_during_a_new_handoff_is_rejected(tabs):
    store, broker, _ = tabs
    store.execute(KEY, OPEN, live)
    old, _ = store.take(KEY, live)
    store.return_idle(KEY, old)
    current, _ = store.take(KEY, live)
    assert not store.release(KEY, old)
    with pytest.raises(PermissionError):
        store.return_idle(KEY, old)
    with pytest.raises(PermissionError):
        store.execute(KEY, READ, live)
    store.shutdown()
    with pytest.raises(PermissionError):
        store.return_idle(KEY, current)
    broker.shutdown.assert_called_once()


@pytest.mark.parametrize("url", [
    "http://example.com", "https://user@example.com/", "https://localhost/path",
    "https://example.com:444", "https://127.0.0.1", "https://example.com\\@localhost",
    "https://example.com/\n", "https://example.com%2F", "file:///cart",
])
def test_invalid_destination_cannot_launch(tabs, url):
    store, _, _ = tabs
    with pytest.raises(ValueError):
        store.execute(KEY, dict(OPEN, url=url), live)
    sessions.SecureBrowserRuntime.assert_not_called()
    assert not store.blocks_preview("head", "topic")


def test_revocation_during_dns_blocks_launch(tabs, monkeypatch):
    store, _, _ = tabs
    revoked = Event()
    monkeypatch.setattr(sessions.secure_screen_launch, "public_addresses", lambda host: revoked.set())
    with pytest.raises(PermissionError):
        store.execute(KEY, OPEN, lambda: not revoked.is_set())
    sessions.SecureBrowserRuntime.assert_not_called()


@pytest.mark.parametrize("resumed", [False, True])
def test_idle_reaps_without_another_request_and_caps_launches(tabs, monkeypatch, resumed):
    store, broker, _ = tabs
    closed = Event()
    broker.shutdown.side_effect = closed.set
    monkeypatch.setattr(sessions, "_IDLE_SECONDS", 0.15)
    monkeypatch.setattr(sessions, "_MAX_SESSIONS", 1)
    store.execute(KEY, OPEN, live)
    if resumed:
        tab, _ = store.take(KEY, live)
        with pytest.raises(PermissionError):
            store.execute(("head", "session", "other", 1), OPEN, live)
        store.return_idle(KEY, tab)
    with pytest.raises(PermissionError):
        store.execute(("head", "session", "other", 1), OPEN, live)
    assert closed.wait(2)
    with pytest.raises(PermissionError):
        store.take(KEY, live)
    sessions.SecureBrowserRuntime.assert_called_once()


def test_no_concurrent_transfer_or_observation_after_shutdown(tabs):
    store, broker, client = tabs
    started, release = Event(), Event()

    def observe(target, args):
        started.set()
        assert release.wait(2)
        return {"text": "result"}

    store.execute(KEY, OPEN, live)
    client.act.side_effect = observe
    with ThreadPoolExecutor(max_workers=1) as pool:
        reading = pool.submit(store.execute, KEY, READ, live)
        try:
            assert started.wait(2)
            with pytest.raises(PermissionError):
                store.take(KEY, live)
            with pytest.raises(PermissionError):
                store.execute(KEY, READ, live)
            store.shutdown()
        finally:
            release.set()
        with pytest.raises(PermissionError):
            reading.result()
    broker.shutdown.assert_called_once()
    with pytest.raises(PermissionError):
        store.execute(KEY, OPEN, live)


def test_lost_authority_during_binding_destroys_tab(tabs):
    store, broker, client = tabs
    store.execute(KEY, OPEN, live)
    revoked = Event()
    client.binding.side_effect = lambda target: revoked.set() or (target, "current")
    with pytest.raises(PermissionError):
        store.take(KEY, lambda: not revoked.is_set())
    broker.shutdown.assert_called_once()
    with pytest.raises(PermissionError):
        store.execute(KEY, READ, live)
