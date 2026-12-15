"""주제=작업 공간·탭=세션·보관 연결부 시험(T-C1~T-C6). 임시 PASEO_HOME과 임의 루프백 포트의 가짜 데몬만 쓴다."""

from __future__ import annotations

import secrets

import pytest

from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable
from hejo_app.studio.paseo.connector import TABS_READ_LIMIT, tab_key, workspace_key
from paseo_fake_daemon import FakeDaemon

MISSING = "3b7f6e2e-0000-4000-8000-00000000abcd"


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


def _ws(c, rid="req-w1", **kw):
    args = dict(cwd="/work/tool", title="엑셀 분석 도구", model="opus", reasoning="high",
                prompt="엑셀 파일을 분석하는 도구를 만들어 줘", message_id="msg-1")
    args.update(kw)
    return c.ensure_workspace_session(rid, **args)


def _tab(c, workspace, rid="req-t1", **kw):
    args = dict(cwd="/work/tool", title="새 탭", model=None, reasoning=None, prompt="테스트를 추가해 줘",
                message_id="msg-t1")
    args.update(kw)
    return c.ensure_tab(rid, workspace=workspace, **args)


# ---- T-C1: 세션 보관 ----
def test_c1_archive_session_once(conn, daemon):
    aid = daemon.add_agent(status="running")
    assert conn.archive(("session", aid)) is None
    sent = daemon.of_type("archive_agent_request")
    assert len(sent) == 1 and sent[0]["agentId"] == aid
    assert daemon.types().index("fetch_agent_request") < daemon.types().index("archive_agent_request")
    assert daemon.agents[aid]["archivedAt"]


def test_c1_archive_session_already_archived_sends_nothing(conn, daemon):
    aid = daemon.add_agent(archived=True)
    conn.archive(("session", aid))
    assert daemon.of_type("archive_agent_request") == []


def test_c1_archive_session_missing(conn, daemon):
    with pytest.raises(PaseoUnavailable) as e:
        conn.archive(("session", MISSING))
    assert e.value.code == "not_found"
    assert daemon.of_type("archive_agent_request") == []


def test_c1_archive_session_rpc_error(conn, daemon):
    aid = daemon.add_agent()
    daemon.errors["archive_agent_request"] = "Request failed: boom"
    with pytest.raises(PaseoUnavailable) as e:
        conn.archive(("session", aid))
    assert e.value.code == "rejected"
    assert len(daemon.of_type("archive_agent_request")) == 1


@pytest.mark.parametrize("target", [("session", "abc"), ("thing", "x"), ("workspace", ""), "wks_1", ("session",)])
def test_archive_rejects_bad_target_before_connecting(conn, daemon, target):
    with pytest.raises(ValueError):
        conn.archive(target)
    with pytest.raises(ValueError):
        conn.unarchive(target)
    assert daemon.hellos == []


# ---- T-C2: 세션 보관 해제 ----
def test_c2_unarchive_archived_session_refreshes_once(conn, daemon):
    aid = daemon.add_agent(archived=True)
    conn.unarchive(("session", aid))
    sent = daemon.of_type("refresh_agent_request")
    assert len(sent) == 1 and sent[0]["agentId"] == aid
    assert daemon.agents[aid]["archivedAt"] is None


@pytest.mark.parametrize("status", ["idle", "running"])
def test_c2_unarchive_live_session_sends_nothing(conn, daemon, status):
    aid = daemon.add_agent(status=status)
    conn.unarchive(("session", aid))
    assert daemon.of_type("refresh_agent_request") == []
    assert daemon.agents[aid]["status"] == status


def test_c2_unarchive_missing_or_rejected(conn, daemon):
    with pytest.raises(PaseoUnavailable):
        conn.unarchive(("session", MISSING))
    aid = daemon.add_agent(archived=True)
    daemon.errors["refresh_agent_request"] = "Request failed: nope"
    with pytest.raises(PaseoUnavailable) as e:
        conn.unarchive(("session", aid))
    assert e.value.code == "rejected"


