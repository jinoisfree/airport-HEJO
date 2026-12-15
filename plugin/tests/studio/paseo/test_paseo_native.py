"""Paseo 세션 그대로 쓰는 개발(U10) 연결부 시험. 임시 PASEO_HOME과 임의 루프백 포트의 가짜 데몬만 쓴다."""

from __future__ import annotations

import json
import secrets

import pytest

from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable
from hejo_app.studio.paseo.connector import FLOW_METHODS, TEXT_CHARS, native_key, safe_rpc_message
from paseo_fake_daemon import FakeDaemon

RUNNING = [{"id": "role-workflow", "path": "/p", "enabled": True, "status": "running"}]


@pytest.fixture
def token():
    return "cred-" + secrets.token_hex(16)


@pytest.fixture
def home(tmp_path, token):
    h = tmp_path / "paseo-home"
    h.mkdir()
    (h / "local-credential").write_text(token + "\n")
    return h


@pytest.fixture
def daemon(token):
    d = FakeDaemon(token)
    yield d
    d.stop()


@pytest.fixture
def conn(home, daemon):
    return PaseoConnector(home, daemon.endpoint, timeout=3.0)


def _native(c, rid="req-n1", **kw):
    args = dict(cwd="/work/tool", title="엑셀 분석 도구", model="opus", reasoning="high",
                prompt="엑셀 파일을 분석하는 도구를 만들어 줘", message_id="msg-1")
    args.update(kw)
    return c.ensure_native_session(rid, **args)


def _creates(daemon):
    return [r for r in daemon.requests if r["type"] == "agent.create.request"]


# ---- hello ----
def test_hello_advertises_plugin_timeline_items(conn, daemon):
    conn.catalog()
    caps = daemon.hellos[-1]["capabilities"]
    assert caps["plugin_timeline_items"] is True and caps["timeline_notifications"] is True
    assert "frame_codecs" not in caps and "binary_chunking_v1" not in caps


# ---- 세션 생성 ----
def test_native_session_request_shape(conn, daemon):
    out = _native(conn)
    assert out["created"] is True
    types = daemon.types()
    assert types.index("open_project_request") < types.index("creation.subscribe.request") \
        < types.index("agent.create.request")
    opened = [r for r in daemon.requests if r["type"] == "open_project_request"][0]
    assert opened["cwd"] == "/work/tool"
    req = _creates(daemon)[0]
    assert req["workspaceId"] == daemon.workspaces["/work/tool"]
    assert req["idempotencyKey"] == native_key("req-n1") and req["idempotencyKey"] != "req-n1"
    assert req["initialPrompt"] == "엑셀 파일을 분석하는 도구를 만들어 줘"
    assert req["clientMessageId"] == "msg-1" and req["labels"] == {}
    assert req["config"] == {"provider": "claude", "cwd": "/work/tool", "title": "엑셀 분석 도구",
                             "model": "opus", "thinkingOptionId": "high"}
    for banned in ("toolPolicy", "mcpServers", "systemPrompt", "modeId", "providerOptions"):
        assert banned not in req["config"] and banned not in req
    assert daemon.agents[out["session"]]["workspaceId"] == req["workspaceId"]
    assert daemon.delivered == [{"agentId": out["session"], "text": req["initialPrompt"], "messageId": "msg-1"}]


def test_native_without_model_or_reasoning(conn, daemon):
    _native(conn, model=None, reasoning=None)
    cfg = _creates(daemon)[0]["config"]
    assert "model" not in cfg and "thinkingOptionId" not in cfg
    assert "set_agent_model_request" not in daemon.types()


def test_native_same_request_twice_one_session_one_prompt(conn, daemon):
    a = _native(conn)
    b = _native(conn)
    assert a["session"] == b["session"] and a["created"] is True and b["created"] is False
    assert len(daemon.agents) == 1 and len(daemon.delivered) == 1
    assert len(_creates(daemon)) == 1
    assert len(set(daemon.workspaces.values())) == 1


def test_native_same_folder_same_workspace(conn, daemon):
    _native(conn, rid="a")
    _native(conn, rid="b", message_id="msg-2")
    creates = _creates(daemon)
    assert len(creates) == 2 and creates[0]["workspaceId"] == creates[1]["workspaceId"]


