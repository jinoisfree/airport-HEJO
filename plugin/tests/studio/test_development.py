"""AT04·AT06·AT09의 서버 판정. 가짜 연결부·실행기와 실제 SQLite·임시 git 저장소·실제 스레드로 시험한다."""

import json
import os
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.consent import OneTimeConsent, fingerprint
from hejo_app.studio.development import Caller, JobService

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
CREATE = json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["request"]["body"]
JOB_KEYS = set(json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["response"]["job"])
PUSH_KEYS = set(json.loads((EXAMPLES / "studio-jobs-push-post-ok.json").read_text())["request"]["body"])
SECRET = "fake-secret-marker-0001"
REPOSITORY = "example-tools-repository"
DEV = Caller("server-a", frozenset({"dev"}))
OTHER = Caller("server-a", frozenset({"helper"}))


def git(repo, *args):
    env = dict(PATH=os.environ.get("PATH", "/usr/bin:/bin"), HOME=str(repo), GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME="Example", GIT_AUTHOR_EMAIL="user@example.com",
               GIT_COMMITTER_NAME="Example", GIT_COMMITTER_EMAIL="user@example.com")
    return subprocess.run(["git", "-C", str(repo), *args], check=True, env=env, capture_output=True,
                          text=True).stdout.strip()


def commit(repo, name, text):
    path = Path(repo) / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    git(repo, "add", name)
    git(repo, "commit", "-q", "-m", name)
    return git(repo, "rev-parse", "HEAD")


class FakeConnector:
    supports_compact = True
    def __init__(self):
        self.models = [dict(id="model-example", label="Model Example", context_max=100,
                            reasoning=[dict(id="medium", label="Medium")], default_reasoning="medium")]
        self.sessions = {}            # request_id -> session (연결부의 중복 방지 키)
        self.ensure_calls = 0
        self.sent = []                # (session, message_id)
        self.compacts = []
        self.interrupts = []
        self.status = "idle"
        self.usage = None
        self.fail_ensure = 0
        self.fail_send = 0
        self.before_ensure = None
        self.lock = threading.Lock()

    def catalog(self):
        return [dict(m) for m in self.models]

    def ensure_session(self, request_id, *, cwd, title, model, reasoning, guest_tool):
        assert os.path.isdir(cwd) and guest_tool["command"] == "guest-helper"
        if self.before_ensure:
            self.before_ensure()
        with self.lock:
            self.ensure_calls += 1
            if self.fail_ensure:
                self.fail_ensure -= 1
                # 생성은 됐지만 응답을 잃은 경우도 같은 키로 닫혀야 한다.
                self.sessions.setdefault(request_id, f"session_{len(self.sessions) + 1}")
                raise ConnectionError("lost")
            created = request_id not in self.sessions
            self.sessions.setdefault(request_id, f"session_{len(self.sessions) + 1}")
            return {"session": self.sessions[request_id], "created": created}

    def send(self, session, text, *, message_id, model=None, reasoning=None):
        with self.lock:
            self.sent.append((session, message_id))
            if self.fail_send:
                self.fail_send -= 1
                raise TimeoutError("unknown")

    def interrupt(self, session):
        self.interrupts.append(session)

    def compact(self, session, *, message_id):
        self.compacts.append((session, message_id))

    def snapshot(self, session):
        return dict(exists=True, status=self.status, model="model-example", reasoning="medium",
                    usage=self.usage, compacting=False)

    def timeline(self, session, limit=200):
        return [dict(seq=1, kind="tool_call", actor="child", summary="guest write", call_id="c1", status="done")]

    def workflow(self, session):
        return None


@pytest.fixture
def env(tmp_path):
    repo = tmp_path / "work" / "tool"
    repo.mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    base = commit(repo, "README.md", "base\n")
    state = SimpleNamespace(repo=repo, base=base, conflicts=[], recheck=[], pushes=[], push_result="pushed",
                            store=OneTimeConsent(), clock=[1000.0], targets=None, guest=[])
    state.targets = {"tool": SimpleNamespace(key="tool", repository=REPOSITORY, visibility="private", branch="main",
                                             paths=("src",), checkout=str(repo))}
    state.connector = FakeConnector()

    def inspect(checkout, branch, base, paths, *, remote="origin", others=()):
        assert checkout == str(repo) and remote == "origin"
        # 재확인은 대상 커밋을 기준으로 부른다.
        return list(state.recheck) if base == state.__dict__.get("pushed_commit") else list(state.conflicts)

    def pusher(request):
        state.pushes.append(request)
        if state.push_result == "raise":
            raise TimeoutError("lost response")
        return {"state": state.push_result, "commit": request["commit"]}

    def consent(profile, operation, body):
        return state.store.consume(fingerprint(profile, operation, body))

    def guest_tool(job):
        state.guest.append(job)
        return {"command": "guest-helper", "args": ["tool-bridge", job["job_id"]], "env": {}}

    def make():
        return JobService(tmp_path / "hermes_home" / "hejo.db", connector=state.connector,
                          targets=lambda: dict(state.targets), inspect=inspect, consent=consent, pusher=pusher,
                          guest_tool=guest_tool, clock=lambda: state.clock[0])

    state.inspect = inspect
    state.make = make
    state.service = make()
    return state