# ---- T-C3: snapshot.archived와 archived_of ----
def test_c3_snapshot_archived(conn, daemon):
    live = daemon.add_agent()
    gone = daemon.add_agent(archived=True)
    assert conn.snapshot(live)["archived"] is False
    assert conn.snapshot(gone)["archived"] is True
    assert conn.snapshot(MISSING)["archived"] is None


def test_c3_archived_of_one_connection(conn, daemon):
    live_s = daemon.add_agent()
    arch_s = daemon.add_agent(archived=True)
    live_w = daemon.add_workspace()
    arch_w = daemon.add_workspace(archived=True)
    gone_w = "wks_" + "0" * 16
    targets = [("session", live_s), ("session", arch_s), ("session", MISSING),
               ("workspace", live_w), ("workspace", arch_w), ("workspace", gone_w)]
    out = conn.archived_of(targets)
    assert out == {("session", live_s): False, ("session", arch_s): True, ("session", MISSING): None,
                   ("workspace", live_w): False, ("workspace", arch_w): True, ("workspace", gone_w): None}
    assert len(daemon.hellos) == 1
    # 살아 있는 작업 공간은 보관 목록을 조회하지 않는다.
    listed = daemon.of_type("workspace.archive.list.request")
    assert {r["workspaceId"] for r in listed} == {arch_w, gone_w}
    assert all(r["limit"] == 1 for r in listed)


def test_c3_archived_of_archiving_in_progress(conn, daemon):
    w = daemon.add_workspace(archiving=True)
    assert conn.archived_of([("workspace", w)]) == {("workspace", w): None}
    daemon.ws_info[w]["archivedAt"] = "2026-12-15T01:00:00.000Z"
    daemon.ws_info[w]["archivingAt"] = None
    assert conn.archived_of([("workspace", w)]) == {("workspace", w): True}


def test_c3_archived_of_one_failure_others_continue(conn, daemon):
    s = daemon.add_agent(archived=True)
    w = daemon.add_workspace()
    daemon.errors["fetch_workspace_request"] = "Request failed: broken"
    out = conn.archived_of([("workspace", w), ("session", s)])
    assert out == {("workspace", w): None, ("session", s): True}
    assert len(daemon.hellos) == 1


def test_c3_archived_of_bad_target_is_none(conn, daemon):
    s = daemon.add_agent()
    out = conn.archived_of([("session", "short"), ("session", s)])
    assert out == {("session", "short"): None, ("session", s): False}


def test_c3_archived_of_unreachable_all_none(home, daemon):
    s = daemon.add_agent()
    daemon.stop()
    c = PaseoConnector(home, daemon.endpoint, timeout=1.0)
    targets = [("session", s), ("workspace", "wks_" + "1" * 16)]
    assert c.archived_of(targets) == {t: None for t in targets}


def test_c3_archived_of_empty(conn, daemon):
    assert conn.archived_of([]) == {}
    assert daemon.hellos == []


# ---- T-C4: 작업 공간 + 주 세션 생성 ----
def test_c4_workspace_session_request_shape(conn, daemon):
    out = _ws(conn)
    assert out["created"] is True
    types = daemon.types()
    assert types.index("creation.subscribe.request") < types.index("workspace.create.request")
    look = daemon.of_type("creation.subscribe.request")[0]
    assert look["kind"] == "workspace" and look["subscribe"] is False
    assert look["idempotencyKey"] == workspace_key("req-w1")
    reqs = daemon.of_type("workspace.create.request")
    assert len(reqs) == 1
    req = reqs[0]
    assert req["source"] == {"kind": "directory", "path": "/work/tool"}
    assert req["title"] == "엑셀 분석 도구"
    assert req["idempotencyKey"] == workspace_key("req-w1")
    assert set(req) == {"type", "requestId", "source", "title", "idempotencyKey", "agent"}
    agent = req["agent"]
    assert agent == {"config": {"provider": "claude", "cwd": "/work/tool", "title": "엑셀 분석 도구",
                                "model": "opus", "thinkingOptionId": "high"},
                     "initialPrompt": "엑셀 파일을 분석하는 도구를 만들어 줘", "clientMessageId": "msg-1",
                     "labels": {}}
    for banned in ("toolPolicy", "mcpServers", "systemPrompt", "modeId", "providerOptions"):
        assert banned not in agent["config"] and banned not in agent
    assert "open_project_request" not in types and "agent.create.request" not in types
    assert daemon.ws_info[out["workspace"]]["workspaceKind"] != "worktree"
    assert daemon.agents[out["session"]]["workspaceId"] == out["workspace"]
    assert daemon.delivered == [{"agentId": out["session"], "text": agent["initialPrompt"], "messageId": "msg-1"}]


