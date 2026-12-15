"""채팅 원문 한 줄을 헤드 제어 문구(지정·해제, 관리 켬/끔, 상태, 기억 다시 만들기)로 해석한다. 순수 함수만 둔다."""

from __future__ import annotations

import re
from dataclasses import dataclass

from ..constants import PROFILE_NAME_PATTERN

_P = PROFILE_NAME_PATTERN.removeprefix("^").removesuffix("$")
# 동사 뒤 어미: "줘/ 줘/주세요/줄래/요" 등. 없어도 된다.
_GIVE = r"(?:\s*(?:줘요|줘|주세요|주실래요|줄래요|줄래|요))?"
# "~하다" 동사: "지정해/지정해줘/지정해 주세요/지정 해줘".
_HA = rf"\s*해{_GIVE}"
_PLZ = r"(?:좀\s*)?"

_ASSIGN_VERB = rf"{_PLZ}(?:지정{_HA}|설정{_HA}|변경{_HA}|바꿔{_GIVE})"
_ASSIGN = (
    re.compile(rf"({_P})\s*(?:을|를)?\s*헤드\s*(?:으로|로)\s*{_ASSIGN_VERB}"),
    re.compile(rf"헤드\s*(?:을|를)?\s*({_P})\s*(?:으로|로)\s*{_ASSIGN_VERB}"),
)
_CLEAR = re.compile(rf"헤드\s*(?:을|를)?\s*(?:지정\s*(?:을|를)?\s*)?{_PLZ}(?:해제{_HA}|취소{_HA}|없애{_GIVE})")
_SCOPE_OFF = re.compile(
    rf"({_P})\s*(?:을|를|의)?\s*헤드\s*관리\s*(?:(?:대상\s*)?에서\s*)?(?:을|를)?\s*{_PLZ}"
    rf"(?:꺼{_GIVE}|빼{_GIVE}|제외{_HA})"
)
_SCOPE_ON = re.compile(
    rf"({_P})\s*(?:을|를|의)?\s*헤드\s*관리\s*(?:(?:대상\s*)?에\s*)?(?:을|를)?\s*{_PLZ}"
    rf"(?:켜{_GIVE}|넣어{_GIVE}|포함{_HA}|추가{_HA})"
)
_STATUS = (
    re.compile(rf"(?:지금\s*|현재\s*)?헤드\s*(?:의\s*)?(?:기억\s*)?상태\s*(?:을|를|는|가)?\s*{_PLZ}"
               rf"(?:알려{_GIVE}|보여{_GIVE}|확인{_HA}|조회{_HA}|어때)?"),
    re.compile(r"(?:지금\s*|현재\s*)?헤드\s*(?:는|가)?\s*누구(?:야|예요|에요|인가요|니)"),
)
_REBUILD = re.compile(
    rf"헤드\s*(?:의\s*)?기억\s*(?:을|를)?\s*(?:(?:전체|전부|모두)\s*(?:을|를)?\s*)?{_PLZ}"
    rf"(?:다시\s*만들어{_GIVE}|새로\s*만들어{_GIVE}|재생성{_HA}|다시\s*생성{_HA})"
)


@dataclass(frozen=True)
class HeadCommand:
    kind: str                # "assign" | "clear" | "scope" | "status" | "rebuild"
    profile: str = ""        # assign·scope의 대상 프로필
    managed: bool | None = None   # scope: 켬(True)/끔(False)


def parse(text: str) -> HeadCommand | None:
    """문장 전체가 헤드 문구일 때만 명령을 돌려준다. 아니면 None(일반 직원 턴)."""
    text = text.strip()
    if not text or len(text) > 256 or len(text.splitlines()) != 1:
        return None
    text = text.rstrip("?!.。~ ").strip()
    for pattern in _ASSIGN:
        if match := pattern.fullmatch(text):
            return HeadCommand("assign", profile=match[1])
    if _CLEAR.fullmatch(text):
        return HeadCommand("clear")
    if match := _SCOPE_OFF.fullmatch(text):
        return HeadCommand("scope", profile=match[1], managed=False)
    if match := _SCOPE_ON.fullmatch(text):
        return HeadCommand("scope", profile=match[1], managed=True)
    if any(pattern.fullmatch(text) for pattern in _STATUS):
        return HeadCommand("status")
    if _REBUILD.fullmatch(text):
        return HeadCommand("rebuild")
    return None


def describe(command: HeadCommand) -> str:
    """확인 단계에 보여 줄 한 줄 설명. 상태 조회는 확인이 없어 빈 문자열."""
    if command.kind == "assign":
        return f"헤드를 {command.profile}로 지정합니다. 이전 헤드의 헤드 도구는 꺼집니다."
    if command.kind == "clear":
        return "헤드 지정을 해제합니다. 기억은 지우지 않고 자동 정리와 주입이 멈춥니다."
    if command.kind == "scope" and command.managed is False:
        return (f"{command.profile}를 헤드 관리에서 뺍니다. "
                "이 직원에게서만 나온 헤드 기억은 지워지고 섞인 주제는 다시 정리됩니다.")
    if command.kind == "scope" and command.managed is True:
        return f"{command.profile}를 헤드 관리에 넣습니다. 이 직원의 지난 대화가 다시 정리됩니다."
    if command.kind == "rebuild":
        return "헤드 기억을 대화 원문에서 다시 만듭니다. 사용자가 고친 항목은 그대로 둡니다."
    return ""
