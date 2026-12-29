"""임시 직원 홈과 실제 관리 범위로 자동 설치 경계를 확인한다."""

import asyncio
import importlib.util
import json
import re
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, FakeHermes, Gate, Wait
from harness import async_test, make_env, new_topic, send, wait_for
from hejo_app import hire_template
from hejo_app.head.vault_relay import VaultRelay
from hejo_app.vault_staff_sync import VaultStaffSync


@pytest.fixture
def team(hermes_home, monkeypatch):
    root = hermes_home.resolve()
    fake = FakeHermes.with_team()
    for name in ("chief", "default", "template", "private"):
        fake.add_profile(name, name)
    homes = {}
    writes = []

    def write(path, data):
        writes.append(path.parent.name)
        path.write_text(json.dumps(data))

    for name in fake.profiles:
        home = root if name == "default" else root / "profiles" / name
        home.mkdir(parents=True, exist_ok=True)
        (home / "config.yaml").write_text('{"toolsets":["terminal"]}')
        homes[name] = home
    monkeypatch.setitem(sys.modules, "hermes_constants", SimpleNamespace(
        get_default_hermes_root=lambda: root, PROFILE_ID_RE=re.compile("[a-z]+$")))
    monkeypatch.setitem(sys.modules, "hermes_cli.config", SimpleNamespace(
        read_user_config_raw=lambda path: json.loads(path.read_text()), atomic_config_write=write))
    return SimpleNamespace(root=root, fake=fake, homes=homes, writes=writes)


def configure(env):
    service = env.runtime.service
    service.head.scope.assign("chief", "atlas")
    service.head.scope.set_managed("private", False)
    hire_template.put(service.store, "template")
    return service


@async_test
async def test_off_pilot_and_expansion(team):
    async with make_env(team.root, fake=team.fake) as env:
        service = configure(env)
        for sync in (VaultStaffSync(service), VaultStaffSync(service, pilot="private")):
            await sync.reconcile()
            assert sync.status() == {}
        assert team.writes == []
        sync = VaultStaffSync(service, pilot="nova")
        await sync.reconcile()
        assert sync.status() == {"nova": "installed"}
        assert team.writes == ["nova"]
        expanded = VaultStaffSync(service, all_managed=True)
        await expanded.reconcile()
        await expanded.reconcile()
        assert expanded.status() == {"mira": "installed", "nova": "installed"}
        assert team.writes == ["nova", "mira"]
        assert expanded.allowed("mira")
        service.head.scope.set_managed("mira", False)
        assert not expanded.allowed("mira")
        await expanded.reconcile()
        assert expanded.status() == {"nova": "installed"}
        assert (team.homes["mira"] / "plugins/hejo_app").is_dir()
        assert team.writes == ["nova", "mira"]


@async_test
async def test_new_hire_after_full_install_failure_and_revocation(team, monkeypatch):
    source = team.root / "plugin"
    target = team.homes["mira"] / "plugins/hejo_app"
    for folder in (source, target):
        (folder / "hejo_app/head").mkdir(parents=True)
        (folder / ".installed-commit").write_text("a" * 40 + "\n")
        for name in ("plugin.yaml", "__init__.py", "hejo_app/head/vault_request_tool.py"):
            (folder / name).write_bytes((Path(__file__).resolve().parents[1] / name).read_bytes())
    monkeypatch.setattr("hejo_app.vault_staff_install._SOURCE", source)
    config = team.homes["mira"] / "config.yaml"
    config.write_text('{"plugins":{"enabled":["hejo_app"]},"toolsets":["hejo_studio"]}')
    async with make_env(team.root, fake=team.fake) as env:
        service = configure(env)
        sync = VaultStaffSync(service, all_managed=True)
        await sync.reconcile()
        assert sync.allowed("mira") and sync.allowed("nova")
        assert json.loads(config.read_text())["toolsets"] == ["hejo_studio", "hejo_vault_request"]

        (source / ".installed-commit").unlink()  # 설치가 게이트웨이를 다시 켜기를 기다린다
        assert sync.allowed("mira")
        (source / ".installed-commit").write_text("a" * 40 + "\n")

        (target / ".installed-commit").write_text("b" * 40 + "\n")
        assert not sync.allowed("mira")
        team.fake.add_profile("luna", "luna")
        home = team.root / "profiles/luna"
        home.mkdir()
        (home / "config.yaml").write_text('{"toolsets":["terminal"]}')
        team.writes.clear()
        await sync.reconcile()
        assert sync.status() == {"mira": "blocked", "nova": "installed", "luna": "installed"}
        assert sync.allowed("luna") and sync.allowed("nova")
        assert (home / "plugins/hejo_app/vault_request_tool.py").is_file()

        service.head.scope.set_managed("luna", False)
        assert not sync.allowed("luna")
        await sync.reconcile()
        assert sync.status() == {"mira": "blocked", "nova": "installed"}
        assert not sync.allowed("luna")
        assert team.writes == ["luna"]


