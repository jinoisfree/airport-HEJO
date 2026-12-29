"""실제 SQLite에서 평가 도입 전후의 백업을 각각 복원한다."""

import sqlite3
from contextlib import closing

from fake_hermes import FakeHermes
from harness import TestClock
from hejo_app import ratings, store
from hejo_app.head.types import HeadState, MemorySource
from hejo_app.runtime import build_runtime, db_path_for
from seed import Seeder


def _legacy_rows(conn):
    tables = (
        "meta", "projects", "project_members", "topics", "topic_sessions", "messages",
        "deliveries", "head_memory", "head_memory_sources", "head_memory_history",
        "vault_audit", "vault_backup_policy",
    )
    return {table: conn.execute(f"SELECT * FROM {table} ORDER BY rowid").fetchall() for table in tables}


def _restore(backup, path):
    with closing(sqlite3.connect(path)) as target:
        backup.backup(target)
        assert target.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
        assert not target.execute("PRAGMA foreign_key_check").fetchall()


def test_schema_3_and_4_backups_restore_conversation_memory_and_ratings(hermes_home, monkeypatch):
    path = db_path_for(hermes_home)
    fake, clock = FakeHermes.with_team(), TestClock()
    with (
        closing(sqlite3.connect(hermes_home / "before.db")) as before,
        closing(sqlite3.connect(hermes_home / "after.db")) as after,
    ):
        with monkeypatch.context() as patch:
            patch.setattr(store, "SCHEMA_VERSION", 3)
            patch.setattr(store, "MIGRATIONS", [(n, sql) for n, sql in store.MIGRATIONS if n <= 3])
            rt = build_runtime(hermes_home, fake, fake, clock=clock, recover=False)  # 실제로는 4판으로 올린 뒤에만 복구가 돈다
            with closing(rt.store) as db:
                seed = Seeder(rt)
                seed.project("p", "출시", lead="mira", next_flight_no=2, members=[("mira", "Mira", "writer")],
                             customer_channel={"profile": "mira", "sources": ["instagram"]})
                seed.topic("t", "p", 1, "출시 일정")
                seed.session("s", "t", "mira", hermes_session_id="hs_demo", last_seen_seq=2)
                seed.user_message("q", "t", 1, "출시는 언제인가요?", ["mira"])
                seed.agent_message("a", "t", 2, "mira", "d", "월요일입니다.")
                seed.delivery("d", "q", "t", "p", "mira", "s", "done", "a")
                rt.head.mem.save_state(HeadState(profile="mira"))
                rt.head.mem.add(kind="decision", line="월요일 출시", project_id="p", topic_id="t",
                                sources=(MemorySource("t", 1, 2, ("mira",)),))
                db.vault_record("audit", "mira", "lock", "approved", "succeeded")
                db.run("INSERT INTO vault_backup_policy(profile, enabled) VALUES ('mira', 1)")
                original = _legacy_rows(db.conn)
                assert all(original.values())
                db.conn.backup(before)

        with closing(store.Store(path, clock)) as db:
            assert db.schema_version == 4
            assert _legacy_rows(db.conn) == original
            assert db.scalar("SELECT count(*) FROM answer_ratings") == 0
            ratings.set_rating(db, "a", "good")
            assert tuple(db.one("SELECT is_head, memory_ids FROM answer_ratings")) == (0, "[]")
            db.conn.backup(after)

        # 쓰기를 멈춘 뒤 이전 백업을 복원하면 평가 도입 전 상태로 돌아간다.
        _restore(before, path)
        with closing(sqlite3.connect(path)) as restored:
            restored.row_factory = sqlite3.Row
            assert _legacy_rows(restored) == original
            assert restored.execute("SELECT max(version) FROM schema_version").fetchone()[0] == 3
            assert not restored.execute("SELECT 1 FROM sqlite_master WHERE name='answer_ratings'").fetchone()
        with closing(store.Store(path, clock)) as db:
            assert _legacy_rows(db.conn) == original
            assert db.scalar("SELECT count(*) FROM answer_ratings") == 0

        _restore(after, path)
        with closing(store.Store(path, clock)) as db:
            assert _legacy_rows(db.conn) == original
            assert ratings.pending(db, "t", "mira") == (("a", 1, "good"),)
