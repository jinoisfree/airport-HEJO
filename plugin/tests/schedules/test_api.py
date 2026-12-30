"""예약 경로 9개(계약 6절 **예약**, 5절 **ScheduleLink**, 12절). Hermes는 `FakeCron` 대역이다."""

from __future__ import annotations

import json
import logging
import threading
from dataclasses import replace

import pytest

from finance_agent_util import assign
from harness import MOUNT_PREFIX, REPO_ROOT, Env, async_test, make_env, new_topic
from hejo_app import errors
from hejo_app.hermes_cron import CronConflict, CronDraft, CronIncident, CronNote
from hejo_app.runner import HermesError, HermesUnavailable, HermesUnsupported
from hejo_app.runtime import reset
from hejo_app.store import StoreError
from schedule_examples import complete_once, prepare_schedule_example
from seed import Seeder

_EXAMPLES = REPO_ROOT / "docs" / "api-examples" / "plugin"
EXAMPLES = {path.name: json.loads(path.read_text(encoding="utf-8"))
            for path in [*sorted(_EXAMPLES.glob("schedules-*.json")), _EXAMPLES / "choice-schedule-put.json"]}
JOB, OTHER, GONE = "a1b2c3d4e5f6", "b1b2c3d4e5f6", "000000000000"
PATH = f"/schedules/mira/{JOB}"


def add_job(env: Env, profile: str = "mira", job_id: str = JOB, **state) -> None:
    """정해진 번호의 예약을 대역에 넣는다."""
    made = env.cron.create(profile, CronDraft("아침 뉴스 정리", "할 일", "0 9 * * *"), "시험")
    entry = env.cron.stored.pop((profile, made))
    entry.job = replace(entry.job, id=job_id, **state)
    env.cron.stored[profile, job_id] = entry
    env.cron.calls.clear()


async def refused(response, status: int, code: str, field: str | None = None) -> dict:
    assert response.status_code == status, response.text
    error = response.json()["error"]
    assert error["code"] == code, error
    assert (error.get("details") or {}).get("field") == field, error
    return error


# -- 계약 예시 ----------------------------------------------------------------------------------------------------------
def _example_world(env: Env, name: str) -> None:
    env.fake.add_profile("atlas", "Atlas")
    seed = Seeder(env.runtime)
    seed.project("proj_example_1", "예시", members=[("atlas", "Atlas", None)], next_flight_no=3)
    seed.topic("topic_example_1", "proj_example_1", 1, "뉴스")
    seed.topic("topic_example_archived", "proj_example_1", 2, "지난 뉴스", archived=True)
    seed.baseline()
    add_job(env, "atlas")
    book = env.runtime.service.schedules.book
    env.cron.stored["atlas", JOB].notes["last_topic"] = CronNote("last_topic", "어제는 반도체 소식을 다뤘다", "2026-01-02T00:01:00Z")
    env.cron.incident_rows["atlas"] = [CronIncident("inc_example_1", "alerted", JOB, "timeout", "2026-01-01T00:00:00Z",
                                                    "2026-01-02T00:00:00Z", "provider timeout")]
    if name == "schedules-list-ok.json":
        book.put("atlas", JOB, {"name": "아침 뉴스 정리", "topic_id": "topic_example_1"})
        book.put("atlas", OTHER, {"name": "서버 점검", "pause_note": "점검 기간이라 쉬는 중", "paused_at": "2026-01-02T03:00:00Z",
                                  "seen_execution_id": "exec_example_4"})
    elif name == "schedules-cancel-ok.json":
        env.cron.start("atlas", JOB)
    elif name == "schedules-notepad-hermes-error.json":
        env.cron.fail("notes", HermesUnsupported("이 Hermes에서는 지원하지 않습니다."))
    prepare_schedule_example(env, name)


