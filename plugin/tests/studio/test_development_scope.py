"""AC11 파일 범위와 격리 실행의 서버 판정. 임시 git 저장소를 대상 작업 사본으로, 가짜 연결부로 시험한다."""

import hashlib
import json
import os
import re
import sqlite3
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.development import Caller, JobService
from test_development_lead import SIGNED

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
CREATE = json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["request"]["body"]
JOB_KEYS = set(json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["response"]["job"])
SCOPE_KEYS = set(json.loads((EXAMPLES / "studio-jobs-post-ok.json").read_text())["response"]["job"]["scope"])
SEED = json.loads((EXAMPLES / "studio-jobs-post-seed.json").read_text())["response"]
CHAT_CREATE = json.loads((EXAMPLES / "studio-jobs-post-create-chat.json").read_text())["request"]["body"]
DEV = Caller("server-a", frozenset({"dev"}))
OTHER = Caller("server-a", frozenset({"helper"}))
EMPTY_SHA = hashlib.sha256(b"").hexdigest()
GENERATION = re.compile(r"^gen_[0-9a-f]{32}$")


def git(repo, *args):
    env = dict(PATH=os.environ.get("PATH", "/usr/bin:/bin"), HOME=str(repo), GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull)
    return subprocess.run(["git", "-C", str(repo), *args], check=True, env=env, capture_output=True,
                          text=True).stdout.strip()


def commit(repo, name, data):
    path = Path(repo) / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    git(repo, "add", name)
    git(repo, "commit", "-q", "-m", f"add {name}")
    return git(repo, "rev-parse", "HEAD")


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


class Connector:
    """가짜 연결부. scope_proposal은 상위 세션의 마지막 제안, caller_of는 호출 ID의 주체를 돌려준다."""

    def __init__(self):
        self.models = [dict(id="model-example", label="Model Example",
                            reasoning=[dict(id="medium", label="Medium")], default_reasoning="medium")]
        self.status = "idle"
        self.proposal = None
        self.callers = {}
        self.fail_proposal = False
        self.fail_caller = False
        self.proposal_reads = 0

    def catalog(self):
        return [dict(m) for m in self.models]

    def ensure_session(self, request_id, *, cwd, title, model, reasoning, guest_tool):
        return {"session": f"session_{request_id}", "created": True}

    def send(self, session, text, *, message_id, model=None, reasoning=None):
        pass

    def interrupt(self, session):
        pass

    def snapshot(self, session):
        return dict(exists=True, status=self.status, model="model-example", reasoning="medium", usage=None)

    def timeline(self, session, limit=200):
        return []

    def workflow(self, session):
        return None

    def scope_proposal(self, session):
        self.proposal_reads += 1
        if self.fail_proposal:
            raise ConnectionError("down")
        return dict(self.proposal) if self.proposal else None

    def caller_of(self, session, tool_use_id):
        if self.fail_caller:
            raise ConnectionError("down")
        return self.callers.get((session, tool_use_id))


@pytest.fixture
def env(tmp_path, monkeypatch):
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    repo = tmp_path / "work" / "tool"
    repo.mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    git(repo, "config", "user.name", "Example")
    git(repo, "config", "user.email", "user@example.com")
    commit(repo, "README.md", "base\n")
    commit(repo, "src/a.py", "print('a')\n")
    commit(repo, "src/dir/b.py", "print('b')\n")
    commit(repo, "docs/x.md", "doc\n")
    os.symlink("a.py", repo / "src" / "link")
    git(repo, "add", "src/link")
    git(repo, "commit", "-q", "-m", "link")
    state = SimpleNamespace(repo=repo, pushes=[], connector=Connector(), clock=[1000.0])
    state.targets = {"tool": SimpleNamespace(key="tool", repository="example-tools-repository",
                                             visibility="private", branch="main", paths=("src",),
                                             checkout=str(repo))}

    def pusher(request):
        state.pushes.append(request)
        raise AssertionError("pusher must not be called")

    def make(path=None):
        service = JobService(path or tmp_path / "hermes_home" / "hejo.db", connector=state.connector,
                             targets=lambda: dict(state.targets), inspect=lambda *a, **k: [],
                             consent=SIGNED, pusher=pusher,
                             guest_tool=lambda job: {"command": "guest-helper", "args": [], "env": {}},
                             clock=lambda: state.clock[0])
        # 이 파일은 이전 격리 실행(runtime isolated) 작업의 판정을 시험한다. Paseo 세션 작업은 test_development_flow.py.
        service.new_runtime = "isolated"
        return service

    state.make = make
    state.service = make()
    yield state
    assert state.pushes == []


