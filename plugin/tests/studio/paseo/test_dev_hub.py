"""관리자 HTTP → 기존 개발실 → 임시 DB와 루프백 가짜 Paseo. 실제 세션은 열지 않는다."""
import json
import logging
import sqlite3
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace

import pytest
from harness import MOUNT_PREFIX, async_test, make_env
from hejo_app.errors import ApiError
from hejo_app.studio.development import Caller
from hejo_app.studio.paseo import PaseoConnector, hub
from hejo_app.studio.service import build_jobs
from paseo_fake_daemon import FakeDaemon, _Peer

LIST = {"command": "hub_list"}
OFFLINE = {"state": "disconnected", "items": []}
SEND = "send_agent_message_request"


def message(agent, **values):
    return dict({"command": "hub_message", "server_id": "srv-fake", "agent_id": agent,
                 "request_id": "letter-1", "text": "검사 결과를 알려 줘"}, **values)


@pytest.fixture
def daemon(tmp_path):
    daemon = FakeDaemon("example")
    (tmp_path / "local-credential").write_text("example")
    yield daemon
    daemon.stop()


@pytest.fixture
def jobs(tmp_path, daemon):
    def open_jobs():
        return build_jobs(tmp_path / "hejo.db", None, environ={
            "HEJO_PASEO_HOME": str(tmp_path), "HEJO_PASEO_ENDPOINT": daemon.endpoint})
    return open_jobs


@pytest.fixture
def owner():
    return Caller("local", frozenset(), written_by="user", hub_owner=True)


@async_test
async def test_only_pinned_login_can_list_or_send(hermes_home, monkeypatch, daemon, jobs):
    agent = daemon.add_agent(title="빌드")
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example-password")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    session = SimpleNamespace(user_id="owner", provider="example-password")
    async with make_env(hermes_home) as env:
        env.runtime.service.studio_jobs = jobs()

        @env.app.middleware("http")
        async def gate(request, call_next):
            request.state.session = session
            return await call_next(request)

        path = MOUNT_PREFIX + "/studio/jobs"
        cookie = {"cookie": "hermes_session_at=example"}
        for body in (LIST, message(agent), detail(agent), answer(agent)):
            verified, session = session, None
            assert (await env.client.post(path, json=body, headers=cookie)).status_code == 403
            session = verified
            for headers in ({}, {**cookie, "authorization": "other"}, {**cookie, "origin": "https://example.com"},
                            {**cookie, "sec-fetch-site": "cross-site"}):
                response = await env.client.post(path, json=body, headers=headers)
                assert response.status_code == 403
                assert response.headers["cache-control"] == "no-store"
            for field in ("provider", "user_id"):
                before = getattr(session, field)
                setattr(session, field, "other")
                assert (await env.client.post(path, json=body, headers=cookie)).status_code == 403
                setattr(session, field, before)
        assert not daemon.requests
        headers = {**cookie, "origin": "http://127.0.0.1:9119", "sec-fetch-site": "same-origin"}
        response = await env.client.post(path, json=LIST, headers=headers)
        assert response.json()["items"][0]["agent_id"] == agent
        assert response.headers["cache-control"] == "no-store"
        duplicate = json.dumps(message(agent))[:-1] + f', "agent_id":"{agent}"}}'
        bad = await env.client.post(path, content=duplicate, headers={**cookie, "content-type": "application/json"})
        assert bad.status_code == 400
        assert not daemon.delivered
        assert (await env.client.post(path, json=message(agent), headers=cookie)).json() == {"state": "accepted"}
        monkeypatch.delenv("HEJO_DEV_HUB_USER_ID")
        assert (await env.client.post(path, json=LIST, headers=cookie)).status_code == 403


