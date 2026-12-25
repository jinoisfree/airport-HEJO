"""Paseo 연결부 D 시험. 임시 PASEO_HOME과 임의 루프백 포트의 가짜 데몬만 쓴다."""

from __future__ import annotations

import json
import logging
import secrets
import time

import pytest

from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable, SESSION_POLICY, policy_hash
from hejo_app.studio.paseo.connector import usage_of
from paseo_fake_daemon import FakeDaemon

GUEST = {"command": "/usr/bin/true", "args": ["--relay"], "env": {"JOB": "j1"}}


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


def _ensure(c, rid="req-1", **kw):
    args = dict(cwd="/work", title="개발 작업", model="opus", reasoning="high", guest_tool=GUEST)
    args.update(kw)
    return c.ensure_session(rid, **args)


# ---- 연결·인증 ----
def test_hello_with_temp_credential(conn, daemon, token):
    assert conn.catalog()
    hello = daemon.hellos[-1]
    assert hello["auth"] == {"kind": "localCredential", "matched": True}
    assert hello["protocolVersion"] == 1 and hello["clientType"] == "cli" and hello["clientId"]
    caps = hello["capabilities"]
    assert "frame_codecs" not in caps and "binary_chunking_v1" not in caps
    assert caps["provider_subagents"] is True
    assert daemon.unmasked_frames == 0


def test_wrong_token_rejected_without_leak(home, daemon, token, caplog):
    wrong = "wrong-" + secrets.token_hex(16)
    (home / "local-credential").write_text(wrong)
    c = PaseoConnector(home, daemon.endpoint, timeout=3.0)
    with caplog.at_level(logging.DEBUG):
        with pytest.raises(PaseoUnavailable) as exc:
            c.catalog()
    assert exc.value.code == "auth"
    text = f"{exc.value!s} {exc.value!r} {exc.value.__cause__!r} {exc.value.__context__!r} {caplog.text}"
    assert wrong not in text and token not in text
    assert daemon.hellos[-1]["auth"]["matched"] is False
    assert not daemon.requests


def test_daemon_without_credential_auth_refused(home, token):
    d = FakeDaemon(token, local_credential_auth=False)
    try:
        with pytest.raises(PaseoUnavailable) as exc:
            PaseoConnector(home, d.endpoint, timeout=3.0).catalog()
        assert exc.value.code == "auth"
    finally:
        d.stop()


def test_missing_features_refused(home, token):
    d = FakeDaemon(token, features={"toolPolicyEvaluation": False})
    try:
        with pytest.raises(PaseoUnavailable) as exc:
            PaseoConnector(home, d.endpoint, timeout=3.0).ensure_session(
                "r", cwd="/w", title="t", model=None, reasoning=None, guest_tool=GUEST)
        assert exc.value.code == "unsupported"
        assert not any(r["type"] == "agent.create.request" for r in d.requests)
    finally:
        d.stop()


def test_missing_credential(tmp_path, daemon):
    empty = tmp_path / "empty"
    empty.mkdir()
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(empty, daemon.endpoint, timeout=3.0).catalog()
    assert exc.value.code == "auth"


@pytest.mark.parametrize("endpoint", ["203.0.113.5:6767", "example.com:6767", "0.0.0.0:6767", "wss://127.0.0.1:1"])
def test_non_loopback_endpoint_refused(home, endpoint):
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(home, endpoint)
    assert exc.value.code == "endpoint"


def test_env_endpoint(home, daemon, monkeypatch):
    monkeypatch.setenv("PASEO_LISTEN", daemon.endpoint)
    assert PaseoConnector(home).catalog()
    monkeypatch.setenv("PASEO_LISTEN", "203.0.113.5:6767")
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(home).catalog()
    assert exc.value.code == "endpoint"


def test_no_endpoint_no_default(home, monkeypatch):
    monkeypatch.delenv("PASEO_LISTEN", raising=False)
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(home).catalog()
    assert exc.value.code == "not_configured"