def test_c4_without_model_or_reasoning(conn, daemon):
    _ws(conn, model=None, reasoning=None)
    cfg = daemon.of_type("workspace.create.request")[0]["agent"]["config"]
    assert "model" not in cfg and "thinkingOptionId" not in cfg


def test_c4_same_key_returns_same_without_create(conn, daemon):
    first = _ws(conn)
    second = _ws(conn)
    assert second == {"workspace": first["workspace"], "session": first["session"], "created": False}
    assert len(daemon.of_type("workspace.create.request")) == 1
    assert len(daemon.delivered) == 1


def test_c4_same_folder_new_workspace_each_topic(conn, daemon):
    a = _ws(conn, "req-a")
    b = _ws(conn, "req-b")
    assert a["workspace"] != b["workspace"] and a["session"] != b["session"]


def test_c4_key_namespaces_differ():
    keys = {workspace_key("r"), tab_key("r"), "r"}
    assert len(keys) == 3
    assert all(len(k) <= 512 for k in keys)
    assert len(workspace_key("x" * 512)) <= 512


def test_c4_lost_response_then_retry(conn, daemon):
    daemon.drop_response["workspace.create.request"] = 1
    with pytest.raises(PaseoUnavailable):
        _ws(conn)
    out = _ws(conn)
    assert out["created"] is False
    assert len(daemon.of_type("workspace.create.request")) == 1
    assert len(daemon.delivered) == 1


@pytest.mark.parametrize("snap,code", [
    ({"phase": "failed", "outcomeUnknown": True, "workspaceId": None, "agentId": None}, "outcome_unknown"),
    ({"phase": "agent_ready", "workspaceId": "wks_" + "a" * 16, "agentId": None}, "pending"),
    ({"phase": "accepted", "workspaceId": None, "agentId": None}, "pending"),
    ({"phase": "completed", "workspaceId": "wks_" + "a" * 16, "agentId": None}, "outcome_unknown"),
])
def test_c4_lookup_blocks_create(conn, daemon, snap, code):
    key = workspace_key("req-w1")
    daemon.ws_creations[key] = {"fingerprint": "x", "snapshot": dict(snap, kind="workspace", idempotencyKey=key,
                                                                     revision=1, error=None)}
    with pytest.raises(PaseoUnavailable) as e:
        _ws(conn)
    assert e.value.code == code
    assert daemon.of_type("workspace.create.request") == []


def test_c4_completed_but_session_gone(conn, daemon):
    out = _ws(conn)
    del daemon.agents[out["session"]]
    with pytest.raises(PaseoUnavailable) as e:
        _ws(conn)
    assert e.value.code == "not_found"
    assert len(daemon.of_type("workspace.create.request")) == 1


def test_c4_failed_record_retries_with_same_key(conn, daemon):
    _ws(conn)
    key = workspace_key("req-w1")
    daemon.ws_creations[key]["snapshot"]["phase"] = "failed"
    _ws(conn)
    reqs = daemon.of_type("workspace.create.request")
    assert len(reqs) == 2 and reqs[1]["idempotencyKey"] == key


