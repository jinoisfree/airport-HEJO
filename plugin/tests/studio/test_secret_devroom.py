"""시크릿 대화의 글·답·제목과 거기서 나온 기억이 개발실로 새지 않는지(계약 6절 **시크릿 대화**)를 실제로 이은 길에서 본다.

실제 조립·실제 채팅 서비스·실제 개발 작업 서비스·실제 헤드 모듈을 잇고 도구는 진입점(`dispatch_devroom`·`dispatch_head`)으로 부른다. 모델
(Hermes)과 개발 세션(Paseo)만 가짜다. 헤드 기억 저장소의 읽기 하나하나는 `head/test_secret_reads.py`가 본다.

개발실이 쓰는 주제는 서버가 일반 주제로 만들고 시크릿 여부는 바뀌지 않으므로, 막는 판정은 그 주제를 두 가지로 감춰서 본다(`hide`): 시크릿이
됨, 주제 행만 없음(시크릿이었는지 알 수 없음). 주제를 실제로 지운 것은 `test_trial_relay.py`에 있다. 시험의 설명 끝 `[판정]`은 그것을 빼면 그
시험이 실패하는 자리다.
"""

from __future__ import annotations

import json

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import wait_for
from head.test_acceptance_delegation import HEAD, reports, rows, tool, turns
from head.test_acceptance_head import SCRIBE, assign as assign_head, digest, reply
from head.test_secret_reads import hide
from hejo_app import runtime as rt_mod
from hejo_app.errors import ApiError
from hejo_app.head.tool import SECRET_TOPIC
from hejo_app.head.types import KIND_DECISION, MemorySource, zone_new
from hejo_app.studio.devroom import NO_LEAD_JOB
from stage6_util import dump_database_text, wait_running
from test_devroom_finish import LEAD, world
from test_lead_talk_reads import GIVEN as READABLE, KEPT_OUT as UNREADABLE, NOT_FOUND, Talk
from test_trial_relay import GIVEN, KEPT_OUT, MERGED, Trial

SECRET = "숨은말"   # 감춘 주제에서 나온 글·답·제목·기억에는 모두 이 말이 있다. 제품의 안내 글에는 없는 말이다


def hidden(fn):
    """감추는 두 가지로 돌린다."""
    @pytest.mark.parametrize("how", ["secret", "no_row"])
    def run(hermes_home, tmp_path, how):
        world(lambda w: fn(w, how))(hermes_home, tmp_path)
    run.__name__, run.__doc__ = fn.__name__, fn.__doc__
    return run


def store_of(w):
    return w.env.runtime.store


def seen_by_models(w, *besides):
    """`besides` 말고 모든 Hermes 세션이 받은 글과 맥락."""
    return json.dumps([c for c in w.env.fake.calls_of("run_turn") if c["session"] not in besides], ensure_ascii=False, default=str)


async def start_secret(w, project, who, *steps, text=f"{SECRET}물음"):
    """사용자가 그 직원과 시크릿 대화를 시작한다. (주제, Hermes 세션). 그 직원의 차례가 시작될 때까지 기다린다."""
    w.env.fake.script(who, *(steps or (Complete(text=f"{SECRET}대답"),)))
    before = len(turns(w.env, who))
    started = await w.env.ok(await w.env.post(f"/projects/{project}/topics/start", {"text": text, "secret": True, "to": [who]}), 201)
    await wait_for(lambda: len(turns(w.env, who)) > before)
    return started["topic"]["id"], turns(w.env, who)[-1]["session"]


def project_of(w, topic):
    return rows(w.env, "SELECT project_id FROM topics WHERE id = ?", (topic,))[0]["project_id"]


