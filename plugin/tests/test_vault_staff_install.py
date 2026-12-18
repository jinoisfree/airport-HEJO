import importlib.util
import json
import re
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest
import yaml

from hejo_app.vault_staff_install import StaffInstallError, inspect_staff, install_staff, uninstall_staff


@pytest.fixture
def home(hermes_home, monkeypatch):
    root = hermes_home.resolve()
    profile = root / "profiles" / "alpha"
    profile.mkdir(parents=True)
    config = profile / "config.yaml"
    config.write_text(json.dumps({"plugins": {"enabled": ["other"]}, "toolsets": ["terminal"],
                                  "platform_toolsets": {"cli": ["web"], "other": ["tools"]}}))
    constants = SimpleNamespace(get_default_hermes_root=lambda: root, get_process_hermes_home=lambda: profile,
                                get_hermes_home=lambda: profile,
                                PROFILE_ID_RE=re.compile("[a-z]+$"))
    api = SimpleNamespace(read_user_config_raw=lambda path: json.loads(path.read_text()),
                          atomic_config_write=lambda path, data: path.write_text(json.dumps(data)))
    monkeypatch.setitem(sys.modules, "hermes_constants", constants)
    monkeypatch.setitem(sys.modules, "hermes_cli.config", api)
    return profile


def test_minimal_public_package_round_trip(home, monkeypatch):
    config = home / "config.yaml"
    before = json.loads(config.read_text())
    assert inspect_staff(home) == "ready"
    assert not (home / "plugins").exists()
    assert install_staff(home)
    assert inspect_staff(home) == "installed"
    assert not install_staff(home)
    target = home / "plugins/hejo_app"
    assert {p.name for p in target.iterdir()} == {"plugin.yaml", "__init__.py", "vault_request_tool.py"}
    assert yaml.safe_load((target / "plugin.yaml").read_text())["provides_tools"] == ["hejo_vault_request"]
    spec = importlib.util.spec_from_file_location("staff_fixture", target / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    monkeypatch.setitem(sys.modules, spec.name, module)
    spec.loader.exec_module(module)
    sys.modules.pop("staff_fixture.vault_request_tool")
    names = []
    module.register(SimpleNamespace(profile_name="alpha", register_tool=lambda **kw: names.append(kw["name"])))
    assert names == ["hejo_vault_request"]
    data = json.loads(config.read_text())
    assert data == {"plugins": {"enabled": ["other", "hejo_app"]}, "toolsets": ["terminal", "hejo_vault_request"],
                    "platform_toolsets": {"cli": ["web", "hejo_vault_request"], "other": ["tools"]}}
    data["plugins"]["enabled"].append("new")
    config.write_text(json.dumps(data))
    assert uninstall_staff(home)
    assert not target.exists()
    before["plugins"]["enabled"].append("new")
    assert json.loads(config.read_text()) == before
    assert not uninstall_staff(home)


@pytest.mark.parametrize("raw", [{"toolsets": ["hejo_vault_request"]},
                                 {"platform_toolsets": {"cli": ["web"]}, "plugins": {"enabled": ["hejo_app"]}}])
def test_only_own_settings_removed(home, raw):
    config = home / "config.yaml"
    config.write_text(json.dumps(raw))
    install_staff(home)
    uninstall_staff(home)
    assert json.loads(config.read_text()) == raw


@pytest.mark.parametrize("raw", [{"other": "unknown"}, {"toolsets": "web"},
                                 {"plugins": {"disabled": ["hejo_app"]}, "toolsets": ["x"]},
                                 {"disabled_toolsets": ["hejo_vault_request"], "toolsets": ["x"]}])
def test_keep_implicit_or_disabled(home, raw):
    config = home / "config.yaml"
    config.write_text(json.dumps(raw))
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert json.loads(config.read_text()) == raw
    assert not (home / "plugins").exists()


@pytest.mark.parametrize("part", ["plugins", "plugins/hejo_app", "config.yaml"])
def test_no_follow(home, part):
    other = home / "other"
    other.mkdir()
    link = home / part
    link.parent.mkdir(exist_ok=True)
    link.unlink(missing_ok=True)
    link.symlink_to(other)
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert not list(other.iterdir())


def test_leave_foreign_or_modified_installation_untouched(home):
    target = home / "plugins/hejo_app"
    target.mkdir(parents=True)
    with pytest.raises(StaffInstallError):
        install_staff(home)
    target.rmdir()
    install_staff(home)
    config = (home / "config.yaml").read_bytes()
    (target / "__init__.py").write_text("# user changes")
    for action in (inspect_staff, install_staff, uninstall_staff):
        with pytest.raises(StaffInstallError):
            action(home)
    assert (home / "config.yaml").read_bytes() == config
    assert (target / "__init__.py").read_text() == "# user changes"


def test_write_failure_reverts_plugin(home, monkeypatch):
    def fail(*args):
        raise OSError("private")

    config = home / "config.yaml"
    old = config.read_bytes()
    monkeypatch.setattr(sys.modules["hermes_cli.config"], "atomic_config_write", fail)
    with pytest.raises(StaffInstallError) as error:
        install_staff(home)
    assert "private" not in str(error.value)
    assert config.read_bytes() == old
    assert not (home / "plugins").exists()


def test_error_after_config_commit_restores_settings(home, monkeypatch):
    api = sys.modules["hermes_cli.config"]
    write = api.atomic_config_write
    config = home / "config.yaml"
    old = config.read_bytes()

    def fail_once(*args):
        write(*args)
        api.atomic_config_write = write
        raise OSError

    monkeypatch.setattr(api, "atomic_config_write", fail_once)
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert config.read_bytes() == old
    assert not (home / "plugins").exists()


def test_interrupted_removal_restores_plugin(home, monkeypatch):
    install_staff(home)
    unlink = Path.unlink

    def fail(path, *args, **kwargs):
        if path == home / "plugins/hejo_app/__init__.py":
            raise OSError
        return unlink(path, *args, **kwargs)

    monkeypatch.setattr(Path, "unlink", fail)
    with pytest.raises(StaffInstallError):
        uninstall_staff(home)
    assert inspect_staff(home) == "installed"
