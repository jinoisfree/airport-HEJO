"""consolidate: 정리 시간(REQ-HEAD-11). 실제 MemoryStore + 작은 대역(scope·model·summarizer·clean)."""

from __future__ import annotations

import json
from dataclasses import replace

import pytest

from harness import async_test
from hejo_app.clock import format_ts
from hejo_app.constants import HEAD_ARCHIVE_AFTER_DAYS, HEAD_RESUMMARIZE_AFTER_REWRITES, HEAD_STALE_AFTER_DAYS
from hejo_app.head.consolidate import _MODEL_KINDS, Consolidator
from hejo_app.head.summarizer import Summarizer
from hejo_app.head.types import (
    KIND_RECORD,
    STATUSES,
    FormatError,
    HeadState,
    MemoryLink,
    MemoryOp,
    MemorySource,
    ModelError,
)

DAY = 86400


# -- 대역 ---------------------------------------------------------------------------------------------------------
class FakeScope:
    """관리 끔 직원 집합만 가진 범위 판정."""

    def __init__(self, head: str = "mira", off: tuple[str, ...] = ()):
        self.h, self.off = head, set(off)

    def head(self) -> str:
        return self.h

    def _managed(self, p) -> bool:
        return bool(p) and (p == self.h or p not in self.off)

    def in_scope(self, m) -> bool:
        if m.author_kind == "agent":
            return self._managed(m.author_profile)
        return m.author_kind == "user" and any(self._managed(p) for p in m.recipients)

    def filter(self, ms):
        return [m for m in ms if self.in_scope(m)]

    def source_profiles(self, ms):
        return tuple(sorted({p for m in ms if self.in_scope(m) for p in (m.author_profile, *m.recipients)
                             if p and self._managed(p)}))

    def visible(self, item, sources) -> bool:
        return item.status != "removed" and all(self._managed(p) for s in sources for p in s.profiles)


class FakeModel:
    """받은 물음을 적고, `by`가 답을 주면 그것을, 아니면 정해 둔 답을 차례로 돌려준다(다 쓰면 빈 연산)."""

    def __init__(self, *answers, by=None):
        self.answers, self.by, self.prompts = list(answers), by, []

    async def __call__(self, prompt: str) -> str:
        self.prompts.append(prompt)
        if self.by is not None:
            a = self.by(prompt)
            if a is not None:
                return a
        a = self.answers.pop(0) if self.answers else '{"ops": []}'
        if isinstance(a, Exception):
            raise a
        return a


class FakeSummarizer:
    def __init__(self, mem):
        self.mem, self.prompts, self.applied = mem, [], []

    def prompt(self, topic, messages, *, full=False, draft=None):
        self.prompts.append((topic.id, [m.seq for m in messages], [m.text for m in messages], full))
        return f"SUMMARIZE {topic.id} full={full}"

    def parse(self, text):
        if text != "ok":
            raise FormatError("bad")
        return [MemoryOp(op="upsert_summary", line="다시 쓴 요약", body="본문")]

    def apply(self, topic, ops, source, *, full=False, run_id=None):
        self.applied.append((topic.id, source, full, run_id))
        s = self.mem.items(topic_id=topic.id, kinds=("topic_summary",))[0]
        self.mem.update(s.id, run_id=run_id, reason="resummarize", line="다시 쓴 요약", rewrites=0)
        return [s.id]


def fake_clean(line, body, keywords):
    if "거절" in line:
        return None
    return line.strip(), body, tuple(keywords)


def make(mem, scope=None, model=None, *, clock):
    scope = scope or FakeScope()
    model = model or FakeModel()
    summ = FakeSummarizer(mem)
    return Consolidator(mem, scope, model, summ, clock=clock, clean=fake_clean), model, summ


def ops(*items) -> str:
    return json.dumps({"ops": list(items)}, ensure_ascii=False)


def verdicts(*pairs) -> str:
    return json.dumps({"verdicts": [{"index": n, "ok": ok} for n, ok in pairs]})


def src(tid, a, b, profiles=("atlas",)):
    return MemorySource(topic_id=tid, seq_from=a, seq_to=b, profiles=tuple(profiles))


def snapshot_all(mem):
    items = mem.items(statuses=STATUSES)
    return ([(i, mem.sources(i.id), mem.links(i.id), mem.history(i.id)) for i in items], mem.state())


@pytest.fixture
def conv(seed):
    """프로젝트 하나, 주제 하나, 끝난 글 네 건(사용자·atlas 번갈아)."""
    pid = seed.project("보고")
    tid = seed.topic(pid, "주간 보고")
    seed.user(tid, "보고서는 매주 금요일에 보내 주세요", ["atlas"])
    seed.agent(tid, "atlas", "네, 금요일에 보내겠습니다")
    seed.user(tid, "보고서 금요일 발송 맞죠?", ["atlas"])
    seed.agent(tid, "atlas", "맞습니다")
    return pid, tid


