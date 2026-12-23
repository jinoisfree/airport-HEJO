"""금융 총괄 대화 시험의 공통 도우미: 공개 라우터로 지정·주제를 만들고, 루트 `register(ctx)`가 등록한 도구 핸들러를 부른다."""

from __future__ import annotations

import asyncio
import copy
import importlib.util
import json
import re
import sys
import types
from typing import Any

from harness import PLUGIN_ROOT, Env
from hejo_app.constants import FINANCE_TOOLSET, PROFILE_NAME_PATTERN
from hejo_app.finance_store import state_for
from hejo_app.runtime import RELAYED_TOOLS
from hejo_app.tool_relay import Listener

ROOT_MODULE = "hejo_root_for_finance_tool"
AT = "2026-01-01T08:30:00+09:00"


async def finance(env: Env, action: str, **fields: str) -> list[dict[str, str]]:
    response = await env.post("/finance", {"action": action, **fields})
    assert response.status_code == 200, response.text
    return response.json()["rows"]


async def rejected(env: Env, action: str, **fields: str) -> None:
    response = await env.post("/finance", {"action": action, **fields})
    assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", response.text


async def chat_state(env: Env) -> tuple[dict[str, str], list[dict[str, str]]]:
    head, *agents = await finance(env, "chat_state")
    assert head["type"] == "chat_state" and all(row["type"] == "chat_agent" for row in agents)
    return head, agents


async def assign(env: Env, profile: str) -> str:
    """지금 revision으로 금융 총괄을 지정(빈 값이면 해제)하고 금융 공간의 프로젝트 id를 돌려준다."""
    head, _ = await chat_state(env)
    assert await finance(env, "chat_assign", revision=head["revision"], profile=profile) == []
    return head["project_id"]


async def finance_session(env: Env, profile: str, text: str = "이번 달 어때?") -> tuple[str, str]:
    """금융 공간에 주제를 시작해 그 직원의 (주제, 직원) 세션을 연다. (주제 id, Hermes 세션 id)."""
    head, _ = await chat_state(env)
    started = await env.ok(await env.post(f"/projects/{head['project_id']}/topics/start", {"text": text}), 201)
    await env.idle()
    topic_id = started["topic"]["id"]
    session = env.runtime.store.scalar(
        "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, profile))
    assert session
    return topic_id, session


def ledger(env: Env) -> dict[str, Any]:
    """금융 DB의 장부 자료 사본(변경 기록 제외). 장부가 그대로인지 견줄 때 쓴다."""
    with state_for(env.runtime.store, read_only=True) as state:
        return {key: copy.deepcopy(value) for key, value in state.items() if key != "finance_changes"}


def change_log(env: Env) -> list[dict[str, Any]]:
    with state_for(env.runtime.store, read_only=True) as state:
        return copy.deepcopy(state.get("finance_changes", []))


def without_ids(value: Any) -> Any:
    """무작위 id(32자리 hex)와 환경마다 다른 수신 키(64자리 hex, 기기 키에서 나온다)를 나온 순서의 자리표시로 바꿔
    두 환경의 결과를 견줄 수 있게 한다."""
    seen: dict[str, str] = {}

    def swap(match: re.Match) -> str:
        return seen.setdefault(match.group(0), f"<id{len(seen)}>")

    return json.loads(re.sub(r"\b(?:[0-9a-f]{64}|[0-9a-f]{32})\b", swap, json.dumps(value, ensure_ascii=False, sort_keys=True)))


class ToolCtx:
    """`hermes_cli.plugins.PluginContext`에서 이 플러그인이 쓰는 것(register_skill·register_tool·profile_name)만 흉내 낸다."""

    def __init__(self, profile_name: str) -> None:
        self.profile_name = profile_name
        self.tools: dict[str, dict[str, Any]] = {}

    def register_skill(self, *args: Any, **kwargs: Any) -> None:
        return None

    def register_tool(self, *, name: str, toolset: str, schema: dict, handler: Any) -> None:
        self.tools[name] = {"toolset": toolset, "schema": schema, "handler": handler}


class RegisteredTools:
    """임시 Hermes 루트에서 플러그인 루트의 `register(ctx)`를 실제로 불러 프로필별 hejo_finance 핸들러를 얻는다."""

    def __init__(self, tmp_path, monkeypatch) -> None:
        self.root = tmp_path / "hermes_root"
        (self.root / "profiles").mkdir(parents=True)
        self.home = self.root
        constants = types.ModuleType("hermes_constants")
        constants.get_process_hermes_home = lambda: str(self.root)  # 공유 게이트웨이는 루트에서 돈다
        constants.get_hermes_home = lambda: str(self.home)
        constants.get_default_hermes_root = lambda: str(self.root)
        constants.PROFILE_ID_RE = re.compile(PROFILE_NAME_PATTERN)
        monkeypatch.setitem(sys.modules, "hermes_constants", constants)
        spec = importlib.util.spec_from_file_location(
            ROOT_MODULE, PLUGIN_ROOT / "__init__.py", submodule_search_locations=[str(PLUGIN_ROOT)])
        self.module = importlib.util.module_from_spec(spec)
        sys.modules[ROOT_MODULE] = self.module
        spec.loader.exec_module(self.module)
        self.contexts: dict[str, ToolCtx] = {}
        self.listener = Listener(self.root, RELAYED_TOOLS).start()  # 본체 쪽 통로

    def _home(self, profile: str):
        home = self.root if profile == "default" else self.root / "profiles" / profile
        home.mkdir(exist_ok=True)
        return home

    def context(self, profile: str) -> ToolCtx:
        if profile not in self.contexts:
            self.home = self._home(profile)
            ctx = ToolCtx(profile)
            self.module.register(ctx)
            self.contexts[profile] = ctx
        return self.contexts[profile]

    async def call(self, profile: str, session_id: Any, command: Any, *, raw_args: Any = None) -> dict[str, Any]:
        """그 프로필의 에이전트가 도구를 부른다(Hermes처럼 작업 스레드에서 동기 핸들러를 부른다)."""
        handler = self.context(profile).tools[FINANCE_TOOLSET]["handler"]
        self.home = self._home(profile)
        args = raw_args if raw_args is not None else {"command": command}
        kwargs = {} if session_id is None else {"session_id": session_id}
        out = await asyncio.to_thread(handler, args, **kwargs)
        assert isinstance(out, str)
        body = json.loads(out)
        assert body["ok"] is True and set(body) == {"ok", "rows"} or body["ok"] is False and set(body) == {"ok", "error"}
        return body

    def close(self) -> None:
        self.listener.close()
        for name in [n for n in sys.modules if n == ROOT_MODULE or n.startswith(ROOT_MODULE + ".")]:
            del sys.modules[name]
