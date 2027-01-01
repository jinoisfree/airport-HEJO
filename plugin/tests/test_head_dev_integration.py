"""헤드 채팅에서 맡긴 개발이 실제 조립(`runtime._attach_local_studio`)을 거쳐 앱까지 닿는 길.

보호하는 계약: 1.9.1절 `hejo_head`의 `dev_*`가 쓰는 창구, 5절 `Topic.dev_link`, 6절 `card_topics`·**헤드 주제와의 짝**, 11.3절
`topic.updated`. 갈래별 시험(`tests/studio/test_head_link.py`, `tests/test_dev_link_views.py`, `tests/head/test_tool_dev.py`)은 서로를
대역으로 쓴다. 여기서는 실제 채팅 서비스·실제 개발 작업 서비스·실제 주제 응답을 한 번에 잇고, 개발 세션(Paseo)만 가짜다.
"""

from __future__ import annotations

import asyncio
import json
import threading
from contextlib import asynccontextmanager
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, Gate, Raise, Wait
from harness import async_test, make_env, messages, new_topic, send, settle, wait_for
from head.test_acceptance_delegation import crash, delegations, reopen, reports, tool, turns
from head.test_tool_dev import DEFAULTS, WAITING
from hejo_app import runtime
from hejo_app.adapter import HermesError, HermesUnavailable
from hejo_app.constants import HEAD_RELAY_MARKER
from hejo_app.errors import ApiError
from hejo_app.head.tool import DEV_SHIP_STEERING
from hejo_app.head_dev import HeadDev
from hejo_app.studio.development import JobService
from hejo_app.studio.development.lead import HEAD_MARK
from hejo_app.studio.development import Caller
from hejo_app.studio.service import build_jobs

SERVER = "local"
LEAD = "atlas"
HEAD_PROFILE = "mira"
READY = {"state": "ready", "message": "", "guide_url": None}


def model(model_id, *thinking):
    return dict(id=model_id, label=model_id, is_default=True, thinking=[dict(id=t, label=t, is_default=False) for t in thinking])


MODELS = {"claude": [model("claude-opus-5-6", "medium", "high")], "codex": [model("gpt-6.3-astra", "medium", "high")]}


class Sessions:
    """개발 세션 연결부 대역. 이 시험은 발주하지 않으므로 모델 목록만 답한다."""

    supports_compact = False

    def catalog(self):
        return [dict(id="model-example", label="Model Example", reasoning=[dict(id="medium", label="Medium")],
                     default_reasoning="medium")]


async def attached(env, tmp_path):
    """실제 조립으로 개발 작업 서비스를 붙이고, 개발 세션·모델 목록·대상 정책·준비 상태만 대역으로 바꾼 뒤 팀장을 지정한다."""
    runtime._attach_local_studio(env.runtime)
    service = env.runtime.service
    jobs = service.studio_jobs
    target = SimpleNamespace(key="public", repository="example-public-repository", visibility="public", branch="main",
                             paths=("src",), checkout=str(tmp_path))
    jobs.connector, jobs.targets, jobs._readiness = Sessions(), lambda: {"public": target}, lambda: READY
    service.dev_defaults.models = MODELS.__getitem__
    service.studio_chat.loop = asyncio.get_running_loop()
    caller = Caller(SERVER, frozenset({LEAD}))
    await asyncio.to_thread(jobs.command, caller, dict(command="lead_set", request_id="req_lead_1", profile=LEAD))
    return service, jobs


async def start(service, head, origin="msg_1", title="글자 크기 고치기", instruction="설정 창 글자를 키워 주세요", **values):
    return await asyncio.to_thread(lambda: service.head_dev.start(
        head_profile=HEAD_PROFILE, head_topic_id=head, origin_key=origin, title=title, instruction=instruction, **values))


async def topic_of(env, topic_id):
    return await env.ok(await env.get(f"/topics/{topic_id}"))


def dev_events(env, seq, head):
    return [e for e in env.runtime.bus.replay_after(seq)
            if e.type == "topic.updated" and e.data["topic"]["id"] == head and e.data["reason"] == "status"]


def job_row(env, head):
    return env.runtime.store.one("SELECT * FROM studio_jobs WHERE head_topic_id = ?", (head,))


async def head_request(env, head, text="개발을 닫아 줘"):
    sent = await send(env, head, text, to=[HEAD_PROFILE])
    await env.idle()
    return sent["message"]["id"]


@pytest.mark.parametrize("case", ["missing", "before_start", "before_delivery", "wrong_room", "not_user",
                                  "cleared", "no_delivery", "no_link", "wrong_recipient", "not_to_head",
                                  "invalid_first", "link_changed", "missing_first_delivery"])
@async_test
async def test_close_needs_original_delivery(hermes_home, tmp_path, monkeypatch, case):
    """이전 판에서 접수 기록이 사라진 글. 이관 후 B가 연결돼도 원래 글의 순서는 그대로다."""
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        a = await start(service, head, origin)
        await env.idle()
        await settle(env)
        store = env.runtime.store
        other = (await new_topic(env))[1]
        new_origin = await head_request(env, head, "B 개발을 시작해 줘") if case == "before_delivery" else None
        if case in ("before_start", "before_delivery"):
            request = await head_request(env, head)
        store.run("UPDATE studio_jobs SET head_topic_id=? WHERE topic_id=?", (other, a["topic_id"]))
        b = await start(service, head, new_origin or await head_request(env, head, "B 개발을 시작해 줘"))
        await env.idle()
        await settle(env)
        if case in ("before_start", "before_delivery"):
            # 원래 전달은 B보다 앞서지만 재전달은 B보다 뒤다.
            store.run("""INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,topic_session,state,created_at)
                         SELECT 'retry',message_id,topic_id,project_id,recipient_profile,topic_session,state,created_at
                         FROM deliveries WHERE message_id=?""", (request,))
        elif case == "missing":
            request = "unknown_request"
        elif case == "not_to_head":
            request = (await send(env, head, "개발을 닫아 줘", to=[LEAD]))["message"]["id"]
            await env.idle()
        else:
            request = await head_request(env, other if case == "wrong_room" else head)
            if case == "not_user":
                store.run("UPDATE messages SET written_by='system' WHERE id=?", (request,))
            if case == "cleared":
                store.run("UPDATE messages SET cleared=1 WHERE id=?", (request,))
            if case == "no_delivery":
                store.run("UPDATE deliveries SET head_wake='wake' WHERE message_id=?", (request,))
            if case == "wrong_recipient":
                store.run("UPDATE deliveries SET recipient_profile=? WHERE message_id=?", (LEAD, request))
            if case == "no_link":
                store.run("UPDATE studio_jobs SET decisions=json_remove(decisions,'$.links') WHERE topic_id=?", (b["topic_id"],))
            if case == "invalid_first":
                store.run("UPDATE messages SET cleared=1 WHERE topic_id=? AND seq=1", (b["topic_id"],))
            if case == "link_changed":
                store.run("UPDATE studio_jobs SET decisions=json_set(decisions,'$.links[0]',?), head_origin=? WHERE topic_id=?",
                          (origin, origin, b["topic_id"]))
            if case == "missing_first_delivery":
                store.run("UPDATE deliveries SET created_at='2099-01-01T00:00:00Z' WHERE message_id=?", (request,))

        def rows():
            return [dict(row) for row in store.all(
                "SELECT topic_id,archived,revision,head_topic_id FROM studio_jobs ORDER BY job_id")]

        before, stopped = rows(), []
        monkeypatch.setattr(jobs, "_stop_answer", lambda job: stopped.append(job["topic_id"]))
        for fields in ({}, dict(force=True), dict(force=True, topic_id=b["topic_id"])):
            with pytest.raises(ApiError):
                await asyncio.to_thread(service.head_dev.close, head_topic_id=head, origin_key=request, **fields)
        assert rows() == before and not stopped
        if case in ("before_start", "before_delivery", "missing"):
            fresh = await asyncio.to_thread(service.head_dev.close, head_topic_id=head, origin_key=await head_request(env, head))
            assert fresh["closed"] and fresh["topic_id"] == b["topic_id"] and stopped == [b["topic_id"]]


