"""헤드 주제와 개발 작업의 짝(계약 6절 **헤드 주제와의 짝**)의 서버 쪽. 가짜 연결부·가짜 대화, 실제 SQLite·임시 git 저장소.

보호하는 것: 1:1 짝과 풀리는 경로, 첫 전달의 확실한 실패와 결과 불명, 같은 글의 재시도, 화면 값과 갱신 알림, 고정 대상, 발주 멈춤
사유, 헤드의 메서드로 할 수 없는 것(시작 선택·질문 답·검토·푸시).
"""

import inspect
import json
import sqlite3
import threading
import time
from types import SimpleNamespace

import pytest

from harness import async_test
from hejo_app.errors import ApiError
from hejo_app.studio.development import JobService, headlink
from hejo_app.studio.development import lead as leads
from hejo_app.studio.development.basesync import REASONS
from hejo_app.studio.paseo import PaseoUnavailable
from test_development_lead import (  # noqa: F401 (env는 fixture)
    CHOICE, FOLLOW, LEAD, ME, Chat, Native, create, denied, designate, env, git, managed, order, origin, push_plugin, raw_view,
    reported, run, send_commit, status,
)
from test_ship import room

SERVER = ME.server_id
HOME = "helper"                 # 헤드 프로필
HEAD = "head_topic_a"
OTHER = "head_topic_b"
QUESTION = dict(id="q1", kind="question", title="어떤 형식?", actions=[], questions=[
    dict(question="출력 형식은?", header="형식", options=[dict(label="표"), dict(label="그래프")])])


class HeadChat(Chat):
    """첫 전달의 실패 모양을 고르는 대화. fail: open(주제를 못 엶), rejected(서비스가 거절), lost(글 없이 시간 초과),
    stored(글은 저장되고 시간 초과). delivered는 글의 보낸 쪽 id로 답하고 blind면 읽지 못한다.
    delivery는 마지막 지시에 대한 팀장의 답이다: done(끝남), open(대기·실행), none(그 글이 없음), down(읽지 못함)."""

    def __init__(self, clock):
        super().__init__(clock)
        self.delivery = "done"
        self.fail = None
        self.blind = False
        self.checks = []

    def open(self, developer, title, key):
        if self.fail == "open":
            raise TimeoutError("open")
        return super().open(developer, title, key)

    def send(self, topic_id, developer, text, client_message_id, *, written_by="system"):
        if self.fail == "rejected":
            raise ApiError(409, "conflict", "거절", {})
        if self.fail == "lost":
            raise TimeoutError("lost")
        super().send(topic_id, developer, text, client_message_id, written_by=written_by)
        if self.fail == "stored":
            raise TimeoutError("late answer")

    def delivered(self, topic_id, client_message_id):
        self.checks.append((topic_id, client_message_id))
        if self.blind:
            raise TimeoutError("down")
        return client_message_id in self.ids

    def delivery_open(self, topic_id, client_message_id):
        if self.delivery == "down":
            raise TimeoutError("down")
        if self.delivery == "none" or client_message_id not in self.ids:
            return None
        last = [s[3] for s in self.sent if s[0] == topic_id and leads.HEAD_MARK in s[2]][-1:]
        return self.delivery == "open" and last == [client_message_id]        # 앞선 지시에는 이미 답했다


@pytest.fixture
def dev(env):  # noqa: F811
    """팀장이 지정됐고 대상 public(airport-HEJO)이 있는 개발 작업 서비스."""
    env.targets["public"] = SimpleNamespace(key="public", repository="example-public-repository", visibility="public",
                                            branch="main", paths=("src",), checkout=str(env.repo))
    env.chat = HeadChat(env.clock)
    env.told, env.seen, env.bases, env.base_error = [], [], [], None

    def notify(head_topic_id):
        # 잠금 밖·커밋 뒤에 불린다: 다른 연결이 바로 쓸 수 있고 이미 바뀐 값이 보인다.
        assert not env.service._locks
        with sqlite3.connect(env.service.db_path, timeout=0.1) as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("ROLLBACK")
        env.told.append(head_topic_id)
        env.seen.append(values(env, head_topic_id))                           # 그때 화면에 보이는 값

    def base_sync(target, busy):
        env.bases.append((target.key, busy))
        if env.base_error is not None:
            raise env.base_error
        return "current"

    env.options = dict(chat=env.chat, notify=notify, base_sync=base_sync)
    env.service = env.make(**env.options)
    designate(env)
    return env


def start(env, head=HEAD, origin="msg_1", title="표 만들기", instruction="표를 만들어 주세요", begin=False):
    """begin은 head_start의 start다. 이 파일은 사용자가 시작 카드로 고르는 개발을 보고, 저절로 시작은 test_autostart.py가 본다."""
    return env.service.head_start(SERVER, head_profile=HOME, head_topic_id=head, origin_key=origin, title=title,
                                  instruction=instruction, start=begin)


def tell(env, head=HEAD, origin="msg_2", instruction="색도 넣어 주세요", topic=None):
    return env.service.head_tell(SERVER, head_profile=HOME, head_topic_id=head, origin_key=origin,
                                 instruction=instruction, topic_id=topic)


def listed(env, head=HEAD):
    return env.service.head_jobs(SERVER, head)


def rows(env):
    with sqlite3.connect(env.service.db_path) as db:
        db.row_factory = sqlite3.Row
        return [dict(r) for r in db.execute("SELECT * FROM studio_jobs ORDER BY rowid")]


def store(env):
    """채팅 저장소의 연결 대역(같은 DB의 다른 연결)."""
    db = sqlite3.connect(env.service.db_path)
    db.row_factory = sqlite3.Row
    return db


def shown(env, head=HEAD):
    db = store(env)
    try:
        return JobService.head_view(db, head)
    finally:
        db.close()


def values(env, head=HEAD):
    found = shown(env, head)
    return None if found is None else {k: found[k] for k in ("attention", "stage", "status", "hold")}


def waits(env):
    db = store(env)
    try:
        return JobService.head_waits(db)
    finally:
        db.close()


def job_of(env, topic="topic_1"):
    [row] = [r for r in rows(env) if r["topic_id"] == topic]
    return status(env, row)["job"]


def place(env, job, **changes):
    """팀장이 고정된 대상으로 발주한다."""
    return order(env, job, **dict(dict(target="public", beneficiary=None), **changes))


def building(env, **changes):
    env.connector.raw = raw_view("ses_example_1", env.repo, **dict(dict(startChoice=CHOICE, phase="execute"), **changes))


