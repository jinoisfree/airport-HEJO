"""헤드의 예약 관리. 원본 조회, 옛 키의 중복과 금융 예약의 경계를 검사한다."""

import hashlib
import json

import pytest

from finance_agent_util import assign
from harness import async_test, make_env, messages, new_topic
from hejo_app.head.types import Refused
from hejo_app.head_schedule import HeadSchedule, NO_HEAD_TOOL
from hejo_app.hermes_cron import CronDraft
from hejo_app.runner import HermesUnsupported
from test_artifact_integration import make as make_artifact


def request(topic, **changes):
    return dict(origin_key="msg_one", profile="mira", topic_id=topic, name="아침", prompt="정리", when="every 3h") | changes


@async_test
async def test_single_job_reads_current_text_and_never_overwrites_with_a_cut_copy(hermes_home):
    async with make_env(hermes_home) as env:
        env.cron.verified = True
        desk = HeadSchedule(env.runtime.service)
        _, topic = await new_topic(env)
        job = desk.add(**request(topic))["job_id"]
        for text, reads in (("가" * 97 + "...", 0), ("가" * 101, 1)):
            env.cron.edit("mira", job, {"prompt": text})
            env.cron.calls.clear()
            assert "prompt" not in desk.jobs(["mira"], here=topic)[0]
            assert desk.job("mira", job, here=topic)["prompt"] == text
            assert env.cron.names().count("detail") == reads
        env.cron.fail("detail", HermesUnsupported("검사용 비밀"))
        with pytest.raises(Refused) as error:
            desk.job("mira", job, here=topic)
        assert "검사용 비밀" not in str(error.value) and "schedule_change" in str(error.value)
        with pytest.raises(Refused) as error:  # 잘린 미리보기로 고친 글
            desk.change("mira", job, here=topic, prompt="가" * 100 + "... 그리고 날씨도")
        assert "잘린" in str(error.value) and env.cron.stored["mira", job].draft.prompt == "가" * 101


@async_test
async def test_the_shipped_version_still_turns_on_and_rewrites_what_it_cannot_read(hermes_home):
    """전문 조회를 확인하지 않은 판(지금 배포본)에서도 0.8.19에서 되던 켜기와 할 일 고치기는 된다."""
    async with make_env(hermes_home) as env:
        assert env.cron.verified is False
        desk = HeadSchedule(env.runtime.service)
        _, topic = await new_topic(env)
        other = env.cron.create("mira", CronDraft("다른 곳에서 만든 예약", "일", "every 1h"), "")
        env.cron.resume("mira", other)
        repeat = desk.add(**request(topic, prompt="가" * 200))["job_id"]
        once = desk.add(**request(topic, name="한 번", when="2026-01-05T09:00"))["job_id"]
        for job in (repeat, once):
            assert desk.pause("mira", job, here=topic)["state"] == "paused"
        env.clock.advance(2 * 86400)
        for job in (repeat, once):
            assert desk.resume("mira", job, here=topic)["state"] == "scheduled"
        desk.change("mira", repeat, here=topic, prompt="새 할 일")
        assert env.cron.stored["mira", repeat].draft.prompt == "새 할 일\n\n" + NO_HEAD_TOOL
        desk.pause("mira", once, here=topic)
        env.clock.advance(5 * 86400)
        with pytest.raises(Refused) as error:
            desk.resume("mira", once, here=topic)
        assert "한 번짜리" in str(error.value)
        with pytest.raises(Refused) as error:
            desk.change("mira", repeat, here=topic, to_profile="atlas")
        assert "옮기지 않았습니다" in str(error.value)
        with pytest.raises(Refused) as error:
            desk.change("mira", other, here=topic, start="2026-01-20")
        assert "시작일" in str(error.value) and env.cron.stored["mira", other].job.enabled


