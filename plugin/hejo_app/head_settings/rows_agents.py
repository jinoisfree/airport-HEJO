"""설정 줄: 개발실·직원·고용. 읽기·쓰기는 설정 화면의 경로(`/agents/…`, `/hire`, `/head/scope`, `/studio/jobs`)와 같은 서비스를 부른다."""

from __future__ import annotations

import asyncio
from typing import Any, Callable
from uuid import uuid4

from .. import hire_template
from ..constants import AGENT_REASONING_VALUES, APPROVAL_MODES, APPROVAL_TIMEOUT_MAX, APPROVAL_TIMEOUT_MIN
from ..head.types import Refused
from ..head_dev import LOCAL_SERVER
from ..hire import load_templates, valid_profile_name
from .row import At, Ctx, Row, on_off

_TEMPLATE_LABELS = {t.id: t.label for t in load_templates().values()}
_MODE_LABELS = {"manual": "항상 묻기(manual)", "smart": "스마트(smart)", "off": "묻지 않기(off)"}
_OFF_NOTE = "이 직원은 위험한 명령도 묻지 않고 실행해요. Slack·Discord 같은 다른 경로에서도 마찬가지예요."
_CONNECT_NOTE = "연결(키·로그인)이 필요한 도구라면 켠 뒤 Hermes에서 연결해야 쓸 수 있어요."


async def _parse_bool(_ctx: Ctx, _at: At, value: Any) -> bool:
    if not isinstance(value, bool):
        raise Refused("값은 true(켬) 또는 false(끔)여야 해요.")
    return value


async def _bool_choices(_ctx: Ctx, _at: At) -> list[Any]:
    return [True, False]


# -- 개발팀장 ----------------------------------------------------------------------------------------------------------
async def _lead_command(ctx: Ctx, **body: Any) -> str | None:
    """개발 작업 서비스의 명령 하나(`POST /studio/jobs`와 같은 길). 지금 팀장의 프로필 이름을 돌려준다."""
    from ..studio.development import Caller

    svc = ctx.service
    if svc.studio_jobs is None:
        raise Refused("AI 개발실이 아직 준비되지 않아 개발팀장을 다룰 수 없어요.")
    if getattr(svc, "studio_chat", None) is not None:  # 직원 확인을 이 이벤트 루프에 맡긴다
        svc.studio_chat.loop = asyncio.get_running_loop()
    caller = Caller(server_id=LOCAL_SERVER, profiles=frozenset(await svc._profiles()))
    lead = (await asyncio.to_thread(svc.studio_jobs.command, caller, body))["lead"]
    return lead["profile"] if lead else None


async def _read_lead(ctx: Ctx, _at: At) -> str | None:
    return await _lead_command(ctx, command="lead")


async def _lead_choices(ctx: Ctx, _at: At) -> list[Any]:
    return list(await ctx.service._profiles())


async def _parse_lead(ctx: Ctx, at: At, value: Any) -> str:
    if value is None:
        raise Refused("개발팀장은 비울 수 없어요. 다른 직원으로 바꿀 수는 있어요.")
    if value not in await _lead_choices(ctx, at):
        raise Refused("그 이름의 직원이 없어요. 직원의 프로필 이름을 적어 주세요.")
    return value


async def _write_lead(ctx: Ctx, _at: At, value: Any, _confirmed: bool) -> None:
    await _lead_command(ctx, command="lead_set", request_id=f"head_{uuid4().hex}", profile=value)


# -- 직원 기본 설정(`/agents/{profile}/config`) ------------------------------------------------------------------------
def _config_row(key: str, label: str, pick: Callable[[dict[str, Any]], Any], body: Callable[[Any], dict[str, Any]],
                **extra: Any) -> Row:
    """`pick`은 화면 응답에서 지금 값을, `body`는 새 값에서 요청 본문을 만든다. 값 검사는 서비스의 본문 검사가 한다."""

    async def read(ctx: Ctx, at: At) -> Any:
        return pick(await ctx.service.agent_config(at.profile))

    async def parse(ctx: Ctx, _at: At, value: Any) -> Any:
        ctx.service._parse_config_update(body(value))
        return value

    async def write(ctx: Ctx, at: At, value: Any, confirmed: bool) -> None:
        await ctx.service.put_agent_config(at.profile, body(value) | ({"confirm": True} if confirmed else {}))

    return Row(**{"key": key, "label": label, "area": "agent", "needs": ("agent",),
                  "read": read, "parse": parse, "write": write, **extra})


