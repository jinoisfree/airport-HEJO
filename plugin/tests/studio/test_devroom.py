"""개발팀장 도구 hejo_devroom(계약 1.9.1 "개발팀장 도구 hejo_devroom", U11·U12).

보호하는 것: op 집합(시작·질문 답·검토·푸시·부여·동의 op 없음), op별 엄격한 인자 검사, 신원 대조(등록 프로필·홈·session_id,
lead 작업 없음 거부), 작업 서비스 경계로 넘기는 인자, tell 키의 결정성, 경로·토큰·내부 id 없는 결과·오류 JSON.
"""

from __future__ import annotations

import json
from types import SimpleNamespace

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.development.jobs import SYNCING
from hejo_app.studio.devroom import (
    LOCAL_SERVER_ID, NO_LEAD_JOB, OPS, TOOL_SCHEMA, DevroomOps, Refusal, make_handler, tell_key, validate,
)

SESSION = "sess-example-1"
JOB = "job-example-1"


class FakeJobs:
    """JobService 팀장 경계 함수의 가짜. 호출을 기록하고 정해 둔 결과를 돌려준다."""

    def __init__(self, job=JOB, result=None, error=None):
        self.job = job
        self.result = {"state": "running"} if result is None else result
        self.error = error
        self.calls = []

    def lead_job_for(self, server_id, profile, hermes_session):
        self.calls.append(("lead_job_for", (server_id, profile, hermes_session), {}))
        return self.job

    def __getattr__(self, name):
        if not name.startswith("lead_"):
            raise AttributeError(name)

        def call(*args, **kwargs):
            self.calls.append((name, args, kwargs))
            if self.error is not None:
                raise self.error
            return self.result

        return call

    def last(self):
        return self.calls[-1]


def run(args, jobs=None, profile="lead1", session=SESSION):
    jobs = jobs or FakeJobs()
    return json.loads(DevroomOps(jobs).handle(profile, session, args)), jobs


ORDER = {"op": "order", "title": "날씨 도구", "target": "tool", "beneficiary": "nova", "brief": "날씨를 알려 주는 도구"}


# -- 스키마 ------------------------------------------------------------------------------------------------------

def test_schema_op_set_is_exactly_the_allowed_ops():
    assert TOOL_SCHEMA["name"] == "hejo_devroom"
    ops = TOOL_SCHEMA["parameters"]["properties"]["op"]["enum"]
    assert ops == list(OPS) == ["order", "status", "read", "tell", "recommend", "library", "history", "propose"]
    # 사용자가 카드로만 하는 일은 op로 없다
    for banned in ("start", "begin", "answer", "question", "review", "push", "grant", "consent", "approve", "flow"):
        assert banned not in ops
    assert TOOL_SCHEMA["parameters"]["additionalProperties"] is False
    assert "카드" in TOOL_SCHEMA["description"]
    # 인자로 작업·프로필·세션을 받지 않는다
    props = TOOL_SCHEMA["parameters"]["properties"]
    assert not {"job_id", "profile", "session", "session_id"} & set(props)
    json.dumps(TOOL_SCHEMA, ensure_ascii=False)