def test_internal_callers_and_permission_inputs_are_denied(jobs, daemon, owner):
    service = jobs()
    agent = daemon.add_agent()
    for author in ("head", "system", "user"):
        caller = Caller("local", frozenset({"dev"}), written_by=author)
        for body in (LIST, message(agent), detail(agent), answer(agent)):
            with pytest.raises(ApiError) as exc:
                service.command(caller, body)
            assert exc.value.status == 403
    for body in (dict(LIST, hub_owner=True), message(agent, approved=True), message(agent, action_id="allow"),
                 message(agent[:7]), message(agent + "\n"), message(agent, server_id="../x"),
                 message(agent, text=" "), message(agent, text="\ud800"), message(agent, text="x" * 32769)):
        with pytest.raises(ApiError) as exc:
            service.command(owner, body)
        assert exc.value.status == 422
    assert not daemon.requests


def test_only_summary_and_separate_counts(jobs, daemon, owner):
    agent = daemon.add_agent(title="  앱   만들기 ", status="running")
    daemon.agents[agent].update(lastError="hidden", labels={"private": "hidden"}, pendingPermissions=[
        {"id": "1", "kind": "tool", "input": {"command": "hidden"}},
        {"id": "2", "kind": "question", "description": "hidden"},
        {"id": "3", "kind": "plan", "title": "hidden"}])
    result = jobs().command(owner, LIST)
    assert result == {"state": "connected", "items": [{
        "server_id": "srv-fake", "agent_id": agent, "name": "앱 만들기", "state": "waiting",
        "permissions": 2, "questions": 1, "updated_at": "2026-12-15T00:00:00.000Z",
        "web_path": f"/h/srv-fake/agent/{agent}"}]}
    assert daemon.types() == ["fetch_agents_request"]
    assert daemon.hellos[0]["capabilities"]["projectless_workspaces"] is True
    jobs().connector.tabs("ws")                    # 기존 조회의 인사는 예전 그대로다
    assert "projectless_workspaces" not in daemon.hellos[1]["capabilities"]


def test_states_and_title_privacy(jobs, daemon, owner):
    states = {}
    for status, state in [("idle", "finished"), ("initializing", "waiting"), ("error", "error"),
                          ("closed", "disconnected")]:
        states[daemon.add_agent(title="token=hidden", status=status)] = state
    running = daemon.add_agent(status="running")
    daemon.agents[running]["activeTurn"] = {"turnId": "sample"}
    states[running] = "running"
    daemon.add_agent(status="running")
    waiting = daemon.add_agent()
    daemon.agents[waiting]["waitingOn"] = 1
    states[waiting] = "waiting"
    queued = daemon.add_agent(status="running")
    daemon.agents[queued]["nextTurnPending"] = True
    states[queued] = "waiting"
    result = jobs().command(owner, LIST)
    assert result["skipped"] == 1
    assert {item["agent_id"]: item["state"] for item in result["items"]} == states
    assert "hidden" not in json.dumps(result)


def test_exclude_studio_workspace_and_legacy_session_even_for_direct_send(jobs, daemon, owner):
    service = jobs()
    wid = daemon.add_workspace()
    main = daemon.add_agent(workspace=wid)
    tab = daemon.add_agent(workspace=wid)
    legacy = daemon.add_agent()
    with sqlite3.connect(service.db_path) as db:
        for key, session, workspace in (("a", main, wid), ("b", legacy, None)):
            db.execute("""INSERT INTO studio_jobs (server_id,job_id,request_id,digest,revision,developer,
                beneficiary,target,title,preview,state,session,paths,updated_at,workspace,archived)
                VALUES ('local',?,?,'d',0,'dev','dev','public','old','','waiting',?,'[]','now',?,1)""",
                       (key, key, session, workspace))
    hidden = daemon.add_agent()
    daemon.agents[hidden]["background"] = True
    others = [main, tab, legacy, hidden, daemon.add_agent(archived=True), daemon.add_agent(subagent=True)]
    ok = daemon.add_agent(title="독립")
    assert [item["agent_id"] for item in service.command(owner, LIST)["items"]] == [ok]
    for agent in others:
        for body in (message(agent), detail(agent), answer(agent)):
            with pytest.raises(ApiError) as exc:
                service.command(owner, body)
            assert exc.value.status == 404
    assert not daemon.of_type(SEND)
    assert not daemon.of_type("fetch_agent_timeline_request") and not daemon.permission_responses


