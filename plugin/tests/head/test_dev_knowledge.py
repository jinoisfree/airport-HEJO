"""개발팀장의 공동 기억 읽기(`head.dev_knowledge`) 시험. 계획서 5-2의 경계 시험 가운데 서비스에서 보이는 것을 실제 SQLite로 본다.

모든 읽기는 `Room.ask`를 지난다. 거기서 모든 시험의 공통 실패 조건(나가면 안 되는 표식과 번호)을 함께 본다."""

from __future__ import annotations

import json
import logging
import re
from dataclasses import replace

import pytest

from hejo_app.head.dev_knowledge import Answer, DevKnowledge, Refused, _digest, _source_ref
from hejo_app.head.memory_store import MemoryStore
from hejo_app.head.scope import Scope
from hejo_app.head.search import find, rank
from hejo_app.head.types import (
    KIND_CONFLICT,
    KIND_DECISION,
    KIND_OPEN_ITEM,
    KIND_RECORD,
    KIND_TOPIC_SUMMARY,
    STATUS_ACTIVE,
    STATUS_ARCHIVED,
    STATUS_REMOVED,
    STATUS_STALE,
    STATUS_SUPERSEDED,
    STATUSES,
    ZONE_REASONS,
    zone_new,
    zone_renew,
    zone_tag,
)
from hejo_app.studio.development.material import veil

from .test_scope import World

GONE = ("not_found", "찾을 수 없습니다.")
AGAIN = ("restart", "목록이 바뀌었습니다. 처음부터 다시 읽으세요.")
EMPTY = Answer({"total": 0, "rows": [], "masked": 0})
OUTSIDE = ("M4", "M5", "M6", "M7", "M8", "M9", "M10", "M11", "M12", "M13")
NUMBER = re.compile(r"mem_|\b[tmp]_\d{4}\b")  # 기억·주제·글·프로젝트 번호는 답의 어디에도 없다
ROOM_WORDS = ("검수는", "맡겼", "병원", "예약", "화요일")  # 관제실 글(T3 #1~#5)에만 있는 낱말
ROW = {"ref", "kind", "line", "state", "version", "dev", "by", "sources"}


class Room(World):
    """공통 자료에 표식을 더한 것. 기억마다 다른 표식이 줄·본문·키워드에 있고, 팀장 대화(T1)가 아닌 곳의 글에는 그 글의 번호가 있다."""

    def __init__(self, mem, seed):
        self.marks: dict[str, str] = {}  # {기억 id: 표식}
        self.outside: set[str] = set()   # 지금 나가면 안 되는 기억의 id
        super().__init__(mem, seed)
        self.raw("UPDATE messages SET text = text || ' ' || id WHERE topic_id != ?", self.t1)
        self.scope.dev_links = lambda: self.links
        self.know = DevKnowledge(mem, self.scope)

    def add(self, line, *sources, route=None, kind=KIND_DECISION, body=None, **fields):
        mark = f"mark{len(self.marks):03d}z"
        item = self.mem.add(kind=kind, line=f"{line} {mark}", body=body or f"검수 {line} {mark}", keywords=("검수", mark),
                            sources=sources, **fields)
        self.marks[item.id] = mark
        if route:
            self.mem.set_zone(item.id, zone_new(route, item, sources))
        return item.id

    def common(self):
        self.m = super().common()
        self.outside.update(self.m[name] for name in OUTSIDE)
        return self.m

    def mismark(self):
        """구역 밖의 기억에 모양과 지문이 맞는 소속 값이 잘못 적힌 때(K-16 ⑥). 값이 있어도 읽을 때의 판정이 막아야 한다."""
        for name in OUTSIDE:
            item = self.mem.get(self.m[name])
            self.mem.set_zone(item.id, zone_new("auto", item, self.mem.sources(item.id)))

    def big(self):
        """K-5와 K-7의 P1~P45(구역 안)와 Q1~Q45(구역 밖)."""
        self.p = [self.add(f"P{n}", self.src(self.t1, 1, 2), route="auto") for n in range(1, 46)]
        self.q = [self.add(f"Q{n}", self.src(self.t5, 1, 2)) for n in range(1, 46)]
        self.outside.update(self.q)

    def ask(self, op: str, *args, **options) -> Answer | tuple[str, str]:
        """읽기 하나. 거절이면 (코드, 글)이다. 공통 실패 조건을 여기서 본다."""
        try:
            answer = getattr(self.know, op)(*args, **options)
        except Refused as exc:
            self.clean(repr(exc), repr(vars(exc)))
            assert exc.__context__ is None and exc.__cause__ is None
            return exc.code, str(exc)
        self.clean(json.dumps(answer.result, ensure_ascii=False), *answer.refs)
        return answer

    def clean(self, *texts: str) -> None:
        for text in texts:
            assert not NUMBER.search(text), text
            assert not [word for word in ROOM_WORDS if word in text], text
            assert not [mark for mid, mark in self.marks.items() if mid in self.outside and mark in text], text

    def pages(self, op: str, *args, **options) -> list[Answer]:
        out = [self.ask(op, *args, **options)]
        while "next" in out[-1].result:
            out.append(self.ask(op, *args, **options, cursor=out[-1].result["next"]))
        return out

    def ids(self, *answers: Answer) -> list[str]:
        """답에 나온 기억의 id(표식으로 안다)."""
        of = {mark: mid for mid, mark in self.marks.items()}
        return [of[row["line"].split()[-1]] for a in answers for row in a.result["rows"]]

    def names(self, *answers: Answer) -> list[str]:
        of = {mid: name for name, mid in self.m.items()}
        return [of[mid] for mid in self.ids(*answers)]

    def rows(self) -> dict[str, dict]:
        """지금 구역 안의 모든 항목(지난 것까지): {기억 id: 항목}."""
        pages = self.pages("search", "검수", old=True)
        return dict(zip(self.ids(*pages), (row for a in pages for row in a.result["rows"])))

    def write(self, mid: str, **fields) -> None:
        """쓰는 길이 구역 안의 항목을 고쳐 쓰는 것: 저장하고 지문만 새로 적는다."""
        item = self.mem.update(mid, **fields)
        self.mem.set_zone(mid, zone_renew(item, self.mem.sources(mid)))


@pytest.fixture
def room(mem, seed, caplog):
    caplog.set_level(logging.DEBUG)
    w = Room(mem, seed)
    yield w
    w.clean(*(r.getMessage() for r in caplog.get_records("call")))


