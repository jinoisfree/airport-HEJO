"""발신과 poll 모드가 일치하고 서버가 전용 창을 지원할 때의 실행 후보."""

import pytest

from hejo_app import device_isolation
from hejo_app.device_scheduling import choose_location


@pytest.mark.parametrize(
    "op,auto,desktop,isolated",
    [
        ("command", "local", "local", None),
        ("read", "local", "local", None),
        ("write", "local", "local", None),
        ("observe", "isolated", "desktop", "isolated"),
        ("click", "isolated", "desktop", "isolated"),
        ("type", "isolated", "desktop", "isolated"),
        ("chat", None, None, None),
    ],
)
def test_current_routing_when_isolation_available(monkeypatch, op, auto, desktop, isolated):
    monkeypatch.setattr(device_isolation, "available", lambda: True)
    assert choose_location(op, "auto", bound_workspace="auto") == auto
    assert choose_location(op, "desktop", bound_workspace="desktop") == desktop
    assert choose_location(op, "isolated", bound_workspace="isolated") == isolated
    assert choose_location(op, "unknown", bound_workspace="unknown") is None
