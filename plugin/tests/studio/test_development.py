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
from hejo_app.studio import conflicts
from hejo_app.studio.development import Caller, JobService
from test_development_flow import Mac, disconnect
from test_development_lead import landed, origin, send_commit

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
CREATE = json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["request"]["body"]
JOB_KEYS = set(json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["response"]["job"])
PUSH = json.loads((EXAMPLES / "studio-jobs-post-prepare-push.json").read_text())["response"]["push"]
SECRET = "fake-secret-marker-0001"
REPOSITORY = "example-tools-repository"
DEV = Caller("server-a", frozenset({"dev"}), written_by="user")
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
    state = SimpleNamespace(repo=repo, base=base, bare=origin(repo), pushes=[], push="sent", clock=[1000.0],
                            targets=None, guest=[])
    state.mac = Mac(tmp_path, state.clock)
    state.targets = {"tool": SimpleNamespace(key="tool", repository=REPOSITORY, visibility="private", branch="main",
                                             paths=("src",), checkout=str(repo))}
    state.connector = FakeConnector()

    def pusher(request):
        """state.push: sent(올라감), answer_lost(올라갔는데 답을 잃음), lost(올라가지 않음)."""
        state.pushes.append(request)
        if state.push != "lost":
            send_commit(dict(request, repository=request["checkout"]))
        if state.push != "sent":
            raise TimeoutError("lost response")
        return {"state": "pushed", "commit": request["commit"]}

    def guest_tool(job):
        state.guest.append(job)
        return {"command": "guest-helper", "args": ["tool-bridge", job["job_id"]], "env": {}}

    def make():
        service = JobService(tmp_path / "hermes_home" / "hejo.db", connector=state.connector,
                             targets=lambda: dict(state.targets), inspect=conflicts.inspect,
                             consent=state.mac.consent, pusher=pusher, guest_tool=guest_tool,
                             clock=lambda: state.clock[0])
        # 이 파일은 이전 격리 실행(runtime isolated) 작업의 판정을 시험한다. Paseo 세션 작업은 test_development_flow.py.
        service.new_runtime = "isolated"
        return service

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


def review(env, job, request_id):
    return env.service.command(DEV, dict(command="prepare_push", request_id=request_id, job_id=job["job_id"],
                                         revision=job["revision"]))


def prepared(env, job, request_id="prep_1"):
    """개발이 커밋을 남긴 뒤 푸시 검토를 열었다."""
    commit(env.repo, "src/tool.py", "print('ok')\n" + request_id)
    return review(env, job, request_id)


def approve(env, record, service=None):
    return (service or env.service).approve(DEV, env.mac.sign(record))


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
    # 순번은 원본의 두 배(상태 블록 report 카드가 2n+1을 쓴다). 그 밖의 항목은 text·card가 null이다.
    assert status["timeline"] == [dict(seq=2, kind="tool_call", actor="child", summary="guest write", call_id="c1",
                                       status="done", text=None, card=None, at=None,   # 시각을 모르면 null
                                       origin=None)]                                    # user_message가 아니면 null
    assert job["runtime"] == "isolated" and job["flow"] is None and job["flow_note"] is None and job["questions"] == []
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
    assert queued["session"] is None and queued["capabilities"] == ["status", "cancel", "archive"]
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
    # 화면에는 직전 확인값이 남아도 보내기에서는 새로 확인해 막는다.
    assert job["models"] and env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]["models"] == job["models"]
    denied(503, control, env, job, "message", "msg_1", text="계속")
    assert env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]["models"] == []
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
    for command in ("push", "execute", "approve", "recheck"):
        denied(422, env.service.command, DEV, dict(command=command, job_id=job["job_id"]))
    denied(422, env.service.command, DEV, dict(command="approve", approval_id="apr_x"))   # 승인은 이 길로 오지 않는다
    denied(422, create, env, request_id="r9", cwd="/tmp")
    denied(422, create, env, request_id="r9", session="session_1")
    denied(422, control, env, job, "message", "m1", text="x", session="session_2")
    denied(422, control, env, job, "pause", "p1", token="abc")
    denied(422, env.service.command, DEV, dict(command="status", job_id=job["job_id"], path="/etc"))