def denied(status, fn, *args, **kwargs):
    with pytest.raises(ApiError) as exc:
        fn(*args, **kwargs)
    assert exc.value.status == status, exc.value.code
    return exc.value


def create(env, caller=DEV, **changes):
    return env.service.command(caller, dict(CREATE, **changes))["job"]


def control(env, job, command, request_id, caller=DEV, **extra):
    return env.service.command(caller, dict(command=command, request_id=request_id, job_id=job["job_id"],
                                            revision=job["revision"], **extra))["job"]


def prepared(env, job, request_id="prep_1"):
    commit(env.repo, "src/tool.py", "print('ok')\n" + request_id)
    result = env.service.command(DEV, dict(command="prepare_push", request_id=request_id, job_id=job["job_id"],
                                           revision=job["revision"]))
    env.pushed_commit = result["push"]["commit"]
    return result


def push_body(result, request_id="push_1"):
    job, push = result["job"], result["push"]
    return dict(request_id=request_id, job_id=job["job_id"], revision=job["revision"],
                **{k: push[k] for k in ("approval_id", "target", "remote", "branch", "commit", "base",
                                        "checks_sha256")})


def approve(env, body):
    return env.store.approve("dev", "push", body)


# ---- 생성·목록·상태 ----

def test_create_contract_shape_and_usage_passthrough(env):
    job = create(env)
    assert set(job) == JOB_KEYS
    assert job["revision"] == 0 and job["job_id"].startswith("job_") and job["request_id"] == CREATE["request_id"]
    assert job["state"] == "waiting" and job["usage"] is None and job["session"] == "session_1"
    assert job["models"] == [dict(id="model-example", label="Model Example",
                                  reasoning=[dict(id="medium", label="Medium")], default_reasoning="medium")]
    assert job["preview"] == CREATE["prompt"][:120]
    assert "prepare_push" in job["capabilities"] and "push" not in job["capabilities"]
    env.connector.usage = {"used": 25, "max": 100}
    status = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))
    assert status["job"]["usage"] == {"used": 25, "max": 100}
    assert status["timeline"] == [dict(seq=1, kind="tool_call", actor="child", summary="guest write")]
    assert status["changes"] == {"files": [], "commits": []}
    for bad in ({"used": 0, "max": 0}, {"used": 5}, {"used": 101, "max": 100}, {"used": True, "max": 100}):
        env.connector.usage = bad
        assert env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]["usage"] is None
    items = env.service.command(DEV, dict(command="list", developer="dev"))["items"]
    assert [i["job_id"] for i in items] == [job["job_id"]]
    assert env.connector.ensure_calls == 1 and len(env.connector.sent) == 1
    assert env.guest == [dict(job_id=job["job_id"], target="tool", paths=["src"])]


def test_same_request_concurrent(env):
    entered = threading.Barrier(2, timeout=5)
    both_inside = threading.Event()
    calls = []
    original = env.service._targets

    def targets():
        calls.append(1)
        if len(calls) == 2:
            both_inside.set()
        return original()

    env.service._targets = targets
    # 첫 생성자가 세션을 만드는 동안 두 번째 요청도 이미 진입해 있게 강제한다.
    env.connector.before_ensure = lambda: both_inside.wait(5)

    def run(_):
        entered.wait()
        return create(env)["job_id"]

    with ThreadPoolExecutor(max_workers=2) as pool:
        ids = list(pool.map(run, range(2)))
    assert ids[0] == ids[1]
    assert env.connector.ensure_calls == 1 and len(env.connector.sent) == 1
    reopened = env.make()
    assert [i["job_id"] for i in reopened.command(DEV, dict(command="list", developer="dev"))["items"]] == ids[:1]
    other = create(env, request_id="req_example_2")
    assert other["job_id"] != ids[0] and env.connector.ensure_calls == 2