# -- 실제로 있을 수 있는 시크릿 대화 ---------------------------------------------------------------------------------------
@world
async def test_a_secret_talk_next_to_a_development_reaches_no_one(w):
    """팀장·헤드·직원과의 시크릿 대화가 팀장 대화와 같은 프로젝트에 있다. 그 글·답·사용자가 붙인 제목은 팀장의 모든 읽기, 헤드의 읽기,
    기억 정리, 다른 세션의 맥락 어디에도 없다. 시크릿 세션에서는 팀장 도구가 열리지 않는다. [`_open_topic`과 `topics()`의 `t.secret = 0`]"""
    await assign_head(w.env)
    t = await Talk(w).open()
    project, sessions = project_of(w, t.topic), {}
    for who in (LEAD, HEAD, "mira"):
        topic, sessions[who] = await start_secret(w, project, who)
        await w.env.idle()
        await w.env.ok(await w.env.request("PATCH", f"/topics/{topic}", body={"title": f"{SECRET}제목"}))
    assert seen_by_models(w).count(f"{SECRET}물음") == 3

    ops = [{"op": "status"}, {"op": "read"}, {"op": "library"}, {"op": "history"}, {"op": "history", "query": SECRET}, {"op": "material"},
           {"op": "material", "find": SECRET}, {"op": "knowledge", "do": "index"}, {"op": "knowledge", "do": "search", "query": SECRET}]
    for op in ops:
        refused = json.loads(await w.do(rt_mod.dispatch_devroom, LEAD, sessions[LEAD], op))
        assert refused == {"ok": False, "error": NO_LEAD_JOB}

    for _ in range(20):
        w.env.fake.script(SCRIBE, reply())
    await t.say("팀장물음", [LEAD], "팀장대답")
    await w.tick()
    await digest(w.env)
    assert "팀장물음" in "".join(c["text"] for c in turns(w.env, SCRIBE))     # 정리는 돌았다
    session = rows(w.env, "SELECT hermes_session_id AS s FROM topic_sessions WHERE topic_id = ? AND profile = ?", (t.topic, LEAD))[0]["s"]
    answers = [await w.do(rt_mod.dispatch_devroom, LEAD, session, op) for op in ops]
    assert [json.loads(a)["ok"] for a in answers] == [True] * len(ops)
    for command in (dict(action="index"), dict(action="search", query=SECRET), dict(action="search", query=SECRET, kind="conversation"),
                    dict(action="dev_list")):
        _, found = await w.ask("어떻게 돼 가?", **command)
        assert found["ok"], found
        answers.append(json.dumps(found["rows"], ensure_ascii=False))
    assert [a for a in answers if SECRET in a] == []
    assert SECRET not in seen_by_models(w, *sessions.values())


# -- 시험 과제의 답 -------------------------------------------------------------------------------------------------------
@world
async def test_a_trial_runs_only_in_an_ordinary_topic_the_server_made(w):
    """과제를 받을 주제를 고르는 길이 없다. 같은 직원과의 시크릿 대화가 같은 프로젝트에 있어도 새 일반 주제에서 돈다."""
    t = await Talk(w).open()
    taken, _ = await start_secret(w, project_of(w, t.topic), "mira")
    await w.env.idle()
    task = {"beneficiary": "mira", "task": "예시 일"}
    for more in ({"topic": taken}, {"topic_id": taken}, {"secret": True}):
        with pytest.raises(ApiError):
            await w.do(w.jobs.lead_propose, t.job, kind="trial", title="예시", data={**task, **more})
    made = (await w.do(w.jobs.lead_propose, t.job, kind="trial", title="예시", data=task))["proposal"]["id"]
    for more in ({"topic_id": taken}, {"secret": True}):
        with pytest.raises(ApiError):
            await w.run(t.job, "proposal", proposal_id=made, action="accept", **more)
    await w.run(t.job, "proposal", proposal_id=made, action="accept")
    [proposal] = json.loads(w.job(t.job)["proposals"])
    assert [(r["id"] == taken, r["secret"]) for r in rows(w.env, "SELECT * FROM topics WHERE id = ?", (proposal["topic"],))] == [(False, 0)]
    refused = await w.env.post(f"/projects/{project_of(w, t.topic)}/topics", {"title": "예시", "secret": True})
    assert refused.status_code == 400      # 개발실이 주제를 여는 길(`create_topic`)은 시크릿을 받지 않는다