def denied(status, fn, *args, **kwargs):
    with pytest.raises(ApiError) as exc:
        fn(*args, **kwargs)
    assert exc.value.status == status, exc.value.code
    return exc.value


def create(env, **changes):
    return env.service.command(DEV, dict(CREATE, **changes))["job"]


def run(env, command, job, caller=DEV, **fields):
    return env.service.command(caller, dict(command=command, job_id=job["job_id"], **fields))


def control(env, job, command, request_id, **fields):
    return run(env, command, job, request_id=request_id, revision=job["revision"], **fields)["job"]


def status(env, job):
    return run(env, "status", job)["job"]


def propose(env, files, reason="엑셀 분석 도구와 시험", tool_use_id="toolu_1", seq=1):
    env.connector.proposal = dict(files=files, reason=reason, tool_use_id=tool_use_id, seq=seq)


def approved(env, files=("src/a.py", "src/new/c.py"), **changes):
    """제안 → 상태 조회 → 확정까지 마친 작업."""
    job = create(env, **changes)
    propose(env, list(files))
    job = status(env, job)
    if job["scope"]["state"] == "proposed":
        job = control(env, job, "approve_scope", "approve_1", proposal_sha256=job["scope"]["proposal_sha256"])
    assert job["scope"]["state"] == "approved"
    return job


def pause(env, job):
    env.connector.status = "running"                                 # 일시정지는 답하는 중에만 받는다
    try:
        return control(env, job, "pause", "p1")
    finally:
        env.connector.status = "idle"


def seed(env, job, generation=None):
    return run(env, "seed", job, generation=generation or job["scope"]["generation"])


def apply(env, job, files, request_id="apply_1", generation=None):
    body = [dict(path=p, sha256=sha(c), content=c) for p, c in files.items()]
    return run(env, "apply", job, request_id=request_id, generation=generation or job["scope"]["generation"],
               files=body)


def log(env):
    return git(env.repo, "rev-list", "HEAD").split()


# ---- 응답 모양·권한 모드 ----

def test_job_has_access_and_scope_defaults(env):
    job = create(env)
    assert set(job) == JOB_KEYS and set(job["scope"]) == SCOPE_KEYS
    assert job["access"] == "approve"
    assert job["scope"] == dict(state="none", files=[], reason=None, generation=None, proposal_sha256=None,
                                problem=None)
    auto = create(env, request_id="req_auto", access="auto")
    assert auto["access"] == "auto"
    denied(409, create, env, access="auto")                         # 같은 request_id에 다른 본문
    denied(422, create, env, request_id="req_bad", access="yes")
    assert create(env)["job_id"] == job["job_id"]


def test_access_command_and_message_access(env):
    job = create(env)
    changed = control(env, job, "access", "acc_1", access="auto")
    assert changed["access"] == "auto" and changed["revision"] == 1
    assert control(env, job, "access", "acc_1", access="auto")["revision"] == 1     # 재전송
    denied(409, control, env, job, "access", "acc_2", access="approve")              # 오래된 revision
    denied(422, control, env, changed, "access", "acc_3", access="never")
    message = control(env, changed, "message", "m1", text="계속", access="approve")
    assert message["access"] == "approve" and message["revision"] == 2
    assert control(env, message, "message", "m2", text="계속")["access"] == "approve"
    denied(403, run, env, "access", message, OTHER, request_id="acc_5", revision=3, access="auto")


# ---- 제안 검사 ----