@async_test
async def test_every_contract_example_replays_with_the_same_values(tmp_path, monkeypatch):
    assert len(EXAMPLES) == 20
    for name, example in EXAMPLES.items():
        async with make_env(tmp_path / name) as env:
            _example_world(env, name)
            if name == "schedules-notepad-put-ok.json":
                env.clock.advance(24 * 3600 + 300)  # 예시의 적은 시각 2026-01-02T00:05:00Z
            if name == "schedules-list-ok.json":
                env.clock.advance(24 * 3600)  # 예시의 처음 못 읽은 시각 2026-01-02T00:00:00Z
                env.cron.fail("runs", HermesUnavailable("시험"))
                await env.runtime.service.schedules.results.tick()
                env.clock.advance(31 * 60)
            if name == "schedules-list-db-unavailable.json":
                monkeypatch.setattr(env.runtime.service.schedules.book, "links", _broken)
            response = await env.request(example["method"], example["path"], body=example["request"].get("body"))
            assert response.status_code == example["status"], (name, response.text)
            assert response.headers["cache-control"] == "no-store", name
            want, got = example["response"], response.json()
            if example["status"] < 400 or name in ("schedules-resume-conflict.json", "schedules-put-signal-conflict.json"):
                assert got == want, name
            else:
                assert {k: v for k, v in got["error"].items() if k != "message"} == \
                    {k: v for k, v in want["error"].items() if k != "message"}, name
        reset()


def _broken():
    raise StoreError("열 수 없음")