@async_test
async def test_new_hire_observed_only_on_live_delivery(team, monkeypatch):
    from test_vault_relay import _register_test_device

    async with make_env(team.root, fake=team.fake) as env:
        service = configure(env)
        service.vault_staff = sync = VaultStaffSync(service, all_managed=True)
        await sync.reconcile()
        team.fake.add_profile("luna", "luna")
        home = team.root / "profiles/luna"
        home.mkdir()
        config = home / "config.yaml"
        config.write_text('{"platform_toolsets":{"cli":["terminal"]}}')
        await sync.reconcile()
        _, device = _register_test_device(team.root)
        _, topic = await new_topic(env, members=("luna", "mira"))
        constants = sys.modules["hermes_constants"]
        constants.get_process_hermes_home = lambda: team.root
        constants.get_hermes_home = lambda: home
        spec = importlib.util.spec_from_file_location("luna_fixture", home / "plugins/hejo_app/__init__.py")
        module = importlib.util.module_from_spec(spec)
        monkeypatch.setitem(sys.modules, spec.name, module)
        spec.loader.exec_module(module)
        sys.modules.pop("luna_fixture.vault_request_tool")
        relay = VaultRelay()

        for admission, connected in (("old", False), ("new", True)):
            tools = {}
            enabled = json.loads(config.read_text())["platform_toolsets"]["cli"]

            def register_tool(*, name, toolset, handler, **kwargs):
                if toolset in enabled:
                    tools[name] = handler

            module.register(SimpleNamespace(profile_name="luna", register_tool=register_tool))
            assert set(tools) == {"hejo_vault_request", "hejo_vault_wait"}
            gate = Gate()
            team.fake.script("luna", Wait(gate), Complete())
            try:
                await send(env, topic, admission, to=["luna"])
                def submitted():
                    return [c for c in team.fake.calls_of("run_turn")
                            if c["profile"] == "luna" and c["text"] == admission]

                await wait_for(lambda: bool(submitted()))
                call, = submitted()
                session = call["session"]
                accept = service.vault_requests.staff_turn("luna", session, call["delivery_id"])
                turn = relay.begin(session, admission, 0, dict(admission_id=admission))
                context = dict(session_id=session, replay_epoch=admission, admission_id=admission,
                               execution_generation=1)
                tool = dict(name="hejo_vault_request", tool_id="lock", args={"manager": "bitwarden"})
                turn.accept(dict(context, type="message.start", seq=1, payload={}))
                turn.accept(dict(context, type="tool.start", seq=2, payload=tool))
                result = tools["hejo_vault_request"](tool["args"], session_id=session)
                manager = turn.accept(dict(context, type="tool.complete", seq=3,
                                           payload=dict(tool, is_error=False, result=result)))
                assert manager == "bitwarden"
                assert accept(manager, lambda: connected) is connected
            finally:
                gate.open()
                await env.idle()
            pending = await service.vault_requests.handle("login", dict(
                profile="chief", action="approval.pending", params=dict(device=device)))
            assert pending["staff"]["luna"] == ("observed" if connected else "installed")
            assert [item["profile"] for item in pending["items"]] == (["luna"] if connected else [])


