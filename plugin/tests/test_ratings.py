"""답 평가, 전달 당시 기억과 통지 순번, 임시 DB의 이전·복귀 시험."""

import json
from contextlib import closing

import pytest

from fake_hermes import FakeHermes
from harness import TestClock
from hejo_app import errors, ratings, store as store_mod
from hejo_app.head.types import HeadState, MemorySource
from hejo_app.runtime import build_runtime
from hejo_app.store import Store
from seed import Seeder


@pytest.fixture
def rt(hermes_home):
    fake = FakeHermes()
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())
    seed = Seeder(runtime)
    seed.project("p", "평가")
    seed.topic("t", "p", 1, "첫 주제")
    seed.topic("u", "p", 2, "다른 주제")
    seed.user_message("q", "t", 1, "질문", ["mira"])
    seed.agent_message("a", "t", 2, "mira", None, "첫 답")
    seed.agent_message("b", "t", 3, "atlas", None, "다른 직원")
    seed.agent_message("c", "u", 1, "mira", None, "다른 주제")
    yield runtime
    runtime.store.close()


def test_choice_changes_cancel_and_event_view(rt):
    store = rt.store
    answer = store.one("SELECT * FROM messages WHERE id='a'")
    for mid, value in (("q", "bad"), ("absent", "good"), ("a", True), ("b", "ok"), ("a", [])):
        with pytest.raises(errors.ApiError) as exc:
            ratings.set_rating(store, mid, value)
        assert (exc.value.status, exc.value.code) == (400, "invalid_value")
    assert store.scalar("SELECT count(*) FROM answer_ratings") == 0
    for grade in ("good", "neutral", "bad", None):
        assert ratings.set_rating(store, "a", grade) == {"rating": grade}
        assert rt.views.rated_message(answer)["rating"] == grade
        assert "rating" not in rt.views.message_by_id("a")
    assert ratings.pending(store, "t", "mira") == ()
    assert store.scalar("SELECT rated_at FROM answer_ratings") is None
    assert store.scalar("SELECT count(*) FROM events") == 0


def test_delivery_connection_preserved_across_changes_and_deleted_with_answer(rt):
    store = rt.store
    ratings.set_rating(store, "a", "bad")
    assert ratings.summary(store, rt.head)["head_without_memory"]["count"] == 0
    ratings.record_delivery(store, "a", True, ("mem_one",))
    ratings.record_delivery(store, "b", False, ())
    ratings.record_delivery(store, "c", True, ("mem_two",))
    assert ratings.pending(store, "t", "mira") == (("a", 1, "bad"),)
    for grade in (None, "good"):
        ratings.set_rating(store, "a", grade)
        assert json.loads(store.scalar("SELECT memory_ids FROM answer_ratings WHERE message_id='a'")) == ["mem_one"]
    assert json.loads(store.scalar("SELECT memory_ids FROM answer_ratings WHERE message_id='b'")) == []
    store.run("DELETE FROM messages WHERE id='a'")
    assert store.scalar("SELECT count(*) FROM answer_ratings") == 2
    store.run("DELETE FROM topics WHERE id='t'")
    assert [r[0] for r in store.all("SELECT message_id FROM answer_ratings")] == ["c"]


def test_recent_window_uses_last_change_and_same_value_is_idempotent(rt):
    store = rt.store
    ratings.set_rating(store, "a", "good")
    rt.clock.advance(90 * 86400)
    assert ratings.summary(store, rt.head)["overall"] == {"count": 1, "score": None}
    rt.clock.advance(1)
    ratings.set_rating(store, "a", "good")
    assert ratings.summary(store, rt.head)["overall"] == {"count": 0, "score": None}
    assert ratings.pending(store, "t", "mira") == (("a", 1, "good"),)
    ratings.set_rating(store, "a", "bad")
    assert ratings.summary(store, rt.head)["overall"]["count"] == 1


def test_score_threshold_is_independent_for_each_group(rt):
    store, seed = rt.store, Seeder(rt)
    for i in range(20):
        mid = f"answer_{i}"
        seed.agent_message(mid, "t", i + 4, "atlas" if i < 10 else "mira", None, "답")
        ratings.record_delivery(store, mid, True, ("mem_one",) if i < 10 else ())
        ratings.set_rating(store, mid, "good" if i < 10 else "bad")
        result = ratings.summary(store, rt.head)
        if i == 8:
            assert result["overall"] == result["head_with_memory"] == {"count": 9, "score": None}
            assert result["employees"] == [{"profile": "atlas", "count": 9, "score": None}]
        if i == 18:
            assert result["head_without_memory"] == {"count": 9, "score": None}
            assert result["employees"][1] == {"profile": "mira", "count": 9, "score": None}
    assert result["overall"] == {"count": 20, "score": 50}
    assert result["head_with_memory"] == {"count": 10, "score": 100}
    assert result["head_without_memory"] == {"count": 10, "score": 0}
    assert result["employees"] == [
        {"profile": "atlas", "count": 10, "score": 100}, {"profile": "mira", "count": 10, "score": 0},
    ]
    ratings.set_rating(store, "answer_0", "neutral")
    assert ratings.summary(store, rt.head)["overall"] == {"count": 20, "score": 47.5}
    ratings.set_rating(store, "answer_0", None)
    assert ratings.summary(store, rt.head)["head_with_memory"] == {"count": 9, "score": None}


