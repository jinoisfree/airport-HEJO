"""푸시할 것 없이 끝난 개발(계약 6절 **끝남**·**끝남 알림**). 실제 개발 작업 서비스와 SQLite, 가짜 연결부·가짜 대화.

보호하는 것: 끝남의 판정과 "모름", 다시 움직인 작업, 발주·푸시 준비를 막고 푸는 결정(실제 Git 사본과 실제 basesync), 팀장 알림 한 번과
헤드 보고의 출처, 이전 판 DB와 되돌렸다 다시 적용한 DB. 이름의 T-…는 수락 시험 명세의 번호다.
"""

import json
import os
import sqlite3
import threading

import pytest

from hejo_app.studio import conflicts
from hejo_app.studio.development import basesync
from hejo_app.studio.development import flow as flows
from hejo_app.studio.development import lead as leads
from hejo_app.studio.development.policy import TAB_LIMIT
from hejo_app.studio.paseo import PaseoUnavailable
from test_basesync import Repo, git
from test_development_lead import (  # noqa: F401 (env는 fixture)
    CHOICE, FOLLOW, LEAD, PLAN_LIMIT, PUSH_TARGET, START, command, denied, env, raw_view, relays, run,
)
from test_head_link import (  # noqa: F401 (dev·paseo는 fixture)
    HEAD, OTHER, QUESTION, SERVER, answered, begun, dev, ended, iso, job_of, listed, nudge, paseo, place, pushed,
    record, rows, start, tell, values, work,
)

HOUR = 3600
DOWN = PaseoUnavailable("down", code="timeout")
DONE = {"attention": None, "stage": "done", "status": "departed", "hold": None}
FINISHED = "맡긴 일이 끝났어요"


def titled(env, topic, title=FINISHED):
    return [t for t in relays(env, topic) if t.startswith(f"{leads.RELAY_PREFIX} {title}")]


def sources(env):
    """끝남 알림이 헤드 보고에 넘긴 출처(헤드 주제, 헤드 글)를 보낸 순서로."""
    return [(topic, message) for _, topic, message in env.chat.ended]


def ticks(env, count=1):
    for _ in range(count):
        env.service.tick()


def in_list(env, topic):
    [found] = [i for i in command(env, dict(command="list", developer=LEAD))["items"] if i["topic_id"] == topic]
    return found.get("finished")


def places(env, topic, head=HEAD):
    """끝남을 보이는 네 곳: 상태 조회, 목록 조회, 헤드 주제의 dev_link, dev_list."""
    link = values(env, head)
    [row] = [i for i in listed(env, head) if i["topic_id"] == topic]
    return job_of(env, topic).get("finished"), in_list(env, topic), link["stage"] == "done", row["ended"]


ENDED, GOING = (True, True, True, True), (None, None, False, False)


def edit(env, topic, **changes):
    """저장값을 낡게 바꾼다."""
    changes = {k: json.dumps(v) if isinstance(v, (dict, list)) else v for k, v in changes.items()}
    with sqlite3.connect(env.service.db_path) as db:
        db.execute(f"UPDATE studio_jobs SET {','.join(f'{k}=?' for k in changes)} WHERE topic_id=?",
                   (*changes.values(), topic))


def by_message(env, topic, n=0):
    return run(env, job_of(env, topic), "message", f"req_message_{n}", text="이어서 해 주세요", to="paseo")


def by_tab(env, topic, n=0):
    job = job_of(env, topic)
    return run(env, job, "message", f"req_tab_{n}", text="이어서 해 주세요", tab=job["session"])


def by_flow(env, topic, n=0):
    return run(env, job_of(env, topic), "flow", f"req_flow_{n}", action="begin_development", input=START)


def by_new_tab(env, topic, n=0):
    return run(env, job_of(env, topic), "tab_create", f"req_new_{n}", prompt="따로 확인해 주세요")


def by_lead(env, topic, n=0):
    return nudge(env, topic, f"k{n}")


# 재개 명령과 그 명령이 부르는 연결부 메서드.
RESUMES = [(by_message, "send"), (by_tab, "send"), (by_flow, "flow_invoke"), (by_new_tab, "ensure_tab"), (by_lead, "send")]
RESUME_IDS = ["message", "tab_message", "flow", "tab_create", "lead_tell"]


# ---- 판정(T-2.3) ----

def facts(raw=None, **changes):
    raw = raw_view("s", "/", progress="no_push", **(raw or {}))
    found = dict(flow=flows.view(raw), state="waiting", questions=[], targets=leads.push_targets(raw), push_state=None,
                 session="s", tabs=[tab("s")], answer=dict(key="p1", at=100.0, text="끝"), resumed=None, now=1000.0)
    return dict(found, **changes)


def tab(ident="t", state="waiting", pending=0, archived=False):
    return dict(id=ident, state=state, pending=pending, archived=archived)


PREPARED = dict(id="p", workflowId="w", epoch=1, state="prepared", targets=[dict(PUSH_TARGET[0], commit="a" * 40)])


@pytest.mark.parametrize("found", [
    facts(questions=[QUESTION]),
    facts(dict(startChoice=CHOICE, planReview=PLAN_LIMIT)),
    facts(dict(startChoice=CHOICE, followUp=dict(FOLLOW, stage="blocked", hash="h1", waiting=True))),
    facts(dict(pushTargets=PUSH_TARGET)),
    facts(dict(managedPush=PREPARED)),
    facts(push_state="unknown"),
    facts(tabs=[tab("s"), tab(state="running")]),
    facts(tabs=[tab("s"), tab(state="unknown")]),
    facts(tabs=[tab("s"), tab(state="failed")]),
    facts(tabs=[tab("s"), tab(pending=1)]),
    facts(answer={}),
    facts(tabs=[tab("s"), tab(state="running", archived=True)]),
    facts(tabs=[tab()]),
    facts(dict(status="error")),
    facts(state="running"),
    facts(state="failed"),
    facts(flow={}),
], ids=["question", "plan_review", "follow_up", "push_target", "push_prepared", "push_unknown", "tab_running", "tab_unknown",
        "tab_failed", "tab_pending", "no_answer", "archived_running", "no_main_tab", "flow_error", "main_running",
        "main_failed", "no_flow"])
