"""헤드 지정 값과 관리 범위 판정(`head.scope`) 시험. 실제 `MemoryStore`와 심은 대화로 본다."""

from __future__ import annotations

from collections import Counter
from dataclasses import replace

import pytest

from fake_hermes import FakeHermes
from hejo_app.head.scope import Scope, lead_texts
from hejo_app.head.types import (
    KIND_DECISION,
    KIND_OPEN_ITEM,
    KIND_RECORD,
    KIND_TOPIC_SUMMARY,
    KIND_USER_FACT,
    PAUSE_MEMORY_PROFILE_MISSING,
    PAUSE_RATE_LIMIT,
    STATUS_ACTIVE,
    STATUS_ARCHIVED,
    STATUS_REMOVED,
    STATUS_STALE,
    STATUS_SUPERSEDED,
    STATUSES,
    ZONE_REASONS,
    DevLinks,
    MemorySource,
    PurgePlan,
    zone_new,
    zone_parse,
    zone_renew,
)


def _msgs(mem, tid):
    return mem.messages(tid)


# -- 지정 ----------------------------------------------------------------------------------------------------------------
def test_assign_and_clear_bump_revision(mem):
    sc = Scope(mem)
    assert sc.head() == ""
    assert sc.memory_profile() == ""

    st = sc.assign("hera", "")
    assert (st.profile, st.memory_profile, st.revision) == ("hera", "", 1)
    assert mem.state().revision == 1
    assert sc.head() == "hera"
    assert sc.memory_profile() == "hera"

    st = sc.assign("hera", "scribe")
    assert (st.profile, st.memory_profile, st.revision) == ("hera", "scribe", 2)
    assert sc.memory_profile() == "scribe"

    st = sc.assign("", "")
    assert (st.profile, st.memory_profile, st.revision) == ("", "", 3)
    assert sc.head() == ""
    assert sc.memory_profile() == ""


def test_maintenance_respects_explicit_names_and_existing_roles(mem):
    sc = Scope(mem)
    admin = FakeHermes()
    sc.assign("hera", "hejo-memory")
    assert sc.resolve_maintenance(admin, {"hera"}, set()) == ("", None)
    sc.assign("hera", "")
    known = {"hera", "hejo-memory"}
    admin.add_profile("hejo-memory", "hejo-memory")
    assert sc.resolve_maintenance(admin, known, {"hejo-memory"}) == ("hera", "internal_profile_unavailable")
    assert sc.resolve_maintenance(admin, known, set()) == ("hejo-memory", None)
    assert not admin.calls_of("create_profile")
    assert mem.state().memory_profile == ""


def test_assign_maint_owner_change_clears_session_and_profile_pause(mem):
    sc = Scope(mem)
    sc.assign("hera", "")
    mem.save_state(replace(mem.state(), maint_profile="hera", maint_session_id="sess-1",
                           last_summary_at="2026-01-01T00:00:00Z", hour_window="2026-01-01T00", hour_turns=4,
                           paused_until="9999-12-31T00:00:00Z", pause_reason=PAUSE_MEMORY_PROFILE_MISSING))

    st = sc.assign("hera", "scribe")  # 정리 담당 hera → scribe
    assert (st.maint_profile, st.maint_session_id) == ("", "")
    assert (st.paused_until, st.pause_reason) == (None, None)
    assert st.last_summary_at == "2026-01-01T00:00:00Z"
    assert (st.hour_window, st.hour_turns) == ("2026-01-01T00", 4)
    assert mem.state() == st


def test_assign_same_maint_owner_keeps_session(mem):
    sc = Scope(mem)
    sc.assign("hera", "scribe")
    mem.save_state(replace(mem.state(), maint_profile="scribe", maint_session_id="sess-1"))
    st = sc.assign("zeus", "scribe")  # 헤드만 바뀌고 정리 담당은 그대로
    assert (st.profile, st.revision) == ("zeus", 2)
    assert (st.maint_profile, st.maint_session_id) == ("scribe", "sess-1")

    sc.assign("", "")
    mem.save_state(replace(mem.state(), maint_profile="x", maint_session_id="sess-2"))
    st = sc.assign("", "")  # 미지정 → 미지정
    assert (st.maint_profile, st.maint_session_id, st.revision) == ("x", "sess-2", 4)


def test_assign_keeps_other_pause_reason(mem):
    sc = Scope(mem)
    sc.assign("hera", "")
    mem.save_state(replace(mem.state(), maint_session_id="s", paused_until="2026-01-01T00:30:00Z", pause_reason=PAUSE_RATE_LIMIT))
    st = sc.assign("zeus", "")
    assert st.maint_session_id == ""
    assert (st.paused_until, st.pause_reason) == ("2026-01-01T00:30:00Z", PAUSE_RATE_LIMIT)