def test_bad_memories_are_unique_read_only_and_rechecked(rt):
    store, mem = rt.store, rt.head.mem
    mem.save_state(HeadState(profile="mira"))
    item = mem.add(kind="decision", line="요약", body="비공개 본문", sources=(MemorySource("t", 1, 3, ("atlas",)),))
    for mid in ("a", "c"):
        ratings.record_delivery(store, mid, True, (item.id,))
        ratings.set_rating(store, mid, "bad")
    assert ratings.summary(store, rt.head)["bad_memories"] == [{"id": item.id, "line": "요약"}]
    assert mem.get(item.id) == item
    mem.set_scope("atlas", False)
    assert ratings.summary(store, rt.head)["bad_memories"] == []
    mem.set_scope("atlas", True)
    mem.delete(item.id)
    result = ratings.summary(store, rt.head)
    assert result["bad_memories"] == []
    assert result["head_with_memory"]["count"] == 2


def test_pending_scoped_revision_and_disable(rt):
    store = rt.store
    assert ratings.feedback(store) is True
    for mid in ("a", "b", "c"):
        ratings.set_rating(store, mid, "good")
    first = ratings.pending(store, "t", "mira")
    assert first == (("a", 1, "good"),)
    ratings.set_rating(store, "a", "bad")
    ratings.consume(store, first)
    latest = ratings.pending(store, "t", "mira")
    assert latest == (("a", 2, "bad"),)
    ratings.consume(store, latest)
    assert not ratings.pending(store, "t", "mira")
    assert ratings.pending(store, "t", "atlas") == (("b", 1, "good"),)
    assert ratings.pending(store, "u", "mira") == (("c", 1, "good"),)
    ratings.set_feedback(store, False)
    ratings.set_rating(store, "a", "neutral")
    assert not ratings.feedback(store)
    ratings.set_feedback(store, True)
    assert not ratings.pending(store, "t", "atlas")
    assert not ratings.pending(store, "u", "mira")
    assert not ratings.pending(store, "t", "mira")
    ratings.set_rating(store, "a", "good")
    assert ratings.pending(store, "t", "mira") == (("a", 4, "good"),)


def test_v3_upgrade_reopen_and_version_only_rollback(hermes_home, monkeypatch):
    path, clock = hermes_home / "hejo.db", TestClock()

    def schema(db):
        return dict(db.all("SELECT name, sql FROM sqlite_master WHERE type='table'"))

    def v3(patch):
        patch.setattr(store_mod, "SCHEMA_VERSION", 3)
        patch.setattr(store_mod, "MIGRATIONS", [(n, sql) for n, sql in store_mod.MIGRATIONS if n <= 3])

    with monkeypatch.context() as patch:
        v3(patch)
        with closing(Store(path, clock)) as db:
            db.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p','보존','t','t')")
            db.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('t','p',1,'주제','t','t')")
            db.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, state, text, created_at) "
                   "VALUES ('a','t',1,'agent','mira','completed','기존 답','t')")
            old_schema, epoch = schema(db), db.epoch
            assert db.schema_version == 3 and "answer_ratings" not in old_schema
    for i in range(2):
        with closing(Store(path, clock)) as db:
            current = schema(db)
            assert current.pop("answer_ratings")
            assert current == old_schema
            assert db.schema_version == 4 and db.epoch == epoch
            assert db.scalar("SELECT text FROM messages") == "기존 답"
            if i == 0:
                ratings.set_rating(db, "a", "good")
            else:
                assert ratings.pending(db, "t", "mira") == (("a", 1, "good"),)
                db.run("DELETE FROM schema_version WHERE version=4")
    with monkeypatch.context() as patch:
        v3(patch)
        with closing(Store(path, clock)) as db:
            assert db.schema_version == 3 and db.epoch == epoch
            assert db.scalar("SELECT text FROM messages") == "기존 답"
            assert db.scalar("SELECT rating FROM answer_ratings") == "good"
    with closing(Store(path, clock)) as db:
        assert db.schema_version == 4 and ratings.pending(db, "t", "mira") == (("a", 1, "good"),)
