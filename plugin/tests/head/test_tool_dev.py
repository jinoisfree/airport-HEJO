"""헤드 도구의 개발 동작 dev_list·dev_start·dev_tell·dev_ship 시험(REQ-HD-01·02·04·07·08의 헤드 쪽, AC-01·02·03·07·08·16·24, AC-P2·P7·P9).

개발 작업 서비스는 가짜 어댑터로 대신한다. 가짜는 짝 규칙(1:1)과 사용자 글 하나에 쓰기 한 번만 흉내 내고, 오류의 문장·상세에는
일부러 경로와 작업 id를 넣는다(도구가 옮기면 시험이 잡는다).
"""

from __future__ import annotations

import json
import re
from pathlib import Path
from types import SimpleNamespace

import pytest

from hejo_app.constants import HEAD_GUIDE_GEN
from hejo_app.errors import ApiError
from hejo_app.head import Head
from hejo_app.head.connect import EMPTY_INSTRUCTION, PRIVATE_SESSION
from hejo_app.head.recall import GUIDE_TEXT
from hejo_app.head.tool import (
    DEV_BAD_TITLE,
    DEV_CONNECT,
    DEV_LEAD_ARCHIVED,
    DEV_LEAD_TOPIC,
    DEV_LIST_FAILED,
    DEV_LONG_INSTRUCTION,
    DEV_NO_ORIGIN,
    DEV_NO_PAIR,
    DEV_NO_RELEASE,
    DEV_NOT_FOUND,
    DEV_NOT_LINKABLE,
    DEV_NOT_READY,
    DEV_REJECTED,
    DEV_RELAY_TURN,
    DEV_SECOND_WRITE,
    DEV_SHIP_NO_ORIGIN,
    DEV_SHIP_NOTE,
    DEV_SHIP_RELAY_TURN,
    DEV_SHIP_STEERING,
    DEV_UNAVAILABLE,
    DEV_UNCONFIRMED,
    INVALID_ARGS,
    NOT_ALLOWED,
    TOOL_SCHEMA,
    UNAVAILABLE,
    WAKE_ACTIONS,
    WAKE_TURN,
    HeadOps,
)
from hejo_app.head.types import ShipTurn
from hejo_app.head_dev import HeadDev

from .test_tool import World, _db_snapshot, clean, running, turn

SECRET_PATH = "/" + "work/secret/checkout"
JOB_ID = "job_0123456789abcdef"
LIST_KEYS = {"topic_id", "flight", "title", "state", "attention", "stage", "status", "hold", "updated_at", "linked",
             "ended"}
START = {"action": "dev_start", "title": "채팅 검색 고치기", "instruction": "검색 결과의 순서를 고쳐 주세요"}
TELL = {"action": "dev_tell", "instruction": "시험도 더해 주세요"}
SHIP = {"action": "dev_ship", "do": "push", "approval_id": "apr_example_1"}
LIST = {"action": "dev_list"}
CLOSE = {"action": "dev_close"}
NO_ORIGIN = {"dev_start": DEV_NO_ORIGIN, "dev_tell": DEV_NO_ORIGIN, "dev_ship": DEV_SHIP_NO_ORIGIN, "dev_close": DEV_NO_ORIGIN}
RELAY_TURN = {"dev_start": DEV_RELAY_TURN, "dev_tell": DEV_RELAY_TURN, "dev_ship": DEV_SHIP_RELAY_TURN, "dev_close": DEV_RELAY_TURN}
# 계약 6절 **푸시 검토**의 승인 기록 열네 키
RECORD = {"approval_id": "apr_example_1", "kind": "push", "job_id": JOB_ID, "developer": "devlead", "flight": "HJ101",
          "topic_id": "topic_example_30", "title": "알림 고치기", "target": "public", "remote": "origin", "branch": "main",
          "commit": "b" * 40, "base": "c" * 40, "checks_sha256": "a" * 64, "shown_at": 1767225600}
OFFER = {"approval_id": "apr_example_1", "commit": "b" * 40, "branch": "main", "shown_at": 1767225600}
WAITING = {"state": "waiting", "approval_id": "apr_example_1", "flight": "HJ101", "title": "알림 고치기", "commit": "b" * 40,
           "branch": "main"}
DEFAULTS = {"method": "parallel", "build": None, "plan": {"model": "claude-opus-5-6", "thinking": "high"},
            "implement": {"provider": "claude", "model": "claude-opus-5-6", "thinking": "medium"},
            "review": {"provider": "codex", "model": "gpt-6.3-astra", "thinking": "high"}}  # 계약 6절 **개발 기본값**의 `values`


def api_error(status: int, details: dict | None = None) -> ApiError:
    return ApiError(status, "conflict", f"{SECRET_PATH} {JOB_ID} 내부 오류", {"path": SECRET_PATH, "job_id": JOB_ID, **(details or {})})


