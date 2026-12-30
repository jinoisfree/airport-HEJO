"""직원 변경(계약 6절). 중단·경합 뒤에도 활성 예약과 각 차례의 결과가 하나여야 한다."""

from __future__ import annotations

from dataclasses import replace

import pytest

from finance_agent_util import assign
from harness import async_test, make_env, messages, new_topic
from hejo_app.head.types import Refused
from hejo_app.hermes_cron import CronConflict, CronDraft, CronNote
from hejo_app.runner import HermesUnavailable


class Cut(BaseException):
    """외부 호출과 진행 상태 저장 사이의 프로세스 종료."""


OLD, NEW = "mira", "atlas"
DRAFT = CronDraft("아침 뉴스", "오늘의 소식", "every 3h", "Asia/Seoul")


def transfer(env):
    from hejo_app.schedules.transfer import Transfer

    service = env.runtime.service
    return Transfer(service.schedules.maker, service)


def source(env, topic, draft=DRAFT, *, paused=False):
    env.cron.verified = True  # 직원 변경은 전문 조회를 확인한 판에서만 된다
    job_id = env.cron.create(OLD, draft, "")
    env.cron.resume(OLD, job_id)
    if paused:
        env.cron.pause(OLD, job_id)
    env.runtime.service.schedules.book.put(OLD, job_id, {"name": draft.name, "topic_id": topic})
    env.cron.set_note(OLD, job_id, "중요", "두 줄\n이어서")
    return job_id


@pytest.mark.parametrize("operation", ["create", "set_note", "pause", "resume", "remove"])
@pytest.mark.parametrize("after", [False, True])
@async_test
async def test_restart_between_each_external_step_keeps_one_active_copy(hermes_home, operation, after):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        old_time = env.cron.jobs(OLD)[0].next_run_at
        env.cron.fail(operation, Cut(), after=after)
        with pytest.raises(Cut):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert sum(entry.job.enabled for entry in env.cron.stored.values()) <= 1
        if operation in ("create", "set_note"):
            assert env.cron.jobs(OLD)[0].enabled
        if operation == "create" and not after:
            transfer(env).recover()
            assert not env.cron.jobs(NEW)
        env.clock.advance(301 if operation == "create" and not after else 0)
        for _ in range(3):
            transfer(env).recover()
            assert sum(entry.job.enabled for entry in env.cron.stored.values()) <= 1
        assert not env.cron.jobs(OLD)
        [new] = env.cron.jobs(NEW)
        assert env.cron.notes(NEW, new.id)[0].value == "두 줄\n이어서"
        schedules = env.runtime.service.schedules
        row = schedules.book.get(NEW, new.id)
        assert row.topic_id == topic and not schedules.book.transfers()
        assert not row.draft.get("resume")
        if new.enabled:
            assert row.state == "ready"
        assert new.next_run_at == old_time or (not new.enabled and row.draft["first"] == old_time)
        assert env.cron.stored[NEW, new.id].draft.name == DRAFT.name
        env.clock.advance(3 * 3600 - (301 if operation == "create" and not after else 0))
        schedules.maker.step()
        env.cron.fire_due()
        schedules.maker.step()
        assert not env.cron.fire_due()
        assert len(env.cron.stored[NEW, new.id].runs) == 1


