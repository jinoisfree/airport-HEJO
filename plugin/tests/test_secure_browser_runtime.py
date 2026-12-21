"""시험용 Chromium을 포트 없이 실행해 전용 중계기와의 경계를 검사한다."""

import os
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


def test_requires_explicit_headless_shell():
    with pytest.raises(ValueError):
        runtime.SecureBrowserRuntime("chrome-headless-shell")


def test_private_pipe_lifetime(browser):
    args = browser.call("Browser.getBrowserCommandLine")["arguments"]
    assert "--remote-debugging-pipe" in args
    assert not any(arg.startswith("--remote-debugging-port") for arg in args)
    assert "--use-mock-keychain" in args and "--password-store=basic" in args
    profile = Path(next(arg.split("=", 1)[1] for arg in args if arg.startswith("--user-data-dir=")))
    assert profile.parent.is_dir() and not (profile / "DevToolsActivePort").exists()
    assert browser.alive
    browser.close()
    assert not browser.alive and not profile.parent.exists()
    with pytest.raises(RuntimeError):
        browser.call("Browser.getVersion")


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


def test_unanswered_call_discards_browser(browser, monkeypatch):
    session = _session(browser)
    monkeypatch.setattr(runtime, "_TIMEOUT", 0.3)
    with pytest.raises(RuntimeError, match="통신 실패"):
        browser.call("Runtime.evaluate", {
            "expression": "new Promise(() => {})", "awaitPromise": True,
        }, session)
    assert not browser.alive
