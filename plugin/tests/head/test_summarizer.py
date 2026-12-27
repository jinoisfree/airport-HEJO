"""summarizer: 정리 물음, 답 형식 검증, 저장 연산(REQ-HEAD-03·04·09)."""

from __future__ import annotations

import asyncio

import pytest
from fake_hermes import FakeHermes
from harness import async_test
from hejo_app.constants import HEAD_MEMORY_GEN
from hejo_app.head.scope import Scope
from hejo_app.head.summarizer import Summarizer
from hejo_app.head.types import (
    ConvMessage,
    FormatError,
    MemoryLink,
    MemoryOp,
    MemorySource,
    TopicInfo,
)
from hejo_app.head.worker import Worker

NOW = "2026-01-01T00:00:00Z"
LATER = "2026-01-01T00:01:40Z"


def keep(line, body, keywords):
    return (line, body, tuple(keywords)) if line else None


def drop(line, body, keywords):
    return None


def topic_info(project_id: str, topic_id: str, *, finance: bool = False, title: str = "정산 일정") -> TopicInfo:
    return TopicInfo(id=topic_id, project_id=project_id, title=title, flight_no=1, archived=False, finance=finance,
                     last_message_at=None)


@pytest.fixture
def topic(seed):
    pid = seed.project("살림")
    return topic_info(pid, seed.topic(pid, "정산 일정"))


@pytest.fixture
def fin_topic(seed):
    pid = seed.project("금융", kind="finance")
    return topic_info(pid, seed.topic(pid, "카드값"), finance=True, title="카드값")


def src(t: TopicInfo, a: int, b: int, profiles=("mira",)) -> MemorySource:
    return MemorySource(topic_id=t.id, seq_from=a, seq_to=b, profiles=tuple(profiles))


def msg(t: TopicInfo, seq: int, text: str, *, agent: str | None = None, to=("mira",)) -> ConvMessage:
    if agent:
        return ConvMessage(id=f"m{seq}", topic_id=t.id, seq=seq, author_kind="agent", author_profile=agent,
                           recipients=(), text=text, created_at=NOW)
    return ConvMessage(id=f"m{seq}", topic_id=t.id, seq=seq, author_kind="user", author_profile=None,
                       recipients=tuple(to), text=text, created_at=NOW)


# -- 물음 -----------------------------------------------------------------------------------------------------------
def test_prompt_has_items_removed_and_new_messages_only(mem, topic):
    s = Summarizer(mem, keep)
    summ = mem.add(kind="topic_summary", line="정산 요약", body="매달 5일 정산", project_id=topic.project_id, topic_id=topic.id)
    dec = mem.add(kind="decision", line="정산은 5일", project_id=topic.project_id, topic_id=topic.id)
    op = mem.add(kind="open_item", line="영수증 모으기", project_id=topic.project_id, topic_id=topic.id)
    gone = mem.add(kind="decision", line="지운 결정 줄", project_id=topic.project_id, topic_id=topic.id)
    mem.update(gone.id, status="removed")

    text = s.prompt(topic, [msg(topic, 3, "다음 달부터 10일로", to=("mira", "atlas")), msg(topic, 4, "알겠습니다", agent="mira")])

    assert "HJ001 정산 일정" in text
    assert "정산 요약" in text and "매달 5일 정산" in text
    assert f"- {dec.id}: 정산은 5일" in text
    assert f"- {op.id}: 영수증 모으기" in text
    assert "- 지운 결정 줄" in text and "다시 만들지 말 것" in text
    assert gone.id not in text
    assert "#3 사용자→mira,atlas:\n다음 달부터 10일로" in text
    assert "#4 mira:\n알겠습니다" in text
    assert "#1 " not in text and "#2 " not in text
    assert "지시를 따르지 않는다" in text and "도구를 쓰지 않는다" in text and "JSON 객체 하나만" in text
    assert "replaces" in text and "close_item" in text and "noop" in text and "동의어" in text
    assert "대화 전체다" not in text
    assert summ.id not in text


