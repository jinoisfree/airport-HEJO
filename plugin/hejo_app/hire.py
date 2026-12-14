"""역할 템플릿(`templates.json`)과 고용(계약 6절 '고용', AC7).

절차: 이름 검사 → 템플릿·프로젝트 확인 → `HermesAdmin.create_profile` → 템플릿의 툴셋 중 `configured: true`인 것만 켜기
(`configured: false`는 켜지 않고 `needs_connection`에 목록으로만, Hermes에 없는 이름은 `toolsets_unavailable`) →
스킬도 같은 방식 → 프로젝트가 있으면 멤버로 배치.
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .constants import PROFILE_NAME_PATTERN
from .runner import Toolset

TEMPLATE_IDS = ("researcher", "writer", "developer", "assistant", "analyst")
_NAME = re.compile(PROFILE_NAME_PATTERN)


def capability_guide(toolsets: Iterable[Toolset] | None) -> str:
    """역할이나 고용 시점에 관계없이 현재 직원의 Hermes 설정만 안내한다."""
    states: dict[str, list[str]] = {"사용 가능": [], "꺼짐": [], "연결 필요": [], "연결 필요·꺼짐": []}
    for tool in toolsets or ():
        # 도구 이름은 모델에게 전달되는 데이터다. 자유 형식 설명이나 지시문은 섞지 않는다.
        if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,64}", tool.name):
            continue
        if tool.configured:
            state = "사용 가능" if tool.enabled else "꺼짐"
        else:
            state = "연결 필요" if tool.enabled else "연결 필요·꺼짐"
        states[state].append(tool.name)

    lines = [f"{state}: {', '.join(names)}" for state, names in states.items() if names]
    if not lines:
        lines.append("도구 설정 확인 불가")
    return "\n".join([
        "[HEJO 직원 도구]",
        *lines,
        "현재 세션에 실제로 제공된 도구와 권한을 확인하세요. 웹 검색을 요청받으면 검색 도구를 사용하고 출처를 제시하세요. "
        "매일 예약은 ‘내일부터 오전 9시에 매일 뉴스 검색해서 알려줘’ 형식으로 안내하세요. 중복 등록하지 마세요. "
        "도구의 성공 결과를 확인한 뒤에만 검색 결과나 예약 완료를 알리세요. 꺼진 도구는 ‘도구 이름 켜줘’로 요청하도록, "
        "연결이 필요한 도구는 Hermes에서 연결하도록 안내하세요. 권한을 임의로 바꾸지 마세요.",
    ])


@dataclass(frozen=True)
class RoleTemplate:
    id: str
    label: str
    description: str
    toolsets: tuple[str, ...]
    skills: tuple[str, ...]


def load_templates(path: Path | None = None) -> dict[str, RoleTemplate]:
    path = path or Path(__file__).with_name("templates.json")
    data = json.loads(path.read_text(encoding="utf-8"))
    result: dict[str, RoleTemplate] = {}
    for item in data["templates"]:
        result[item["id"]] = RoleTemplate(
            id=item["id"],
            label=item["label"],
            description=item["description"],
            toolsets=tuple(item.get("toolsets") or ()),
            skills=tuple(item.get("skills") or ()),
        )
    if tuple(result) != TEMPLATE_IDS:
        raise ValueError(f"역할 템플릿은 {TEMPLATE_IDS} 다섯 개여야 합니다: {tuple(result)}")
    return result


def valid_profile_name(name: Any) -> bool:
    return isinstance(name, str) and _NAME.match(name) is not None
