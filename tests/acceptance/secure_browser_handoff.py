"""로컬 페이지 한 곳에만 연결한 실제 격리 브라우저에서 소유권 전환을 검사한다."""

import asyncio
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import SimpleNamespace
from unittest.mock import patch

import pytest

from hejo_app.head import secure_browser_session as sessions
from hejo_app.head.secure_browser_broker import SecureBrowserBroker
from hejo_app.head.secure_screen_protocol import SecureScreens


OPEN = {"action": "open", "url": "https://example.com"}
READ = {"action": "read"}


@pytest.fixture
def site(tmp_path, monkeypatch):
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    state = SimpleNamespace(root=root, visits=[], hits=[], brokers=[], runtimes=[],
                            result=None, navigate=threading.Event(), loaded=threading.Event())

    class Page(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            if self.path not in ("/", "/done") or (self.path == "/done" and state.result is None):
                self.send_error(404)
                return
            state.visits.append(self.path)
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            if self.path == "/done":
                self.wfile.write(b'<!doctype html>' + state.result + b"""
                    <script>onload = () => fetch('/loaded', {method:'POST'});</script>""")
                return
            # 새 문서에서는 사라지는 상태다. AI가 버튼을 누르고 사용자만 입력해야 성공한다.
            self.wfile.write(b"""<!doctype html><style>
                button,input {position:fixed; inset:0; width:100%; height:100%}
                </style><button id="prepare">prepare</button>
                <input hidden type="password" id="field" value="hidden-value">
                <script>
                let ready = false;
                prepare.onclick = () => {
                    ready = true;
                    prepare.remove();
                    field.value = '';
                    field.hidden = false;
                };
                field.oninput = event => {
                    if (ready && event.isTrusted && field.value === 'sample')
                        fetch('/hit', {method:'POST'}).then(response => {
                            if (response.status === 200) location.assign('/done');
                        });
                };
                </script>""")

        def do_POST(self):
            if self.path == "/loaded":
                state.loaded.set()
                self.send_response(204)
            else:
                state.hits.append(self.path)
                move = state.result is not None and state.navigate.wait(5)
                self.send_response(200 if move else 204)
            self.end_headers()

    def local_url(url):
        assert url == OPEN["url"]
        return state.origin

    def local_broker(runtime):
        broker = SecureBrowserBroker(runtime, test_origin=state.origin)
        state.brokers.append(broker)
        state.runtimes.append(runtime)
        return broker

    launch = sessions.secure_screen_launch
    monkeypatch.setattr(launch, "browser_executable", lambda: os.environ["HEJO_TEST_BROWSER"])
    monkeypatch.setattr(launch, "validate_public_url", local_url)
    monkeypatch.setattr(sessions, "SecureBrowserBroker", local_broker)
    with ThreadingHTTPServer(("127.0.0.1", 0), Page) as server:
        state.origin = f"http://127.0.0.1:{server.server_port}"
        worker = threading.Thread(target=server.serve_forever, args=(0.05,))
        worker.start()
        try:
            yield state
        finally:
            state.navigate.set()
            server.shutdown()
            worker.join()


async def exercise_isolated_card(env, topic, authenticate):
    """전용 브라우저의 내부 인계·복귀 회귀 시험. 실제 도구 인계는 browser_direct_control.py에서 검사한다."""
    service = env.runtime.service
    sessions = service.secure_browser_sessions
    [key] = sessions._tabs
    profile, session, owner, revision = key
    assert owner == topic

    def live():
        state = service.head.mem.state()
        return state.profile == profile and state.revision == revision

    screen = await asyncio.to_thread(service.secure_screens.handoff, sessions, key, live, resume_live=live)
    request = service.secure_inputs.create(profile=profile, session=session, topic_id=topic, mode="screen",
                                           label="인증", live=live, focus=screen)
    assert request is not None
    await authenticate(env, topic)
    assert request.done.is_set() and request.state == "done"


def test_only_one_live_delivery_can_take_the_browser(site):
    key = ("profile", "session", "topic", 1)
    tabs, screens = sessions.SecureBrowserSessions(), SecureScreens()

    def live():
        return True

    try:
        assert tabs.execute(key, OPEN, live) == {"status": "ok"}
        [broker] = site.brokers
        previous = broker.connect_ai()
        [target] = previous.tabs()
        [control] = tabs.execute(key, READ, live)["controls"]
        for i in range(len(key)):
            other = list(key)
            other[i] = 2 if i == 3 else "other"
            with pytest.raises(PermissionError):
                screens.handoff(tabs, tuple(other), live)
        with pytest.raises(PermissionError):
            screens.handoff(tabs, key, lambda: False)
        screen = screens.handoff(tabs, key, live)
        with pytest.raises(PermissionError):
            screens.handoff(tabs, key, live)
        for active in (True, False):
            if not active:
                screens.shutdown()
                with pytest.raises(PermissionError):
                    screen.capture()
            with pytest.raises(PermissionError):
                broker.connect_ai()
            with pytest.raises(PermissionError):
                previous.tabs()
            with pytest.raises(PermissionError):
                previous.act(target, {"action": "click", "ref": control["ref"]})
            with pytest.raises(PermissionError):
                tabs.execute(key, READ, live)
        assert not site.hits
    finally:
        screens.shutdown()
        tabs.shutdown()


@pytest.mark.parametrize("method", ["Runtime.evaluate", "Page.captureScreenshot", "Input.insertText"])
def test_tab_channel_never_forwards_browser_commands(site, method):
    tabs = sessions.SecureBrowserSessions()
    key = ("profile", "session", "topic", 1)
    try:
        assert tabs.execute(key, OPEN, lambda: True) == {"status": "ok"}
        [broker] = site.brokers
        client = broker.connect_ai()
        [target] = client.tabs()
        [runtime] = site.runtimes
        with patch.object(runtime, "call", wraps=runtime.call) as forwarded:
            with pytest.raises(PermissionError):
                client.act(target, {"id": 1, "method": method})
            forwarded.assert_not_called()
        assert not site.hits
    finally:
        tabs.shutdown()