@pytest.mark.parametrize("args", [
    None, [], {}, {"op": "push"}, {"op": "answer"}, {"op": 1},
    {"op": "status", "job_id": "x"},
    {"op": "library", "session_id": "x"},
    {"op": "order", "title": "t", "target": "tool"},  # brief 없음
    {**ORDER, "target": "repo"},
    {**ORDER, "title": ""},
    {**ORDER, "title": "x" * 121},
    {**ORDER, "brief": "x" * 8001},
    {**ORDER, "beneficiary": "Nova Two"},
    {**ORDER, "model": {"provider": "gemini", "model": "m"}},
    {**ORDER, "model": {"provider": "claude"}},
    {**ORDER, "model": {"provider": "claude", "model": "m", "extra": 1}},
    {**ORDER, "model": "claude"},
    {**ORDER, "reasoning": "very high"},
    {"op": "read", "limit": 0}, {"op": "read", "limit": 51}, {"op": "read", "limit": True}, {"op": "read", "limit": "5"},
    {"op": "tell"}, {"op": "tell", "text": "  "}, {"op": "tell", "text": "x" * 4001},
    {"op": "recommend", "method": "solo"},
    {"op": "recommend", "method": "pair", "reason": "r"},
    {"op": "recommend", "method": "solo", "reason": "r", "build": "triple"},
    {"op": "recommend", "method": "solo", "reason": "x" * 1001},
    {"op": "history", "query": 3}, {"op": "history", "query": "x" * 201},
    {"op": "propose", "kind": "push", "title": "t", "data": {}},
    {"op": "propose", "kind": "grant", "title": "t", "data": {"beneficiary": "nova", "task": "x"}},
    {"op": "propose", "kind": "trial", "title": "t", "data": {"beneficiary": "nova", "task": ""}},
    {"op": "propose", "kind": "trial", "title": "t", "data": "nova"},
])
def test_invalid_arguments_are_refused_before_calling_the_service(args):
    with pytest.raises(Refusal):
        validate(args)
    body, jobs = run(args)
    assert body["ok"] is False and isinstance(body["error"], str) and body["error"]
    assert jobs.calls == []


def test_valid_optional_fields_and_defaults():
    assert validate({"op": "read"}) == ("read", {"limit": 20})
    assert validate({"op": "read", "limit": None}) == ("read", {"limit": 20})
    assert validate({"op": "read", "limit": 50})[1] == {"limit": 50}
    assert validate({"op": "history"}) == ("history", {"query": None})
    op, a = validate({**ORDER, "beneficiary": None, "model": None, "reasoning": None})
    assert a["beneficiary"] is None and a["model"] is None and a["reasoning"] is None
    _, a = validate({"op": "recommend", "method": "cross", "reason": "r", "build": None,
                     "model": {"provider": "codex", "model": "gpt-example"}})
    assert a["model"] == {"provider": "codex", "model": "gpt-example", "thinking": None} and a["build"] is None


# -- 신원 ------------------------------------------------------------------------------------------------------

def handler_for(profile_name="lead1", home="lead1", relay=None):
    ctx = SimpleNamespace(profile_name=profile_name)
    state = {"home": home}
    calls = []

    def default_relay(profile, session, args):
        calls.append((profile, session, args))
        return json.dumps({"ok": True})

    handler = make_handler(ctx, lambda: state["home"], relay or default_relay)
    return handler, ctx, state, calls


def test_handler_relays_only_with_matching_identity_and_session():
    handler, _, _, calls = handler_for()
    assert json.loads(handler({"op": "status"}, session_id=SESSION)) == {"ok": True}
    assert calls == [("lead1", SESSION, {"op": "status"})]


@pytest.mark.parametrize("session", [None, "", "  ", 3])
def test_handler_refuses_without_session(session):
    handler, _, _, calls = handler_for()
    kwargs = {} if session is None else {"session_id": session}
    assert json.loads(handler({"op": "status"}, **kwargs))["ok"] is False
    assert calls == []


def test_handler_refuses_wrong_profile_or_home():
    handler, ctx, state, calls = handler_for(home="default")  # 등록 프로필이 홈과 다르다
    assert json.loads(handler({"op": "status"}, session_id=SESSION))["ok"] is False
    handler, ctx, state, calls = handler_for()
    ctx.profile_name = "other"  # 등록 뒤 프로필이 바뀌었다
    assert json.loads(handler({"op": "status"}, session_id=SESSION))["ok"] is False
    ctx.profile_name = "lead1"
    state["home"] = "other"
    assert json.loads(handler({"op": "status"}, session_id=SESSION))["ok"] is False
    handler, *_ , calls2 = handler_for(profile_name=None, home=None)
    assert json.loads(handler({"op": "status"}, session_id=SESSION))["ok"] is False
    assert calls == calls2 == []