def test_unreachable(home):
    import socket
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(home, f"127.0.0.1:{port}", timeout=1.0).catalog()
    assert exc.value.phase == "connect"          # 요청을 하나도 보내지 않았다(발주 재시도 판단)


def test_late_response_times_out(home, daemon):
    aid = daemon.add_agent()
    daemon.delay["fetch_agent_request"] = 1.5
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(home, daemon.endpoint, timeout=0.5).snapshot(aid)
    assert exc.value.code == "timeout"
    assert exc.value.phase is None               # 요청을 보낸 뒤의 시간 초과는 결과 불명(연결 단계가 아님)


def test_ping_and_fragmented_responses(conn, daemon):
    daemon.ping_first = True
    daemon.fragment = True
    assert [m["id"] for m in conn.catalog()] == ["opus", "sonnet"]
    # pong은 가짜 데몬 스레드가 따로 센다. 응답을 받은 뒤 그 스레드가 pong을 읽을 때까지 잠깐 기다린다.
    deadline = time.monotonic() + 2.0
    while daemon.pongs < 1 and time.monotonic() < deadline:
        time.sleep(0.01)
    assert daemon.pongs >= 1


def test_oversize_frame_is_unavailable(home, daemon):
    from hejo_app.studio.paseo import connector as mod
    from hejo_app.studio.paseo import ws as wsmod
    daemon.oversize_next = 2048
    orig = wsmod.WebSocket.connect.__func__

    def small(cls, endpoint, **kw):
        kw["max_message"] = 1024
        return orig(cls, endpoint, **kw)
    mod.WebSocket.connect = classmethod(small)
    try:
        with pytest.raises(PaseoUnavailable):
            PaseoConnector(home, daemon.endpoint, timeout=3.0).catalog()
    finally:
        mod.WebSocket.connect = classmethod(orig)


# ---- 목록 ----
def test_catalog_ignores_malformed_options(conn, daemon):
    daemon.models = [{"id": "a", "thinkingOptions": True},
                     {"id": "b", "contextWindowMaxTokens": float("inf")}]
    assert [(m["id"], m["reasoning"], m["context_max"]) for m in conn.catalog()] == [
        ("a", [], None), ("b", [], None)]
    daemon.models = 42
    assert conn.catalog() == []


def test_catalog_shape(conn):
    assert conn.catalog() == [
        {"id": "opus", "label": "Opus", "reasoning": [{"id": "low", "label": "Low"}, {"id": "high", "label": "High"}],
         "default_reasoning": "low", "context_max": 200000},
        {"id": "sonnet", "label": "Sonnet", "reasoning": [], "default_reasoning": None, "context_max": None},
    ]


# ---- 세션 생성 ----
def test_policy_hash_and_shape():
    # PRE01 판정 기록(pre01-records.json)의 policy_hash와 같아야 한다.
    assert policy_hash() == "f9c39038dc67cb0c9d4bdd334dc7f6f1a8b89922babfb198f6c5beedc6e8fa45"
    assert SESSION_POLICY["initialPrompt"] is False
    assert SESSION_POLICY["mcpServers"] == ["guest"]
    assert SESSION_POLICY["toolPolicy"]["unmatched"] == "deny"
    assert SESSION_POLICY["toolPolicy"]["preapproved"] == [{"kind": "mcp", "server": "guest", "tool": "guest"}]
    assert "mcp__paseo" in SESSION_POLICY["providerOptions"]["disallowedTools"]
    assert SESSION_POLICY["providerOptions"]["extraArgs"]["tools"] == "Agent,SendMessage"