# -- 연결 정보 ---------------------------------------------------------------------------------------------------------
@async_test
async def test_list_shows_only_known_jobs_and_counts_daily_jobs_still_to_move(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, topic = await new_topic(env)
        add_job(env)
        assert await env.ok(await env.get("/schedules")) == {"schedules": [], "moving": 0, "choice_supported": True}
        store, book = env.runtime.store, env.runtime.service.schedules.book
        store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES ('d1', ?, 'mira', '정리', ?)", (topic, store.now_ts()))
        book.begin("msg:1", profile="mira", owner="chat", name="만드는 중", draft={}, topic_id=topic)  # 번호가 아직 없다
        book.put("mira", JOB, {"name": "아침", "topic_id": topic})
        listed = await env.ok(await env.get("/schedules"))
        assert listed["moving"] == 1 and [s["job_id"] for s in listed["schedules"]] == [JOB]
        assert store.scalar("SELECT COUNT(*) FROM daily_jobs") == 1  # 목록은 옛 예약을 직접 옮기지 않는다
        assert env.cron.calls == []


@async_test
async def test_put_changes_only_what_was_sent_without_asking_hermes(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, topic = await new_topic(env)
        env.fake.unavailable = True  #Hermes가 꺼져 있어도 저장된다
        first =await env.ok(await env.put(PATH, {"name": "아침", "topic_id": topic}))
        assert first == {"profile": "mira", "job_id": JOB, "name": "아침", "destination": "topic", "topic_id": topic,
                         "pause_note": None, "paused_at": None, "seen_execution_id": None}
        paused = await env.ok(await env.put(PATH, {"pause_note": "휴가", "paused_at": "2026-01-02T12:00:00+09:00"}))
        assert paused == {**first, "pause_note": "휴가", "paused_at": "2026-01-02T03:00:00Z"}
        seen = await env.ok(await env.put(PATH, {"seen_execution_id": "exec_1"}))
        assert seen == {**paused, "seen_execution_id": "exec_1"}
        cleared = await env.ok(await env.put(PATH, {"topic_id": None, "pause_note": None, "paused_at": None, "seen_execution_id": None}))
        assert cleared == {**first, "destination": "none", "topic_id": None}
        assert (await env.ok(await env.get("/schedules")))["schedules"] == [cleared]
        assert env.cron.calls == []


@async_test
async def test_list_and_put_say_since_when_results_are_unread(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, topic = await new_topic(env)
        add_job(env)
        link = await env.ok(await env.put(PATH, {"name": "아침", "topic_id": topic}))
        env.cron.fail("runs", HermesUnavailable("x"))
        await env.runtime.service.schedules.tick()
        env.clock.advance(30 * 60)
        assert (await env.ok(await env.get("/schedules")))["schedules"] == [link]  # 30분까지는 키가 없다
        env.clock.advance(1)
        unread = {**link, "unread_since": "2026-01-01T00:00:00Z"}
        assert (await env.ok(await env.get("/schedules")))["schedules"] == [unread]
        assert await env.ok(await env.put(PATH, {"name": "아침"})) == unread
        await env.runtime.service.schedules.tick()  # 다시 읽혔다
        assert (await env.ok(await env.get("/schedules")))["schedules"] == [link]
        assert await env.ok(await env.put(PATH, {"name": "아침"})) == link


@async_test
async def test_a_deleted_topic_leaves_the_link_lost_until_it_is_cut(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, topic = await new_topic(env)
        await env.ok(await env.put(PATH, {"name": "아침", "topic_id": topic}))
        await env.ok(await env.delete(f"/topics/{topic}"))
        (lost,) = (await env.ok(await env.get("/schedules")))["schedules"]
        assert lost["destination"] == "lost" and lost["topic_id"] is None
        assert (await env.ok(await env.put(PATH, {"seen_execution_id": "exec_1"})))["destination"] == "lost"
        assert (await env.ok(await env.put(PATH, {"topic_id": None})))["destination"] == "none"


@pytest.mark.parametrize(("body", "field"), [
    ({}, None), ([], None), ("글", None), (None, None),
    ({"enabled": True}, "enabled"),
    ({"name": None}, "name"), ({"name": " "}, "name"), ({"name": 3}, "name"), ({"name": "가\x00"}, "name"),
    ({"topic_id": 3}, "topic_id"), ({"topic_id": ""}, "topic_id"), ({"topic_id": "\ud800"}, "topic_id"),
    ({"pause_note": 1}, "pause_note"), ({"pause_note": "가" * 201}, "pause_note"),
    ({"paused_at": "2026-01-02T03:00:00"}, "paused_at"), ({"paused_at": "어제"}, "paused_at"), ({"paused_at": 1}, "paused_at"),
    ({"seen_execution_id": 1}, "seen_execution_id"), ({"seen_execution_id": ""}, "seen_execution_id"),
])
@async_test
async def test_put_refuses_a_wrong_body_and_saves_nothing(tmp_path, body, field):
    async with make_env(tmp_path / "h") as env:
        response = await env.client.request("PUT", MOUNT_PREFIX + PATH, content=json.dumps(body))
        await refused(response, 400, "invalid_request", field)
        assert env.runtime.service.schedules.book.links() == []


@async_test
async def test_bodies_that_are_empty_or_not_json_are_refused(tmp_path):
    async with make_env(tmp_path / "h") as env:
        for method, path in (("PUT", PATH), ("PUT", f"{PATH}/notepad"), ("POST", f"{PATH}/cancel"), ("POST", f"{PATH}/rearm")):
            for content in (b"", b"{", b"\xff"):
                await refused(await env.client.request(method, MOUNT_PREFIX + path, content=content), 400, "invalid_request")
        assert env.cron.calls == []


@async_test
async def test_a_reason_of_exactly_the_limit_is_kept(tmp_path):
    async with make_env(tmp_path / "h") as env:
        assert (await env.ok(await env.put(PATH, {"pause_note": "가" * 200})))["pause_note"] == "가" * 200


# -- 받을 대화 ---------------------------------------------------------------------------------------------------------
@async_test
async def test_results_go_only_to_a_topic_of_the_agents_own_project_or_the_head_room(tmp_path):
    async with make_env(tmp_path / "h") as env:
        env.fake.add_profile("atlas", "Atlas")
        project, topic = await new_topic(env, members=("atlas",))
        error = await refused(await env.put(PATH, {"topic_id": topic}), 400, "invalid_value", "topic_id")
        assert "직원" in error["message"]
        missing = await env.put(PATH, {"topic_id": "topic_none"})
        assert missing.status_code == 404 and missing.json()["error"] == errors.topic_not_found("topic_none").body()["error"]
        await env.ok(await env.post(f"/projects/{project}/members", {"profiles": ["mira"]}))
        assert (await env.ok(await env.put(PATH, {"topic_id": topic})))["topic_id"] == topic

        # 관제실은 헤드(atlas)만 구성원이지만 다른 직원의 결과도 받는다
        room = (await env.ok(await env.put("/head", {"profile": "atlas", "revision": 0})))["project_id"]
        head_topic = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "보고"}), 201))["id"]
        assert (await env.ok(await env.put(PATH, {"topic_id": head_topic})))["topic_id"] == head_topic


