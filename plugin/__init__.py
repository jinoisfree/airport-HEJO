"""hejo_app 플러그인 루트(`$HERMES_HOME/plugins/hejo_app/`로 복사되는 폴더).

백엔드 API는 `dashboard/manifest.json`의 `api` 파일(`dashboard/plugin_api.py`)이 `router`를 내놓아 마운트된다.
에이전트 쪽(Hermes 플러그인 로더가 이 파일의 `register(ctx)`를 부를 때)에는 공용 서식 스킬을 등록한다(10단계 추가 7):
`ctx.register_skill("format", …)` → 직원은 `skill_view('hejo_app:format')`으로 읽는다. 개발실 도구(hejo_studio·hejo_devroom)와
금융 총괄 도구(hejo_finance), 헤드 도구(hejo_head), 헤드 보안 입력 도구(hejo_secure_input), 기기 도구(hejo_device),
금고 잠금 요청 도구(hejo_vault_request)는
공개 문맥이 지원될 때만 등록한다.
스킬은 플러그인 폴더 안에 그대로 두고 `~/.hermes/skills`로 복사하지 않는다.
"""

from __future__ import annotations

import logging
from pathlib import Path

_log = logging.getLogger(__name__)

FORMAT_SKILL_NAME = "format"
FORMAT_SKILL_DESCRIPTION = (
    "HEJO 채팅 답의 서식 규칙(제목·강조·코드·목록·인용·체크·표·색·안내 상자·멘션)과 쓰는 때. "
    "HEJO 앱 채팅 답에만 쓰고 고객에게 보내는 글·외부 전송 인자·파일 내용에는 쓰지 않는다."
)


def format_skill_path() -> Path:
    return Path(__file__).resolve().parent / "hejo_app" / "skills" / "format" / "SKILL.md"


