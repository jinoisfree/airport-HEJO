"""설정 줄: 관제실. 읽기·쓰기·검증은 설정 화면이 쓰는 함수에 맡긴다. 프로필을 정하지 않은 값은 `None`이다(화면 경로에서는 "")."""

from __future__ import annotations

import asyncio
from typing import Any, Callable

from .. import errors, hire_template, ratings
from ..constants import HEAD_VOICE_INSTRUCTIONS_MAX_CHARS, HEAD_WAKE_DAILY_LIMIT_MAX
from ..head.api_ops import parse_hire_template
from ..head.proactive_api import ProactiveApi, parse_proactive_put
from ..head.types import Refused
from ..head.voice_settings import VoiceSettings, parse_voice_put
from ..sms import HELP, SMS_ALERTS_ON_NOTE, SMS_ON_NOTE
from .row import At, Ctx, Row, on_off

_INTERNAL_NOTE = "정한 프로필은 직원 목록과 프로젝트 구성원 후보에 나오지 않아요."
_VOICE_OFF = "음성대화가 꺼져 있어 바꿀 수 없습니다. 먼저 음성대화를 켜 주세요."
_SHOWN_CHARS = 60  # 긴 말투는 줄에 앞부분만 보인다


async def _on_off_choices(_ctx: Ctx, _at: At) -> list[Any]:
    return [True, False]


async def _parse_bool(_ctx: Ctx, _at: At, value: Any) -> bool:
    if not isinstance(value, bool):
        raise Refused("켬(true) 또는 끔(false)으로 정해 주세요.")
    return value


# -- 헤드 지정과 내부 역할 -----------------------------------------------------------------------------------------------
async def _parse_profile(_ctx: Ctx, _at: At, value: Any) -> str | None:
    return None if value is None else parse_hire_template({"profile": value}) or None


async def _parse_head(ctx: Ctx, at: At, value: Any) -> str | None:
    """카드를 만들기 전에 없는 직원과 개발팀장을 거른다(누른 뒤에야 실패하지 않게)."""
    profile = await _parse_profile(ctx, at, value)
    if profile and profile not in await ctx.service._profiles():
        raise errors.profile_not_found([profile])
    ctx.service.refuse_head_and_lead(profile, "head")
    return profile


async def _head_choices(ctx: Ctx, _at: At) -> list[Any]:
    return [None, *await ctx.service._profiles()]


def _role_choices(role: str):
    """그 내부 역할을 맡을 수 있는 프로필(다른 역할이나 프로젝트를 맡지 않은 것)."""
    async def choices(ctx: Ctx, _at: At) -> list[Any]:
        return [None, *(name for name in await ctx.service._profiles() if ctx.service._role(name, skip=role) is None)]
    return choices


async def _read_head(ctx: Ctx, _at: At) -> str | None:
    return ctx.service.head.mem.state().profile or None


async def _write_head(ctx: Ctx, _at: At, value: str | None, _confirmed: bool) -> None:
    await ctx.service.head_desk.put({"profile": value or "", "revision": ctx.service.head.mem.state().revision})


async def _read_memory_profile(ctx: Ctx, _at: At) -> str | None:
    return ctx.service.head.mem.state().memory_profile or None


async def _write_memory_profile(ctx: Ctx, _at: At, value: str | None, _confirmed: bool) -> None:
    state = ctx.service.head.mem.state()
    await ctx.service.head_desk.put({"profile": state.profile, "memory_profile": value or "", "revision": state.revision})


async def _read_hire_template(ctx: Ctx, _at: At) -> str | None:
    return hire_template.get(ctx.service.store) or None


async def _write_hire_template(ctx: Ctx, _at: At, value: str | None, _confirmed: bool) -> None:
    await ctx.service.head_desk.put_hire_template({"profile": value or ""})


# -- 답 평가 전달 --------------------------------------------------------------------------------------------------------
async def _read_feedback(ctx: Ctx, _at: At) -> bool:
    return ratings.feedback(ctx.service.store)


async def _write_feedback(ctx: Ctx, _at: At, value: bool, _confirmed: bool) -> None:
    ratings.set_feedback(ctx.service.store, value)


# -- 먼저 말 걸기 --------------------------------------------------------------------------------------------------------
def _proactive_row(field: str, label: str, choices: list[Any] | str, show: Callable[[Any], str]) -> Row:
    def api(ctx: Ctx) -> ProactiveApi:
        return ProactiveApi(ctx.service.head.mem, ctx.service.clock)

    async def read(ctx: Ctx, _at: At) -> Any:
        return api(ctx).get()[field]

    async def write(ctx: Ctx, _at: At, value: Any, _confirmed: bool) -> None:
        api(ctx).put({"revision": api(ctx).get()["revision"], field: value})

    async def parse(_ctx: Ctx, _at: At, value: Any) -> Any:
        return parse_proactive_put({"revision": 0, field: value})[1][field]

    async def listed(_ctx: Ctx, _at: At) -> list[Any] | str:
        return choices

    return Row(key=f"head.proactive_{field}", label=label, area="head", read=read, write=write, parse=parse, choices=listed, show=show)


