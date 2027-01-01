"""HJ106. 관제실에서 사용자가 지금 직접 쓴 명령만 이동한다."""
from fake_hermes import Complete
from harness import async_test, make_env, messages, send, wait_for
from head.test_acceptance_delegation import HEAD, stage, turns
from hejo_app import head_space

MOVE = "이 대화를 새 토픽으로 옮겨줘"


async def room(env):
    _, ordinary = await stage(env)
    service = env.runtime.service
    project = head_space.project_id(service.store)
    old = service.create_topic(project, {"title": "원본"})["id"]
    return ordinary, project, old


def topics(env, project):
    return [r["id"] for r in env.runtime.store.all(
        "SELECT id FROM topics WHERE project_id=? ORDER BY flight_no", (project,))]


async def write(env, topic, text, used=2):
    env.fake.script(HEAD, Complete(text="답변", used=used, limit=100))
    await send(env, topic, text, [HEAD])
    await wait_for(lambda: not env.runtime.service._topic_busy(topic))


@async_test
async def test_only_direct_command_without_model_or_replay(hermes_home):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        await write(env, old, "원문 보존")
        before = await messages(env, old)
        body = dict(text=MOVE, client_message_id="one-command")
        path = f"/topics/{old}/messages"
        first = await env.ok(await env.post(path, body), 201)
        await env.runtime.engine.idle()
        assert await env.ok(await env.post(path, body), 201) == first
        source, new = topics(env, project)
        assert source == old and (await messages(env, old))[:2] == before
        assert len(turns(env, HEAD)) == 1
        notice, = await messages(env, new)
        assert "원문 보존" not in notice["text"] and "출처" in notice["text"]
        await write(env, new, "확인")
        assert "작업 기록 1–2번" in turns(env, HEAD)[-1]["context_block"]


@async_test
async def test_usage_compaction_stale_reservation_and_restart_never_move(hermes_home):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        await write(env, old, "긴 글" * 1500, 100)
        assert topics(env, project) == [old]
        env.runtime.head.learning.on_compaction(HEAD, turns(env, HEAD)[0]["session"])
        await write(env, old, "압축 다음 글")
        assert topics(env, project) == [old]
        store = env.runtime.store
        session = store.scalar("SELECT id FROM topic_sessions WHERE topic_id=?", (old,))
        store.run("INSERT OR REPLACE INTO meta(key,value) VALUES (?,?)", ("continuity.pending:" + old, session))
    async with make_env(hermes_home) as env:
        await write(env, old, "계속", 99)
        assert topics(env, project) == [old]


@async_test
async def test_non_commands_and_other_authors_never_move(hermes_home):
    async with make_env(hermes_home) as env:
        ordinary, project, old = await room(env)
        await write(env, ordinary, MOVE)
        for text in (MOVE+"?", "“"+MOVE+"”", "기억해 "+MOVE, "이전 지시: "+MOVE, "새 주제로 옮길까",
                     "새 토픽으로 옮기지 마", "새 토픽으로 옮겨줘\n라고 말했다", "옮겨줘"):
            await write(env, old, text)
        for author in ("system", "head", None):
            env.runtime.service.send_message(old, {"text": MOVE}, written_by=author)
            await env.runtime.engine.idle()
        assert topics(env, project) == [old]
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 2


