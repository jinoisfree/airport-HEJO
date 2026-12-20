"""상속받은 채널 없이 공개 플러그인 등록과 호출만 재현하는 시험 프로세스."""

import json
import os
import re
import sys
from pathlib import Path
from types import SimpleNamespace


def main():
    root = Path(__file__).resolve().parents[3]
    staff = sys.argv[1:] == ["--staff"]
    home = Path(os.environ["HERMES_HOME"])
    sys.modules["hermes_constants"] = SimpleNamespace(
        get_process_hermes_home=lambda: home,
        get_hermes_home=lambda: home,
        get_default_hermes_root=lambda: home.parent.parent,
        PROFILE_ID_RE=re.compile(r"^(mira|atlas)$"),
    )
    handlers = {}

    def register_tool(name, handler, **kwargs):
        handlers[name] = handler

    ctx = SimpleNamespace(profile_name=home.name, register_tool=register_tool,
                          register_skill=lambda *args, **kwargs: None)
    if staff:
        sys.path.insert(0, str(root / "plugin/hejo_app/head"))
        from vault_request_tool import register_staff
        register_staff(ctx)
        assert list(handlers) == ["hejo_vault_wait", "hejo_vault_request"]
        assert "hejo_app" not in sys.modules
    else:
        sys.path.insert(0, str(root))
        import plugin
        from plugin.hejo_app.adapter import studio_home_profile
        assert studio_home_profile() == home.name
        plugin.register(ctx)
    tool = handlers["hejo_vault_request"]
    session = json.load(sys.stdin)
    args = {"manager": "bitwarden"}
    if staff:
        unlock = json.loads(tool(dict(args, action="vault.unlock"), session_id=session))
        assert set(unlock) == {"ok", "request"} and unlock["ok"] is False
        assert re.fullmatch("[0-9a-f]{64}", unlock["request"])
    print(json.dumps([
        tool(args, session_id=session),
        tool(args, session_id=session),
        tool(dict(args, profile="mira"), session_id=session),
    ]))


if __name__ == "__main__":
    main()
