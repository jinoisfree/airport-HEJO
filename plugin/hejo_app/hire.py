"""역할 템플릿(`templates.yaml`)과 고용(계약 6절 '고용', AC7).

절차: 이름 검사 → 템플릿·프로젝트 확인 → `HermesAdmin.create_profile` → 템플릿의 툴셋 중 `configured: true`인 것만 켜기
(`configured: false`는 켜지 않고 `needs_connection`에 목록으로만, Hermes에 없는 이름은 `toolsets_unavailable`) →
스킬도 같은 방식 → 프로젝트가 있으면 멤버로 배치.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yaml

from .constants import PROFILE_NAME_PATTERN

TEMPLATE_IDS = ("researcher", "writer", "developer", "assistant", "analyst")
_NAME = re.compile(PROFILE_NAME_PATTERN)


@dataclass(frozen=True)
class RoleTemplate:
    id: str
    label: str
    description: str
    toolsets: tuple[str, ...]
    skills: tuple[str, ...]


def load_templates(path: Path | None = None) -> dict[str, RoleTemplate]:
    path = path or Path(__file__).with_name("templates.yaml")
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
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