async def _model_choices(ctx: Ctx, at: At) -> list[Any]:
    return [{"provider": m["provider"], "id": m["id"]} for m in (await ctx.service.models({"agent": at.profile}))["models"]]


async def _parse_model(ctx: Ctx, at: At, value: Any) -> dict[str, str]:
    for model in await _model_choices(ctx, at):
        if value in (model, f"{model['provider']}/{model['id']}"):
            return model
    raise Refused("모델 목록에 없는 모델이에요. 고를 수 있는 모델에서 골라 주세요.")


def _values(*values: Any) -> Callable[[Ctx, At], Any]:
    async def choices(_ctx: Ctx, _at: At) -> list[Any]:
        return list(values)
    return choices


async def _seconds(_ctx: Ctx, _at: At) -> str:
    return f"{APPROVAL_TIMEOUT_MIN}~{APPROVAL_TIMEOUT_MAX} 사이의 정수(초)"


def _show_seconds(value: Any) -> str:
    return "알 수 없음" if value is None else (f"{value}초" if value else "제한 없음")


def _seconds_undo(before: Any, _after: Any) -> bool:
    """서비스가 받지 않는 이전 값(제한 없음 0 등)으로는 되돌릴 수 없다."""
    return isinstance(before, int) and APPROVAL_TIMEOUT_MIN <= before <= APPROVAL_TIMEOUT_MAX