class FakeDev:
    """조립이 만들 어댑터의 대역. 행의 `job_id`는 헤드에게 보이면 안 되는 값이다."""

    def __init__(self):
        self.calls: list[tuple] = []
        self.rows: dict[str, dict] = {}
        self.pairs: dict[str, str] = {}            # 헤드 주제 → 팀장 대화 주제
        self.writes: dict[tuple, tuple] = {}       # (헤드 주제, 사용자 글) → (요청, 결과)
        self.error: Exception | None = None
        self.jobs_error: Exception | None = None

    def add(self, topic_id: str, title: str, *, head: str | None = None, **values) -> None:
        self.rows[topic_id] = {"topic_id": topic_id, "flight": f"HJ{len(self.rows) + 101}", "title": title, "state": "active",
                               "attention": None, "stage": "intake", "status": "boarding", "hold": None, "ended": False,
                               "updated_at": "2026-01-01T00:00:00Z", "job_id": JOB_ID, "checkout": SECRET_PATH, **values}
        if head is not None:
            self.pairs[head] = topic_id

    def branch_list(self, profile, topic):
        return []

    def jobs(self, head_topic_id):
        self.calls.append(("jobs", head_topic_id))
        if self.jobs_error:
            raise self.jobs_error
        pair = self.pairs.get(head_topic_id)
        if pair is not None:
            return [dict(self.rows[pair], linked=True)]
        return [dict(r, linked=False) for t, r in self.rows.items() if t not in self.pairs.values()]

    def _once(self, head_topic_id, origin_key, request, act):
        if self.error:
            raise self.error
        seen = self.writes.get((head_topic_id, origin_key))
        if seen is not None:
            if seen[0] != request:
                raise api_error(409)
            return dict(seen[1])
        result = act()
        self.writes[(head_topic_id, origin_key)] = (request, result)
        return dict(result)

    def _row(self, topic_id, **values):
        row = self.rows[topic_id]
        return {"topic_id": topic_id, "flight": row["flight"], "title": row["title"], "job_id": JOB_ID, **values}

    def start(self, *, head_profile, head_topic_id, origin_key, title, instruction, start):
        self.calls.append(("start", head_profile, head_topic_id, origin_key, title, instruction, start))

        def act():
            if head_topic_id in self.pairs:
                raise api_error(409)
            topic = f"t_lead_{len(self.rows) + 1}"
            self.add(topic, title, head=head_topic_id)
            values = {True: DEFAULTS, False: None}[start] if isinstance(start, bool) else {**DEFAULTS, **start}
            return self._row(topic, created=True, start=values)

        return self._once(head_topic_id, origin_key, ("start", title, instruction, start), act)

    def tell(self, *, head_profile, head_topic_id, origin_key, instruction, topic_id=None):
        self.calls.append(("tell", head_profile, head_topic_id, origin_key, instruction, topic_id))

        def act():
            pair = self.pairs.get(head_topic_id)
            target = topic_id or pair
            if target is None:
                raise api_error(409)
            if target not in self.rows:
                raise api_error(404)
            if pair not in (None, target) or (pair is None and target in self.pairs.values()):
                raise api_error(409)
            self.pairs[head_topic_id] = target
            row = self.rows[target]
            reopened = row["state"] == "completed"
            row.update(state="active", ended=False)
            return self._row(target, reopened=reopened)

        return self._once(head_topic_id, origin_key, ("tell", instruction, topic_id), act)

    def close(self, **fields):
        self.calls.append(("close", fields))
        return dict(topic_id="t_lead", flight="HJ008", title="검토", closed=False, reason="질문 대기")

    def ship(self, turn, do, approval_id):
        self.calls.append(("ship", turn, do, approval_id))
        if self.error:
            raise self.error
        return {**RECORD, **WAITING}

    def writes_called(self) -> list[tuple]:
        return [c for c in self.calls if c[0] != "jobs"]


@pytest.fixture
def d(mem, seed, store) -> World:
    """hera가 t_head에서 사용자 글 하나에 답하는 중이고 개발 어댑터가 붙은 세계."""
    w = World(mem, seed, store)
    w.dev = FakeDev()
    w.ops = HeadOps(mem, w.scope, w.search, w.connector, clean, dev=lambda: w.dev)
    running(w, w.origin)
    return w


def next_message(w: World, text: str) -> str:
    """사용자가 같은 헤드 주제에 새 글을 보내 헤드가 그 글에 답하기 시작한다."""
    w.origin = w.seed.user(w.t_head, text, ["hera"])
    running(w, w.origin)
    return w.origin


def refused(out: dict) -> str:
    """거절 한 줄. 경로·작업 id·내부 오류 내용이 없어야 한다."""
    assert set(out) == {"ok", "error"} and out["ok"] is False
    for leaked in (SECRET_PATH, "/work", JOB_ID, "job_", "내부 오류", "conflict"):
        assert leaked not in out["error"]
    return out["error"]


# -- 스키마와 안내 -------------------------------------------------------------------------------------------------------
def test_schema_has_no_target_or_decision_fields():
    """AC-08·16: 저장소 선택, 질문 답·검토·부여·동의를 하는 필드나 action이 없다. 시작할 값은 `start` 하나로만 받고, 푸시는 요청만 있다."""
    props = TOOL_SCHEMA["parameters"]["properties"]["command"]["properties"]
    assert set(props) == {
        "branch_id", "selector", "implementation", "verification", "base", "finish", "force",
        "action", "project_id", "query", "refresh", "kind", "include_old", "limit", "memory_id", "topic_id", "seq_from", "seq_to",
        "profile", "title", "memory_ids", "note", "instruction", "file_ids", "path", "name", "file_id", "line", "body", "replaces",
        "remind_at", "requested", "photo", "tab", "prompt", "when", "job_id", "reason", "area", "key", "value", "screen",
        "unread", "chat_id", "message_id", "before", "to", "text", "start", "do", "approval_id", "dev", "in", "to_profile", "finance"}
    assert set(props["start"]["type"]) == {"object", "boolean", "string", "null"}
    assert props["to_profile"]["type"] == "string" and props["finance"]["type"] == "boolean"
    assert props["do"]["enum"] == ["push", "release"]
    assert [a for a in props["action"]["enum"] if a.startswith("dev")] == ["dev_list", "dev_start", "dev_tell", "dev_ship", "dev_branch", "dev_close"]


@pytest.mark.parametrize("field", ["target", "repository", "checkout", "branch", "commit", "method", "build", "model", "answers",
                                   "review", "approve", "push", "grant", "consent", "access", "profile", "project_id"])
def test_target_and_decision_fields_are_invalid(d, field):
    for command in (START, TELL, SHIP, LIST):
        assert d.call({**command, field: "public"}) == {"ok": False, "error": INVALID_ARGS}
    assert d.dev.calls == []


def test_close_returns_unfinished_work(d):
    out = d.call(dict(CLOSE, topic_id="t_lead", force=True))
    assert out["ok"] and not out["rows"][0]["closed"]
    assert d.dev.calls == [("close", dict(head_topic_id=d.t_head, origin_key=d.origin, topic_id="t_lead", force=True))]
    assert not d.call(dict(CLOSE, force="true"))["ok"]


def test_description_and_guide_explain_the_pair_rule():
    """T-4.1a: 보내는 기준 (가)~(마), 짝 규칙, 결과가 보고로 오는 것을 안내문과 도구 설명이 같이 말한다."""
    assert HEAD_GUIDE_GEN == 17  # 안내문의 뜻이 바뀌었다: 대화 중인 헤드 세션도 새 안내를 받는다
    for text in (TOOL_SCHEMA["description"], GUIDE_TEXT):
        for phrase in ("connect 대신 dev_list·dev_start·dev_tell", "저장소는 airport-HEJO 하나이며 고를 수 없습니다",
                       "개발실·개발팀·개발팀장을 직접 말하면 되묻지 않고 보냅니다", "맡길 일을 한 줄로 보이고 먼저 묻습니다",
                       "아니라고 하면 할 수 있는 데까지 직접 답합니다", "간단한 질문은 바로 답합니다",
                       "헤드 주제 하나는 개발 하나와 짝입니다", "먼저 dev_list를 봅니다", "같은 개발의 지시는 dev_tell로 잇고",
                       "진행 중이면 묻지 않고 잇습니다", "ended가 true)는 이 대화에서 dev_start로 새로 맡기고",
                       "아직 진행 중이면 새 헤드 주제에서 시작하라고", "없으면 dev_start", "고르기 어려우면 사용자에게 묻습니다",
                       "질문 답·검토는 사용자가 카드로", "끝난 결과와 푸시 완료는 [HEJO 위임 결과] 보고로",
                       "그 밖의 개발 소식은 오지 않으니"):
            assert phrase in text, phrase
        assert "자동으로 오지 않고" not in text
    for phrase in ("dev_list {}", "dev_start {title, instruction, start?}", "dev_tell {instruction, topic_id?}",
                   "dev_ship {do, approval_id}", "푸시했다는 뜻이 아닙니다"):
        assert phrase in TOOL_SCHEMA["description"]