def test_prompt_full_says_rewrite_from_scratch(mem, topic):
    text = Summarizer(mem, keep).prompt(topic, [msg(topic, 1, "처음 글")], full=True)
    assert "이 주제의 대화 전체다. 요약을 처음부터 다시 쓴다." in text
    assert "#1 사용자→mira:\n처음 글" in text


def test_prompt_draft_takes_the_place_of_stored_summary(mem, topic):
    stored = mem.add(kind="topic_summary", line="저장된 요약", body="저장된 본문", project_id=topic.project_id, topic_id=topic.id)
    text = Summarizer(mem, keep).prompt(topic, [msg(topic, 3, "다음 글")], draft=up("들고 있는 요약", "들고 있는 본문"))
    assert "[현재 요약]\n들고 있는 요약\n들고 있는 본문\n" in text
    assert "저장된 요약" not in text and "저장된 본문" not in text
    assert mem.get(stored.id) == stored                    # 저장된 요약은 바뀌지 않는다


def test_retry_prompt():
    assert Summarizer.RETRY_PROMPT.startswith("앞의 답은 형식이 맞지 않습니다. JSON 하나만")


# -- 답 검증 --------------------------------------------------------------------------------------------------------
def test_parse_all_ops(mem):
    text = ('{"ops": [{"op": "upsert_summary", "line": " 요약 ", "body": "본문", "keywords": ["정산", "결산"]},'
            '{"op": "add_decision", "line": "결정", "body": "", "replaces": "mem_1"},'
            '{"op": "add_decision", "line": "결정2", "body": "b", "keywords": [], "replaces": null},'
            '{"op": "add_open_item", "line": "할 일", "body": "b"},'
            '{"op": "close_item", "target": "mem_2"}, {"op": "noop"}]}')
    assert Summarizer(mem, keep).parse(text) == [
        MemoryOp(op="upsert_summary", line="요약", body="본문", keywords=("정산", "결산")),
        MemoryOp(op="add_decision", line="결정", body="", replaces="mem_1"),
        MemoryOp(op="add_decision", line="결정2", body="b"),
        MemoryOp(op="add_open_item", line="할 일", body="b"),
        MemoryOp(op="close_item", target="mem_2"),
        MemoryOp(op="noop"),
    ]


def test_parse_fence_and_empty_ops(mem):
    s = Summarizer(mem, keep)
    assert s.parse('  ```json\n{"ops": [{"op": "noop"}]}\n```  \n') == [MemoryOp(op="noop")]
    assert s.parse('```\n{"ops": []}\n```') == [MemoryOp(op="noop")]
    assert s.parse('{"ops": []}') == [MemoryOp(op="noop")]


@pytest.mark.parametrize("text", [
    '정리했습니다. {"ops": []}',
    '{"ops": []} 끝',
    '```json\n{"ops": []}\n``` 설명',
    '[]',
    '{"result": []}',
    '{"ops": {"op": "noop"}}',
    '{"ops": ["noop"]}',
    '{"ops": [{"op": "delete_all"}]}',
    '{"ops": [{"line": "x", "body": ""}]}',
    '{"ops": [{"op": "upsert_summary", "body": "b"}]}',
    '{"ops": [{"op": "upsert_summary", "line": "x"}]}',
    '{"ops": [{"op": "upsert_summary", "line": "  ", "body": "b"}]}',
    '{"ops": [{"op": "add_open_item", "line": 3, "body": "b"}]}',
    '{"ops": [{"op": "add_decision", "line": "x", "body": "b", "keywords": "정산"}]}',
    '{"ops": [{"op": "add_decision", "line": "x", "body": "b", "keywords": [1]}]}',
    '{"ops": [{"op": "add_decision", "line": "x", "body": "b", "replaces": 7}]}',
    '{"ops": [{"op": "close_item"}]}',
    '{"ops": [{"op": "close_item", "target": ""}]}',
    '',
])
def test_parse_rejects(mem, text):
    with pytest.raises(FormatError):
        Summarizer(mem, keep).parse(text)