def test_c4_key_conflict(conn, daemon):
    _ws(conn)
    daemon.ws_creations[workspace_key("req-w1")]["snapshot"]["phase"] = "failed"
    with pytest.raises(PaseoUnavailable) as e:
        _ws(conn, title="다른 제목")
    assert e.value.code == "conflict"


@pytest.mark.parametrize("reply,code", [
    ({"workspace": None, "setupTerminalId": None, "error": "Directory does not exist"}, "rejected"),
    ({"workspace": None, "setupTerminalId": None, "error": "workspace_request_outcome_unknown"}, "outcome_unknown"),
    ({"workspace": None, "setupTerminalId": None, "error": None,
      "creation": {"phase": "failed", "outcomeUnknown": True}}, "outcome_unknown"),
    ({"workspace": {"id": "wks_" + "b" * 16}, "setupTerminalId": None, "error": None}, "outcome_unknown"),
    ({"workspace": None, "agent": {"id": MISSING}, "setupTerminalId": None, "error": None}, "outcome_unknown"),
    ({"workspace": {"id": "wks_" + "b" * 16}, "agent": {"id": MISSING}, "setupTerminalId": None, "error": None,
      "creation": {"workspaceId": "wks_" + "c" * 16, "agentId": MISSING}}, "protocol"),
])
def test_c4_response_classification(conn, daemon, reply, code):
    daemon.ws_create_reply = reply
    with pytest.raises(PaseoUnavailable) as e:
        _ws(conn)
    assert e.value.code == code


def test_c4_lookup_error_is_rejected(conn, daemon):
    daemon.errors["creation.subscribe.request"] = "Request failed: nope"
    with pytest.raises(PaseoUnavailable) as e:
        _ws(conn)
    assert e.value.code == "rejected"
    assert daemon.of_type("workspace.create.request") == []


@pytest.mark.parametrize("kw", [dict(cwd="relative"), dict(title=" "), dict(prompt=""), dict(message_id=""),
                                dict(model=""), dict(reasoning="")])
def test_c4_validates_before_connecting(conn, daemon, kw):
    with pytest.raises(ValueError):
        _ws(conn, **kw)
    assert daemon.hellos == []


# ---- T-C5: 작업 공간 보관·해제 ----
def test_c5_archive_workspace_once_without_force(conn, daemon):
    w = daemon.add_workspace()
    s = daemon.add_agent(workspace=w, status="running")
    conn.archive(("workspace", w))
    sent = daemon.of_type("archive_workspace_request")
    assert len(sent) == 1
    assert set(sent[0]) == {"type", "requestId", "workspaceId"} and sent[0]["workspaceId"] == w
    assert "force" not in sent[0]
    assert daemon.ws_info[w]["archivedAt"] and daemon.agents[s]["archivedAt"]
    assert conn.archived_of([("workspace", w)]) == {("workspace", w): True}


def test_c5_archive_already_archived_sends_nothing(conn, daemon):
    w = daemon.add_workspace(archived=True)
    conn.archive(("workspace", w))
    assert daemon.of_type("archive_workspace_request") == []


@pytest.mark.parametrize("kind", ["worktree"])
def test_c5_worktree_refused_without_request(conn, daemon, kind):
    w = daemon.add_workspace(kind=kind)
    with pytest.raises(PaseoUnavailable) as e:
        conn.archive(("workspace", w))
    assert e.value.code == "refused"
    assert daemon.of_type("archive_workspace_request") == []
    assert daemon.ws_info[w]["archivedAt"] is None


@pytest.mark.parametrize("kind", ["directory", "local_checkout", "checkout"])
def test_c5_other_kinds_archive(conn, daemon, kind):
    w = daemon.add_workspace(kind=kind)
    conn.archive(("workspace", w))
    assert len(daemon.of_type("archive_workspace_request")) == 1