# -- 관리 켬/끔 ----------------------------------------------------------------------------------------------------------
def test_is_managed_default_off_head_and_empty(mem):
    sc = Scope(mem)
    assert sc.is_managed("mira") is True  # 행이 없으면 켬
    sc.set_managed("mira", False)
    assert sc.is_managed("mira") is False
    assert mem.scope_rows() == {"mira": False}
    sc.set_managed("mira", True)
    assert sc.is_managed("mira") is True

    sc.assign("hera", "")
    sc.set_managed("hera", False)
    assert sc.is_managed("hera") is True  # 헤드 자신은 늘 켬
    assert sc.is_managed("") is False


# -- 메시지 범위 ---------------------------------------------------------------------------------------------------------
def test_message_scope_three_cases(mem, seed):
    sc = Scope(mem)
    pid = seed.project(members=("mira", "atlas"))
    tid = seed.topic(pid)
    seed.user(tid, "둘에게", ["mira", "atlas"])       # seq 1
    seed.agent(tid, "mira", "미라 답")                # seq 2
    seed.agent(tid, "atlas", "아틀라스 답")           # seq 3
    seed.user(tid, "아틀라스에게만", ["atlas"])       # seq 4
    seed.user(tid, "미라에게만", ["mira"])            # seq 5
    sc.set_managed("atlas", False)

    ms = _msgs(mem, tid)
    assert [m.seq for m in ms] == [1, 2, 3, 4, 5]
    assert [sc.in_scope(m) for m in ms] == [True, True, False, False, True]
    assert [m.seq for m in sc.filter(ms)] == [1, 2, 5]
    assert sc.source_profiles(ms) == ("mira",)

    sc.set_managed("atlas", True)
    assert [m.seq for m in sc.filter(ms)] == [1, 2, 3, 4, 5]
    assert sc.source_profiles(ms) == ("atlas", "mira")


# -- 기억 범위 -----------------------------------------------------------------------------------------------------------
def test_visible_hides_right_after_turning_off(mem, seed):
    sc = Scope(mem)
    t1 = seed.topic(seed.project())
    src = (MemorySource(t1, 1, 3, ("atlas", "mira")),)
    item = mem.add(kind=KIND_DECISION, line="결정", topic_id=t1, sources=src)
    fact = mem.add(kind=KIND_USER_FACT, line="사실")
    assert sc.visible(item, mem.sources(item.id)) is True

    sc.set_managed("atlas", False)
    assert sc.visible(item, mem.sources(item.id)) is False  # purge 전에도 바로 빠진다
    assert sc.visible(fact, mem.sources(fact.id)) is True

    sc.set_managed("atlas", True)
    removed = mem.update(item.id, status=STATUS_REMOVED)
    assert sc.visible(removed, mem.sources(item.id)) is False


def test_purge_plan(mem, seed):
    sc = Scope(mem)
    pid = seed.project()
    ta, tb, tc, td, te = (seed.topic(pid, f"주제{i}") for i in range(5))
    assert tb == "t_0003"
    only = mem.add(kind=KIND_DECISION, line="아틀라스만", topic_id=ta,
                   sources=(MemorySource(ta, 1, 2, ("atlas",)),))
    only_old = mem.add(kind=KIND_DECISION, line="아틀라스만 옛것", topic_id=ta,
                       sources=(MemorySource(ta, 1, 1, ("atlas",)), MemorySource(ta, 3, 3, ("atlas",))))
    mem.update(only_old.id, status=STATUS_SUPERSEDED)
    archived = mem.add(kind=KIND_DECISION, line="보관", topic_id=tc,
                       sources=(MemorySource(tc, 1, 1, ("atlas",)),))
    mem.update(archived.id, status=STATUS_ARCHIVED)
    gone = mem.add(kind=KIND_DECISION, line="지워짐", topic_id=td,
                   sources=(MemorySource(td, 1, 1, ("atlas",)),))
    mem.update(gone.id, status=STATUS_REMOVED)
    mixed1 = mem.add(kind=KIND_TOPIC_SUMMARY, line="섞임", topic_id=tb,
                     sources=(MemorySource(tb, 1, 4, ("atlas", "mira")),))
    mixed2 = mem.add(kind=KIND_DECISION, line="섞임 둘", topic_id=tb,
                     sources=(MemorySource(tb, 1, 1, ("atlas",)), MemorySource(tb, 2, 2, ("mira",))))
    other = mem.add(kind=KIND_DECISION, line="미라만", topic_id=te,
                    sources=(MemorySource(te, 1, 1, ("mira",)),))
    fact = mem.add(kind=KIND_USER_FACT, line="사용자 사실")
    assert mixed1.id and mixed2.id and other.id and fact.id

    plan = sc.purge_plan("atlas")
    assert isinstance(plan, PurgePlan)
    assert sorted(plan.delete_ids) == sorted([only.id, only_old.id, archived.id])
    assert plan.rebuild_topics == ("t_0003",)

    assert sc.purge_plan("nobody") == PurgePlan(delete_ids=(), rebuild_topics=())


