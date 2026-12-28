"""역할 템플릿(`templates.json`)과 고용(계약 6절 '고용', AC7).

절차: 이름 검사 → 템플릿·프로젝트 확인 → `HermesAdmin.create_profile` → 템플릿의 툴셋 중 `configured: true`인 것만 켜기
(`configured: false`는 켜지 않고 `needs_connection`에 목록으로만, Hermes에 없는 이름은 `toolsets_unavailable`) →
스킬도 같은 방식 → 프로젝트가 있으면 멤버로 배치 → dev_lead면 고용 뒤 훅(`notify_hired`)으로 개발실이 팀장으로 채택.
플러그인이 등록하는 툴셋(`plugin.yaml` provides_tools, 예: hejo_devroom)은 Hermes 목록에 있으면 연결된 것으로 본다.
"""

from __future__ import annotations

import json
import logging
import re
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .constants import PROFILE_NAME_PATTERN
from .runner import Toolset

_log = logging.getLogger(__name__)

TEMPLATE_IDS = ("researcher", "writer", "developer", "assistant", "analyst", "dev_lead")
_NAME = re.compile(PROFILE_NAME_PATTERN)


def capability_guide(toolsets: Iterable[Toolset] | None, *, head: bool = False) -> str:
    """역할이나 고용 시점에 관계없이 현재 직원의 Hermes 설정만 안내한다. 헤드는 꺼진 도구를 스스로 켤 수 있다(확인 카드)."""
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
    ask = "꺼진 도구는 hejo_head의 settings_set으로 켜고(사용자가 확인 카드를 누른다), " if head else (
        "꺼진 도구는 ‘도구 이름 켜줘’로 요청하도록, ")
    # 식당·숙소 예약과 섞이지 않게 무슨 예약인지 밝힌다
    schedule = "정한 시각이나 주기에 할 일의 예약은 " + (
        "hejo_head의 schedule_*로 만들고 다루세요. " if head else "‘예약은 헤드에게 말해 주세요’라고 안내하세요. ")
    return "\n".join([
        "[HEJO 직원 도구]",
        *lines,
        "현재 세션에 실제로 제공된 도구와 권한을 확인하세요. 웹 검색을 요청받으면 검색 도구를 사용하고 출처를 제시하세요. "
        + schedule + "금융 공간의 예약은 아직 만들 수 없습니다. "
        "도구의 성공 결과를 확인한 뒤에만 검색 결과나 예약 완료를 알리세요. " + ask +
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
        raise ValueError(f"역할 템플릿은 {TEMPLATE_IDS} 여섯 개여야 합니다: {tuple(result)}")
    return result


# -- 플러그인이 제공하는 툴셋(hejo_studio, hejo_devroom, hejo_finance) ---------------------------------------------
# 이 툴셋들은 Hermes 기본 툴셋이 아니라 이 플러그인이 register_tool로 등록한다. 연결할 외부 서비스가 없으므로
# Hermes 목록에 보이기만 하면 연결된 것(configured)으로 본다. Hermes 목록에 없으면(플러그인이 아직 안 올라왔거나
# 등록 실패) 켤 수 없으므로 다른 툴셋처럼 `toolsets_unavailable`이다.
_FALLBACK_PLUGIN_TOOLSETS = ("hejo_studio", "hejo_devroom", "hejo_finance")


def plugin_toolsets(manifest: Path | None = None) -> frozenset[str]:
    """매니페스트에서 툴셋을 읽는다. 결과 대기는 요청과 같은 툴셋이다."""
    manifest = manifest or Path(__file__).resolve().parent.parent / "plugin.yaml"
    try:
        lines = manifest.read_text(encoding="utf-8").splitlines()
    except OSError:
        return frozenset(_FALLBACK_PLUGIN_TOOLSETS)
    names: list[str] = []
    inside = False
    for line in lines:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line[0].isspace():
            inside = line.split(":", 1)[0].strip() == "provides_tools"
            continue
        item = line.strip()
        if inside and item.startswith("- "):
            name = item[2:].strip().strip("\"'")
            if re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", name):
                aliases = {"hejo_vault_wait": "hejo_vault_request", "hejo_browser": "hejo_secure_input"}
                names.append(aliases.get(name, name))
    return frozenset(names or _FALLBACK_PLUGIN_TOOLSETS)


def toolset_configured(name: str, listed: Toolset | None, plugin: Iterable[str] | None = None) -> bool:
    """`GET /hire/templates`의 `configured`. 플러그인 툴셋은 Hermes 목록에 있으면 연결된 것이다."""
    if listed is None:
        return False
    if name in (plugin_toolsets() if plugin is None else frozenset(plugin)):
        return True
    return bool(listed.configured)


@dataclass(frozen=True)
class ToolsetPlan:
    """고용 때 템플릿 툴셋 처리 결과. `to_enable`은 아직 꺼져 있어 `set_toolset(..., True)`가 필요한 것."""
    to_enable: tuple[str, ...]
    enabled: tuple[str, ...]
    unavailable: tuple[str, ...]
    needs_connection: tuple[str, ...]


def plan_toolsets(template: RoleTemplate, available: dict[str, Toolset], plugin: Iterable[str] | None = None) -> ToolsetPlan:
    """계약 6절 고용 절차의 툴셋 단계. 플러그인 툴셋은 Hermes 목록에 있으면 `configured`와 관계없이 켠다."""
    plugin_names = plugin_toolsets() if plugin is None else frozenset(plugin)
    to_enable, enabled, unavailable, needs = [], [], [], []
    for ts in template.toolsets:
        listed = available.get(ts)
        if listed is None:
            unavailable.append(ts)
        elif not toolset_configured(ts, listed, plugin_names):
            needs.append(ts)  # 켜지 않고 목록으로만 알린다
        else:
            if not listed.enabled:
                to_enable.append(ts)
            enabled.append(ts)
    return ToolsetPlan(tuple(to_enable), tuple(enabled), tuple(unavailable), tuple(needs))


# -- 고용 뒤 훅(개발팀장 채택) -------------------------------------------------------------------------------------
LEAD_TEMPLATE = "dev_lead"
HiredHook = Callable[[str, str], None]  # (template id, profile)


def notify_hired(hook: HiredHook | None, template_id: str, profile: str) -> bool:
    """고용이 끝난 뒤 dev_lead면 훅을 부른다(개발실이 지정된 팀장이 없을 때 새 팀장으로 삼는다, 계약 U11·U12).

    고용 자체(Hermes 프로필 생성)는 이미 끝났으므로 훅 실패는 고용을 되돌리지 않는다. 사용자는 lead_set으로 다시 지정할 수 있다.
    훅을 불러 성공했으면 True.
    """
    if hook is None or template_id != LEAD_TEMPLATE:
        return False
    try:
        hook(template_id, profile)
    except Exception as exc:  # noqa: BLE001
        _log.warning("개발팀장 채택을 하지 못했습니다: %s", type(exc).__name__)
        return False
    return True


def valid_profile_name(name: Any) -> bool:
    return isinstance(name, str) and _NAME.fullmatch(name) is not None