DEEP = "src/" + "/".join(["d"] * 7) + "/f.py"
CASES = [
    ([], "invalid_path"),
    (None, "invalid_path"),
    (["/src/a.py"], "invalid_path"),
    (["src/../docs/x.md"], "invalid_path"),
    (["src/./a.py"], "invalid_path"),
    (["src/.hidden.py"], "invalid_path"),
    (["src//a.py"], "invalid_path"),
    (["src/a.py/"], "invalid_path"),
    (["src\\a.py"], "invalid_path"),
    (["src/a\x00.py"], "invalid_path"),
    (["src/a\n.py"], "invalid_path"),
    ([3], "invalid_path"),
    ([DEEP], "invalid_path"),
    (["src/" + "가" * 80], "invalid_path"),                         # 240바이트 초과
    (["src/A.py", "src/a.py"], "invalid_path"),                     # 대소문자만 다른 중복
    (["src/a.py", "src/a.py"], "invalid_path"),
    (["src/new", "src/new/c.py"], "invalid_path"),                  # 한 파일이 다른 파일의 상위 폴더
    ([f"src/f{i}.py" for i in range(65)], "too_many_files"),
    (["docs/x.md"], "outside_paths"),
    (["src/a.py", "README.md"], "outside_paths"),
    (["srcx/a.py"], "outside_paths"),
    (["src/link"], "invalid_path"),                                 # 대상 브랜치에서 링크
    (["src/link/c.py"], "invalid_path"),                            # 링크를 지나는 경로
    (["src/dir"], "invalid_path"),                                  # 폴더
    (["src/a.py/c.py"], "invalid_path"),                            # 파일을 지나는 경로
    (["src/a.py", "src/new/c.py", "src/" + "/".join(["d"] * 6) + "/f.py"], None),
    ([f"src/f{i}.py" for i in range(64)], None),
]


@pytest.mark.parametrize("files,problem", CASES)
def test_proposal_validation(env, files, problem):
    job = create(env)
    propose(env, files)
    shown = status(env, job)
    scope = shown["scope"]
    assert scope["state"] == "proposed" and scope["problem"] == problem and scope["generation"] is None
    assert re.fullmatch(r"[0-9a-f]{64}", scope["proposal_sha256"]) and shown["revision"] == 0
    if problem is None:
        assert scope["files"] == sorted(files) and scope["reason"] == "엑셀 분석 도구와 시험"
    else:
        denied(409, control, env, shown, "approve_scope", "a1", proposal_sha256=scope["proposal_sha256"])
        assert status(env, job)["scope"]["state"] == "proposed"


def test_empty_policy_paths_allow_whole_checkout(env):
    env.targets["tool"].paths = ()
    job = create(env)
    propose(env, ["docs/x.md", "README.md"])
    assert status(env, job)["scope"]["problem"] is None


def test_proposal_reason_and_bad_connector_values(env):
    job = create(env)
    for bad in (dict(files=["src/a.py"], reason="r", tool_use_id="", seq=1),
                dict(files=["src/a.py"], reason="r", tool_use_id="t", seq="1"),
                dict(files=["src/a.py"], reason="r", tool_use_id="t", seq=True), "x"):
        env.connector.proposal = bad if isinstance(bad, dict) else None
        assert status(env, job)["scope"]["state"] == "none"
    env.connector.fail_proposal = True
    propose(env, ["src/a.py"])
    assert status(env, job)["scope"]["state"] == "none"             # 읽지 못하면 그대로 두고 다음에 다시 읽는다
    env.connector.fail_proposal = False
    propose(env, ["src/a.py"], reason=None)
    scope = status(env, job)["scope"]
    assert scope["state"] == "proposed" and scope["reason"] is None
    expected = hashlib.sha256(json.dumps({"files": ["src/a.py"], "reason": None}, sort_keys=True,
                                         separators=(",", ":")).encode()).hexdigest()
    assert scope["proposal_sha256"] == expected


# ---- 확정·세대 ----

