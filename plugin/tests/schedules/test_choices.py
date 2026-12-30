"""예약 연결과 고르기 카드(계약 6절). 시험용 예약과 세션만 쓴다."""

import asyncio
from types import SimpleNamespace

import pytest

from harness import async_test, make_env, messages, new_topic
from hejo_app import choice_cards, choice_tool
from hejo_app.head.types import Refused
from hejo_app.head_schedule import HeadSchedule
from hejo_app.hermes_cron import CronDraft, _run
from hejo_app.runner import HermesUnavailable

from .test_api import JOB, PATH, add_job, refused


@async_test
async def test_choice_delivery_is_opt_in_and_survives_old_client_edits(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        listing = await env.ok(await env.get("/schedules"))
        assert listing["choice_supported"] is True
        first = await env.ok(await env.put(PATH, {"topic_id": topic}))
        assert "choice_only" not in first
        enabled = await env.ok(await env.put(PATH, {"choice_only": True}))
        assert enabled == dict(first, choice_only=True)
        changed = await env.ok(await env.put(PATH, {"name": "알림"}))
        assert changed == dict(enabled, name="알림")
        assert (await env.ok(await env.get("/schedules")))["schedules"] == [changed]
        unlinked = await env.ok(await env.put(PATH, {"topic_id": None}))
        assert unlinked == dict(changed, destination="none", topic_id=None)
        assert await env.ok(await env.put(PATH, {"topic_id": topic})) == changed
        assert await env.ok(await env.put(PATH, {"choice_only": False})) == dict(first, name="알림")
        assert env.cron.calls == []


@async_test
async def test_choice_requires_an_ordinary_topic_with_the_author(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.add_profile("atlas", "Atlas")
        for value in (1, None, "false", []):
            await refused(await env.put(PATH, {"choice_only": value}), 400, "invalid_request", "choice_only")
        await refused(await env.put(PATH, {"choice_only": True}), 400, "invalid_value", "topic_id")
        _, unavailable = await new_topic(env, members=("atlas",))
        await refused(await env.put(PATH, {"topic_id": unavailable, "choice_only": True}), 400, "invalid_value", "topic_id")
        room = (await env.ok(await env.put("/head", {"profile": "atlas", "revision": 0})))["project_id"]
        topic = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "보고"}), 201))["id"]
        await refused(await env.put(PATH, {"topic_id": topic, "choice_only": True}), 409, "conflict")
        assert env.runtime.service.schedules.book.links() == []
        await env.ok(await env.put(PATH, {"topic_id": topic}))
        await refused(await env.put(PATH, {"choice_only": True}), 409, "conflict")
        assert "choice_only" not in (await env.ok(await env.get("/schedules")))["schedules"][0]


def _offer(env, topic, run, revision=1):
    link = env.runtime.service.schedules.book.get("mira", JOB)
    args = {"action": "offer_mail", "ref": "example_12345678", "revision": revision, "number": 17,
            "alias": "연결 3", "targets": ["memo"], "ambiguous": False}
    return choice_cards.offer_run(env.runtime.store, "mira", JOB, run, topic, link.since, args)["card_id"]