def test_description_and_guide_explain_how_a_push_is_asked():
    """AC-P2의 뜻풀이 쪽, 계약 9.7절 1번: 알아듣기는 헤드가 하므로 규칙이 안내문과 도구 설명에 모두 있다."""
    for text in (TOOL_SCHEMA["description"], GUIDE_TEXT):
        for phrase in ("dev_list의 offer로 대상을 확인하고 dev_ship을 부릅니다", "'올려'도 맥락이 분명하면",
                       "질문·부정·가정·인용은 지시가 아닙니다", "지시를 푸시로 바꿔 요청하지 않습니다",
                       "푸시인지 릴리스인지, 어느 개발인지 분명하지 않으면 부르지 말고 번호·제목·커밋을 보이며 되묻습니다",
                       "글 하나로 하나만 됩니다", "offer가 없으면 approval_id를 빈 글로", "사용자가 그것을 확인하고 다시 말해야 합니다",
                       "요청은 실행이 아니며", "서명이 와야 시작됩니다", "완료가 확인되기 전에는 푸시했다고 말하지 않습니다"):
            assert text.count(phrase) == 1, phrase
        assert "검토·푸시" not in text


def test_description_and_guide_explain_how_a_development_starts():
    """AC-B1·B5, 계약 9.7절 1번: 기본값으로 바로 시작, 이번만 다르게, 카드로 고르기, 기본값 바꾸기. 시작 카드를 기다리라는 옛 문구는 없다."""
    for text in (TOOL_SCHEMA["description"], GUIDE_TEXT):
        for phrase in ("dev_start는 사용자의 개발 기본값으로 바로 시작합니다", "이번만 다른 방식이나 모델을 말하면 start에 그 항목만 적고",
                       "카드로 고르겠다고 하면 start: false로", "기본값을 바꿔 달라는 말은 settings_set의 studio.dev_defaults"):
            assert text.count(phrase) == 1, phrase
        assert "시작 선택" not in text


# -- 정상 동작과 인자 전달 --------------------------------------------------------------------------------------------------
def test_start_passes_identity_and_origin_then_pairs(d):
    """AC-01: 헤드·헤드 주제·사용자 글 id가 서비스로 가고, 같은 글의 같은 요청은 처음 결과다."""
    out = d.call({**START, "title": "  채팅 검색\n고치기 ", "instruction": "\n검색 결과의 순서를 고쳐 주세요 "})
    assert out == {"ok": True, "rows": [{"topic_id": "t_lead_1", "flight": "HJ101", "title": "채팅 검색 고치기", "created": True,
                                         "start": DEFAULTS}]}
    assert d.dev.calls == [("start", "hera", d.t_head, d.origin, "채팅 검색 고치기", "검색 결과의 순서를 고쳐 주세요", True)]
    assert d.call(START) == out
    assert len(d.dev.rows) == 1


ONLY_REVIEW = {"review": {"provider": "claude", "model": "claude-opus-5-6", "thinking": "high"}}


@pytest.mark.parametrize("given,passed,shown", [
    ({}, True, DEFAULTS),
    ({"start": None}, True, DEFAULTS),                 # null은 빠진 필드다
    ({"start": ONLY_REVIEW}, ONLY_REVIEW, {**DEFAULTS, **ONLY_REVIEW}),
    ({"start": {"review": None}}, {"review": None}, {**DEFAULTS, "review": None}),
    ({"start": {}}, {}, DEFAULTS),
    ({"start": False}, False, None),
], ids=["omitted", "null", "object", "null-item", "empty", "card"])
def test_start_values_go_to_the_service_as_given(d, given, passed, shown):
    """계약 1.9.1절 **시작**: 생략은 기본값, 객체는 적은 항목만, `false`는 카드. 내용은 서비스가 검사하고 응답의 `start`를 그대로 준다."""
    row, = d.call({**START, **given})["rows"]
    got = d.dev.calls[0][-1]
    assert got == passed and type(got) is type(passed)
    assert row["start"] == shown


@pytest.mark.parametrize("start", [True, 0, 1, "", "false", "cross", "2026-01-02", [], ["cross"], {"plan": {"model": "a\x00"}}, {"메\ud800": 1}])
def test_start_of_another_shape_is_an_argument_error(d, start):
    assert d.call({**START, "start": start}) == {"ok": False, "error": INVALID_ARGS}
    assert d.dev.calls == []


@pytest.mark.parametrize("status,code,message", [
    (400, "invalid_request", "example-model 모델은 지금 쓸 수 있는 목록에 없습니다."),
    (503, "studio_unavailable", "지금 쓸 수 있는 모델 목록을 읽지 못했으니 잠시 뒤 다시 시도하세요."),
])
def test_refused_start_values_tell_the_reason_as_written(d, status, code, message):
    """AC-B5: 쓸 수 없는 값과 읽지 못한 목록은 이유가 문장 그대로 간다. 같은 상태 번호라도 표시가 없는 오류의 문장은 옮기지 않는다."""
    d.dev.error = ApiError(status, code, message, {"head": "start"})
    assert refused(d.call({**START, "start": {"plan": {"model": "example-model", "thinking": "high"}}})) == message
    d.dev.error = ApiError(status, code, f"{SECRET_PATH} {message}", {})
    assert message not in refused(d.call(START))
    d.dev.error = None                                 # 아무것도 만들지 않았으므로 같은 글에서 고쳐 다시 맡길 수 있다
    assert d.call(START)["ok"] is True