def test_t2_3a_one_open_thing_means_not_ended(found):
    """T-2.3a"""
    assert leads.ending(facts()) == "yes" and leads.ending(found) == "no"


@pytest.mark.parametrize("state", ["failed", "unknown", "closed"])
def test_t2_3d_put_away_tabs_do_not_count(state):
    """T-2.3d 보관된 탭은 실패·모름이어도, 닫힌 탭은 언제나 세지 않는다. 같은 상태의 열린 탭은 센다."""
    assert leads.ending(facts(tabs=[tab("s"), tab(state=state, archived=True), tab("c", state="closed")])) == "yes"
    if state != "closed":
        assert leads.ending(facts(tabs=[tab("s"), tab(state=state)])) == "no"


@pytest.mark.parametrize("changes", [dict(flow=None), dict(questions=None), dict(tabs=None), dict(answer=None),
                                     dict(state="unknown")])
def test_t2_3c_unread_facts_are_unknown(changes):
    """T-2.3c"""
    assert leads.ending(facts(**changes)) == "unknown"


def test_resumed_work_ends_with_a_new_answer_or_after_two_minutes():
    """다시 움직인 뒤에는 새 답이나 120초가 있어야 끝남이다. 답의 시각을 모르면 120초를 기다린다."""
    for at, resumed, now, expected in ((100.0, 200.0, 319.0, "no"), (100.0, 200.0, 320.0, "yes"), (201.0, 200.0, 202.0, "yes"),
                                       (None, 200.0, 319.0, "no"), (None, 200.0, 320.0, "yes")):
        assert leads.ending(facts(answer=dict(key="p1", at=at, text="끝"), resumed=resumed, now=now)) == expected


def test_t2_3b_a_running_tab_beyond_the_shown_limit_counts(paseo):
    """T-2.3b 화면에 보이는 탭 수를 넘긴 자리의 탭만 돌고 있다."""
    topic = begun(paseo)
    answered(paseo, topic)
    work(paseo, topic).tabs = [tab(f"t{n}") for n in range(TAB_LIMIT - 1)] + [tab("last", state="running")]
    ticks(paseo)
    shown = job_of(paseo, topic)
    assert len(shown["tabs"]) == TAB_LIMIT and "last" not in {t["id"] for t in shown["tabs"]}
    assert places(paseo, topic) == GOING and titled(paseo, topic) == []
    work(paseo, topic).tabs[-1]["state"] = "waiting"
    ticks(paseo)
    assert places(paseo, topic) == ENDED


@pytest.mark.parametrize("stored", [1, 0])
@pytest.mark.parametrize("name", ["flow_state", "pending_questions", "tabs", "partial_tabs", "timeline"])
def test_t2_3c_unread_state_keeps_the_stored_value_and_sends_nothing(paseo, name, stored):
    """T-2.3c 하나라도 읽지 못하면 조회는 끝남을 싣지 않고, 저장값은 그대로이며 알림이 가지 않는다."""
    topic = begun(paseo)
    ticks(paseo)
    answered(paseo, topic)
    if stored:
        ticks(paseo)
    count = len(titled(paseo, topic))
    if name == "partial_tabs":
        work(paseo, topic).tabs = None
    else:
        paseo.connector.fail[name] = DOWN
    ticks(paseo, 2)
    assert in_list(paseo, topic) is None
    assert record(paseo, topic)["finished"] == stored and (values(paseo)["stage"] == "done") is bool(stored)
    assert len(titled(paseo, topic)) == count == stored


@pytest.mark.parametrize("workflow", [{"phase": "execute"}, {"id": "wf_other", "planAgentId": "ses_other"}])
def test_partial_or_foreign_flow_cannot_clear_a_confirmed_ending(paseo, monkeypatch, workflow):
    topic = ended(paseo)
    count = len(titled(paseo, topic))
    monkeypatch.setattr(paseo.connector, "flow_state", lambda _: {"plugin": "running", "workflow": workflow})

    ticks(paseo)

    assert in_list(paseo, topic) is None
    assert record(paseo, topic)["finished"] == 1 and values(paseo) == DONE
    assert len(titled(paseo, topic)) == count


def test_tabs_without_the_main_session_do_not_clear_a_confirmed_ending(paseo, monkeypatch):
    topic = ended(paseo)
    count = len(titled(paseo, topic))
    tabs = paseo.connector.tabs
    monkeypatch.setattr(paseo.connector, "tabs", lambda workspace, *, include_archived=False:
                        [tab("side")] if include_archived else tabs(workspace))

    ticks(paseo)

    assert in_list(paseo, topic) is None
    assert record(paseo, topic)["finished"] == 1 and values(paseo) == DONE
    assert len(titled(paseo, topic)) == count


def test_archive_during_tab_observation_cannot_record_a_new_ending(paseo, monkeypatch):
    topic = begun(paseo)
    ticks(paseo)
    answered(paseo, topic)
    service, tabs = paseo.service, paseo.connector.tabs
    observed = []

    def archive_while_reading(workspace, *, include_archived=False):
        found = tabs(workspace, include_archived=include_archived)
        if include_archived and not observed:
            with service._txn() as db:
                current = service._row(db, SERVER, job_id=record(paseo, topic)["job_id"])
            service._store_archived(current, True)
            observed.append(workspace)
        return found

    monkeypatch.setattr(paseo.connector, "tabs", archive_while_reading)

    ticks(paseo)

    current = record(paseo, topic)
    assert observed and current["archived"] == 1 and current["finished"] == 0
    assert not current["endings"] and titled(paseo, topic) == []


