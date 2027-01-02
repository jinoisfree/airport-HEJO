"""직할 갈래 원본, 임시 런타임, 실제 이벤트 버스. Paseo 조회만 대역이다."""

import asyncio
import json
import threading
import time
from datetime import datetime
from types import SimpleNamespace
from uuid import uuid4

import pytest

from harness import send
from test_head_dev_integration import async_test, make_env, asked, attached, HEAD_PROFILE, LEAD
from hejo_app.dev_announce import emit_dev
from hejo_app.subtask_watch import SubtaskWatch, for_request, _poll
from hejo_app.studio.paseo import PaseoUnavailable
from hejo_app.studio.development.subtasks import instruction_id, observe, public_item

FIRST = "2026-12-31T01:00:00Z"
LAST = "2026-12-31T01:10:00Z"


class Port:
    def __init__(self, worker, root):
        self.agent = dict(id=worker, cwd=root, status="running", model="gpt-6.3-astra",
                          pendingPermissions=[], lastUserMessageAt=FIRST,
                          activeTurn=dict(turnId="sample", startedAt=FIRST))
        self.reads = 0
        self.gate = threading.Event()
        self.gate.set()

    def _read(self, read):
        return read(self)

    def request(self, message, response, **kwargs):
        if message["type"] == "fetch_agent_timeline_request":
            return dict(agentId=message["agentId"], entries=[])
        assert message["type"] == "fetch_agent_request"
        self.reads += 1
        self.gate.wait(2)
        return dict(agent=dict(self.agent))


@pytest.mark.parametrize("case", ["first", "additional", "restart", "failure", "old", "restore"])
@async_test
async def test_first_instruction(hermes_home, tmp_path, monkeypatch, case):
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    session = SimpleNamespace(provider="example", user_id="owner")
    request = SimpleNamespace(state=SimpleNamespace(session=session))
    root = str(tmp_path)
    monkeypatch.setattr("hejo_app.studio.development.branches.files.bind",
                        lambda *args: dict(root=root, branch="main", base="a" * 40))
    async with make_env(hermes_home) as env:
        @env.app.middleware("http")
        async def identity(request, call_next):
            request.state.session = session
            return await call_next(request)

        service, jobs = await attached(env, tmp_path)
        topic, _ = await asked(env)
        jobs.clock = lambda: datetime.fromisoformat(FIRST).timestamp() + (601 if case == "old" else 5)
        jobs.connector = port = Port(str(uuid4()), root)
        def request_for_each_branch(msg, response, **kwargs):
            if msg["type"] == "fetch_agent_timeline_request":
                return dict(agentId=msg["agentId"], entries=[dict(seqStart=1, timestamp=FIRST,
                    item=dict(type="user_message", messageId="sample-source", text="private synthetic instruction"))])
            return dict(agent=dict(port.agent, id=msg["agentId"]))

        port.request = request_for_each_branch
        service.subtask_watch = watch = SubtaskWatch(service)
        render = for_request(env.runtime, request)

        async def register(title):
            result = await asyncio.to_thread(jobs.reads.record_branch, "local", HEAD_PROFILE, topic,
                                            dict(title=title, selector="main", instruction="지시",
                                                 implementation=str(uuid4())))
            return result["branch_id"]

        async def receive(stream):
            chunk = await asyncio.wait_for(anext(stream), 1)
            return json.loads(chunk.split("data: ", 1)[1])["topic"]["subtasks"]

        if case == "additional":
            await register("기존")
        if case != "restart":
            await watch.tick()
        key = await register("신규")
        if case == "failure":
            port.agent["providerUnavailable"] = True
            await watch.tick()
            port.agent["providerUnavailable"] = False
        if case == "restore":
            service.store.run("UPDATE topics SET archived=1 WHERE id=?", (topic,))
            await watch.tick()
            service.store.run("UPDATE topics SET archived=0 WHERE id=?", (topic,))
        stream = service.bus.stream(None, topic_filter=render)
        delayed = service.bus.stream(None, topic_filter=render)
        await anext(stream)
        await anext(delayed)
        seq = service.bus.last_seq
        try:
            await watch.tick()
            first = await receive(stream)
            project = service.get_topic(topic)["project_id"]
            page = await env.ok(await env.get(f"/projects/{project}/topics"))
            current = next(t for t in page["items"] if t["id"] == topic)["subtasks"]
            assert current["items"][-1]["id"] == key
            assert current["items"][-1]["instructed_at"] == FIRST
            assert current["items"][-1]["instruction_id"].startswith("ins_")
            if case in ("first", "additional"):
                assert "instructed_at" not in first["items"][-1]
                assert "instruction_id" not in first["items"][-1]
                assert first["items"][:-1] == current["items"][:-1]
                assert first["revision"] != current["revision"]
                assert await receive(stream) == current
                replay = service.bus.stream(seq, topic_filter=render)
                await anext(replay)
                assert await receive(replay) == await receive(replay) == current
                await replay.aclose()
            else:
                assert first == current
            await watch.tick()
            assert service.bus.last_seq - seq == (2 if case in ("first", "additional") else 1)
            session.user_id = "other"
            assert "subtasks" not in await anext(delayed)
        finally:
            await stream.aclose()
            await delayed.aclose()