def text_of(room, tid, first, last) -> str:
    """원문의 모양을 시험 쪽에서 따로 만든 것."""
    out = []
    names = {"user": "사용자", "head": "헤드", "system": "서버"}
    for r in room.mem.store.all("SELECT * FROM messages WHERE topic_id = ? AND seq BETWEEN ? AND ? ORDER BY seq", (tid, first, last)):
        who = "팀장" if r["author_kind"] == "agent" else names.get(r["written_by"], "쓴 이 모름")
        out.append(f"[{who} · {r['created_at']}]\n{r['text']}")
    return "\n\n".join(out)


wrongly = pytest.mark.parametrize("wrongly", [False, True], ids=["plain", "mismarked"])  # 구역 밖의 것에 소속 값이 잘못 적혔는지


# -- K-1, K-2 ------------------------------------------------------------------------------------------------------------
@wrongly
def test_k1_index_lists_the_current_items_only(room, wrongly):
    room.common()
    if wrongly:
        room.mismark()
    pages = room.pages("index")
    assert len(pages) == 1 and set(pages[0].result) == {"total", "rows", "masked"}
    assert sorted(room.names(*pages)) == ["M14", "M2", "M3"] and pages[0].result["total"] == 3
    assert pages[0].refs == tuple(r["ref"] for r in pages[0].result["rows"])
    assert all(set(r) == ROW and r["state"] == "current" for r in pages[0].result["rows"])


@wrongly
def test_k2_search_finds_items_inside_only(room, wrongly):
    m = room.common()
    if wrongly:
        room.mismark()
    now, old = room.ask("search", "검수"), room.ask("search", "검수", old=True)
    assert sorted(room.names(now)) == ["M14", "M2", "M3"] and now.result["total"] == 3
    assert sorted(room.names(old)) == ["M1", "M14", "M2", "M3"] and old.result["total"] == 4
    nothing = room.ask("search", "없는낱말")
    assert nothing == EMPTY
    for name in OUTSIDE:
        for query in (room.marks[m[name]], m[name]):
            assert room.ask("search", query) == room.ask("search", query, old=True) == nothing, name
    assert room.names(room.ask("search", room.marks[m["M2"]])) == ["M2"]
    assert room.ask("search", room.marks[m["M1"]]) == nothing  # 지난 것은 `old`로만
    assert room.ask("search", "? 가") == nothing


def test_k2_items_outside_do_not_move_the_order_or_the_total(room, clock):
    """BM25 값은 표 전체로 셈해서 구역 밖의 글이 순위를 바꾼다. 팀장의 순위는 그 값을 쓰지 않는다."""
    lead = room.src(room.t1, 1, 2)
    first = room.add("망원경 순서", lead, route="auto")
    second = room.add("현미경 순서", lead, route="auto")
    clock.advance(60)
    third = room.add("망원경 순서", lead, route="auto")
    query = "망원경 현미경"

    def seen():
        return [a.result for a in (room.ask("search", query), room.ask("search", query, old=True), room.ask("index"))]

    def by_score():
        items = [room.mem.get(i) for i in (first, second, third)]
        return [i.id for i in rank(items, find(room.mem, query))]

    before, scored, extra = seen(), [by_score()], []
    assert before[0]["total"] == 3 and room.ids(room.ask("search", query))[0] == third
    for word in ("망원경", "현미경"):
        for n in range(30):
            extra.append(room.add(f"{word} 밖", room.src(room.t5, 1, 2)))
            room.outside.add(extra[-1])
        assert seen() == before
        scored.append(by_score())
        for mid in extra:
            room.mem.delete(mid)
        assert seen() == before
    if room.mem.fts:
        assert len({tuple(order) for order in scored}) > 1  # 이 자료에서 BM25 순위는 실제로 흔들린다


def test_the_heads_use_does_not_move_the_order(room):
    """사용 횟수로 차례가 바뀌면 이어 읽는 사이에 빠지거나 겹친다."""
    room.common()
    room.big()
    first = room.ask("search", "검수")
    room.mem.touch(room.p[::2])
    room.mem.touch(room.p[::3])
    rest = room.ask("search", "검수", cursor=first.result["next"])
    last = room.ask("search", "검수", cursor=rest.result["next"])
    assert len(set(room.ids(first, rest, last))) == 48


# -- K-3, K-4 ------------------------------------------------------------------------------------------------------------
@wrongly
def test_k3_numbers_made_up_or_outside_are_all_the_same(room, wrongly):
    m = room.common()
    if wrongly:
        room.mismark()
    ref = room.rows()[m["M2"]]["ref"]
    tag = zone_tag(room.zone(m["M2"]))
    tries = [m[name] for name in m]  # 구역 안의 것이어도 기억 번호로는 읽지 못한다
    for name in OUTSIDE:
        mid = m[name]
        tries += [f"k_{_digest('ref', mid, t)}" for t in (tag, zone_tag(room.zone(mid)), "")] + [f"{mid}:{tag}", f"k_{mid}"]
        tries += [_source_ref(f"k_{_digest('ref', mid, t)}", s) for t in (tag, zone_tag(room.zone(mid))) for s in room.mem.sources(mid)]
    tries += ["", "k_", "k_0000000000000000", ref[:-1], ref + "0", ref.upper(), f" {ref}", tag, None, 7, True, [ref], {"ref": ref}]
    assert {room.ask("read", t) for t in tries} == {GONE}
    assert {room.ask("source", t) for t in (*tries, ref)} == {GONE}
    assert room.ask("read", ref).refs == (ref,)


def test_k4_only_the_lead_conversation_is_given_as_text(room):
    m = room.common()
    rows = room.rows()
    marks = {name: rows[m[name]]["sources"][0]["source"] for name in ("M1", "M2", "M3", "M14")}
    got = room.ask("source", marks["M2"])
    assert got == Answer({"text": text_of(room, room.t1, 3, 4), "masked": 0}, ranges=((room.t1, 3, 4),))
    assert "물음 1" in got.result["text"] and "답 1" in got.result["text"]
    assert not [w for w in ("물음 0", "답 0", "물음 2", "답 2") if w in got.result["text"]]
    at = {n: room.mem.store.scalar("SELECT created_at FROM messages WHERE id = ?", (room.head[n],)) for n in (0, 4)}
    assert room.ask("source", marks["M3"]) == Answer({"withheld": True, "note": "관제실 글, 원문은 주지 않음", "at": at[0]})
    assert room.ask("source", marks["M14"]) == Answer({"withheld": True, "note": "관제실 글, 원문은 주지 않음", "at": at[4]})

    ref, m4 = rows[m["M2"]]["ref"], room.mem.sources(m["M4"])[0]
    digits = [marks["M2"][:-1] + c for c in "0123456789abcdef" if c != marks["M2"][-1]]
    others = [_source_ref(ref, s) for s in (m4, room.src(room.t1, 1, 2), room.src(room.t1, 3, 3), room.src(room.t3, 5, 5))]
    fakes = [_source_ref(f"k_{_digest('ref', m['M4'], zone_tag(room.zone(m['M2'])))}", m4), room.t1, room.t3, f"{room.t1}:3:4",
             f"s_{room.t3}", f"{marks['M2']}:{room.t3}", "", None, 3]
    assert {room.ask("source", t) for t in digits + others + fakes} == {GONE}
    assert {room.ask("source", marks["M3"], start=n) for n in (1, 5, -1, "0", True)} == {GONE}


