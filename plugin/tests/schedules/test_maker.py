"""예약 만들기와 옮기기. 하루 실행 수는 옛 실행기의 글과 Hermes 대역의 실행을 합쳐 센다. 신호로 넘기기는 `test_take_over.py`가 본다."""

from __future__ import annotations

import threading
from collections import Counter
from contextlib import asynccontextmanager
from dataclasses import replace
from datetime import datetime, timedelta

import pytest

from harness import TestClock, async_test, make_env, new_topic
from hejo_app.clock import format_ts, in_zone, parse_ts
from hejo_app.constants import FINANCE_PROJECT_KIND
from hejo_app.finance_store import state_for
from hejo_app.hermes_cron import CronConflict, CronDraft, CronNotFound, SignalScriptMissing
from hejo_app.runner import HermesError, HermesUnavailable, HermesUnsupported
from hejo_app.schedules.maker import Maker, MakeUnconfirmed, daily_draft

OLD = "0123456789"
SEOUL = "Asia/Seoul"
NEWS = CronDraft("아침 정리", "어제 일을 정리해 줘", "0 9 * * *", timezone=SEOUL)


class Cut(BaseException):
    """프로세스가 그 자리에서 꺼진 것. 어떤 `except Exception`도 잡지 못한다."""


def cut(target, name: str, nth: int = 1, *, after: bool = False) -> None:
    """`target.name`의 `nth`번째 호출 앞(또는 뒤)에서 한 번 끊는다."""
    real, count = getattr(target, name), [0]

    def wrapper(*args, **kwargs):
        count[0] += 1
        if count[0] != nth:
            return real(*args, **kwargs)
        if after:
            real(*args, **kwargs)
        raise Cut

    setattr(target, name, wrapper)


def seoul(text: str) -> datetime:
    return datetime.fromisoformat(text + "+09:00")


def ts(text: str) -> str:
    return format_ts(seoul(text))


class World:
    """대화 하나와 옛 매일 예약. `restart()`는 새 프로세스의 `Maker`다."""

    def __init__(self, env, topic: str) -> None:
        self.env, self.topic, self.clock, self.cron = env, topic, env.clock, env.cron
        self.store, self.book = env.runtime.store, env.runtime.service.schedules.book
        self.notices: list = []
        self.restart()

    def restart(self) -> None:
        self.maker = Maker(self.store, self.book, self.cron, self.clock)

    def at(self, text: str) -> None:
        self.clock.current = seoul(text)

    def old(self, due: str, *, prompt: str = "어제 일을 정리해 줘", profile: str = "mira", old_id: str = OLD, topic: str | None = None) -> None:
        self.store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES (?, ?, ?, ?, ?)",
                       (old_id, topic or self.topic, profile, prompt, ts(due)))

    def olds(self) -> list[str]:
        return [r["id"] for r in self.store.all("SELECT id FROM daily_jobs ORDER BY id")]

    def step(self) -> list:
        """점검 한 번. 알릴 말은 대화에 넣은 것으로 적는다."""
        found = self.maker.step()
        assert all([self.book.told(notice.key) for notice in found])
        self.notices += found
        return found

    def make(self, key: str = "msg:1", draft: CronDraft = NEWS, *, topic: str | None = "", owner: str = "chat", first: str | None = None):
        return self.maker.make(key, profile="mira", draft=draft, topic_id=self.topic if topic == "" else topic, owner=owner, first=first)

    def job(self, profile: str = "mira"):
        jobs = [e.job for (p, _), e in self.cron.stored.items() if p == profile]
        assert len(jobs) == 1, jobs
        return jobs[0]

    def runs(self) -> Counter:
        """서울 날짜마다 실행한 횟수(옛 실행기 + Hermes)."""
        started = [r["created_at"] for r in self.store.all("SELECT created_at FROM messages WHERE text LIKE '[HEJO 매일 실행 %'")]
        started += [run.started_at for entry in self.cron.stored.values() for run in entry.runs]
        return Counter(f"{in_zone(parse_ts(at), SEOUL):%m-%d}" for at in started)

    async def live(self, until: str, *, minutes: int = 5, hejo: bool = True) -> None:
        """`until`까지 시간을 흘린다. HEJO가 꺼져 있으면(`hejo=False`) Hermes만 돈다."""
        while self.clock.now() < seoul(until):
            self.cron.fire_due()
            if hejo:
                await self.env.runtime.service.tick_daily()
                await self.env.idle()
                self.step()
            self.clock.advance(minutes * 60)


@asynccontextmanager
async def world(home, now: str):
    async with make_env(home, clock=TestClock(now + "+09:00")) as env:
        _, topic = await new_topic(env)
        yield World(env, topic)


# -- 옮기기 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_a_moved_reservation_keeps_its_time_work_and_topic(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T09:00:00")
        assert w.maker.moving() == 1 and w.step() == [] and w.maker.moving() == 0 and w.olds() == []
        job, draft = w.job(), next(iter(w.cron.stored.values())).draft
        folder = w.store.scalar("SELECT workspace_path FROM projects")
        assert folder and draft == CronDraft("어제 일을 정리해 줘", "어제 일을 정리해 줘", "0 9 * * *", SEOUL, folder, 15 * 60)
        assert job.enabled and job.next_run_at == ts("2026-01-05T09:00:00")
        row = w.book.by_key(f"daily:{OLD}")
        assert (row.owner, row.state, row.job_id, row.topic_id, row.pause_note) == ("chat", "ready", job.id, w.topic, None)
        assert {k: row.draft["moved"][k] for k in ("id", "topic_id", "profile", "prompt", "due")} == {
            "id": OLD, "topic_id": w.topic, "profile": "mira", "prompt": "어제 일을 정리해 줘", "due": ts("2026-01-05T09:00:00")}
        await w.live("2026-01-07T23:00:00")
        assert w.runs() == {"01-05": 1, "01-06": 1, "01-07": 1} and w.notices == []