def test_native_key_namespace_differs_from_isolated(conn, daemon):
    _native(conn, rid="req-x")
    assert "req-x" not in daemon.creations and native_key("req-x") in daemon.creations
    assert len(native_key("r" * 512)) <= 512


def test_native_lost_response_then_retry(conn, daemon):
    daemon.drop_response["agent.create.request"] = 1
    with pytest.raises(PaseoUnavailable):
        _native(conn)
    again = _native(conn)
    assert again == {"session": next(iter(daemon.agents)), "created": False}
    assert len(_creates(daemon)) == 1 and len(daemon.delivered) == 1


@pytest.mark.parametrize("snap,code", [
    ({"phase": "failed", "agentId": "3b7f6e2e-0000-4000-8000-000000000001", "outcomeUnknown": True,
      "error": "agent_request_outcome_unknown"}, "outcome_unknown"),
    ({"phase": "accepted", "agentId": None, "error": None}, "pending"),
])
def test_native_lookup_blocks_recreate(conn, daemon, snap, code):
    key = native_key("req-n1")
    daemon.creations[key] = {"fingerprint": "x", "snapshot": dict(snap, kind="agent", idempotencyKey=key,
                                                                  revision=1, workspaceId=None)}
    with pytest.raises(PaseoUnavailable) as exc:
        _native(conn)
    assert exc.value.code == code
    assert "agent.create.request" not in daemon.types()


def test_native_completed_but_gone(conn, daemon):
    out = _native(conn)
    del daemon.agents[out["session"]]
    with pytest.raises(PaseoUnavailable) as exc:
        _native(conn)
    assert exc.value.code == "not_found"


def test_native_key_conflict(conn, daemon):
    _native(conn)
    daemon.creations[native_key("req-n1")]["snapshot"]["phase"] = "failed"
    with pytest.raises(PaseoUnavailable) as exc:
        _native(conn, prompt="다른 첫 요청")
    assert exc.value.code == "conflict"


@pytest.mark.parametrize("kw", [dict(cwd="relative"), dict(title=" "), dict(prompt=""), dict(message_id=""),
                                dict(model=""), dict(reasoning="")])
def test_native_validates_before_connecting(conn, daemon, kw):
    with pytest.raises(ValueError):
        _native(conn, **kw)
    assert daemon.requests == []


# ---- 흐름 상태 ----
def test_flow_state_plugin_missing(conn, daemon):
    aid = daemon.add_agent()
    assert conn.flow_state(aid) == {"plugin": "missing", "workflow": None}
    assert "plugin.rpc.invoke.request" not in daemon.types()
    daemon.plugins = [dict(RUNNING[0], enabled=False)]
    assert conn.flow_state(aid) == {"plugin": "missing", "workflow": None}
    daemon.plugins = [dict(RUNNING[0], status="failed")]
    assert conn.flow_state(aid) == {"plugin": "missing", "workflow": None}


def test_flow_state_running(conn, daemon):
    aid = daemon.add_agent()
    daemon.plugins = RUNNING
    mine = {"id": "wf1", "planAgentId": aid, "mode": "undecided", "cwd": "/work/tool", "updatedAt": "2"}
    old = {"id": "wf0", "planAgentId": aid, "retired": True, "updatedAt": "9"}
    daemon.plugin_outputs["workflow.status"] = {"settings": {}, "workflows": [
        {"id": "wfx", "planAgentId": "other"}, mine, old]}
    assert conn.flow_state(aid) == {"plugin": "running", "workflow": mine}
    inv = [r for r in daemon.requests if r["type"] == "plugin.rpc.invoke.request"][-1]
    assert inv["pluginId"] == "role-workflow" and inv["method"] == "workflow.status" and inv["input"] == {}
    daemon.plugin_outputs["workflow.status"] = {"workflows": [{"id": "wfx", "planAgentId": "other"}]}
    assert conn.flow_state(aid) == {"plugin": "running", "workflow": None}
    # 이전 workflow()도 live 모양(planAgentId)을 찾는다.
    daemon.plugin_outputs["workflow.status"] = {"workflows": [mine]}
    assert conn.workflow(aid) == mine