def test_actual_instructions_and_unknown():
    port = Port(str(uuid4()), "/example")
    worker = port.agent["id"]
    assert observe(port, worker, "/other") is None
    assert observe(port, str(uuid4()), "/example") is None
    def read():
        return observe(port, worker, "/example")
    assert read().instructed_at == FIRST
    port.agent.update(updatedAt=LAST, status="idle", lastUserMessageAt="2026-12-31T10:00:00+09:00")
    assert read().instructed_at == FIRST
    port.agent.update(lastUserMessageAt="unknown")
    assert read().instructed_at is None
    port.agent.update(status="new")
    assert read() is None


@pytest.mark.parametrize("start_auto", [False, True])
@async_test
async def test_same_time_instruction_batch_emits_each_identity_before_latest_replay(hermes_home, tmp_path, monkeypatch, start_auto):
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    session = SimpleNamespace(provider="example", user_id="owner")
    delayed_session = SimpleNamespace(provider="example", user_id="owner")
    root, worker, key = str(tmp_path), str(uuid4()), "br_" + uuid4().hex
    history = []

    class TimelinePort(Port):
        def request(self, message, response, **kwargs):
            if message["type"] == "fetch_agent_timeline_request":
                return {"agentId": worker, "entries": list(history)}
            return super().request(message, response, **kwargs)

    def add(source):
        history.append(dict(seqStart=len(history), timestamp=FIRST,
                            item=dict(type="user_message", messageId=source, text="private synthetic instruction")))

    async def receive(stream):
        chunk = await asyncio.wait_for(anext(stream), 1)
        return json.loads(chunk.split("data: ", 1)[1])["topic"]

    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        topic, _ = await asked(env)
        jobs.connector = TimelinePort(worker, root)
        watch = service.subtask_watch = SubtaskWatch(service)
        row = dict(title="작업", checkout=dict(root=root, branch="sample"), state="open", implementation=worker)
        service.store.run("INSERT INTO studio_branches VALUES(?,?,?,?,?,?)",
                          (key, "local", topic, HEAD_PROFILE, LEAD, json.dumps(row)))
        render = for_request(env.runtime, SimpleNamespace(state=SimpleNamespace(session=session)))
        delayed_filter = for_request(env.runtime, SimpleNamespace(state=SimpleNamespace(session=delayed_session)))
        stream = service.bus.stream(None, topic_filter=render)
        delayed = service.bus.stream(None, topic_filter=delayed_filter)
        await anext(stream)
        await anext(delayed)
        try:
            add("hejo-baseline-report" if start_auto else "source-x")
            await watch.tick()
            base = (await receive(stream))["subtasks"]["items"][0]
            before = service.bus.last_seq
            # Queue an unrelated report before the poll, then read it after the new cache is visible.
            emit_dev(service.bus, service.views, topic)
            add("source-a")
            add("hejo-automatic-report")
            add("source-b")
            add("source-a")  # a replay in the source tail
            await watch.tick()
            assert service.bus.last_seq == before + 3  # existing report, then two new instructions
            await watch.tick()
            assert service.bus.last_seq == before + 3
            complete = list(history)
            del history[2:]
            await watch.tick()
            history[:] = complete
            await watch.tick()
            assert service.bus.last_seq == before + 3

            report, first, last = [(await receive(stream))["subtasks"]["items"][0] for _ in range(3)]
            assert report == base and all(item["instructed_at"] == FIRST for item in (first, last))
            assert base.get("instruction_id") == (None if start_auto else instruction_id(key, worker, "source-x"))
            assert [item["instruction_id"] for item in (first, last)] == [
                instruction_id(key, worker, source) for source in ("source-a", "source-b")]
            assert watch.get(topic)["items"] == [last]
            assert all(private not in str((report, first, last)) for private in
                       ("source-a", "source-b", "source-x", "private synthetic instruction", "hejo-automatic-report"))
            assert service.store.scalar("SELECT count(*) FROM events WHERE data LIKE '%instruction_id%'") == 0

            # Revocation is checked at delivery, including on events queued before the change.
            delayed_session.user_id = "other"
            assert all("subtasks" not in event for event in [await receive(delayed) for _ in range(4)])
            replay = service.bus.stream(before, topic_filter=render)
            await anext(replay)
            try:
                assert [(await receive(replay))["subtasks"]["items"][0] for _ in range(3)] == [last] * 3
            finally:
                await replay.aclose()
        finally:
            await stream.aclose()
            await delayed.aclose()


