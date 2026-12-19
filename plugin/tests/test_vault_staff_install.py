import importlib.util
import json
import re
import subprocess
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
    assert yaml.safe_load((target / "plugin.yaml").read_text())["provides_tools"] == [
        "hejo_vault_request", "hejo_vault_wait"]
    spec = importlib.util.spec_from_file_location("staff_fixture", target / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    monkeypatch.setitem(sys.modules, spec.name, module)
    spec.loader.exec_module(module)
    sys.modules.pop("staff_fixture.vault_request_tool")
    names = []
    module.register(SimpleNamespace(profile_name="alpha",
                                    register_tool=lambda **kw: names.append((kw["name"], kw["toolset"]))))
    assert sorted(names) == [("hejo_vault_request", "hejo_vault_request"), ("hejo_vault_wait", "hejo_vault_request")]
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


@pytest.mark.parametrize("raw", [{"known_plugin_toolsets": {"cli": ["hejo_vault_request"]}},
                                 {"known_plugin_toolsets": ["hejo_vault_request"]}, {"toolsets": "web"},
                                 {"plugins": {"disabled": ["hejo_app"]}, "toolsets": ["x"]},
                                 {"disabled_toolsets": ["hejo_vault_request"], "toolsets": ["x"]}])
def test_keep_implicit_or_disabled(home, raw):
    config = home / "config.yaml"
    config.write_text(json.dumps(raw))
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert json.loads(config.read_text()) == raw
    assert not (home / "plugins").exists()


def test_implicit_default_list_enables_plugin_only(home):
    """저장된 도구 목록이 없으면 Hermes가 플러그인 도구를 기본으로 켠다. 목록을 새로 만들지 않는다."""
    config = home / "config.yaml"
    raw = {"other": "unknown"}
    config.write_text(json.dumps(raw))
    assert install_staff(home)
    data = json.loads(config.read_text())
    assert data == {"other": "unknown", "plugins": {"enabled": ["hejo_app"]}}
    assert "platform_toolsets" not in data and "toolsets" not in data
    assert uninstall_staff(home)
    assert json.loads(config.read_text()) == raw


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


@pytest.fixture
def studio(home):
    target = home / "plugins/hejo_app"
    target.mkdir(parents=True)
    commit = "c42d76ec09b9c416d2164aeaeae6698808a81cd4"
    (target / ".installed-commit").write_text(commit + "\n")
    for name in ("plugin.yaml", "__init__.py"):
        (target / name).write_bytes(subprocess.check_output(
            ["git", "show", f"{commit}:plugin/{name}"], cwd=Path(__file__).resolve().parents[2]))
    (target / "hejo_app").mkdir()
    (target / "hejo_app/studio.py").write_text("# original")
    config = home / "config.yaml"
    data = json.loads(config.read_text())
    data["plugins"]["enabled"].append("hejo_app")
    data["toolsets"].extend(["hejo_studio", "hejo_vault_request"])
    config.write_text(json.dumps(data))
    return target


def _snapshot(home):
    return {p.relative_to(home): (p.read_bytes(), p.stat().st_mode)
            for p in home.rglob("*") if p.is_file() and "__pycache__" not in p.parts}


def test_studio_keeps_registration_and_restores_originals(home, studio, monkeypatch):
    before = _snapshot(home)
    assert inspect_staff(home) == "ready"
    assert not uninstall_staff(home)
    assert _snapshot(home) == before
    assert install_staff(home)
    assert inspect_staff(home) == "installed"
    assert not install_staff(home)
    names = []
    spec = importlib.util.spec_from_file_location("studio_fixture", studio / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    monkeypatch.setitem(sys.modules, spec.name, module)
    monkeypatch.setitem(sys.modules, "studio_fixture.hejo_app.adapter", SimpleNamespace(studio_home_profile=None))
    monkeypatch.setitem(sys.modules, "studio_fixture.hejo_app.studio", SimpleNamespace(
        TOOL_SCHEMA={"name": "hejo_studio"}, make_handler=lambda *args: None))
    spec.loader.exec_module(module)
    module.register(SimpleNamespace(profile_name="alpha", register_tool=lambda **kw: names.append(kw["name"]),
                                    register_skill=lambda *args, **kwargs: None))
    sys.modules.pop("studio_fixture.vault_request_tool")
    assert sorted(names) == ["hejo_studio", "hejo_vault_request", "hejo_vault_wait"]
    assert yaml.safe_load((studio / "plugin.yaml").read_text())["provides_tools"] == sorted(names)
    assert json.loads((home / "config.yaml").read_text())["platform_toolsets"]["cli"] == ["web", "hejo_vault_request"]
    assert uninstall_staff(home)
    assert inspect_staff(home) == "ready"
    assert _snapshot(home) == before


@pytest.mark.parametrize("name", [".installed-commit", "plugin.yaml", "__init__.py", "vault_request_tool.py"])
@pytest.mark.parametrize("installed", [False, True])
def test_studio_unknown_or_modified_is_blocked(home, studio, name, installed):
    if installed:
        install_staff(home)
    with (studio / name).open("ab") as stream:
        stream.write(b"# changed")
    before = _snapshot(home)
    for action in (inspect_staff, install_staff, uninstall_staff):
        with pytest.raises(StaffInstallError):
            action(home)
    assert _snapshot(home) == before


@pytest.mark.parametrize("remove", [False, True])
def test_studio_partial_update_is_rolled_back(home, studio, monkeypatch, remove):
    import os

    if remove:
        install_staff(home)
    before = _snapshot(home)
    replace = os.replace

    def fail_manifest(src, dest):
        if dest == studio / "plugin.yaml":
            raise OSError
        replace(src, dest)

    monkeypatch.setattr(os, "replace", fail_manifest)
    with pytest.raises(StaffInstallError):
        (uninstall_staff if remove else install_staff)(home)
    assert _snapshot(home) == before


@pytest.fixture
def current(home, monkeypatch):
    root = home.parent.parent / "plugin"
    target = home / "plugins/hejo_app"
    for folder in (root, target):
        (folder / "hejo_app/head").mkdir(parents=True)
        (folder / ".installed-commit").write_text("a" * 40 + "\n")
        for name in ("plugin.yaml", "__init__.py", "hejo_app/head/vault_request_tool.py"):
            (folder / name).write_bytes((Path(__file__).resolve().parents[1] / name).read_bytes())
    monkeypatch.setattr("hejo_app.vault_staff_install._SOURCE", root)
    config = home / "config.yaml"
    data = json.loads(config.read_text())
    data["plugins"]["enabled"].append("hejo_app")
    data["platform_toolsets"]["cli"].extend(["hejo_studio", "hejo_devroom"])
    config.write_text(json.dumps(data))
    return target


def test_full_install_only_owns_tool_settings(home, current):
    before = _snapshot(home)
    assert inspect_staff(home) == "ready"
    assert install_staff(home)
    assert inspect_staff(home) == "installed"
    assert not install_staff(home)
    assert json.loads((home / "config.yaml").read_text())["platform_toolsets"]["cli"] == [
        "web", "hejo_studio", "hejo_devroom", "hejo_vault_request"]
    assert (current / ".vault-staff-v1").read_bytes() == b"cli,toolsets\n"
    assert uninstall_staff(home)
    assert not uninstall_staff(home)
    assert _snapshot(home) == before


@pytest.mark.parametrize("name", [".installed-commit", "plugin.yaml", "__init__.py",
                                  "hejo_app/head/vault_request_tool.py", ".vault-staff-v1"])
def test_full_install_rejects_modified_files(home, current, name):
    install_staff(home)
    (current / name).write_text("b" * 40 + "\n")
    before = _snapshot(home)
    for action in (inspect_staff, install_staff, uninstall_staff):
        with pytest.raises(StaffInstallError):
            action(home)
    assert _snapshot(home) == before


def test_full_install_rejects_linked_package(home, current):
    package = current / "hejo_app"
    package.rename(home / "external")
    package.symlink_to(home / "external")
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert not (current / ".vault-staff-v1").exists()


@pytest.fixture(params=["4e367bff96e34466061926c7143d6234b8d24227", "eaab7362098acd0e6674ea782113bf98bbd69e19"])
def old_commit(request):
    return request.param


@pytest.fixture(params=["minimal", "studio", "current"])
def old_install(home, request, old_commit):
    target = home / "plugins/hejo_app"
    if request.param != "minimal":
        request.getfixturevalue(request.param)
    install_staff(home)
    manifest = target / "plugin.yaml"
    manifest.write_bytes(manifest.read_bytes().replace(b"  - hejo_vault_wait\n", b""))
    if request.param == "current":
        (target / ".installed-commit").write_text(old_commit + "\n")
        target = target / "hejo_app/head"
    tool = target / "vault_request_tool.py"
    tool.write_bytes(subprocess.check_output(
        ["git", "show", f"{old_commit}:plugin/hejo_app/head/vault_request_tool.py"],
        cwd=Path(__file__).resolve().parents[2]))
    return tool


@pytest.mark.parametrize("variant", ["minimal", "studio", "current"])
@pytest.mark.parametrize("version", ["5dc55bacb9f0dfe206921724f0befd6991788a0c",
                                     "24d1636613a983c66aa3d8f945dc144ab0232053"])
def test_upgrade_wait_guidance_requires_original_manifest(home, request, variant, version):
    target = home / "plugins/hejo_app"
    if variant != "minimal":
        request.getfixturevalue(variant)
    install_staff(home)
    manifest = target / "plugin.yaml"
    original = manifest.read_bytes()
    if variant == "current":
        (target / ".installed-commit").write_text(version + "\n")
        target = target / "hejo_app/head"
    tool = target / "vault_request_tool.py"
    latest = tool.read_bytes()
    tool.write_bytes(subprocess.check_output(
        ["git", "show", f"{version}:plugin/hejo_app/head/vault_request_tool.py"],
        cwd=Path(__file__).resolve().parents[2]))
    manifest.write_bytes(original.replace(b"  - hejo_vault_wait\n", b""))
    before = _snapshot(home)
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert before == _snapshot(home)
    manifest.write_bytes(original)
    assert inspect_staff(home) == "upgrade"
    assert install_staff(home)
    assert manifest.read_bytes() == original and tool.read_bytes() == latest
    assert inspect_staff(home) == "installed"


def test_upgrade_preserves_installation_and_ownership(home, old_install):
    before = _snapshot(home)
    assert inspect_staff(home) == "upgrade"
    assert _snapshot(home) == before
    assert install_staff(home)
    assert inspect_staff(home) == "installed"
    assert not install_staff(home)
    current = Path(__file__).resolve().parents[1] / "hejo_app/head/vault_request_tool.py"
    before[old_install.relative_to(home)] = current.read_bytes(), before[old_install.relative_to(home)][1]
    manifest = Path("plugins/hejo_app/plugin.yaml")
    content, mode = before[manifest]
    before[manifest] = content.replace(
        b"  - hejo_vault_request\n", b"  - hejo_vault_request\n  - hejo_vault_wait\n"), mode
    assert _snapshot(home) == before
    assert uninstall_staff(home)
    assert inspect_staff(home) == "ready"


def test_upgrade_rejects_edited_original(home, old_install):
    old_install.write_bytes(old_install.read_bytes() + b"\n")
    before = _snapshot(home)
    for action in (inspect_staff, install_staff, uninstall_staff):
        with pytest.raises(StaffInstallError):
            action(home)
    assert _snapshot(home) == before


def test_upgrade_restores_tool_on_manifest_write_failure(home, old_install, monkeypatch):
    import os

    before = _snapshot(home)
    replace = os.replace
    observed = []

    def fail_manifest(src, dest):
        if dest == home / "plugins/hejo_app/plugin.yaml":
            observed.append(old_install.read_bytes())
            raise OSError
        replace(src, dest)

    monkeypatch.setattr(os, "replace", fail_manifest)
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert observed == [(Path(__file__).resolve().parents[1] / "hejo_app/head/vault_request_tool.py").read_bytes()]
    assert _snapshot(home) == before


def test_remove_without_upgrade_preserves_bundled_tool(home, old_install):
    original = old_install.read_bytes()
    assert uninstall_staff(home)
    assert not uninstall_staff(home)
    if old_install.parent.name == "head":
        assert old_install.read_bytes() == original
    else:
        assert not old_install.exists()
    data = json.loads((home / "config.yaml").read_text())
    assert data["plugins"]["enabled"][0] == "other"
    assert "hejo_vault_request" not in data["platform_toolsets"]["cli"]


def test_upgrade_restores_old_tool_if_verification_fails(home, old_install, monkeypatch):
    before = _snapshot(home)
    api = sys.modules["hermes_cli.config"]
    read = api.read_user_config_raw

    def interrupted(path):
        if old_install.read_bytes() != before[old_install.relative_to(home)][0]:
            raise OSError
        return read(path)

    monkeypatch.setattr(api, "read_user_config_raw", interrupted)
    with pytest.raises(StaffInstallError):
        install_staff(home)
    assert _snapshot(home) == before
