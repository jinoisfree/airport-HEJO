"""`head/relay.py` 단위 시험(REQ-HDG-03, handoff 4.6절). 가짜 기억 저장소·범위·post로 저장된 상태만 만들어 본다."""

from __future__ import annotations

import dataclasses
import itertools

import pytest

from hejo_app.constants import HEAD_RELAY_MARKER, HEAD_RELAY_MAX_ATTEMPTS, HEAD_RELAY_MAX_CHARS
from hejo_app.head.relay import Relay
from hejo_app.head.types import (
    DELEGATION_REPORTED,
    DELEGATION_REPORTING,
    DELEGATION_SENT,
    DELEGATION_SKIPPED,
    Delegation,
    DelegationLink,
    RelayRequest,
    ReplyInfo,
    TopicInfo,
)

HEAD = "tower"
WORKER = "dev"


# -- 가짜 ----------------------------------------------------------------------------------------------------------------
class FakeMem:
    """위임·전달·주제를 dict로 들고 있는 `MemoryStoreP`의 필요한 부분."""

    def __init__(self) -> None:
        self.delegations: dict[str, Delegation] = {}
        self.deliveries: dict[str, tuple[str, str | None]] = {}   # id → (state, error_code)
        self.reply_text: dict[str, str] = {}
        self.topics: dict[str, TopicInfo] = {}
        self._ids = itertools.count(1)

    def new_id(self, prefix: str) -> str:
        return f"{prefix}{next(self._ids)}"

    def _set(self, d: Delegation, **kw) -> Delegation:
        nd = dataclasses.replace(d, **kw)
        self.delegations[d.id] = nd
        return nd

    # 읽기
    def topic(self, topic_id):
        return self.topics.get(topic_id)

    def delegation(self, delegation_id):
        return self.delegations.get(delegation_id)

    def delegation_by_target(self, target_delivery_id):
        return next((d for d in self.delegations.values() if d.target_delivery_id == target_delivery_id), None)

    def delegation_by_report(self, report_delivery_id):
        return next((d for d in self.delegations.values() if d.report_delivery_id == report_delivery_id), None)

    def delegations_linked(self, delivery_id):
        out = [("sent", d) for d in self.delegations.values() if d.origin_delivery_id == delivery_id]
        out += [("report", d) for d in self.delegations.values()
                if d.report_delivery_id == delivery_id and d.state in (DELEGATION_REPORTING, DELEGATION_REPORTED)]
        return out

    def delegations_open(self):
        return [d for d in self.delegations.values() if d.state in (DELEGATION_SENT, DELEGATION_REPORTING)]

    def delivery_state(self, delivery_id):
        return self.deliveries.get(delivery_id)

    def reply_of(self, delivery_id):
        st = self.deliveries.get(delivery_id)
        if st is None or st[0] not in ("done", "failed"):
            return None
        return ReplyInfo(state=st[0], text=self.reply_text.get(delivery_id, ""), error_code=st[1])

    # 쓰기
    def delegation_claim(self, delegation_id, report_delivery_id):
        d = self.delegations.get(delegation_id)
        if d is None or d.state != DELEGATION_SENT:
            return False
        self._set(d, state=DELEGATION_REPORTING, report_delivery_id=report_delivery_id)
        return True

    def delegation_swap(self, delegation_id, expected, new, *, auto):
        d = self.delegations.get(delegation_id)
        if (d is None or d.state != DELEGATION_REPORTING or d.report_delivery_id != expected
                or (self.deliveries.get(expected) or ("",))[0] != "failed"):
            return False
        if auto:
            self._set(d, report_delivery_id=new, report_attempts=d.report_attempts + 1)
        else:
            self._set(d, report_delivery_id=new, stopped_by_user=False)
        return True

    def delegation_stop(self, report_delivery_id, stopped=True):
        d = self.delegation_by_report(report_delivery_id)
        if d is None or d.state != DELEGATION_REPORTING:
            return False
        self._set(d, stopped_by_user=stopped)
        return True

    def delegation_reported(self, delegation_id):
        d = self.delegations.get(delegation_id)
        if d is None or d.state != DELEGATION_REPORTING:
            return False
        self._set(d, state=DELEGATION_REPORTED, reported_at="2026-12-17T00:00:00Z")
        return True

    def delegation_skip(self, delegation_id):
        d = self.delegations.get(delegation_id)
        if d is None or d.state not in (DELEGATION_SENT, DELEGATION_REPORTING):
            return False
        self._set(d, state=DELEGATION_SKIPPED)
        return True