@async_test
async def test_disconnect_stops_remaining_reads():
    worker = str(uuid4())
    port = Port(worker, "/example")
    port.gate.clear()
    watch = SubtaskWatch(SimpleNamespace(studio_jobs=SimpleNamespace(connector=port)))

    async def rows():
        row = dict(title="작업", state="open", checkout=dict(root="/example", branch="work"),
                   implementation=worker, verification=str(uuid4()))
        return {"topic": ("head", "lead", {"br_1": row})}

    async def stream():
        yield "connected"

    watch._rows = rows
    subscription = watch.subscribed(stream())
    await anext(subscription)
    try:
        async with asyncio.timeout(1):
            while not port.reads:
                await asyncio.sleep(.01)
        pending = watch.pending
        await subscription.aclose()
    finally:
        port.gate.set()
    await pending
    assert port.reads == 1


@pytest.mark.parametrize("delay,gap", [(0, 1), (3, 5), (3, 20), (15, 5), (15, 20), (15, None)])
@async_test
async def test_cache_age_across_short_subscriptions(monkeypatch, delay, gap):
    from hejo_app import subtask_watch as sw

    loop = asyncio.get_running_loop()
    start = loop.time()
    now = 0
    monkeypatch.setattr(loop, "time", lambda: start + now)
    events, calls = [], []
    monkeypatch.setattr(sw, "emit_dev", lambda *args: events.append(now))
    watch = SubtaskWatch(SimpleNamespace(studio_jobs=SimpleNamespace(connector=None),
                                         bus=None, views=None))
    row = dict(state="open", title="작업", implementation="worker", verification=None)

    async def rows():
        return {"topic": ("head", "lead", {"br": row})}

    async def poll(*args):
        calls.append(now)
        if len(calls) > 1:
            await asyncio.sleep(delay)
        return {"topic": {"br": dict(id="br", state="working" if len(calls) == 1 else "waiting")}}

    async def advance(t):
        nonlocal now
        now = t
        # 가짜 시계에서 만료 콜백과 대기 중이던 코루틴을 모두 실행한다.
        for _ in range(10):
            await asyncio.sleep(0)

    async def stream():
        yield "connected"

    watch._rows = rows
    monkeypatch.setattr(asyncio, "to_thread", poll)
    await watch.tick()
    assert watch.cache["topic"][2]["items"][0]["state"] == "working"
    events.clear()
    if gap is None:
        # 만료 직전 다시 붙어 응답이 올 때까지 구독을 유지한다.
        await advance(21)
        sub = watch.subscribed(stream())
        await anext(sub)
        try:
            await advance(21)
            await advance(29)
            assert watch.cache and not events
            await advance(30)
            assert not watch.cache and events == [30]
            await advance(36)
            assert watch.cache["topic"][2]["items"][0]["state"] == "waiting"
            assert events == [30, 36] and calls == [0, 21]
        finally:
            await sub.aclose()
        return
    for t in range(1, 31):
        await advance(t)
        if (t - 1) % (gap + 1) == 0:
            sub = watch.subscribed(stream())
            await anext(sub)
            await advance(t)
        if (t - 1) % (gap + 1) == 1:
            await sub.aclose()
        if delay == 0:
            assert watch.cache["topic"][2]["items"][0]["state"] == "waiting"
        elif t < 30:
            assert watch.cache and not events
        else:
            assert not watch.cache
    assert all(b - a >= delay for a, b in zip(calls[1:], calls[2:]))
    if watch.pending:
        await advance(30 + delay)