@pytest.mark.parametrize("late", [False, True])
@async_test
async def test_close_checks_relinked_job(hermes_home, tmp_path, late):
    """기존 개발을 다시 연결할 때 원문은 앞섰어도 팀장에게 새 지시를 보내기 전의 닫기는 거절한다."""
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        a = await start(service, head, origin)
        await env.idle()
        await settle(env)
        other = (await new_topic(env))[1]
        env.runtime.store.run("UPDATE studio_jobs SET head_topic_id=NULL WHERE topic_id=?", (a["topic_id"],))
        tell = await head_request(env, other, "이 개발을 이어 가 줘")
        if not late:
            request = await head_request(env, other)
        await asyncio.to_thread(service.head_dev.tell, head_profile=HEAD_PROFILE, head_topic_id=other, origin_key=tell,
                                topic_id=a["topic_id"], instruction="검토를 이어가 주세요")
        await env.idle()
        await settle(env)
        if not late:
            with pytest.raises(ApiError):
                await asyncio.to_thread(service.head_dev.close, head_topic_id=other, origin_key=request, force=True)
            assert job_row(env, other)["topic_id"] == a["topic_id"]
        result = await asyncio.to_thread(service.head_dev.close, head_topic_id=other, origin_key=await head_request(env, other))
        assert result["closed"] and result["topic_id"] == a["topic_id"]


@pytest.mark.parametrize("trace", [True, False])
@async_test
async def test_close_without_receipt_after_reopening_mock_db(hermes_home, tmp_path, trace):
    async with make_env(hermes_home) as env:
        service, _ = await attached(env, tmp_path)
        head, origin = await asked(env)
        a = await start(service, head, origin)
        await env.idle()
        await settle(env)
        stale = await head_request(env, head)
        moved = (await new_topic(env))[1]
        env.runtime.store.run("UPDATE studio_jobs SET head_topic_id=? WHERE topic_id=?", (moved, a["topic_id"]))
        if trace:
            # 이관이 남기는 이전·다음 주제와 팀장 대화의 연결을 모의 DB에만 재현한다.
            env.runtime.store.run("INSERT INTO meta(key,value) VALUES (?,?),(?,?),(?,?)",
                                  ("continuity.next:" + head, moved, "continuity.source:" + moved, head,
                                   "continuity.lead:" + head, a["topic_id"]))
        b = await start(service, head, await head_request(env, head, "B를 시작해 줘"))
        await env.idle()
        await settle(env)

    async with make_env(hermes_home) as env:
        service, _ = await attached(env, tmp_path)
        for force in (False, True):
            with pytest.raises(ApiError):
                await asyncio.to_thread(service.head_dev.close, head_topic_id=head, origin_key=stale, force=force)
        assert job_row(env, head)["topic_id"] == b["topic_id"]
        assert job_row(env, moved)["topic_id"] == a["topic_id"]
        if not trace:
            with pytest.raises(ApiError):
                await asyncio.to_thread(service.head_dev.close, head_topic_id=moved,
                                        origin_key=await head_request(env, moved), force=True)
            assert job_row(env, moved)["topic_id"] == a["topic_id"]
            return
        for room, target in ((head, b), (moved, a)):
            result = await asyncio.to_thread(service.head_dev.close, head_topic_id=room,
                                             origin_key=await head_request(env, room))
            assert result["closed"] and result["topic_id"] == target["topic_id"]


@pytest.mark.parametrize("other", [False, True])
@async_test
async def test_close_from_real_answering_turn(hermes_home, tmp_path, other):
    async with make_env(hermes_home) as env:
        service, _ = await attached(env, tmp_path)
        head, origin = await asked(env)
        a = await start(service, head, origin)
        await env.idle()
        await settle(env)
        old = await head_request(env, head)
        moved = (await new_topic(env))[1]
        env.runtime.store.run("UPDATE studio_jobs SET head_topic_id=? WHERE topic_id=?", (moved, a["topic_id"]))

        async def invoke(room, text, **command):
            gate = Gate()
            before = len(turns(env, HEAD_PROFILE))
            env.fake.script(HEAD_PROFILE, Wait(gate), Complete(text="확인했습니다"))
            try:
                await send(env, room, text, to=[HEAD_PROFILE])
                await wait_for(lambda: len(turns(env, HEAD_PROFILE)) > before)
                session = turns(env, HEAD_PROFILE)[-1]["session"]
                out = await asyncio.to_thread(tool, session, HEAD_PROFILE, **command)
                assert out["ok"], out
            finally:
                gate.open()
            await env.idle()
            await settle(env)
            return out["rows"][0]

        b = await invoke(head, "B 개발을 시작해 줘", action="dev_start", title="B", instruction="테스트 계획을 검토해 주세요")
        with pytest.raises(ApiError):
            await asyncio.to_thread(service.head_dev.close, head_topic_id=head, origin_key=old, force=True)
        assert job_row(env, head)["topic_id"] == b["topic_id"]
        fields = dict(topic_id=b["topic_id"]) if other else {}
        out = await invoke(moved if other else head, "B 개발을 닫아 줘", action="dev_close", **fields)
        assert out["closed"] and out["topic_id"] == b["topic_id"]
        assert job_row(env, head) is None
        assert job_row(env, moved)["topic_id"] == a["topic_id"]


@pytest.mark.parametrize("case", ["running", "question", "approval", "dirty", "commit", "pushing", "checking",
                                  "held", "worker", "push_flow", "bad_tabs", "offline", "unknown", "no_archive", "secret",
                                  "secret_pair", "outside", "missing"])
@async_test
async def test_close_guards(hermes_home, tmp_path, monkeypatch, case):
    from hejo_app.studio.development import git

    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        lead = (await start(service, head, origin))["topic_id"]
        await env.idle()
        await settle(env)
        store = env.runtime.store
        args = dict(head_topic_id=head, origin_key=await head_request(env, head), topic_id=lead)
        if case in ("secret", "secret_pair", "outside", "missing"):
            if case == "outside":
                await env.ok(await env.put(f"/head/scope/{LEAD}", {"managed": False}))
            elif case == "missing":
                args["topic_id"] = "absent"
            else:
                store.run("UPDATE topics SET secret=1 WHERE id=?", (lead if case == "secret" else head,))
            with pytest.raises(ApiError):
                await asyncio.to_thread(service.head_dev.close, force=True, **args)
            assert not job_row(env, head)["archived"]
            return

        store.run("UPDATE studio_jobs SET session='main', workspace='work', runtime='paseo' WHERE head_topic_id=?", (head,))
        if case == "pushing":
            jobs._pushing.add((SERVER, job_row(env, head)["job_id"]))
        if case == "checking":
            store.run("UPDATE studio_jobs SET push_state='unknown' WHERE head_topic_id=?", (head,))
        if case == "approval":
            proposal = dict(id="prop_1", kind="trial", title="검토", data={}, state="open")
            store.run("UPDATE studio_jobs SET proposals=? WHERE head_topic_id=?", (json.dumps([proposal]), head))
        port = jobs.connector
        port.snapshot = lambda _: dict(exists=True, status="running" if case == "running" else "idle")
        port.tabs = lambda *a, **kw: [dict(id="main", state="waiting", pending=int(case == "question"))]
        port.pending_questions = lambda _: []
        workflow = {"held": dict(id="flow", heldApproval={"id": 1}, phase="implement", status="paused"),
                    "worker": dict(id="flow", phase="implement", status="active"),
                    "push_flow": dict(id="flow", managedPush={"state": "checking"})}.get(case)
        port.flow_state = lambda _: dict(plugin="running", workflow=workflow)
        if case == "bad_tabs":
            port.tabs = lambda *a, **kw: [dict(id="main", state="waiting")]
        port.archived_of = lambda keys: {keys[0]: None if case == "no_archive" else False}
        attempts = []

        def archive(target):
            attempts.append(target)
            if case == "offline":
                raise OSError()

        port.archive = archive
        jobs.read_head = lambda *a: "b" * 40
        monkeypatch.setattr(git, "dirty", lambda _: case == "dirty")
        monkeypatch.setattr(jobs, "_address", lambda *_: "example.com")
        monkeypatch.setattr(jobs, "_there", lambda at: None if case == "unknown" else case != "commit")
        out = await asyncio.to_thread(service.head_dev.close, **args)
        assert not out["closed"] and out["reason"] and not job_row(env, head)["archived"]
        reasons = {"running": "세션 실행 중", "question": "질문 대기", "approval": "승인 대기",
                   "dirty": "커밋하지 않은 변경", "commit": "미푸시 커밋", "held": "사용자 결정 대기"}
        if case in reasons:
            assert out["reason"] == reasons[case]
        forced = await asyncio.to_thread(service.head_dev.close, force=True, **args)
        allowed = case in ("running", "question", "approval", "dirty", "commit", "held", "worker")
        assert forced["closed"] == bool(store.scalar("SELECT archived FROM studio_jobs WHERE topic_id=?", (lead,))) == allowed
        if case != "offline":
            assert len(attempts) == int(allowed)
        else:
            assert attempts