def together(*calls):
    """동시에 부르고 (값 또는 ApiError)를 부른 순서로 돌려준다."""
    gate, out = threading.Barrier(len(calls)), [None] * len(calls)

    def work(index, fn):
        gate.wait()
        try:
            out[index] = fn()
        except Exception as exc:
            out[index] = exc

    threads = [threading.Thread(target=work, args=item) for item in enumerate(calls)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(30)
    assert not any(t.is_alive() for t in threads)
    return out


# ---- AC-01 시작 ----

def test_start_makes_one_lead_job_with_one_delivery_and_pairs_it(dev):
    result = start(dev)
    assert result == {"topic_id": "topic_1", "title": "표 만들기", "created": True, "start": None}
    [row] = rows(dev)
    assert (row["mode"], row["lead"], row["developer"], row["beneficiary"], row["target"]) == \
        ("lead", LEAD, LEAD, HOME, "public")
    assert row["head_topic_id"] == HEAD and row["head_origin"] == "msg_1" and row["started"] == 1
    [(topic, profile, text, _)] = dev.chat.sent
    assert topic == "topic_1" and profile == LEAD and text.startswith(leads.lead_guide())
    assert text.endswith(f"{leads.HEAD_MARK}\n표를 만들어 주세요")            # 헤드가 대신 쓴 글로 보인다
    assert dev.connector.native == []
    assert start(dev) == result and len(rows(dev)) == 1 and len(dev.chat.sent) == 1        # 같은 글의 재시도
    assert dev.told == [HEAD]
    [item] = listed(dev)
    assert item == {"topic_id": "topic_1", "title": "표 만들기", "state": "waiting", "attention": None, "stage": "intake",
                    "status": "boarding", "hold": None, "updated_at": row["updated_at"], "linked": True, "ended": False}


def test_start_is_refused_when_the_head_topic_is_already_paired(dev):
    start(dev)
    denied(409, start, dev, origin="msg_2", title="다른 일")
    denied(409, start, dev, instruction="다른 내용")                          # 같은 글, 다른 내용
    denied(409, start, dev, title="다른 제목")
    assert len(rows(dev)) == 1 and len(dev.chat.sent) == 1


@pytest.mark.parametrize("fail, code", [("open", 503), ("rejected", 409)])
def test_definite_first_delivery_failure_unpairs_and_only_the_same_request_resumes(dev, fail, code):
    dev.chat.fail = fail
    denied(code, start, dev)
    [row] = rows(dev)
    assert row["head_topic_id"] is None and row["started"] == 0 and shown(dev) is None
    assert listed(dev) == [] and listed(dev, OTHER) == []
    dev.chat.fail = None
    if row["topic_id"] is not None:
        denied(404, tell, dev, topic=row["topic_id"])
    denied(409, start, dev, instruction="다른 내용")
    assert start(dev)["topic_id"] == "topic_1"
    assert len(rows(dev)) == 1 and rows(dev)[0]["head_topic_id"] == HEAD and len(dev.chat.sent) == 1


def test_new_message_after_definite_failure_makes_a_new_job(dev):
    dev.chat.fail = "rejected"
    denied(409, start, dev)
    dev.chat.fail = None
    start(dev, origin="msg_2")
    first, second = rows(dev)
    assert first["head_topic_id"] is None and second["head_topic_id"] == HEAD
    denied(409, start, dev)                                                   # 앞 요청은 이제 짝을 차지할 수 없다
    assert len(listed(dev)) == 1 and len(rows(dev)) == 2


def test_stored_message_counts_as_success_despite_the_exception(dev):
    dev.chat.fail = "stored"
    assert start(dev)["topic_id"] == "topic_1"
    assert rows(dev)[0]["started"] == 1 and len(rows(dev)) == 1
    dev.chat.fail = None
    start(dev)
    assert len(dev.chat.sent) == 1


@pytest.mark.parametrize("follow", ["tell", "list", "retry"])
def test_timeout_keeps_the_pair_and_a_late_message_continues_the_same_job(dev, follow):
    dev.chat.fail = "lost"
    denied(503, start, dev)
    [row] = rows(dev)
    assert row["head_topic_id"] == HEAD and row["started"] == 0
    dev.chat.fail = None
    denied(409, start, dev, origin="msg_2")                                   # 두 번째 작업이 생기지 않는다
    denied(503, tell, dev)                                                    # 120초 안에는 뒤늦은 저장을 기다린다
    assert [i["linked"] for i in listed(dev)] == [True] and rows(dev)[0]["started"] == 0
    if follow != "retry":
        [(topic, message_id)] = set(dev.chat.checks)
        assert topic == "topic_1"
        dev.chat.ids.add(message_id)                                          # 글이 뒤늦게 저장됐다
        dev.clock[0] += 500                                                   # 늦게 확인해도 있으면 이어 간다
    if follow == "tell":
        assert tell(dev, origin="msg_3")["topic_id"] == "topic_1" and len(dev.chat.sent) == 1
    elif follow == "list":
        assert listed(dev)[0]["linked"] is True
    else:
        assert start(dev)["topic_id"] == "topic_1" and len(dev.chat.sent) == 1
    [row] = rows(dev)
    assert row["started"] == 1 and row["head_topic_id"] == HEAD


@pytest.mark.parametrize("follow", ["tell", "list"])
def test_missing_message_unpairs_only_after_the_wait(dev, follow):
    dev.chat.fail = "lost"
    denied(503, start, dev)
    dev.chat.fail = None
    dev.clock[0] += 119
    assert listed(dev)[0]["linked"] is True
    dev.clock[0] += 1
    dev.told.clear()
    if follow == "tell":
        assert denied(409, tell, dev).message == "개발 시작이 전달되지 않았습니다. 다시 시작하세요"
    else:
        assert listed(dev) == []
    assert rows(dev)[0]["head_topic_id"] is None and dev.told == [HEAD]
    start(dev, origin="msg_9")
    assert len(rows(dev)) == 2


@pytest.mark.parametrize("fail", ["lost", "rejected"])
def test_unreadable_delivery_check_keeps_the_pair(dev, fail):
    dev.chat.fail, dev.chat.blind = fail, True
    denied(503, start, dev)
    dev.clock[0] += 1000
    denied(503, tell, dev)
    denied(503, listed, dev)
    assert rows(dev)[0]["head_topic_id"] == HEAD


# ---- AC-02 이어서 지시 ----

def test_tell_delivers_once_to_the_paired_lead(dev):
    start(dev)
    assert tell(dev) == {"topic_id": "topic_1", "title": "표 만들기", "reopened": False}
    assert tell(dev)["reopened"] is False
    assert [s[:3] for s in dev.chat.sent[1:]] == [("topic_1", LEAD, f"{leads.HEAD_MARK}\n색도 넣어 주세요")]
    assert dev.connector.sent == []                                           # Paseo 세션이 아니라 팀장에게 간다
    denied(409, tell, dev, instruction="다른 내용")
    denied(409, start, dev, origin="msg_2")                                   # 같은 글의 두 번째 개발 쓰기
    denied(409, tell, dev, origin="msg_1")                                    # dev_start를 쓴 글
    assert len(dev.chat.sent) == 2 and rows(dev)[0]["head_origin"] == "msg_2"


def test_the_head_is_the_writer_of_its_start_and_tell(dev):
    """헤드의 시작과 지시는 다시 보내도, 완료된 작업을 다시 열어도 head다. 같은 작업에 사용자가 개발실에서 쓴 글은 user다."""
    dev.chat.fail = "rejected"
    denied(409, start, dev)
    dev.chat.fail = None
    start(dev)
    dev.chat.fail = "lost"
    denied(503, tell, dev)
    dev.chat.fail = None
    tell(dev)
    assert dev.chat.writers == ["head", "head"]
    run(dev, job_of(dev), "message", "req_user", text="제가 직접 씁니다")
    run(dev, job_of(dev), "complete", "req_done")
    assert tell(dev, origin="msg_3")["reopened"] is True
    assert dev.chat.writers == ["head", "head", "user", "head"] and len(dev.chat.sent) == 4


def test_the_ending_notice_is_written_by_the_server(paseo):
    topic = ended(paseo)
    paseo.service.tick()
    assert [w for w, s in zip(paseo.chat.writers, paseo.chat.sent) if s[2].startswith(leads.RELAY_PREFIX)] \
        == ["system"] * len(paseo.chat.ended) and len(paseo.chat.ended) == 1
    assert paseo.chat.sent[-1][0] == topic


def test_tell_reopens_a_completed_job_once(dev):
    start(dev)
    run(dev, job_of(dev), "complete", "req_done")
    assert shown(dev) is None                                                 # 푸시 없이 완료 처리: 화면에 없다
    assert [i["linked"] for i in listed(dev)] == [True]
    assert tell(dev)["reopened"] is True and tell(dev)["reopened"] is True
    assert job_of(dev)["state"] == "waiting" and len(dev.chat.sent) == 2
    assert shown(dev)["topic_id"] == "topic_1"
    assert rows(dev)[0]["decisions"].count("reopened") == 1 and json.loads(rows(dev)[0]["decisions"])["reopened"] == 1


def test_tell_retry_after_a_failed_send_sends_once(dev):
    start(dev)
    dev.chat.fail = "lost"
    denied(503, tell, dev)
    dev.chat.fail = None
    denied(409, tell, dev, instruction="다른 내용")
    tell(dev)
    tell(dev)
    assert len(dev.chat.sent) == 2


def test_tell_adopts_an_unpaired_public_job(dev):
    job = create(dev, target="public")
    assert rows(dev)[0]["head_topic_id"] is None                              # 개발실 작업은 스스로 짝이 되지 않는다
    [item] = listed(dev)
    assert item["linked"] is False and item["topic_id"] == job["topic_id"]
    denied(409, tell, dev)                                                    # 짝이 없으면 어느 작업인지 있어야 한다
    assert tell(dev, topic=job["topic_id"])["topic_id"] == job["topic_id"]
    assert rows(dev)[0]["head_topic_id"] == HEAD and len(dev.chat.sent) == 2
    assert listed(dev)[0]["linked"] is True and listed(dev, OTHER) == [] and dev.told == [HEAD]


def test_tell_refuses_other_jobs(dev):
    start(dev)
    free = create(dev, target="public")
    denied(409, tell, dev, topic=free["topic_id"])                            # 짝이 있는 주제에서 다른 작업
    denied(409, tell, dev, head=OTHER, topic="topic_1")                       # 다른 헤드 주제의 짝
    private = create(dev, request_id="req_private")
    denied(409, tell, dev, head=OTHER, topic=private["topic_id"])             # public이 아닌 대상
    denied(404, tell, dev, head=OTHER, topic="topic_missing")
    run(dev, free, "archive", "req_arch")
    denied(409, tell, dev, head=OTHER, topic=free["topic_id"])
    gone = create(dev, request_id="req_gone", target="public")
    run(dev, gone, "cancel", "req_cancel")
    denied(409, tell, dev, head=OTHER, topic=gone["topic_id"])
    assert [r["head_topic_id"] for r in rows(dev)] == [HEAD, None, None, None] and len(dev.chat.sent) == 4


def test_candidates_are_the_recent_started_public_lead_jobs(dev):
    for index in range(32):
        dev.clock[0] += 1
        create(dev, request_id=f"req_{index}", target="public", title=f"일 {index}")
    create(dev, request_id="req_private")
    found = listed(dev)
    assert [i["title"] for i in found] == [f"일 {n}" for n in range(31, 1, -1)]


# ---- AC-04 준비 안 됨 ----

def test_start_without_lead_or_readiness_creates_nothing(dev):
    dev.ready[0] = "daemon_stopped"
    assert denied(503, start, dev).details == {"reason": "daemon_stopped"}
    dev.ready[0] = "ready"
    dev.admin.names.pop(LEAD)
    denied(403, start, dev)
    assert rows(dev) == [] and dev.chat.opened == [] and dev.told == []
    dev.admin.names[LEAD] = "개발팀장"
    start(dev)                                                                # 거절된 요청은 같은 글로 다시 할 수 있다
    assert len(rows(dev)) == 1


# ---- AC-05 1:1 ----

def outcomes(found):
    assert all(isinstance(f, (dict, ApiError)) for f in found), found
    return sorted("ok" if isinstance(f, dict) else str(f.status) for f in found)


@pytest.mark.parametrize("attempt", range(5))
def test_one_head_topic_never_gets_two_jobs_concurrently(dev, attempt):
    a, b = (create(dev, request_id=f"req_{n}", target="public") for n in "ab")
    sent = len(dev.chat.sent)
    found = together(lambda: start(dev, origin="m1"), lambda: start(dev, origin="m2"),
                     lambda: tell(dev, origin="m3", topic=a["topic_id"]),
                     lambda: tell(dev, origin="m4", topic=b["topic_id"]))
    assert outcomes(found) == ["409", "409", "409", "ok"]
    assert [r["head_topic_id"] for r in rows(dev)].count(HEAD) == 1 and len(dev.chat.sent) == sent + 1


@pytest.mark.parametrize("attempt", range(5))
def test_one_job_never_gets_two_head_topics_concurrently(dev, attempt):
    job = create(dev, target="public")
    found = together(lambda: tell(dev, HEAD, "m1", topic=job["topic_id"]),
                     lambda: tell(dev, OTHER, "m2", topic=job["topic_id"]))
    assert outcomes(found) == ["409", "ok"]
    winner = HEAD if isinstance(found[0], dict) else OTHER
    assert rows(dev)[0]["head_topic_id"] == winner and len(dev.chat.sent) == 2


def test_same_request_sent_twice_at_once_makes_one_job(dev):
    found = together(lambda: start(dev), lambda: start(dev))
    assert found[0] == found[1] == {"topic_id": "topic_1", "title": "표 만들기", "created": True, "start": None}
    assert len(rows(dev)) == 1 and len(dev.chat.sent) == 1


def test_storage_refuses_a_duplicate_live_pair(dev):
    start(dev)
    job = create(dev, target="public")
    with sqlite3.connect(dev.service.db_path) as db:
        with pytest.raises(sqlite3.IntegrityError):
            db.execute("UPDATE studio_jobs SET head_topic_id=? WHERE job_id=?", (HEAD, job["job_id"]))


def deleted(env, job):
    """작업 삭제(topic_delete.commit_delete의 작업 쪽). 잠금 아래에서 확인한 행을 돌려준다."""
    with sqlite3.connect(env.service.db_path) as db:
        db.execute("CREATE TABLE IF NOT EXISTS studio_chat_topics (key TEXT PRIMARY KEY, topic_id TEXT)")
        db.execute("INSERT INTO studio_chat_topics VALUES (?, ?)", (f"{SERVER}:{job['job_id']}", job["topic_id"]))
    with env.service.delete_guard(ME, job_id=job["job_id"], revision=None, request_id="req_del") as guard:
        db = store(env)
        with db:
            env.service.delete_in_transaction(db, guard)
        db.close()
    return guard


def unlinked(env, name, value):
    db = store(env)
    with db:
        getattr(JobService, name)(db, value)
    db.close()


@pytest.mark.parametrize("path", ["archive", "paseo", "cancel", "delete", "topic", "project"])
def test_every_unpairing_path_frees_the_head_topic(dev, path):
    """AC-05·AC-19: 풀린 뒤 새로 시작할 수 있고 주기 감시가 오류를 내지 않는다."""
    start(dev)
    job = job_of(dev)
    if path == "paseo":
        place(dev, job)
        job = job_of(dev)
    dev.told.clear()
    if path in ("archive", "cancel"):
        run(dev, job, path, "req_end")
    elif path == "paseo":
        dev.connector.archived_of = lambda targets: dict.fromkeys(targets, True)
        dev.service.tick()
        del dev.connector.archived_of
    elif path == "delete":
        assert deleted(dev, job)["head_topic_id"] == HEAD
    elif path == "topic":
        unlinked(dev, "unlink_head", HEAD)
    else:
        with sqlite3.connect(dev.service.db_path) as db:
            db.execute("CREATE TABLE topics (id TEXT PRIMARY KEY, project_id TEXT)")
            db.executemany("INSERT INTO topics VALUES (?, ?)", [(HEAD, "prj_1"), (OTHER, "prj_2")])
        unlinked(dev, "unlink_head_project", "prj_2")
        assert shown(dev) is not None                                         # 다른 프로젝트의 짝은 그대로다
        unlinked(dev, "unlink_head_project", "prj_1")
    # 채팅 저장소의 연결로 도는 셋은 조립이 알린다.
    assert dev.told == ([HEAD] if path in ("archive", "paseo", "cancel") else [])
    assert shown(dev) is None and waits(dev) == []
    ticks = []
    real = dev.service._tick_job
    dev.service._tick_job = lambda *key: ticks.append(real(*key)) or 0        # 예외면 기록이 남지 않는다
    dev.service.tick()
    # 취소된 작업과 보관된 작업은 보지 않는다.
    assert len(ticks) == len([r for r in rows(dev) if r["state"] != "cancelled" and not r["archived"]])
    if path in ("topic", "project"):
        assert [i["linked"] for i in listed(dev)] == [False]                  # 작업은 남아 다시 후보다
        assert tell(dev, OTHER, "msg_5", topic="topic_1")["topic_id"] == "topic_1"
        assert shown(dev, OTHER)["topic_id"] == "topic_1"
    start(dev, origin="msg_new")
    assert shown(dev) is not None


def test_unarchive_does_not_restore_the_pair(dev):
    start(dev)
    run(dev, job_of(dev), "archive", "req_a")
    [row] = rows(dev)
    run(dev, status(dev, row)["job"], "unarchive", "req_u")
    assert shown(dev) is None and [i["linked"] for i in listed(dev)] == [False]


def test_static_methods_do_nothing_without_the_table_or_column():
    db = sqlite3.connect(":memory:")
    for schema in (None, "CREATE TABLE studio_jobs (job_id TEXT)", "CREATE TABLE topics (id TEXT, project_id TEXT)"):
        if schema:
            db.execute(schema)
        assert JobService.head_view(db, HEAD) is None and JobService.head_waits(db) == []
        assert JobService.head_live(db) == set()
        assert JobService.unlink_head(db, HEAD) is None and JobService.unlink_head_project(db, "prj_1") == []


# ---- AC-07 소식은 화면 값으로만 ----

def test_tick_records_changes_and_tells_the_head_topic_once_per_change(dev):
    start(dev)
    dev.service.tick()
    dev.told.clear()
    before = rows(dev)[0]
    place(dev, job_of(dev))
    assert dev.told == [HEAD] and shown(dev)["title"] == "엑셀 분석 도구"          # 발주가 제목을 바꿨다
    dev.told.clear()
    dev.service.tick()                                                        # 시작 선택 대기
    assert values(dev) == {"attention": "start", "stage": "plan", "status": "paging", "hold": None}
    assert waits(dev) == [HEAD] and dev.told == [HEAD]
    revision, updated = rows(dev)[0]["revision"], rows(dev)[0]["updated_at"]
    dev.clock[0] += 60
    dev.service.tick()
    assert dev.told == [HEAD]                                                 # 값이 그대로면 알리지 않는다
    building(dev)
    dev.service.tick()
    dev.service.tick()
    assert values(dev) == {"attention": None, "stage": "build", "status": "boarding", "hold": None}
    assert waits(dev) == [] and dev.told == [HEAD, HEAD]
    after = rows(dev)[0]
    assert after["revision"] == revision == before["revision"] and after["updated_at"] == updated
    [item] = listed(dev)
    assert (item["attention"], item["stage"], item["status"]) == (None, "build", "boarding")
    # 헤드 주제로 가는 글은 없다. 팀장 대화로 가는 진행 알림은 그대로다.
    assert {s[0] for s in dev.chat.sent} == {"topic_1"} and HEAD not in dev.chat.logs


def test_tick_keeps_the_last_value_when_paseo_is_unreadable(dev):
    start(dev)
    place(dev, job_of(dev))
    dev.service.tick()
    kept = values(dev)
    dev.told.clear()
    dev.connector.down = True
    dev.service.tick()
    dev.connector.down, dev.connector.fail_pending = False, True
    building(dev)
    dev.service.tick()
    assert values(dev) == kept and dev.told == []


def test_notify_failure_does_not_stop_the_work(dev):
    def broken(head_topic_id):
        raise RuntimeError("down")

    dev.service = dev.make(**dict(dev.options, notify=broken))
    assert start(dev)["topic_id"] == "topic_1"
    dev.service = dev.make(**dict(dev.options, notify=None, base_sync=None))
    place(dev, job_of(dev))
    dev.service.tick()
    assert values(dev)["attention"] == "start"


# ---- AC-08 할 수 없는 것 ----

def test_head_methods_cannot_decide_for_the_user(dev):
    assert {n for n in dir(JobService) if "head" in n and not n.startswith("_")} == \
        {"head_jobs", "head_live", "head_start", "head_tell", "head_view", "head_waits", "unlink_head",
         "unlink_head_project", "head_close"}
    assert set(inspect.signature(JobService.head_close).parameters) == \
        {"self", "server_id", "head_topic_id", "origin_key", "topic_id", "force", "allowed"}
    assert set(inspect.signature(JobService.head_start).parameters) == \
        {"self", "server_id", "head_profile", "head_topic_id", "origin_key", "title", "instruction", "start"}
    assert set(inspect.signature(JobService.head_tell).parameters) == \
        {"self", "server_id", "head_profile", "head_topic_id", "origin_key", "instruction", "topic_id"}
    start(dev)
    place(dev, job_of(dev))
    dev.connector.pending = [dict(QUESTION)]
    dev.service.tick()
    before = rows(dev)[0]
    tell(dev, instruction="단독개발로 시작하고 질문에는 표라고 답하고 푸시도 승인해")
    after = rows(dev)[0]
    assert dev.connector.invokes == [] and dev.connector.pending == [QUESTION] and dev.connector.sent == []
    assert dev.chat.sent[-1][0] == "topic_1"
    assert {k for k in after if after[k] != before[k]} <= {"commands", "revision", "updated_at", "head_origin", "relays",
                                                          "decisions"}
    noted, was = json.loads(after["decisions"]), json.loads(before["decisions"])
    assert {k for k in noted if noted[k] != was.get(k)} == {"told", "links"}    # 결정 기록이 아니라 이번 지시의 기록만 는다
    assert values(dev)["attention"] == "question"


# ---- AC-10 화면 값 ----

# 원격에서 확인하고 푸시 완료로 적은 작업 행의 값.
LANDED = dict(state="completed", push_state="pushed", last_push=dict(commit="a" * 40),
              landed=dict(target="public", repository="0" * 64, remote="origin", address_sha256="0" * 64, branch="main",
                          commit="a" * 40))


def mark_landed(env, where="1=1", *params):
    with sqlite3.connect(env.service.db_path) as db:
        db.execute(f"UPDATE studio_jobs SET state='completed', push_state='pushed', last_push=?, landed=? WHERE {where}",
                   (json.dumps(LANDED["last_push"]), json.dumps(LANDED["landed"]), *params))


def saved(attention=None, stage="build", failed=False, **row):
    return dict(dict(state="active", push_state=None, archived=0, head_hold=None,
                     head_view=dict(attention=attention, stage=stage, failed=failed)), **row)


@pytest.mark.parametrize("row, expected", [
    (saved(head_view=None), (None, "intake", "boarding", None)),
    (saved(), (None, "build", "boarding", None)),
    (saved("start", "plan"), ("start", "plan", "paging", None)),
    (saved("review", "review", head_hold="base_dirty"), ("review", "review", "paging", "base_dirty")),   # paging이 먼저
    (saved(head_hold="not_ready"), (None, "build", "delayed", "not_ready")),
    (saved(failed=True), (None, "build", "delayed", None)),
    (saved("push", "push", **LANDED), (None, "landed", "departed", None)),
    (saved("push", "push", **{k: json.dumps(v) if isinstance(v, dict) else v for k, v in LANDED.items()}),
     (None, "landed", "departed", None)),                                                   # 풀지 않은 행도 같다
    (saved(**dict(LANDED, landed=None)), None),                                             # 원격에서 확인한 기록이 없다
    (saved(**dict(LANDED, landed={k: v for k, v in LANDED["landed"].items() if k != "address_sha256"})), None),  # 어디서 봤는지 모른다
    (saved(**dict(LANDED, last_push=dict(commit="b" * 40))), None),                         # 다른 커밋을 확인한 기록이다
    (saved(**dict(LANDED, push_state=None)), None),                                         # 다시 열고 손으로 완료했다
    (saved(**dict(LANDED, state="active")), (None, "build", "boarding", None)),             # completed가 아니면 반영이 아니다
    (saved("nonsense", "nowhere"), (None, "intake", "boarding", None)),
    (saved(state="completed"), None),
    (saved(state="cancelled"), None),
    (saved(archived=1), None),
    (None, None),
])
def test_view_rules(row, expected):
    found = headlink.view(row)
    assert found == (None if expected is None else dict(zip(("attention", "stage", "status", "hold"), expected)))


@pytest.mark.parametrize("changes, pending, status_, expected", [
    ({}, [], "idle", ("start", "plan", "paging")),
    ({}, [QUESTION], "idle", ("question", "plan", "paging")),
    ({}, [], "running", (None, "plan", "boarding")),
    (dict(startChoice=CHOICE, phase="execute"), [], "running", (None, "build", "boarding")),
    (dict(startChoice=CHOICE, phase="execute"), [QUESTION], "idle", ("question", "build", "paging")),
    (dict(startChoice=CHOICE, phase="execute", followUp=dict(FOLLOW, stage="blocked", hash="h1", waiting=True)), [], "idle",
     ("review", "review", "paging")),
    (dict(startChoice=CHOICE, phase="execute"), [], "error", (None, "build", "delayed")),
])
def test_watched_stages(dev, changes, pending, status_, expected):
    start(dev)
    place(dev, job_of(dev))
    dev.connector.raw = raw_view("ses_example_1", dev.repo, **changes)
    dev.connector.pending, dev.connector.status = pending, status_
    dev.service.tick()
    found = values(dev)
    assert (found["attention"], found["stage"], found["status"]) == expected


def test_reading_view_never_touches_paseo_or_chat(dev):
    start(dev)
    place(dev, job_of(dev))
    dev.service.tick()

    class Untouched:
        def __getattribute__(self, name):
            raise AssertionError(name)

    dev.service.connector = dev.service.chat = Untouched()
    row = shown(dev)
    assert set(row) == {"job_id", "topic_id", "title", "lead", "attention", "stage", "status", "hold"}
    assert row["lead"] == LEAD and row["job_id"] == rows(dev)[0]["job_id"] and waits(dev) == [HEAD]


# ---- AC-16 고정 대상 ----

def test_paired_job_orders_only_to_public(dev):
    start(dev)
    job = job_of(dev)
    denied(403, order, dev, job, target="tool")
    assert dev.connector.native == [] and rows(dev)[0]["head_hold"] is None and rows(dev)[0]["target"] == "public"
    place(dev, job)
    assert len(dev.connector.native) == 1 and dev.bases == [("public", False)]


def test_unpaired_devroom_job_keeps_the_leads_choice(dev):
    job = create(dev, target="public")
    order(dev, job, target="tool")
    assert rows(dev)[0]["target"] == "tool" and dev.bases == []               # 확인은 public 발주에만 있다


def test_start_is_refused_when_public_is_not_in_the_policy(dev):
    dev.targets.pop("public")
    denied(403, start, dev)
    assert rows(dev) == [] and dev.chat.opened == []


# ---- 거절 표시(details["head"]): 헤드 도구가 까닭을 가른다 ----

FORBIDDEN = ("forbidden", "개발실 권한이 없습니다.")
UNAVAILABLE = ("studio_unavailable", "개발실 연결을 확인하세요.")


def undesignate(env):
    with sqlite3.connect(env.service.db_path) as db:
        db.execute("DELETE FROM studio_leads")


def unchatted(env):
    env.service = env.make(**dict(env.options, chat=None))


@pytest.mark.parametrize("spoil, code, words, mark", [
    (undesignate, 403, FORBIDDEN, "no_lead"),
    (lambda env: env.admin.names.pop(LEAD), 403, FORBIDDEN, "no_lead"),       # 지정된 직원이 없어졌다
    (lambda env: env.targets.pop("public"), 403, FORBIDDEN, "no_target"),
    (unchatted, 503, UNAVAILABLE, "lead_chat"),
])
def test_start_refusal_is_marked_and_creates_nothing(dev, spoil, code, words, mark):
    spoil(dev)
    error = denied(code, start, dev)
    assert (error.code, error.message) == words and error.details == {"head": mark}
    assert rows(dev) == [] and dev.chat.opened == [] and dev.chat.sent == [] and dev.told == []


@pytest.mark.parametrize("raised, code, details", [
    (TimeoutError("open"), 503, {"head": "lead_chat"}),
    (ApiError(409, "role_conflict", "거절", {"role": "head"}), 409, {"role": "head", "head": "lead_chat"}),
    (ApiError(404, "profile_not_found", "거절"), 404, {"head": "lead_chat"}),
])
def test_unopened_lead_chat_is_marked_and_keeps_the_error(dev, raised, code, details):
    def refuse(*args, **kwargs):
        raise raised

    dev.chat.open = refuse
    error = denied(code, start, dev)
    words = (raised.code, raised.message) if isinstance(raised, ApiError) else UNAVAILABLE
    assert (error.code, error.message) == words and error.details == details
    assert dev.chat.topics == {} and dev.chat.sent == [] and shown(dev) is None and listed(dev) == []


def test_other_start_refusals_are_not_marked(dev):
    dev.ready[0] = "daemon_stopped"
    assert denied(503, start, dev).details == {"reason": "daemon_stopped"}
    dev.ready[0] = "ready"
    assert denied(422, start, dev, title=" ").details == {}
    for fail, code in (("rejected", 409), ("lost", 503)):                     # 주제는 열렸고 첫 글이 실패했다
        dev.chat.fail = fail
        assert denied(code, start, dev, origin=f"msg_{fail}").details == {}
    dev.chat.fail = None
    assert denied(409, start, dev, origin="msg_new").details == {}            # 이미 짝이 있다


@pytest.mark.parametrize("spoil, code", [
    (lambda env: env.targets.pop("public"), 403),
    (unchatted, 503),
    (lambda env: setattr(env.chat, "fail", "open"), 503),
])
def test_devroom_create_errors_carry_no_head_mark(dev, spoil, code):
    spoil(dev)
    error = denied(code, create, dev, target="public")
    assert (error.code, error.message) == (FORBIDDEN if code == 403 else UNAVAILABLE) and error.details == {}


# ---- AC-23 푸시 완료 ----

def built(env):
    """임시 원격이 있는 작업 사본에 개발이 커밋 하나를 남겼다. 흐름이 보고할 푸시 대상을 돌려준다."""
    origin(env.repo)
    (env.repo / "src").mkdir()
    (env.repo / "src/tool.py").write_text("print('ok')\n")
    git(env.repo, "add", "src/tool.py")
    git(env.repo, "commit", "-q", "-m", "tool")
    return reported(env.repo, git(env.repo, "rev-parse", "HEAD"))


def push_outside(raw):
    """사용자가 Paseo 앱에서 올렸다."""
    send_commit(*raw["pushTargets"])
    raw.update(managedPush=managed(raw, "pushed"), progress="pushed")


def pushed(env, path):
    """짝인 작업의 푸시를 세 경로(앱의 승인, 바깥 푸시, 답을 잃고 나중에 확인된 승인) 중 하나로 끝낸다."""
    building(env, pushTargets=built(env))
    raw = env.connector.raw

    def lost(payload):
        raw["managedPush"]["state"] = "running"
        raise PaseoUnavailable("lost", code="timeout")

    env.connector.replies = push_plugin(lambda _: raw)
    if path == "late":
        env.connector.replies["workflow.push-execute"] = lost
    env.service.tick()
    assert values(env)["stage"] == "push"
    if path != "outside":
        approval = run(env, job_of(env), "prepare_push", "req_prep")["push"]["approval"]
        env.told.clear(), env.seen.clear()
        result = env.service.approve(ME, {"approval_id": approval["approval_id"], "consent": {}})
        assert result["push"]["state"] == ("pushed" if path == "app" else "unknown")
    if path == "late":
        env.clock[0] += 60
        env.service.tick()
        assert values(env)["status"] != "departed"                            # 원격에 없으면 아직이다
    if path != "app":
        push_outside(raw)                                                     # late는 답을 잃은 푸시가 실제로는 올라갔다
        env.told.clear(), env.seen.clear()
        env.clock[0] += 60
        env.service.tick()


@pytest.mark.parametrize("path", ["app", "outside", "late"])
def test_push_success_lands_at_once_and_reopening_takes_off_again(dev, path):
    start(dev)
    place(dev, job_of(dev))
    dev.service.tick()
    dev.told.clear()
    pushed(dev, path)
    unread = {"attention": None, "stage": "build", "status": "boarding", "hold": None}
    landed = {"attention": None, "stage": "landed", "status": "departed", "hold": None}
    # 값이 바뀔 때마다 한 번이다. 감시가 확인하는 푸시는 한 주기에 값이 둘이다: 흐름의 푸시 단계가 끝나고, 원격에서 확인되면 반영이다.
    seen = [landed] if path == "app" else [unread, landed]
    assert values(dev) == landed and dev.seen == seen and waits(dev) == []
    dev.service.tick()
    assert values(dev) == landed and dev.seen == seen and dev.told == [HEAD] * len(seen)
    assert listed(dev)[0]["status"] == "departed"
    assert tell(dev, origin="msg_more")["reopened"] is True
    assert dev.connector.raw["managedPush"]["state"] == "pushed"              # 흐름에는 옛 pushed가 남아 있다
    for _ in range(2):
        assert values(dev) == {"attention": None, "stage": "build", "status": "boarding", "hold": None}
        dev.clock[0] += 60
        dev.service.tick()


def test_completion_without_push_hides_the_link(dev):
    start(dev)
    dev.told.clear()
    run(dev, job_of(dev), "complete", "req_done")
    assert shown(dev) is None and dev.told == [HEAD]


# ---- AC-24 발주 멈춤 ----

def stop(env, hold):
    if hold in REASONS:
        env.base_error = ApiError(409, "conflict", REASONS[hold], {"hold": hold})
    elif hold == "not_ready":
        env.ready[0] = "daemon_stopped"
    else:
        env.real = env.connector.ensure_workspace_session

        def refuse(*args, **kwargs):
            raise PaseoUnavailable("no", code="rejected")

        env.connector.ensure_workspace_session = refuse


def release(env):
    env.base_error, env.ready[0] = None, "ready"
    if hasattr(env, "real"):
        env.connector.ensure_workspace_session = env.real


def test_hold_text_is_the_base_reasons_and_two_more():
    assert set(headlink.HOLD_TEXT) == {*REASONS, "not_ready", "order_failed"}
    assert all(headlink.HOLD_TEXT[k] == v for k, v in REASONS.items())


@pytest.mark.parametrize("hold", sorted(headlink.HOLD_TEXT))
def test_order_hold_stays_until_the_order_succeeds(dev, hold):
    start(dev)
    dev.service.tick()
    job, before = job_of(dev), rows(dev)[0]
    dev.told.clear()
    stop(dev, hold)
    error = denied(409 if hold in REASONS else 503, place, dev, job)
    assert error.details["hold"] == hold and dev.told == [HEAD]
    after = rows(dev)[0]
    assert after["head_hold"] == hold and after["session"] is None and after["revision"] == before["revision"]
    assert dev.connector.native == []
    for _ in range(3):
        dev.service.tick()
    assert values(dev) == {"attention": None, "stage": "intake", "status": "delayed", "hold": hold}
    [item] = listed(dev)
    assert item["status"] == "delayed" and item["hold"] == headlink.HOLD_TEXT[hold]
    assert dev.service.lead_status(job["job_id"])["hold"] == headlink.HOLD_TEXT[hold]
    release(dev)
    assert place(dev, job)["hold"] is None
    assert rows(dev)[0]["head_hold"] is None and values(dev)["hold"] is None


def test_a_new_failure_replaces_the_hold(dev):
    start(dev)
    stop(dev, "base_dirty")
    denied(409, place, dev, job_of(dev))
    stop(dev, "base_diverged")
    denied(409, place, dev, job_of(dev))
    assert values(dev)["hold"] == "base_diverged"


def test_missing_checkout_is_not_ready(dev, tmp_path):
    start(dev)
    dev.targets["public"].checkout = str(tmp_path / "missing")
    assert denied(503, place, dev, job_of(dev)).details == {"hold": "not_ready"}
    assert values(dev)["hold"] == "not_ready"


def test_request_mistakes_and_unknown_results_are_not_holds(dev):
    start(dev)
    job = job_of(dev)
    denied(422, place, dev, job, title=" ")
    denied(422, place, dev, job, model="nope")
    denied(404, place, dev, job, beneficiary="ghost")
    denied(403, place, dev, job, target="tool")
    real = dev.connector.ensure_workspace_session

    def lost(*args, **kwargs):
        raise ConnectionError("lost")

    dev.connector.ensure_workspace_session = lost
    assert "hold" not in denied(503, place, dev, job).details                 # 만들어졌을 수도 있다
    dev.connector.ensure_workspace_session = real
    place(dev, job)
    denied(409, place, dev, job)
    assert rows(dev)[0]["head_hold"] is None


@pytest.mark.parametrize("hold", ["base_busy", "not_ready", "order_failed"])
def test_unpaired_job_reports_but_does_not_record_the_hold(dev, hold):
    job = create(dev, target="public")
    stop(dev, hold)
    assert denied(409 if hold in REASONS else 503, place, dev, job).details["hold"] == hold
    assert rows(dev)[0]["head_hold"] is None and dev.told == []


def test_base_check_counts_only_other_jobs_with_a_session(dev):
    first = create(dev, request_id="req_a", target="public")
    second = create(dev, request_id="req_b", target="public")
    place(dev, first)
    place(dev, second)
    assert dev.bases == [("public", False), ("public", True)]


def test_public_orders_run_one_at_a_time_per_checkout(dev):
    """확인부터 작업 공간을 여는 데까지 겹치지 않는다."""
    jobs = [create(dev, request_id=f"req_{n}", target="public") for n in "ab"]
    seen, real = [], dev.connector.ensure_workspace_session

    def check(target, busy):
        seen.append("check")
        time.sleep(0.05)
        return "current"

    def opened(*args, **kwargs):
        time.sleep(0.05)
        result = real(*args, **kwargs)
        seen.append("open")
        return result

    dev.service = dev.make(**dict(dev.options, base_sync=check))
    dev.connector.ensure_workspace_session = opened
    found = together(*(lambda job=job: place(dev, job) for job in jobs))
    assert outcomes(found) == ["ok", "ok"] and seen == ["check", "open", "check", "open"]


# ---- AC-31 S1 결과 불명 발주 ----

def answer_lost(env):
    """작업 공간·세션은 만들어졌는데 응답만 유실되는 연결부. 되돌리는 함수를 돌려준다."""
    real = env.connector.ensure_workspace_session

    def lost(*args, **kwargs):
        real(*args, **kwargs)
        raise ConnectionError("lost")

    env.connector.ensure_workspace_session = lost
    return lambda: setattr(env.connector, "ensure_workspace_session", real)


def test_retry_of_an_unknown_order_finds_the_session_without_the_base_check(dev):
    start(dev)
    job = job_of(dev)
    back = answer_lost(dev)
    denied(503, place, dev, job)
    back()
    stop(dev, "base_dirty")                                                   # 그 세션이 이미 사본을 고쳤다
    result = place(dev, job)
    assert result["ordered"] is True and result["already_ordered"] is True and result["hold"] is None
    assert dev.bases == [("public", False)]                                   # 원격 확인은 처음 발주 때 한 번뿐이다
    assert len({n["request_id"] for n in dev.connector.native}) == 1 and rows(dev)[0]["session"] == "ses_example_1"


def test_unknown_order_counts_as_using_the_checkout(dev):
    first, second, third = (create(dev, request_id=f"req_{n}", target="public") for n in "abc")
    stop(dev, "order_failed")
    denied(503, place, dev, first)                                            # 만들어지지 않은 것이 확실하면 세지 않는다
    release(dev)
    back = answer_lost(dev)
    denied(503, place, dev, second)
    back()
    place(dev, third)
    assert dev.bases == [("public", False), ("public", False), ("public", True)]


# ---- AC-31 S2 첫 전달의 확정 ----

HOUR = 3600


def lost_start(env):
    """첫 전달의 결과를 모르는 짝을 만들고 그 글의 보낸 쪽 id를 돌려준다."""
    env.chat.fail = "lost"
    denied(503, start, env)
    env.chat.fail = None
    env.told.clear()
    return env.chat.checks[-1][1]


def test_tick_confirms_a_late_first_message_and_watches_the_job(dev):
    message_id = lost_start(dev)
    dev.service.tick()
    assert rows(dev)[0]["started"] == 0 and rows(dev)[0]["head_topic_id"] == HEAD
    dev.chat.ids.add(message_id)
    place(dev, job_of(dev))
    dev.service.tick()
    assert rows(dev)[0]["started"] == 1 and values(dev)["attention"] == "start"          # 같은 주기에 화면 값도 적는다
    dev.chat.ids.clear()                                                      # 보낸 쪽 id 기록이 지워졌다
    dev.clock[0] += 30 * HOUR
    dev.service.tick()
    assert rows(dev)[0]["head_topic_id"] == HEAD


def test_tick_unpairs_a_lost_first_message_after_the_wait(dev):
    lost_start(dev)
    dev.clock[0] += 119
    dev.service.tick()
    assert rows(dev)[0]["head_topic_id"] == HEAD and dev.told == []
    dev.chat.blind = True
    dev.clock[0] += 1
    dev.service.tick()
    assert rows(dev)[0]["head_topic_id"] == HEAD                              # 확인하지 못하면 풀지 않는다
    dev.chat.blind = False
    dev.service.tick()
    assert rows(dev)[0]["head_topic_id"] is None and dev.told == [HEAD]


@pytest.mark.parametrize("follow", ["tick", "list", "tell"])
def test_missing_record_is_not_trusted_near_its_expiry(dev, follow):
    lost_start(dev)
    dev.clock[0] += 23 * HOUR
    {"tick": dev.service.tick, "list": lambda: listed(dev), "tell": lambda: tell(dev)}[follow]()
    [row] = rows(dev)
    assert row["started"] == 1 and row["head_topic_id"] == HEAD


def test_missing_record_is_trusted_before_its_expiry(dev):
    lost_start(dev)
    dev.clock[0] += 23 * HOUR - 1
    dev.service.tick()
    assert rows(dev)[0]["started"] == 0 and rows(dev)[0]["head_topic_id"] is None


def test_pair_without_a_lead_topic_is_never_taken_as_delivered(dev):
    lost_start(dev)
    with sqlite3.connect(dev.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET topic_id=NULL")                    # 주제를 열기 전에 프로세스가 끊겼다
    dev.clock[0] += 30 * HOUR
    dev.service.tick()
    assert rows(dev)[0]["started"] == 0 and rows(dev)[0]["head_topic_id"] is None and dev.told == [HEAD]


# ---- AC-31 S3 프로젝트 삭제 ----

def projects(env, **topics):
    with sqlite3.connect(env.service.db_path) as db:
        db.execute("CREATE TABLE topics (id TEXT PRIMARY KEY, project_id TEXT)")
        db.executemany("INSERT INTO topics VALUES (?, ?)", topics.items())


@pytest.mark.parametrize("home, left", [("prj_home", [HEAD]), ("prj_dev", [])])
def test_deleting_the_project_of_the_lead_topic_unpairs(dev, home, left):
    start(dev)
    start(dev, head=OTHER, origin="msg_2")
    projects(dev, **{HEAD: home, "topic_1": "prj_dev", OTHER: "prj_home", "topic_2": "prj_else"})
    db = store(dev)
    with db:
        assert JobService.unlink_head_project(db, "prj_dev") == left          # 갱신을 알릴 남은 헤드 주제
        db.execute("DELETE FROM topics WHERE project_id='prj_dev'")
    db.close()
    assert [r["head_topic_id"] for r in rows(dev)] == [None, OTHER]           # 다른 프로젝트끼리의 짝은 그대로다
    if home == "prj_dev":
        denied(409, start, dev, origin="msg_new")
        with sqlite3.connect(dev.service.db_path) as db:
            db.execute("INSERT INTO topics VALUES (?, ?)", (HEAD, "prj_home"))  # 같은 번호가 다시 있어도 옛 짝은 없다
    assert start(dev, origin="msg_new")["created"] is True                    # 유령 짝이 헤드 주제를 막지 않는다


# ---- AC-31 S4 팀장 대화 주제 자신 ----

def test_a_lead_topic_cannot_be_the_head_topic(dev):
    own = create(dev, target="public")["topic_id"]
    other = create(dev, request_id="req_b", target="public")["topic_id"]
    before, sent = rows(dev), len(dev.chat.sent)
    assert [i["topic_id"] for i in listed(dev, own)] == [other]
    assert {i["topic_id"] for i in listed(dev)} == {own, other}
    for topic in (own, other):
        assert denied(409, tell, dev, head=own, topic=topic).details == {"head": "lead_topic"}
    assert denied(409, start, dev, head=own).details == {"head": "lead_topic"}
    assert rows(dev) == before and len(dev.chat.sent) == sent and dev.told == []


# ---- AC-31 S5 사라진 세션 ----

def test_vanished_session_clears_the_wait_and_shows_delayed(dev):
    start(dev)
    place(dev, job_of(dev))
    building(dev)
    dev.connector.pending = [dict(QUESTION)]
    dev.service.tick()
    asking = {"attention": "question", "stage": "build", "status": "paging", "hold": None}
    assert values(dev) == asking
    dev.told.clear()
    real = dev.connector.snapshot
    dev.connector.snapshot = lambda session: {"exists": False, "status": "missing"}
    for _ in range(2):
        dev.service.tick()
        assert values(dev) == {"attention": None, "stage": "build", "status": "delayed", "hold": None}
    assert waits(dev) == [] and dev.told == [HEAD]
    dev.connector.snapshot = lambda session: None                             # 답을 읽지 못한 것은 세션 없음이 아니다
    dev.service.tick()
    assert values(dev)["status"] == "delayed"
    dev.connector.snapshot = real                                             # 다시 보이면 평소 계산이다
    dev.service.tick()
    assert values(dev) == asking
    dev.connector.snapshot = lambda session: None
    dev.service.tick()
    assert values(dev) == asking


# ---- AC-31 S6 거절된 지시 ----

@pytest.mark.parametrize("why", ["service", "push", "completed"])
def test_refused_instruction_undoes_the_new_pair(dev, why):
    job = create(dev, target="public")
    if why == "completed":
        run(dev, job, "complete", "req_done")
    if why == "push":
        place(dev, job)
        with sqlite3.connect(dev.service.db_path) as db:
            db.execute("UPDATE studio_jobs SET push_state='unknown'")         # 푸시 결과 불명인 작업은 지시를 받지 않는다
    else:
        dev.chat.fail = "rejected"                                            # 예: 팀장 대화 주제가 보관됨
    commands = set(json.loads(rows(dev)[0]["commands"]))
    denied(409, tell, dev, topic=job["topic_id"])
    [row] = rows(dev)
    assert row["head_topic_id"] is None and row["head_origin"] is None and shown(dev) is None
    assert dev.told and set(dev.told) == {HEAD}
    left = set(json.loads(row["commands"])) - commands
    assert len(left) == (1 if why == "completed" else 0)                      # 다시 연 기록만 남는다
    dev.chat.fail = None
    assert start(dev, origin="msg_2")["created"] is True                      # 전달된 것이 없으니 같은 글로 다시 맡길 수 있다


def test_unknown_result_keeps_the_new_pair(dev):
    job = create(dev, target="public")
    dev.chat.fail = "lost"
    denied(503, tell, dev, topic=job["topic_id"])
    assert rows(dev)[0]["head_topic_id"] == HEAD
    dev.chat.fail = "rejected"
    denied(409, tell, dev)                                                    # 이미 짝이던 호출의 거절은 짝을 풀지 않는다
    assert rows(dev)[0]["head_topic_id"] == HEAD
    dev.chat.fail = None
    tell(dev)
    assert len(dev.chat.sent) == 2


def test_refusal_does_not_undo_a_pair_another_message_already_used(dev):
    job = create(dev, target="public")
    real, once = dev.service.command, []

    def racing(caller, body):
        if not once:
            once.append(1)
            tell(dev, origin="msg_3")                                         # 짝을 맺은 뒤 다른 글의 지시가 먼저 갔다
        return real(caller, body)

    dev.service.command = racing
    denied(409, tell, dev, origin="msg_2", topic=job["topic_id"])
    assert rows(dev)[0]["head_topic_id"] == HEAD and rows(dev)[0]["head_origin"] == "msg_3" and len(dev.chat.sent) == 2


# ---- AC-31 S7 후보의 화면 값 ----

def test_candidates_show_what_paseo_says_now(dev):
    job = create(dev, target="public")

    def candidate():
        [item] = listed(dev)
        assert item["linked"] is False
        return item["attention"], item["stage"], item["status"]

    assert candidate() == (None, "intake", "boarding")
    place(dev, job)
    assert candidate() == ("start", "plan", "paging")
    building(dev)
    assert candidate() == (None, "build", "boarding")
    dev.connector.pending = [dict(QUESTION)]
    assert candidate() == ("question", "build", "paging")
    dev.connector.fail_pending = True
    assert candidate() == (None, "intake", "boarding")                        # 읽지 못하면 저장 값(아직 없음)
    dev.connector.fail_pending, dev.connector.pending = False, []
    dev.connector.status = "error"
    assert candidate() == (None, "build", "delayed")
    dev.connector.status = "idle"
    assert rows(dev)[0]["head_view"] is None and dev.told == []               # 후보의 값은 적지 않는다
    mark_landed(dev)
    assert candidate() == (None, "landed", "departed")


# ---- AC-31 S8 유실된 짝 위의 새 시작 ----

def test_new_start_settles_a_lost_pair_first(dev):
    lost_start(dev)
    dev.clock[0] += 120
    dev.chat.blind = True
    denied(503, start, dev, origin="msg_2")                                   # 확인하지 못하면 새로 만들지 않는다
    assert len(rows(dev)) == 1
    dev.chat.blind = False
    assert start(dev, origin="msg_2")["topic_id"] == "topic_2"
    assert [r["head_topic_id"] for r in rows(dev)] == [None, HEAD]


# ---- 끝난 짝(AC-5.1~5.3) ----

class Paseo(Native):
    """개발 세션마다 흐름·기록·탭을 따로 갖는 연결부 대역. 보내기와 명령을 받아도 스스로 돌기 시작하지 않는다: 명령을 받은 직후
    실제 Paseo가 아직 보여 주는 옛 대기 상태와 같다. fail은 {메서드 이름 또는 (메서드 이름, 세션·작업 공간): 올릴 예외}, hooks는
    {메서드 이름: 그 호출에서 한 번 끼어들 일}이다."""

    def __init__(self, repo):
        super().__init__(repo)
        self.works, self.keys = {}, {}
        self.writes, self.archived = [], set()
        self.fail, self.hooks = {}, {}

    def _enter(self, name, target=None):
        hook = self.hooks.pop(name, None)
        if hook is not None:
            hook()
        for key in (name, (name, target)):
            if key in self.fail:
                raise self.fail[key]

    def _write(self, name, target=None):
        self.writes.append(name)
        self._enter(name, target)

    def ensure_workspace_session(self, request_id, *, cwd, title, model, reasoning, prompt, message_id):
        self._write("ensure_workspace_session")
        created = request_id not in self.keys
        if created:
            n = len(self.works) + 1
            session = self.keys[request_id] = f"ses_example_{n}"
            self.works[session] = SimpleNamespace(session=session, workspace=f"ws_example_{n}", status="idle", items=[],
                                                  pending=[], tabs=[], raw=raw_view(session, self.repo, id=f"wf_example_{n}"))
        one = self.works[self.keys[request_id]]
        return {"workspace": one.workspace, "session": one.session, "created": created}

    def ensure_tab(self, request_id, *, workspace, cwd, title, model, reasoning, prompt, message_id):
        self._write("ensure_tab", workspace)
        [one] = [w for w in self.works.values() if w.workspace == workspace]
        one.tabs.append(dict(id=f"tab_{request_id}"[:60], state="waiting", pending=0, archived=False))
        return {"session": one.tabs[-1]["id"], "created": True}

    def send(self, session, text, *, message_id, model=None, reasoning=None):
        self._write("send", session)
        super().send(session, text, message_id=message_id)

    def flow_invoke(self, method, payload):
        self._write("flow_invoke")
        return super().flow_invoke(method, payload)

    def tabs(self, workspace, *, include_archived=False):
        self._enter("tabs", workspace)
        [one] = [w for w in self.works.values() if w.workspace == workspace]
        if one.tabs is None:
            return None                                                       # 목록이 불완전하다
        main = dict(id=one.session, state={"idle": "waiting", "error": "failed"}.get(one.status, one.status),
                    pending=len(one.pending), archived=False)
        found = [dict(t, title="탭", created_at=f"2026-01-01T00:00:{n:02d}Z") for n, t in enumerate([main, *one.tabs])]
        if include_archived:
            return found
        return [{k: v for k, v in t.items() if k != "archived"} for t in found if not t["archived"]]

    def snapshot(self, session):
        self._enter("snapshot", session)
        one = self.works.get(session)                                         # 주 세션이 아닌 탭은 쉬고 있다
        return dict(exists=True, status=one.status if one is not None else "idle", model="model-example", reasoning="medium",
                    usage=None, compacting=False)

    def timeline(self, session, limit=200):
        self._enter("timeline", session)
        return [dict(i) for i in self.works[session].items]

    def flow_state(self, session):
        self._enter("flow_state", session)
        raw = self.works[session].raw
        return {"plugin": "running", "workflow": json.loads(json.dumps(raw)) if raw else None}

    def pending_questions(self, session):
        self._enter("pending_questions", session)
        return json.loads(json.dumps(self.works[session].pending))

    def archived_of(self, targets):
        return {t: t in self.archived for t in targets}

    def archive(self, target):
        self.archived.add(target)

    def unarchive(self, target):
        self.archived.discard(target)


T0 = 1767225600                                                               # 2026-01-01T00:00:00Z


def iso(seconds):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(seconds))


@pytest.fixture
def paseo(dev):
    """세션마다 따로 도는 연결부를 붙인 개발 작업 서비스. 시계는 2026-01-01T00:00:00Z에서 시작한다."""
    dev.connector = Paseo(dev.repo)
    dev.clock[0] = T0
    dev.service = dev.make(**dev.options)
    return dev


def record(env, topic):
    """작업 행. JSON 열은 푼다."""
    [found] = [r for r in rows(env) if r["topic_id"] == topic]
    for key in ("decisions", "relays", "endings"):
        found[key] = json.loads(found[key]) if found[key] else None
    return found


def work(env, topic):
    return env.connector.works[record(env, topic)["session"]]


def begun(env, head=HEAD, origin="msg_1", title="빌드번호 확인"):
    """헤드가 맡겨 팀장이 발주까지 한 작업의 팀장 대화 주제."""
    topic = start(env, head, origin, title)["topic_id"]
    place(env, job_of(env, topic))
    env.clock[0] += 5
    return topic


def answered(env, topic, text="빌드번호는 12예요."):
    """개발 세션이 새 답을 쓰고 푸시할 것 없이 끝났다."""
    env.clock[0] += 5
    one = work(env, topic)
    one.status = "idle"
    if one.raw is not None:
        one.raw["progress"] = "no_push"
    one.items.append(dict(seq=len(one.items) + 1, kind="assistant_message", actor="parent", summary=text, call_id=None,
                          status=None, text=text, at=iso(env.clock[0]), origin=None))
    env.clock[0] += 1


def ended(env, **changes):
    topic = begun(env, **changes)
    answered(env, topic)
    env.service.tick()
    return topic


def land(env, topic):
    """Paseo 앱에서 푸시까지 끝냈다."""
    raw = work(env, topic).raw
    raw.update(startChoice=CHOICE, phase="execute", pushTargets=built(env))
    push_outside(raw)
    env.service.tick()


def nudge(env, topic, key="k1"):
    """팀장이 Paseo 세션에 이어서 시킨다."""
    return env.service.lead_tell(record(env, topic)["job_id"], "이어서 해 주세요", key)


@pytest.mark.parametrize("how", ["finished", "pushed", "completed"])
def test_new_start_replaces_an_ended_pair(paseo, how):
    """T-5.1 끝난 짝, 푸시 완료 짝, 사용자가 완료한 짝에서 dev_start: 새 작업이 짝이고 옛 작업은 다른 헤드 주제의 후보로 남는다."""
    old = ended(paseo) if how == "finished" else begun(paseo)
    if how == "pushed":
        land(paseo, old)
        assert record(paseo, old)["push_state"] == "pushed"
    if how == "completed":
        run(paseo, job_of(paseo, old), "complete", "req_done")
    paseo.service.tick()
    kept, said = {k: v for k, v in record(paseo, old).items() if k not in ("head_topic_id", "head_view")}, \
        list(paseo.chat.logs[old])
    new = start(paseo, origin="msg_2", title="다른 일")["topic_id"]
    assert new != old and [i["topic_id"] for i in listed(paseo)] == [new]
    assert record(paseo, new)["head_topic_id"] == HEAD and record(paseo, old)["head_topic_id"] is None
    assert {k: v for k, v in record(paseo, old).items() if k in kept} == kept and paseo.chat.logs[old] == said
    assert len(rows(paseo)) == 2
    found = {i["topic_id"]: i for i in listed(paseo, OTHER)}
    assert set(found) == {old} and found[old]["ended"] is True and found[old]["linked"] is False


def unread(env, topic):
    env.connector.fail["flow_state"] = PaseoUnavailable("down", code="timeout")


def running(env, topic):
    work(env, topic).status = "running"


def waiting_answer(state):
    def change(env, topic):
        tell(env)
        env.chat.delivery = state
    return change


@pytest.mark.parametrize("change", [running, unread, waiting_answer("open"), waiting_answer("down")],
                         ids=["running", "unread", "answer_open", "answer_unread"])
def test_new_start_is_refused_unless_the_pair_is_ended_now(paseo, change):
    """T-5.2a 저장값이 끝남이어도 지금 돌거나 모르면, 또는 앞선 지시에 대한 팀장의 답이 끝나지 않았거나 모르면 거절한다."""
    old = ended(paseo)
    assert record(paseo, old)["finished"] == 1
    change(paseo, old)
    sent = len(paseo.chat.sent)
    denied(409, start, paseo, origin="msg_3")
    assert len(rows(paseo)) == 1 and record(paseo, old)["head_topic_id"] == HEAD and len(paseo.chat.sent) == sent


def test_new_start_is_refused_while_the_pair_is_in_progress(paseo):
    """T-5.2a 진행 중인 짝."""
    old = begun(paseo)
    paseo.service.tick()
    denied(409, start, paseo, origin="msg_3")
    assert len(rows(paseo)) == 1 and record(paseo, old)["head_topic_id"] == HEAD


@pytest.mark.parametrize("race", [lambda env, topic: nudge(env, topic), lambda env, topic: tell(env)],
                         ids=["resumed", "told"])
def test_the_pair_is_checked_again_when_it_is_replaced(paseo, race):
    """T-5.2b 끝났다고 확인한 뒤 짝을 바꾸기 전에 옛 작업이 다시 움직이거나 새 지시를 받으면 409이고 짝은 그대로다."""
    old = ended(paseo)
    real, once = paseo.admin.display_name, []

    def racing(profile):                                                      # 확인 뒤에 팀장이 있는지 다시 읽는 때
        if not once:
            once.append(1)
            race(paseo, old)
        return real(profile)

    paseo.admin.display_name = racing
    denied(409, start, paseo, origin="msg_3")
    assert once and len(rows(paseo)) == 1 and record(paseo, old)["head_topic_id"] == HEAD


def test_two_new_starts_at_once_make_one_pair(paseo):
    """T-5.3 다른 글의 dev_start 둘을 동시에: 하나만 짝이 된다. 같은 글의 재시도는 처음 결과다."""
    old = ended(paseo)
    found = together(lambda: start(paseo, origin="msg_2"), lambda: start(paseo, origin="msg_3"))
    assert outcomes(found) == ["409", "ok"]
    assert [r["topic_id"] for r in rows(paseo) if r["head_topic_id"] == HEAD] == [f"topic_{len(rows(paseo))}"] != [old]
    assert len(rows(paseo)) == 2
    [won] = [n for n, f in enumerate(found) if isinstance(f, dict)]
    assert start(paseo, origin=f"msg_{won + 2}") == found[won] and len(rows(paseo)) == 2


def test_ended_pair_is_listed_and_still_takes_instructions(paseo):
    """T-5.4 끝난 짝: dev_list의 ended가 참이고 dev_tell은 같은 작업에 지시 한 건을 보낸다."""
    old = ended(paseo)
    assert [(i["topic_id"], i["linked"], i["ended"]) for i in listed(paseo)] == [(old, True, True)]
    sent = len(paseo.chat.sent)
    assert tell(paseo)["topic_id"] == old and len(paseo.chat.sent) == sent + 1 and len(rows(paseo)) == 1
    assert listed(paseo)[0]["ended"] is False


def test_new_start_is_refused_when_the_first_message_did_arrive(dev):
    dev.chat.ids.add(lost_start(dev))
    dev.clock[0] += 120
    denied(409, start, dev, origin="msg_2")
    assert len(rows(dev)) == 1 and rows(dev)[0]["started"] == 1


# ---- 개발 기억 구역의 연결(계약 10절 **개발 기억 구역과 팀장의 읽기**) ----

def links(env, topic="topic_1"):
    """그 개발의 지시로 나간 관제실 글의 번호. 칸이 없으면 None."""
    [row] = [r for r in rows(env) if r["topic_id"] == topic]
    return json.loads(row["decisions"]).get("links")


def test_links_gather_the_messages_whose_instructions_arrived(dev):
    """맡긴 글과 그 뒤에 지시한 글이 차례로 쌓인다. 덮어쓰지 않고, 같은 글은 한 번이고, 다른 칸과 고친 시각은 그대로다."""
    start(dev)
    assert links(dev) == ["msg_1"]
    before = rows(dev)[0]
    tell(dev)
    tell(dev)                                                                 # 같은 글의 재시도
    assert links(dev) == ["msg_1", "msg_2"] and len(dev.chat.sent) == 2
    tell(dev, origin="msg_3")
    start(dev)                                                                # 맡긴 글의 재시도
    assert links(dev) == ["msg_1", "msg_2", "msg_3"]
    noted, was = json.loads(rows(dev)[0]["decisions"]), json.loads(before["decisions"])
    assert {k for k in noted if noted[k] != was.get(k)} == {"told", "links"} and noted["told"]["origin"] == "msg_3"


def test_the_devrooms_own_messages_are_not_linked(dev):
    """개발실에서 사용자가 팀장에게 직접 쓴 글은 관제실 글이 아니다."""
    job = create(dev, target="public")
    run(dev, job, "message", "req_m", text="표에 색도 넣어 주세요")
    assert links(dev) is None
    tell(dev, topic=job["topic_id"])
    run(dev, job_of(dev), "message", "req_n", text="글자도 키워 주세요")
    assert links(dev) == ["msg_2"]


@pytest.mark.parametrize("fail", ["rejected", "lost"])
def test_an_instruction_that_did_not_arrive_is_not_linked(dev, fail):
    """전달에 실패했거나 전달됐는지 모르는 지시는 넣지 않는다. 뒤에 전달이 확인되면 그때 넣는다."""
    start(dev)
    dev.chat.fail = fail
    denied(409 if fail == "rejected" else 503, tell, dev)
    assert links(dev) == ["msg_1"]
    dev.chat.fail = None
    tell(dev, origin="msg_3")                                                 # 다른 글의 전달이 앞의 글을 살리지 않는다
    assert links(dev) == ["msg_1", "msg_3"]


@pytest.mark.parametrize("why", ["service", "push"])
def test_an_undone_instruction_leaves_no_link(dev, why):
    """새로 맺은 짝의 지시가 거절돼 되돌아가면 연결도 없다."""
    job = create(dev, target="public")
    if why == "push":
        place(dev, job)
        with sqlite3.connect(dev.service.db_path) as db:
            db.execute("UPDATE studio_jobs SET push_state='unknown'")
    else:
        dev.chat.fail = "rejected"
    denied(409, tell, dev, topic=job["topic_id"])
    assert links(dev) is None and dev.service.zone_links().head_messages == {}


def test_a_late_first_message_is_linked_when_it_is_confirmed(dev):
    dev.chat.fail = "lost"
    denied(503, start, dev)
    assert links(dev) is None
    [(_, message_id)] = set(dev.chat.checks)
    dev.chat.ids.add(message_id)
    listed(dev)
    assert rows(dev)[0]["started"] == 1 and links(dev) == ["msg_1"]


def test_a_first_message_taken_on_trust_is_not_linked(dev):
    """기록이 지워졌을 만큼 오래된 첫 전달은 짝을 두지만, 전달이 확인된 것은 아니라 연결에 넣지 않는다."""
    dev.chat.fail = "lost"
    denied(503, start, dev)
    dev.clock[0] += 23 * HOUR
    listed(dev)
    assert rows(dev)[0]["started"] == 1 and rows(dev)[0]["head_topic_id"] == HEAD and links(dev) is None


@async_test
async def test_a_spoken_push_is_not_linked(hermes_home, tmp_path):
    """푸시하라고 말한 글은 개발 지시가 아니다."""
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        await r.asked()
        assert json.loads(r.row()["decisions"])["links"] == [r.origin]


def test_zone_links_follow_the_target_of_each_development(dev):
    """팀장 대화 주제는 대상이 정해진 뒤에 들어간다. 헤드가 맡긴 개발은 발주 전에도 HEJO다. 보관해도 남고 지우면 빠진다."""
    start(dev)                                                                # topic_1: 짝, 발주 전
    free = create(dev, request_id="req_free", target="public")                # topic_2: 발주 전, 대상 미정
    made = create(dev, request_id="req_tool", target="tool")                  # topic_3: 도구
    found = dev.service.zone_links()
    assert (found.lead_topics, found.other_topics, found.head_messages) == ({"topic_1"}, frozenset(), {"msg_1": "topic_1"})
    order(dev, status(dev, made)["job"])
    place(dev, status(dev, free)["job"])
    found = dev.service.zone_links()
    assert (found.lead_topics, found.other_topics) == ({"topic_1", "topic_2"}, {"topic_3"})
    assert found.leads == {"topic_1": LEAD, "topic_2": LEAD}
    run(dev, job_of(dev), "archive", "req_arch")                              # 보관: 짝은 풀려도 연결은 남는다
    assert rows(dev)[0]["head_topic_id"] is None and dev.service.zone_links() == found
    dev.service = dev.make(**dev.options)                                     # 서버를 다시 켬
    assert dev.service.zone_links() == found
    start(dev, origin="msg_9")                                                # 같은 관제실이 다른 개발을 맡겼다
    assert dev.service.zone_links().head_messages == {"msg_1": "topic_1", "msg_9": "topic_4"}
    deleted(dev, status(dev, rows(dev)[0])["job"])
    assert dev.service.zone_links().lead_topics == {"topic_2", "topic_4"}
    assert dev.service.zone_links().head_messages == {"msg_9": "topic_4"}


def test_the_heads_answer_is_found_by_its_delivery(dev):
    """관제실에는 전달 없는 안내 글과 다른 직원의 답이 끼어 있다. 그 글을 빌려 쓰는 보고·깨우기·후속 전달의 글도 답이 아니다."""
    start(dev)
    dev.service.reads.head_profile = lambda: HOME
    with sqlite3.connect(dev.service.db_path) as db:
        db.execute("CREATE TABLE deliveries (message_id TEXT, recipient_profile TEXT, reply_message_id TEXT, head_relay TEXT, "
                   "head_wake TEXT, follow_up_of TEXT)")
        db.executemany("INSERT INTO deliveries VALUES (?,?,?,?,?,?)", [
            ("msg_1", HOME, "msg_answer", None, None, None), ("msg_1", HOME, None, None, None, None),
            ("msg_1", "nova", "msg_nova", None, None, None), ("msg_1", HOME, "msg_relay", "rel_1", None, None),
            ("msg_1", HOME, "msg_wake", None, "wake_1", None), ("msg_1", HOME, "msg_more", None, None, "dlv_1"),
            ("msg_other", HOME, "msg_else", None, None, None)])
    assert dev.service.zone_links().head_messages == {"msg_1": "topic_1", "msg_answer": "topic_1"}
    dev.service.reads.head_profile = lambda: None                             # 헤드가 없으면 누구의 답인지 모른다
    assert dev.service.zone_links().head_messages == {"msg_1": "topic_1"}


def test_unreadable_links_are_an_error_not_an_empty_value(dev, tmp_path):
    """빈 값을 주면 관제실 글을 팀장 대화의 글로 잘못 볼 수 있다. 읽지 못했으면 예외다."""
    start(dev)
    dev.service.reads.head_profile = lambda: HOME                             # 이 DB에는 전달 표가 없다
    with pytest.raises(sqlite3.Error):
        dev.service.zone_links()
    dev.service.reads.head_profile = lambda: None
    with sqlite3.connect(dev.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET decisions='{'")
    with pytest.raises(ValueError):
        dev.service.zone_links()


# ---- 옛 서버가 원격을 읽지 않고 끝낸 짝 ----

def test_an_old_unconfirmed_push_is_landed_only_after_the_remote_is_read(paseo):
    """0.8.18이 흐름의 보고만 믿고 푸시 완료로 적은 짝이다. 원격에서 확인하기 전에는 반영이 아니고, 확인되면 그 헤드 주제만 갱신한다."""
    topic = begun(paseo)
    raw = work(paseo, topic).raw
    raw.update(startChoice=CHOICE, phase="execute", pushTargets=built(paseo))
    raw.update(managedPush=managed(raw, "pushed"), progress="pushed")
    last = dict(managed=dict(workflow_id=raw["id"], id="push_old", epoch=1), commit=raw["pushTargets"][0]["commit"],
                external=True)
    with sqlite3.connect(paseo.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET state='completed', completed=1, push_state='pushed', last_push=?, relays=?",
                   (json.dumps(last), json.dumps({"pushed:external:push_old": 1.0})))
    paseo.service = paseo.make(**paseo.options)

    def said():
        return paseo.service.lead_status(record(paseo, topic)["job_id"])["push"]["state"]

    told, sent = len(paseo.told), len(paseo.chat.sent)
    assert values(paseo) is None and JobService.head_live(store(paseo)) == set() and said() is None
    [item] = listed(paseo)
    assert (item["state"], item["stage"] == "landed", item["ended"]) == ("completed", False, True)
    for _ in range(2):
        paseo.clock[0] += 3600
        paseo.service.tick()
        assert values(paseo) is None and len(paseo.told) == told              # 원격에 없다
    send_commit(*raw["pushTargets"])
    paseo.clock[0] += 3600
    paseo.service.tick()
    assert values(paseo) == dict(attention=None, stage="landed", status="departed", hold=None)
    assert paseo.told[told:] == [HEAD] and listed(paseo)[0]["stage"] == "landed" and said() == "pushed"
    paseo.service.tick()
    assert len(paseo.chat.sent) == sent and record(paseo, topic)["endings"] is None      # 옛 완료를 다시 알리지 않는다


def test_the_lead_reads_pushed_only_after_the_remote_is_read(paseo):
    """흐름이 올렸다고 해도 서버가 원격에서 확인하기 전에는 팀장에게 확인 중이라고 답한다."""
    topic = begun(paseo)
    raw = work(paseo, topic).raw
    raw.update(startChoice=CHOICE, phase="execute", pushTargets=built(paseo))
    raw.update(managedPush=managed(raw, "pushed"), progress="pushed")

    def said():
        return paseo.service.lead_status(record(paseo, topic)["job_id"])["push"]["state"]

    paseo.service.tick()
    assert said() == "checking"
    send_commit(*raw["pushTargets"])
    paseo.clock[0] += 60
    paseo.service.tick()
    assert said() == "pushed"


# ---- 주제 목록의 반영 전 짝 ----

def test_head_live_is_the_visible_pairs_that_have_not_landed(dev):
    heads = [HEAD, OTHER, "head_topic_c", "head_topic_d"]
    for index, head in enumerate(heads):
        start(dev, head=head, origin=f"msg_{index}")
    create(dev, target="public")                                              # 짝이 아닌 작업
    dev.service.connector = dev.service.chat = None                           # 저장된 행만 읽는다

    def live():
        db = store(dev)
        try:
            return JobService.head_live(db)
        finally:
            db.close()

    assert live() == set(heads)
    mark_landed(dev, "head_topic_id=?", OTHER)
    with sqlite3.connect(dev.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET state='completed' WHERE head_topic_id='head_topic_c'")
        db.execute("UPDATE studio_jobs SET head_hold='base_dirty' WHERE head_topic_id=?", (HEAD,))
    assert live() == {HEAD, "head_topic_d"}                                   # 멈춘 짝도 반영 전이다
    projects(dev, topic_1="prj_dev", topic_2="prj_dev", topic_3="prj_dev")    # topic_4(팀장 대화)는 지워졌다
    assert live() == {HEAD}
