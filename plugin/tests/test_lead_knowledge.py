"""개발팀장이 헤드 기억의 「HEJO 개발」 구역을 읽는 실제로 이은 길(작업 lead-review, handoff.md 5-2절).

실제 조립(`runtime._attach_local_studio`)·실제 헤드 모듈·실제 채팅 서비스·실제 개발 작업 서비스를 잇고 팀장 도구의 진입점
(`runtime.dispatch_devroom`)으로 부른다. 모델(Hermes)과 개발 세션(Paseo)만 가짜다. 시험 이름의 `kN`이 5-2절의 K-N이고 정답은 그 표의
것이다. 판정·읽기·쓰는 길 하나하나의 시험은 `head/`와 `studio/`에 있다.
"""

from __future__ import annotations

import inspect
import json
import logging
import re
from dataclasses import replace
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, FakeHermes, Gate, Wait
from finance_agent_util import assign as assign_finance, finance_session
from harness import async_test, make_env, new_topic, send, wait_for
from head.test_acceptance_delegation import HEAD, ask_head, crash, reopen, rows, stage, tool, turns
from head.test_acceptance_head import SCRIBE, assign as assign_head, decision, digest, summary
from head.test_consolidate import merge, verdicts
from hejo_app import runtime as rt_mod
from hejo_app.constants import FORMAT_GUIDE_MARKER, HEAD_RESUMMARIZE_AFTER_REWRITES
from hejo_app.head.dev_knowledge import _digest, _source_ref
from hejo_app.head.types import (
    KIND_DECISION,
    KIND_RECORD,
    KIND_TOPIC_SUMMARY,
    KIND_USER_FACT,
    STATUS_REMOVED,
    STATUS_SUPERSEDED,
    STATUSES,
    MemorySource,
    zone_new,
    zone_renew,
    zone_tag,
)
from hejo_app.studio.development.lead import lead_guide
from hejo_app.studio.development.material import _number
from hejo_app.studio.devroom import NO_LEAD_JOB
from test_devroom_finish import CREATE, LEAD, Paseo, World, git

TITLE, TOOL_TITLE = "검수 정하기", "표 만드는 도구"
GONE = {"ok": False, "error": "찾을 수 없습니다.", "code": "not_found"}
RESTART = {"ok": False, "error": "목록이 바뀌었습니다. 처음부터 다시 읽으세요.", "code": "restart"}
OUTSIDE = ("M4", "M5", "M6", "M7", "M8", "M9", "M10", "M11", "M12", "M13")
# 관제실(T3)의 글. 낱말마다 그 글에만 있는 표식이다.
ROOM = {1: "개발실에 맡겨 줘, 삼십분하나로 하자", 3: "병원셋 예약해 줘", 4: "예약넷 했어요",
        5: "검수는 육십분다섯으로 하고, 그리고 병원다섯은 화요일다섯이야"}
ROOM_WORDS = ("삼십분하나", "병원셋", "예약넷", "육십분다섯", "병원다섯", "화요일다섯", "넘겼어요")
PRIVATE_WORD, DEV_WORD = "화요일다섯", "육십분다섯"   # #5의 개인 표식과 개발 낱말