@async_test
async def test_transfer_retains_pause_settings_and_remaining_count(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        work = transfer(env)
        draft = replace(DRAFT, schedule="30 9 * * *", grace_minutes=60, repeat=8, completed=3,
                        model="example", reasoning_effort="low", catch_up=False, continuity=True)
        job_id = source(env, topic, draft, paused=True)
        env.runtime.service.schedules.book.put(OLD, job_id, {"pause_note": "쉬는 중", "paused_at": "2026-01-01T00:00:00Z"})
        new = work.change(OLD, job_id, NEW, topic_id=topic)
        assert not new.enabled and new.state == "paused"
        assert env.cron.stored[NEW, new.id].draft == replace(draft, repeat=5, completed=0)
        assert env.runtime.service.schedules.book.get(NEW, new.id).pause_note == "쉬는 중"
        assert env.cron.jobs(OLD) == []
        assert work.change(OLD, job_id, NEW, topic_id=topic).id == new.id
        assert len(env.cron.jobs(NEW)) == 1


@async_test
async def test_unlimited_repetitions_start_with_zero_completions(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic, replace(DRAFT, completed=4))
        new = transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert new.repeat is None and new.completed == 0


@async_test
async def test_destination_name_collision_fails_before_any_creation(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        other = env.cron.create(NEW, DRAFT, "")
        with pytest.raises(Refused, match="이름"):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert [job.id for job in env.cron.jobs(NEW)] == [other]
        assert env.cron.jobs(OLD)[0].enabled
        assert not env.runtime.service.schedules.book.transfers()


@async_test
async def test_destination_skill_is_checked_before_the_first_change(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        draft = replace(DRAFT, skills=("example-skill-1",))
        job_id = source(env, topic, draft)
        with pytest.raises(Refused, match="스킬"):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert env.cron.jobs(OLD)[0].enabled and not env.cron.jobs(NEW)
        env.runtime.service.admin.set_skill(NEW, "example-skill-1", True)
        new = transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert env.cron.stored[NEW, new.id].draft == draft


@async_test
async def test_internal_and_unmanaged_jobs_are_refused_before_copy(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        internal = source(env, topic, replace(DRAFT, name="hejo-recall"))
        with pytest.raises(CronConflict):
            transfer(env).change(OLD, internal, NEW, topic_id=topic)
        job_id = source(env, topic)
        env.runtime.service.head.scope.set_managed(NEW, False)
        with pytest.raises(Refused):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert all(job.enabled for job in env.cron.jobs(OLD)) and not env.cron.jobs(NEW)


@async_test
async def test_wait_until_the_original_first_slot(hermes_home):
    async with make_env(hermes_home) as env:
        env.cron.verified = True
        _, topic = await new_topic(env)
        first = "2026-01-03T09:00:00Z"
        schedules = env.runtime.service.schedules
        old = schedules.make("msg:wait", profile=OLD, owner="head", draft=DRAFT, topic_id=topic,
                             first=first, start=first)
        new = transfer(env).change(OLD, old.job_id, NEW, topic_id=topic)
        row = schedules.book.get(NEW, new.id)
        assert not new.enabled and row.state == "created"
        assert row.draft["first"] == first == row.draft["start"]
        assert row.draft["waiting"] == row.pause_note and row.pause_note
        assert not env.cron.jobs(OLD)
        env.clock.advance(54 * 3600)
        schedules.maker.step()
        assert env.cron.jobs(NEW)[0].next_run_at == first
        assert not env.cron.fire_due()
        env.clock.advance(3 * 3600)
        assert len(env.cron.fire_due()) == 1
        assert not env.cron.fire_due()


@async_test
async def test_unreadable_note_and_unsupported_setting_leave_source_unchanged(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        work = transfer(env)
        job_id = source(env, topic)
        before = env.cron.jobs(OLD)
        entry = env.cron.stored[OLD, job_id]
        entry.notes["숨김"] = CronNote("숨김", "비밀 내용", None, editable=False)
        with pytest.raises(Refused, match="메모") as error:
            work.change(OLD, job_id, NEW, topic_id=topic)
        assert "비밀 내용" not in str(error.value)
        entry.notes.clear()
        entry.draft = replace(DRAFT, unsupported=("monitor_url",))
        with pytest.raises(Refused, match="monitor_url"):
            work.preflight(OLD, job_id, NEW)
        assert env.cron.jobs(NEW) == [] and env.cron.jobs(OLD) == before


@async_test
async def test_source_deleted_before_handoff_cancels_copy(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        env.cron.fail("pause", Cut(), after=True)
        with pytest.raises(Cut):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        env.cron.remove(OLD, job_id)
        transfer(env).recover()
        assert not env.cron.stored and not env.runtime.service.schedules.book.transfers()
        assert env.cron.names().count("resume") == 1


@async_test
async def test_inflight_result_is_recorded_in_old_topic_before_removal(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        _, destination = await new_topic(env, members=(NEW,))
        job_id = source(env, topic)
        run = env.cron.start(OLD, job_id)
        new = transfer(env).change(OLD, job_id, NEW, topic_id=destination)
        assert new.enabled and not env.cron.jobs(OLD)[0].enabled
        with pytest.raises(CronConflict):
            env.runtime.service.schedules.maker.resume(OLD, job_id)
        assert not env.cron.jobs(OLD)[0].enabled
        env.clock.advance(10)
        env.cron.finish(OLD, job_id, "마지막 답", key=run)
        transfer(env).recover()
        assert env.cron.jobs(OLD)
        schedules = env.runtime.service.schedules
        await schedules.results.tick()
        transfer(env).recover()
        await schedules.results.tick()
        assert not env.cron.jobs(OLD)
        assert [m["text"] for m in await messages(env, topic)] == ["마지막 답"]
        assert not await messages(env, destination)
        assert schedules.book.get(NEW, new.id).topic_id == destination


@async_test
async def test_copy_not_resumed_if_target_membership_lost(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        job_id = source(env, topic)
        env.cron.fail("set_note", HermesUnavailable("연결 끊김"), after=True)
        with pytest.raises(HermesUnavailable):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        env.runtime.store.run("DELETE FROM project_members WHERE project_id = ? AND profile = ?", (project, NEW))
        transfer(env).recover()
        assert env.cron.jobs(OLD)[0].enabled
        assert not env.cron.jobs(NEW)
        assert not env.runtime.service.schedules.book.transfers()


@async_test
async def test_authority_lost_during_copy_cancels_before_pause(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        set_note = env.cron.set_note

        def lose_scope(*args):
            set_note(*args)
            env.runtime.service.head.scope.set_managed(NEW, False)

        monkeypatch.setattr(env.cron, "set_note", lose_scope)
        with pytest.raises(Refused):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        assert env.cron.jobs(OLD)[0].enabled and not env.cron.jobs(NEW)
        assert not env.runtime.service.schedules.book.transfers()


@async_test
async def test_no_activation_after_scope_loss_while_pausing(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        pause = env.cron.pause

        def lose_scope(*args):
            pause(*args)
            env.runtime.service.head.scope.set_managed(NEW, False)

        monkeypatch.setattr(env.cron, "pause", lose_scope)
        with pytest.raises(Refused):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        transfer(env).recover()
        assert not env.cron.jobs(OLD)[0].enabled and not env.cron.jobs(NEW)[0].enabled
        env.cron.remove(OLD, job_id)
        transfer(env).recover()
        assert not env.cron.jobs(NEW) and not env.runtime.service.schedules.book.transfers()


@async_test
async def test_interrupted_pause_rechecks_settings_before_switch(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        env.cron.fail("pause", Cut())
        with pytest.raises(Cut):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        env.cron.edit(OLD, job_id, {"prompt": "수정한 내용"})
        transfer(env).recover()
        assert not env.cron.jobs(NEW) and env.cron.jobs(OLD)[0].enabled
        assert env.cron.stored[OLD, job_id].draft.prompt == "수정한 내용"
        assert not env.runtime.service.schedules.book.transfers()


@pytest.mark.parametrize("action", ["resume", "remove"])
@async_test
async def test_source_changed_while_paused_before_activation(hermes_home, action):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = source(env, topic)
        env.cron.fail("resume", Cut())
        with pytest.raises(Cut):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        getattr(env.cron, action)(OLD, job_id)
        env.cron.calls.clear()
        transfer(env).recover()
        assert "resume" not in env.cron.names()
        if action == "remove":
            assert not env.cron.stored
        else:
            assert env.cron.jobs(OLD)[0].enabled
            assert not any(job.enabled for job in env.cron.jobs(NEW))


@pytest.mark.parametrize("paused", [False, True])
@async_test
async def test_finance_transfer_preserves_due_and_keeps_text_out_of_hermes(hermes_home, paused, monkeypatch):
    async with make_env(hermes_home) as env:
        project = await assign(env, OLD)
        topic = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "금융"}), 201))["id"]
        draft = CronDraft("금융 예약", "", "every 3h", "Asia/Seoul", signal="finance", catch_up=True)
        job_id = env.cron.create(OLD, draft, "")
        env.cron.resume(OLD, job_id)
        book = env.runtime.service.schedules.book
        due = env.cron.jobs(OLD)[0].next_run_at
        saved = dict(signal_name="생활비", signal_prompt="교통비 합계", schedule=draft.schedule,
                     timezone=draft.timezone, first=due, approved_topic_id=topic, request_id="signal-old")
        row = book.begin("msg:old", profile=OLD, owner="head", name=draft.name, draft=saved, topic_id=topic,
                         signal="finance", due=due)
        book.created(row.key, job_id)
        book.ready(row.key)
        if paused:
            env.runtime.service.schedules.maker.timing.pause(OLD, job_id)
        with pytest.raises(Refused):
            transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        await assign(env, NEW)
        with monkeypatch.context() as patch:
            create = env.cron.create

            def changed_signal(*args):
                made = create(*args)
                entry = env.cron.stored[NEW, made]
                entry.job = replace(entry.job, no_agent=False)
                return made

            patch.setattr(env.cron, "create", changed_signal)
            with pytest.raises(CronConflict):
                transfer(env).change(OLD, job_id, NEW, topic_id=topic)
            assert env.cron.jobs(OLD)[0].enabled != paused
            assert not env.cron.jobs(NEW)
        for changes, undo in ((dict(due=None), dict(due=due)),
                              (dict(draft=dict(saved, restored_at=due)), dict(draft=saved))):
            book.update(row.key, **changes)
            with pytest.raises(CronConflict):
                transfer(env).change(OLD, job_id, NEW, topic_id=topic)
            book.update(row.key, **undo)
        new = transfer(env).change(OLD, job_id, NEW, topic_id=topic)
        [active] = book.signals()
        assert bool(active.draft.get("paused")) == paused and new.enabled != paused
        assert active.due == due and active.draft["signal_prompt"] == "교통비 합계"
        assert active.draft["signal_name"] == "생활비" and active.draft["approved_topic_id"] == topic
        assert env.cron.stored[NEW, new.id].draft == draft
        assert not env.cron.jobs(OLD)