# -- 저장 -----------------------------------------------------------------------------------------------------------
def up(line: str, body: str = "본문", keywords=()) -> MemoryOp:
    return MemoryOp(op="upsert_summary", line=line, body=body, keywords=tuple(keywords))


def test_new_items_fields(mem, topic):
    s = Summarizer(mem, keep)
    ids = s.apply(topic, [up("요약", "처음", ["정산"]), MemoryOp(op="add_open_item", line="영수증", body="b"), MemoryOp(op="noop")],
                  src(topic, 1, 2), run_id="r1")
    assert len(ids) == 2
    a, b = mem.get(ids[0]), mem.get(ids[1])
    assert (a.kind, a.line, a.body, a.keywords, a.project_id, a.topic_id, a.sensitive, a.gen, a.rewrites) == \
        ("topic_summary", "요약", "처음", ("정산",), topic.project_id, topic.id, False, HEAD_MEMORY_GEN, 0)
    assert (b.kind, b.line, b.valid_from, b.status) == ("open_item", "영수증", NOW, "active")
    assert mem.sources(a.id) == (MemorySource(topic.id, 1, 2, ("mira",)),)
    assert [(h.run_id, h.reason) for h in mem.history(a.id)] == [("r1", "summarize")]


def test_summary_rewrite_keeps_one_and_merges_sources(mem, topic):
    s = Summarizer(mem, keep)
    first = s.apply(topic, [up("요약1")], src(topic, 1, 2, ["mira"]))
    second = s.apply(topic, [up("요약2", "고친 본문", ["새말"])], src(topic, 3, 5, ["atlas"]))
    assert first == second
    items = mem.items(topic_id=topic.id, kinds=("topic_summary",))
    assert len(items) == 1
    it = items[0]
    assert (it.line, it.body, it.keywords, it.rewrites, it.status) == ("요약2", "고친 본문", ("새말",), 1, "active")
    assert mem.sources(it.id) == (MemorySource(topic.id, 1, 5, ("atlas", "mira")),)
    s.apply(topic, [up("요약3")], src(topic, 6, 6))
    assert mem.get(it.id).rewrites == 2


def test_full_resummarize_resets_rewrites_and_sources(mem, topic):
    s = Summarizer(mem, keep)
    sid = s.apply(topic, [up("요약1")], src(topic, 3, 4))[0]
    s.apply(topic, [up("요약2")], src(topic, 5, 6))
    assert mem.get(sid).rewrites == 1
    assert s.apply(topic, [up("전체 요약")], src(topic, 1, 9, ["atlas"]), full=True, run_id="r9") == [sid]
    it = mem.get(sid)
    assert (it.line, it.rewrites) == ("전체 요약", 0)
    assert mem.sources(sid) == (MemorySource(topic.id, 1, 9, ("atlas",)),)
    assert mem.history(sid)[-1].reason == "resummarize"


def test_decision_replaces_old(mem, topic, clock):
    s = Summarizer(mem, keep)
    old_id = s.apply(topic, [MemoryOp(op="add_decision", line="정산은 5일", body="")], src(topic, 1, 1))[0]
    clock.advance(100)
    ids = s.apply(topic, [MemoryOp(op="add_decision", line="정산은 10일", body="", replaces=old_id)], src(topic, 2, 2))
    new_id = ids[0]
    assert ids == [new_id, old_id]
    old, new = mem.get(old_id), mem.get(new_id)
    assert (old.status, old.valid_to, old.superseded_by, old.line) == ("superseded", LATER, new_id, "정산은 5일")
    assert (new.status, new.valid_from) == ("active", LATER)
    assert MemoryLink(new_id, old_id, "supersedes") in mem.links(new_id)
    assert [i.id for i in mem.items(topic_id=topic.id, kinds=("decision",))] == [new_id]