class Fake(FakeHermes):
    """정리 담당의 답을 그 물음을 보고 정하는 가짜 Hermes. `tidy`는 연산 목록이나 답 전체를 준다."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.tidy = lambda prompt: []

    async def _run_turn(self, request):
        if request.session.profile == SCRIBE:
            answer = self.tidy(request.text)
            self.script(SCRIBE, Complete(text=answer if isinstance(answer, str) else json.dumps({"ops": answer}, ensure_ascii=False)))
        async for event in super()._run_turn(request):
            yield event


class Works(Paseo):
    """전문 읽기와 보관을 더한 개발 세션 대역."""

    def __init__(self, repo, now):
        super().__init__(repo, now)
        self.archived = []

    def timeline(self, session, limit=200, *, full=False):
        return super().timeline(session, limit)

    def archive(self, target):
        self.archived.append(target)

    def archived_of(self, targets):
        return {t: t in self.archived for t in targets}


class Room(World):
    """5-2절의 공통 자료(T1~T6, M1~M14)를 실제 서비스로 만든 것. 헤드 default, 팀장 atlas, 일반 직원 mira, 정리 담당 scribe."""

    def __init__(self, env, tmp_path, caplog):
        super().__init__(env, tmp_path)
        self.caplog = caplog
        self.paseo = Works(self.repo, lambda: env.clock.now())
        self.marks: dict[str, str] = {}   # {기억 id: 표식}
        self.names: dict[str, str] = {}   # {기억 id: 이름}
        self.outside: set[str] = set()    # 지금 나가면 안 되는 표식
        self.numbers: set[str] = set()    # 지금까지 있던 기억·주제·글의 번호
        self.opened: list = []

    # -- 조립 ----------------------------------------------------------------------------------------------------------
    async def open(self):
        self.project, self.head = await stage(self.env)
        await assign_head(self.env)
        self.attach()
        await self.do(self.jobs.command, self.caller, dict(command="lead_set", request_id="req_lead_1", profile=LEAD))
        return self

    def attach(self):
        super().attach()
        targets = self.jobs.targets()
        targets["tool"] = SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private", branch="main",
                                          paths=("tools",), checkout=str(self.repo))
        self.jobs.targets = lambda: targets
        self.mem, self.scope = self.env.runtime.head.mem, self.env.runtime.head.scope

    async def restart(self):
        """서버를 다시 켠다. DB와 대기하던 정리 작업은 그대로다."""
        await crash(self.env)
        self.env.runtime = reopen(self.env)
        self.opened.append(self.env.runtime)
        self.attach()

    # -- 대화 ----------------------------------------------------------------------------------------------------------
    async def say(self, topic, text, who, reply):
        self.env.fake.script(who, Complete(text=reply))
        message = (await send(self.env, topic, text, [who]))["message"]
        await self.env.idle()
        return message["id"]

    async def headed(self, text, *commands, head=None):
        """사용자가 헤드에게 말하고 헤드가 그 차례에 도구들을 부른다. (사용자 글 id, 결과들)."""
        message, session, gate = await ask_head(self.env, head or self.head, text)
        found = [await self.do(tool, session, **command) for command in commands]
        gate.open()
        await self.env.idle()
        return message["id"], found

    async def zone(self, mid, inside, text="그 결정은 어떻게 할까"):
        _, [out] = await self.headed(text, {"action": "zone", "memory_id": mid, "in": inside})
        return out

    def text_of(self, message_id):
        return rows(self.env, "SELECT * FROM messages WHERE id = ?", (message_id,))[0]

    def seqs(self, topic):
        return [r["seq"] for r in rows(self.env, "SELECT seq FROM messages WHERE topic_id = ? ORDER BY seq", (topic,))]

    def lead_row(self, topic, profile=LEAD):
        return rows(self.env, "SELECT * FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic, profile))[0]

    def of_topic(self, topic):
        return rows(self.env, "SELECT * FROM studio_jobs WHERE topic_id = ?", (topic,))[0]

    def decisions(self, topic=None):
        return json.loads(self.of_topic(topic or self.t1)["decisions"])

    def notices(self, head=None):
        """헤드 대화에 든, 전달 없는 "건넨 항목" 안내 글."""
        return [r["text"] for r in rows(self.env, """SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'agent'
            AND delivery_id IS NULL AND instr(text, '건넨 항목') > 0""", (head or self.head,))]

    # -- 팀장의 도구 -----------------------------------------------------------------------------------------------------
    async def call(self, op, *, topic=None, session=None, profile=LEAD, **args) -> str:
        """팀장 도구를 진입점으로 부른 그대로의 답. 공통 실패 조건을 여기서 본다."""
        session = session or self.lead_row(topic or self.t1)["hermes_session_id"]
        raw = await self.do(rt_mod.dispatch_devroom, profile, session, {"op": op, **args})
        self.clean(raw)
        return raw

    async def know(self, do, **args):
        out = json.loads(await self.call("knowledge", do=do, **args))
        return out["result"] if out["ok"] else out

    async def material(self, **args):
        out = json.loads(await self.call("material", **args))
        return out["result"] if out["ok"] else out

    async def pages(self, do, **args):
        found = [await self.know(do, **args)]
        while "next" in found[-1]:
            found.append(await self.know(do, **args, next=found[-1]["next"]))
        assert len({page["total"] for page in found}) == 1 and sum(len(page["rows"]) for page in found) == found[0]["total"]
        return [row for page in found for row in page["rows"]]

    def named(self, listed) -> dict[str, dict]:
        """답의 항목들을 기억의 이름으로(줄 끝의 표식으로 안다)."""
        of = {mark: self.names[mid] for mid, mark in self.marks.items()}
        found = {of[row["line"].split()[-1]]: row for row in listed}
        assert len(found) == len(listed)
        return found

    def clean(self, *texts):
        """나가면 안 되는 표식·관제실의 낱말·번호가 없다."""
        self.numbers.update(i.id for i in self.mem.items(statuses=STATUSES))
        for table in ("topics", "messages", "topic_sessions"):
            self.numbers.update(r["id"] for r in rows(self.env, f"SELECT id FROM {table}"))
        for text in texts:
            assert not [word for word in ROOM_WORDS if word in text], text
            assert not [mark for mark in self.outside if mark in text], text
            assert not [number for number in self.numbers if number in text], text

    def logs(self):
        """로그에도 없다. 번호는 기억의 것만 본다(주제·전달의 번호는 전부터 서버 로그에 적는다)."""
        found = "\n".join(r.getMessage() + (r.exc_text or "") for when in ("setup", "call") for r in self.caplog.get_records(when))
        assert not [word for word in (*ROOM_WORDS, *self.outside, *self.marks) if word in found]

    # -- 기억 ----------------------------------------------------------------------------------------------------------
    def src(self, topic, first, last):
        found = self.mem.messages(topic, after_seq=first - 1, upto_seq=last)
        assert [m.seq for m in found] == list(range(first, last + 1))
        return MemorySource(topic, first, last, self.scope.source_profiles(found))

    def mark(self, name, inside=True):
        mark = f"mark{len(self.marks) + len(self.outside):03d}z{name.lower()}"
        if not inside:
            self.outside.add(mark)
        return mark

    def known(self, name, mid, mark):
        self.names[mid], self.marks[mid] = name, mark
        return mid

    def add(self, name, line, *sources, route=None, kind=KIND_DECISION, **fields):
        mark = self.mark(name, inside=route is not None)
        item = self.mem.add(kind=kind, line=f"{line} {mark}", body=f"검수 {line} {mark}", keywords=("검수", mark), sources=sources, **fields)
        if route:
            self.mem.set_zone(item.id, zone_new(route, item, sources))
        return self.known(name, item.id, mark)

    def note(self, name, line):
        """헤드가 note로 적을 결정과 그 표식."""
        mark = self.mark(name)
        return mark, dict(action="note", kind="decision", line=f"{line} {mark}", body=f"검수 {line} {mark}", topic_id=self.head, dev=True)

    def write(self, mid, **fields):
        """쓰는 길이 구역 안의 항목을 고쳐 쓰는 저장 호출: 저장하고 지문만 새로 적는다."""
        item = self.mem.update(mid, **fields)
        self.mem.set_zone(mid, zone_renew(item, self.mem.sources(mid)))

    def whys(self):
        links = self.scope.links()
        return {self.names[i.id]: self.scope.dev_zone(i, self.mem.sources(i.id), links) for i in self.mem.items(statuses=STATUSES)
                if i.id in self.names}

    async def common(self):
        env, script = self.env, self.env.fake.script
        # 개발 가(T1)와 관제실(T3) #1·#2
        mark3, note3 = self.note("M3", "관제실에서 정한 것")
        script(LEAD, Complete(text="검수 시간을 볼게요"))
        _, (started, noted) = await self.headed(
            ROOM[1], dict(action="dev_start", title=TITLE, instruction="검수 시간을 정해 주세요", start=False), note3)
        assert started["ok"] and noted["rows"][0]["dev"] is True, (started, noted)
        self.m = {"M3": self.known("M3", noted["rows"][0]["memory_id"], mark3)}
        self.t1, self.t3 = self.pair()["topic_id"], self.head
        await self.do(self.jobs.lead_order, self.pair()["job_id"], title=TITLE, target="public", brief="검수 시간 요청서")
        await self.say(self.t1, "검수는 얼마나 걸려?", LEAD, "기본은 이렇습니다")
        await self.say(self.t1, "아침에 하자", LEAD, "그렇게 하겠습니다")
        # 관제실 #3~#5
        await self.say(self.t3, ROOM[3], HEAD, ROOM[4])
        mark14, note14 = self.note("M14", "총 시간")
        script(LEAD, Complete(text="총 시간을 고쳤습니다"))
        five, (told, noted) = await self.headed(ROOM[5], dict(action="dev_tell", instruction="검수의 총 시간을 늘려 주세요"), note14)
        assert told["ok"] and noted["rows"][0]["dev"] is True, (told, noted)
        self.m["M14"] = self.known("M14", noted["rows"][0]["memory_id"], mark14)
        self.five = self.text_of(five)
        assert self.five["seq"] == 5 and [self.text_of(i)["seq"] for i in self.decisions()["links"]] == [1, 5]
        # 도구 개발 나(T2)
        script(LEAD, Complete(text="도구를 볼게요"))
        made = await self.do(self.jobs.command, self.caller, dict(CREATE, request_id="req_tool", developer=LEAD, beneficiary="mira",
                                                                target="tool", title=TOOL_TITLE))
        await env.idle()
        self.t2 = made["job"]["topic_id"]
        await self.do(self.jobs.lead_order, made["job"]["job_id"], title=TOOL_TITLE, target="tool", brief="도구 요청서")
        # 금융(T4), 다른 프로젝트(T5), 개인 자료(T6)
        env.fake.toolset_configured["hejo_finance"] = True
        await assign_finance(env, "mira")
        self.t4, _ = await finance_session(env, "mira")
        _, self.t5 = await new_topic(env, members=("mira",), title="다른 앱", name="다른 프로젝트")
        _, self.t6 = await new_topic(env, members=("mira",), title="개인 자료", name="또 다른 프로젝트")
        for topic in (self.t5, self.t6):
            await self.say(topic, "색을 정하자", "mira", "정했습니다")
        self.mem.protect_session(self.mem.session_for(self.t6, "mira"))

        add, src, t1 = self.add, self.src, self.t1
        self.m.update({
            "M1": add("M1", "최대 30분", src(t1, 1, 2), route="auto", topic_id=t1),
            "M2": add("M2", "기본 30분, 총 60분", src(t1, 3, 4), route="auto", topic_id=t1),
            "M4": add("M4", "관제실 요약", src(self.t3, 1, 4), kind=KIND_TOPIC_SUMMARY, topic_id=self.t3),
            "M5": add("M5", "검수와 병원", src(self.t3, 5, 5), kind=KIND_RECORD, topic_id=self.t3),
            "M6": add("M6", "적금", src(self.t4, 1, 2), sensitive=True, topic_id=self.t4),
            "M7": add("M7", "아침형", src(t1, 1, 1), src(t1, 5, 5), kind=KIND_USER_FACT),
            "M8": add("M8", "다른 앱의 색", src(self.t5, 1, 2), topic_id=self.t5),
            "M9": add("M9", "도구의 이름", src(self.t2, 1, 2), topic_id=self.t2),
            "M10": add("M10", "개인 자료의 답", src(self.t6, 1, 2), topic_id=self.t6),
            "M11": add("M11", "출처 없음", kind=KIND_RECORD),
            "M12": add("M12", "지운 것", src(t1, 1, 2), topic_id=t1),
            "M13": add("M13", "합친 것", src(t1, 1, 2), src(self.t5, 1, 2)),
        })
        self.mem.update(self.m["M1"], status=STATUS_SUPERSEDED, superseded_by=self.m["M2"])
        self.mem.update(self.m["M12"], status=STATUS_REMOVED, user_confirmed=True)
        assert self.whys() == {
            "M1": None, "M2": None, "M3": None, "M4": "mixed", "M5": "head_only", "M6": "finance", "M7": "user_fact",
            "M8": "not_linked", "M9": "other_target", "M10": "private", "M11": "no_source", "M12": "removed", "M13": "mixed", "M14": None}
        return self

    def big(self):
        """K-5의 P1~P45(구역 안)와 Q1~Q45(구역 밖). 나중에 적은 것이라 목차의 앞에 온다."""
        self.pass_time()
        for n in range(1, 46):
            self.add(f"P{n}", f"P{n}", self.src(self.t1, 1, 2), route="auto", topic_id=self.t1)
            self.add(f"Q{n}", f"Q{n}", self.src(self.t5, 1, 2), topic_id=self.t5)

    async def managed(self, on):
        await self.env.ok(await self.env.put(f"/head/scope/{LEAD}", {"managed": on}))

    async def another(self, title="다른 개발"):
        """다른 관제실 주제에서 맡긴 새 개발. (관제실 주제, 팀장 대화 주제)."""
        head = (await self.env.ok(await self.env.post(f"/projects/{self.project}/topics", {"title": title}), 201))["id"]
        self.env.fake.script(LEAD, Complete(text="새 개발을 볼게요"))
        _, [out] = await self.headed("이것도 맡겨 줘", dict(action="dev_start", title=title, instruction="해 주세요", start=False), head=head)
        assert out["ok"], out
        return head, out["rows"][0]["topic_id"]


def room(fn):
    """공통 자료를 새로 만들어 돌리고, 끝에 로그에도 나가면 안 되는 것이 없음을 본다."""
    @async_test
    async def run(hermes_home, tmp_path, caplog, **kwargs):
        caplog.set_level(logging.DEBUG)
        async with make_env(hermes_home, fake=Fake.with_team()) as env:
            w = await Room(env, tmp_path, caplog).open()
            try:
                await fn(await w.common(), **kwargs)
                w.logs()
            finally:
                for runtime in w.opened:
                    await runtime.shutdown()
    run.__name__, run.__doc__ = fn.__name__, fn.__doc__
    fixtures = [p for name, p in inspect.signature(run).parameters.items() if name != "kwargs"]
    run.__signature__ = inspect.Signature(fixtures + list(inspect.signature(fn).parameters.values())[1:])  # 매개변수 시험의 인자
    return run


# -- K-3 ---------------------------------------------------------------------------------------------------------------
@room
async def test_k3_numbers_outside_and_made_up_are_all_the_same(w):
    here = w.named(await w.pages("search", query="검수", old=True))
    assert set(here) == {"M1", "M2", "M3", "M14"}
    assert set(w.named(await w.pages("index"))) == {"M2", "M3", "M14"}
    tag = zone_tag(w.mem.get(w.m["M2"]).zone)
    refs = ["k_0000000000000000", here["M2"]["ref"][:-1], here["M2"]["ref"] + "0", *w.m.values()]
    marks = ["s_0000000000000000", here["M2"]["ref"], *w.m.values()]
    for name in OUTSIDE:
        mid = w.m[name]
        made = [f"k_{_digest('ref', mid, tag)}", f"k_{_digest('ref', mid, '')}"]
        refs += [*made, f"{mid}:{tag}", f"k_{mid}"]
        marks += [_source_ref(ref, source) for ref in made for source in w.mem.sources(mid)]
    answers = {await w.call("knowledge", do="read", ref=ref) for ref in refs}
    answers |= {await w.call("knowledge", do="source", source=mark) for mark in marks}
    answers |= {await w.call("knowledge", do="read", ref=here["M2"]["ref"], **{"from": at}) for at in (-1, 10 ** 9, "끝", "1.5")}
    assert [json.loads(a) for a in answers] == [GONE]                      # 글자까지 같은 답 하나다

    _, other = await w.another()                                           # 다른 HEJO 개발의 팀장은 같은 구역을 읽는다
    assert w.named(await w.pages("search", query="검수", old=True, topic=other)) == here
    assert await w.call("knowledge", do="read", ref=w.m["M5"], topic=other) in answers
    denied = json.loads(await w.call("knowledge", do="index", topic=w.t2))  # 도구 개발의 팀장
    assert denied["ok"] is False and denied["error"] == "이 대화에서는 이 일을 할 수 없습니다."
    for profile, session in ((HEAD, turns(w.env, HEAD)[-1]["session"]), ("mira", w.lead_row(w.t5, "mira")["hermes_session_id"]),
                             (LEAD, "없는세션")):
        out = json.loads(await w.call("knowledge", do="index", profile=profile, session=session))
        assert out == {"ok": False, "error": NO_LEAD_JOB}


# -- K-5 ---------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("way", ["restarted", "settled"])  # 가, 나
@room
async def test_k5_management_off_and_on_again(w, way):
    """관리를 끈 뒤에는 정리가 끝났든 아니든, 다시 켰든 서버를 다시 켰든 받아 둔 것이 되살아나지 않는다."""
    w.big()
    first = await w.know("index")
    assert (first["total"], len(first["rows"])) == (48, 20)
    here = w.named(await w.pages("search", query="검수"))
    kept = {name: here.pop(name) for name in ("M3", "M14")}
    held = {row["ref"]: row for row in (*first["rows"], *here.values())}
    assert len(held) == 46 and not {row["ref"] for row in kept.values()} & set(held)
    marks = {source["source"] for row in held.values() for source in row["sources"]}
    before = {name: (await w.know("read", ref=row["ref"]), await w.know("source", source=row["sources"][0]["source"]))
              for name, row in kept.items()}
    assert all(out["withheld"] is True for _, out in before.values())
    fresh = set()                                                          # 다시 만들어져 구역에 든 항목의 이름

    async def look():
        answers = {await w.call("knowledge", do="read", ref=ref) for ref in held}
        answers |= {await w.call("knowledge", do="source", source=mark) for mark in marks}
        assert [json.loads(a) for a in answers] == [GONE]
        old, made_up = [await w.call("knowledge", do="index", next=at) for at in (first["next"], "20.0000000000000000")]
        assert old == made_up and json.loads(old) == RESTART
        for name, row in kept.items():
            assert (await w.know("read", ref=row["ref"]), await w.know("source", source=row["sources"][0]["source"])) == before[name]
        now = w.named(await w.pages("index"))
        assert set(now) == {"M3", "M14"} | fresh
        assert not {row["ref"] for row in now.values()} & set(held)

    made = {}

    def tidy(prompt):
        """주제마다 결정 둘을 낸다. 하나는 표시가 있고 하나는 없다. 정리 시간의 물음에는 모든 항목이 개발 이야기라고 답한다."""
        titles = re.findall(r"^\[주제\] \S+ (.*)$", prompt, re.M)
        if not titles:
            return [{"op": "dev", "ids": [i.id for i in w.mem.items(statuses=STATUSES)]}]
        ops = []
        for dev in (True, False):
            mark = made.setdefault((titles[0], dev), w.mark(f"R{len(made)}", inside=titles[0] == TITLE and dev))
            ops.append(dict(decision(f"다시 만든 결정 {mark}", "검수 다시"), dev=dev))
        return ops

    def learn():
        for item in w.mem.items(statuses=STATUSES):
            if item.id not in w.names and item.kind == KIND_DECISION:
                [key] = [key for key, mark in made.items() if item.line.endswith(mark)]
                w.known("다시" if key == (TITLE, True) else "표시 없음" if key[0] == TITLE else f"밖 {key}", item.id, made[key])

    async def settle():
        assert await digest(w.env) > 0
        learn()

    w.env.fake.tidy = tidy
    await w.managed(False)
    await look()                                                           # 가 ①, 나 ①
    if way == "restarted":
        await w.managed(True)
        await look()                                                       # 가 ②: 정리보다 먼저 다시 켰다
        await w.restart()
        assert {r["kind"] for r in rows(w.env, "SELECT kind FROM head_jobs WHERE state = 'queued'")} >= {"purge", "rebuild"}
        await look()                                                       # 가 ③
    else:
        await settle()
        assert all(w.mem.get(w.m[name]) is None for name in ("M1", "M2")) and made and TITLE not in {t for t, _ in made}
        await look()                                                       # 나 ②
        await w.managed(True)
        await look()                                                       # 나 ③
    await settle()
    fresh.add("다시")
    assert w.whys()["표시 없음"] == "not_marked" and (TOOL_TITLE, True) in made
    await look()                                                           # 가 ④, 나 ④
    if way == "restarted":
        [plain] = [mark for key, mark in made.items() if key == (TITLE, False)]
        w.outside.discard(plain)                                           # 정리 시간이 표시를 새로 붙이면 두 조건이 맞는다
        await w.env.runtime.head.consolidator.run()
        fresh.add("표시 없음")
        await look()                                                       # 가 ⑤


@room
async def test_k5_a_lost_source_message_closes_only_its_item(w):
    """다: M14의 출처 글을 지우면 M14만 나가지 않는다."""
    here = w.named(await w.pages("index"))
    three = await w.know("read", ref=here["M3"]["ref"])
    w.env.runtime.store.run("DELETE FROM messages WHERE id = ?", (w.five["id"],))
    assert await w.know("read", ref=here["M14"]["ref"]) == GONE
    assert await w.know("source", source=here["M14"]["sources"][0]["source"]) == GONE
    assert await w.know("read", ref=here["M3"]["ref"]) == three
    assert set(w.named(await w.pages("index"))) == {"M2", "M3"}


# -- 관리 밖의 글과 가려진 값 --------------------------------------------------------------------------------------------
@room
async def test_an_answer_outside_management_never_reaches_the_lead(w):
    """팀장 대화에서 관리를 끈 직원도 답했다. 새로 정리한 결정은 그 물음과 답을 뺀 출처로 구역에 들고, 전에 한 범위로 저장된 결정은
    나가지 않는다. 그것을 이미 건네받은 팀장은 다음 글부터 새 세션이다."""
    await w.env.ok(await w.env.post(f"/projects/{w.mem.topic(w.t1).project_id}/members", {"profiles": ["mira"]}))
    await w.env.ok(await w.env.put("/head/scope/mira", {"managed": False}))
    await w.say(w.t1, "하나 더 묻자", LEAD, "말씀하세요")
    aside = [w.text_of(await w.say(w.t1, "너에게만 묻자", "mira", "독립일곱 의견"))["seq"]]
    aside.append(aside[0] + 1)
    await w.say(w.t1, "그럼 정하자", LEAD, "정했습니다")
    last = w.seqs(w.t1)[-1]
    mark = w.mark("NEW")
    w.env.fake.tidy = lambda prompt: [dict(decision(f"새 결정 {mark}", "검수"), dev=True)] if TITLE in prompt else []
    assert await digest(w.env) > 0
    [new] = [i.id for i in w.mem.items(topic_id=w.t1) if i.line.endswith(mark)]
    w.known("NEW", new, mark)
    row = w.named(await w.pages("index"))["NEW"]
    assert [(s.seq_from, s.seq_to) for s in w.mem.sources(new)] == [(1, aside[0] - 1), (aside[1] + 1, last)]
    texts = [(await w.know("source", source=s["source"]))["text"] for s in row["sources"]]
    assert "말씀하세요" in texts[0] and "정했습니다" in texts[1]
    assert not [word for word in ("너에게만", "독립일곱") if word in "".join(texts)]

    source = MemorySource(w.t1, aside[0] - 1, last, (LEAD,))
    old = w.add("OLD", "전에 저장된 결정", source, route="auto", topic_id=w.t1)
    w.outside.add(w.marks[old])
    ref = f"k_{_digest('ref', old, zone_tag(w.mem.get(old).zone))}"
    assert w.whys()["OLD"] == "unmanaged"
    assert await w.know("read", ref=ref) == await w.know("source", source=_source_ref(ref, source)) == GONE
    reads, session = w.jobs.reads, w.lead_row(w.t1)["hermes_session_id"]
    reads._write(reads._job("j.topic_id=?", w.t1), lambda d: {"given": {"refs": [ref], "ranges": [[w.t1, source.seq_from, last]]}})
    await w.say(w.t1, "다음은 뭐야?", LEAD, "다음은 시험입니다")
    assert w.lead_row(w.t1)["hermes_session_id"] != session and not w.decisions()["given"]


@room
async def test_a_covered_value_is_not_found_by_the_lead(w):
    """실제 가림으로 이은 길에서도 가려진 값은 건수에 나오지 않는다."""
    mid, account = w.add("P", "자리를 정함", w.src(w.t1, 1, 2), route="auto", topic_id=w.t1), "gildong"
    w.write(mid, body=f"자리는 /Users/{account}/work 이고 검수에 쓴다", keywords=("검수", account))
    row = w.named(await w.pages("search", query="자리"))["P"]
    read = await w.know("read", ref=row["ref"])
    assert read["masked"] == 1 and account not in read["text"]
    for query in (account, "Users", "work"):
        assert await w.know("search", query=query, old=True) == {"total": 0, "rows": [], "masked": 0}, query


# -- 주제를 영구 삭제한 뒤 -----------------------------------------------------------------------------------------------
@room
async def test_a_mixed_item_is_taken_out_when_one_of_its_topics_is_deleted(w):
    """M13의 한쪽 주제(T5)를 지우면 출처는 팀장 대화만 남지만 본문에는 지운 주제의 내용이 있다. 자동으로는 들어가지 않는다."""
    mid = w.m["M13"]
    before, others = w.mem.get(mid), w.whys()

    def judged(**by):
        return w.scope.dev_zone(w.mem.get(mid), w.mem.sources(mid), w.scope.links(), **by)

    await w.env.ok(await w.env.post(f"/topics/{w.t5}/archive"))             # 보관은 삭제가 아니다
    assert w.mem.get(mid) == before and w.whys() == others
    await w.env.ok(await w.env.delete(f"/topics/{w.t5}"))
    assert [s.topic_id for s in w.mem.sources(mid)] == [w.t1]
    assert (w.mem.get(mid).zone, judged(by="auto", marked=True)) == ("out", "taken_out")
    assert w.mem.get(mid) == replace(before, zone="out")                    # 버전과 고친 시각은 그대로다
    del others["M8"]                                                       # T5의 기억은 주제와 함께 지워졌다
    assert w.whys() == {**others, "M13": "taken_out"}

    # 정리 시간의 모델이 모든 항목이 개발 이야기라고 해도 들어가지 않는다
    w.env.fake.tidy = lambda prompt: [{"op": "dev", "ids": [i.id for i in w.mem.items(statuses=STATUSES)]}]
    await w.env.runtime.head.consolidator.run()
    assert w.whys() == {**others, "M13": "taken_out"}
    assert set(w.named(await w.pages("index"))) == {"M2", "M3", "M14"}
    assert set(w.named(await w.pages("search", query="검수", old=True))) == {"M1", "M2", "M3", "M14"}
    assert (await w.know("search", query=w.marks[mid], old=True))["total"] == 0

    # 헤드는 다시 넣을 수 있다
    out = await w.zone(mid, True)
    assert out["ok"] and out["rows"] == [{"memory_id": mid, "zone": "in"}] and judged() is None, out
    w.outside.discard(w.marks[mid])
    assert set(w.named(await w.pages("index"))) == {"M2", "M3", "M13", "M14"}


@room
async def test_a_shared_decision_leaves_the_zone_when_one_development_is_deleted(w):
    """두 개발의 팀장 대화에 걸쳐 구역 안이던 결정도, 한 개발의 대화를 지우면 빠진다(개발실 작업과 함께 지우는 길)."""
    _, other = await w.another()
    mid = w.add("N1", "두 개발의 결정", w.src(w.t1, 3, 4), w.src(other, 1, 2), route="auto")
    assert w.whys()["N1"] is None and set(w.named(await w.pages("index"))) == {"M2", "M3", "M14", "N1"}
    await w.env.ok(await w.env.delete(f"/topics/{other}"))
    assert rows(w.env, "SELECT * FROM studio_jobs WHERE topic_id = ?", (other,)) == []
    w.outside.add(w.marks[mid])
    assert (w.mem.get(mid).zone, w.whys()["N1"]) == ("out", "taken_out")
    assert set(w.named(await w.pages("index"))) == {"M2", "M3", "M14"}


@room
async def test_deleting_a_project_takes_out_only_items_with_a_source_left(w):
    """프로젝트 밖 주제의 출처가 남는 기억만 뺀다. 그 프로젝트의 주제끼리 걸친 기억은 출처가 하나도 남지 않는다."""
    project = w.mem.topic(w.t5).project_id
    second = (await w.env.ok(await w.env.post(f"/projects/{project}/topics", {"title": "다른 앱의 글꼴"}), 201))["id"]
    await w.say(second, "글꼴을 정하자", "mira", "정했습니다")
    w.add("N1", "다른 앱의 색과 글꼴", w.src(w.t5, 1, 2), w.src(second, 1, 2))
    w.add("N2", "세 대화의 것", w.src(w.t1, 3, 4), w.src(w.t5, 1, 2), w.src(second, 1, 2))
    before = {w.names[i.id]: i for i in w.mem.items(statuses=STATUSES) if i.id in w.names}
    whys = w.whys()
    assert (whys["M13"], whys["N1"], whys["N2"]) == ("mixed", "not_linked", "mixed")

    await w.env.ok(await w.env.delete(f"/projects/{project}"))
    del before["M8"], whys["M8"]
    now = {w.names[i.id]: i for i in w.mem.items(statuses=STATUSES) if i.id in w.names}
    assert {name for name, item in now.items() if item.zone == "out"} == {"M13", "N2"}
    assert now == {**before, **{name: replace(before[name], zone="out") for name in ("M13", "N2")}}
    assert w.whys() == {**whys, "M13": "taken_out", "N2": "taken_out", "N1": "no_source"}
    assert set(w.named(await w.pages("search", query="검수", old=True))) == {"M1", "M2", "M3", "M14"}


# -- K-8 ---------------------------------------------------------------------------------------------------------------
def lead_opens(w, topic=None):
    """그 팀장 대화가 연 Hermes 세션들의 열쇠."""
    session = w.lead_row(topic or w.t1)["id"]
    return [c["idempotency_key"] for c in w.env.fake.calls_of("open_session")
            if c["profile"] == LEAD and c["idempotency_key"].split(":")[0] == session]


@pytest.mark.parametrize("case", ["out", "compacted", "again"])
@room
async def test_k8_a_withdrawn_item_moves_the_lead_to_a_new_session(w, case):
    """팀장이 읽은 뒤 ① 헤드가 뺌 ② 압축 알림이 먼저 오고 뺌 ③ 뺐다가 곧바로 다시 넣음. 다음 글은 새 Hermes 세션으로 간다."""
    row, old = w.named(await w.pages("search", query="기본"))["M2"], w.lead_row(w.t1)
    text = (await w.know("read", ref=row["ref"]))["text"]
    assert w.marks[w.m["M2"]] in text and w.decisions()["given"]["refs"] == [row["ref"]] and w.decisions()["read"]
    if case == "compacted":
        rt_mod.current_learning().on_compaction(LEAD, old["hermes_session_id"])
        assert set(w.decisions()["read"]) <= {"reached", "turn", "target", "commit"}
        assert w.decisions()["given"]["refs"] == [row["ref"]]              # 압축 요약에 남을 수 있어 비우지 않는다
    assert (await w.zone(w.m["M2"], False))["ok"]
    if case == "again":
        assert (await w.zone(w.m["M2"], True))["ok"]
    assert (await w.know("read", ref=row["ref"])) == GONE                  # 돌고 있는 세션의 그 뒤 호출은 판정이 거절한다
    assert lead_opens(w) == [old["id"]] and w.notices() == []

    asked = len(turns(w.env, HEAD))
    before = [r["text"] for r in rows(w.env, "SELECT text FROM messages WHERE topic_id = ? ORDER BY seq", (w.t1,))]
    await w.say(w.t1, "다음은 뭐야?", LEAD, "다음은 시험입니다")
    now = w.lead_row(w.t1)
    assert lead_opens(w) == [old["id"], f"{old['id']}:1"] and now["id"] == old["id"]
    assert [key for c in w.env.fake.calls_of("open_session") if ":" in (key := c["idempotency_key"])] == [f"{old['id']}:1"]  # 다른 세션은 그대로
    assert now["hermes_session_id"] != old["hermes_session_id"]
    assert not w.decisions()["given"] and set(w.decisions()["read"]) <= {"reached"}
    await w.say(w.t1, "그다음은?", LEAD, "그다음은 푸시입니다")             # 같은 새 세션이고 첫 안내는 한 번뿐이다
    first, second = [t for t in turns(w.env, LEAD) if t["session"] == now["hermes_session_id"]]
    assert turns(w.env, LEAD)[-2:] == [first, second] and lead_opens(w)[2:] == []
    assert first["text"].endswith("다음은 뭐야?")
    for guide in (lead_guide(), FORMAT_GUIDE_MARKER):                      # 팀장 안내문과, 새 세션이면 늘 붙는 안내
        assert first["context_block"].count(guide) == 1 and guide not in (second["context_block"] or "")
    for turn in (first, second):
        assert w.marks[w.m["M2"]] not in turn["text"] + (turn["context_block"] or "") and row["ref"] not in str(turn)
    # 화면의 글은 그대로이고, 헤드에게는 차례 없이 안내 글 하나만 간다
    after = [r["text"] for r in rows(w.env, "SELECT text FROM messages WHERE topic_id = ? ORDER BY seq", (w.t1,))]
    assert after[:len(before)] == before
    [notice] = w.notices()
    w.clean(notice)
    assert "1개" in notice and TITLE in notice and w.marks[w.m["M2"]] not in notice and row["ref"] not in notice
    assert len(turns(w.env, HEAD)) == asked


@room
async def test_k8_replacing_and_rewriting_keep_the_session(w):
    """M1을 M2가 대체한 것, 새 결정이 M2를 대체한 것, 구역 안에서 고쳐 쓴 것으로는 세션이 바뀌지 않는다."""
    here = w.named(await w.pages("search", query="검수", old=True))
    for row in here.values():
        await w.know("read", ref=row["ref"])
    given, session = w.decisions()["given"], w.lead_row(w.t1)
    assert set(given["refs"]) == {row["ref"] for row in here.values()}

    async def same():
        await w.say(w.t1, "다음은 뭐야?", LEAD, "다음은 시험입니다")
        assert w.lead_row(w.t1)["hermes_session_id"] == session["hermes_session_id"] == turns(w.env, LEAD)[-1]["session"]
        assert lead_opens(w) == [session["id"]] and w.notices() == [] and w.decisions()["given"] == given

    await same()
    w.write(w.m["M2"], body="검수 고쳐 쓴 본문")
    assert (await w.know("read", ref=here["M2"]["ref"]))["text"] == "검수 고쳐 쓴 본문"
    await same()
    mark = w.mark("M2b")
    w.env.fake.tidy = lambda prompt: [dict(decision(f"기본 20분 {mark}", "검수", replaces=w.m["M2"]), dev=True)] if TITLE in prompt else []
    await digest(w.env)
    assert w.mem.get(w.m["M2"]).status == STATUS_SUPERSEDED and w.whys()["M2"] is None
    await same()


@room
async def test_a_new_session_that_could_not_be_told_is_made_again(w):
    """세션을 비운 뒤 비움을 적기 전에 끊기면 옛 세션으로 가지 않고, 다음 글이 세션을 한 번 더 바꾼다. 안내는 한 번뿐이다."""
    row = w.named(await w.pages("search", query="기본"))["M2"]
    await w.zone(w.m["M2"], False)
    old, write, reads = w.lead_row(w.t1), w.jobs.reads._write, w.jobs.reads
    reads._write = lambda *a: (_ for _ in ()).throw(RuntimeError("끊김"))
    await send(w.env, w.t1, "이 글은 닿지 않는다", [LEAD])
    await w.env.idle()
    reads._write = write
    assert not [t for t in turns(w.env, LEAD) if "이 글은 닿지 않는다" in t["text"]]
    assert w.decisions()["given"]["refs"] == [row["ref"]] and w.lead_row(w.t1)["hermes_session_id"] is None
    await w.say(w.t1, "다시 묻는다", LEAD, "답합니다")
    assert lead_opens(w) == [old["id"], f"{old['id']}:2"] and len(w.notices()) == 1
    assert lead_guide() in turns(w.env, LEAD)[-1]["context_block"] and not w.decisions()["given"]


@room
async def test_a_lead_that_cannot_be_checked_gets_a_new_session(w):
    """거둔 것이 있는지 확인하지 못하면 거둔 것으로 본다. 짝이 없는 개발이면 헤드에게 알리지 않는다."""
    await w.pages("search", query="기본")
    w.env.runtime.store.run("UPDATE studio_jobs SET head_topic_id = NULL WHERE topic_id = ?", (w.t1,))
    old = w.lead_row(w.t1)
    revoked, w.jobs.reads.knowledge.revoked = w.jobs.reads.knowledge.revoked, lambda given: 1 / 0
    await w.say(w.t1, "다음은 뭐야?", LEAD, "다음은 시험입니다")
    w.jobs.reads.knowledge.revoked = revoked
    assert lead_opens(w) == [old["id"], f"{old['id']}:1"] and w.notices() == []


@room
async def test_a_message_steered_into_a_running_answer_waits_for_the_new_session(w):
    """답하는 중에 끼워 넣는 글도 거둔 것이 남은 세션에는 넣지 않는다. 앞 답이 끝난 뒤 새 세션으로 간다."""
    await w.pages("search", query="기본")
    gate = Gate()
    w.env.fake.script(LEAD, Wait(gate), Complete(text="앞의 답"))
    before = len(turns(w.env, LEAD))
    await send(w.env, w.t1, "먼저 물은 것", [LEAD])
    await wait_for(lambda: len(turns(w.env, LEAD)) > before)
    old = w.lead_row(w.t1)
    await w.do(w.mem.set_zone, w.m["M2"], "out")
    w.env.fake.script(LEAD, Complete(text="뒤의 답"))
    steered = await w.env.ok(await w.env.post(f"/topics/{w.t1}/messages", {"text": "끼워 넣는 것", "to": [LEAD], "mode": "steer"}), 201)
    assert steered["deliveries"][0]["state"] == "running"

    def waiting():
        [d] = rows(w.env, "SELECT * FROM deliveries WHERE id = ?", (steered["deliveries"][0]["id"],))
        return (d["state"], d["steer_of"]) == ("queued", None)

    await wait_for(lambda: waiting() or w.env.fake.calls_of("steer"))        # 앞 답이 아직 끝나지 않은 때에 정해진다
    assert waiting() and w.env.fake.calls_of("steer") == []
    gate.open()
    await w.env.idle()
    last = turns(w.env, LEAD)[-1]
    assert last["text"].endswith("끼워 넣는 것") and last["session"] != old["hermes_session_id"]
    assert lead_guide() in last["context_block"] and w.env.fake.calls_of("steer") == []
    assert lead_opens(w) == [old["id"], f"{old['id']}:1"]
    ended = rows(w.env, "SELECT state FROM deliveries WHERE topic_id = ? ORDER BY seq DESC LIMIT 2", (w.t1,))
    assert [d["state"] for d in ended] == ["done", "done"]


# -- K-12 --------------------------------------------------------------------------------------------------------------
@room
async def test_k12_archive_restart_and_a_moved_pair_keep_the_refs(w):
    here = w.named(await w.pages("index"))
    assert set(here) == {"M2", "M3", "M14"}
    sources = {name: await w.know("source", source=row["sources"][0]["source"]) for name, row in here.items()}

    async def same(topic):
        assert w.named(await w.pages("index", topic=topic)) == here
        for name, row in here.items():
            assert w.marks[w.m[name]] in (await w.know("read", ref=row["ref"], topic=topic))["text"]
            assert await w.know("source", source=row["sources"][0]["source"], topic=topic) == sources[name]

    # 관제실이 다른 개발을 새로 맡아 짝이 풀리고, 개발 가는 다른 관제실 주제와 짝이 된다
    job = w.of_topic(w.t1)["job_id"]
    w.pass_time(60)
    w.paseo.finish(w.of_topic(w.t1)["session"], "검수 시간을 정했습니다")
    w.env.fake.script(LEAD, Complete(text="둘째를 볼게요"))
    _, [out] = await w.headed("다음 개발도 맡겨 줘", dict(action="dev_start", title="둘째 개발", instruction="해 주세요", start=False))
    assert out["ok"] and w.of_topic(w.t1)["head_topic_id"] is None, out
    second = out["rows"][0]["topic_id"]
    await same(second)
    place = (await w.env.ok(await w.env.post(f"/projects/{w.project}/topics", {"title": "새 관제실"}), 201))["id"]
    _, [out] = await w.headed("그 개발을 이어서 해 줘", dict(action="dev_tell", topic_id=w.t1, instruction="이어서 해 주세요"), head=place)
    assert out["ok"] and w.of_topic(w.t1)["head_topic_id"] == place, out
    await same(second)
    await same(w.t1)

    await w.run(job, "archive")
    assert w.job(job)["archived"] == 1
    assert json.loads(await w.call("knowledge", do="index")) == {"ok": False, "error": NO_LEAD_JOB}
    assert json.loads(await w.call("material")) == {"ok": False, "error": NO_LEAD_JOB}
    await same(second)
    await w.restart()
    await same(second)
    _, third = await w.another("셋째 개발")                                 # 새 개발의 팀장
    await same(third)


# -- K-14 --------------------------------------------------------------------------------------------------------------
def whole(w, *without):
    """DB의 모든 표의 모든 행."""
    tables = [r["name"] for r in rows(w.env, "SELECT name FROM sqlite_master WHERE type = 'table'")]
    assert {"head_memory", "studio_jobs", "messages"} <= set(tables)
    return {t: [tuple(r.values()) for r in rows(w.env, f"SELECT * FROM {t}")] for t in tables if t not in without}


@room
async def test_k14_nothing_but_reading(w):
    ref = w.named(await w.pages("index"))["M2"]["ref"]
    before = whole(w)
    writes = ("note", "zone", "forget", "remind", "connect", "write", "update", "delete", "add", "put", "revoked", "", None, 1, ["read"])
    refused = [dict(do=do, ref=ref) for do in writes] + [dict(do=do) for do in writes]
    extra = dict(profile=HEAD, topic=w.t3, topic_id=w.t3, path="/tmp/example", session="x", memory_id=w.m["M2"], zone="out", dev=True,
                 job_id="x", document="d1", find="검수", kind="docs", text="x")
    refused += [dict(args, **{key: value}) for args in (dict(do="index"), dict(do="search", query="검수"), dict(do="read", ref=ref))
                for key, value in extra.items()]
    refused += [{}, dict(do="search"), dict(do="read"), dict(do="source"), dict(do="index", ref=ref), dict(do="read", source=ref)]
    for args in refused:
        out = json.loads(await w.do(rt_mod.dispatch_devroom, LEAD, w.lead_row(w.t1)["hermes_session_id"], {"op": "knowledge", **args}))
        assert out["ok"] is False and set(out) <= {"ok", "error", "code"}, args
        w.clean(json.dumps(out, ensure_ascii=False))
    assert whole(w) == before                                              # 사용 횟수와 소속까지 그대로다

    # 되는 읽기가 바꾸는 것도 작업 행의 decisions(읽은 곳과 건넨 것)뿐이다
    await w.know("read", ref=ref)
    await w.know("search", query="검수", old=True)
    await w.material(find="검수")
    after = whole(w)
    assert {t for t in after if after[t] != before[t]} == {"studio_jobs"}
    job, columns = w.of_topic(w.t1), [r["name"] for r in rows(w.env, "SELECT name FROM pragma_table_info('studio_jobs')")]
    changed = {columns[n] for old, new in zip(before["studio_jobs"], after["studio_jobs"]) for n in range(len(columns)) if old[n] != new[n]}
    assert changed == {"decisions"} and {"given", "read"} <= set(json.loads(job["decisions"]))


# -- K-15 --------------------------------------------------------------------------------------------------------------
@room
async def test_k15_one_message_with_a_private_matter(w):
    """관제실 #5에는 개발 지시와 개인 일이 함께 있다. 그 글은 어느 답에도 한 글자도 없다(`Room.clean`이 답마다 본다)."""
    m5, here = w.m["M5"], w.named(await w.pages("search", query="검수", old=True))
    # ① 주제 정리가 만든 M5: 찾을 수 없다
    assert "M5" not in here
    for query in (w.marks[m5], "병원", PRIVATE_WORD, DEV_WORD):
        assert (await w.know("search", query=query, old=True))["total"] == 0, query
    assert await w.know("read", ref=m5) == await w.know("source", source=m5) == GONE
    # ② 헤드가 넣으려 해도 거절된다
    out = await w.zone(m5, True)
    assert out["ok"] is False and out["reason"] == "head_only", out
    assert w.mem.get(m5).zone == "" and w.whys()["M5"] == "head_only"
    # ③ 헤드가 개발 부분만 새로 적은 M14: 본문은 나가고 출처의 원문은 나가지 않는다
    read = await w.know("read", ref=here["M14"]["ref"])
    assert read["text"] == w.mem.get(w.m["M14"]).body and read["sources"][0]["place"] == "control"
    source = await w.know("source", source=read["sources"][0]["source"])
    assert source == {"withheld": True, "note": "관제실 글, 원문은 주지 않음", "at": w.five["created_at"]}
    # ④ material: 목록에 없고, 어느 종류에서 찾아도 0건이고, 지어낸 번호로도 읽지 못한다
    (w.repo / "docs").mkdir()
    (w.repo / "docs" / "ARCHITECTURE.md").write_text("# 구조\n검수의 구조\n")
    (w.repo / "src").mkdir()
    (w.repo / "src" / "check.py").write_text("LIMIT = 60  # 검수\n")
    git(w.repo, "add", "docs", "src")
    git(w.repo, "commit", "-q", "-m", "docs")
    w.paseo.finish(w.of_topic(w.t1)["session"], "검수 보고입니다")
    listed, pages = await w.material(), []
    while True:
        pages.append(listed["text"])
        if "next" not in listed:
            break
        listed = await w.material(next=listed["next"])
    listed = [line.split(" | ")[0] for page in pages for line in page.split("\n")]
    assert {number[0] for number in listed if re.fullmatch(r"[dprxct][0-9a-f]+", number)} >= {"d", "c", "t", "r"}
    kinds = (None, "docs", "code", "diff", "plan", "talk", "report")
    for kind in kinds:
        for word in (PRIVATE_WORD, DEV_WORD, "병원"):
            found = await w.material(find=word, **({"kind": kind} if kind else {}))
            assert found["total"] == 0, (kind, word)
    assert (await w.material(find="검수의 총 시간", kind="talk"))["total"] > 0   # 헤드가 다시 쓴 지시는 팀장 대화의 글이라 나온다
    assert (await w.material(find="검수 보고", kind="report"))["total"] > 0
    own = rows(w.env, "SELECT id FROM messages WHERE topic_id = ? AND seq = 3", (w.t1,))[0]["id"]
    assert "검수는 얼마나 걸려?" in (await w.material(document=_number("talk", w.t1, own)))["text"]
    made = [_number("talk", topic, name) for topic in (w.t1, w.t3) for name in (w.five["id"], "5")]  # 번호를 만드는 식을 알아도
    for number in (*made, w.five["id"], f"t{w.five['id']}", "t5", "t99", "t0000000000", "../../etc", ""):
        out = await w.material(document=number)
        assert out["ok"] is False and "text" not in out, number