# -- 음성대화 ------------------------------------------------------------------------------------------------------------
def _voice(ctx: Ctx) -> VoiceSettings:
    return VoiceSettings(ctx.service.head, ctx.service.admin, ctx.service.runner)


async def _voice_view(ctx: Ctx) -> dict[str, Any]:
    return await asyncio.to_thread(_voice(ctx).get)


async def _read_voice(ctx: Ctx, _at: At) -> bool:
    return (await _voice_view(ctx))["ready"]


async def _parse_voice(_ctx: Ctx, _at: At, value: Any) -> bool:
    if not isinstance(value, bool):
        raise Refused("음성대화는 켬(true)과 끔(false)만 받습니다. 키나 계정 정보는 헤드에게 주지 말고 "
                      "설정의 음성대화 화면(settings_open의 headVoice)에서 확인해 주세요.")
    return value


def _turn_off(settings: VoiceSettings) -> None:
    if not settings.get()["restorable"]:
        raise Refused("HEJO가 바꾼 음성 설정이 없어 끌 수 없습니다. Hermes에서 직접 정한 값은 그대로 둡니다.")
    voice = settings.delete()["voice"]
    if voice and voice["ready"]:
        raise Refused("켜기 전 값으로 되돌렸지만, 켜기 전에도 ChatGPT 계정 방식이어서 음성대화가 계속 켜져 있습니다.")


async def _write_voice(ctx: Ctx, _at: At, value: bool, _confirmed: bool) -> None:
    if value:
        await asyncio.to_thread(_voice(ctx).put, {})
    else:
        await asyncio.to_thread(_turn_off, _voice(ctx))


def _voice_note(_before: Any, after: Any) -> str:
    if after:
        return "ChatGPT 계정으로만 통화하고 말소리가 OpenAI로 전송되며, 헤드 프로필의 다른 Hermes 음성 기능에도 적용돼요."
    return "모델·목소리·말투도 켜기 전 값으로 돌아가며, 다시 켜도 되살아나지 않아요."


def _put_voice(settings: VoiceSettings, body: dict[str, Any]) -> None:
    """화면처럼 켜져 있을 때만 바꾼다. 저장 함수는 무엇을 바꾸든 음성대화를 함께 켜므로 쓰기 직전에 본다."""
    if not settings.get()["ready"]:
        raise Refused(_VOICE_OFF)
    settings.put(body)


def _voice_row(key: str, field: str, label: str, choices: Callable[[Ctx, At], Any], show: Callable[[Any], str]) -> Row:
    async def read(ctx: Ctx, _at: At) -> Any:
        return (await _voice_view(ctx))[field]

    async def write(ctx: Ctx, _at: At, value: Any, _confirmed: bool) -> None:
        await asyncio.to_thread(_put_voice, _voice(ctx), {field: value})

    async def parse(ctx: Ctx, at: At, value: Any) -> Any:
        parse_voice_put({field: value})
        if not (await _voice_view(ctx))["ready"]:
            raise Refused(_VOICE_OFF)
        if field == "model" and value not in await choices(ctx, at):
            raise Refused("헤드가 쓸 수 있는 모델 목록에 없습니다.")
        return value

    return Row(key=key, label=label, area="head", read=read, write=write, parse=parse, choices=choices, show=show)


async def _voice_models(ctx: Ctx, _at: At) -> list[Any]:
    options = await ctx.service.models({"agent": (await _voice_view(ctx))["profile"]})
    return [None, *({"provider": m["provider"], "id": m["id"]} for m in options["models"])]


async def _voice_names(ctx: Ctx, _at: At) -> list[Any]:
    return ["", *(await _voice_view(ctx))["voices"]]


async def _voice_tones(_ctx: Ctx, _at: At) -> str:
    return f"헤드가 말할 때 지킬 점을 적은 {HEAD_VOICE_INSTRUCTIONS_MAX_CHARS}자까지의 글. 빈 글이면 정하지 않는다."


def _show_tone(value: Any) -> str:
    text = " ".join((value or "").split())
    return (text if len(text) <= _SHOWN_CHARS else text[:_SHOWN_CHARS - 1] + "…") or "정하지 않음"


# -- 클로드 기억 폴더 ----------------------------------------------------------------------------------------------------
async def _claude(ctx: Ctx) -> dict[str, Any]:
    return await asyncio.to_thread(ctx.service.head_desk.head.claude_api.get)


def _folder(settings: dict[str, Any], at: At) -> dict[str, Any]:
    found = next((f for f in settings["folders"] if f["id"] == at.item), None)
    if found is None:
        raise Refused("연결한 클로드 기억 폴더가 아닙니다. 폴더 추가는 설정 > 관제실의 클로드 기억에서 해 주세요.")
    return found


async def _claude_items(ctx: Ctx, _at: At) -> dict[str, tuple[str, Any]]:
    """전체 경로는 내지 않는다."""
    return {f["id"]: (f["label"], f["enabled"]) for f in (await _claude(ctx))["folders"]}