def test_flow_state_rpc_errors(conn, daemon):
    aid = daemon.add_agent()
    daemon.plugins = RUNNING
    daemon.plugin_errors["workflow.status"] = "Request failed: Plugin is not available: role-workflow"
    assert conn.flow_state(aid) == {"plugin": "missing", "workflow": None}
    daemon.plugin_errors["workflow.status"] = "Request failed: boom at /srv/example-work/x"
    with pytest.raises(PaseoUnavailable) as exc:
        conn.flow_state(aid)
    assert exc.value.code == "rejected" and "example-work" not in str(exc.value)


# ---- 흐름 호출 ----
def test_flow_invoke_returns_output(conn, daemon):
    daemon.plugins = RUNNING
    daemon.plugin_outputs["workflow.begin-development"] = lambda inp: {"ok": True, "detail": "현재 대화에서 단독개발을 시작했습니다."}
    payload = {"id": "wf1", "choice": {"version": 12, "method": "solo", "build": None, "model": None,
                                       "review": None, "placement": "wait", "scope": "x", "requestId": "r1"}}
    out = conn.flow_invoke("workflow.begin-development", payload)
    assert out == {"ok": True, "detail": "현재 대화에서 단독개발을 시작했습니다."}
    inv = [r for r in daemon.requests if r["type"] == "plugin.rpc.invoke.request"][-1]
    assert inv["pluginId"] == "role-workflow" and inv["method"] == "workflow.begin-development"
    assert inv["input"] == payload


@pytest.mark.parametrize("method", ["workflow.nope", "workflow.set-settings", "", "workflow.status ",
                                    "workflow.push-execute-anyway"])
def test_flow_invoke_allowlist(conn, daemon, method):
    with pytest.raises(ValueError):
        conn.flow_invoke(method, {})
    assert daemon.requests == [] and daemon.hellos == []


def test_flow_methods_allowlist_exact():
    assert FLOW_METHODS == {
        "workflow.select-mode", "workflow.begin-development", "workflow.select-placement",
        "workflow.select-executor", "workflow.select-plan-review", "workflow.follow-up-action", "workflow.control",
        "workflow.cancel-implementation-reservation", "workflow.models", "workflow.review-options",
        "workflow.status", "workflow.push-prepare", "workflow.push-execute", "workflow.push-recheck"}


def test_flow_invoke_rejected_messages(conn, daemon):
    daemon.plugins = RUNNING
    daemon.plugin_errors["workflow.review-options"] = (
        'Request failed: [\n  {\n    "expected": "string",\n    "code": "invalid_type",\n    "path": [\n'
        '      "id"\n    ],\n    "message": "Invalid input: expected string, received undefined"\n  }\n]')
    with pytest.raises(PaseoUnavailable) as exc:
        conn.flow_invoke("workflow.review-options", {})
    assert exc.value.code == "rejected" and str(exc.value) == "입력이 올바르지 않아요: id"
    daemon.plugin_errors["workflow.control"] = "Request failed: 흐름이 멈춰 있습니다"
    with pytest.raises(PaseoUnavailable) as exc:
        conn.flow_invoke("workflow.control", {})
    assert str(exc.value) == "흐름이 멈춰 있습니다"
    daemon.plugin_errors["workflow.control"] = "Request failed: ENOENT /srv/example-work/x"
    with pytest.raises(PaseoUnavailable) as exc:
        conn.flow_invoke("workflow.control", {})
    assert "example-work" not in str(exc.value) and "/srv" not in str(exc.value)


def test_flow_invoke_plugin_missing(conn, daemon):
    with pytest.raises(PaseoUnavailable) as exc:
        conn.flow_invoke("workflow.status", {})
    assert exc.value.code == "rejected"


def test_safe_rpc_message():
    assert safe_rpc_message(None) == "개발 흐름 플러그인이 요청을 거절했어요."
    assert safe_rpc_message("Request failed: " + "x" * 300) == "개발 흐름 플러그인이 요청을 거절했어요."
    assert safe_rpc_message('Request failed: [{"path": ["choice", "version"]}, {"path": ["choice", "method"]}]') \
        == "입력이 올바르지 않아요: choice.version, choice.method"
    assert safe_rpc_message("C:\\x") == "개발 흐름 플러그인이 요청을 거절했어요."


# ---- 타임라인 ----
def _entry(seq, item, ts):
    return {"provider": "claude", "item": item, "timestamp": ts, "seqStart": seq, "seqEnd": seq,
            "sourceSeqRanges": [], "collapsed": []}


