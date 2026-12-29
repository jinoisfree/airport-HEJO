"""개발팀장이 자기 대화를 읽을 때(`material`의 talk) 다른 직원의 글을 가르는 것(계약 1.9.1절 **원문**).

팀장이 쓴 글과 직접 받은 글은 관리 여부와 관계없이 읽는다. 다른 직원의 글은 헤드 기억(`knowledge`)과 같은 판정으로, 목록·찾기·본문을
만들기 전에 뺀다. 실제 조립(`runtime._attach_local_studio`)·실제 채팅 서비스·실제 헤드 모듈을 잇고 팀장 도구의 진입점
(`runtime.dispatch_devroom`)으로 부른다. 모델(Hermes)과 개발 세션(Paseo)만 가짜다.
"""

from __future__ import annotations

import json
import re
import sqlite3

from fake_hermes import Complete
from harness import send
from head.test_acceptance_delegation import HEAD, rows
from hejo_app import runtime as rt_mod
from hejo_app.head.types import KIND_DECISION, MemorySource, zone_new
from hejo_app.studio.development.material import _number
from test_devroom_finish import LEAD, world

NOT_FOUND = {"ok": False, "error": "찾을 수 없습니다.", "code": "not_found"}
RESTART = {"ok": False, "error": "바뀌었으니 목록부터 다시 읽으세요.", "code": "restart"}
UNAVAILABLE = {"ok": False, "error": "지금은 읽지 못했습니다. 잠시 뒤 다시 하세요.", "code": "unavailable"}