# -- 「HEJO 개발」 구역 --------------------------------------------------------------------------------------------------
class World:
    """계획서 5-2의 공통 자료(T1~T6, M1~M14). 직원은 헤드 hera, 팀장 lead, 일반 직원 mira. 연결(`links`)만 손으로 만든다."""

    def __init__(self, mem, seed):
        self.mem, self.seed = mem, seed
        self.scope = Scope(mem, external=self)
        self.scope.assign("hera", "")
        pid = seed.project("앱", members=("hera", "lead", "mira"))
        money = seed.project("금융", members=("mira",), kind="finance")
        self.t1, self.t2, self.t3 = seed.topic(pid, "개발 가"), seed.topic(pid, "도구 개발 나"), seed.topic(pid, "관제실")
        self.t4, self.t5, self.t6 = seed.topic(money, "금융"), seed.topic(pid, "다른 프로젝트"), seed.topic(pid, "개인 자료")
        for tid, who in ((self.t1, "lead"), (self.t2, "lead"), (self.t4, "mira"), (self.t5, "mira"), (self.t6, "mira")):
            for n in range(3):
                seed.user(tid, f"물음 {n}", [who])
                seed.agent(tid, who, f"답 {n}")
        self.head = [seed.user(self.t3, "검수는 30분", ["hera"]), seed.agent(self.t3, "hera", "맡겼어요"),
                     seed.user(self.t3, "병원 예약", ["hera"]), seed.agent(self.t3, "hera", "예약했어요"),
                     seed.user(self.t3, "검수는 60분, 그리고 병원은 화요일", ["hera"])]
        mem.protect_session(mem.session_flags(seed.session(self.t6, "mira")))
        self.links = DevLinks(lead_topics={self.t1}, other_topics={self.t2}, leads={self.t1: "lead"},
                              head_messages={self.head[0]: self.t1, self.head[1]: self.t1, self.head[4]: self.t1})

    def is_private(self, flags) -> bool:  # `RecallService.is_private`와 같다
        return self.mem.protected("session." + flags.topic_session_id)

    def src(self, tid: str, first: int, last: int) -> MemorySource:
        return MemorySource(tid, first, last, self.scope.source_profiles(self.mem.messages(tid, after_seq=first - 1, upto_seq=last)))

    def add(self, line: str, *sources: MemorySource, route: str | None = None, kind: str = KIND_DECISION, **fields):
        """기억 하나를 만들고, `route`를 주면 그 길로 구역에 넣는다."""
        item = self.mem.add(kind=kind, line=line, body=f"검수 {line}", keywords=("검수",), sources=sources, **fields)
        if route:
            self.mem.set_zone(item.id, zone_new(route, item, sources))
        return item.id

    def why(self, mid: str, **by) -> str | None:
        return self.scope.dev_zone(self.mem.get(mid), self.mem.sources(mid), self.links, **by)

    def zone(self, mid: str) -> str:
        return self.mem.get(mid).zone

    def raw(self, sql: str, *params) -> None:
        """새 코드를 거치지 않는 쓰기(옛 코드가 하는 것)."""
        self.mem.store.run(sql, params)

    def common(self) -> dict[str, str]:
        m = {
            "M1": self.add("최대 30분", self.src(self.t1, 1, 2), route="auto"),
            "M2": self.add("기본 30분, 총 60분", self.src(self.t1, 3, 4), route="auto"),
            "M3": self.add("관제실에서 정한 것", self.src(self.t3, 1, 1), route="note", user_confirmed=True),
            "M4": self.add("관제실 요약", self.src(self.t3, 1, 4), kind=KIND_TOPIC_SUMMARY, topic_id=self.t3),
            "M5": self.add("검수와 병원", self.src(self.t3, 5, 5), kind=KIND_RECORD),
            "M6": self.add("적금", self.src(self.t4, 1, 2), sensitive=True),
            "M7": self.add("아침형", self.src(self.t1, 1, 1), self.src(self.t1, 3, 3), kind=KIND_USER_FACT),
            "M8": self.add("다른 앱의 색", self.src(self.t5, 1, 2)),
            "M9": self.add("도구의 이름", self.src(self.t2, 1, 2)),
            "M10": self.add("개인 자료의 답", self.src(self.t6, 1, 2)),
            "M11": self.add("출처 없음", kind=KIND_RECORD),
            "M12": self.add("지운 것", self.src(self.t1, 1, 2)),
            "M13": self.add("합친 것", self.src(self.t1, 1, 2), self.src(self.t5, 1, 2)),
            "M14": self.add("총 60분", self.src(self.t3, 5, 5), route="note", user_confirmed=True),
        }
        self.mem.update(m["M1"], status=STATUS_SUPERSEDED, superseded_by=m["M2"])
        self.mem.update(m["M12"], status=STATUS_REMOVED, user_confirmed=True)
        return m


@pytest.fixture
def world(mem, seed) -> World:
    return World(mem, seed)


COMMON_ANSWERS = {
    "M1": None, "M2": None, "M3": None, "M4": "mixed", "M5": "head_only", "M6": "finance", "M7": "user_fact", "M8": "not_linked",
    "M9": "other_target", "M10": "private", "M11": "no_source", "M12": "removed", "M13": "mixed", "M14": None,
}