def test_timeline_text_and_plugin_items(conn, daemon):
    aid = daemon.add_agent()
    long_text = "가" * (TEXT_CHARS + 50)
    card = {"type": "plugin", "id": "role-workflow-mode-picker:wf1", "kind": "mode-picker", "version": 1,
            "data": {"workflowId": "wf1"}, "pluginId": "role-workflow"}
    daemon.timelines[aid] = [
        _entry(1, {"type": "user_message", "text": "시작", "messageId": "m1"}, "2026-12-15T00:00:01Z"),
        _entry(2, {"type": "assistant_message", "text": long_text}, "2026-12-15T00:00:02Z"),
        _entry(3, {"type": "tool_call", "callId": "c1", "name": "Read", "status": "completed"},
               "2026-12-15T00:00:03Z"),
        _entry(4, card, "2026-12-15T00:00:04Z"),
    ]
    items = conn.timeline(aid)
    assert items[0]["text"] == "시작" and items[0]["plugin_id"] is None
    assert len(items[1]["text"]) == TEXT_CHARS and len(items[1]["summary"]) == 200
    assert items[2]["text"] is None and items[2]["data"] is None
    assert items[3] == {"seq": 4, "kind": "plugin", "actor": "parent", "summary": "mode-picker", "call_id": None,
                        "status": None, "text": None, "plugin_id": "role-workflow", "plugin_kind": "mode-picker",
                        "plugin_item_id": "role-workflow-mode-picker:wf1", "data": {"workflowId": "wf1"},
                        "at": "2026-12-15T00:00:04Z", "origin": None}
    assert [i["at"] for i in items[:3]] == ["2026-12-15T00:00:01Z", "2026-12-15T00:00:02Z", "2026-12-15T00:00:03Z"]
    assert [i["origin"] for i in items] == ["paseo", None, None, None]
    assert "m1" not in json.dumps(items)                                # 메시지 id 자체는 싣지 않는다


def test_timeline_origin_from_message_ids(conn, daemon):
    """0.21.1 실측: user_message 기록은 {type, text, clientMessageId, messageId}뿐이다. id 접두·머리말로 판별한다."""
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        _entry(1, {"type": "user_message", "text": "요청서", "clientMessageId": "hejo-abc", "messageId": "hejo-abc"},
               "2026-12-15T00:00:01Z"),
        _entry(2, {"type": "user_message", "text": "작업 ID: wf1\n이번 지시:\n계획하세요",
                   "messageId": "3f1b2c4d-0000-4000-8000-000000000001"}, "2026-12-15T00:00:02Z"),
        _entry(3, {"type": "user_message", "text": "시트 이름도 보여 줘",
                   "clientMessageId": "3f1b2c4d-0000-4000-8000-000000000002"}, "2026-12-15T00:00:03Z"),
        _entry(4, {"type": "user_message", "text": "/compact", "messageId": "role-workflow-compact:x"},
               "2026-12-15T00:00:04Z"),
    ]
    assert [i["origin"] for i in conn.timeline(aid)] == ["hejo", "workflow", "paseo", "workflow"]


@pytest.mark.parametrize("item, actor, expected", [
    ({"type": "user_message", "text": "x", "messageId": "hejo-1"}, "user", "hejo"),
    ({"type": "user_message", "text": "요청서", "messageId": "hejo-lead-1"}, "user", "lead"),
    ({"type": "user_message", "text": "작업 ID: wf", "clientMessageId": "hejo-lead-1"}, "user", "lead"),
    ({"type": "user_message", "text": "작업 ID: wf", "clientMessageId": "hejo-1"}, "user", "hejo"),
    ({"type": "user_message", "text": "x", "messageId": "role-workflow-mode:wf"}, "user", "workflow"),
    ({"type": "user_message", "text": "단독개발을 시작합니다. 진행 방식: 단독개발.\n…", "messageId": "u"}, "user",
     "workflow"),
    ({"type": "user_message", "text": "진행 방식: 병렬개발. 지금은 계획만", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "진행 방식: 교차개발 · 단일모델구현.", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "[병렬개발 · 시작 지시] 이 대화가", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "단순 개발을 시작합니다. 현재 대화에서", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "역할: 계획", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "[다시 보냄] 이전 지시(전달 ID: d1)가", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "중단된 지점부터 이어서 진행하세요. 이미 끝낸", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "조정 지시\n전달 ID: d1", "messageId": "u"}, "user", "workflow"),
    ({"type": "user_message", "text": "하위 지시", "messageId": "u"}, "child", "workflow"),
    ({"type": "user_message", "text": "하위 지시", "messageId": "hejo-9"}, "child", "hejo"),
    ({"type": "user_message", "text": "이거 고쳐 줘 작업 ID: 없음", "messageId": "u"}, "user", "paseo"),
    ({"type": "user_message", "text": "그냥 글"}, "user", "paseo"),
    ({"type": "user_message", "text": None, "messageId": 3}, "user", "paseo"),
    ({"type": "assistant_message", "text": "작업 ID: wf", "messageId": "hejo-1"}, "parent", None),
    ({"type": "tool_call"}, "parent", None),
    ("not a dict", "user", None),
])
def test_message_origin_pure(item, actor, expected):
    from hejo_app.studio.paseo.connector import message_origin
    assert message_origin(item, actor) == expected


