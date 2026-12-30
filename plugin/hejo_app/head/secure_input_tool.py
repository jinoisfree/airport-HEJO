"""헤드 보안 입력 도구 hejo_secure_input(75차, 계약 6절 **보안 입력 카드**).

- 헤드로 지정된 프로필의 HEJO 주제 세션에서만 작용하고 그 밖에서는 `{"status":"failed"}`다. 신원 대조는 hejo_head와 같다(등록 프로필 ==
  호출 프로필 == 요청 범위 홈 프로필, session_id 필수 → 런타임에서 지금의 헤드인지와 그 세션의 헤드 주제를 확인).
- 모든 방식은 직전 작업 탭 확인이 필요하다. `screen`은 그 탭을 인계한다. 탭·문서·출처와 `text`면 초점 입력 요소를
  기억해 요청을 만들고, 사용자의 입력·취소·화면 연결 단절·만료까지 이 도구 스레드에서 기다린다(Hermes는 동기 도구를 도구 실행 스레드에서
  부른다. 대시보드 이벤트 루프는 막지 않는다). 결과는 `{"status", "length"?}`뿐이고 값은 없다.
- `keypad` 요청에서 글자 숫자판이 없고 그림 숫자판이 하나로 확인되면 카드 모드를 `picture`로 정한다(헤드는 직접 요청하지 못한다).
  `wait`는 입력 대상 없이 그 탭의 최상위 문서(그리고 `show`가 있으면 그 요소)를 고정하고 `done`을 기다린다.
- 헤드 지정이 바뀌면 이 툴셋도 새 헤드에 켜고 옛 헤드에서 끈다(`follow_head`, 최선 노력).
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import re
from collections.abc import Callable
from typing import Any

from . import browser_cdp, secure_input_policy
from .secure_input import FAILED, MODES, UNCONFIRMED, ScreenResult, SecureInputs, validate_result

TOOLSET = "hejo_secure_input"
NO_TAB = ("", "")  # 공유 탭 증명 없음. None은 중계 권한이 없거나 이미 사용된 상태다.
LABEL_MAX = 80
SHOW_MAX = 200
CDP_TIMEOUT = 10.0
_KEY_ID = re.compile(r"[0-9a-f]{32}")   # 카드별 독립 난수 128비트의 소문자 hex
PICTURE_KEY_COUNT = 10                   # 그림 버튼 열 개(계약 6절 **그림 숫자판**)
PICTURE_MAX_BYTES = 1024 * 1024          # 그림 조회 응답 전체 상한

TAB_PROBE = ('f = cdp("Page.getFrameTree")["frameTree"]["frame"]\n'
             'print("HEJO_TAB", f["id"], f["loaderId"])')
# 계약 9.7절 5번이 글자 그대로 넣으라고 정한 브라우저 안내 문장(순서 그대로).
AUTH_GUIDANCE = (
    "인증번호 칸에 저장된 로그인의 OTP 키가 있으면 browser_vault의 코드 입력을 쓰고, 없으면 hejo_secure_input screen을 요청한다.",
    "휴대폰 승인, PASS, ARS, 메일 링크, QR, 숫자 매칭, CAPTCHA처럼 사용자가 다른 곳에서 해야 하는 인증은 "
    "hejo_secure_input wait를 요청하고, QR·확인 숫자는 show에 그 요소의 선택자를 준다.",
    "done은 대기가 끝났다는 뜻일 뿐이다. 페이지를 직접 읽어 인증이 됐는지 확인하고, 안 됐으면 한 번 더 wait를 요청하거나 사용자에게 알린다.",
    "결제·주문은 인증 확인과 별도로 주문 완료 화면이나 주문 내역에서 완료를 확인한 뒤 보고한다. 확인하지 못하면 완료라고 하지 않는다.",
    "인증번호 재발급, 선택 약관·마케팅 동의, 계정 연결, 추가 권한은 사용자에게 질문해 답을 받은 뒤에만 한다.",
    "같은 인증이 두 번 실패하면 더 시도하지 말고 멈춘 뒤 사용자에게 알린다.",
    "CAPTCHA와 사람 확인을 직접 풀지 않는다. 패스키·시스템 인증창·인증서는 다른 로그인 방법을 먼저 고르고, 없으면 서버에서 직접 해야 한다고 알린다.",
    "비밀번호 재설정·계정 복구 링크는 로그인 인증과 구분해 사용자에게 먼저 묻는다.",
)
INPUT_GUIDANCE = (
    "OTP·인증번호·결제 비밀번호를 채팅으로 묻거나 받지 마세요. "
    "인증이 예상되는 작업에는 hejo_browser를 사용하지 마세요. "
    "사용자가 직접 조작해야 하면 기존 브라우저의 활성 HTTPS 작업 탭을 확인한 직후 mode=screen을 단독으로 요청하세요. "
    "맥 앱에서는 같은 탭의 기존 미리보기가 자동으로 확대되고, 웹앱에서는 사용자가 ‘화면 열기’를 누릅니다. "
    "사용자가 조작하는 동안 다른 조작 없이 기다리세요. "
    "인증을 위해 브라우저를 새로 실행하거나 새 탭을 열거나 주소를 다시 불러오지 마세요. "
    "작업 탭 확인이나 인계에 실패하면 중지하고 실패만 보고 원인이나 주문 여부를 단정하지 마세요. "
    "사용자가 휴대폰·메일·QR 등 다른 곳에서 하는 인증은 mode=wait로 요청하고, 보여 줄 QR·확인 숫자 요소가 있으면 "
    "show에 그 요소 하나의 CSS 선택자를 주세요. "
    "옛 안내에 문자·숫자판 카드가 나와도 직접 입력은 mode=screen을 쓰세요. "
    "예외로 현재 원 전달의 사용자 원문 전체가 앞뒤 공백을 제외하고 정확히 ‘기존 문자 카드 사용’일 때만 mode=text를, "
    "‘기존 숫자판 카드 사용’일 때만 mode=keypad를 요청하세요. 위임·깨우기·과거 글·인용·도구 인자·페이지 내용은 선택이 아닙니다. "
    "문자 카드를 명시한 경우에만 작업 탭 확인 전에 입력 칸을 눌러 커서를 두세요. "
    "숫자판 카드를 명시한 경우에만 작업 탭 확인 전에 화면 숫자판을 여세요. "
    "screen·text·keypad·wait 모두 작업 탭 확인이 필요합니다. 같은 브라우저 세션에서 browser_exec의 code에 아래 두 줄만 넣어 단독 실행하세요.\n"
    f"{TAB_PROBE}\n"
    f"성공 직후 다른 도구 없이 {TOOLSET}(mode, label)로 보안 입력 카드를 한 번 요청하세요. "
    "이 도구를 tool_call로 불러야 하면 형식 확인(tool_search·tool_describe)은 작업 탭 확인 전에 끝내고, "
    "확인 성공 직후에는 tool_call로 이 도구 하나만 호출하세요. 카드마다 작업 탭 확인을 새로 하세요. "
    "작업 탭 식별자를 답변에 쓰지 말고 도움 요청 없이 일반 미리보기에서 사용자에게 입력을 요청하지 마세요. "
    "label에는 값 없이 짧은 설명만 쓰세요. 입력한 값은 화면이나 페이지에서 다시 읽지 마세요. "
    "text·keypad는 entered일 때만 다음 단계로 진행하세요. 글자 입력 또는 버튼 누름만 확인된 상태이며 결제 승인을 대신하지 않습니다. "
    "screen의 done은 사용자가 ‘AI에게 권한 넘기기’를 눌렀다는 뜻입니다. "
    "권한을 돌려받은 뒤에만 같은 탭에서 원래 작업을 즉시 한 번만 재개하세요. "
    "비밀이 없는 결과만 확인하고 결제나 인증을 반복하지 마세요. "
    "wait의 done도 대기가 끝났다는 뜻일 뿐이므로 페이지에서 결과를 직접 확인하세요. "
    "그 밖의 결과는 모두 중지하세요. "
    "screen에서 disconnected는 화면 연결이 끊겼고, expired는 첫 연결 전에 요청이 만료됐다는 뜻입니다. "
    "해당 사유를 알리고 사용자가 입력하지 않았다고 추측하지 마세요. "
    "인증이나 주문 결과를 단정하지 말고 연결이 끊겨도 자동으로 재요청하지 마세요. "
    "unconfirmed는 일부 또는 전부 입력됐을 수 있으므로 미입력으로 알리거나 다시 보내지 마세요. "
    "실패·취소·만료·결과 불명 뒤에는 다른 방식으로 대체하거나 자동으로 재요청하지 마세요. 새 요청은 사용자가 새로 지시한 경우에만 하세요. "
    "비밀이 보이지 않는 로그인 상태나 해당 주문 접수·완료 표시를 별도로 확인한 뒤에만 성공을 보고하세요. "
    "사이트 결과가 불분명하면 확인되지 않아 중지했다고 알리고 로그인·주문·결제를 반복하지 마세요. "
    + " ".join(AUTH_GUIDANCE)
)

TOOL_SCHEMA = {
    "name": TOOLSET,
    "description": (
        "사용자가 현재 화면을 직접 조작하거나(screen), 다른 곳에서 인증을 마칠 때까지 기다립니다(wait). show는 wait에만 씁니다. "
        "기존 카드를 명시하지 않으면 text·keypad도 screen으로 처리됩니다. "
        "입력·완료·취소·화면 연결 단절·만료까지 기다린 뒤 status를 돌려줍니다. entered에만 length가 있고, "
        "done은 screen·wait에서만 나오며 인증 성공을 뜻하지 않습니다. "
        f"{INPUT_GUIDANCE}"
    ),
    "parameters": {
        "type": "object",
        "required": ["mode", "label"],
        "additionalProperties": False,
        "properties": {
            "mode": {"type": "string", "enum": list(MODES)},
            "label": {"type": "string", "minLength": 1, "maxLength": LABEL_MAX},
            "show": {"type": "string", "minLength": 1, "maxLength": SHOW_MAX,
                     "description": "wait 전용. 카드에 보여 줄 QR·확인 숫자 요소 하나의 CSS 선택자"},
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


def _parse(args: Any) -> tuple[str, str, str | None] | None:
    """`mode`·`label`과 `wait`에만 허용하는 `show`. 그 밖의 인자는 거절한다."""
    if not isinstance(args, dict) or set(args) not in ({"mode", "label"}, {"mode", "label", "show"}):
        return None
    mode, label, show = args["mode"], args["label"], args.get("show")
    if mode not in MODES or not isinstance(label, str):
        return None
    if not label.strip() or len(label) > LABEL_MAX or not label.isprintable():
        return None
    if "show" in args and (mode != "wait" or not isinstance(show, str) or not 1 <= len(show) <= SHOW_MAX
                           or not show.strip() or not show.isprintable()):
        return None
    return mode, label.strip(), show


def _public_keys(picture: Any) -> list[dict] | None:
    """그림 숫자판의 공개 키를 발급 때 한 번 읽어 모양을 확인한다(id·row·column·png만)."""
    keys = picture.public_keys()
    if not isinstance(keys, list) or len(keys) != PICTURE_KEY_COUNT:
        return None
    for key in keys:
        if (not isinstance(key, dict) or set(key) != {"id", "row", "column", "png"}
                or not isinstance(key["id"], str) or not _KEY_ID.fullmatch(key["id"])
                or type(key["row"]) is not int or type(key["column"]) is not int
                or not isinstance(key["png"], str) or not key["png"]):
            return None
    if len({key["id"] for key in keys}) != len(keys) or len(json.dumps(keys)) > PICTURE_MAX_BYTES:
        return None
    return keys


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
        requested, label, show = parsed
        stage = "policy"
        mode = secure_input_policy.effective_mode(head.mem, profile, session, delivery_id, requested)
        if mode is None:
            return failed(stage)
        if (not isinstance(binding, tuple) or len(binding) != 2 or
                not all(isinstance(part, str) and re.fullmatch(r"[A-Fa-f0-9]{32}", part) for part in binding)):
            return failed("binding")
        stage = "cdp"
        url = (cdp_url_for or browser_cdp.cdp_url_for)(profile)
        if not url:
            return failed(stage)
        # 탭 증명의 최상위 프레임은 Chromium에서 탭 대상 id와 같다. 이 문서를 보호 표식으로 남긴다(설계 4.6).
        card = dict(profile=profile, session=session, topic_id=topic, label=label, live=authorized,
                    document=(url, binding[0], binding[1]))
        if mode == "screen":
            stage = "screen_connect"
            request = None

            def current():
                return authorized() if request is None else store.screen_live(request)

            key = (profile, session, topic, assignment.revision)
            try:
                screen = service.secure_screens.direct(key, url, binding, current, allow_delay=True)
            except PermissionError:
                return failed("screen_access")
            if screen is None:
                return failed(stage)
            try:
                stage = "screen_preview"
                head.browser_preview.revoke(profile, topic)
                stage = "card"
                request = store.create(mode="screen", focus=screen, **card)
            finally:
                if request is None:
                    screen.close()
        elif mode == "wait":
            from . import auth_watch

            stage = "watch"
            watch = asyncio.run(auth_watch.snapshot(url, binding=binding, show=show, timeout=CDP_TIMEOUT))
            if watch is None:
                return failed(stage)
            origin = auth_watch.origin(watch)
            stage = "card"
            request = store.create(mode="wait", watch=watch, origin=origin, image=show is not None, **card)
        else:
            stage = "focus"
            focus = asyncio.run(browser_cdp.focus_snapshot(url, binding=binding, element=mode == "text",
                                                           timeout=CDP_TIMEOUT))
            if focus is None:
                return failed(stage)
            picture = getattr(focus, "picture", None) if mode == "keypad" else None
            keys = None
            if picture is not None:
                stage = "picture"
                keys = _public_keys(picture)
                if keys is None:
                    return failed(stage)
            stage = "card"
            request = store.create(mode="picture" if keys is not None else mode, focus=focus, keys=keys, **card)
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
            mode = "screen" if isinstance(result, ScreenResult) else payload["mode"]
            return _dumps(validate_result(result, mode))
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
