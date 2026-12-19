"""헤드 보안 입력 도구 hejo_secure_input(75차, 계약 6절 **보안 입력 카드**).

- 헤드로 지정된 프로필의 HEJO 주제 세션에서만 작용하고 그 밖에서는 `{"status":"failed"}`다. 신원 대조는 hejo_head와 같다(등록 프로필 ==
  호출 프로필 == 요청 범위 홈 프로필, session_id 필수 → 런타임에서 지금의 헤드인지와 그 세션의 헤드 주제를 확인).
- 호출하면 헤드 브라우저(브라우저 미리보기와 같은 CDP 주소, AI가 붙은 탭 우선)의 대상 탭·페이지 출처와 `text`면 초점 입력 요소를
  기억해 요청을 만들고, 사용자의 입력·취소·만료(300초)까지 이 도구 스레드에서 기다린다(Hermes는 동기 도구를 도구 실행 스레드에서
  부른다. 대시보드 이벤트 루프는 막지 않는다). 결과는 `{"status", "length"?}`뿐이고 값은 없다.
- 헤드 지정이 바뀌면 이 툴셋도 새 헤드에 켜고 옛 헤드에서 끈다(`follow_head`, 최선 노력).
"""

from __future__ import annotations

import asyncio
import json
import logging
import threading
from typing import Any

from . import browser_cdp
from .secure_input import FAILED, MODES, SecureInputs

TOOLSET = "hejo_secure_input"
LABEL_MAX = 80
CDP_TIMEOUT = 10.0

TOOL_SCHEMA = {
    "name": TOOLSET,
    "description": (
        "OTP·인증번호·결제 비밀번호처럼 웹 페이지에 직접 넣어야 하는 값을 사용자에게 AI가 볼 수 없는 보안 입력 카드로 받아 HEJO가 "
        "브라우저에 바로 넣습니다. 그런 값을 채팅으로 묻거나 받지 마세요. "
        "mode=text: 먼저 브라우저에서 그 입력 칸을 눌러 커서를 둔 뒤 부르세요. 커서가 있는 입력 칸이 없으면 바로 failed입니다. "
        "mode=keypad: 화면 숫자 키패드(결제 비밀번호 등)가 보일 때 부르세요. "
        "label은 사용자에게 보일 짧은 설명입니다(예: '네이버 2단계 인증번호'). "
        "사용자가 입력하거나 취소하거나 300초가 지날 때까지 기다린 뒤 status(entered·cancelled·expired·failed)와 넣은 글자 수 length만 "
        "돌려줍니다. 값은 돌려주지 않습니다. entered면 다음 단계(확인 단추 등)를 진행하고, failed면 페이지를 확인해 입력 칸을 다시 누른 뒤 "
        "한 번 더 요청하고, cancelled면 멈추고 사용자에게 다음 행동을 물으세요."
    ),
    "parameters": {
        "type": "object",
        "required": ["mode", "label"],
        "additionalProperties": False,
        "properties": {
            "mode": {"type": "string", "enum": list(MODES)},
            "label": {"type": "string", "minLength": 1, "maxLength": LABEL_MAX},
        },
    },
}

_FAILED = json.dumps({"status": FAILED}, separators=(",", ":"))
log = logging.getLogger("hejo_app")


def _dumps(body: dict[str, Any]) -> str:
    return json.dumps(body, ensure_ascii=False, separators=(",", ":"))


def _parse(args: Any) -> tuple[str, str] | None:
    if not isinstance(args, dict) or set(args) != {"mode", "label"}:
        return None
    mode, label = args["mode"], args["label"]
    if mode not in MODES or not isinstance(label, str):
        return None
    label = label.strip()
    if not 0 < len(label) <= LABEL_MAX or not label.isprintable():
        return None
    return mode, label


def _run(factory) -> Any:
    """코루틴을 이 스레드에 돌고 있는 루프가 없으면 그대로, 있으면 별도 스레드의 새 루프에서 끝까지 돌린다."""
    try:
        asyncio.get_running_loop()
    except RuntimeError:
        return asyncio.run(factory())
    box: dict[str, Any] = {}

    def work() -> None:
        try:
            box["value"] = asyncio.run(factory())
        except Exception as exc:  # noqa: BLE001 - 원인 문구는 남기지 않는다
            box["error"] = type(exc).__name__

    thread = threading.Thread(target=work, name="hejo-secure-input", daemon=True)
    thread.start()
    thread.join(CDP_TIMEOUT + 5)
    return box.get("value")


def handle(service: Any, profile: Any, session: Any, args: Any, *, cdp_url_for=None) -> str:
    """도구 한 번. 헤드 세션이 아니거나 브라우저·초점 입력 요소를 읽지 못하면 카드를 만들지 않고 바로 failed."""
    try:
        parsed = _parse(args)
        head = getattr(service, "head", None)
        store: SecureInputs | None = getattr(service, "secure_inputs", None)
        if (parsed is None or head is None or store is None or not isinstance(profile, str) or not profile
                or not isinstance(session, str) or not session.strip() or profile != head.scope.head()):
            return _FAILED
        flags = head.mem.head_session(profile, session)
        if flags is None:
            return _FAILED
        mode, label = parsed
        url = (cdp_url_for or browser_cdp.cdp_url_for)(profile)
        if not url:
            return _FAILED
        focus = _run(lambda: browser_cdp.focus_snapshot(url, element=mode == "text", timeout=CDP_TIMEOUT))
        if focus is None or profile != head.scope.head():
            return _FAILED
        request = store.create(profile=profile, session=session, topic_id=flags.topic_id, mode=mode, label=label,
                               focus=focus)
        if request is None:
            return _FAILED
        return _dumps(store.wait(request))
    except Exception as exc:  # noqa: BLE001 - 내부 오류 내용은 모델에게도 로그에도 남기지 않는다
        log.warning("hejo_secure_input 처리 실패: %s", type(exc).__name__)
        return _FAILED


def make_handler(ctx, home_profile, relay=None):
    """hejo_head와 같은 신원 대조: 등록 프로필 == ctx.profile_name == 홈 프로필, session_id 필수."""
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            session = kwargs.get("session_id")
            if not (isinstance(session, str) and session.strip()):
                return _FAILED
            if not (registered and registered == origin == ctx.profile_name == home_profile()):
                return _FAILED
            if relay is None:
                return _FAILED
            result = relay(registered, session, args)
            return result if isinstance(result, str) else _FAILED
        except Exception:  # noqa: BLE001
            return _FAILED

    return handler


# -- 툴셋을 헤드에 따라 켜고 끄기 -----------------------------------------------------------------------------------------
async def follow_head(service: Any, previous: str | None, current: str | None) -> None:
    """이 툴셋을 지금의 헤드에 켜고(꺼져 있으면) 옛 헤드에서 끈다. Hermes 목록에 없으면(플러그인 미등록·툴셋 표면 없음) 건너뛴다.
    실패는 기록만 하고 헤드 지정을 막지 않는다(도구는 헤드가 아닌 세션에서 어차피 failed다)."""
    for profile, enabled in ((current, True), (previous, False)):
        if not profile or (not enabled and profile == current):
            continue
        try:
            listed = next((t for t in await service._toolsets(profile) if t.name == TOOLSET), None)
            if listed is not None and bool(listed.enabled) != enabled:
                await asyncio.to_thread(service.admin.set_toolset, profile, TOOLSET, enabled)
        except Exception as exc:  # noqa: BLE001
            log.warning("보안 입력 툴셋을 헤드에 맞추지 못했습니다: %s", type(exc).__name__)
