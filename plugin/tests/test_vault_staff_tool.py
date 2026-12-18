"""직원 프로세스는 공개 문맥에서 요청 번호만 만들고 접수 여부를 판정하지 않는다."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from hejo_app.head.vault_request_tool import register_staff


@pytest.fixture
def staff(isolated_home, monkeypatch):
    home = isolated_home / "profiles" / "mira"
    home.mkdir(parents=True)
    constants = SimpleNamespace(
        PROFILE_ID_RE=re.compile(r"mira|atlas"),
        get_default_hermes_root=Mock(return_value=isolated_home),
        get_process_hermes_home=Mock(return_value=home),
        get_hermes_home=Mock(return_value=home),
    )
    monkeypatch.setitem(sys.modules, "hermes_constants", constants)
    return SimpleNamespace(profile_name="mira", register_tool=Mock()), constants


def test_standalone_staff_process_only_issues_pending_requests(staff):
    _, constants = staff
    home = constants.get_process_hermes_home()
    script = Path(__file__).resolve().parents[2] / "scripts/vault/relay/detached.py"
    result = subprocess.run(
        [sys.executable, "-IB", str(script), "--staff"], check=True, timeout=10,
        env={"HOME": os.environ["HOME"], "HERMES_HOME": str(home)},
        input=json.dumps("session"), text=True, stdout=subprocess.PIPE,
    )
    first, second, forged = json.loads(result.stdout)
    assert forged == '{"ok":false}'
    for raw in (first, second):
        value = json.loads(raw)
        assert set(value) == {"ok", "request"} and value["ok"] is False
        assert re.fullmatch("[0-9a-f]{64}", value["request"])
    assert first != second
    assert not list(home.iterdir())


def test_staff_registration_requires_a_named_profile_home(staff, isolated_home):
    ctx, constants = staff
    ctx.profile_name = "atlas"
    register_staff(ctx)
    ctx.profile_name = "default"
    constants.get_process_hermes_home.return_value = isolated_home
    register_staff(ctx)
    ctx.profile_name = "atlas"
    alias = isolated_home / "profiles" / "atlas"
    alias.symlink_to(alias.parent / "mira")
    constants.get_process_hermes_home.return_value = alias
    register_staff(ctx)
    constants.get_process_hermes_home.side_effect = RuntimeError()
    register_staff(ctx)
    ctx.register_tool.assert_not_called()


def test_shared_gateway_requires_live_profile_scope(staff, isolated_home):
    ctx, constants = staff
    constants.get_process_hermes_home.return_value = isolated_home
    register_staff(ctx)
    handler = ctx.register_tool.call_args.kwargs["handler"]
    assert "request" in json.loads(handler({"manager": "bitwarden"}, session_id="active"))
    constants.get_hermes_home.return_value = isolated_home
    assert handler({"manager": "bitwarden"}, session_id="active") == '{"ok":false}'


def test_staff_rejects_invalid_session_or_manager(staff):
    ctx, _ = staff
    register_staff(ctx)
    ctx.register_tool.assert_called_once()
    tool = ctx.register_tool.call_args.kwargs
    assert tool["name"] == tool["toolset"] == "hejo_vault_request"
    params = tool["schema"]["parameters"]
    assert params["required"] == ["manager"]
    assert set(params["properties"]) == {"manager", "action"}
    assert params["properties"]["action"]["enum"] == ["vault.unlock"]
    assert params["additionalProperties"] is False
    handler = tool["handler"]
    args = {"manager": "onepassword"}
    assert json.loads(handler(args, session_id="session"))["request"]
    unlock = dict(args, action="vault.unlock")
    assert re.fullmatch("[0-9a-f]{64}", json.loads(handler(unlock, session_id="session"))["request"])
    for extra in (dict(password="marker"), dict(action="lock"), dict(action="payment.use")):
        assert handler(dict(unlock, **extra), session_id="session") == '{"ok":false}'
    assert handler(args) == '{"ok":false}'
    for session in (None, 1, "", " ", " session", "s\nession"):
        assert handler(args, session_id=session) == '{"ok":false}'
    for invalid in (None, {}, {"manager": []}, {"manager": "other"}, dict(args, session_id="session")):
        assert handler(invalid, session_id="session") == '{"ok":false}'


def test_staff_rechecks_process_profile_and_home(staff, isolated_home, monkeypatch):
    ctx, constants = staff
    register_staff(ctx)
    handler = ctx.register_tool.call_args.kwargs["handler"]
    args = {"manager": "bitwarden"}
    ctx.profile_name = "atlas"
    assert handler(args, session_id="session") == '{"ok":false}'
    ctx.profile_name = "mira"
    other = isolated_home / "other"
    home = other / "profiles" / "mira"
    home.mkdir(parents=True)
    constants.get_default_hermes_root.return_value = other
    constants.get_process_hermes_home.return_value = home
    assert handler(args, session_id="session") == '{"ok":false}'
    constants.get_default_hermes_root.return_value = isolated_home
    constants.get_process_hermes_home.return_value = isolated_home / "profiles" / "mira"
    monkeypatch.setattr(os, "getpid", Mock(return_value=os.getpid() + 1))
    assert handler(args, session_id="session") == '{"ok":false}'
