import json
import os

import pytest

from hejo_app import device_isolation as isolation


@pytest.fixture
def helper(tmp_path, monkeypatch):
    path = tmp_path.resolve() / "WorkspaceWindow"
    path.touch(mode=0o700)
    monkeypatch.setattr(isolation.sys, "platform", "darwin")
    monkeypatch.setenv("HEJO_WINDOW_EXECUTABLE", str(path))
    monkeypatch.setenv("HEJO_WINDOW_TARGETS", '{"notes":"https://example.com/notes"}')
    monkeypatch.delenv("HEJO_DISABLE_DEVICE", raising=False)
    return path


def test_private_helper_and_exact_mapping(helper, monkeypatch):
    assert isolation.resolve("notes") == (helper, "https://example.com/notes")
    assert isolation.resolve("https://example.com/notes") is None
    assert isolation.resolve("Notes") is None
    monkeypatch.setenv("HEJO_DISABLE_DEVICE", "1")
    assert not isolation.available()
    monkeypatch.delenv("HEJO_DISABLE_DEVICE")
    helper.chmod(0o777)
    assert not isolation.available()
    helper.chmod(0o700)
    link = helper.with_suffix(".link")
    link.symlink_to(helper)
    monkeypatch.setenv("HEJO_WINDOW_EXECUTABLE", os.fspath(link))
    assert not isolation.available()


@pytest.mark.parametrize("address", [
    "file:///tmp/file", "https://example.com@other.example.com",
    "http://example.com", "https://example.com/?q=1", "https://example.com/#x",
    "https://example.com:99999", "https:///path", "javascript:alert(1)", None,
])
def test_bad_targets_fail_closed(helper, monkeypatch, address):
    monkeypatch.setenv("HEJO_WINDOW_TARGETS", json.dumps({"notes": address}))
    assert not isolation.available()


def test_no_ambiguous_configuration(helper, monkeypatch):
    monkeypatch.setenv("HEJO_WINDOW_TARGETS", '{"x":"https://example.com","x":"https://example.com"}')
    assert not isolation.available()