def test_handler_validates_before_relay_and_hides_relay_errors():
    handler, _, _, calls = handler_for()
    assert json.loads(handler({"op": "push"}, session_id=SESSION))["ok"] is False
    assert calls == []

    def broken(profile, session, args):
        raise RuntimeError("/private/example/path token=abc")

    handler, *_ = handler_for(relay=broken)
    out = handler({"op": "status"}, session_id=SESSION)
    assert json.loads(out)["ok"] is False and "/private" not in out and "token" not in out

    def api(profile, session, args):
        raise ApiError(503, "studio_unavailable", "/private/example/hermes 연결 실패", {"path": "/private/example"})

    handler, *_ = handler_for(relay=api)
    out = handler({"op": "status"}, session_id=SESSION)
    assert json.loads(out) == {"ok": False, "error": "개발실 연결을 확인하세요.", "code": "studio_unavailable"}

    handler, *_ = handler_for(relay=None)
    handler = make_handler(SimpleNamespace(profile_name="lead1"), lambda: "lead1", None)
    assert json.loads(handler({"op": "status"}, session_id=SESSION))["ok"] is False


def test_no_lead_job_is_refused_and_nothing_else_is_called():
    body, jobs = run({"op": "status"}, jobs=FakeJobs(job=None))
    assert body == {"ok": False, "error": NO_LEAD_JOB}
    assert jobs.calls == [("lead_job_for", (LOCAL_SERVER_ID, "lead1", SESSION), {})]


def test_lead_job_is_looked_up_with_local_server_profile_and_session():
    _, jobs = run({"op": "status"}, profile="lead2", session="sess-2")
    assert jobs.calls[0] == ("lead_job_for", ("local", "lead2", "sess-2"), {})


# -- op 전달 ---------------------------------------------------------------------------------------------------

def test_each_op_forwards_normalized_arguments():
    model = {"provider": "claude", "model": "example-model", "thinking": "high"}
    cases = [
        ({**ORDER, "model": model, "reasoning": "high"},
         ("lead_order", (JOB,), {"title": "날씨 도구", "target": "tool", "beneficiary": "nova",
                                 "brief": "날씨를 알려 주는 도구", "model": model, "reasoning": "high"})),
        ({**ORDER}, ("lead_order", (JOB,), {"title": "날씨 도구", "target": "tool", "beneficiary": "nova",
                                           "brief": "날씨를 알려 주는 도구", "model": None, "reasoning": None})),
        ({"op": "status"}, ("lead_status", (JOB,), {})),
        ({"op": "read", "limit": 5}, ("lead_read", (JOB,), {"limit": 5})),
        ({"op": "read"}, ("lead_read", (JOB,), {"limit": 20})),
        ({"op": "tell", "text": "테스트도 돌려 주세요"},
         ("lead_tell", (JOB, "테스트도 돌려 주세요", tell_key(SESSION, "테스트도 돌려 주세요")), {})),
        ({"op": "recommend", "method": "parallel", "build": "single", "model": model, "reason": "작은 변경"},
         ("lead_recommend", (JOB,), {"method": "parallel", "build": "single", "model": model, "reason": "작은 변경"})),
        ({"op": "library"}, ("lead_library", ("local",), {})),
        ({"op": "history", "query": "날씨"}, ("lead_history", ("local",), {"query": "날씨"})),
        ({"op": "history"}, ("lead_history", ("local",), {"query": None})),
        ({"op": "propose", "kind": "grant", "title": "날씨 도구 부여",
          "data": {"beneficiary": "nova", "target": "weather", "summary": "날씨 도구를 nova에게"}},
         ("lead_propose", (JOB,), {"kind": "grant", "title": "날씨 도구 부여",
                                   "data": {"beneficiary": "nova", "target": "weather", "summary": "날씨 도구를 nova에게"}})),
        ({"op": "propose", "kind": "trial", "title": "시험", "data": {"beneficiary": "nova", "task": "오늘 날씨는?"}},
         ("lead_propose", (JOB,), {"kind": "trial", "title": "시험", "data": {"beneficiary": "nova", "task": "오늘 날씨는?"}})),
    ]
    for args, expected in cases:
        body, jobs = run(args)
        assert body == {"ok": True, "op": args["op"], "result": {"state": "running"}}, args
        assert len(jobs.calls) == 2 and jobs.last() == expected, args