def test_t2_3e_deleting_still_sees_a_running_archived_tab(paseo):
    """T-2.3e 보관된 탭이 실행 중이면 삭제는 지금처럼 거절된다."""
    topic = ended(paseo)
    paseo.chat.commit_delete = lambda guard: {"id": guard["job_id"], "deleted": True}
    work(paseo, topic).tabs = [tab(state="running", archived=True)]
    job = job_of(paseo, topic)
    assert "delete" not in job["capabilities"]
    denied(409, run, paseo, job, "delete", "req_delete")
    work(paseo, topic).tabs = [tab(archived=True)]
    assert run(paseo, job_of(paseo, topic), "delete", "req_delete")["deleted"] is True


# ---- 화면(T-2.1, T-2.2a) ----

def test_t2_1a_ended_work_is_shown_once_everywhere(paseo):
    """T-2.1a"""
    topic = begun(paseo)
    ticks(paseo)
    paseo.told.clear()
    answered(paseo, topic)
    ticks(paseo)
    assert job_of(paseo, topic)["finished"] is True and job_of(paseo, topic)["state"] == "waiting"
    assert values(paseo) == DONE and paseo.told == [HEAD]
    assert paseo.service.lead_library(SERVER)["jobs"][0]["outcome"] == "finished"
    assert paseo.service.lead_history(SERVER)["items"][0]["outcome"] == "finished"


def test_t2_1d_only_the_ending_changes_and_the_head_topic_is_told_each_time(paseo):
    """T-2.1d 화면의 다른 값이 같아도 끝남이 바뀔 때마다 한 번 알린다."""
    topic = begun(paseo)
    work(paseo, topic).raw.update(startChoice=CHOICE, phase="execute")
    ticks(paseo, 2)
    paseo.told.clear()
    head_view = record(paseo, topic)["head_view"]
    answered(paseo, topic)
    for progress, told in (("no_push", 1), ("no_push", 0), ("active", 1), ("active", 0), ("no_push", 1)):
        work(paseo, topic).raw["progress"] = progress
        ticks(paseo)
        assert paseo.told == [HEAD] * told and record(paseo, topic)["head_view"] == head_view
        assert (values(paseo)["stage"] == "done") is (progress == "no_push")
        paseo.told.clear()


def test_t2_2a_continuing_in_the_paseo_app_clears_the_ending(paseo):
    """T-2.2a"""
    topic = ended(paseo)
    work(paseo, topic).status = "running"
    ticks(paseo)
    assert "finished" not in job_of(paseo, topic) and values(paseo)["status"] == "boarding"


# ---- 다시 움직인 작업(T-2.2b~d) ----

def by_head(env, topic, n=0):
    env.chat.delivery = "open"
    return tell(env)


@pytest.mark.parametrize("resume", [f for f, _ in RESUMES] + [by_head], ids=RESUME_IDS + ["dev_tell"])
def test_t2_2b_resumed_work_is_in_progress_until_a_new_answer(paseo, resume):
    """T-2.2b 명령 직후 Paseo가 아직 옛 대기 상태를 보여도 진행 중이고, 새 답이 오면 다시 끝남이다."""
    topic = ended(paseo)
    resume(paseo, topic)
    assert places(paseo, topic) == GOING
    for _ in range(3):
        paseo.clock[0] += 5
        ticks(paseo)
        assert places(paseo, topic) == GOING
    paseo.chat.delivery = "done"
    answered(paseo, topic, "이어서 한 일도 끝났어요.")
    ticks(paseo)
    assert places(paseo, topic) == ENDED and len(titled(paseo, topic)) == 2


def test_t2_2b_writing_only_to_the_lead_keeps_the_ending(paseo):
    """T-2.2b 사용자가 팀장에게만 쓴 글은 끝남을 바꾸지 않는다."""
    topic = ended(paseo)
    run(paseo, job_of(paseo, topic), "message", "req_lead", text="고마워요")
    assert places(paseo, topic) == ENDED
    ticks(paseo)
    assert places(paseo, topic) == ENDED and len(titled(paseo, topic)) == 1


def test_t2_2c_the_ending_waits_for_the_leads_answer(paseo):
    """T-2.2c 헤드의 지시에 팀장이 답하기 전에는 진행 중이고, 답이 끝나면 Paseo에 보내지 않았어도 끝남이다."""
    topic = ended(paseo)
    paseo.chat.delivery = "open"                                              # 대기와 실행은 같은 값이다
    tell(paseo)
    for _ in range(2):
        ticks(paseo)
        assert places(paseo, topic) == GOING
        paseo.clock[0] += 300
    paseo.chat.delivery = "done"                                              # 성공과 실패는 같은 값이다
    ticks(paseo)
    assert places(paseo, topic) == ENDED and paseo.connector.sent == [] and len(titled(paseo, topic)) == 1


@pytest.mark.parametrize("stored", [1, 0])
def test_t2_2c_unread_answer_state_shows_nothing_and_keeps_the_stored_value(paseo, stored):
    """T-2.2c 팀장의 답 상태를 읽지 못하면 조회는 끝남을 싣지 않고 저장값은 그대로다."""
    topic = ended(paseo)
    tell(paseo)
    if stored:
        ticks(paseo)
    paseo.chat.delivery = "down"
    ticks(paseo, 2)
    assert "finished" not in job_of(paseo, topic) and in_list(paseo, topic) is None
    assert record(paseo, topic)["finished"] == stored