def test_different_body_same_request_conflicts(env):
    job = create(env)
    denied(409, create, env, title="다른 제목")
    denied(409, create, env, model=None)
    assert create(env)["job_id"] == job["job_id"]
    assert env.connector.ensure_calls == 1 and len(env.connector.sent) == 1


def test_connector_unavailable_without_duplicate_session(env):
    env.connector.fail_ensure = 1
    error = denied(503, create, env)
    assert error.code == "studio_unavailable"
    queued = env.service.command(DEV, dict(command="list", developer="dev"))["items"][0]
    assert queued["session"] is None and queued["capabilities"] == ["status", "cancel"]
    env.connector.fail_send = 1
    denied(503, create, env)
    job = create(env)
    assert job["job_id"] == queued["job_id"] and job["session"] == "session_1"
    assert env.connector.sessions == {CREATE["request_id"]: "session_1"}
    # 첫 요청은 같은 메시지 ID로만 다시 보낸다(연결부가 중복을 닫는다).
    assert len({mid for _, mid in env.connector.sent}) == 1
    sent = len(env.connector.sent)
    assert create(env)["job_id"] == job["job_id"] and len(env.connector.sent) == sent


def test_empty_catalog_blocks_create_and_message(env):
    env.connector.models = []
    denied(503, create, env)
    assert env.connector.ensure_calls == 0
    assert env.service.command(DEV, dict(command="list", developer="dev"))["items"] == []
    env.connector.models = FakeConnector().models
    job = create(env)
    env.connector.models = []
    assert job["models"] and env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]["models"] == []
    denied(503, control, env, job, "message", "msg_1", text="계속")
    assert len(env.connector.sent) == 1
    env.connector.models = FakeConnector().models
    denied(422, create, env, request_id="req_x", model="not-in-catalog")
    denied(422, create, env, request_id="req_y", reasoning="extreme")


def test_unassigned_and_scope(env):
    denied(403, create, env, OTHER)
    job = create(env)
    denied(403, env.service.command, OTHER, dict(command="status", job_id=job["job_id"]))
    denied(403, env.service.command, OTHER, dict(command="list", developer="dev"))
    denied(403, control, env, job, "pause", "p1", OTHER)
    denied(404, env.service.command, Caller("server-b", frozenset({"dev"})), dict(command="status", job_id=job["job_id"]))
    denied(404, env.service.command, DEV, dict(command="status", job_id="job_missing"))


def test_unknown_or_missing_target_blocked(env):
    denied(403, create, env, request_id="r4", target="docs")
    denied(403, create, env, request_id="r5", target="skill")       # 정책 파일에 없는 논리 대상
    job = create(env)
    env.targets.clear()                                               # 정책 파일 없음·형식 오류는 빈 사전
    denied(403, create, env, request_id="r6")
    denied(403, control, env, job, "message", "m1", text="계속")
    denied(403, control, env, job, "prepare_push", "pp1")
    assert env.connector.ensure_calls == 1 and env.pushes == []


def test_stale_revision_and_idempotent_commands(env):
    job = create(env)
    env.connector.status = "running"
    paused = control(env, job, "pause", "p1")
    assert paused["revision"] == 1 and paused["state"] == "paused" and len(env.connector.interrupts) == 1
    assert control(env, job, "pause", "p1")["revision"] == 1 and len(env.connector.interrupts) == 1
    denied(409, control, env, job, "resume", "r1")                    # 오래된 revision
    resumed = control(env, paused, "resume", "r1")
    assert resumed["revision"] == 2
    message = control(env, resumed, "message", "m1", text="계속해")
    assert message["revision"] == 3
    assert control(env, resumed, "message", "m1", text="계속해")["revision"] == 3
    denied(409, control, env, resumed, "message", "m1", text="다른 문장")
    assert len(env.connector.sent) == 2


def test_compact_only_idle_once(env):
    job = create(env)
    env.connector.status = "running"
    denied(409, control, env, job, "compact", "c1")
    env.connector.status = "idle"
    after = control(env, job, "compact", "c2")
    control(env, job, "compact", "c2")
    assert len(env.connector.compacts) == 1 and after["revision"] == 1