# ---- 푸시(서버가 직접 보내는 길) ----

def test_push_success_once(env):
    job = create(env)
    result = prepared(env, job)
    push, record = result["push"], result["push"]["approval"]
    assert set(push) == set(PUSH) and set(record) == set(PUSH["approval"])
    assert push["base"] == env.base and push["files"] == ["src/tool.py"] and push["conflicts"] == []
    assert all(c["passed"] for c in push["checks"]) and result["job"]["revision"] == job["revision"]
    assert env.pushes == []                                            # 검토는 아무것도 보내지 않는다
    done = approve(env, record)
    assert done["push"] == {"state": "pushed", "commit": push["commit"]} and landed(env.bare) == push["commit"]
    assert done["job"]["state"] == "completed" and done["job"]["completed"] is True
    assert done["job"]["capabilities"] == ["status", "reopen", "archive", "delete"]
    assert done["job"]["revision"] == job["revision"] + 2              # 보내기 전 기록과 완료
    assert len(env.pushes) == 1 and env.pushes[0]["commit"] == push["commit"]
    denied(409, approve, env, record)
    assert len(env.pushes) == 1


def test_isolated_push_sends_the_branch_and_checks_its_name(env):
    """이전 격리 실행 작업은 대상 브랜치의 커밋을 올리고, 작업 사본이 다른 브랜치면 막힌다."""
    job = create(env)
    head = prepared(env, job)["push"]["commit"]
    git(env.repo, "checkout", "-q", "-b", "other")
    push = review(env, job, "p2")["push"]
    assert push["commit"] == head and push["conflicts"] == ["wrong_branch"] and push["approval"] is None


def test_approval_consumed_once(env):
    job = create(env)
    record = prepared(env, job)["push"]["approval"]
    clients = [env.make(), env.make()]                                 # 서로 다른 클라이언트(별도 서비스·연결)
    ready = threading.Barrier(2, timeout=5)

    def run(service):
        body = env.mac.sign(record)
        ready.wait()
        try:
            return service.approve(DEV, body)["push"]["state"]
        except ApiError as exc:
            return exc.status

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = sorted(map(str, pool.map(run, clients)))
    assert results == ["409", "pushed"]
    assert len(env.pushes) == 1
    env.service = env.make()
    denied(409, approve, env, record)
    denied(409, review, env, dict(job, revision=job["revision"] + 1), "again")
    assert len(env.pushes) == 1


@pytest.mark.parametrize("outcome", ["pushed", "not_pushed", "unknown"])
def test_lost_response_no_reexecution(env, outcome):
    job = create(env)
    push = prepared(env, job)["push"]
    record = push["approval"]
    env.push = "answer_lost" if outcome == "pushed" else "lost"
    lost = approve(env, record)
    if outcome == "pushed":                                            # 답을 잃었어도 원격에 있으면 완료다
        assert lost["push"] == {"state": "pushed", "commit": push["commit"]} and lost["job"]["state"] == "completed"
    else:
        assert lost["push"] == {"state": "unknown", "commit": push["commit"]} and lost["job"]["capabilities"] == ["status"]
        denied(409, review, env, lost["job"], "p2")
    assert len(env.pushes) == 1
    denied(409, approve, env, record)
    if outcome == "unknown":
        disconnect(env)
    env.push, env.service = "sent", env.make()                         # 플러그인 재시작
    env.service.tick()
    checked = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]
    denied(409, approve, env, record)
    assert len(env.pushes) == 1                                        # 확인은 다시 보내지 않는다
    if outcome == "pushed":
        assert checked["capabilities"] == ["status", "reopen", "archive", "delete"]
    elif outcome == "unknown":
        assert checked["capabilities"] == ["status"]
        denied(409, review, env, checked, "p3")
    else:
        assert "prepare_push" in checked["capabilities"]
        fresh = review(env, checked, "p4")["push"]["approval"]
        assert fresh["approval_id"] != record["approval_id"]
        denied(403, env.service.approve, DEV, {"approval_id": fresh["approval_id"]})   # 새 서명 없이는 실행 0
        assert len(env.pushes) == 1
        assert approve(env, fresh)["push"]["state"] == "pushed" and landed(env.bare) == push["commit"]
        assert len(env.pushes) == 2 and env.pushes[1]["approval_id"] == fresh["approval_id"]
    assert sum(1 for p in env.pushes if p["approval_id"] == record["approval_id"]) == 1