# -- K-18 --------------------------------------------------------------------------------------------------------------
@room
async def test_k18_old_source_marks_after_the_sources_change(w):
    """출처가 바뀌어도 `ref`와 세션은 그대로이고, 옛 출처 참조는 받을 때와 같은 범위의 글을 주거나 없는 것이 된다."""
    t1, store = w.t1, w.env.runtime.store

    async def talk(n):
        """2만 5천 자의 글 둘. 자리가 하나라도 밀리면 드러나게 글마다 다른 수를 이어 쓴다(숫자만 이으면 비밀 값으로 보여 가려진다)."""
        mine, answer = ("".join(f"글{n + k}의{i:04d}째 " for i in range(2778)) for k in range(2))
        message = await w.say(t1, "긴 글", LEAD, answer)
        store.run("UPDATE messages SET text = ? WHERE id = ?", (mine, message))
        return w.text_of(message)["seq"]

    a, b = await talk(1), await talk(3)
    last = w.seqs(t1)[-1]
    assert (b, last) == (a + 2, a + 3)
    g1 = w.add("G1", "G1", w.src(t1, a, a + 1), route="auto", topic_id=t1)
    more = w.add("G2", "G2", w.src(t1, b, b + 1), route="auto", topic_id=t1)
    s1 = w.add("S1", "S1", w.src(t1, 3, last), route="auto", kind=KIND_TOPIC_SUMMARY, topic_id=t1)
    w.mem.set_cursor(t1, last)
    here = w.named(await w.pages("index"))
    ref, s_ref = here["G1"]["ref"], here["S1"]["ref"]
    mark, s_mark = here["G1"]["sources"][0]["source"], here["S1"]["sources"][0]["source"]
    first = await w.know("source", source=mark)
    start, session = first["next"], w.lead_row(t1)
    assert start == 20000 and (await w.know("source", source=s_mark))["text"]

    async def rest(source, at=0):
        text = ""
        while True:
            piece = await w.know("source", source=source, **{"from": at})
            text += piece["text"]
            if "next" not in piece:
                return text
            at = piece["next"]

    def text_of(first_seq, last_seq):
        found = rows(w.env, "SELECT * FROM messages WHERE topic_id = ? AND seq BETWEEN ? AND ? ORDER BY seq", (t1, first_seq, last_seq))
        names = {"user": "사용자", "head": "헤드"}
        return "\n\n".join(f"[{'팀장' if m['author_kind'] == 'agent' else names[m['written_by']]} · {m['created_at']}]\n{m['text']}"
                           for m in found)

    want = text_of(a, a + 1)
    assert len(want) > 50000 and first["text"] + await rest(mark, start) == want
    fakes = [f"{r}{sep}{n}" for r in (ref, mark, s_ref, s_mark) for sep in (":", "#", ".", "") for n in range(3)]

    async def steady():
        assert (await w.know("read", ref=ref))["ref"] == ref and (await w.know("read", ref=s_ref))["ref"] == s_ref
        assert w.jobs.reads.withdrawn(t1, LEAD) == 0
        assert [json.loads(a) for a in {await w.call("knowledge", do="source", source=f) for f in fakes}] == [GONE]

    async def same():
        await steady()
        assert await w.know("source", source=mark) == first and await rest(mark, start) == want[start:]

    async def marks_of(item):
        return [s["source"] for s in (await w.know("read", ref=item))["sources"]]

    def consolidate(*ops):
        """정리 시간의 물음에 답한다. 합치기의 원문 대조에는 맞다고 답한다."""
        w.env.fake.tidy = lambda prompt: verdicts((1, True)) if "verdicts" in prompt else list(ops)
        return w.env.runtime.head.consolidator.run()

    # ① 다른 범위가 더해짐(정리 시간의 합치기)
    old = w.mem.get(g1)
    ran = await consolidate(merge(g1, more, line=old.line, body=old.body))
    assert [c["action"] for c in ran["changes"]] == ["merge"] and w.mem.sources(g1) == (w.src(t1, a, a + 1), w.src(t1, b, b + 1))
    await same()
    marks = await marks_of(ref)
    assert marks[0] == mark and await rest(marks[1]) == text_of(b, b + 1)
    # ② 저장 순서만 바뀜 ③ 본문만 고쳐 써짐
    w.write(g1, sources=w.mem.sources(g1)[::-1])
    await same()
    assert await marks_of(ref) == marks[::-1]
    w.write(g1, body="검수 고쳐 쓴 본문")
    await same()
    # ④ 더 넓은 한 범위로 바뀜
    w.write(g1, sources=(w.src(t1, a, b + 1),))
    await steady()
    assert await w.know("source", source=mark) == await w.know("source", source=mark, **{"from": start}) == GONE
    assert await w.know("source", source=marks[1]) == GONE
    [wide] = await marks_of(ref)
    assert await rest(wide) == text_of(a, b + 1)
    # ⑤ 새 글이 와서 요약의 출처가 넓어짐(주제 정리)
    await w.say(t1, "하나만 더", LEAD, "그러겠습니다")
    rewritten = w.marks[s1]
    w.env.fake.tidy = lambda prompt: [dict(summary(f"고쳐 쓴 요약 {rewritten}", "검수"), dev=True)] if TITLE in prompt else []
    await digest(w.env)
    assert w.mem.get(s1).line.startswith("고쳐 쓴") and w.mem.sources(s1) == (w.src(t1, 3, last + 2),)
    await steady()
    assert await w.know("source", source=s_mark) == GONE
    [s_wide] = await marks_of(s_ref)
    # ⑥ 원문 전체로 다시 요약해 출처가 통째로 바뀜(정리 시간)
    w.mem.update(s1, rewrites=HEAD_RESUMMARIZE_AFTER_REWRITES + 1)
    ran = await w.env.runtime.head.consolidator.run()
    assert [c["memory_id"] for c in ran["changes"] if c["action"] == "resummarize"] == [s1] and w.mem.sources(s1)[0].seq_from == 1
    await steady()
    assert await w.know("source", source=s_mark) == await w.know("source", source=s_wide) == GONE
    # 그동안 팀장의 Hermes 세션은 하나다
    await w.say(t1, "끝났어?", LEAD, "끝났습니다")
    assert w.lead_row(t1)["hermes_session_id"] == session["hermes_session_id"] and lead_opens(w) == [session["id"]]
    assert w.notices() == []