def test_zone_answers_of_the_common_items(world):
    """계획서 5-2의 정답 칸(K-6의 판정 부분)."""
    m = world.common()
    assert {name: world.why(mid) for name, mid in m.items()} == COMMON_ANSWERS
    counts = Counter(world.why(i.id) for i in world.mem.items(statuses=STATUSES))
    assert (counts["mixed"], counts["head_only"], counts[None]) == (2, 1, 4)


def test_a_wrong_mark_of_the_model_does_not_open_the_zone(world):
    m = world.common()
    for name in ("M4", "M5", "M6", "M7", "M8", "M9", "M10", "M11", "M12", "M13"):
        assert world.why(m[name], by="auto", marked=True) == COMMON_ANSWERS[name], name
        assert world.why(m[name], by="put") == COMMON_ANSWERS[name], name
    assert world.why(m["M11"], by="note", marked=True) == "no_source"


def test_every_item_is_outside_without_links(world):
    m = world.common()
    world.links = None
    for name, mid in m.items():
        for by in ({}, {"by": "note", "marked": True}, {"by": "auto", "marked": True}, {"by": "put"}):
            assert world.why(mid, **by) is not None, (name, by)
    assert world.why(m["M2"]) == world.why(m["M3"]) == "not_linked"


def test_reasons_come_in_the_fixed_order(world):
    """뒤의 이유가 모두 함께 맞는 항목에서 앞의 이유를 하나씩 걷어 낸다. 언제나 남은 것 가운데 가장 앞의 것이 나온다."""
    w = world
    out = w.add("뺀 것", w.src(w.t1, 1, 2), w.src(w.t3, 1, 1))
    w.mem.set_zone(out, "out")
    base = w.mem.get(w.add("볼 것"))
    lead, head = w.src(w.t1, 1, 2), w.src(w.t3, 1, 1)
    far = replace(w.src(w.t5, 1, 2), profiles=("mira",))
    off = replace(w.src(w.t6, 1, 2), profiles=("atlas",))
    tool = w.src(w.t2, 1, 2)
    w.scope.set_managed("atlas", False)

    worst = replace(base, status=STATUS_REMOVED, zone="out", sensitive=True, kind=KIND_USER_FACT)
    seen = [w.scope.dev_zone(item, sources, w.links) for item, sources in (
        (worst, ()),
        (replace(worst, status=STATUS_ACTIVE), ()),
        (replace(worst, status=STATUS_ACTIVE, zone=""), ()),
        (replace(worst, status=STATUS_ACTIVE, zone="", sensitive=False), ()),
        (base, ()),
        (base, (MemorySource(w.t1, 90, 91, ("atlas",)), off, tool, far)),
        (base, (off, tool, far)),
        (base, (replace(off, profiles=("mira",)), tool, far)),
        (base, (tool, far, lead)),
        (base, (far,)),
        (base, (far, head, lead)),
        (base, (head, lead)),
        (base, (lead,)),
        (base, (w.src(w.t1, 5, 6),)),
        (replace(base, zone=zone_new("auto", base, (lead,)), line="바뀐 줄"), (lead,)),
    )]
    assert tuple(seen) == ZONE_REASONS
    assert w.scope.dev_zone(replace(base, zone=zone_new("auto", base, (lead,))), (lead,), w.links) is None


# -- 넣어도 되는지(`by`) ------------------------------------------------------------------------------------------------
def test_which_route_may_put_a_lead_source_in(world):
    w = world
    plain = w.add("팀장 대화의 결정", w.src(w.t1, 1, 2))
    confirmed = w.add("사용자가 고친 결정", w.src(w.t1, 3, 4), user_confirmed=True)
    assert w.why(plain) == "not_marked"
    for by in ("note", "auto"):  # 연결만으로는 들어가지 않는다
        assert w.why(plain, by=by) == w.why(plain, by=by, marked=False) == "not_marked"
        assert w.why(plain, by=by, marked=True) is None
    assert w.why(plain, by="put") is None
    # 사용자 확인 항목에는 자동 길이 소속을 새로 적지 않는다. 헤드는 넣을 수 있다
    assert w.why(confirmed, by="auto", marked=True) == "not_marked"
    assert w.why(confirmed, by="put") is None and w.why(confirmed, by="note", marked=True) is None
    with pytest.raises(ValueError):
        w.why(plain, by="patch")


