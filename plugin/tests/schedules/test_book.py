"""예약 연결 표(계약 10절 **예약**, 5절 **ScheduleLink**): 옛 DB와 옛 플러그인, 연결의 변화, 만들기 단계, 처리한 실행."""

from __future__ import annotations

import sqlite3
import threading

import pytest

from harness import TestClock
from hejo_app.schedules.book import Book, result_messages
from hejo_app.store import Store

T0 = "2026-01-01T00:00:00Z"
JOB = "a1b2c3d4e5f6"


@pytest.fixture
def book(tmp_path):
    store = Store(tmp_path / "hejo.db", TestClock())
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', '예시', ?, ?)", (T0, T0))
    for number, topic in enumerate(("t1", "t2"), start=1):
        add_topic(store.conn, topic, number)
    yield Book(store)
    store.close()


def add_topic(conn: sqlite3.Connection, topic: str, number: int) -> None:
    conn.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES (?, 'p', ?, '주제', ?, ?)",
                 (topic, number, T0, T0))


def begin(book: Book, key: str = "msg:1", *, owner: str = "chat", topic_id: str | None = "t1"):
    return book.begin(key, profile="mira", owner=owner, name="아침 정리", draft={"prompt": "정리해 줘"}, topic_id=topic_id)


def later(book: Book, seconds: int = 60) -> str:
    book.store.clock.advance(seconds)
    return book.store.now_ts()


def delete_topic(book: Book, topic: str) -> None:
    book.store.run("DELETE FROM topics WHERE id = ?", (topic,))


# -- 옛 DB와 옛 플러그인 --------------------------------------------------------------------------------------------------
def test_tables_are_added_to_an_older_database_without_touching_its_rows(tmp_path):
    path = tmp_path / "hejo.db"
    store = Store(path, TestClock())
    version = store.schema_version
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', '예시', ?, ?)", (T0, T0))
    add_topic(store.conn, "t1", 1)
    store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES ('d1', 't1', 'mira', '정리', ?)", (T0,))
    store.conn.executescript("DROP TABLE schedule_jobs; DROP TABLE schedule_results;")
    before = {table: [tuple(r) for r in store.all(f"SELECT * FROM {table}")] for table in ("projects", "topics", "daily_jobs", "meta")}
    store.close()

    store = Store(path, TestClock())
    assert store.schema_version == version == 4  # 계약 10절: 번호는 그대로
    assert {table: [tuple(r) for r in store.all(f"SELECT * FROM {table}")] for table in before} == before
    assert Book(store).put("mira", JOB, {"topic_id": "t1"}).link()["destination"] == "topic"
    store.close()


def test_an_older_plugin_writes_to_the_same_database(book):
    """0.8.14는 두 표를 모른 채 같은 DB를 연다. 그 코드가 하는 쓰기(외래 키를 켠 채 주제 만들기·지우기)가 막히지 않고 행도 남는다."""
    book.put("mira", JOB, {"name": "아침", "topic_id": "t1"})
    book.put("mira", "b1b2c3d4e5f6", {"name": "저녁", "topic_id": "t2"})
    book.record(profile="mira", run_key="r1", job_id=JOB, topic_id="t1", message_id="m1", name="아침", ok=True)
    book.record(profile="mira", run_key="r2", job_id="b1b2c3d4e5f6", topic_id="t2", message_id="m2", name="저녁", ok=True)
    old = sqlite3.connect(book.store.path, isolation_level=None)
    old.execute("PRAGMA foreign_keys = ON")
    add_topic(old, "t3", 3)
    old.execute("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES ('d1', 't3', 'mira', '정리', ?)", (T0,))
    old.execute("DELETE FROM topics WHERE id = 't1'")
    old.close()
    path = book.store.path
    book.store.close()
    store = Store(path, TestClock())
    again = Book(store)
    assert [r.link()["destination"] for r in again.links()] == ["lost", "topic"]
    assert not again.seen_run("mira", "r1") and again.seen_run("mira", "r2")  # 지운 대화의 처리 기록은 대화와 함께 지워진다
    assert store.all("PRAGMA foreign_key_check") == []
    store.close()


# -- 연결 --------------------------------------------------------------------------------------------------------------
def test_a_link_that_is_new_or_changed_starts_from_now(book):
    first = book.put("mira", JOB, {"name": "아침"})
    assert first.link() == {"profile": "mira", "job_id": JOB, "name": "아침", "destination": "none", "topic_id": None,
                            "pause_note": None, "paused_at": None, "seen_execution_id": None}
    assert (first.owner, first.state) == ("app", "ready")
    linked_at = later(book)
    linked = book.put("mira", JOB, {"topic_id": "t1"})
    assert (linked.topic_id, linked.since) == ("t1", linked_at)
    later(book)
    assert book.put("mira", JOB, {"topic_id": "t1", "name": "새 이름"}).since == linked_at  # 같은 대화를 다시 보내도 그대로
    assert book.put("mira", JOB, {"pause_note": "휴가"}).since == linked_at
    moved_at = later(book)
    assert book.put("mira", JOB, {"topic_id": "t2"}).since == moved_at
    book.put("mira", JOB, {"topic_id": None})
    again_at = later(book)
    assert book.put("mira", JOB, {"topic_id": "t2"}).since == again_at  # 끊었다가 다시 이으면 그 사이 실행은 넣지 않는다


