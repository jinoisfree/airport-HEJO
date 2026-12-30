"""금융 예약을 맡긴 전달에서만 한 동작을 받는다."""

import asyncio
import json
from contextlib import asynccontextmanager
from unittest.mock import Mock

import pytest

from fake_hermes import Complete, Gate, Wait
from finance_agent_util import assign, ledger
from harness import async_test, make_env, wait_for
from hejo_app.runtime import dispatch_finance
from hejo_app.head.finance_schedule import NO_LEAD
from hejo_app.head.types import MemoryOp, MemorySource, Refused

from .test_acceptance_delegation import HEAD, ask_head, crash, delegations, reopen, reports, settle, stage, tool, turns


@asynccontextmanager
async def office(home, lead="nova", *, real_desk=False):
    async with make_env(home) as env:
        _, origin = await stage(env)
        project = await assign(env, lead)
        message, session, gate = await ask_head(env, origin, "금융 예약을 맡겨요")
        desk = Mock()
        desk.staff.return_value = [HEAD, "nova"]
        desk.add.side_effect = lambda **kw: {key: kw[key] for key in ("profile", "topic_id", "when", "name")} | {
            "job_id": "job", "start": None, "next_run_at": None, "created": True}
        head = env.runtime.head
        if not real_desk:
            head.ops.schedules = lambda: desk
        flags = head.mem.head_session(HEAD, session)
        target = Gate()
        desk.gate = target
        desk.origin_gate = gate
        env.fake.script("nova", Wait(target), Complete(text="총괄이 답합니다"))
        try:
            yield env, desk, flags, project, dict(origin_key=message["id"], profile=None, finance=True, topic_id=None,
                                                 name="아침 점검", prompt="어제 지출 확인", when="0 9 * * *")
        finally:
            target.open()
            gate.open()
            await env.idle()


def apply(env, session, action="schedule_add", **extra):
    return json.loads(dispatch_finance("nova", session, {"command": {"action": action, **extra}}))


async def target_session(env):
    await wait_for(lambda: bool(turns(env, "nova")))
    return turns(env, "nova")[-1]["session"]


@async_test
async def test_one_delegation_one_action(hermes_home):
    async with office(hermes_home) as (env, desk, flags, project, args):
        before = ledger(env)
        connector = env.runtime.head.connector
        accepted = connector.schedule(flags, desk, "schedule_add", **args)
        assert accepted["status"] == "delegated" and accepted["profile"] == "nova"
        assert connector.schedule(flags, desk, "schedule_add", **args) == accepted
        desk.validate_schedule.side_effect = Refused("이미 지난 일정")
        assert connector.schedule(flags, desk, "schedule_add", **args) == accepted
        assert len(delegations(env)) == 1 and len(env.runtime.head.mem.topics(project)) == 1
        session = await target_session(env)
        target = delegations(env)[0]["target_message_id"]
        def brief():
            return env.runtime.store.scalar("SELECT head_brief FROM messages WHERE id = ?", (target,))
        assert args["prompt"] in brief()
        assert "hejo_brief" not in connector.delivery_brief(brief())
        assert "금융 예약을 맡겨요" in connector.delivery_brief(brief())
        assert not apply(env, session, "schedule_remove")["ok"]
        assert not apply(env, session, prompt="다른 일")["ok"]
        assert not apply(env, "다른 세션")["ok"]
        desk.add.assert_not_called()
        result = apply(env, session)
        assert result == {"ok": True, "rows": [{"job_id": "job", "created": True, "profile": "nova",
                                                "topic_id": accepted["topic_id"], "name": args["name"],
                                                "when": args["when"], "start": None, "next_run_at": None}]}
        assert apply(env, session) == result
        desk.add.assert_called_once()
        row = desk.add.call_args.kwargs
        assert row["profile"] == "nova" and row["topic_id"] == accepted["topic_id"] and row["finance"] is True
        assert row["origin_key"] == args["origin_key"] and row["prompt"] == args["prompt"]
        assert args["prompt"] not in brief() and ledger(env) == before
        assert (await env.post("/finance", {"action": "schedule_add"})).status_code == 400
        desk.gate.open()
        await wait_for(lambda: bool(reports(env)))
        assert len(reports(env)) == 1
        assert "금융 예약 처리 확인" in env.runtime.head.relay.text(accepted["delegation_id"])