def test_more_than_one_page_and_invalid_cursor(jobs, daemon, owner):
    agents = {daemon.add_agent() for _ in range(205)}
    service = jobs()
    assert {item["agent_id"] for item in service.command(owner, LIST)["items"]} == agents
    assert len(daemon.of_type("fetch_agents_request")) >= 2
    daemon._h_fetch_agents_request = lambda _: ("fetch_agents_response", {
        "entries": [], "pageInfo": {"hasMore": True, "nextCursor": "stuck"}})
    assert service.command(owner, LIST) == OFFLINE


def test_page_total_is_checked_before_publishing_directory_counts(jobs, daemon, owner):
    first, second = (daemon.add_agent() for _ in range(2))
    last_page = {"entries": [{"agent": daemon.agents[second]}], "pageInfo": {"hasMore": False}}

    def directory(request):
        if request["page"].get("cursor") == "last":
            return "fetch_agents_response", last_page
        return "fetch_agents_response", {
            "entries": [{"agent": daemon.agents[first]}],
            "pageInfo": {"hasMore": True, "nextCursor": "last", "totalCount": 2},
        }

    daemon._h_fetch_agents_request = directory
    service = jobs()
    known = service.command(owner, LIST)
    assert known["state"] == "connected"
    assert {item["agent_id"] for item in known["items"]} == {first, second}
    last_page["pageInfo"]["totalCount"] = 3
    assert service.command(owner, LIST) == OFFLINE
    del last_page["pageInfo"]["totalCount"]
    last_page["entries"] = []
    assert service.command(owner, LIST) == OFFLINE


@pytest.mark.parametrize("bad", [
    {"id": "bad"}, {"status": "changed"}, {"status": ["idle"]}, {"updatedAt": "2026-99-99T00:00:00Z"},
    {"updatedAt": "bad"}, {"pendingPermissions": {}}, {"pendingPermissions": [{"id": "x", "kind": "changed"}]},
    {"title": "\ud800"}, {"labels": None}, {"nextTurnPending": "false"}, {"waitingOn": -1},
])
def test_one_bad_item_is_dropped_and_counted(jobs, daemon, owner, bad):
    agent, good = daemon.add_agent(), daemon.add_agent(title="정상")
    daemon.agents[agent].update(bad)
    service = jobs()
    result = service.command(owner, LIST)
    assert (result["state"], result["skipped"]) == ("connected", 1)
    assert [item["agent_id"] for item in result["items"]] == [good]
    assert service.command(owner, message(agent)) == {"state": "disconnected"}
    assert not daemon.of_type(SEND)
    del daemon.agents[good]                        # 읽을 수 있는 항목이 하나도 없으면 말이 통하지 않는 것이다
    assert service.command(owner, LIST) == dict(OFFLINE, skipped=1)


def test_a_long_title_is_cut_not_dropped(jobs, daemon, owner):
    agent = daemon.add_agent()
    daemon.agents[agent]["title"] = "가" * 900
    result = jobs().command(owner, LIST)
    assert "skipped" not in result
    assert result["items"][0]["name"] == "가" * 200


def test_no_daemon_and_incompatible_daemon(jobs, daemon, owner, tmp_path):
    missing = build_jobs(tmp_path / "offline.db", None, environ={}, user_home=tmp_path)
    assert missing.command(owner, LIST) == OFFLINE
    service = jobs()
    agent = daemon.add_agent()
    daemon.reject_hello = True
    assert service.command(owner, LIST) == OFFLINE
    assert service.command(owner, message(agent)) == {"state": "disconnected"}
    daemon.reject_hello = False
    daemon.features["nonAgentMessageQueue"] = False
    assert service.command(owner, LIST) == OFFLINE
    assert service.command(owner, message(agent)) == {"state": "disconnected"}
    assert not daemon.of_type(SEND)


def alter_hello(monkeypatch, change):
    send = _Peer.send_json

    def altered(self, obj, **kwargs):
        payload = obj.get("message", {}).get("payload", {})
        if payload.get("status") == "server_info":
            payload.update(change)
        return send(self, obj, **kwargs)

    monkeypatch.setattr(_Peer, "send_json", altered)