@pytest.mark.parametrize("reply", [
    {"archivedAt": None, "error": "Workspace has uncommitted changes"},
    {"archivedAt": None, "error": "Workspace archive was undone", "canceled": True},
    {"archivedAt": None, "error": None, "canceled": True},
])
def test_c5_archive_error_or_canceled(conn, daemon, reply):
    w = daemon.add_workspace()
    daemon.archive_ws_reply = reply
    with pytest.raises(PaseoUnavailable) as e:
        conn.archive(("workspace", w))
    assert e.value.code == "rejected"
    assert len(daemon.of_type("archive_workspace_request")) == 1


def test_c5_archive_missing_or_in_progress(conn, daemon):
    with pytest.raises(PaseoUnavailable) as e:
        conn.archive(("workspace", "wks_" + "0" * 16))
    assert e.value.code == "not_found"
    w = daemon.add_workspace(archiving=True)
    with pytest.raises(PaseoUnavailable):
        conn.archive(("workspace", w))
    assert daemon.of_type("archive_workspace_request") == []


def test_c5_unarchive_workspace_once(conn, daemon):
    w = daemon.add_workspace()
    s = daemon.add_agent(workspace=w)
    conn.archive(("workspace", w))
    conn.unarchive(("workspace", w))
    sent = daemon.of_type("workspace.archive.undo.request")
    assert len(sent) == 1 and set(sent[0]) == {"type", "requestId", "workspaceId"}
    assert daemon.ws_info[w]["archivedAt"] is None and daemon.agents[s]["archivedAt"] is None
    assert conn.archived_of([("workspace", w)]) == {("workspace", w): False}


def test_c5_unarchive_workspace_reloads_closed_sessions(conn, daemon):
    """보관 취소로 돌아온 세션은 닫힌 채라(0.21.1 실측) 닫힌 세션만 다시 불러온다. 실패해도 해제는 성공이다."""
    w = daemon.add_workspace()
    a, b = daemon.add_agent(workspace=w), daemon.add_agent(workspace=w)
    other = daemon.add_agent(workspace=daemon.add_workspace(), status="closed")
    conn.archive(("workspace", w))
    assert daemon.agents[a]["status"] == "closed"
    conn.unarchive(("workspace", w))
    assert sorted(r["agentId"] for r in daemon.of_type("refresh_agent_request")) == sorted([a, b])
    assert daemon.agents[a]["status"] == "idle" and daemon.agents[other]["status"] == "closed"
    assert [t["state"] for t in conn.tabs(w)] == ["waiting", "waiting"]


def test_c5_unarchive_workspace_reload_failure_is_ignored(conn, daemon):
    w = daemon.add_workspace()
    s = daemon.add_agent(workspace=w)
    conn.archive(("workspace", w))
    daemon.errors["refresh_agent_request"] = "Request failed: boom"
    conn.unarchive(("workspace", w))
    assert conn.archived_of([("workspace", w)]) == {("workspace", w): False}
    assert daemon.agents[s]["status"] == "closed"


def test_c5_unarchive_live_sends_nothing(conn, daemon):
    w = daemon.add_workspace()
    conn.unarchive(("workspace", w))
    assert daemon.of_type("workspace.archive.undo.request") == []


def test_c5_unarchive_not_accepted(conn, daemon):
    w = daemon.add_workspace(archived=True)
    daemon.undo_reply = {"accepted": False, "error": "nope"}
    with pytest.raises(PaseoUnavailable) as e:
        conn.unarchive(("workspace", w))
    assert e.value.code == "rejected"
    assert len(daemon.of_type("workspace.archive.undo.request")) == 1


def test_c5_unarchive_missing(conn, daemon):
    with pytest.raises(PaseoUnavailable):
        conn.unarchive(("workspace", "wks_" + "0" * 16))
    assert daemon.of_type("workspace.archive.undo.request") == []


