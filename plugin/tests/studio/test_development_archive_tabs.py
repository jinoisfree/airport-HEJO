"""개발실 주제 = Paseo 작업 공간, 탭 = 세션, 보관(devroom-lead-pin-archive 설계 8절 T-P1~T-P24).

가짜 연결부(설계 4.2의 고정 모양: ensure_workspace_session·ensure_tab·tabs·archive·unarchive·archived_of·snapshot의
archived), 실제 SQLite·임시 git 저장소·실제 스레드로 시험한다. 실제 Paseo·~/.hermes는 쓰지 않는다.
"""

import json
import os
import sqlite3
import subprocess
import threading
from collections import defaultdict
from pathlib import Path
from types import SimpleNamespace

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.development import Caller, JobService
from hejo_app.studio.development import jobs as jobs_module
from hejo_app.studio.devroom import DevroomOps
from hejo_app.studio.paseo import PaseoUnavailable
from test_development_lead import CHOICE, SIGNED, landed, managed, origin, reported, send_commit

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
CREATE = json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["request"]["body"]
LEAD = "devlead"
ME = Caller("server-a", frozenset({"dev", LEAD, "helper"}))
WORKFLOW = "wf_example_1"
_SNAP = {"waiting": "idle", "running": "running", "queued": "initializing", "failed": "error"}


def git(repo, *args):
    env = dict(PATH=os.environ.get("PATH", "/usr/bin:/bin"), HOME=str(repo), GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME="Example", GIT_AUTHOR_EMAIL="user@example.com",
               GIT_COMMITTER_NAME="Example", GIT_COMMITTER_EMAIL="user@example.com")
    return subprocess.run(["git", "-C", str(repo), *args], check=True, env=env, capture_output=True,
                          text=True).stdout.strip()


class Paseo:
    """설계 4.2 모양의 가짜 연결부. 작업 공간·세션·생성 키·보관 상태를 메모리에 둔다.

    sent_archive·sent_unarchive는 대역이 "실제로 보낸" 보관·해제 요청(상태를 바꾼 것)이다. 연결부 규칙대로 이미 목표
    상태면 아무것도 보내지 않는다."""

    supports_compact = True

    def __init__(self, repo):
        self.repo = repo
        self.models = [dict(id="model-example", label="Model Example",
                            reasoning=[dict(id="medium", label="Medium")], default_reasoning="medium")]
        self.workspaces: dict[str, dict] = {}
        self.sessions: dict[str, dict] = {}
        self.keys: dict[str, tuple] = {}
        self.calls = defaultdict(list)
        self.sent, self.interrupts, self.answers = [], [], []
        self.sent_archive, self.sent_unarchive = [], []
        self.archive_error = None
        self.archived_mode = "ok"                   # ok | none | raise
        self.archived_hook = None                   # archived_of가 값을 정한 뒤 돌려주기 전에 부른다
        self.tabs_down = False
        self.create_mode = "ok"                     # ok | lost(만든 뒤 응답 유실) | rejected
        self.raw = None                             # 주 세션의 흐름(플러그인 원본)
        self.order = 0

    # ---- 대역 조작 ----

    def _session(self, workspace, title, *, subagent=False):
        self.order += 1
        sid = f"ses_{self.order}"
        self.sessions[sid] = dict(workspace=workspace, archived=False, title=title, state="waiting", pending=[],
                                  created=f"2026-01-01T00:00:{self.order:02d}Z", subagent=subagent, items=[])
        return sid

    # ---- 연결부 모양 ----

    def catalog(self):
        return [dict(m) for m in self.models]

    def ensure_workspace_session(self, request_id, *, cwd, title, model, reasoning, prompt, message_id):
        self.calls["ensure_workspace_session"].append(dict(request_id=request_id, cwd=cwd, title=title, model=model,
                                                           reasoning=reasoning, prompt=prompt, message_id=message_id))
        if self.create_mode == "rejected":
            raise PaseoUnavailable("rejected", code="rejected")
        created = request_id not in self.keys
        if created:
            wid = f"ws_{len(self.workspaces) + 1}"
            self.workspaces[wid] = dict(archived=False, kind="directory")
            self.keys[request_id] = (wid, self._session(wid, title))
        wid, sid = self.keys[request_id]
        if self.create_mode == "lost":
            self.create_mode = "ok"
            raise PaseoUnavailable("timed out", code="timeout")
        return {"workspace": wid, "session": sid, "created": created}

    def ensure_tab(self, request_id, *, workspace, cwd, title, model, reasoning, prompt, message_id):
        self.calls["ensure_tab"].append(dict(request_id=request_id, workspace=workspace, title=title, prompt=prompt,
                                             message_id=message_id, model=model, reasoning=reasoning, cwd=cwd))
        key = ("tab", request_id)
        created = key not in self.keys
        if created:
            self.keys[key] = self._session(workspace, title)
        return {"session": self.keys[key], "created": created}

    def tabs(self, workspace, *, include_archived=False):
        self.calls["tabs"].append(workspace)
        if self.tabs_down:
            return None
        found = [(sid, s) for sid, s in self.sessions.items()
                 if s["workspace"] == workspace and (include_archived or not s["archived"]) and not s["subagent"]]
        found.sort(key=lambda kv: kv[1]["created"])
        return [dict(id=sid, title=s["title"], state=s["state"], pending=len(s["pending"]), created_at=s["created"])
                for sid, s in found]

    def _archived(self, target):
        kind, ident = target
        found = (self.workspaces if kind == "workspace" else self.sessions).get(ident)
        return None if found is None else found["archived"]

    def archived_of(self, targets):
        self.calls["archived_of"].append(list(targets))
        if self.archived_mode == "raise":
            raise PaseoUnavailable("down", code="timeout")
        result = {t: None if self.archived_mode == "none" else self._archived(t) for t in targets}
        if self.archived_hook is not None:
            self.archived_hook(result)
        return result

    def _set(self, target, value):
        kind, ident = target
        if kind == "workspace":
            self.workspaces[ident]["archived"] = value
            for s in self.sessions.values():
                if s["workspace"] == ident:
                    s["archived"] = value
        else:
            self.sessions[ident]["archived"] = value

    def archive(self, target):
        self.calls["archive"].append(target)
        if self.archive_error is not None:
            raise self.archive_error
        if target[0] == "workspace" and self.workspaces[target[1]]["kind"] == "worktree":
            raise PaseoUnavailable("worktree", code="refused")
        if self._archived(target):
            return                                  # 이미 보관됨: 요청을 보내지 않는다
        self._set(target, True)
        self.sent_archive.append(target)

    def unarchive(self, target):
        self.calls["unarchive"].append(target)
        if self.archive_error is not None:
            raise self.archive_error
        if self._archived(target) is False:
            return
        self._set(target, False)
        self.sent_unarchive.append(target)

    def send(self, session, text, *, message_id, model=None, reasoning=None):
        self.sent.append((session, text, message_id))

    def interrupt(self, session):
        self.interrupts.append(session)

    def compact(self, session, *, message_id):
        pass

    def snapshot(self, session):
        found = self.sessions.get(session)
        if found is None:
            return dict(exists=False, archived=None)
        return dict(exists=True, status=_SNAP[found["state"]], model="model-example", reasoning="medium",
                    usage=None, compacting=found.get("compacting", False), archived=found["archived"])

    def timeline(self, session, limit=200):
        self.calls["timeline"].append(session)
        return [dict(i) for i in self.sessions[session]["items"]]

    def flow_state(self, session):
        self.calls["flow_state"].append(session)
        main = self.raw is not None and self.raw.get("planAgentId") == session
        return {"plugin": "running", "workflow": json.loads(json.dumps(self.raw)) if main else None}

    def flow_invoke(self, method, payload):
        self.calls["flow_invoke"].append(method)
        return {"ok": True, "detail": "완료했습니다."}

    def pending_questions(self, session):
        return json.loads(json.dumps(self.sessions[session]["pending"]))

    def answer_question(self, session, question_id, *, answers, action_id):
        self.answers.append((session, question_id))
        self.sessions[session]["pending"] = [q for q in self.sessions[session]["pending"] if q["id"] != question_id]


