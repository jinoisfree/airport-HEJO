"""summarizer: 정리 물음, 답 형식 검증, 저장 연산(REQ-HEAD-03·04·09)."""

from __future__ import annotations

import asyncio
import json

import pytest
from fake_hermes import FakeHermes
from harness import async_test
from hejo_app.constants import HEAD_MEMORY_GEN
from hejo_app.head.scope import Scope
from hejo_app.head.summarizer import _DEV_RULES, DevOp, Summarizer
from hejo_app.head.types import (
    KIND_TOPIC_SUMMARY,
    ConvMessage,
    FormatError,
    MemoryLink,
    MemoryOp,
    MemorySource,
    TopicInfo,
    zone_new,
)
from hejo_app.head.worker import Worker

from .test_worker import Office, office, op, removed_lines  # noqa: F401 - office는 고정 장치다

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


# -- 개발 기억 구역: 표시와 소속(계약 1.9.1절, 계획서 5-2) ---------------------------------------------------------------------------
def write(o: Office, topic_id: str, source: MemorySource, *ops: dict, full: bool = False) -> list[str]:
    """모델의 답 하나를 주제 정리가 저장하는 길 그대로 적는다."""
    text = json.dumps({"ops": list(ops)}, ensure_ascii=False)
    return o.summarizer.apply(o.mem.topic(topic_id), o.summarizer.parse(text), source, full=full)


def test_parse_dev_mark(mem):
    """표시가 없거나 모양이 틀리면 없는 것이고 형식 오류가 아니다(모델 차례가 늘지 않는다)."""
    s = Summarizer(mem, keep)
    for name in ("upsert_summary", "add_decision", "add_open_item", "add_record"):
        fields = {"op": name, "line": "줄", "body": "본문", "keywords": ["말"]}
        plain = MemoryOp(op=name, line="줄", body="본문", keywords=("말",))
        assert s.parse(json.dumps({"ops": [{**fields, "dev": True}]})) == [DevOp(op=name, line="줄", body="본문", keywords=("말",))]
        assert s.parse(json.dumps({"ops": [fields]})) == [plain]
        for wrong in (False, None, "true", 1, [True], {"dev": True}):
            assert s.parse(json.dumps({"ops": [{**fields, "dev": wrong}]})) == [plain], wrong
    assert s.parse('{"ops": [{"op": "close_item", "target": "mem_1", "dev": true}, {"op": "noop", "dev": true}]}') == [
        MemoryOp(op="close_item", target="mem_1"), MemoryOp(op="noop")]


@pytest.mark.parametrize("full", [False, True])
def test_only_the_lead_conversation_is_asked_for_the_mark(office, full):  # noqa: F811
    """다른 주제의 물음은 표시를 묻기 전과 한 글자도 다르지 않다(관제실·도구 개발·다른 프로젝트·금융·개인 자료)."""
    o = office
    o.common()
    before = Summarizer(o.mem, keep)  # 연결을 모르는 정리: 전과 같은 물음이다

    def both(topic_id):
        topic, messages = o.mem.topic(topic_id), o.mem.messages(topic_id)
        return o.summarizer.prompt(topic, messages, full=full), before.prompt(topic, messages, full=full)

    for topic_id in (o.t2, o.t3, o.t4, o.t5, o.t6):
        now, old = both(topic_id)
        assert now == old and "개발 표시" not in now
    now, old = both(o.t1)
    assert now.count(_DEV_RULES) == 1 and now.replace(f"\n\n{_DEV_RULES}", "") == old
    o.links = None
    now, old = both(o.t1)
    assert now == old


def test_new_items_enter_only_with_the_mark(office):  # noqa: F811
    o = office
    source = o.src(o.t1, 1, 2)
    ids = write(o, o.t1, source, *(op(name, f"{name} 개발") for name in ("upsert_summary", "add_decision", "add_open_item", "add_record")),
                op("add_decision", "섞인 결정", dev=False))
    assert [o.why(i) for i in ids] == [None, None, None, None, "not_marked"]
    assert all(o.zone(i).startswith("dev:auto:") for i in ids[:4]) and o.zone(ids[4]) == ""
    assert len({o.tag(i) for i in ids[:4]}) == 4
    assert all(o.mem.get(i).version == 1 for i in ids)  # 소속은 내용이 아니다

    # 옛 결정을 바꾸면 새 결정은 제 표시로 정하고, 옛 결정의 소속은 그대로다
    tag = o.tag(ids[1])
    new, old = write(o, o.t1, o.src(o.t1, 3, 4), op("add_decision", "바뀐 결정", dev=False, replaces=ids[1]))
    assert old == ids[1] and (o.why(new), o.why(old), o.tag(old)) == ("not_marked", None, tag)

    # 연결을 읽지 못한 정리와 연결을 모르는 정리는 표시가 있어도 적지 않는다
    o.links, links = None, o.links
    unknown, = write(o, o.t1, source, op("add_decision", "연결 모름"))
    o.links = links
    text = json.dumps({"ops": [op("add_decision", "범위 없음")]})
    plain = Summarizer(o.mem, keep)
    blind, = plain.apply(o.mem.topic(o.t1), plain.parse(text), source)
    assert o.zone(unknown) == o.zone(blind) == ""