@async_test
async def test_foreign_and_edited_files_preserved(team):
    async with make_env(team.root, fake=team.fake) as env:
        service = configure(env)
        foreign = team.homes["mira"] / "plugins/hejo_app"
        foreign.mkdir(parents=True)
        sync = VaultStaffSync(service, all_managed=True)
        await sync.reconcile()
        assert sync.status() == {"mira": "blocked", "nova": "installed"}
        edited = team.homes["nova"] / "plugins/hejo_app/__init__.py"
        edited.write_text("# edited")
        assert not sync.allowed("nova")
        assert sync.status() == {"mira": "blocked", "nova": "blocked"}
        await sync.reconcile()
        assert sync.status() == {"mira": "blocked", "nova": "blocked"}
        assert not sync.allowed("nova")
        assert not list(foreign.iterdir())
        assert edited.read_text() == "# edited"
        assert team.writes == ["nova"]


@async_test
async def test_upgrade_reports_installation_only(team):
    import subprocess

    async with make_env(team.root, fake=team.fake) as env:
        sync = VaultStaffSync(configure(env), pilot="nova")
        await sync.reconcile()
        tool = team.homes["nova"] / "plugins/hejo_app/vault_request_tool.py"
        current = tool.read_bytes()
        manifest = tool.with_name("plugin.yaml")
        declaration = manifest.read_bytes()
        tool.write_bytes(subprocess.check_output(
            ["git", "show", "4e367bff96e34466061926c7143d6234b8d24227:plugin/hejo_app/head/vault_request_tool.py"],
            cwd=Path(__file__).resolve().parents[2]))
        assert not sync.allowed("nova")
        assert sync.status() == {"nova": "blocked"}
        await sync.reconcile()
        assert sync.status() == {"nova": "blocked"}
        manifest.write_bytes(declaration.replace(b"  - hejo_vault_wait\n", b""))
        await sync.reconcile()
        assert tool.read_bytes() == current
        assert manifest.read_bytes() == declaration
        assert sync.status() == {"nova": "installed"}
        assert team.writes == ["nova"]


@async_test
async def test_overlapping_refresh_and_revocation(team, monkeypatch):
    async with make_env(team.root, fake=team.fake) as env:
        service = configure(env)
        sync = VaultStaffSync(service, all_managed=True)
        profiles = service._profiles
        started, resume = asyncio.Event(), asyncio.Event()

        async def delayed():
            result = await profiles()
            started.set()
            await resume.wait()
            return result

        monkeypatch.setattr(service, "_profiles", delayed)
        pending = asyncio.create_task(sync.reconcile())
        await started.wait()
        await asyncio.wait_for(sync.reconcile(), timeout=1)
        service.head.scope.set_managed("mira", False)
        service.head.scope.set_managed("mira", True)
        resume.set()
        await pending
        assert team.writes == []
        assert sync.status() == {}


@async_test
async def test_incomplete_or_failed_enumeration(team, monkeypatch):
    async with make_env(team.root, fake=team.fake) as env:
        service = configure(env)
        sync = VaultStaffSync(service, all_managed=True)
        chief = team.fake.profiles.pop("chief")
        await sync.reconcile()
        assert team.writes == []
        team.fake.profiles["chief"] = chief
        await sync.reconcile()
        assert sync.allowed("nova")

        async def unavailable():
            raise RuntimeError("unavailable")

        monkeypatch.setattr(service, "_profiles", unavailable)
        await sync.reconcile()
        assert sync.status() == {}
        assert not sync.allowed("nova")
