import pytest

from hejo_app import device_isolation
from hejo_app.device_scheduling import choose_location


@pytest.mark.parametrize("workspace", ["auto", "isolated"])
@pytest.mark.parametrize("op", ["observe", "click", "type"])
def test_missing_window_never_falls_back_to_desktop(workspace, op, monkeypatch):
    monkeypatch.setattr(device_isolation, "available", lambda: False)
    assert choose_location(op, workspace, bound_workspace=workspace) is None


@pytest.mark.parametrize("workspace,local", [("auto", "local"), ("desktop", "local"), ("isolated", None)])
def test_unnegotiated_sender_cannot_request_gui(workspace, local, monkeypatch):
    monkeypatch.setattr(device_isolation, "available", lambda: True)
    for op in ("read", "write", "command"):
        assert choose_location(op, workspace) == local
    for op in ("observe", "click", "type"):
        assert choose_location(op, workspace) is None


@pytest.mark.parametrize("workspace", ["auto", "desktop", "isolated"])
def test_poll_cannot_reassign_an_existing_delivery(workspace, monkeypatch):
    monkeypatch.setattr(device_isolation, "available", lambda: True)
    for bound in ("auto", "desktop", "isolated", "unknown", ""):
        if bound != workspace:
            for op in ("command", "read", "write", "observe", "click", "type"):
                assert choose_location(op, workspace, bound_workspace=bound) is None
