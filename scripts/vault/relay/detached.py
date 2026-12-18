"""상속받은 채널 없이 공개 플러그인 등록과 호출만 재현하는 시험 프로세스."""

import json
import os
import re
import sys
from pathlib import Path
from types import SimpleNamespace


def main():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
    import plugin
    from plugin.hejo_app.adapter import studio_home_profile

    home = Path(os.environ["HERMES_HOME"])
    sys.modules["hermes_constants"] = SimpleNamespace(
        get_process_hermes_home=lambda: home,
        get_default_hermes_root=lambda: home.parent.parent,
        PROFILE_ID_RE=re.compile(r"^(mira|atlas)$"),
    )
    assert studio_home_profile() == home.name
    handlers = {}

    def register_tool(name, handler, **kwargs):
        handlers[name] = handler

    ctx = SimpleNamespace(profile_name=home.name, register_tool=register_tool,
                          register_skill=lambda *args, **kwargs: None)
    plugin.register(ctx)
    tool = handlers["hejo_vault_request"]
    session = json.load(sys.stdin)
    args = {"manager": "bitwarden"}
    print(json.dumps([
        tool(args, session_id=session),
        tool(args, session_id=session),
        tool(dict(args, profile="mira"), session_id=session),
    ]))


if __name__ == "__main__":
    main()