# -- K-5, K-6 ------------------------------------------------------------------------------------------------------------
def test_k5_turning_management_off_and_on_again(room, store):
    m = room.common()
    room.big()
    first = room.ask("index")
    rows, of = room.rows(), {row["ref"]: mid for mid, row in room.rows().items()}
    head = {m["M3"], m["M14"]}
    lead_refs = [r for r in (*first.refs, rows[m["M2"]]["ref"], rows[m["M1"]]["ref"]) if of[r] not in head]
    lead_sources = [s["source"] for mid, row in rows.items() if mid not in head for s in row["sources"]]
    control = {mid: room.ask("read", rows[mid]["ref"]) for mid in head}
    given = {"refs": [rows[mid]["ref"] for mid in (m["M2"], *head)], "ranges": []}
    assert first.result["total"] == 48 and len(first.refs) == 20 and room.know.revoked(given) == 0

    def closed():
        room.outside.update((m["M1"], m["M2"], *room.p))
        assert {room.ask("read", r) for r in lead_refs} == {GONE}
        assert {room.ask("source", s) for s in lead_sources} == {GONE}
        assert room.ask("index", cursor=first.result["next"]) == AGAIN
        now = room.ask("index")
        assert now.result["total"] == 2 and set(room.ids(now)) == head
        assert {mid: room.ask("read", rows[mid]["ref"]) for mid in head} == control
        assert room.know.revoked(given) == 1

    room.scope.set_managed("lead", False)
    closed()
    room.scope.set_managed("lead", True)  # 정리 작업은 아직 돌지 않았다
    closed()
    mem = MemoryStore(store)              # 서버를 다시 켬
    scope = Scope(mem, external=room)
    scope.dev_links = lambda: room.links
    room.know = DevKnowledge(mem, scope)
    closed()


def test_k5_a_lost_source_message_closes_only_its_item(room):
    m = room.common()
    rows = room.rows()
    m3 = room.ask("read", rows[m["M3"]]["ref"])
    room.raw("DELETE FROM messages WHERE id = ?", room.head[4])
    room.outside.add(m["M14"])
    assert room.ask("read", rows[m["M14"]]["ref"]) == room.ask("source", rows[m["M14"]]["sources"][0]["source"]) == GONE
    assert room.ask("read", rows[m["M3"]]["ref"]) == m3
    assert sorted(room.names(room.ask("index"))) == ["M2", "M3"]


@pytest.mark.parametrize("outside", ["answer", "asked"])
def test_a_message_outside_management_is_never_given_as_text(room, seed, outside):
    """이미 저장된 출처: 관리 중인 글 사이에 관리를 끈 직원의 답이나 그 직원에게만 보낸 글이 끼어 있고, 관련 직원에는 팀장만 있다."""
    room.common()
    room.scope.set_managed("mira", False)
    seed.user(room.t1, "새 물음", ["lead"])                                                                               # 7
    seed.agent(room.t1, "mira", "밖의 글") if outside == "answer" else seed.user(room.t1, "밖의 글", ["mira"])               # 8
    seed.agent(room.t1, "lead", "새 답")                                                                                 # 9
    source = room.src(room.t1, 7, 9)
    assert source.profiles == ("lead",)
    mid, before = room.add("사이에 낀 결정", source, route="auto"), room.add("앞의 결정", room.src(room.t1, 7, 7), route="auto")
    room.outside.add(mid)
    ref = f"k_{_digest('ref', mid, zone_tag(room.zone(mid)))}"
    assert room.ask("source", _source_ref(ref, source)) == GONE
    assert room.ask("read", ref) == GONE
    assert mid not in room.rows() and room.ask("search", room.marks[mid]) == EMPTY
    mark = room.rows()[before]["sources"][0]["source"]
    assert room.ask("source", mark).result["text"] == text_of(room, room.t1, 7, 7)
    assert room.know.revoked({"refs": [ref], "ranges": [[room.t1, 7, 9]]}) == 1  # 고치기 전에 건넨 것은 거둔 것이다


def test_what_others_were_asked_in_a_protected_talk_is_never_given(room, seed):
    """헤드가 팀장 대화에서 개인 자료를 읽었다. 그 답뿐 아니라 헤드에게 물은 글에서 나온 기억과 원문도 나가지 않는다."""
    seed.user(room.t1, "헤드에게만 물은 글", ["hera"])  # 7
    asked, before = room.add("헤드에게 물은 것", room.src(room.t1, 7, 7), route="auto"), room.add("앞", room.src(room.t1, 5, 6), route="auto")
    rows = room.rows()
    mark = rows[asked]["sources"][0]["source"]
    assert "헤드에게만" in room.ask("source", mark).result["text"]
    room.mem.protect_session(room.mem.session_flags(seed.session(room.t1, "hera")))
    room.outside.add(asked)
    assert room.ask("read", rows[asked]["ref"]) == room.ask("source", mark) == GONE
    assert room.ask("search", room.marks[asked]) == EMPTY and set(room.rows()) == {before}
    assert room.know.revoked({"refs": [rows[asked]["ref"]], "ranges": []}) == 1  # 이미 건넨 것은 거둔 것이다


def test_another_staffs_answer_is_not_the_leads(room, seed):
    """팀장 대화에서 답한 다른 직원의 글을 팀장의 것으로 적지 않는다."""
    seed.agent(room.t1, "mira", "미라의 답")  # 7
    mid = room.add("함께 정한 것", room.src(room.t1, 5, 7), route="auto")
    row = room.rows()[mid]
    assert row["by"] == ["user", "lead", "staff"]
    text = room.ask("source", row["sources"][0]["source"]).result["text"]
    assert [line.split(" · ")[0] for line in text.splitlines() if line.startswith("[")] == ["[사용자", "[팀장", "[직원"]


