"""0.8.18이 남긴 DB를 이 판이 바로 여는 길(계약 10절 **재시작과 전달**, 6절 **시크릿 대화**·**푸시 완료**).

옛 DB는 손으로 흉내 내지 않는다. 0.8.18의 코드를 Git 기록에서 임시 폴더에 풀고, 하위 프로세스에서 그 코드로 대화·기억·예약·개발 작업을
만든 뒤 답하는 중에 꺼지게 한다(`release_0818.py`). 시험마다 그 DB의 사본을 연다. 옛 행의 모양마다 무엇을 푸시 완료로 보는지는
`studio/test_push_confirmed.py`가, 다시 시작의 여러 경우는 `test_recovery.py`가 본다.
"""

from __future__ import annotations

import asyncio
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import time
from contextlib import asynccontextmanager, closing
from pathlib import Path
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Turn
from harness import TestClock, async_test, make_env, messages, run_counts, send, settle
from hejo_app import runtime
from hejo_app.constants import HEAD_GUIDE_GEN, HEAD_GUIDE_MARKER
from hejo_app.head.types import MemorySource
from hejo_app.runtime import build_runtime, db_path_for
from hejo_app.secret_sessions import SecretSessions
from hejo_app.studio.development import Caller

RELEASE = "b53e67f17224510469c6386dfd9a79188e7ecdb9"  # v0.8.18
TESTS = Path(__file__).resolve().parent
REPO = TESTS.parents[1]
DEV = Caller("local", frozenset({"dev"}))
# 0.8.18 뒤에 DB에 더한 것. 표는 열까지, 옛 표는 더한 열만 적는다.
ADDED = {
    "schedule_jobs": {"signal", "due", "artifact_id", "choice_only"},
    "topics": {"secret", "pin_order"},
    "messages": {"written_by", "preludes", "reply_part_of", "follow_input_id", "customer_card_id", "customer_card_disconnected"},
    "client_messages": {"customer_card_id"}, "stopped_follow_inputs": {"topic_session", "input_id"},
    "head_memory": {"zone"}, "studio_jobs": {"landed"},
    "secret_sessions": {"profile", "hermes_session_id", "deleted_at"},
    "topic_groups": {"id", "project_id", "code", "name", "name_key", "color_key", "position"},
    "topic_group_members": {"topic_id", "project_id", "group_id", "source"},
    "topic_group_state": {"project_id", "revision", "request_id", "state", "total", "processed", "assigned", "failed"},
    "topic_group_queue": {"topic_id", "project_id", "request_id", "title_digest"},
    "deliveries": {"choice_card_id"},
    "choice_cards": {"id", "profile", "ref", "revision", "topic_id", "message_id", "source", "job_id", "since", "payload", "state",
                     "selected_id", "created_at", "expires_at", "resolved_at"},
    "choice_duplicates": {"profile", "job_id", "source"},
    "studio_branches": {"branch_id", "server_id", "topic_id", "head", "lead", "data"},
}
JOB = "state, completed, push_state, last_push, landed, approval, decisions, revision"
GUIDE = "head_guide_sent_at, head_index_sent_at, head_recall, head_turn_no"


# -- 도우미 --------------------------------------------------------------------------------------------------------------
@pytest.fixture(scope="module")
def release(tmp_path_factory):
    """0.8.18의 코드를 풀고 `release_0818.py`를 그 코드로 돌리는 함수."""
    if subprocess.run(["git", "-C", str(REPO), "cat-file", "-e", RELEASE + "^{commit}"], capture_output=True).returncode:
        pytest.skip("0.8.18 커밋이 이 사본의 Git 기록에 없다")
    root = tmp_path_factory.mktemp("release-0818")
    packed = subprocess.run(["git", "-C", str(REPO), "archive", RELEASE, "plugin", "docs/api-examples"], check=True,
                            capture_output=True).stdout
    with tarfile.open(fileobj=io.BytesIO(packed)) as tar:
        tar.extractall(root / "code", filter="data")
    (root / "home").mkdir()

    def run(step: str, home: Path, *more: Path) -> dict:
        env = {"PATH": os.environ["PATH"], "HOME": str(root / "home"), "HERMES_HOME": str(home), "PYTHONDONTWRITEBYTECODE": "1"}
        done = subprocess.run([sys.executable, str(TESTS / "release_0818.py"), str(root / "code"), step, str(home), *map(str, more)],
                              check=True, capture_output=True, text=True, env=env, timeout=60)
        return json.loads(done.stdout.splitlines()[-1])

    return run