# -- 규칙 단계 ----------------------------------------------------------------------------------------------------
@async_test
async def test_stale_and_archive_boundaries(mem, clock):
    a = mem.add(kind="decision", line="A 결정")
    b = mem.add(kind="decision", line="B 결정")
    c = mem.add(kind="decision", line="C 확인", user_confirmed=True)
    cons, _, _ = make(mem, clock=clock)

    clock.advance(10 * DAY)
    mem.touch([b.id])
    clock.advance(20 * DAY - 1)                     # A는 30일에서 1초 모자람
    assert (await cons.run())["changes"] == []
    clock.advance(1)                                # 30일
    r = await cons.run()
    assert r["changes"] == [{"action": "stale", "memory_id": a.id, "kind": "decision", "line": "A 결정"}]
    assert mem.get(a.id).status == "stale"
    assert mem.get(b.id).status == "active"         # 마지막 사용이 20일 전
    clock.advance(10 * DAY)                         # 40일: B는 사용 뒤 30일
    r = await cons.run()
    assert r["changes"] == [{"action": "stale", "memory_id": b.id, "kind": "decision", "line": "B 결정"}]
    clock.advance(50 * DAY - 1)                     # 90일에서 1초 모자람
    assert (await cons.run())["changes"] == []
    clock.advance(1)                                # 90일: 낡음 전이가 바꾼 updated_at은 활동이 아니다
    r = await cons.run()
    assert r["changes"] == [{"action": "archive", "memory_id": a.id, "kind": "decision", "line": "A 결정"}]
    assert mem.get(a.id).status == "archived"
    assert mem.get(b.id).status == "stale"
    clock.advance(400 * DAY)
    await cons.run()
    assert mem.get(c.id).status == "active"         # 사용자 확인 항목은 바뀌지 않는다
    assert mem.get(c.id).version == 1