def test_t2_2c_an_unsaved_instruction_is_waited_for_two_minutes(paseo):
    """T-2.2c(R19) 지시한 글이 아직 없으면 119초까지는 진행 중이고 120초부터는 끝남이다."""
    topic = ended(paseo)
    paseo.chat.delivery = "none"
    tell(paseo)
    paseo.clock[0] += 119
    ticks(paseo)
    assert places(paseo, topic) == GOING
    denied(409, start, paseo, origin="msg_3")
    paseo.clock[0] += 1
    ticks(paseo)
    assert places(paseo, topic) == ENDED
    assert start(paseo, origin="msg_4", title="다른 일")["topic_id"] != topic


def test_t2_2c_an_unread_instruction_never_opens_the_pair(paseo):
    """T-2.2c(R19) 계속 읽지 못하면 120초가 지나도 dev_start를 거절하고 저장값은 그대로다."""
    topic = ended(paseo)
    tell(paseo)
    before = record(paseo, topic)["finished"]
    paseo.chat.delivery = "down"
    for seconds in (119, 1, 600):
        paseo.clock[0] += seconds
        ticks(paseo)
        denied(409, start, paseo, origin="msg_3")
        assert record(paseo, topic)["finished"] == before == 0
    assert record(paseo, topic)["head_topic_id"] == HEAD


def test_t2_2d_answering_something_else_does_not_hold_the_ending(paseo):
    """T-2.2d 지시에 대한 답이 끝난 뒤 팀장이 다른 글에 답하는 중인 것은 막지 않는다."""
    topic = ended(paseo)
    tell(paseo)
    ticks(paseo)
    paseo.chat.busy_topics.add(topic)
    ticks(paseo)
    assert places(paseo, topic) == ENDED
    assert start(paseo, origin="msg_3", title="다른 일")["topic_id"] != topic


# ---- 발주·푸시 준비와 다시 움직이기(T-2.4, T-2.5): 실제 Git 사본 ----

@pytest.fixture
def copy(paseo, tmp_path, monkeypatch):
    """대상 public이 실제 원격이 있는 작업 사본이고, 발주가 실제 basesync로 맞추는 서비스. repo.advance()가 사본을 뒤처지게 한다."""
    for key in list(os.environ):
        if key.startswith("GIT_"):
            monkeypatch.delenv(key)
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    place_ = tmp_path / "copies"
    place_.mkdir()
    paseo.git = Repo(place_)
    paseo.targets["public"].checkout = str(paseo.git.work)
    paseo.busy, paseo.gate = [], None

    def sync(target, busy):
        paseo.busy.append(busy)
        if paseo.gate is not None:
            paseo.gate()                                                      # 다른 작업을 확인한 뒤, 사본을 맞추기 전
        return basesync.sync(target, busy)

    paseo.options.update(base_sync=sync, inspect=conflicts.inspect)
    paseo.service = paseo.make(**paseo.options)
    return paseo


def second(env):
    """다른 헤드 주제가 맡긴 작업(발주 전)."""
    return start(env, OTHER, "msg_b", "다른 일")["topic_id"]


def order_b(env, topic):
    return place(env, job_of(env, topic))


def refused_as_busy(env, topic, before):
    """다른 개발이 쓰는 중이라 발주가 거절되고 세션도 사본의 변화도 없다."""
    sessions = len(env.connector.works)
    error = denied(409, order_b, env, topic)
    assert error.details["hold"] == "base_busy" and record(env, topic)["session"] is None
    assert len(env.connector.works) == sessions and env.git.state() == before


def prepared(env, topic):
    """흐름이 없는 세션의 푸시 준비가 찾은 충돌."""
    work(env, topic).raw = None
    return run(env, job_of(env, topic), "prepare_push", f"req_push_{env.clock[0]}")["push"]["conflicts"]


def test_t2_4a_ended_work_blocks_neither_the_order_nor_the_push(copy):
    """T-2.4a"""
    ended(copy)
    head = copy.git.advance()
    b = second(copy)
    assert order_b(copy, b)["ordered"] is True and copy.busy[-1] is False
    assert git(copy.git.work, "rev-parse", "HEAD") == head
    assert "shared_checkout" not in prepared(copy, b)


def working(env, topic):
    work(env, topic).status = "running"


def unreadable(env, topic):
    env.connector.fail[("flow_state", record(env, topic)["session"])] = DOWN


@pytest.mark.parametrize("change", [working, unreadable])
def test_t2_4b_a_stale_stored_ending_opens_nothing(copy, change):
    """T-2.4b 저장값은 끝남인데 실제로는 돌고 있거나 계속 읽지 못한다: 발주와 푸시 준비가 막히고 사본은 그대로다."""
    a = ended(copy)
    pushing = second(copy)
    order_b(copy, pushing)
    assert "shared_checkout" not in prepared(copy, pushing)
    change(copy, a)
    assert record(copy, a)["finished"] == 1
    assert "shared_checkout" in prepared(copy, pushing)
    run(copy, job_of(copy, pushing), "complete", "req_done")
    copy.git.advance()
    waiting = start(copy, "head_topic_c", "msg_c", "셋째 일")["topic_id"]
    before = copy.git.state()
    for _ in range(2):
        refused_as_busy(copy, waiting, before)


@pytest.mark.parametrize("change", [working, unreadable])
def test_t2_4c_a_current_copy_is_shared_as_before(copy, change):
    """T-2.4c 뒤처지지 않은 사본에서는 다른 작업이 진행 중이어도 발주가 된다."""
    change(copy, ended(copy))
    b = second(copy)
    before = copy.git.state()
    assert order_b(copy, b)["ordered"] is True and copy.busy[-1] is True and copy.git.state() == before