def test_unknown_command_and_extra_fields(env):
    job = create(env)
    for body in (dict(command="push", job_id=job["job_id"]), dict(command="execute", job_id=job["job_id"]),
                 dict(command="approve", job_id=job["job_id"])):
        denied(422, env.service.command, DEV, body)
    denied(422, create, env, request_id="r9", cwd="/tmp")
    denied(422, create, env, request_id="r9", session="session_1")
    denied(422, control, env, job, "message", "m1", text="x", session="session_2")
    denied(422, control, env, job, "pause", "p1", token="abc")
    denied(422, env.service.command, DEV, dict(command="status", job_id=job["job_id"], path="/etc"))
    result = prepared(env, job)
    body = push_body(result)
    approve(env, body)
    denied(422, env.service.push, DEV, dict(body, approved=True))
    denied(422, env.service.push, DEV, {k: v for k, v in body.items() if k != "base"})
    assert env.pushes == []
    assert env.service.push(DEV, body)["push"]["state"] == "pushed"


# ---- 푸시 ----

def test_push_success_once(env):
    job = create(env)
    result = prepared(env, job)
    push = result["push"]
    assert set(push) == {"approval_id", "target", "remote", "branch", "commit", "base", "files", "summary",
                         "checks", "checks_sha256", "conflicts", "expires_at"}
    assert push["base"] == env.base and push["files"] == ["src/tool.py"] and push["conflicts"] == []
    assert all(c["passed"] for c in push["checks"]) and result["job"]["revision"] == job["revision"]
    assert env.pushes == []                                            # 준비는 아무것도 보내지 않는다
    body = push_body(result)
    assert set(body) == PUSH_KEYS
    approve(env, body)
    done = env.service.push(DEV, body)
    assert done["push"] == {"state": "pushed", "commit": push["commit"]}
    assert done["job"]["state"] == "completed" and done["job"]["completed"] is True
    assert done["job"]["capabilities"] == ["status", "reopen"] and done["job"]["revision"] == job["revision"] + 1
    assert len(env.pushes) == 1 and env.pushes[0]["commit"] == push["commit"]
    approve(env, body)
    denied(409, env.service.push, DEV, body)
    assert len(env.pushes) == 1


def test_approval_consumed_once(env):
    job = create(env)
    body = push_body(prepared(env, job))
    approve(env, body)
    approve(env, body)
    clients = [env.make(), env.make()]                                 # 서로 다른 클라이언트(별도 서비스·연결)
    ready = threading.Barrier(2, timeout=5)

    def run(service):
        ready.wait()
        try:
            return service.push(DEV, dict(body))["push"]["state"]
        except ApiError as exc:
            return exc.status

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = sorted(map(str, pool.map(run, clients)))
    assert results == ["409", "pushed"]
    assert len(env.pushes) == 1
    restarted = env.make()
    approve(env, body)
    denied(409, restarted.push, DEV, body)
    denied(409, restarted.command, DEV, dict(command="prepare_push", request_id="again", job_id=job["job_id"],
                                             revision=job["revision"] + 1))
    assert len(env.pushes) == 1


@pytest.mark.parametrize("outcome", ["pushed", "not_pushed", "unknown"])
def test_lost_response_no_reexecution(env, outcome):
    job = create(env)
    result = prepared(env, job)
    body = push_body(result)
    approve(env, body)
    env.push_result = "raise"
    lost = env.service.push(DEV, body)
    assert lost["push"]["state"] == "unknown" and lost["job"]["capabilities"] == ["status", "recheck"]
    assert len(env.pushes) == 1
    # 결과 불명 뒤에는 재확인만 받는다. 같은 승인·같은 지문으로는 어느 경우에도 다시 실행하지 않는다.
    approve(env, body)
    denied(409, env.service.push, DEV, body)
    denied(409, env.service.command, DEV, dict(command="prepare_push", request_id="p2", job_id=job["job_id"],
                                               revision=lost["job"]["revision"]))
    env.recheck = {"pushed": [], "not_pushed": ["remote_moved"], "unknown": ["remote_unknown"]}[outcome]
    service = env.make()                                               # 플러그인 재시작
    checked = service.command(DEV, dict(command="recheck", job_id=job["job_id"]))
    assert checked["push"] == {"state": outcome, "commit": result["push"]["commit"]}
    denied(409, service.push, DEV, body)
    denied(409, service.push, DEV, dict(body, revision=checked["job"]["revision"]))
    assert len(env.pushes) == 1
    env.push_result = "pushed"
    if outcome == "pushed":
        assert checked["job"]["state"] == "completed" and checked["job"]["capabilities"] == ["status", "reopen"]
        denied(409, service.command, DEV, dict(command="recheck", job_id=job["job_id"]))
    elif outcome == "unknown":
        assert checked["job"]["capabilities"] == ["status", "recheck"]
        denied(409, service.command, DEV, dict(command="prepare_push", request_id="p3", job_id=job["job_id"],
                                               revision=checked["job"]["revision"]))
    else:
        assert "prepare_push" in checked["job"]["capabilities"]
        again = service.command(DEV, dict(command="prepare_push", request_id="p4", job_id=job["job_id"],
                                          revision=checked["job"]["revision"]))
        assert again["push"]["approval_id"] != body["approval_id"]
        fresh = push_body(again, "push_2")
        denied(403, service.push, DEV, fresh)                          # 새 사용자 확인 없이는 실행 0
        assert len(env.pushes) == 1
        approve(env, fresh)
        assert service.push(DEV, fresh)["push"]["state"] == "pushed"
        assert len(env.pushes) == 2 and env.pushes[1]["approval_id"] == fresh["approval_id"]
    assert sum(1 for p in env.pushes if p["approval_id"] == body["approval_id"]) == 1