def test_head_room_source_enters_only_by_note(world):
    w = world
    for sources in ((w.src(w.t3, 1, 1),), (w.src(w.t3, 1, 2),), (w.src(w.t1, 1, 2), w.src(w.t3, 5, 5))):
        mid = w.add("관제실이 낀 결정", *sources)
        assert w.why(mid) == "head_only"
        assert w.why(mid, by="auto", marked=True) == w.why(mid, by="put", marked=True) == "head_only"
        assert w.why(mid, by="note") == "not_marked"
        assert w.why(mid, by="note", marked=True) is None
        # 누가 적었는지는 소속 값의 길로만 안다. 사용자 확인 표시는 근거가 아니다(K-16)
        w.mem.update(mid, user_confirmed=True)
        assert w.why(mid) == w.why(mid, by="put") == "head_only"
        # 자동 길이나 헤드의 넣기로 적힌 값이 있어도 읽을 때 거절한다(K-16 ⑥)
        item = w.mem.get(mid)
        for route in ("auto", "put"):
            w.raw("UPDATE head_memory SET zone = ? WHERE id = ?", zone_new(route, item, sources), mid)
            assert w.why(mid) == "head_only"
        w.mem.set_zone(mid, zone_new("note", item, sources))
        assert w.why(mid) is None


def test_unknown_zone_shape_is_unmarked(world):
    w = world
    mid = w.add("옛 모양", w.src(w.t1, 1, 2), route="auto")
    mark = zone_parse(w.zone(mid))
    for value in (f"dev:{mark.tag}:{mark.digest}", f"dev:edit:{mark.tag}:{mark.digest}", f"dev:auto:{mark.digest}", "dev:", "in",
                  w.zone(mid) + " ", w.zone(mid).upper()):
        w.raw("UPDATE head_memory SET zone = ? WHERE id = ?", value, mid)
        assert w.why(mid) == "not_marked", value


def test_taken_out_item_returns_only_by_the_head(world):
    w = world
    lead, head = w.add("팀장 대화", w.src(w.t1, 1, 2), route="auto"), w.add("관제실", w.src(w.t3, 1, 1), route="note")
    old = zone_parse(w.zone(lead)).tag
    for mid in (lead, head):
        w.mem.set_zone(mid, "out")
        assert w.why(mid) == w.why(mid, by="auto", marked=True) == w.why(mid, by="note", marked=True) == "taken_out"
    assert w.why(lead, by="put") is None and w.why(head, by="put") == "head_only"
    w.mem.set_zone(lead, zone_new("put", w.mem.get(lead), w.mem.sources(lead)))
    assert w.why(lead) is None and zone_parse(w.zone(lead)).tag != old  # 옛 `ref`는 통하지 않는다


def test_near_a_taken_out_item(world):
    w = world
    out = w.add("뺀 것", w.src(w.t1, 2, 4))
    w.mem.set_zone(out, "out")
    twin = w.add("다시 만든 것", w.src(w.t1, 4, 6))
    assert w.why(twin) == w.why(twin, by="auto", marked=True) == w.why(twin, by="auto") == "near_out"
    assert w.why(twin, by="put") is None and w.why(twin, by="note", marked=True) is None  # 헤드는 넣을 수 있다
    # 종류가 다르거나 겹치지 않으면 상관없다
    for other in (w.add("남은 일", w.src(w.t1, 2, 4), kind=KIND_OPEN_ITEM), w.add("뒤의 결정", w.src(w.t1, 5, 6))):
        assert w.why(other) == "not_marked" and w.why(other, by="auto", marked=True) is None
    # 이미 구역 안인 항목에는 적용하지 않는다
    inside = w.add("안에 있던 것", w.src(w.t1, 3, 4), route="auto")
    assert w.why(inside) is None and w.why(inside, by="auto", marked=True) is None
    # 뺀 항목을 나중에 지워도 그 표시는 남는다
    w.mem.update(out, status=STATUS_REMOVED)
    assert w.zone(out) == "out" and w.why(out) == "removed" and w.why(twin) == "near_out"


# -- 읽을 때마다 다시 본다 ----------------------------------------------------------------------------------------------
def test_rewritten_content_leaves_the_zone_until_renewed(world):
    w = world
    auto, note = w.add("결정", w.src(w.t1, 1, 2), route="auto"), w.add("적은 것", w.src(w.t3, 1, 1), route="note")
    for fields in ({"line": "새 줄"}, {"body": "새 본문"}, {"keywords": ("새 낱말",)}):
        for mid in (auto, note):
            before = w.mem.get(mid)
            after = w.mem.update(mid, **fields)
            assert w.why(mid) == "changed", fields
            w.mem.update(mid, **{k: getattr(before, k) for k in fields})
            assert w.why(mid) is None
        after = w.mem.update(auto, **fields)
        w.mem.set_zone(auto, zone_renew(after, w.mem.sources(auto)))
        assert w.why(auto) is None  # 고쳐 쓴 길이 지문을 새로 적었다
    # 적은 그대로일 때만 유효한 `note`는 새로 적히지 않는다
    after = w.mem.update(note, body="다른 글")
    w.mem.set_zone(note, zone_renew(after, w.mem.sources(note)))
    assert w.why(note) == "changed"
    # 내용이 아닌 것은 지문에 들지 않는다
    w.mem.update(auto, status=STATUS_STALE)
    w.mem.touch([auto])
    assert w.why(auto) is None