def test_ensure_session_request(conn, daemon):
    out = _ensure(conn)
    assert out["created"] is True
    creates = [r for r in daemon.requests if r["type"] == "agent.create.request"]
    assert len(creates) == 1
    req = creates[0]
    assert req["idempotencyKey"] == "req-1"
    for banned in ("initialPrompt", "images", "attachments", "clientMessageId", "systemPrompt"):
        assert banned not in req and banned not in req["config"]
    cfg = req["config"]
    assert cfg["provider"] == "claude" and cfg["modeId"] == "default" and cfg["cwd"] == "/work"
    assert cfg["title"] == "개발 작업" and cfg["model"] == "opus" and cfg["thinkingOptionId"] == "high"
    assert cfg["providerOptions"] == SESSION_POLICY["providerOptions"]
    assert cfg["toolPolicy"] == SESSION_POLICY["toolPolicy"]
    assert cfg["mcpServers"] == {"guest": {"type": "stdio", "command": "/usr/bin/true", "args": ["--relay"],
                                           "env": {"JOB": "j1"}}}
    # 생성 전에 같은 키의 기록부터 조회한다.
    assert daemon.types().index("creation.subscribe.request") < daemon.types().index("agent.create.request")


def test_same_request_twice(conn, daemon):
    a = _ensure(conn)
    b = _ensure(conn)
    assert a["session"] == b["session"] and a["created"] is True and b["created"] is False
    assert len(daemon.agents) == 1
    assert sum(1 for t in daemon.types() if t == "agent.create.request") == 1


def test_lost_create_response_then_retry(conn, daemon):
    daemon.drop_response["agent.create.request"] = 1
    with pytest.raises(PaseoUnavailable):
        _ensure(conn)
    assert len(daemon.agents) == 1  # 데몬은 만들었지만 응답이 사라졌다
    again = _ensure(conn)
    assert again == {"session": next(iter(daemon.agents)), "created": False}
    assert len(daemon.agents) == 1
    assert sum(1 for t in daemon.types() if t == "agent.create.request") == 1


def test_unknown_outcome_not_recreated(conn, daemon):
    daemon.creations["req-u"] = {"fingerprint": "x", "snapshot": {
        "kind": "agent", "idempotencyKey": "req-u", "revision": 1, "phase": "failed", "workspaceId": None,
        "agentId": "3b7f6e2e-0000-4000-8000-000000000001", "error": "agent_request_outcome_unknown",
        "outcomeUnknown": True}}
    with pytest.raises(PaseoUnavailable) as exc:
        _ensure(conn, rid="req-u")
    assert exc.value.code == "outcome_unknown"
    assert "agent.create.request" not in daemon.types()


def test_in_progress_not_recreated(conn, daemon):
    daemon.creations["req-p"] = {"fingerprint": "x", "snapshot": {
        "kind": "agent", "idempotencyKey": "req-p", "revision": 1, "phase": "accepted", "workspaceId": None,
        "agentId": None, "error": None}}
    with pytest.raises(PaseoUnavailable) as exc:
        _ensure(conn, rid="req-p")
    assert exc.value.code == "pending"
    assert "agent.create.request" not in daemon.types()


def test_key_conflict(conn, daemon):
    _ensure(conn)
    daemon.creations["req-1"]["snapshot"]["phase"] = "failed"  # 조회를 지나 생성으로 가게 한다
    with pytest.raises(PaseoUnavailable) as exc:
        _ensure(conn, title="다른 제목")
    assert exc.value.code == "conflict"
    assert len(daemon.agents) == 1


@pytest.mark.parametrize("bad", [
    {"command": "/x", "args": []},
    {"command": "x", "args": [], "env": {}},
    {"command": "/x", "args": [1], "env": {}},
    {"command": "/x", "args": [], "env": {}, "type": "http"},
])
def test_guest_tool_validated(conn, daemon, bad):
    with pytest.raises(ValueError):
        _ensure(conn, guest_tool=bad)
    assert not daemon.requests


# ---- 메시지 ----
def test_send_carries_message_id_and_dedups(conn, daemon):
    s = _ensure(conn)["session"]
    conn.send(s, "작업 시작", message_id="m-1")
    conn.send(s, "작업 시작", message_id="m-1")
    sends = [r for r in daemon.requests if r["type"] == "send_agent_message_request"]
    assert len(sends) == 2 and all(r["messageId"] == "m-1" and r["activeTurnBehavior"] == "queue" for r in sends)
    assert daemon.delivered == [{"agentId": s, "text": "작업 시작", "messageId": "m-1"}]
    with pytest.raises(PaseoUnavailable) as exc:
        conn.send(s, "다른 내용", message_id="m-1")
    assert exc.value.code == "conflict"