async def _read_claude(ctx: Ctx, at: At) -> bool:
    return _folder(await _claude(ctx), at)["enabled"]


async def _write_claude(ctx: Ctx, at: At, value: bool, _confirmed: bool) -> None:
    settings = await _claude(ctx)
    _folder(settings, at)["enabled"] = value
    body = {"revision": settings["revision"], "folders": [{"path": f["path"], "enabled": f["enabled"]} for f in settings["folders"]]}
    await asyncio.to_thread(ctx.service.head_desk.head.claude_api.put, body)


# -- 문자 ----------------------------------------------------------------------------------------------------------------
def _sms_row(key: str, field: str, label: str, on_note: str) -> Row:
    """켤 때만 카드를 받는다. 끈 것은 되돌리지 못한다(카드 없이 다시 켜지지 않게)."""
    alerts = field == "alerts"

    def ready(ctx: Ctx) -> Any:
        if ctx.service.head_sms is None:
            raise Refused(HELP["unavailable"])
        return ctx.service.head_sms

    async def read(ctx: Ctx, _at: At) -> bool:
        return ctx.service.head_sms is not None and (await ctx.service.head_sms.settings())[field]

    async def parse(ctx: Ctx, at: At, value: Any) -> bool:
        """켤 수 없는 까닭은 카드를 만들기 전에 알린다."""
        if await _parse_bool(ctx, at, value):
            await ready(ctx).check(alerts=alerts)
        return value

    async def write(ctx: Ctx, _at: At, value: bool, _confirmed: bool) -> None:
        await (ready(ctx).set_alerts if alerts else ready(ctx).set_enabled)(value)

    return Row(key=key, label=label, area="head", read=read, write=write, parse=parse, choices=_on_off_choices, show=on_off,
               card=lambda before, after: after is True, undo=lambda before, after: after is True,
               note=lambda before, after: on_note if after else None)


ROWS: tuple[Row, ...] = (
    Row(key="head.profile", label="헤드", area="head", read=_read_head, write=_write_head, parse=_parse_head, choices=_head_choices,
        show=lambda v: v or "지정 안 함", card=lambda before, after: True, last=True,
        note=lambda before, after: None if after else "헤드 기억과 관제실의 지난 대화는 남고, 다시 지정하면 이어서 써요."),
    Row(key="head.memory_profile", label="기억 정리 담당", area="head", read=_read_memory_profile, write=_write_memory_profile,
        parse=_parse_profile, choices=_role_choices("memory_profile"), show=lambda v: v or "자동",
        note=lambda before, after: _INTERNAL_NOTE if after else None),
    _proactive_row("enabled", "먼저 말 걸기", [True, False], on_off),
    _proactive_row("daily_limit", "먼저 말 걸기 하루 한도", f"0~{HEAD_WAKE_DAILY_LIMIT_MAX} 사이의 정수. 0이면 부탁한 알림만 보낸다.",
                   lambda v: "알 수 없음" if v is None else f"{v}번"),
    _proactive_row("quiet_start", "조용히 할 시간 시작", "HH:MM(00:00~23:59). 시작과 끝이 같으면 조용한 시간이 없다.",
                   lambda v: v or "알 수 없음"),
    _proactive_row("quiet_end", "조용히 할 시간 끝", "HH:MM(00:00~23:59). 시작과 끝이 같으면 조용한 시간이 없다.",
                   lambda v: v or "알 수 없음"),
    Row(key="head.voice", label="음성대화", area="head", read=_read_voice, write=_write_voice, parse=_parse_voice,
        choices=_on_off_choices, show=on_off, note=_voice_note),
    _voice_row("head.voice_model", "model", "음성대화의 가벼운 모델", _voice_models,
               lambda v: f"{v['id']} ({v['provider']})" if v else "정하지 않음"),
    _voice_row("head.voice_voice", "voice", "음성대화 목소리", _voice_names, lambda v: v.capitalize() if v else "기본"),
    _voice_row("head.voice_tone", "instructions", "음성대화 말투", _voice_tones, _show_tone),
    Row(key="head.rating_feedback", label="답 평가 전달", area="head", read=_read_feedback, write=_write_feedback,
        parse=_parse_bool, choices=_on_off_choices, show=on_off),
    Row(key="head.hire_template", label="고용 템플릿", area="head", read=_read_hire_template, write=_write_hire_template,
        parse=_parse_profile, choices=_role_choices("hire_template"), show=lambda v: v or "자동",
        note=lambda before, after: _INTERNAL_NOTE if after else None),
    Row(key="head.claude_memory", label="클로드 기억 폴더", area="head", read=_read_claude, write=_write_claude, parse=_parse_bool,
        items=_claude_items, choices=_on_off_choices, show=on_off),
    _sms_row("head.sms", "enabled", "문자 사용", SMS_ON_NOTE),
    _sms_row("head.sms_alerts", "alerts", "중요한 문자 알림", SMS_ALERTS_ON_NOTE),
)
