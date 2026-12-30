"""신호 예약: 임시 DB의 등록 내용만 같은 대화로 보내고 현재 자격을 매번 대조한다."""

import asyncio
from dataclasses import replace
from importlib.util import find_spec

import pytest

from finance_agent_util import assign, finance_session
from harness import async_test, make_env
from hejo_app import finance_lead
from hejo_app.clock import parse_ts
from hejo_app.hermes_cron import CronConflict, CronDraft, CronNotFound
from hejo_app.schedules import timing
from hejo_app.schedules.maker import LEAD_NOTICE
from hejo_app.schedules.results import _Unread

PROFILE = "nova"
SECRET = "예산 한도와 남은 금액을 알려 줘"
MISSED = "예약 시각이 지나 이번 차례를 실행하지 못했어요."
ONCE = "2026-01-01T03:00:00Z"


async def _topic(env):
    await assign(env, PROFILE)
    return (await finance_session(env, PROFILE))[0]


def _register(env, topic, when="every 3h"):
    book = env.runtime.service.schedules.book
    job = env.cron.create(PROFILE, CronDraft("금융 예약", "", when, timezone="Asia/Seoul", signal="finance"), "HEJO 123")
    env.cron.resume(PROFILE, job)
    key = f"msg:{job}"
    draft = {"signal_name": "남은 예산", "signal_prompt": SECRET, "schedule": when, "timezone": "Asia/Seoul",
             "approved_topic_id": topic}
    book.begin(key, profile=PROFILE, owner="head", name="금융 예약", draft=draft, topic_id=topic, signal="finance",
               due=env.cron.stored[PROFILE, job].job.next_run_at)
    book.created(key, job)
    book.ready(key)
    return book.by_key(key)


def _messages(env):
    return env.runtime.store.all("SELECT * FROM messages WHERE text LIKE '[HEJO 매일 실행 %' OR text = ?", (MISSED,))


@async_test
async def test_use_only_registered_job_and_prompt_once_across_concurrent_checks_and_restart(tmp_path):
    async with make_env(tmp_path) as env:
        topic = await _topic(env)
        row = _register(env, topic)
        entry = env.cron.stored[PROFILE, row.job_id]
        entry.job = replace(entry.job, name="다른 작업", prompt_preview="다른 내용")
        env.cron.stored["other", row.job_id] = replace(entry)
        stray = env.cron.create(PROFILE, entry.draft, "HEJO 456")
        env.cron.resume(PROFILE, stray)
        env.clock.advance(10803)
        env.cron.fire_due("일반 답으로 들어가면 안 되는 내용")
        schedules = env.runtime.service.schedules
        await asyncio.gather(schedules.signals.tick(), schedules.signals.tick())
        await schedules.results.tick()
        await env.idle()
        [msg] = _messages(env)
        assert (msg["topic_id"], msg["author_kind"], msg["written_by"], msg["text"]) == (
            topic, "user", "system", f"[HEJO 매일 실행 {row.job_id}] {SECRET}")
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM schedule_results") == 0
        updated = schedules.book.by_key(row.key)
        assert updated.due == "2026-01-01T06:00:03Z" and updated.draft["consumed_at"] == "2026-01-01T03:00:03Z"
        assert "edit" not in env.cron.names()  # 목록의 every 180m은 등록한 every 3h와 같다
    async with make_env(tmp_path, clock=env.clock, cron=env.cron) as again:
        await again.runtime.service.schedules.signals.tick()
        assert len(_messages(again)) == 1


@async_test
async def test_a_turn_someone_else_already_took_is_not_delivered(tmp_path, monkeypatch):
    """차례 넘김이 거절되면 글도 넣지 않는다."""
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        schedules = env.runtime.service.schedules
        env.clock.advance(10800)
        env.cron.fire_due()
        monkeypatch.setattr(schedules.book, "advance", lambda *_, **__: False)
        await schedules.signals.tick()
        assert not _messages(env) and schedules.book.by_key(row.key).due == row.due
        monkeypatch.undo()
        await schedules.signals.tick()
        assert len(_messages(env)) == 1


@async_test
async def test_run_in_tool_thread_needs_live_enabled_signal_and_preserves_turn(tmp_path):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        schedules = env.runtime.service.schedules
        env.runtime.service.head_desk.loop = asyncio.get_running_loop()
        await asyncio.to_thread(schedules.signals.run, PROFILE, row.job_id)
        await env.idle()
        assert len(_messages(env)) == 1 and schedules.book.by_key(row.key) == row
        assert "run" not in env.cron.names()
        env.cron.pause(PROFILE, row.job_id)
        with pytest.raises(CronConflict):
            schedules.signals.run(PROFILE, row.job_id)
        with pytest.raises(CronNotFound):
            schedules.signals.run("other", row.job_id)
        assert len(_messages(env)) == 1


