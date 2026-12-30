"""헤드 도구의 예약 동작 `schedule_*` 시험(REQ-SP-07, 계약 1.9.1절 **예약 다루기**).

실제 서비스·헤드·예약 만들기를 쓰고 Hermes 예약만 메모리 대역(`fake_cron.FakeCron`)이다. 헤드(default)는 관제실에서 사용자 글 하나에
답하는 중이다. 시험 시계는 2026-01-01 09:00(한국)에서 시작한다.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
from contextlib import asynccontextmanager
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, Delta, Gate, Wait
from finance_agent_util import assign as assign_finance, ledger
from harness import async_test, make_env, messages, new_topic, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.finance_tool import FinanceOps
from hejo_app.head import Head
from hejo_app.head.connect import PRIVATE_SESSION
from hejo_app.head.finance_schedule import NO_LEAD
from hejo_app.head.recall import GUIDE_TEXT
from hejo_app.head.tool import (
    INVALID_ARGS,
    SCHEDULE_BAD_NAME,
    SCHEDULE_BAD_PROMPT,
    SCHEDULE_LONG_REASON,
    SCHEDULE_NO_ORIGIN,
    SCHEDULE_NO_STAFF,
    SCHEDULE_RELAY_TURN,
    SCHEDULE_UNAVAILABLE,
    TOOL_SCHEMA,
    WAKE_ACTIONS,
    WAKE_TURN,
)
from hejo_app.head_schedule import (
    BAD_WHEN,
    CONFLICT,
    FINISHED,
    INTERNAL,
    MAKE_UNCONFIRMED,
    NOT_FOUND,
    PAST,
    PAUSED,
    REJECTED,
    TOPIC_REASONS,
    UNCONFIRMED,
    UNREACHABLE,
    UNSUPPORTED,
    HeadSchedule,
)
from hejo_app.hermes_cron import CronConflict, CronDraft, CronNotFound
from hejo_app.runner import HermesError, HermesUnavailable, HermesUnsupported

from .test_acceptance_delegation import ask_head, delegations, turns
from .test_acceptance_head import HEAD, assign

SECRET = "/" + "work/secret 할 일의 내용"
ROW = {"job_id", "profile", "name", "when", "start", "next_run_at", "state", "last_status", "topic_id"}
ADD = {"action": "schedule_add", "name": "아침 정리", "prompt": "어제 일을 정리해 줘", "when": "0 9 * * *"}
NOTE = "이 예약에서는 hejo_head 도구를 쓸 수 없으니 쓰지 말고 하세요."
TOMORROW_9 = "2026-01-02T00:00:00Z"  # 한국 1월 2일 09:00


class World:
    def __init__(self, env, room: str, topic: str, session: str, origin: str, gate: Gate) -> None:
        self.env, self.room, self.topic, self.session, self.origin = env, room, topic, session, origin
        self.gate = gate  # 열면 헤드가 답을 끝낸다
        self.store, self.cron, self.book = env.runtime.store, env.cron, env.runtime.service.schedules.book

    async def call(self, command: dict | None = None, **fields) -> dict:
        """헤드의 Hermes 세션에서 도구를 부른다. 실제처럼 웹 루프 밖의 스레드에서 돈다."""
        args = {"command": {**(command or {}), **fields}}
        return json.loads(await asyncio.to_thread(rt_mod.dispatch_head, HEAD, self.session, args))

    async def rows(self, command: dict | None = None, **fields) -> list[dict]:
        out = await self.call(command, **fields)
        assert out["ok"] is True, out
        return out["rows"]

    async def row(self, command: dict | None = None, **fields) -> dict:
        found = await self.rows(command, **fields)
        assert len(found) == 1
        return found[0]

    async def no(self, command: dict | None = None, **fields) -> str:
        """거절 한 줄. Hermes가 준 문장은 새지 않는다."""
        out = await self.call(command, **fields)
        assert set(out) == {"ok", "error"} and out["ok"] is False, out
        assert "secret" not in out["error"] and "할 일의 내용" not in out["error"]
        return out["error"]

    def job(self, profile: str = HEAD, *, name: str = "있던 예약", when: str = "0 9 * * *", on: bool = True) -> str:
        """Hermes에 이미 있는 예약(HEJO가 모르는 것)."""
        job_id = self.cron.create(profile, CronDraft(name, "할 일", when, timezone="Asia/Seoul"), "")
        if on:
            self.cron.resume(profile, job_id)
        self.cron.calls.clear()
        return job_id

    def delivery(self, **values) -> None:
        """지금 답하고 있는 전달의 값을 바꾼다."""
        self.store.run(f"UPDATE deliveries SET {', '.join(f'{k} = ?' for k in values)} WHERE message_id = ?", (*values.values(), self.origin))

    def writes(self) -> list[str]:
        return [name for name in self.cron.names() if name != "jobs"]


@asynccontextmanager
async def office(home):
    async with make_env(home) as env:
        room = (await assign(env, memory_profile=""))["project_id"]
        topic = await env.ok(await env.post(f"/projects/{room}/topics", {"title": "예약"}), 201)
        origin, session, gate = await ask_head(env, topic["id"], "예약을 부탁해")
        try:
            yield World(env, room, topic["id"], session, origin["id"], gate)
        finally:
            gate.open()
        await env.idle()


# -- 스키마와 안내 -------------------------------------------------------------------------------------------------------
def test_description_and_guide_explain_schedules():
    description = TOOL_SCHEMA["description"]
    for text in (description, GUIDE_TEXT):
        for phrase in ("다시 묻지 않고", "첫 실행 시각", "한국 시간으로", "둘 이상이면 고르게", "켠 뒤에만 실행", "맥락을 모르므로"):
            assert phrase in text, phrase
        for phrase in ("finance: true", "금융 총괄", "delegated", "start: null", "자정", "to_profile", "할 일 전문",
                       "멈춘 예약에도 next_run_at", "0 9 * * *", "state"):
            assert phrase in text, phrase
        assert "금융 공간의 예약은 아직 만들 수 없습니다" not in text
    for phrase in ("schedule_list {profile?, job_id?}", "schedule_add {name, prompt, when, profile?, topic_id?, start?, finance?}",
                   "schedule_change {job_id, profile?, name?, prompt?, when?, start?, topic_id?, to_profile?}", "schedule_run {job_id, profile?}",
                   "schedule_stop {job_id, profile?, reason?}", "사용자 글에 답하는 턴에서만",
                   "멈춘 예약에도 next_run_at"):
        assert phrase in description, phrase
    assert not any(action.startswith("schedule") for action in WAKE_ACTIONS)


# -- 만들기 --------------------------------------------------------------------------------------------------------------
@async_test
async def test_add_defaults_to_head_and_this_topic_and_the_result_arrives(hermes_home):
    """AC-01: 묻지 않고 만들어 켜고 첫 실행 시각을 준다. 직원은 헤드, 결과는 지금 주제로 온다."""
    async with office(hermes_home) as w:
        row = await w.row(ADD)
        assert row == {"job_id": row["job_id"], "profile": HEAD, "name": "아침 정리", "when": "0 9 * * *",
                       "start": None, "next_run_at": TOMORROW_9, "topic_id": w.topic, "created": True}
        stored = w.cron.stored[HEAD, row["job_id"]]
        assert stored.job.enabled and (stored.draft.prompt, stored.draft.timezone) == (f"어제 일을 정리해 줘\n\n{NOTE}", "Asia/Seoul")
        link = w.book.get(HEAD, row["job_id"])
        assert (link.owner, link.state, link.topic_id) == ("head", "ready", w.topic)
        # 중복은 안내를 붙이기 전의 할 일로 가린다
        same = json.dumps([HEAD, "0 9 * * *", "어제 일을 정리해 줘", w.topic, None, False], ensure_ascii=False)
        assert link.key == f"msg:{w.origin}:{hashlib.sha256(same.encode()).hexdigest()[:16]}"

        w.env.clock.advance(86400)
        w.cron.fire_due("정리한 내용이에요")
        await w.env.runtime.service.schedules.tick()
        got = [m for m in await messages(w.env, w.topic) if "schedule" in m]
        assert [(m["text"], m["schedule"]["job_id"], m["schedule"]["name"]) for m in got] == [("정리한 내용이에요", row["job_id"], "아침 정리")]


@async_test
async def test_same_user_message_makes_one(hermes_home):
    """AC-02: 같은 글의 같은 직원·일정·할 일은 하나다. 내용이나 글이 다르면 다른 예약이다."""
    async with office(hermes_home) as w:
        first = await w.row(ADD)
        again = await w.row(ADD, name="다른 이름", when=" 0  9 * * * ", prompt="어제 일을\n정리해 줘 ")
        assert again == {**first, "created": False}
        for other in ({"prompt": "오늘 일을 정리해 줘"}, {"when": "0 10 * * *"}, {"profile": "mira"}):
            assert (await w.row(ADD, **other))["created"] is True
        assert len(w.cron.stored) == 4

        # 사용자의 다음 글이면 같은 내용이어도 새 예약이다.
        w.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at, written_by) "
                    "SELECT 'msg_next', topic_id, 900, 'user', '하나 더', 'completed', recipients, created_at, 'user' "
                    "FROM messages WHERE id = ?", (w.origin,))
        w.delivery(message_id="msg_next")
        assert (await w.row(ADD))["job_id"] != first["job_id"]


@async_test
async def test_repeating_a_once_only_add_after_its_time_returns_the_same(hermes_home):
    async with office(hermes_home) as w:
        once = {**ADD, "when": "2026-01-01T10:00"}
        first = await w.row(once)
        assert (first["when"], first["next_run_at"]) == ("2026-01-01T10:00:00+09:00", "2026-01-01T01:00:00Z")
        w.env.clock.advance(7200)
        assert (await w.row(once))["job_id"] == first["job_id"] and len(w.cron.stored) == 1


@pytest.mark.parametrize("when,sent,next_run", [
    ("30 18 * * 1-5", "30 18 * * 1-5", "2026-01-01T09:30:00Z"),            # 1월 1일은 목요일
    ("0 9 1,15 * *", "0 9 1,15 * *", "2026-01-15T00:00:00Z"),
    ("*/10  9-18 * * *", "*/10 9-18 * * *", "2026-01-01T00:10:00Z"),
    ("every 3h", "every 3h", "2026-01-01T03:00:00Z"),
    ("Every 30M", "every 30m", "2026-01-01T00:30:00Z"),
    ("every 1d", "every 1d", "2026-01-02T00:00:00Z"),
    ("2026-01-03T09:00", "2026-01-03T09:00:00+09:00", "2026-01-03T00:00:00Z"),       # 오프셋이 없으면 한국 시간
    ("2026-01-03 09:00:30", "2026-01-03T09:00:30+09:00", "2026-01-03T00:00:30Z"),
    ("2026-01-03T00:00:00Z", "2026-01-03T09:00:00+09:00", "2026-01-03T00:00:00Z"),
    ("2026-01-02T19:00:00-05:00", "2026-01-03T09:00:00+09:00", "2026-01-03T00:00:00Z"),
])
@async_test
async def test_when_forms(hermes_home, when, sent, next_run):
    async with office(hermes_home) as w:
        row = await w.row(ADD, when=when)
        assert (row["when"], row["next_run_at"]) == (sent, next_run)
        assert w.cron.stored[HEAD, row["job_id"]].draft.schedule == sent


@async_test
async def test_unreadable_or_past_when(hermes_home):
    async with office(hermes_home) as w:
        job = w.job()
        for when in ("", "매일 9시", "9시", "0 9 * *", "0 9 * * * *", "every", "every 0h", "every 3w", "3h", "every monday 9am",
                     "every monday at 9 am", "0 9 * * *; ls", "2026-01-03", "20260103T0900", "2026-13-03T09:00", "2026-01-03T25:00",
                     "0 ９ * * *"):
            assert await w.no(ADD, when=when) == BAD_WHEN, when
            assert await w.no(action="schedule_change", job_id=job, when=when) == BAD_WHEN, when
        for when in ("2025-12-31T09:00", "2026-01-01T09:00", "2026-01-01T00:00:00Z"):  # 지금도 지난 시각이다
            assert await w.no(ADD, when=when) == PAST
            assert await w.no(action="schedule_change", job_id=job, when=when) == PAST
        assert w.writes() == [] and w.book.links() == []


@async_test
async def test_where_results_can_go(hermes_home):
    async with office(hermes_home) as w:
        project, topic = await new_topic(w.env, members=("mira",), title="견적")
        assert (await w.row(ADD, profile="mira"))["topic_id"] == w.topic                    # 관제실은 어느 직원의 결과든 받는다
        assert (await w.row(ADD, profile="mira", when="0 8 * * *", topic_id=topic))["topic_id"] == topic
        before = len(w.cron.stored)
        assert await w.no(ADD, topic_id=topic) == TOPIC_REASONS["invalid_value"]            # 헤드는 그 프로젝트의 구성원이 아니다
        assert await w.no(ADD, topic_id="t_none") == TOPIC_REASONS["topic_not_found"]
        w.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (topic,))
        assert await w.no(ADD, profile="mira", when="0 7 * * *", topic_id=topic) == TOPIC_REASONS["topic_archived"]
        w.store.run("UPDATE projects SET kind = 'finance' WHERE id = ?", (project,))
        assert await w.no(ADD, profile="mira", when="0 7 * * *", topic_id=topic) == NO_LEAD
        assert len(w.cron.stored) == before


# -- 목록 ----------------------------------------------------------------------------------------------------------------
@async_test
async def test_list_shows_managed_staff_only(hermes_home):
    async with office(hermes_home) as w:
        made = await w.row(ADD)
        mira, atlas = w.job("mira", name="뉴스"), w.job("atlas")
        w.cron.pause("mira", mira)
        await w.env.ok(await w.env.put("/head/scope/atlas", {"managed": False}))
        listed = {r["job_id"]: r for r in await w.rows(action="schedule_list")}
        assert set(listed) == {made["job_id"], mira}
        assert listed[made["job_id"]] == {"job_id": made["job_id"], "profile": HEAD, "name": "아침 정리", "when": "0 9 * * *",
                                          "start": None, "next_run_at": TOMORROW_9, "state": "scheduled", "last_status": None, "topic_id": w.topic}
        assert listed[mira] == {"job_id": mira, "profile": "mira", "name": "뉴스", "when": "0 9 * * *", "next_run_at": TOMORROW_9,
                                "start": None, "state": "paused", "last_status": None, "topic_id": None}
        assert [r["job_id"] for r in await w.rows(action="schedule_list", profile="mira")] == [mira]
        never_started = w.job("mira", on=False)
        paused = {r["job_id"]: r for r in await w.rows(action="schedule_list", profile="mira")}
        assert paused[never_started] == {**listed[mira], "job_id": never_started, "name": "있던 예약", "next_run_at": None}
        assert await w.no(action="schedule_list", profile="atlas") == SCHEDULE_NO_STAFF
        for command in (dict(ADD), {"action": "schedule_remove", "job_id": atlas}, {"action": "schedule_run", "job_id": atlas}):
            assert await w.no(command, profile="atlas") == SCHEDULE_NO_STAFF                 # 범위 밖은 없는 직원과 같다
            assert await w.no(command, profile="ghost") == SCHEDULE_NO_STAFF
        assert ("atlas", atlas) in w.cron.stored


@async_test
async def test_only_a_single_managed_job_returns_the_prompt(hermes_home):
    async with office(hermes_home) as w:
        job = w.job("mira")
        assert await w.no(action="schedule_list", job_id=job) == NOT_FOUND
        listed = await w.row(action="schedule_list", profile="mira")
        assert set(listed) == ROW
        detail = await w.row(action="schedule_list", profile="mira", job_id=job)
        assert detail == {**listed, "prompt": "할 일"}
        await w.env.ok(await w.env.put("/head/scope/mira", {"managed": False}))
        assert await w.no(action="schedule_list", profile="mira", job_id=job) == SCHEDULE_NO_STAFF
        assert w.writes() == []


@async_test
async def test_schedule_changes_use_the_session_and_distinguish_clear_from_omission(hermes_home):
    async with office(hermes_home) as w:
        ops = w.env.runtime.head.ops
        ops.connector = SimpleNamespace(schedule=lambda *args, **kwargs: None)
        ops.schedules = lambda: SimpleNamespace(staff=lambda: [HEAD, "mira", "atlas"], change=lambda profile, job, **kw: kw)
        change = {"action": "schedule_change", "job_id": "0" * 12}
        assert await w.row(change, start=None) == {"here": w.topic, "start": None}
        assert await w.row(change, to_profile="mira", topic_id="t_target") == {
            "here": w.topic, "to_profile": "mira", "topic_id": "t_target"}
        assert await w.row(change, start="2026-01-02") == {"here": w.topic, "start": "2026-01-02"}
        await w.env.ok(await w.env.put("/head/scope/atlas", {"managed": False}))
        for profile in ("atlas", "unknown"):
            assert await w.no(change, to_profile=profile, name="바꾸지 않음") == SCHEDULE_NO_STAFF
        assert await w.no(change, here="t_fake", start=None) == INVALID_ARGS


@async_test
async def test_finance_requests_use_only_the_verified_turn_and_acknowledge_delegation(hermes_home):
    async with office(hermes_home) as w:
        seen = []
        ack = {"status": "delegated", "profile": "mira", "topic_id": "t_fin", "delegation_id": "dlg_example"}

        def receive(flags, desk, action, **fields):
            seen.append((flags.topic_id, action, fields))
            return ack

        w.env.runtime.head.ops.connector = SimpleNamespace(schedule=receive)
        args = {**ADD, "name": "  금융   정리 ", "finance": True, "start": "2026-01-02"}
        for name in ("hejo-recall", " HEJO-recall   추가 "):
            assert await w.no(args, name=name) == INTERNAL
            assert await w.no(action="schedule_change", profile="mira", job_id="1" * 12, name=name) == INTERNAL
        assert not seen
        assert await w.row(args) == ack
        assert seen == [(w.topic, "schedule_add", {
            "profile": None, "topic_id": None, "origin_key": w.origin, "finance": True, "start": args["start"],
            "name": "금융 정리", "prompt": ADD["prompt"], "when": ADD["when"]})]
        for action in ("change", "pause", "resume", "run", "remove"):
            values = {"profile": "mira", "job_id": "1" * 12}
            if action == "change":
                values["start"] = None
            assert await w.row(action=f"schedule_{action}", **values) == ack
            assert seen[-1] == (w.topic, f"schedule_{action}", values)
        w.delivery(head_relay="dlg_example")
        assert await w.no(args) == SCHEDULE_RELAY_TURN
        assert len(seen) == 6 and not w.writes()


@async_test
async def test_finance_lead_receives_the_request_and_head_reads_what_was_saved(hermes_home):
    """일반 대화에서 헤드가 맡긴 요청은 접수만 된다. 총괄이 처리한 뒤 헤드가 그 예약을 다시 본다."""
    async with office(hermes_home) as w:
        rt = w.env.runtime
        rt.service.head_desk.loop = asyncio.get_running_loop()  # 운영에서는 Runtime이 시작할 때 건다.
        await assign_finance(w.env, "nova")
        before = ledger(w.env)
        gate = Gate()
        w.env.fake.script("nova", Wait(gate), Complete(text="예약을 만들었습니다."))
        try:
            request = {**ADD, "name": "지출 정리", "prompt": "어제 지출을 정리해 줘", "finance": True}
            receipt = await w.row(request)
            assert receipt["status"] == "delegated" and receipt["profile"] == "nova"
            assert await w.row(request) == receipt and len(delegations(w.env)) == 1
            assert not w.writes() and not w.book.links()
            await wait_for(lambda: bool(turns(w.env, "nova")))
            session = turns(w.env, "nova")[-1]["session"]
            tool = FinanceOps(rt.store, rt.runner, schedule=rt.head.finance_schedule)
            command = {"command": {"action": "schedule_add"}}
            response = json.loads(await asyncio.to_thread(tool.handle, "nova", session, command))
            assert response["ok"], response
            made, = response["rows"]
            job = made["job_id"]
            assert made == {"job_id": job, "profile": "nova", "name": request["name"], "when": ADD["when"], "start": None,
                            "next_run_at": TOMORROW_9, "topic_id": receipt["topic_id"], "created": True}
            assert json.loads(await asyncio.to_thread(tool.handle, "nova", session, command)) == response
            assert len(w.cron.stored) == 1 and w.cron.stored["nova", job].draft.prompt == ""
            listed = await w.row(action="schedule_list")
            assert set(listed) == ROW and listed["name"] == request["name"] and listed["topic_id"] == receipt["topic_id"]
            assert await w.row(action="schedule_list", profile="nova", job_id=job) == {**listed, "prompt": request["prompt"]}
            assert ledger(w.env) == before
        finally:
            gate.open()


@async_test
async def test_finance_flag_never_falls_through_to_a_plain_reservation(hermes_home):
    async with office(hermes_home) as w:
        calls = []
        w.env.runtime.head.ops.connector = SimpleNamespace(schedule=lambda *args, **kwargs: calls.append(kwargs))
        for flag in (False, None, 0, 1, "true"):
            assert await w.no(ADD, finance=flag) == INVALID_ARGS
        assert calls == []
        assert await w.no(ADD, finance=True) == SCHEDULE_UNAVAILABLE
        assert len(calls) == 1 and calls[0]["finance"] is True
        assert not w.writes() and not w.book.links()


@async_test
async def test_list_names_the_staff_it_could_not_read(hermes_home):
    """읽지 못한 직원을 조용히 빼지 않는다."""
    async with office(hermes_home) as w:
        w.cron.fail("jobs", HermesError(SECRET))
        assert f"'{HEAD}'" in await w.no(action="schedule_list", profile=HEAD)
        w.cron.fail("jobs", HermesUnavailable(SECRET))
        assert await w.no(action="schedule_list") == UNREACHABLE
        w.cron.fail("jobs", HermesUnsupported(SECRET))
        assert await w.no(action="schedule_list") == UNSUPPORTED
        w.env.fake.unavailable = True
        assert await w.no(action="schedule_list") == UNREACHABLE
        w.env.fake.unavailable = False


# -- 고치기·멈추기·켜기·실행·중지·지우기 -------------------------------------------------------------------------------------
@async_test
async def test_change_pause_resume_and_remove(hermes_home):
    async with office(hermes_home) as w:
        made = await w.row(ADD)
        job = {"job_id": made["job_id"]}
        row = await w.row(action="schedule_change", **job, name="저녁 정리", when="0 18 * * *")
        assert set(row) == ROW and (row["name"], row["when"], row["next_run_at"]) == ("저녁 정리", "0 18 * * *", "2026-01-01T09:00:00Z")
        draft = w.cron.stored[HEAD, made["job_id"]].draft
        assert (draft.prompt, draft.timezone) == (f"어제 일을 정리해 줘\n\n{NOTE}", "Asia/Seoul")
        assert w.book.get(HEAD, made["job_id"]).name == "저녁 정리"                           # 결과 글의 이름도 따라간다
        for prompt in ("오늘 일을 정리해 줘", f"오늘 일을 정리해 줘\n\n{NOTE}"):                 # 안내는 고쳐도 한 번이다
            assert (await w.row(action="schedule_change", **job, prompt=prompt))["name"] == "저녁 정리"
            assert w.cron.stored[HEAD, made["job_id"]].draft.prompt == f"오늘 일을 정리해 줘\n\n{NOTE}"

        row = await w.row(action="schedule_pause", **job)
        assert set(row) == ROW and (row["state"], row["next_run_at"]) == ("paused", "2026-01-01T09:00:00Z")
        row = await w.row(action="schedule_resume", **job)
        assert set(row) == ROW and (row["state"], row["next_run_at"]) == ("scheduled", "2026-01-01T09:00:00Z")

        assert await w.row(action="schedule_remove", **job) == {**job, "profile": HEAD, "status": "removed"}
        assert w.cron.stored == {} and w.book.links() == []
        assert await w.no(action="schedule_remove", **job) == NOT_FOUND


@async_test
async def test_schedules_hejo_did_not_make(hermes_home):
    """HEJO에 기록이 없는 예약도 직원을 적으면 다룬다. 직원을 안 적으면 헤드의 예약만 찾는다."""
    async with office(hermes_home) as w:
        job = w.job("mira")
        assert await w.no(action="schedule_pause", job_id=job) == NOT_FOUND
        assert (await w.row(action="schedule_pause", job_id=job, profile="mira"))["state"] == "paused"
        assert (await w.row(action="schedule_remove", job_id=job, profile="mira"))["status"] == "removed"
        assert w.cron.stored == {}


@async_test
async def test_run_and_stop(hermes_home):
    async with office(hermes_home) as w:
        job = {"job_id": w.job()}
        assert await w.row(action="schedule_stop", **job) == {**job, "profile": HEAD, "cancelled": False}
        assert await w.row(action="schedule_run", **job) == {**job, "profile": HEAD, "started": True}
        assert await w.row(action="schedule_stop", **job, reason="잘못 시켰어요") == {**job, "profile": HEAD, "cancelled": True}
        assert w.cron.cancelled == [(HEAD, job["job_id"], "잘못 시켰어요")]
        assert await w.no(action="schedule_stop", **job, reason="가" * 201) == SCHEDULE_LONG_REASON

        once = w.job(when="2026-01-01T10:00:00+09:00")
        await w.row(action="schedule_pause", **job)
        assert await w.no(action="schedule_run", **job) == PAUSED                            # 먼저 켜라고 답한다
        w.env.clock.advance(7200)
        w.cron.fire_due()
        assert await w.no(action="schedule_run", job_id=once) == FINISHED
        assert "run" not in w.cron.names()


@async_test
async def test_schedule_hejo_uses_is_not_changed(hermes_home):
    async with office(hermes_home) as w:
        job = {"job_id": w.job(name="hejo-recall")}
        other = {"job_id": w.job()}
        w.cron.calls.clear()
        for command in ({"action": "schedule_change", "name": "다른 이름"}, {"action": "schedule_pause"}, {"action": "schedule_resume"},
                        {"action": "schedule_remove"}):
            assert await w.no(command, **job) == INTERNAL
        assert await w.no(ADD, name="hejo-recall 하나 더") == INTERNAL
        assert await w.no(action="schedule_change", **other, name="hejo-recall") == INTERNAL
        assert w.writes() == []


# -- 턴 조건 ---------------------------------------------------------------------------------------------------------------
WRITES = [ADD, *({"action": f"schedule_{name}", "job_id": "0" * 12} for name in ("pause", "resume", "run", "stop", "remove")),
          {"action": "schedule_change", "job_id": "0" * 12, "name": "새 이름"}]


@async_test
async def test_only_turns_answering_the_user_may_write(hermes_home):
    """AC-02: 보고, 깨우기, 사용자가 직접 쓰지 않은 글, 답하는 중이 아닌 때, 개인 세션에서는 아무것도 바꾸지 않는다."""
    async with office(hermes_home) as w:
        async def all_refused(reason: str) -> None:
            for command in WRITES:
                assert await w.no(command) == reason, command

        listing = {"action": "schedule_list"}
        w.delivery(head_relay="dg_0001")
        await all_refused(SCHEDULE_RELAY_TURN)
        assert await w.rows(listing) == []                     # 읽기는 된다
        w.delivery(head_relay=None, head_wake="wake_0001")
        await all_refused(WAKE_TURN)
        assert await w.no(listing) == WAKE_TURN
        w.delivery(head_wake=None)

        for writer in ("head", "system", None):
            w.store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, w.origin))
            await all_refused(SCHEDULE_NO_ORIGIN)
        w.store.run("UPDATE messages SET written_by = 'user' WHERE id = ?", (w.origin,))
        w.delivery(state="queued")
        await all_refused(SCHEDULE_NO_ORIGIN)
        w.delivery(state="running")

        w.env.runtime.head.ops.external = SimpleNamespace(is_private=lambda flags: True)
        await all_refused(PRIVATE_SESSION)
        assert await w.rows(listing) == []
        w.env.runtime.head.ops.external = w.env.runtime.head.external
        assert w.writes() == [] and w.store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0
        assert (await w.row(ADD))["created"] is True           # 같은 턴이 보통 턴이면 된다


@async_test
async def test_a_follow_up_turn_only_lists(hermes_home):
    """백그라운드 작업이 끝나 이어 답하는 차례는 지난 사용자 글을 가리키지만 사용자가 지금 부탁한 것이 아니다."""
    async with office(hermes_home) as w:
        job = w.job()
        w.gate.open()
        await w.env.idle()
        gate = Gate()
        w.env.fake.auto_turn(w.session, Delta("백업이 끝났어요."), Wait(gate), Complete())
        await wait_for(lambda: w.store.scalar("SELECT reply_message_id FROM deliveries WHERE follow_up_of IS NOT NULL"))
        for command in WRITES[1:]:
            assert await w.no({**command, "job_id": job}) == SCHEDULE_NO_ORIGIN, command
        assert await w.no(ADD) == SCHEDULE_NO_ORIGIN
        assert w.writes() == [] and w.store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0
        assert [row["job_id"] for row in await w.rows(action="schedule_list")] == [job]  # 읽기는 된다
        gate.open()
        await w.env.idle()
        _, w.session, gate = await ask_head(w.env, w.topic, "그 예약 지워 줘")
        try:
            assert (await w.row(action="schedule_remove", job_id=job))["status"] == "removed"  # 다음 사용자 글에서는 된다
        finally:
            gate.open()


# -- 인자 ------------------------------------------------------------------------------------------------------------------
@async_test
async def test_bad_arguments_and_limits(hermes_home):
    async with office(hermes_home) as w:
        job = w.job()
        for command in ({"action": "schedule_add", "name": "이름", "prompt": "할 일"}, {**ADD, "job_id": job}, {**ADD, "prompt": 3},
                        {**ADD, "finance": False}, {**ADD, "finance": 1}, {**ADD, "start": False}, {**ADD, "start": {}},
                        {"action": "schedule_change", "job_id": job, "start": True},
                        {"action": "schedule_change", "job_id": job, "start": {}},
                        {"action": "schedule_change", "job_id": job, "finance": True},
                        {**ADD, "prompt": "할\x00일"}, {**ADD, "name": "이\ud800름"}, {"action": "schedule_pause"},
                        {"action": "schedule_pause", "job_id": 1}, {"action": "schedule_change", "job_id": job},
                        {"action": "schedule_list", "topic_id": w.topic}, {"action": "schedule_run", "job_id": job, "when": "every 1h"},
                        {"action": "schedule_stop", "job_id": job, "reason": "\x00"}):
            assert await w.call(command) == {"ok": False, "error": INVALID_ARGS}, command
        change = {"action": "schedule_change", "job_id": job}
        for name in ("가" * 121, " \n"):
            assert await w.no(ADD, name=name) == await w.no(change, name=name) == SCHEDULE_BAD_NAME
        for prompt in ("가" * 8001, " \n"):
            assert await w.no(ADD, prompt=prompt) == await w.no(change, prompt=prompt) == SCHEDULE_BAD_PROMPT
        for unknown in ("있던 예약", "0" * 12, ""):  # 이름으로는 찾지 않는다
            assert await w.no(action="schedule_remove", job_id=unknown) == NOT_FOUND
        assert w.writes() == []
        row = await w.row(ADD, name="가" * 120, prompt="나" * 8000)
        assert row["name"] == "가" * 120


# -- 실패 ------------------------------------------------------------------------------------------------------------------
@async_test
async def test_add_failures(hermes_home, caplog):
    async with office(hermes_home) as w:
        w.cron.fail("jobs", HermesUnavailable(SECRET))
        assert await w.no(ADD) == UNREACHABLE                  # 만들기 전에 닿지 못했다
        w.cron.fail("create", HermesError(SECRET))
        assert await w.no(ADD) == REJECTED
        w.cron.fail("create", HermesUnsupported(SECRET))
        assert await w.no(ADD) == UNSUPPORTED
        assert w.cron.stored == {} and w.store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0

        # 만들었는데 답도 목록도 못 받았다: 다시 부르지 말라고 알리고, 그래도 부르면 같은 예약이다
        real = w.cron.create

        def lost(*args):
            real(*args)
            w.cron.fail("jobs", HermesUnavailable(SECRET))
            raise HermesUnavailable(SECRET)

        w.cron.create = lost
        reason = await w.no(ADD)
        assert reason == MAKE_UNCONFIRMED and "다시 부르지 마세요" in reason
        w.cron.create = real
        assert (await w.row(ADD))["next_run_at"] == TOMORROW_9 and len(w.cron.stored) == 1
        assert "secret" not in caplog.text and "할 일의 내용" not in caplog.text and ADD["prompt"] not in caplog.text


@async_test
async def test_made_but_not_yet_on_has_no_first_run(hermes_home):
    async with office(hermes_home) as w:
        w.cron.fail("resume", HermesUnavailable(SECRET))
        row = await w.row(ADD)
        assert (row["created"], row["next_run_at"]) == (True, None)
        await w.env.runtime.service.schedules.tick()           # 켜기는 다음 점검이 이어 간다
        assert (await w.row(ADD))["next_run_at"] == TOMORROW_9


@pytest.mark.parametrize("action,call", [("change", "edit"), ("pause", "pause"), ("resume", "resume"), ("run", "run"), ("stop", "cancel"),
                                         ("remove", "remove")])
@async_test
async def test_change_failures(hermes_home, action, call):
    async with office(hermes_home) as w:
        command = {"action": f"schedule_{action}", "job_id": w.job(on=action != "resume"), **({"name": "새 이름"} if action == "change" else {})}
        for exc, reason in ((HermesError, REJECTED), (HermesUnsupported, UNSUPPORTED), (HermesUnavailable, UNCONFIRMED),
                            (CronNotFound, NOT_FOUND), (CronConflict, CONFLICT)):
            w.cron.fail(call, exc(SECRET))
            assert await w.no(command) == reason
        w.cron.fail("jobs", HermesUnavailable(SECRET))         # 바꾸기 전 읽기가 실패하면 아무것도 하지 않았다
        before = w.cron.names().count(call)
        assert await w.no(command) == UNREACHABLE
        assert w.cron.names().count(call) == before


@async_test
async def test_changed_but_not_read_back_is_unconfirmed(hermes_home):
    async with office(hermes_home) as w:
        job, real = w.job(), w.cron.pause

        def pause(*args):
            real(*args)
            w.cron.fail("jobs", HermesError(SECRET))

        w.cron.pause = pause
        assert await w.no(action="schedule_pause", job_id=job) == UNCONFIRMED


# -- 늦은 주입 --------------------------------------------------------------------------------------------------------------
@async_test
async def test_desk_is_looked_up_on_every_call(hermes_home):
    async with office(hermes_home) as w:
        head, service = w.env.runtime.head, w.env.runtime.service
        desk = [None]
        made = Head(w.store, w.env.fake, w.env.clock, send=lambda r: None, finance_lead=lambda: "", schedules=lambda: desk[0])
        head.ops = made.ops
        for command in ({"action": "schedule_list"}, ADD):
            assert await w.no(command) == SCHEDULE_UNAVAILABLE
        desk[0] = HeadSchedule(service)
        assert (await w.row(ADD))["created"] is True
        head.ops.schedules = None                              # 주입 없음
        assert await w.no(action="schedule_list") == SCHEDULE_UNAVAILABLE
