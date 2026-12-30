"""금융·아티팩트의 옛 매일 예약을 신호로 넘기기, 되돌린 0.8.19와의 왕복, 기동 때 맞추기.

어느 순간에도 한 차례는 한 번만 돈다. 넘어간 것이 확인되기 전에는 옛 실행기가 돌리고, 넘어간 뒤에도 옛 판이 이어 돌릴 사본이 남는다."""

from __future__ import annotations

import importlib
import io
import logging
import subprocess
import tarfile
from collections import Counter
from pathlib import Path
from types import SimpleNamespace

import pytest

from fake_cron import FakeCron
from harness import TestClock, async_test, make_env, new_topic
from hejo_app.clock import format_ts, in_zone, parse_ts
from hejo_app.finance_store import state_for
from hejo_app.runner import HermesError, HermesUnavailable
from hejo_app.runtime import reset
from hejo_app.schedules.book import RECONCILE_NOTICE, Book
from hejo_app.schedules.maker import LEAD_NOTICE, Maker
from hejo_app.store import Store

from .test_maker import OLD, SEOUL, Cut, cut, finance, seoul, ts

KEY = f"daily:{OLD}"
ROOT = Path(__file__).resolve().parents[3]


def seed(store, topic, kind, due="2026-01-05T09:00:00", old_id=OLD):
    if kind == "artifact":
        store.run("INSERT INTO artifacts(id,topic_id,profile,slug,kind,title,pinned,created_at,updated_at,updated_ord) "
                  "VALUES ('art_x',?,'mira','slug','document','문서',1,?,?,1)", (topic, store.now_ts(), store.now_ts()))
        store.run("INSERT INTO artifact_versions(artifact_id,version,kind,content,origin,created_at) VALUES ('art_x',1,'document','본문','agent',?)",
                  (store.now_ts(),))
    prompt, artifact = ("아티팩트 새로 만들기 art_x: 문서", "art_x") if kind == "artifact" else ("어제 쓴 돈을 정리해 줘", None)
    store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due, artifact_id) VALUES (?, ?, 'mira', ?, ?, ?)",
              (old_id, topic, prompt, ts(due), artifact))


class Desk:
    """서비스가 실제로 하는 점검(옛 실행기 → 예약 점검)을 시험 시계로 흘린다."""

    def __init__(self, env, topic, kind):
        self.env, self.topic, self.kind, self.clock, self.cron = env, topic, kind, env.clock, env.cron
        self.service, self.store = env.runtime.service, env.runtime.store
        self.schedules, self.book = self.service.schedules, self.service.schedules.book
        if kind == "finance":
            finance(self)
        seed(self.store, topic, kind)

    def row(self):
        return self.book.by_key(KEY)

    def old(self, old_id=OLD):
        return self.store.one("SELECT * FROM daily_jobs WHERE id = ?", (old_id,))

    async def tick(self):
        self.cron.fire_due()
        await self.service.tick_daily()
        await self.schedules.tick()
        await self.env.idle()

    async def live(self, until, *, minutes=10):
        while self.clock.now() < seoul(until):
            await self.tick()
            self.clock.advance(minutes * 60)

    def restart(self):
        self.schedules.maker = self.schedules.signals.maker = self.schedules.transfer.maker = Maker(
            self.store, self.book, self.cron, self.clock)

    def runs(self):
        rows = self.store.all("SELECT created_at FROM messages WHERE text LIKE '[HEJO 매일 실행 %'")
        return Counter(f"{in_zone(parse_ts(r['created_at']), SEOUL):%m-%d}" for r in rows)

    def said(self):
        return [r["text"] for r in self.store.all("SELECT text FROM messages WHERE author_kind = 'agent' AND delivery_id IS NULL")]


@pytest.fixture(params=["finance", "artifact"])
def kind(request):
    return request.param


# -- 넘기기 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_without_the_script_the_old_runner_keeps_running_and_nothing_is_left(hermes_home, kind):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], kind)
        desk.cron.no_script = {"mira"}
        await desk.live("2026-01-07T12:00:00")
        assert desk.runs() == {"01-05": 1, "01-06": 1, "01-07": 1}
        assert desk.row() is None and desk.cron.stored == {} and "create" not in desk.cron.names()
        assert desk.said() == [] and (await env.ok(await env.get("/schedules"))) == {
            "schedules": [], "moving": 0, "choice_supported": True}


