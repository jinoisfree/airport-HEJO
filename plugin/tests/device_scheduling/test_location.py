import pytest

from hejo_app.device_scheduling import choose_location


@pytest.mark.parametrize(
    "op,auto,desktop,isolated",
    [
        ("command", "local", "local", None),
        ("read", "local", "local", None),
        ("write", "local", "local", None),
        ("observe", None, "desktop", None),
        ("click", None, "desktop", None),
        ("type", None, "desktop", None),
        ("chat", None, None, None),
    ],
)
def test_routing_with_matching_modes(op, auto, desktop, isolated):
    assert choose_location(op, "auto", bound_workspace="auto") == auto
    assert choose_location(op, "desktop", bound_workspace="desktop") == desktop
    assert choose_location(op, "isolated", bound_workspace="isolated") == isolated
    assert choose_location(op, "unknown", bound_workspace="unknown") is None


@pytest.mark.parametrize("workspace,local", [("auto", "local"), ("desktop", "local"), ("isolated", None)])
def test_unnegotiated_sender_cannot_request_gui(workspace, local):
    for op in ("read", "write", "command"):
        assert choose_location(op, workspace) == local
    for op in ("observe", "click", "type"):
        assert choose_location(op, workspace) is None


@pytest.mark.parametrize("workspace", ["auto", "desktop", "isolated"])
def test_poll_cannot_reassign_an_existing_delivery(workspace):
    for bound in ("auto", "desktop", "isolated", "unknown", ""):
        if bound != workspace:
            for op in ("command", "read", "write", "observe", "click", "type"):
                assert choose_location(op, workspace, bound_workspace=bound) is None