@pytest.mark.parametrize("where, span, reason", [
    ("t3", (1, 4), "mixed"), ("t3", (1, 1), "head_only"), ("t3", (5, 5), "head_only"), ("t2", (1, 2), "other_target"),
    ("t5", (1, 2), "not_linked"), ("t4", (1, 2), "finance"), ("t6", (1, 2), "private"),
])
def test_a_wrong_mark_does_not_put_items_of_other_topics_in(office, where, span, reason):  # noqa: F811
    """M4·M5·M6·M8·M9·M10: 모델이 묻지도 않은 표시를 붙여도 들어가지 않는다."""
    o = office
    topic_id = getattr(o, where)
    ids = write(o, topic_id, o.src(topic_id, *span), op("upsert_summary", "요약"), op("add_decision", "결정"), op("add_record", "기록"))
    assert len(ids) == 3 and [(o.zone(i), o.why(i)) for i in ids] == [("", reason)] * 3
    again = write(o, topic_id, o.src(topic_id, *span), op("upsert_summary", "다시 쓴 요약"))  # 고쳐 쓸 때도 같다
    assert again == ids[:1] and o.zone(ids[0]) == ""


@async_test
async def test_k18_new_messages_widen_the_sources_of_the_summary(office):  # noqa: F811
    """K-18 ⑤(과 ④): 새 글이 와서 요약의 출처 범위가 넓어져도 소속과 표는 그대로다."""
    o = office
    await o.summarize(o.t1, op("upsert_summary", "개발 가의 요약"))
    s1, = (i.id for i in o.mem.items(topic_id=o.t1, kinds=(KIND_TOPIC_SUMMARY,)))
    tag = o.tag(s1)
    assert tag and o.why(s1) is None and o.mem.sources(s1) == (o.src(o.t1, 1, 6),)
    for last in (8, 10):
        o.say(o.t1, f"새 물음 {last}")
        await o.summarize(o.t1, op("upsert_summary", f"{last}까지의 요약"))
        assert o.mem.sources(s1) == (o.src(o.t1, 1, last),) and o.mem.get(s1).line == f"{last}까지의 요약"
        assert o.why(s1) is None and o.tag(s1) == tag


@async_test
async def test_messages_outside_management_are_left_out_of_the_sources(office):  # noqa: F811
    """팀장 대화에 관리를 끈 직원의 답이 끼면 그 글을 뺀 조각으로 나눠 적는다. 읽지 않은 글이 출처에 들지 않아 항목은 구역에 남는다."""
    o = office
    o.scope.set_managed("mira", False)

    def aside():
        o.seed.agent(o.t1, "mira", "미라의 답")

    aside()                 # 7
    o.say(o.t1, "새 물음")  # 8, 9
    await o.summarize(o.t1, op("upsert_summary", "요약"), op("add_decision", "결정"))
    s1, d1 = (o.mem.items(topic_id=o.t1, kinds=(kind,))[0].id for kind in (KIND_TOPIC_SUMMARY, "decision"))
    first, second = o.src(o.t1, 1, 6), o.src(o.t1, 8, 9)
    assert o.mem.sources(s1) == o.mem.sources(d1) == (first, second)
    tag = o.tag(s1)
    assert tag and o.why(s1) is None and o.why(d1) is None

    # 다음 글이 와도 합치면서 사이의 글을 다시 넣지 않는다
    aside()                 # 10
    o.say(o.t1, "또 물음")  # 11, 12
    await o.summarize(o.t1, op("upsert_summary", "고친 요약"))
    assert o.mem.sources(s1) == (first, second, o.src(o.t1, 11, 12)) and o.why(s1) is None and o.tag(s1) == tag
    o.say(o.t1, "더 물음")  # 13, 14
    await o.summarize(o.t1, op("upsert_summary", "또 고친 요약"))
    assert o.mem.sources(s1) == (first, second, o.src(o.t1, 11, 14)) and o.tag(s1) == tag

    # 전에 한 범위로 저장된 요약은 막혀 있다가, 다시 정리되면 나뉘고 새 표로 들어온다
    o.raw("DELETE FROM head_memory_sources WHERE memory_id = ? AND seq_from > 1", s1)
    o.raw("UPDATE head_memory_sources SET seq_to = 14 WHERE memory_id = ?", s1)
    o.mem.set_zone(s1, zone_new("auto", o.mem.get(s1), o.mem.sources(s1)))
    old = o.tag(s1)
    assert o.why(s1) == "unmanaged"
    o.say(o.t1, "끝 물음")  # 15, 16
    await o.summarize(o.t1, op("upsert_summary", "나뉜 요약"))
    assert o.mem.sources(s1) == (first, second, o.src(o.t1, 11, 16)) and o.why(s1) is None and o.tag(s1) not in (None, old)