@async_test
async def test_head_is_also_finance_lead_without_self_delegation(hermes_home):
    async with office(hermes_home, HEAD) as (env, desk, flags, project, args):
        result = env.runtime.head.connector.schedule(flags, desk, "schedule_add", **args)
        assert result["job_id"] == "job" and result["created"] is True and result["profile"] == HEAD
        assert not delegations(env)
        assert desk.add.call_args.kwargs["profile"] == HEAD
        assert desk.add.call_args.kwargs["topic_id"] == env.runtime.head.mem.topics(project)[0].id


@pytest.mark.parametrize("case", ["ordinary", "origin", "tamper", "unknown", "management", "private", "lead",
                                  "archived", "archived_origin", "private_origin", "other_head", "follow_up", "dev"])
@async_test
async def test_bound_authority_is_rechecked(hermes_home, case):
    async with office(hermes_home) as (env, desk, flags, project, args):
        head, store = env.runtime.head, env.runtime.store
        if case == "ordinary":
            head.connector.connect(flags, profile="nova", project_id=project, title="금융", instruction="schedule_add")
        else:
            head.connector.schedule(flags, desk, "schedule_add", **args)
        session = await target_session(env)
        d = delegations(env)[0]
        topic = d["target_topic_id"]
        if case == "management":
            head.scope.set_managed("nova", False)
        elif case == "private":
            head.mem.protect_session(head.mem.session_for(topic, "nova"))
        elif case == "private_origin":
            head.mem.protect_session(flags)
        elif case == "archived_origin":
            store.run("UPDATE topics SET archived=1 WHERE id=?", (flags.topic_id,))
        elif case == "dev":
            head.connector.finance.dev = lambda: Mock(is_lead=lambda profile: profile == "nova")
        elif case == "other_head":
            revision = (await env.ok(await env.get("/head")))["revision"]
            await env.ok(await env.put("/head", {"profile": "atlas", "revision": revision}))
        elif case == "follow_up":
            store.run("UPDATE deliveries SET follow_up_of=? WHERE id=?", (d["origin_delivery_id"], d["target_delivery_id"]))
        elif case == "lead":
            await assign(env, "mira")
        elif case == "origin":
            store.run("UPDATE messages SET written_by='system' WHERE id=?", (args["origin_key"],))
        elif case == "archived":
            store.run("UPDATE topics SET archived=1 WHERE id=?", (topic,))
        elif case in ("tamper", "unknown"):
            old, new = (args["prompt"], "다른 지시") if case == "tamper" else ('"hejo_brief":2', '"hejo_brief":10')
            store.run("UPDATE messages SET head_brief=replace(head_brief,?,?) WHERE id=?", (old, new, d["target_message_id"]))
        assert not apply(env, session)["ok"]
        desk.add.assert_not_called()


@async_test
async def test_preflight_before_creating_topic(hermes_home):
    async with office(hermes_home) as (env, desk, flags, project, args):
        head = env.runtime.head
        for overrides in (dict(profile="mira"), dict(topic_id=flags.topic_id), dict(origin_key="다른 글")):
            with pytest.raises(Refused):
                head.connector.schedule(flags, desk, "schedule_add", **(args | overrides))
        desk.validate_schedule.side_effect = Refused("일정 오류")
        with pytest.raises(Refused):
            head.connector.schedule(flags, desk, "schedule_add", **args)
        assert not head.mem.topics(project)
        desk.validate_schedule.side_effect = None
        for title in ("금융 하나", "금융 둘"):
            await env.ok(await env.post(f"/projects/{project}/topics", {"title": title}), 201)
        with pytest.raises(Refused):
            head.connector.schedule(flags, desk, "schedule_add", **args)
        assert not delegations(env)