@async_test
async def test_success_only_renews_confirmed_rows(monkeypatch):
    loop = asyncio.get_running_loop()
    now = loop.time()
    monkeypatch.setattr(loop, "time", lambda: now)
    monkeypatch.setattr("hejo_app.subtask_watch.emit_dev", lambda *args: None)
    watch = SubtaskWatch(SimpleNamespace(studio_jobs=SimpleNamespace(connector=None),
                                         bus=None, views=None))
    batch = {k: dict(state="open") for k in ("lost", "live")}
    values = {k: dict(id=k, state="working") for k in batch}

    async def rows():
        return {"topic": ("head", "lead", batch)}

    async def poll(*args):
        return {"topic": values}

    watch._rows = rows
    monkeypatch.setattr(asyncio, "to_thread", poll)
    await watch.tick()
    del values["lost"]
    now += 29
    await watch.tick()
    assert len(watch.cache["topic"][2]["items"]) == 2
    now += 1
    await asyncio.sleep(0)
    await asyncio.sleep(0)
    assert watch.cache["topic"][2]["items"] == [values["live"]]


@async_test
async def test_watch(hermes_home, tmp_path, monkeypatch):
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    session = SimpleNamespace(provider="example", user_id="owner")
    request = SimpleNamespace(state=SimpleNamespace(session=session))
    worker, key = str(uuid4()), "br_" + uuid4().hex
    root = str(tmp_path)
    port = Port(worker, root)
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        topic, _ = await asked(env)
        jobs.connector = port
        service.subtask_watch = watch = SubtaskWatch(service)
        render = for_request(env.runtime, request)
        await watch.tick()
        assert not port.reads and "subtasks" not in service.get_topic(topic)
        row = dict(title="작업", checkout=dict(root=root, branch="private-branch"), state="open",
                   implementation=worker, verification=None, instructions=["비공개 지시"])
        service.store.run("INSERT INTO studio_branches VALUES(?,?,?,?,?,?)",
                          (key, "local", topic, HEAD_PROFILE, LEAD, json.dumps(row)))
        queue = service.bus.subscribe()
        await watch.tick()
        def view():
            return render(service.get_topic(topic))["subtasks"]
        first = view()
        assert first["items"][0]["instructed_at"] == FIRST
        assert all(s not in str(first) for s in (worker, root, "private-branch", "비공개 지시"))
        event = queue.get_nowait()
        assert "subtasks" not in event.data["topic"]
        assert render(event.data["topic"])["subtasks"] == first
        assert "subtasks" not in await env.ok(await env.get(f"/topics/{topic}"))
        session.user_id = "other"
        assert for_request(env.runtime, request) is None and "subtasks" not in render(event.data["topic"])
        session.user_id = "owner"
        stream = service.bus.stream(event.seq - 1, topic_filter=render)
        await anext(stream)
        assert first["revision"] in await anext(stream)
        await stream.aclose()
        await watch.tick()
        assert queue.empty()
        port.agent.update(lastUserMessageAt=LAST)
        before = time.monotonic()
        await watch.tick()
        second = render(queue.get_nowait().data["topic"])["subtasks"]
        print("instruction-to-event ms", round((time.monotonic()-before)*1000, 2))
        assert second["revision"] != first["revision"] and second["items"][0]["instructed_at"] == LAST
        assert service.store.scalar("SELECT count(*) FROM events WHERE data LIKE '%subtasks%'") == 0
        port.gate.clear()
        slow = asyncio.create_task(watch.tick())
        try:
            await asyncio.sleep(.02)
            assert not slow.done()
            before = time.monotonic()
            assert view() == second
            assert render(service.list_topics(service.get_topic(topic)["project_id"], {})["items"][0])["subtasks"] == second
            print("cached detail and list ms", round((time.monotonic()-before)*1000, 2))
            assert time.monotonic() - before < .5
        finally:
            port.gate.set()
            await slow
        for table, column, value, reset in [
            ("topics", "origin_session_id", "customer-example", None),
            ("topics", "origin", json.dumps({"kind": "customer"}), None),
            ("topics", "archived", 1, 0), ("topics", "secret", 1, 0),
            ("projects", "kind", "finance", "general"), ("projects", "customer_channel", "example", None),
        ]:
            where = "id=?" if table == "topics" else "id=(SELECT project_id FROM topics WHERE id=?)"
            sql = f"UPDATE {table} SET {column}=? WHERE {where}"
            service.store.run(sql, (value, topic))
            assert "subtasks" not in render(service.get_topic(topic))
            service.store.run(sql, (reset, topic))
        allowed = jobs.reads.branch_allowed
        jobs.reads.branch_allowed = lambda *args: False
        assert "subtasks" not in render(service.get_topic(topic))
        jobs.reads.branch_allowed = allowed
        port.agent.update(status="idle", model="changed-after-idle")
        await watch.tick()
        assert view()["items"][0]["model"] == "Astra 6.3"
        port.agent.update(status="running", model="gpt-6.3-astra")
        await watch.tick()
        port.gate.clear()
        with monkeypatch.context() as m:
            m.setattr("hejo_app.subtask_watch.TIMEOUT", .05)
            slow = asyncio.create_task(watch.tick())
            try:
                await asyncio.sleep(.1)
                assert not slow.done()
                assert watch.get(topic) == second
                count = port.reads
                await watch.tick()
                assert port.reads == count
                assert watch.get(topic) == second
            finally:
                port.gate.set()
                await slow
        with monkeypatch.context() as m:
            loop = asyncio.get_running_loop()
            now = loop.time()
            m.setattr(loop, "time", lambda: now)

            def unavailable(message, response, **kwargs):
                raise PaseoUnavailable("unavailable")

            m.setattr(port, "request", unavailable)
            for _ in range(5):
                now += 5
                await watch.tick()
                assert watch.get(topic) == second
            now += 5
            await watch.tick()
        assert "subtasks" not in render(service.get_topic(topic))
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        jobs.connector = port
        service.subtask_watch = SubtaskWatch(service)
        await service.subtask_watch.tick()
        assert for_request(env.runtime, request)(service.get_topic(topic))["subtasks"] == second
        row["state"] = "closed"
        service.store.run("UPDATE studio_branches SET data=? WHERE branch_id=?", (json.dumps(row), key))
        await service.subtask_watch.tick()
        assert service.subtask_watch.get(topic)["items"][0]["state"] == "done"
        count = port.reads
        await service.subtask_watch.tick()
        assert count == port.reads
        service.store.run("DELETE FROM studio_branches WHERE branch_id=?", (key,))
        assert service.subtask_watch.get(topic) is None