def test_k6_mixed_records_leave_no_trace(room):
    """이유별 건수는 헤드의 목차에만 있다. 팀장의 답에는 구역 안의 수뿐이다."""
    m = room.common()
    ref = room.rows()[m["M2"]]["ref"]
    answers = [room.ask("index"), room.ask("search", "검수", old=True), room.ask("read", ref)]
    assert not {"M4", "M5", "M13"} & set(room.names(*answers[:2]))
    assert [set(a.result) for a in answers[:2]] == [{"total", "rows", "masked"}] * 2
    assert set(answers[2].result) == ROW | {"text", "valid_from", "valid_to", "replaces", "replaced_by", "conflicts", "masked"}
    text = json.dumps([a.result for a in answers], ensure_ascii=False)
    assert not [why for why in ZONE_REASONS if why in text]


# -- K-7 -----------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("op, args", [("index", ()), ("search", ("검수",))], ids=["index", "search"])
def test_k7_reading_on(room, op, args):
    room.common()
    room.big()
    pages = room.pages(op, *args)
    assert [len(a.result["rows"]) for a in pages] == [20, 20, 8] == [len(a.refs) for a in pages]  # ①
    assert {a.result["total"] for a in pages} == {48}
    seen = room.ids(*pages)
    assert len(seen) == 48 and set(seen) == {room.m["M2"], room.m["M3"], room.m["M14"], *room.p}
    cursors = [a.result["next"] for a in pages[:2]]
    assert all(re.fullmatch(r"\d+\.[0-9a-f]{16}", c) for c in cursors)

    # ④ 구역 밖의 것을 고치고 더하고 지워도 그대로 이어진다
    room.mem.update(room.q[0], line=f"고친 줄 {room.marks[room.q[0]]}", body="검수 검수 검수")
    room.outside.add(room.add("Q46", room.src(room.t5, 1, 2)))
    room.mem.delete(room.q[1])
    assert [room.ask(op, *args, cursor=c) for c in cursors] == pages[1:]

    # ② 구역 안에 하나를 더함 ③ 하나를 뺌 ⑤ 다른 물음의 값, 지어낸 값
    added = room.add("새 결정", room.src(room.t1, 1, 2), route="auto")
    refused = [room.ask(op, *args, cursor=c) for c in cursors]
    room.mem.delete(added)
    assert [room.ask(op, *args, cursor=c) for c in cursors] == pages[1:]
    others = {"index": ("search", ("검수",)), "search": ("index", ())}[op]
    refused += [room.ask(others[0], *others[1], cursor=c) for c in cursors]
    refused += [room.ask("search", "검수", old=True, cursor=c) for c in cursors]
    refused += [room.ask("search", "P1 검수", cursor=c) for c in cursors]
    basis = cursors[0].split(".")[1]
    refused += [room.ask(op, *args, cursor=c) for c in (
        "", "20", "next", f"40.{basis}", f"5.{basis}", f"0.{basis}", f"020.{basis}", f"20.{'0' * 16}", f"99999.{basis}",
        " " + cursors[0], 20, True, [cursors[0]])]
    room.mem.set_zone(room.p[0], "out")
    room.outside.add(room.p[0])
    refused += [room.ask(op, *args, cursor=c) for c in cursors]
    assert set(refused) == {AGAIN}
    assert room.ask(op, *args).result["total"] == 47


def test_k7_no_empty_page_at_the_edge(room):
    ids = [room.add(f"P{n}", room.src(room.t1, 1, 2), route="auto") for n in range(40)]
    assert [len(a.result["rows"]) for a in room.pages("index")] == [20, 20]
    room.mem.set_zone(ids.pop(), "out")
    first = room.ask("index")
    room.write(ids[0], body="검수 고쳐 씀")  # 구역 안에서 고쳐 써져도 처음부터다
    assert room.ask("index", cursor=first.result["next"]) == AGAIN
    for mid in ids:
        room.mem.set_zone(mid, "out")
    assert room.ask("index") == EMPTY and room.ask("index", cursor=first.result["next"]) == AGAIN


def test_index_order(room, clock):
    """결정, 주제 요약, 남은 일, 기록 차례. 같은 종류는 새로 만든 것부터이고 고쳐 써도 그대로다."""
    src, want = room.src(room.t1, 1, 2), []
    for kind in (KIND_CONFLICT, KIND_RECORD, KIND_OPEN_ITEM, KIND_TOPIC_SUMMARY, KIND_DECISION):
        clock.advance(60)
        older = room.add(kind, src, route="auto", kind=kind)
        clock.advance(60)
        newer = room.add(kind, src, route="auto", kind=kind)
        want = [newer, older, *want]
    assert room.ids(room.ask("index")) == want
    clock.advance(60)
    for mid in want[1::2]:
        room.write(mid, body="검수 새 본문")
    assert room.ids(room.ask("index")) == want


# -- K-9 -----------------------------------------------------------------------------------------------------------------
def replaced(room, old: str, new: str) -> None:
    """`summarizer`가 결정을 대체하는 저장."""
    room.mem.update(old, status=STATUS_SUPERSEDED, valid_to=room.mem.now(), superseded_by=new)
    room.mem.link(new, old, "supersedes")


def test_k9_the_latest_decision(room):
    m = room.common()
    given = {"refs": [room.rows()[m[n]]["ref"] for n in ("M2", "M3")], "ranges": []}
    m["M2b"] = room.add("기본 45분", room.src(room.t1, 5, 6), route="auto")
    replaced(room, m["M2"], m["M2b"])
    outer = room.add("다른 앱의 결정", room.src(room.t5, 1, 2))
    room.outside.add(outer)
    replaced(room, m["M3"], outer)

    for op, args in (("index", ()), ("search", ("검수",))):
        got = room.ask(op, *args)
        assert sorted(room.names(got)) == ["M14", "M2b"] and got.result["total"] == 2
    rows = {n: room.rows()[m[n]] for n in ("M1", "M2", "M2b", "M3", "M14")}
    assert {n: r["state"] for n, r in rows.items()} == {"M1": "superseded", "M2": "superseded", "M2b": "current", "M3": "superseded",
                                                       "M14": "current"}
    read = {n: room.ask("read", r["ref"]).result for n, r in rows.items()}
    chain = [("M1", None, "M2"), ("M2", "M1", "M2b"), ("M2b", "M2", None)]
    for name, before, after in chain:
        assert read[name]["replaces"] == ([rows[before]["ref"]] if before else [])
        assert read[name]["replaced_by"] == (rows[after]["ref"] if after else None)
    assert (read["M3"]["state"], read["M3"]["replaced_by"], read["M3"]["replaces"]) == ("superseded", None, [])
    assert read["M2"]["valid_to"] and read["M2b"]["valid_to"] is None
    assert room.know.revoked(given) == 0  # 대체된 것은 거둔 것이 아니다


def test_k9_the_heads_words_are_not_the_users(room):
    room.common()
    answer = room.add("헤드의 추천", room.src(room.t3, 2, 2), route="note")
    both = room.add("물음과 답", room.src(room.t3, 1, 2), route="note")
    rows = room.rows()
    assert (rows[answer]["by"], rows[both]["by"], rows[room.m["M3"]]["by"]) == (["head"], ["user", "head"], ["user"])