@async_test
async def test_publication_and_run_are_atomic_and_moving_the_link_closes_the_card(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        _, other = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        store, schedules = env.runtime.store, env.runtime.service.schedules
        run = env.cron.start("mira", JOB)
        card_id = _offer(env, topic, run)
        await schedules.results.tick()
        assert await messages(env, topic) == []
        env.cron.finish("mira", JOB, "민감한입력", key=run)
        store.run("CREATE TRIGGER broken BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT, 'x'); END")
        seq = env.runtime.bus.replay_after(0)[-1].seq
        await schedules.results.tick()
        assert not schedules.book.seen_run("mira", run)
        assert not env.runtime.bus.replay_after(seq)
        store.run("DROP TRIGGER broken")
        await asyncio.gather(schedules.results.tick(), schedules.results.tick())
        [posted] = await messages(env, topic)
        [card] = posted["choice_cards"]
        assert (card["id"], card["state"]) == (card_id, "waiting")
        assert posted["text"] == choice_cards.CARD_TEXT
        assert posted["schedule"]["ok"] is True and posted["delivery_id"] is None
        assert "민감한입력" not in str(env.runtime.bus.replay_after(seq))
        assert "민감한입력" not in str(posted)
        assert schedules.book.seen_run("mira", run)
        await env.ok(await env.put(PATH, {"topic_id": topic, "name": "이름만 변경"}))
        assert (await messages(env, topic))[0]["choice_cards"] == [card]
        seq = env.runtime.bus.replay_after(0)[-1].seq
        assert (await env.ok(await env.put(PATH, {"topic_id": other})))["choice_only"] is True
        assert (await messages(env, topic))[0]["choice_cards"][0]["state"] == "expired"
        assert any(e.type == "topic.updated" and e.data["topic"]["id"] == topic for e in env.runtime.bus.replay_after(seq))
        await schedules.results.tick()
        assert await messages(env, other) == []


@async_test
async def test_losing_a_job_closes_waiting_choices_and_announces_just_once(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        schedules = env.runtime.service.schedules
        run = env.cron.start("mira", JOB)
        _offer(env, topic, run)
        env.cron.finish("mira", JOB, "비공개", key=run)
        await schedules.results.tick()
        seq = env.runtime.bus.replay_after(0)[-1].seq
        env.cron.remove("mira", JOB)
        await schedules.tick()
        assert (await messages(env, topic))[0]["choice_cards"][0]["state"] == "waiting"
        env.clock.advance(600)  # Hermes의 완전한 목록에서 두 번 연속 사라져야 연결을 거둔다
        await schedules.tick()
        assert schedules.book.get("mira", JOB) is None
        assert (await messages(env, topic))[0]["choice_cards"][0]["state"] == "expired"
        await schedules.tick()
        events = env.runtime.bus.replay_after(seq)
        assert [e.data["topic"]["id"] for e in events if e.type == "topic.updated"] == [topic]


@async_test
async def test_same_revision_creates_no_second_message_and_the_next_closes_the_previous_card(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        schedules = env.runtime.service.schedules
        for revision in (1, 1, 2):
            env.clock.advance(60)
            run = env.cron.start("mira", JOB)
            _offer(env, topic, run, revision)
            env.cron.finish("mira", JOB, "비공개", key=run)
            await schedules.results.tick()
            assert schedules.book.seen_run("mira", run)
            posts = await messages(env, topic)
            assert len(posts) == revision
        assert [m["choice_cards"][0]["state"] for m in posts] == ["stale", "waiting"]


@pytest.mark.parametrize("answer", ["", "[SILENT]", "[CRON_FAILURE]\n민감한입력"])
@async_test
async def test_cancelled_silent_or_failed_run_cannot_publish_a_prepared_choice(hermes_home, answer):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        run = env.cron.start("mira", JOB)
        _offer(env, topic, run)
        if not answer:
            env.cron.statuses[run] = "cancelled"
        env.cron.finish("mira", JOB, answer, key=run)
        schedules = env.runtime.service.schedules
        await schedules.results.tick()
        assert schedules.book.seen_run("mira", run)
        posts = await messages(env, topic)
        if not answer or answer == "[SILENT]":
            assert posts == []
        else:
            [notice] = posts
            assert "choice_cards" not in notice and "민감한입력" not in str(notice)
            assert notice["schedule"]["ok"] is False


@pytest.mark.parametrize("startup_cleanup", [False, True])
@async_test
async def test_importing_a_day_late_does_not_publish_a_message_or_renew_the_card(hermes_home, startup_cleanup):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        run = env.cron.start("mira", JOB)
        _offer(env, topic, run)
        env.cron.finish("mira", JOB, "민감한입력", key=run)
        env.clock.advance(24 * 3600)
        if startup_cleanup:
            choice_cards.expire(env.runtime.store)  # 재시작 시에는 예약 점검보다 먼저 준비 행을 정리한다
        schedules = env.runtime.service.schedules
        await schedules.results.tick()
        assert schedules.book.seen_run("mira", run)
        assert await messages(env, topic) == []


@pytest.mark.parametrize("prefix", ["", "[CRON_FAILURE]\n"])
@async_test
async def test_choice_result_never_imports_raw_answer_when_no_card_was_offered(hermes_home, caplog, prefix):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        schedules = env.runtime.service.schedules
        run = env.cron.finish("mira", JOB, prefix + "민감한입력 [[버튼: 문서 삭제]]")
        await schedules.results.tick()
        await schedules.results.tick()
        [notice] = await messages(env, topic)
        assert notice["schedule"]["ok"] is False
        assert "choice_cards" not in notice
        assert schedules.book.seen_run("mira", run)
        for data in (notice, env.runtime.bus.replay_after(0), caplog.text):
            assert "민감한입력" not in str(data)


@async_test
async def test_disabling_choices_does_not_reveal_a_concurrent_or_older_run(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        add_job(env)
        await env.ok(await env.put(PATH, {"topic_id": topic, "choice_only": True}))
        env.cron.finish("mira", JOB, "지난 결과")
        env.clock.advance(60)
        key = env.cron.start("mira", JOB)
        await env.ok(await env.put(PATH, {"choice_only": False}))
        env.clock.advance(1)
        env.cron.finish("mira", JOB, "바꾸는 순간 시작한 결과", key=key)
        env.cron.finish("mira", JOB, "보통 결과")
        await env.runtime.service.schedules.results.tick()
        assert [m["text"] for m in await messages(env, topic)] == ["보통 결과"]


def test_live_cron_session_after_compression_keeps_its_run_and_tip():
    first = SimpleNamespace(session_id="old", started_at=1770000000)
    tip = SimpleNamespace(session_id="live", ended_at=None)
    store = SimpleNamespace(lineage=SimpleNamespace(chain=lambda _: ["old", "live"]),
                            sessions=SimpleNamespace(get=lambda _: tip))
    entry = SimpleNamespace(entry=SimpleNamespace(session=first), cron_execution_id="run")
    run = _run(store, entry, None)
    assert (run.key, run.session_id, run.tip_session_id) == ("run", "old", "live")


# -- 신호·직원 변경·다시 켜기·되돌린 판과 만날 때 ----------------------------------------------------------------------------
def _offer_as(env, profile, job, run, ref, *, number=1, revision=1):
    args = {"action": "offer_mail", "ref": ref, "revision": revision, "number": number, "alias": f"별칭 {number}",
            "targets": ["memo"], "ambiguous": False}
    return choice_tool.dispatch(env.runtime, profile, f"cron_{run}", args)


async def _round(env, profile, job, *refs, **options):
    """예약 한 번: 시작, 카드 준비, 끝, 결과 읽기."""
    env.clock.advance(60)
    run = env.cron.start(profile, job)
    offered = [_offer_as(env, profile, job, run, ref, **options) for ref in refs]
    env.cron.finish(profile, job, "비공개 원문", key=run)
    await env.runtime.service.schedules.tick()
    return offered


async def _cards(env, topic):
    return [(m["author_profile"], c["state"]) for m in await messages(env, topic) for c in m.get("choice_cards", [])]


async def _choice_job(env, topic, profile="mira"):
    env.cron.verified = True  # 직원 변경은 전문 조회를 확인한 판에서만 된다
    job = env.cron.create(profile, CronDraft("메일 정리", "확인", "every 3h", "Asia/Seoul"), "")
    env.cron.resume(profile, job)
    await env.ok(await env.put(f"/schedules/{profile}/{job}", {"topic_id": topic, "choice_only": True}))
    env.clock.advance(2)
    return job


@pytest.mark.parametrize("signal", ["finance", "artifact"])
@async_test
async def test_a_signal_can_never_become_a_choice_job(hermes_home, signal):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        book = env.runtime.service.schedules.book
        book.begin("key", profile="mira", owner="head", name="원래 이름", topic_id=topic, signal=signal, due="2026-01-05T00:00:00Z",
                   draft={"schedule": "every 3h", "timezone": "Asia/Seoul", "prompt": "할 일"})
        book.created("key", JOB)
        book.ready("key")
        before = book.by_key("key")
        for changes in ({"choice_only": True}, {"choice_only": False}, {"choice_only": True, "topic_id": topic},
                        {"choice_only": True, "pause_note": "쉼"}):
            await refused(await env.put(PATH, changes), 409, "conflict")
        with pytest.raises(ValueError):
            book.put("mira", JOB, {"choice_only": True})
        assert book.by_key("key") == before and not before.choice_only
        # 번호를 적기 전에 화면이 같은 번호에 전용 연결을 적었어도 신호가 이긴다
        book.begin("next", profile="mira", owner="head", name="원래 이름", topic_id=topic, signal=signal, due="2026-01-05T00:00:00Z",
                   draft={"schedule": "every 3h", "timezone": "Asia/Seoul", "prompt": "할 일"})
        book.put("mira", "c1b2c3d4e5f6", {"topic_id": topic, "choice_only": True})
        book.created("next", "c1b2c3d4e5f6")
        assert book.by_key("next").signal == signal and not book.by_key("next").choice_only


@async_test
async def test_transfer_moves_the_setting_and_asks_and_answers_each_choice_once(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = await _choice_job(env, topic)
        schedules, store = env.runtime.service.schedules, env.runtime.store
        await _round(env, "mira", job, "answered", "waiting")
        first, second = (await messages(env, topic))[0]["choice_cards"]
        await env.ok(await env.post(f"/topics/{topic}/choice-cards/{first['id']}/respond", {"option_id": "close"}))
        await env.idle()
        late = env.cron.start("mira", job)
        assert _offer_as(env, "mira", job, late, "late")["state"] == "prepared"

        seq = env.runtime.bus.replay_after(0)[-1].seq
        new = schedules.transfer.change("mira", job, "atlas", topic_id=topic)
        assert schedules.book.get("atlas", new.id).choice_only is True
        assert store.scalar("SELECT state FROM choice_cards WHERE id=?", (second["id"],)) == "expired"
        await refused(await env.post(f"/topics/{topic}/choice-cards/{second['id']}/respond", {"option_id": "close"}), 409, "conflict")
        assert _offer_as(env, "mira", job, late, "later") == choice_cards.DENIED  # 넘긴 뒤의 옛 실행은 묻지 못한다
        env.cron.finish("mira", job, "비공개 원문", key=late)
        await schedules.tick()
        await schedules.tick()
        assert not env.cron.jobs("mira") and schedules.book.get("mira", job) is None
        updated = [e for e in env.runtime.bus.replay_after(seq) if e.type == "topic.updated" and e.data["topic"]["id"] == topic]
        assert updated and "setting_waiting" not in updated[-1].data["topic"]
        assert await _cards(env, topic) == [("mira", "answered"), ("mira", "expired")]
        assert choice_cards.CARD_TEXT in str(await messages(env, topic)) and "준비하지 못했어요" not in str(await messages(env, topic))

        # 새 직원의 장부에서는 번호와 별칭이 달라도 이미 답한 판은 다시 묻지 않는다
        count = len(await messages(env, topic))
        [again] = await _round(env, "atlas", new.id, "answered", number=5)
        assert again["state"] == "expired" and len(await messages(env, topic)) == count
        await _round(env, "atlas", new.id, "waiting", "late")
        assert await _cards(env, topic) == [("mira", "answered"), ("mira", "expired"), ("atlas", "waiting"), ("atlas", "waiting")]
        assert "비공개" not in str(await messages(env, topic))
        assert store.scalar("SELECT count(*) FROM deliveries WHERE choice_card_id IS NOT NULL") == 1


@async_test
async def test_returning_to_the_first_employee_still_remembers_what_was_asked(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = await _choice_job(env, topic)
        change = env.runtime.service.schedules.transfer.change
        await _round(env, "mira", job, "one")
        [card] = (await messages(env, topic))[0]["choice_cards"]
        await env.ok(await env.post(f"/topics/{topic}/choice-cards/{card['id']}/respond", {"option_id": "close"}))
        await env.idle()
        middle = change("mira", job, "atlas", topic_id=topic)
        await env.runtime.service.schedules.tick()
        back = change("atlas", middle.id, "mira", topic_id=topic)
        await env.runtime.service.schedules.tick()
        count = len(await messages(env, topic))
        [same] = await _round(env, "mira", back.id, "one")
        assert same["state"] == "answered" and len(await messages(env, topic)) == count
        [newer] = await _round(env, "mira", back.id, "one", revision=2)
        assert newer["state"] == "prepared"
        assert await _cards(env, topic) == [("mira", "answered"), ("mira", "waiting")]


@async_test
async def test_transfer_keeps_the_choice_topic_rules_and_the_setting_cannot_split(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        _, private = await new_topic(env, members=("mira",))
        room = (await env.ok(await env.put("/head", {"profile": "mira", "revision": 0})))["project_id"]
        head_topic = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "보고"}), 201))["id"]
        job = await _choice_job(env, topic)
        schedules = env.runtime.service.schedules
        for unfit in (private, head_topic):
            with pytest.raises(Refused):
                schedules.transfer.change("mira", job, "atlas", topic_id=unfit)
        assert not env.cron.jobs("atlas") and env.cron.jobs("mira")[0].enabled and not schedules.book.transfers()

        env.cron.fail("pause", HermesUnavailable("끊김"))
        with pytest.raises(HermesUnavailable):
            schedules.transfer.change("mira", job, "atlas", topic_id=topic)
        for row in schedules.book.links():  # 넘기는 중에는 어느 쪽도 원문을 보이는 설정으로 바꿀 수 없다
            assert row.choice_only
            await refused(await env.put(f"/schedules/{row.profile}/{row.job_id}", {"choice_only": False}), 409, "conflict")
        schedules.transfer.recover()
        [new] = env.cron.jobs("atlas")
        assert schedules.book.get("atlas", new.id).choice_only and not schedules.book.transfers()


@async_test
async def test_resuming_never_repeats_a_choice(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = await _choice_job(env, topic)
        await _round(env, "mira", job, "one")
        desk = HeadSchedule(env.runtime.service)
        desk.pause("mira", job)
        env.clock.advance(5 * 3600)
        await env.ok(await env.post(f"/schedules/mira/{job}/resume"))
        link = env.runtime.service.schedules.book.get("mira", job)
        assert link.choice_only and link.topic_id == topic
        await _round(env, "mira", job, "one")
        assert await _cards(env, topic) == [("mira", "waiting")] and len(await messages(env, topic)) == 1
        await _round(env, "mira", job, "one", revision=2)
        assert await _cards(env, topic) == [("mira", "stale"), ("mira", "waiting")]


@async_test
async def test_head_changing_the_topic_follows_the_same_choice_rules(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        _, other = await new_topic(env)
        room = (await env.ok(await env.put("/head", {"profile": "mira", "revision": 0})))["project_id"]
        head_topic = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "보고"}), 201))["id"]
        job = await _choice_job(env, topic)
        await _round(env, "mira", job, "one")
        desk, book = HeadSchedule(env.runtime.service), env.runtime.service.schedules.book
        with pytest.raises(Refused, match="고르기"):
            desk.change("mira", job, name="새 이름", topic_id=head_topic)
        assert env.cron.stored["mira", job].draft.name == "메일 정리"  # 거절하면 다른 변경도 하지 않는다
        assert await _cards(env, topic) == [("mira", "waiting")]
        seq = env.runtime.bus.replay_after(0)[-1].seq
        desk.change("mira", job, topic_id=other)
        assert book.get("mira", job).choice_only and book.get("mira", job).topic_id == other
        assert await _cards(env, topic) == [("mira", "expired")]
        await env.runtime.service.schedules.tick()
        assert any(e.type == "topic.updated" and e.data["topic"]["id"] == topic for e in env.runtime.bus.replay_after(seq))


@async_test
async def test_runs_taken_by_a_rolled_back_version_are_not_asked_again(hermes_home):
    """0.8.19로 되돌린 동안 옛 판이 처리한 실행은 다시 올라와도 카드가 되지 않고, 다음 실행이 한 번만 묻는다."""
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = await _choice_job(env, topic)
        schedules = env.runtime.service.schedules
        run = env.cron.start("mira", job)
        assert _offer_as(env, "mira", job, run, "one")["state"] == "prepared"
        env.cron.finish("mira", job, "옛 판이 읽은 답", key=run)
        schedules.book.record(profile="mira", run_key=run, job_id=job, topic_id=topic, message_id=None, name="메일 정리", ok=True)
    async with make_env(hermes_home, clock=env.clock, cron=env.cron) as env:
        await env.runtime.service.schedules.tick()
        assert await messages(env, topic) == []
        env.clock.advance(24 * 3600)
        choice_cards.expire(env.runtime.store)
        await _round(env, "mira", job, "one")
        await _round(env, "mira", job, "one")
        assert await _cards(env, topic) == [("mira", "waiting")]