def test_send_applies_model_and_reasoning(conn, daemon):
    s = _ensure(conn, model="opus", reasoning="low")["session"]
    conn.send(s, "hi", message_id="m-2", model="sonnet", reasoning="high")
    t = daemon.types()
    assert t.index("set_agent_model_request") < t.index("send_agent_message_request")
    assert "set_agent_thinking_request" in t
    conn.send(s, "hi again", message_id="m-3", model="sonnet", reasoning="high")
    assert daemon.types().count("set_agent_model_request") == 1


def test_session_id_must_be_full(conn, daemon):
    with pytest.raises(ValueError):
        conn.send("abc", "x", message_id="m")
    with pytest.raises(ValueError):
        conn.snapshot("개발 작업")
    assert not daemon.requests


def test_interrupt_only_running(conn, daemon):
    idle = daemon.add_agent(status="idle")
    conn.interrupt(idle)
    assert "cancel_agent_request" not in daemon.types()
    running = daemon.add_agent(status="running")
    conn.interrupt(running)
    assert daemon.types().count("cancel_agent_request") == 1


# ---- 상태·사용률 ----
@pytest.mark.parametrize("last_usage,expected", [
    ({"contextWindowUsedTokens": 25, "contextWindowMaxTokens": 100}, {"used": 25, "max": 100}),
    ({"contextWindowUsedTokens": 0, "contextWindowMaxTokens": 100}, {"used": 0, "max": 100}),
    ({"contextWindowUsedTokens": 100, "contextWindowMaxTokens": 100}, {"used": 100, "max": 100}),
    (None, None),
    ({}, None),
    ({"contextWindowUsedTokens": 25}, None),
    ({"contextWindowMaxTokens": 100}, None),
    ({"contextWindowUsedTokens": 0, "contextWindowMaxTokens": 0}, None),
    ({"contextWindowUsedTokens": 101, "contextWindowMaxTokens": 100}, None),
    ({"contextWindowUsedTokens": -1, "contextWindowMaxTokens": 100}, None),
    ({"contextWindowUsedTokens": True, "contextWindowMaxTokens": 100}, None),
    ({"contextWindowUsedTokens": "25", "contextWindowMaxTokens": 100}, None),
])
def test_snapshot_usage(conn, daemon, last_usage, expected):
    aid = daemon.add_agent(last_usage=last_usage)
    snap = conn.snapshot(aid)
    assert snap["usage"] == expected
    assert snap["exists"] is True and snap["status"] == "idle" and snap["model"] == "opus"


def test_usage_of_nan():
    assert usage_of({"contextWindowUsedTokens": float("nan"), "contextWindowMaxTokens": 100}) is None


def test_snapshot_missing(conn):
    snap = conn.snapshot("3b7f6e2e-0000-4000-8000-00000000abcd")
    assert snap == {"exists": False, "status": "missing", "model": None, "reasoning": None, "usage": None,
                    "compacting": False, "archived": None}


def _entry(seq, item, ts="2026-12-15T00:00:00Z"):
    return {"provider": "claude", "item": item, "timestamp": ts, "seqStart": seq, "seqEnd": seq,
            "sourceSeqRanges": [], "collapsed": []}