@async_test
async def test_customer_finance_and_archived_topics_are_conflicts(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, topic = await new_topic(env, members=("mira",))
        await env.ok(await env.put(PATH, {"name": "아침", "topic_id": topic}))
        Seeder(env.runtime).topic("topic_customer", project, 90, "고객 A",
                                  origin={"kind": "customer", "source": "instagram", "hermes_session_id": "instagram_1"})
        await refused(await env.put(PATH, {"topic_id": "topic_customer"}), 409, "conflict")

        space = await assign(env, "mira")
        finance = (await env.ok(await env.post(f"/projects/{space}/topics", {"title": "가계부"}), 201))["id"]
        await refused(await env.put(PATH, {"topic_id": finance}), 409, "conflict")

        old = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "지난 일"}), 201))["id"]
        await env.ok(await env.post(f"/topics/{old}/archive"))
        response = await env.put(PATH, {"name": "바뀐 이름", "topic_id": old})
        assert response.status_code == 409 and response.json()["error"]["code"] == "topic_archived"
        (link,) = (await env.ok(await env.get("/schedules")))["schedules"]
        assert link["topic_id"] == topic and link["name"] == "아침"  # 거절한 요청은 다른 칸도 바꾸지 않는다


# -- 직원과 예약 번호 ---------------------------------------------------------------------------------------------------
HERMES_ROUTES = [
    ("GET", "notepad", None, "notes"),
    ("PUT", "notepad", {"key": "k", "value": "v"}, "set_note"),
    ("POST", "cancel", {"reason": ""}, "cancel"),
    ("POST", "rearm", {"at": "2026-01-05T09:00:00+09:00"}, "rearm"),
    ("POST", "resume", None, "jobs"),
]