def test_widened_sources_are_checked_against_the_links_again(world):
    w = world
    mid = w.add("요약", w.src(w.t1, 1, 2), route="auto", kind=KIND_TOPIC_SUMMARY)
    wide = (w.src(w.t1, 1, 6),)
    after = w.mem.update(mid, sources=wide)
    assert w.why(mid) == "changed"
    w.mem.set_zone(mid, zone_renew(after, wide))
    assert w.why(mid) is None
    for extra, reason in ((w.src(w.t5, 1, 1), "mixed"), (w.src(w.t2, 1, 1), "other_target"), (w.src(w.t3, 1, 1), "head_only")):
        sources = (*wide, extra)
        after = w.mem.update(mid, sources=sources)
        assert w.why(mid) == reason
        assert w.scope.dev_zone(replace(after, zone=zone_renew(after, sources)), sources, w.links) == reason  # 지문을 맞춰도 같다


def test_items_changed_by_the_old_code(world):
    """K-13 ④의 판정 부분과 ⑤의 X·X2: 옛 코드는 `zone`을 모른 채 글과 출처를 고친다."""
    w = world
    x, x2, y, z = (w.add(name, w.src(w.t1, 1, 2), route="auto") for name in ("X", "X2", "Y", "Z"))
    w.raw("UPDATE head_memory SET body = '개인 이야기', user_confirmed = 1, version = version + 1 WHERE id = ?", x)
    w.raw("UPDATE head_memory SET body = '다른 개발 이야기', version = version + 1 WHERE id = ?", x2)
    w.raw("INSERT INTO head_memory_sources(memory_id, topic_id, seq_from, seq_to, profiles) VALUES (?, ?, 1, 2, '[\"mira\"]')", y, w.t5)
    w.raw("UPDATE head_memory SET status = 'stale', version = version + 1 WHERE id = ?", z)
    assert [w.why(i) for i in (x, x2, y, z)] == ["changed", "changed", "mixed", None]
    assert w.why(x, by="auto", marked=True) == "not_marked"
    assert w.why(x2, by="auto", marked=True) is None
    assert w.why(y, by="auto", marked=True) == "mixed"


def test_a_lost_source_message_closes_the_item(world):
    w = world
    m14, wide = w.add("총 60분", w.src(w.t3, 5, 5), route="note"), w.add("요약", w.src(w.t1, 1, 6), route="auto")
    w.raw("UPDATE messages SET cleared = 1 WHERE topic_id = ? AND seq = 4", w.t1)  # 직원 답의 도장(허락한 일)은 지움이 아니다
    assert w.why(m14) is None and w.why(wide) is None
    w.raw("UPDATE messages SET cleared = 1 WHERE topic_id = ? AND seq = 3", w.t1)
    w.raw("DELETE FROM messages WHERE id = ?", w.head[4])
    assert w.why(m14) == w.why(wide) == w.why(m14, by="note", marked=True) == "source_gone"


def test_a_session_that_read_private_material_closes_its_answers(world):
    w = world
    asked, answered = w.add("물음", w.src(w.t1, 1, 1), route="auto"), w.add("답", w.src(w.t1, 1, 2), route="auto")
    w.mem.protect_session(w.mem.session_flags(w.seed.session(w.t1, "lead")))
    assert w.why(asked) is None and w.why(answered) == w.why(answered, by="put") == "private"


def test_answers_to_pass_on_are_private_unless_known_otherwise(world, mem):
    """시험 과제의 답에만 쓰는 판정이다. 세션이 없거나 판정할 곳이 없으면 보호된 것으로 본다. 다른 판정의 뜻은 그대로다."""
    w = world
    w.seed.session(w.t1, "lead")
    gone = replace(w.mem.messages(w.t6)[1], topic_id="t_gone")
    assert w.scope.private_answers(w.t1, "lead") is False and w.scope.private_answers(w.t6, "mira") is True
    assert w.scope.private_answers("t_gone", "mira") is True and w.scope.private_answers(w.t1, "mira") is True
    assert Scope(mem).private_answers(w.t1, "lead") is True
    assert w.scope.in_scope(gone) is True


def test_what_others_were_asked_in_a_protected_talk_closes_the_item(world):
    """개인 자료를 읽은 직원이 있는 팀장 대화에서는 팀장에게 보내지 않은 사용자 글도 개인 자료다. 팀장이 직접 받은 글과, 원문을 주지 않는
    관제실 글에서 헤드가 적은 것은 그대로다."""
    w = world
    w.seed.user(w.t1, "헤드에게만", ["hera"])        # 7
    w.seed.user(w.t1, "둘에게", ["hera", "lead"])    # 8
    asked = w.add("헤드에게 물은 것", w.src(w.t1, 7, 7), route="auto")
    kept = [w.add("둘에게 물은 것", w.src(w.t1, 8, 8), route="auto"), w.add("팀장과 나눈 것", w.src(w.t1, 1, 2), route="auto"),
            w.add("관제실에서 정한 것", w.src(w.t3, 1, 1), route="note")]
    assert [w.why(mid) for mid in (asked, *kept)] == [None] * 4
    for tid in (w.t1, w.t3):
        w.mem.protect_session(w.mem.session_flags(w.seed.session(tid, "hera")))
    assert w.why(asked) == w.why(asked, by="put") == w.why(asked, by="auto", marked=True) == "private"
    assert [w.why(mid) for mid in kept] == [None] * 3