@pytest.mark.parametrize("change", ["archived", "secret", "customer", "member", "lead", "finance", "redirect"])
@async_test
async def test_delivery_rechecks_topic_membership_and_finance_lead(tmp_path, monkeypatch, change):
    async with make_env(tmp_path) as env:
        topic = await _topic(env)
        row = _register(env, topic)
        store = env.runtime.store
        schedules = env.runtime.service.schedules
        if change in ("archived", "secret"):
            store.run(f"UPDATE topics SET {change}=1 WHERE id=?", (topic,))
        elif change == "customer":
            store.run("UPDATE topics SET origin='customer' WHERE id=?", (topic,))
        elif change == "member":
            store.run("DELETE FROM project_members WHERE profile=?", (PROFILE,))
        elif change == "lead":
            monkeypatch.setattr(finance_lead, "current", lambda state: ("other", ""))
        elif change == "finance":
            store.run("UPDATE projects SET kind='general' WHERE id=(SELECT project_id FROM topics WHERE id=?)", (topic,))
        else:  # 0.8.19가 같은 금융 공간의 다른 대화로 연결을 바꿨다.
            redirected = (await finance_session(env, PROFILE))[0]
            schedules.book.update(row.key, topic_id=redirected)
        with pytest.raises(CronConflict):
            schedules.signals.run(PROFILE, row.job_id)
        env.clock.advance(10800)
        env.cron.fire_due()
        await schedules.signals.tick()
        after = schedules.book.by_key(row.key)
        if change == "lead":  # 새 총괄로 옮기지 않고 차례를 소비하지 않은 채 멈춘다
            assert after.due == row.due and after.draft["lead_stopped"]
        else:
            assert after.due == "2026-01-01T06:00:00Z"
        assert not _messages(env)


@async_test
async def test_completed_once_message_and_turn_rollback_together(tmp_path, monkeypatch, caplog):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env), ONCE)
        schedules = env.runtime.service.schedules
        env.clock.advance(10800)
        env.cron.fire_due()
        insert = env.runtime.service._insert_user_message

        def broken(*args, **kwargs):
            insert(*args, **kwargs)
            raise RuntimeError(SECRET)

        with monkeypatch.context() as m:
            m.setattr(env.runtime.service, "_insert_user_message", broken)
            await schedules.signals.tick()
        assert not _messages(env) and schedules.book.by_key(row.key) == row
        assert SECRET not in caplog.text
        await schedules.signals.tick()
        await schedules.signals.tick()
        await env.idle()
        assert len(_messages(env)) == 1 and schedules.book.by_key(row.key).due is None


@async_test
async def test_late_once_notice_storage_retries_in_original_topic_only(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        topic = await _topic(env)
        row = _register(env, topic, ONCE)
        other = (await finance_session(env, PROFILE))[0]
        schedules = env.runtime.service.schedules
        env.clock.advance(10800 + 86400)
        env.cron.fire_due()
        write = schedules.results._write

        def broken(*args):
            write(*args)
            raise RuntimeError(SECRET)

        with monkeypatch.context() as m:
            m.setattr(schedules.results, "_write", broken)
            await schedules.signals.tick()
        updated = schedules.book.by_key(row.key)
        assert updated.due is None and updated.draft["tell"] == MISSED and not _messages(env)
        schedules.book.update(row.key, topic_id=other)
        await schedules.tick()
        assert not _messages(env) and schedules.book.by_key(row.key).draft["tell"] == MISSED
        schedules.book.update(row.key, topic_id=topic)
        await schedules.tick()
        await schedules.tick()
        [msg] = _messages(env)
        assert (msg["text"], msg["topic_id"], msg["author_profile"]) == (MISSED, topic, PROFILE)
        assert not schedules.book.by_key(row.key).draft.get("tell")


@async_test
async def test_schedule_repairs_only_confirmed_difference_and_never_copies_work_to_cron(tmp_path):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env), "2026-01-01T03:00:55Z")
        entry = env.cron.stored[PROFILE, row.job_id]
        schedules = env.runtime.service.schedules
        entry.job = replace(entry.job, next_run_at=None)
        await schedules.signals.tick()
        assert "edit" not in env.cron.names()
        entry.job = replace(entry.job, next_run_at="2026-01-01T03:00:02Z")
        await schedules.signals.tick()
        assert env.cron.names().count("edit") == 1
        assert entry.job.next_run_at == "2026-01-01T03:00:55Z" and entry.draft.prompt == ""
        assert SECRET not in repr(entry) and not _messages(env)