@async_test
async def test_unknown_agents_and_jobs_are_told_apart(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        for method, tail, body, _ in HERMES_ROUTES:
            ghost = await env.request(method, f"/schedules/ghost/{JOB}/{tail}", body=body)
            assert ghost.status_code == 404 and ghost.json()["error"]["code"] == "profile_not_found"
            assert ghost.json()["error"]["details"] == {"profiles": ["ghost"]}
            assert env.cron.calls == []
            await refused(await env.request(method, f"/schedules/mira/{GONE}/{tail}", body=body), 404, "not_found")
            await refused(await env.request(method, f"/schedules/nova/{JOB}/{tail}", body=body), 404, "not_found")  # 다른 직원의 번호
            env.cron.calls.clear()
        for path in ("/schedules/ghost/incidents", "/schedules/ghost/incidents/inc_1/ack"):
            method = "POST" if path.endswith("ack") else "GET"
            assert (await env.request(method, path)).json()["error"]["code"] == "profile_not_found"


@async_test
async def test_names_and_options_in_place_of_a_job_id_never_reach_hermes(tmp_path):
    """Hermes 명령은 번호 자리에 이름도 받는다. HEJO는 번호로만 부른다(계약 6절)."""
    async with make_env(tmp_path / "h") as env:
        for bad in ("아침 뉴스 정리", "--help", JOB.upper(), JOB + "0", JOB + "%0A"):
            await refused(await env.put(f"/schedules/mira/{bad}", {"name": "아침"}), 404, "not_found")
            for method, tail, body, _ in HERMES_ROUTES:
                await refused(await env.request(method, f"/schedules/mira/{bad}/{tail}", body=body), 404, "not_found")
        assert env.cron.calls == [] and env.runtime.service.schedules.book.links() == []


@async_test
async def test_hermes_failures_become_the_contract_codes(tmp_path):
    routes = [(m, f"{PATH}/{tail}", body, call) for m, tail, body, call in HERMES_ROUTES] + [
        ("GET", "/schedules/mira/incidents", None, "incidents"), ("POST", "/schedules/mira/incidents/inc_1/ack", None, "ack")]
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        for method, path, body, call in routes:
            for failure, status, code in ((HermesUnavailable(), 503, "hermes_unavailable"), (HermesError("거절"), 502, "hermes_error"),
                                          (HermesUnsupported("지원 안 함"), 502, "hermes_error"), (CronConflict("x"), 409, "conflict")):
                env.cron.fail(call, failure)
                await refused(await env.request(method, path, body=body), status, code)


@async_test
async def test_hermes_down_before_the_agent_check_is_unavailable(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        env.fake.unavailable = True
        await refused(await env.get(f"{PATH}/notepad"), 503, "hermes_unavailable")
        assert env.cron.calls == []


@async_test
async def test_hermes_is_called_off_the_web_loop(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        loop_thread, seen = threading.get_ident(), {}
        original = env.cron._call

        def watch(name, *args):
            seen[name] = threading.get_ident()
            return original(name, *args)

        env.cron._call = watch
        for method, tail, body, _ in HERMES_ROUTES:
            await env.request(method, f"{PATH}/{tail}", body=body)
        await env.get("/schedules/mira/incidents")
        await env.post("/schedules/mira/incidents/inc_1/ack")
        assert set(seen) == {"notes", "set_note", "cancel", "rearm", "jobs", "resume", "incidents", "ack"}
        assert loop_thread not in seen.values()


# -- 메모장 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_notes_are_written_deleted_and_read_again(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        assert await env.ok(await env.get(f"{PATH}/notepad")) == {"notes": []}
        env.cron.stored["mira", JOB].notes["old"] = CronNote("old", "잘린 값", None, editable=False)
        value = "첫 줄\n  둘째 줄 = 값\n"
        saved = await env.ok(await env.put(f"{PATH}/notepad", {"key": "--cursor x", "value": value}))
        assert saved == {"notes": [{"key": "old", "value": "잘린 값", "updated_at": None, "editable": False},
                                   {"key": "--cursor x", "value": value, "updated_at": "2026-01-01T00:00:00Z", "editable": True}]}
        assert env.cron.names()[-2:] == ["set_note", "notes"]
        left = await env.ok(await env.put(f"{PATH}/notepad", {"key": "--cursor x", "value": None}))
        assert [n["key"] for n in left["notes"]] == ["old"]


@async_test
async def test_note_limits_follow_hermes(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        path = f"{PATH}/notepad"
        await env.ok(await env.put(path, {"key": "k" * 128, "value": "가" * 5461 + "a"}))  # 128자, 16384바이트
        await env.ok(await env.put(path, {"key": "빈 값", "value": ""}))
        env.cron.calls.clear()
        for body, field in (({"value": "v"}, "key"), ({"key": "", "value": "v"}, "key"), ({"key": "k" * 129, "value": "v"}, "key"),
                            ({"key": 1, "value": "v"}, "key"), ({"key": "a\nb", "value": "v"}, "key"), ({"key": "a\n", "value": "v"}, "key"),
                            ({"key": "a\rb", "value": "v"}, "key"), ({"key": "a\x00", "value": "v"}, "key"), ({"key": "k"}, "value"),
                            ({"key": "k", "value": 1}, "value"), ({"key": "k", "value": "가" * 5462}, "value"),
                            ({"key": "k", "value": "\x00"}, "value"), ({"key": "k", "value": "v", "editable": True}, "editable")):
            await refused(await env.put(path, body), 400, "invalid_request", field)
        surrogate = await env.client.request("PUT", MOUNT_PREFIX + path, content=b'{"key": "k", "value": "\\ud800"}')
        await refused(surrogate, 400, "invalid_request", "value")
        assert env.cron.calls == []


# -- 중지와 되살리기 -----------------------------------------------------------------------------------------------------
@async_test
async def test_resume_does_not_replay_a_missed_slot_or_start_twice(tmp_path):
    async with make_env(tmp_path / "h") as env:
        env.cron.verified = True
        add_job(env, next_run_at="2025-12-31T09:00:00Z")
        for body in ({}, {"profile": "다른 직원"}, []):
            await refused(await env.post(PATH + "/resume", body), 400, "invalid_request")
        assert env.cron.calls == []
        for _ in range(2):
            reply = await env.post(PATH + "/resume")
            assert await env.ok(reply) == {"next_run_at": "2026-01-01T09:00:00Z"}
            assert reply.headers["cache-control"] == "no-store"
            assert env.cron.fire_due() == []
        assert env.cron.names().count("resume") == 1
        env.clock.advance(9 * 3600)
        assert env.cron.fire_due() == [("mira", JOB)]
        assert env.cron.fire_due() == []


@async_test
async def test_the_shipped_version_turns_on_a_long_paused_schedule_and_tells_reasons_apart(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env, next_run_at="2025-12-31T09:00:00Z")
        for _ in range(2):
            assert (await env.post(PATH + "/resume")).status_code == 200
        assert env.cron.names().count("resume") == 1 and env.cron.stored["mira", JOB].job.enabled
        assert env.cron.fire_due() == [("mira", JOB)] and env.cron.fire_due() == []  # 지난 차례는 한 번으로 합쳐진다
        once = env.cron.create("mira", CronDraft("한 번", "확인", "2026-01-01T00:01:00Z"), "")
        env.clock.advance(3600)
        past = await refused(await env.post(f"/schedules/mira/{once}/resume"), 409, "conflict")
        book = env.runtime.service.schedules.book
        book.put("mira", once, {"name": "한 번"})
        book.patch(f"job:mira:{once}", transferring_to="staff:x")
        busy = await refused(await env.post(f"/schedules/mira/{once}/resume"), 409, "conflict")
        assert "지난 한 번짜리" in past["message"] and "잠시 뒤" in busy["message"]


@pytest.mark.parametrize("seconds", [0, 120, 121])
@async_test
async def test_completed_resume_is_conflict_without_sending_a_command(tmp_path, seconds):
    async with make_env(tmp_path / "h") as env:
        job = env.cron.create("mira", CronDraft("예약", "확인", "2026-01-01T00:00:00Z"), "")
        env.cron.resume("mira", job)
        assert env.cron.fire_due() == [("mira", job)]
        env.clock.advance(seconds)
        env.cron.calls.clear()
        await refused(await env.post(f"/schedules/mira/{job}/resume"), 409, "conflict")
        assert env.cron.names() == ["jobs"]


@async_test
async def test_application_cannot_retarget_or_resume_financial_signal(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, topic = await new_topic(env)
        add_job(env)
        book = env.runtime.service.schedules.book
        book.begin("signal", profile="mira", owner="head", name="개인 이름", topic_id=topic, signal="finance",
                   draft={"prompt": "개인 내용", "schedule": "0 9 * * *", "timezone": "Asia/Seoul"})
        book.created("signal", JOB)
        book.ready("signal")
        original = book.get("mira", JOB)
        for changes in ({"name": None}, {"topic_id": None}, {"name": "다른 이름", "pause_note": "메모"},
                        {"topic_id": "없는 주제", "seen_execution_id": "다른 실행"}):
            await refused(await env.put(PATH, changes), 409, "conflict")
            assert book.get("mira", JOB) == original
        await refused(await env.post(PATH + "/resume"), 409, "conflict")
        reply = await env.ok(await env.put(PATH, {"pause_note": "개인 메모"}))
        assert reply["name"] == "금융 예약" and reply["destination"] == "none" and reply["signal"] == "finance"
        assert reply["topic_id"] is None and reply["pause_note"] is None
        assert "개인" not in str(reply) and env.cron.calls == []
        saved = book.get("mira", JOB)
        # 신호의 실행과 내용은 원래 대화에 있다. Hermes를 부르지 않고 까닭을 적어 거절한다.
        for path, body, why in (("cancel", {"reason": "그만"}, "대화에서 멈춰"), ("rearm", {"at": "2026-02-01T09:00:00+09:00"}, "되살릴 수 없습니다"),
                                ("notepad", {"key": "k", "value": "개인 메모"}, "메모를 적을 수 없습니다")):
            reply = await (env.put if path == "notepad" else env.post)(f"{PATH}/{path}", body)
            assert why in reply.json()["error"]["message"]
            await refused(reply, 409, "conflict")
        assert env.cron.calls == [] and book.get("mira", JOB) == saved


@async_test
async def test_cancel_passes_the_reason_and_says_whether_a_run_was_stopped(tmp_path):
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        assert await env.ok(await env.post(f"{PATH}/cancel", {"reason": "자료가 바뀜"})) == {"cancelled": False}
        env.cron.start("mira", JOB)
        assert await env.ok(await env.post(f"{PATH}/cancel", {"reason": "가" * 200})) == {"cancelled": True}
        assert await env.ok(await env.post(f"{PATH}/cancel", {})) == {"cancelled": True}
        assert env.cron.cancelled == [("mira", JOB, "가" * 200), ("mira", JOB, "")]
        for body, field in (({"reason": "가" * 201}, "reason"), ({"reason": None}, "reason"), ({"why": "x"}, "why")):
            await refused(await env.post(f"{PATH}/cancel", body), 400, "invalid_request", field)
        assert len(env.cron.cancelled) == 2


@async_test
async def test_rearm_takes_only_a_later_moment_with_an_offset(tmp_path):
    async with make_env(tmp_path / "h") as env:  # 지금은 2026-01-01T00:00:00Z
        add_job(env)
        complete_once(env, "mira", JOB)
        for at in (None, 5, "", "내일", "2026-01-05", "2026-01-05T09:00:00", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00.900000Z",
                   "2026-01-01T08:59:59+09:00", "9999-12-31T23:59:59-23:00"):
            await refused(await env.post(f"{PATH}/rearm", {"at": at}), 400, "invalid_value", "at")
        await refused(await env.post(f"{PATH}/rearm", {}), 400, "invalid_value", "at")
        await refused(await env.post(f"{PATH}/rearm", {"at": "2026-01-05T09:00:00+09:00", "now": True}), 400, "invalid_request", "now")
        assert env.cron.calls == []
        assert await env.ok(await env.post(f"{PATH}/rearm", {"at": "2026-01-01T09:00:01+09:00"})) == {"next_run_at": "2026-01-01T00:00:01Z"}
        assert env.cron.stored["mira", JOB].job.schedule == "2026-01-01T09:00:01+09:00"  # 사용자가 고른 시간대 그대로 간다
        await refused(await env.post(f"{PATH}/rearm", {"at": "2026-01-05T09:00:00Z"}), 409, "conflict")  # 이제 끝난 예약이 아니다


# -- 문제 기록 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_incidents_are_acknowledged_once(tmp_path):
    async with make_env(tmp_path / "h") as env:
        row = CronIncident("inc_1", "detected", JOB, "unknown", None, None, "오류")
        env.cron.incident_rows["mira"] = [row]
        assert (await env.ok(await env.get("/schedules/mira/incidents")))["incidents"] == [
            {"id": "inc_1", "state": "detected", "job_id": JOB, "failure_type": "unknown", "first_seen_at": None, "last_seen_at": None,
             "error": "오류"}]
        assert (await env.ok(await env.get("/schedules/nova/incidents"))) == {"incidents": []}
        assert await env.ok(await env.post("/schedules/mira/incidents/inc_1/ack")) == {"id": "inc_1", "state": "closed"}
        await refused(await env.post("/schedules/mira/incidents/inc_1/ack"), 404, "not_found")
        await refused(await env.post("/schedules/nova/incidents/inc_1/ack"), 404, "not_found")


# -- 로그 --------------------------------------------------------------------------------------------------------------
@async_test
async def test_private_text_never_reaches_the_log(tmp_path, caplog):
    caplog.set_level(logging.DEBUG)
    async with make_env(tmp_path / "h") as env:
        add_job(env)
        secret = "비밀내용"
        await env.ok(await env.put(PATH, {"name": secret, "pause_note": secret}))
        await env.ok(await env.put(f"{PATH}/notepad", {"key": secret, "value": secret}))
        await env.ok(await env.post(f"{PATH}/cancel", {"reason": secret}))
        await env.put(f"{PATH}/notepad", {"key": secret, "value": secret * 9999})
        for failure in (HermesError(secret), RuntimeError(secret)):
            env.cron.fail("set_note", failure)
            response = await env.put(f"{PATH}/notepad", {"key": secret, "value": secret})
            assert response.status_code in (500, 502)
        assert secret not in caplog.text