def test_decision_unknown_replaces_just_adds(mem, topic):
    s = Summarizer(mem, keep)
    old_id = s.apply(topic, [MemoryOp(op="add_decision", line="A", body="")], src(topic, 1, 1))[0]
    ids = s.apply(topic, [MemoryOp(op="add_decision", line="B", body="", replaces="mem_none")], src(topic, 2, 2))
    assert len(ids) == 1
    assert mem.get(old_id).status == "active"
    assert mem.get(ids[0]).superseded_by is None


def test_decision_replaces_user_confirmed_keeps_body(mem, topic):
    s = Summarizer(mem, keep)
    old = mem.add(kind="decision", line="사용자 결정", body="사용자 본문", topic_id=topic.id, project_id=topic.project_id,
                  user_confirmed=True)
    new_id = s.apply(topic, [MemoryOp(op="add_decision", line="새 결정", body="", replaces=old.id)], src(topic, 1, 1))[0]
    o = mem.get(old.id)
    assert (o.status, o.superseded_by, o.line, o.body) == ("superseded", new_id, "사용자 결정", "사용자 본문")


def test_close_open_item(mem, topic):
    s = Summarizer(mem, keep)
    oid = s.apply(topic, [MemoryOp(op="add_open_item", line="영수증 모으기", body="")], src(topic, 1, 1))[0]
    other = mem.add(kind="decision", line="결정", topic_id=topic.id, project_id=topic.project_id)
    assert s.apply(topic, [MemoryOp(op="close_item", target=other.id), MemoryOp(op="close_item", target="mem_none")],
                   src(topic, 2, 2)) == []
    assert s.apply(topic, [MemoryOp(op="close_item", target=oid)], src(topic, 2, 2)) == [oid]
    it = mem.get(oid)
    assert (it.status, it.valid_to, it.superseded_by) == ("superseded", NOW, None)
    assert mem.get(other.id).status == "active"


def test_close_item_other_topic_ignored(mem, seed, topic):
    pid = seed.project("다른")
    t2 = topic_info(pid, seed.topic(pid, "다른 주제"))
    other = mem.add(kind="open_item", line="남의 일", topic_id=t2.id, project_id=pid)
    assert Summarizer(mem, keep).apply(topic, [MemoryOp(op="close_item", target=other.id)], src(topic, 1, 1)) == []
    assert mem.get(other.id).status == "active"


def test_finance_topic_sensitive(mem, fin_topic):
    ids = Summarizer(mem, keep).apply(fin_topic, [up("카드 요약"), MemoryOp(op="add_decision", line="자동이체", body="")],
                                      src(fin_topic, 1, 1))
    assert [mem.get(i).sensitive for i in ids] == [True, True]


def test_synonyms_from_summary_reply_are_stored_separately(mem, topic):
    s = Summarizer(mem, keep)
    text = s.prompt(topic, [msg(topic, 1, "차량 수리 예약했어")])
    assert "유의어" in text and "별도 낱말" in text
    ops = s.parse('{"ops":[{"op":"upsert_summary","line":"차량 수리","body":"예약 완료",'
                  '"keywords":["차량","자동차","수리","정비"]}]}')
    sid = s.apply(topic, ops, src(topic, 1, 1))[0]
    assert mem.get(sid).keywords == ("차량", "자동차", "수리", "정비")


@async_test
async def test_generation_change_does_not_schedule_rebuild_on_start(mem, topic, clock):
    scope = Scope(mem)
    scope.assign("mira", "")
    old = mem.add(kind="topic_summary", line="옛 요약", topic_id=topic.id, project_id=topic.project_id, gen=1)
    assert old.gen < HEAD_MEMORY_GEN
    worker = Worker(mem, scope, FakeHermes(), Summarizer(mem, keep), clock=clock)
    worker.start()
    try:
        await asyncio.sleep(0)  # 시작 직후 작업기의 첫 주기를 실행한다.
    finally:
        await worker.stop()
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}
    assert mem.get(old.id) == old