def test_the_same_job_id_of_two_agents_are_two_links(book):
    book.put("mira", JOB, {"name": "가", "topic_id": "t1"})
    book.put("nova", JOB, {"name": "나"})
    assert {(r.profile, r.name, r.topic_id) for r in book.links()} == {("mira", "가", "t1"), ("nova", "나", None)}
    book.rename("mira", JOB, "다")
    assert [book.get(p, JOB).name for p in ("mira", "nova")] == ["다", "나"]


def test_a_deleted_topic_makes_the_link_lost(book):
    book.put("mira", JOB, {"topic_id": "t1"})
    assert [r.job_id for r in book.linked()] == [JOB]
    assert [r.job_id for r in book.in_topic("t1", "mira")] == [JOB] and book.in_topic("t1", "nova") == []
    delete_topic(book, "t1")
    row = book.get("mira", JOB)
    assert row.link()["destination"] == "lost" and row.link()["topic_id"] is None
    assert book.linked() == [] and book.orphans() == []  # 화면에서 만든 연결은 지울 대상이 아니다
    assert book.put("mira", JOB, {"name": "이름만"}).link()["destination"] == "lost"
    found_at = later(book)
    found = book.put("mira", JOB, {"topic_id": "t2"})
    assert found.link()["destination"] == "topic" and found.since == found_at
    delete_topic(book, "t2")
    assert book.put("mira", JOB, {"topic_id": None}).link()["destination"] == "none"


def test_only_untouched_chat_jobs_go_away_with_their_topic(book):
    """계약 6절 **대화를 지웠을 때**: 채팅이 만든 것만, 예약 화면에서 한 번이라도 고치면 제외."""
    for key, owner, job_id in (("msg:1", "chat", "1" * 12), ("msg:2", "head", "2" * 12), ("msg:3", "chat", "3" * 12)):
        begin(book, key, owner=owner)
        book.created(key, job_id)
        book.ready(key)
    book.put("mira", "3" * 12, {"seen_execution_id": "exec_1"})
    assert book.orphans() == []
    delete_topic(book, "t1")
    assert [r.key for r in book.orphans()] == ["msg:1"]
    book.drop("msg:1")
    assert [r.link()["destination"] for r in book.links()] == ["lost", "lost"]


def test_a_link_to_a_missing_topic_changes_nothing(book):
    book.put("mira", JOB, {"name": "아침", "topic_id": "t1"})
    with pytest.raises(sqlite3.IntegrityError):
        book.put("mira", JOB, {"name": "바뀜", "topic_id": "t9"})
    with pytest.raises(sqlite3.IntegrityError):
        book.put("nova", JOB, {"topic_id": "t9"})
    assert [(r.profile, r.name, r.topic_id) for r in book.links()] == [("mira", "아침", "t1")]


# -- 만들기 단계 --------------------------------------------------------------------------------------------------------
def test_the_same_key_begins_once(book):
    first = begin(book)
    assert (first.state, first.job_id, first.wants_topic, first.draft) == ("making", None, True, {"prompt": "정리해 줘"})
    later(book)
    again = book.begin("msg:1", profile="nova", owner="head", name="다른 이름", draft={}, topic_id="t2")
    assert again == first
    begin(book, "msg:2")  # 번호가 없는 행은 여러 개일 수 있다
    assert [r.key for r in book.unfinished()] == ["msg:1", "msg:2"] and book.links() == []


def test_making_ends_when_ready(book):
    begin(book)
    book.created("msg:1", JOB)
    assert book.get("mira", JOB).state == "created" and [r.key for r in book.unfinished()] == ["msg:1"]
    book.ready("msg:1")
    assert book.unfinished() == [] and book.by_key("msg:1").state == "ready"
    for step in (lambda: book.created("msg:none", JOB), lambda: book.ready("msg:none"), lambda: book.waiting("msg:none", "글")):
        step()  # 그사이 지워진 행은 조용히 지나간다
    assert [r.key for r in book.links()] == ["msg:1"]


def test_created_takes_over_what_the_screen_saved_first(book):
    """번호를 적기 전에 예약 화면이 같은 예약을 고쳤으면 그 값이 남는다."""
    begin(book)
    saved_at = later(book)
    book.put("mira", JOB, {"topic_id": "t2", "pause_note": "쉬는 중", "paused_at": T0, "seen_execution_id": "exec_1"})
    later(book)
    book.created("msg:1", JOB)
    (row,) = book.links()
    assert row.key == "msg:1" and row.state == "created" and row.draft == {"prompt": "정리해 줘"}
    assert (row.topic_id, row.since, row.pause_note, row.paused_at, row.seen_execution_id) == ("t2", saved_at, "쉬는 중", T0, "exec_1")
    assert row.owner == "app"  # 화면에서 고친 예약은 대화를 지워도 지우지 않는다
    book.created("msg:1", JOB)  # 다시 불러도 같다
    assert book.links() == [row]