def register(ctx) -> None:
    """공용 서식 스킬 등록. 실패(파일 없음·이름 충돌·`register_skill` 없는 구버전 등)는 경고만 남기고 시작을 막지 않는다."""
    try:
        ctx.register_skill(FORMAT_SKILL_NAME, format_skill_path(), description=FORMAT_SKILL_DESCRIPTION)
    except Exception as exc:  # noqa: BLE001 - 어떤 실패도 플러그인(대시보드 API) 시작을 막지 않는다
        _log.warning("hejo_app 서식 스킬을 등록하지 못했습니다: %s", type(exc).__name__)

    if not callable(getattr(ctx, "register_tool", None)):
        return
    try:
        from .hejo_app.adapter import studio_home_profile
        from .hejo_app.studio import TOOL_SCHEMA, make_handler
        # 대시보드가 불러온 런타임만 쓴다. 프로필 플러그인의 별도 모듈 인스턴스에는
        # 활성 전달이 없고 별도 DB를 열면 권한의 원본이 둘이 된다.
        import sys

        def dispatch_studio(profile, session, args):
            runtime = sys.modules.get("hejo_app.runtime")
            expected = Path(__file__).resolve().parent / "hejo_app" / "runtime.py"
            if runtime is None or Path(runtime.__file__).resolve() != expected:
                raise RuntimeError("개발실 중계가 연결되지 않았습니다.")
            return runtime.dispatch_studio(profile, session, args)

        ctx.register_tool(name=TOOL_SCHEMA["name"], toolset="hejo_studio",
                          schema=TOOL_SCHEMA, handler=make_handler(ctx, studio_home_profile, dispatch_studio))
    except Exception as exc:
        _log.warning("개발실 도구를 등록하지 못했습니다: %s", type(exc).__name__)

    try:
        from .hejo_app.adapter import studio_home_profile
        from .hejo_app.studio.devroom import TOOL_SCHEMA as DEVROOM_SCHEMA, make_handler as make_devroom_handler
        import sys

        def dispatch_devroom(profile, session, args):
            runtime = sys.modules.get("hejo_app.runtime")
            expected = Path(__file__).resolve().parent / "hejo_app" / "runtime.py"
            if runtime is None or Path(runtime.__file__).resolve() != expected:
                raise RuntimeError("개발실 중계가 연결되지 않았습니다.")
            return runtime.dispatch_devroom(profile, session, args)

        # 개발팀장 도구(계약 1.9.1 "개발팀장 도구 hejo_devroom"). 툴셋은 팀장으로 지정된 직원에게만 켠다.
        ctx.register_tool(name=DEVROOM_SCHEMA["name"], toolset="hejo_devroom",
                          schema=DEVROOM_SCHEMA, handler=make_devroom_handler(ctx, studio_home_profile, dispatch_devroom))
    except Exception as exc:
        _log.warning("개발팀장 도구를 등록하지 못했습니다: %s", type(exc).__name__)

    try:
        from .hejo_app.adapter import studio_home_profile
        from .hejo_app.finance_tool import TOOL_SCHEMA as FINANCE_SCHEMA, make_handler as make_finance_handler
        import sys

        def dispatch_finance(profile, session, args):
            runtime = sys.modules.get("hejo_app.runtime")
            expected = Path(__file__).resolve().parent / "hejo_app" / "runtime.py"
            if runtime is None or Path(runtime.__file__).resolve() != expected:
                raise RuntimeError("금융 도구 중계가 연결되지 않았습니다.")
            return runtime.dispatch_finance(profile, session, args)

        # 금융 총괄 도구(계약 1.9.1 "금융 총괄 도구 hejo_finance"). 툴셋은 금융 총괄로 지정된 직원에게만 켠다.
        ctx.register_tool(name=FINANCE_SCHEMA["name"], toolset=FINANCE_SCHEMA["name"],
                          schema=FINANCE_SCHEMA, handler=make_finance_handler(ctx, studio_home_profile, dispatch_finance))
    except Exception as exc:
        _log.warning("금융 총괄 도구를 등록하지 못했습니다: %s", type(exc).__name__)

    try:
        from .hejo_app.adapter import head_home_profile
        from .hejo_app.head.tool import TOOL_SCHEMA as HEAD_SCHEMA, make_handler as make_head_handler
        import sys

        def dispatch_head(profile, session, args):
            # Hermes 공유 게이트웨이는 헤드 프로필에 복제된 이 사본의 도구를 루트 설치본의 런타임과 같은
            # 프로세스에서 실행한다. 이 사본 또는 루트 설치본의 런타임만 중계 대상으로 받는다.
            from .hejo_app.hermes_gateway import profile_home

            runtime = sys.modules.get("hejo_app.runtime")
            own = Path(__file__).resolve().parent / "hejo_app" / "runtime.py"
            root = profile_home("default").resolve(strict=True) / "plugins" / "hejo_app" / "hejo_app" / "runtime.py"
            if runtime is None or Path(runtime.__file__).resolve() not in (own, root.resolve()):
                raise RuntimeError("헤드 도구 중계가 연결되지 않았습니다.")
            return runtime.dispatch_head(profile, session, args)

        # 헤드 도구(계약 1.9.1 "헤드 도구 hejo_head"). 툴셋은 헤드로 지정된 직원에게만 켠다.
        # 공유 게이트웨이에서는 프로세스 홈이 루트이므로 요청 범위 홈으로 프로필을 대조한다.
        ctx.register_tool(name=HEAD_SCHEMA["name"], toolset=HEAD_SCHEMA["name"],
                          schema=HEAD_SCHEMA, handler=make_head_handler(ctx, head_home_profile, dispatch_head))
    except Exception as exc:
        _log.warning("헤드 도구를 등록하지 못했습니다: %s", type(exc).__name__)

    try:
        from .hejo_app.adapter import head_home_profile
        from .hejo_app.head.secure_input_tool import TOOL_SCHEMA as SECURE_SCHEMA, make_handler as make_secure_handler
        from .hejo_app.head.secure_input_tool import failed as secure_failed
        import sys

        def dispatch_secure_input(profile, session, args):
            # hejo_head와 같은 중계 대상 확인(공유 게이트웨이에서 헤드 프로필 사본의 도구가 루트 런타임과 같은 프로세스에서 돈다).
            from .hejo_app.hermes_gateway import profile_home

            runtime = sys.modules.get("hejo_app.runtime")
            if runtime is None:
                return secure_failed("runtime_module")
            own = Path(__file__).resolve().parent / "hejo_app" / "runtime.py"
            root = profile_home("default").resolve(strict=True) / "plugins" / "hejo_app" / "hejo_app" / "runtime.py"
            if Path(runtime.__file__).resolve() not in (own, root.resolve()):
                return secure_failed("runtime_install")
            return runtime.dispatch_secure_input(profile, session, args)

        # 보안 입력 도구(계약 6절 "보안 입력 카드", 75차). 툴셋은 헤드로 지정된 직원에게만 켠다. 300초까지 기다리는 동기 도구다.
        ctx.register_tool(name=SECURE_SCHEMA["name"], toolset=SECURE_SCHEMA["name"],
                          schema=SECURE_SCHEMA, handler=make_secure_handler(ctx, head_home_profile, dispatch_secure_input))
    except Exception:
        _log.warning("hejo_secure_input failed: registration")

    try:
        from .hejo_app.adapter import device_home_profile
        from .hejo_app.device_tool import TOOL_SCHEMA as DEVICE_SCHEMA, make_handler as make_device_handler

        ctx.register_tool(name=DEVICE_SCHEMA["name"], toolset=DEVICE_SCHEMA["name"],
                          schema=DEVICE_SCHEMA, handler=make_device_handler(ctx, device_home_profile))
    except Exception as exc:
        _log.warning("기기 도구를 등록하지 못했습니다: %s", type(exc).__name__)

    try:
        import sys
        from .hejo_app.adapter import studio_home_profile
        from .hejo_app.head.vault_request_tool import TOOL_SCHEMA as VAULT_SCHEMA, make_handler as vault_handler

        location = Path(__file__).resolve().parent
        if location.parents[2].name == "profiles" and location.parent.name == "plugins":
            from .hejo_app.head.vault_request_tool import register_staff
            from .hejo_app.hermes_gateway import profile_home

            if (ctx.profile_name == location.parents[1].name
                    and location == profile_home(ctx.profile_name).resolve(strict=True) / "plugins" / "hejo_app"):
                register_staff(ctx)
            return

        def request_lock(profile, session, manager):
            runtime = sys.modules.get("hejo_app.runtime")
            expected = Path(__file__).resolve().parent / "hejo_app" / "runtime.py"
            if runtime is None or Path(runtime.__file__).resolve() != expected:
                return False
            return runtime.dispatch_vault_request(profile, session, manager)

        ctx.register_tool(name=VAULT_SCHEMA["name"], toolset=VAULT_SCHEMA["name"],
                          schema=VAULT_SCHEMA, handler=vault_handler(ctx, studio_home_profile, request_lock))
    except Exception:
        _log.warning("금고 잠금 요청 도구를 등록하지 못했습니다.")