class FakeScope:
    def __init__(self, head: str = HEAD) -> None:
        self._head = head
        self.unmanaged: set[str] = set()

    def head(self):
        return self._head

    def is_managed(self, profile):
        return profile not in self.unmanaged


class FakePost:
    """`HeadDesk.report`처럼 전환(claim/swap)과 전달 삽입을 한꺼번에 한다. 전환하지 못하면 아무것도 만들지 않고 None."""

    def __init__(self, mem: FakeMem) -> None:
        self.mem = mem
        self.calls: list[RelayRequest] = []
        self.made: list[str] = []

    def __call__(self, req: RelayRequest):
        self.calls.append(req)
        new_id = self.mem.new_id("rep")
        if req.replace is None:
            ok = self.mem.delegation_claim(req.delegation.id, new_id)
        else:
            ok = self.mem.delegation_swap(req.delegation.id, req.replace, new_id, auto=req.auto)
        if not ok:
            return None
        self.mem.deliveries[new_id] = ("queued", None)
        self.made.append(new_id)
        return new_id


class Boom:
    """어떤 속성을 불러도 예외를 던지는 기억 저장소."""

    def __getattr__(self, name):
        def fail(*a, **k):
            raise RuntimeError("boom")
        return fail


# -- 도우미 --------------------------------------------------------------------------------------------------------------
@pytest.fixture
def env():
    mem = FakeMem()
    scope = FakeScope()
    post = FakePost(mem)
    mem.topics["t-origin"] = TopicInfo(id="t-origin", project_id="p-head", title="원래 주제", flight_no=1, archived=False,
                                       finance=False, last_message_at=None)
    mem.topics["t-target"] = TopicInfo(id="t-target", project_id="p-dev", title="대상 주제", flight_no=42, archived=False,
                                       finance=False, last_message_at=None)
    return mem, scope, post


def add_delegation(mem: FakeMem, *, did="dg1", target_state=("done", None), reply="직원 답입니다", **kw) -> Delegation:
    fields = dict(id=did, head_profile=HEAD, origin_topic_id="t-origin", origin_message_id="m-user",
                  origin_delivery_id="dv-head", origin_session_id="s-head", target_profile=WORKER,
                  target_topic_id="t-target", target_message_id="m-target", target_delivery_id=f"dv-target-{did}",
                  created_topic=False, digest="x", round=1, state=DELEGATION_SENT, report_delivery_id=None,
                  report_attempts=0, stopped_by_user=False, created_at="2026-12-17T00:00:00Z", reported_at=None)
    fields.update(kw)
    d = Delegation(**fields)
    mem.delegations[d.id] = d
    mem.deliveries[d.target_delivery_id] = target_state
    mem.reply_text[d.target_delivery_id] = reply
    return d


def reporting(mem: FakeMem, *, report_state, did="dg1", **kw) -> Delegation:
    kw.setdefault("report_delivery_id", f"rep-old-{did}")
    d = add_delegation(mem, did=did, state=DELEGATION_REPORTING, **kw)
    mem.deliveries[d.report_delivery_id] = report_state
    return d


# -- completed ---------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("target_state", [("done", None), ("failed", "hermes_error")])
def test_completed_target_posts_once(env, target_state):
    mem, scope, post = env
    d = add_delegation(mem, target_state=target_state)
    relay = Relay(mem, scope, post)
    relay.completed(d.target_delivery_id)
    assert len(post.calls) == 1 and post.calls[0].replace is None
    relay.completed(d.target_delivery_id)
    assert len(post.made) == 1
    nd = mem.delegation(d.id)
    assert nd.state == DELEGATION_REPORTING and nd.report_delivery_id == post.made[0]