@pytest.mark.parametrize("version", ["0.23.0", "1.0.0-beta.1", None])
def test_a_new_paseo_version_with_the_same_shape_works(jobs, daemon, owner, monkeypatch, version):
    alter_hello(monkeypatch, {"version": version})
    agent = daemon.add_agent()
    service = jobs()
    assert [item["agent_id"] for item in service.command(owner, LIST)["items"]] == [agent]
    assert service.command(owner, message(agent)) == {"state": "accepted"}


@pytest.mark.parametrize("change", [{"serverId": "bad/path"}, {"serverId": None}, {"protocolVersion": True},
                                    {"protocolVersion": 2}])
def test_bad_handshake_never_sends(jobs, daemon, owner, monkeypatch, change):
    alter_hello(monkeypatch, change)
    service = jobs()
    assert service.command(owner, LIST) == OFFLINE
    assert service.command(owner, message(daemon.add_agent())) == {"state": "disconnected"}
    assert not daemon.requests


def test_job_claimed_between_listing_and_sending(jobs, daemon, owner):
    workspace = daemon.add_workspace()
    agent = daemon.add_agent(workspace=workspace)
    service = jobs()
    assert service.command(owner, LIST)["items"][0]["agent_id"] == agent
    with sqlite3.connect(service.db_path) as db:
        db.execute("""INSERT INTO studio_jobs (server_id,job_id,request_id,digest,revision,developer,
            beneficiary,target,title,preview,state,paths,updated_at,workspace)
            VALUES ('local','claimed','r','d',0,'dev','dev','public','title','','waiting','[]','now',?)""",
                   (workspace,))
    with pytest.raises(ApiError) as exc:
        service.command(owner, message(agent))
    assert exc.value.status == 404 and not daemon.of_type(SEND)


def test_wrong_server_or_ambiguous_target_is_never_sent(jobs, daemon, owner):
    service = jobs()
    a = daemon.add_agent(title="동명")
    b = daemon.add_agent(title="동명")
    with pytest.raises(ApiError) as exc:
        service.command(owner, message(a, server_id="other"))
    assert exc.value.status == 404
    daemon._h_fetch_agent_request = lambda _: ("fetch_agent_response", {"agent": daemon.public(daemon.agents[b])})
    assert service.command(owner, message(a)) == {"state": "disconnected"}
    assert not daemon.of_type(SEND)


def test_one_send_across_connections_and_restarts(jobs, daemon, owner):
    a = daemon.add_agent(title="동명", status="running")
    daemon.agents[a]["activeTurn"] = {"turnId": "sample"}
    b = daemon.add_agent(title="동명")
    services = [jobs(), jobs()]
    services[0].command(owner, LIST)
    with sqlite3.connect(services[0].db_path) as db:  # 보내기 전에는 DB에 아무것도 늘지 않는다
        assert not db.execute("SELECT 1 FROM sqlite_master WHERE name LIKE 'studio_hub%'").fetchall()
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda service: service.command(owner, message(a)), services))
    assert {"state": "accepted"} in results
    assert jobs().command(owner, message(a)) == {"state": "accepted"}
    for changed in (message(b), message(a, text="수정")):
        with pytest.raises(ApiError) as exc:
            services[0].command(owner, changed)
        assert exc.value.status == 409
    sent, = daemon.of_type(SEND)
    assert sent["agentId"] == a and sent["text"] == message(a)["text"]
    assert sent["activeTurnBehavior"] == "queue" and sent["messageId"].startswith("hejo-")
    with sqlite3.connect(services[0].db_path) as db:
        assert sent["text"] not in "\n".join(db.iterdump())


def answer_send(daemon, **payload):
    daemon._h_send_agent_message_request = lambda m: ("send_agent_message_response", dict({"agentId": m["agentId"]}, **payload))


