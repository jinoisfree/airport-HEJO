"""금융 총괄 지정(계약 17절 '금융 총괄 대화'): `POST /finance`의 chat_state·chat_assign.

- 지정의 원본은 금융 DB의 키 `finance_chat`의 `profile`·`revision`이다. 그 키의 다른 값(옛 금융 대화 기록)은 읽지도 바꾸지도 않는다.
- 내장 금융 공간(`finance_space`)의 구성원·담당은 이 값을 따라간다. 지정하면 그 프로필에 툴셋 hejo_finance를 켜고,
  바꾸거나 해제하면 이전 프로필에서 끈다.
- 직원 이름은 일반 채팅과 같은 규칙 하나(`Service._identity`)다.
"""

from __future__ import annotations

import asyncio
import re

from . import errors, finance_space
from .constants import FINANCE_PROJECT_NAME, FINANCE_TOOLSET
from .finance_store import state_for
from .store import StoreError

KEY = "finance_chat"
ACTIONS = ("chat_state", "chat_assign")
_REVISION = re.compile(r"0|[1-9][0-9]*")


class NotLead(Exception):
    """도구 호출자가 지금의 금융 총괄이 아니다."""


def current(state: dict) -> tuple[str, int]:
    """(금융 총괄 프로필, revision). 지정한 적이 없으면 ("", 0)."""
    chat = state.get(KEY)
    if chat is None:
        return "", 0
    if not (isinstance(chat, dict) and isinstance(chat.get("profile"), str)
            and type(chat.get("revision")) is int and chat["revision"] >= 0):
        raise StoreError("invalid finance lead")
    return chat["profile"], chat["revision"]


def require(state: dict, actor: str) -> None:
    if not actor or current(state)[0] != actor:
        raise NotLead


class FinanceLead:
    """대시보드 서비스(직원 목록·이름 규칙·툴셋)를 쓰는 지정 명령 처리기."""

    def __init__(self, service):
        self.service = service

    async def command(self, cmd: dict) -> list[dict[str, str]]:
        action = cmd["action"]
        if action == "chat_state" and cmd.keys() == {"action"}:
            return await self._state()
        if action == "chat_assign" and cmd.keys() == {"action", "revision", "profile"} and _REVISION.fullmatch(cmd["revision"]):
            return await self._assign(cmd["revision"], cmd["profile"])
        raise ValueError

    async def _listed(self, profile: str) -> bool:
        """이 Hermes가 그 프로필에 툴셋 hejo_finance를 보여 주는지(도구가 등록됐고 툴셋을 켜고 끌 수 있다)."""
        return any(t.name == FINANCE_TOOLSET for t in await self.service._toolsets(profile))

    def _identity(self, known: dict, profile: str) -> dict | None:
        return self.service._identity(known[profile]) if profile in known else None

    async def _state(self) -> list[dict[str, str]]:
        svc = self.service
        known = await svc._profiles()
        tool = "ready" if await self._listed("default") else "unsupported"
        try:
            project = finance_space.ensure(svc.store)
        except (OSError, errors.ApiError):
            project = ""  # 작업 폴더를 만들 수 없었다. 지정 상태와 후보는 그대로 알린다.
        with state_for(svc.store, read_only=True) as state:
            profile, revision = current(state)
            if project:  # 구성원·담당은 지정 값을 따라간다(어긋나 있으면 여기서 맞춘다)
                finance_space.follow_lead(svc.store, project, profile, self._identity(known, profile))
        rows = [dict(type="chat_state", profile=profile if profile in known else "", revision=str(revision),
                     project_id=project, tool=tool)]
        rows.extend(dict(type="chat_agent", profile=name, name=svc._identity(info)["display_name"])
                    for name, info in known.items() if name)
        return rows

    async def _assign(self, revision: str, profile: str) -> list:
        svc = self.service
        known = await svc._profiles()
        if profile and profile not in known:
            raise ValueError
        with state_for(svc.store, read_only=True) as state:
            previous, saved = current(state)
        if str(saved) != revision:
            raise ValueError
        project = finance_space.ensure(svc.store)
        if profile == previous:
            finance_space.follow_lead(svc.store, project, profile, self._identity(known, profile))
            return []
        # 툴셋: 새 총괄에 켜고 이전 총괄에서 끈 뒤 지정을 바꾼다(개발팀장 지정과 같은 순서). Hermes가 이 툴셋을 보여 주지 않으면
        # (도구 미지원) 건너뛴다: 지정과 대화는 되고 도구만 없다. 이전 총괄이 Hermes에서 사라졌으면 끌 대상이 없다.
        # 이전 총괄의 목록을 먼저 읽는다: 읽지 못하면 새 총괄에 아무것도 켜지 않고 실패한다.
        turned_off = bool(previous) and previous in known and await self._listed(previous)
        turned_on = bool(profile) and await self._listed(profile)
        if turned_on:
            await svc._hermes(svc.admin.set_toolset, profile, FINANCE_TOOLSET, True)
        if turned_off:
            try:
                await svc._hermes(svc.admin.set_toolset, previous, FINANCE_TOOLSET, False)
            except errors.ApiError:
                await self._revert(profile if turned_on else "", "")  # 지정을 바꾸지 못하므로 새로 켠 툴셋을 되돌린다
                raise
        try:
            with state_for(svc.store) as state:
                if current(state) != (previous, saved):
                    raise ValueError  # 그 사이 다른 요청이 지정을 바꿨다
                chat = state.setdefault(KEY, {"profile": "", "revision": 0})
                chat.update(profile=profile, revision=saved + 1)
                finance_space.follow_lead(svc.store, project, profile, self._identity(known, profile))
        except BaseException:
            await self._revert(profile if turned_on else "", previous if turned_off else "")
            raise
        if profile:
            path = svc.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (project,))
            if path:
                await svc._register_workspace(FINANCE_PROJECT_NAME, path, [profile])
        return []

    async def _revert(self, off: str, on: str) -> None:
        """지정을 저장하지 못했을 때 툴셋을 이전 상태로 돌린다(최선 노력, 실패는 삼킨다)."""
        for target, enabled in ((off, False), (on, True)):
            if target:
                try:
                    await asyncio.to_thread(self.service.admin.set_toolset, target, FINANCE_TOOLSET, enabled)
                except Exception:  # noqa: BLE001
                    pass