def test_start_retried_delivery_keeps_the_same_origin_key(d):
    """전달이 다시 만들어져 전달 id가 바뀌어도 origin_key는 사용자 글의 메시지 id라 같다."""
    first = d.call(START)
    turn(d, state="failed")
    running(d, d.origin)
    assert d.call(START) == first
    assert [c[3] for c in d.dev.writes_called()] == [d.origin, d.origin]
    assert len(d.dev.rows) == 1


def test_start_in_a_paired_topic_names_the_pair(d):
    """AC-01: 짝이 있으면 작업이 늘지 않고 짝의 편명·제목과 다음 길을 알려 준다."""
    d.dev.add("t_lead", "알림 고치기", head=d.t_head)
    reason = refused(d.call(START))
    assert "HJ101 알림 고치기" in reason and "dev_tell" in reason and "새 헤드 주제" in reason
    assert len(d.dev.rows) == 1


def test_tell_goes_to_the_pair_and_reports_reopening(d):
    """AC-02: 짝이 있으면 topic_id 없이 가고, 완료된 개발은 다시 열린다."""
    d.dev.add("t_lead", "알림 고치기", head=d.t_head, state="completed")
    row = {"topic_id": "t_lead", "flight": "HJ101", "title": "알림 고치기"}
    assert d.call({**TELL, "instruction": " 시험도 더해 주세요 "}) == {"ok": True, "rows": [{**row, "reopened": True}]}
    assert d.dev.calls == [("tell", "hera", d.t_head, d.origin, "시험도 더해 주세요", None)]
    origin = next_message(d, "하나 더")
    assert d.call({**TELL, "topic_id": "t_lead"}) == {"ok": True, "rows": [{**row, "reopened": False}]}
    assert d.dev.calls[-1] == ("tell", "hera", d.t_head, origin, "시험도 더해 주세요", "t_lead")


def test_tell_adopts_an_unpaired_job(d):
    """AC-02: 짝이 없는 주제에서 dev_list의 후보를 골라 짝으로 삼는다."""
    d.dev.add("t_free", "빈 개발")
    assert [(r["topic_id"], r["linked"]) for r in d.call({"action": "dev_list"})["rows"]] == [("t_free", False)]
    assert d.call({**TELL, "topic_id": "t_free"})["rows"][0]["topic_id"] == "t_free"
    assert [(r["topic_id"], r["linked"]) for r in d.call({"action": "dev_list"})["rows"]] == [("t_free", True)]


def test_list_shows_status_and_hold_and_only_known_fields(d):
    """AC-07·24: 헤드는 dev_list로 상태와 멈춤 사유 문장을 그대로 읽는다. 작업 id·경로는 나오지 않는다."""
    hold = "작업 사본이 원격 main과 갈라졌습니다."
    d.dev.add("t_lead", "알림 고치기", head=d.t_head, attention=None, stage="plan", status="delayed", hold=hold)
    out = d.call({"action": "dev_list"})
    assert out == {"ok": True, "rows": [
        {"topic_id": "t_lead", "flight": "HJ101", "title": "알림 고치기", "state": "active", "attention": None, "stage": "plan",
         "status": "delayed", "hold": hold, "updated_at": "2026-01-01T00:00:00Z", "linked": True, "ended": False}]}
    assert set(out["rows"][0]) == LIST_KEYS
    d.dev.rows["t_lead"].update(attention="push", stage="push", status="paging", hold=None)
    row = d.call({"action": "dev_list"})["rows"][0]
    assert (row["attention"], row["stage"], row["status"], row["hold"]) == ("push", "push", "paging", None)
    assert d.dev.calls == [("jobs", d.t_head)] * 2


def test_list_shows_the_valid_offer_of_a_job(d):
    """계약 1.9.1절 `dev_list`: 보여 준 푸시가 유효할 때만 `offer`가 있고 네 값만 준다."""
    d.dev.add("t_lead", "알림 고치기", head=d.t_head, attention="push", offer=RECORD)
    row, = d.call(LIST)["rows"]
    assert row["offer"] == OFFER and set(row) == LIST_KEYS | {"offer"}
    del d.dev.rows["t_lead"]["offer"]
    assert set(d.call(LIST)["rows"][0]) == LIST_KEYS


def test_list_is_empty_without_candidates(d):
    assert d.call({"action": "dev_list"}) == {"ok": True, "rows": []}


def test_ended_pair_is_listed_and_tell_continues_it(d):
    """T-5.4: 끝난 짝은 dev_list의 `ended`로 알 수 있고, dev_tell은 같은 작업에 지시 한 건을 잇는다."""
    d.dev.add("t_lead", "알림 고치기", head=d.t_head, stage="done", status="departed", ended=True)
    row, = d.call({"action": "dev_list"})["rows"]
    assert (row["topic_id"], row["linked"], row["ended"], row["stage"], row["status"]) == ("t_lead", True, True, "done", "departed")
    assert d.call(TELL)["rows"][0]["topic_id"] == "t_lead"
    assert d.dev.writes_called() == [("tell", "hera", d.t_head, d.origin, TELL["instruction"], None)]
    assert len(d.dev.rows) == 1 and d.call({"action": "dev_list"})["rows"][0]["ended"] is False


# -- 개발팀장에게 가는 connect(AC-4.2·4.3) -----------------------------------------------------------------------------------
class Jobs:
    """개발 작업 서비스의 대역. `lead`는 connect를 막을 팀장(팀장이 없거나 Paseo가 설치되지 않았으면 None), 예외면 올린다."""

    def __init__(self, lead):
        self.lead = lead

    def routes_lead(self, server_id, profile):
        assert server_id == "local"
        if isinstance(self.lead, Exception):
            raise self.lead
        return profile == self.lead


def connect_with(d, jobs, profile="mira") -> dict:
    d.dev = HeadDev(SimpleNamespace(studio_jobs=jobs))
    return d.call({"action": "connect", "profile": profile, "topic_id": d.t_work})


@pytest.mark.parametrize("jobs", [None, Jobs(None), Jobs("nova")], ids=["no-service", "no-lead-or-paseo", "other-staff"])
def test_connect_is_unchanged_without_a_routing_lead_or_to_other_staff(d, jobs):
    """T-4.3: 개발 작업 서비스가 없거나, 팀장이나 Paseo가 없거나, 팀장이 아닌 직원이면 지금처럼 연결된다."""
    out = connect_with(d, jobs)
    assert out["ok"] is True and out["rows"][0]["topic_id"] == d.t_work
    assert [r.target_profile for r in d.sent] == ["mira"]


