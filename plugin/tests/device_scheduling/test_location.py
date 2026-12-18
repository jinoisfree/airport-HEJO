import pytest

from hejo_app import device_isolation
from hejo_app.device_scheduling import choose_location


@pytest.mark.parametrize("op", ["command", "read", "write", "observe", "click", "type"])
def test_isolated_never_falls_back_to_users_device(op, monkeypatch):
    monkeypatch.setattr(device_isolation, "available", lambda: False)
    assert choose_location(op, "isolated") is None


@pytest.mark.parametrize("workspace", ["auto", "desktop"])
def test_explicit_device_operations_only(workspace):
    for op in ("read", "write", "command"):
        assert choose_location(op, workspace) == "local"
    for op in ("observe", "click", "type"):
        assert choose_location(op, workspace) == "desktop"
    assert choose_location("chat", workspace) is None


def test_unknown_workspace_cannot_target_user_desktop():
    assert choose_location("click", "unknown") is None