def test_expired_approval_and_missing_consent(env):
    job = create(env)
    body = push_body(prepared(env, job))
    denied(403, env.service.push, DEV, body)                           # 동의 없음
    approve(env, body)
    env.clock[0] += 31
    denied(403, env.service.push, DEV, body)                           # 30초 만료
    assert env.pushes == []
    again = env.service.command(DEV, dict(command="prepare_push", request_id="p2", job_id=job["job_id"],
                                          revision=job["revision"]))
    fresh = push_body(again, "push_2")
    approve(env, fresh)
    assert env.service.push(DEV, fresh)["push"]["state"] == "pushed" and len(env.pushes) == 1


def test_target_changes_after_prepare_block_push(env):
    job = create(env)
    result = prepared(env, job)
    body = push_body(result)
    approve(env, body)
    for field, value in (("branch", "other"), ("commit", "e" * 40), ("target", "skill"), ("remote", "mirror")):
        changed = dict(body, **{field: value})
        approve(env, changed)
        denied(403, env.service.push, DEV, changed)
    commit(env.repo, "src/late.py", "late\n")                         # 준비 뒤 커밋 변경
    denied(409, env.service.push, DEV, body)
    assert env.pushes == []


def test_conflict_blocks_push(env):
    job = create(env)
    env.conflicts = ["uncommitted_changes"]
    result = prepared(env, job)
    assert result["push"]["conflicts"] == ["uncommitted_changes"] and result["job"]["conflict"] == "uncommitted_changes"
    body = push_body(result)
    approve(env, body)
    denied(409, env.service.push, DEV, body)
    env.conflicts = []
    again = env.service.command(DEV, dict(command="prepare_push", request_id="p2", job_id=job["job_id"],
                                          revision=job["revision"]))
    fresh = push_body(again, "push_2")
    approve(env, fresh)
    env.conflicts = ["remote_moved"]                                   # 준비 뒤 생긴 충돌
    denied(409, env.service.push, DEV, fresh)
    assert env.pushes == []
    env.conflicts = []
    assert env.service.push(DEV, fresh)["push"]["state"] == "pushed"   # 동의는 소비되지 않았다


def test_push_scope_rejections(env):
    job = create(env)
    body = push_body(prepared(env, job))
    approve(env, body)
    denied(403, env.service.push, OTHER, body)
    denied(409, env.service.push, DEV, dict(body, revision=body["revision"] + 1))
    env.targets.clear()
    denied(403, env.service.push, DEV, body)
    assert env.pushes == []


def test_no_secrets_or_real_names_in_responses(env, tmp_path):
    long_prompt = "가" * 200 + SECRET
    job = create(env, prompt=long_prompt)
    status = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))
    result = prepared(env, job)
    body = push_body(result)
    approve(env, body)
    done = env.service.push(DEV, body)
    text = json.dumps([job, status, result, done], ensure_ascii=False)
    for forbidden in (SECRET, REPOSITORY, str(tmp_path), str(env.repo)):
        assert forbidden not in text
    assert job["preview"] == long_prompt[:120]
    import sqlite3
    with sqlite3.connect(tmp_path / "hermes_home" / "hejo.db") as db:
        dump = "\n".join(db.iterdump())
    for forbidden in (SECRET, REPOSITORY, str(env.repo)):
        assert forbidden not in dump


def test_compact_not_offered_when_connector_cannot_compact(env):
    job = create(env)
    env.connector.supports_compact = False
    env.connector.status = "idle"
    assert "compact" not in env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]["capabilities"]
    denied(409, control, env, job, "compact", "c9")
    assert env.connector.compacts == []