@pytest.mark.parametrize("action", ["change", "pause", "resume", "run", "remove"])
@async_test
async def test_only_requested_edit_once(hermes_home, action):
    async with office(hermes_home) as (env, desk, flags, project, args):
        topic = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "금융"}), 201))["id"]
        desk.finance_topic.return_value = topic
        desk.finance_version.return_value = "승인 당시"
        changes = {"name": "다음 이름", "start": None} if action == "change" else {}
        method = getattr(desk, action)
        method.return_value = {"job_id": "job", "profile": "nova"}
        if action == "run":
            method.return_value["started"] = True
        elif action == "remove":
            method.return_value["status"] = "removed"
        else:
            method.return_value.update(name="다음 이름", topic_id=topic, when=args["when"], start=None,
                                       next_run_at=None, last_status=None, state="paused" if action == "pause" else "scheduled")
        name = f"schedule_{action}"
        receipt = env.runtime.head.connector.schedule(flags, desk, name, profile="nova", job_id="job", **changes)
        session = await target_session(env)
        desk.finance_version.return_value = "다른 예약"
        assert not apply(env, session, name)["ok"]
        method.assert_not_called()
        desk.finance_version.return_value = "승인 당시"
        assert apply(env, session, name)["ok"]
        desk.finance_version.return_value = "적용 후"
        assert apply(env, session, name)["ok"]
        method.assert_called_once_with("nova", "job", finance=True, here=topic, **changes)
        if action == "remove":
            desk.is_finance.return_value = False
            desk.finance_topic.return_value = None
            assert env.runtime.head.connector.schedule(flags, desk, name, profile="nova", job_id="job") == receipt


@async_test
async def test_uncertain_action_never_runs_twice_or_reports_success(hermes_home):
    async with office(hermes_home) as (env, desk, flags, project, args):
        desk.add.side_effect = RuntimeError("결과 불명")
        d = env.runtime.head.connector.schedule(flags, desk, "schedule_add", **args)
        session = await target_session(env)
        assert not apply(env, session)["ok"]
        assert not apply(env, session)["ok"]
        desk.add.assert_called_once()
        desk.gate.open()
        await wait_for(lambda: bool(reports(env)))
        assert "금융 예약 처리 미확인" in env.runtime.head.relay.text(d["delegation_id"])
        assert args["prompt"] not in env.runtime.head.mem.schedule_brief(delegations(env)[0]["target_message_id"])


@async_test
async def test_runtime_tools_use_finance_signal_and_retain_conversations(hermes_home):
    async with office(hermes_home, real_desk=True) as (env, desk, flags, project, args):
        head_session = turns(env, HEAD)[-1]["session"]
        add = {key: args[key] for key in ("name", "prompt", "when", "finance")}
        receipt = tool(head_session, action="schedule_add", **add)
        assert receipt["ok"], receipt
        d = receipt["rows"][0]
        assert d["status"] == "delegated" and d["profile"] == "nova"
        session = await target_session(env)
        result = apply(env, session)
        assert result["ok"], result
        row = result["rows"][0]
        assert row["name"] == args["name"] and row["profile"] == "nova" and row["created"] is True
        assert apply(env, session) == result
        assert len(env.cron.jobs("nova")) == 1
        assert env.cron.jobs("nova")[0].name == "금융 예약"
        detail = tool(head_session, action="schedule_list", profile="nova", job_id=row["job_id"])
        assert detail["rows"][0]["prompt"] == args["prompt"]
        desk.gate.open()
        await wait_for(lambda: bool(reports(env)))
        read = tool(head_session, action="read", topic_id=d["topic_id"])
        found = tool(head_session, action="search", kind="conversation", query="총괄이 답합니다")
        for result in (read, found):
            assert result["ok"] and any(r.get("text") == "총괄이 답합니다" for r in result["rows"])
            assert "hejo_brief" not in str(result)

        # 위임을 마친 다음 날의 정기 실행도 같은 금융 세션에서 끝나고 헤드가 원문과 답을 찾는다.
        desk.origin_gate.open()
        await env.idle()
        before = ledger(env)
        answer = "정기 점검 결과를 정리했습니다"
        env.fake.script("nova", Complete(text=answer))
        env.clock.advance(86400)
        env.cron.fire_due("스크립트 실행은 일반 답이 아님")
        await env.runtime.service.schedules.tick()
        await env.idle()
        await env.runtime.service.schedules.tick()
        assert [turn["session"] for turn in turns(env, "nova")] == [session, session]
        assert ledger(env) == before
        _, current, gate = await ask_head(env, flags.topic_id, "어제 맡긴 정기 점검 결과를 알려 줘")
        try:
            text = tool(current, action="read", topic_id=d["topic_id"])["rows"]
            assert sum(args["prompt"] in item["text"] for item in text) == 1
            assert sum(item["text"] == answer for item in text) == 1
            found = tool(current, action="search", kind="conversation", query=answer)
            assert any(item["text"] == answer for item in found["rows"])
            assert "스크립트 실행은 일반 답이 아님" not in str(text)
        finally:
            gate.open()


