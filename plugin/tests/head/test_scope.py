"""헤드 지정 값과 관리 범위 판정(`head.scope`) 시험. 실제 `MemoryStore`와 심은 대화로 본다."""

from __future__ import annotations

from dataclasses import replace

from fake_hermes import FakeHermes
from hejo_app.head.scope import Scope
from hejo_app.head.types import (
    KIND_DECISION,
    KIND_TOPIC_SUMMARY,
    KIND_USER_FACT,
    PAUSE_MEMORY_PROFILE_MISSING,
    PAUSE_RATE_LIMIT,
    STATUS_ARCHIVED,
    STATUS_REMOVED,
    STATUS_SUPERSEDED,
    MemorySource,
    PurgePlan,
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