@pytest.fixture
def held(copy):
    """B의 발주를 다른 작업을 확인한 뒤, 사본을 맞추기 전에 세우고 그동안 during을 부른 다음 풀어 끝낸다."""
    entered, go = threading.Event(), threading.Event()

    def hold(topic, during):
        def gate():
            entered.set()
            assert go.wait(20)

        copy.gate, out = gate, []
        thread = threading.Thread(target=lambda: out.append(order_b(copy, topic)))
        thread.start()
        try:
            assert entered.wait(20)
            during()
        finally:
            go.set()
            thread.join(30)
        copy.gate = None
        assert out and out[0]["ordered"] is True
    return hold


@pytest.mark.parametrize("resume", [f for f, _ in RESUMES], ids=RESUME_IDS)
def test_t2_5a_nothing_resumes_while_the_copy_is_being_aligned(copy, held, resume):
    """T-2.5a 발주가 확인한 뒤 사본을 맞추는 동안의 재개는 409이고 아무것도 보내거나 적지 않는다. 끝나면 둘 다 된다."""
    a = ended(copy)
    head = copy.git.advance()
    b = second(copy)

    def noted():
        found = record(copy, a)                                               # 조회가 늘리는 순번표는 뺀다
        return {k: found[k] for k in ("finished", "decisions", "endings", "commands", "revision", "updated_at")}

    def during():
        before, state, writes = noted(), copy.git.state(), list(copy.connector.writes)
        error = denied(409, resume, copy, a)
        assert error.code == "conflict" and error.message == "작업 사본을 최신으로 맞추는 중입니다. 잠시 뒤 다시 하세요."
        assert copy.connector.writes == writes and copy.git.state() == state and noted() == before
        assert before["finished"] == 1

    held(b, during)
    assert git(copy.git.work, "rev-parse", "HEAD") == head and copy.busy[-1] is False
    resume(copy, a)
    assert "finished" not in job_of(copy, a)


def ordering(env, topic):
    """재개가 적힌 뒤 연결부에 닿기 직전에 끼어들 발주. 결과를 목록에 남긴다."""
    seen = []

    def order_now():
        try:
            refused_as_busy(env, topic, env.git.state())
            seen.append("busy")
        except BaseException as exc:                                          # 연결부 안이라 실패를 삼키지 않게 남긴다
            seen.append(exc)
    return seen, order_now


@pytest.mark.parametrize("resume, name", RESUMES, ids=RESUME_IDS)
def test_t2_5b_an_order_sees_the_resume_before_paseo_shows_it(copy, resume, name):
    """T-2.5b 재개가 적힌 직후, Paseo는 아직 옛 대기 상태다: 발주는 다른 개발이 쓰는 중으로 본다. 재개는 성공한다."""
    a = ended(copy)
    copy.git.advance()
    b = second(copy)
    seen, copy.connector.hooks[name] = ordering(copy, b)
    resume(copy, a)
    assert seen == ["busy"] and copy.connector.writes[-1] == name


def test_t2_5d_the_stored_value_does_not_change_the_protection(copy, held):
    """T-2.5d 헤드의 지시로 저장값이 이미 꺼진 작업도 두 시점에서 똑같이 보호된다."""
    a = ended(copy)
    copy.git.advance()
    b = second(copy)

    def during():
        tell(copy)
        assert record(copy, a)["finished"] == 0
        writes, state = list(copy.connector.writes), copy.git.state()
        denied(409, nudge, copy, a)
        assert copy.connector.writes == writes and copy.git.state() == state

    held(b, during)
    run(copy, job_of(copy, b), "complete", "req_done")
    copy.git.advance({"app.py": "c\n"})
    c = start(copy, "head_topic_c", "msg_c", "셋째 일")["topic_id"]
    seen, copy.connector.hooks["send"] = ordering(copy, c)
    nudge(copy, a)
    assert seen == ["busy"]


def test_t2_5e_a_failed_resume_is_checked_like_the_first(copy, held):
    """T-2.5e 재개가 실패해도 120초 동안은 쓰는 중이고, 다시 하는 시도도 같은 확인을 지난다."""
    a = ended(copy)
    head = copy.git.advance()
    b = second(copy)
    before = copy.git.state()
    copy.connector.fail["send"] = DOWN
    job = job_of(copy, a)

    def attempt(code=503):
        denied(code, run, copy, job, "message", "req_again", text="이어서 해 주세요", to="paseo")

    attempt()
    refused_as_busy(copy, b, before)
    copy.clock[0] += 60
    attempt()                                                                 # 끝나지 않은 같은 요청의 재전송
    copy.clock[0] += 119
    refused_as_busy(copy, b, before)
    copy.clock[0] += 1
    writes = len(copy.connector.writes)
    held(b, lambda: attempt(409))
    assert copy.connector.writes[writes:] == ["ensure_workspace_session"]
    assert git(copy.git.work, "rev-parse", "HEAD") == head


def test_t2_5f_two_jobs_go_on_together_on_a_current_copy(copy):
    """T-2.5f"""
    a = begun(copy)
    b = second(copy)
    order_b(copy, b)
    for topic in (a, b):
        by_message(copy, topic)
        by_flow(copy, topic)
    assert copy.connector.writes[-4:] == ["send", "flow_invoke"] * 2


def test_a_failed_alignment_does_not_leave_the_copy_closed(copy):
    """맞추다 실패한 발주도 끝나면 재개를 막지 않는다."""
    a = ended(copy)
    copy.git.advance()
    (copy.git.work / "keep.txt").write_text("edited\n")
    b = second(copy)
    assert denied(409, order_b, copy, b).details["hold"] == "base_dirty"
    by_message(copy, a)


