"""금융 담당자의 기본 모델만 확인하며 일반 세션은 열지 않는다."""
import asyncio

from . import finance_chat_context as context, finance_chat_history as history
from . import finance_chat_policy as policy, finance_chat_runner as local
from . import finance_chat_commands, finance_chat_topics as topics
from .finance_store import state_for


async def _agents(runner):
    profiles = await asyncio.to_thread(runner.list_profiles)
    return {p.name: p.display_name or p.name for p in profiles if p.name}


def _current(state, cmd):
    status = history.status(state)
    if status["revision"] != cmd["revision"]:
        raise ValueError
    if (cmd["action"] in ("chat_ask", "chat_stop", "chat_preview", "chat_analyze")
            or cmd["action"].startswith("chat_entry_")):
        topics.require_selected(state, cmd.get("topic_id"), open_only=True)
    return status["profile"]


async def _capabilities(runner, ai, profile):
    if ai is None:
        if profile and profile not in await _agents(runner):
            raise ValueError
        return dict(type="chat_capabilities", profile=profile, provider="", model="",
                    ready="false", reason="unavailable" if profile else "unassigned")
    caps = await ai.capabilities(profile)
    if caps["profile"] != profile or (profile and profile not in await _agents(runner)):
        raise ValueError
    return caps


def _result(engine, reason):
    return [dict(type="chat_result", engine=engine, reason=reason)]


async def _analysis(store, runner, cmd, ai):
    action = cmd["action"]
    with state_for(store, read_only=True) as state:
        profile = _current(state, cmd)
        if not profile and action != "chat_capabilities":
            raise ValueError

    caps = await _capabilities(runner, ai, profile)
    with state_for(store, read_only=action != "chat_analyze") as state:
        if _current(state, cmd) != profile:
            raise ValueError
        if action == "chat_capabilities":
            return [caps]
        if action == "chat_preview":
            if not history.ready(state, cmd):
                raise ValueError
            return [ai.preview(state, cmd, caps) if ai else caps]

        duplicate = history.duplicate_engine(state, cmd)
        if duplicate:
            return _result(duplicate, "duplicate")
        if ai is None or caps["ready"] != "true":
            raise ValueError
        question = policy.local_question(cmd["text"])
        facts = context.build(state, cmd["month"], question)
        payload = ai.verify(state, cmd, caps)
        history.reserve(state, cmd)

    rejected = False

    async def before_send():
        nonlocal rejected
        # 연결을 기다리는 동안에도 중단, 철회, 모델 교체, 장부 변경이 가능하다.
        rejected = True
        current = await _capabilities(runner, ai, profile)
        with state_for(store, read_only=True) as state:
            valid = (_current(state, cmd) == profile and current == caps
                     and history.duplicate_engine(state, cmd) is not None
                     and ai.verify(state, cmd, current) == payload)
        rejected = not valid
        return valid

    # 응답 대기 중에는 DB 잠금을 풀고 취소·비정상 종료 때도 예약은 남긴다.
    try:
        explanation = await ai.analyze(caps, payload, before_send=before_send)
    except RuntimeError:
        explanation = ""
    if rejected:
        raise ValueError
    answer = await local.answer(question, facts)
    current = await _capabilities(runner, ai, profile)
    if any(current[key] != caps[key] for key in ("provider", "model")):
        raise ValueError
    if current["ready"] != "true":
        engine, reason = "local", "unavailable"
        answer += "\n\n외부 분석을 사용할 수 없어 로컬 집계만 표시합니다."
    elif not explanation.strip():
        engine, reason = "local", "failed"
        answer += "\n\n외부 분석에 실패해 로컬 집계만 표시합니다."
    else:
        engine, reason = "external", "ok"
        answer += "\n\nAI 설명 (참고용)\n" + explanation
    with state_for(store) as state:
        if _current(state, cmd) != profile:
            raise ValueError
        history.append(state, cmd, answer, engine=engine)
    return _result(engine, reason)


async def command(store, runner, cmd, *, ai=None):
    policy.validate(cmd)
    action = cmd["action"]
    if action in ("chat_capabilities", "chat_preview", "chat_analyze"):
        return await _analysis(store, runner, cmd, ai)
    agents = {}
    if action not in ("chat_consent", "chat_stop") and not (action == "chat_assign" and not cmd["profile"]):
        agents = await _agents(runner)
    with state_for(store, read_only=action in ("chat_state", "chat_topics", "chat_ask")) as state:
        if action == "chat_state":
            status = history.status(state)
            options = [dict(type="chat_agent", profile=k, name=v) for k, v in agents.items()]
            messages = history.rows(state) if status["profile"] in agents else []
            return [status, *options, *messages]

        profile = _current(state, cmd)
        if action == "chat_assign":
            if cmd["profile"] and cmd["profile"] not in agents:
                raise ValueError
            topics.assign(state, cmd["profile"])
        elif action == "chat_consent":
            history.revoke(state)
        elif action == "chat_stop":
            history.stop(state, cmd["request_id"])
        elif action == "chat_topics" and not profile:
            return []
        elif profile not in agents:
            raise ValueError
        elif action == "chat_topics":
            return topics.rows(state)
        elif action in ("chat_new", "chat_select", "chat_complete", "chat_reopen"):
            topics.change(state, action, cmd.get("topic_id"))
        elif action.startswith("chat_entry_"):
            return finance_chat_commands.command(state, cmd, store.clock.now())
        elif action == "chat_ask":
            if not history.ready(state, cmd):
                return []
            question = policy.local_question(cmd["text"])
            facts = context.build(state, cmd["month"], question)
        else:
            raise ValueError
    if action == "chat_ask":
        # 분석 중에는 DB 잠금을 풀고, 저장 직전 담당자 변경과 중단을 재확인한다.
        answer = await local.answer(question, facts)
        if profile not in await _agents(runner):
            raise ValueError
        with state_for(store) as state:
            if _current(state, cmd) != profile:
                raise ValueError
            history.append(state, cmd, answer)
    return []