def test_display_item_unchanged():
    from hejo_app.studio.paseo.connector import display_item
    assert display_item({"type": "assistant_message", "text": "안녕"}, 1, "parent") == {
        "seq": 1, "kind": "assistant_message", "actor": "parent", "summary": "안녕", "call_id": None, "status": None}


# ---- 질문·권한 ----
QUESTION = {
    "id": "permission-q1", "provider": "claude", "name": "AskUserQuestion", "kind": "question",
    "description": "첫 시트 / 모든 시트", "title": "어느 시트를 분석할까요?",
    "input": {"questions": [{"question": "어느 시트를 분석할까요?", "header": "시트",
                             "options": [{"label": "첫 시트", "description": "맨 앞"}, {"label": "모든 시트"}],
                             "multiSelect": False, "allowOther": True}]},
    "metadata": {"toolUseId": "toolu_1"},
}
TOOL = {"id": "permission-t1", "provider": "claude", "name": "Bash", "kind": "tool", "title": "Run git push",
        "input": {"command": "git push"}}
PLAN = {"id": "permission-p1", "provider": "claude", "name": "ExitPlanMode", "kind": "plan",
        "input": {"plan": "계획"}}
CUSTOM = {"id": "permission-c1", "provider": "claude", "name": "x", "kind": "other", "title": "선택",
          "actions": [{"id": "yes-always", "label": "항상 허용", "behavior": "allow", "variant": "primary"},
                      {"id": "nope", "label": "아니요", "behavior": "deny"}]}


def test_pending_questions_mapping(conn, daemon):
    aid = daemon.add_agent()
    for p in (QUESTION, TOOL, PLAN, CUSTOM, {"kind": "tool"}):
        daemon.add_permission(aid, dict(p))
    out = conn.pending_questions(aid)
    assert out == [
        {"id": "permission-q1", "kind": "question", "title": "어느 시트를 분석할까요?",
         "questions": [{"question": "어느 시트를 분석할까요?", "header": "시트", "multi_select": False,
                        "options": [{"label": "첫 시트", "description": "맨 앞"},
                                    {"label": "모든 시트", "description": None}]}],
         "actions": [{"id": "dismiss", "label": "닫기", "behavior": "deny"}], "tool_use_id": "toolu_1"},
        {"id": "permission-t1", "kind": "tool", "title": "Run git push", "questions": [],
         "actions": [{"id": "reject", "label": "거절", "behavior": "deny"},
                     {"id": "accept", "label": "허용", "behavior": "allow"}]},
        {"id": "permission-p1", "kind": "plan", "title": "ExitPlanMode", "questions": [],
         "actions": [{"id": "reject", "label": "거절", "behavior": "deny"},
                     {"id": "accept", "label": "구현", "behavior": "allow"}]},
        {"id": "permission-c1", "kind": "other", "title": "선택", "questions": [],
         "actions": [{"id": "yes-always", "label": "항상 허용", "behavior": "allow"},
                     {"id": "nope", "label": "아니요", "behavior": "deny"}]},
    ]


def test_pending_questions_missing_session(conn, daemon):
    import uuid
    assert conn.pending_questions(str(uuid.uuid4())) == []


