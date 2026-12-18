"""R1 현행 후보 선택. 독립 환경의 지원 여부만 대역으로 바꾼다."""

import pytest

from hejo_app import device_isolation
from hejo_app.device_scheduling import choose_location


@pytest.mark.parametrize(
    "op,auto,desktop,isolated",
    [
        ("command", "local", "local", None),
        ("read", "local", "local", None),
        ("write", "local", "local", None),
        ("observe", "desktop", "desktop", "isolated"),
        ("click", "desktop", "desktop", "isolated"),
        ("type", "desktop", "desktop", "isolated"),
        ("chat", None, None, None),
    ],
)
def test_current_routing_when_isolation_available(monkeypatch, op, auto, desktop, isolated):
    monkeypatch.setattr(device_isolation, "available", lambda: True)
    assert choose_location(op, "auto") == auto
    assert choose_location(op, "desktop") == desktop
    assert choose_location(op, "isolated") == isolated
    assert choose_location(op, "unknown") is None