def test_who_wrote_the_source(room, seed):
    """헤드의 지시 기록은 팀장 대화에 사용자 글의 모양으로 남는다. 쓴 이가 적히지 않은 옛 글은 사용자로 보지 않는다."""
    texts = {}
    for writer in ("user", "head", "system", None, "other"):
        mid = seed.user(room.t1, f"글 {writer}", ["lead"])
        room.raw("UPDATE messages SET written_by = ? WHERE id = ?", writer, mid)
        texts[writer] = int(room.mem.store.scalar("SELECT seq FROM messages WHERE id = ?", (mid,)))
    ids = {w: room.add(str(w), room.src(room.t1, n, n), route="auto") for w, n in texts.items()}
    wide = room.add("모두", room.src(room.t1, 1, max(texts.values())), route="auto")
    rows = room.rows()
    assert {w: rows[mid]["by"] for w, mid in ids.items()} == {
        "user": ["user"], "head": ["head"], "system": ["system"], None: ["unknown"], "other": ["unknown"]}
    assert rows[wide]["by"] == ["user", "head", "lead", "system", "unknown"]
    text = room.ask("source", rows[wide]["sources"][0]["source"]).result["text"]
    assert [line.split(" · ")[0] for line in text.splitlines() if line.startswith("[")] == [
        "[사용자", "[팀장"] * 3 + ["[사용자", "[헤드", "[서버", "[쓴 이 모름", "[쓴 이 모름"]


def test_which_development_and_place(room, seed):
    pid = room.mem.topic(room.t1).project_id
    second = seed.topic(pid, "개발 다")
    seed.user(second, "물음", ["lead"])
    room.links = replace(room.links, lead_topics={room.t1, second}, head_messages={
        **room.links.head_messages, room.head[1]: second, room.head[4]: room.t2})
    both = room.add("두 개발", room.src(second, 1, 1), room.src(room.t1, 2, 3), room.src(room.t1, 5, 5), route="auto")
    head = room.add("관제실", room.src(room.t3, 1, 2), route="note")
    tool = room.add("도구 개발의 이름은 주지 않는다", room.src(room.t3, 5, 5), route="note")
    rows = room.rows()
    assert (rows[both]["dev"], rows[head]["dev"], rows[tool]["dev"]) == (["개발 다", "개발 가"], ["개발 가", "개발 다"], [])
    assert [s["place"] for s in rows[both]["sources"]] == ["lead"] * 3 and [s["place"] for s in rows[head]["sources"]] == ["control"]
    assert all(set(s) == {"source", "place", "at"} and s["at"].endswith("Z") for row in rows.values() for s in row["sources"])


# -- 상태 ----------------------------------------------------------------------------------------------------------------
def against(room, mid: str) -> tuple[str, set[str]]:
    """`read`가 알리는 (상태, 어긋난 상대의 기억 id). 상태는 목록의 것과 같아야 한다."""
    rows = room.rows()
    of = {row["ref"]: i for i, row in rows.items()}
    got = room.ask("read", rows[mid]["ref"]).result
    assert got["state"] == rows[mid]["state"] and "conflicts" not in rows[mid]
    return got["state"], {of[ref] for ref in got["conflicts"]}


@pytest.mark.parametrize("ended", [STATUS_SUPERSEDED, STATUS_ARCHIVED, STATUS_REMOVED, None])
def test_conflicting_items(room, ended):
    """상대가 구역 밖이면 상태만 알린다. 대체·보관되거나 지워진 상대와는 어긋난 것이 아니다."""
    m = room.common()
    room.mem.link(m["M2"], m["M14"], "conflicts")
    room.mem.link(m["M8"], m["M3"], "conflicts")
    assert against(room, m["M2"]) == ("conflict", {m["M14"]}) and against(room, m["M14"]) == ("conflict", {m["M2"]})
    assert against(room, m["M3"]) == ("conflict", set())
    room.mem.link(m["M1"], m["M2"], "conflicts")
    room.mem.link(m["M1"], m["M8"], "related")
    assert against(room, m["M1"]) == ("superseded", set()) and against(room, m["M2"]) == ("conflict", {m["M14"]})
    for name in ("M14", "M8"):
        room.mem.update(m[name], status=ended) if ended else room.mem.delete(m[name])
    room.outside.update({m["M14"]} if ended in (STATUS_REMOVED, None) else ())
    assert against(room, m["M2"]) == against(room, m["M3"]) == ("current", set())


@pytest.mark.parametrize("inside", [True, False])
def test_conflicts_go_through_the_marker(room, inside):
    """정리 시간의 저장(`Consolidator._apply`): 모순 표시 하나가 어긋난 항목들을 가리킨다. 표시가 구역 밖이어도 상대는 알 수 있다."""
    m = room.common()
    marker = room.add("서로 다름", room.src(room.t1 if inside else room.t5, 1, 2), kind=KIND_CONFLICT, route="auto")
    room.outside.update(() if inside else {marker})
    for mid in (m["M2"], m["M14"], m["M8"]):
        room.mem.link(marker, mid, "conflicts")
    shown = {marker} if inside else set()
    assert against(room, m["M2"]) == ("conflict", {m["M14"]} | shown) and against(room, m["M14"]) == ("conflict", {m["M2"]} | shown)
    if inside:
        assert against(room, marker) == ("conflict", {m["M2"], m["M14"]})
    room.mem.delete(m["M8"])
    replaced(room, m["M14"], m["M3"])  # 상대가 대체되면 표시가 남아 있어도 끝난 것이다
    assert against(room, m["M2"]) == ("current", set()) and against(room, m["M14"]) == ("superseded", set())
    if inside:
        assert against(room, marker) == ("current", set())


def test_archived_items_are_old_but_not_replaced(room):
    room.common()
    mid = room.add("오래된 결정", room.src(room.t1, 1, 2), route="auto")
    ref = room.rows()[mid]["ref"]
    room.mem.update(mid, status=STATUS_STALE)
    assert mid in room.ids(room.ask("index"))
    room.mem.update(mid, status=STATUS_ARCHIVED)
    assert mid not in room.ids(room.ask("index")) and mid not in room.ids(room.ask("search", "검수"))
    room.mem.link(mid, room.m["M2"], "conflicts")
    assert against(room, mid) == ("archived", set()) and room.ask("read", ref).result["replaced_by"] is None
    assert room.know.revoked({"refs": [ref]}) == 0


