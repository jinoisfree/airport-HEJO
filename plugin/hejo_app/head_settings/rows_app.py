"""설정 줄: 맥 앱 항목의 이름과 값의 모양, 그리고 헤드가 열어 줄 수 있는 맥 앱 화면.

값의 모양은 계약 6절 **맥 앱 설정**의 표가 원본이고, 표시 글은 설정 화면(`SettingsValues.swift` 등)과 같다. 값은 맥이 바꾸므로 `write`가 없다.
"""

from __future__ import annotations

import re
import unicodedata
from typing import Any, Callable

from ..head.types import Refused
from .row import UNKNOWN, At, Ctx, Row, on_off

Parse = Callable[[Any], Any]

_NOTIFY_KINDS = {"approval": "허락 대기", "question": "질문", "completed": "답 완료", "failed": "실패"}
_MODIFIERS = {"control": "⌃", "option": "⌥", "shift": "⇧", "command": "⌘"}
_KEYS = {k.lower(): k for k in (*"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", "Space")}
_COMBO_FORMAT = "control·option·command 중 하나 이상(shift는 덧붙일 수 있음)과 글쇠 하나(A~Z, 0~9, Space)를 +로 잇습니다."
_SERVER = re.compile(r"https?://([a-z0-9.-]+|\[[0-9a-f:.]+\])(:[0-9]{1,5})?/?", re.IGNORECASE | re.ASCII)


def _row(key: str, label: str, parse: Parse, choices: list[Any] | str, show: Callable[[Any], str], **extra: Any) -> Row:
    async def read(ctx: Ctx, _at: At) -> Any:
        return ctx.app.value(key)

    async def parse_value(_ctx: Ctx, _at: At, value: Any) -> Any:
        return parse(value)

    async def choose(_ctx: Ctx, _at: At) -> list[Any] | str:
        return choices

    return Row(**{"key": key, "label": label, "area": "app", "read": read, "parse": parse_value, "choices": choose,
                  "show": lambda v: "알 수 없음" if v is UNKNOWN else show(v), **extra})


def _pick(key: str, label: str, labels: dict[Any, str]) -> Row:
    """정해진 값 가운데 하나. 파이썬에서 같은 `1`·`1.0`·`True`를 구분하려고 형도 본다."""

    def parse(value: Any) -> Any:
        if not any(type(value) is type(v) and value == v for v in labels):
            raise Refused(f"고를 수 있는 값: {', '.join(f'{v}({text})' for v, text in labels.items())}")
        return value

    return _row(key, label, parse, list(labels), lambda v: labels.get(v, "알 수 없음"))


def _switch(key: str, label: str) -> Row:
    def parse(value: Any) -> bool:
        if not isinstance(value, bool):
            raise Refused("값은 true(켬) 또는 false(끔)여야 합니다.")
        return value

    return _row(key, label, parse, [True, False], on_off)


def _parse_kinds(value: Any) -> list[str]:
    if not isinstance(value, list) or not all(isinstance(v, str) and v in _NOTIFY_KINDS for v in value):
        raise Refused(f"알림 종류의 배열이어야 합니다: {', '.join(f'{k}({text})' for k, text in _NOTIFY_KINDS.items())}")
    return [kind for kind in _NOTIFY_KINDS if kind in value]


def _show_kinds(value: Any) -> str:
    return ", ".join(text for kind, text in _NOTIFY_KINDS.items() if kind in (value or [])) or "알리지 않음"


def _parse_name(value: Any) -> str:
    name = unicodedata.normalize("NFC", " ".join(value.split())) if isinstance(value, str) else ""  # 앱이 저장하는 모양
    if not 1 <= len(name) <= 20:
        raise Refused("펫 이름은 1~20자의 글이어야 합니다.")
    return name


def _parse_size(value: Any) -> int:
    if type(value) is not int or not 25 <= value <= 200:
        raise Refused("펫 크기는 25~200 사이의 정수(%)여야 합니다.")
    return value


def _parse_position(value: Any) -> None:
    if value is not None:
        raise Refused("펫 위치는 null(기본 자리)로만 바꿀 수 있습니다. 다른 자리는 펫을 직접 끌어 옮겨 주세요.")


def _parse_combo(value: Any) -> str:
    *mods, key = [part.strip().lower() for part in value.split("+")] if isinstance(value, str) else [""]
    if key not in _KEYS or not set(mods) - {"shift"} or len(set(mods)) != len(mods) or not set(mods) <= set(_MODIFIERS):
        raise Refused(f"{_COMBO_FORMAT} 예: control+option+H")
    return "+".join([*(m for m in _MODIFIERS if m in mods), _KEYS[key]])


def _show_combo(value: Any) -> str:
    if not value:
        return "알 수 없음"
    *mods, key = value.split("+")
    return "".join(_MODIFIERS.get(m, m) for m in mods) + key