@pytest.mark.parametrize("channel", ["http", "sse"])
@async_test
async def test_other_staff_protection_hides_subtasks(hermes_home, tmp_path, monkeypatch, channel):
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    session = SimpleNamespace(provider="example", user_id="owner")
    worker = str(uuid4())
    async with make_env(hermes_home) as env:
        @env.app.middleware("http")
        async def identity(request, call_next):
            request.state.session = session
            return await call_next(request)

        service, jobs = await attached(env, tmp_path)
        topic, _ = await asked(env)
        await send(env, topic, "추가 확인", to=["nova"])
        await env.idle()
        mem = env.runtime.head.mem
        staff = mem.session_for(topic, "nova")
        jobs.connector = Port(worker, str(tmp_path))
        service.subtask_watch = watch = SubtaskWatch(service)
        row = dict(title="표시", checkout=dict(root=str(tmp_path), branch="work"), state="open",
                   implementation=worker, verification=None)
        service.store.run("INSERT INTO studio_branches VALUES(?,?,?,?,?,?)",
                          ("br_" + uuid4().hex, "local", topic, HEAD_PROFILE, LEAD, json.dumps(row)))
        await watch.tick()
        project = service.get_topic(topic)["project_id"]

        async with env.stream() as stream:
            event_count = 0

            async def read():
                nonlocal event_count
                if channel == "http":
                    detail = await env.ok(await env.get(f"/topics/{topic}"))
                    page = await env.ok(await env.get(f"/projects/{project}/topics"))
                    return [detail, next(item for item in page["items"] if item["id"] == topic)]
                emit_dev(service.bus, service.views, topic)
                event_count += 1
                event = (await stream.events(event_count))[event_count - 1]
                assert event.event == "topic.updated" and event.data["topic"]["id"] == topic
                return [event.data["topic"]]

            before = await read()
            assert all(view["subtasks"]["items"][0]["state"] == "working" for view in before)
            mem.protect_session(staff)
            assert mem.protected("topic." + topic)
            assert not env.runtime.head.scope.private_answers(topic, HEAD_PROFILE)
            # 배경 조회를 기다리지 않고 기존 캐시의 전송을 막는다.
            assert all("subtasks" not in view for view in await read())

            # 임시 DB에서 보호가 해제된 상태를 만들고 같은 조회 경로로 확인한다.
            service.store.run("DELETE FROM meta WHERE key IN (?, ?)",
                              ("recall.topic." + topic, "recall.session." + staff.topic_session_id))
            assert [view["subtasks"] for view in await read()] == [view["subtasks"] for view in before]