def test_completed_target_not_finished_does_nothing(env):
    mem, scope, post = env
    d = add_delegation(mem, target_state=("running", None))
    Relay(mem, scope, post).completed(d.target_delivery_id)
    assert post.calls == [] and mem.delegation(d.id).state == DELEGATION_SENT


def test_completed_report_done_closes(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("done", None))
    Relay(mem, scope, post).completed(d.report_delivery_id)
    assert mem.delegation(d.id).state == DELEGATION_REPORTED
    assert post.calls == []


def test_completed_report_failed_stays_reporting(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "interrupted"))
    Relay(mem, scope, post).completed(d.report_delivery_id)
    assert mem.delegation(d.id).state == DELEGATION_REPORTING
    assert post.calls == []


def test_completed_unrelated_delivery(env):
    mem, scope, post = env
    add_delegation(mem)
    Relay(mem, scope, post).completed("dv-other")
    assert post.calls == []


@pytest.mark.parametrize("case", ["head_changed", "head_cleared", "origin_missing", "origin_archived", "unmanaged"])
def test_completed_skip_conditions(env, case):
    mem, scope, post = env
    d = add_delegation(mem)
    if case == "head_changed":
        scope._head = "other"
    elif case == "head_cleared":
        scope._head = ""
    elif case == "origin_missing":
        del mem.topics["t-origin"]
    elif case == "origin_archived":
        mem.topics["t-origin"] = dataclasses.replace(mem.topics["t-origin"], archived=True)
    else:
        scope.unmanaged.add(WORKER)
    relay = Relay(mem, scope, post)
    relay.completed(d.target_delivery_id)
    assert mem.delegation(d.id).state == DELEGATION_SKIPPED
    assert post.calls == []
    assert relay.catch_up() == 0 and post.calls == []


# -- catch_up(4.6절 표) ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("target_state", [("done", None), ("failed", "hermes_error")])
def test_catch_up_case1_sent_target_finished(env, target_state):
    mem, scope, post = env
    d = add_delegation(mem, target_state=target_state)
    assert Relay(mem, scope, post).catch_up() == 1
    assert mem.delegation(d.id).state == DELEGATION_REPORTING and len(post.made) == 1


def test_catch_up_case1_prime_target_interrupted(env):
    mem, scope, post = env
    d = add_delegation(mem, target_state=("failed", "interrupted"), reply="")
    relay = Relay(mem, scope, post)
    assert relay.catch_up() == 1
    assert "실패(interrupted)" in relay.text(d.id)


def test_catch_up_sent_target_running_left(env):
    mem, scope, post = env
    d = add_delegation(mem, target_state=("running", None))
    assert Relay(mem, scope, post).catch_up() == 0
    assert mem.delegation(d.id).state == DELEGATION_SENT and post.calls == []


@pytest.mark.parametrize("case", ["case2_queued", "case3_running"])
def test_catch_up_case2_3_interrupted_report_replaced(env, case):
    # ②·③ 모두 recover 뒤에는 보고 전달 failed(interrupted), 표시 0으로 같은 상태다
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "interrupted"))
    old = d.report_delivery_id
    relay = Relay(mem, scope, post)
    assert relay.catch_up() == 1
    nd = mem.delegation(d.id)
    assert nd.report_delivery_id == post.made[0] != old
    assert nd.report_attempts == 1 and nd.state == DELEGATION_REPORTING
    assert post.calls[0].replace == old and post.calls[0].auto is True
    assert mem.delivery_state(old) == ("failed", "interrupted")   # 옛 것은 실패로 남는다
    # 연달아 다시 불러도 새 보고 전달이 queued라 규칙 3에 걸리지 않는다
    assert relay.catch_up() == 0 and len(post.made) == 1


def test_catch_up_case4_report_done_closes(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("done", None))
    assert Relay(mem, scope, post).catch_up() == 0
    assert mem.delegation(d.id).state == DELEGATION_REPORTED and post.calls == []