def test_watch_reads_the_remote_anew_in_the_checkout_of_the_job(env):
    """결과를 모르는 푸시는 주기 감시가 작업의 사본에서 원격을 새로 읽어 정한다. 그 자리의 설정이 다른 저장소로 바뀌었으면 단정하지 않는다."""
    job = create(env)
    push = prepared(env, job)["push"]
    env.push = "lost"
    assert approve(env, push["approval"])["push"]["state"] == "unknown"
    git(env.repo, "push", "-q", str(env.bare), "main")                 # 늦게 닿았다. 주소로 보내 사본의 추적 참조는 옛 값이다
    assert landed(env.bare) == push["commit"] and git(env.repo, "rev-parse", "refs/remotes/origin/main") == env.base

    other = env.repo.with_name("skill")
    other.mkdir()
    git(other, "init", "-q", "-b", "main")
    commit(other, "README.md", "other\n")
    origin(other)
    tool = env.targets["tool"]

    def watched(checkout):
        env.targets["tool"] = SimpleNamespace(**{**vars(tool), "checkout": str(checkout)})
        env.clock[0] += 60
        env.service.tick()
        env.targets["tool"] = tool
        return env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]

    checked = watched(other)                                           # 다른 저장소에 없는 것으로는 '올라가지 않음'이 아니다
    assert (checked["state"], checked["capabilities"]) == ("waiting", ["status"])
    checked = watched(env.repo)
    assert (checked["state"], checked["completed"]) == ("completed", True) and len(env.pushes) == 1


def test_expired_signature_and_approval(env):
    job = create(env)
    record = prepared(env, job)["push"]["approval"]
    denied(403, env.service.approve, DEV, {"approval_id": record["approval_id"]})   # 서명 없음
    late = env.mac.sign(record)
    env.clock[0] += 60
    denied(403, env.service.approve, DEV, late)                        # 서명은 60초
    env.clock[0] += 24 * 3600 - 60
    denied(409, approve, env, record)                                  # 승인 기록은 24시간
    assert env.pushes == []
    fresh = review(env, job, "p2")["push"]["approval"]
    assert approve(env, fresh)["push"]["state"] == "pushed" and len(env.pushes) == 1


def test_target_changes_after_prepare_block_push(env):
    job = create(env)
    record = prepared(env, job)["push"]["approval"]
    for field, value in (("branch", "other"), ("commit", "e" * 40), ("target", "skill"), ("remote", "mirror")):
        denied(403, approve, env, dict(record, **{field: value}))
    commit(env.repo, "src/late.py", "late\n")                         # 검토 뒤 커밋 변경
    denied(409, approve, env, record)
    assert env.pushes == []


def test_conflict_blocks_push(env):
    job = create(env)
    left = env.repo / "src/left.py"
    left.parent.mkdir()
    left.write_text("left\n")
    result = prepared(env, job)
    push = result["push"]
    assert push["conflicts"] == ["uncommitted_changes"] == [r["code"] for r in push["reasons"]]
    assert push["approval"] is None and push["expires_at"] is None and "conflict" not in result["job"]
    assert {c["name"]: c["passed"] for c in push["checks"]} == dict(policy=True, conflicts=False, paths=True, changes=True)
    left.unlink()
    record = review(env, job, "p2")["push"]["approval"]
    left.write_text("left\n")                                          # 검토 뒤 생긴 충돌
    error = denied(409, approve, env, record)
    assert [r["code"] for r in error.details["reasons"]] == ["uncommitted_changes"] and env.pushes == []
    left.unlink()
    denied(409, approve, env, record)                                  # 쓴 승인은 되살아나지 않는다
    fresh = review(env, job, "p3")["push"]["approval"]
    assert fresh["approval_id"] != record["approval_id"] and approve(env, fresh)["push"]["state"] == "pushed"