@async_test
async def test_a_script_placed_later_is_noticed_within_ten_minutes_without_a_restart(hermes_home, kind):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T12:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], kind)
        desk.cron.no_script = {"mira"}
        await desk.live("2026-01-05T12:05:00", minutes=1)
        desk.cron.no_script = set()
        await desk.live("2026-01-05T12:16:00", minutes=1)
        assert desk.row().state == "ready" and len(desk.cron.stored) == 1


@pytest.mark.parametrize("ready_at", ["08:58", "08:59", "09:00", "09:01"])
@async_test
async def test_the_turn_at_the_moment_of_handing_over_runs_exactly_once(hermes_home, kind, ready_at):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T08:50:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], kind)
        desk.cron.no_script = {"mira"}
        await desk.live(f"2026-01-05T{ready_at}:00", minutes=1)
        desk.cron.no_script = set()
        desk.restart()  # 스크립트를 놓은 뒤의 다음 시도
        await desk.live("2026-01-05T09:30:00", minutes=1)
        await desk.live("2026-01-07T12:00:00")
        assert desk.runs() == {"01-05": 1, "01-06": 1, "01-07": 1} and desk.said() == []
        row = desk.row()
        assert row.state == "ready" and row.signal == kind and not row.draft.get("moving") and len(desk.cron.stored) == 1
        entry = desk.cron.stored["mira", row.job_id]
        assert entry.job.enabled and entry.draft.prompt == "" and entry.draft.schedule == "0 9 * * *"
        # 할 일 원문과 다음 차례는 옛 표에도 남아 0.8.19가 그대로 읽는다
        old = desk.old()
        assert old["due"] == row.due == ts("2026-01-08T09:00:00") and old["prompt"] in (
            "어제 쓴 돈을 정리해 줘", "아티팩트 새로 만들기 art_x: 문서")


POINTS = [("cron", "check_signal", 1), ("book", "begin_move", 1), ("cron", "jobs", 1), ("cron", "create", 1), ("cron", "jobs", 2),
          ("book", "created", 1), ("cron", "jobs", 3), ("cron", "resume", 1), ("cron", "jobs", 4), ("book", "hand_over", 1)]


@pytest.mark.parametrize("off_minutes", [0, 20, 180])
@pytest.mark.parametrize("after", [False, True])
@pytest.mark.parametrize("owner, name, nth", POINTS)
@async_test
async def test_a_hand_over_cut_anywhere_runs_once_a_day_with_one_job(hermes_home, owner, name, nth, after, off_minutes):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T08:49:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "finance")
        cut(getattr(desk, owner), name, nth, after=after)
        with pytest.raises(Cut):
            desk.schedules.maker.step()
        for _ in range(off_minutes):  # HEJO가 꺼진 동안에도 Hermes는 돈다
            desk.cron.fire_due()
            desk.clock.advance(60)
        desk.restart()
        await desk.live("2026-01-07T12:00:00")
        assert desk.runs() == {"01-05": 1, "01-06": 1, "01-07": 1} and desk.said() == []
        assert desk.row().state == "ready" and len(desk.cron.stored) == 1 and desk.old()


@pytest.mark.parametrize("name", ["check_signal", "jobs", "create", "resume"])
@pytest.mark.parametrize("error", [HermesUnavailable("x"), HermesError("비공개 할 일")])
@async_test
async def test_a_refusal_at_any_step_leaves_the_old_runner_in_charge(hermes_home, caplog, name, error):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "finance")
        desk.cron.fail(name, error, times=10_000)
        await desk.live("2026-01-06T12:00:00")
        assert desk.runs() == {"01-05": 1, "01-06": 1} and desk.old() and "비공개" not in caplog.text
        assert "정리해" not in caplog.text and desk.said() == []