class Chat:
    def __init__(self):
        self.topics, self.sent, self.interrupts = {}, [], []
        self.busy_topics: set[str] = set()
        self.sessions: dict[tuple, str] = {}

    def open(self, developer, title, key):
        if key not in self.topics:
            self.topics[key] = f"topic_{len(self.topics) + 1}"
            with self.jobs._txn() as db:
                db.execute("CREATE TABLE IF NOT EXISTS studio_chat_topics (key TEXT PRIMARY KEY, topic_id TEXT)")
                db.execute("INSERT INTO studio_chat_topics VALUES (?, ?)", (key, self.topics[key]))
        return self.topics[key]

    def commit_delete(self, guard):
        with self.jobs._txn() as db:
            self.jobs.delete_in_transaction(db, guard)
        self.topics.pop(f"{guard['server_id']}:{guard['job_id']}", None)
        return dict(id=guard["job_id"], deleted=True)

    def send(self, topic_id, developer, text, client_message_id, *, written_by="system"):
        self.sent.append((topic_id, developer, text, client_message_id))

    def interrupt(self, topic_id, developer):
        self.interrupts.append((topic_id, developer))

    def busy(self, topic_id):
        return topic_id in self.busy_topics

    def messages(self, topic_id):
        return []

    def history(self, topic_id):
        return []

    def topic_of_session(self, profile, hermes_session_id):
        return self.sessions.get((profile, hermes_session_id))


class Admin:
    def display_name(self, profile):
        return {LEAD: "개발팀장", "dev": "개발자", "helper": "도우미"}.get(profile)

    def check_lead(self, profile, db=None):
        pass

    def set_toolset(self, profile, name, enabled):
        pass


@pytest.fixture
def env(tmp_path):
    repo = tmp_path / "work" / "tool"
    repo.mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    (repo / "README.md").write_text("base\n")
    git(repo, "add", "README.md")
    git(repo, "commit", "-q", "-m", "base")
    state = SimpleNamespace(repo=repo, ready=["ready"], db=tmp_path / "hermes_home" / "hejo.db")
    state.targets = {"tool": SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private",
                                             branch="main", paths=("src",), checkout=str(repo))}
    state.connector = Paseo(repo)
    state.chat = Chat()

    def make():
        return JobService(state.db, connector=state.connector, targets=lambda: dict(state.targets),
                          inspect=lambda *a, **k: [], consent=SIGNED, pusher=lambda r: {},
                          guest_tool=lambda job: {}, clock=lambda: 1000.0,
                          readiness=lambda: {"state": state.ready[0], "message": "", "guide_url": None},
                          chat=state.chat, admin=Admin())

    state.make = make
    state.service = make()
    state.chat.jobs = state.service
    return state


def denied(status, fn, *args, **kwargs):
    with pytest.raises(ApiError) as exc:
        fn(*args, **kwargs)
    assert exc.value.status == status, exc.value.code
    return exc.value


def cmd(env, body):
    return env.service.command(ME, body)


def create(env, **changes):
    return cmd(env, dict(CREATE, **changes))["job"]


def status(env, job, **extra):
    return cmd(env, dict(command="status", job_id=job["job_id"], **extra))


def listed(env, developer="dev"):
    return {i["job_id"]: i for i in cmd(env, dict(command="list", developer=developer))["items"]}


def run(env, job, name, request_id, **extra):
    return cmd(env, dict(command=name, request_id=request_id, job_id=job["job_id"], revision=job["revision"],
                         **extra))


def row(env, job):
    db = sqlite3.connect(env.db)
    db.row_factory = sqlite3.Row
    try:
        return dict(db.execute("SELECT * FROM studio_jobs WHERE job_id=?", (job["job_id"],)).fetchone())
    finally:
        db.close()


def sql(env, statement, *args):
    db = sqlite3.connect(env.db)
    try:
        db.execute(statement, args)
        db.commit()
    finally:
        db.close()


def legacy(env, job, workspace="ws_shared"):
    """이전 주제로 바꾼다: 행의 workspace를 비우고 대역에서 그 세션을 같은 폴더의 공용 작업 공간으로 옮긴다."""
    env.connector.workspaces.setdefault(workspace, dict(archived=False, kind="directory"))
    env.connector.sessions[job["session"]]["workspace"] = workspace
    sql(env, "UPDATE studio_jobs SET workspace=NULL WHERE job_id=?", job["job_id"])
    return status(env, job)["job"]


def chat_job(env, request_id="req_chat_1"):
    env.ready[0] = "daemon_stopped"
    job = create(env, request_id=request_id, model=None, reasoning=None)
    env.ready[0] = "ready"
    assert job["mode"] == "chat"
    return job


def lead_job(env, request_id="req_lead_job_1"):
    cmd(env, dict(command="lead_set", request_id="req_set_1", profile=LEAD))
    job = create(env, request_id=request_id, developer=LEAD)
    assert job["mode"] == "lead"
    return job


def order(env, job, **changes):
    values = dict(title="엑셀 분석 도구", target="tool", beneficiary="helper", brief="엑셀 분석 도구 요청서")
    values.update(changes)
    return env.service.lead_order(job["job_id"], **values)


def ws_of(env, job):
    return row(env, job)["workspace"]


def raw_view(session, repo, **changes):
    value = dict(id=WORKFLOW, number=1, title="엑셀 분석 도구", cwd=str(repo), contract=12, mode="undecided",
                 phase="plan", status="active", progress="active", detail="첫 작업을 기다리고 있습니다.",
                 brainstorm=False, startScope=CREATE["prompt"], startWait=[], startChoice=None, selection=None,
                 followUp=None, heldApproval=None, managedPush=None, planAgentId=session, executeAgentId=None,
                 pushTargets=[], repositories=[str(repo)], verification=[], cycles=0, turns=1)
    value.update(changes)
    return value


QUESTION = dict(id="perm_example_1", kind="question", title="질문", questions=[
    dict(question="어느 시트를 분석할까요?", header="시트", multi_select=False, options=[dict(label="첫 시트")])],
    actions=[dict(id="deny", label="거절", behavior="deny")])


# ---- 개별 주제 영구 삭제 T6·T7 ----