# -- 툴셋·스킬 ---------------------------------------------------------------------------------------------------------
def _switch_row(key: str, label: str, load: Callable[[Ctx, str], Any], missing: str, put: str, **extra: Any) -> Row:
    """켜고 끄는 항목이 딸린 줄. `load`는 {이름: 켜짐}, `put`은 서비스 함수의 이름이다."""

    async def items(ctx: Ctx, at: At) -> dict[str, tuple[str, Any]]:
        return {name: (name, enabled) for name, enabled in (await load(ctx, at.profile)).items()}

    async def read(ctx: Ctx, at: At) -> bool:
        states = await load(ctx, at.profile)
        if at.item not in states:
            raise Refused(missing)
        return states[at.item]

    async def write(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
        await getattr(ctx.service, put)(at.profile, at.item, {"enabled": value})

    return Row(**{"key": key, "label": label, "area": "agent", "needs": ("agent",), "show": on_off, "parse": _parse_bool,
                  "choices": _bool_choices, "items": items, "read": read, "write": write, **extra})


async def _toolset_states(ctx: Ctx, profile: str) -> dict[str, bool]:
    await ctx.service._known_profile(profile)
    return {t.name: bool(t.enabled) for t in await ctx.service._toolsets(profile)}


async def _toolset_choices(ctx: Ctx, at: At) -> str:
    await ctx.service._known_profile(at.profile)
    needs = [t.name for t in await ctx.service._toolsets(at.profile) if not t.configured]
    return "true(켬) 또는 false(끔)." + (f" 켠 뒤 연결도 필요한 도구: {', '.join(needs)}." if needs else "")


async def _skill_states(ctx: Ctx, profile: str) -> dict[str, bool]:
    await ctx.service._known_profile(profile)
    return {s.name: bool(s.enabled) for s in await ctx.service._hermes(ctx.service.admin.list_skills, profile)}


# -- 기억해 둔 허락 ----------------------------------------------------------------------------------------------------
async def _grants(ctx: Ctx, at: At) -> dict[str, str]:
    """{허락 id: 화면이 보이는 이름}. 명령 원문은 이 목록에 없다."""
    return {g["id"]: f"{g['server']}의 {g['tool']}" for g in (await ctx.service.agent_grants(at.profile))["items"]}


async def _grant_items(ctx: Ctx, at: At) -> dict[str, tuple[str, Any]]:
    return {gid: (name, True) for gid, name in (await _grants(ctx, at)).items()}


async def _read_grant(ctx: Ctx, at: At) -> bool:
    return at.item in await _grants(ctx, at)


async def _parse_grant(_ctx: Ctx, _at: At, value: Any) -> bool:
    if value is not False:
        raise Refused("기억해 둔 허락은 거두기(false)만 할 수 있어요. 새 허락은 승인 카드에서 사용자가 줘요.")
    return False


async def _write_grant(ctx: Ctx, at: At, _value: Any, _confirmed: bool) -> None:
    await ctx.service.delete_agent_grant(at.profile, at.item)


async def _grant_choices(_ctx: Ctx, _at: At) -> str:
    return "false(거두기)만 받아요."


# -- 관제탑 관리 -------------------------------------------------------------------------------------------------------
async def _read_managed(ctx: Ctx, at: At) -> bool:
    await ctx.service._known_profile(at.profile)
    agents = (await ctx.service.head_desk.get_scope())["agents"]
    return next(a["managed"] for a in agents if a["profile"] == at.profile)


async def _write_managed(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    await ctx.service.head_desk.put_scope(at.profile, {"managed": value})


# -- 고용: `agent.hire/<새 직원 이름>`. 값은 그 이름으로 고용된 직원의 역할과 표시 이름이고, 그런 직원이 없으면 None이다 --------------
async def _hired_names(_ctx: Ctx, _at: At) -> dict[str, tuple[str, Any]]:
    return {}  # 이름은 사용자가 새로 정한다


async def _read_hire(ctx: Ctx, at: At) -> dict[str, Any] | None:
    info = (await ctx.service._profiles(internal=True)).get(at.item)
    if info is None:
        return None
    shown = ctx.service._identity(info)
    return {"template": shown["role"], "display_name": shown["display_name"]}


async def _parse_hire(ctx: Ctx, at: At, value: Any) -> dict[str, Any]:
    if not valid_profile_name(at.item):
        raise Refused("agent.hire/새직원이름 꼴로 적어 주세요. 이름은 영문 소문자나 숫자로 시작하고 영문 소문자·숫자·_·-만 써요(64자 이하).")
    if not isinstance(value, dict) or not {"template"} <= set(value) <= {"template", "display_name"}:
        raise Refused("값은 {template, display_name?}이에요. 프로젝트에는 고용한 뒤 구성원으로 넣어 주세요.")
    if value["template"] not in list(ctx.service.templates):
        raise Refused(f"없는 역할이에요. 고를 수 있는 역할: {', '.join(ctx.service.templates)}")
    display_name = value.get("display_name")
    if display_name is None:
        display_name = at.item
    if not isinstance(display_name, str) or not display_name.strip():
        raise Refused("display_name은 비어 있지 않은 글이어야 해요.")
    if await _read_hire(ctx, at) is not None:
        raise Refused("같은 이름의 직원이 이미 있어요. 다른 이름을 정해 주세요.")
    return {"template": value["template"], "display_name": display_name.strip()}


def _hire_fields(value: dict[str, str]) -> dict[str, str]:
    """복제 원본은 고용할 때만 확인한다. 고용 뒤 직원에게서 다시 읽을 값은 역할과 표시 이름이다."""
    return {"template": value["template"], "display_name": value["display_name"]}


async def _write_hire(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    await ctx.service.hire({"name": at.item, **_hire_fields(value)}, expected_source=value.get("clone_from"))


def _hire_note(_before: Any, after: dict[str, str]) -> str:
    if source := after.get("clone_from"):
        return f"{source} 프로필을 복제하며 고용은 되돌릴 수 없어요."
    return "고용은 되돌릴 수 없어요."


async def _hire_choices(_ctx: Ctx, _at: At) -> str:
    roles = ", ".join(f"{tid}({label})" for tid, label in _TEMPLATE_LABELS.items())
    return ("key를 agent.hire/새직원이름(영문 소문자·숫자·_·-)으로 적고 값은 {template: 역할, display_name?: 보이는 이름}이에요. "
            f"역할: {roles}. 프로젝트 배치도 부탁받았다면 고용이 적용된 뒤 project.member/새직원이름을 true로 바꾸세요.")


def _show_hire(value: Any) -> str:
    if value is None:
        return "없음"
    role = _TEMPLATE_LABELS.get(value["template"], value["template"])
    return value["display_name"] + (f" ({role})" if role else "")


ROWS: tuple[Row, ...] = (
    Row(key="studio.lead", label="개발팀장", area="studio", read=_read_lead, parse=_parse_lead, write=_write_lead,
        choices=_lead_choices, show=lambda v: v or "없음",
        undo=lambda before, after: before is not None),  # 서비스에 지정 해제가 없다
    _config_row("agent.model", "모델", lambda c: c["model"], lambda v: {"model": v}, parse=_parse_model, choices=_model_choices,
                show=lambda v: f"{v['id']} ({v['provider']})" if v else "지정 없음",
                # 새 값이 None이면 "카드를 받을 수 있는 줄인가"의 답이다. 실제 변경은 Hermes가 확인을 요구할 때만 desk가 카드로 바꾼다.
                card=lambda before, after: after is None,
                undo=lambda before, after: bool(before and before["provider"])),
    _config_row("agent.reasoning", "추론", lambda c: c["reasoning"], lambda v: {"reasoning": v},
                choices=_values(None, *AGENT_REASONING_VALUES), show=lambda v: "기본값" if v is None else v,
                undo=lambda before, after: before is None or before in AGENT_REASONING_VALUES),
    _config_row("agent.approval_mode", "승인 방식", lambda c: c["approvals"]["mode"], lambda v: {"approvals": {"mode": v}},
                choices=_values(*APPROVAL_MODES), show=lambda v: _MODE_LABELS.get(v, "알 수 없음"),
                card=lambda before, after: True, note=lambda before, after: _OFF_NOTE if after == "off" else None),
    _config_row("agent.approval_timeout", "승인 대기 시간", lambda c: c["approvals"]["timeout"],
                lambda v: {"approvals": {"timeout": v}}, choices=_seconds, show=_show_seconds, undo=_seconds_undo),
    _config_row("agent.question_timeout", "질문 대기 시간", lambda c: c["approvals"]["question_timeout"],
                lambda v: {"approvals": {"question_timeout": v}}, choices=_seconds, show=_show_seconds, undo=_seconds_undo),
    _config_row("agent.format_guide", "답 서식 안내", lambda c: c["format_guide"] if c["format_guide_set"] else None,
                lambda v: {"format_guide": v}, choices=_values(True, False, None),
                show=lambda v: "앱 설정 따름" if v is None else on_off(v)),
    # 특정 역할의 도구(hejo_finance·hejo_devroom)도 화면처럼 구별하지 않는다. 지금 헤드의 hejo_head 끄기는 서비스가 거절한다.
    _switch_row("agent.toolset", "도구", _toolset_states, "이 직원에게 없는 도구예요.", "put_agent_toolset", choices=_toolset_choices,
                card=lambda before, after: after is not False, note=lambda before, after: _CONNECT_NOTE if after else None),
    _switch_row("agent.skill", "스킬", _skill_states, "이 직원에게 없는 스킬이에요.", "put_agent_skill"),
    Row(key="agent.grant", label="기억해 둔 허락", area="agent", needs=("agent",), items=_grant_items, read=_read_grant,
        parse=_parse_grant, write=_write_grant, choices=_grant_choices, show=lambda v: "허락함" if v else "거둠",
        undo=lambda before, after: False, note=lambda before, after: "다음 요청부터 다시 물어요."),
    Row(key="agent.managed", label="관제탑 관리", area="agent", needs=("agent",), read=_read_managed, parse=_parse_bool,
        write=_write_managed, choices=_bool_choices, show=on_off),
    Row(key="agent.hire", label="새 직원 고용", area="agent", items=_hired_names, read=_read_hire, parse=_parse_hire,
        write=_write_hire, choices=_hire_choices, show=_show_hire, card=lambda before, after: True,
        snapshot=lambda ctx, value: {**value, "clone_from": hire_template.source(ctx.service.store)},
        same=lambda now, after: now == _hire_fields(after), undo=lambda before, after: False, note=_hire_note),
)