@pytest.mark.parametrize("fault", ["lost", "wrong_agent", "bad_accepted", "no_agent", "wrong_agent_refused", "daemon_unsure"])
def test_uncertain_delivery_is_never_repeated_by_itself(jobs, daemon, owner, fault):
    agent = daemon.add_agent()
    if fault == "lost":
        daemon.drop_response[SEND] = 1
    else:
        answer_send(daemon, **{"wrong_agent": {"agentId": "other", "accepted": True},
                               "bad_accepted": {"accepted": "true"},
                               "no_agent": {"agentId": None, "accepted": True},
                               "wrong_agent_refused": {"agentId": "other", "accepted": False, "error": "no"},
                               "daemon_unsure": {"accepted": False, "error": "agent_request_outcome_unknown"}}[fault])
    assert jobs().command(owner, message(agent)) == {"state": "unknown"}
    assert jobs().command(owner, message(agent)) == {"state": "unknown"}
    assert len(daemon.of_type(SEND)) == 1
    # 사용자가 새로 친 글은 받고, 앞 전송의 결과를 모른다는 사실을 함께 알린다. 같은 번호에는 같은 답을 준다.
    daemon.__dict__.pop("_h_send_agent_message_request", None)
    again = message(agent, request_id="letter-2")
    for _ in range(2):
        assert jobs().command(owner, again) == {"state": "accepted", "prior_unknown": True}
    assert jobs().command(owner, message(agent)) == {"state": "unknown"}
    assert len(daemon.of_type(SEND)) == 2
    # 한 번 알린 뒤에 받은 글과 다른 글에는 붙지 않는다.
    assert jobs().command(owner, message(agent, request_id="letter-3")) == {"state": "accepted"}
    assert jobs().command(owner, message(agent, request_id="letter-4", text="다른 글")) == {"state": "accepted"}


@pytest.mark.parametrize("refusal", ["Agent is closed", "agent_request_key_conflict", None, "rpc_error"])
def test_a_definite_rejection_can_be_typed_again(jobs, daemon, owner, refusal):
    agent = daemon.add_agent()
    if refusal == "rpc_error":
        daemon.errors[SEND] = "Session is not authorized"
    else:
        answer_send(daemon, accepted=False, error=refusal)
    assert jobs().command(owner, message(agent)) == {"state": "rejected"}
    daemon.errors.clear()
    daemon.__dict__.pop("_h_send_agent_message_request", None)
    assert jobs().command(owner, message(agent)) == {"state": "rejected"}
    assert len(daemon.of_type(SEND)) == 1
    assert jobs().command(owner, message(agent, request_id="letter-2")) == {"state": "accepted"}
    assert [sent["text"] for sent in daemon.delivered] == [message(agent)["text"]]


def test_a_rejection_does_not_hide_an_earlier_unknown(jobs, daemon, owner):
    agent = daemon.add_agent()
    service = jobs()
    daemon.drop_response[SEND] = 1
    assert service.command(owner, message(agent)) == {"state": "unknown"}
    answer_send(daemon, accepted=False, error="no")
    assert service.command(owner, message(agent, request_id="letter-2")) == {"state": "rejected", "prior_unknown": True}
    del daemon._h_send_agent_message_request
    assert service.command(owner, message(agent, request_id="letter-3")) == {"state": "accepted", "prior_unknown": True}