def test_approve_flow(env):
    job = create(env)
    propose(env, ["src/new/c.py", "src/a.py"])
    shown = status(env, job)
    sha256 = shown["scope"]["proposal_sha256"]
    denied(409, control, env, shown, "approve_scope", "a0", proposal_sha256="0" * 64)
    denied(422, control, env, shown, "approve_scope", "a0b", proposal_sha256="xyz")
    denied(409, run, env, "approve_scope", shown, request_id="a0c", revision=5, proposal_sha256=sha256)
    denied(403, run, env, "approve_scope", shown, OTHER, request_id="a0d", revision=0, proposal_sha256=sha256)
    done = control(env, shown, "approve_scope", "a1", proposal_sha256=sha256)
    assert done["revision"] == 1 and done["scope"]["state"] == "approved"
    assert done["scope"]["files"] == ["src/a.py", "src/new/c.py"] and GENERATION.match(done["scope"]["generation"])
    assert done["scope"]["proposal_sha256"] == sha256 and done["scope"]["problem"] is None
    again = control(env, shown, "approve_scope", "a1", proposal_sha256=sha256)
    assert again["revision"] == 1 and again["scope"]["generation"] == done["scope"]["generation"]
    # 같은 제안을 다시 읽어도 바뀌지 않는다.
    assert status(env, job)["scope"] == done["scope"]


def test_approve_rechecks_policy(env):
    job = create(env)
    propose(env, ["src/a.py"])
    shown = status(env, job)
    env.targets["tool"].paths = ("lib",)                              # 그사이 정책이 바뀌었다
    denied(409, control, env, shown, "approve_scope", "a1", proposal_sha256=shown["scope"]["proposal_sha256"])
    scope = status(env, job)["scope"]
    assert scope["state"] == "proposed" and scope["problem"] == "outside_paths"


def test_approve_rejects_when_newer_proposal_arrived(env):
    job = create(env)
    propose(env, ["src/a.py"])
    shown = status(env, job)
    propose(env, ["src/dir/b.py"], tool_use_id="toolu_2", seq=2)
    denied(409, control, env, shown, "approve_scope", "a1", proposal_sha256=shown["scope"]["proposal_sha256"])
    assert status(env, job)["scope"]["files"] == ["src/dir/b.py"]


def test_auto_approves_immediately(env):
    job = create(env, access="auto")
    propose(env, ["src/a.py"])
    shown = status(env, job)
    assert shown["scope"]["state"] == "approved" and shown["revision"] == 1
    assert GENERATION.match(shown["scope"]["generation"])
    propose(env, ["docs/x.md"], tool_use_id="toolu_2", seq=2)       # 문제 있는 제안은 auto여도 확정하지 않는다
    after = status(env, job)
    assert after["scope"]["state"] == "proposed" and after["scope"]["problem"] == "outside_paths"
    assert after["scope"]["generation"] == shown["scope"]["generation"] and after["revision"] == 1
    assert seed(env, after)["generation"] == shown["scope"]["generation"]


def test_switching_to_auto_approves_waiting_proposal(env):
    job = create(env)
    propose(env, ["src/a.py"])
    shown = status(env, job)
    changed = control(env, shown, "access", "acc_1", access="auto")
    assert changed["revision"] == 1 and changed["scope"]["state"] == "approved"
    assert GENERATION.match(changed["scope"]["generation"])