@pytest.mark.parametrize("make_job", [create, chat_job, lead_job])
@pytest.mark.parametrize("archived", [False, True])
def test_delete_removes_only_own_job_and_blocks_recreation(env, make_job, archived):
    job = make_job(env)
    other = chat_job(env, "other")
    if job["mode"] == "lead":
        order(env, job)
        job = status(env, job)["job"]
        env.chat.open("helper", "시험", f"{ME.server_id}:{job['job_id']}:trial:prop_test")
    if archived:
        job = run(env, job, "archive", "archive")["job"]
    assert job["capabilities"][-1] == "delete"
    external = (repr(env.connector.sessions), repr(env.connector.workspaces), repr(env.chat.interrupts))
    assert run(env, job, "delete", "remove") == {"id": job["job_id"], "deleted": True}
    assert external == (repr(env.connector.sessions), repr(env.connector.workspaces), repr(env.chat.interrupts))
    assert not env.connector.interrupts and not env.connector.sent_unarchive
    with env.service._txn() as db:
        keys = dict(db.execute("SELECT key,topic_id FROM studio_chat_topics"))
        assert keys == env.chat.topics and job["topic_id"] not in keys.values()
        assert len(keys) == (2 if job["mode"] == "lead" else 1)
        assert [tuple(r) for r in db.execute("SELECT * FROM studio_deleted_creates")] == [
            (ME.server_id, job["request_id"])]
    env.service = env.make()
    denied(404, run, env, job, "delete", "remove")
    denied(404, status, env, job)
    denied(409, create, env, request_id=job["request_id"])
    assert status(env, other)["job"]["topic_id"] == other["topic_id"]
    assert create(env, request_id="new")["job_id"] != job["job_id"]


def test_delete_validates_shape_authority_request_and_locks(env):
    job = run(env, create(env), "message", "sent", text="글")["job"]
    body = dict(command="delete", request_id="remove", job_id=job["job_id"], revision=job["revision"])
    for bad in [dict(revision=None), dict(revision=True), dict(tab="x"), dict(request_id="")]:
        denied(422, cmd, env, dict(body, **bad))
    denied(403, env.service.command, Caller(ME.server_id, frozenset()), body)
    denied(409, cmd, env, dict(body, revision=0))
    denied(409, cmd, env, dict(body, request_id="sent"))
    with env.service._lock("job", ME.server_id, job["job_id"]):
        denied(409, cmd, env, body)
    env.targets.clear()
    denied(403, cmd, env, body)
    assert row(env, job)["revision"] == job["revision"]


@pytest.mark.parametrize("reason", ["running", "pending", "tabs_down", "lost", "push", "flow_push", "held",
                                    "execute", "review", "compacting", "follow_up"])
def test_delete_archived_rechecks_hidden_sessions(env, reason):
    job = create(env)
    wid = ws_of(env, job)
    tab = [env.connector._session(wid, "탭") for _ in range(22)][-1]
    job = run(env, job, "archive", "archive")["job"]
    assert not job["tabs"] and not job["busy"]
    if reason == "running":
        env.connector.sessions[tab]["state"] = "running"
    elif reason == "compacting":
        env.connector.sessions[tab]["compacting"] = True
    elif reason == "follow_up":
        env.connector.raw = raw_view(job["session"], env.repo, followUp={"waiting": True, "stage": "reviewing"})
    elif reason == "pending":
        env.connector.sessions[tab]["pending"] = [QUESTION]
    elif reason == "tabs_down":
        env.connector.tabs_down = True
    elif reason == "lost":
        del env.connector.sessions[job["session"]]
    elif reason == "push":
        sql(env, "UPDATE studio_jobs SET push_state='unknown'")
    elif reason == "flow_push":
        env.connector.raw = raw_view(job["session"], env.repo, managedPush={"state": "executing"})
    elif reason in ("execute", "review"):
        env.connector.raw = raw_view(job["session"], env.repo, phase=reason)
    else:
        env.connector.raw = raw_view(job["session"], env.repo, heldApproval={"id": 1})
    denied(503 if reason == "tabs_down" else 409, run, env, job, "delete", "remove")
    assert row(env, job)["archived"] and not env.connector.sent_unarchive


@pytest.mark.parametrize("command", ["archive", "delete"])
def test_shown_approval_goes_away_with_the_job(env, command):
    """보여 주기만 한 승인은 보관과 삭제를 막지 않고 함께 사라진다."""
    bare = origin(env.repo)
    job = create(env)
    (env.repo / "tool.py").write_text("tool\n")
    git(env.repo, "add", "tool.py")
    git(env.repo, "commit", "-q", "-m", "tool")
    record = run(env, job, "prepare_push", "p1")["push"]["approval"]
    assert record is not None and {"archive", "delete"} <= set(status(env, job)["job"]["capabilities"])
    done = run(env, job, command, "remove")
    body = {"approval_id": record["approval_id"], "consent": {}}
    if command == "delete":
        assert done == {"id": job["job_id"], "deleted": True}
    else:
        assert done["job"]["archived"] is True
        denied(409, env.service.approve, ME, body)
        assert run(env, done["job"], "unarchive", "back")["job"]["archived"] is False
    denied(409, env.service.approve, ME, body)
    assert landed(bare) == record["base"]


def test_delete_lead_checks_chat_and_rolls_back_together(env):
    job = lead_job(env)
    order(env, job)
    env.chat.busy_topics.add(job["topic_id"])
    denied(409, run, env, job, "delete", "remove")
    env.chat.busy_topics.clear()
    with env.service.delete_guard(ME, job_id=job["job_id"], revision=None, request_id="remove") as guard:
        with pytest.raises(RuntimeError), env.service._txn() as db:
            env.service.delete_in_transaction(db, guard)
            raise RuntimeError("rollback")
        with env.service._txn() as db:
            assert JobService.linked_job(db, job["topic_id"]) == (ME.server_id, job["job_id"])
            assert not db.execute("SELECT * FROM studio_deleted_creates").fetchone()
        sql(env, "UPDATE studio_jobs SET revision=revision+1")
        denied(409, env.chat.commit_delete, guard)
    assert row(env, job)["topic_id"] == job["topic_id"]


def test_delete_guard_rejects_unfinished_topic_binding(env):
    topic = env.chat.open("dev", "생성 중", f"{ME.server_id}:job_new")
    with env.service._txn() as db:
        denied(409, JobService.linked_job, db, topic)


def test_standalone_job_cannot_lose_a_new_link_before_commit(env):
    job = create(env)
    with env.service.delete_guard(ME, job_id=job["job_id"], revision=None, request_id="remove") as guard:
        link = f"{ME.server_id}:{job['job_id']}"
        env.chat.open("dev", "새 연결", link)
        denied(409, env.chat.commit_delete, guard)
    assert row(env, job)["topic_id"] is None
    with env.service._txn() as db:
        assert db.execute("SELECT 1 FROM studio_chat_topics WHERE key=?", (link,)).fetchone()
        assert not db.execute("SELECT 1 FROM studio_deleted_creates").fetchone()