@pytest.mark.parametrize("clock, grace", [("00:00", 1440), ("09:00", 900), ("23:59", 1)])
def test_a_late_run_is_allowed_until_midnight(clock, grace):
    draft = daily_draft("정리해 줘", seoul(f"2026-01-05T{clock}:00"), None)
    assert draft.grace_minutes == grace and draft.schedule == f"{int(clock[3:])} {int(clock[:2])} * * *"


@pytest.mark.parametrize("word", ["검색", "뉴스", "기사"])
def test_web_work_asks_for_sources(word):
    at = seoul("2026-01-05T09:00:00")
    text = daily_draft(f"스포츠 {word} 요약", at, None).prompt
    assert text.splitlines()[0] == f"스포츠 {word} 요약" and text.splitlines()[-1] == "웹 검색으로 확인하고 출처 링크를 함께 적어 줘"
    assert daily_draft("일정 요약", at, None).prompt == "일정 요약"


@pytest.mark.parametrize("now, due, moves", [
    ("08:49:59", "2026-01-05T09:00:00", True), ("08:50:00", "2026-01-05T09:00:00", False), ("09:00:00", "2026-01-05T09:00:00", False),
    ("10:00:00", "2026-01-05T09:00:00", False),                                          # 늦게 켜졌다. 옛 실행기가 오늘 것을 먼저 한다
    ("09:10:00", "2026-01-06T09:00:00", False), ("09:10:01", "2026-01-06T09:00:00", True),
    ("08:00:00", "2026-01-06T09:00:00", False),                                          # 내일부터. 오늘 9시 뒤에 옮긴다
    ("12:00:00", "2026-01-08T09:00:00", False)])
@async_test
async def test_when_a_reservation_may_move(hermes_home, now, due, moves):
    async with world(hermes_home, f"2026-01-05T{now}") as w:
        w.old(due)
        w.step()
        assert (w.olds() == []) is moves and len(w.cron.stored) == int(moves) and (w.cron.calls != []) is moves


POINTS = [("book", "begin", 1), ("cron", "jobs", 1), ("cron", "create", 1), ("cron", "jobs", 2), ("book", "created", 1),
          ("cron", "jobs", 3), ("cron", "resume", 1), ("cron", "jobs", 4), ("book", "ready", 1)]


@pytest.mark.parametrize("now", ["07:00:00", "08:49:00"])
@pytest.mark.parametrize("off_minutes", [0, 20, 180])
@pytest.mark.parametrize("after", [False, True])
@pytest.mark.parametrize("owner, name, nth", POINTS)
@async_test
async def test_a_move_cut_anywhere_ends_with_one_job_and_one_run_a_day(hermes_home, owner, name, nth, after, off_minutes, now):
    async with world(hermes_home, f"2026-01-05T{now}") as w:
        w.old("2026-01-05T09:00:00")
        cut(getattr(w, owner), name, nth, after=after)
        with pytest.raises(Cut):
            w.step()
        back = in_zone(w.clock.now() + timedelta(minutes=off_minutes), SEOUL)
        await w.live(f"{back:%Y-%m-%dT%H:%M:%S}", hejo=False)
        w.restart()
        await w.live("2026-01-07T12:00:00", minutes=10)
        assert w.olds() == [] and w.job().enabled and w.book.by_key(f"daily:{OLD}").state == "ready"
        assert w.runs() == {"01-05": 1, "01-06": 1, "01-07": 1} and w.notices == []


@pytest.mark.parametrize("now", ["23:30:00", "23:55:00"])
@async_test
async def test_a_midnight_reservation_runs_once_a_day(hermes_home, now):
    async with world(hermes_home, f"2026-01-05T{now}") as w:
        w.old("2026-01-06T00:00:00")
        await w.live("2026-01-07T12:00:00")
        assert w.olds() == [] and w.runs() == {"01-06": 1, "01-07": 1} and w.notices == []


@async_test
async def test_late_start_runs_today_with_the_old_runner_then_moves(hermes_home):
    async with world(hermes_home, "2026-01-05T10:00:00") as w:
        w.old("2026-01-05T09:00:00")
        w.step()
        assert w.olds() == [OLD]
        await w.live("2026-01-06T23:00:00")
        assert w.olds() == [] and w.runs() == {"01-05": 1, "01-06": 1} and w.notices == []


@async_test
async def test_a_job_made_just_before_the_window_closes_waits_for_the_next_window(hermes_home):
    async with world(hermes_home, "2026-01-05T08:49:00") as w:
        w.old("2026-01-05T09:00:00")
        real = w.cron.create

        def slow(*args):
            w.clock.advance(120)
            return real(*args)

        w.cron.create = slow
        w.step()
        assert w.olds() == [OLD] and not w.job().enabled
        w.cron.create = real
        await w.live("2026-01-06T23:00:00")
        assert w.job().enabled and w.runs() == {"01-05": 1, "01-06": 1} and w.notices == []


