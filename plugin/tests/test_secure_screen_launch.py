"""전용 인증 창의 실행 파일과 초기 HTTPS 출처 검증."""

import socket
import subprocess
from pathlib import Path

import pytest

from hejo_app.head import secure_screen_launch as launch


def test_only_trusted_installed_shell(monkeypatch, tmp_path):
    monkeypatch.setattr(Path, "home", lambda: tmp_path)
    monkeypatch.setattr(launch, "_APPLICATIONS", tmp_path / "system")
    root = tmp_path / "Library" / "Caches" / "ms-playwright"

    def binary(revision):
        path = (root / f"chromium_headless_shell-{revision}"
                / "chrome-headless-shell-mac-arm64" / "chrome-headless-shell")
        path.parent.mkdir(parents=True)
        return path

    old, new, link = map(binary, (99, 100, 101))
    old.touch(mode=0o755)
    new.touch(mode=0o755)
    link.symlink_to(old)
    assert launch.browser_executable() == str(new)
    new.parent.chmod(0o777)
    assert launch.browser_executable() == str(old)
    old.chmod(0o644)
    with pytest.raises(RuntimeError):
        launch.browser_executable()


def test_signed_chrome_preferred_and_rechecked_before_launch(monkeypatch, tmp_path):
    monkeypatch.setattr(launch, "_APPLICATIONS", tmp_path / "system")
    chrome = Path.home() / "Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    chrome.parent.mkdir(parents=True)
    chrome.touch(mode=0o755)
    shell = (Path.home() / "Library/Caches/ms-playwright/chromium_headless_shell-100"
             / "chrome-headless-shell-mac-arm64/chrome-headless-shell")
    shell.parent.mkdir(parents=True)
    shell.touch(mode=0o755)
    results = iter([0, 1, 1])

    def verify(command, **kwargs):
        assert command[0] == "/usr/bin/codesign" and "--verify" in command
        requirement = command[command.index("-R") + 1]
        assert requirement.startswith("=anchor apple generic")
        assert "com.google.Chrome" in requirement and "EQHXZ8M8AV" in requirement
        assert command[-1] == str(chrome.parents[2])
        return subprocess.CompletedProcess(command, next(results))

    monkeypatch.setattr(subprocess, "run", verify)
    selected = launch.browser_executable()
    assert selected == str(chrome)
    with pytest.raises(ValueError):
        launch.validate_executable(selected)
    assert launch.browser_executable() == str(shell)
    chrome.parent.chmod(0o777)
    assert launch.browser_executable() == str(shell)
    chrome.parent.chmod(0o755)
    chrome.unlink()
    chrome.symlink_to(shell)
    assert launch.browser_executable() == str(shell)


@pytest.mark.parametrize("origin", [
    None, "http://example.com", "https://example.com/", "https://example.com:443",
    "https://user@example.com", "https://example.com?", "https://example.com#",
    "https://example.com\n", "https://127.0.0.1", "https://127.1", "https://[::1]",
    "https://localhost", "https://example.local", "https://example..com", "https://0x7f000001",
    "https://example.com\\path", "https://-example.com", "https://example.com.",
])
def test_invalid_origin_never_resolves(monkeypatch, origin):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **kw: pytest.fail("unexpected DNS"))
    with pytest.raises(ValueError):
        launch.validate_public_origin(origin)


def test_origin_checks_all_dns_answers(monkeypatch):
    records = [(socket.AF_INET, socket.SOCK_STREAM, 0, "", ("93.184.216.34", 443))]
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **kw: records)
    assert launch.validate_public_origin("https://EXAMPLE.com") == "https://example.com"
    records.append((socket.AF_INET6, socket.SOCK_STREAM, 0, "", ("::1", 443, 0, 0)))
    with pytest.raises(ValueError):
        launch.validate_public_origin("https://example.com")
    records.clear()
    with pytest.raises(ValueError):
        launch.validate_public_origin("https://example.com")