def test_delete_holds_locks_until_commit_and_blocks_create_replay(env):
    from concurrent.futures import ThreadPoolExecutor

    job = create(env)
    entered, release = threading.Event(), threading.Event()
    commit = env.chat.commit_delete

    def paused(guard):
        entered.set()
        assert release.wait(5)
        return commit(guard)

    env.chat.commit_delete = paused
    with ThreadPoolExecutor(max_workers=3) as executor:
        deleting = executor.submit(run, env, job, "delete", "remove")
        try:
            assert entered.wait(5)
            for name, key in (("create", job["request_id"]), ("job", job["job_id"])):
                with env.service._try_lock(name, ME.server_id, key) as got:
                    assert not got
            replay = executor.submit(create, env)
            again = executor.submit(run, env, job, "delete", "again")
        finally:
            release.set()
        assert deleting.result()["deleted"]
        denied(409, replay.result)
        denied(404, again.result)
    assert not listed(env) and len(env.connector.calls["ensure_workspace_session"]) == 1


# ---- T-P1·T-P2 보관 단위 ----

def test_p1_archive_owned_workspace_once_and_legacy_session_only(env):
    job = create(env)
    wid = ws_of(env, job)
    archived = run(env, job, "archive", "a1")["job"]
    assert env.connector.calls["archive"] == [("workspace", wid)] and env.connector.interrupts == []
    assert archived["archived"] is True and archived["revision"] == job["revision"] + 1
    assert row(env, job)["state"] == "active" and row(env, job)["archived"] == 1
    assert wid not in json.dumps(archived)                            # 작업 공간 id는 응답에 싣지 않는다
    # 이전 주제 둘이 같은 작업 공간을 함께 쓴다: 한 주제의 세션만 보관한다.
    first = legacy(env, create(env, request_id="req_legacy_1"))
    second = legacy(env, create(env, request_id="req_legacy_2"))
    env.connector.calls["archive"].clear()
    done = run(env, first, "archive", "a1")["job"]
    assert env.connector.calls["archive"] == [("session", first["session"])] and env.connector.interrupts == []
    assert done["archived"] is True
    assert env.connector.workspaces["ws_shared"]["archived"] is False
    items = listed(env)
    assert items[second["job_id"]]["archived"] is False and items[first["job_id"]]["archived"] is True


def test_p1_worktree_workspace_refused_with_409(env):
    job = create(env)
    env.connector.workspaces[ws_of(env, job)]["kind"] = "worktree"
    denied(409, run, env, job, "archive", "a1")
    assert env.connector.sent_archive == [] and row(env, job)["archived"] == 0
    assert row(env, job)["revision"] == job["revision"]


def test_p2_sessionless_topics_stop_answer_only(env):
    chat = chat_job(env)
    env.chat.busy_topics.add(chat["topic_id"])
    done = run(env, chat, "archive", "a1")["job"]
    assert env.chat.interrupts == [(chat["topic_id"], "dev")] and env.connector.calls["archive"] == []
    assert done["archived"] is True and done["capabilities"] == ["status", "unarchive"] and done["busy"] is False
    lead = lead_job(env)
    env.chat.busy_topics.add(lead["topic_id"])
    done = run(env, lead, "archive", "a1")["job"]
    assert env.chat.interrupts[-1] == (lead["topic_id"], LEAD) and len(env.chat.interrupts) == 2
    assert env.connector.calls["archive"] == [] and done["archived"] is True
    # 답하는 중이 아니면 멈출 것이 없다.
    idle = chat_job(env, request_id="req_chat_2")
    run(env, idle, "archive", "a1")
    assert len(env.chat.interrupts) == 2


def test_p2_lead_archive_after_order_stops_lead_best_effort(env):
    job = lead_job(env)
    order(env, job)
    job = status(env, job)["job"]
    env.chat.busy_topics.add(job["topic_id"])
    env.chat.interrupt = lambda *a: (_ for _ in ()).throw(TimeoutError("down"))   # 팀장 중단 실패
    done = run(env, job, "archive", "a1")["job"]
    assert done["archived"] is True and env.connector.calls["archive"] == [("workspace", ws_of(env, job))]


# ---- T-P3·T-P4 보관된 주제 ----

def test_p3_archived_topic_shape_and_refusals(env):
    job = create(env)
    env.connector.raw = raw_view(job["session"], env.repo)
    env.connector.sessions[job["session"]]["pending"] = [QUESTION]
    tab = env.connector.ensure_tab("t", workspace=ws_of(env, job), cwd="", title="탭", model=None, reasoning=None,
                                   prompt="p", message_id="m")["session"]
    before = status(env, job)["job"]
    assert before["flow"] is not None and before["questions"] and "tab_stop" in before["capabilities"]
    job = run(env, before, "archive", "a1")["job"]
    assert job["capabilities"] == ["status", "unarchive"] and job["attention"] is None and job["busy"] is False
    assert job["flow"] is None and job["questions"] == [] and job["tabs"] == [] and job["state"] == "waiting"
    assert status(env, job)["job"] == job
    refused = [("message", dict(text="이어서")), ("complete", {}), ("reopen", {}), ("pause", {}), ("resume", {}),
               ("cancel", {}), ("prepare_push", {}), ("flow", dict(action="select_mode", input={"mode": "brainstorm"})),
               ("question", dict(question_id="perm_example_1", action_id="deny")),
               ("proposal", dict(proposal_id="prop_1", action="accept")), ("tab_create", dict(prompt="새 탭")),
               ("tab_stop", dict(tab=tab)), ("archive", {})]
    for name, extra in refused:
        denied(409, run, env, job, name, f"r_{name}", **extra)
    assert row(env, job)["revision"] == job["revision"] and env.connector.sent == []


def test_p4_unarchive_restores_state_and_capabilities(env):
    done = run(env, create(env), "complete", "c1")["job"]
    archived = run(env, done, "archive", "a1")["job"]
    assert archived["state"] == "completed" and archived["capabilities"] == ["status", "unarchive", "delete"]
    back = run(env, archived, "unarchive", "u1")["job"]
    assert back["state"] == "completed" and back["archived"] is False and back["capabilities"] == done["capabilities"]
    assert back["revision"] == archived["revision"] + 1
    active = create(env, request_id="req_active")
    archived = run(env, active, "archive", "a1")["job"]
    back = run(env, archived, "unarchive", "u1")["job"]
    assert back["capabilities"] == active["capabilities"] and back["state"] == active["state"]
    denied(409, run, env, back, "unarchive", "u2")                    # 이미 그 상태


# ---- T-P5·T-P6 실패·재전송 ----

def test_p5_unavailable_then_same_request_succeeds_once(env):
    job = create(env)
    env.connector.archive_error = PaseoUnavailable("down", code="timeout")
    error = denied(503, run, env, job, "archive", "a1")
    assert error.code == "studio_unavailable"
    assert row(env, job)["archived"] == 0 and row(env, job)["revision"] == job["revision"]
    env.connector.archive_error = None
    done = run(env, job, "archive", "a1")["job"]
    assert done["archived"] is True and done["revision"] == job["revision"] + 1
    again = run(env, job, "archive", "a1")["job"]                     # 끝난 요청: 다시 수행하지 않는다
    assert again["revision"] == done["revision"] and len(env.connector.sent_archive) == 1


def _fail_done_once(env):
    original = env.service._record
    state = {"armed": True}

    def record(db, job, request_id, digest, status_, revision, result=None, *, binding=None):
        if status_ == "done" and state["armed"]:
            state["armed"] = False
            raise RuntimeError("기록 실패")
        return original(db, job, request_id, digest, status_, revision, result, binding=binding)

    env.service._record = record


