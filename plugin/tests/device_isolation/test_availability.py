from hejo_app import device_isolation


def test_inherited_desktop_is_not_an_isolated_workspace(monkeypatch):
    monkeypatch.setenv("DISPLAY", ":99")
    monkeypatch.setenv("WAYLAND_DISPLAY", "wayland-0")
    assert device_isolation.available() is False
