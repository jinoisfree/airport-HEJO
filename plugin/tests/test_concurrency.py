"""동시성: 한 메시지의 두 전달은 **동시에** 실행되고(계약 9.1절), 한 (주제, 직원) 세션은 한 번에 한 턴만 돈다.
두 직원이 동시에 스트림해도 상태 이벤트·진행 목록이 섞이지 않는다.

보호하는 계약: 9.1절 마지막 문장, 10절(전달이 `running`이 될 때 답 메시지 생성), 11.4절 3번(여러 전달은 엇갈릴 수 있으나 한 전달 안의 순서는 고정)."""

from __future__ import annotations

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Wait
from harness import async_test, make_env, messages, new_topic, parse_sse, send, wait_for


@async_test
async def test_two_deliveries_of_one_message_run_at_the_same_time(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env)
        gate_a, gate_b = Gate(), Gate()
        fake.script("mira", Delta("미라 시작 "), Wait(gate_a), Delta("미라 끝"), Complete())
        fake.script("atlas", Delta("아틀라스 시작 "), Wait(gate_b), Delta("아틀라스 끝"), Complete())
        await send(env, tid, "동시에", ["mira", "atlas"])
        await wait_for(lambda: fake.active_turns == 2)  # 둘 다 스트리밍 중
        assert fake.max_active_turns == 2
        store = env.runtime.store
        await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM messages WHERE state = 'streaming' AND text != ''") == 2)
        assert {r["state"] for r in store.all("SELECT state FROM deliveries")} == {"running"}
        # 진행 중에도 각자의 지금까지 본문이 메시지 페이지(state: streaming)에 보인다
        live = {m["author_profile"]: m for m in await messages(env, tid) if m["author_kind"] == "agent"}
        assert (live["mira"]["state"], live["mira"]["text"]) == ("streaming", "미라 시작 ")
        assert (live["atlas"]["state"], live["atlas"]["text"]) == ("streaming", "아틀라스 시작 ")
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "BOARDING"
        members = {m["profile"]: m["status"] for m in (await env.ok(await env.get(f"/projects/{pid}")))["members"]}
        assert members == {"mira": "BOARDING", "atlas": "BOARDING"}
        gate_a.open()
        await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM deliveries WHERE state='done'") == 1)
        # 한 전달이 끝나도 다른 일이 남았으면 주제는 BOARDING을 유지한다
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "BOARDING"
        members = {m["profile"]: m["status"] for m in (await env.ok(await env.get(f"/projects/{pid}")))["members"]}
        assert members == {"mira": "STANDBY", "atlas": "BOARDING"}
        gate_b.open()
        await env.idle()
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DEPARTED"


@async_test
async def test_topic_takes_off_only_once_after_both_agents_finish(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Delta("빠름"), Complete())
        fake.script("atlas", Wait(gate), Delta("느림"), Complete())
        async with env.stream() as stream:
            await send(env, tid, "둘 다", ["mira", "atlas"])
            await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state='done'") == 1)
            gate.open()
            await env.idle()
            await stream.read_until(lambda t: '"takeoff":true' in t)
            events = parse_sse(stream.text)[0]
        takeoffs = [e for e in events if e.event == "topic.updated" and e.data["takeoff"]]
        assert len(takeoffs) == 1
        first_done = next(i for i, e in enumerate(events) if e.event == "message.completed")
        assert events.index(takeoffs[0]) > max(i for i, e in enumerate(events) if e.event == "message.completed")
        assert events.index(takeoffs[0]) > first_done
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_departures") == 1


@async_test
async def test_a_session_runs_one_turn_at_a_time_and_queued_work_waits_its_turn(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        gate = Gate()
        fake.script("mira", Wait(gate), Delta("첫째"), Complete())
        fake.script("mira", Delta("둘째"), Complete())
        first = await send(env, tid, "하나", ["mira"])
        await wait_for(lambda: fake.active_turns == 1)  # 둘 다 대기 중이면 한 차례로 묶인다
        second = await send(env, tid, "둘", ["mira"])
        store = env.runtime.store
        states = {d["id"]: store.scalar("SELECT state FROM deliveries WHERE id = ?", (d["id"],)) for d in first["deliveries"] + second["deliveries"]}
        assert sorted(states.values()) == ["queued", "running"]
        assert states[first["deliveries"][0]["id"]] == "running"
        gate.open()
        await env.idle()
        assert fake.max_active_by_session[fake.calls_of("run_turn")[0]["session"]] == 1  # 같은 세션에서 겹치지 않았다
        assert [m["text"] for m in await messages(env, tid) if m["author_kind"] == "agent"] == ["첫째", "둘째"]


@async_test
async def test_agent_in_two_projects_has_independent_status_per_project(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid1, tid1 = await new_topic(env, ("mira",), name="하나")
        pid2, tid2 = await new_topic(env, ("mira",), name="둘")
        fake.script("mira", Approval(request_id="r"), Complete())
        await send(env, tid1, "허락 필요", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        s1 = (await env.ok(await env.get(f"/projects/{pid1}")))["members"][0]["status"]
        s2 = (await env.ok(await env.get(f"/projects/{pid2}")))["members"][0]["status"]
        assert (s1, s2) == ("HOLDING", "STANDBY")
        pending = (await env.ok(await env.get("/pending")))["items"][0]
        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "deny"}))
        await env.idle()