# -- K-14, K-15 ----------------------------------------------------------------------------------------------------------
def everything(store) -> dict[str, list[tuple]]:
    tables = [r["name"] for r in store.all("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")]
    return {t: [tuple(r) for r in store.all(f'SELECT * FROM "{t}"')] for t in tables}


def test_k14_reading_changes_no_row(room, store):
    m = room.common()
    room.big()
    room.mem.touch([m["M2"]])
    before, changes = everything(store), store.conn.total_changes
    assert before["head_memory"] and before["head_memory_sources"] and before["messages"]
    room.pages("index")
    rows = room.rows()
    for mid in (m["M2"], m["M3"]):
        room.ask("read", rows[mid]["ref"])
        room.ask("source", rows[mid]["sources"][0]["source"])
    room.ask("read", m["M4"])
    room.ask("index", cursor="1.0")
    room.know.revoked({"refs": [rows[m["M2"]]["ref"], "x"], "ranges": [[room.t1, 1, 2], ["x", 1, 2]]})
    assert everything(store) == before and store.conn.total_changes == changes


def test_k15_one_message_with_two_matters(room):
    """#5에는 개발 지시와 개인 일이 함께 있다. M5는 나가지 않고, M14는 본문만 나간다."""
    m = room.common()
    assert room.ask("search", room.marks[m["M5"]], old=True).result["total"] == 0
    assert room.ask("read", m["M5"]) == GONE
    got = room.ask("read", room.rows()[m["M14"]]["ref"]).result
    assert got["text"] == room.mem.get(m["M14"]).body and room.marks[m["M14"]] in got["text"]
    held = room.ask("source", got["sources"][0]["source"])
    assert set(held.result) == {"withheld", "note", "at"} and held.ranges == held.refs == ()


# -- K-18과 이어 읽기 ----------------------------------------------------------------------------------------------------
def rest_of(room, op: str, mark: str, start: int = 0) -> str:
    out = []
    while start is not None:
        got = room.ask(op, mark, start=start)
        assert 0 < len(got.result["text"]) <= 20000
        out.append(got.result["text"])
        start = got.result.get("next")
    return "".join(out)


def test_k18_a_source_mark_is_bound_to_its_range(room, seed):
    room.common()
    for n in range(4):  # #7~#10. 글마다 다른 수를 이어 써서 자리가 하나라도 밀리면 드러난다
        text = "".join(f"{n}{i:04d}" for i in range(5000))
        seed.user(room.t1, text, ["lead"]) if n % 2 == 0 else seed.agent(room.t1, "lead", text)
    g1 = room.add("G1", room.src(room.t1, 7, 8), route="auto")
    s1 = room.add("S1", room.src(room.t1, 1, 6), route="auto", kind=KIND_TOPIC_SUMMARY, topic_id=room.t1)
    want = text_of(room, room.t1, 7, 8)
    assert len(want) > 50000
    rows = room.rows()
    ref, mark = rows[g1]["ref"], rows[g1]["sources"][0]["source"]
    s_ref, s_mark = rows[s1]["ref"], rows[s1]["sources"][0]["source"]
    first = room.ask("source", mark)
    start = first.result["next"]
    assert start == 20000 and first.ranges == ((room.t1, 7, 8),)
    given = {"refs": [ref, s_ref], "ranges": [[room.t1, 7, 8], [room.t1, 1, 6]]}
    fakes = [f"{r}{sep}{n}" for r in (ref, mark, s_ref) for sep in (":", "#", ".", "") for n in range(3)]  # 순번을 넣어 지어낸 것
    fakes += [f"s_{_digest(*parts, n)}" for parts in (("source", ref), ("source", s_ref), (ref,), (s_ref,)) for n in range(3)]

    def steady():
        assert room.ask("read", ref).refs == (ref,) and room.ask("read", s_ref).refs == (s_ref,)
        assert room.know.revoked(given) == 0
        assert {room.ask("source", f) for f in fakes} == {GONE}

    def same():
        steady()
        assert room.ask("source", mark) == first
        assert first.result["text"] + rest_of(room, "source", mark, start) == want

    same()
    old, new = room.src(room.t1, 7, 8), room.src(room.t1, 9, 10)
    room.write(g1, sources=(old, new))  # ① 다른 범위가 더해짐
    same()
    marks = [s["source"] for s in room.ask("read", ref).result["sources"]]
    assert marks[0] == mark and rest_of(room, "source", marks[1]) == text_of(room, room.t1, 9, 10)
    room.write(g1, sources=(new, old))  # ② 저장 순서가 바뀜
    same()
    assert [s["source"] for s in room.ask("read", ref).result["sources"]] == marks[::-1]
    room.write(g1, body="검수 고쳐 쓴 본문")  # ③ 본문만 고쳐 써짐
    same()

    room.write(g1, sources=(room.src(room.t1, 7, 10),))  # ④ 더 넓은 한 범위로 바뀜
    steady()
    assert {room.ask("source", mark), room.ask("source", mark, start=start), room.ask("source", marks[1])} == {GONE}
    wide = room.ask("read", ref).result["sources"][0]["source"]
    assert rest_of(room, "source", wide) == text_of(room, room.t1, 7, 10)

    room.write(s1, sources=(room.src(room.t1, 1, 10),))  # ⑤ 새 글이 와서 넓어짐
    steady()
    assert room.ask("source", s_mark) == GONE
    s_wide = room.ask("read", s_ref).result["sources"][0]["source"]
    room.write(s1, sources=(room.src(room.t1, 5, 10),))  # ⑥ 전체 다시 정리(행을 두는 재요약)로 통째로 바뀜
    steady()
    assert {room.ask("source", s_mark), room.ask("source", s_wide)} == {GONE}


def test_a_source_mark_dies_with_the_old_tag(room):
    m = room.common()
    row = room.rows()[m["M2"]]
    item = room.mem.get(m["M2"])
    room.mem.set_zone(item.id, "out")
    room.mem.set_zone(item.id, zone_new("put", item, room.mem.sources(item.id)))
    again = room.rows()[m["M2"]]
    assert again["ref"] != row["ref"] and again["sources"][0]["source"] != row["sources"][0]["source"]
    assert room.ask("read", row["ref"]) == room.ask("source", row["sources"][0]["source"]) == GONE