def test_tell_key_is_deterministic_per_session_and_text():
    assert tell_key(SESSION, "안녕") == tell_key(SESSION, "안녕")
    assert tell_key(SESSION, "안녕") != tell_key(SESSION, "안녕!")
    assert tell_key(SESSION, "안녕") != tell_key("sess-other", "안녕")
    assert SESSION not in tell_key(SESSION, "안녕")
    # Hermes가 같은 호출을 다시 해도 같은 키로 넘어간다(작업 서비스가 중복을 막는다)
    _, a = run({"op": "tell", "text": "다시"})
    _, b = run({"op": "tell", "text": "다시"})
    assert a.last()[1][2] == b.last()[1][2]


# -- 결과·오류 JSON ---------------------------------------------------------------------------------------------

def test_results_hide_paths_urls_tokens_and_internal_ids():
    result = {
        "state": "running", "job_id": JOB, "session_id": SESSION, "server_id": "local", "token": "tok_example",
        "workspace": "/private/example/ws", "note": "/private/example/file", "remote": "git@example.com:a/b.git",
        "link": "https://example.com/x", "summary": "변경 2개", "files": ["src/a.py", "/private/example/b.py"],
        "nested": {"cwd": "/private/example", "title": "제목"},
    }
    body, _ = run({"op": "status"}, jobs=FakeJobs(result=result))
    text = json.dumps(body, ensure_ascii=False)
    assert body["result"] == {"state": "running", "summary": "변경 2개", "files": ["src/a.py"], "nested": {"title": "제목"}}
    for leak in ("/private", "example.com", "tok_example", JOB, SESSION):
        assert leak not in text


def test_results_mask_paths_inside_text_and_keep_origin():
    # 독립 검증 지적: 글 안에 섞인 작업 사본 밖 경로(worktree·홈)·주소도 가리고, 메시지 출처(origin)는 팀장에게 남긴다.
    result = {"timeline": [{"kind": "user_message", "origin": "paseo",
                            "text": "worktree /private/example/wt/tools/a.py 와 ~/work/b 를 봤고 https://example.com/x 참고"}],
              "note": "tools/demo/a.py 그대로"}
    body, _ = run({"op": "read"}, jobs=FakeJobs(result=result))
    item = body["result"]["timeline"][0]
    assert item["origin"] == "paseo"
    assert item["text"] == "worktree … 와 … 를 봤고 … 참고"
    assert body["result"]["note"] == "tools/demo/a.py 그대로"


def test_tell_conflict_explains_waiting_for_user_decision():
    # 사용자 결정 2026-12-15(결정 대기 중 팀장 tell 차단): 거절 사유를 팀장이 알 수 있게 알린다.
    class Busy(FakeJobs):
        def lead_tell(self, *a, **k):
            raise ApiError(409, "conflict", "/private/example 상태", {})
    body, _ = run({"op": "tell", "text": "단독개발로 진행해"}, jobs=Busy())
    assert body["ok"] is False and "사용자 결정" in body["error"] and "/private" not in json.dumps(body, ensure_ascii=False)


def test_tell_while_the_copy_is_being_aligned_says_try_again():
    """작업 사본을 맞추는 동안의 거절은 사용자 결정을 기다리는 것이 아니라 잠시 뒤 다시 보내면 된다고 알린다."""
    class Aligning(FakeJobs):
        def lead_tell(self, *a, **k):
            raise ApiError(409, "conflict", SYNCING, {})
    body, _ = run({"op": "tell", "text": "이어서 확인해"}, jobs=Aligning())
    assert body["ok"] is False and body["error"] == SYNCING


_HOME = "/" + "Users"   # 개인정보 검사가 실제 홈 경로로 보지 않게 나눠 쓴다(시험 값은 가짜 이름).


