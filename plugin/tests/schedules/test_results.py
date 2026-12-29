"""예약 결과를 대화에 넣기(계약 6절 **예약**의 결과 넣기, 9.3절의 예외). 기대값은 계약과 Hermes 소스의 판정 규칙에서 정한다."""

from __future__ import annotations

import asyncio
import json
import logging
import threading
from dataclasses import replace

import pytest

from fake_cron import FakeCron
from harness import TestClock, async_test, make_env, messages, new_topic, send
from hejo_app import head_space
from hejo_app.constants import PAGE_MAX_BYTES
from hejo_app.hermes_cron import CronDraft
from hejo_app.push import rules
from hejo_app.runner import HermesError, HermesUnavailable
from hejo_app.schedules.maker import Notice
from hejo_app.schedules.results import silent

NEWS = CronDraft("아침 정리", "어제 소식을 정리해 줘", "0 9 * * *", timezone="Asia/Seoul")


class Desk:
    """예약을 만들어 대화에 잇고 점검을 부르는 도우미."""

    def __init__(self, env):
        self.env, self.cron, self.clock = env, env.cron, env.clock
        self.store, self.schedules = env.runtime.store, env.runtime.service.schedules
        self.book = self.schedules.book

    def job(self, topic, profile="mira", name="아침 정리"):
        job_id = self.cron.create(profile, NEWS, "HEJO x")
        self.book.put(profile, job_id, {"name": name, "topic_id": topic})
        self.clock.advance(60)
        return job_id

    def finish(self, job_id, text="소식 세 가지", profile="mira", **kwargs):
        key = self.cron.finish(profile, job_id, text, **kwargs)
        self.clock.advance(60)
        return key

    async def tick(self):
        await self.schedules.tick()

    def rows(self):
        return [(r["run_key"], r["message_id"] is not None, bool(r["ok"]))
                for r in self.store.all("SELECT * FROM schedule_results ORDER BY rowid")]

    async def texts(self, topic):
        return [m["text"] for m in await messages(self.env, topic)]