@hidden
async def test_the_answer_of_a_hidden_trial_is_not_sent(w, how):
    """끝난 답의 순번도 주지 않고, 전에 받은 순번으로 보내라고 해도 보내지 않는다. [`Scope.private_answers`의 `secret_topic`]"""
    t = await Trial(w).open()
    await t.env.idle()
    chat, asked = w.service.studio_chat, (t.topic, t.who, t.sent["id"], "", w.jobs.reads.knowledge.private)
    [seq] = await w.do(chat.answers, *asked)
    hide(t.store, t.topic, how)
    assert await w.do(chat.answers, *asked) == []
    assert await w.do(chat.forward, t.lead.topic, LEAD, "cm_example_1", asked=asked, seq=seq, compose=lambda text: f"넘긴글 {text}") is None
    assert w.told(t.job, "넘긴글") == []
    assert await t.reached("과제대답") == {"과제대답": KEPT_OUT} and t.notices() == []


@hidden
async def test_a_trial_hidden_after_its_answer_was_found_is_not_sent(w, how):
    """감시가 보낼 답을 정한 뒤 실제로 보내기 전에 감춰졌다. 끼워 넣은 글과 합쳐진 답의 안내도 가지 않는다.
    [`ServiceChat._forward`가 `_open_answers`로 다시 묻는 것과 `Scope.private_answers`의 `secret_topic`]"""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text=MERGED))
    await wait_running(t.env, t.deliveries()[0]["id"])
    await t.steer("끼운물음")
    await t.drain()
    gate.open()
    await t.env.idle()

    async def change():
        assert await w.do(w.service.studio_chat.answers, t.topic, t.who, t.sent["id"], "", w.jobs.reads.knowledge.private) != []
        hide(t.store, t.topic, how)

    await t.watch_around(w.jobs, "_remember", change)
    assert await t.reached("과제대답") == {"과제대답": KEPT_OUT} and t.notices() == []


@world
async def test_a_trial_that_is_not_hidden_is_sent(w):
    """위 두 시험의 기준: 감추지 않으면 같은 답이 간다."""
    assert await (await Trial(w).open()).reached("과제대답") == {"과제대답": GIVEN}


# -- 팀장의 읽기 ---------------------------------------------------------------------------------------------------------
@hidden
async def test_the_words_of_a_hidden_talk_are_not_material(w, how):
    """목록·찾기·본문·건수·순번. 팀장이 쓴 글과 직접 받은 글도 그렇다. [`Scope.lead_texts`의 `hidden`: secret. 주제 행이 없는 글은
    `ServiceChat._talk`이 주제와 이어 읽어 거기서 먼저 빠진다]"""
    t = await Talk(w).open()
    await t.say(f"{SECRET}직원물음", ["mira"], f"{SECRET}직원대답")
    await t.say(f"{SECRET}팀장물음", [LEAD], f"{SECRET}팀장대답")
    assert {mark: await t.seen(mark) for mark in t.ids} == dict.fromkeys(t.ids, READABLE)
    hide(store_of(w), t.topic, how)
    assert {mark: await t.seen(mark) for mark in t.ids} == dict.fromkeys(t.ids, UNREADABLE)
    names, text = await t.listed()
    assert names == {} and SECRET not in text and "cut" not in await t.read()