@pytest.fixture(scope="module")
def built(release, tmp_path_factory):
    """0.8.18이 답하는 중에 꺼지며 남긴 것. `home`은 그대로 두고 시험마다 사본을 연다."""
    home, repo = tmp_path_factory.mktemp("home-0818"), tmp_path_factory.mktemp("repo-0818")
    left = release("build", home, repo)
    return SimpleNamespace(**dict(left, home=home, repo=repo))


@pytest.fixture
def old(built, hermes_home):
    shutil.copytree(built.home / "hejo_app", hermes_home / "hejo_app")
    return built


def rows(path: Path, sql: str, params: tuple = ()) -> list[dict]:
    with closing(sqlite3.connect(path)) as db:
        db.row_factory = sqlite3.Row
        return [dict(r) for r in db.execute(sql, params)]


def shape(path: Path) -> tuple[dict[str, dict], dict[str, str]]:
    """(표 → 열 → 모양, 색인·트리거 → 정의)."""
    tables = {t["name"]: {c["name"]: (c["type"], c["notnull"], c["dflt_value"], c["pk"]) for c in rows(path, f"PRAGMA table_info({t['name']})")}
              for t in rows(path, "SELECT name FROM sqlite_master WHERE type = 'table'")}
    return tables, {r["name"]: r["sql"] for r in rows(path, "SELECT name, sql FROM sqlite_master WHERE type IN ('index', 'trigger')")}


def dump(path: Path) -> list[str]:
    with closing(sqlite3.connect(path)) as db:
        return list(db.iterdump())


def open_once(home: Path) -> None:
    """전달 복구만 뺀 시작 전체: 저장소, 헤드, 개발실. 복구는 도는 답이 있으므로 따로 본다."""
    fake = FakeHermes.with_team()
    rt = build_runtime(home, fake, fake, clock=TestClock(), recover=False)
    runtime._attach_local_studio(rt)
    asyncio.run(rt.shutdown())


class Rooms:
    """옛 작업들의 세션이 그대로 있는 Paseo 대역. 푸시를 준비했던 흐름은 그 커밋을 대상으로 보고하고 모두 올렸다고 말한다."""

    supports_compact = True

    def __init__(self, old):
        self.raws = {job["raw"]["planAgentId"]: json.loads(json.dumps(job["raw"])) for job in old.jobs.values()}
        for raw in self.raws.values():
            if raw["managedPush"]:
                raw["managedPush"]["state"] = "pushed"
                raw.update(phase="execute", pushTargets=[
                    {k: t[k] for k in ("repository", "remote", "branch", "commit")} for t in raw["managedPush"]["targets"]])

    def catalog(self):
        return [dict(id="model-example", label="Model Example", reasoning=[dict(id="medium", label="Medium")], default_reasoning="medium")]

    def tabs(self, workspace, *, include_archived=False):
        return [dict(id=workspace.removeprefix("ws_"), state="waiting", pending=0)] if include_archived else None

    def snapshot(self, session):
        return dict(exists=True, status="idle", model="model-example", reasoning="medium", usage={"used": 1, "max": 200000}, compacting=False)

    def timeline(self, session, limit=200):
        return []

    def pending_questions(self, session):
        return []

    def flow_state(self, session):
        return {"plugin": "running", "workflow": json.loads(json.dumps(self.raws[session]))}

    def flow_invoke(self, method, payload):
        assert method == "workflow.push-recheck", method           # 감시는 확인만 한다
        [raw] = [r for r in self.raws.values() if r["id"] == payload["id"]]
        return raw["managedPush"]