def snapshot(**fields):
    worker = str(uuid4())
    port = Port(worker, "/example")
    port.agent.update(status="idle", activeTurn=None, requiresAttention=False, attentionReason=None,
                      attentionTimestamp=None, effectiveThinkingOptionId="high")
    port.agent.update(fields)
    return observe(port, worker, "/example")


def display(build, review):
    row = dict(title="작업", checkout=dict(root="/example", branch="work"), state="open",
               implementation="builder", verification="reviewer")
    return public_item("br_1", row, {"builder": build, "reviewer": review})


def test_review_evidence_from_paseo():
    build = snapshot(status="running", activeTurn=dict(turnId="turn", startedAt=LAST))
    finished = snapshot(requiresAttention=True, attentionReason="finished", attentionTimestamp=FIRST)
    # ‘대기’ 한 마디만 답해도 같은 종료 알림이 온다.
    item = display(build, finished)
    assert item["state"] == "working" and "phase" not in item
    assert "phase" not in display(build, snapshot())
    assert "phase" not in display(build, None)


def test_review_requires_active_turn():
    queued = snapshot(status="running", nextTurnPending=True, activeTurn=None)
    waiting = display(snapshot(), queued)
    assert waiting["state"] == "waiting" and "phase" not in waiting
    active = snapshot(status="running", activeTurn=dict(turnId="review", startedAt=None))
    assert display(snapshot(), active)["phase"] == "reviewing"


def test_idle_model_after_restart():
    old = snapshot(lastUserMessageAt=FIRST)
    new = snapshot(lastUserMessageAt=LAST, model="claude-opus-5-6", effectiveThinkingOptionId="medium")
    for result in (display(old, new), display(new, old)):
        assert result["model"] == "Opus 5.6" and result["reasoning"] == "medium"
    assert "model" not in display(old, old)


def test_initializing_waits_and_closed_is_unconfirmed():
    assert display(snapshot(status="initializing"), snapshot())["state"] == "waiting"
    assert display(snapshot(status="closed"), snapshot()) is None


def test_model_context_suffix():
    build = snapshot(status="running", activeTurn=dict(turnId="sample"), model="claude-opus-5-6[1m]")
    assert display(build, snapshot())["model"] == "Opus 5.6"