@pytest.mark.parametrize("remote", ["running", "unknown", "offline", "archived", "checking", "lost_reply", "busy", "moved"])
@async_test
async def test_close_rechecks_local_archive(hermes_home, tmp_path, monkeypatch, remote):
    """목록 갱신 전에 Paseo에서 보관이 풀리거나 확인이 끊기면 옛 표시로 성공하지 않는다."""
    from hejo_app.studio.development import git

    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        lead = (await start(service, head, origin))["topic_id"]
        await env.idle()
        await settle(env)
        store = env.runtime.store
        store.run("UPDATE studio_jobs SET session='main', workspace='work', runtime='paseo' WHERE topic_id=?", (lead,))
        port = jobs.connector
        attempts = []
        port.archived_of = lambda keys: {keys[0]: False}
        port.archive = attempts.append
        port.snapshot = lambda _: dict(exists=True, status="running")
        port.tabs = lambda *a, **kw: [dict(id="main", state="running", pending=0)]
        port.pending_questions = lambda _: []
        port.flow_state = lambda _: dict(plugin="running", workflow=None)
        jobs.read_head = lambda *a: "b" * 40
        monkeypatch.setattr(git, "dirty", lambda _: False)
        monkeypatch.setattr(jobs, "_address", lambda *_: "example.com")
        monkeypatch.setattr(jobs, "_there", lambda at: True)

        origins = {name: await head_request(env, head) for name in ("first", "fresh", "confirmed")}

        async def close(key, force=False):
            return await asyncio.to_thread(service.head_dev.close, head_topic_id=head, topic_id=lead,
                                           origin_key=origins[key], force=force)

        if remote == "lost_reply":
            def lost_reply(target):
                attempts.append(target)
                raise OSError()

            port.archive = lost_reply
            assert not (await close("first", force=True))["closed"]
            port.archive = attempts.append
            port.archived_of = lambda keys: {keys[0]: True}
            assert (await close("first", force=True))["closed"]
            port.archived_of = lambda keys: {keys[0]: False}
            assert not (await close("first", force=True))["closed"]
            assert attempts == [("workspace", "work")]
            return

        assert (await close("first", force=True))["closed"]
        assert attempts == [("workspace", "work")]

        def observed(keys):
            if remote == "offline":
                raise OSError()
            if remote == "moved":
                store.run("UPDATE studio_jobs SET workspace='new' WHERE topic_id=?", (lead,))
            return {keys[0]: None if remote == "unknown" else remote == "archived"}

        port.archived_of = observed
        if remote == "busy":
            job_id = store.scalar("SELECT job_id FROM studio_jobs WHERE topic_id=?", (lead,))
            with jobs._lock("job", SERVER, job_id):
                fresh = await asyncio.wait_for(close("fresh", force=True), timeout=3)
            assert not fresh["closed"] and fresh["reason"]
            assert len(attempts) == 1
            return
        if remote == "checking":
            store.run("UPDATE studio_jobs SET push_state='unknown' WHERE topic_id=?", (lead,))
        fresh = await close("fresh", force=remote != "running")
        assert fresh["closed"] is (remote == "archived"), fresh
        assert fresh["reason"]
        if remote == "running":
            assert fresh["reason"] == "세션 실행 중"
            assert not store.scalar("SELECT archived FROM studio_jobs WHERE topic_id=?", (lead,))
            assert not (await close("first", force=True))["closed"]
            assert (await close("confirmed", force=True))["closed"]
        if remote == "archived":
            assert fresh["reason"] == "이미 닫힘"
            port.archived_of = lambda keys: {keys[0]: False}
            assert not (await close("fresh", force=True))["closed"]
        assert len(attempts) == (2 if remote == "running" else 1)


@async_test
async def test_close_refusal_retry_cannot_archive_new_pair(hermes_home, tmp_path, monkeypatch):
    """A의 닫기 거절 → 다른 기기에서 A 보관 → B 시작 → 같은 사용자 글 재전달."""
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        lead = await start(service, head, origin)
        await env.idle()
        await settle(env)
        old = job_row(env, head)
        proposal = dict(id="prop_1", kind="trial", title="검토", data={}, state="open")
        env.runtime.store.run("UPDATE studio_jobs SET proposals=? WHERE job_id=?", (json.dumps([proposal]), old["job_id"]))
        args = dict(head_topic_id=head, origin_key=await head_request(env, head))
        refused = await asyncio.to_thread(service.head_dev.close, **args)
        assert not refused["closed"] and refused["reason"] == "승인 대기"
        await asyncio.to_thread(jobs.command, Caller(SERVER, frozenset({LEAD})), dict(
            command="archive", request_id="other_device", job_id=old["job_id"], revision=old["revision"]))
        new = await start(service, head, await head_request(env, head, "새 개발을 시작해 줘"))
        await env.idle()
        await settle(env)
        before = job_row(env, head)
        calls = []
        stop = jobs._stop_answer

        def observe(job):
            calls.append(job["job_id"])
            stop(job)

        monkeypatch.setattr(jobs, "_stop_answer", observe)
        for force in (False, True):
            retry = await asyncio.to_thread(service.head_dev.close, force=force, **args)
            assert retry["topic_id"] == lead["topic_id"] and retry["closed"] and not calls
        after = job_row(env, head)
        assert after["topic_id"] == new["topic_id"] and not after["archived"]
        assert after["revision"] == before["revision"]


@pytest.mark.parametrize("case", ["secret", "history", "missing", "success_expired"])
@async_test
async def test_close_missing_binding_never_selects_new_pair(hermes_home, tmp_path, case):
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        store = env.runtime.store

        async def close(key=None, **fields):
            if key is None:
                key = original
            return await asyncio.to_thread(service.head_dev.close, head_topic_id=head, origin_key=key, **fields)

        if case == "missing":
            original = await head_request(env, head)
            with pytest.raises(ApiError):
                await close()
        else:
            lead = await start(service, head, origin)
            await env.idle()
            await settle(env)
            old = job_row(env, head)
            original = await head_request(env, head)
            if case == "secret":
                store.run("UPDATE topics SET secret=1 WHERE id=?", (lead["topic_id"],))
                with pytest.raises(ApiError) as error:
                    await close()
                assert lead["title"] not in str(error.value) and lead["topic_id"] not in str(error.value)
                store.run("UPDATE topics SET secret=0 WHERE id=?", (lead["topic_id"],))
            elif case == "history":
                proposal = dict(id="prop_1", kind="trial", title="검토", data={}, state="open")
                store.run("UPDATE studio_jobs SET proposals=? WHERE job_id=?", (json.dumps([proposal]), old["job_id"]))
                assert not (await close())["closed"]
                for i in range(201):
                    assert not (await close(await head_request(env, head)))["closed"]
            else:
                assert (await close())["closed"]
                store.run("UPDATE studio_jobs SET commands='{}' WHERE job_id=?", (old["job_id"],))
            if case != "success_expired":
                await asyncio.to_thread(jobs.command, Caller(SERVER, frozenset({LEAD})), dict(
                    command="archive", request_id="other_device", job_id=old["job_id"], revision=old["revision"]))
        new = await start(service, head, await head_request(env, head, "새 개발을 시작해 줘"))
        await env.idle()
        await settle(env)
        before = job_row(env, head)
        for fields in ({}, dict(force=True, topic_id=new["topic_id"])):
            with pytest.raises(ApiError):
                await close(**fields)
        assert job_row(env, head)["revision"] == before["revision"]
        fresh = await close(await head_request(env, head))
        assert fresh["closed"] and fresh["topic_id"] == new["topic_id"]