def test_reasons_are_logged_once_without_private_values(jobs, daemon, owner, caplog):
    agent = daemon.add_agent(title="비밀 제목", status="running")
    daemon.agents[agent]["activeTurn"] = {"turnId": "sample"}
    broken = daemon.add_agent(title="다른 제목")
    daemon.agents[broken]["updatedAt"] = "비밀 시각"
    service = jobs()
    with caplog.at_level(logging.INFO, "hejo_app"):
        for _ in range(3):
            service.command(owner, LIST)
        assert [r.getMessage() for r in caplog.records] == ["묶음 개발실 목록: 1건을 읽지 못해 뺐다 (updatedAt)"]
        caplog.clear()
        daemon.errors["fetch_agents_request"] = "비밀 오류"
        for _ in range(2):
            assert service.command(owner, LIST) == OFFLINE
        assert [r.getMessage() for r in caplog.records] == ["묶음 개발실 목록: 연결 끊김 (rejected)"]
        caplog.clear()
        daemon.drop_response[SEND] = 1
        assert service.command(owner, message(agent)) == {"state": "unknown"}
        daemon.errors[SEND] = "비밀 오류"
        assert service.command(owner, message(agent, request_id="letter-2"))["state"] == "rejected"
        assert service.command(owner, message(broken, request_id="letter-3")) == {"state": "disconnected"}
    assert [r.getMessage() for r in caplog.records] == [
        "묶음 개발실 전송: unknown (unavailable)", "묶음 개발실 전송: rejected (rejected)",
        "묶음 개발실 전송: disconnected (protocol: updatedAt)"]
    assert not any(secret in caplog.text for secret in ("비밀", "검사 결과", "example", agent))


def test_a_code_defect_is_not_a_disconnection(jobs, daemon, owner, monkeypatch):
    agent = daemon.add_agent()
    monkeypatch.setattr(hub, "summary", lambda *_: None.missing)
    service = jobs()
    for body in (LIST, message(agent), detail(agent), answer(agent)):
        with pytest.raises(AttributeError):
            service.command(owner, body)
    assert not daemon.of_type(SEND)


def test_a_code_defect_while_sending_keeps_the_number_unknown(jobs, daemon, owner, monkeypatch):
    agent = daemon.add_agent()
    service = jobs()
    with monkeypatch.context() as patched:
        patched.setattr(PaseoConnector, "_send_message", lambda *_, **__: None.missing)
        with pytest.raises(AttributeError):
            service.command(owner, message(agent))
    assert service.command(owner, message(agent)) == {"state": "unknown"}
    assert not daemon.of_type(SEND)


@async_test
async def test_existing_commands_keep_their_error_trace_and_body_rules(hermes_home, monkeypatch, caplog):
    """기존 명령의 오류 기록과 응답은 예전 그대로이고, no-store가 붙는 오류는 묶음 명령뿐이다."""
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example-password")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")

    class Broken:
        def command(self, _caller, _body):
            raise RuntimeError("synthetic defect")

    async with make_env(hermes_home) as env:
        @env.app.middleware("http")
        async def gate(request, call_next):
            request.state.session = SimpleNamespace(user_id="owner", provider="example-password")
            return await call_next(request)

        path = MOUNT_PREFIX + "/studio/jobs"
        headers = {"cookie": "hermes_session_at=example", "content-type": "application/json"}
        env.runtime.service.studio_jobs = Broken()
        for body, store in ((LIST, "no-store"), ({"command": "lead"}, None)):
            caplog.clear()
            response = await env.client.post(path, json=body, headers=headers)
            assert response.status_code == 500
            assert response.headers.get("cache-control") == store
            assert "synthetic defect" in caplog.text and "Traceback" in caplog.text
        env.runtime.service.studio_jobs = SimpleNamespace(command=lambda _caller, body: body)
        response = await env.client.post(path, content='{"command":"list","command":"lead"}', headers=headers)
        assert response.json() == {"command": "lead"} and response.headers["cache-control"] == "no-store"
        response = await env.client.post(path, content='{"command":"lead","command":"hub_list"}', headers=headers)
        assert response.status_code == 400 and response.headers["cache-control"] == "no-store"


def detail(agent):
    return dict(command="hub_detail", server_id="srv-fake", agent_id=agent)


def answer(agent, fingerprint="0"*64, **changes):
    return {**detail(agent), "command": "hub_answer", "question_id": "ask1", "fingerprint": fingerprint,
            "request_id": "reply1", "action_id": "accept", **changes}


