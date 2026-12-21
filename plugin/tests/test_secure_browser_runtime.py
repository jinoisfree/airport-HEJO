"""시험용 Chromium을 포트 없이 실행해 전용 중계기와의 경계를 검사한다."""

import os
import socket
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest

from hejo_app.head import secure_browser_runtime as runtime


@pytest.fixture
def browser():
    executable = os.environ.get("HEJO_TEST_BROWSER")
    if not executable:
        pytest.skip("시험용 Chromium 미지정. 실제 파이프 시험 미실행")
    instance = runtime.SecureBrowserRuntime(executable)
    try:
        yield instance
    finally:
        instance.close()


def _session(browser):
    pages = [target for target in browser.call("Target.getTargets")["targetInfos"]
             if target["type"] == "page"]
    assert len(pages) == 1 and pages[0]["url"] == "about:blank"
    return browser.call("Target.attachToTarget", {
        "targetId": pages[0]["targetId"], "flatten": True,
    })["sessionId"]


def test_requires_trusted_executable(tmp_path):
    with pytest.raises(ValueError):
        runtime.SecureBrowserRuntime("chrome-headless-shell")
    rogue = tmp_path / "Google Chrome"
    rogue.touch(mode=0o755)
    with pytest.raises(ValueError):
        runtime.SecureBrowserRuntime(str(rogue))


def test_full_browser_uses_private_headless_profile_even_on_launch_failure(tmp_path, monkeypatch):
    binary = tmp_path / "Chromium.app/Contents/MacOS/Chromium"
    binary.parent.mkdir(parents=True)
    binary.touch(mode=0o755)
    homes = []

    def fail(args, *, env, cwd, **kwargs):
        assert "--headless=new" in args and "--remote-debugging-pipe" in args
        assert "--incognito" in args and "--use-mock-keychain" in args
        assert not any(arg.startswith("--remote-debugging-port") for arg in args)
        assert cwd == env["HOME"] == env["TMPDIR"]
        assert f"--user-data-dir={cwd}/profile" in args
        assert Path(cwd).is_dir() and not Path(cwd).stat().st_mode & 0o077
        homes.append(Path(cwd))
        raise OSError

    monkeypatch.setattr(runtime.subprocess, "Popen", fail)
    for _ in range(2):
        with pytest.raises(OSError):
            runtime.SecureBrowserRuntime(str(binary))
    assert homes[0] != homes[1] and not any(home.exists() for home in homes)


def test_private_pipe_lifetime(browser):
    args = browser.call("Browser.getBrowserCommandLine")["arguments"]
    assert "--remote-debugging-pipe" in args
    assert "--proxy-bypass-list=<-loopback>" in args
    assert any(flag.startswith("--proxy-server=http://127.0.0.1:") for flag in args)
    assert not any(arg.startswith("--remote-debugging-port") for arg in args)
    assert "--use-mock-keychain" in args and "--password-store=basic" in args
    profile = Path(next(arg.split("=", 1)[1] for arg in args if arg.startswith("--user-data-dir=")))
    assert profile.parent.is_dir() and not (profile / "DevToolsActivePort").exists()
    assert browser.alive
    browser.close()
    assert not browser.alive and not profile.parent.exists()
    with pytest.raises(RuntimeError):
        browser.call("Browser.getVersion")


def test_exited_browser_still_disposes_profile_on_group_permission_error(browser, monkeypatch):
    home = Path(browser._home.name)
    kill = os.killpg

    def exited(group, sig):
        kill(group, sig)
        browser._process.wait(timeout=5)
        raise PermissionError

    monkeypatch.setattr(os, "killpg", exited)
    browser.close()
    assert not home.exists()


def test_proxy_rechecks_dns_before_each_tunnel(monkeypatch):
    proxy = runtime._PublicProxy()
    answers = iter(("93.184.216.34", "127.0.0.1"))
    connected = []
    upstream, peer = socket.socketpair()

    def resolve(*args, **kwargs):
        return [(socket.AF_INET, socket.SOCK_STREAM, 0, "", (next(answers), 443))]

    def dial(address, timeout):
        connected.append(address)
        return upstream

    monkeypatch.setattr(socket, "getaddrinfo", resolve)
    monkeypatch.setattr(socket, "create_connection", dial)
    try:
        for allowed in (True, False):
            with socket.socket() as client:
                client.settimeout(2)
                client.connect(proxy.server_address)
                client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
                if allowed:
                    assert client.recv(1024).startswith(b"HTTP/1.1 200")
                    peer.sendall(b"payload")
                    assert client.recv(1024) == b"payload"
                else:
                    assert client.recv(1024) == b""
        assert connected == [("93.184.216.34", 443)]
    finally:
        proxy.close()
        peer.close()
        upstream.close()


def test_concurrent_calls_skip_events_and_keep_responses_separate(browser):
    session = _session(browser)
    browser.call("Runtime.enable", session_id=session)

    def evaluate(index):
        return browser.call("Runtime.evaluate", {
            "expression": f"console.log('event'); '{index}'.repeat(100000)",
        }, session)["result"]["value"]

    with ThreadPoolExecutor(max_workers=4) as pool:
        assert list(pool.map(evaluate, range(8))) == [str(i) * 100000 for i in range(8)]
    with pytest.raises(RuntimeError) as refused:
        browser.call("Synthetic.private", session_id=session)
    assert "Synthetic" not in str(refused.value)


def test_local_fixture_blocks_external_tunnels(monkeypatch):
    proxy = runtime._PublicProxy()
    proxy.test_port = 12345
    lookups = []
    monkeypatch.setattr(runtime, "public_addresses", lambda host: lookups.append(host) or [])
    try:
        with socket.socket() as client:
            client.settimeout(2)
            client.connect(proxy.server_address)
            client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
            assert client.recv(1024) == b""
        assert lookups == []
    finally:
        proxy.close()


def test_unanswered_call_discards_browser(browser, monkeypatch):
    session = _session(browser)
    monkeypatch.setattr(runtime, "_TIMEOUT", 0.3)
    with pytest.raises(RuntimeError, match="통신 실패"):
        browser.call("Runtime.evaluate", {
            "expression": "new Promise(() => {})", "awaitPromise": True,
        }, session)
    assert not browser.alive