@pytest.mark.parametrize("other", [False, True])
@async_test
async def test_close_review_and_restore_or_restart(hermes_home, tmp_path, other):
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, origin = await asked(env)
        lead = await start(service, head, origin)
        await env.idle()
        await settle(env)
        here = (await new_topic(env))[1] if other else head
        args = dict(head_topic_id=here, origin_key=await head_request(env, here), topic_id=lead["topic_id"] if other else None)
        seq = env.runtime.bus.last_seq
        result = await asyncio.to_thread(service.head_dev.close, **args)
        assert result["closed"] and result["flight"] == lead["flight"] and result["title"] == lead["title"]
        await settle(env)
        assert dev_events(env, seq, head)[-1].data["topic"]["dev_link"] is None
        assert (await topic_of(env, head))["dev_link"] is None
        row = env.runtime.store.one("SELECT * FROM studio_jobs WHERE topic_id=?", (lead["topic_id"],))
        assert row["archived"] and row["session"] is None
        assert (await asyncio.to_thread(service.head_dev.close, **args))["closed"]
        assert env.runtime.store.scalar("SELECT revision FROM studio_jobs WHERE job_id=?", (row["job_id"],)) == row["revision"]
        if other:
            again = await asyncio.to_thread(service.head_dev.close, **dict(args, origin_key=await head_request(env, here)))
            assert again["closed"] and again["reason"] == "이미 닫힘"
            await asyncio.to_thread(jobs.command, Caller(SERVER, frozenset({LEAD})), dict(
                command="unarchive", request_id="restore1", job_id=row["job_id"], revision=row["revision"]))
            assert (await topic_of(env, head))["dev_link"] is None
            candidates = await asyncio.to_thread(service.head_dev.jobs, head)
            assert any(c["topic_id"] == lead["topic_id"] and not c["linked"] for c in candidates)
        else:
            new = await start(service, head, await head_request(env, head, "새 개발을 시작해 줘"))
            assert new["created"]
            retry = await asyncio.to_thread(service.head_dev.close, **args)
            assert retry["closed"] and retry["topic_id"] == lead["topic_id"]
            await asyncio.to_thread(jobs.command, Caller(SERVER, frozenset({LEAD})), dict(
                command="unarchive", request_id="restore1", job_id=row["job_id"], revision=row["revision"]))
            retry = await asyncio.to_thread(service.head_dev.close, force=True, **args)
            assert not retry["closed"] and retry["topic_id"] == lead["topic_id"]
            with pytest.raises(ApiError):
                await asyncio.to_thread(service.head_dev.close, force=True, **dict(args, topic_id=new["topic_id"]))
            assert (await topic_of(env, head))["dev_link"]["topic_id"] == new["topic_id"]


def mark_landed(env, head):
    """원격에서 확인하고 푸시 완료로 적은 작업 행."""
    seen = dict(target="public", repository="0" * 64, remote="origin", address_sha256="0" * 64, branch="main", commit="a" * 40)
    env.runtime.store.run("""UPDATE studio_jobs SET state = 'completed', push_state = 'pushed', last_push = ?, landed = ?
        WHERE head_topic_id = ?""", (json.dumps({"commit": seen["commit"]}), json.dumps(seen), head))


@async_test
async def test_head_start_reaches_the_lead_and_the_head_topic_shows_the_pair(hermes_home, tmp_path):
    """AC-01·06·07: 헤드의 창구로 맡기면 팀장 대화 주제 하나에 글 하나가 가고, 헤드 주제 응답과 갱신 이벤트에 짝이 실린다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        assert env.runtime.head.ops.dev() is service.head_dev              # 헤드 도구는 늦게 붙은 창구를 찾는다
        _pid, head = await new_topic(env, title="관제실")
        assert (await topic_of(env, head))["dev_link"] is None
        seq = env.runtime.bus.last_seq
        before = await messages(env, head)

        row = await start(service, head)
        await env.idle()
        await settle(env)

        lead_topic = await topic_of(env, row["topic_id"])
        assert row == {"topic_id": lead_topic["id"], "title": "글자 크기 고치기", "created": True,
                       "flight": lead_topic["flight_code"], "start": DEFAULTS}
        users = env.runtime.store.all("SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'user'", (lead_topic["id"],))
        assert len(users) == 1 and HEAD_MARK in users[0]["text"] and users[0]["text"].endswith("설정 창 글자를 키워 주세요")
        link = (await topic_of(env, head))["dev_link"]
        assert link == {"job_id": job_row(env, head)["job_id"], "topic_id": lead_topic["id"], "flight": lead_topic["flight_code"],
                        "title": "글자 크기 고치기", "lead": LEAD, "attention": None, "stage": "intake", "status": "boarding",
                        "hold": None}
        assert lead_topic["dev_link"] is None
        events = dev_events(env, seq, head)
        assert events and events[-1].data["topic"]["dev_link"] == link
        assert events[-1].data["takeoff"] is False and events[-1].data["previous_status"] == events[-1].data["topic"]["status"]
        assert await messages(env, head) == before                          # 헤드 주제에는 글도 턴도 생기지 않는다

        listed = await asyncio.to_thread(service.head_dev.jobs, head)
        assert [(r["topic_id"], r["flight"], r["linked"], r["status"]) for r in listed] == [
            (lead_topic["id"], lead_topic["flight_code"], True, "boarding")]
        # 같은 글의 재시도는 같은 작업이고, 같은 헤드 주제의 다른 글로는 새 개발을 만들지 못한다(1:1).
        assert (await start(service, head))["topic_id"] == lead_topic["id"]
        try:
            await start(service, head, origin="msg_2", title="다른 개발")
            raise AssertionError("두 번째 개발이 만들어졌다")
        except ApiError as exc:
            assert exc.status == 409
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM studio_jobs") == 1


@async_test
async def test_start_values_are_settled_before_anything_is_made(hermes_home, tmp_path):
    """계약 1.9.1절 **시작**: 쓸 수 없는 모델과 읽지 못한 목록은 이유와 표시를 붙여 거절하고 작업·주제·글을 만들지 않는다.
    객체는 그 개발에서만 바뀌고 기본값은 그대로다. `false`면 시작할 값이 없다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        store = env.runtime.store
        _pid, head = await new_topic(env, title="관제실")

        def made():
            return [store.scalar(f"SELECT COUNT(*) FROM {table}") for table in ("studio_jobs", "topics", "messages")]

        async def refusal(**values):
            before = made()
            with pytest.raises(ApiError) as caught:
                await start(service, head, **values)
            assert made() == before and caught.value.details["head"] == "start"
            return caught.value.status, caught.value.message

        status, message = await refusal(start={"plan": {"model": "example-model", "thinking": "high"}})
        assert status == 400 and "example-model" in message
        service.dev_defaults.models = lambda provider: []
        assert (await refusal())[0] == 503
        service.dev_defaults.models = MODELS.__getitem__

        review = {"provider": "claude", "model": "claude-opus-5-6", "thinking": "high"}
        assert (await start(service, head, start={"review": review}))["start"] == {**DEFAULTS, "review": review}
        assert service.dev_defaults.get() == {"values": DEFAULTS, "revision": 0}
        _pid2, other = await new_topic(env, title="관제실 2", name="프로젝트 2")
        assert (await start(service, other, origin="msg_2", start=False))["start"] is None


