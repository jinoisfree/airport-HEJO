"""공개 호출 문맥에서만 대시보드의 활성 전달로 기기 요청을 보낸다."""

import json
import os
import sys
from pathlib import Path

from .device_contract import FIELDS, valid

TOOL_SCHEMA = {
    "name": "hejo_device",
    "description": (
        "HEJO 기기에서 사용자 허락을 받아 작업합니다. op에 따라 payload에 해당 키만 넣으세요. "
        "command(name은 date, uptime, pwd 중 하나), read(path), write(path,text), "
        "observe(app), click(app,element), type(app,element,text). "
        "path는 작업 폴더 기준 상대 경로입니다. 서버 전용 창의 app은 등록된 웹 대상 이름, element는 HTML ID입니다. "
        "사용자가 명시한 내 데스크톱에서만 app은 전면 앱 번들 ID, element는 접근성 요소 ID입니다. "
        "주소나 스크립트를 보내지 마세요. "
        "실패하면 다른 경로로 대신 실행하지 마세요."
    ),
    "parameters": {
        "type": "object", "required": ["op", "payload"], "additionalProperties": False,
        "properties": {
            "op": {"type": "string", "enum": list(FIELDS)},
            "payload": {
                "type": "object", "additionalProperties": False,
                "properties": {key: {"type": "string", "minLength": 1, "maxLength": 4096}
                               for key in sorted(set.union(*FIELDS.values()))},
            },
        },
    },
}

UNAVAILABLE = json.dumps({"ok": False, "error": "unavailable"})
DENIED = json.dumps({"ok": False, "error": "denied"})


def make_handler(ctx, home_profile):
    profile = ctx.profile_name
    origin = home_profile()
    pid = os.getpid()
    expected = Path(__file__).resolve().with_name("runtime.py")

    def handler(args, **kwargs):
        try:
            session = kwargs.get("session_id")
            if not (isinstance(session, str) and session.strip() and isinstance(profile, str)
                    and profile.strip() and profile == origin == ctx.profile_name == home_profile() and valid(args)):
                return DENIED
            # 프로필 로더 쪽에서 새 런타임을 만들거나 다른 설치의 채널을 사용하지 않는다.
            runtime = sys.modules.get("hejo_app.runtime")
            if pid != os.getpid() or runtime is None or Path(runtime.__file__).resolve() != expected:
                return UNAVAILABLE
            return runtime.dispatch_device(profile, session, args)
        except Exception:
            return UNAVAILABLE

    return handler
