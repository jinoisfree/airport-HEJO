"""헤드 보안 입력 도구 hejo_secure_input(75차, 계약 6절 **보안 입력 카드**).

- 헤드로 지정된 프로필의 HEJO 주제 세션에서만 작용하고 그 밖에서는 `{"status":"failed"}`다. 신원 대조는 hejo_head와 같다(등록 프로필 ==
  호출 프로필 == 요청 범위 홈 프로필, session_id 필수 → 런타임에서 지금의 헤드인지와 그 세션의 헤드 주제를 확인).
- 호출하면 직전 작업 탭 확인과 일치하는 브라우저 탭·문서·출처와 `text`면 초점 입력 요소를
  기억해 요청을 만들고, 사용자의 입력·취소·만료(300초)까지 이 도구 스레드에서 기다린다(Hermes는 동기 도구를 도구 실행 스레드에서
  부른다. 대시보드 이벤트 루프는 막지 않는다). 결과는 `{"status", "length"?}`뿐이고 값은 없다.
- 헤드 지정이 바뀌면 이 툴셋도 새 헤드에 켜고 옛 헤드에서 끈다(`follow_head`, 최선 노력).
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
from collections.abc import Callable
from typing import Any

from . import browser_cdp
from .secure_input import FAILED, MODES, UNCONFIRMED, SecureInputs, validate_result

TOOLSET = "hejo_secure_input"
LABEL_MAX = 80
CDP_TIMEOUT = 10.0

TAB_PROBE = ('f = cdp("Page.getFrameTree")["frameTree"]["frame"]\n'
             'print("HEJO_TAB", f["id"], f["loaderId"])')
INPUT_GUIDANCE = (
    "OTP·인증번호·결제 비밀번호를 채팅으로 묻거나 받지 마세요. "
    "글자는 입력 칸을 눌러 커서를 둔 뒤 mode=text로, 화면 숫자판이 보이면 mode=keypad로 준비하세요. "
    "같은 기본 브라우저 세션에서 browser_exec의 code에 아래 두 줄만 넣어 단독 실행하세요.\n"
    f"{TAB_PROBE}\n"
    f"성공 직후 다른 도구 없이 {TOOLSET}(mode, label)로 보안 입력 카드를 한 번 요청하세요. "
    "이 도구를 tool_call로 불러야 하면 형식 확인(tool_search·tool_describe)은 작업 탭 확인 전에 끝내고, "
    "확인 성공 직후에는 tool_call로 이 도구 하나만 호출하세요. "
    "작업 탭 식별자를 답변에 쓰지 말고 사용자에게 직접 입력을 맡기지 마세요. "
    "label에는 값 없이 짧은 설명만 쓰세요. 입력한 값은 화면이나 페이지에서 다시 읽지 마세요. "
    "entered일 때만 다음 단계로 진행하세요. 글자 입력 또는 버튼 누름만 확인된 상태이며 결제 승인을 대신하지 않습니다. "
    "그 밖의 결과는 모두 중지하세요. unconfirmed는 일부 또는 전부 입력됐을 수 있으므로 미입력으로 알리거나 다시 보내지 마세요. "
    "자동으로 재요청하지 마세요. 새 요청은 사용자가 새로 지시한 경우에만 하세요. "
    "비밀이 보이지 않는 로그인 상태나 해당 주문 접수·완료 표시를 별도로 확인한 뒤에만 성공을 보고하세요. "
    "사이트 결과가 불분명하면 확인되지 않아 중지했다고 알리고 로그인·주문·결제를 반복하지 마세요."
)

TOOL_SCHEMA = {
    "name": TOOLSET,
    "description": (
        "HEJO가 보안 입력 카드로 받은 값을 브라우저에 직접 입력합니다. "
        "텍스트 입력 칸에 커서가 없으면 text 요청은 즉시 failed입니다. "
        "사용자가 입력하거나 취소하거나 300초가 지날 때까지 기다린 뒤 status를 돌려줍니다. entered에만 length가 있습니다. "
        f"{INPUT_GUIDANCE}"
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
_UNCONFIRMED = json.dumps({"status": UNCONFIRMED}, separators=(",", ":"))
log = logging.getLogger("hejo_app")


def failed(stage: str) -> str:
    """내부에서 지정한 고정 단계명만 기록하고 호출자에게는 같은 실패 응답을 보낸다."""
    log.warning("hejo_secure_input failed: %s", stage)
    return _FAILED


def _dumps(body: dict[str, Any]) -> str:
    return json.dumps(body, ensure_ascii=False, separators=(",", ":"))


def _parse(args: Any) -> tuple[str, str] | None:
    if not isinstance(args, dict) or set(args) != {"mode", "label"}:
        return None
    mode, label = args["mode"], args["label"]
    if mode not in MODES or not isinstance(label, str):
        return None
    if not label.strip() or len(label) > LABEL_MAX or not label.isprintable():
        return None
    return mode, label.strip()


def handle(service: Any, profile: str, session: str, args: Any, *, delivery_id: str, binding: tuple[str, str],
           live: Callable[[], bool], cdp_url_for=None) -> str:
    """웹 UI의 중계 작업 스레드에서 실제 호출과 원 전달이 모두 살아 있는 동안에만 대기한다."""
    stage = "arguments"
    try:
        parsed = _parse(args)
        if parsed is None:
            return failed(stage)
        stage = "head"
        head = getattr(service, "head", None)
        store: SecureInputs | None = getattr(service, "secure_inputs", None)
        if (head is None or store is None or not all(isinstance(s, str) and s.strip()
                                                     for s in (profile, session, delivery_id))):
            return failed(stage)
        assignment = head.mem.state()
        if assignment.profile != profile:
            return failed(stage)
        stage = "session"
        topic = head.mem.secure_input_topic(profile, session, delivery_id)

        def authorized() -> bool:
            state = head.mem.state()
            return (state.profile == profile and state.revision == assignment.revision
                    and head.mem.secure_input_topic(profile, session, delivery_id) == topic and live())

        if not topic or not live():
            return failed(stage)
        mode, label = parsed
        stage = "cdp"
        url = (cdp_url_for or browser_cdp.cdp_url_for)(profile)
        if not url:
            return failed(stage)
        stage = "focus"
        focus = asyncio.run(browser_cdp.focus_snapshot(url, binding=binding, element=mode == "text", timeout=CDP_TIMEOUT))
        if focus is None:
            return failed(stage)
        stage = "card"
        request = store.create(profile=profile, session=session, topic_id=topic, mode=mode, label=label,
                               focus=focus, live=authorized)
        if request is None:
            return failed(stage)
        stage = "input"
        result = store.wait(request)
        return failed(stage) if result["status"] == FAILED else _dumps(result)
    except Exception:  # noqa: BLE001
        if stage != "input":
            return failed(stage)
        return _dumps(store.abandon(request))


def make_handler(ctx, home_profile, relay):
    """hejo_head와 같은 신원 대조: 등록 프로필 == ctx.profile_name == 홈 프로필, session_id 필수."""
    registered = ctx.profile_name
    origin = home_profile()
    pid = os.getpid()

    def handler(args, **kwargs):
        stage = "identity"
        try:
            session = kwargs.get("session_id")
            if not (isinstance(session, str) and session.strip() and session.isprintable()):
                return failed("session_missing")
            if not (pid == os.getpid() and isinstance(registered, str) and registered.strip()
                    and registered == origin == ctx.profile_name == home_profile()):
                return failed(stage)
            if not isinstance(args, dict):
                return failed("arguments")
            payload = dict(args)
            if _parse(payload) is None:
                return failed("arguments")
            stage = "relay"
            result = relay(registered, session, payload)
            return _dumps(validate_result(result, payload["mode"]))
        except Exception:  # noqa: BLE001
            return _UNCONFIRMED if stage == "relay" else failed(stage)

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
        except Exception:  # noqa: BLE001
            log.warning("hejo_secure_input failed: toolset")