def test_no_new_commit_is_one_reason(env):
    job = create(env)
    push = review(env, job, "p1")["push"]
    assert push["commit"] == env.base and push["conflicts"] == ["no_changes"] == [r["code"] for r in push["reasons"]]
    assert {c["name"]: c["passed"] for c in push["checks"]}["changes"] is False and push["approval"] is None


def test_push_scope_rejections(env):
    job = create(env)
    record = prepared(env, job)["push"]["approval"]
    denied(403, env.service.approve, OTHER, env.mac.sign(record))
    env.targets.clear()
    denied(403, approve, env, record)
    assert env.pushes == []


def test_no_secrets_or_real_names_in_responses(env, tmp_path):
    long_prompt = "가" * 200 + SECRET
    job = create(env, prompt=long_prompt)
    status = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))
    result = prepared(env, job)
    done = approve(env, result["push"]["approval"])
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


# ---- 준비 상태와 대화 모드 ----

CHAT_CREATE = json.loads((EXAMPLES / "studio-jobs-post-create-chat.json").read_text())["request"]["body"]
CHAT_JOB = json.loads((EXAMPLES / "studio-jobs-post-create-chat.json").read_text())["response"]["job"]
LIST_CHAT = json.loads((EXAMPLES / "studio-jobs-post-list-chat.json").read_text())["response"]
MISSING = LIST_CHAT["readiness"]
READY = {"state": "ready", "message": "개발 준비가 됐어요.", "guide_url": None}
STOPPED = {"state": "daemon_stopped", "message": "Paseo가 실행 중이 아니어서 Paseo를 켤 때까지 일반 대화로 도와드려요.",
           "guide_url": "https://paseo.sh/download"}


class FakeChat:
    """대화 모드 연결 가짜. open은 key마다, send는 client_message_id마다 하나다."""

    def __init__(self):
        self.topics = {}
        self.opened = []
        self.sent, self.writers = [], []               # 보낸 글과, 같은 순서의 글쓴이
        self.interrupts = []
        self.is_busy = False
        self.fail_open = 0
        self.fail_send = 0
        self.history = []

    def open(self, developer, title, key):
        self.opened.append((developer, title, key))
        if self.fail_open:
            self.fail_open -= 1
            raise TimeoutError("lost")
        return self.topics.setdefault(key, f"topic_{len(self.topics) + 1}")

    def send(self, topic_id, developer, text, client_message_id, *, written_by="system"):
        if self.fail_send:
            self.fail_send -= 1
            raise TimeoutError("lost")
        self.sent.append((topic_id, developer, text, client_message_id))
        self.writers.append(written_by)

    def interrupt(self, topic_id, developer):
        self.interrupts.append((topic_id, developer))

    def busy(self, topic_id):
        if isinstance(self.is_busy, Exception):
            raise self.is_busy
        return self.is_busy

    def messages(self, topic_id):
        return list(self.history)


class Forbidden:
    """대화 모드에서 불리면 안 되는 의존성. 속성 접근·호출을 모두 기록하고 실패한다."""

    def __init__(self, name, calls):
        self._name, self._calls = name, calls

    def __getattr__(self, attr):
        self._calls.append(f"{self._name}.{attr}")
        raise AssertionError(f"{self._name}.{attr} must not be used")

    def __call__(self, *args, **kwargs):
        self._calls.append(self._name)
        raise AssertionError(f"{self._name} must not be called")


