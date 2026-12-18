"""헤드와 같은 프로세스에서는 직접 접수하고, 직원 프로세스에서는 요청 번호만 만든다."""

import json
import os
from pathlib import Path
import secrets

MANAGERS = ("onepassword", "bitwarden")
UNLOCK = "vault.unlock"
TOOL_SCHEMA = {
    "name": "hejo_vault_request",
    "description": "자신의 외부 비밀번호 관리자 잠금을 헤드 대화에 요청합니다. 접수는 실행을 뜻하지 않습니다.",
    "parameters": {
        "type": "object",
        "properties": {"manager": {"type": "string", "enum": list(MANAGERS)}},
        "required": ["manager"],
        "additionalProperties": False,
    },
}


def _staff_home():
    from hermes_constants import PROFILE_ID_RE, get_default_hermes_root, get_process_hermes_home, get_hermes_home

    root = Path(get_default_hermes_root())
    # 공유 게이트웨이는 루트에서 실행되지만 도구 문맥은 직원별로 분리된다.
    home = Path(get_hermes_home())
    process = Path(get_process_hermes_home()).resolve(strict=True)
    if (not root.is_absolute() or not home.is_absolute() or home.parent.name != "profiles"
            or home.name == "default" or not PROFILE_ID_RE.fullmatch(home.name)
            or not home.is_dir()):
        return None
    expected = root.resolve(strict=True) / "profiles" / home.name
    return expected if home.resolve(strict=True) == expected and process in (root.resolve(strict=True), expected) else None


def register_staff(ctx):
    """직원 홈에 단독 설치된다. HEJO 실행 환경이나 DB를 불러오지 않는다."""
    try:
        home = _staff_home()
        if home is None or ctx.profile_name != home.name:
            return

        def home_profile():
            return home.name if _staff_home() == home else None

        params = TOOL_SCHEMA["parameters"]
        properties = dict(params["properties"], action={"type": "string", "enum": [UNLOCK]})
        schema = dict(TOOL_SCHEMA, parameters=dict(params, properties=properties), description=(
            "자신의 외부 비밀번호 관리자 잠금을 요청합니다. 잠금 해제는 action에 vault.unlock을 지정하세요. "
            "비밀번호를 입력하거나 요청하지 마세요. "
            "request가 있으면 접수 확인 대기 중입니다. 헤드 대화에서 접수와 승인 결과를 확인하세요. "
            "request가 없으면 요청이 거절됐습니다."
        ))
        ctx.register_tool(name=schema["name"], toolset=schema["name"], schema=schema,
                          handler=make_handler(ctx, home_profile, None, staff=True))
    except Exception:
        # 공개 프로필 문맥을 확인할 수 없으면 직원 도구를 제공하지 않는다.
        return


def valid_arguments(args, *, staff):
    return (isinstance(args, dict) and
            (args.keys() == {"manager"} or
             (staff and args.keys() == {"manager", "action"} and args["action"] == UNLOCK))
            and args["manager"] in MANAGERS)


def make_handler(ctx, home_profile, relay, *, staff=False):
    registered_pid = os.getpid()
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            # 상속된 등록 문맥으로 다른 프로세스의 런타임에 요청하지 않는다.
            if os.getpid() != registered_pid:
                return '{"ok":false}'
            session = kwargs.get("session_id")
            if not valid_arguments(args, staff=staff):
                return '{"ok":false}'
            manager = args["manager"]
            if (isinstance(session, str) and session and session.isprintable()
                    and session == session.strip()
                    and isinstance(registered, str) and registered.strip()
                    and registered == origin == ctx.profile_name
                    # 홈 조회 중 호출 프로필이 교체되면 접수하지 않는다.
                    and home_profile() == registered and ctx.profile_name == registered):
                if staff:
                    # 실제 접수는 HEJO가 현재 세션과 도구 시작·완료를 함께 검증한 뒤 결정한다.
                    return json.dumps({"ok": False, "request": secrets.token_hex(32)}, separators=(",", ":"))
                if relay is not None and relay(registered, session, manager) is True:
                    return '{"ok":true}'
        except Exception:
            # 호출 환경이나 내부 오류를 모델에 노출하지 않는다.
            return '{"ok":false}'
        return '{"ok":false}'

    return handler
