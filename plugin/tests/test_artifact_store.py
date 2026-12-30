"""아티팩트 표를 기존 DB에 더하기와 대화·프로젝트 삭제 규칙(계약 10절)."""

import sqlite3

from harness import TestClock, async_test, make_env, new_topic
from hejo_app.artifacts.files import FileBlob
from hejo_app.artifacts.repo import ArtifactContext, NewVersion
from hejo_app.store import Store
from seed import Seeder

TABLES = ("artifact_requests", "artifact_collection_items", "artifact_collections", "artifact_repeats", "artifact_blobs", "artifact_versions", "artifacts")


def schema(path) -> list[tuple]:
    with sqlite3.connect(path) as db:
        return db.execute("SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type, name").fetchall()


def test_adds_to_an_existing_database_without_touching_its_rows(tmp_path):
    path = tmp_path / "hejo.db"
    store = Store(path, TestClock())
    seed_rows(store)
    version = store.scalar("PRAGMA user_version")
    # 이 기능이 없던 때의 DB로 되돌린다
    store.conn.executescript("DROP TRIGGER artifacts_topic_delete; ALTER TABLE topic_sessions DROP COLUMN artifact_guide_sent_at; "
                             "ALTER TABLE daily_jobs DROP COLUMN artifact_id;" + "".join(f"DROP TABLE {t};" for t in TABLES))
    before = {t: [tuple(r) for r in store.all(f"SELECT * FROM {t}")] for t in ("topics", "messages", "topic_sessions", "daily_jobs")}
    store.close()

    store = Store(path, TestClock())
    first = schema(path)
    assert store.scalar("PRAGMA user_version") == version
    for table, rows in before.items():
        assert [tuple(r)[:len(rows[0])] for r in store.all(f"SELECT * FROM {table}")] == rows, table
    assert store.scalar("SELECT artifact_guide_sent_at FROM topic_sessions") is None
    # 옛 플러그인의 SQL은 새 열을 몰라도 된다
    store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES ('j2', 't', 'mira', '소식', '2026-01-02T00:00:00Z')")
    assert store.scalar("SELECT artifact_id FROM daily_jobs WHERE id = 'j2'") is None
    store.close()
    Store(path, TestClock()).close()
    assert schema(path) == first


def seed_rows(store: Store) -> None:
    now = store.now_ts()
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', '여행', ?, ?)", (now, now))
    store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('t', 'p', 1, '주제', ?, ?)", (now, now))
    store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES ('m', 't', 1, 'user', '안녕', 'completed', ?)", (now,))
    store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at) VALUES ('s', 't', 'mira', ?)", (now,))
    store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES ('j', 't', 'mira', '날씨', '2026-01-02T00:00:00Z')")


def fill(env, topic_id: str) -> dict[str, str]:
    """고정한 것(파일)·그냥 둔 것·고정했지만 지운 것과 그 연결들. slug → id."""
    seed, repo = Seeder(env.runtime), env.runtime.service.artifacts
    seed.agent_message("msg_reply", topic_id, 50, "mira", None, "만들었어요")
    seed.user_message("msg_ask", topic_id, 51, "고쳐줘", ["mira"])
    blob = FileBlob("a.csv", "text/csv", b"a,b\n1,2\n")
    repo.record(topic_id=topic_id, profile="mira", message_id="msg_reply", items=[
        NewVersion("kept", "file", "남길 표", "", "", blob), NewVersion("loose", "document", "버릴 글", "", "본문"),
        NewVersion("binned", "document", "지운 글", "", "본문")])
    seed.agent_message("msg_again", topic_id, 52, "mira", None, "또 냈어요")
    repo.record(topic_id=topic_id, profile="mira", message_id="msg_again", items=[NewVersion("kept", "file", "남길 표", "", "", blob)])
    assert [r["version"] for r in repo.refs("msg_again")] == [1]
    ids = {r["slug"]: r["id"] for r in env.runtime.store.all("SELECT slug, id FROM artifacts")}
    collection = repo.create_collection({"name": "묶음"})["id"]
    repo.batch({"action": "pin", "ids": [ids["kept"], ids["binned"]]})
    repo.batch({"action": "trash", "ids": [ids["binned"]]})
    repo.batch({"action": "collect", "ids": list(ids.values()), "collection_id": collection})
    repo.patch(ids["kept"], {"daily": True})
    repo.add_request("msg_ask", topic_id, ArtifactContext("revise", ids["kept"], 1))
    return ids


def check_left(env, kept: str, *, protected: bool) -> None:
    store = env.runtime.store
    row = store.one("SELECT * FROM artifacts")
    assert (row["id"], row["topic_id"], row["protected"]) == (kept, None, int(protected))
    counts = {t: store.scalar(f"SELECT COUNT(*) FROM {t}") for t in TABLES}
    assert counts == {"artifacts": 1, "artifact_versions": 1, "artifact_repeats": 0, "artifact_blobs": 1, "artifact_collections": 1,
                      "artifact_collection_items": 1, "artifact_requests": 0}
    assert store.scalar("SELECT COUNT(*) FROM daily_jobs") == 0
    assert not store.all("SELECT * FROM schedule_jobs WHERE artifact_id IS NOT NULL OR topic_id IS NOT NULL")
    assert store.scalar("SELECT message_id FROM artifact_versions") is None
    assert store.all("PRAGMA foreign_key_check") == []
    detail = env.runtime.service.artifacts.detail(kept)
    assert detail["artifact"]["daily"] is False
    assert detail["revise_block"] == "topic_deleted" and detail["artifact"]["protected"] is protected
    assert env.runtime.service.artifacts.blob(kept, 1).data == b"a,b\n1,2\n"


@async_test
async def test_topic_delete_keeps_only_pinned_and_its_file(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        ids = fill(env, topic)
        await env.ok(await env.delete(f"/topics/{topic}"))
        check_left(env, ids["kept"], protected=False)


@async_test
async def test_project_delete_keeps_pinned_with_name_and_protection(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env, name="봄 여행")
        ids = fill(env, topic)
        env.runtime.store.run("INSERT INTO meta(key, value) VALUES (?, '1')", ("recall.topic." + topic,))
        response = await env.request("DELETE", f"/projects/{project}", query={"confirm": project})
        if response.status_code >= 400:
            response = await env.delete(f"/projects/{project}")
        assert response.status_code < 300, response.text
        check_left(env, ids["kept"], protected=True)
        artifact = env.runtime.service.artifacts.detail(ids["kept"])["artifact"]
        assert (artifact["project_id"], artifact["project_name"]) == (None, "봄 여행")