def test_connect_works_when_the_dev_adapter_is_missing(d):
    """T-4.3: 개발 창구가 붙지 않은 서버에서도 지금과 같다."""
    d.dev = None
    assert d.call({"action": "connect", "profile": "mira", "topic_id": d.t_work})["ok"] is True


def test_connect_to_the_lead_is_refused_before_target_checks(d):
    """T-4.2·4.3: Paseo가 잠깐 꺼져 있어도 팀장은 그대로라 거절한다. 대상이 틀려도 dev_*를 먼저 안내하고 아무것도 만들지 않는다."""
    before = _db_snapshot(d)
    reason = refused(connect_with(d, Jobs("mira")))
    assert reason == DEV_CONNECT and all(p in reason for p in ("dev_start", "dev_tell", "먼저 사용자에게 물으세요"))
    for target in ({"topic_id": "t_none"}, {"topic_id": d.t_arch}, {}):
        assert refused(d.call({"action": "connect", "profile": "mira", **target})) == DEV_CONNECT
    assert d.sent == [] and _db_snapshot(d) == before


@pytest.mark.parametrize("error", [api_error(503), RuntimeError(f"{SECRET_PATH} {JOB_ID}")], ids=["api", "unexpected"])
def test_connect_is_refused_when_the_lead_cannot_be_read(d, caplog, error):
    """팀장인지 모르면 연결하지 않는다(개발팀장에게 새는 것보다 거절이 낫다)."""
    before = _db_snapshot(d)
    assert refused(connect_with(d, Jobs(error))) == UNAVAILABLE
    assert d.sent == [] and _db_snapshot(d) == before
    assert SECRET_PATH not in caplog.text and JOB_ID not in caplog.text


# -- 신원과 턴 조건(AC-03) ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("command", [START, TELL, SHIP, LIST], ids=lambda c: c["action"])
def test_only_the_head_in_its_topic_session(d, command):
    d.seed.session(d.t_work, "mira", "hs-m")
    denied = {"ok": False, "error": NOT_ALLOWED}
    assert d.call(command, profile="mira", session="hs-m") == denied     # 헤드가 아닌 프로필
    assert d.call(command, profile="hera", session="hs-free") == denied  # 헤드의 HEJO 주제가 아닌 세션
    assert d.call(command, profile="hera", session="hs-m") == denied     # 다른 직원의 세션
    assert d.dev.calls == []


@pytest.mark.parametrize("command", [START, TELL, SHIP, LIST, CLOSE], ids=lambda c: c["action"])
def test_wake_turn_is_refused(d, command):
    d.store.run("UPDATE deliveries SET head_wake = 'wake_0001' WHERE id = ?", (d.delivery,))
    assert refused(d.call(command)) == WAKE_TURN
    assert d.dev.calls == [] and not any(a.startswith("dev") for a in WAKE_ACTIONS)


class Private:
    def is_private(self, flags):
        return True


@pytest.mark.parametrize("command", [START, TELL, SHIP, CLOSE], ids=lambda c: c["action"])
def test_private_conversation_turn_is_refused(d, command):
    d.ops.external = Private()
    assert refused(d.call(command)) == PRIVATE_SESSION
    assert d.dev.calls == []


@pytest.mark.parametrize("command", [START, TELL, SHIP, CLOSE], ids=lambda c: c["action"])
def test_turn_answering_a_staff_report_is_refused(d, command):
    d.store.run("UPDATE deliveries SET head_relay = 'dg_0001' WHERE id = ?", (d.delivery,))
    assert refused(d.call(command)) == RELAY_TURN[command["action"]]
    assert d.dev.calls == []


@pytest.mark.parametrize("command", [START, TELL, SHIP, CLOSE], ids=lambda c: c["action"])
def test_turn_without_a_user_message_is_refused(d, command):
    turn(d, state="done")
    assert refused(d.call(command)) == NO_ORIGIN[command["action"]]
    running(d, d.seed.agent(d.t_head, "hera", "헤드가 쓴 글"))  # 사용자 글이 아닌 글에 답하는 전달
    assert refused(d.call(command)) == NO_ORIGIN[command["action"]]
    assert d.dev.calls == []


@pytest.mark.parametrize("command", [START, TELL, SHIP, CLOSE], ids=lambda c: c["action"])
def test_follow_up_turn_is_refused(d, command):
    """계약 1.9.1절 **턴 조건**: 후속 답 차례의 전달은 원래 사용자 글을 가리키지만 사용자가 지금 부탁한 것이 아니다."""
    d.dev.add("t_lead", "하던 개발", head=d.t_head if command is TELL else None)
    running(d, d.origin, follow_up_of=d.delivery)
    assert d.mem.answering_turn(d.ts).message.id == d.origin
    assert refused(d.call(command)) == NO_ORIGIN[command["action"]] and d.dev.calls == []
    next_message(d, "맡겨 줘")
    assert d.call(command)["ok"] is True


@pytest.mark.parametrize("command", [START, TELL, SHIP, CLOSE], ids=lambda c: c["action"])
def test_turn_that_is_not_writing_an_answer_is_refused(d, command):
    """`settings_set`과 같은 조건: 쓰는 중인 답이 없어 어느 글에 답하는지 분명하지 않은 전달에서는 받지 않는다."""
    turn(d, reply_message_id=None)
    assert refused(d.call(command)) == NO_ORIGIN[command["action"]] and d.dev.calls == []


@pytest.mark.parametrize("writer", ["head", "system", None])
@pytest.mark.parametrize("command", [START, TELL, SHIP, CLOSE], ids=lambda c: c["action"])
def test_turn_answering_text_the_user_did_not_write_is_refused(d, command, writer):
    """계약 10절: 사용자가 직접 쓴 글에만 허용하는 판단은 `messages.written_by`를 본다."""
    d.dev.add("t_lead", "하던 개발", head=d.t_head if command is TELL else None)
    d.store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, d.origin))
    assert refused(d.call(command)) == NO_ORIGIN[command["action"]] and d.dev.calls == []
    d.store.run("UPDATE messages SET written_by = 'user' WHERE id = ?", (d.origin,))
    assert d.call(command)["ok"] is True


# -- 푸시 요청(계약 1.9.1절 **푸시 요청**) --------------------------------------------------------------------------------------
def steer(d, text: str, *, writer: str | None = "user", state: str = "running") -> str:
    """답하는 중에 끼워 넣은 글. 실제 엔진처럼 본 전달에 묶인다."""
    message = d.seed.user(d.t_head, text, ["hera"])
    delivery = d.seed.delivery(message, d.ts, state=state)
    d.store.run("UPDATE deliveries SET steer_of = ? WHERE id = ?", (d.delivery, delivery))
    d.store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, message))
    return message