def test_newer_proposals_replace_and_keep_approved_until_approved(env):
    job = create(env)
    propose(env, ["src/a.py"])
    status(env, job)
    propose(env, ["src/dir/b.py"], tool_use_id="toolu_2", seq=2)
    shown = status(env, job)
    assert shown["scope"]["files"] == ["src/dir/b.py"]
    first = control(env, shown, "approve_scope", "a1", proposal_sha256=shown["scope"]["proposal_sha256"])
    gen1 = first["scope"]["generation"]
    propose(env, ["src/a.py"], tool_use_id="toolu_1", seq=1)        # 이미 받은 이전 호출은 다시 받지 않는다
    assert status(env, job)["scope"]["state"] == "approved"
    propose(env, ["src/dir/b.py"], reason="다른 이유", tool_use_id="toolu_3", seq=3)
    assert status(env, job)["scope"] == first["scope"]               # 같은 파일이면 다시 묻지 않는다
    propose(env, ["src/a.py", "src/dir/b.py"], tool_use_id="toolu_4", seq=4)
    pending = status(env, job)
    assert pending["scope"]["state"] == "proposed" and pending["scope"]["generation"] == gen1
    assert seed(env, pending, gen1)["generation"] == gen1            # 확정 범위는 새 제안 확정 전까지 유효
    second = control(env, pending, "approve_scope", "a2", proposal_sha256=pending["scope"]["proposal_sha256"])
    gen2 = second["scope"]["generation"]
    assert gen2 != gen1 and second["scope"]["files"] == ["src/a.py", "src/dir/b.py"]
    denied(409, seed, env, second, gen1)
    denied(409, run, env, "caller", second, generation=gen1, session=second["session"], tool_use_id="toolu_x")
    denied(409, apply, env, second, {"src/a.py": "x\n"}, generation=gen1)


def test_terminal_jobs_do_not_read_proposals(env):
    job = create(env)
    done = control(env, job, "complete", "c1")
    reads = env.connector.proposal_reads
    propose(env, ["src/a.py"])
    assert status(env, done)["scope"]["state"] == "none" and env.connector.proposal_reads == reads
    denied(409, control, env, done, "access", "acc", access="auto")
    denied(409, control, env, done, "approve_scope", "a1", proposal_sha256="0" * 64)


# ---- seed ----

def test_seed_reads_branch_tip_not_working_tree(env):
    job = approved(env)
    (env.repo / "src" / "a.py").write_text("uncommitted\n")          # 작업 트리 변경은 보이지 않는다
    result = seed(env, job)
    assert set(result) == set(SEED) and result["generation"] == job["scope"]["generation"]
    assert result["files"] == [dict(path="src/a.py", sha256=sha("print('a')\n"), content="print('a')\n"),
                               dict(path="src/new/c.py", sha256=EMPTY_SHA, content="")]
    denied(409, seed, env, job, "gen_" + "0" * 32)
    denied(422, run, env, "seed", job, generation="bad generation")
    denied(403, run, env, "seed", job, OTHER, generation=job["scope"]["generation"])
    paused = pause(env, job)
    denied(409, seed, env, paused, job["scope"]["generation"])


def test_seed_rejects_binary_and_large_files(env):
    commit(env.repo, "src/bin.dat", b"\xff\xfe\x00")
    commit(env.repo, "src/big.txt", "x" * (512 * 1024 + 1))
    job = approved(env, files=("src/bin.dat",))
    denied(422, seed, env, job)
    big = approved(env, files=("src/big.txt",), request_id="req_big")
    denied(422, seed, env, big)


def test_seed_rejects_symlink_created_after_approval(env):
    job = approved(env, files=("src/new/c.py",))
    os.symlink("../dir", env.repo / "src" / "new")
    git(env.repo, "add", "src/new")
    git(env.repo, "commit", "-q", "-m", "link")
    denied(409, seed, env, job)


# ---- caller ----

def test_caller_matrix(env):
    job = approved(env)
    gen, session = job["scope"]["generation"], job["session"]
    env.connector.callers = {(session, "toolu_parent"): {"actor": "parent", "subagent": None},
                             (session, "toolu_child"): {"actor": "child", "subagent": "sub_1"},
                             (session, "toolu_weird"): {"actor": "user"}}

    def ask(tool_use_id, generation=gen, session=session, target=job):
        return run(env, "caller", target, generation=generation, session=session, tool_use_id=tool_use_id)

    assert ask("toolu_parent") == {"assignment": "work"}
    assert ask("toolu_child") == {"assignment": "work"}
    assert ask("toolu_missing") == {"assignment": None}
    assert ask("toolu_weird") == {"assignment": None}
    assert ask("toolu_parent", session="session_other") == {"assignment": None}
    denied(409, ask, "toolu_parent", generation="gen_" + "1" * 32)
    denied(422, ask, "bad id with spaces")
    env.connector.fail_caller = True
    assert ask("toolu_parent") == {"assignment": None}
    env.connector.fail_caller = False
    paused = pause(env, job)
    assert paused["scope"]["generation"] == gen                      # 멈춰도 범위는 남고 배정만 닫힌다
    assert ask("toolu_parent") == {"assignment": None}
    resumed = control(env, paused, "resume", "r1")
    # 재개는 새 세대다. 이전 세대는 409, 새 세대는 work.
    assert resumed["scope"]["generation"] != gen
    denied(409, ask, "toolu_parent")
    assert ask("toolu_parent", generation=resumed["scope"]["generation"]) == {"assignment": "work"}
    done = control(env, resumed, "complete", "c1")
    assert ask("toolu_parent", generation=done["scope"]["generation"]) == {"assignment": None}
    assert done["scope"]["state"] == "approved"