@async_test
async def test_old_runner_carries_on_while_hermes_is_down(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T09:00:00")
        real = w.cron.jobs

        def down(profile):
            raise HermesUnavailable("x")

        w.cron.jobs = down
        await w.live("2026-01-05T12:00:00")
        assert w.olds() == [OLD] and w.runs() == {"01-05": 1} and w.cron.stored == {}
        w.cron.jobs = real
        await w.live("2026-01-06T12:00:00")
        assert w.olds() == [] and w.runs() == {"01-05": 1, "01-06": 1} and w.notices == []


@pytest.mark.parametrize("error", [HermesUnavailable("x"), HermesError("x"), RuntimeError("x")])
@async_test
async def test_one_employee_failing_does_not_stop_another(hermes_home, error):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T08:00:00", profile="atlas", old_id="aaaaaaaaaa")
        w.old("2026-01-05T09:00:00")
        real = w.cron.jobs

        def jobs(profile):
            if profile == "atlas":
                raise error
            return real(profile)

        w.cron.jobs = jobs
        w.step()
        assert w.olds() == ["aaaaaaaaaa"] and w.job("mira").enabled


@async_test
async def test_an_unreachable_employee_is_asked_once_per_check(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.make()
        for n in range(3):
            w.old("2026-01-05T09:00:00", prompt=f"할 일 {n}", old_id=f"{n}" * 10)
        w.cron.calls = []
        w.cron.fail("jobs", HermesUnavailable("x"), times=9)
        w.step()
        assert w.cron.names() == ["jobs"] and len(w.olds()) == 3


@async_test
async def test_a_refused_move_is_not_repeated_every_check(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T09:00:00")
        w.cron.fail("create", HermesError("거절"))
        w.step()
        w.clock.advance(30)
        w.step()
        assert w.cron.names().count("create") == 1 and w.olds() == [OLD]
        w.clock.advance(600)
        w.step()
        assert w.cron.names().count("create") == 2 and w.olds() == [] and w.job().enabled


@async_test
async def test_artifact_archived_and_former_member_rows_stay(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.store.run("PRAGMA foreign_keys = OFF")
        w.old("2026-01-05T09:00:00", old_id="aaaaaaaaaa")
        w.store.run("UPDATE daily_jobs SET artifact_id = 'art_x'")
        w.store.run("PRAGMA foreign_keys = ON")
        w.old("2026-01-05T09:00:00", old_id="bbbbbbbbbb", profile="nova")  # 구성원이 아니다
        w.step()
        assert w.olds() == ["aaaaaaaaaa", "bbbbbbbbbb"] and w.maker.moving() == 1 and w.cron.calls == []
        w.old("2026-01-05T09:30:00")
        await w.env.ok(await w.env.post(f"/topics/{w.topic}/archive"))
        w.step()
        assert OLD in w.olds() and w.cron.calls == []
        await w.env.ok(await w.env.post(f"/topics/{w.topic}/unarchive"))
        w.step()
        assert w.olds() == ["aaaaaaaaaa", "bbbbbbbbbb"] and w.job().enabled


@async_test
async def test_a_missing_project_folder_does_not_block_the_move(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.store.run("UPDATE projects SET workspace_path = workspace_path || '-gone'")
        w.old("2026-01-05T09:00:00")
        w.step()
        assert w.olds() == [] and next(iter(w.cron.stored.values())).draft.workdir is None


@async_test
async def test_cancelling_the_old_reservation_during_the_move_removes_the_new_one(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T09:00:00")
        cut(w.cron, "create", after=True)
        with pytest.raises(Cut):
            w.step()
        w.store.run("DELETE FROM daily_jobs")
        w.restart()
        w.step()
        assert w.cron.stored == {} and w.book.by_key(f"daily:{OLD}") is None

        w.old("2026-01-05T09:00:00")  # 만드는 도중에 지웠을 때
        real = w.cron.create

        def create(*args):
            w.store.run("DELETE FROM daily_jobs")
            return real(*args)

        w.cron.create = create
        w.step()
        w.step()
        assert w.cron.stored == {} and w.book.by_key(f"daily:{OLD}") is None


# -- 켜기 -------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("after", [False, True])
@pytest.mark.parametrize("error", [HermesUnavailable("x"), HermesError("x")])
@async_test
async def test_turning_on_is_tried_again_at_the_next_check(hermes_home, error, after):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T09:00:00")
        w.cron.fail("resume", error, after=after)
        w.step()
        assert w.book.by_key(f"daily:{OLD}").state == "created" and w.olds() == []
        w.step()
        assert w.book.by_key(f"daily:{OLD}").state == "ready" and w.job().enabled and w.notices == []


@pytest.mark.parametrize("last_after", [False, True])  # 마지막 실패에서 켜졌는데 답만 잃었어도 같다
@async_test
async def test_turning_on_late_recovers_the_unrun_first_turn_once(hermes_home, last_after):
    async with world(hermes_home, "2026-01-05T08:30:00") as w:
        w.old("2026-01-05T09:00:00")
        w.cron.fail("resume", HermesUnavailable("x"), times=2)
        w.step()
        w.at("2026-01-05T09:20:00")
        assert w.step() == []
        if last_after:
            w.cron.fail("resume", HermesUnavailable("x"), after=True)
            assert w.step() == []
        assert w.step() == [] and w.runs() == {"01-05": 1}
        assert w.step() == [] and w.cron.names().count("run") == 1 and w.notices == []


@async_test
async def test_a_run_that_happened_is_not_called_skipped(hermes_home):
    async with world(hermes_home, "2026-01-05T08:30:00") as w:
        w.old("2026-01-05T09:00:00")
        cut(w.book, "ready")
        with pytest.raises(Cut):
            w.step()
        await w.live("2026-01-05T10:00:00", hejo=False)
        w.restart()
        assert w.step() == [] and w.book.by_key(f"daily:{OLD}").state == "ready" and w.runs() == {"01-05": 1}


@pytest.mark.parametrize("touch", ["resume", "pause", "retime"])
@async_test
async def test_a_reservation_the_user_touched_is_left_alone(hermes_home, touch):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.old("2026-01-05T09:00:00")
        w.cron.fail("resume", HermesUnavailable("x"))
        w.step()
        job_id = w.job().id
        if touch == "retime":
            w.cron.edit("mira", job_id, {"schedule": "0 20 * * *"})
        w.cron.pause("mira", job_id) if touch == "pause" else w.cron.resume("mira", job_id)
        before, w.cron.calls = w.job(), []
        assert w.step() == []
        assert w.job() == before and w.book.by_key(f"daily:{OLD}").state == "ready" and "resume" not in w.cron.names()


@async_test
async def test_a_link_changed_during_making_is_kept(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.cron.fail("create", HermesUnavailable("x"), after=True)
        real = w.cron.jobs
        w.cron.jobs = lambda profile: (_ for _ in ()).throw(HermesUnavailable("x")) if w.cron.stored else real(profile)
        with pytest.raises(MakeUnconfirmed):
            w.make()
        w.cron.jobs = real
        w.book.put("mira", w.job().id, {"topic_id": None, "pause_note": "잠깐"})
        w.step()
        row = w.book.by_key("msg:1")
        assert (row.owner, row.topic_id, row.pause_note, row.state) == ("app", None, "잠깐", "ready") and len(w.book.links()) == 1


# -- make -------------------------------------------------------------------------------------------------------------
@async_test
async def test_make_creates_paused_checks_then_turns_on(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        made = w.make()
        assert w.cron.names() == ["jobs", "create", "jobs", "jobs", "resume", "jobs"]
        assert made.created and made.job_id == w.job().id and made.next_run_at == ts("2026-01-05T09:00:00")
        row = w.book.by_key("msg:1")
        assert (row.name, row.state, row.topic_id, row.owner) == ("아침 정리", "ready", w.topic, "chat")
        again = w.make()
        assert again == replace(made, created=False) and w.cron.names().count("create") == 1
        w.cron.fail("jobs", HermesUnavailable("x"))
        assert w.make() == replace(made, next_run_at=None, created=False)


@pytest.mark.parametrize("name, error", [("jobs", HermesUnavailable("x")), ("create", HermesUnavailable("x")), ("create", HermesError("거절"))])
@async_test
async def test_a_failure_with_nothing_made_leaves_nothing(hermes_home, name, error):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.cron.fail(name, error)
        with pytest.raises(type(error)) as caught:
            w.make()
        assert caught.value is error and w.cron.stored == {} and w.book.by_key("msg:1") is None
        assert w.make().created and w.job().enabled


@async_test
async def test_a_lost_answer_continues_with_the_same_job(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.cron.fail("create", HermesUnavailable("x"), after=True)
        made = w.make()
        assert made.created and made.job_id == w.job().id and w.job().enabled and w.cron.names().count("create") == 1


@pytest.mark.parametrize("after", [False, True])
@async_test
async def test_an_unknown_result_is_looked_up_but_never_made_again(hermes_home, after):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.make("msg:0", replace(NEWS, name="다른 예약"))
        before = len(w.cron.stored)
        real = w.cron.create

        def create(*args):
            w.cron.fail("jobs", HermesUnavailable("x"), times=2)  # 만들기 뒤의 목록과 바로 다음 점검의 목록
            return real(*args)

        w.cron.create = create
        w.cron.fail("create", HermesUnavailable("x"), after=after)
        with pytest.raises(MakeUnconfirmed):
            w.make()
        assert w.book.by_key("msg:1").state == "making" and len(w.cron.stored) == before + after
        w.restart()
        w.step()
        w.clock.advance(300)
        w.step()
        row = w.book.by_key("msg:1")
        assert w.cron.names().count("create") == 2 and row.state == ("ready" if after else "making")
        w.clock.advance(1)
        w.step()
        assert (w.book.by_key("msg:1") is None) is not after and w.cron.names().count("create") == 2


@async_test
async def test_an_old_unknown_row_is_kept_while_the_list_cannot_be_read(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        cut(w.cron, "create", after=True)
        with pytest.raises(Cut):
            w.make()
        w.restart()
        w.clock.advance(3600)
        w.cron.fail("jobs", HermesError("잘린 목록"))
        w.step()
        assert w.book.by_key("msg:1").state == "making"
        w.cron.fail("jobs", HermesUnavailable("x"))
        with pytest.raises(MakeUnconfirmed):
            w.make()
        made = w.make()
        assert made.created and made.job_id == w.job().id and w.job().enabled


@pytest.mark.parametrize("after", [False, True])
@pytest.mark.parametrize("owner, name, nth", POINTS)
@async_test
async def test_make_cut_anywhere_then_repeated_makes_one(hermes_home, owner, name, nth, after):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        cut(getattr(w, owner), name, nth, after=after)
        with pytest.raises(Cut):
            w.make()
        w.restart()
        w.step()
        try:
            made = w.make()
        except MakeUnconfirmed:  # 끊긴 만들기가 Hermes에서 아직 돌고 있을 수 있는 동안은 또 만들지 않는다
            assert w.cron.stored == {}
            w.clock.advance(301)
            made = w.make()
        assert made.job_id == w.job().id and w.job().enabled and w.book.by_key("msg:1").state == "ready"


@pytest.mark.parametrize("moving", [True, False])
@async_test
async def test_a_create_that_outlives_hejo_does_not_become_two(hermes_home, moving):
    """만들기 명령은 HEJO가 꺼져도 끝까지 돈다. 다시 켠 HEJO가 그사이 하나 더 만들지 않는다."""
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        real, late = w.cron.create, []

        def create(*args):
            late.append(args)
            raise Cut

        w.cron.create = create
        if moving:
            w.old("2026-01-05T09:00:00")
        work = w.step if moving else w.make
        with pytest.raises(Cut):
            work()
        w.cron.create = real
        w.restart()
        if moving:
            w.step()
            assert w.olds() == [OLD]  # 그동안은 옛 실행기가 맡는다
        else:
            with pytest.raises(MakeUnconfirmed):
                w.make()
        assert w.cron.stored == {}
        w.clock.advance(20)
        job_id = real(*late[0])
        work()
        assert w.job().id == job_id and w.job().enabled and w.olds() == []


@async_test
async def test_made_even_when_turning_on_fails(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.cron.fail("resume", HermesUnavailable("x"))
        made = w.make(first=ts("2026-01-05T09:00:00"))
        assert made.created and made.next_run_at == ts("2026-01-05T09:00:00") and not w.job().enabled
        w.step()
        assert w.job().enabled and w.job().id == made.job_id


@async_test
async def test_a_job_that_cannot_be_recognised_is_not_left_behind(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        real = w.cron.create
        w.cron.create = lambda profile, draft, reason: real(profile, draft, "다른 이유")
        with pytest.raises(HermesError):
            w.make()
        assert w.cron.stored == {} and w.book.by_key("msg:1") is None


@async_test
async def test_starting_tomorrow_skips_todays_turn(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        made = w.make(first=ts("2026-01-06T09:00:00"))
        assert made.next_run_at == ts("2026-01-06T09:00:00") and not w.job().enabled
        row = w.book.by_key("msg:1")
        assert row.state == "created" and "2026-01-06 09:00" in row.pause_note and row.paused_at
        assert w.make(first=ts("2026-01-06T09:00:00")) == replace(made, created=False)
        w.at("2026-01-05T09:00:00")
        w.step()
        assert not w.job().enabled
        w.at("2026-01-05T09:00:01")
        w.step()
        assert w.job().next_run_at == ts("2026-01-06T09:00:00")
        row = w.book.by_key("msg:1")
        assert (row.state, row.pause_note, row.paused_at) == ("ready", None, None)
        await w.live("2026-01-07T23:00:00")
        assert w.runs() == {"01-06": 1, "01-07": 1} and w.notices == []


@async_test
async def test_waiting_note_is_written_after_a_restart_and_goes_when_the_user_turns_it_on(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        cut(w.book, "waiting")
        with pytest.raises(Cut):
            w.make(first=ts("2026-01-06T09:00:00"))
        w.restart()
        w.step()
        assert w.book.by_key("msg:1").pause_note
        w.cron.resume("mira", w.job().id)
        w.clock.advance(600)
        assert w.step() == [] and w.book.by_key("msg:1").state == "ready" and w.book.by_key("msg:1").pause_note is None


@async_test
async def test_days_missed_while_waiting_are_told_once(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.make(first=ts("2026-01-06T09:00:00"))
        w.at("2026-01-08T12:00:00")
        assert [n.text for n in w.step()] == ["그동안의 예약은 건너뛰었어요. 다음 실행은 2026-01-09 09:00 (한국)이에요."]
        assert w.step() == []


@pytest.mark.parametrize("schedule, runs", [
    ("0 20 * * *", {"01-06": 1, "01-07": 1}),   # 늦췄다
    ("0 6 * * *", {"01-06": 1, "01-07": 1}),    # 앞당겼다
    ("0 20 * * 1,3", {"01-07": 1}),             # 월·수: 오늘(월)은 돌지 않는다
])
@async_test
async def test_a_time_changed_while_waiting_keeps_the_first_day(hermes_home, schedule, runs):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        made = w.make(first=ts("2026-01-06T09:00:00"))
        w.cron.edit("mira", made.job_id, {"schedule": schedule})
        await w.live("2026-01-07T23:00:00")
        assert w.runs() == runs and w.notices == []


@async_test
async def test_the_waiting_note_follows_a_changed_time(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        made = w.make(first=ts("2026-01-06T09:00:00"))
        for schedule, note in (("0 20 * * *", "첫 실행은 2026-01-06 20:00 (한국)이에요."), ("0 20 * * 1,3", "2026-01-06부터 실행해요.")):
            w.cron.edit("mira", made.job_id, {"schedule": schedule})
            w.clock.advance(600)
            w.step()
            assert w.book.by_key("msg:1").pause_note == f"첫 실행일을 기다리고 있어요. {note}" and not w.job().enabled


@async_test
async def test_what_is_not_told_yet_survives_a_restart(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.make(first=ts("2026-01-06T09:00:00"))
        w.at("2026-01-08T12:00:00")
        [notice] = w.maker.step()  # 대화에 넣기 전에 꺼졌다
        w.restart()
        assert w.step() == [notice] and w.step() == []


@async_test
async def test_a_one_time_job_whose_time_passed_is_not_retried_forever(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.cron.fail("resume", HermesUnavailable("x"))
        assert w.make(draft=replace(NEWS, schedule="2026-01-05T07:10:00+09:00")).next_run_at is None
        w.clock.advance(3600)
        [notice] = w.step()
        assert notice.topic_id == w.topic and w.book.by_key("msg:1").state == "ready"
        w.cron.calls = []
        assert w.step() == [] and w.cron.calls == []


# -- 지우기와 정리 ------------------------------------------------------------------------------------------------------
@async_test
async def test_cancel(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.make()
        row = w.book.by_key("msg:1")
        w.cron.fail("remove", HermesUnavailable("x"))
        with pytest.raises(HermesUnavailable):
            w.maker.cancel(row)
        assert w.book.by_key("msg:1") and w.cron.stored
        w.cron.fail("remove", HermesUnavailable("x"), after=True)
        with pytest.raises(HermesUnavailable):
            w.maker.cancel(row)
        w.maker.cancel(row)  # Hermes에는 이미 없다
        assert w.book.by_key("msg:1") is None and w.cron.stored == {}
        w.maker.cancel(row)

        w.old("2026-01-05T09:00:00")  # 옮기는 중인 예약
        cut(w.cron, "create", after=True)
        with pytest.raises(Cut):
            w.step()
        w.maker.cancel(w.book.by_key(f"daily:{OLD}"))
        assert w.cron.stored == {} and w.olds() == [] and w.book.by_key(f"daily:{OLD}") is None


@pytest.mark.parametrize("unread", [False, True])
@async_test
async def test_cancel_keeps_a_result_not_read_yet(hermes_home, unread):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        job_id = w.make().job_id
        w.clock.advance(60)
        key = w.cron.finish("mira", job_id, "정리했어요")
        if unread:
            w.cron.fail("runs", HermesUnavailable("x"))  # 지운 뒤 결과가 남았는지 읽지 못했다
        w.maker.cancel(w.book.by_key("msg:1"))
        assert w.cron.stored == {} and w.book.by_key("msg:1").topic_id == w.topic
        w.book.record(profile="mira", run_key=key, job_id=job_id, topic_id=w.topic, message_id=None, name="아침 정리", ok=True)
        for _ in range(2):
            w.step()
            w.clock.advance(600)
        assert w.book.by_key("msg:1") is None


@pytest.mark.parametrize("started, kept", [(0, True), (-1, False)])
@async_test
async def test_cancel_waits_for_a_run_started_in_the_same_second_as_the_link(hermes_home, started, kept):
    """대화에 넣는 실행(연결한 시각이나 그 뒤에 시작한 것)과 같은 기준으로 기다린다."""
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        job_id = w.make().job_id
        w.clock.advance(started)
        w.cron.finish("mira", job_id, "정리했어요")
        w.maker.cancel(w.book.by_key("msg:1"))
        assert (w.book.by_key("msg:1") is not None) == kept


@async_test
async def test_deleting_the_topic_removes_only_chat_reservations(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        for key, owner in (("msg:1", "chat"), ("msg:2", "head"), ("msg:3", "chat")):
            w.make(key, replace(NEWS, name=key), owner=owner)
        w.make("msg:4", replace(NEWS, name="msg:4"), topic=None)
        w.make("msg:5", replace(NEWS, name="msg:5"), first=ts("2026-01-09T09:00:00"))
        w.book.put("mira", w.book.by_key("msg:3").job_id, {"pause_note": None})  # 예약 화면에서 고쳤다
        w.cron.fail("create", HermesUnavailable("x"), after=True)
        cut(w.cron, "jobs", 2)
        with pytest.raises(Cut):
            w.make("msg:6", replace(NEWS, name="msg:6"))
        w.restart()
        w.store.run("DELETE FROM topics WHERE id = ?", (w.topic,))
        w.cron.fail("remove", HermesError("x"))
        w.step()
        w.step()
        assert sorted(e.job.name for e in w.cron.stored.values()) == ["msg:2", "msg:3", "msg:4"]
        assert [w.book.by_key(f"msg:{n}") is None for n in range(1, 7)] == [True, False, False, False, True, True]
        assert w.book.by_key("msg:2").link()["destination"] == "lost"


@async_test
async def test_a_vanished_job_is_forgotten_after_two_full_lists(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.make("msg:1")
        w.make("msg:2", replace(NEWS, name="남는 예약"))
        w.cron.remove("mira", w.book.by_key("msg:1").job_id)
        w.step()
        w.clock.advance(600)
        w.cron.fail("jobs", HermesError("잘린 목록"))
        w.step()
        assert w.book.by_key("msg:1")
        w.clock.advance(600)
        w.step()
        assert w.book.by_key("msg:1") is None and w.book.by_key("msg:2")


@async_test
async def test_a_job_that_reappears_is_counted_from_the_start(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        made, real = w.make(), w.cron.jobs
        for hidden in (True, False, True):
            w.cron.jobs = (lambda profile: []) if hidden else real
            w.step()
            w.clock.advance(600)
        assert w.book.get("mira", made.job_id)


@async_test
async def test_a_vanished_job_waits_for_its_last_result(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        job_id = w.make().job_id
        w.clock.advance(60)
        key = w.cron.start("mira", job_id)
        w.cron.jobs = lambda profile: []
        for _ in range(3):
            w.step()
            w.clock.advance(600)
        assert w.book.by_key("msg:1")  # 아직 도는 중이다
        w.cron.finish("mira", job_id, "정리했어요", key=key)
        w.step()
        assert w.book.by_key("msg:1")
        w.book.record(profile="mira", run_key=key, job_id=job_id, topic_id=w.topic, message_id=None, name="아침 정리", ok=True)
        w.clock.advance(600)
        w.step()
        assert w.book.by_key("msg:1") is None


@async_test
async def test_nothing_to_do_means_almost_no_hermes_calls(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.step()
        assert w.cron.calls == []
        w.make("msg:1")
        w.make("msg:2", first=ts("2026-01-07T09:00:00"))
        w.old("2026-01-07T09:00:00")
        w.clock.advance(600)
        w.step()
        w.cron.calls = []
        for _ in range(19):  # 30초마다 9분 30초
            w.clock.advance(30)
            w.step()
        assert w.cron.calls == []
        w.clock.advance(30)
        w.step()
        assert set(w.cron.names()) == {"jobs"} and len(w.cron.calls) <= 2


# -- 동시에 부르기 ------------------------------------------------------------------------------------------------------
@async_test
async def test_the_same_key_at_once_makes_one_and_others_do_not_wait(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        inside, go, made, real = threading.Event(), threading.Event(), [], w.cron.create

        def create(profile, draft, reason):
            if reason == "HEJO msg:1":
                inside.set()
                assert go.wait(10)
            return real(profile, draft, reason)

        w.cron.create = create
        first = threading.Thread(target=lambda: made.append(w.make()))
        second = threading.Thread(target=lambda: made.append(w.make()))
        first.start()
        assert inside.wait(10)
        second.start()
        try:
            w.clock.advance(3600)
            w.step()  # 다루는 중인 `key`는 기다리지 않고 건너뛴다
            assert w.book.by_key("msg:1").state == "making"
            assert w.make("msg:2", replace(NEWS, name="다른 예약")).created
        finally:
            go.set()
            first.join(10)
            second.join(10)
        assert sorted(m.created for m in made) == [False, True] and len({m.job_id for m in made}) == 1
        assert len(w.cron.stored) == 2


@async_test
async def test_a_failed_make_lets_the_waiting_one_try(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        w.cron.fail("create", CronNotFound("mira"))
        with pytest.raises(CronNotFound):
            w.make()
        assert w.make().created


def finance(w):
    with state_for(w.store) as state:
        state["finance_chat"] = {"profile": "mira", "revision": 1}
    w.store.run("UPDATE projects SET kind = ? WHERE id = (SELECT project_id FROM topics WHERE id = ?)", (FINANCE_PROJECT_KIND, w.topic))
    return replace(NEWS, signal="finance", name="실제 제목", prompt="실제 요청", workdir="비공개 폴더")


@async_test
async def test_make_can_continue_before_the_first_external_call(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        cut(w.book, "begin", after=True)
        with pytest.raises(Cut):
            w.make()
        assert w.cron.calls == []
        w.restart()
        w.step()
        assert w.cron.stored == {}  # 답하지 못한 요청이 뒤늦게 예약이 되지 않는다
        assert w.make().created and w.job().enabled and w.cron.names().count("create") == 1


@pytest.mark.parametrize("interrupt", [False, True])
@async_test
async def test_signal_create_and_recovery_never_send_the_work(hermes_home, interrupt):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        key = "msg:신호:내용해시"
        reasons = []
        original = w.cron.create

        def create(profile, command, reason):
            reasons.append(reason)
            return original(profile, command, reason)

        w.cron.create = create
        if interrupt:
            cut(w.cron, "create", after=True)
            with pytest.raises(Cut):
                w.make(key, draft, owner="head", first=ts("2026-01-05T09:00:00"))
            w.restart()
            w.step()
        made = w.make(key, draft, owner="head", first=ts("2026-01-05T09:00:00"))
        assert made.created is not interrupt
        row = w.book.by_key(key)
        assert row.job_id == made.job_id and row.signal == "finance" and row.state == "ready"
        assert row.due == ts("2026-01-05T09:00:00")
        assert row.draft["signal_name"] == draft.name and row.draft["signal_prompt"] == draft.prompt
        assert row.draft["name"] == row.name == "금융 예약" and row.draft["prompt"] == "" and row.draft["workdir"] is None
        assert "signal" not in row.draft
        [reason] = reasons
        assert reason == "HEJO " + row.draft["request_id"] and key not in reason
        command = w.cron.stored["mira", made.job_id].draft
        assert command.signal == "finance" and command.name == "금융 예약" and command.prompt == "" and command.workdir is None
        assert all(text not in repr((command, reason)) for text in (draft.name, draft.prompt, draft.workdir, w.topic))


@async_test
async def test_signal_never_falls_back_to_an_ordinary_job(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        cut(w.book, "begin", after=True)
        with pytest.raises(Cut):
            w.make(draft=draft, first=ts("2026-01-05T09:00:00"))
        w.store.run("UPDATE schedule_jobs SET signal = NULL WHERE key = ?", ("msg:1",))
        w.step()
        assert w.cron.stored == {} and w.book.by_key("msg:1").draft["signal_prompt"] == draft.prompt
        with pytest.raises(CronConflict):
            w.make()
        assert w.cron.stored == {}


@async_test
async def test_missing_finance_signal_requires_two_complete_lists_and_retains_content(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        made = w.make(draft=draft, owner="head", first=ts("2026-01-05T09:00:00"))
        w.maker.check_signals("mira", [])
        w.maker.check_signals("mira", w.cron.jobs("mira"))
        w.cron.remove("mira", made.job_id)
        w.maker.check_signals("mira", [])
        w.maker.check_signals("atlas", [])
        assert w.step() == [] and not w.book.by_key("msg:1").draft.get("missing")
        w.maker.check_signals("mira", [])
        [notice] = w.maker.step()
        assert notice.text == "예약이 Hermes에서 사라져 실행이 멈췄어요." and notice.topic_id == w.topic
        w.restart()
        assert w.step() == [notice]
        for _ in range(3):
            w.clock.advance(600)
            w.maker.check_signals("mira", [])
            assert w.step() == []
        row = w.book.by_key("msg:1")
        assert row.draft["missing"] and row.draft["signal_prompt"] == draft.prompt and row.job_id == made.job_id
        assert w.cron.names().count("create") == 1
        w.maker.cancel(row)
        assert w.book.by_key(row.key) is None


@async_test
async def test_cancel_signal_detaches_before_hermes_and_recovers_when_offline(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        w.make(draft=draft, owner="head", first=ts("2026-01-05T09:00:00"))
        w.cron.fail("remove", HermesUnavailable("끊김"))
        with pytest.raises(HermesUnavailable):
            w.maker.cancel(w.book.by_key("msg:1"))
        row = w.book.by_key("msg:1")
        assert w.book.orphan(row) and row.topic_id is None and row.due is None
        assert draft.name not in repr(row) and draft.prompt not in repr(row)
        w.restart()
        assert w.step() == [] and w.cron.stored == {} and w.book.by_key(row.key) is None


@pytest.mark.parametrize("refusal", ["script", "jobs", "create"])
@async_test
async def test_a_refused_finance_request_leaves_nothing_to_appear_later(hermes_home, refusal):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        if refusal == "script":
            w.cron.no_script = {"mira"}
        else:
            w.cron.fail(refusal, HermesUnsupported("지원하지 않음"))
        with pytest.raises(SignalScriptMissing if refusal == "script" else HermesUnsupported):
            w.make(draft=draft, owner="head", first=ts("2026-01-05T09:00:00"))
        assert w.book.by_key("msg:1") is None and w.cron.stored == {}
        w.cron.no_script = set()
        await w.live("2026-01-06T12:00:00", minutes=10)
        assert w.cron.stored == {} and w.runs() == {} and w.notices == []


@async_test
async def test_an_unconfirmed_finance_request_is_looked_up_but_never_made_again(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        cut(w.cron, "create")
        with pytest.raises(Cut):
            w.make(draft=draft, owner="head", first=ts("2026-01-05T09:00:00"))
        w.restart()
        w.step()
        assert w.book.by_key("msg:1").state == "making"
        w.clock.advance(301)
        w.step()
        assert w.book.by_key("msg:1") is None and w.cron.stored == {}


@async_test
async def test_a_missing_signal_cannot_wait_on_an_unavailable_supplement(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        made = w.make(draft=draft, owner="head", first=ts("2026-01-05T09:00:00"))
        w.book.patch("msg:1", supplement=ts("2026-01-05T09:00:00"))
        w.cron.remove("mira", made.job_id)
        for _ in range(2):
            w.maker.check_signals("mira", [])
        row = w.book.by_key("msg:1")
        assert row.draft.get("missing") and not row.draft.get("supplement")
        assert [notice.text for notice in w.step()] == ["예약이 Hermes에서 사라져 실행이 멈췄어요."]


@async_test
async def test_change_holds_the_same_key_as_the_tick_and_refuses_transfers(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        made = w.make()
        with w.maker.changing("mira", made.job_id):
            with w.maker._hold("msg:1", wait=False) as free:
                assert not free
        w.book.patch("msg:1", transferring_to="staff:pending")
        with pytest.raises(CronConflict):
            with w.maker.changing("mira", made.job_id):
                pytest.fail("이전 중인 예약을 동시에 고쳤습니다.")


@pytest.mark.parametrize("once", [True, False])
@async_test
async def test_only_a_consumed_one_shot_can_disappear_silently(hermes_home, once):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        first = ts("2026-01-05T09:00:00")
        if once:
            draft = replace(draft, schedule=first)
        made = w.make(draft=draft, owner="head", first=first)
        w.at("2026-01-05T09:05:00")
        # 다음 시각을 잃은 반복 예약은 소비된 한 번짜리로 간주해서는 안 된다.
        assert w.book.advance(w.book.by_key("msg:1"), consumed_at=first, next_due=None)
        w.cron.remove("mira", made.job_id)
        for _ in range(2):
            w.maker.check_signals("mira", [])
        row = w.book.by_key("msg:1")
        if once:
            assert row is None and not w.step()
        else:
            assert row is not None and row.draft["signal_prompt"] == draft.prompt
            assert [n.text for n in w.step()] == ["예약이 Hermes에서 사라져 실행이 멈췄어요."]


@async_test
async def test_missing_signal_rechecks_the_id_and_destination_before_the_notice(hermes_home):
    async with world(hermes_home, "2026-01-05T07:00:00") as w:
        draft = finance(w)
        w.make(draft=draft, owner="head", first=ts("2026-01-05T09:00:00"))
        before = w.book.signals()
        w.maker.check_signals("mira", [], before)
        w.book.update("msg:1", job_id="after")
        w.maker.check_signals("mira", [], before)
        w.maker.check_signals("mira", [])
        assert not w.book.by_key("msg:1").draft.get("missing")
        w.store.run("UPDATE topics SET archived=1 WHERE id=?", (w.topic,))
        w.maker.check_signals("mira", [])
        row = w.book.by_key("msg:1")
        assert row.draft["missing"] and row.draft["signal_name"] == draft.name and w.step() == []
