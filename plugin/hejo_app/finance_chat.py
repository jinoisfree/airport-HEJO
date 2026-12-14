"""금융 전용 대화. 프로필은 식별 정보만 사용하고 일반 세션을 열지 않는다."""
import asyncio

from . import finance_chat_context as context, finance_chat_history as history
from . import finance_chat_policy as policy, finance_chat_runner as local
from .finance_store import state_for


async def _agents(runner):
    profiles = await asyncio.to_thread(runner.list_profiles)
    return {p.name: p.display_name or p.name for p in profiles if p.name}


def _current(state, cmd):
    status = history.status(state)
    if status["revision"] != cmd["revision"]:
        raise ValueError
    return status["profile"]


async def command(store, runner, cmd):
    policy.validate(cmd)
    action = cmd["action"]
    agents = {}
    if action in ("chat_state", "chat_ask") or (action == "chat_assign" and cmd["profile"]):
        agents = await _agents(runner)
    with state_for(store, read_only=action in ("chat_state", "chat_ask")) as state:
        if action == "chat_state":
            status = history.status(state)
            options = [dict(type="chat_agent", profile=k, name=v) for k, v in agents.items()]
            messages = history.rows(state) if status["profile"] in agents else []
            return [status, *options, *messages]

        profile = _current(state, cmd)
        if action == "chat_assign":
            if cmd["profile"] and cmd["profile"] not in agents:
                raise ValueError
            history.assign(state, cmd["profile"])
        elif action == "chat_new":
            history.reset(state)
        elif action == "chat_consent":
            history.revoke(state)
        elif action == "chat_stop":
            history.stop(state, cmd["request_id"])
        elif action == "chat_ask":
            if profile not in agents:
                raise ValueError
            if not history.ready(state, cmd):
                return []
            facts = context.build(state, cmd["month"], cmd["text"])
        else:
            raise ValueError
    if action == "chat_ask":
        # 분석 중에는 DB 잠금을 풀고, 저장 직전 담당자 변경과 중단을 재확인한다.
        answer = await local.answer(cmd["text"], facts)
        if profile not in await _agents(runner):
            raise ValueError
        with state_for(store) as state:
            if _current(state, cmd) != profile:
                raise ValueError
            history.append(state, cmd, answer)
    return []