def test_caller_without_approved_scope_conflicts(env):
    job = create(env)
    denied(409, run, env, "caller", job, generation="gen_" + "0" * 32, session=job["session"], tool_use_id="t1")


# ---- apply ----

def test_apply_commits_scope_files_once(env):
    job = approved(env)
    (env.repo / "README.md").write_text("다른 파일의 미커밋 변경\n")    # 범위 밖 변경은 그대로 둔다
    (env.repo / "src" / "untracked.py").write_text("x\n")
    before = log(env)
    result = apply(env, job, {"src/a.py": "print('changed')\n", "src/new/c.py": "def c():\n    return 1\n"})
    assert set(result) == {"job", "commit"} and re.fullmatch(r"[0-9a-f]{40}", result["commit"])
    after = log(env)
    assert after[0] == result["commit"] and after[1:] == before
    assert git(env.repo, "log", "-1", "--format=%s") == job["title"]
    changed = git(env.repo, "show", "--name-only", "--format=", result["commit"]).split()
    assert sorted(changed) == ["src/a.py", "src/new/c.py"]
    assert (env.repo / "README.md").read_text() == "다른 파일의 미커밋 변경\n"
    assert git(env.repo, "status", "--porcelain", "--", "README.md") == "M README.md"
    assert (env.repo / "src" / "new" / "c.py").read_text() == "def c():\n    return 1\n"
    updated = result["job"]
    assert updated["revision"] == job["revision"] + 1 and updated["scope"]["state"] == "approved"
    assert updated["scope"]["files"] == job["scope"]["files"]
    assert GENERATION.match(updated["scope"]["generation"]) and updated["scope"]["generation"] != \
        job["scope"]["generation"]
    # 같은 request_id는 쓰지 않고 같은 커밋을 돌려준다(세대가 바뀐 뒤에도).
    replay = apply(env, job, {"src/a.py": "print('changed')\n", "src/new/c.py": "def c():\n    return 1\n"})
    assert replay["commit"] == result["commit"] and log(env) == after
    denied(409, apply, env, job, {"src/a.py": "다른 내용\n"})           # 같은 request_id, 다른 본문
    denied(409, apply, env, job, {"src/a.py": "x\n"}, request_id="apply_2")    # 이전 세대
    # 새 세대의 seed는 커밋된 내용을 준다.
    assert seed(env, updated)["files"][0]["content"] == "print('changed')\n"


def test_apply_without_change_returns_head(env):
    job = approved(env)
    head = log(env)[0]
    result = apply(env, job, {"src/a.py": "print('a')\n"})
    assert result["commit"] == head and log(env)[0] == head
    assert result["job"]["scope"]["generation"] != job["scope"]["generation"]