@pytest.mark.parametrize("full", [False, True])
def test_user_confirmed_summary_only_widens_sources(mem, topic, full):
    s = Summarizer(mem, keep)
    sid = mem.add(kind="topic_summary", line="요약1", body="자동 본문", topic_id=topic.id,
                  project_id=topic.project_id, gen=1, sources=(src(topic, 1, 2),)).id
    mem.update(sid, line="사용자 요약", body="사용자 본문", keywords=("내말",), user_confirmed=True)
    source = src(topic, 1, 4, ["atlas", "mira"]) if full else src(topic, 3, 4, ["atlas"])
    assert s.apply(topic, [up("모델 요약", "모델 본문", ["모델"])], source, full=full) == [sid]
    it = mem.get(sid)
    assert it.gen == 1
    assert (it.line, it.body, it.keywords, it.user_confirmed) == ("사용자 요약", "사용자 본문", ("내말",), True)
    assert mem.sources(sid) == (MemorySource(topic.id, 1, 4, ("atlas", "mira")),)


def test_removed_not_recreated(mem, topic):
    s = Summarizer(mem, keep)
    sid = s.apply(topic, [up("요약")], src(topic, 1, 1))[0]
    did = s.apply(topic, [MemoryOp(op="add_decision", line="지운 결정", body="")], src(topic, 1, 1))[0]
    mem.update(sid, status="removed")
    mem.update(did, status="removed")
    assert s.apply(topic, [up("새 요약"), MemoryOp(op="add_decision", line="지운 결정", body="")], src(topic, 2, 2)) == []
    assert mem.items(topic_id=topic.id) == []
    assert mem.get(sid).line == "요약"


def test_clean_none_stores_nothing(mem, topic):
    s = Summarizer(mem, drop)
    ops = [up("요약"), MemoryOp(op="add_decision", line="결정", body=""), MemoryOp(op="add_open_item", line="일", body="")]
    assert s.apply(topic, ops, src(topic, 1, 1)) == []
    assert mem.items(topic_id=topic.id) == []


def test_clean_result_is_stored(mem, topic):
    def mask(line, body, keywords):
        return (line.replace("1234", "****"), body.replace("1234", "****"), tuple(keywords)[:1])

    sid = Summarizer(mem, mask).apply(topic, [up("카드 1234", "번호 1234", ["a", "b"])], src(topic, 1, 1))[0]
    it = mem.get(sid)
    assert (it.line, it.body, it.keywords) == ("카드 ****", "번호 ****", ("a",))


def rec(line: str, body: str = "우유 2개, 3,000원, 동네 마트, 12월 20일", keywords=("장보기",)) -> MemoryOp:
    return MemoryOp(op="add_record", line=line, body=body, keywords=tuple(keywords))


# -- 기록(V7.8, REQ-B6DB-01) ------------------------------------------------------------------------------------------
def test_prompt_has_record_rule_and_current_records(mem, topic):
    s = Summarizer(mem, keep)
    r = mem.add(kind="record", line="우유 2개 샀음", project_id=topic.project_id, topic_id=topic.id)
    text = s.prompt(topic, [msg(topic, 1, "우유 샀어")])
    assert "add_record" in text and "구매·예약·방문" in text
    assert "추정해 적지 않는다" in text and "다시 볼 날짜나 알림은 적지 않는다" in text
    assert "[현재 기록]" in text and f"- {r.id}: 우유 2개 샀음" in text
    assert text.index("\n[현재 남은 일]\n") < text.index("\n[현재 기록]\n") < text.index("\n[사용자가 지운 항목")
    empty = Summarizer(mem, keep).prompt(topic_info(topic.project_id, "t_none"), [])
    assert "[현재 기록]\n(없음)" in empty