def test_hub_changed_and_already_answered(jobs, daemon, owner):
    service = jobs()
    agent = daemon.add_agent()
    perm = {"kind": "tool", "id": "ask1", "name": "Shell", "input": {"command": "date"}}
    daemon.add_permission(agent, perm)
    daemon.timelines[agent] = [{"seqStart": 1, "item": {"type": "assistant_message", "text": "시작"}},
                               {"seqStart": 2, "item": {"type": "reasoning", "text": "hidden"}}]
    page = service.command(owner, detail(agent))
    assert page["timeline"][0]["text"] == "시작" and "hidden" not in str(page)
    card = page["questions"][0]
    assert "date" in card["detail"] and not card["blocked"]
    body = answer(agent, card["fingerprint"])
    perm["input"]["command"] = "pwd"
    assert service.command(owner, body)["state"] == "changed"
    daemon.agents[agent]["pendingPermissions"].clear()
    assert service.command(owner, body)["state"] == "resolved"
    assert not daemon.permission_responses


@pytest.mark.parametrize("input_data", [{}, {"command": "x"*17000}, {"command": "token=hidden"},
                                        {"command": "date", "token": "hidden"}, {"command": "date", "truncated": True}])
def test_hub_incomplete(jobs, daemon, owner, input_data):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, dict(kind="tool", id="ask1", input=input_data))
    card = service.command(owner, detail(agent))["questions"][0]
    assert card["blocked"] and "hidden" not in str(card)
    with pytest.raises(ApiError) as exc:
        service.command(owner, answer(agent, card["fingerprint"]))
    assert exc.value.status == 422 and not daemon.permission_responses


@pytest.mark.parametrize("silent", [False, True])
def test_hub_answer_once(jobs, daemon, owner, silent, tmp_path):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, {"kind": "question", "id": "ask1", "input": {"questions": [
        {"header": "기간", "question": "언제?", "options": [{"label": "오늘"}]}]}})
    card = service.command(owner, detail(agent))["questions"][0]
    body = answer(agent, card["fingerprint"], answers={"언제?": "오늘"})
    del body["action_id"]
    daemon.silent_permission_resolved = silent
    service.connector = PaseoConnector(home=tmp_path, endpoint=daemon.endpoint, timeout=0.5)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda _: service.command(owner, body)["state"], range(2)))
    assert set(results) <= {"accepted", "unknown", "resolved"}
    assert len(daemon.permission_responses) == 1
    assert daemon.permission_responses[0]["response"]["updatedInput"]["answers"]["기간"] == "오늘"
    assert jobs().command(owner, body)["state"] == ("unknown" if silent else "accepted")
    assert len(daemon.permission_responses) == 1


def test_hub_private_or_unavailable(jobs, daemon, owner):
    service = jobs()
    agent = daemon.add_agent(subagent=True)
    for body in (detail(agent), answer(agent)):
        with pytest.raises(ApiError) as exc:
            service.command(owner, body)
        assert exc.value.status == 404
    assert not daemon.of_type("fetch_agent_timeline_request")
    normal = daemon.add_agent()
    daemon.reject_hello = True
    assert service.command(owner, detail(normal))["state"] == "disconnected"
    assert service.command(owner, answer(normal))["state"] == "disconnected"


def test_hub_tool_answer_and_replay(jobs, daemon, owner):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, dict(id="ask1", kind="tool", input={"command": "date"}))
    page = service.command(owner, detail(agent))
    body = answer(agent, page["questions"][0]["fingerprint"])
    before = len(daemon.hellos)
    assert service.command(owner, body) == {"state": "accepted"}
    assert len(daemon.hellos) == before + 1
    assert daemon.permission_responses[0]["response"] == {"behavior": "allow", "selectedActionId": "accept"}
    assert jobs().command(owner, dict(body, request_id="reply2")) == {"state": "resolved"}
    assert len(daemon.permission_responses) == 1
    with sqlite3.connect(service.db_path) as db:
        row = db.execute("SELECT * FROM studio_hub_messages").fetchone()
        assert "date" not in str(row) and "ask1" not in str(row)


_FILE = "/Workspace/ExampleProject2/packages/development/plugin/tests/test_example.py"
_CALL = "permission-call_" + "aB3xY9" * 4


