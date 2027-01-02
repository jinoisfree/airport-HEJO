"""브라우저를 쓴 전달 표시(계약 6절 **헤드 브라우저 미리보기**, 10절 `deliveries.browser_used`).

보호하는 규칙: 전달의 `activity` 사건 중 `kind`가 `tool`이고 `key`가 `gen:`이 아니며(= `tool.start` 또는 시작 없이 온
`tool.complete`) 이름이 브라우저 도구(`browser_` 접두 또는 `hejo_secure_input`)인 사건이 오면 그 전달의 `browser_used`가 1이 된다.
`tool.generating`은 근거가 아니다. 표시는 답 메시지가 속한 본 전달(끼워 넣은 전달이 아님)에 한다. 조회는
`MemoryStore.preview_browser_used(topic_id, delivery_id, profile)`. 열은 스키마 번호를 올리지 않고 더한다.

도구 사건은 가짜 Hermes의 게이트웨이 프레임(`tool.generating`·`tool.start`·`tool.complete`)이 실제 `FrameTranslator`를 거쳐 엔진에
들어가는 경로로 넣는다. 조회·이행 단위 시험만 행을 직접 만든다.
"""

from __future__ import annotations

import sqlite3
from pathlib import Path
from typing import Any

import pytest

from fake_hermes import Complete, FakeHermes, Gate, Think, ToolEnd, ToolGenerating, ToolStart, Wait
from harness import TestClock, async_test, make_env, new_topic, wait_for
from hejo_app.constants import is_browser_tool
from hejo_app.head.memory_store import MemoryStore
from hejo_app.store import Store
from stage6_util import agent_replies, ok_message


# -- 공용 준비 ------------------------------------------------------------------------------------------------------
def _flag(env, delivery_id: str) -> int:
    return env.runtime.store.scalar("SELECT browser_used FROM deliveries WHERE id = ?", (delivery_id,))


def _used(env, topic_id: str, delivery_id: str, profile: str) -> bool:
    return MemoryStore(env.runtime.store).preview_browser_used(topic_id, delivery_id, profile)


async def _send(env, tid: str, text: str = "일", to: tuple[str, ...] = ("mira",), **extra: Any) -> list[str]:
    sent = await ok_message(env, tid, text=text, to=list(to), **extra)
    return [d["id"] for d in sent["deliveries"]]


async def _run_one(env, fake: FakeHermes, tid: str, *steps: Any) -> str:
    """mira에게 글 하나를 보내 그 턴을 `steps`대로 돌리고 끝까지 기다린다. 전달 id를 돌려준다."""
    fake.script("mira", *steps, Complete())
    (did,) = await _send(env, tid)
    await env.idle()
    return did


# -- 이름 규칙 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("name, expected", [
    ("browser_exec", True), ("browser_cdp", True), ("browser_snapshot", True), ("browser_vault", True), ("hejo_secure_input", True),
    ("web_search", False), ("hejo_browser", False), ("skill_view", False), ("browser", False), ("xbrowser_exec", False),
    ("Browser_exec", False), ("", False),
])
def test_browser_tool_names(name, expected):
    assert is_browser_tool(name) is expected