# ---- T-C6: 탭 목록과 새 탭 ----
def test_c6_tabs_filter_and_shape(conn, daemon):
    w = daemon.add_workspace()
    main = daemon.add_agent(workspace=w, status="running", title="계획")
    second = daemon.add_agent(workspace=w, status="idle", title="  테스트\n작성  ")
    daemon.add_agent(workspace=w, subagent=True)
    daemon.add_agent(workspace=w, archived=True)
    daemon.add_agent(workspace=daemon.add_workspace())
    third = daemon.add_agent(workspace=w, status="error")
    daemon.add_permission(second, {"id": "p1", "kind": "question", "name": "AskUserQuestion", "input": {}})
    out = conn.tabs(w)
    assert [t["id"] for t in out] == [main, second, third]
    assert out[0] == {"id": main, "title": "계획", "state": "running", "pending": 0,
                      "created_at": daemon.agents[main]["createdAt"]}
    assert out[1]["title"] == "테스트 작성" and out[1]["state"] == "waiting" and out[1]["pending"] == 1
    assert out[2]["state"] == "failed" and out[2]["title"] == ""
    req = daemon.of_type("fetch_agents_request")[0]
    assert req["filter"]["workspaceId"] == w and req["filter"]["excludeSubagents"] is True
    assert req["filter"].get("includeArchived") is not True


@pytest.mark.parametrize("status,state", [("initializing", "queued"), ("running", "running"), ("idle", "waiting"),
                                          ("error", "failed"), ("closed", "unknown")])
def test_c6_tab_states(conn, daemon, status, state):
    w = daemon.add_workspace()
    daemon.add_agent(workspace=w, status=status)
    assert conn.tabs(w)[0]["state"] == state


def test_c6_tabs_paged_up_to_limit(conn, daemon):
    w = daemon.add_workspace()
    ids = [daemon.add_agent(workspace=w) for _ in range(TABS_READ_LIMIT + 5)]
    out = conn.tabs(w)
    assert [t["id"] for t in out] == ids[:TABS_READ_LIMIT]


def test_c6_tabs_follow_pages(conn, daemon, monkeypatch):
    w = daemon.add_workspace()
    ids = [daemon.add_agent(workspace=w) for _ in range(5)]
    orig = daemon._h_fetch_agents_request

    def small_pages(m):
        return orig(dict(m, page=dict(m.get("page") or {}, limit=2)))
    monkeypatch.setattr(daemon, "_h_fetch_agents_request", small_pages)
    assert [t["id"] for t in conn.tabs(w)] == ids
    assert len(daemon.of_type("fetch_agents_request")) == 3


def test_c6_tabs_failure_is_none(conn, daemon, home):
    w = daemon.add_workspace()
    daemon.errors["fetch_agents_request"] = "Request failed: nope"
    assert conn.tabs(w) is None
    assert conn.tabs("") is None
    daemon.stop()
    assert PaseoConnector(home, daemon.endpoint, timeout=1.0).tabs(w) is None


def test_c6_tabs_empty_workspace(conn, daemon):
    assert conn.tabs(daemon.add_workspace()) == []


def test_c6_ensure_tab_creates_in_workspace_once(conn, daemon):
    first = _ws(conn)
    w = first["workspace"]
    out = _tab(conn, w)
    assert out["created"] is True and out["session"] != first["session"]
    creates = daemon.of_type("agent.create.request")
    assert len(creates) == 1
    req = creates[0]
    assert req["workspaceId"] == w and req["idempotencyKey"] == tab_key("req-t1")
    assert req["initialPrompt"] == "테스트를 추가해 줘" and req["clientMessageId"] == "msg-t1"
    assert req["config"] == {"provider": "claude", "cwd": "/work/tool", "title": "새 탭"}
    again = _tab(conn, w)
    assert again == {"session": out["session"], "created": False}
    assert len(daemon.of_type("agent.create.request")) == 1
    assert [t["id"] for t in conn.tabs(w)] == [first["session"], out["session"]]


def test_c6_ensure_tab_validates(conn, daemon):
    with pytest.raises(ValueError):
        _tab(conn, "")
    with pytest.raises(ValueError):
        _tab(conn, "wks_" + "a" * 16, prompt=" ")
    assert daemon.hellos == []