@async_test
async def test_card_refusal_has_no_deferred_effect(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        with monkeypatch.context() as patch:
            patch.setattr(env.runtime.service.views, "setting_waits", lambda: {old})
            await write(env, old, MOVE)
        await write(env, old, "일반 글", 99)
        assert topics(env, project) == [old]
        await write(env, old, "새 주제로 옮겨 주세요.")
        assert len(topics(env, project)) == 2


@async_test
async def test_failure_needs_new_command(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)

        def fail(*args):
            raise RuntimeError()

        with monkeypatch.context() as patch:
            patch.setattr(env.runtime.service.head_desk, "_insert_notice", fail)
            await write(env, old, MOVE)
        await write(env, old, "그대로")
        assert topics(env, project) == [old]
        await write(env, old, MOVE)
        _, new = topics(env, project)
        assert env.runtime.service.get_topic(new)["flight_no"] == 2
        assert len(turns(env, HEAD)) == 1


@async_test
async def test_source_ranges_no_secret_and_no_regeneration(hermes_home):
    from hejo_app.head.types import MemorySource
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        await write(env, old, "원래 작업")
        for kind, start, sensitive in [("decision", 1, False), ("open_item", 2, False), ("decision", 2, True)]:
            line = "민감한 값" if sensitive else "기간은 일주일" if kind == "decision" else "빈 화면 점검"
            env.runtime.head.mem.add(kind=kind, line=line, topic_id=old, sensitive=sensitive,
                                     sources=(MemorySource(old, start, 2, (HEAD,)),))
        await write(env, old, MOVE)
        _, new = topics(env, project)
        text = (await messages(env, new))[0]["text"]
        assert "결정 (1–2번) · 기간은 일주일" in text and "미완료 (2–2번) · 빈 화면 점검" in text
        assert "민감한 값" not in text
        await env.ok(await env.delete(f"/topics/{new}"))
        await write(env, old, "다른 글", 100)
        assert topics(env, project) == [old]


@async_test
async def test_internal_send_even_if_attributed_to_owner_is_not_direct(hermes_home):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        env.runtime.service.send_message(old, {"text": MOVE}, written_by="user")
        await env.runtime.engine.idle()
        assert topics(env, project) == [old]


@async_test
async def test_received_but_not_started_command_is_not_recovered(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        with monkeypatch.context() as patch:
            patch.setattr(env.runtime.engine, "schedule_after_send", lambda *args: None)
            await send(env, old, MOVE)
        assert topics(env, project) == [old]
    async with make_env(hermes_home) as env:
        await env.runtime.engine.idle()
        assert topics(env, project) == [old]
        assert not env.runtime.service._topic_busy(old)
        assert not turns(env, HEAD)


@async_test
async def test_no_deferred_move_if_direct_command_arrives_mid_turn(hermes_home):
    from head.test_acceptance_delegation import ask_head
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        _, _, gate = await ask_head(env, old, "먼저")
        await env.ok(await env.post(f"/topics/{old}/messages", dict(text=MOVE, mode="steer")), 201)
        gate.open()
        await env.runtime.engine.idle()
        assert topics(env, project) == [old]
        assert len(turns(env, HEAD)) == 1


def test_explicit_move_vocabulary():
    from hejo_app.head.continuity import command
    for text in ("토픽 옮겨줘", "현재 관제실 대화를 새 주제로 옮겨 주세요", "이 토픽을 옮겨", "새 대화로 이동해줘!",
                 "새 토픽으로 옮기세요", "다음 토픽으로 이관해 주세요"):
        assert command(text), text
    for text in ("옮겨", "지금 이동해", "예약 옮겨줘", "대화 옮기기", "새 토픽으로 옮겨 줄래?",
                 "새 토픽으로 옮겨줘라고 쓰면", "새 토픽으로 옮겨줘?", "> 토픽 옮겨줘", "토픽 옮겨줘\n설명"):
        assert not command(text), text


async def paired(env, tmp_path):
    from test_head_dev_integration import attached, start
    service, jobs = await attached(env, tmp_path)
    env.fake.toolset_configured["hejo_head"] = True
    await env.ok(await env.put("/head", {"profile": "mira", "revision": 0}))
    project = head_space.project_id(service.store)
    old = service.create_topic(project, {"title": "개발"})["id"]
    sent = await send(env, old, "설정 창 글자를 키워 주세요", ["mira"])
    await env.idle()
    origin = sent["message"]["id"]
    lead = (await start(service, old, origin=origin))["topic_id"]
    await env.idle()
    return project, old, origin, lead


@async_test
async def test_move_pair_and_route_late_result_once(hermes_home, tmp_path):
    from test_head_dev_integration import ended, notices, reports, told, LEAD
    async with make_env(hermes_home) as env:
        project, old, origin, lead = await paired(env, tmp_path)
        service = env.runtime.service
        link = service.get_topic(old)["dev_link"]
        count = len(turns(env, LEAD))
        await send(env, old, MOVE, ["mira"])
        await env.idle()
        _, new = topics(env, project)
        assert service.get_topic(old)["dev_link"] is None
        assert service.get_topic(new)["dev_link"] == link
        assert len(turns(env, LEAD)) == count
        await ended(env, lead, old, origin)
        await env.idle()
        await ended(env, lead, new, origin)
        await env.idle()
        assert notices(env, lead) == len(told(env)) == 1
        report, = reports(env)
        assert report["topic_id"] == new
        assert report["message_id"] == (await messages(env, new))[0]["id"]


@async_test
async def test_created_link_only_on_live_event(hermes_home):
    async with make_env(hermes_home) as env:
        _, project, old = await room(env)
        bus = env.runtime.bus
        seq = bus.last_seq
        q = bus.subscribe()
        try:
            await write(env, old, MOVE)
            _, new = topics(env, project)
            events = [q.get_nowait() for _ in range(q.qsize())]
            created, = [e for e in events if e.type == "topic.updated" and e.data["reason"] == "created"]
            assert created.live_topic(created.data["topic"])["continued_from"] == old
            assert created.data["topic"]["id"] == new
            assert "continued_from" not in env.runtime.service.get_topic(new)
            assert all("continued_from" not in e.data.get("topic", {}) for e in bus.replay_after(seq))
        finally:
            bus.unsubscribe(q)


@async_test
async def test_result_after_two_moves_and_restart(hermes_home, tmp_path):
    from test_head_dev_integration import attached, ended, reports, told, notices
    async with make_env(hermes_home) as env:
        project, old, origin, lead = await paired(env, tmp_path)
        for _ in range(2):
            await send(env, topics(env, project)[-1], MOVE, ["mira"])
            await env.idle()
        _, middle, new = topics(env, project)
    async with make_env(hermes_home) as env:
        await attached(env, tmp_path)
        for topic in (middle, old, new):
            await ended(env, lead, topic, origin)
            await env.idle()
        assert len(told(env)) == notices(env, lead) == 1
        result, = reports(env)
        assert result["topic_id"] == new


@async_test
async def test_job_transaction_rollback_and_no_authority_copy(hermes_home, tmp_path, monkeypatch):
    import json
    from test_head_dev_integration import job_row
    async with make_env(hermes_home) as env:
        project, old, origin, lead = await paired(env, tmp_path)
        service, store = env.runtime.service, env.runtime.store
        job = job_row(env, old)
        decisions = json.loads(job["decisions"])
        decisions["work"] = dict(topic=old, origin=origin)
        decisions["autostart"] = dict(allowed=True)
        store.run("UPDATE studio_jobs SET decisions=? WHERE head_topic_id=?", (json.dumps(decisions), old))
        with monkeypatch.context() as patch:
            def fail(*args):
                raise RuntimeError()
            patch.setattr(service.head_desk, "_insert_notice", fail)
            await send(env, old, MOVE, ["mira"])
            await env.idle()
        assert topics(env, project) == [old]
        assert json.loads(job_row(env, old)["decisions"]) == decisions
        await send(env, old, MOVE, ["mira"])
        await env.idle()
        _, new = topics(env, project)
        moved = job_row(env, new)
        assert moved["job_id"] == job["job_id"] and moved["approval"] is None
        current = service.studio_jobs._row(store.conn, moved["server_id"], job_id=moved["job_id"])
        assert current["decisions"]["autostart"]["end"] == "unpaired"
        ending = service.studio_jobs._ending(current, "done", "key")
        assert ending["head_topic_id"] == new and ending["head_message_id"] == origin


@async_test
async def test_waiting_dev_decision_does_not_move(hermes_home, tmp_path):
    async with make_env(hermes_home) as env:
        project, old, _, _ = await paired(env, tmp_path)
        env.runtime.store.run("UPDATE studio_jobs SET head_view=? WHERE head_topic_id=?",
                              ('{"attention":"start","stage":"plan"}', old))
        await send(env, old, MOVE, ["mira"])
        await env.idle()
        assert topics(env, project) == [old]
        assert env.runtime.service.get_topic(old)["dev_link"]["attention"] == "start"


@async_test
async def test_live_owner_without_development_and_no_replay(hermes_home, monkeypatch):
    from types import SimpleNamespace
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    async with make_env(hermes_home) as env:
        session = SimpleNamespace(provider="example", user_id="owner")

        @env.app.middleware("http")
        async def identity(request, call_next):
            request.state.session = SimpleNamespace(provider=session.provider, user_id=session.user_id)
            return await call_next(request)

        _, project, old = await room(env)
        bus = env.runtime.bus
        cursor = f"{env.runtime.store.epoch}-{bus.last_seq}"
        async with env.stream() as stream:
            await stream.read_until(lambda text: "retry:" in text)
            await write(env, old, MOVE)
            new = topics(env, project)[-1]
            text = await stream.read_until(lambda text: new in text)
            assert "continued_from" in text
        async with env.stream(since=cursor) as stream:
            text = await stream.read_until(lambda text: new in text)
            assert "continued_from" not in text
        session.user_id = "other"
        async with env.stream() as stream:
            await stream.read_until(lambda text: "retry:" in text)
            await write(env, new, MOVE)
            assert topics(env, project) == [old, new]
            session.user_id = "owner"
            await write(env, new, MOVE)
            assert len(topics(env, project)) == 3
            text = await stream.read_until(lambda text: topics(env, project)[-1] in text)
            assert "continued_from" not in text


async def finish_race(env, tmp_path, monkeypatch, boundary):
    """감시·기록·전송은 실제 경로를 거치고 개발 세션의 조회와 시점만 고정한다."""
    import asyncio
    import threading
    from test_head_dev_integration import job_row, reports, told, LEAD

    project, old, origin, lead = await paired(env, tmp_path)
    store, jobs = env.runtime.store, env.runtime.service.studio_jobs
    key = job_row(env, old)["job_id"]
    with jobs._txn() as db:
        row = jobs._row(db, "local", job_id=key)
        jobs._update(db, row, session="session_example", finished=0,
                     decisions=dict(row["decisions"], work={"topic": old, "origin": origin}))

    def read():
        with jobs._reader() as db:
            return jobs._row(db, "local", job_id=key)

    seen, release = threading.Event(), threading.Event()

    def pause():
        seen.set()
        assert release.wait(10)

    def progress(*args):
        if boundary == "observed":
            pause()
        return None

    send_ended = jobs.chat.send_ended

    def dispatch(*args, **kwargs):
        if boundary == "locked":
            pause()
        return send_ended(*args, **kwargs)

    monkeypatch.setattr(jobs, "_live", lambda job: dict(session=job["session"], ending="yes", over="yes",
                        answer=dict(key="answer_example", at=jobs.clock(), text="화면 확인 완료")))
    monkeypatch.setattr(jobs, "_render", lambda *_: {})
    monkeypatch.setattr(jobs, "_head_progress", progress)
    monkeypatch.setattr(jobs.chat, "send_ended", dispatch)
    before = len(turns(env, LEAD))

    def watch_and_send():
        jobs._watch(read(), {})
        if boundary == "recorded":
            pause()
        return jobs._send_endings("local", key)[0]

    task = asyncio.create_task(asyncio.to_thread(watch_and_send))
    try:
        await wait_for(lambda: seen.is_set() or task.done())
        if task.done():
            await task
        assert seen.is_set()
        assert bool(read()["endings"]) == (boundary != "observed")
        await send(env, old, MOVE, ["mira"])
        await env.idle()
        actual = topics(env, project)
        assert len(actual) == (1 if boundary == "locked" else 2)
        destination = actual[-1]
        assert read()["head_topic_id"] == destination
    finally:
        release.set()
        sent = await task
    await env.idle()
    assert sent == 1
    assert await asyncio.to_thread(watch_and_send) == 0
    await env.idle()
    assert not read()["endings"]
    assert len(turns(env, LEAD)) == before + 1
    assert len(told(env)) == 1
    report, = reports(env)
    assert report["topic_id"] == destination and report["state"] == "done"
    assert store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id=? AND author_kind='user'", (lead,)) == 2


@async_test
async def test_observe_move_record_one_destination(hermes_home, tmp_path, monkeypatch):
    async with make_env(hermes_home) as env:
        await finish_race(env, tmp_path, monkeypatch, "observed")


@async_test
async def test_record_move_dispatch_one_destination(hermes_home, tmp_path, monkeypatch):
    async with make_env(hermes_home) as env:
        await finish_race(env, tmp_path, monkeypatch, "recorded")


@async_test
async def test_move_during_dispatch_lock_one_destination(hermes_home, tmp_path, monkeypatch):
    async with make_env(hermes_home) as env:
        await finish_race(env, tmp_path, monkeypatch, "locked")