@pytest.mark.parametrize("fields", [
    dict(name="Edit", input={"file_path": _FILE, "old_string": "a", "new_string": "b"}),
    dict(name="Bash", input={"command": "cat " + _FILE}),
    dict(name="WebFetch", input={"url": "https://example.com", "prompt": "요약"}),
    dict(name="mcp__example__search", input={"query": "날씨"}),
    dict(name="CodexFileChange", title="Apply file changes: " + _FILE,
         detail={"type": "edit", "filePath": _FILE, "unifiedDiff": "+hello"}),
])
def test_hub_visible_tool(jobs, daemon, owner, fields):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, dict(id="ask1", kind="tool", **fields))
    card = service.command(owner, detail(agent))["questions"][0]
    assert not card["blocked"] and not card["masked"]
    assert json.loads(card["detail"]) == fields
    assert service.command(owner, answer(agent, card["fingerprint"]))["state"] == "accepted"
    assert daemon.permission_responses[0]["response"]["behavior"] == "allow"


@pytest.mark.parametrize("action", ["accept", "reject"])
def test_hub_request_id_roundtrip(jobs, daemon, owner, action):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, dict(id=_CALL, kind="tool", input={"command": "date"}))
    card = service.command(owner, detail(agent))["questions"][0]
    assert card["id"] == _CALL and not card["masked"]
    body = answer(agent, card["fingerprint"], question_id=card["id"], action_id=action)
    assert service.command(owner, body)["state"] == "accepted"
    sent, = daemon.permission_responses
    assert (sent["agentId"], sent["requestId"]) == (agent, _CALL)


@pytest.mark.parametrize("fields,secret", [
    ({}, None), (dict(detail={"type": "unknown", "input": {"reason": None}}), None),
    (dict(input={"query": " "}), None),
    (dict(detail={"filePath": _FILE, "truncated": True}), None),
    (dict(input={"command": "date"}, detail={"truncated": True}), None),
    (dict(input={"url": "https://example.com/path?token=hidden"}), "hidden"),
    (dict(input={"url": "https://example.com/path?token=/api/hidden"}), "hidden"),
    (dict(input={"command": "Bearer /api/plugins/example/hidden"}), "hidden"),
    (dict(input={"command": "cat /tmp/file " + "Ghijkl123_" * 4}), "Ghijkl123"),
    (dict(name="CodexBash", input={"command": None, "cwd": "/example"}), None),
    (dict(detail={"filePath": "/api/plugins/example/" + "aB3+" * 7 + "cD4eF5=="}), "aB3+"),
    (dict(input={"path": "/Workspace/ExampleProject2/" + "aB3xY9/" * 6}), "aB3xY9"),
])
def test_hub_reject_only(jobs, daemon, owner, fields, secret):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, dict(id="ask1", kind="tool", **fields))
    card = service.command(owner, detail(agent))["questions"][0]
    assert card["blocked"]
    if secret:
        assert card["masked"] and secret not in str(card)
    body = answer(agent, card["fingerprint"])
    with pytest.raises(ApiError) as exc:
        service.command(owner, body)
    assert exc.value.status == 422 and not daemon.permission_responses
    assert service.command(owner, dict(body, action_id="reject"))["state"] == "accepted"
    assert daemon.permission_responses[0]["response"]["behavior"] == "deny"


def test_hub_unrecognized_plan_is_not_a_tool(jobs, daemon, owner):
    service = jobs()
    agent = daemon.add_agent()
    daemon.add_permission(agent, dict(id="ask1", kind="plan", input={"summary": "요약만 있음"}))
    card = service.command(owner, detail(agent))["questions"][0]
    assert card["blocked"]


def test_hub_changed_file_detail(jobs, daemon, owner):
    service = jobs()
    agent = daemon.add_agent()
    change = {"type": "edit", "filePath": _FILE, "unifiedDiff": "+first"}
    daemon.add_permission(agent, dict(id="ask1", kind="tool", name="CodexFileChange", detail=change))
    card = service.command(owner, detail(agent))["questions"][0]
    assert not card["blocked"]
    change["unifiedDiff"] = "+second"
    assert service.command(owner, answer(agent, card["fingerprint"]))["state"] == "changed"
    assert not daemon.permission_responses