@asynccontextmanager
async def upgraded(home: Path, old, fake: FakeHermes | None = None):
    """이 판의 시작 경로 그대로 옛 DB를 열고 개발실까지 붙인다. Hermes에는 옛 세션이 남아 있다."""
    fake = fake or FakeHermes.with_team()
    fake.toolset_configured["hejo_head"] = True
    for session, profile in old.sessions.items():
        fake.bind_session(session, profile)
    async with make_env(home, fake=fake) as env:
        runtime._attach_local_studio(env.runtime)
        jobs = env.runtime.service.studio_jobs
        tool = SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private", branch="main", paths=("src",),
                               checkout=str(old.repo))
        clock = [time.time()]
        jobs.connector, jobs.targets, jobs.clock = Rooms(old), lambda: {"tool": tool}, lambda: clock[0]
        jobs._readiness = lambda: {"state": "ready", "message": "", "guide_url": None}
        env.runtime.service.studio_chat.loop = asyncio.get_running_loop()
        env.studio, env.studio_time = jobs, clock
        yield env


async def watch(env, cycles: int, every: float) -> None:
    """개발실의 감시를 `every`초 간격으로 돌린다. 한 주기는 원격을 하나만 읽는다(실제 간격은 5초, 읽지 못한 원격은 5분 쉰다)."""
    for _ in range(cycles):
        env.studio_time[0] += every
        await asyncio.to_thread(env.studio.tick)


def stored(env, old) -> dict[str, dict]:
    return {name: rows(env.runtime.store.path, f"SELECT {JOB} FROM studio_jobs WHERE job_id = ?", (job["job_id"],))[0]
            for name, job in old.jobs.items()}


def carried(before, after) -> None:
    """옛 응답의 값이 모두 그대로다. 이 판이 더한 키만 있을 수 있다."""
    assert [{k: new.get(k) for k in was} for was, new in zip(before, after, strict=True)] == before


# -- 표와 열 --------------------------------------------------------------------------------------------------------------
def test_upgraded_database_has_every_table_column_and_index_of_a_new_one(old, hermes_home, tmp_path):
    path = db_path_for(hermes_home)
    before, _ = shape(path)
    open_once(hermes_home)
    open_once(tmp_path / "new")
    (tables, objects), (new_tables, new_objects) = shape(path), shape(db_path_for(tmp_path / "new"))
    assert {t: set(c) - set(before.get(t, {})) for t, c in tables.items() if set(c) - set(before.get(t, {}))} == ADDED
    for table, columns in new_tables.items():
        assert {c: tables[table][c] for c in columns} == columns, table
    # 이 판이 쓰지 않게 된 열은 옛 DB에서 지우지 않는다. 표는 처음 쓸 때 만드는 것이 있어 더 있을 수 있다.
    assert {t: set(tables[t]) - set(c) for t, c in new_tables.items() if set(tables[t]) - set(c)} == {"studio_jobs": {"recommendation"}}
    assert {name: objects.get(name) for name in new_objects} == new_objects and "head_memory_zone_out" in objects
    versions = "SELECT version FROM schema_version ORDER BY version"
    assert rows(path, versions) == rows(db_path_for(tmp_path / "new"), versions) == [{"version": v} for v in (1, 2, 3, 4)]
    assert rows(path, "PRAGMA integrity_check") == [{"integrity_check": "ok"}] and not rows(path, "PRAGMA foreign_key_check")