def test_catch_up_case5_new_instance_same_result(env):
    # ⑤: recover가 닫은 직후 꺼졌다가 새로 시작. 저장 상태는 ②와 같고 새 인스턴스로도 같은 판단
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "interrupted"))
    assert Relay(mem, scope, post).catch_up() == 1
    assert Relay(mem, scope, post).catch_up() == 0
    # 새 보고 전달이 끝까지 가면 끝난 보고는 정확히 하나
    mem.deliveries[post.made[0]] = ("done", None)
    Relay(mem, scope, post).completed(post.made[0])
    assert mem.delegation(d.id).state == DELEGATION_REPORTED and len(post.made) == 1


def test_catch_up_case5_two_instances_compete(env):
    # 같은 저장 상태를 본 두 인스턴스가 차례로 불러도 비교 후 교체 때문에 새 전달은 하나
    mem, scope, post = env
    reporting(mem, report_state=("failed", "interrupted"))
    a, b = Relay(mem, scope, post), Relay(mem, scope, post)
    assert a.catch_up() + b.catch_up() == 1


def test_catch_up_case7_stopped_by_user(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "interrupted"), stopped_by_user=True)
    assert Relay(mem, scope, post).catch_up() == 0
    assert mem.delegation(d.id).state == DELEGATION_REPORTING and post.calls == []


def test_catch_up_case8_attempts_exceeded(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "interrupted"), report_attempts=HEAD_RELAY_MAX_ATTEMPTS)
    assert Relay(mem, scope, post).catch_up() == 0
    assert mem.delegation(d.id).state == DELEGATION_REPORTING and post.calls == []


def test_catch_up_case8_hermes_error(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "hermes_error"))
    assert Relay(mem, scope, post).catch_up() == 0
    assert mem.delegation(d.id).state == DELEGATION_REPORTING and post.calls == []


def test_catch_up_skip_before_rule3(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("failed", "interrupted"))
    scope.unmanaged.add(WORKER)
    assert Relay(mem, scope, post).catch_up() == 0
    assert mem.delegation(d.id).state == DELEGATION_SKIPPED and post.calls == []


def test_catch_up_one_failure_does_not_block_others(env):
    mem, scope, post = env
    add_delegation(mem, did="dg1")
    add_delegation(mem, did="dg2")
    real_post = post

    def flaky(req):
        if req.delegation.id == "dg1":
            raise RuntimeError("boom")
        return real_post(req)

    assert Relay(mem, scope, flaky).catch_up() == 1
    assert mem.delegation("dg2").state == DELEGATION_REPORTING
    assert mem.delegation("dg1").state == DELEGATION_SENT


# -- stopped -----------------------------------------------------------------------------------------------------------
def test_stopped_marks_and_unmarks(env):
    mem, scope, post = env
    d = reporting(mem, report_state=("running", None))
    relay = Relay(mem, scope, post)
    relay.stopped(d.report_delivery_id)
    assert mem.delegation(d.id).stopped_by_user is True
    relay.stopped(d.report_delivery_id, False)
    assert mem.delegation(d.id).stopped_by_user is False
    relay.stopped("dv-other")   # 보고 전달이 아니면 아무것도 하지 않는다


# -- text ----------------------------------------------------------------------------------------------------------------
def test_text_done(env):
    mem, scope, post = env
    d = add_delegation(mem, reply="결과 본문")
    t = Relay(mem, scope, post).text(d.id)
    lines = t.split("\n")
    assert lines[0].startswith(HEAD_RELAY_MARKER)
    assert lines[1] == f"직원: {WORKER} · 주제: HJ042 대상 주제 · 상태: 완료"
    assert "--- 직원 답 ---\n결과 본문\n--- 끝 ---" in t
    assert "금고 도구 활동" not in t
    assert "링크는 쓰지 않습니다" in lines[-1]


def test_text_failed(env):
    mem, scope, post = env
    d = add_delegation(mem, target_state=("failed", "hermes_error"))
    assert "상태: 실패(hermes_error)" in Relay(mem, scope, post).text(d.id)