# -- 맥 전용 실행: 언제나 카드를 받고, 카드를 누른 맥에서만 하고, 되돌릴 수 없다 -------------------------------------------------
def _parse_server(value: Any) -> str:
    """주소 모양만 본다(사용자 정보·경로·공백 없음). https만 받는 규칙과 포트 범위는 앱이 본다."""
    text = value.strip() if isinstance(value, str) else ""
    if not _SERVER.fullmatch(text):
        raise Refused("서버 주소는 https://example.com 꼴이어야 합니다. 사용자 이름(@)이나 경로는 넣을 수 없습니다.")
    return text


def _parse_true(value: Any) -> bool:
    if value is not True:
        raise Refused("값은 true만 됩니다.")
    return True


def _mac_only(key: str, label: str, parse: Parse, choices: str, show: Callable[[Any], str], note: str) -> Row:
    async def read(_ctx: Ctx, _at: At) -> Any:
        return UNKNOWN

    return _row(key, label, parse, choices, show, read=read, mac_only=True, card=lambda before, after: True,
                undo=lambda before, after: False, note=lambda before, after: note)


def _server(key: str, label: str, note: str) -> Row:
    return _mac_only(key, label, _parse_server, "서버 주소(예: https://example.com)", lambda v: v or "알 수 없음", note)


def _action(key: str, label: str, done: str, note: str) -> Row:
    return _mac_only(key, label, _parse_true, "true만 됩니다.", lambda v: done if v else "알 수 없음", note)


ROWS: tuple[Row, ...] = (
    _pick("app.body_size", "본문 글자 크기", {12: "작게 12", 13.5: "기본 13.5", 15: "크게 15", 17: "아주 크게 17"}),
    _pick("app.send_key", "보내기 키", {"enter": "Enter로 보내기 (Shift+Enter 줄바꿈)", "commandEnter": "⌘↩로 보내기 (Enter 줄바꿈)"}),
    _pick("app.send_mode", "답하는 중에 보내면", {"queue": "대기", "steer": "끼워 넣기 시도"}),
    _pick("app.tool_display", "도구·스킬 표시", {"detailed": "자세히", "summary": "요약", "off": "끔"}),
    _switch("app.message_buttons", "다시 시도 버튼"),
    _row("app.notify_kinds", "알려 줄 일", _parse_kinds,
         f"알릴 종류의 배열: {', '.join(f'{k}({text})' for k, text in _NOTIFY_KINDS.items())}. 빈 배열이면 알리지 않습니다.", _show_kinds),
    _pick("app.notify_display", "알림 표시 방식", {"system": "시스템 알림", "petBubble": "펫 말풍선"}),
    _switch("app.notify_sound", "알림 소리"),
    _row("app.pet_name", "펫 이름", _parse_name, "1~20자의 글", lambda v: v or "알 수 없음"),
    _row("app.pet_size", "펫 크기", _parse_size, "25~200 사이의 정수(%)", lambda v: "알 수 없음" if v is None else f"{v}%"),
    _row("app.pet_position", "펫 위치", _parse_position, "null만 됩니다(기본 자리로 초기화).",
         lambda v: "기본 자리" if v is None else "옮겨 둔 자리"),
    _switch("app.pet_bubble", "말풍선 항상 보이기"),
    _switch("app.pet_reply", "말풍선에서 바로 답하기"),
    _switch("app.three_tap", "세 손가락 탭"),
    _switch("app.control_room_box", "관제실 칸"),
    _pick("app.control_room_click", "관제실 칸을 누르면 갈 곳", {"chat": "관제실 대화", "memory": "관제 기록부"}),
    _pick("app.theme", "테마", {"system": "시스템 따름", "light": "라이트", "dark": "다크"}),
    _pick("app.reduce_motion", "동작 줄이기", {"followSystem": "시스템 따름", "alwaysOn": "항상 켬"}),
    _switch("app.menu_bar", "메뉴 막대 아이콘"),
    _switch("app.hot_key", "전역 단축키"),
    _row("app.hot_key_combo", "키 조합", _parse_combo,
         f"{_COMBO_FORMAT} 예: control+option+H", _show_combo),
    _switch("app.login_item", "로그인할 때 HEJO 열기"),
    _switch("app.auto_update", "자동 업데이트"),
    _switch("app.voice_greeting", "연결되면 먼저 인사하기"),
    _switch("app.voice_keeps", "터미널을 닫아도 통화 이어가기"),
    _pick("app.voice_idle_minutes", "조용하면 자동으로 끊기", {n: f"{n}분" for n in (1, 3, 5, 10)}),
    _server("app.server_add", "서버 추가", "‘바꾸기’를 누른 맥의 서버 목록에만 더해요."),
    _server("app.server_switch", "서버 전환", "‘바꾸기’를 누른 맥만 이 서버로 옮겨 연결해요."),
    _server("app.server_remove", "서버 목록에서 빼기", "‘바꾸기’를 누른 맥의 목록에서만 빠지고, 그 맥에 저장된 이 서버의 로그인 정보도 지워져요."),
    _action("app.logout", "로그아웃", "로그아웃", "‘바꾸기’를 누른 맥에서 로그아웃하고, 다시 쓰려면 그 맥에서 다시 로그인해야 해요."),
    _action("app.update", "업데이트 설치", "설치", "‘바꾸기’를 누른 맥에서 업데이트를 설치하고 앱이 다시 켜져요."),
)