def test_opening_changes_nothing_but_the_guide_marks_and_opening_twice_changes_nothing(old, hermes_home):
    path = db_path_for(hermes_home)
    columns = {table: ", ".join(c) for table, c in shape(path)[0].items()}

    def read() -> dict[str, list[dict]]:  # 옛 열만 본다
        return {t: sorted(rows(path, f"SELECT {c} FROM {t}"), key=repr) for t, c in columns.items()}

    before = read()
    assert len(before["studio_jobs"]) == 7 and all(before[t] for t in ("deliveries", "head_memory_sources", "schedule_jobs", "artifacts"))
    open_once(hermes_home)
    after = read()
    assert {t for t in before if after[t] != before[t]} == {"meta", "topic_sessions"}
    assert {r["key"]: r["value"] for r in after["meta"]} == (
        {r["key"]: r["value"] for r in before["meta"]} | {"head_guide_gen": str(HEAD_GUIDE_GEN)})
    assert rows(path, "SELECT DISTINCT secret FROM topics") == [{"secret": 0}]
    assert rows(path, "SELECT DISTINCT zone FROM head_memory") == [{"zone": ""}]
    assert rows(path, "SELECT DISTINCT written_by FROM messages") == [{"written_by": None}]  # 누가 썼는지 지어내지 않는다
    assert not rows(path, "SELECT id FROM messages WHERE customer_card_id IS NOT NULL OR follow_input_id IS NOT NULL "
                          "OR customer_card_disconnected <> 0")
    assert not rows(path, "SELECT customer_card_id FROM client_messages WHERE customer_card_id IS NOT NULL")
    assert not rows(path, "SELECT input_id FROM stopped_follow_inputs")
    assert rows(path, "SELECT DISTINCT landed FROM studio_jobs") == [{"landed": None}]
    assert rows(path, "SELECT DISTINCT signal, due, artifact_id, choice_only FROM schedule_jobs") == [
        {"signal": None, "due": None, "artifact_id": None, "choice_only": 0}]
    once = dump(path)
    open_once(hermes_home)
    assert dump(path) == once


# -- 대화와 기억 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_old_conversations_memories_artifacts_and_schedules_are_still_there(old, hermes_home):
    async with upgraded(hermes_home, old) as env:
        head = env.runtime.head
        for topic in (old.tower, old.plan):
            carried(old.messages[topic], await messages(env, topic))
        listed = await env.ok(await env.get(f"/projects/{old.project}/topics"))
        assert {t["id"]: "secret" in t for t in listed["items"]} == {old.tower: False, old.plan: False, old.busy: False}
        # 헤드가 읽는 길도 옛 주제를 시크릿으로 보고 숨기지 않는다.
        assert [head.mem.secret_topic(t) for t in (old.tower, old.plan, old.busy, old.lead_topic)] == [False] * 4
        assert [m.text for m in head.mem.messages(old.plan)] == [m["text"] for m in old.messages[old.plan]]
        [memory] = head.mem.items()
        assert (memory.id, memory.line, memory.body, memory.zone) == (old.memory, "출발은 월요일", "비행기는 오전", "")
        assert head.mem.sources(old.memory) == (MemorySource(old.plan, 1, 2, ("nova",)),)
        [artifact] = (await env.ok(await env.get("/artifacts")))["items"]
        assert (artifact["title"], artifact["topic_id"]) == ("일정", old.plan)
        schedule = env.runtime.service.schedules.book.get("nova", "job_morning")
        assert (schedule.name, schedule.topic_id) == ("아침 정리", old.plan)