@pytest.mark.parametrize("sync_first", [True, False])
def test_p6_archive_recorded_after_external_success(env, sync_first):
    job = create(env)
    _fail_done_once(env)
    with pytest.raises(RuntimeError):
        run(env, job, "archive", "a1")
    stored = row(env, job)
    assert stored["archived"] == 0 and json.loads(stored["commands"])["a1"]["status"] == "pending"
    assert len(env.connector.sent_archive) == 1
    if sync_first:
        item = listed(env)[job["job_id"]]
        assert item["archived"] is True and item["revision"] == job["revision"]   # 보관 확인은 revision을 올리지 않는다
    done = run(env, job, "archive", "a1")["job"]
    assert done["archived"] is True and done["revision"] == job["revision"] + 1
    assert len(env.connector.sent_archive) == 1                       # 실제로 보낸 보관 요청은 한 번
    assert json.loads(row(env, job)["commands"])["a1"]["status"] == "done"
    denied(409, run, env, done, "archive", "a2")


@pytest.mark.parametrize("sync_first", [True, False])
def test_p6b_unarchive_recorded_after_external_success(env, sync_first):
    job = run(env, create(env), "archive", "a1")["job"]
    _fail_done_once(env)
    with pytest.raises(RuntimeError):
        run(env, job, "unarchive", "u1")
    assert row(env, job)["archived"] == 1 and len(env.connector.sent_unarchive) == 1
    if sync_first:
        item = listed(env)[job["job_id"]]
        assert item["archived"] is False and item["revision"] == job["revision"]
    done = run(env, job, "unarchive", "u1")["job"]
    assert done["archived"] is False and done["revision"] == job["revision"] + 1
    assert len(env.connector.sent_unarchive) == 1
    denied(409, run, env, done, "unarchive", "u2")


def test_p6c_pending_archive_after_other_command_and_fingerprint(env):
    job = create(env)
    env.connector.archive_error = PaseoUnavailable("down", code="timeout")
    denied(503, run, env, job, "archive", "a1")
    env.connector.archive_error = None
    # 같은 주제의 대기 기록에 같은 request_id로 다른 명령: 지문 불일치 409, 값 불변.
    denied(409, run, env, job, "unarchive", "a1")
    denied(409, run, env, job, "complete", "a1")
    assert row(env, job)["archived"] == 0 and row(env, job)["revision"] == job["revision"]
    # 다른 주제로 보낸 같은 request_id는 그 주제의 새 요청이다.
    other = create(env, request_id="req_other")
    assert run(env, other, "archive", "a1")["job"]["archived"] is True
    # 다른 명령이 끝나 revision이 오른 뒤 옛 요청 재전송은 409.
    message = run(env, job, "message", "m1", text="계속")["job"]
    assert message["revision"] == job["revision"] + 1
    denied(409, run, env, job, "archive", "a1")
    denied(409, run, env, message, "archive", "a1")
    assert row(env, job)["archived"] == 0 and row(env, job)["revision"] == message["revision"]
    assert env.connector.sent_archive == [("workspace", ws_of(env, other))]


# ---- T-P7~T-P9b 보관 확인 ----

def test_p7_paseo_side_archive_followed_by_list_and_status(env):
    job = create(env)
    paused = create(env, request_id="req_paused")
    env.connector.sessions[paused["session"]]["state"] = "running"
    paused = run(env, status(env, paused)["job"], "pause", "p1")["job"]
    done = run(env, create(env, request_id="req_done"), "complete", "c1")["job"]
    old = legacy(env, create(env, request_id="req_legacy"))
    for target in (job, paused, done):
        env.connector.workspaces[ws_of(env, target)]["archived"] = True
    env.connector.sessions[old["session"]]["archived"] = True
    items = listed(env)
    for target in (job, paused, done, old):
        assert items[target["job_id"]]["archived"] is True
        assert items[target["job_id"]]["revision"] == row(env, target)["revision"] == target["revision"]
    assert items[paused["job_id"]]["state"] == "paused" and items[done["job_id"]]["state"] == "completed"
    for target in (job, paused, done):
        env.connector.workspaces[ws_of(env, target)]["archived"] = False
    env.connector.sessions[old["session"]]["archived"] = False
    for target in (job, paused, done, old):
        shown = status(env, target)["job"]
        assert shown["archived"] is False and shown["revision"] == target["revision"]
    assert env.connector.sent_archive == env.connector.sent_unarchive == []


@pytest.mark.parametrize("mode", ["none", "raise"])
def test_p8_unreadable_keeps_stored_value(env, mode):
    kept_false = create(env)
    kept_true = run(env, create(env, request_id="req_true"), "archive", "a1")["job"]
    env.connector.workspaces[ws_of(env, kept_false)]["archived"] = True
    env.connector.workspaces[ws_of(env, kept_true)]["archived"] = False
    env.connector.archived_mode = mode
    items = listed(env)
    assert items[kept_false["job_id"]]["archived"] is False and items[kept_true["job_id"]]["archived"] is True
    assert status(env, kept_false)["job"]["archived"] is False and status(env, kept_true)["job"]["archived"] is True
    # 대상이 없어진 경우(None)도 보관 해제로 보지 않는다.
    env.connector.archived_mode = "ok"
    del env.connector.workspaces[ws_of(env, kept_true)]
    assert listed(env)[kept_true["job_id"]]["archived"] is True


def test_p9_late_sync_write_is_dropped(env):
    job = create(env)
    env.connector.workspaces[ws_of(env, job)]["archived"] = True
    a_read, a_go = threading.Event(), threading.Event()
    first = {"done": False}

    def hook(result):
        if not first["done"]:
            first["done"] = True
            a_read.set()
            assert a_go.wait(10)                        # A: true를 읽었고 쓰기 직전에 멈춘다

    env.connector.archived_hook = hook
    out = {}
    worker = threading.Thread(target=lambda: out.setdefault("a", listed(env)))
    worker.start()
    assert a_read.wait(10)
    assert listed(env)[job["job_id"]]["archived"] is True              # B가 true를 쓴다
    assert row(env, job)["archived"] == 1
    back = run(env, dict(job, revision=row(env, job)["revision"]), "unarchive", "u1")["job"]
    assert back["archived"] is False and back["revision"] == job["revision"] + 1
    a_go.set()
    worker.join(10)
    assert not worker.is_alive()
    assert row(env, job)["archived"] == 0                              # A의 오래된 쓰기는 버려졌다
    assert out["a"][job["job_id"]]["archived"] is False


def test_p9b_sync_skips_while_job_lock_is_held(env):
    job = create(env)
    env.connector.workspaces[ws_of(env, job)]["archived"] = True
    with env.service._lock("job", ME.server_id, job["job_id"]):
        shown = listed(env)[job["job_id"]]
        assert row(env, job)["archived"] == 0                          # 잠금 중에는 저장하지 않는다
        # 이번 응답은 Paseo에서 읽은 값으로 다룬다(보관된 작업에 바깥 푸시 반영·흐름 조회가 먼저 가지 않게).
        assert shown["archived"] is True and shown["capabilities"] == ["status", "unarchive", "delete"]
    assert listed(env)[job["job_id"]]["archived"] is True and row(env, job)["archived"] == 1