def test_unreadable_reviewer_keeps_confirmed_work_without_phase():
    worker, reviewer = str(uuid4()), str(uuid4())

    class ReviewOffline(Port):
        def request(self, message, response, **kwargs):
            if message["agentId"] == reviewer:
                raise PaseoUnavailable("unavailable")
            return super().request(message, response, **kwargs)

    row = dict(title="작업", checkout=dict(root="/example", branch="work"), state="open",
               implementation=worker, verification=reviewer)
    item = _poll(ReviewOffline(worker, "/example"), {"topic": {"br_1": row}}, {})["topic"]["br_1"]
    assert item["state"] == "working" and "phase" not in item


@async_test
async def test_delayed_state_does_not_renew_live_snapshot(monkeypatch):
    from hejo_app import subtask_watch as sw

    loop = asyncio.get_running_loop()
    now = loop.time()
    monkeypatch.setattr(loop, "time", lambda: now)
    monkeypatch.setattr(sw, "emit_dev", lambda *args: None)
    worker = str(uuid4())
    port = Port(worker, "/example")
    watch = SubtaskWatch(SimpleNamespace(studio_jobs=SimpleNamespace(connector=port), bus=None, views=None))
    row = dict(state="open", title="작업", implementation=worker, checkout=dict(root="/example", branch="work"))

    async def rows():
        return {"topic": ("head", "lead", {"branch": row})}

    watch._rows = rows
    port.agent.update(updatedAt=FIRST, workspaceId="one")
    await watch.tick()
    assert watch.cache["topic"][2]["items"][0]["state"] == "working"
    port.agent.update(updatedAt=LAST, status="idle", activeTurn=None)
    await watch.tick()
    confirmed = watch.cache["topic"][2]
    assert confirmed["items"][0]["state"] == "waiting"
    deadline = watch.deadlines["branch"]
    now += 5
    port.agent.update(updatedAt=FIRST, status="running", activeTurn=dict(turnId="old"))
    await watch.tick()
    assert watch.cache["topic"][2] == confirmed and watch.deadlines["branch"] == deadline
    now = deadline
    await watch.tick()
    assert watch.cache == {} and watch.deadlines == {}


@async_test
async def test_workspace_change_drops_cache_until_origin_is_confirmed(monkeypatch):
    monkeypatch.setattr("hejo_app.subtask_watch.emit_dev", lambda *args: None)
    worker = str(uuid4())
    port = Port(worker, "/example")
    watch = SubtaskWatch(SimpleNamespace(studio_jobs=SimpleNamespace(connector=port), bus=None, views=None))
    row = dict(state="open", title="작업", implementation=worker, checkout=dict(root="/example", branch="work"))

    async def rows():
        return {"topic": ("head", "lead", {"branch": row})}

    watch._rows = rows
    port.agent.update(workspaceId="registered")
    await watch.tick()
    assert watch.cache["topic"][2]["items"][0]["state"] == "working"
    port.agent.update(workspaceId="another", providerUnavailable=True)
    await watch.tick()
    assert watch.cache == {}
    port.agent.update(workspaceId=None, providerUnavailable=False)
    await watch.tick()
    assert watch.cache == {}
    port.agent.update(workspaceId="registered")
    await watch.tick()
    assert watch.cache["topic"][2]["items"][0]["state"] == "working"


@pytest.mark.parametrize("update", [{"providerUnavailable": True}, {"status": "closed"}])
@async_test
async def test_confirmed_unavailable_owner_drops_running_row(monkeypatch, update):
    monkeypatch.setattr("hejo_app.subtask_watch.emit_dev", lambda *args: None)
    worker = str(uuid4())
    port = Port(worker, "/example")
    watch = SubtaskWatch(SimpleNamespace(studio_jobs=SimpleNamespace(connector=port), bus=None, views=None))
    row = dict(state="open", title="작업", implementation=worker, checkout=dict(root="/example", branch="work"))

    async def rows():
        return {"topic": ("head", "lead", {"branch": row})}

    watch._rows = rows
    await watch.tick()
    assert watch.cache["topic"][2]["items"][0]["state"] == "working"
    port.agent.update(update)
    await watch.tick()
    assert watch.cache == {} and watch.deadlines == {}