# -- 한 번만 넣기 ---------------------------------------------------------------------------------------------------
@async_test
async def test_a_finished_run_becomes_the_employees_message_once(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        project, topic = await new_topic(env)
        job = desk.job(topic)
        run = desk.cron.start("mira", job)
        await desk.tick()
        assert await messages(env, topic) == [] and desk.rows() == []  # 아직 도는 중이다
        desk.clock.advance(70)
        desk.finish(job, "  소식 세 가지\n", key=run)
        before = env.runtime.bus.replay_after(0)[-1].seq
        await desk.tick()
        events = env.runtime.bus.replay_after(before)
        assert [e.type for e in events] == ["message.created", "topic.updated"]
        created, updated = (e.data for e in events)
        [message] = await messages(env, topic)
        assert created == {"topic_id": topic, "message": message, "deliveries": []}
        assert message["schedule"] == {"profile": "mira", "job_id": job, "name": "아침 정리", "ok": True}
        assert (message["text"], message["author_kind"], message["author_profile"], message["delivery_id"], message["state"]) == (
            "소식 세 가지", "agent", "mira", None, "completed")
        assert message["created_at"] == message["completed_at"] == "2026-01-01T00:02:10Z"  # 실행이 끝난 시각
        assert (updated["reason"], updated["takeoff"]) == ("responder", False)
        assert updated["topic"]["default_recipient"] == {"profile": "mira", "reason": "last_responder"}
        assert updated["topic"]["last_message_at"] == message["created_at"]
        assert project == updated["topic"]["project_id"]

        await desk.tick()
        assert env.runtime.bus.replay_after(events[-1].seq) == [] and len(await messages(env, topic)) == 1


@async_test
async def test_a_restart_or_a_deleted_message_does_not_bring_it_back(hermes_home):
    clock = TestClock()
    cron = FakeCron(clock)
    async with make_env(hermes_home, clock=clock, cron=cron) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.job(topic)
        desk.finish(job, "첫 결과")
        await desk.tick()
    async with make_env(hermes_home, clock=clock, cron=cron) as env:
        desk = Desk(env)
        await desk.tick()
        assert await desk.texts(topic) == ["첫 결과"]
        desk.store.run("DELETE FROM messages")
        await desk.tick()
        assert await desk.texts(topic) == [] and len(desk.rows()) == 1
        desk.finish(job, "둘째 결과")
        await desk.tick()
        assert await desk.texts(topic) == ["둘째 결과"]


@async_test
async def test_two_checks_at_once_insert_one_message(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        desk.finish(desk.job(topic))
        await asyncio.gather(desk.tick(), desk.tick())
        assert await desk.texts(topic) == ["소식 세 가지"]


@async_test
async def test_a_failed_write_leaves_nothing_and_is_tried_again(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        desk.finish(desk.job(topic), "비밀 결과")
        desk.store.run("CREATE TRIGGER broken BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT, 'x'); END")
        seq = env.runtime.bus.replay_after(0)[-1].seq
        await desk.tick()
        assert desk.rows() == [] and env.runtime.bus.replay_after(seq) == []
        desk.store.run("DROP TRIGGER broken")
        await desk.tick()
        assert await desk.texts(topic) == ["비밀 결과"]
        assert "IntegrityError" in caplog.text and "비밀" not in caplog.text


@async_test
async def test_oldest_failed_result_survives_a_full_page_of_later_runs_and_restart(hermes_home, caplog):
    clock = TestClock()
    cron = FakeCron(clock)
    async with make_env(hermes_home, clock=clock, cron=cron) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job, other = desk.job(topic), desk.job(topic, name="다른 예약")
        keys = [desk.finish(job, f"결과 {n}") for n in range(21)]
        desk.finish(other, "다른 결과")
        desk.store.run("CREATE TRIGGER broken BEFORE INSERT ON messages WHEN NEW.text = '결과 0' "
                       "BEGIN SELECT RAISE(ABORT, 'x'); END")
        await desk.tick()
        assert "IntegrityError" in caplog.text
        assert await desk.texts(topic) == ["다른 결과"]
        desk.store.run("DROP TRIGGER broken")
    async with make_env(hermes_home, clock=clock, cron=cron) as env:
        desk = Desk(env)
        await desk.tick()
        await desk.tick()
        assert sorted(key for key, _, _ in desk.rows() if key in keys) == sorted(keys)
        assert await desk.texts(topic) == ["다른 결과", *[f"결과 {n}" for n in range(21)]]


@async_test
async def test_an_unfinished_run_is_checked_again_behind_twenty_newer_results(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.job(topic)
        key = desk.cron.start("mira", job)
        for _ in range(20):
            desk.finish(job, "[SILENT]")
        await desk.tick()
        assert len(desk.rows()) == 20
        desk.finish(job, "늦게 끝난 결과", key=key)
        await desk.tick()
        assert await desk.texts(topic) == ["늦게 끝난 결과"]


@async_test
async def test_cancel_keeps_a_gap_behind_twenty_recorded_results(hermes_home):
    """옛 판에서 앞 한 건만 빠진 채 뒤의 20건이 이미 저장됐다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.job(topic)
        missing = desk.finish(job, "빠진 결과")
        for _ in range(20):
            key = desk.finish(job, "[SILENT]")
            desk.book.record(profile="mira", run_key=key, job_id=job, topic_id=topic, message_id=None, name="아침 정리", ok=True)
        desk.schedules.cancel(desk.book.get("mira", job))
        assert desk.book.get("mira", job) is not None
        await desk.tick()
        desk.clock.advance(600)  # 목록에서 두 번 연속 사라져야 연결을 정리한다
        await desk.tick()
        assert await desk.texts(topic) == ["빠진 결과"]
        assert desk.book.seen_run("mira", missing) and desk.book.get("mira", job) is None


@async_test
async def test_results_come_in_the_order_they_finished_even_after_a_long_break(hermes_home):
    """웹앱이 꺼져 있던 동안 한 번에 읽는 수보다 많이 끝났어도 빠뜨리지 않는다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        many, other = desk.job(topic), desk.job(topic, name="다른 예약")
        expected = []
        for n in range(45):
            desk.finish(many, f"결과 {n}")
            expected.append(f"결과 {n}")
            if n == 20:
                desk.finish(other, "사이에 끝난 결과")
                expected.append("사이에 끝난 결과")
        await desk.tick()
        assert await desk.texts(topic) == expected
        desk.cron.calls.clear()
        await desk.tick()
        assert desk.cron.names() == ["runs", "runs"]  # 예약마다 한 번


# -- 넣지 않는 실행 --------------------------------------------------------------------------------------------------
@async_test
async def test_runs_that_started_before_the_link_are_left_out(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        project, first = await new_topic(env)
        second = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "둘째"}), 201))["id"]
        job = desk.cron.create("mira", NEWS, "HEJO x")
        desk.finish(job, "연결 전")
        running = desk.cron.start("mira", job)
        desk.clock.advance(1)
        desk.book.put("mira", job, {"name": "아침 정리", "topic_id": first})
        desk.finish(job, "연결 전에 시작", key=running)
        await desk.tick()
        assert await desk.texts(first) == [] and desk.rows() == []
        desk.finish(job, "첫 대화로")
        await desk.tick()
        late = desk.cron.start("mira", job)
        desk.clock.advance(1)
        desk.book.put("mira", job, {"topic_id": second})
        desk.finish(job, "옮기기 전에 시작", key=late)
        desk.finish(job, "둘째 대화로")
        await desk.tick()
        assert await desk.texts(first) == ["첫 대화로"] and await desk.texts(second) == ["둘째 대화로"]
        desk.book.put("mira", job, {"topic_id": None})
        desk.finish(job, "연결 끊은 뒤")
        await desk.tick()
        assert desk.store.scalar("SELECT COUNT(*) FROM messages") == 2


@async_test
async def test_a_run_started_in_the_same_second_as_the_link_is_kept(hermes_home):
    """시각은 초 단위라 앞뒤를 가릴 수 없다. 연결하고 바로 실행한 결과를 잃지 않는 쪽으로 정한다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.cron.create("mira", NEWS, "HEJO x")
        desk.book.put("mira", job, {"name": "아침 정리", "topic_id": topic})
        desk.finish(job, "바로 실행한 결과")
        await desk.tick()
        assert await desk.texts(topic) == ["바로 실행한 결과"]


@pytest.mark.parametrize("change", ["move", "unlink", "archive", "delete", "drop"])
@async_test
async def test_a_link_that_changes_while_reading_is_checked_again(hermes_home, change):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        project, topic = await new_topic(env)
        other = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "둘째"}), 201))["id"]
        job = desk.job(topic)
        desk.finish(job)
        read, loop, main = desk.cron.runs, asyncio.get_running_loop(), threading.get_ident()

        def change_now():
            if change in ("move", "unlink"):
                desk.book.put("mira", job, {"topic_id": other if change == "move" else None})
            elif change == "drop":
                desk.book.drop(f"job:mira:{job}")
            elif change == "archive":
                desk.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (topic,))
            else:
                desk.store.run("DELETE FROM topics WHERE id = ?", (topic,))

        async def on_loop():
            change_now()

        def runs(*args):
            assert threading.get_ident() != main  # 막히는 읽기는 웹 루프에서 하지 않는다
            found = read(*args)
            asyncio.run_coroutine_threadsafe(on_loop(), loop).result(5)
            return found

        desk.cron.runs = runs
        await desk.tick()
        assert desk.store.scalar("SELECT COUNT(*) FROM messages") == 0
        assert len(desk.rows()) == (1 if change == "archive" else 0)


@async_test
async def test_an_archived_topic_never_gets_the_result(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.job(topic)
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        key = desk.finish(job, "보관한 동안")
        await desk.tick()
        assert desk.rows() == [(key, False, True)]
        await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        await desk.tick()
        assert await desk.texts(topic) == []
        desk.finish(job, "보관을 푼 뒤")
        await desk.tick()
        assert await desk.texts(topic) == ["보관을 푼 뒤"]


@async_test
async def test_a_deleted_topic_leaves_the_schedule_without_a_destination(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        project, topic = await new_topic(env)
        job = desk.job(topic)
        desk.finish(job, "지우기 전")
        await desk.tick()
        await env.ok(await env.delete(f"/topics/{topic}"))
        desk.finish(job, "지운 뒤")
        await desk.tick()
        assert desk.book.get("mira", job).link()["destination"] == "lost" and desk.rows() == []
        again = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "새 대화"}), 201))["id"]
        desk.book.put("mira", job, {"topic_id": again})
        await desk.tick()
        assert await desk.texts(again) == []


@async_test
async def test_a_removed_member_and_a_customer_topic_get_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        project, topic = await new_topic(env)
        _, customer = await new_topic(env, name="고객")
        left, shop = desk.job(topic), desk.job(customer)
        await env.ok(await env.delete(f"/projects/{project}/members/mira"))
        desk.store.run("UPDATE topics SET origin = ? WHERE id = ?",
                       (json.dumps({"kind": "customer", "source": "x", "hermes_session_id": "s"}), customer))
        keys = [desk.finish(left), desk.finish(shop)]
        await desk.tick()
        assert desk.store.scalar("SELECT COUNT(*) FROM messages") == 0
        assert desk.rows() == [(key, False, True) for key in keys]


# -- 끝난 까닭 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("reason, text, shown, ok", [
    ("cron_complete", "[SILENT]", None, True),
    ("cron_complete", "[SILENT] 새 소식 없음", None, True),
    ("cron_complete", "[CRON_FAILURE]\n받은편지함을 열지 못했어요\n[SILENT]", "예약한 일을 마치지 못했어요.\n\n받은편지함을 열지 못했어요\n[SILENT]", False),
    ("cron_complete", "[CRON_FAILURE]", "예약한 일을 마치지 못했어요.", False),
    ("cron_complete", "[CRON_FAILURE] 같은 줄에 이어 쓴 글", "[CRON_FAILURE] 같은 줄에 이어 쓴 글", True),
    ("cron_complete", "앞 문장\n[CRON_FAILURE]", "앞 문장\n[CRON_FAILURE]", True),
    ("cron_complete", " \n ", "예약한 일을 마치지 못했어요. 남긴 답이 없어요.", False),
    ("cron_incomplete_no_output", "쓰다 만 글", "예약한 일을 마치지 못했어요. 남긴 답이 없어요.", False),
    ("cron_suppressed", "", None, True),
    ("something_new", "비밀 내용", None, False),
    (None, "비밀 내용", None, False),
])
@async_test
async def test_the_end_reason_decides_what_is_shown(hermes_home, caplog, reason, text, shown, ok):
    caplog.set_level(logging.INFO, logger="hejo_app")
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.job(topic)
        key = desk.finish(job, text, end_reason=reason)
        await desk.tick()
        await desk.tick()
        found = await messages(env, topic)
        assert [(m["text"], m["schedule"]["ok"]) for m in found] == ([] if shown is None else [(shown, ok)])
        assert desk.rows() == [(key, shown is not None, ok)]
        assert "비밀" not in caplog.text
        if shown is None:  # 까닭은 한 번만 남긴다
            assert caplog.text.count(key) == 1 and (reason in (None, "cron_complete", "cron_suppressed") or reason in caplog.text)


@pytest.mark.parametrize("reason", ["cron_complete", "cron_incomplete_no_output"])
@async_test
async def test_a_run_the_user_stopped_says_nothing_and_waits_for_the_ledger(hermes_home, reason):
    """중지한 실행도 실패한 실행도 답 없이 끝난다. 장부가 끝나기 전에 읽으면 둘을 가를 수 없어 기다린다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        stopped, failed = desk.job(topic), desk.job(topic)
        keys = desk.finish(stopped, "", end_reason=reason), desk.finish(failed, "", end_reason=reason)
        desk.cron.statuses = dict.fromkeys(keys, "running")
        await desk.tick()
        assert desk.rows() == [] and await desk.texts(topic) == []
        desk.cron.statuses = dict(zip(keys, ("cancelled", "failed")))
        await desk.tick()
        assert await desk.texts(topic) == ["예약한 일을 마치지 못했어요. 남긴 답이 없어요."]
        assert sorted(desk.rows()) == sorted([(keys[0], False, False), (keys[1], True, False)])
        desk.cron.calls.clear()
        await desk.tick()
        assert "run_status" not in desk.cron.names(), "처리한 실행은 다시 묻지 않는다"


@async_test
async def test_a_run_that_continues_after_compression_is_not_closed(hermes_home):
    """Hermes는 긴 실행의 첫 세션을 `compression`으로 닫고 다음 세션에서 이어 간다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job = desk.job(topic)
        key = desk.finish(job, "중간 글", end_reason="compression")
        await desk.tick()
        assert desk.rows() == []
        runs = desk.cron.stored["mira", job].runs
        runs[0] = replace(runs[0], end_reason="cron_complete", text="마지막 답")
        await desk.tick()
        assert await desk.texts(topic) == ["마지막 답"] and desk.rows() == [(key, True, True)]


@pytest.mark.parametrize("text", [
    "[SILENT]", "silent", " NO_REPLY\n", "No Reply", "*NO_REPLY*", ".NO_REPLY", "[ SILENT ]", "[\u200bSILENT]", "`[SILENT]`",
    "```\n[SILENT]\n```", "`[SILENT]` 새 소식 없음", "[SILENT] No changes detected", "살펴봤어요\n\nNO_REPLY", "SILENT\n바뀐 것이 없어요",
    "【静默】", "静默。", "[审核]", "[", "[SIL", "[SLENT]", "[SLIENT]", "[SILENTT]",
])
def test_the_same_answers_are_silent_as_in_hermes(text):
    assert silent(text)


@pytest.mark.parametrize("text", [
    "", " ", "\u200b", "Silent retry succeeded", "답에 [SILENT]를 적었어요", "첫 줄\nNO_REPLY\n끝 줄", "[URGENT]", "[SILVER]",
    "[SLENT] 이어지는 말", "```\n[SILENT]\n바뀐 점\n```", "SILENT" + "!" * 60, "사일런트",
])
def test_the_same_answers_are_delivered_as_in_hermes(text):
    assert not silent(text)


# -- 실패를 가두기 ---------------------------------------------------------------------------------------------------
@async_test
async def test_one_unreadable_schedule_does_not_stop_the_others(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        broken, gone, fine = desk.job(topic), desk.job(topic), desk.job(topic, profile="atlas", name="둘째")
        desk.finish(broken, "늦게 읽힌 결과")
        read = desk.cron.runs

        def runs(profile, job_id, limit=20):
            if job_id == gone:
                raise HermesError("비밀 사유")
            return read(profile, job_id, limit)

        desk.cron.runs = runs
        desk.finish(fine, "다른 직원의 결과", profile="atlas")
        desk.cron.fail("runs", HermesUnavailable("비밀 사유"), times=1)
        await desk.tick()
        assert await desk.texts(topic) == ["다른 직원의 결과"]
        await desk.tick()
        await desk.tick()
        assert await desk.texts(topic) == ["다른 직원의 결과", "늦게 읽힌 결과"]
        assert caplog.text.count(f"예약 {broken}") == caplog.text.count(f"예약 {gone}") == 1  # 같은 사유를 되풀이하지 않는다
        assert "비밀" not in caplog.text


@async_test
async def test_a_very_long_answer_is_kept_whole(hermes_home):
    """직원 답에는 길이 한도가 없다(`SEND_TEXT_MAX_CHARS`는 사용자 글의 한도). 한 쪽의 상한을 넘는 글은 혼자 한 쪽이 된다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        long = "가" * PAGE_MAX_BYTES
        job = desk.job(topic)
        desk.finish(job, "짧은 결과")
        desk.finish(job, long)
        await desk.tick()
        page = await env.ok(await env.get(f"/topics/{topic}/messages"))
        assert [m["text"] for m in page["items"]] == [long] and page["page"]["before"]
        page = await env.ok(await env.get(f"/topics/{topic}/messages", before=page["page"]["before"]))
        assert [m["text"] for m in page["items"]] == ["짧은 결과"]


# -- 오래 읽지 못함 --------------------------------------------------------------------------------------------------
@async_test
async def test_results_unread_for_over_thirty_minutes_are_told_once(hermes_home):
    """E-01: 처음 못 읽은 시각부터 센다. 사유가 바뀌어도 이어서 세고, 다시 읽히면 값이 사라지고 새로 센다."""
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job, results = desk.job(topic), desk.schedules.results
        desk.finish(job, "밀린 결과")
        desk.cron.fail("runs", HermesUnavailable("x"))
        await desk.tick()  # 한국 09:02
        desk.clock.advance(30 * 60)
        desk.cron.fail("runs", HermesError("x"), times=3)
        await desk.tick()
        assert results.unread_since("mira", job) is None and await desk.texts(topic) == []  # 꼭 30분은 아직이다
        for seconds in (1, 86400):
            desk.clock.advance(seconds)
            await desk.tick()
            assert results.unread_since("mira", job) == "2026-01-01T00:02:00Z"
            [message] = await messages(env, topic)
        notice = "2026-01-01 09:02 (한국)부터 이 예약의 결과를 대화로 가져오지 못하고 있어요."
        assert (message["text"], message["author_profile"]) == (notice, "mira") and "schedule" not in message
        created = [e.data["message"] for e in env.runtime.bus.replay_after(0) if e.type == "message.created"]
        assert created == [message] and desk.rows() == []

        await desk.tick()
        assert results.unread_since("mira", job) is None and await desk.texts(topic) == [notice, "밀린 결과"]
        desk.cron.fail("runs", HermesError("x"))
        await desk.tick()
        assert results.unread_since("mira", job) is None and len(await desk.texts(topic)) == 2


@async_test
async def test_unread_notices_are_once_per_job_even_in_the_same_topic_and_minute(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        jobs = [desk.job(topic), desk.job(topic)]
        desk.cron.fail("runs", HermesError("x"), times=6)
        await desk.tick()
        desk.clock.advance(31 * 60)
        await desk.tick()
        await desk.tick()
        assert all(desk.schedules.results.unread_since("mira", job) for job in jobs)
        notice = "2026-01-01 09:02 (한국)부터 이 예약의 결과를 대화로 가져오지 못하고 있어요."
        assert await desk.texts(topic) == [notice, notice]
        assert desk.rows() == []


@async_test
async def test_an_unread_notice_goes_to_open_topics_and_one_failure_does_not_stop_others(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        project, closed = await new_topic(env)
        first, second = [(await env.ok(await env.post(f"/projects/{project}/topics", {"title": title}), 201))["id"] for title in ("둘째", "셋째")]
        for topic in (closed, first, second):
            desk.job(topic)
        await env.ok(await env.post(f"/topics/{closed}/archive"))
        desk.cron.fail("runs", HermesUnavailable("x"), times=9)
        await desk.tick()
        desk.clock.advance(31 * 60)
        desk.store.run(f"CREATE TRIGGER broken BEFORE INSERT ON messages WHEN NEW.topic_id = '{first}' BEGIN SELECT RAISE(ABORT, 'x'); END")
        await desk.tick()
        notice = "2026-01-01 09:03 (한국)부터 이 예약의 결과를 대화로 가져오지 못하고 있어요."
        assert [await desk.texts(topic) for topic in (closed, first, second)] == [[], [], [notice]]
        assert "IntegrityError" in caplog.text
        desk.store.run("DROP TRIGGER broken")
        await desk.tick()
        assert [await desk.texts(topic) for topic in (closed, first, second)] == [[], [notice], [notice]]


# -- 알림과 이어 말하기 ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("text, title", [("비밀 결과", "mira · 예약 결과가 왔어요"), ("[CRON_FAILURE]\n비밀 사유", "mira · 예약을 마치지 못했어요")])
@async_test
async def test_a_result_is_notified_exactly_once_without_its_content(hermes_home, text, title):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        desk.finish(desk.job(topic), text)
        await desk.tick()
        await desk.tick()
        notices = [n for e in env.runtime.bus.replay_after(0) if (n := rules.notice(e.type, e.data))]
        [message] = await messages(env, topic)
        assert [(n.id, n.title, n.topic_id) for n in notices] == [(f"schedule:{message['id']}", title, topic)]
        assert "비밀" not in notices[0].body


@async_test
async def test_a_reply_reaches_the_employee_with_the_result(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        await send(env, topic, "안녕", to=["mira"])
        await env.idle()
        desk.finish(desk.job(topic), "소식 세 가지")
        await desk.tick()
        await send(env, topic, "두 번째 소식을 더 알려 줘")  # 받는 직원을 적지 않는다
        await env.idle()
        await send(env, topic, "고마워")
        await env.idle()
        turns = env.fake.calls_of("run_turn")
        assert [t["profile"] for t in turns] == ["mira"] * 3
        assert "mira: 소식 세 가지" in turns[1]["context_block"]
        assert "소식 세 가지" not in (turns[2]["context_block"] or "")


@async_test
async def test_the_head_room_takes_other_employees_results_and_the_head_knows_them(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        env.fake.toolset_configured["hejo_head"] = True
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": "atlas", "revision": revision}))
        room = head_space.project_id(env.runtime.store)
        topic = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "보고"}), 201))["id"]
        desk.finish(desk.job(topic), "소식 세 가지")
        await desk.tick()
        [message] = await messages(env, topic)
        assert message["author_profile"] == "mira" and message["schedule"]["profile"] == "mira"
        await send(env, topic, "이걸로 메일을 써 줘")
        await env.idle()
        [turn] = env.fake.calls_of("run_turn")
        assert turn["profile"] == "atlas" and "mira: 소식 세 가지" in turn["context_block"]


@async_test
async def test_a_result_finished_just_before_the_cancel_still_arrives(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        job_id = desk.job(topic)
        desk.finish(job_id, "마지막 결과")
        desk.schedules.cancel(desk.book.get("mira", job_id))
        assert desk.cron.stored == {}
        await desk.tick()
        assert await desk.texts(topic) == ["마지막 결과"]


@async_test
async def test_a_notice_that_fails_is_said_at_the_next_check_and_does_not_stop_others(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)
        for key in ("msg:1", "msg:2"):
            desk.book.begin(key, profile="mira", owner="chat", name="아침 정리", draft={}, topic_id=topic)
            desk.book.ready(key, tell=f"안내 {key}")
        real, failures = desk.schedules.results._write, [RuntimeError("x")]

        def write(*args):
            if failures:
                raise failures.pop()
            real(*args)

        desk.schedules.results._write = write
        await desk.tick()
        assert await desk.texts(topic) == ["안내 msg:2"]
        await desk.tick()
        await desk.tick()
        assert await desk.texts(topic) == ["안내 msg:2", "안내 msg:1"]


# -- 안내 글 --------------------------------------------------------------------------------------------------------
@async_test
async def test_say_adds_a_plain_message_only_to_an_open_topic(hermes_home):
    async with make_env(hermes_home) as env:
        desk = Desk(env)
        _, topic = await new_topic(env)

        def say(to, text):
            """`key`의 예약이 대화에 알릴 말을 남긴 뒤 점검이 대화에 넣는다."""
            if desk.book.by_key("msg:1") is None:
                desk.book.begin("msg:1", profile="mira", owner="chat", name="아침 정리", draft={}, topic_id=topic)
            desk.book.ready("msg:1", tell=text)
            for _ in range(2):  # 두 번 불러도 한 번만 넣는다
                desk.schedules.results.say(Notice("msg:1", to, "mira", text))
            assert desk.book.untold() == []

        say(topic, "오늘 예약은 건너뛰었어요.")
        [message] = await messages(env, topic)
        assert message["text"] == "오늘 예약은 건너뛰었어요." and message["author_profile"] == "mira" and "schedule" not in message
        created = [e.data["message"] for e in env.runtime.bus.replay_after(0) if e.type == "message.created"]
        assert created == [message] and rules.notice("message.created", {"topic_id": topic, "message": message, "deliveries": []}) is None
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        say(topic, "보관한 대화")
        say("topic_none", "없는 대화")
        assert desk.store.scalar("SELECT COUNT(*) FROM messages") == 1