@pytest.mark.parametrize("outside", ["answer", "asked"])
def test_a_message_outside_management_closes_the_item(world, outside):
    """정리 담당은 관리 밖의 글을 빼고 읽지만, 출처는 처음 글부터 끝 글까지이고 관련 직원에도 그 직원이 없다. 판정은 범위 안의 글을 본다."""
    w = world
    w.scope.set_managed("mira", False)
    w.seed.agent(w.t1, "mira", "미라의 답") if outside == "answer" else w.seed.user(w.t1, "미라에게만", ["mira"])  # 7
    w.seed.agent(w.t1, "lead", "답")                                                                             # 8
    w.seed.user(w.t1, "둘에게", ["lead", "mira"])                                                                 # 9: 범위 안이다
    source = w.src(w.t1, 5, 8)
    assert source == MemorySource(w.t1, 5, 8, ("lead",))
    mid = w.add("사이에 낀 결정", source, route="auto")
    assert w.why(mid) == w.why(mid, by="put") == w.why(mid, by="auto", marked=True) == "unmanaged"
    assert w.why(w.add("관제실이 낀 결정", source, w.src(w.t3, 1, 1), route="note"), by="note", marked=True) == "unmanaged"
    assert w.why(w.add("앞의 결정", w.src(w.t1, 5, 6), route="auto")) is None
    assert w.why(w.add("뒤의 결정", w.src(w.t1, 8, 9), route="auto")) is None
    assert w.scope.visible(w.mem.get(mid), (source,))  # 본문은 관리 중인 글에서만 나왔다. 헤드에게는 그대로 보인다


def test_the_zone_taken_from_an_unlisted_author_does_not_come_back(world):
    """관련 직원 목록에 없던 직원도 그 범위에서 답했으면 출처에 낀 직원이다. 켰다가 끄면 거두고, 다시 켜도 돌아오지 않는다."""
    w = world
    w.scope.set_managed("mira", False)
    w.seed.agent(w.t1, "mira", "미라의 답")
    w.seed.agent(w.t1, "lead", "답")
    mid, other = w.add("사이에 낀 결정", w.src(w.t1, 5, 8), route="auto"), w.add("앞의 결정", w.src(w.t1, 5, 6), route="auto")
    w.scope.set_managed("mira", True)
    assert w.why(mid) is None  # 이제는 모두 관리 중인 직원의 글이다
    w.scope.set_managed("mira", False)
    assert w.zone(mid) == "" and w.why(mid) == "unmanaged" and w.why(other) is None
    w.scope.set_managed("mira", True)
    assert w.why(mid) == "not_marked" and w.why(other) is None


# -- 거둔 소속은 되살아나지 않는다 ---------------------------------------------------------------------------------------
def test_turning_management_off_takes_the_zone_away_at_once(world):
    """K-5의 판정 부분: 정리 작업이 돌기 전에 다시 켜도 옛 소속은 없다."""
    w = world
    m = w.common()
    taken = w.add("뺀 것", w.src(w.t1, 5, 6))
    w.mem.set_zone(taken, "out")
    kept = {name: w.zone(m[name]) for name in ("M3", "M14")}
    before = {i: w.mem.get(i) for i in (*m.values(), taken)}

    w.scope.set_managed("lead", False)
    assert w.zone(m["M1"]) == w.zone(m["M2"]) == "" and w.zone(taken) == "out"
    assert w.why(m["M2"]) == "unmanaged"
    assert {name: w.zone(m[name]) for name in kept} == kept and w.why(m["M3"]) is None and w.why(m["M14"]) is None
    assert {i: replace(w.mem.get(i), zone=old.zone) for i, old in before.items()} == before  # 소속 말고는 그대로

    w.scope.set_managed("lead", True)
    assert w.why(m["M1"]) == w.why(m["M2"]) == "not_marked"
    assert w.zone(m["M1"]) == w.zone(m["M2"]) == ""
    # 값이 남아 있는 동안에도 읽을 때 관리 끔을 본다(옛 코드가 끈 경우)
    item = w.mem.get(m["M2"])
    w.mem.set_zone(item.id, zone_new("auto", item, w.mem.sources(item.id)))
    w.mem.set_scope("lead", False)
    assert w.why(item.id) == "unmanaged"


def test_turning_management_off_is_one_transaction(world, monkeypatch):
    w = world
    mid = w.add("결정", w.src(w.t1, 1, 2), route="auto")
    zone, epoch = w.zone(mid), w.scope.approval_epoch
    with monkeypatch.context() as patch:
        patch.setattr(w.mem, "clear_zone", lambda **_: 1 / 0)
        with pytest.raises(ZeroDivisionError):
            w.scope.set_managed("lead", False)
    assert w.scope.is_managed("lead") and w.scope.approval_epoch == epoch and w.zone(mid) == zone


