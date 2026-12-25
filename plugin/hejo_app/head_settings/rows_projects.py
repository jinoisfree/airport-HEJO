"""설정 줄: 프로젝트·주제. 읽기·쓰기는 화면의 경로(`/projects`, `/topics`, `/settings`)와 같은 서비스를 부른다.

삭제는 새 값이 언제나 `True`(끝난 상태)다: 지워진 대상을 읽어도 `True`라서 다시 읽어 확인할 수 있다.
"""

from __future__ import annotations

import os
from typing import Any, Callable

from .. import builtin_space, settings as topic_settings, workspace
from ..constants import REASONING_VALUES
from ..head.types import Refused
from ..head_dev import LOCAL_SERVER
from ..studio.development import Caller
from ..topic_delete import delete_topic
from .row import At, Ctx, Row, on_off

_CREATE_FIELDS = {"members", "lead", "description", "workspace_path"}


def _always(_before: Any, _after: Any) -> bool:
    return True


def _never(_before: Any, _after: Any) -> bool:
    return False


async def _parse_bool(_ctx: Ctx, _at: At, value: Any) -> bool:
    if not isinstance(value, bool):
        raise Refused("값은 true(켬) 또는 false(끔)여야 합니다.")
    return value


async def _bool_choices(_ctx: Ctx, _at: At) -> list[Any]:
    return [True, False]


def _require_true(value: Any, what: str) -> None:
    if value is not True:
        raise Refused(f"{what}하려면 값을 true로 적어 주세요.")


def _format(sentence: str) -> Callable[[Ctx, At], Any]:
    async def choices(_ctx: Ctx, _at: At) -> str:
        return sentence
    return choices


async def _parse_text(_ctx: Ctx, _at: At, value: Any) -> str:
    """서비스가 앞뒤 공백을 떼고 저장하므로 같은 모양으로 맞춘다. 길이는 서비스가 본다."""
    if not isinstance(value, str) or not value.strip():
        raise Refused("비어 있지 않은 글이어야 합니다.")
    return value.strip()


# -- 프로젝트 만들기: `project.create/<이름>`. 새 값은 선택 필드들이고, 읽은 값은 그 이름의 프로젝트가 있으면 {}, 없으면 None이다 ------
async def _no_items(_ctx: Ctx, _at: At) -> dict[str, tuple[str, Any]]:
    return {}  # 이름은 사용자가 새로 정한다


async def _read_created(ctx: Ctx, at: At) -> dict[str, Any] | None:
    found = ctx.service.store.one("SELECT 1 FROM projects WHERE name = ? AND kind NOT IN (?, ?)",
                                  (at.item.strip(), *builtin_space.KINDS))
    return None if found is None else {}


async def _parse_create(ctx: Ctx, at: At, value: Any) -> dict[str, Any]:
    if not at.item.strip():
        raise Refused("key를 project.create/새 프로젝트 이름 꼴로 적어 주세요.")
    if value is not True and not (isinstance(value, dict) and set(value) <= _CREATE_FIELDS):
        raise Refused("값은 true 또는 {members?, lead?, description?, workspace_path?}여야 합니다.")
    if await _read_created(ctx, at) is not None:
        raise Refused("같은 이름의 프로젝트가 이미 있습니다. 다른 이름을 정해 주세요.")
    return {} if value is True else value