# -- 기록: 시작만 근거, 생성 중은 아님 --------------------------------------------------------------------------------
@async_test
async def test_generating_only_is_not_recorded_while_running_or_after_completion(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        gate = Gate()
        fake.script("mira", ToolGenerating("browser_exec"), Wait(gate), Complete())
        (did,) = await _send(env, tid)
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT COUNT(*) FROM message_activities WHERE name = 'browser_exec'") == 1)
        assert _flag(env, did) == 0 and not _used(env, tid, did, "mira")  # 답을 만드는 동안
        gate.open()
        await env.idle()
        assert _flag(env, did) == 0 and not _used(env, tid, did, "mira")  # 시작 없이 답이 끝난 뒤
        (reply,) = await agent_replies(env, tid)
        assert [x["name"] for x in reply["activities"]] == ["browser_exec"]  # 활동 기록은 그대로 남는다


@async_test
async def test_tool_start_is_recorded_and_stays_after_the_tool_and_reply_end(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        gate = Gate()
        fake.script("mira", ToolStart("t1", "browser_exec"), Wait(gate), ToolEnd("t1", "browser_exec", error="실패"), Complete())
        (did,) = await _send(env, tid)
        await wait_for(lambda: _flag(env, did) == 1)  # 시작한 순간(도구가 아직 수행 중)
        assert _used(env, tid, did, "mira")
        gate.open()
        await env.idle()
        assert _flag(env, did) == 1 and _used(env, tid, did, "mira")  # 도구가 실패하고 답이 끝나도 그대로


@async_test
async def test_complete_without_start_is_recorded(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        did = await _run_one(env, fake, tid, ToolEnd("t9", "browser_cdp"))
        assert _flag(env, did) == 1 and _used(env, tid, did, "mira")


@async_test
async def test_generating_then_start_of_the_same_name_is_recorded_and_keeps_one_activity_row(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        gate = Gate()
        fake.script("mira", ToolGenerating("browser_exec"), Wait(gate), ToolStart("t1", "browser_exec"),
                    ToolEnd("t1", "browser_exec"), Complete())
        (did,) = await _send(env, tid)
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT COUNT(*) FROM message_activities WHERE name = 'browser_exec'") == 1)
        assert _flag(env, did) == 0
        gate.open()
        await env.idle()
        assert _flag(env, did) == 1 and _used(env, tid, did, "mira")
        (reply,) = await agent_replies(env, tid)
        assert [(x["name"], x["state"]) for x in reply["activities"]] == [("browser_exec", "done")]


@async_test
async def test_secure_input_start_is_recorded(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        did = await _run_one(env, fake, tid, ToolStart("t1", "hejo_secure_input"))
        assert _flag(env, did) == 1 and _used(env, tid, did, "mira")


@pytest.mark.parametrize("name, activity_name", [
    ("web_search", "web_search"), ("hejo_browser", "tool"), ("skill_view", "skill_view"),
    ("browser", "tool"), ("xbrowser_exec", "tool"),
])
@async_test
async def test_non_browser_tool_start_is_not_recorded(hermes_home, name, activity_name):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        did = await _run_one(env, fake, tid, ToolStart("t1", name), ToolEnd("t1", name))
        assert _flag(env, did) == 0 and not _used(env, tid, did, "mira")
        (reply,) = await agent_replies(env, tid)
        assert [x["name"] for x in reply["activities"]] == [activity_name]


@async_test
async def test_skill_and_thinking_events_are_not_recorded(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        did = await _run_one(env, fake, tid, Think(), Think(kind="reasoning.available"),
                             ToolStart("s1", "skill_view"), ToolEnd("s1", "skill_view"))
        assert _flag(env, did) == 0
        kinds = {r["kind"] for r in env.runtime.store.all("SELECT kind FROM message_activities")}
        assert kinds == {"thinking", "skill"}


@async_test
async def test_skill_and_thinking_kinds_with_a_browser_like_name_are_not_recorded(hermes_home):
    """`kind`가 `skill`·`thinking`인 사건은 이름과 관계없이 기록하지 않는다(프레임 변환은 그런 사건을 만들지 않으므로 엔진에 직접 넣는다)."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        did = await _run_one(env, fake, tid)
        d = env.runtime.store.one("SELECT * FROM deliveries WHERE id = ?", (did,))
        reply_id = d["reply_message_id"]
        engine = env.runtime.engine
        engine._on_activity(d, reply_id, {"type": "activity", "key": "k1", "kind": "skill", "name": "browser_exec",
                                         "context": None, "state": "running"})
        engine._on_activity(d, reply_id, {"type": "activity", "key": "thinking", "kind": "thinking", "name": "browser_exec",
                                         "context": None, "state": "running"})
        assert _flag(env, did) == 0
        engine._on_activity(d, reply_id, {"type": "activity", "key": "k2", "kind": "tool", "name": "browser_exec",
                                         "context": None, "state": "running"})
        assert _flag(env, did) == 1  # 대조군: 같은 길로 넣은 도구 시작은 기록된다


@async_test
async def test_a_later_turn_without_browser_does_not_reset_and_does_not_inherit(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        first = await _run_one(env, fake, tid, ToolStart("t1", "browser_exec"), ToolEnd("t1", "browser_exec"),
                               ToolStart("t2", "web_search"), ToolEnd("t2", "web_search"))
        second = await _run_one(env, fake, tid, ToolStart("t3", "web_search"))
        assert (_flag(env, first), _flag(env, second)) == (1, 0)
        assert _used(env, tid, first, "mira") and not _used(env, tid, second, "mira")


# -- 격리: 다른 전달·프로필·주제 ----------------------------------------------------------------------------------------
@async_test
async def test_record_is_isolated_per_delivery_profile_and_topic(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira", "nova"), lead="mira")
        _, other_tid = await new_topic(env, members=("mira", "nova"), lead="mira", name="다른 프로젝트")
        fake.script("mira", ToolStart("t1", "browser_exec"), Complete())
        fake.script("nova", ToolStart("t2", "web_search"), Complete())
        d_mira, d_nova = await _send(env, tid, to=("mira", "nova"))
        await env.idle()
        fake.script("mira", Complete())
        (d_other,) = await _send(env, other_tid)
        await env.idle()
        assert (_flag(env, d_mira), _flag(env, d_nova), _flag(env, d_other)) == (1, 0, 0)
        assert _used(env, tid, d_mira, "mira")
        assert not _used(env, tid, d_nova, "nova")
        assert not _used(env, other_tid, d_other, "mira")
        # 브라우저를 쓴 전달이라도 주제·프로필이 맞지 않으면 거짓
        assert not _used(env, tid, d_mira, "nova")
        assert not _used(env, other_tid, d_mira, "mira")
        assert not _used(env, tid, d_nova, "mira")


# -- 끼워 넣기: 본 전달에 표시 -------------------------------------------------------------------------------------------
@async_test
async def test_browser_start_during_a_steer_marks_the_primary_delivery(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        gate = Gate()
        fake.script("mira", ToolStart("t1", "web_search"), Wait(gate), ToolStart("t2", "browser_exec"),
                    ToolEnd("t2", "browser_exec"), Complete())
        (primary,) = await _send(env, tid, text="a")
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT COUNT(*) FROM message_activities WHERE name = 'web_search'") == 1)
        (steered,) = await _send(env, tid, text="끼어들기", mode="steer")
        await wait_for(lambda: fake.calls_of("steer") != [])
        assert env.runtime.store.scalar("SELECT steer_of FROM deliveries WHERE id = ?", (steered,)) == primary
        gate.open()
        await env.idle()
        assert (_flag(env, primary), _flag(env, steered)) == (1, 0)
        assert _used(env, tid, primary, "mira") and not _used(env, tid, steered, "mira")
        (reply,) = await agent_replies(env, tid)  # 답 메시지는 본 전달의 것 하나다
        assert reply["delivery_id"] == primary
        assert [x["name"] for x in reply["activities"]] == ["web_search", "browser_exec"]


# -- 조회 ----------------------------------------------------------------------------------------------------------
def _seed_rows(store: Store) -> None:
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('proj_q', '조회', 't', 't')")
    for tid, flight in (("topic_q1", 1), ("topic_q2", 2)):
        store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES (?, 'proj_q', ?, '주제', 't', 't')",
                  (tid, flight))
        for profile in ("head", "mira"):
            store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at) VALUES (?, ?, ?, 't')",
                      (f"ts_{tid}_{profile}", tid, profile))
        store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) "
                  "VALUES (?, ?, 1, 'user', '질문', 'completed', 't')", (f"msg_{tid}", tid))


def _delivery(store: Store, did: str, tid: str, profile: str, used: int | None) -> None:
    if used is None:  # 기본값으로 둔다
        store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at) "
                  "VALUES (?, ?, ?, 'proj_q', ?, ?, 'done', 't')", (did, f"msg_{tid}", tid, profile, f"ts_{tid}_{profile}"))
    else:
        store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, browser_used) "
                  "VALUES (?, ?, ?, 'proj_q', ?, ?, 'done', 't', ?)", (did, f"msg_{tid}", tid, profile, f"ts_{tid}_{profile}", used))


def test_lookup_requires_topic_delivery_and_profile_to_all_match(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    try:
        _seed_rows(store)
        _delivery(store, "d_yes", "topic_q1", "head", 1)
        _delivery(store, "d_no", "topic_q1", "head", 0)
        _delivery(store, "d_default", "topic_q1", "head", None)
        _delivery(store, "d_other_topic", "topic_q2", "mira", 1)
        mem = MemoryStore(store)
        assert mem.preview_browser_used("topic_q1", "d_yes", "head") is True
        assert mem.preview_browser_used("topic_q1", "d_no", "head") is False
        assert mem.preview_browser_used("topic_q1", "d_default", "head") is False  # 기본값 0
        assert store.scalar("SELECT browser_used FROM deliveries WHERE id = 'd_default'") == 0
        assert mem.preview_browser_used("topic_q2", "d_yes", "head") is False      # 주제 다름
        assert mem.preview_browser_used("topic_q1", "d_yes", "mira") is False      # 프로필 다름
        assert mem.preview_browser_used("topic_q1", "d_other_topic", "mira") is False  # 전달은 있지만 주제 다름
        assert mem.preview_browser_used("topic_q1", "d_missing", "head") is False  # 행 없음
        assert mem.preview_browser_used("topic_q2", "d_other_topic", "mira") is True
    finally:
        store.close()


def test_new_database_has_the_column_with_default_zero(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    try:
        cols = {r["name"]: r for r in store.all("PRAGMA table_info(deliveries)")}
        col = cols["browser_used"]
        assert (col["type"], col["notnull"], col["dflt_value"]) == ("INTEGER", 1, "0")
    finally:
        store.close()


# -- 이행(AC-11) ----------------------------------------------------------------------------------------------------
def _make_database_without_the_column(path: Path) -> tuple[int, str, list[int]]:
    """지금 판의 DB를 만든 뒤 `browser_used` 열만 뺀 모양(이 기능 전의 판이 만든 DB)으로 되돌리고 전달 행을 넣는다."""
    store = Store(path, TestClock())
    version, epoch = store.schema_version, store.epoch
    versions = [r["version"] for r in store.all("SELECT version FROM schema_version ORDER BY version")]
    store.close()
    raw = sqlite3.connect(path)
    raw.execute("ALTER TABLE deliveries DROP COLUMN browser_used")
    assert "browser_used" not in {r[1] for r in raw.execute("PRAGMA table_info(deliveries)")}
    raw.execute("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('proj_old', '이전 판', 't', 't')")
    raw.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('topic_old', 'proj_old', 1, '주제', 't', 't')")
    raw.execute("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) VALUES ('ts_old', 'topic_old', 'head', 'hs', 't')")
    raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES ('msg_old', 'topic_old', 1, 'user', '질문', 'completed', 't')")
    raw.execute("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, finished_at, tokens) "
                "VALUES ('dlv_old', 'msg_old', 'topic_old', 'proj_old', 'head', 'ts_old', 'done', 't', '2026-01-01T00:00:00Z', 42)")
    raw.commit()
    raw.close()
    return version, epoch, versions


def test_database_without_the_column_gains_it_keeping_version_epoch_and_rows(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    version, epoch, versions = _make_database_without_the_column(path)
    before = {r[1] for r in sqlite3.connect(path).execute("PRAGMA table_info(deliveries)")}
    for _ in range(2):  # 다시 열어도 오류 없이 같다
        store = Store(path, TestClock())
        try:
            cols = {r["name"] for r in store.all("PRAGMA table_info(deliveries)")}
            assert cols - before == {"browser_used"}
            assert store.schema_version == version
            assert [r["version"] for r in store.all("SELECT version FROM schema_version ORDER BY version")] == versions
            assert store.epoch == epoch
            row = store.one("SELECT * FROM deliveries WHERE id = 'dlv_old'")
            assert (row["state"], row["finished_at"], row["tokens"], row["recipient_profile"], row["browser_used"]) == (
                "done", "2026-01-01T00:00:00Z", 42, "head", 0)
            assert MemoryStore(store).preview_browser_used("topic_old", "dlv_old", "head") is False
        finally:
            store.close()


# -- 영속(계획 검증 F7) ------------------------------------------------------------------------------------------------
@async_test
async def test_flags_survive_closing_and_reopening_the_store(hermes_home):
    home = hermes_home / "h"
    fake = FakeHermes.with_team()
    async with make_env(home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        browser = await _run_one(env, fake, tid, ToolStart("t1", "browser_exec"), ToolEnd("t1", "browser_exec"))
        plain = await _run_one(env, fake, tid, ToolStart("t2", "web_search"), ToolEnd("t2", "web_search"))
    async with make_env(home, fake=FakeHermes.with_team()) as env:
        assert _used(env, tid, browser, "mira") is True
        assert _used(env, tid, plain, "mira") is False