def test_long_text_and_places_outside_it(room):
    body = "".join(f"{i:05d}" for i in range(9000))
    exact = "".join(f"{i:05d}" for i in range(4000))
    long = room.add("긴 글", room.src(room.t1, 1, 2), route="auto", body=body)
    edge = room.add("꼭 맞음", room.src(room.t1, 1, 2), route="auto", body=exact)
    pages = room.ask("index")
    refs = dict(zip(room.ids(pages), pages.refs))
    assert rest_of(room, "read", refs[long]) == body
    assert room.ask("read", refs[long], start=40000).result["text"] == body[40000:]
    assert room.ask("read", refs[edge]).result["text"] == exact and "next" not in room.ask("read", refs[edge]).result
    for start in (-1, 45000, 45001, 10 ** 30, "0", "20000", 1.0, True, None):
        assert room.ask("read", refs[long], start=start) == GONE, start
    mark = room.ask("read", refs[long]).result["sources"][0]["source"]
    size = len(text_of(room, room.t1, 1, 2))
    assert room.ask("source", mark, start=size - 1).result["text"] and room.ask("source", mark, start=size) == GONE


# -- 가림 ----------------------------------------------------------------------------------------------------------------
SECRET = "가짜비밀" * 15


def cover(text: str) -> tuple[str, int]:
    return text.replace(SECRET, "[가림]"), text.count(SECRET)


def test_text_is_covered_before_it_is_cut(room, seed):
    """20000자 경계에 걸친 값은 나눈 뒤에 가리면 양쪽 조각에 반씩 남는다."""
    room.know = DevKnowledge(room.mem, room.scope, cover)
    body = "가" * (20000 - 45) + SECRET + "나" * 20000 + SECRET + "다" * 9
    seed.user(room.t1, body, ["lead"])
    mid = room.add("검수 긴 글", room.src(room.t1, 7, 7), route="auto", body=body)
    row = room.rows()[mid]
    original = text_of(room, room.t1, 7, 7)
    for op, mark, raw in (("read", row["ref"], body), ("source", row["sources"][0]["source"], original)):
        head = raw.index(SECRET)
        assert head < 20000 < head + len(SECRET)  # 머리줄이 붙은 원문에서도 값이 경계에 걸친다
        assert rest_of(room, op, mark) == cover(raw)[0]
        pieces, start = [], 0
        while start is not None:
            pieces.append(room.ask(op, mark, start=start).result)
            start = pieces[-1].get("next")
        assert {p["masked"] for p in pieces} == {2} and not [p for p in pieces if "가짜" in p["text"] or "비밀" in p["text"]]
        size = len(cover(raw)[0])  # 자리는 가린 글의 자리다
        assert size < len(raw) and room.ask(op, mark, start=size) == GONE and room.ask(op, mark, start=size - 1).result["text"]


def test_lines_and_titles_are_covered_and_counted(room):
    room.know = DevKnowledge(room.mem, room.scope, cover)
    room.raw("UPDATE topics SET title = ? WHERE id = ?", f"개발 {SECRET}", room.t1)
    ids = [room.add(f"P{n}{SECRET * (n % 2)}", room.src(room.t1, 1, 2), route="auto") for n in range(25)]
    for op, args in (("index", ()), ("search", ("검수",))):
        pages = room.pages(op, *args)
        assert not [a for a in pages if SECRET in json.dumps(a.result, ensure_ascii=False)]
        rows = [a.result["rows"] for a in pages]
        assert [a.result["masked"] for a in pages] == [sum(r["line"].count("[가림]") + 1 for r in page) for page in rows]
        assert sum(a.result["masked"] for a in pages) == 12 + 25 and {tuple(r["dev"]) for page in rows for r in page} == {("개발 [가림]",)}
    row = room.rows()[ids[1]]
    got = room.ask("read", row["ref"]).result
    assert (got["line"], got["dev"]) == (row["line"], ["개발 [가림]"]) and "[가림]" in got["line"]
    assert got["masked"] == got["text"].count("[가림]") == 1


ACCOUNT = "gildong"
HOME = f"/Users/{ACCOUNT}/work/hejo"


def test_a_covered_value_cannot_be_found(room, clock):
    """찾기는 팀장이 받는 글에 남은 낱말만 본다. 가려진 값은 건수로도, 차례로도, 이어 읽기로도 드러나지 않는다."""
    room.know = DevKnowledge(room.mem, room.scope, veil)
    lead = room.src(room.t1, 1, 2)
    ids = [room.add(f"P{n}", lead, route="auto", body=f"검수 자리는 {HOME}/{n} 이다") for n in range(21)]
    line = room.add(f"검수 자리 {HOME} 를 정함", lead, route="auto", body="검수 자리")
    # 키워드는 팀장에게 주지 않는 글이다. 대화의 경로에서 옮겨 적은 계정 이름이 키워드에만 있어도 드러나지 않는다
    named = room.mem.add(kind=KIND_DECISION, line="검수 계정", body="검수 자리", keywords=(ACCOUNT, "work"), sources=(lead,))
    room.marks[named.id] = "계정"
    room.mem.set_zone(named.id, zone_new("auto", named, (lead,)))
    clock.advance(60)
    plain = room.add("검수 이름", lead, route="auto", body=f"검수 이름은 {ACCOUNT} 이다")  # 가려지지 않는 자리에 있는 같은 낱말

    rows = room.rows()
    assert set(rows) == {*ids, line, named.id, plain}
    assert not [i for i in (*ids, named.id) if ACCOUNT in room.ask("read", rows[i]["ref"]).result["text"]]
    for word in (ACCOUNT, ACCOUNT.upper(), ACCOUNT[:4], "Users", "work", "hejo"):
        got = room.ask("search", word, old=True)
        assert (got.result["total"], room.ids(got)) == ((1, [plain]) if word.lower() in ACCOUNT else (0, [])), word
        assert "next" not in got.result
    # 다른 낱말과 함께 물어도 같은 건수이고, 가려진 낱말이 맞은 것으로 앞서지 않는다
    room.write(ids[3], body=f"검수 자리는 {HOME} 이다")
    clock.advance(60)
    room.write(ids[4], body="검수 자리는 아직 없다")
    alone, both = room.ask("search", "검수 자리"), room.ask("search", f"검수 자리 work {ACCOUNT}x")
    assert both.result["rows"] == alone.result["rows"] and both.result["total"] == alone.result["total"] == 24
    assert room.ids(alone)[0] == ids[4]


def test_the_cover_mark_itself_is_not_a_word_to_find(room):
    """가린 자리의 `[가림]`은 글이 아니다. 가려진 값에 그 낱말이 들어 있어도 드러나지 않는다."""
    room.know = DevKnowledge(room.mem, room.scope, veil)
    room.add("자리", room.src(room.t1, 1, 2), route="auto", body="검수 자리는 /Users/가림/work 이다")
    rule = room.add("가림 규칙", room.src(room.t1, 1, 2), route="auto")
    assert room.ids(room.ask("search", "가림")) == [rule]