@pytest.fixture
def chat_env(env, tmp_path):
    env.ready = [dict(MISSING)]
    env.chat = FakeChat()
    env.calls = []

    def make_chat(chat=env.chat, **real):
        service = JobService(tmp_path / "hermes_home" / "hejo.db",
                             connector=real.get("connector", Forbidden("connector", env.calls)),
                             targets=lambda: dict(env.targets),
                             inspect=real.get("inspect", Forbidden("inspect", env.calls)),
                             consent=real.get("consent", Forbidden("consent", env.calls)),
                             pusher=real.get("pusher", Forbidden("pusher", env.calls)),
                             guest_tool=real.get("guest_tool", Forbidden("guest_tool", env.calls)),
                             clock=lambda: env.clock[0], readiness=lambda: env.ready[0], chat=chat)
        if not real:
            service.read_head = Forbidden("git.head", env.calls)
            service.read_changes = Forbidden("git.changes", env.calls)
        service.new_runtime = "isolated"
        return service

    env.make_chat = make_chat
    env.service = make_chat()
    return env


def chat_create(env, caller=DEV, **changes):
    return env.service.command(caller, dict(CHAT_CREATE, **changes))["job"]


def test_chat_create_one_topic_one_send_with_notice(chat_env):
    env = chat_env
    job = chat_create(env)
    assert set(job) == JOB_KEYS == set(CHAT_JOB)
    assert job["mode"] == "chat" and job["topic_id"] == "topic_1" and job["revision"] == 0
    assert job["state"] == "waiting" and job["busy"] is False
    assert job["capabilities"] == ["status", "message", "complete", "cancel", "archive", "delete"]
    assert job["archived"] is False and job["tabs"] == []
    for key in ("model", "reasoning", "usage", "session", "workflow"):
        assert job[key] is None
    assert job["models"] == []
    assert env.chat.opened == [("dev", CHAT_CREATE["title"], f"server-a:{job['job_id']}")]
    [(topic, developer, text, message_id)] = env.chat.sent
    assert topic == "topic_1" and developer == "dev"
    notice, prompt = text.split("\n\n", 1)
    assert notice == f"[개발 준비 안내] {MISSING['message']} 안내: {MISSING['guide_url']}"
    assert prompt == CHAT_CREATE["prompt"]
    # 같은 request_id 재전송은 주제 하나, 전송 한 번이다(재시작 뒤에도).
    assert chat_create(env)["job_id"] == job["job_id"]
    assert env.make_chat().command(DEV, dict(CHAT_CREATE))["job"]["job_id"] == job["job_id"]
    assert len(env.chat.opened) == 1 and len(env.chat.sent) == 1
    env.chat.is_busy = True
    running = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]
    assert {k: running[k] for k in ("state", "busy", "capabilities")} == \
           {k: CHAT_JOB[k] for k in ("state", "busy", "capabilities")}
    assert env.calls == []


def test_chat_create_rejections(chat_env):
    env = chat_env
    job = chat_create(env)
    denied(409, chat_create, env, title="다른 제목")
    denied(422, chat_create, env, request_id="req_m", model="model-example")
    denied(422, chat_create, env, request_id="req_r", reasoning="medium")
    denied(403, chat_create, env, request_id="req_t", target="docs")
    denied(403, chat_create, env, OTHER, request_id="req_o")
    env.targets.clear()                                                # 대화 모드는 대상 정책을 요구하지 않는다
    other = chat_create(env, request_id="req_no_policy")
    assert other["mode"] == "chat" and other["job_id"] != job["job_id"]
    assert len(env.chat.opened) == 2 and len(env.chat.sent) == 2 and env.calls == []