@async_test
async def test_decision_wait_and_landing_reach_pending_and_events(hermes_home, tmp_path):
    """AC-18·23: 결정 대기는 `card_topics`와 이벤트로, 푸시 반영은 DEPARTED·landed로 보인다(작업 행의 값만 읽는다)."""
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        pid, head = await new_topic(env, title="관제실")
        await start(service, head)
        await env.idle()
        store = env.runtime.store
        job_id = job_row(env, head)["job_id"]
        assert (await env.ok(await env.get("/pending")))["card_topics"] == []

        seq = env.runtime.bus.last_seq
        store.run("UPDATE studio_jobs SET head_view = ? WHERE job_id = ?",
                  (json.dumps({"attention": "start", "stage": "plan", "failed": False}), job_id))
        await asyncio.to_thread(jobs._notify, head)                         # 작업 스레드가 커밋 뒤에 부르는 알림
        await settle(env)
        topic = await topic_of(env, head)
        assert (topic["dev_link"]["attention"], topic["dev_link"]["stage"], topic["dev_link"]["status"]) == ("start", "plan", "paging")
        assert (await env.ok(await env.get("/pending")))["card_topics"] == [
            {"project_id": pid, "topic_id": head, "created_at": topic["created_at"]}]
        assert dev_events(env, seq, head)[-1].data["topic"]["dev_link"] == topic["dev_link"]

        store.run("UPDATE studio_jobs SET state = 'completed', push_state = 'pushed' WHERE job_id = ?", (job_id,))
        assert (await topic_of(env, head))["dev_link"] is None              # 원격에서 확인한 기록이 없는 옛 완료는 반영이 아니다
        mark_landed(env, head)
        landed = (await topic_of(env, head))["dev_link"]
        assert (landed["attention"], landed["stage"], landed["status"]) == (None, "landed", "departed")
        assert (await env.ok(await env.get("/pending")))["card_topics"] == []
        store.run("UPDATE studio_jobs SET push_state = NULL WHERE job_id = ?", (job_id,))
        assert (await topic_of(env, head))["dev_link"] is None              # 푸시 없이 완료 처리한 짝은 기본 모양이다


@async_test
async def test_deleting_either_topic_ends_the_pair(hermes_home, tmp_path):
    """AC-05·19: 헤드 주제를 지우면 작업은 남고 짝만 풀린다. 팀장 대화 주제가 사라진 짝은 대기로 세지 않는다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        store = env.runtime.store
        _pid, head = await new_topic(env, title="관제실")
        await start(service, head)
        await env.idle()
        job_id = job_row(env, head)["job_id"]
        assert await env.ok(await env.delete(f"/topics/{head}")) == {"id": head, "deleted": True}
        row = store.one("SELECT head_topic_id, head_view, head_hold, state FROM studio_jobs WHERE job_id = ?", (job_id,))
        assert tuple(row) == (None, None, None, "active")
        # 풀린 작업은 다른 헤드 주제의 후보다.
        _pid2, other = await new_topic(env, title="관제실 2", name="프로젝트 2")
        listed = await asyncio.to_thread(service.head_dev.jobs, other)
        assert [r["linked"] for r in listed] == [False]

        _pid3, third = await new_topic(env, title="관제실 3", name="프로젝트 3")
        lead = (await start(service, third, origin="msg_3", title="둘째 개발"))["topic_id"]
        await env.idle()
        store.run("UPDATE studio_jobs SET head_view = ? WHERE head_topic_id = ?",
                  (json.dumps({"attention": "push", "stage": "push", "failed": False}), third))
        assert JobService.head_waits(store.conn) == [third]
        store.run("DELETE FROM topics WHERE id = ?", (lead,))               # 'AI 개발실' 프로젝트를 지운 것과 같은 결과
        assert (await topic_of(env, third))["dev_link"] is None
        assert JobService.head_waits(store.conn) == []
        assert (await env.ok(await env.get("/pending")))["card_topics"] == []


@async_test
async def test_deleting_the_lead_topic_clears_the_head_topic_at_once(hermes_home, tmp_path):
    """AC-19: 팀장 대화 주제(와 그 작업)를 지우면 헤드 주제의 짝이 사라졌다는 갱신 이벤트가 바로 나간다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        _pid, head = await new_topic(env, title="관제실")
        lead = (await start(service, head))["topic_id"]
        await env.idle()
        await settle(env)
        assert (await topic_of(env, head))["dev_link"] is not None
        seq = env.runtime.bus.last_seq
        assert await env.ok(await env.delete(f"/topics/{lead}")) == {"id": lead, "deleted": True}
        await settle(env)
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM studio_jobs") == 0
        events = dev_events(env, seq, head)
        assert events and events[-1].data["topic"]["dev_link"] is None
        assert (await topic_of(env, head))["dev_link"] is None


async def listed(env, pid, flt):
    page = await env.ok(await env.get(f"/projects/{pid}/topics?filter={flt}"))
    return [t["id"] for t in page["items"]], page["counts"]


@async_test
async def test_topic_with_an_unlanded_pair_is_listed_as_active(hermes_home, tmp_path):
    """AC-28: 반영 전인 짝이 있는 헤드 주제는 자신이 DEPARTED여도 ACTIVE 목록과 개수에 든다. 반영되면 DONE으로 돌아간다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        pid, head = await new_topic(env, title="관제실")
        assert (await topic_of(env, head))["status"] == "DEPARTED"
        assert await listed(env, pid, "done") == ([head], {"all": 1, "active": 0, "done": 1})

        await start(service, head)
        await env.idle()
        assert (await topic_of(env, head))["status"] == "DEPARTED"          # 주제 자신의 status는 그대로다
        assert await listed(env, pid, "active") == ([head], {"all": 1, "active": 1, "done": 0})
        assert (await listed(env, pid, "done"))[0] == []
        assert (await listed(env, pid, "all"))[0] == [head]

        mark_landed(env, head)
        assert (await topic_of(env, head))["dev_link"]["status"] == "departed"
        assert await listed(env, pid, "done") == ([head], {"all": 1, "active": 0, "done": 1})
        assert (await listed(env, pid, "active"))[0] == []


@async_test
async def test_deleting_the_project_of_the_lead_topic_clears_the_head_topic(hermes_home, tmp_path):
    """S3: 팀장 대화 주제가 든 프로젝트를 지우면 짝이 풀리고, 남는 헤드 주제에 갱신 이벤트가 나가며, 그 주제에서 새로 맡길 수 있다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        pid, head = await new_topic(env, title="관제실")
        lead = (await start(service, head))["topic_id"]
        await env.idle()
        await settle(env)
        lead_project = (await topic_of(env, lead))["project_id"]
        assert lead_project != pid
        seq = env.runtime.bus.last_seq

        assert await env.ok(await env.delete(f"/projects/{lead_project}")) == {"id": lead_project, "deleted": True}
        await settle(env)

        assert job_row(env, head) is None                                   # 유령 짝이 남지 않는다
        events = dev_events(env, seq, head)
        assert events and events[-1].data["topic"]["dev_link"] is None
        assert (await topic_of(env, head))["dev_link"] is None
        assert await listed(env, pid, "done") == ([head], {"all": 1, "active": 0, "done": 1})
        again = await start(service, head, origin="msg_2", title="다시 맡기기")
        assert again["created"] is True and again["topic_id"] != lead