async def _write_create(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    await ctx.service.create_project({"name": at.item.strip(), **value})


# -- 프로젝트 설정 -----------------------------------------------------------------------------------------------------
def _project_row(key: str, label: str, field: str, **extra: Any) -> Row:
    """`PATCH /projects/{id}`의 항목 하나."""

    async def read(ctx: Ctx, at: At) -> Any:
        return ctx.service.get_project(at.project_id)[field]

    async def write(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
        await ctx.service.update_project(at.project_id, {field: value})

    return Row(**{"key": key, "label": label, "area": "project", "needs": ("project",), "read": read, "write": write,
                  "show": lambda v: v or "없음", **extra})


async def _parse_description(_ctx: Ctx, _at: At, value: Any) -> str:
    if not isinstance(value, str):
        raise Refused("설명은 글이어야 합니다. 비우려면 빈 글을 적어 주세요.")
    return value


async def _read_folder(ctx: Ctx, at: At) -> str:
    path = ctx.service.get_project(at.project_id)["workspace_path"]
    return os.path.realpath(path) if path else ""  # 서비스가 실제 경로로 견주므로 같은 모양으로 읽는다


async def _parse_folder(ctx: Ctx, at: At, value: Any) -> str:
    return workspace.validate(ctx.service.store, value, exclude_project=at.project_id)


async def _read_lead(ctx: Ctx, at: At) -> str | None:
    return ctx.service.get_project(at.project_id)["lead_profile"]


async def _members(ctx: Ctx, at: At) -> list[str]:
    return [m["profile"] for m in ctx.service.get_project(at.project_id)["members"]]


async def _parse_lead(ctx: Ctx, at: At, value: Any) -> str | None:
    if value is not None and value not in await _members(ctx, at):
        raise Refused("담당은 이 프로젝트의 구성원이어야 합니다. 구성원으로 먼저 넣어 주세요.")
    return value


async def _write_lead(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    if value is None:
        ctx.service.clear_lead(at.project_id)
    else:
        ctx.service.set_lead(at.project_id, {"profile": value})


async def _lead_choices(ctx: Ctx, at: At) -> list[Any]:
    return [None, *await _members(ctx, at)]


async def _member_items(ctx: Ctx, at: At) -> dict[str, tuple[str, Any]]:
    """아직 구성원이 아닌 직원도 넣을 수 있게 모두 보인다."""
    members = await _members(ctx, at)
    return {name: (ctx.service._identity(info)["display_name"], name in members)
            for name, info in (await ctx.service._profiles()).items()}


async def _read_member(ctx: Ctx, at: At) -> bool:
    return at.item in await _members(ctx, at)


async def _write_member(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    if value:
        await ctx.service.add_members(at.project_id, {"profiles": [at.item]})
    else:
        ctx.service.remove_member(at.project_id, at.item)


# -- 앱 공통(`PUT /settings`) ------------------------------------------------------------------------------------------
async def _read_default_folder(ctx: Ctx, _at: At) -> str:
    return os.path.realpath(ctx.service.workspace_settings()["workspace_root"])


async def _parse_default_folder(ctx: Ctx, at: At, value: Any) -> str:
    path = os.path.expanduser(await _parse_text(ctx, at, value))
    if not os.path.isabs(path):
        raise Refused("~/ 또는 /로 시작하는 경로를 적어 주세요.")
    return os.path.realpath(path)


async def _write_default_folder(ctx: Ctx, _at: At, value: Any, _confirmed: bool) -> None:
    ctx.service.put_workspace_settings({"workspace_root": value})


async def _read_guide(ctx: Ctx, _at: At) -> bool:
    return ctx.service.workspace_settings()["format_guide"]


async def _write_guide(ctx: Ctx, _at: At, value: Any, _confirmed: bool) -> None:
    ctx.service.put_workspace_settings({"format_guide": value})


# -- 삭제 --------------------------------------------------------------------------------------------------------------
async def _read_project_deleted(ctx: Ctx, at: At) -> bool:
    return ctx.service.store.one("SELECT 1 FROM projects WHERE id = ?", (at.project_id,)) is None


async def _parse_project_delete(ctx: Ctx, at: At, value: Any) -> bool:
    _require_true(value, "프로젝트를 삭제")
    builtin_space.reject_change(ctx.service._project_row(at.project_id))  # 누를 수 없는 카드를 만들지 않는다
    return True


async def _write_project_delete(ctx: Ctx, at: At, _value: Any, _confirmed: bool) -> None:
    ctx.service.delete_project(at.project_id)


async def _read_topic_deleted(ctx: Ctx, at: At) -> bool:
    return ctx.service.store.one("SELECT 1 FROM topics WHERE id = ?", (at.topic_id,)) is None


async def _parse_topic_delete(ctx: Ctx, at: At, value: Any) -> bool:
    _require_true(value, "주제를 삭제")
    ctx.service._topic_row(at.topic_id)
    return True


async def _caller(service: Any) -> Caller:
    """`DELETE /topics/{id}`가 넘기는 것과 같은 호출자."""
    return Caller(server_id=LOCAL_SERVER, profiles=frozenset(await service._profiles()))


async def _write_topic_delete(ctx: Ctx, at: At, _value: Any, _confirmed: bool) -> None:
    await delete_topic(ctx.service, at.topic_id, _caller)


# -- 주제 --------------------------------------------------------------------------------------------------------------
async def _read_title(ctx: Ctx, at: At) -> str:
    return ctx.service.get_topic(at.topic_id)["title"]


async def _write_title(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    ctx.service.rename_topic(at.topic_id, {"title": value})


async def _read_archived(ctx: Ctx, at: At) -> bool:
    return ctx.service.get_topic(at.topic_id)["archived"]


async def _parse_archived(ctx: Ctx, at: At, value: Any) -> bool:
    archived = await _parse_bool(ctx, at, value)
    if archived and at.topic_id == ctx.head_topic_id:
        raise Refused("답하는 중인 대화는 보관할 수 없습니다. 답이 끝난 뒤 다시 말씀해 주세요.")
    return archived


async def _write_archived(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
    (ctx.service.archive_topic if value else ctx.service.unarchive_topic)(at.topic_id)


def _topic_agent_row(key: str, label: str, field: str, **extra: Any) -> Row:
    """`PUT /topics/{id}/agents/{profile}/settings`의 항목 하나. `None`은 직원 기본값을 따른다."""

    async def read(ctx: Ctx, at: At) -> Any:
        return ctx.service.get_settings(at.topic_id, at.profile)[field]["value"]

    async def parse(_ctx: Ctx, _at: At, value: Any) -> Any:
        return topic_settings.parse_update({field: value})[field]

    async def write(ctx: Ctx, at: At, value: Any, _confirmed: bool) -> None:
        await ctx.service.put_settings(at.topic_id, at.profile, {field: value})

    return Row(key=key, label=label, area="topic", needs=("topic", "agent"), read=read, parse=parse, write=write, **extra)


async def _model_choices(ctx: Ctx, at: At) -> list[Any]:
    models = (await ctx.service.models({"agent": at.profile}))["models"]
    return [None, *({"provider": m["provider"], "id": m["id"]} for m in models)]


async def _reasoning_choices(_ctx: Ctx, _at: At) -> list[Any]:
    return [None, *REASONING_VALUES]


ROWS: tuple[Row, ...] = (
    Row(key="project.create", label="프로젝트 만들기", area="project", items=_no_items, read=_read_created, parse=_parse_create,
        write=_write_create, show=lambda v: "없음" if v is None else "만듦", same=lambda now, after: now is not None, undo=_never,
        choices=_format("key를 project.create/새 프로젝트 이름으로 적고 값은 true 또는 {members?: [프로필], lead?: 프로필, "
                        "description?: 글, workspace_path?: 이미 있는 폴더}입니다. 폴더를 적지 않으면 새로 만듭니다."),
        note=lambda before, after: "되돌리기로는 지울 수 없어요. 지우려면 프로젝트 삭제를 부탁해 주세요."),
    _project_row("project.name", "프로젝트 이름", "name", parse=_parse_text, choices=_format("60자까지의 글")),
    _project_row("project.description", "프로젝트 설명", "description", parse=_parse_description,
                 choices=_format("글. 빈 글이면 설명을 비웁니다.")),
    _project_row("project.workspace_path", "작업 폴더", "workspace_path", read=_read_folder, parse=_parse_folder,
                 choices=_format("서버 Mac의 홈 폴더 아래에 있는 폴더 경로(예: ~/HEJO/새집)")),
    Row(key="project.lead", label="담당", area="project", needs=("project",), read=_read_lead, parse=_parse_lead,
        write=_write_lead, choices=_lead_choices, show=lambda v: v or "없음"),
    Row(key="project.member", label="구성원", area="project", needs=("project",), items=_member_items, read=_read_member,
        parse=_parse_bool, write=_write_member, choices=_bool_choices, show=lambda v: "참여" if v else "참여 안 함",
        note=lambda before, after: None if after else "담당이나 고객 채널로 정해 둔 직원이면 그 지정도 풀리고, 되돌려도 돌아오지 않아요."),
    Row(key="project.default_folder", label="새 프로젝트 기본 폴더", area="project", read=_read_default_folder,
        parse=_parse_default_folder, write=_write_default_folder, show=lambda v: v or "없음",
        choices=_format("서버 Mac의 홈 폴더 아래의 폴더 경로(예: ~/HEJO). 없으면 만듭니다.")),
    Row(key="project.format_guide", label="직원 답 서식 안내", area="project", read=_read_guide, parse=_parse_bool,
        write=_write_guide, choices=_bool_choices, show=on_off),
    Row(key="project.delete", label="프로젝트 삭제", area="project", needs=("project",), read=_read_project_deleted,
        parse=_parse_project_delete, write=_write_project_delete, choices=_format("true만 됩니다."),
        show=lambda v: "삭제" if v else "있음", card=_always, undo=_never, last=True,
        note=lambda before, after: "이 프로젝트의 주제와 대화, 첨부 파일이 모두 함께 지워지고 되돌릴 수 없어요(작업 폴더의 파일은 남아요)."),
    Row(key="topic.title", label="주제 이름", area="topic", needs=("topic",), read=_read_title, parse=_parse_text,
        write=_write_title, choices=_format("120자까지의 글"), show=lambda v: v or "없음"),
    Row(key="topic.archived", label="주제 보관", area="topic", needs=("topic",), read=_read_archived, parse=_parse_archived,
        write=_write_archived, choices=_bool_choices, show=lambda v: "보관" if v else "보관 안 함"),
    _topic_agent_row("topic.model", "이 주제의 모델", "model", choices=_model_choices,
                     show=lambda v: f"{v['id']} ({v['provider']})" if v else "직원 기본 모델"),
    _topic_agent_row("topic.reasoning", "이 주제의 추론", "reasoning", choices=_reasoning_choices,
                     show=lambda v: v or "직원 기본 추론"),
    Row(key="topic.delete", label="주제 영구 삭제", area="topic", needs=("topic",), read=_read_topic_deleted,
        parse=_parse_topic_delete, write=_write_topic_delete, choices=_format("true만 됩니다."),
        show=lambda v: "삭제" if v else "있음", card=_always, undo=_never, last=True,
        note=lambda before, after: "이 주제의 대화와 첨부 파일, 연결된 AI 개발실 작업 기록이 함께 지워지고 되돌릴 수 없어요."),
)