def test_chat_create_resumes_from_missing_step(chat_env):
    env = chat_env
    env.chat.fail_open = 1
    error = denied(503, chat_create, env)
    assert error.code == "studio_unavailable" and error.details == {}
    env.chat.fail_send = 1
    denied(503, chat_create, env)
    assert len(env.chat.opened) == 2 and env.chat.sent == []          # 주제는 두 번째 시도에서 생겼다
    env.ready[0] = dict(STOPPED)                                       # 재전송 중 준비 상태가 바뀌어도 같은 본문
    job = chat_create(env)
    assert len(env.chat.opened) == 2 and len(env.chat.topics) == 1 and len(env.chat.sent) == 1
    assert env.chat.sent[0][2].startswith(f"[개발 준비 안내] {MISSING['message']}")
    assert chat_create(env)["job_id"] == job["job_id"] and len(env.chat.sent) == 1
    assert env.calls == []


def test_chat_unavailable_port_reports_reason(chat_env):
    env = chat_env
    env.service = env.make_chat(chat=None)
    error = denied(503, chat_create, env)
    assert error.details == {"reason": "paseo_missing"}
    assert env.service.command(DEV, dict(command="list", developer="dev"))["items"] == []
    assert env.calls == []


def test_chat_commands(chat_env):
    env = chat_env
    job = chat_create(env)
    denied(422, control, env, job, "message", "m0", text="계속", model="model-example")
    denied(422, control, env, job, "message", "m0b", text="계속", reasoning="medium")
    env.targets.clear()
    message = control(env, job, "message", "m1", text="Paseo 설치 순서를 알려 줘")
    assert message["revision"] == 1 and message["model"] is None
    assert control(env, job, "message", "m1", text="Paseo 설치 순서를 알려 줘")["revision"] == 1
    assert len(env.chat.sent) == 2 and env.chat.sent[-1][2] == "Paseo 설치 순서를 알려 줘"
    assert env.chat.sent[-1][3] not in {s[3] for s in env.chat.sent[:-1]}
    assert env.chat.writers == ["user", "user"]                        # 첫 요청과 이어 쓴 글 모두 사용자가 썼다
    denied(409, control, env, message, "pause", "p0")                 # 답하는 중이 아니면 멈출 것이 없다
    env.chat.is_busy = True
    paused = control(env, message, "pause", "p1")
    assert env.chat.interrupts == [("topic_1", "dev")] and paused["revision"] == 2
    env.chat.is_busy = False
    after = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]
    assert after["state"] == "waiting" and "resume" not in after["capabilities"]
    completed = control(env, after, "complete", "c1")
    assert completed["state"] == "completed" and completed["capabilities"] == ["status", "reopen", "archive", "delete"]
    reopened = control(env, completed, "reopen", "r1")
    assert reopened["state"] == "waiting" and reopened["mode"] == "chat"
    env.chat.is_busy = True
    cancelled = control(env, reopened, "cancel", "x1")
    assert cancelled["state"] == "cancelled" and cancelled["capabilities"] == ["status", "archive"]
    assert len(env.chat.interrupts) == 2
    env.chat.is_busy = RuntimeError("down")
    other = chat_create(env, request_id="req_unknown")
    assert other["state"] == "unknown" and other["capabilities"] == ["status", "cancel", "archive"]
    env.chat.is_busy = False
    assert control(env, other, "cancel", "x2")["state"] == "cancelled" and len(env.chat.interrupts) == 2
    assert env.calls == []


def test_chat_rejects_develop_only_commands_and_push(chat_env):
    env = chat_env
    job = chat_create(env)
    for command in ("compact", "resume", "prepare_push"):
        denied(409, control, env, job, command, f"{command}_1")
    denied(409, env.service.approve, DEV, {"approval_id": "apr_x", "consent": {}})
    assert env.service.command(DEV, dict(command="status", job_id=job["job_id"]))["job"]["revision"] == 0
    assert env.calls == []