@pytest.mark.parametrize("race", [lambda env, topic: nudge(env, topic), by_head], ids=["lead_tell", "dev_tell"])
def test_t2_5c_a_verdict_read_before_the_resume_is_not_written(paseo, race):
    """T-2.5c 감시가 읽은 뒤 쓰기 전에 다시 움직이거나 새 지시를 받으면 옛 판정을 적지 않는다."""
    topic = begun(paseo)
    ticks(paseo)
    answered(paseo, topic)
    paseo.connector.hooks["tabs"] = lambda: race(paseo, topic)
    ticks(paseo)
    assert "tabs" not in paseo.connector.hooks
    assert record(paseo, topic)["finished"] == 0 and places(paseo, topic) == GOING
    ticks(paseo, 2)
    assert places(paseo, topic) == GOING


def test_t2_6_a_failed_command_settles_after_two_minutes(paseo):
    """T-2.6"""
    topic = ended(paseo)
    paseo.connector.fail["send"] = DOWN
    denied(503, by_message, paseo, topic)
    paseo.clock[0] += 119
    ticks(paseo)
    assert "finished" not in job_of(paseo, topic) and values(paseo)["stage"] != "done"
    paseo.clock[0] += 1
    assert job_of(paseo, topic)["finished"] is True and values(paseo)["stage"] != "done"
    ticks(paseo)
    assert values(paseo) == DONE and len(titled(paseo, topic)) == 1


# ---- 이전 판 DB와 오래된 끝남(T-2.7) ----

def older(env):
    """끝남 열이 생기기 전 판의 DB로 되돌리고 새 서비스로 연다."""
    for topic in [r["topic_id"] for r in rows(env)]:
        decisions = record(env, topic)["decisions"]
        edit(env, topic, decisions={k: v for k, v in decisions.items() if k not in ("told", "work", "resumed")})
    with sqlite3.connect(env.service.db_path) as db:
        for column in ("finished", "endings"):
            db.execute(f"ALTER TABLE studio_jobs DROP COLUMN {column}")
    env.service = env.make(**env.options)


@pytest.mark.parametrize("first_read_fails", [False, True], ids=["a", "b"])
def test_t2_7ab_work_that_ended_before_the_update_is_shown_without_notice(paseo, first_read_fails):
    """T-2.7a, T-2.7b"""
    topic = begun(paseo)
    answered(paseo, topic)
    older(paseo)
    sent = len(paseo.chat.sent)
    assert values(paseo)["stage"] != "done"
    if first_read_fails:
        paseo.connector.fail["timeline"] = DOWN
        ticks(paseo)
        assert values(paseo)["stage"] != "done"
        paseo.connector.fail.clear()
    ticks(paseo, 3)
    assert places(paseo, topic) == ENDED and len(paseo.chat.sent) == sent and paseo.chat.ended == []


def test_work_in_progress_at_the_update_is_reported_to_its_pair(paseo):
    """올릴 때 진행 중이던 작업은 그때의 짝을 출처로 삼아 끝날 때 한 번 알린다."""
    topic = begun(paseo)
    older(paseo)
    ticks(paseo)
    answered(paseo, topic)
    ticks(paseo, 2)
    assert len(titled(paseo, topic)) == 1 and sources(paseo) == [(HEAD, "msg_1")]


@pytest.mark.parametrize("passed, count", [(24 * HOUR + 1, 0), (24 * HOUR - 60, 1)])
def test_t2_7c_endings_older_than_a_day_are_not_sent(paseo, passed, count):
    """T-2.7c"""
    topic = begun(paseo)
    answered(paseo, topic)
    paseo.clock[0] += passed - 1                                              # answered가 답한 뒤 1초를 이미 보냈다
    ticks(paseo, 3)
    assert places(paseo, topic) == ENDED and len(titled(paseo, topic)) == len(paseo.chat.ended) == count


# ---- 알림 한 번(T-3.1) ----

def test_t3_1ab_each_ending_is_told_once(paseo):
    """T-3.1a, T-3.1b"""
    topic = begun(paseo)
    answered(paseo, topic, "빌드번호는 12예요.")
    ticks(paseo, 5)
    paseo.service = paseo.make(**paseo.options)
    ticks(paseo, 5)
    [text] = titled(paseo, topic)
    assert "빌드번호는 12예요." in text and record(paseo, topic)["endings"] is None
    by_message(paseo, topic)
    answered(paseo, topic, "버전은 3이에요.")
    ticks(paseo, 5)
    assert len(titled(paseo, topic)) == 2 and "버전은 3이에요." in titled(paseo, topic)[1]
    assert sources(paseo) == [(HEAD, "msg_1")] * 2


def test_report_and_ending_seen_together_are_one_notice(paseo):
    """같은 주기에 보인 새 보고와 끝남은 알림 하나이고, 상태 블록만 있는 답도 보고의 요약을 싣는다."""
    topic = begun(paseo)
    answered(paseo, topic, '<paseo-workflow>{"status":"done","summary":"빌드번호는 12","next":""}</paseo-workflow>')
    before = len(relays(paseo, topic))
    ticks(paseo, 3)
    assert len(relays(paseo, topic)) == before + 1 and "빌드번호는 12" in titled(paseo, topic)[0]


def test_ending_is_recorded_while_the_lead_is_busy_and_sent_later(paseo):
    """팀장이 답하는 중이면 전송만 미룬다. 그 사이 다음 일이 시작돼도 무엇이 끝났는지 남는다."""
    topic = begun(paseo)
    paseo.chat.busy_topics.add(topic)
    answered(paseo, topic, "빌드번호는 12예요.")
    ticks(paseo, 2)
    assert titled(paseo, topic) == [] and values(paseo) == DONE
    work(paseo, topic).status = "running"
    ticks(paseo)
    paseo.chat.busy_topics.clear()
    ticks(paseo, 2)
    [text] = titled(paseo, topic)
    assert "빌드번호는 12예요." in text and values(paseo)["stage"] != "done"