def test_apply_refuses_uncommitted_scope_file(env):
    job = approved(env)
    (env.repo / "src" / "a.py").write_text("사용자 작업 중\n")
    before = log(env)
    error = denied(409, apply, env, job, {"src/a.py": "x\n", "src/new/c.py": "y\n"})
    assert error.details == {"reason": "uncommitted_changes"}
    assert (env.repo / "src" / "a.py").read_text() == "사용자 작업 중\n"
    assert not (env.repo / "src" / "new").exists() and log(env) == before
    # 범위 파일 자리에 추적되지 않은 파일이 있어도 쓰지 않는다.
    (env.repo / "src" / "a.py").write_text("print('a')\n")
    (env.repo / "src" / "new").mkdir()
    (env.repo / "src" / "new" / "c.py").write_text("로컬 새 파일\n")
    error = denied(409, apply, env, job, {"src/new/c.py": "y\n"}, request_id="apply_2")
    assert error.details == {"reason": "uncommitted_changes"}
    assert (env.repo / "src" / "new" / "c.py").read_text() == "로컬 새 파일\n" and log(env) == before
    # 실패한 요청은 기록하지 않으므로 같은 세대로 다시 할 수 있다.
    (env.repo / "src" / "new" / "c.py").unlink()
    assert apply(env, job, {"src/new/c.py": "y\n"}, request_id="apply_3")["commit"] != before[0]


def test_apply_rejects_outside_scope_and_bad_hash(env):
    job = approved(env)
    before = log(env)
    denied(403, apply, env, job, {"src/dir/b.py": "x\n"})
    denied(403, apply, env, job, {"src/a.py": "x\n", "docs/x.md": "y\n"})
    body = [dict(path="src/a.py", sha256=sha("other"), content="x\n")]
    denied(422, run, env, "apply", job, request_id="h1", generation=job["scope"]["generation"], files=body)
    big = "x" * (512 * 1024 + 1)
    denied(422, apply, env, job, {"src/a.py": big}, request_id="h2")
    dup = [dict(path="src/a.py", sha256=sha("x"), content="x")] * 2
    denied(422, run, env, "apply", job, request_id="h3", generation=job["scope"]["generation"], files=dup)
    denied(422, run, env, "apply", job, request_id="h4", generation=job["scope"]["generation"], files=[])
    extra = [dict(path="src/a.py", sha256=sha("x"), content="x", mode="755")]
    denied(422, run, env, "apply", job, request_id="h5", generation=job["scope"]["generation"], files=extra)
    denied(403, run, env, "apply", job, OTHER, request_id="h7", generation=job["scope"]["generation"],
           files=[dict(path="src/a.py", sha256=sha("x"), content="x")])
    assert log(env) == before and (env.repo / "src" / "a.py").read_text() == "print('a')\n"


def test_apply_refuses_symlinked_parent_in_working_tree(env, tmp_path):
    job = approved(env, files=("src/new/c.py",))
    outside = tmp_path / "outside"
    outside.mkdir()
    os.symlink(str(outside), env.repo / "src" / "new")
    before = log(env)
    error = denied(409, apply, env, job, {"src/new/c.py": "x\n"})
    assert error.details == {"reason": "invalid_path"}
    assert list(outside.iterdir()) == [] and log(env) == before


def test_apply_requires_checked_out_branch(env):
    job = approved(env)
    git(env.repo, "checkout", "-q", "-b", "other")
    error = denied(409, apply, env, job, {"src/a.py": "x\n"})
    assert error.details == {"reason": "wrong_branch"}
    git(env.repo, "checkout", "-q", "main")
    assert apply(env, job, {"src/a.py": "x\n"}, request_id="apply_2")["commit"]


def test_apply_hook_failure_restores_files(env):
    job = approved(env)
    hook = env.repo / ".git" / "hooks" / "pre-commit"
    hook.write_text("#!/bin/sh\nexit 1\n")
    hook.chmod(0o755)
    before = log(env)
    error = denied(409, apply, env, job, {"src/a.py": "x\n", "src/new/c.py": "y\n"})
    assert error.details == {"reason": "commit_failed"}
    assert (env.repo / "src" / "a.py").read_text() == "print('a')\n" and not (env.repo / "src" / "new").exists()
    assert git(env.repo, "status", "--porcelain") == "" and log(env) == before


def test_apply_on_paused_job_allowed_completed_rejected(env):
    job = approved(env)
    paused = pause(env, job)
    result = apply(env, paused, {"src/a.py": "x\n"})
    assert result["job"]["state"] == "paused"
    resumed = control(env, result["job"], "resume", "r1")
    done = control(env, resumed, "complete", "c1")
    denied(409, apply, env, done, {"src/a.py": "y\n"}, request_id="apply_2")