def test_leaving_the_head_seat_takes_the_zone_away(world):
    """헤드는 관리 끔 행이 있어도 관리 중이다. 헤드에서 내려와 관리 밖이 되는 순간이 관리 끔과 같다."""
    w = world
    w.scope.assign("lead", "")
    w.scope.set_managed("lead", False)
    mid = w.add("헤드였을 때", w.src(w.t1, 1, 2), route="auto")
    room = w.add("관제실", w.src(w.t3, 1, 1), route="note")
    taken = w.add("뺀 것", w.src(w.t1, 5, 6))
    w.mem.set_zone(taken, "out")
    assert w.why(mid) is None

    w.scope.assign("lead", "scribe")  # 정리 담당만 바뀌면 그대로
    assert w.why(mid) is None
    w.scope.assign("hera", "")
    assert w.zone(mid) == "" and w.why(mid) == "unmanaged" and w.zone(taken) == "out"
    w.scope.assign("lead", "")
    assert w.why(mid) == "not_marked"
    assert w.why(room) is None  # 관리 중인 직원만 낀 항목은 그대로다

    item = w.mem.get(mid)
    w.mem.set_zone(mid, zone_new("auto", item, w.mem.sources(mid)))
    w.scope.assign("", "")  # 지정을 지워도 같다
    assert w.zone(mid) == ""


def test_changing_the_head_keeps_the_zone_of_a_managed_profile(world):
    w = world
    m3 = w.add("관제실", w.src(w.t3, 1, 1), route="note")
    w.scope.assign("mira", "")  # hera는 내려와도 관리 켬이다
    assert w.why(m3) is None


def test_the_head_side_does_not_look_at_the_zone(world):
    w = world
    mid = w.add("결정", w.src(w.t1, 1, 2))
    for value in ("", "out", zone_new("auto", w.mem.get(mid), w.mem.sources(mid))):
        w.mem.set_zone(mid, value)
        assert w.scope.visible(w.mem.get(mid), w.mem.sources(mid)) is True


# -- 원문을 줄 수 있는지 -------------------------------------------------------------------------------------------------
def test_source_text_is_given_only_for_the_lead_topic(world):
    w = world
    ok = w.scope.source_text_ok
    assert ok(w.src(w.t1, 1, 1), w.links) and ok(w.src(w.t1, 1, 6), w.links)
    for tid, first, last in ((w.t3, 1, 1), (w.t3, 2, 2), (w.t3, 5, 5), (w.t3, 1, 5), (w.t2, 1, 2), (w.t5, 1, 2)):
        assert ok(MemorySource(tid, first, last), w.links) is False
    assert ok(w.src(w.t1, 1, 1), None) is False
    assert ok(MemorySource(w.t1, 1, 99), w.links) is False and ok(MemorySource("t_none", 1, 1), w.links) is False
    # 두 곳에 함께 걸리면 주지 않는다
    first = w.mem.messages(w.t1)[0].id
    assert ok(w.src(w.t1, 1, 2), replace(w.links, head_messages={first: w.t1})) is False
    assert ok(w.src(w.t1, 1, 2), replace(w.links, other_topics={w.t1})) is False


def test_lead_texts_keep_the_leads_own_and_judge_the_rest(world):
    """팀장이 쓴 글과 직접 받은 글은 관리와 보호를 묻지 않는다. 누가 팀장인지 모르면 그 글도 다른 직원의 글처럼 본다."""
    w = world
    w.seed.user(w.t1, "미라에게만", ["mira"])         # 7
    w.seed.agent(w.t1, "mira", "미라의 답")          # 8
    w.seed.user(w.t1, "둘에게", ["mira", "lead"])    # 9

    def seqs(links, tid=w.t1, texts=w.scope.lead_texts):
        return [m.seq for m in texts(w.mem.messages(tid), links)]

    own, unknown = [1, 2, 3, 4, 5, 6, 9], replace(w.links, leads={})
    assert seqs(w.links) == seqs(unknown) == [*range(1, 10)]
    assert seqs(w.links, texts=lead_texts) == own and seqs(unknown, texts=lead_texts) == []   # 판정이 없을 때
    w.scope.set_managed("mira", False)
    w.scope.set_managed("lead", False)
    assert seqs(w.links) == own and seqs(unknown) == []
    w.scope.set_managed("mira", True)
    w.mem.protect_session(w.mem.session_flags(w.seed.session(w.t1, "lead")))
    assert seqs(w.links) == [1, 2, 3, 4, 5, 6, 8, 9]
    # 자리의 규칙은 원문과 같다: 관제실·도구 개발·이어지지 않은 대화의 글은 팀장의 것이어도 주지 않는다
    assert [seqs(w.links, tid) for tid in (w.t2, w.t3, w.t5)] == [[]] * 3 and seqs(None) == []
    assert seqs(replace(w.links, other_topics={w.t1})) == []
    assert seqs(replace(w.links, head_messages={w.mem.messages(w.t1)[0].id: w.t1})) == [2, 3, 4, 5, 6, 8, 9]