@pytest.mark.parametrize("gen", ["10", "11", "13"], ids=["0.8.18", "instagram", "main"])
@async_test
async def test_guide_of_an_older_generation_is_sent_again_once(old, hermes_home, gen):
    """0.8.18은 10, 합치기 전 두 갈래는 11과 13을 적었다. 어느 것이든 새 안내가 옛 세션에 한 번 다시 붙는다."""
    path = db_path_for(hermes_home)
    with closing(sqlite3.connect(path)) as db:
        db.execute("UPDATE meta SET value = ? WHERE key = 'head_guide_gen'", (gen,))
        db.commit()
    [marked] = rows(path, "SELECT id FROM topic_sessions WHERE head_guide_sent_at IS NOT NULL")
    async with upgraded(hermes_home, old) as env:
        assert rows(path, f"SELECT DISTINCT {GUIDE} FROM topic_sessions") == [
            {"head_guide_sent_at": None, "head_index_sent_at": None, "head_recall": None, "head_turn_no": 0}]
        assert env.runtime.head.mem.guide_gen() == HEAD_GUIDE_GEN
        await env.idle()
        env.fake.calls.clear()
        for text in ("하나", "둘"):
            await send(env, old.tower, text, ["mira"])
            await env.idle()
        first, second = (call["context_block"] or "" for call in env.fake.calls_of("run_turn"))
        assert HEAD_GUIDE_MARKER in first and HEAD_GUIDE_MARKER not in second
        assert rows(path, "SELECT id FROM topic_sessions WHERE head_guide_sent_at IS NOT NULL") == [marked]


# -- 끝나지 않은 전달 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("step", ["before_open", "before_submit"])
@async_test
async def test_old_steer_saved_before_submit_runs_once_on_its_own(release, hermes_home, step):
    ids = release(step, hermes_home)
    path = db_path_for(hermes_home)
    [second] = rows(path, "SELECT * FROM deliveries WHERE id=?", (ids["second"],))
    assert second["started_at"] and second["steer_of"] == ids["first"]
    fake = FakeHermes.with_team()
    for row in rows(path, "SELECT hermes_session_id FROM topic_sessions WHERE hermes_session_id IS NOT NULL"):
        fake.bind_session(row["hermes_session_id"], "nova")
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert [c["delivery_id"] for c in env.fake.calls_of("run_turn")] == [ids["first"], ids["second"], ids["third"]]
        assert not env.fake.calls_of("steer") and run_counts(env) == [1, 1, 1]
        replies = rows(path, "SELECT reply_message_id FROM deliveries WHERE state='done' AND steer_of IS NULL")
        assert len({r["reply_message_id"] for r in replies}) == 3


@pytest.mark.parametrize("step", ["parent_only", "uploading"])
@async_test
async def test_old_steer_with_only_parent_received(release, hermes_home, step):
    ids = release(step, hermes_home)
    path = db_path_for(hermes_home)
    [session] = rows(path, "SELECT hermes_session_id AS id FROM topic_sessions WHERE profile='nova'")
    fake = FakeHermes.with_team()
    fake.bind_session(session["id"], "nova")
    fake._turns[ids["first"]] = Turn(fake._auto_events(session["id"], [Complete(text="첫 답")]))
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert [c["delivery_id"] for c in fake.calls_of("resume_turn")] == [ids["first"]]
        calls = [c["delivery_id"] for c in fake.calls_of("run_turn")]
        if step == "parent_only":
            assert calls == [ids["second"], ids["third"]]
        else:
            assert calls == [ids["third"]]
            [second] = rows(path, "SELECT * FROM deliveries WHERE id=?", (ids["second"],))
            assert (second["state"], second["steer_of"], second["error_code"]) == ("failed", ids["first"], "hermes_unavailable")
        assert not fake.calls_of("steer")


@async_test
async def test_old_steer_already_received_is_not_repeated_without_visible_text(old, hermes_home):
    """옛 판에서 첫 이벤트는 받았지만 화면에 보일 답 조각은 없는 경우. Hermes가 기록을 잃어도 끼워 넣기를 반복하지 않는다."""
    with closing(sqlite3.connect(db_path_for(hermes_home))) as db:
        db.execute("UPDATE messages SET text='' WHERE delivery_id=?", (old.deliveries["running"],))
        db.commit()
    async with upgraded(hermes_home, old) as env:
        await env.idle()
        assert not env.fake.calls_of("steer")
        assert old.deliveries["steered"] not in [c["delivery_id"] for c in env.fake.calls_of("run_turn")]