def test_answer_question_wire_shape(conn, daemon):
    aid = daemon.add_agent()
    daemon.add_permission(aid, dict(QUESTION))
    conn.answer_question(aid, "permission-q1", answers={"어느 시트를 분석할까요?": "첫 시트"})
    assert daemon.permission_responses == [{"agentId": aid, "requestId": "permission-q1", "response": {
        "behavior": "allow",
        "updatedInput": {"questions": QUESTION["input"]["questions"],
                         "answers": {"시트": "첫 시트", "어느 시트를 분석할까요?": "첫 시트"}}}}]
    wire = [r for r in daemon.requests if r["type"] == "agent_permission_response"][0]
    assert wire["requestId"] == "permission-q1" and wire["agentId"] == aid
    assert conn.pending_questions(aid) == []
    # 이미 답한 요청
    with pytest.raises(PaseoUnavailable) as exc:
        conn.answer_question(aid, "permission-q1", answers={"어느 시트를 분석할까요?": "첫 시트"})
    assert exc.value.code == "not_found"


@pytest.mark.parametrize("perm,action,response", [
    (QUESTION, "dismiss", {"behavior": "deny", "message": "Dismissed by user"}),
    (TOOL, "accept", {"behavior": "allow", "selectedActionId": "accept"}),
    (TOOL, "reject", {"behavior": "deny", "selectedActionId": "reject", "message": "Denied by user"}),
    (CUSTOM, "yes-always", {"behavior": "allow", "selectedActionId": "yes-always"}),
])
def test_answer_question_actions(conn, daemon, perm, action, response):
    aid = daemon.add_agent()
    daemon.add_permission(aid, dict(perm))
    conn.answer_question(aid, perm["id"], action_id=action)
    assert daemon.permission_responses[-1]["response"] == response


@pytest.mark.parametrize("kw", [
    dict(), dict(answers={"어느 시트를 분석할까요?": "첫 시트"}, action_id="dismiss"),
])
def test_answer_question_exactly_one(conn, daemon, kw):
    aid = daemon.add_agent()
    with pytest.raises(ValueError):
        conn.answer_question(aid, "permission-q1", **kw)
    assert daemon.requests == []


@pytest.mark.parametrize("perm,kw", [
    (QUESTION, dict(answers={"다른 질문": "첫 시트"})),
    (QUESTION, dict(answers={})),
    (QUESTION, dict(answers={"어느 시트를 분석할까요?": ""})),
    (QUESTION, dict(answers={"어느 시트를 분석할까요?": 3})),
    (QUESTION, dict(action_id="accept")),
    (TOOL, dict(answers={"x": "y"})),
    (TOOL, dict(action_id="dismiss")),
])
def test_answer_question_invalid(conn, daemon, perm, kw):
    aid = daemon.add_agent()
    daemon.add_permission(aid, dict(perm))
    with pytest.raises(ValueError):
        conn.answer_question(aid, perm["id"], **kw)
    assert daemon.permission_responses == []


def test_answer_question_unknown_id(conn, daemon):
    aid = daemon.add_agent()
    daemon.add_permission(aid, dict(TOOL))
    with pytest.raises(PaseoUnavailable) as exc:
        conn.answer_question(aid, "permission-nope", action_id="accept")
    assert exc.value.code == "not_found"
    assert "agent_permission_response" not in daemon.types()


def test_answer_question_resolved_elsewhere_between_lookup_and_send(conn, daemon, monkeypatch):
    aid = daemon.add_agent()
    daemon.add_permission(aid, dict(TOOL))
    orig = daemon._h_agent_permission_response

    def race(m):
        daemon.agents[aid]["pendingPermissions"].clear()
        return orig(m)
    monkeypatch.setattr(daemon, "_h_agent_permission_response", race)
    with pytest.raises(PaseoUnavailable) as exc:
        conn.answer_question(aid, "permission-t1", action_id="accept")
    assert exc.value.code == "not_found"


def test_answer_question_without_resolved_event(home, daemon):
    aid = daemon.add_agent()
    daemon.add_permission(aid, dict(TOOL))
    daemon.silent_permission_resolved = True
    PaseoConnector(home, daemon.endpoint, timeout=0.5).answer_question(aid, "permission-t1", action_id="accept")
    assert daemon.permission_responses[-1]["response"]["behavior"] == "allow"