def ship_turn(d, message_id: str) -> ShipTurn:
    seq = d.store.scalar("SELECT seq FROM messages WHERE id = ?", (message_id,))
    return ShipTurn(head_profile="hera", topic_id=d.t_head, message_id=message_id, seq=seq)


def test_ship_asks_for_a_signature_and_says_nothing_was_pushed(d):
    """결과는 서명을 기다리는 요청이고, 푸시했다는 뜻이 아님을 `note`가 말한다. 승인 기록의 다른 값은 나오지 않는다."""
    before = _db_snapshot(d)
    assert d.call(SHIP) == {"ok": True, "note": DEV_SHIP_NOTE, "rows": [WAITING]}
    assert d.dev.calls == [("ship", ship_turn(d, d.origin), "push", "apr_example_1")]
    assert "아직 푸시하지 않았습니다" in DEV_SHIP_NOTE and "서명을 기다리는" in DEV_SHIP_NOTE
    assert d.sent == [] and _db_snapshot(d) == before


def test_ship_is_bound_to_the_text_being_answered(d):
    """AC-P9: 끼워 넣은 글이 없으면 답하고 있는 글에 묶인다. 뒤에 따로 줄 선 글에는 묶이지 않는다."""
    d.seed.delivery(d.seed.user(d.t_head, "줄 선 글", ["hera"]), d.ts, state="queued")
    assert d.call(SHIP)["ok"] is True
    assert [c[1] for c in d.dev.calls] == [ship_turn(d, d.origin)]


@pytest.mark.parametrize("writer", ["user", "head", "system", None])
@pytest.mark.parametrize("state", ["running", "failed"])
def test_ship_is_refused_in_an_answer_with_a_steered_text(d, state, writer):
    """끼워 넣은 글은 헤드가 읽었는지 알 수 없다. 그 글에도 앞 글에도 묶지 않고, 새 글로 다시 말하면 그 글에 묶는다."""
    steer(d, "아까 그거 푸시해 줘", writer=writer, state=state)
    assert refused(d.call(SHIP)) == DEV_SHIP_STEERING == (
        "답하는 중에 끼워 넣은 글이 있어 이 답에서는 푸시를 요청하지 않았습니다. 푸시하려면 이 답이 끝난 뒤 새 글로 다시 말씀해 주세요.")
    assert d.dev.calls == []
    again = next_message(d, "그거 푸시해 줘")
    assert d.call(SHIP)["ok"] is True
    assert [c[1] for c in d.dev.calls] == [ship_turn(d, again)]


@pytest.mark.parametrize("command", [START, TELL], ids=lambda c: c["action"])
def test_a_steered_text_changes_nothing_for_the_other_dev_tools(d, command):
    """푸시만 막는다. 맡기고 잇는 일은 지금처럼 답하고 있는 글을 근거로 한다."""
    d.dev.add("t_lead", "하던 개발", head=d.t_head if command is TELL else None)
    steer(d, "짧게 해 줘")
    assert d.call(command)["ok"] is True
    assert d.dev.calls[0][3] == d.origin


def test_a_users_steered_text_does_not_open_a_report_turn(d):
    d.store.run("UPDATE deliveries SET head_relay = 'dg_0001' WHERE id = ?", (d.delivery,))
    steer(d, "푸시해 줘")
    assert refused(d.call(SHIP)) == DEV_SHIP_RELAY_TURN
    assert d.dev.calls == []


@pytest.mark.parametrize("approval_id", ["apr_example_1", ""])
def test_release_is_refused_with_the_reason(d, approval_id):
    """AC-P3: 릴리스로 알아들은 글은 푸시로 바뀌지 않는다. 문장은 계획서 8절 P2의 것이다."""
    reason = refused(d.call({**SHIP, "do": "release", "approval_id": approval_id}))
    assert reason == DEV_NO_RELEASE == "릴리스는 아직 말로 할 수 없습니다. 지금처럼 터미널의 `release.sh`로 합니다."
    assert d.dev.calls == []


@pytest.mark.parametrize("status,approval_id,message", [
    (409, "", "푸시할 내용을 새로 보여 드렸습니다. 확인하고 다시 말씀해 주세요."),
    (409, "apr_example_1", "이 글로 이미 다른 푸시를 요청했습니다."),
    (403, "apr_example_1", "푸시를 허용할 기기가 등록되지 않았습니다."),
    (503, "apr_example_1", "지금 원격 저장소를 읽지 못했습니다."),
])
def test_ship_refusals_reach_the_head_as_written(d, status, approval_id, message):
    """AC-P2: 이유가 헤드에게 그대로 간다(다른 dev_*처럼 상태 번호로 바꾸지 않는다). 빈 `approval_id`도 서비스까지 간다."""
    d.dev.error = ApiError(status, "conflict", message, {"job_id": JOB_ID})
    assert refused(d.call({**SHIP, "approval_id": approval_id})) == message
    assert d.dev.calls == [("ship", ship_turn(d, d.origin), "push", approval_id)]


def head_dev(d, rows: list[dict], records: list[dict], asked: list) -> HeadDev:
    """실제 창구에 개발 작업 서비스만 대역으로 붙인다."""
    ship = SimpleNamespace(offers=lambda topic: records if topic == d.t_head else [],
                           ask=lambda *args: asked.append(args) or WAITING)
    reads = SimpleNamespace(head_branches=lambda server, head, topic: [])
    jobs = SimpleNamespace(head_jobs=lambda _server, _topic: rows, ship=ship, reads=reads)
    return HeadDev(SimpleNamespace(store=d.store, studio_jobs=jobs))


def test_the_adapter_joins_the_offer_to_the_pair_by_flight(d):
    """승인 기록에는 작업의 대화 id가 없어 편명으로 맞춘다. 편명은 프로젝트마다 매기므로 짝이 아닌 후보에는 붙이지 않는다."""
    row = {k: None for k in LIST_KEYS - {"flight"}} | {"topic_id": d.t_work, "linked": True}
    flight = HeadDev(SimpleNamespace(store=d.store))._flight(d.t_work)
    mine, other = {**RECORD, "flight": flight}, {**RECORD, "flight": "HJ999", "approval_id": "apr_example_2"}
    asked: list = []

    d.dev = head_dev(d, [row], [other, mine], asked)
    assert d.call(LIST)["rows"][0]["offer"] == OFFER
    for rows, records in (([row], [other]), ([row], []), ([{**row, "linked": False}], [mine])):
        d.dev = head_dev(d, rows, records, asked)
        assert "offer" not in d.call(LIST)["rows"][0]

    assert d.call(SHIP)["rows"] == [WAITING]
    assert asked == [(ship_turn(d, d.origin), "push", "apr_example_1")]