# settings_open의 screen → (이름, 위치). 이름은 맥 앱 `SettingsAnchor`의 case 이름과 같다.
SCREENS: dict[str, tuple[str, str]] = {
    "bodySize": ("본문 글자 크기", "설정 > 채팅"),
    "sendKey": ("보내기 키", "설정 > 채팅"),
    "sendMode": ("답하는 중에 보내면", "설정 > 채팅"),
    "toolDisplay": ("도구·스킬 표시", "설정 > 채팅"),
    "retry": ("다시 시도 버튼", "설정 > 채팅"),
    "formatGuide": ("직원 답 서식 안내", "설정 > 채팅"),
    "permission": ("시스템 알림 권한", "설정 > 알림"),
    "events": ("알려 줄 일", "설정 > 알림"),
    "display": ("알림 표시 방식", "설정 > 알림"),
    "sound": ("알림 소리", "설정 > 알림"),
    "petName": ("펫 이름", "설정 > 펫"),
    "petSize": ("펫 크기", "설정 > 펫"),
    "bubble": ("말풍선 항상 보이기", "설정 > 펫"),
    "reply": ("말풍선에서 바로 답하기", "설정 > 펫"),
    "threeTap": ("세 손가락 탭", "설정 > 펫"),
    "preview": ("동작 미리보기", "설정 > 펫"),
    "resetPet": ("펫 위치 초기화", "설정 > 펫"),
    "controlRoomBox": ("관제실 칸", "설정 > 펫"),
    "employee": ("직원 선택과 고용, 직원 사진, 공유 라이브러리", "설정 > 직원"),
    "approval": ("승인 방식", "설정 > 직원"),
    "timeout": ("승인 시간 제한", "설정 > 직원"),
    "model": ("기본 모델", "설정 > 직원"),
    "reasoning": ("기본 추론", "설정 > 직원"),
    "tools": ("툴셋", "설정 > 직원"),
    "skills": ("스킬", "설정 > 직원"),
    "agentFormat": ("직원별 답 서식", "설정 > 직원"),
    "studioAccounts": ("계정 연결", "설정 > 직원"),
    "studioDevelopment": ("개발팀장", "설정 > 에이전트 관리"),
    "studioDevices": ("이 Mac 승인 등록", "설정 > 에이전트 관리 > 개발팀장"),
    "hireTemplate": ("고용 템플릿", "설정 > 직원"),
    "agentHeadManaged": ("관제탑 관리", "설정 > 직원"),
    "folder": ("새 프로젝트 기본 폴더", "설정 > 프로젝트"),
    "archive": ("보관한 주제", "설정 > 프로젝트"),
    "loginItem": ("로그인할 때 HEJO 열기", "설정 > 일반"),
    "menuBar": ("메뉴 막대 아이콘", "설정 > 일반"),
    "hotKey": ("전역 단축키", "설정 > 일반"),
    "keyCombo": ("키 조합", "설정 > 일반"),
    "theme": ("테마", "설정 > 일반"),
    "motion": ("동작 줄이기", "설정 > 일반"),
    "servers": ("서버 주소", "설정 > 연결"),
    "status": ("연결 상태", "설정 > 연결"),
    "login": ("로그인 및 로그아웃", "설정 > 연결"),
    "version": ("버전", "설정 > 정보"),
    "update": ("업데이트 확인", "설정 > 정보"),
    "logs": ("로그 폴더 열기", "설정 > 정보"),
    "diagnostics": ("진단 정보 복사", "설정 > 정보"),
    "head": ("헤드 지정", "설정 > 관제실"),
    "macPreview": ("서버 맥 미니 모니터", "설정 > 관제실"),
    "headMemoryProfile": ("기억 정리 담당", "설정 > 관제실"),
    "headScope": ("직원별 헤드 관리", "설정 > 관제실"),
    "headProactive": ("먼저 말 걸기", "설정 > 관제실"),
    "ratingFeedback": ("답 평가 전달", "설정 > 관제실"),
    "headVoice": ("음성대화", "설정 > 관제실"),
    "headMemory": ("관제 기록부", "설정 > 관제 기록부"),
    "vault": ("직원별 금고", "설정 > 금고"),
}