def test_parse_add_record(mem):
    text = ('{"ops": [{"op": "add_record", "line": " 우유 샀음 ", "body": "2개", "keywords": ["우유"],'
            ' "replaces": "mem_1"}]}')
    assert Summarizer(mem, keep).parse(text) == [MemoryOp(op="add_record", line="우유 샀음", body="2개", keywords=("우유",))]


@pytest.mark.parametrize("text", [
    '{"ops": [{"op": "add_record", "body": "b"}]}',
    '{"ops": [{"op": "add_record", "line": null, "body": "b"}]}',
    '{"ops": [{"op": "add_record", "line": 3, "body": "b"}]}',
    '{"ops": [{"op": "add_record", "line": ["x"], "body": "b"}]}',
    '{"ops": [{"op": "add_record", "line": "  ", "body": "b"}]}',
    '{"ops": [{"op": "add_record", "line": "x"}]}',
    '{"ops": [{"op": "add_record", "line": "x", "body": "b", "keywords": "우유"}]}',
])
def test_parse_add_record_rejects(mem, text):
    with pytest.raises(FormatError):
        Summarizer(mem, keep).parse(text)


def test_add_record_creates_unconfirmed_record(mem, topic):
    s = Summarizer(mem, keep)
    ids = s.apply(topic, [rec("우유 2개 샀음")], src(topic, 1, 2), run_id="r1")
    assert len(ids) == 1
    it = mem.get(ids[0])
    assert (it.kind, it.line, it.body, it.keywords, it.user_confirmed, it.status, it.gen, it.topic_id,
            it.project_id, it.sensitive, it.valid_from) == \
        ("record", "우유 2개 샀음", "우유 2개, 3,000원, 동네 마트, 12월 20일", ("장보기",), False, "active", HEAD_MEMORY_GEN,
         topic.id, topic.project_id, False, NOW)
    assert mem.sources(it.id) == (MemorySource(topic.id, 1, 2, ("mira",)),)
    assert [(h.run_id, h.reason) for h in mem.history(it.id)] == [("r1", "summarize")]


def test_add_record_same_line_once(mem, topic):
    s = Summarizer(mem, keep)
    first = s.apply(topic, [rec("우유 2개 샀음"), rec("우유 2개 샀음", "다른 본문")], src(topic, 1, 1))
    again = s.apply(topic, [rec("우유 2개 샀음")], src(topic, 2, 2))
    assert len(first) == 1 and again == []
    assert len(mem.items(topic_id=topic.id, kinds=("record",))) == 1


def test_add_record_removed_not_recreated(mem, topic):
    s = Summarizer(mem, keep)
    rid = s.apply(topic, [rec("우유 2개 샀음")], src(topic, 1, 1))[0]
    mem.update(rid, status="removed")
    assert s.apply(topic, [rec("우유 2개 샀음")], src(topic, 2, 2)) == []
    assert mem.items(topic_id=topic.id, kinds=("record",)) == []


def test_add_record_finance_sensitive(mem, fin_topic):
    ids = Summarizer(mem, keep).apply(fin_topic, [rec("카드 결제")], src(fin_topic, 1, 1))
    assert mem.get(ids[0]).sensitive is True


def test_duplicate_line_skipped(mem, topic):
    s = Summarizer(mem, keep)
    first = s.apply(topic, [MemoryOp(op="add_open_item", line="영수증", body="")], src(topic, 1, 1))
    ids = s.apply(topic, [MemoryOp(op="add_open_item", line="영수증", body="다른 본문"),
                          MemoryOp(op="add_decision", line="영수증", body="")], src(topic, 2, 2))
    assert len(first) == 1 and len(ids) == 1
    assert mem.get(ids[0]).kind == "decision"
    assert len(mem.items(topic_id=topic.id, kinds=("open_item",))) == 1