@async_test
async def test_hand_over_needs_an_enabled_job_that_takes_the_same_next_turn(hermes_home):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "finance")
        row, due = desk.book.begin_move(desk.book.signal_dailies()[0]), ts("2026-01-05T09:00:00")
        desk.book.created(row.key, "123456abcdef")
        row = desk.row()
        assert not desk.book.hand_over(row, next_run_at=None, last_run_at=None)
        assert not desk.book.hand_over(row, next_run_at=ts("2026-01-06T09:00:00"), last_run_at=None)  # Hermes는 이미 다음 날을 본다
        desk.clock.current = seoul("2026-01-05T09:00:00")
        assert not desk.book.hand_over(row, next_run_at=due, last_run_at=None)  # 옛 실행기가 돌릴 차례다
        assert desk.row() == row and desk.old()["due"] == due
        desk.clock.current = seoul("2026-01-05T08:59:59")
        assert desk.book.hand_over(row, next_run_at=due, last_run_at=None) and not desk.book.hand_over(row, next_run_at=due, last_run_at=None)
        assert desk.book.due_dailies(ts("2026-01-05T10:00:00")) == [] and desk.old()["due"] == due


@async_test
async def test_a_copy_follows_the_reservation_and_goes_when_the_old_version_could_not_run_it(hermes_home):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "finance")
        await desk.tick()
        row = desk.row()
        assert row.draft["daily_kept"]
        desk.book.update(KEY, draft=dict(row.draft, signal_prompt="지난주 쓴 돈"))
        assert desk.old()["prompt"] == "지난주 쓴 돈"
        timing = desk.schedules.maker.timing
        timing.pause("mira", row.job_id)
        assert desk.old() is None and desk.row().draft["signal_prompt"] == "지난주 쓴 돈"
        desk.clock.advance(86400)
        timing.resume("mira", row.job_id)
        assert desk.old()["due"] == desk.row().due == ts("2026-01-06T09:00:00")
        timing.change("mira", row.job_id, schedule="30 21 * * *")
        assert desk.old()["due"] == ts("2026-01-06T21:30:00")
        desk.schedules.cancel(desk.row())
        assert desk.old() is None and desk.row() is None and desk.cron.stored == {}


@async_test
async def test_a_weekly_reservation_leaves_no_daily_copy(hermes_home):
    pytest.importorskip("croniter")
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "finance")
        await desk.tick()
        timing, row = desk.schedules.maker.timing, desk.row()
        timing.change("mira", row.job_id, schedule="0 9 * * 1")
        assert desk.old() is None
        timing.change("mira", row.job_id, schedule="0 9 * * *")
        assert desk.old()


@async_test
async def test_turning_an_artifact_off_during_the_hand_over_removes_both_sides(hermes_home):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "artifact")
        artifact = desk.store.one("SELECT * FROM artifacts")
        cut(desk.cron, "create", after=True)
        with pytest.raises(Cut):
            desk.schedules.maker.step()
        desk.restart()
        assert desk.service.artifacts.detail("art_x")["artifact"]["daily"] is True
        desk.book.set_artifact(artifact, False)
        assert desk.service.artifacts.detail("art_x")["artifact"]["daily"] is False and desk.old() is None
        await desk.tick()
        assert desk.cron.stored == {} and desk.book.all_signals() == []
        desk.book.set_artifact(artifact, True)
        desk.book.set_artifact(artifact, True)
        await desk.tick()
        [row] = desk.book.all_signals()
        assert row.state == "ready" and row.artifact_id == "art_x" and row.due == ts("2026-01-05T08:00:00")
        desk.service.artifacts.patch("art_x", {"title": "새 제목"})
        assert desk.store.scalar("SELECT prompt FROM daily_jobs") == "아티팩트 새로 만들기 art_x: 새 제목"


# -- 금융 총괄이 바뀜 ----------------------------------------------------------------------------------------------------
def new_lead(store, topic, lead="atlas"):
    with state_for(store) as state:
        state["finance_chat"] = {"profile": lead, "revision": 2}
    store.run("UPDATE project_members SET profile = ? WHERE profile = 'mira' AND project_id = (SELECT project_id FROM topics WHERE id = ?)",
              (lead, topic))