def test_chat_status_timeline_from_messages(chat_env):
    env = chat_env
    job = chat_create(env)
    long = "나" * 40000
    env.chat.history = [dict(seq=1, author="user", text="Paseo는 어떻게 설치해?", at="2026-01-01T00:00:00.250Z"),
                        dict(seq=2, author="agent", text=long), dict(seq="x", author="user", text="버림"),
                        "버림"]
    status = env.service.command(DEV, dict(command="status", job_id=job["job_id"]))
    empty = dict(call_id=None, status=None, text=None, card=None, origin=None)
    # at은 메시지 시각(있으면 UTC 초 단위로 맞춘 값), 모르면 null이다.
    assert status["timeline"] == [dict(seq=1, kind="message", actor="user", summary="Paseo는 어떻게 설치해?", **empty,
                                       at="2026-01-01T00:00:00Z"),
                                  dict(seq=2, kind="message", actor="parent", summary=long[:32768], **empty, at=None)]
    assert status["job"]["runtime"] is None and status["job"]["flow"] is None and status["job"]["questions"] == []
    assert status["changes"] == {"files": [], "commits": []}
    assert status["job"]["mode"] == "chat" and env.calls == []


def test_list_includes_readiness(chat_env):
    env = chat_env
    chat_create(env)
    listed = env.service.command(DEV, dict(command="list", developer="dev"))
    assert set(listed) == set(LIST_CHAT) and listed["readiness"] == MISSING and listed["models"] == []
    assert set(listed["items"][0]) == set(LIST_CHAT["items"][0]) and listed["items"][0]["mode"] == "chat"
    for broken, state in (({"state": "fine"}, "daemon_stopped"), (None, "daemon_stopped"),
                          ({"state": "paseo_denied", "message": 3, "guide_url": "http://example.com"}, "paseo_denied")):
        env.ready[0] = broken
        env.service.readiness()  # 목록은 마지막으로 확인된 상태를 표시한다.
        readiness = env.service.command(DEV, dict(command="list", developer="dev"))["readiness"]
        assert readiness["state"] == state and readiness["guide_url"] in (None, STOPPED["guide_url"])
        assert isinstance(readiness["message"], str) and readiness["message"]

    def boom():
        raise RuntimeError("secret " + SECRET)

    env.service._readiness = boom
    env.service.readiness()
    readiness = env.service.command(DEV, dict(command="list", developer="dev"))["readiness"]
    assert readiness["state"] == "daemon_stopped" and SECRET not in json.dumps(readiness)
    assert env.calls == []


def test_chat_job_stays_chat_and_new_job_is_develop_when_ready(chat_env):
    env = chat_env
    chatted = chat_create(env)
    env.ready[0] = dict(READY)
    others = []

    def inspect(*args, **kwargs):
        others.append(kwargs.get("others"))
        return conflicts.inspect(*args, **kwargs)

    service = env.make_chat(connector=env.connector, inspect=inspect, consent=env.mac.consent, guest_tool=lambda job: {
        "command": "guest-helper", "args": ["tool-bridge", job["job_id"]], "env": {}})
    env.service = service
    assert chat_create(env)["mode"] == "chat"                         # 같은 요청 재전송은 저장된 방식을 따른다
    develop = create(env)
    assert develop["mode"] == "develop" and develop["topic_id"] is None and develop["session"] == "session_1"
    listed = service.command(DEV, dict(command="list", developer="dev"))
    modes = {i["job_id"]: i["mode"] for i in listed["items"]}
    assert modes == {chatted["job_id"]: "chat", develop["job_id"]: "develop"}
    assert listed["readiness"] == READY and listed["models"]
    message = control(env, chatted, "message", "m1", text="계속")
    assert message["mode"] == "chat" and env.chat.sent[-1][0] == chatted["topic_id"]
    assert len(env.connector.sent) == 1                                # 대화 모드 메시지는 연결부로 가지 않는다
    # 대화 모드 작업은 같은 사본을 쓰는 다른 작업으로 세지 않는다.
    prepared(env, develop)
    assert others == [[]]