def test_snapshot_compacting(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [_entry(1, {"type": "compaction", "status": "completed", "trigger": "auto"}),
                             _entry(2, {"type": "compaction", "status": "loading"})]
    assert conn.snapshot(aid)["compacting"] is True
    daemon.timelines[aid].append(_entry(3, {"type": "compaction", "status": "completed", "trigger": "manual"}))
    assert conn.snapshot(aid)["compacting"] is False


# ---- 압축 ----
def test_compact_refused_when_running(conn, daemon):
    aid = daemon.add_agent(status="running")
    with pytest.raises(PaseoUnavailable) as exc:
        conn.compact(aid, message_id="c-1")
    assert exc.value.code == "busy"
    assert "send_agent_message_request" not in daemon.types()


def test_compact_refused_while_compacting(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [_entry(1, {"type": "compaction", "status": "loading"})]
    with pytest.raises(PaseoUnavailable) as exc:
        conn.compact(aid, message_id="c-1")
    assert exc.value.code == "busy"


def test_compact_sent_once_when_idle(conn, daemon):
    aid = daemon.add_agent()
    conn.compact(aid, message_id="c-1")
    conn.compact(aid, message_id="c-1")
    sends = [r for r in daemon.requests if r["type"] == "send_agent_message_request"]
    assert all(r["text"] == "/compact" and r["messageId"] == "c-1" for r in sends)
    assert daemon.delivered == [{"agentId": aid, "text": "/compact", "messageId": "c-1"}]


# ---- 타임라인·호출자 ----
def _seed_timeline(daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        _entry(1, {"type": "user_message", "text": "시작"}, "2026-12-15T00:00:01Z"),
        _entry(2, {"type": "reasoning", "text": "r" * 500}, "2026-12-15T00:00:02Z"),
        _entry(3, {"type": "tool_call", "callId": "toolu_parent", "name": "mcp__guest__guest", "status": "completed",
                   "error": None, "detail": {"type": "unknown", "input": None, "output": None}},
               "2026-12-15T00:00:03Z"),
        _entry(6, {"type": "assistant_message", "text": "끝"}, "2026-12-15T00:00:09Z"),
    ]
    sub = "sub-1"
    daemon.subagents[aid] = [{"id": sub, "parentAgentId": aid, "provider": "claude", "title": None,
                              "description": None, "status": "completed", "createdAt": "x", "updatedAt": "x"}]
    daemon.sub_rows[(aid, sub)] = [
        {"item": {"type": "user_message", "text": "하위 지시"}, "timestamp": "2026-12-15T00:00:04Z", "seq": 1},
        {"item": {"type": "tool_call", "callId": "toolu_child", "name": "mcp__guest__guest", "status": "failed",
                  "error": "denied", "detail": {"type": "unknown", "input": None, "output": None}},
         "timestamp": "2026-12-15T00:00:05Z", "seq": 2},
        {"item": {"type": "error", "message": "실패"}, "timestamp": "2026-12-15T00:00:06Z", "seq": 3},
    ]
    return aid, sub


def test_timeline_flattening(conn, daemon):
    aid, _ = _seed_timeline(daemon)
    items = conn.timeline(aid)
    assert [(i["kind"], i["actor"]) for i in items] == [
        ("user_message", "user"), ("reasoning", "parent"), ("tool_call", "parent"),
        ("user_message", "child"), ("tool_call", "child"), ("error", "child"), ("assistant_message", "parent"),
    ]
    assert len(items[1]["summary"]) == 200
    assert items[2] == {"seq": 3, "kind": "tool_call", "actor": "parent", "summary": "mcp__guest__guest",
                        "call_id": "toolu_parent", "status": "completed", "text": None, "plugin_id": None,
                        "plugin_kind": None, "plugin_item_id": None, "data": None, "at": items[2]["at"],
                        "origin": None}
    assert isinstance(items[2]["at"], str) and items[2]["at"]           # 기록 시각(timestamp)을 그대로 싣는다
    assert items[4]["call_id"] == "toolu_child" and items[4]["status"] == "failed"
    assert items[3]["at"] == "2026-12-15T00:00:04Z"                     # 하위 에이전트 항목도 시각을 싣는다
    assert set(items[0]) == {"seq", "kind", "actor", "summary", "call_id", "status", "text", "plugin_id",
                             "plugin_kind", "plugin_item_id", "data", "at", "origin"}
    # 상위 기록의 사람 글(id 없음)은 paseo, 하위 에이전트에게 간 지시는 workflow다(사람의 글이 아니다).
    assert [i["origin"] for i in items if i["kind"] == "user_message"] == ["paseo", "workflow"]
    assert len(items[1]["text"]) > 200 and items[1]["summary"] != items[1]["text"]
    assert len(conn.timeline(aid, limit=2)) == 2


def test_caller_of(conn, daemon):
    aid, sub = _seed_timeline(daemon)
    assert conn.caller_of(aid, "toolu_parent") == {"actor": "parent", "subagent": None}
    assert conn.caller_of(aid, "toolu_child") == {"actor": "child", "subagent": sub}
    assert conn.caller_of(aid, "toolu_unknown") is None


# ---- 파일 범위 제안(propose_scope) ----
def _guest_call(call_id, inp, *, name="mcp__guest__guest", status="completed", **extra):
    # 실제 0.21.1 형태: 도구 입력은 detail.input(detail.type == "unknown")에 실린다.
    return dict({"type": "tool_call", "callId": call_id, "name": name, "status": status, "error": None,
                 "detail": {"type": "unknown", "input": inp, "output": None}}, **extra)


def _scope(files, reason="고칠 곳"):
    return {"op": "propose_scope", "files": files, "reason": reason}


def test_scope_proposal_none(conn, daemon):
    aid, _ = _seed_timeline(daemon)
    assert conn.scope_proposal(aid) is None
    assert conn.scope_proposal(daemon.add_agent()) is None


def test_scope_proposal_one(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        _entry(1, {"type": "user_message", "text": "시작"}),
        _entry(2, _guest_call("toolu_p1", _scope(["src/a.py", "docs/b.md"], "a와 b를 고친다"))),
    ]
    assert conn.scope_proposal(aid) == {"files": ["src/a.py", "docs/b.md"], "reason": "a와 b를 고친다",
                                        "tool_use_id": "toolu_p1", "seq": 2}
    # 하위 에이전트 조회는 하지 않는다.
    assert "agent.provider_subagents.list.request" not in daemon.types()
    assert "agent.provider_subagents.timeline.get.request" not in daemon.types()


def test_scope_proposal_latest_wins(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        _entry(5, _guest_call("toolu_new", _scope(["b.py"], "둘째")), "2026-12-15T00:00:05Z"),
        _entry(2, _guest_call("toolu_old", _scope(["a.py"], "첫째")), "2026-12-15T00:00:02Z"),
        _entry(7, _guest_call("toolu_other", {"op": "status"}), "2026-12-15T00:00:07Z"),
    ]
    got = conn.scope_proposal(aid)
    assert got["tool_use_id"] == "toolu_new" and got["files"] == ["b.py"] and got["seq"] == 5


def test_scope_proposal_subagent_ignored(conn, daemon):
    aid, sub = _seed_timeline(daemon)
    daemon.sub_rows[(aid, sub)].append(
        {"item": _guest_call("toolu_child_scope", _scope(["x.py"])), "timestamp": "2026-12-15T00:00:10Z", "seq": 9})
    assert conn.scope_proposal(aid) is None
    daemon.timelines[aid].append(_entry(8, _guest_call("toolu_parent_scope", _scope(["y.py"]))))
    assert conn.scope_proposal(aid)["tool_use_id"] == "toolu_parent_scope"


@pytest.mark.parametrize("name, extra", [
    ("mcp__other__guest", {}),
    ("mcp__guest__other", {}),
    ("Bash", {}),
    ("guest", {}),
    ("guest", {"server": "other"}),
])
def test_scope_proposal_non_guest_ignored(conn, daemon, name, extra):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [_entry(1, _guest_call("toolu_x", _scope(["a.py"]), name=name, **extra))]
    assert conn.scope_proposal(aid) is None


@pytest.mark.parametrize("extra", [{"server": "guest"}, {"serverName": "guest"},
                                   {"metadata": {"serverName": "guest"}}])
def test_scope_proposal_split_name(conn, daemon, extra):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [_entry(1, _guest_call("toolu_s", _scope(["a.py"]), name="guest", **extra))]
    assert conn.scope_proposal(aid)["tool_use_id"] == "toolu_s"


@pytest.mark.parametrize("files", ["a.py", ["a.py", 3], None, {"a": 1}, [["a.py"]]])
def test_scope_proposal_malformed_files(conn, daemon, files):
    aid = daemon.add_agent()
    inp = _scope(files)
    if files is None:
        inp.pop("files")
    daemon.timelines[aid] = [_entry(1, _guest_call("toolu_m", inp))]
    got = conn.scope_proposal(aid)
    assert got == {"files": None, "reason": "고칠 곳", "tool_use_id": "toolu_m", "seq": 1}


def test_scope_proposal_reason_not_string(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [_entry(1, _guest_call("toolu_r", {"op": "propose_scope", "files": []}))]
    assert conn.scope_proposal(aid) == {"files": [], "reason": None, "tool_use_id": "toolu_r", "seq": 1}


def test_scope_proposal_other_ops_ignored(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        _entry(1, _guest_call("toolu_a", _scope(["a.py"]))),
        _entry(2, _guest_call("toolu_b", {"op": "read", "files": ["z.py"]})),
        _entry(3, _guest_call("toolu_c", {"files": ["z.py"]})),
        _entry(4, _guest_call("toolu_d", None)),
    ]
    assert conn.scope_proposal(aid)["tool_use_id"] == "toolu_a"


def test_scope_proposal_json_string_input(conn, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        _entry(1, _guest_call("toolu_j", json.dumps(_scope(["a.py"])))),
        _entry(2, _guest_call("toolu_bad", '{"op": "propose_scope", "files": [')),
    ]
    assert conn.scope_proposal(aid)["tool_use_id"] == "toolu_j"


def test_scope_proposal_input_fallbacks(conn, daemon):
    aid = daemon.add_agent()
    item = {"type": "tool_call", "callId": "toolu_f", "name": "mcp__guest__guest", "status": "completed",
            "error": None, "arguments": json.dumps(_scope(["a.py"]))}
    daemon.timelines[aid] = [_entry(1, item)]
    assert conn.scope_proposal(aid)["files"] == ["a.py"]
    item.pop("arguments")
    item["input"] = _scope(["b.py"])
    assert conn.scope_proposal(aid)["files"] == ["b.py"]


def test_scope_proposal_session_checked(conn, daemon):
    with pytest.raises(ValueError):
        conn.scope_proposal("abc")
    assert daemon.requests == []


def test_scope_proposal_missing_session(conn, daemon):
    import uuid
    with pytest.raises(PaseoUnavailable) as exc:
        conn.scope_proposal(str(uuid.uuid4()))
    assert exc.value.code == "not_found"


# ---- role-workflow ----
def test_workflow_absent(conn, daemon):
    aid = daemon.add_agent()
    assert conn.workflow(aid) is None
    assert "plugin.rpc.invoke.request" not in daemon.types()


def test_workflow_present(conn, daemon):
    aid = daemon.add_agent()
    daemon.plugins = [{"id": "role-workflow", "path": "/p", "enabled": True, "status": "running"}]
    entry = {"workflowId": "w1", "plannerAgentId": aid, "planUsage": 0.4}
    daemon.plugin_output = {"workflows": [{"workflowId": "w0", "plannerAgentId": "other"}, entry]}
    assert conn.workflow(aid) == entry
    inv = [r for r in daemon.requests if r["type"] == "plugin.rpc.invoke.request"][0]
    assert inv["pluginId"] == "role-workflow" and inv["method"] == "workflow.status"
    daemon.plugin_output = {"workflows": []}
    assert conn.workflow(aid) is None


def test_requests_are_session_envelopes(conn, daemon):
    _ensure(conn)
    for r in daemon.requests:
        assert isinstance(r.get("requestId"), str) and r["requestId"]
    assert len({r["requestId"] for r in daemon.requests}) == len(daemon.requests)
    json.dumps(daemon.requests)