class Known:
    """팀장 대화에서 정한 기억(`talk`)과 관제실에서 정해 구역에 넣은 기억(`room`)이 하나씩 있는 개발."""

    def __init__(self, w):
        self.w = w

    async def open(self):
        self.t = await Talk(self.w).open()
        await self.t.say(f"{SECRET}팀장물음", [LEAD], f"{SECRET}팀장대답")
        store_of(self.w).run("UPDATE topics SET title = ? WHERE id = ?", (f"{SECRET}제목", self.t.topic))
        seq = rows(self.w.env, "SELECT seq FROM messages WHERE id = ?", (self.t.ids[f"{SECRET}팀장물음"],))[0]["seq"]
        self._put(f"{SECRET}팀장결정", "auto", MemorySource(self.t.topic, seq, seq + 1, (LEAD,)))
        self._put("관제결정", "note", MemorySource(self.w.head, 1, 1, (HEAD,)))
        return self

    def _put(self, line, route, source):
        """주제에 붙이지 않은 기억. 출처 표에는 그 주제가 직접 들어 있다."""
        mem = self.t.head.mem
        item = mem.add(kind=KIND_DECISION, line=line, body=f"{line} 본문", keywords=(), sources=(source,))
        mem.set_zone(item.id, zone_new(route, item, (source,)))

    async def ask(self, do, **args):
        """팀장이 knowledge를 부른 답."""
        [row] = rows(self.w.env, "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (self.t.topic, LEAD))
        out = json.loads(await self.w.do(rt_mod.dispatch_devroom, LEAD, row["hermes_session_id"], {"op": "knowledge", "do": do, **args}))
        return out["result"] if out["ok"] else out

    async def listed(self):
        """({줄: 항목}, 목차의 건수, 찾은 건수)."""
        index, found = await self.ask("index"), await self.ask("search", query="결정")
        assert index["rows"] == found["rows"]
        return {row["line"]: row for row in index["rows"]}, index["total"], found["total"]


@hidden
async def test_what_was_decided_in_a_hidden_topic_is_not_known_to_the_lead(w, how):
    """본문·원문·건수와, 함께 나가던 개발의 이름(팀장 대화의 제목). 팀장 대화를 감춘 뒤 관제실도 감춘다.
    [`_SOURCE_MSG`의 `_open_topic`: 기억과 원문. `topic()`의 `t.secret = 0`: 제목]"""
    k = await Known(w).open()
    here, *counts = await k.listed()
    lead, room = here[f"{SECRET}팀장결정"], here["관제결정"]
    assert counts == [2, 2] and lead["dev"] == room["dev"] == [f"{SECRET}제목"]
    marks = [("read", {"ref": lead["ref"]}), ("source", {"source": lead["sources"][0]["source"]})]
    assert [SECRET in (await k.ask(do, **args))["text"] for do, args in marks] == [True, True]

    hide(store_of(w), k.t.topic, how)
    here, *counts = await k.listed()
    assert counts == [1, 1] and SECRET not in json.dumps(here, ensure_ascii=False)
    assert [await k.ask(do, **args) for do, args in marks] == [NOT_FOUND, NOT_FOUND]
    # 팀장 대화가 없으면 관제실 기억도 이을 개발을 모른다. 있는 동안에는 이름만 빠진다
    assert here["관제결정"]["dev"] == []

    hide(store_of(w), w.head, how)
    here, *counts = await k.listed()
    assert (here, counts) == ({}, [0, 0]) and await k.ask("read", ref=room["ref"]) == NOT_FOUND


@world
async def test_a_lead_that_was_given_a_hidden_memory_goes_on_in_a_limited_session(w):
    """이미 건넨 기억의 주제가 감춰지면 그 글이 남은 Hermes 세션을 다시 쓰지 않는다. 팀장 대화가 시크릿이면 새 세션도 시크릿 세션이다.
    [`_range_left`·`dev_zone`이 쓰는 `_SOURCE_MSG`의 `_open_topic`. `_execute`가 `toolsets`를 넘기고 장부에 적는 것]"""
    k = await Known(w).open()
    here, *_ = await k.listed()
    assert SECRET in (await k.ask("read", ref=here[f"{SECRET}팀장결정"]["ref"]))["text"]
    hide(store_of(w), k.t.topic, "secret")
    opened = len(w.env.fake.calls_of("open_session"))
    await k.t.say("다음물음", [LEAD], "다음대답")
    [call] = w.env.fake.calls_of("open_session")[opened:]
    assert call["idempotency_key"].endswith(":1") and call["toolsets"] == ["clarify"]
    last = turns(w.env, LEAD)[-1]
    assert last["session"] == call["stored"] and SECRET not in json.dumps(last, ensure_ascii=False)
    assert [r["hermes_session_id"] for r in rows(w.env, "SELECT * FROM secret_sessions")] == [call["stored"]]
    [notice] = [r["text"] for r in rows(w.env, "SELECT text FROM messages WHERE topic_id = ? AND delivery_id IS NULL AND author_kind = 'agent'", (w.head,))]
    assert "새 세션" in notice and SECRET not in notice


# -- 끝난 개발의 보고 -----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("place", ["lead", "head"])
@pytest.mark.parametrize("how", ["secret", "no_row"])
def test_the_end_of_a_development_is_not_reported_across_a_hidden_topic(hermes_home, tmp_path, place, how):
    """팀장 대화가 감춰지면 끝남을 들은 팀장의 답이 헤드에게 가지 않고, 관제실이 감춰지면 거기로 보고하지 않는다.
    [`lead`는 `reply_of`의 `_open_topic`, `head`는 `Relay._should_skip`이 묻는 `topic()`의 `t.secret = 0`]"""
    @world
    async def body(w):
        _, job, session = await w.begin()
        asked = len(turns(w.env, HEAD))
        w.env.fake.script(LEAD, Complete(text=f"{SECRET}대답"))
        hide(store_of(w), w.head if place == "head" else w.job(job)["topic_id"], how)
        w.paseo.finish(session, "빌드 번호를 확인했습니다")
        for _ in range(3):
            await w.tick()
        told = len(w.told(job, "맡긴 일이 끝났어요"))
        assert told == (0 if (place, how) == ("lead", "no_row") else 1)      # 보낼 주제가 없으면 팀장도 듣지 못한다
        assert reports(w.env) == [] and len(turns(w.env, HEAD)) == asked

    body(hermes_home, tmp_path)


# -- 시크릿 대화의 헤드 ----------------------------------------------------------------------------------------------------
class Reached(Gate):
    """차례가 여기까지 왔는지 아는 문. 엔진은 앞 이벤트의 표시를 DB에 다 적은 뒤에야 다음으로 넘어온다."""
    here = False

    async def wait(self):
        self.here = True
        await super().wait()


@world
async def test_a_secret_head_session_never_reaches_the_development_service(w):
    """관제실의 짝은 헤드 도구만 만든다. 시크릿 대화의 헤드가 부른 개발·구역·적기는 개발 작업 서비스에 닿기 전에 거절되고 DB에 아무것도 남지
    않는다. [`HeadOps.handle`의 `secret_topic`]"""
    k = await Known(w).open()
    fact = rows(w.env, "SELECT id FROM head_memory WHERE line = '관제결정'")[0]["id"]
    gate, used = Reached(), []

    def watched(owner, name):
        real = getattr(owner, name)
        setattr(owner, name, lambda *args, **kwargs: (used.append(name), real(*args, **kwargs))[1])

    for owner, name in ((w.jobs, "head_jobs"), (w.jobs, "head_start"), (w.jobs, "head_tell"), (w.jobs.ship, "ask"), (w.jobs.ship, "offers")):
        watched(owner, name)
    _, session = await start_secret(w, w.project, HEAD, Wait(gate), Complete(text=f"{SECRET}대답"))
    commands = [dict(action="dev_list"), dict(action="dev_start", title=f"{SECRET}개발", instruction=f"{SECRET}지시"),
                dict(action="dev_tell", instruction=f"{SECRET}지시"), dict(action="dev_tell", instruction=f"{SECRET}지시", topic_id=k.t.topic),
                dict(action="dev_ship", do="push", approval_id="apr_example"), {"action": "zone", "memory_id": fact, "in": False},
                dict(action="note", kind="decision", line=f"{SECRET}결정", dev=True)]
    await wait_for(lambda: gate.here)
    before = dump_database_text(w.env)
    assert [await w.do(tool, session, **command) for command in commands] == [{"ok": False, "error": SECRET_TOPIC}] * len(commands)
    assert used == [] and dump_database_text(w.env) == before
    gate.open()
    await w.env.idle()

    _, listed = await w.ask("개발은 어때?", action="dev_list")                # 같은 헤드의 일반 대화에서는 닿는다
    assert listed["ok"] and used == ["head_jobs", "offers"]