@async_test
async def test_old_snapshot_cannot_be_used_after_change_while_reading_cron(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        env.clock.advance(10800)
        env.cron.fire_due()
        schedules = env.runtime.service.schedules
        jobs = env.cron.jobs

        def read(profile):
            result = jobs(profile)
            schedules.book.patch(row.key, signal_prompt="다른 내용")
            return result

        monkeypatch.setattr(env.cron, "jobs", read)
        await schedules.signals.tick()
        assert not _messages(env) and schedules.book.by_key(row.key).due == row.due


@async_test
async def test_recovery_skips_restored_turn_and_first_supplement_is_consumed_once(tmp_path):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        env.clock.advance(10800)
        schedules = env.runtime.service.schedules
        schedules.book.patch(row.key, supplement=row.due, restored_at=row.due)
        await schedules.signals.tick()
        assert not _messages(env) and schedules.book.by_key(row.key).due == row.due
        schedules.book.patch(row.key, restored_at=None)
        await schedules.signals.tick()
        env.clock.advance(2)
        env.cron.finish(PROFILE, row.job_id, "바로 뒤에 들어온 두 번째 신호")
        await schedules.signals.tick()
        await env.idle()
        updated = schedules.book.by_key(row.key)
        assert len(_messages(env)) == 1 and updated.due == "2026-01-01T06:00:00Z"
        assert not updated.draft.get("supplement")


@async_test
async def test_result_read_before_signal_registration_cannot_import_a_hermes_answer(tmp_path):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        env.cron.finish(PROFILE, row.job_id, "일반 결과")
        run = env.cron.stored[PROFILE, row.job_id].runs[0]
        env.runtime.service.schedules.results._take(PROFILE, row.job_id, run)
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM schedule_results") == 0


@async_test
async def test_ordinary_unread_notice_is_not_sent_to_a_signal(tmp_path):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        results = env.runtime.service.schedules.results
        results._unread[PROFILE, row.job_id] = _Unread("HermesError", env.runtime.store.now_ts())
        env.clock.advance(1801)
        results._tell_unread(PROFILE, row.job_id)
        assert not env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE text LIKE '%결과를 대화로 가져오지%'")


@pytest.mark.parametrize("changed", [{"script": "other.py"}, {"no_agent": False}])
@async_test
async def test_replaced_script_cannot_trigger_a_signal_or_receive_repair(tmp_path, changed):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        entry = env.cron.stored[PROFILE, row.job_id]
        entry.job = replace(entry.job, **changed)
        env.clock.advance(10800)
        env.cron.fire_due()
        signals = env.runtime.service.schedules.signals
        await signals.tick()
        assert not _messages(env)
        with pytest.raises(CronConflict):
            signals.run(PROFILE, row.job_id)
        entry.job = replace(entry.job, schedule="every 20m")
        await signals.tick()
        assert "edit" not in env.cron.names()


@async_test
async def test_registered_signal_does_not_rely_on_gateway_script_fields(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        schedules = env.runtime.service.schedules
        env.cron.pause(PROFILE, row.job_id)
        entry = env.cron.stored[PROFILE, row.job_id]
        entry.job = replace(entry.job, script=None, no_agent=None)
        calls = []
        for name in ("edit", "resume"):
            def capture(*args, method=getattr(env.cron, name), **kwargs):
                calls.append((method.__name__, kwargs.get("signal")))
                return method(*args, **kwargs)
            monkeypatch.setattr(env.cron, name, capture)
        schedules.maker.resume(PROFILE, row.job_id)
        schedules.maker.timing.change(PROFILE, row.job_id, schedule="every 4h")
        entry.job = replace(entry.job, schedule="every 20m")
        await schedules.signals.tick()
        assert calls == [("resume", True), ("edit", True), ("edit", True)]


@pytest.mark.parametrize("changed", [{"script": "other.py"}, {"no_agent": False}])
@pytest.mark.parametrize("action", ["resume", "change", "start"])
@async_test
async def test_signal_with_different_execution_settings_is_not_reactivated(tmp_path, changed, action):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        maker = env.runtime.service.schedules.maker
        env.cron.pause(PROFILE, row.job_id)
        entry = env.cron.stored[PROFILE, row.job_id]
        entry.job = replace(entry.job, **changed)
        env.cron.calls.clear()
        with pytest.raises(CronConflict):
            if action == "resume":
                maker.resume(PROFILE, row.job_id)
            elif action == "change":
                maker.timing.change(PROFILE, row.job_id, schedule="every 4h")
            else:
                maker.timing.start(row, entry.job)
        assert not entry.job.enabled
        assert not {"edit", "resume"} & set(env.cron.names())
        assert maker.book.by_key(row.key) == row


@async_test
async def test_delivery_queue_recovers_same_message_after_post_commit_failure(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env))
        env.clock.advance(10800)
        env.cron.fire_due()

        def broken(*args):
            raise RuntimeError("글과 전달을 저장한 직후 중단")

        monkeypatch.setattr(env.runtime.engine, "schedule_after_send", broken)
        await env.runtime.service.schedules.signals.tick()
        [message] = _messages(env)
        delivery = env.runtime.store.one("SELECT id,state FROM deliveries WHERE message_id=?", (message["id"],))
        assert delivery["state"] == "queued"
        assert env.runtime.service.schedules.book.by_key(row.key).due == "2026-01-01T06:00:00Z"
    async with make_env(tmp_path, clock=env.clock, cron=env.cron, fake=env.fake) as again:
        again.runtime.engine.bind_loop()
        await again.runtime.service.schedules.signals.tick()
        await again.idle()
        [recovered] = _messages(again)
        assert recovered["id"] == message["id"]
        [after] = again.runtime.store.all("SELECT id,state FROM deliveries WHERE message_id=?", (message["id"],))
        assert (after["id"], after["state"]) == (delivery["id"], "done")


@pytest.mark.parametrize("blocked", ["archived", "customer", "none"])
@async_test
async def test_a_reservation_stopped_for_a_new_lead_says_so_once_without_its_contents(tmp_path, monkeypatch, blocked):
    async with make_env(tmp_path) as env:
        topic = await _topic(env)
        row = _register(env, topic)
        store, schedules = env.runtime.store, env.runtime.service.schedules
        if blocked == "archived":
            store.run("UPDATE topics SET archived=1 WHERE id=?", (topic,))
        if blocked == "customer":
            store.run("UPDATE topics SET origin='customer' WHERE id=?", (topic,))
        monkeypatch.setattr(finance_lead, "current", lambda state: ("other", 2))
        for _ in range(3):
            await schedules.tick()
        saved = schedules.book.by_key(row.key).draft
        assert saved["lead_stopped"] and saved["paused"] and saved["signal_prompt"] == SECRET
        assert not env.cron.stored[PROFILE, row.job_id].job.enabled and env.cron.names().count("pause") == 1
        texts = [m["text"] for m in store.all("SELECT text FROM messages")]
        assert texts.count(LEAD_NOTICE) == (blocked == "none") and not any(SECRET in text for text in texts)


@async_test
async def test_missed_weekly_turn_retries_notice_only_after_restart(tmp_path, monkeypatch):
    when, following = "0 12 * * 4", "2026-01-08T03:00:00Z"

    def next_thursday(after, expr, zone):
        assert expr == when and zone == "Asia/Seoul" and parse_ts(ONCE) < after < parse_ts(following)
        return parse_ts(following)

    if find_spec("croniter") is None:
        monkeypatch.setattr(timing, "next_cron", next_thursday)
    async with make_env(tmp_path) as env:
        row = _register(env, await _topic(env), when)
        env.clock.advance(27 * 3600)
        env.cron.fire_due()
        schedules = env.runtime.service.schedules
        monkeypatch.setattr(schedules.results, "say", lambda notice: None)  # 안내 전 중단
        await schedules.signals.tick()
        updated = schedules.book.by_key(row.key)
        assert updated.due == following and updated.draft["tell"] == MISSED
        assert updated.draft["consumed_at"] == "2026-01-02T03:00:00Z"
        assert not _messages(env)
    async with make_env(tmp_path, clock=env.clock, cron=env.cron) as again:
        schedules = again.runtime.service.schedules
        await asyncio.gather(schedules.tick(), schedules.tick())
        [msg] = _messages(again)
        assert msg["text"] == MISSED and msg["topic_id"] == row.topic_id
        assert schedules.book.by_key(row.key).due == following