@pytest.mark.parametrize("script", [True, False])
@async_test
async def test_a_changed_lead_stops_the_reservation_and_tells_once(hermes_home, script):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T07:00:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env, members=("mira",)))[1], "finance")
        desk.cron.no_script = set() if script else {"mira"}
        await desk.live("2026-01-05T12:00:00")
        new_lead(desk.store, desk.topic)
        await desk.live("2026-01-08T12:00:00")
        assert desk.runs() == {"01-05": 1} and desk.said() == [LEAD_NOTICE]
        assert not any(p == "atlas" for p, _ in desk.cron.stored) and not any(e.job.enabled for e in desk.cron.stored.values())
        assert desk.row().draft["signal_prompt"] == "어제 쓴 돈을 정리해 줘"
        reset_book = Book(desk.store)
        assert reset_book.reconcile() == [] and desk.row().draft["lead_stopped"]


# -- 되돌렸다가 다시 올리기 -----------------------------------------------------------------------------------------------
@pytest.fixture(scope="module")
def released(tmp_path_factory):
    """설치본의 실제 코드. 이력이 없는 시험 사본에서는 건너뛴다."""
    import sys

    base = tmp_path_factory.mktemp("released")
    loaded = {}
    for package, commit in (("version0818", "b53e67f17224510469c6386dfd9a79188e7ecdb9"),
                            ("version0819", "b7b84b2f7b732c3b6f6a1895c7e4f740e3ec76f0")):
        if subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", commit], capture_output=True).returncode:
            pytest.skip("옛 판 이력이 없는 시험 사본")
        packed = subprocess.run(["git", "-C", str(ROOT), "archive", commit, "plugin/hejo_app"], check=True, capture_output=True)
        with tarfile.open(fileobj=io.BytesIO(packed.stdout)) as tar:
            tar.extractall(base / package, filter="data")
    sys.path.insert(0, str(base))
    for package in ("version0818", "version0819"):
        loaded[package] = {name: importlib.import_module(f"{package}.plugin.hejo_app.{name}")
                           for name in ("store", "schedules.book", "schedules.maker", "artifacts.repo", "service")}
    yield loaded
    sys.path.remove(str(base))


class OldPlugin:
    """되돌린 옛 판. 그 판의 저장소·예약 점검·실행기 코드가 같은 DB를 연다."""

    def __init__(self, modules, path, clock, cron):
        self.store, self.clock = modules["store"].Store(path, clock), clock
        self.artifacts = modules["artifacts.repo"].ArtifactRepo(self.store)
        self.maker = modules["schedules.maker"].Maker(self.store, modules["schedules.book"].Book(self.store), cron, clock)
        self.engine = SimpleNamespace(schedule_after_send=lambda *_: None)
        self.sent, self._tick = [], modules["service"].Service.tick_daily

    def _insert_user_message(self, topic_id, project_id, text, recipients, *rest, **more):
        self.sent.append((format_ts(self.clock.now())[:10], text))
        message = f"msg_old_{len(self.sent)}"
        self.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES "
                       "(?, ?, (SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?), 'user', ?, 'completed', ?)",
                       (message, topic_id, topic_id, text, format_ts(self.clock.now())))
        return message, []

    async def live(self, cron, clock, until):
        while clock.now() < seoul(until):
            cron.fire_due()
            await self._tick(self)
            for notice in self.maker.step():
                self.maker.book.told(notice.key)
            clock.advance(600)