def test_develop_failure_reports_readiness_reason(env):
    job = create(env)
    ready = [dict(READY)]
    service = JobService(env.service.db_path, connector=env.connector, targets=lambda: dict(env.targets),
                         inspect=conflicts.inspect, consent=env.mac.consent, pusher=lambda r: {}, guest_tool=lambda j: {},
                         clock=lambda: env.clock[0], readiness=lambda: ready[0])
    env.connector.fail_send = 1
    error = denied(503, control, SimpleNamespace(service=service), job, "message", "m1", text="계속")
    assert error.details == {}
    ready[0] = dict(STOPPED)
    env.connector.fail_send = 1
    error = denied(503, control, SimpleNamespace(service=service), job, "message", "m2", text="계속")
    assert error.details == {"reason": "daemon_stopped"} and error.code == "studio_unavailable"
    env.connector.models = []
    error = denied(503, control, SimpleNamespace(service=service), job, "message", "m3", text="계속")
    assert error.details == {"reason": "daemon_stopped"}


def test_schema_migration_from_old_table(tmp_path, env):
    import sqlite3
    path = tmp_path / "old" / "hejo.db"
    path.parent.mkdir()
    old = """CREATE TABLE studio_jobs (server_id TEXT NOT NULL, job_id TEXT NOT NULL, request_id TEXT NOT NULL,
        digest TEXT NOT NULL, revision INTEGER NOT NULL, developer TEXT NOT NULL, beneficiary TEXT NOT NULL,
        target TEXT NOT NULL, title TEXT NOT NULL, preview TEXT NOT NULL, model TEXT, reasoning TEXT,
        state TEXT NOT NULL, completed INTEGER NOT NULL DEFAULT 0, session TEXT, started INTEGER NOT NULL DEFAULT 0,
        base TEXT, paths TEXT NOT NULL, conflict TEXT, approval TEXT, consumed TEXT NOT NULL DEFAULT '[]',
        last_push TEXT, push_state TEXT, commands TEXT NOT NULL DEFAULT '{}', updated_at TEXT NOT NULL,
        PRIMARY KEY (server_id, job_id), UNIQUE (server_id, request_id))"""
    with sqlite3.connect(path) as db:
        db.execute(old)
        db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision, developer,
            beneficiary, target, title, preview, state, paths, updated_at)
            VALUES ('server-a','job_old','req_old','d',0,'dev','helper','tool','이전 작업','이전','completed','[]',
            '2026-01-01T00:00:00Z')""")
    for _ in range(2):                                                 # 두 번 열어도 열을 한 번만 더한다
        service = JobService(path, connector=env.connector, targets=lambda: dict(env.targets),
                             inspect=conflicts.inspect, consent=env.mac.consent, pusher=lambda r: {},
                             guest_tool=lambda j: {}, clock=lambda: env.clock[0])
    with sqlite3.connect(path) as db:
        columns = {row[1] for row in db.execute("PRAGMA table_info(studio_jobs)")}
    assert {"mode", "topic_id", "notice", "access", "scope", "applies", "runtime"} <= columns
    [item] = service.command(DEV, dict(command="list", developer="dev"))["items"]
    assert item["job_id"] == "job_old" and item["mode"] == "develop" and item["topic_id"] is None
    assert item["runtime"] == "isolated"                              # 이 열 이전의 develop 행은 격리 실행 작업이다
    assert item["access"] == "approve" and item["scope"]["state"] == "none"
    assert set(item) == JOB_KEYS


def test_list_returns_before_first_readiness_check_and_shares_refresh(env):
    from time import monotonic, sleep

    started, release = threading.Event(), threading.Event()
    calls = []

    def readiness():
        calls.append(True)
        started.set()
        assert release.wait(5)
        return READY

    env.service._readiness = readiness
    body = dict(command="list", developer="dev")
    try:
        first = env.service.command(DEV, body)
        assert started.wait(2)
        assert "readiness" not in first and first["models"] == []
        assert env.service.command(DEV, body) == first
        assert calls == [True]
    finally:
        release.set()
    deadline = monotonic() + 3
    while monotonic() < deadline:
        shown = env.service.command(DEV, body)
        if shown["models"]:
            break
        sleep(0.01)
    assert shown["readiness"] == READY and shown["models"][0]["id"] == "model-example"
    assert calls == [True]