def test_created_leaves_another_agents_job_alone(book):
    book.put("nova", JOB, {"name": "노바", "topic_id": "t2"})
    begin(book)
    book.created("msg:1", JOB)
    assert {(r.profile, r.topic_id, r.owner) for r in book.links()} == {("nova", "t2", "app"), ("mira", "t1", "chat")}


def test_the_waiting_note_goes_away_when_ready_but_a_users_note_stays(book):
    for key, job_id in (("msg:1", "1" * 12), ("msg:2", "2" * 12)):
        begin(book, key)
        book.created(key, job_id)
        book.waiting(key, "내일부터 시작해요")
    waiting = book.by_key("msg:1")
    assert (waiting.pause_note, waiting.paused_at, waiting.owner) == ("내일부터 시작해요", T0, "chat")
    assert waiting.draft["prompt"] == "정리해 줘"
    book.put("mira", "2" * 12, {"pause_note": "휴가"})
    later(book)
    for key in ("msg:1", "msg:2"):
        book.waiting(key, "내일부터 시작해요")  # 점검마다 다시 불려도 시각과 사용자의 글을 바꾸지 않는다
    assert book.by_key("msg:1").paused_at == T0 and book.by_key("msg:2").pause_note == "휴가"
    book.ready("msg:1")
    book.ready("msg:2")
    assert (book.by_key("msg:1").pause_note, book.by_key("msg:1").paused_at) == (None, None)
    assert book.by_key("msg:2").pause_note == "휴가"


def test_steps_join_the_callers_transaction(book):
    """옮기기는 옛 행 삭제와 번호 적기를 함께 되돌릴 수 있어야 한다."""
    begin(book)
    with pytest.raises(RuntimeError):
        with book.store.txn():
            book.created("msg:1", JOB)
            raise RuntimeError
    assert book.by_key("msg:1").state == "making" and book.links() == []


# -- 처리한 실행 --------------------------------------------------------------------------------------------------------
def record(book: Book, run_key: str = "r1", **changes) -> bool:
    return book.record(**{"profile": "mira", "run_key": run_key, "job_id": JOB, "topic_id": "t1", "message_id": "m1", "name": "아침",
                          "ok": True, **changes})


def test_a_run_is_recorded_once(book):
    assert not book.seen_run("mira", "r1")
    assert record(book) and book.seen_run("mira", "r1")
    assert not record(book, message_id="m2", ok=False)  # 두 번째는 부르는 쪽이 글을 넣지 않는다
    assert book.mark("m1") == {"profile": "mira", "job_id": JOB, "name": "아침", "ok": True} and book.mark("m2") is None
    assert record(book, profile="nova", message_id="m3")  # 다른 직원의 같은 번호는 다른 실행이다
    assert result_messages(book.store, "t1") == {"m1", "m3"}


def test_two_threads_recording_one_run_leave_one_winner(book):
    gate, won = threading.Barrier(2), []

    def work(message_id: str) -> None:
        gate.wait(5)
        if record(book, message_id=message_id):
            won.append(message_id)

    threads = [threading.Thread(target=work, args=(m,)) for m in ("m1", "m2")]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(5)
    assert len(won) == 1 and result_messages(book.store, "t1") == set(won)


def test_the_mark_keeps_the_name_and_outcome_of_that_time(book):
    book.put("mira", JOB, {"name": "아침", "topic_id": "t1"})
    record(book, ok=False)
    book.rename("mira", JOB, "저녁")
    book.drop(book.get("mira", JOB).key)
    assert book.mark("m1") == {"profile": "mira", "job_id": JOB, "name": "아침", "ok": False}


def test_a_silent_run_leaves_a_row_without_a_message(book):
    assert record(book, message_id=None)
    assert book.seen_run("mira", "r1") and result_messages(book.store, "t1") == set()


def test_deleting_the_message_keeps_the_run_and_deleting_the_topic_removes_it(book):
    book.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, created_at) "
                   "VALUES ('m1', 't1', 1, 'agent', 'mira', '결과', 'completed', ?)", (T0,))
    record(book)
    book.store.run("DELETE FROM messages WHERE id = 'm1'")
    assert book.seen_run("mira", "r1") and not record(book)
    delete_topic(book, "t1")
    assert not book.seen_run("mira", "r1") and book.mark("m1") is None


def test_a_note_saved_while_the_job_is_being_made_keeps_the_conversation(book):
    begin(book)
    book.put("mira", JOB, {"pause_note": "쉼"})
    book.created("msg:1", JOB)
    row = book.get("mira", JOB)
    assert (row.topic_id, row.wants_topic, row.pause_note) == ("t1", True, "쉼")