@pytest.mark.parametrize("text,expected", [
    ("경로는" + _HOME + "/me/proj/x.py입니다", "경로는…"),
    ("cwd:" + _HOME + "/me/proj", "cwd:…"),
    (_HOME + "/John Doe/proj/a.py 끝", "… 끝"),
    ("github.com/acme/private-repo 참고", "… 참고"),
    ("me@host:proj/repo.git 원격", "… 원격"),
    ("%2FUsers%2Fme 인코딩", "… 인코딩"),
    ("tools/demo/a.py 그대로", "tools/demo/a.py 그대로"),
    ("버전 1.2/3 비율", "버전 1.2/3 비율"),
])
def test_inline_masking_covers_reviewed_forms(text, expected):
    # 독립 재검증 지적 B: 한글·콜론에 붙은 경로, 공백 든 홈 경로, 스킴 없는 저장소 주소, URL 인코딩.
    body, _ = run({"op": "status"}, jobs=FakeJobs(result={"note": text}))
    assert body["result"]["note"] == expected


@pytest.mark.parametrize("status,code", [(403, "forbidden"), (404, "not_found"), (409, "conflict"), (422, "invalid_value"), (503, "studio_unavailable")])
def test_service_errors_become_short_refusals_without_paths(status, code):
    error = ApiError(status, code, "/private/example/hejo.db 잠김", {"path": "/private/example", "job_id": JOB})
    out = DevroomOps(FakeJobs(error=error)).handle("lead1", SESSION, {"op": "status"})
    body = json.loads(out)
    assert body["ok"] is False and body["code"] == code and set(body) == {"ok", "error", "code"}
    assert "/private" not in out and JOB not in out


HOLDS = {
    "base_dirty": "작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다.",
    "base_diverged": "작업 사본이 원격 main과 갈라졌습니다.",
    "base_busy": "작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다.",
    "base_branch": "작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다.",
    "base_unreachable": "원격 main을 읽지 못했습니다.",
    "base_failed": "작업 사본을 원격 main에 맞추지 못했습니다.",
    "not_ready": "AI 개발실 연결이 준비되지 않았습니다.",
    "order_failed": "개발 세션을 열지 못했습니다.",
}


@pytest.mark.parametrize("hold", HOLDS)
@pytest.mark.parametrize("status,code", [(409, "conflict"), (503, "studio_unavailable")])
def test_order_hold_returns_the_table_sentence_and_code_only(hold, status, code):
    """AC-24: 멈춤 사유 문장은 표에서 꺼낸다. 오류의 문장·상세에 든 경로와 작업 id는 나오지 않는다."""
    error = ApiError(status, code, f"/private/example/{JOB} 뒤처짐", {"hold": hold, "path": "/private/example", "job_id": JOB})
    out = DevroomOps(FakeJobs(error=error)).handle("lead1", SESSION, ORDER)
    assert json.loads(out) == {"ok": False, "error": HOLDS[hold], "code": code, "hold": hold}
    assert "/private" not in out and JOB not in out


@pytest.mark.parametrize("details", [
    None, {}, {"reason": "daemon_stopped"}, {"hold": None}, {"hold": "/private/example"}, {"hold": ["base_dirty"]},
    {"hold": {"base_dirty": 1}}, {"hold": "BASE_DIRTY"}, "base_dirty",
])
def test_unknown_hold_keeps_the_existing_refusal(details):
    plain = json.loads(DevroomOps(FakeJobs(error=ApiError(409, "conflict", "x", {}))).handle("lead1", SESSION, ORDER))
    out = DevroomOps(FakeJobs(error=ApiError(409, "conflict", "/private/example", details))).handle("lead1", SESSION, ORDER)
    assert json.loads(out) == plain and set(plain) == {"ok", "error", "code"}


def test_unexpected_errors_are_hidden():
    out = DevroomOps(FakeJobs(error=OSError("/private/example/secret"))).handle("lead1", SESSION, {"op": "library"})
    assert json.loads(out)["ok"] is False and "/private" not in out
    out = DevroomOps(FakeJobs()).handle("lead1", "", {"op": "library"})
    assert json.loads(out)["ok"] is False


def test_outputs_are_compact_json_strings():
    out = DevroomOps(FakeJobs()).handle("lead1", SESSION, {"op": "status"})
    assert isinstance(out, str) and ", " not in out and ": " not in out
