"""직원 도구에는 잠금 요청 접수 여부만 돌려준다."""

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
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            session = kwargs.get("session_id")
            if (isinstance(args, dict) and args.keys() == {"manager"} and args["manager"] in MANAGERS
                    and isinstance(session, str) and session.strip()
                    and isinstance(registered, str) and registered.strip()
                    and registered == origin == ctx.profile_name == home_profile()
                    and relay is not None and relay(registered, session, args["manager"]) is True):
                return '{"ok":true}'
        except Exception:
            # 호출 환경이나 내부 오류를 모델에 노출하지 않는다.
            return '{"ok":false}'
        return '{"ok":false}'

    return handler