@pytest.mark.parametrize("act", ["nothing", "off", "off_on", "on_again_later", "retitle"])
@pytest.mark.parametrize("package", ["version0818", "version0819"])
@async_test
async def test_a_round_trip_through_a_released_version_keeps_the_latest_choice_and_one_run_a_day(tmp_path, released, package, act):
    home, clock = tmp_path / "home", TestClock("2026-01-05T07:00:00+09:00")
    cron = FakeCron(clock)
    async with make_env(home, clock=clock) as env:
        path = env.runtime.store.path
        desk = Desk(env, (await new_topic(env))[1], "artifact")
        finance_topic = (await new_topic(env))[1]
        finance(SimpleNamespace(store=desk.store, topic=finance_topic))
        seed(desk.store, finance_topic, "finance", old_id="ffffffffff")
        await desk.live("2026-01-06T12:00:00")
        assert desk.runs() == {"01-05": 2, "01-06": 2} and len(desk.cron.stored) == 2
        cron.stored = desk.cron.stored
    reset()

    old = OldPlugin(released[package], path, clock, cron)
    assert {r["id"] for r in old.store.all("SELECT id FROM daily_jobs")} == {OLD, "ffffffffff"}
    if act == "retitle":
        old.artifacts.patch("art_x", {"title": "바꾼 제목"})
    if act in ("off", "off_on"):
        old.artifacts.patch("art_x", {"daily": False})
    if act == "off_on":
        old.artifacts.patch("art_x", {"daily": True})
    await old.live(cron, clock, "2026-01-08T12:00:00")
    if act == "on_again_later":
        old.artifacts.patch("art_x", {"daily": False})
        old.artifacts.patch("art_x", {"daily": True})
    money = [day for day, text in old.sent if "어제 쓴 돈" in text]
    assert money == ["2026-01-07", "2026-01-08"]  # 옛 판도 하루 한 번 이어 돌렸다
    # 껐다 켜면 옛 판의 기본 시각 08:00(세계 시각으로 전날)이 된다
    assert len([1 for _, text in old.sent if "art_x" in text]) == (0 if act == "off" else 2)
    old.store.close()

    async with make_env(home, clock=clock) as env:  # 고장 2: 여기서 플러그인이 뜨지 않았다
        env.cron.stored = cron.stored
        store, service = env.runtime.store, env.runtime.service
        desk = SimpleNamespace(env=env, cron=env.cron, clock=clock, service=service, schedules=service.schedules, store=store)
        await Desk.tick(desk)
        await Desk.tick(desk)
        active = store.all("SELECT * FROM schedule_jobs WHERE artifact_id = 'art_x'")
        assert len(active) == (0 if act == "off" else 1) and service.artifacts.detail("art_x")["artifact"]["daily"] is (act != "off")
        assert len(env.cron.stored) == (1 if act == "off" else 2)
        if act == "retitle":
            assert store.scalar("SELECT prompt FROM daily_jobs WHERE artifact_id = 'art_x'").endswith("바꾼 제목")
        store.run("DELETE FROM messages WHERE text LIKE '[HEJO 매일 실행 %'")
        while clock.now() < seoul("2026-01-10T12:00:00"):
            await Desk.tick(desk)
            clock.advance(600)
        both = 1 if act == "off" else 2
        assert Desk.runs(desk) == {"01-09": both, "01-10": both}
        assert not store.all("PRAGMA foreign_key_check") and Desk.said(desk) == []
    reset()


@pytest.mark.parametrize("stage", ["begin_move", "create", "created", "resume"])
@async_test
async def test_going_back_in_the_middle_of_a_hand_over_loses_nothing(tmp_path, released, stage):
    home, clock = tmp_path / "home", TestClock("2026-01-05T07:00:00+09:00")
    async with make_env(home, clock=clock) as env:
        path = env.runtime.store.path
        desk = Desk(env, (await new_topic(env))[1], "finance")
        cut(desk.cron if stage in ("create", "resume") else desk.book, stage, after=True)
        with pytest.raises(Cut):
            desk.schedules.maker.step()
        cron = FakeCron(clock)
        cron.stored = desk.cron.stored
    reset()
    old = OldPlugin(released["version0819"], path, clock, cron)
    await old.live(cron, clock, "2026-01-06T12:00:00")
    assert [text for _, text in old.sent] == [f"[HEJO 매일 실행 {OLD}] 어제 쓴 돈을 정리해 줘"] * 2
    old.store.close()
    async with make_env(home, clock=clock) as env:
        env.cron.stored = cron.stored
        desk = SimpleNamespace(env=env, cron=env.cron, clock=clock, service=env.runtime.service,
                               schedules=env.runtime.service.schedules, store=env.runtime.store)
        desk.store.run("DELETE FROM messages WHERE text LIKE '[HEJO 매일 실행 %'")
        while clock.now() < seoul("2026-01-08T12:00:00"):
            await Desk.tick(desk)
            clock.advance(600)
        assert Desk.runs(desk) == {"01-07": 1, "01-08": 1}
        [row] = env.runtime.service.schedules.book.all_signals()
        assert row.draft["signal_prompt"] == "어제 쓴 돈을 정리해 줘" and row.state == "ready"
        assert sum(e.job.enabled for e in env.cron.stored.values()) == 1
    reset()