@async_test
async def test_legacy_key_only_matches_the_same_destination_and_start(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        desk = HeadSchedule(service)
        _, first = await new_topic(env)
        _, second = await new_topic(env)
        same = json.dumps(["mira", "every 3h", "정리"], ensure_ascii=False)
        old = "msg:msg_one:" + hashlib.sha256(same.encode()).hexdigest()[:16]
        made = service.schedules.make(old, profile="mira", draft=CronDraft("옛 이름", "정리", "every 3h"),
                                      topic_id=first, owner="head")
        repeated = desk.add(**request(first))
        assert repeated["created"] is False and repeated["job_id"] == made.job_id
        other = desk.add(**request(second))
        later = desk.add(**request(first, start="2026-01-03"))
        assert len({made.job_id, other["job_id"], later["job_id"]}) == 3
        assert other["topic_id"] == second and other["start"] is None
        assert later["start"] == "2026-01-02T15:00:00Z"
        again = desk.add(**request(first, start="2026-01-02T15:00:00Z"))
        assert again["created"] is False and again["job_id"] == later["job_id"]


@async_test
async def test_change_validates_all_targets_before_edit_and_relinks_only_future_results(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        desk = HeadSchedule(service)
        _, first = await new_topic(env)
        _, second = await new_topic(env)
        _, forbidden = await new_topic(env, members=("atlas",))
        job = desk.add(**request(first))["job_id"]
        env.cron.calls.clear()
        for invalid in ({"topic_id": forbidden}, {"start": "2025-12-31"}, {"when": "2026-01-03T09:00", "start": "2026-01-02"}):
            with pytest.raises(Refused):
                desk.change("mira", job, here=first, name="변경 불가", **invalid)
        assert "edit" not in env.cron.names()
        env.clock.advance(30)
        changed = desk.change("mira", job, here=first, topic_id=second)
        assert changed["topic_id"] == second and changed["name"] == "아침"
        assert "edit" not in env.cron.names() and "prompt" not in changed
        assert service.schedules.book.get("mira", job).since == "2026-01-01T00:00:30Z"
        assert desk.job("mira", job, here=first)["prompt"] == "정리\n\n" + NO_HEAD_TOOL


@async_test
async def test_finance_text_stays_in_hejo_and_remains_visible_to_the_head(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        desk = HeadSchedule(service)
        _, here = await new_topic(env)
        space = await assign(env, "mira")
        topic = (await env.ok(await env.post(f"/projects/{space}/topics", {"title": "금융"}), 201))["id"]
        ordinary = desk.add(**request(here))
        private = desk.add(**request(topic, finance=True, here=here))
        job = private["job_id"]
        assert job != ordinary["job_id"] and private["name"] == "아침"
        sent = env.cron.stored["mira", job].draft
        assert sent.name == "금융 예약" and sent.prompt == "" and sent.workdir is None
        assert desk.is_finance("mira", job) and desk.finance_topic("mira", job) == topic
        for invalid in ({"finance": False}, {"finance": True, "topic_id": here}):
            with pytest.raises(Refused):
                desk.change("mira", job, here=here, name="금지", **invalid)
        with pytest.raises(Refused):
            desk.change("mira", ordinary["job_id"], here=here, name="금지", finance=True)
        env.cron.calls.clear()
        version = desk.finance_version("mira", job)
        changed = desk.change("mira", job, here=here, finance=True, name="정산", prompt="지난달 내역")
        assert env.cron.calls == [] and desk.finance_version("mira", job) != version
        assert "prompt" not in changed and changed["name"] == "정산"
        assert desk.job("mira", job, here=here)["prompt"] == "지난달 내역"
        assert env.cron.stored["mira", job].draft == sent
        saved = service.schedules.book.get("mira", job)
        assert saved.name == "금융 예약" and saved.link()["topic_id"] is None
        env.cron.remove("mira", job)
        service.schedules.book.patch(saved.key, missing=True)
        listed = {j["job_id"]: j for j in desk.jobs(["mira"], here=here)}
        assert listed[job]["state"] == "missing" and listed[job]["next_run_at"] is None
        assert desk.job("mira", job, here=here) == {**listed[job], "prompt": "지난달 내역"}
        with pytest.raises(Refused):
            desk.change("mira", job, here=here, finance=True, prompt="실행 금지")
        assert desk.remove("mira", job, here=here, finance=True)["status"] == "removed"
        assert service.schedules.book.get("mira", job) is None


@async_test
async def test_artifact_uses_current_title_and_cannot_be_reenabled_after_unlink(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        desk = HeadSchedule(service)
        _, topic = await new_topic(env)
        item = await make_artifact(env, topic)
        book = service.schedules.book
        book.set_artifact(service.artifacts.row(item["id"]), True)
        service.schedules.maker.step()
        row, = book.all_signals()
        job = row.job_id
        assert row.state == "ready"
        env.runtime.store.run("UPDATE artifacts SET title = ? WHERE id = ?", ("새 제목", item["id"]))
        env.cron.calls.clear()
        assert desk.job("mira", job, here=topic)["prompt"] == f"아티팩트 새로 만들기 {item['id']}: 새 제목"
        for key in ("name", "prompt", "topic_id", "to_profile"):
            with pytest.raises(Refused, match="아티팩트"):
                desk.change("mira", job, here=topic, when="every 1d", **{key: "바꾸기"})
        with pytest.raises(Refused, match="대화"):
            desk.stop("mira", job, "멈춤", here=topic)
        assert "edit" not in env.cron.names() and "cancel" not in env.cron.names()
        book.set_artifact(service.artifacts.row(item["id"]), False)
        for action in (desk.change, desk.resume, desk.run):
            with pytest.raises(Refused):
                action("mira", job, here=topic, **({"when": "every 1d"} if action == desk.change else {}))
        assert "resume" not in env.cron.names() and "edit" not in env.cron.names()


@async_test
async def test_transfer_rejects_invalid_target_before_touching_name_then_returns_new_id(hermes_home):
    async with make_env(hermes_home) as env:
        env.cron.verified = True
        service = env.runtime.service
        desk = HeadSchedule(service)
        _, topic = await new_topic(env, members=("mira",))
        _, destination = await new_topic(env, members=("atlas",))
        job = desk.add(**request(topic))["job_id"]
        env.cron.calls.clear()
        changes = dict(here=topic, to_profile="atlas", name="옮긴 예약", prompt="아침 정리")
        with pytest.raises(Refused):
            desk.change("mira", job, **changes)
        assert "edit" not in env.cron.names() and "create" not in env.cron.names()
        moved = desk.change("mira", job, topic_id=destination, **changes)
        assert moved["profile"] == "atlas" and moved["job_id"] != job and moved["topic_id"] == destination
        assert moved["name"] == "옮긴 예약" and "prompt" not in moved
        assert desk.job("atlas", moved["job_id"], here=topic)["prompt"] == "아침 정리\n\n" + NO_HEAD_TOOL
        assert not env.cron.jobs("mira")


@pytest.mark.parametrize("employee", ["mira", "atlas"])
@async_test
async def test_ambiguous_transfer_name_rejected_before_renaming_source(hermes_home, employee):
    async with make_env(hermes_home) as env:
        desk = HeadSchedule(env.runtime.service)
        _, topic = await new_topic(env)
        job = desk.add(**request(topic))["job_id"]
        env.cron.create(employee, CronDraft("같은 이름", "다른 일", "every 1h"), "")
        env.cron.calls.clear()
        with pytest.raises(Refused):
            desk.change("mira", job, name="같은 이름", when="every 2d", to_profile="atlas")
        assert "edit" not in env.cron.names() and "create" not in env.cron.names()
        assert env.cron.stored["mira", job].draft.name == "아침"


@async_test
async def test_start_is_retained_unless_cleared_and_not_accepted_on_once(hermes_home):
    async with make_env(hermes_home) as env:
        desk = HeadSchedule(env.runtime.service)
        _, topic = await new_topic(env)
        data = request(topic, start="2026-01-03")
        first = desk.add(**data)
        job = first["job_id"]
        with pytest.raises(Refused):
            desk.add(**{**data, "start": "20260103"})
        assert desk.job("mira", job)["next_run_at"] == first["start"]
        assert desk.change("mira", job, when="every 4h")["start"] == first["start"]
        assert desk.change("mira", job, start=None)["start"] is None
        stamp = "2026-01-05T09:00"
        with pytest.raises(Refused):
            desk.change("mira", job, when=stamp, start=None)
        once = desk.add(**request(topic, when=stamp))["job_id"]
        with pytest.raises(Refused):
            desk.change("mira", once, start=None)


@async_test
async def test_undelivered_finance_notice_stays_at_the_original_destination(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        desk = HeadSchedule(service)
        space = await assign(env, "mira")
        source, target = [(await env.ok(await env.post(f"/projects/{space}/topics", {"title": title}), 201))["id"]
                          for title in ("거래", "월 정산")]
        args = request(source, finance=True, here=source)
        made = desk.add(**args)
        job = made["job_id"]
        assert desk.add(**args) == {**made, "created": False}
        book = service.schedules.book
        row = book.get("mira", job)
        book.patch(row.key, tell="놓침 안내")
        env.cron.calls.clear()
        for changes in ({}, {"when": "every 4h"}):
            with pytest.raises(Refused):
                desk.change("mira", job, here=source, topic_id=target, finance=True, name="다른 이름", **changes)
        assert "edit" not in env.cron.names() and desk.finance_topic("mira", job) == source
        assert desk.job("mira", job)["name"] == args["name"]
        book.told(row.key)
        env.clock.advance(30)
        moved = desk.change("mira", job, here=source, topic_id=target, finance=True)
        assert moved["topic_id"] == target == desk.finance_topic("mira", job)
        assert book.get("mira", job).since == env.runtime.store.now_ts()
        with pytest.raises(Refused):
            desk.add(**args)


@async_test
async def test_finance_pause_edit_resume_and_immediate_run_do_not_execute_a_hermes_prompt(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        desk = HeadSchedule(service)
        space = await assign(env, "mira")
        topic = (await env.ok(await env.post(f"/projects/{space}/topics", {"title": "정산"}), 201))["id"]
        job = desk.add(**request(topic, finance=True))["job_id"]
        for action in (desk.pause, desk.resume, desk.run, desk.remove):
            with pytest.raises(Refused):
                action("mira", job)
        assert desk.pause("mira", job, finance=True)["state"] == "paused"
        edited = desk.change("mira", job, finance=True, when="every 1d", prompt="하루 결산")
        assert edited["state"] == "paused" and edited["when"] == "every 1d"
        assert env.cron.stored["mira", job].draft.prompt == ""
        with pytest.raises(Refused):
            desk.run("mira", job, finance=True)
        env.clock.advance(2 * 86400)
        next_time = desk.resume("mira", job, finance=True)["next_run_at"]
        assert next_time == "2026-01-04T00:00:00Z"
        assert not await messages(env, topic)
        env.cron.calls.clear()
        assert desk.run("mira", job, finance=True)["started"]
        assert "run" not in env.cron.names()
        assert service.schedules.book.get("mira", job).due == next_time
        assert sum("하루 결산" in msg["text"] for msg in await messages(env, topic)) == 1
        assert desk.remove("mira", job, finance=True)["status"] == "removed"


@async_test
async def test_start_only_edit_preserves_original_timezone(hermes_home, monkeypatch):
    from .test_signals import _daily_cron

    _daily_cron(monkeypatch, 9)
    async with make_env(hermes_home) as env:
        env.cron.verified = True
        desk = HeadSchedule(env.runtime.service)
        job = env.cron.create("mira", CronDraft("해외", "안내", "0 9 * * *", timezone="UTC"), "")
        env.cron.resume("mira", job)
        env.cron.calls.clear()
        changed = desk.change("mira", job, start="2026-01-03")
        assert changed["start"] == "2026-01-02T15:00:00Z"  # 입력 날짜는 서울 자정이다.
        assert changed["next_run_at"] == "2026-01-03T09:00:00Z"
        assert "edit" not in env.cron.names() and env.cron.stored["mira", job].draft.timezone == "UTC"


@async_test
async def test_pause_and_delivery_cannot_start_simultaneously(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        desk = HeadSchedule(env.runtime.service)
        space = await assign(env, "mira")
        topic = (await env.ok(await env.post(f"/projects/{space}/topics", {"title": "정산"}), 201))["id"]
        job = desk.add(**request(topic, finance=True))["job_id"]
        original = env.cron.pause

        def while_pausing(profile, job_id):
            with pytest.raises(Refused):
                desk.run(profile, job_id, finance=True)
            original(profile, job_id)

        monkeypatch.setattr(env.cron, "pause", while_pausing)
        assert desk.pause("mira", job, finance=True)["state"] == "paused"
        assert not await messages(env, topic)