@pytest.mark.parametrize("known", [True, False], ids=["hermes_kept_answering", "hermes_forgot"])
@async_test
async def test_unfinished_deliveries_of_the_old_version_are_finished(old, hermes_home, caplog, known):
    """0.8.18은 끼워 넣은 글을 저장할 때 바로 `started_at`을 적었다. 그 행이 있어도 복구가 돌고, 이미 넣은 글을 다시 보내지 않는다."""
    path, ids = db_path_for(hermes_home), old.deliveries
    [steered] = rows(path, "SELECT state, steer_of, started_at FROM deliveries WHERE id = ?", (ids["steered"],))
    assert (steered["state"], steered["steer_of"]) == ("running", ids["running"]) and steered["started_at"]
    fake = FakeHermes.with_team()
    if known:
        [session] = rows(path, "SELECT s.hermes_session_id AS id FROM topic_sessions s JOIN deliveries d ON d.topic_session = s.id "
                               "WHERE d.id = ?", (ids["running"],))
        fake.bind_session(session["id"], "nova")
        fake._turns[ids["running"]] = Turn(fake._auto_events(session["id"], [Delta("찾는 중"), Complete(text="역 앞 숙소예요")]))
    async with upgraded(hermes_home, old, fake) as env:
        await env.idle()
        await settle(env)
        found = {r["id"]: r for r in rows(path, "SELECT * FROM deliveries")}
        assert {k: found[i]["state"] for k, i in ids.items()} == {"running": "done", "steered": "done", "queued": "done"}
        assert not rows(path, "SELECT id FROM messages WHERE state = 'streaming'")
        assert [c["text"] for c in fake.calls_of("run_turn")] == ([] if known else ["숙소를 찾아 줘"]) + ["식당도 찾아 줘"]
        assert run_counts(env) == ([1] if known else [1, 1]) and not fake.calls_of("steer")
        shown = [m["text"] for m in await messages(env, old.busy)]
        assert shown == ["숙소를 찾아 줘", "역 근처로", "역 앞 숙소예요" if known else "nova의 답: 숙소를 찾아 줘", "식당도 찾아 줘", "nova의 답: 식당도 찾아 줘"]
        # 옛 세션은 시크릿 장부에 없으므로 정리가 하나도 지우지 않는다.
        await SecretSessions(env.runtime.store, fake).tick()
        assert not fake.calls_of("delete_sessions") and not rows(path, "SELECT * FROM secret_sessions")
        assert "점검 실패" not in caplog.text


# -- 개발 작업 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_old_development_jobs_keep_their_state_while_the_remote_cannot_be_read(old, hermes_home, tmp_path):
    """흐름은 모두 올렸다고 말하지만 원격을 읽지 못한다. 끝난 작업은 완료로만 남고, 나머지는 그대로다."""
    subprocess.run(["git", "-C", str(old.repo), "config", "remote.origin.url", str(tmp_path / "gone.git")], check=True)
    async with upgraded(hermes_home, old) as env:
        before = stored(env, old)
        assert {n: (r["state"], r["push_state"], r["last_push"] is not None) for n, r in before.items()} == {
            "working": ("active", None, False), "pushed": ("completed", "pushed", True), "outside": ("completed", "pushed", True),
            "reopened": ("active", None, True), "unknown": ("active", "unknown", True), "unsent": ("active", None, True)}
        listed = await asyncio.to_thread(env.studio.command, DEV, dict(command="list", developer="dev"))
        assert {j["title"]: j["completed"] for j in listed["items"]} == {n: r["state"] == "completed" for n, r in before.items()}
        for name, job in old.jobs.items():
            shown = await asyncio.to_thread(env.studio.command, DEV, dict(command="status", job_id=job["job_id"]))
            assert shown["job"]["completed"] is (before[name]["state"] == "completed"), name
        await watch(env, 5, every=301)
        assert stored(env, old) == before
        topic = await env.ok(await env.get(f"/topics/{old.tower}"))
        assert (topic["dev_link"]["topic_id"], topic["dev_link"]["title"]) == (old.lead_topic, "글자 크기 고치기")
        assert not topic["dev_link"].get("landed")