@async_test
async def test_refused_instruction_to_a_candidate_leaves_no_pair(hermes_home, tmp_path):
    """S6: 후보에 보낸 지시가 확실히 거절되면(팀장 대화가 보관됨) 새로 맺은 짝이 남지 않고, 거절임이 상세에 표시된다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        _pid, first = await new_topic(env, title="관제실")
        lead = (await start(service, first))["topic_id"]
        await env.idle()
        await settle(env)
        assert await env.ok(await env.delete(f"/topics/{first}")) == {"id": first, "deleted": True}
        _pid2, head = await new_topic(env, title="관제실 2", name="프로젝트 2")
        await env.ok(await env.post(f"/topics/{lead}/archive"))

        try:
            await asyncio.to_thread(lambda: service.head_dev.tell(
                head_profile=HEAD_PROFILE, head_topic_id=head, origin_key="msg_9", instruction="이어서 해 주세요", topic_id=lead))
            raise AssertionError("보관된 팀장 대화로 지시가 갔다")
        except ApiError as exc:
            assert (exc.status, exc.code, exc.details.get("head")) == (409, "topic_archived", "refused")
        assert job_row(env, head) is None and (await topic_of(env, head))["dev_link"] is None


# -- 헤드 주제의 안내 글(계약 6절 **헤드가 맡긴 개발의 시작**의 알림) ----------------------------------------------------------------
STARTED = "맡긴 개발을 시작했습니다"


async def asked(env):
    """헤드가 사용자 글 하나에 답을 끝낸 헤드 주제. (헤드 주제, 사용자 글)."""
    env.fake.toolset_configured["hejo_head"] = True
    await appoint(env, HEAD_PROFILE)
    _pid, head = await new_topic(env, members=(HEAD_PROFILE, LEAD, "nova"), title="관제실")
    origin = (await send(env, head, "개발실에서 빌드번호 확인해 줘", to=[HEAD_PROFILE]))["message"]["id"]
    await env.idle()
    return head, origin


def deliveries(env):
    return env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries")


@async_test
async def test_head_notice_is_written_once_and_makes_no_turn(hermes_home):
    """같은 사건의 글은 한 번만 들어가고, 헤드가 쓴 전달 없는 글로 보이며, 헤드의 전달과 차례는 생기지 않는다."""
    async with make_env(hermes_home) as env:
        head, _origin = await asked(env)
        desk, bus = env.runtime.service.head_desk, env.runtime.bus
        before, turned, seq = await messages(env, head), len(turns(env, HEAD_PROFILE)), bus.last_seq

        made = desk.notice(head, "job_1:started", STARTED)
        assert [desk.notice(head, "job_1:started", text) for text in (STARTED, "다른 글")] == [made, made]
        await env.idle()

        *old, added = await messages(env, head)
        assert old == before
        assert (added["id"], added["author_kind"], added["author_profile"], added["delivery_id"], added["state"], added["text"]) == (
            made, "agent", HEAD_PROFILE, None, "completed", STARTED)
        assert [e.data for e in bus.replay_after(seq) if e.type == "message.created"] == [
            {"topic_id": head, "message": added, "deliveries": []}]
        assert (deliveries(env), len(turns(env, HEAD_PROFILE))) == (1, turned)
        assert (await topic_of(env, head))["status"] == "DEPARTED"

        other = desk.notice(head, "job_1:stopped", "맡긴 개발을 시작하지 못했습니다")
        assert other != made and [m["id"] for m in await messages(env, head)][-2:] == [made, other]
        await env.ok(await env.post(f"/topics/{head}/archive"))
        assert desk.notice(head, "job_1:started", STARTED) == made          # 이미 넣은 글은 주제가 닫힌 뒤에도 같은 id다


@async_test
async def test_head_notice_during_an_answer_leaves_the_answer_alone(hermes_home):
    """맡긴 턴의 답을 쓰는 중에 시작을 알려도 그 답은 하던 대로 끝나고 다음 글도 헤드에게 간다."""
    async with make_env(hermes_home) as env:
        head, _origin = await asked(env)
        gate = Gate()
        env.fake.script(HEAD_PROFILE, Wait(gate), Complete(text="맡겼습니다"))
        await send(env, head, "개발실에 맡겨 줘", to=[HEAD_PROFILE])
        await wait_for(lambda: len(turns(env, HEAD_PROFILE)) == 2)
        made = env.runtime.service.head_desk.notice(head, "job_1:started", STARTED)
        gate.open()
        await env.idle()
        assert {(m["text"], m["state"]) for m in (await messages(env, head))[-2:]} == {
            ("맡겼습니다", "completed"), (STARTED, "completed")} and made
        await send(env, head, "고마워")
        await env.idle()
        assert len(turns(env, HEAD_PROFILE)) == 3


@asynccontextmanager
async def answering(home):
    """헤드가 "지금 뭐가 남았어?"에 답하는 중인 헤드 주제. `ship`은 그 답에서 푸시를 요청하고 (도구 결과, 묶인 글의 (id, 순번))을 준다."""
    async with make_env(home) as env:
        head, _origin = await asked(env)
        requests = []
        ship = SimpleNamespace(ask=lambda turn, do, approval_id: requests.append((turn.message_id, turn.seq)) or WAITING)
        env.runtime.service.head_dev = HeadDev(SimpleNamespace(studio_jobs=SimpleNamespace(ship=ship)))
        gate = Gate()
        env.fake.script(HEAD_PROFILE, Wait(gate), Complete(text="네"))
        env.fake.script(HEAD_PROFILE, Complete(text="다음 답"))

        async def write(text, **mode):
            body = {"text": text, "to": [HEAD_PROFILE], **mode}
            return (await env.ok(await env.post(f"/topics/{head}/messages", body), 201))["message"]

        async def ship_from_the_answer():
            session, before = turns(env, HEAD_PROFILE)[-1]["session"], len(requests)
            command = dict(action="dev_ship", do="push", approval_id="apr_example_1")
            out = await asyncio.to_thread(tool, session, HEAD_PROFILE, **command)
            return out, requests[-1] if len(requests) > before else None

        def sent(message):
            return env.runtime.store.scalar("SELECT started_at FROM deliveries WHERE message_id = ?", (message["id"],)) is not None

        def taken(message):
            """Hermes가 그 글을 받았고 엔진이 끼워 넣기를 마쳤다. `started_at`은 보내기 직전에 적히므로 받았다는 뜻이 아니다."""
            delivery = env.runtime.store.scalar("SELECT id FROM deliveries WHERE message_id = ?", (message["id"],))
            received = any(call["text"] == message["text"] for call in env.fake.calls_of("steer"))
            return received and delivery not in env.runtime.engine._steer_pending

        first = await write("지금 뭐가 남았어?")
        await wait_for(lambda: len(turns(env, HEAD_PROFILE)) == 2)
        try:
            yield SimpleNamespace(env=env, first=first, write=write, ship=ship_from_the_answer, sent=sent, taken=taken)
        finally:
            gate.open()
        await env.idle()


async def ship_while(env, ship, meanwhile, *, bound=False):
    """`dev_ship`을 부르고, 묶을 글을 찾기 바로 앞(`bound`면 찾은 바로 뒤)에서 멈춘 사이 `meanwhile`을 한 뒤 마저 돌린다. (`ship`의 결과,
    `meanwhile`의 결과)."""
    mem = env.runtime.head.mem
    look, there, go = mem.bound_message, threading.Event(), threading.Event()

    def paused(delivery_id):
        found = look(delivery_id) if bound else None
        there.set()
        assert go.wait(30)
        return found if bound else look(delivery_id)

    mem.bound_message = paused
    call = asyncio.create_task(ship())
    try:
        await wait_for(there.is_set)
        made = await meanwhile()
    finally:
        go.set()
        out = await call
        mem.bound_message = look
    return out, made


@async_test
async def test_a_push_request_is_bound_to_the_text_being_answered(hermes_home):
    """AC-P9: 끼워 넣은 글이 없으면 답하고 있는 글에 묶인다. 뒤에 줄 선 글에는 묶이지 않는다."""
    async with answering(hermes_home) as a:
        await a.write("줄 선 글")
        out, bound = await a.ship()
        assert out["ok"] is True and bound == (a.first["id"], a.first["seq"])


@async_test
async def test_a_cancellation_steered_in_after_dev_ship_began_is_not_its_basis(hermes_home):
    """헤드가 앞 글에 답하며 `dev_ship`을 부른 뒤, 묶을 글을 찾기 전에 온 취소 글을 Hermes가 받았다. 헤드가 읽지 못한 글이다."""
    async with answering(hermes_home) as a:
        async def cancel():
            made = await a.write("아니, 푸시하지 마", mode="steer")
            await wait_for(lambda: a.taken(made))

        result, _ = await ship_while(a.env, a.ship, cancel)
        assert result == ({"ok": False, "error": DEV_SHIP_STEERING}, None)


@async_test
async def test_a_text_steered_in_after_the_binding_leaves_the_request_as_it_was(hermes_home):
    """묶을 글을 정한 뒤에 온 글은 요청을 바꾸지 않는다: 헤드가 읽은 앞 글에 묶인 채 간다."""
    async with answering(hermes_home) as a:
        async def cancel():
            made = await a.write("아니, 푸시하지 마", mode="steer")
            await wait_for(lambda: a.taken(made))

        (out, bound), _ = await ship_while(a.env, a.ship, cancel, bound=True)
        assert out["ok"] is True and bound == (a.first["id"], a.first["seq"])
        assert await a.ship() == ({"ok": False, "error": DEV_SHIP_STEERING}, None)


@async_test
async def test_a_push_request_is_refused_before_and_after_hermes_takes_the_steered_text(hermes_home):
    """Hermes가 받기 전에도, 받은 뒤에도 헤드가 읽었는지는 알 수 없다: 그 글에도 앞 글에도 묶지 않고 거절한다."""
    async with answering(hermes_home) as a:
        steer, sending, answer = a.env.fake.steer, threading.Event(), threading.Event()

        def slow(session, text, files, mark):  # 보냈지만 Hermes가 아직 받지 않았다
            mark()
            sending.set()
            assert answer.wait(5)
            steer(session, text, files)

        a.env.fake.steer = slow
        cancel = await a.write("아니, 푸시하지 마", mode="steer")
        try:
            await wait_for(sending.is_set)
            assert a.sent(cancel) and not a.taken(cancel)
            assert await a.ship() == ({"ok": False, "error": DEV_SHIP_STEERING}, None)
        finally:
            answer.set()
        await wait_for(lambda: a.taken(cancel))
        assert await a.ship() == ({"ok": False, "error": DEV_SHIP_STEERING}, None)


@pytest.mark.parametrize("error", [HermesError("거부됨"), HermesUnavailable("응답 시간 초과"), RuntimeError("뜻밖의 오류")],
                         ids=["rejected", "no_answer", "unexpected"])
@async_test
async def test_a_push_request_is_refused_when_hermes_did_not_say_it_took_the_text(hermes_home, error):
    """Hermes가 거절했거나 답을 듣지 못한 글이 있어도 같다. 사용자가 그 답에 한 말이 있는데 앞 글로 대신 묶지 않는다."""
    async with answering(hermes_home) as a:
        tried, steer = threading.Event(), a.env.fake.steer

        def lost(*args):
            tried.set()
            steer(*args)

        a.env.fake.steer, a.env.fake.steer_error = lost, error
        await a.write("아니, 푸시하지 마", mode="steer")
        await wait_for(lambda: tried.is_set() and not a.env.runtime.engine._steer_pending)
        assert await a.ship() == ({"ok": False, "error": DEV_SHIP_STEERING}, None)


@pytest.mark.parametrize("case", ["no_topic", "topic_deleted", "topic_archived", "head_cleared", "head_changed"])
@async_test
async def test_head_notice_without_a_place_writes_nothing(hermes_home, case):
    """넣을 곳이 없으면 예외 없이 `None`이다: 부르는 개발 작업의 감시가 멈추지 않는다."""
    async with make_env(hermes_home) as env:
        head, _origin = await asked(env)
        topic = head
        if case == "no_topic":
            topic = "topic_none"
        elif case == "topic_deleted":
            await env.ok(await env.delete(f"/topics/{head}"))
        elif case == "topic_archived":
            await env.ok(await env.post(f"/topics/{head}/archive"))
        else:
            await appoint(env, "" if case == "head_cleared" else "nova")
        store, bus = env.runtime.store, env.runtime.bus
        before, seq = store.scalar("SELECT COUNT(*) FROM messages"), bus.last_seq
        assert env.runtime.service.head_desk.notice(topic, "job_1:started", STARTED) is None
        assert store.scalar("SELECT COUNT(*) FROM messages") == before and bus.last_seq == seq


# -- 개발 결과의 보고(계약 6절 **끝남 알림**, **위임과 자동 보고**의 개발 결과) ------------------------------------------------------
NOTICE = "[개발 알림] 맡긴 확인이 끝났습니다"
ANSWER = "빌드번호는 42입니다"


class Stopped(Exception):
    """그 지점에서 서버가 꺼진 것을 흉내 낸다."""


async def entrusted(env, tmp_path):
    """헤드가 사용자 글에 답하며 개발을 맡겼고 팀장의 첫 답까지 끝난 상태. (헤드 주제, 사용자 글, 팀장 대화 주제)."""
    service, _jobs = await attached(env, tmp_path)
    head, origin = await asked(env)
    lead = (await start(service, head, origin=origin))["topic_id"]
    await env.idle()
    return head, origin, lead


async def appoint(env, profile):
    revision = (await env.ok(await env.get("/head")))["revision"]
    await env.ok(await env.put("/head", {"profile": profile, "revision": revision}))


async def ended(env, lead, head, origin, key="ended_1"):
    """개발 작업 서비스의 감시처럼 작업 스레드에서 끝남 알림을 보낸다."""
    chat = env.runtime.service.studio_chat
    await asyncio.to_thread(lambda: chat.send_ended(lead, LEAD, NOTICE, key, head_topic_id=head, head_message_id=origin))


def notices(env, lead):
    return env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ? AND author_kind = 'user' AND text = ?",
                                    (lead, NOTICE))


def told(env):
    """헤드가 받은 보고 글들."""
    return [t["text"] for t in turns(env, HEAD_PROFILE) if t["text"].startswith(HEAD_RELAY_MARKER)]


@async_test
async def test_ended_notice_is_reported_to_the_origin_message_once(hermes_home, tmp_path):
    """AC-3.1·3.2, 계약 11.4절 14번: 알림 1건, 원래 주제의 맡긴 일 표시, 팀장 답이 끝나면 원래 글에 보고 1건."""
    async with make_env(hermes_home) as env:
        head, origin, lead = await entrusted(env, tmp_path)
        gate = Gate()
        env.fake.script(LEAD, Wait(gate), Complete(text=ANSWER))
        seq = env.runtime.bus.last_seq
        await ended(env, lead, head, origin)

        (row,) = delegations(env)
        assert (row["head_profile"], row["origin_topic_id"], row["origin_message_id"], row["target_profile"],
                row["target_topic_id"], row["round"], row["state"]) == (HEAD_PROFILE, head, origin, LEAD, lead, 1, "sent")
        waiting = (await topic_of(env, head))["waiting_on"]
        assert waiting == [{"delegation_id": row["id"], "profile": LEAD, "topic_id": lead, "state": "working",
                            "delivery_id": row["target_delivery_id"]}]
        await wait_for(lambda: turns(env, LEAD)[-1]["text"] == NOTICE)
        seen = [(e.type, e.data) for e in env.runtime.bus.replay_after(seq)]
        waits = [i for i, (kind, data) in enumerate(seen)
                 if kind == "topic.updated" and data["topic"]["id"] == head and data["topic"].get("waiting_on") == waiting]
        sent = [i for i, (kind, data) in enumerate(seen) if kind == "message.created" and data["message"]["topic_id"] == lead]
        assert len(waits) == 1 and waits[0] < sent[0]                      # 원래 주제의 기다림이 팀장 대화의 글보다 먼저다
        assert reports(env) == []

        gate.open()
        await env.idle()
        await ended(env, lead, head, origin)                                # 정리하지 못해 다시 보낸 것과 같다
        await env.idle()
        assert notices(env, lead) == 1 and [d["state"] for d in delegations(env)] == ["reported"]
        (report,) = reports(env)
        assert (report["message_id"], report["topic_id"], report["recipient_profile"], report["state"]) == (
            origin, head, HEAD_PROFILE, "done")
        (text,) = told(env)
        assert ANSWER in text
        assert "waiting_on" not in await topic_of(env, head)


@pytest.mark.parametrize("answered", [True, False], ids=["lead_done", "lead_running"])
@pytest.mark.parametrize("at", ["message", "delegation"])
@async_test
async def test_restart_between_notice_and_report_keeps_one_of_each(hermes_home, tmp_path, at, answered):
    """T-3.1c: 글 저장 직후와 위임 저장 직후에 꺼졌다가 다시 만들어져도 글 1건, 위임 1건, 보고 1건이다."""
    async with make_env(hermes_home) as env:
        head, origin, lead = await entrusted(env, tmp_path)

        def stop(*_args, **_kwargs):
            raise Stopped()

        if at == "message":
            env.runtime.service.head_desk.follow = stop
        else:
            env.runtime.head.relay.completed = stop
        gate = Gate()
        env.fake.script(LEAD, *([] if answered else [Wait(gate)]), Complete(text=ANSWER))
        with pytest.raises(Stopped):
            await ended(env, lead, head, origin)
        await wait_for(lambda: turns(env, LEAD)[-1]["text"] == NOTICE)
        if answered:
            await env.idle()
        await crash(env)
        assert (notices(env, lead), len(delegations(env)), len(reports(env))) == (1, int(at == "delegation"), 0)

        env.runtime = again = reopen(env)
        try:
            runtime._attach_local_studio(again)
            again.service.studio_chat.loop = asyncio.get_running_loop()
            again.head_catch_up()
            await ended(env, lead, head, origin)
            gate.open()                                                     # 이어 듣던 팀장의 답이 끝난다
            await env.idle()
            await ended(env, lead, head, origin)
            await env.idle()
            assert notices(env, lead) == 1
            (row,) = delegations(env)
            assert (row["state"], row["origin_message_id"]) == ("reported", origin)
            assert [r["state"] for r in reports(env)] == ["done"]
            (text,) = told(env)
            assert ANSWER in text
        finally:
            await again.shutdown()


@async_test
async def test_failed_follow_is_retried_in_the_same_process(hermes_home, tmp_path):
    """T-3.1c의 다시 부르기: 위임을 적지 못하면 부른 쪽에 예외가 가고, 팀장 답이 끝난 뒤 다시 불러도 보고가 1건 생긴다."""
    async with make_env(hermes_home) as env:
        head, origin, lead = await entrusted(env, tmp_path)
        mem = env.runtime.head.mem
        add = mem.delegation_add

        def busy(**_kwargs):
            raise OSError("busy")

        mem.delegation_add = busy
        env.fake.script(LEAD, Complete(text=ANSWER))
        with pytest.raises(OSError):
            await ended(env, lead, head, origin)
        await env.idle()
        assert (notices(env, lead), delegations(env)) == (1, [])
        mem.delegation_add = add
        await ended(env, lead, head, origin)
        await env.idle()
        assert notices(env, lead) == 1 and [d["state"] for d in delegations(env)] == ["reported"]
        assert [r["state"] for r in reports(env)] == ["done"] and ANSWER in told(env)[0]


@async_test
async def test_catch_up_reports_a_delegation_left_alone(hermes_home, tmp_path):
    """T-R.3: 위임만 만들어진 채 꺼졌으면(알림을 다시 보내지 않아도) 기존 시작 복구가 보고 1건을 만든다."""
    async with make_env(hermes_home) as env:
        head, origin, lead = await entrusted(env, tmp_path)
        gate = Gate()
        env.fake.script(LEAD, Wait(gate), Complete(text=ANSWER))
        await ended(env, lead, head, origin)

        def stop(_delivery_id):
            raise Stopped()

        env.runtime.head.relay.completed = stop                            # 팀장 답은 저장됐지만 보고를 만들기 전에 꺼진다
        gate.open()
        await env.idle()
        await crash(env)
        assert [d["state"] for d in delegations(env)] == ["sent"] and reports(env) == []

        env.runtime = again = reopen(env)
        try:
            assert again.head.relay.catch_up() == 1
            await env.idle()
            assert again.head.relay.catch_up() == 0
            assert [d["state"] for d in delegations(env)] == ["reported"]
            assert [(r["message_id"], r["state"]) for r in reports(env)] == [(origin, "done")]
            assert ANSWER in told(env)[0]
        finally:
            await again.shutdown()


@pytest.mark.parametrize("case", ["no_pair", "message_deleted", "topic_deleted", "topic_archived", "head_changed",
                                  "managed_off", "managed_off_after"])
@async_test
async def test_ended_notice_without_a_reportable_origin_goes_to_the_lead_only(hermes_home, tmp_path, case):
    """T-3.3: 보고할 곳이 없으면 팀장 알림 1건만 가고 헤드 보고는 없으며 오류도 없다."""
    async with make_env(hermes_home) as env:
        head, origin, lead = await entrusted(env, tmp_path)
        to = (head, origin)
        if case == "no_pair":
            to = (None, None)
        elif case == "message_deleted":
            env.runtime.store.run("DELETE FROM messages WHERE id = ?", (origin,))
        elif case == "topic_deleted":
            await env.ok(await env.delete(f"/topics/{head}"))
        elif case == "topic_archived":
            await env.ok(await env.post(f"/topics/{head}/archive"))
        elif case == "head_changed":
            await appoint(env, "nova")
        elif case == "managed_off":
            await env.ok(await env.put(f"/head/scope/{LEAD}", {"managed": False}))
        gate = Gate()
        env.fake.script(LEAD, Wait(gate), Complete(text=ANSWER))
        await ended(env, lead, *to)
        if case == "managed_off_after":
            await env.ok(await env.put(f"/head/scope/{LEAD}", {"managed": False}))
        gate.open()
        await env.idle()
        await ended(env, lead, *to)
        await env.idle()

        assert notices(env, lead) == 1
        assert (await messages(env, lead))[-1]["text"] == ANSWER
        assert reports(env) == [] and told(env) == []
        skipped = case in ("topic_archived", "managed_off", "managed_off_after")  # 기존 건너뛰기 규칙이 닫는 경우
        assert [d["state"] for d in delegations(env)] == (["skipped"] if skipped else [])
        if case != "topic_deleted":
            assert "waiting_on" not in await topic_of(env, head)


@async_test
async def test_delivery_open_follows_the_deliveries_of_that_message(hermes_home, tmp_path):
    """AC-2.2·5.2의 지시 대기: 그 글의 전달만 본다. 대기·실행은 참, 성공·실패는 거짓, 없는 글은 None, 읽지 못하면 예외."""
    async with make_env(hermes_home) as env:
        _head, _origin, lead = await entrusted(env, tmp_path)
        chat = env.runtime.service.studio_chat

        async def opened(key):
            return await asyncio.to_thread(chat.delivery_open, lead, key)

        first, second, again = Gate(), Gate(), Gate()
        env.fake.script(LEAD, Wait(first), Complete(text="첫 답"))
        env.fake.script(LEAD, Wait(second), Raise(HermesError("agent_error", "실패")))
        env.fake.script(LEAD, Wait(again), Complete(text="다시 한 답"))
        await asyncio.to_thread(chat.send, lead, LEAD, "첫 지시", "key_1")
        await asyncio.to_thread(chat.send, lead, LEAD, "둘째 지시", "key_2")
        store = env.runtime.store

        def states(text):
            return [r["state"] for r in store.all("SELECT d.state FROM deliveries d JOIN messages m ON m.id = d.message_id "
                                                  "WHERE m.topic_id = ? AND m.text = ? ORDER BY d.seq", (lead, text))]

        await wait_for(lambda: states("첫 지시") == ["running"])
        assert states("둘째 지시") == ["queued"]
        assert (await opened("key_1"), await opened("key_2"), await opened("key_none")) == (True, True, None)
        first.open()
        await wait_for(lambda: states("둘째 지시") == ["running"])
        assert (await opened("key_1"), await opened("key_2")) == (False, True)   # 다른 글에 답하는 중인 것은 상관없다
        second.open()
        await env.idle()
        assert states("둘째 지시") == ["failed"] and await opened("key_2") is False

        failed = store.scalar("SELECT id FROM deliveries WHERE topic_id = ? AND state = 'failed'", (lead,))
        await env.ok(await env.post(f"/deliveries/{failed}/retry"), 201)
        await wait_for(lambda: states("둘째 지시") == ["failed", "running"])
        assert await opened("key_2") is True                                # 다시 시도한 전달이 열려 있다
        again.open()
        await env.idle()
        assert await opened("key_2") is False

        chat.loop = None
        with pytest.raises(ApiError):
            await opened("key_2")


def test_job_service_connector_opens_the_shared_context_of_the_discovery(tmp_path):
    """REQ-6의 고리: 공유 문맥은 연결부를 찾지 않고 찾는 쪽의 것을 그대로 연다. 그것이 없으면 아무 일도 하지 않는다."""
    opened = []

    class Shared:
        def __enter__(self):
            opened.append("in")

        def __exit__(self, *_exc):
            opened.append("out")

    def absent():
        raise AssertionError("연결부를 찾았다")

    plain = dict(connector=absent, helper=lambda: None, readiness=lambda: READY)
    with build_jobs(tmp_path / "a.db", None, {}, discovery=SimpleNamespace(**plain, shared=Shared)).connector.shared():
        assert opened == ["in"]
    assert opened == ["in", "out"]
    with build_jobs(tmp_path / "b.db", None, {}, discovery=SimpleNamespace(**plain)).connector.shared():
        pass