@pytest.mark.parametrize("confirmed", [True, False])
@async_test
async def test_recovery_reports_only_durable_confirmation(hermes_home, confirmed):
    async with office(hermes_home) as (env, desk, flags, project, args):
        receipt = env.runtime.head.connector.schedule(flags, desk, "schedule_add", **args)
        session = await target_session(env)
        if confirmed:
            assert apply(env, session)["ok"]
        env.runtime.head.finished = lambda delivery_id: None  # 전달 종료 뒤 자동 보고 직전 중단
        desk.gate.open()
        desk.origin_gate.open()
        await env.idle()
        assert not reports(env)
        await crash(env)
        rt = reopen(env)
        try:
            rt.head.ops.schedules = lambda: desk
            assert not apply(env, session)["ok"]
            rt.head_catch_up()
            await settle(rt)
            assert len(reports(env)) == 1
            text = rt.head.relay.text(receipt["delegation_id"])
            assert ("금융 예약 처리 확인" if confirmed else "금융 예약 처리 미확인") in text
            assert desk.add.call_count == int(confirmed)
            mid = delegations(env)[0]["target_message_id"]
            assert args["prompt"] not in rt.head.mem.schedule_brief(mid)
        finally:
            await rt.shutdown()


@async_test
async def test_concurrent_requests_and_calls(hermes_home):
    async with office(hermes_home) as (env, desk, flags, project, args):
        env.runtime.service.head_desk.loop = asyncio.get_running_loop()
        send = env.runtime.head.connector.schedule
        first, second = await asyncio.gather(
            *(asyncio.to_thread(send, flags, desk, "schedule_add", **args) for _ in range(2)))
        assert first == second and len(delegations(env)) == len(env.runtime.head.mem.topics(project)) == 1
        session = await target_session(env)
        results = await asyncio.gather(*(asyncio.to_thread(apply, env, session) for _ in range(2)))
        assert any(result["ok"] for result in results)
        desk.add.assert_called_once()


@pytest.mark.parametrize("bad", [{}, {"job_id": "job", "prompt": "돌려주면 안 되는 할 일"}])
@async_test
async def test_unconfirmed_result_never_becomes_success(hermes_home, bad):
    async with office(hermes_home) as (env, desk, flags, project, args):
        desk.add.side_effect = None
        desk.add.return_value = bad
        receipt = env.runtime.head.connector.schedule(flags, desk, "schedule_add", **args)
        session = await target_session(env)
        assert not apply(env, session)["ok"]
        assert not apply(env, session)["ok"]
        desk.add.assert_called_once()
        desk.gate.open()
        await wait_for(lambda: bool(reports(env)))
        assert "금융 예약 처리 미확인" in env.runtime.head.relay.text(receipt["delegation_id"])


@async_test
async def test_sensitive_memory_is_searchable_and_briefed_only_to_finance_lead(hermes_home):
    async with office(hermes_home) as (env, desk, flags, project, args):
        head = env.runtime.head
        receipt = head.connector.schedule(flags, desk, "schedule_add", **args)
        topic = head.mem.topic(receipt["topic_id"])
        assert apply(env, await target_session(env))["ok"]
        desk.gate.open()
        await wait_for(lambda: bool(reports(env)))
        source = MemorySource(topic.id, 1, 2, ("nova",))
        op = MemoryOp("add_record", line=args["name"], body=args["prompt"] + "\n비밀번호: example")
        mid, = head.summarizer.apply(topic, [op], source)
        item = head.mem.get(mid)
        assert item.sensitive and args["prompt"] in item.body and "example" not in item.body
        found = tool(turns(env, HEAD)[-1]["session"], action="search", query=args["name"])
        assert any(row["memory_id"] == mid for row in found["rows"])
        finance = head.mem.project(project)
        included = head.connector._brief(finance, "nova", (mid,), "")
        assert args["name"] in included and args["prompt"] in included and "example" not in included
        assert head.connector._brief(finance, "mira", (mid,), "") == ""
        assert head.connector._brief(head.mem.project(head.mem.topic(flags.topic_id).project_id), "nova", (mid,), "") == ""