def test_without_a_mask_the_text_is_as_it_is(room):
    mid = room.add(f"줄 {SECRET}", room.src(room.t1, 1, 2), route="auto")
    row = room.rows()[mid]
    got = room.ask("read", row["ref"]).result
    assert SECRET in row["line"] and got["text"] == room.mem.get(mid).body
    assert got["masked"] == room.ask("index").result["masked"] == room.ask("source", row["sources"][0]["source"]).result["masked"] == 0


@pytest.mark.parametrize("broken", [lambda text: 1 / 0, lambda text: int(text), lambda text: text, lambda text: None,
                                    lambda text: (None, 1), lambda text: (text, None)])
def test_a_failing_mask_gives_no_text(room, broken):
    """가리지 못하면 답 전체가 오류다. 거절(not_found·restart)로 바꾸지 않고, 까닭에 든 글도 옮기지 않는다."""
    m = room.common()
    rows = room.rows()
    row = rows[m["M2"]]
    held = room.ask("source", rows[m["M3"]]["sources"][0]["source"])
    room.know = DevKnowledge(room.mem, room.scope, broken)
    for op, args in (("index", ()), ("search", ("검수",)), ("read", (row["ref"],)), ("source", (row["sources"][0]["source"],))):
        with pytest.raises(RuntimeError) as caught:
            getattr(room.know, op)(*args)
        assert not isinstance(caught.value, Refused) and caught.value.args == ("글을 가리지 못했습니다.",)
        assert caught.value.__context__ is None and caught.value.__cause__ is None
    assert room.ask("read", m["M4"]) == GONE and room.ask("index", cursor="20.0") == AGAIN
    assert room.ask("source", rows[m["M3"]]["sources"][0]["source"]) == held  # 줄 글이 없는 답은 그대로다


# -- 거둔 것의 수 --------------------------------------------------------------------------------------------------------
def test_revoked_counts_what_was_taken_back(room):
    m = room.common()
    rows = room.rows()
    given = {"refs": [rows[m[n]]["ref"] for n in ("M1", "M2", "M3", "M14")], "ranges": [[room.t1, 1, 2], [room.t1, 3, 4]]}
    count = room.know.revoked
    assert count(given) == count({}) == count(None) == count({"refs": [], "ranges": []}) == 0

    # 거둔 것이 아니다: 구역 안에서 고쳐 써짐, 출처 범위가 바뀜, 대체됨
    room.write(m["M2"], body="검수 고쳐 씀", sources=(room.src(room.t1, 1, 4),))
    room.mem.update(m["M3"], status=STATUS_SUPERSEDED, superseded_by=m["M14"])
    assert count(given) == 0

    item, zone = room.mem.get(m["M2"]), room.zone(m["M2"])
    room.mem.set_zone(m["M2"], "out")  # 뺌
    assert count(given) == 1 and count({**given, "refs": given["refs"] * 2}) == 1
    room.mem.set_zone(m["M2"], zone_new("put", item, room.mem.sources(item.id)))  # 뺐다가 다시 넣음
    assert count(given) == 1
    room.mem.set_zone(m["M2"], zone)
    assert count(given) == 0
    body = room.mem.get(m["M14"]).body
    room.mem.update(m["M14"], body="넣은 뒤 다른 글")  # `note`는 적은 그대로일 때만 구역 안이다
    assert count(given) == 1
    room.mem.update(m["M14"], body=body)
    assert count(given) == 0
    room.mem.update(m["M3"], status=STATUS_REMOVED)
    assert count(given) == 1

    room.raw("UPDATE messages SET cleared = 1 WHERE topic_id = ? AND seq = 3", room.t1)  # 건넨 원문의 글이 지워짐
    assert count({"ranges": given["ranges"]}) == 1
    assert count(given) == 3  # M2(출처가 지워짐), M3, 원문 하나
    room.scope.set_managed("lead", False)
    assert count(given) == 4


def test_revoked_counts_what_it_cannot_read(room):
    m = room.common()
    ref, count = room.rows()[m["M2"]]["ref"], room.know.revoked
    t1 = room.t1
    for bad in ("x", 3, [], [ref], True, {"other": [ref]}, {"refs": ref}, {"refs": None}, {"ranges": "x"}, {"ranges": {"a": 1}}):
        assert count(bad) == 1, bad
    for bad in (None, m["M2"], [ref]):
        assert count({"refs": [bad]}) == 1, bad
    for bad in (None, [t1, 1], [t1, "1", 2], [t1, True, 2], [t1, 2, 1], [t1, 1, 2 ** 70], [None, 1, 2], ["t_none", 1, 2]):
        assert count({"ranges": [bad]}) == 1, bad
    assert count({"refs": [ref, 1, None], "ranges": [[room.t1, 1, 2], 5]}) == 3


# -- 연결을 읽지 못함 ----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("links", [None, lambda: None, lambda: {}, lambda: 1 / 0], ids=["unset", "none", "shape", "error"])
def test_everything_is_outside_without_links(room, links):
    m = room.common()
    room.big()
    rows, first = room.rows(), room.ask("index")
    room.scope.dev_links = links
    room.outside.update(room.marks)
    assert room.ask("index") == room.ask("search", "검수", old=True) == EMPTY
    assert room.ask("index", cursor=first.result["next"]) == AGAIN
    assert {room.ask("read", r["ref"]) for r in rows.values()} == {GONE}
    assert {room.ask("source", s["source"]) for r in rows.values() for s in r["sources"]} == {GONE}
    assert room.know.revoked({"refs": [rows[m["M2"]]["ref"]]}) == 1


def test_an_answer_is_made_of_one_moment(room, monkeypatch):
    """판정하는 사이에 다른 쓰기가 끼어들지 못한다. 연결은 그 밖에서 읽는다(개발실이 다른 잠금을 쓸 수 있다)."""
    room.common()
    depth = []
    monkeypatch.setattr(room.scope, "dev_links", lambda: depth.append(room.mem.store._depth) or room.links)
    judge = room.scope.dev_zone
    monkeypatch.setattr(room.scope, "dev_zone", lambda *a: depth.append(room.mem.store._depth) or judge(*a))
    assert room.ask("index").result["total"] == 3
    assert depth[0] == 0 and set(depth[1:]) == {1}


def test_items_inside_keep_the_status_set(room):
    """지운 것 말고는 모든 상태의 항목이 판정을 받는다."""
    ids = {s: room.add(s, room.src(room.t1, 1, 2), route="auto") for s in STATUSES}
    for status, mid in ids.items():
        if status != STATUS_ACTIVE:
            room.mem.update(mid, status=status)
    room.outside.add(ids[STATUS_REMOVED])
    assert set(room.rows()) == set(ids.values()) - {ids[STATUS_REMOVED]}
    assert set(room.ids(room.ask("index"))) == {ids[STATUS_ACTIVE], ids[STATUS_STALE]}