# -- 말을 알아듣는지 보는 예문 묶음 --------------------------------------------------------------------------------------------
SAYINGS = json.loads((Path(__file__).parent / "fixtures" / "ship_sayings.json").read_text(encoding="utf-8"))


def test_sayings_cover_every_answer_and_every_kind_of_saying():
    assert 35 <= len(SAYINGS) <= 50
    assert len({s["id"] for s in SAYINGS}) == len({(s["text"], json.dumps([s["offers"], s["history"]])) for s in SAYINGS}) == len(SAYINGS)
    assert {s["expect"] for s in SAYINGS} == {"push", "ask", "no_release", "none"}
    kinds = {s["id"].rsplit("_", 1)[0] for s in SAYINGS}
    assert kinds == {"push", "release", "question", "negation", "condition", "quote", "unclear", "raise", "two", "both", "unshown"}


@pytest.mark.parametrize("saying", SAYINGS, ids=lambda s: s["id"])
def test_saying_shape(saying):
    """계획서 10절의 약속: 푸시로 알아들을 글에만 고를 승인 번호가 있고, 그 번호는 보여 준 기록 가운데 하나다."""
    assert set(saying) == {"id", "offers", "history", "text", "expect", "pick"}
    assert saying["text"].strip()
    for offer in saying["offers"]:
        assert set(offer) == set(RECORD) and offer["kind"] == "push" and type(offer["shown_at"]) is int
        for key, digits in (("commit", 40), ("base", 40), ("checks_sha256", 64)):
            assert re.fullmatch(r"([0-9a-f])\1*", offer[key]) and len(offer[key]) == digits, key  # 지어낸 값
    assert len({o["approval_id"] for o in saying["offers"]}) == len(saying["offers"])
    for said in saying["history"]:
        assert set(said) == {"written_by", "text"} and said["written_by"] in ("user", "head", "system") and said["text"].strip()
    shown = [o["approval_id"] for o in saying["offers"]]
    assert saying["pick"] in shown if saying["expect"] == "push" else saying["pick"] is None


# -- 인자 ----------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("command", [
    {"action": "dev_list", "topic_id": "t"},
    {"action": "dev_start", "title": "제목"},
    {"action": "dev_start", "instruction": "지시"},
    {"action": "dev_start", "title": 1, "instruction": "지시"},
    {**START, "topic_id": "t"},
    {**START, "title": "제\x00목"},
    {**START, "turn": "d_1"},          # 안에서 쓰는 이름은 인자로 받지 않는다
    {**TELL, "start": False},          # 시작할 값은 새로 맡길 때만 있다
    {"action": "dev_tell"},
    {"action": "dev_tell", "instruction": ["지시"]},
    {**TELL, "instruction": "지\x00시"},
    {**TELL, "topic_id": 3},
    {**TELL, "topic_id": " "},
    {**TELL, "title": "제목"},
    {"action": "dev_ship", "do": "push"},
    {"action": "dev_ship", "approval_id": "apr_example_1"},
    {**SHIP, "approval_id": None},     # offer가 없으면 null이 아니라 빈 글이다
    {**SHIP, "approval_id": 1},
    {**SHIP, "approval_id": "apr\x00"},
    {**SHIP, "approval_id": "\ud800"},
    {**SHIP, "do": "deploy"},
    {**SHIP, "do": ""},
    {**SHIP, "do": True},
    {**SHIP, "topic_id": "t"},
    {**SHIP, "message_id": 1},
    {**SHIP, "turn": "d_1"},
])
def test_bad_arguments(d, command):
    assert d.call(command) == {"ok": False, "error": INVALID_ARGS}
    assert d.dev.calls == []


def test_length_limits(d):
    assert refused(d.call({**START, "title": "가" * 121})) == DEV_BAD_TITLE
    assert refused(d.call({**START, "title": "  "})) == DEV_BAD_TITLE
    for command in (START, TELL):
        assert refused(d.call({**command, "instruction": "가" * 8001})) == DEV_LONG_INSTRUCTION
        assert refused(d.call({**command, "instruction": " \n"})) == EMPTY_INSTRUCTION
    assert d.dev.calls == []
    assert d.call({**START, "title": "가" * 120, "instruction": "나" * 8000})["ok"] is True  # 경계는 통과
    next_message(d, "이어서")
    assert d.call({**TELL, "instruction": "다" * 8000})["ok"] is True


# -- 거절 사유 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("command", [START, TELL, SHIP, LIST], ids=lambda c: c["action"])
def test_without_the_dev_service(d, command):
    assert DEV_UNAVAILABLE == "개발팀장이 준비되지 않았습니다."
    d.dev = None                                                  # 부를 때 None
    assert refused(d.call(command)) == DEV_UNAVAILABLE
    d.ops = HeadOps(d.mem, d.scope, d.search, d.connector, clean)  # 주입 없음
    assert refused(d.call(command)) == DEV_UNAVAILABLE


def test_dev_is_looked_up_on_every_call(d):
    """헤드가 개발 작업 서비스보다 먼저 만들어진다: 나중에 붙어도 다음 호출부터 쓴다."""
    late, d.dev = d.dev, None
    assert refused(d.call({"action": "dev_list"})) == DEV_UNAVAILABLE
    d.dev = late
    assert d.call({"action": "dev_list"})["ok"] is True


def test_second_different_write_for_one_user_message(d):
    """AC-07: 사용자 글 하나에서 내용이 다른 두 번째 개발 쓰기는 거절되고, 다음 글에서는 된다."""
    d.dev.add("t_lead", "알림 고치기", head=d.t_head)
    assert d.call(TELL)["ok"] is True
    assert refused(d.call({**TELL, "instruction": "다른 지시"})) == DEV_SECOND_WRITE
    next_message(d, "다른 것도")
    assert d.call({**TELL, "instruction": "다른 지시"})["ok"] is True


def test_different_retry_after_a_failed_start_is_a_second_write(d):
    d.dev.error = api_error(409)  # 첫 전달이 확실히 실패해 짝이 풀린 글에서 내용이 다른 재시도
    assert refused(d.call(START)) == DEV_SECOND_WRITE