def test_splitting_the_sources_keeps_what_the_other_judgements_see(office):  # noqa: F811
    """관련 직원은 나눠도 그대로다(관리를 끈 직원에게서 나온 본문은 계속 가려진다). 팀장 대화가 아니면 전처럼 한 범위다."""
    o = office
    s1, = write(o, o.t1, MemorySource(o.t1, 1, 6, ("lead", "mira")), op("upsert_summary", "미라의 말이 든 요약"))
    o.scope.set_managed("mira", False)
    o.seed.agent(o.t1, "mira", "미라의 답")  # 7
    o.say(o.t1, "새 물음")                   # 8, 9
    write(o, o.t1, MemorySource(o.t1, 8, 9, ("lead",)), op("upsert_summary", "고친 요약"))
    assert o.mem.sources(s1) == (MemorySource(o.t1, 1, 6, ("lead", "mira")), MemorySource(o.t1, 8, 9, ("lead", "mira")))
    assert o.scope.visible(o.mem.get(s1), o.mem.sources(s1)) is False and o.why(s1) == "unmanaged"

    o.seed.agent(o.t3, "mira", "미라의 답")  # 6
    o.say(o.t3, "헤드에게", "hera")          # 7, 8
    ids = write(o, o.t3, MemorySource(o.t3, 1, 8, ("hera",)), op("upsert_summary", "관제실 요약"), op("add_decision", "관제실 결정"))
    assert [o.mem.sources(i) for i in ids] == [(MemorySource(o.t3, 1, 8, ("hera",)),)] * 2


def test_a_private_answer_still_closes_the_item(office):  # noqa: F811
    """개인 자료를 읽은 세션의 답은 나누는 까닭이 아니다. 전처럼 항목이 구역 밖이다."""
    o = office
    o.mem.protect_session(o.mem.session_flags(o.seed.session(o.t1, "lead")))
    mid, = write(o, o.t1, MemorySource(o.t1, 1, 5, ("lead",)), op("add_decision", "결정"))
    assert o.mem.sources(mid) == (MemorySource(o.t1, 1, 5, ("lead",)),) and (o.zone(mid), o.why(mid)) == ("", "private")


def test_rewriting_without_the_mark_takes_the_summary_out(office):  # noqa: F811
    """글이 바뀌면 표시도 다시 있어야 한다. 빠진 뒤에는 표시가 맞아도 새 표다."""
    o = office
    s1, = write(o, o.t1, o.src(o.t1, 1, 2), op("upsert_summary", "요약"))
    tag = o.tag(s1)
    write(o, o.t1, o.src(o.t1, 3, 4), op("upsert_summary", "요약", dev=False))  # 글이 그대로이면 연결만 다시 본다
    assert o.why(s1) is None and o.tag(s1) == tag and o.mem.sources(s1) == (o.src(o.t1, 1, 4),)
    write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "병원이 섞인 요약", dev=False))
    assert o.why(s1) == "changed"
    write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "여전히 섞인 요약", dev=False))
    assert o.why(s1) == "changed"
    write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "개발만 남은 요약"))
    assert o.why(s1) is None and o.tag(s1) not in (None, tag)


