"""직원 도구에는 잠금 요청 접수 여부만 돌려준다."""

import os

MANAGERS = ("onepassword", "bitwarden")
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


def make_handler(ctx, home_profile, relay):
    registered_pid = os.getpid()
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            # 상속된 등록 문맥으로 다른 프로세스의 런타임에 요청하지 않는다.
            if os.getpid() != registered_pid:
                return '{"ok":false}'
            session = kwargs.get("session_id")
            if not isinstance(args, dict) or args.keys() != {"manager"}:
                return '{"ok":false}'
            manager = args["manager"]
            if (isinstance(manager, str) and manager in MANAGERS
                    and isinstance(session, str) and session.strip()
                    and isinstance(registered, str) and registered.strip()
                    and registered == origin == ctx.profile_name
                    # 홈 조회 중 호출 프로필이 교체되면 접수하지 않는다.
                    and home_profile() == registered and ctx.profile_name == registered
                    and relay is not None and relay(registered, session, manager) is True):
                return '{"ok":true}'
        except Exception:
            # 호출 환경이나 내부 오류를 모델에 노출하지 않는다.
            return '{"ok":false}'
        return '{"ok":false}'

    return handler