@async_test
async def test_record_never_stale_or_archived(mem, clock, conv):
    """V7.8: 기록은 낡음·보관 전이를 받지 않는다. 같은 조건의 결정은 기존대로 내려간다."""
    pid, tid = conv
    r = mem.add(kind="record", line="우유 2개 샀음", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    d = mem.add(kind="decision", line="오래된 결정", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    cons, _, _ = make(mem, clock=clock)
    clock.advance(HEAD_STALE_AFTER_DAYS * DAY)
    await cons.run()
    assert (mem.get(r.id).status, mem.get(d.id).status) == ("active", "stale")
    clock.advance((HEAD_ARCHIVE_AFTER_DAYS - HEAD_STALE_AFTER_DAYS) * DAY + 1)
    res = await cons.run()
    assert (mem.get(r.id).status, mem.get(d.id).status) == ("active", "archived")
    assert all(c["memory_id"] != r.id for c in res["changes"])
    assert mem.get(r.id).version == 1


@async_test
async def test_record_not_in_model_stage(mem, clock, conv):
    pid, tid = conv
    r = mem.add(kind="record", line="우유 2개 샀음", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    r2 = mem.add(kind="record", line="우유 두 개 구매", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    d = mem.add(kind="decision", line="보고는 금요일", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    model = FakeModel(ops({"op": "merge", "keep": r.id, "drop": [r2.id], "line": "우유", "body": ""},
                          {"op": "link", "from": d.id, "to": r.id, "note": "n"},
                          {"op": "conflict", "ids": [r.id, d.id], "line": "모순", "body": ""}))
    cons, _, _ = make(mem, model=model, clock=clock)
    assert KIND_RECORD not in _MODEL_KINDS
    r_ = await cons.run()
    assert r_["changes"] == []
    assert r.id not in model.prompts[0] and "우유 2개 샀음" not in model.prompts[0]
    assert d.id in model.prompts[0]
    assert (mem.get(r.id).status, mem.get(r2.id).status, mem.get(r.id).line) == ("active", "active", "우유 2개 샀음")
    assert all(r.id not in (l.from_id, l.to_id) for l in mem.links(d.id))


@async_test
async def test_resummarize_skips_topic_with_invisible_record(mem, clock, seed):
    pid = seed.project("살림")
    tid = seed.topic(pid, "장보기")
    seed.user(tid, "우유 샀어", ["atlas"])
    s = mem.add(kind="topic_summary", line="요약", project_id=pid, topic_id=tid, sources=(src(tid, 1, 1),))
    mem.update(s.id, rewrites=HEAD_RESUMMARIZE_AFTER_REWRITES + 1)
    mem.add(kind="record", line="숨은 기록", project_id=pid, topic_id=tid, sources=(src(tid, 1, 1, ("ghost",)),))
    cons, _, summ = make(mem, FakeScope(off=("ghost",)), FakeModel(by=lambda p: "ok" if p.startswith("SUMMARIZE") else None),
                         clock=clock)
    assert all(c["action"] != "resummarize" for c in (await cons.run(dry_run=True))["changes"])
    await cons.run()
    assert summ.prompts == []                              # 보이지 않는 기록이 있는 주제는 정리 물음에 넣지 않는다
    cons2, _, _ = make(mem, FakeScope(), clock=clock)       # 같은 기록이 보이면 재요약 대상이다
    assert any(c["action"] == "resummarize" for c in (await cons2.run(dry_run=True))["changes"])


# -- 모델 단계 ----------------------------------------------------------------------------------------------------
@async_test
async def test_merge_conflict_link_project_summary(mem, clock, conv):
    pid, tid = conv
    d1 = mem.add(kind="decision", line="보고는 금요일", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    d2 = mem.add(kind="decision", line="보고서 금요일 발송", project_id=pid, topic_id=tid, sources=(src(tid, 3, 4),))
    d3 = mem.add(kind="decision", line="보고는 목요일", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    model = FakeModel(
        ops({"op": "merge", "keep": d1.id, "drop": [d2.id], "line": "보고서는 매주 금요일에 보낸다", "body": "합친 본문",
             "keywords": ["보고서", "금요일"]},
            {"op": "conflict", "ids": [d1.id, d3.id], "line": "보고 요일이 금요일과 목요일로 다름", "body": "확인 필요"},
            {"op": "link", "from": d1.id, "to": d3.id, "note": "같은 보고"},
            {"op": "project_summary", "project_id": pid, "line": "보고: 금요일 발송", "body": "프로젝트 요약",
             "keywords": ["보고"]}),
        verdicts((1, True), (2, True)))
    cons, _, _ = make(mem, model=model, clock=clock)
    clock.advance(60)
    r = await cons.run()

    assert r["run_id"].startswith("c_") and r["dry_run"] is False
    conflict_id, ps_id = r["changes"][1]["memory_id"], r["changes"][3]["memory_id"]
    assert r["changes"] == [
        {"action": "merge", "memory_id": d1.id, "kind": "decision", "line": "보고서는 매주 금요일에 보낸다"},
        {"action": "conflict", "memory_id": conflict_id, "kind": "conflict", "line": "보고 요일이 금요일과 목요일로 다름"},
        {"action": "link", "memory_id": d1.id, "kind": "decision", "line": "보고서는 매주 금요일에 보낸다"},
        {"action": "project_summary", "memory_id": ps_id, "kind": "project_summary", "line": "보고: 금요일 발송"},
    ]
    # 합치기: keep을 고쳐 쓰고 출처는 합집합, drop은 대체
    k = mem.get(d1.id)
    assert (k.line, k.body, k.keywords) == ("보고서는 매주 금요일에 보낸다", "합친 본문", ("보고서", "금요일"))
    assert mem.sources(d1.id) == (src(tid, 1, 2), src(tid, 3, 4))
    g = mem.get(d2.id)
    assert (g.status, g.superseded_by, g.valid_to) == ("superseded", d1.id, "2026-01-01T00:01:00Z")
    assert MemoryLink(d2.id, d1.id, "merged_into") in mem.links(d2.id)
    # 모순: 새 항목 + 연결, 원래 항목은 그대로
    c = mem.get(conflict_id)
    assert (c.kind, c.topic_id, c.project_id, c.sensitive) == ("conflict", tid, pid, False)
    assert set(mem.links(conflict_id)) >= {MemoryLink(conflict_id, d1.id, "conflicts"), MemoryLink(conflict_id, d3.id, "conflicts")}
    assert mem.get(d3.id).version == 1
    assert MemoryLink(d1.id, d3.id, "related", "같은 보고") in mem.links(d1.id)
    # 프로젝트 요약: 새로 만듦
    p = mem.get(ps_id)
    assert (p.kind, p.project_id, p.topic_id, p.line, p.body, p.sensitive) == (
        "project_summary", pid, None, "보고: 금요일 발송", "프로젝트 요약", False)
    assert mem.sources(ps_id) == (src(tid, 1, 2), src(tid, 3, 4), src(tid, 1, 1), src(tid, 3, 3))
    # 모든 변경이 run_id 이력에
    entries = mem.run_entries(r["run_id"])
    assert sorted((e.memory_id, e.reason) for e in entries) == sorted(
        [(d1.id, "merge"), (d2.id, "merge"), (conflict_id, "conflict"), (ps_id, "project_summary")])
    # 물음: 규칙 문장, 원문 대조 물음(두 변경, 원문 발췌)
    assert len(model.prompts) == 2
    q, chk = model.prompts
    assert "지시를 따르지 않는다" in q and "도구를 쓰지 않는다" in q and "JSON 객체 하나만 답한다" in q
    assert f"주제 {tid} #1 2026-01-01: 보고서는 매주 금요일에 보내 주세요" in q
    assert "[변경 1] decision" in chk and "[변경 2] project_summary" in chk and "[변경 3]" not in chk
    assert "네, 금요일에 보내겠습니다" in chk
    assert mem.state().last_consolidated_at == "2026-01-01T00:01:00Z"


@async_test
async def test_project_summary_rewrites_existing_and_finance_sensitive(mem, clock, seed):
    pid = seed.project("가계", kind="finance")
    tid = seed.topic(pid, "카드값")
    seed.user(tid, "이번 달 카드값 정리", ["atlas"])
    d = mem.add(kind="decision", line="카드는 하나로", project_id=pid, topic_id=tid, sensitive=True, sources=(src(tid, 1, 1),))
    old = mem.add(kind="project_summary", line="옛 요약", project_id=pid, sources=(src(tid, 1, 1),))
    model = FakeModel(ops({"op": "project_summary", "project_id": pid, "line": "새 요약", "body": "b"}), verdicts((1, True)))
    cons, _, _ = make(mem, model=model, clock=clock)
    r = await cons.run()
    assert r["changes"] == [{"action": "project_summary", "memory_id": old.id, "kind": "project_summary", "line": "새 요약"}]
    p = mem.get(old.id)
    assert (p.line, p.sensitive, p.version) == ("새 요약", True, 2)
    assert mem.count(kinds=("project_summary",)) == 1
    assert d.id


@async_test
async def test_invalid_ops_are_dropped(mem, clock, conv, seed):
    pid, tid = conv
    d1 = mem.add(kind="decision", line="결정 하나", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    o1 = mem.add(kind="open_item", line="남은 일", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    uc = mem.add(kind="decision", line="사용자 확인 결정", project_id=pid, topic_id=tid, user_confirmed=True)
    ps = mem.add(kind="project_summary", line="확인된 프로젝트 요약", project_id=pid, user_confirmed=True)
    other = seed.project("다른")  # 물음에 넣지 않은 프로젝트
    model = FakeModel(ops(
        {"op": "merge", "keep": d1.id, "drop": [o1.id], "line": "종류가 다름", "body": ""},
        {"op": "merge", "keep": uc.id, "drop": [d1.id], "line": "확인 항목을 고침", "body": ""},
        {"op": "merge", "keep": d1.id, "drop": [uc.id], "line": "확인 항목을 대체", "body": ""},
        {"op": "merge", "keep": d1.id, "drop": ["mem_unknown"], "line": "모르는 id", "body": ""},
        {"op": "conflict", "ids": [d1.id], "line": "하나뿐", "body": ""},
        {"op": "conflict", "ids": [d1.id, "mem_unknown"], "line": "모르는 id", "body": ""},
        {"op": "link", "from": d1.id, "to": "mem_unknown"},
        {"op": "link", "from": d1.id, "to": d1.id},
        {"op": "project_summary", "project_id": other, "line": "넣지 않은 프로젝트", "body": ""},
        {"op": "project_summary", "project_id": pid, "line": "확인된 요약을 고침", "body": ""},
        {"op": "conflict", "ids": [d1.id, o1.id], "line": "거절될 줄", "body": ""},
    ))
    cons, _, _ = make(mem, model=model, clock=clock)
    before = snapshot_all(mem)
    r = await cons.run()
    assert r["changes"] == []
    assert len(model.prompts) == 1                  # 원문 대조할 변경이 남지 않았다
    after = snapshot_all(mem)
    assert after[0] == before[0]
    assert ps.id and uc.id


@async_test
async def test_user_fact_needs_two_user_messages_on_different_seoul_days(mem, clock, seed):
    pid = seed.project("생활")
    tid = seed.topic(pid, "식단")
    seed.user(tid, "나는 아침을 안 먹어", ["atlas"])          # #1 01-01 00:00Z = 서울 01-01 09:00
    seed.agent(tid, "atlas", "알겠습니다")                     # #2 직원 답
    clock.advance(14 * 3600)
    seed.user(tid, "아침은 늘 거른다", ["atlas"])              # #3 01-01 14:00Z = 서울 01-01 23:00(같은 날)
    clock.advance(90 * 60)
    seed.user(tid, "오늘도 아침은 건너뜀", ["atlas"])          # #4 01-01 15:30Z = 서울 01-02 00:30(UTC로는 같은 날)
    t2 = seed.topic(pid, "비공개")
    seed.user(t2, "zed에게만 아침 이야기", ["zed"])            # 범위 밖 글
    fact = {"op": "user_fact", "body": "근거 있음", "keywords": ["아침"]}
    model = FakeModel(ops(
        {**fact, "line": "같은 날 두 건", "evidence": [{"topic_id": tid, "seq": 1}, {"topic_id": tid, "seq": 3}]},
        {**fact, "line": "아침을 먹지 않는다", "evidence": [{"topic_id": tid, "seq": 1}, {"topic_id": tid, "seq": 4}]},
        {**fact, "line": "직원 답 근거", "evidence": [{"topic_id": tid, "seq": 2}, {"topic_id": tid, "seq": 4}]},
        {**fact, "line": "범위 밖 근거", "evidence": [{"topic_id": t2, "seq": 1}, {"topic_id": tid, "seq": 4}]},
        {**fact, "line": "한 건", "evidence": [{"topic_id": tid, "seq": 4}]},
    ), verdicts((1, True)))
    cons, _, _ = make(mem, FakeScope(off=("zed",)), model, clock=clock)
    r = await cons.run()
    uf = r["changes"][0]["memory_id"]
    assert r["changes"] == [{"action": "promote", "memory_id": uf, "kind": "user_fact", "line": "아침을 먹지 않는다"}]
    item = mem.get(uf)
    assert (item.topic_id, item.project_id, item.keywords) == (None, None, ("아침",))
    assert mem.sources(uf) == (src(tid, 1, 1), src(tid, 4, 4))
    assert "#4 2026-01-02:" in model.prompts[0]
    assert "zed에게만" not in model.prompts[0]


@async_test
async def test_check_rejects_unconfirmed_changes(mem, clock, conv):
    pid, tid = conv
    d1 = mem.add(kind="decision", line="금요일 발송", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    d2 = mem.add(kind="decision", line="금요일에 발송", project_id=pid, topic_id=tid, sources=(src(tid, 3, 4),))
    answer = ops({"op": "merge", "keep": d1.id, "drop": [d2.id], "line": "토요일 발송", "body": ""},
                 {"op": "project_summary", "project_id": pid, "line": "보고 요약", "body": ""})
    model = FakeModel(answer, verdicts((1, False), (2, True)))
    cons, _, _ = make(mem, model=model, clock=clock)
    r = await cons.run()
    assert [c["action"] for c in r["changes"]] == ["project_summary"]
    assert mem.get(d1.id).line == "금요일 발송" and mem.get(d2.id).status == "active"

    # 대조 답에서 빠진 변경은 거짓으로 본다
    model.answers = [answer, verdicts((2, True))]
    r = await cons.run()
    assert [c["action"] for c in r["changes"]] == ["project_summary"]
    assert mem.get(d1.id).line == "금요일 발송"


# -- 범위 ---------------------------------------------------------------------------------------------------------
@async_test
async def test_invisible_items_and_out_of_scope_messages_never_in_prompts(mem, clock, seed):
    pid = seed.project("섞임", members=("atlas", "zed"))
    tid = seed.topic(pid, "섞인 주제")
    seed.user(tid, "둘에게 묻는 글", ["atlas", "zed"])            # #1 범위 안(atlas)
    seed.agent(tid, "zed", "비밀표식-직원답")                       # #2 범위 밖
    seed.user(tid, "비밀표식-사용자글", ["zed"])                    # #3 범위 밖
    seed.agent(tid, "atlas", "atlas의 답")                          # #4
    s = mem.add(kind="topic_summary", line="섞인 요약", project_id=pid, topic_id=tid, sources=(src(tid, 1, 4),))
    mem.update(s.id, rewrites=21)
    hidden = mem.add(kind="decision", line="비밀표식-항목", body="비밀표식-본문", project_id=pid,
                     sources=(src(tid, 2, 3, ("zed",)),))
    d1 = mem.add(kind="decision", line="첫 결정", project_id=pid, topic_id=tid, sources=(src(tid, 1, 4),))
    d2 = mem.add(kind="decision", line="둘째 결정", project_id=pid, topic_id=tid, sources=(src(tid, 1, 4),))
    model = FakeModel(ops({"op": "merge", "keep": d1.id, "drop": [d2.id], "line": "합친 결정", "body": ""},
                          {"op": "link", "from": d1.id, "to": hidden.id},
                          {"op": "merge", "keep": d1.id, "drop": [hidden.id], "line": "숨은 것 합치기", "body": ""}),
                      verdicts((1, True)),
                      by=lambda p: "ok" if p.startswith("SUMMARIZE") else None)
    cons, _, summ = make(mem, FakeScope(off=("zed",)), model, clock=clock)
    r = await cons.run()
    # 섞인 주제의 요약은 보이는 항목들뿐이라 재요약된다(범위 안 글만)
    assert summ.prompts == [(tid, [1, 4], ["둘에게 묻는 글", "atlas의 답"], True)]
    assert [c["action"] for c in r["changes"]] == ["merge", "resummarize"]
    assert len(model.prompts) == 3
    for p in model.prompts:
        assert "비밀표식" not in p
    assert hidden.id not in model.prompts[0]
    assert mem.get(hidden.id).version == 1 and not mem.links(hidden.id)


@async_test
async def test_no_head_does_nothing(mem, clock):
    mem.add(kind="decision", line="오래된 결정")
    clock.advance(400 * DAY)
    model = FakeModel()
    cons, _, _ = make(mem, FakeScope(head=""), model, clock=clock)
    r = await cons.run()
    assert r["changes"] == [] and r["run_id"].startswith("c_") and r["dry_run"] is False
    assert model.prompts == []
    assert mem.state() == HeadState()


# -- 되돌리기·미리 보기 -------------------------------------------------------------------------------------------
def _scenario(mem, clock, seed):
    pid = seed.project("보고")
    tid = seed.topic(pid, "주간 보고")
    seed.user(tid, "보고서는 금요일", ["atlas"])
    seed.agent(tid, "atlas", "네")
    clock.advance(DAY)
    seed.user(tid, "금요일 보고 잊지 말기", ["atlas"])
    old = mem.add(kind="open_item", line="오래된 남은 일", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    clock.advance(31 * DAY)
    seed.user(tid, "새 글", ["atlas"])
    d1 = mem.add(kind="decision", line="금요일 보고", body="원래 본문", keywords=("보고",), project_id=pid, topic_id=tid,
                 sources=(src(tid, 1, 2),))
    d2 = mem.add(kind="decision", line="보고는 금요일", project_id=pid, topic_id=tid, sources=(src(tid, 3, 3),))
    model = FakeModel(
        ops({"op": "merge", "keep": d1.id, "drop": [d2.id], "line": "보고서는 금요일", "body": "합침", "keywords": []},
            {"op": "conflict", "ids": [d1.id, old.id], "line": "모순", "body": ""},
            {"op": "user_fact", "line": "금요일 보고를 챙긴다", "body": "",
             "evidence": [{"topic_id": tid, "seq": 1}, {"topic_id": tid, "seq": 3}]},
            {"op": "project_summary", "project_id": pid, "line": "보고 프로젝트", "body": ""}),
        verdicts((1, True), (2, True), (3, True)))
    return pid, tid, old, d1, d2, model


@async_test
async def test_revert_restores_state_before_run(mem, clock, seed):
    pid, tid, old, d1, d2, model = _scenario(mem, clock, seed)
    cons, _, _ = make(mem, model=model, clock=clock)
    def view(i):
        x = mem.get(i)
        return None if x is None else (x.line, x.body, x.keywords, x.status, x.valid_to, x.superseded_by, mem.sources(i))
    before = {i: view(i) for i in (old.id, d1.id, d2.id)}
    clock.advance(60)
    r = await cons.run()
    assert [c["action"] for c in r["changes"]] == ["stale", "merge", "conflict", "promote", "project_summary"]
    new_ids = [c["memory_id"] for c in r["changes"][2:]]
    assert all(mem.get(i) is not None for i in new_ids)
    assert mem.runs(5) == [r["run_id"]]

    out = cons.revert(r["run_id"])
    assert out == {"run_id": r["run_id"], "reverted": 6}
    assert {i: view(i) for i in (old.id, d1.id, d2.id)} == before
    assert all(mem.get(i) is None for i in new_ids)
    with pytest.raises(KeyError):
        cons.revert("c_unknown")


@async_test
async def test_revert_only_recent_runs(mem, clock):
    cons, _, _ = make(mem, clock=clock)
    run_ids = []
    for n in range(6):
        mem.add(kind="decision", line=f"결정 {n}")
        clock.advance(31 * DAY)
        run_ids.append((await cons.run())["run_id"])
    assert mem.runs(10) == list(reversed(run_ids[1:]))   # 가장 오래된 실행의 run_id는 비워졌다
    with pytest.raises(KeyError):
        cons.revert(run_ids[0])
    assert cons.revert(run_ids[-1])["reverted"] >= 1


@async_test
async def test_dry_run_reports_without_changing_store(mem, clock, seed):
    pid, tid, old, d1, d2, model = _scenario(mem, clock, seed)
    job = mem.enqueue("summarize", tid)
    mem.claim()
    mem.finish(job.id)
    clock.advance(60 * DAY)                                # old는 91일, d1·d2는 60일
    cons, _, _ = make(mem, model=model, clock=clock)
    before = snapshot_all(mem)
    r = await cons.run(dry_run=True)
    assert r["dry_run"] is True
    assert r["changes"] == [
        {"action": "stale", "memory_id": d2.id, "kind": "decision", "line": "보고는 금요일"},
        {"action": "stale", "memory_id": d1.id, "kind": "decision", "line": "금요일 보고"},
        {"action": "archive", "memory_id": old.id, "kind": "open_item", "line": "오래된 남은 일"},
        {"action": "merge", "memory_id": d1.id, "kind": "decision", "line": "보고서는 금요일"},
        {"action": "promote", "memory_id": None, "kind": "user_fact", "line": "금요일 보고를 챙긴다"},
        {"action": "project_summary", "memory_id": None, "kind": "project_summary", "line": "보고 프로젝트"},
    ]
    assert len(model.prompts) == 2                         # 미리 보기도 같은 판정(원문 대조 포함)
    # 보관 판정된 항목은 물음에 넣지 않는다(그래서 그 항목과의 모순은 버려졌다)
    assert old.id not in model.prompts[0]
    assert snapshot_all(mem) == before
    assert mem.state().last_consolidated_at is None
    assert mem.runs(5) == []
    assert mem.job(job.id) is not None                     # 보존 정리도 하지 않는다


# -- 자동 실행 조건 -----------------------------------------------------------------------------------------------
def test_due_conditions(mem, clock, seed):
    scope = FakeScope(head="")
    cons = Consolidator(mem, scope, FakeModel(), FakeSummarizer(mem), clock=clock, clean=fake_clean)
    assert cons.due() is False                             # 헤드 없음
    scope.h = "mira"
    assert cons.due() is True                              # 실행 기록도 활동도 없음

    mem.save_state(HeadState(profile="mira", last_consolidated_at=format_ts(clock.now())))
    clock.advance(24 * 3600 - 1)
    assert cons.due() is False
    clock.advance(1)
    assert cons.due() is True

    pid = seed.project("p")
    tid = seed.topic(pid, "t")
    mid = seed.user(tid, "안녕", ["atlas"])
    seed.delivery(mid, seed.session(tid, "atlas"))         # 지금 전달이 만들어졌다
    clock.advance(30 * 60 - 1)
    assert cons.due() is False
    clock.advance(1)
    assert cons.due() is True

    st = mem.state()
    mem.save_state(replace(st, paused_until="2099-01-01T00:00:00Z", pause_reason="rate_limit"))
    assert cons.due() is False                             # 일시 정지
    mem.save_state(replace(st, paused_until=None, pause_reason="memory_profile_missing"))
    assert cons.due() is False                             # 사유가 풀릴 때까지 정지
    mem.save_state(replace(st, paused_until="2026-01-01T00:00:00Z", pause_reason="rate_limit"))
    assert cons.due() is True                              # 정지 시각이 지났다


# -- 전체 재요약 --------------------------------------------------------------------------------------------------
@async_test
async def test_resummarize_only_topics_over_threshold(mem, clock, seed):
    pid = seed.project("p")
    t1, t2, t3, t4 = (seed.topic(pid, f"주제{n}") for n in range(1, 5))
    for t in (t1, t2, t3, t4):
        seed.user(t, "가" * 10000, ["atlas"])
        seed.agent(t, "atlas", "나" * 10000)
        seed.user(t, "다" * 10000, ["atlas"])
    sums = {}
    for t, n, confirmed in ((t1, 21, False), (t2, 20, False), (t3, 30, True), (t4, 25, False)):
        s = mem.add(kind="topic_summary", line=f"요약 {t}", project_id=pid, topic_id=t, user_confirmed=confirmed,
                    sources=(src(t, 1, 3),))
        mem.update(s.id, rewrites=n)
        sums[t] = s.id
    model = FakeModel(by=lambda p: ("ok" if t1 in p else "형식 아님") if p.startswith("SUMMARIZE") else None)
    cons, _, summ = make(mem, model=model, clock=clock)
    r = await cons.run()
    # 최근 갱신 순: t4가 먼저(형식 오류로 첫 묶음에서 멈춤), t1은 두 묶음
    assert [(t, seqs, full) for t, seqs, _, full in summ.prompts] == [(t4, [1, 2], True), (t1, [1, 2], True), (t1, [3], False)]
    assert summ.applied == [(t1, src(t1, 1, 3), True, r["run_id"])]    # 저장은 끝까지 읽은 뒤 한 번
    assert r["changes"] == [{"action": "resummarize", "memory_id": sums[t1], "kind": "topic_summary", "line": "다시 쓴 요약"}]
    assert mem.get(sums[t4]).rewrites == 25                # 형식 오류: 그 주제만 건너뜀
    assert mem.get(sums[t3]).version == 2                  # 사용자 확인: 손대지 않음
    assert [e.reason for e in mem.run_entries(r["run_id"])] == ["resummarize"]
    assert [p.startswith("SUMMARIZE") for p in model.prompts] == [False, True, True, True]   # 모델 단계가 먼저


def _long_topic(mem, seed, pid, title="긴 주제"):
    """두 묶음으로 나뉘는 주제(#1·#2, #3)와 재요약할 때가 된 요약. (주제 id, 요약 id)."""
    tid = seed.topic(pid, title)
    seed.user(tid, "가" * 10000, ["atlas"])
    seed.agent(tid, "atlas", "나" * 10000)
    seed.user(tid, "다" * 10000, ["atlas"])
    s = mem.add(kind="topic_summary", line=f"{title} 옛 요약", body="옛 본문", keywords=("옛말",), project_id=pid, topic_id=tid,
                sources=(src(tid, 1, 3),))
    mem.update(s.id, rewrites=HEAD_RESUMMARIZE_AFTER_REWRITES + 1)
    return tid, s.id


def _upsert(line, body="본문"):
    return {"op": "upsert_summary", "line": line, "body": body, "keywords": ["새말"]}


NO_OPS = '{"ops": []}'


@async_test
async def test_resummarize_saves_only_the_final_summary_once(mem, clock, seed):
    pid = seed.project("p")
    tid, sid = _long_topic(mem, seed, pid)
    todo = mem.add(kind="open_item", line="남은 일", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    model = FakeModel(NO_OPS,
                      ops(_upsert("앞 묶음 요약", "앞 묶음 본문"), {"op": "add_decision", "line": "다시 적은 결정", "body": ""},
                          {"op": "add_record", "line": "다시 적은 기록", "body": ""}),
                      ops(_upsert("전체 요약", "전체 본문"), {"op": "close_item", "target": todo.id}))
    cons = Consolidator(mem, FakeScope(), model, Summarizer(mem, fake_clean), clock=clock, clean=fake_clean)
    r = await cons.run()

    second = model.prompts[2]                              # 둘째 묶음은 저장된 옛 요약이 아니라 앞 묶음의 요약을 이어 쓴다
    assert "[현재 요약]\n앞 묶음 요약\n앞 묶음 본문\n" in second and "옛 요약" not in second
    assert r["changes"] == [{"action": "resummarize", "memory_id": sid, "kind": "topic_summary", "line": "전체 요약"}]
    it = mem.get(sid)
    assert (it.line, it.body, it.keywords, it.rewrites) == ("전체 요약", "전체 본문", ("새말",), 0)
    assert mem.sources(sid) == (src(tid, 1, 3),)
    assert [(e.memory_id, e.reason) for e in mem.run_entries(r["run_id"])] == [(sid, "resummarize")]
    # 재요약은 요약만 쓴다: 결정·기록을 다시 적거나 남은 일을 닫지 않는다
    assert mem.count(kinds=("decision", "record"), statuses=STATUSES) == 0
    assert mem.get(todo.id) == todo


@async_test
async def test_resummarize_keeps_draft_when_later_chunk_has_nothing_to_change(mem, clock, seed):
    tid, sid = _long_topic(mem, seed, seed.project("p"))
    model = FakeModel(NO_OPS, ops(_upsert("앞 묶음 요약")), ops({"op": "noop"}))
    cons = Consolidator(mem, FakeScope(), model, Summarizer(mem, fake_clean), clock=clock, clean=fake_clean)
    await cons.run()
    assert (mem.get(sid).line, mem.get(sid).rewrites, mem.sources(sid)) == ("앞 묶음 요약", 0, (src(tid, 1, 3),))


@pytest.mark.parametrize("second", [ModelError("hermes_error"), ModelError("hermes_unavailable"), "형식 아님"])
@async_test
async def test_resummarize_failure_in_second_chunk_keeps_old_summary(mem, clock, seed, second):
    _long_topic(mem, seed, seed.project("p"))
    model = FakeModel(NO_OPS, ops(_upsert("앞 묶음 요약"), {"op": "add_decision", "line": "결정", "body": ""}), second)
    cons = Consolidator(mem, FakeScope(), model, Summarizer(mem, fake_clean), clock=clock, clean=fake_clean)
    before = snapshot_all(mem)
    clock.advance(60)
    r = await cons.run()
    assert len(model.prompts) == 3
    assert r["changes"] == []
    assert snapshot_all(mem)[0] == before[0]               # 요약의 글·출처·이력·판 번호까지 그대로
    assert mem.state().last_consolidated_at == "2026-01-01T00:01:00Z"


@pytest.mark.parametrize("change", ["deleted", "rewritten"])
@async_test
async def test_resummarize_does_not_save_over_what_changed_meanwhile(mem, clock, seed, change):
    tid, sid = _long_topic(mem, seed, seed.project("p"))
    summarizer = Summarizer(mem, fake_clean)

    def by(prompt):
        if "[대화 전체]" not in prompt and "[새 대화]" not in prompt:
            return None                                    # 모델 단계
        if "[대화 전체]" in prompt:
            if change == "deleted":
                mem.store.run("DELETE FROM topics WHERE id = ?", (tid,))
            else:
                topic, msgs = mem.topic(tid), mem.messages(tid)
                summarizer.apply(topic, summarizer.parse(ops(_upsert("그새 쓴 요약"))), src(tid, msgs[-1].seq, msgs[-1].seq))
        return ops(_upsert("다시 쓴 요약"))

    cons = Consolidator(mem, FakeScope(), FakeModel(by=by), summarizer, clock=clock, clean=fake_clean)
    clock.advance(60)
    r = await cons.run()
    assert r["changes"] == [] and mem.state().last_consolidated_at == "2026-01-01T00:01:00Z"
    now = mem.get(sid)
    assert now is None if change == "deleted" else now.line == "그새 쓴 요약"


@async_test
async def test_topic_that_always_fails_to_resummarize_does_not_fail_the_run(mem, clock, seed):
    pid = seed.project("p")
    good, good_id = _long_topic(mem, seed, pid, "되는 주제")
    clock.advance(60)
    bad, bad_id = _long_topic(mem, seed, pid, "안 되는 주제")
    old = mem.get(bad_id)

    def by(prompt):
        if "[대화 전체]" not in prompt and "[새 대화]" not in prompt:
            return None                                    # 모델 단계
        return "형식 아님" if "안 되는 주제" in prompt else ops(_upsert("다시 쓴 요약"))

    model = FakeModel(by=by)
    cons = Consolidator(mem, FakeScope(), model, Summarizer(mem, fake_clean), clock=clock, clean=fake_clean)
    r = await cons.run()
    assert [(c["action"], c["memory_id"]) for c in r["changes"]] == [("resummarize", good_id)]
    assert mem.state().last_consolidated_at == "2026-01-01T00:01:00Z" and cons.due() is False
    model.prompts.clear()
    clock.advance(DAY)
    assert cons.due() is True
    assert (await cons.run())["changes"] == []             # 다음 날 다시 해 보고, 또 실패해도 정리 시간은 성공이다
    assert len(model.prompts) == 2 and "안 되는 주제" in model.prompts[1]
    assert mem.state().last_consolidated_at == "2026-01-02T00:01:00Z"
    assert mem.get(bad_id) == old


# -- 보존 정리 ----------------------------------------------------------------------------------------------------
@async_test
async def test_retention_trims_history_and_jobs(mem, clock):
    item = mem.add(kind="decision", line="여러 번 고친 결정")
    for n in range(12):
        mem.update(item.id, body=f"판 {n}")
    job = mem.enqueue("summarize", "t")
    mem.claim()
    mem.finish(job.id)
    fresh = mem.enqueue("summarize", "u")
    clock.advance(31 * DAY)
    mem.claim()
    mem.finish(fresh.id)
    cons, _, _ = make(mem, clock=clock)
    r = await cons.run()
    assert [c["action"] for c in r["changes"]] == ["stale"]
    assert len(mem.history(item.id)) == 10
    assert mem.job(job.id) is None and mem.job(fresh.id) is not None
    assert mem.state().last_consolidated_at == "2026-02-01T00:00:00Z"


# -- 모델 단계의 실패 ----------------------------------------------------------------------------------------------
@async_test
async def test_model_stage_failure_fails_the_run_and_keeps_rule_stage(mem, clock, seed):
    a = mem.add(kind="decision", line="오래된 결정")
    b = mem.add(kind="decision", line="다른 결정")
    mem.save_state(HeadState(profile="mira", last_consolidated_at="2026-01-01T00:00:00Z"))
    clock.advance(30 * DAY)
    mem.touch([b.id])
    _, sid = _long_topic(mem, seed, seed.project("p"))
    model = FakeModel("형식 아님", "```text\n{}\n```")
    cons, _, summ = make(mem, model=model, clock=clock)
    with pytest.raises(FormatError):
        await cons.run()
    assert len(model.prompts) == 2 and model.prompts[1].startswith("앞의 답은 형식이 맞지 않습니다")
    assert mem.get(a.id).status == "stale"

    model.answers = [ModelError("hermes_error")]
    with pytest.raises(ModelError) as ei:
        await cons.run()
    assert ei.value.code == "hermes_error"
    assert summ.prompts == [] and mem.get(sid).version == 2                # 재요약은 시작하지 않았다
    assert mem.state().last_consolidated_at == "2026-01-01T00:00:00Z"      # 성공했을 때만 적는다
    assert cons.due() is True


@pytest.mark.parametrize("answer, error", [(ModelError("hermes_unavailable"), ModelError), ("형식 아님", FormatError)])
@async_test
async def test_check_failure_fails_the_run_without_applying_changes(mem, clock, conv, answer, error):
    pid, tid = conv
    d1 = mem.add(kind="decision", line="금요일 발송", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    d2 = mem.add(kind="decision", line="금요일에 발송", project_id=pid, topic_id=tid, sources=(src(tid, 3, 4),))
    model = FakeModel(ops({"op": "merge", "keep": d1.id, "drop": [d2.id], "line": "합친 결정", "body": ""},
                          {"op": "link", "from": d1.id, "to": d2.id, "note": "n"}), answer)
    cons, _, _ = make(mem, model=model, clock=clock)
    before = snapshot_all(mem)
    with pytest.raises(error):
        await cons.run()
    assert len(model.prompts) == 2
    assert snapshot_all(mem) == before                     # 기억도 last_consolidated_at도 그대로


@async_test
async def test_fenced_answer_and_retry_success(mem, clock, conv):
    pid, tid = conv
    d1 = mem.add(kind="decision", line="하나", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    d2 = mem.add(kind="decision", line="둘", project_id=pid, topic_id=tid, sources=(src(tid, 1, 2),))
    answer = "```json\n" + ops({"op": "link", "from": d1.id, "to": d2.id, "note": "n"}) + "\n```"
    model = FakeModel('{"ops": [{"op": "unknown"}]}', answer)
    cons, _, _ = make(mem, model=model, clock=clock)
    r = await cons.run()
    assert r["changes"] == [{"action": "link", "memory_id": d1.id, "kind": "decision", "line": "하나"}]
    assert MemoryLink(d1.id, d2.id, "related", "n") in mem.links(d1.id)