def test_a_withdrawn_zone_is_not_revived_by_rewriting(office):  # noqa: F811
    """고치기 **전에** 구역 안이던 것만 표를 잇는다. 거둔 뒤의 표시는 새 표를 만들고, 표시 없이는 돌아오지 않는다."""
    o = office

    def fresh(line):
        o.raw("DELETE FROM head_memory WHERE topic_id = ? AND kind = 'topic_summary'", o.t1)
        s1, = write(o, o.t1, o.src(o.t1, 1, 2), op("upsert_summary", line))
        assert o.why(s1) is None
        return s1, o.tag(s1)

    # 옛 코드가 글을 고친 것(지문이 틀림). 같은 글로 다시 쓰든 다른 글로 다시 쓰든 옛 표는 돌아오지 않는다
    s1, tag = fresh("하나")
    o.raw("UPDATE head_memory SET body = '병원 이야기' WHERE id = ?", s1)
    write(o, o.t1, o.src(o.t1, 3, 4), {**op("upsert_summary", "하나", dev=False), "body": "병원 이야기"})
    assert o.why(s1) == "changed"
    write(o, o.t1, o.src(o.t1, 3, 4), op("upsert_summary", "개발 이야기"))
    assert o.why(s1) is None and o.tag(s1) not in (None, tag)

    # 관리를 껐다가 켠 것
    s1, tag = fresh("둘")
    o.scope.set_managed("lead", False)
    o.scope.set_managed("lead", True)
    write(o, o.t1, o.src(o.t1, 3, 4), op("upsert_summary", "둘", dev=False))
    assert o.why(s1) == "not_marked"
    write(o, o.t1, o.src(o.t1, 3, 4), op("upsert_summary", "둘"))
    assert o.why(s1) is None and o.tag(s1) not in (None, tag)

    # 연결을 읽지 못한 사이에 고쳐 쓴 것
    s1, tag = fresh("셋")
    o.links, links = None, o.links
    write(o, o.t1, o.src(o.t1, 3, 4), op("upsert_summary", "셋을 고침"))
    o.links = links
    assert o.why(s1) == "changed"
    write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "셋을 또 고침"))
    assert o.why(s1) is None and o.tag(s1) not in (None, tag)


def test_a_summary_the_user_confirmed_only_follows_its_sources(office):  # noqa: F811
    """사용자 확인 요약은 출처만 넓어진다. 헤드가 넣은 것이면 표가 이어지고, 옛 앱이 고친 것은 모델이 표시해도 돌아오지 않는다."""
    o = office
    s1 = o.add("사용자 요약", o.src(o.t1, 1, 2), kind=KIND_TOPIC_SUMMARY, route="put", user_confirmed=True)
    zone = o.zone(s1)
    assert write(o, o.t1, o.src(o.t1, 3, 4), op("upsert_summary", "모델 요약", dev=False)) == [s1]
    assert o.mem.get(s1).line == "사용자 요약" and o.mem.sources(s1) == (o.src(o.t1, 1, 4),)
    assert o.why(s1) is None and o.tag(s1) == zone.split(":")[2] and o.zone(s1) != zone

    o.raw("UPDATE head_memory SET body = '병원 이야기' WHERE id = ?", s1)
    for _ in range(2):
        write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "모델 요약"))
        assert o.why(s1) == "changed"
    o.mem.clear_zone(memory_id=s1)
    write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "모델 요약"))
    assert o.why(s1) == "not_marked"


def test_taken_out_items_are_not_the_users_deleted_items(office):  # noqa: F811
    """K-17: 뺀 항목은 "사용자가 지운 항목"에 실리지 않고 헤드의 정리에는 평소의 행이다. 뺀 요약은 고쳐 써도 뺀 것이다."""
    o = office
    m = o.common()
    s1 = o.add("개발 가의 요약", o.src(o.t1, 1, 4), kind=KIND_TOPIC_SUMMARY, route="auto")
    topic = o.mem.topic(o.t1)
    before = o.summarizer.prompt(topic, [])
    for mid in (s1, m["M2"]):
        o.mem.set_zone(mid, "out")
    after = o.summarizer.prompt(topic, [])
    assert after == before and removed_lines(after) == "- 지운 것"
    assert f"[현재 요약]\n개발 가의 요약\n" in after and f"- {m['M2']}: 기본 30분, 총 60분" in after

    assert write(o, o.t1, o.src(o.t1, 5, 6), op("upsert_summary", "새로 쓴 요약")) == [s1]
    assert (o.mem.get(s1).line, o.zone(s1), o.why(s1)) == ("새로 쓴 요약", "out", "taken_out")
    # 뺀 결정을 바꾼 새 결정은 겹치지 않는 새 글에서 나왔으면 평소처럼 판정하고, 옛 결정은 뺀 채로 지난 것이 된다
    new, old = write(o, o.t1, o.src(o.t1, 5, 6), op("add_decision", "검수는 90분", replaces=m["M2"]))
    assert (o.why(new), old, o.zone(old), o.mem.get(old).status) == (None, m["M2"], "out", "superseded")
    twin, = write(o, o.t1, o.src(o.t1, 1, 6), op("add_decision", "겹치는 글의 결정"))
    assert o.why(twin) == "near_out"