# ---- 대화 모드·이전 표 ----

def test_chat_jobs_reject_scope_commands(env):
    service = JobService(env.service.db_path, connector=env.connector, targets=lambda: dict(env.targets),
                         inspect=lambda *a, **k: [], consent=SIGNED, pusher=lambda r: {},
                         guest_tool=lambda j: {}, clock=lambda: env.clock[0],
                         readiness=lambda: {"state": "paseo_missing", "message": "안내", "guide_url": None},
                         chat=SimpleNamespace(open=lambda *a, **k: "topic_1", send=lambda *a, **k: None,
                                              busy=lambda t: False, messages=lambda t: []))
    env.service = service
    job = service.command(DEV, dict(CHAT_CREATE, access="auto"))["job"]
    assert job["mode"] == "chat" and job["access"] == "approve" and job["scope"]["state"] == "none"
    denied(409, control, env, job, "access", "x1", access="auto")
    denied(409, control, env, job, "approve_scope", "x2", proposal_sha256="0" * 64)
    denied(409, run, env, "seed", job, generation="gen_x")
    denied(409, run, env, "caller", job, generation="gen_x", session="s1", tool_use_id="t1")
    denied(409, run, env, "apply", job, request_id="x3", generation="gen_x",
           files=[dict(path="src/a.py", sha256=sha("x"), content="x")])
    denied(403, run, env, "caller", job, OTHER, generation="gen_x", session="s1", tool_use_id="t1")
    message = control(env, job, "message", "m1", text="안녕", access="auto")
    assert message["access"] == "approve" and env.connector.proposal_reads == 0


def test_migration_adds_scope_columns(env, tmp_path):
    path = tmp_path / "old" / "hejo.db"
    path.parent.mkdir()
    old = """CREATE TABLE studio_jobs (server_id TEXT NOT NULL, job_id TEXT NOT NULL, request_id TEXT NOT NULL,
        digest TEXT NOT NULL, revision INTEGER NOT NULL, developer TEXT NOT NULL, beneficiary TEXT NOT NULL,
        target TEXT NOT NULL, title TEXT NOT NULL, preview TEXT NOT NULL, model TEXT, reasoning TEXT,
        state TEXT NOT NULL, completed INTEGER NOT NULL DEFAULT 0, session TEXT, started INTEGER NOT NULL DEFAULT 0,
        base TEXT, paths TEXT NOT NULL, conflict TEXT, approval TEXT, consumed TEXT NOT NULL DEFAULT '[]',
        last_push TEXT, push_state TEXT, commands TEXT NOT NULL DEFAULT '{}', updated_at TEXT NOT NULL,
        mode TEXT NOT NULL DEFAULT 'develop', topic_id TEXT, notice TEXT,
        PRIMARY KEY (server_id, job_id), UNIQUE (server_id, request_id))"""
    with sqlite3.connect(path) as db:
        db.execute(old)
        db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision, developer,
            beneficiary, target, title, preview, state, session, started, paths, updated_at)
            VALUES ('server-a','job_old','req_old','d',0,'dev','helper','tool','이전 작업','이전','active',
            'session_old',1,'[]','2026-01-01T00:00:00Z')""")
    for _ in range(2):
        service = env.make(path)
    with sqlite3.connect(path) as db:
        columns = {row[1] for row in db.execute("PRAGMA table_info(studio_jobs)")}
    assert {"access", "scope", "applies"} <= columns
    env.service = service
    [item] = service.command(DEV, dict(command="list", developer="dev"))["items"]
    assert set(item) == JOB_KEYS and item["access"] == "approve" and item["scope"]["state"] == "none"
    propose(env, ["src/a.py"])
    shown = status(env, item)
    assert shown["scope"]["state"] == "proposed"
    done = control(env, shown, "approve_scope", "a1", proposal_sha256=shown["scope"]["proposal_sha256"])
    assert apply(env, done, {"src/a.py": "x\n"})["commit"]