@async_test
async def test_old_development_jobs_are_confirmed_from_the_remote(old, hermes_home, tmp_path):
    """같은 행을 원격을 읽을 수 있을 때 연다. 올라간 것만 확인되고, 다시 연 작업은 끝나지 않으며, 올라가지 않은 것은 그대로다."""
    bare, commit = tmp_path / "origin.git", old.jobs["unknown"]["raw"]["managedPush"]["targets"][0]["commit"]
    for command in (["clone", "-q", "--bare", str(old.repo), str(bare)], ["-C", str(bare), "update-ref", "refs/heads/main", commit],
                    ["-C", str(old.repo), "config", "remote.origin.url", str(bare)]):
        subprocess.run(["git", *command], check=True, capture_output=True)
    async with upgraded(hermes_home, old) as env:
        before = stored(env, old)
        await watch(env, 15, every=5)
        after = stored(env, old)
        assert {n: (r["state"], r["landed"] is not None) for n, r in after.items()} == {
            "working": ("active", False), "pushed": ("completed", True), "outside": ("completed", True), "reopened": ("active", True),
            "unknown": ("completed", True), "unsent": ("active", False)}
        assert json.loads(after["unknown"]["landed"])["commit"] == commit
        assert all(after[n][k] == before[n][k] for n in ("pushed", "outside", "reopened") for k in before[n] if k != "landed")


# -- 되돌리기 -------------------------------------------------------------------------------------------------------------
@async_test
async def test_old_version_opens_the_database_again_and_the_new_values_survive(old, release, hermes_home):
    """이 판이 쓴 DB를 0.8.18이 그대로 읽고 쓴다(`scripts/hermes/README.md`의 되돌리는 순서는 DB를 되돌리지 않는다). 다시 올려도 같다."""
    path = db_path_for(hermes_home)
    kept = ("SELECT id, written_by FROM messages WHERE written_by IS NOT NULL ORDER BY id", "SELECT id, zone FROM head_memory ORDER BY id",
            "SELECT job_id, landed FROM studio_jobs ORDER BY job_id", "SELECT * FROM secret_sessions")
    async with upgraded(hermes_home, old) as env:
        await env.idle()
        await send(env, old.plan, "새 판의 글", ["nova"])
        memory = env.runtime.head.mem.add(kind="decision", line="새 판의 기억", project_id=old.project, topic_id=old.plan,
                                          sources=(MemorySource(old.plan, 3, 3, ("nova",)),))
        env.runtime.head.mem.set_zone(memory.id, "out")
        await env.idle()
        talk = {t: await messages(env, t) for t in (old.tower, old.plan, old.busy)}
        listed = await asyncio.to_thread(env.studio.command, DEV, dict(command="list", developer="dev"))
        completed = {j["title"]: j["completed"] for j in listed["items"]}
    values = [rows(path, sql) for sql in kept]
    assert values[0] and {r["zone"] for r in values[1]} == {"", "out"}

    seen = await asyncio.to_thread(release, "reopen", hermes_home)
    for topic, was in talk.items():
        got = seen["messages"][topic][:len(was)]
        assert [(m["id"], m["seq"], m["text"], m["state"]) for m in got] == [(m["id"], m["seq"], m["text"], m["state"]) for m in was]
    assert set(seen["memories"]) == {"출발은 월요일", "새 판의 기억"} and seen["completed"] == completed
    assert [rows(path, sql) for sql in kept] == values                 # 옛 판이 새 열을 지우거나 고치지 않는다

    async with upgraded(hermes_home, old) as env:
        await env.idle()
        assert [m["text"] for m in await messages(env, old.plan)][-2:] == ["되돌린 판의 글", "nova의 답: 되돌린 판의 글"]
        assert env.runtime.head.mem.guide_gen() == HEAD_GUIDE_GEN