@pytest.mark.parametrize("denied,timed_out,line", [
    (2, 0, "사용자가 거절한 승인 2건"),
    (0, 1, "답하지 않은 채 닫힌 승인·질문 1건"),
    (1, 3, "사용자가 거절한 승인 1건 · 답하지 않은 채 닫힌 승인·질문 3건"),
])
def test_text_counts_denied_and_timed_out(env, denied, timed_out, line):
    mem, scope, post = env
    d = add_delegation(mem)
    plain = Relay(mem, scope, post).text(d.id).split("\n")
    assert not any("거절한 승인" in ln or "답하지 않은 채 닫힌" in ln for ln in plain)
    orig = mem.reply_of
    mem.reply_of = lambda delivery_id: dataclasses.replace(orig(delivery_id), denied=denied, timed_out=timed_out)
    # 직원 답 바깥(머리 바로 아래)에 한 줄만 더한다
    assert Relay(mem, scope, post).text(d.id).split("\n") == [*plain[:2], line, *plain[2:]]


def test_text_truncates_after_mask(env):
    mem, scope, post = env
    d = add_delegation(mem, reply="SECRET" + "가" * (HEAD_RELAY_MAX_CHARS + 10))
    t = Relay(mem, scope, post, mask=lambda s: s.replace("SECRET", "***")).text(d.id)
    assert "SECRET" not in t and "***" in t
    body = t.split("--- 직원 답 ---\n", 1)[1].split("\n--- 끝 ---", 1)[0]
    assert body.endswith("…(이하 생략)")
    assert len(body) == HEAD_RELAY_MAX_CHARS + len("…(이하 생략)")


def test_text_not_truncated_at_limit(env):
    mem, scope, post = env
    d = add_delegation(mem, reply="가" * HEAD_RELAY_MAX_CHARS)
    assert "이하 생략" not in Relay(mem, scope, post).text(d.id)


def test_text_empty_body(env):
    mem, scope, post = env
    d = add_delegation(mem, reply="")
    assert "--- 직원 답 ---\n(답 본문 없음)\n--- 끝 ---" in Relay(mem, scope, post).text(d.id)


def test_text_topic_deleted(env):
    mem, scope, post = env
    d = add_delegation(mem)
    del mem.topics["t-target"]
    assert "주제: (삭제됨)" in Relay(mem, scope, post).text(d.id)


def test_text_none_cases(env):
    mem, scope, post = env
    relay = Relay(mem, scope, post)
    assert relay.text("missing") is None
    d = add_delegation(mem, target_state=("running", None))
    assert relay.text(d.id) is None


# -- links ---------------------------------------------------------------------------------------------------------------
def test_links_sent_and_report(env):
    mem, scope, post = env
    add_delegation(mem, did="dg1", origin_delivery_id="dv-x")
    reporting(mem, did="dg2", report_state=("done", None), report_delivery_id="dv-x")
    links = Relay(mem, scope, post).links("dv-x")
    assert links == [
        DelegationLink(id="dg1", role="sent", profile=WORKER, project_id="p-dev", topic_id="t-target"),
        DelegationLink(id="dg2", role="report", profile=WORKER, project_id="p-dev", topic_id="t-target"),
    ]


def test_links_drops_missing_topic(env):
    mem, scope, post = env
    add_delegation(mem, did="dg1", origin_delivery_id="dv-x")
    add_delegation(mem, did="dg2", origin_delivery_id="dv-x", target_topic_id="t-gone")
    links = Relay(mem, scope, post).links("dv-x")
    assert [lk.id for lk in links] == ["dg1"]


# -- 예외를 내지 않음 ------------------------------------------------------------------------------------------------------
def test_no_method_raises_when_mem_fails():
    relay = Relay(Boom(), FakeScope(), lambda req: "x")
    assert relay.completed("dv") is None
    assert relay.catch_up() == 0
    assert relay.stopped("dv") is None
    assert relay.text("dg") is None
    assert relay.links("dv") == []


def test_catch_up_survives_per_item_mem_failure(env):
    mem, scope, post = env
    add_delegation(mem, did="dg1")
    add_delegation(mem, did="dg2")
    orig = mem.reply_of

    def reply_of(delivery_id):
        if delivery_id == "dv-target-dg1":
            raise RuntimeError("boom")
        return orig(delivery_id)

    mem.reply_of = reply_of
    assert Relay(mem, scope, post).catch_up() == 1