def test_lead_main_session_tab_goes_to_the_session_not_the_lead(env):
    """팀장 작업의 주 세션 탭: 글은 그 Paseo 세션으로 가고(팀장 대화로 가지 않는다) 기록도 그 세션 것만이다."""
    job = lead_job(env)
    order(env, job)
    shown = status(env, job)["job"]
    main = shown["session"]
    assert [t["id"] for t in shown["tabs"]] == [main]
    before = len(env.connector.sent)
    done = run(env, shown, "message", "lm1", text="세션에 직접", tab=main)["job"]
    assert [(s, t) for s, t, _ in env.connector.sent[before:]] == [(main, "세션에 직접")]
    for extra in (dict(model="model-example"), dict(reasoning="medium"), dict(access="auto"), dict(to="lead")):
        denied(422, run, env, done, "message", "lm2", text="x", tab=main, **extra)
    assert len(env.connector.sent) == before + 1
    tabbed = status(env, done, tab=main)
    assert tabbed["tab"] == main and tabbed["changes"] == {"files": [], "commits": []}
    assert all(i["kind"] not in ("lead_message", "relay", "card") for i in tabbed["timeline"])
    assert "tab" not in status(env, done)                               # tab 없는 조회는 합친 팀장 기록 그대로


def test_tab_create_retry_ignores_the_limit_it_filled(env):
    """세션은 만들어졌는데 기록 전에 실패해 탭이 한도에 닿아도 같은 요청의 재전송은 그 세션을 찾아 잇는다."""
    job = create(env)
    for n in range(jobs_module.TAB_LIMIT - 2):
        job = run(env, job, "tab_create", f"fill{n}", prompt="채우기")["job"]
    assert len(job["tabs"]) == jobs_module.TAB_LIMIT - 1
    _fail_done_once(env)
    with pytest.raises(RuntimeError):
        run(env, job, "tab_create", "last", prompt="마지막")
    assert len(status(env, job)["job"]["tabs"]) == jobs_module.TAB_LIMIT
    again = run(env, job, "tab_create", "last", prompt="마지막")
    assert again["tab"] in [t["id"] for t in again["job"]["tabs"]] and len(again["job"]["tabs"]) == jobs_module.TAB_LIMIT
    denied(409, run, env, again["job"], "tab_create", "over", prompt="넘침")


def test_archive_when_paseo_target_is_gone_only_marks(env):
    """Paseo에서 대상이 없어진 주제는 보관할 것이 없으므로 표시만 바꾼다(빠져나갈 길)."""
    job = create(env)
    env.connector.archive_error = PaseoUnavailable("workspace not found", code="not_found")
    done = run(env, job, "archive", "a1")["job"]
    assert done["archived"] is True and row(env, job)["archived"] == 1


# ---- T-P10 기존 DB ----