def test_tell_to_another_job_in_a_paired_topic_names_the_pair(d):
    d.dev.add("t_lead", "알림 고치기", head=d.t_head)
    d.dev.add("t_free", "빈 개발")
    reason = refused(d.call({**TELL, "topic_id": "t_free"}))
    assert "HJ101 알림 고치기" in reason and "새 헤드 주제" in reason and "빈 개발" not in reason
    assert refused(d.call({**TELL, "topic_id": "t_none"})) == reason  # 없는 작업이어도 짝을 먼저 알려 준다


def test_tell_without_a_pair(d):
    d.dev.add("t_other", "남의 개발", head="t_other_head")
    assert refused(d.call(TELL)) == DEV_NO_PAIR
    reason = refused(d.call({**TELL, "topic_id": "t_other"}))
    assert reason == DEV_NOT_LINKABLE and "남의 개발" not in reason
    assert refused(d.call({**TELL, "topic_id": "t_none"})) == DEV_NOT_FOUND
    assert d.dev.pairs == {"t_other_head": "t_other"}


@pytest.mark.parametrize("status,details,start,tell", [
    (503, None, DEV_UNCONFIRMED, DEV_UNCONFIRMED),
    (503, {"reason": "daemon_stopped"}, DEV_NOT_READY, DEV_NOT_READY),
    (503, {"hold": "not_ready"}, DEV_NOT_READY, DEV_NOT_READY),
    (403, None, DEV_REJECTED, DEV_NOT_LINKABLE),  # dev_start: 표시가 없으면 원인을 지어내지 않는다
    (404, None, DEV_REJECTED, DEV_NOT_FOUND),
    (422, None, DEV_REJECTED, DEV_NOT_LINKABLE),
    (500, None, DEV_REJECTED, DEV_REJECTED),
])
def test_reason_by_error_status(d, status, details, start, tell):
    d.dev.error = api_error(status, details)
    assert refused(d.call(START)) == start
    assert refused(d.call({**TELL, "topic_id": "t_any"})) == tell
    assert d.dev.rows == {}


def test_server_errors_distinguish_rejection_from_unknown_delivery(d):
    d.dev.error = api_error(422)
    assert refused(d.call(START)) == "서버가 이 지시를 받지 않았습니다. dev_list로 상태를 확인하세요."
    d.dev.error = api_error(503)
    assert refused(d.call(START)) == (
        "서버의 응답을 확인하지 못했습니다. 지시가 이미 전달됐을 수 있으니 dev_list로 확인하고, 다시 보낼 때는 같은 내용으로 보내세요."
    )


def test_refusals_the_service_marks_get_their_own_sentence(d):
    """S4·S6: 팀장 대화 주제 자신에서 맡기거나 지시 자체가 거절되면 '글 하나로는 한 번만'이 아니라 그 사유를 알린다."""
    d.dev.add("t_free", "빈 개발")                       # 후보가 있어도(예전에는 '두 번째 지시'로 읽혔다) 표시가 먼저다
    d.dev.error = api_error(409, {"head": "lead_topic"})
    assert refused(d.call(START)) == DEV_LEAD_TOPIC
    assert refused(d.call({**TELL, "topic_id": "t_free"})) == DEV_LEAD_TOPIC
    d.dev.error = api_error(409, {"head": "refused"})
    assert refused(d.call({**TELL, "topic_id": "t_free"})) == DEV_REJECTED
    d.dev.error = ApiError(409, "topic_archived", f"{SECRET_PATH} 보관된 주제", {"head": "refused"})
    assert refused(d.call({**TELL, "topic_id": "t_free"})) == DEV_LEAD_ARCHIVED
    d.dev.error = api_error(409)                         # 표시가 없으면 지금처럼 짝과 후보로 가른다
    assert refused(d.call({**TELL, "topic_id": "t_free"})) == DEV_SECOND_WRITE


def test_refusal_when_the_pair_cannot_be_read(d):
    d.dev.error, d.dev.jobs_error = api_error(409), RuntimeError(f"{SECRET_PATH} {JOB_ID}")
    assert refused(d.call(START)) == DEV_REJECTED
    assert refused(d.call(TELL)) == DEV_REJECTED
    d.dev.error = api_error(404)
    assert refused(d.call(TELL)) == DEV_NOT_FOUND


def test_list_failure_and_unexpected_errors_hide_details(d, caplog):
    d.dev.jobs_error = api_error(503)
    assert refused(d.call({"action": "dev_list"})) == DEV_LIST_FAILED
    assert DEV_LIST_FAILED == "서버에서 개발 작업 목록을 불러오지 못했습니다. 잠시 뒤 다시 확인하세요."
    d.dev.jobs_error = d.dev.error = RuntimeError(f"{SECRET_PATH} {JOB_ID}")
    for command in (START, TELL, SHIP, LIST):
        assert refused(d.call(command)) == UNAVAILABLE
    assert SECRET_PATH not in caplog.text and JOB_ID not in caplog.text


# -- 헤드 턴·글·전달을 만들지 않음(AC-07) ------------------------------------------------------------------------------------
def test_dev_actions_never_send_post_or_wake(d, store, clock):
    """조립된 Head에서 dev_*는 주입한 어댑터만 부른다. 헤드 쪽의 전송·보고·깨우기와 DB의 글·전달·위임 기록은 그대로다."""
    used = []
    head = Head(store, None, clock, send=lambda r: used.append(("send", r)), finance_lead=lambda: "",
                post=lambda r: used.append(("post", r)), wake=lambda r: used.append(("wake", r)), dev=lambda: d.dev)
    head.ops.scope = d.scope
    d.ops = head.ops
    before = _db_snapshot(d)
    assert d.call({"action": "dev_list"})["ok"] is True
    assert d.call(START)["ok"] is True
    refused(d.call(TELL))
    assert d.call(SHIP)["ok"] is True
    assert d.call({"action": "dev_list"})["rows"][0]["linked"] is True
    assert used == [] and d.sent == []
    assert _db_snapshot(d) == before


def test_head_without_dev_refuses(store, clock, d):
    head = Head(store, None, clock, send=lambda r: None, finance_lead=lambda: "")
    head.ops.scope = d.scope
    out = json.loads(head.ops.handle("hera", "hs-1", {"command": {"action": "dev_list"}}))
    assert out == {"ok": False, "error": DEV_UNAVAILABLE}


def test_grouped_dev_request_explains_ambiguous_source(d):
    steer(d, "앞 글")
    d.store.run("UPDATE deliveries SET seq=-1 WHERE steer_of=?", (d.delivery,))
    assert "여러 글" in refused(d.call(START))
    assert not d.dev.calls
