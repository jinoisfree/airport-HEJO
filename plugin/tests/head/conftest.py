"""헤드 단위 시험의 공용 고정 장치: 임시 DB(`store`), 시계(`clock`), 실제 기억 저장소(`mem`), 대화를 심는 도우미(`seed`)."""

from __future__ import annotations

import json

import pytest

from harness import TestClock
from hejo_app.clock import format_ts
from hejo_app.store import Store


@pytest.fixture
def clock() -> TestClock:
    return TestClock()


@pytest.fixture
def store(tmp_path, clock) -> Store:
    s = Store(tmp_path / "hejo_app" / "hejo.db", clock)
    yield s
    s.close()


@pytest.fixture
def mem(store):
    from hejo_app.head.memory_store import MemoryStore

    return MemoryStore(store)


class Seed:
    """프로젝트·주제·끝난 대화 글을 DB에 직접 심는다(서비스 없이 헤드 모듈만 시험할 때)."""

    def __init__(self, store: Store, clock: TestClock):
        self.store, self.clock, self._n = store, clock, 0

    def _id(self, prefix: str) -> str:
        self._n += 1
        return f"{prefix}_{self._n:04d}"

    def project(self, name: str = "프로젝트", members: tuple[str, ...] = ("mira", "atlas"), *, kind: str = "general",
                lead: str | None = None) -> str:
        pid, now = self._id("p"), format_ts(self.clock.now())
        self.store.run("INSERT INTO projects(id, name, lead_profile, kind, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                       (pid, name, lead, kind, now, now))
        for m in members:
            self.store.run("INSERT INTO project_members(project_id, profile, display_name, joined_at) VALUES (?, ?, ?, ?)",
                           (pid, m, m, now))
        return pid

    def topic(self, project_id: str, title: str = "주제", *, archived: bool = False) -> str:
        tid, now = self._id("t"), format_ts(self.clock.now())
        no = int(self.store.scalar("SELECT COALESCE(MAX(flight_no), 0) + 1 FROM topics WHERE project_id = ?", (project_id,)))
        self.store.run("INSERT INTO topics(id, project_id, flight_no, title, archived, created_at, updated_at) "
                       "VALUES (?, ?, ?, ?, ?, ?, ?)", (tid, project_id, no, title, int(archived), now, now))
        return tid

    def _message(self, topic_id: str, kind: str, profile: str | None, recipients: list[str] | None, text: str, state: str) -> str:
        mid, now = self._id("m"), format_ts(self.clock.now())
        seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (topic_id,)))
        self.store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, recipients, created_at, completed_at, "
            "written_by) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (mid, topic_id, seq, kind, profile, text, state, json.dumps(recipients) if recipients is not None else None, now, now,
             "user" if kind == "user" else None))
        self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (now, topic_id))
        return mid

    def user(self, topic_id: str, text: str, to: list[str]) -> str:
        return self._message(topic_id, "user", None, to, text, "completed")

    def agent(self, topic_id: str, profile: str, text: str, *, state: str = "completed") -> str:
        return self._message(topic_id, "agent", profile, None, text, state)

    def session(self, topic_id: str, profile: str, hermes_session_id: str | None = None) -> str:
        sid, now = self._id("ts"), format_ts(self.clock.now())
        self.store.run("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) VALUES (?, ?, ?, ?, ?)",
                       (sid, topic_id, profile, hermes_session_id, now))
        return sid

    def delivery(self, message_id: str, topic_session_id: str, *, state: str = "running") -> str:
        did, now = self._id("d"), format_ts(self.clock.now())
        m = self.store.one("SELECT topic_id FROM messages WHERE id = ?", (message_id,))
        s = self.store.one("SELECT profile FROM topic_sessions WHERE id = ?", (topic_session_id,))
        pid = self.store.scalar("SELECT project_id FROM topics WHERE id = ?", (m["topic_id"],))
        self.store.run(
            "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, started_at) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", (did, message_id, m["topic_id"], pid, s["profile"], topic_session_id, state, now, now))
        return did

    def pending(self, topic_id: str, profile: str, kind: str = "approval", *, delivery_id: str = "", payload: dict | None = None,
                resolved_by: str | None = None, resolution: dict | None = None) -> str:
        """허락·질문 한 건. `resolved_by`를 주면 닫힌 것이다."""
        pid, now = self._id("pnd"), format_ts(self.clock.now())
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, payload, state, resolution, resolved_by, "
            "created_at, resolved_at) VALUES (?, ?, (SELECT project_id FROM topics WHERE id = ?), ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (pid, kind, topic_id, topic_id, delivery_id, profile, json.dumps(payload or {}),
             "resolved" if resolved_by else "pending", json.dumps(resolution) if resolution is not None else None, resolved_by,
             now, now if resolved_by else None))
        return pid


@pytest.fixture
def seed(store, clock) -> Seed:
    return Seed(store, clock)