def test_p10_old_database_gains_columns_without_changing_rows(env, tmp_path):
    path = tmp_path / "old" / "hejo.db"
    path.parent.mkdir()
    new = {"archived", "workspace", "tabmaps"}
    db = sqlite3.connect(path)
    db.execute(jobs_module._SCHEMA)
    present = {r[1] for r in db.execute("PRAGMA table_info(studio_jobs)")}
    for name, kind in jobs_module._COLUMNS:
        if name not in new and name not in present:
            db.execute(f"ALTER TABLE studio_jobs ADD COLUMN {name} {kind}")
    assert not new & {r[1] for r in db.execute("PRAGMA table_info(studio_jobs)")}
    for n in (1, 2):
        db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision, developer, beneficiary,
            target, title, preview, state, session, paths, updated_at, runtime) VALUES
            ('server-a', ?, ?, 'd', 3, 'dev', 'helper', 'tool', '제목', '미리보기', 'active', ?, '[]',
             '2026-01-01T00:00:00Z', 'paseo')""", (f"job_old_{n}", f"req_old_{n}", f"ses_old_{n}"))
    db.commit()
    before = [dict(zip([d[0] for d in db.execute("SELECT * FROM studio_jobs").description], r))
              for r in db.execute("SELECT * FROM studio_jobs ORDER BY job_id")]
    db.close()
    env.db = path
    env.service = env.make()
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    rows = [dict(r) for r in db.execute("SELECT * FROM studio_jobs ORDER BY job_id")]
    db.close()
    assert len(rows) == len(before) == 2
    for old, now in zip(before, rows):
        assert {k: now[k] for k in old} == old
        assert now["archived"] == 0 and now["workspace"] is None and now["tabmaps"] == "{}"
    items = listed(env)
    assert all(i["archived"] is False for i in items.values()) and len(items) == 2


# ---- T-P11·T-P12 보관이 주기 처리보다 먼저 ----

def _external_pushed(env, job):
    """개발이 남긴 커밋을 사용자가 Paseo 앱에서 올렸다."""
    (env.repo / "tool.py").write_text("tool\n")
    git(env.repo, "add", "tool.py")
    git(env.repo, "commit", "-q", "-m", "tool")
    targets = reported(env.repo, git(env.repo, "rev-parse", "HEAD"))
    raw = raw_view(job["session"], env.repo, startChoice=CHOICE, phase="execute", progress="pushed", pushTargets=targets)
    env.connector.raw = dict(raw, managedPush=managed(raw, "pushed"))
    send_commit(*targets)


@pytest.mark.parametrize("first", ["tick", "list"])
def test_p11_archived_first_blocks_external_push_reflection(env, first):
    origin(env.repo)
    job = create(env)
    _external_pushed(env, job)
    env.connector.workspaces[ws_of(env, job)]["archived"] = True
    env.connector.calls["flow_state"].clear()
    if first == "tick":
        env.service.tick()
    item = listed(env)[job["job_id"]]
    env.service.tick()
    assert item["archived"] is True and item["state"] != "completed"
    assert row(env, job)["state"] == "active" and row(env, job)["revision"] == job["revision"]
    assert env.connector.calls["flow_state"] == []
    # 보관이 풀리면 감시가 원격에서 확인하고 끝낸다(대조군).
    env.connector.workspaces[ws_of(env, job)]["archived"] = False
    listed(env)
    env.service.tick()
    assert row(env, job)["state"] == "completed" and row(env, job)["revision"] == job["revision"] + 1


def test_p12_archived_lead_topic_gets_no_relays_or_tool(env):
    job = lead_job(env)
    order(env, job)
    job = status(env, job)["job"]
    env.chat.sessions[(LEAD, "hermes_1")] = job["topic_id"]
    ops = DevroomOps(env.service, server_id=ME.server_id)
    sent = len(env.chat.sent)
    env.connector.workspaces[ws_of(env, job)]["archived"] = True       # Paseo 앱에서 먼저 보관
    assert env.service.tick() == 0 and len(env.chat.sent) == sent
    for args in ({"op": "status"}, {"op": "tell", "text": "진행해 줘"},
                 {"op": "order", "title": "t", "target": "tool", "brief": "b"}):
        body = json.loads(ops.handle(LEAD, "hermes_1", args))
        assert body["ok"] is False, args
    assert env.connector.sent == []
    # 보관이 풀리면 다시 살아 있는 작업이다(대조군).
    env.connector.workspaces[ws_of(env, job)]["archived"] = False
    assert json.loads(ops.handle(LEAD, "hermes_1", {"op": "status"}))["ok"] is True


def test_tick_reads_paseo_only_for_unarchived_jobs(env):
    jobs = [create(env), *(lead_job(env, request_id=f"req_lead_{n}") for n in range(3))]
    for job in jobs[1:]:
        order(env, job)
    run(env, status(env, jobs[1])["job"], "complete", "c1")            # 끝나고 보관된 작업도 섞는다
    for job in jobs:
        run(env, status(env, job)["job"], "archive", "a1")
    env.connector.calls.clear()
    assert env.service.tick() == 0 and not env.connector.calls         # 보관된 작업만 있으면 접속하지 않는다
    alive = run(env, status(env, jobs[-1])["job"], "unarchive", "u1")["job"]
    env.connector.calls.clear()
    env.service.tick()
    # 진행 알림과 푸시 감시가 저마다 손대기 전에 보관을 확인한다.
    assert env.connector.calls["archived_of"] and all(
        asked == [("workspace", ws_of(env, alive))] for asked in env.connector.calls["archived_of"])
    assert set(env.connector.calls["flow_state"]) == {alive["session"]}


# ---- T-P13·T-P14 capabilities ----

def test_p13_push_checking_has_no_archive_or_tab_create(env):
    job = create(env)
    sql(env, "UPDATE studio_jobs SET push_state='unknown' WHERE job_id=?", job["job_id"])
    shown = status(env, job)["job"]
    assert shown["capabilities"] == ["status"]
    denied(409, run, env, shown, "archive", "a1")
    denied(409, run, env, shown, "tab_create", "t1", prompt="새 탭")
    sql(env, "UPDATE studio_jobs SET push_state=NULL WHERE job_id=?", job["job_id"])
    env.service._pushing.add((ME.server_id, job["job_id"]))
    shown = status(env, job)["job"]
    assert shown["capabilities"] == ["status"]
    denied(409, run, env, shown, "archive", "a2")
    denied(409, run, env, shown, "tab_create", "t2", prompt="새 탭")
    assert env.connector.calls["archive"] == [] and env.connector.calls["ensure_tab"] == []


def test_p14_new_names_follow_existing_order(env):
    job = create(env)
    base = ["status", "message", "cancel", "compact", "complete", "prepare_push"]
    assert status(env, job)["job"]["capabilities"] == base + ["archive", "tab_create", "delete"]
    run(env, job, "tab_create", "t1", prompt="두 번째")
    assert status(env, job)["job"]["capabilities"] == base + ["archive", "tab_create", "tab_stop", "delete"]
    env.connector.raw = raw_view(job["session"], env.repo)
    env.connector.sessions[job["session"]]["pending"] = [QUESTION]
    assert status(env, job)["job"]["capabilities"] == base + ["flow", "flow_options", "question", "archive",
                                                                "tab_create", "tab_stop"]


# ---- T-P15~T-P18 생성과 이전 주제 ----

def test_p15_create_opens_new_workspace_per_topic(env):
    job = create(env)
    assert not hasattr(env.connector, "ensure_native_session")
    [call] = env.connector.calls["ensure_workspace_session"]
    assert call["request_id"] == CREATE["request_id"] and call["cwd"] == str(env.repo)
    assert call["title"] == CREATE["title"] and call["prompt"] == CREATE["prompt"]
    stored = row(env, job)
    assert stored["workspace"] == "ws_1" and stored["session"] == job["session"] == "ses_1"
    second = create(env, request_id="req_second")
    assert row(env, second)["workspace"] == "ws_2" and second["session"] != job["session"]
    again = create(env)
    assert again["job_id"] == job["job_id"] and len(env.connector.workspaces) == 2
    assert len(env.connector.calls["ensure_workspace_session"]) == 2     # 같은 요청은 다시 만들지 않는다
    db = sqlite3.connect(env.db)
    assert db.execute("SELECT COUNT(*) FROM studio_jobs").fetchone()[0] == 2
    db.close()


def test_p16_lost_response_rejection_and_unknown_outcome(env):
    env.connector.create_mode = "lost"
    denied(503, create, env)
    stored = env.service._by_request(ME.server_id, CREATE["request_id"])
    assert stored["session"] is None and stored["workspace"] is None
    job = create(env)                                                 # 같은 키로 만든 것을 찾아 기록한다
    assert row(env, job)["workspace"] == "ws_1" and job["session"] == "ses_1" and len(env.connector.workspaces) == 1
    env.connector.create_mode = "rejected"
    denied(503, create, env, request_id="req_rejected")
    stored = env.service._by_request(ME.server_id, "req_rejected")
    assert stored["session"] is None and stored["workspace"] is None
    env.connector.create_mode = "lost"
    denied(503, create, env, request_id="req_unknown")
    denied(409, create, env, request_id="req_unknown", title="다른 제목")   # 결과 불명은 같은 본문 재시도만
    assert row(env, create(env, request_id="req_unknown"))["workspace"] == "ws_2"


def test_p17_lead_order_uses_workspace_session(env):
    job = lead_job(env)
    env.connector.create_mode = "lost"
    denied(503, order, env, job)
    result = order(env, job)
    assert result["already_ordered"] is True and result["ordered_now"] is False
    stored = row(env, job)
    assert stored["workspace"] == "ws_1" and stored["session"] == "ses_1"
    assert len(env.connector.calls["ensure_workspace_session"]) == 2 and len(env.connector.workspaces) == 1
    denied(409, order, env, job)                                      # 발주는 한 번
    shown = status(env, job)["job"]
    assert [t["id"] for t in shown["tabs"]] == ["ses_1"] and "tab_create" in shown["capabilities"]


def test_p18_legacy_topic_has_single_main_tab(env):
    job = create(env)
    owned = status(env, job)
    old = legacy(env, job)
    shown = status(env, job)
    assert old["tabs"] == [dict(id=job["session"], title=CREATE["title"], main=True, state="waiting", pending=0)]
    assert old["capabilities"] == [c for c in owned["job"]["capabilities"] if c != "tab_create"]
    skip = {"capabilities"}
    assert {k: v for k, v in shown["job"].items() if k not in skip} == \
           {k: v for k, v in owned["job"].items() if k not in skip}
    assert shown["timeline"] == owned["timeline"] and shown["changes"] == owned["changes"]
    denied(409, run, env, old, "tab_create", "t1", prompt="새 탭")
    assert env.connector.calls["ensure_tab"] == []


# ---- T-P19~T-P24 탭 ----

def test_p19_tabs_order_limit_and_fallback(env):
    job = create(env)
    wid = ws_of(env, job)
    second = env.connector._session(wid, "둘째")
    env.connector._session(wid, "하위", subagent=True)
    gone = env.connector._session(wid, "보관됨")
    env.connector.sessions[gone]["archived"] = True
    third = env.connector._session(wid, "셋째")
    tabs = status(env, job)["job"]["tabs"]
    assert [t["id"] for t in tabs] == [job["session"], second, third]
    assert [t["main"] for t in tabs] == [True, False, False] and tabs[1]["title"] == "둘째"
    assert set(tabs[0]) == {"id", "title", "main", "state", "pending"}
    for n in range(18):
        env.connector._session(wid, f"탭 {n}")
    tabs = status(env, job)["job"]["tabs"]
    assert len(tabs) == 20 and tabs[0]["id"] == job["session"]
    env.connector.sessions[job["session"]]["archived"] = True          # 읽은 목록에 없어도 주 세션은 싣는다
    tabs = status(env, job)["job"]["tabs"]
    assert len(tabs) == 20 and [t["id"] for t in tabs if t["main"]] == [job["session"]]
    env.connector.sessions[job["session"]]["archived"] = False
    env.connector.tabs_down = True
    assert [t["id"] for t in status(env, job)["job"]["tabs"]] == [job["session"]]


def test_p20_status_with_tab(env):
    job = create(env)
    tab = run(env, job, "tab_create", "t1", prompt="검토해 줘")
    other = tab["tab"]
    env.connector.sessions[other]["items"] = [
        dict(seq=1, kind="user_message", actor="user", summary="검토해 줘", call_id=None, status=None,
             text=f"{env.repo}/src 를 검토해 줘", at="2026-01-01T00:00:00Z", origin="hejo"),
        dict(seq=2, kind="plugin", actor="parent", summary="", plugin_id="role-workflow", plugin_kind="mode-picker",
             plugin_item_id="card_1", data={}, at="2026-01-01T00:00:01Z"),
        dict(seq=3, kind="assistant_message", actor="parent", summary="좋아요", call_id=None, status=None,
             text="좋아요", at="2026-01-01T00:00:02Z")]
    env.connector.sessions[other]["pending"] = [QUESTION]
    first = status(env, tab["job"], tab=other)
    assert first["tab"] == other and [q["id"] for q in first["tab_questions"]] == ["perm_example_1"]
    assert first["changes"] == {"files": [], "commits": []}
    assert [i["kind"] for i in first["timeline"]] == ["user_message", "assistant_message"]
    assert str(env.repo) not in json.dumps(first)
    assert first["job"]["questions"] == []                            # job.questions는 주 세션 것
    env.connector.sessions[other]["items"].insert(0, dict(seq=0, kind="tool_call", actor="parent", summary="Read",
                                                          call_id="c0", status="completed", text=None,
                                                          at="2026-01-01T00:00:00Z"))
    second = status(env, tab["job"], tab=other)
    seqs = {i["summary"]: i["seq"] for i in second["timeline"]}
    assert {i["summary"]: i["seq"] for i in first["timeline"]}.items() <= seqs.items()
    plain = status(env, job)
    assert "tab" not in plain and "tab_questions" not in plain
    main = status(env, job, tab=job["session"])
    assert main["tab"] == job["session"] and main["tab_questions"] == main["job"]["questions"]
    assert {k: v for k, v in main.items() if k not in ("tab", "tab_questions")} == plain


def test_p21_message_to_tab(env):
    job = create(env)
    created = run(env, job, "tab_create", "t1", prompt="검토해 줘")
    tab, job = created["tab"], created["job"]
    done = run(env, job, "message", "m1", text="이것도 봐 줘", tab=tab)["job"]
    assert env.connector.sent == [(tab, "이것도 봐 줘", env.connector.sent[0][2])]
    assert done["revision"] == job["revision"] + 1
    for extra in (dict(model="model-example"), dict(reasoning="medium"), dict(access="auto"), dict(to="paseo")):
        denied(422, run, env, done, "message", "m2", text="x", tab=tab, **extra)
    env.connector.sessions[job["session"]]["state"] = "running"
    paused = run(env, status(env, done)["job"], "pause", "p1")["job"]
    env.connector.sessions[job["session"]]["state"] = "waiting"
    denied(409, run, env, paused, "message", "m3", text="x", tab=tab)
    resumed = run(env, paused, "resume", "r1")["job"]
    completed = run(env, resumed, "complete", "c1")["job"]
    denied(409, run, env, completed, "message", "m4", text="x", tab=tab)
    assert len(env.connector.sent) == 1
    # 주 세션 id를 tab으로 주면 기존 message 경로다.
    job2 = create(env, request_id="req_main")
    run(env, job2, "message", "m1", text="주 세션", tab=job2["session"], model="model-example")
    assert env.connector.sent[-1][0] == job2["session"]


def test_p22_tab_questions_attention_and_stop(env):
    job = create(env)
    created = run(env, job, "tab_create", "t1", prompt="검토해 줘")
    tab = created["tab"]
    env.connector.sessions[tab]["pending"] = [QUESTION]
    shown = status(env, job)["job"]
    assert [t["pending"] for t in shown["tabs"]] == [0, 1] and shown["attention"] == "question"
    answered = run(env, shown, "question", "q1", question_id="perm_example_1", action_id="deny", tab=tab)["job"]
    assert env.connector.answers == [(tab, "perm_example_1")] and answered["attention"] is None
    denied(422, run, env, answered, "tab_stop", "s0", tab=job["session"])
    stopped = run(env, answered, "tab_stop", "s1", tab=tab)["job"]
    assert env.connector.interrupts == [tab] and stopped["state"] == answered["state"]
    assert row(env, job)["state"] == "active"


def test_p23_tab_create_once_and_refusals(env):
    job = create(env)
    first = run(env, job, "tab_create", "t1", prompt="검토해 줘", title="시험 검토")
    assert first["tab"] in [t["id"] for t in first["job"]["tabs"]] and first["job"]["tabs"][-1]["title"] == "시험 검토"
    [call] = env.connector.calls["ensure_tab"]
    assert call["workspace"] == ws_of(env, job) and call["prompt"] == "검토해 줘" and call["cwd"] == str(env.repo)
    again = run(env, job, "tab_create", "t1", prompt="검토해 줘", title="시험 검토")
    assert again["tab"] == first["tab"] and len(env.connector.calls["ensure_tab"]) == 1
    denied(409, run, env, job, "tab_create", "t1", prompt="다른 글")         # 같은 request_id 다른 본문
    legacy_job = legacy(env, create(env, request_id="req_legacy"))
    denied(409, run, env, legacy_job, "tab_create", "t2", prompt="x")
    done = run(env, create(env, request_id="req_done"), "complete", "c1")["job"]
    denied(409, run, env, done, "tab_create", "t3", prompt="x")
    current = first["job"]
    for n in range(18):
        env.connector._session(ws_of(env, job), f"탭 {n}")
    current = status(env, current)["job"]
    assert len(current["tabs"]) == 20
    denied(409, run, env, current, "tab_create", "t4", prompt="x")
    assert len(env.connector.calls["ensure_tab"]) == 1


def test_p24_unknown_tab_is_404_without_calls(env):
    job = create(env)
    job = run(env, job, "tab_create", "t1", prompt="검토해 줘")["job"]
    stranger = create(env, request_id="req_stranger")
    env.connector.sessions[job["tabs"][1]["id"]]["pending"] = [QUESTION]
    env.connector.sessions[stranger["session"]]["pending"] = [QUESTION]
    for tab in (stranger["session"], "ses_random_1"):
        denied(404, status, env, job, tab=tab)
        denied(404, run, env, job, "message", "m1", text="x", tab=tab)
        denied(404, run, env, job, "question", "q1", question_id="perm_example_1", action_id="deny", tab=tab)
        denied(404, run, env, job, "tab_stop", "s1", tab=tab)
    assert env.connector.sent == [] and env.connector.answers == [] and env.connector.interrupts == []
    assert row(env, job)["revision"] == job["revision"]
    chat = chat_job(env)
    denied(404, status, env, chat, tab="ses_random_1")