def test_t3_1d_an_ending_first_tried_too_long_ago_is_dropped(paseo):
    """T-3.1d 보낸 쪽 id 기록이 지워질 무렵에는 이미 갔는지 알 수 없으므로 보내지 않고 정리한다."""
    topic = begun(paseo)
    real = paseo.chat.send_ended

    def broken(*args, **kwargs):
        raise TimeoutError("lost")

    paseo.chat.send_ended = broken
    answered(paseo, topic)
    ticks(paseo)
    [left] = record(paseo, topic)["endings"]
    assert left["tried_at"] == paseo.clock[0]
    paseo.clock[0] += 23 * HOUR + 1
    paseo.chat.send_ended = real
    ticks(paseo, 2)
    assert titled(paseo, topic) == [] and record(paseo, topic)["endings"] is None


def test_a_failed_send_is_retried_and_holds_nothing_else(paseo):
    """보내지 못한 끝남은 같은 글 id로 다시 보낸다. 그동안 같은 작업의 다른 알림과 다른 작업의 주기는 이어진다."""
    topic = begun(paseo)
    b = second(paseo)
    order_b(paseo, b)
    real, tries = paseo.chat.send_ended, []

    def once_broken(topic_id, developer, text, client_message_id, **source):
        tries.append(client_message_id)
        if len(tries) == 1:
            real(topic_id, developer, text, client_message_id, **source)      # 글은 갔고 그 뒤에 실패했다
            raise TimeoutError("late")
        real(topic_id, developer, text, client_message_id, **source)

    paseo.chat.send_ended = once_broken
    answered(paseo, topic)
    work(paseo, topic).items.append(dict(seq=9, kind="user_message", actor="user", summary="직접", text="직접 쓴 글",
                                         call_id=None, status=None, at=iso(paseo.clock[0]), origin="paseo"))
    ticks(paseo)
    assert len(titled(paseo, topic, "Paseo 앱에서 직접 지시했어요")) == 1
    assert len(titled(paseo, b, "시작 카드가 도착했어요")) == 1
    ticks(paseo, 3)
    assert len(tries) == 2 and len(set(tries)) == 1 and len(titled(paseo, topic)) == 1
    assert record(paseo, topic)["endings"] is None


@pytest.mark.parametrize("path, title", [("app", "푸시가 끝났어요"), ("late", "푸시가 끝났어요"),
                                         ("outside", "HEJO 밖에서 푸시된 것을 확인했어요")])
def test_t3_1e_each_way_of_pushing_is_told_once(dev, path, title):  # noqa: F811
    """T-3.1e 승인한 푸시, 답을 잃고 나중에 확인된 푸시, 바깥 푸시."""
    topic = start(dev)["topic_id"]
    place(dev, job_of(dev))
    dev.service.tick()
    pushed(dev, path)
    ticks(dev, 3)
    dev.service = dev.make(**dev.options)
    ticks(dev, 2)
    assert len(titled(dev, topic, title)) == 1 and sources(dev) == [(HEAD, "msg_1")]
    assert record(dev, topic)["endings"] is None


# ---- 헤드 보고의 출처(T-3.2) ----

def test_t3_2d_an_ending_not_yet_seen_belongs_to_the_old_message(paseo):
    """T-3.2d 주기가 돌기 전에 새 글의 지시가 왔다."""
    topic = begun(paseo)
    answered(paseo, topic)
    tell(paseo)
    ticks(paseo, 2)
    assert sources(paseo) == [(HEAD, "msg_1")] and len(titled(paseo, topic)) == 1


def test_t3_2e_an_instruction_between_reading_and_writing(paseo):
    """T-3.2e 감시가 끝남을 읽은 뒤 적기 전에 새 글의 지시가 왔다."""
    topic = begun(paseo)
    ticks(paseo)
    answered(paseo, topic)
    paseo.connector.hooks["tabs"] = lambda: tell(paseo)
    ticks(paseo, 3)
    assert sources(paseo) == [(HEAD, "msg_1")] and len(titled(paseo, topic)) == 1


@pytest.mark.parametrize("error, origin", [
    (None, "msg_2"), (PaseoUnavailable("no", code="rejected"), "msg_1"), (DOWN, "msg_2"),
], ids=["sent", "rejected", "unknown"])
def test_t3_2f_the_leads_next_order_records_the_ending_first(paseo, error, origin):
    """T-3.2f 주기가 돌기 전에 팀장이 이어서 시켰다: 옛 끝남은 옛 글의 것이고, 다음 일의 출처는 보냈는지에 달렸다."""
    topic = begun(paseo)
    answered(paseo, topic)
    tell(paseo)
    if error is None:
        nudge(paseo, topic)
    else:
        paseo.connector.fail["send"] = error
        denied(503, nudge, paseo, topic)
        paseo.connector.fail.clear()
    ticks(paseo, 2)
    assert sources(paseo) == [(HEAD, "msg_1")] and len(titled(paseo, topic)) == 1
    answered(paseo, topic, "다음 일도 끝났어요.")
    ticks(paseo, 2)
    assert sources(paseo) == [(HEAD, "msg_1"), (HEAD, origin)] and len(titled(paseo, topic)) == 2


@pytest.mark.parametrize("paired_again", [False, True], ids=["unpaired", "other_pair"])
def test_t3_2h_work_the_head_did_not_order_is_told_only_to_the_lead(paseo, paired_again):
    """T-3.2h 짝이 풀린 뒤, 또는 새로 짝지은 직후 팀장이 맡기기 전에 사용자가 직접 이어 끝냈다."""
    topic = begun(paseo)
    run(paseo, job_of(paseo, topic), "archive", "req_archive")
    run(paseo, job_of(paseo, topic), "unarchive", "req_unarchive")
    if paired_again:
        tell(paseo, head=OTHER, origin="msg_9", topic=topic)
    by_message(paseo, topic)
    answered(paseo, topic)
    ticks(paseo, 3)
    assert len(titled(paseo, topic)) == 1 and sources(paseo) == [(None, None)]