class Talk:
    """헤드가 맡긴 공개 개발의 팀장 대화 하나. 일반 직원 mira·nova와 헤드도 구성원이다. 글마다 그 글에만 있는 표식을 넣는다."""

    def __init__(self, w):
        self.w, self.env, self.head = w, w.env, w.env.runtime.head
        self.ids: dict[str, str] = {}                  # {표식: 글 id}

    async def open(self):
        timeline = self.w.paseo.timeline
        self.w.paseo.timeline = lambda session, limit=200, *, full=False: timeline(session, limit)   # 전문 읽기도 받는다
        _, self.job, _ = await self.w.begin()
        self.topic = self.w.job(self.job)["topic_id"]
        project = rows(self.env, "SELECT project_id FROM topics WHERE id = ?", (self.topic,))[0]["project_id"]
        await self.env.ok(await self.env.post(f"/projects/{project}/members", {"profiles": ["mira", "nova", HEAD]}))
        return self

    async def say(self, asked, to, *answers):
        """사용자가 직원들에게 말하고 저마다 답한다. `asked`와 `answers`는 그 글의 표식이다."""
        for who, answer in zip(to, answers, strict=True):
            self.env.fake.script(who, Complete(text=f"{answer} 답입니다"))
        sent = await send(self.env, self.topic, f"{asked} 물어요", to)
        await self.env.idle()
        self.ids[asked] = sent["message"]["id"]
        for who, answer in zip(to, answers, strict=True):
            [row] = rows(self.env, "SELECT id FROM messages WHERE topic_id = ? AND author_profile = ? AND instr(text, ?) > 0",
                         (self.topic, who, answer))
            self.ids[answer] = row["id"]

    async def managed(self, who, on):
        await self.env.ok(await self.env.put(f"/head/scope/{who}", {"managed": on}))

    def protect(self, who):
        """그 직원이 이 대화에서 개인 자료를 읽었다는 표시(`RecallService`가 적는 것)를 DB에 직접 남긴다."""
        self.head.mem.protect_session(self.head.mem.session_for(self.topic, who))

    async def read(self, **args):
        """팀장이 material을 부른 답."""
        [row] = rows(self.env, "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (self.topic, LEAD))
        out = json.loads(await self.w.do(rt_mod.dispatch_devroom, LEAD, row["hermes_session_id"], {"op": "material", **args}))
        return out["result"] if out["ok"] else out

    async def listed(self):
        """목록에 나온 팀장 대화의 글: {번호: 이름}. 목록의 글도 준다."""
        page = await self.read()
        text = page["text"]
        while "next" in page:
            page = await self.read(next=page["next"])
            text += "\n" + page["text"]
        return {line.split(" | ")[0]: line.split(" | ")[1] for line in text.split("\n") if re.match(r"t[0-9a-f]{10} \| ", line)}, text

    def number(self, mark):
        """그 글의 번호. 만드는 식을 알아도 뺀 글은 열리지 않는다."""
        return _number("talk", self.topic, self.ids[mark])

    async def seen(self, mark):
        """그 표식의 글을 팀장이 (찾은 수, 목록에 있는가, 본문을 여는가)."""
        found = [(await self.read(find=mark, **kind))["total"] for kind in ({}, {"kind": "talk"})]
        assert found[0] == found[1]
        document = await self.read(document=self.number(mark))
        opened = document != NOT_FOUND
        assert mark in document["text"] if opened else True
        return found[0], self.number(mark) in (await self.listed())[0], opened


def talk(fn):
    """`Talk`를 열어 돌린다."""
    @world
    async def run(w):
        await fn(await Talk(w).open())
    run.__name__, run.__doc__ = fn.__name__, fn.__doc__
    return run


GIVEN, KEPT_OUT = (1, True, True), (0, False, False)


# -- 다른 직원의 글 ------------------------------------------------------------------------------------------------------
@talk
async def test_words_outside_the_scope_never_reach_the_lead(t):
    """관리를 끈 직원에게만 보낸 글과 그 답, 헤드가 개인 자료를 참고한 대화의 물음과 답. 검증자가 재현한 순서 그대로다."""
    await t.managed("mira", False)
    await t.say("공통 관리밖물음", ["mira"], "공통 관리밖대답")
    await t.say("공통 개인물음", [HEAD], "공통 개인대답")
    t.protect(HEAD)
    await t.say("공통 팀장물음", [LEAD], "공통 팀장대답")
    out = ("공통 관리밖물음", "공통 관리밖대답", "공통 개인물음", "공통 개인대답")
    assert {mark: await t.seen(mark) for mark in out} == dict.fromkeys(out, KEPT_OUT)
    assert {mark: await t.seen(mark) for mark in ("공통 팀장물음", "공통 팀장대답")} == dict.fromkeys(
        ("공통 팀장물음", "공통 팀장대답"), GIVEN)
    # 건수·순번·잘림 표시로도 새지 않는다
    assert (await t.read(find="공통", kind="talk"))["total"] == 2
    names, text = await t.listed()
    seqs = {r["seq"] for r in rows(t.env, "SELECT seq FROM messages WHERE id IN (?, ?, ?, ?)", tuple(t.ids[m] for m in out))}
    assert not [name for name in names.values() for seq in seqs if f"#{seq} " in name]
    assert "보지 못함" not in text and "cut" not in await t.read()
    # 사용자의 개발 화면은 그대로 모두 보인다
    shown = (await t.w.do(t.w.jobs.command, t.w.caller, dict(command="status", job_id=t.job)))["timeline"]
    assert {mark for mark in t.ids if any(mark in (item["text"] or "") for item in shown)} == set(t.ids)


@talk
async def test_the_leads_own_words_do_not_depend_on_management(t):
    """팀장의 헤드 관리를 꺼도, 대화가 보호돼 있어도 팀장이 쓴 글과 직접 받은 글(여럿에게 보낸 글 포함)은 읽는다."""
    await t.say("팀장물음", [LEAD], "팀장대답")
    await t.say("둘물음", ["mira", LEAD], "직원대답", "함께대답")
    await t.managed(LEAD, False)
    await t.managed("mira", False)
    t.protect(LEAD)
    own = ("팀장물음", "팀장대답", "둘물음", "함께대답")
    assert {mark: await t.seen(mark) for mark in own} == dict.fromkeys(own, GIVEN)
    assert await t.seen("직원대답") == KEPT_OUT
    [first] = [name for name in (await t.listed())[0].values() if "#1 " in name]        # 개발실이 보낸 첫 글(안내와 지시)
    assert "헤드의 지시" in first or "사용자" in first


@talk
async def test_words_of_managed_staff_stay_and_carry_their_name(t):
    """관리 중인 직원의 글은 전처럼 읽고, 그 답을 팀장의 것으로 적지 않는다."""
    await t.say("직원물음", ["mira"], "직원대답")
    await t.say("팀장물음", [LEAD], "팀장대답")
    assert {mark: await t.seen(mark) for mark in t.ids} == dict.fromkeys(t.ids, GIVEN)
    names = (await t.listed())[0]
    assert "직원 Mira" in names[t.number("직원대답")] and "팀장 대화" in names[t.number("직원대답")]
    assert names[t.number("직원대답")].split()[3] != "팀장" and names[t.number("팀장대답")].split()[3] == "팀장"
    assert "사용자" in names[t.number("직원물음")]


@talk
async def test_a_protected_talk_keeps_the_answers_of_other_managed_staff(t):
    """보호된 대화에서도 개인 자료를 읽지 않은 직원의 답은 남는다. 그 직원에게 보낸 사용자 글은 보호된 대화의 글이라 뺀다."""
    await t.say("개인물음", [HEAD], "개인대답")
    await t.say("직원물음", ["nova"], "직원대답")
    assert await t.seen("직원물음") == GIVEN
    t.protect(HEAD)
    assert {mark: await t.seen(mark) for mark in t.ids} == {
        "개인물음": KEPT_OUT, "개인대답": KEPT_OUT, "직원물음": KEPT_OUT, "직원대답": GIVEN}


@talk
async def test_a_search_does_not_go_on_after_words_were_taken_out(t):
    """이어 찾기의 값은 남긴 글로만 만든다. 그 사이 관리를 끄면 옛 값이 통하지 않고 건수에서도 빠진다."""
    await t.say("직원물음", ["mira"], "직원대답")
    await t.say("줄물음", [LEAD], "\n".join(f"줄마다 {n}" for n in range(60)))
    t.env.runtime.store.run("UPDATE messages SET text = '줄마다 밖' WHERE id = ?", (t.ids["직원대답"],))
    first = await t.read(find="줄마다", kind="talk")
    assert first["total"] == 61
    await t.managed("mira", False)
    assert await t.read(find="줄마다", kind="talk", next=first["next"]) == RESTART
    again = await t.read(find="줄마다", kind="talk")
    assert again["total"] == 60 and "밖" not in again["text"]
    rest = await t.read(find="줄마다", kind="talk", next=again["next"])
    assert "next" not in rest and len(rest["text"].split("\n")) == 10


# -- 판정하지 못할 때 ----------------------------------------------------------------------------------------------------
@talk
async def test_what_cannot_be_judged_is_not_given(t):
    """받는 직원이 적히지 않은 글은 누구에게 보냈는지 모르므로 뺀다. 판정을 읽지 못하면 대화를 읽지 못한 것이고, 판정하는 쪽이 없으면
    팀장 자신의 글만 남는다."""
    await t.say("직원물음", ["mira"], "직원대답")
    await t.say("팀장물음", [LEAD], "팀장대답")
    t.env.runtime.store.run("UPDATE messages SET recipients = NULL WHERE id = ?", (t.ids["직원물음"],))
    assert await t.seen("직원물음") == KEPT_OUT and await t.seen("직원대답") == GIVEN

    def down():
        raise sqlite3.OperationalError("down")

    mem, real = t.head.mem, t.head.mem.scope_rows
    mem.scope_rows = down
    try:
        assert await t.read(find="직원대답", kind="talk") == await t.read(document=t.number("팀장대답")) == UNAVAILABLE
    finally:
        mem.scope_rows = real
    t.w.jobs.reads.knowledge = None
    assert {mark: await t.seen(mark) for mark in t.ids} == {
        "직원물음": KEPT_OUT, "직원대답": KEPT_OUT, "팀장물음": GIVEN, "팀장대답": GIVEN}


# -- 헤드 기억과 같은 판정 ------------------------------------------------------------------------------------------------
async def agree(t, who, close):
    """그 직원에게 묻고 답을 받는다. 글마다 그 글만 출처로 가진 기억을 구역에 넣어 두고, `close` 앞뒤로 두 읽기가 같은지 본다."""
    await t.say("직원물음", [who], "직원대답")
    mem, scope, found = t.head.mem, t.head.scope, {}
    for mark in t.ids:
        seq = rows(t.env, "SELECT seq FROM messages WHERE id = ?", (t.ids[mark],))[0]["seq"]
        source = MemorySource(t.topic, seq, seq, (who,))
        item = mem.add(kind=KIND_DECISION, line=mark, body=mark, keywords=(), sources=(source,), topic_id=t.topic)
        mem.set_zone(item.id, zone_new("auto", item, (source,)))
        found[mark] = item.id

    async def given():
        """{표식: (기억이 구역 안인가, 팀장이 그 글을 여는가)}"""
        return {mark: (scope.dev_zone(mem.get(mid), mem.sources(mid), scope.links()) is None, (await t.seen(mark))[2])
                for mark, mid in found.items()}

    assert await given() == dict.fromkeys(found, (True, True))
    close(mem)
    assert await given() == dict.fromkeys(found, (False, False))


@talk
async def test_memory_and_talk_agree_on_management(t):
    """같은 글이 material에서 빠지면 그 글만 출처로 가진 기억도 knowledge에서 나오지 않는다. 소속을 거두지 않는 쓰기(옛 코드가 끈
    경우)로 읽을 때의 판정만 본다."""
    await agree(t, "mira", lambda mem: mem.set_scope("mira", False))


@talk
async def test_memory_and_talk_agree_on_private_material(t):
    await agree(t, HEAD, lambda mem: t.protect(HEAD))