# -- 기동 때 맞추기 -----------------------------------------------------------------------------------------------------
@async_test
async def test_one_broken_reservation_does_not_keep_the_plugin_from_starting(tmp_path, caplog):
    home, clock = tmp_path / "home", TestClock("2026-01-05T07:00:00+09:00")
    async with make_env(home, clock=clock) as env:
        desk = Desk(env, (await new_topic(env))[1], "artifact")
        finance_topic = (await new_topic(env))[1]
        finance(SimpleNamespace(store=desk.store, topic=finance_topic))
        seed(desk.store, finance_topic, "finance", old_id="ffffffffff")
        await desk.tick()
        broken, stored = desk.row(), desk.cron.stored
        # 옛 판이 두 행의 차례를 넘겼고, 첫 행은 읽는 도중 오류가 난다
        desk.store.run("UPDATE daily_jobs SET due = ?", (ts("2026-01-06T09:00:00"),))
        desk.store.run("CREATE TRIGGER broken BEFORE UPDATE OF due ON schedule_jobs WHEN OLD.key = '" + broken.key + "' "
                       "BEGIN SELECT RAISE(ABORT, '비공개 할 일'); END")
    reset()
    caplog.set_level(logging.INFO, logger="hejo_app")
    async with make_env(home, clock=clock) as env:
        env.cron.stored = stored
        book = env.runtime.service.schedules.book
        assert (await env.get("/schedules")).status_code == 200
        assert book.by_key("daily:ffffffffff").due == ts("2026-01-06T09:00:00") and book.by_key(broken.key).due == broken.due
        assert broken.job_id in caplog.text and "비공개" not in caplog.text and "문서" not in caplog.text
        for _ in range(3):
            await env.runtime.service.schedules.tick()
        texts = [r["text"] for r in env.runtime.store.all("SELECT text FROM messages")]
        assert texts.count(RECONCILE_NOTICE) == 1
    reset()


@async_test
async def test_a_failure_of_the_whole_reconcile_is_only_logged(tmp_path, monkeypatch, caplog):
    monkeypatch.setattr(Book, "reconcile", lambda self: (_ for _ in ()).throw(RuntimeError("비공개")))
    async with make_env(tmp_path / "home") as env:
        assert (await env.get("/schedules")).status_code == 200
    assert "예약 맞추기 실패: RuntimeError" in caplog.messages


@async_test
async def test_one_failing_old_row_does_not_stop_the_others(hermes_home, monkeypatch, caplog):
    async with make_env(hermes_home, clock=TestClock("2026-01-05T08:55:00+09:00")) as env:
        desk = Desk(env, (await new_topic(env))[1], "finance")
        desk.cron.no_script = {"mira"}
        seed(desk.store, (await new_topic(env))[1], "artifact", old_id="aaaaaaaaaa")
        original = desk.service._insert_user_message

        def insert(topic_id, *args, **more):
            if topic_id == desk.topic:
                raise RuntimeError("비공개 할 일")
            return original(topic_id, *args, **more)

        monkeypatch.setattr(desk.service, "_insert_user_message", insert)
        desk.clock.advance(600)
        await desk.tick()
        assert desk.runs() == {"01-05": 1} and desk.old()["due"] == ts("2026-01-05T09:00:00") and "비공개" not in caplog.text
        monkeypatch.undo()
        await desk.tick()
        assert desk.runs() == {"01-05": 2}


def test_a_link_changed_by_the_old_screen_goes_back_to_the_approved_topic(tmp_path):
    store = Store(tmp_path / "db", TestClock())
    now = store.now_ts()
    store.run("INSERT INTO projects(id,name,kind,created_at,updated_at) VALUES ('p','금융','finance',?,?)", (now, now))
    for number, topic in enumerate(("t1", "t2"), 1):
        store.run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) VALUES (?,'p',?,'주제',?,?)", (topic, number, now, now))
    book = Book(store)
    book.begin("a", profile="mira", owner="head", name="가계부", topic_id="t1", signal="finance", due=now,
               draft={"schedule": "0 9 * * *", "signal_prompt": "정리"})
    book.created("a", "123456abcdef")
    book.ready("a")
    before = book.by_key("a")
    store.run("UPDATE schedule_jobs SET name = '옛 앱의 이름', topic_id = 't2' WHERE key = 'a'")
    assert book.reconcile() == [] and book.by_key("a") == before
    store.close()