def test_an_unordered_failure_keeps_the_source_of_the_order(paseo):
    """확실히 실패한 발주는 출처를 남기지 않고, 성공한 발주의 출처는 그때의 헤드 글이다."""
    topic = start(paseo)["topic_id"]
    paseo.connector.fail["ensure_workspace_session"] = PaseoUnavailable("no", code="rejected")
    denied(503, place, paseo, job_of(paseo, topic))
    assert "work" not in record(paseo, topic)["decisions"]
    paseo.connector.fail.clear()
    tell(paseo)
    place(paseo, job_of(paseo, topic))
    answered(paseo, topic)
    ticks(paseo)
    assert sources(paseo) == [(HEAD, "msg_2")]


# ---- 끝남이 아닌 것(T-3.4) ----

def completed(env, topic):
    run(env, job_of(env, topic), "complete", "req_done")


def paused(env, topic):
    work(env, topic).status = "running"
    run(env, job_of(env, topic), "pause", "req_pause")


def flowing(**raw):
    return lambda env, topic: work(env, topic).raw.update(raw)


@pytest.mark.parametrize("change", [
    completed,
    lambda env, topic: None,                                                  # 시작 선택을 기다린다
    lambda env, topic: work(env, topic).pending.append(dict(QUESTION)),
    flowing(startChoice=CHOICE, phase="execute", followUp=dict(FOLLOW, stage="blocked", hash="h1", waiting=True)),
    flowing(startChoice=CHOICE, phase="execute", pushTargets=PUSH_TARGET),
    paused,
    lambda env, topic: setattr(work(env, topic), "status", "error"),
], ids=["completed", "start", "question", "review", "push", "paused", "failed"])
def test_t3_4_only_endings_are_reported_to_the_head(paseo, change):
    """T-3.4"""
    topic = begun(paseo)
    answered(paseo, topic)
    work(paseo, topic).raw["progress"] = "active"
    change(paseo, topic)
    ticks(paseo, 3)
    assert paseo.chat.ended == [] and titled(paseo, topic) == []


# ---- 되돌렸다 다시 적용(T-R.2) ----

def test_tr_2_stale_stored_values_are_put_right(paseo):
    """T-R.2 낡은 저장값은 두 주기 안에 바로잡히고, 24시간 안의 끝남만 한 번 알린다."""
    late, going, known, old = (begun(paseo, head=f"head_{n}", origin=f"msg_{n}", title=n)
                               for n in ("late", "going", "known", "old"))
    for topic in (late, known, old):
        answered(paseo, topic)
    ticks(paseo)
    note = dict(kind="finished", head_topic_id="head_known", head_message_id="msg_known", detail="끝", tried_at=None)
    sent = record(paseo, known)
    [key] = [k for k in sent["relays"] if k.startswith("finished:")]
    edit(paseo, known, endings=[dict(note, key=key, session=sent["session"], at=paseo.clock[0])])
    edit(paseo, old, endings=[dict(note, key="finished:gone:p9", session="gone", at=paseo.clock[0] - 25 * HOUR)])
    edit(paseo, late, finished=0)
    edit(paseo, going, finished=1)
    by_message(paseo, late)
    answered(paseo, late, "늦게 본 끝남")
    counts = {t: len(titled(paseo, t)) for t in (late, going, known, old)}
    assert counts == {late: 1, going: 0, known: 1, old: 1}
    paseo.service = paseo.make(**paseo.options)
    ticks(paseo, 2)
    assert {t: record(paseo, t)["finished"] for t in counts} == {late: 1, going: 0, known: 1, old: 1}
    assert {t: len(titled(paseo, t)) for t in counts} == dict(counts, **{late: 2})
    assert all(record(paseo, t)["endings"] is None for t in counts)


def test_tr_2b_a_source_left_by_the_old_version_is_not_trusted(paseo):
    """T-R.2b 옛 코드가 도는 사이 짝이 풀렸거나(①) 새 헤드 글이 지시했으면(②) 그 출처로 보고하지 않는다."""
    unpaired, newer = begun(paseo), begun(paseo, head=OTHER, origin="msg_b", title="다른 일")
    ticks(paseo)
    edit(paseo, unpaired, head_topic_id=None, head_view=None)
    edit(paseo, newer, head_origin="msg_new")
    for topic in (unpaired, newer):
        answered(paseo, topic)
    ticks(paseo, 3)
    assert sources(paseo) == [(None, None)] * 2
    assert len(titled(paseo, unpaired)) == len(titled(paseo, newer)) == 1
    tell(paseo, head=OTHER, origin="msg_later")
    nudge(paseo, newer)
    answered(paseo, newer, "새 지시도 끝났어요.")
    ticks(paseo, 2)
    assert sources(paseo)[2:] == [(OTHER, "msg_later")]


# ---- 개발팀장에게 보내는 기준 ----

def test_only_the_designated_lead_with_paseo_is_routed(paseo):
    """routes_lead: 지정된 팀장이고 Paseo가 있으면(잠깐 꺼졌어도) 참. 다른 직원이면 준비 상태를 읽지 않는다."""
    reads = []

    def readiness():
        reads.append(1)
        return {"state": paseo.ready[0], "message": "", "guide_url": None}

    service = paseo.make(**dict(paseo.options, readiness=readiness))
    assert service.routes_lead(SERVER, "dev") is False and service.routes_lead("server-x", LEAD) is False and reads == []
    for state, expected in (("ready", True), ("daemon_stopped", True), ("paseo_missing", False)):
        paseo.ready[0] = state
        assert service.routes_lead(SERVER, LEAD) is expected