@async_test
async def test_dual_role_retries_even_after_time_passes(hermes_home):
    async with office(hermes_home, HEAD, real_desk=True) as (env, desk, flags, project, args):
        session = turns(env, HEAD)[-1]["session"]
        add = dict(action="schedule_add", name=args["name"], prompt=args["prompt"], finance=True,
                   when="2026-01-02T10:00:00+09:00")
        first = tool(session, **add)
        assert first["ok"], first
        env.clock.advance(200000)
        again = tool(session, **add)
        assert again["ok"], again
        assert first["rows"][0]["job_id"] == again["rows"][0]["job_id"]
        assert not again["rows"][0]["created"] and not delegations(env)


@async_test
async def test_management_revoked_before_target_message_is_written(hermes_home):
    async with office(hermes_home) as (env, desk, flags, project, args):
        head = env.runtime.head
        send = head.connector._send

        def revoked(request):
            head.scope.set_managed("nova", False)
            return send(request)

        head.connector._send = revoked
        with pytest.raises(Refused):
            head.connector.schedule(flags, desk, "schedule_add", **args)
        assert not delegations(env)
        assert not head.mem.messages(head.mem.topics(project)[0].id)


@pytest.mark.parametrize("lead", ["atlas", ""])
@async_test
async def test_after_the_lead_changes_the_head_can_only_pause_or_remove(hermes_home, lead):
    """총괄이 바뀌었거나 없으면 헤드가 위임 없이 멈추고 지운다. 켜기·고치기·지금 실행은 예약을 건드리지 않고 거절한다."""
    async with office(hermes_home, real_desk=True) as (env, desk, flags, project, args):
        asked = tool(turns(env, HEAD)[-1]["session"], action="schedule_add", when="0 12 * * *",
                     **{k: args[k] for k in ("name", "prompt", "finance")})
        assert asked["ok"], asked
        made = apply(env, await target_session(env))
        assert made["ok"], made
        job = made["rows"][0]["job_id"]
        desk.gate.open()
        desk.origin_gate.open()
        await env.idle()
        await assign(env, lead)
        book, sent = env.runtime.service.schedules.book, len(delegations(env))
        _, session, gate = await ask_head(env, flags.topic_id, "그 금융 예약을 정리해 줘")

        def ask(action, **extra):
            return tool(session, action=action, profile="nova", job_id=job, **extra)

        def refused(action, **extra):
            before, entry = book.get("nova", job), env.cron.stored["nova", job]
            result = ask(action, **extra)
            assert not result["ok"] and NO_LEAD in str(result), result
            assert book.get("nova", job) == before and env.cron.stored["nova", job] == entry

        others = [("schedule_change", {"name": "새 이름"}), ("schedule_change", {"when": "0 10 * * *"}), ("schedule_run", {})]
        try:
            assert env.cron.stored["nova", job].job.enabled
            for action, extra in others:  # 아직 멈추기 전
                refused(action, **extra)
            paused = ask("schedule_pause")
            assert paused["ok"] and paused["rows"][0]["state"] == "paused", paused
            assert not env.cron.stored["nova", job].job.enabled
            for action, extra in [("schedule_resume", {}), *others]:
                refused(action, **extra)
            removed = ask("schedule_remove")
            assert removed["ok"] and removed["rows"][0]["status"] == "removed", removed
            assert ("nova", job) not in env.cron.stored and book.get("nova", job) is None
            assert len(delegations(env)) == sent
        finally:
            gate.open()
