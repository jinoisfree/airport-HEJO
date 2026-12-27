"""임시 git 저장소(로컬 디스크의 bare 원격)에서 발주 전 사본 확인과 fast-forward를 본다. 네트워크는 쓰지 않는다."""
import os
import subprocess
import time
import traceback

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.development import basesync
from hejo_app.studio.evidence import Target

IDENTITY = ("-c", "user.name=Test", "-c", "user.email=user@example.com",
            "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false")


def git(cwd, *args):
    # 상태를 살피는 명령이 색인을 고치지 않게 한다(불변 확인이 색인 바이트까지 본다).
    done = subprocess.run(["git", *IDENTITY, "-C", str(cwd), *args], check=True, capture_output=True, text=True,
                          env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"})
    return done.stdout.strip()


def commit(repo, files, message="change"):
    for name, content in files.items():
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", message)
    return git(repo, "rev-parse", "HEAD")


class Repo:
    def __init__(self, tmp):
        self.tmp, self.remote, self.work, self.other = tmp, tmp / "remote.git", tmp / "work", tmp / "other"
        git(tmp, "init", "-q", "--bare", str(self.remote))
        git(tmp, "clone", "-q", str(self.remote), str(self.work))
        self.base = commit(self.work, {"app.py": "a\n", "keep.txt": "k\n", ".gitignore": "*.local\n"}, "base")
        git(self.work, "push", "-q", "origin", "main")
        git(tmp, "clone", "-q", str(self.remote), str(self.other))

    def advance(self, files=None):
        """다른 사본에서 원격 main을 한 커밋 앞으로 보낸다."""
        head = commit(self.other, files or {"app.py": "b\n", "new.txt": "n\n"}, "remote")
        git(self.other, "push", "-q", "origin", "main")
        return head

    def sync(self, busy=False, checkout=None):
        return basesync.sync(Target("public", "sample", "public", "main", (), str(checkout or self.work)), busy)

    def state(self):
        """작업 트리의 모든 파일, 색인, HEAD, 로컬 참조와 stash. 원격 추적 참조는 뺀다."""
        files = {str(p.relative_to(self.work)): os.readlink(p) if p.is_symlink() else p.read_bytes()
                 for p in sorted(self.work.rglob("*"))
                 if ".git" not in p.relative_to(self.work).parts and (p.is_symlink() or p.is_file())}
        refs = [line for line in git(self.work, "for-each-ref").splitlines() if "refs/remotes/" not in line]
        return (files, (self.work / ".git/index").read_bytes(), (self.work / ".git/HEAD").read_text(), refs,
                git(self.work, "status", "--porcelain", "--ignored"))

    def refused(self, code, **kw):
        """거절되고, 사본이 그대로이며, 오류 어디에도 경로가 없다."""
        before = self.state()
        error = self.error(**kw)
        assert (error.status, error.code, error.message, error.details) == (
            409, "conflict", basesync.REASONS[code], {"hold": code})
        assert self.state() == before

    def error(self, **kw):
        with pytest.raises(ApiError) as caught:
            self.sync(**kw)
        error = caught.value
        assert error.__context__ is None and error.__cause__ is None
        text = "".join(traceback.format_exception_only(error)) + repr(error.body())
        assert str(self.tmp) not in text and self.tmp.name not in text
        return error


@pytest.fixture
def repo(tmp_path, monkeypatch):
    for key in list(os.environ):
        if key.startswith("GIT_"):
            monkeypatch.delenv(key)
    # 구현은 GIT_* 환경을 지우고 전역 설정을 읽는다. HOME은 conftest가 빈 임시 폴더로 돌려 둔다.
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    return Repo(tmp_path)


def test_reasons_match_the_handoff_table():
    assert basesync.REASONS == {
        "base_dirty": "작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다.",
        "base_diverged": "작업 사본이 원격 main과 갈라졌습니다.",
        "base_busy": "작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다.",
        "base_branch": "작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다.",
        "base_unreachable": "원격 main을 읽지 못했습니다.",
        "base_failed": "작업 사본을 원격 main에 맞추지 못했습니다.",
    }
    assert basesync.FETCH_TIMEOUT == 20.0


@pytest.mark.parametrize("busy", [False, True])
def test_same_passes_untouched(repo, busy):
    before = repo.state()
    assert repo.sync(busy) == "current"
    assert repo.state() == before


def test_ahead_passes_untouched(repo):
    commit(repo.work, {"app.py": "mine\n"})
    before = repo.state()
    assert repo.sync() == "current"
    assert repo.state() == before


@pytest.mark.parametrize("ahead", [False, True])
def test_dirty_but_not_behind_passes_untouched(repo, ahead):
    if ahead:
        commit(repo.work, {"app.py": "mine\n"})
    (repo.work / "keep.txt").write_text("edited\n")
    (repo.work / "app.py").write_text("staged\n")
    git(repo.work, "add", "app.py")
    before = repo.state()
    assert repo.sync() == "current"
    assert repo.state() == before


def test_clean_behind_is_forwarded(repo):
    commit(repo.other, {"middle.txt": "m\n"})
    head = repo.advance()
    assert repo.sync() == "forwarded"
    assert git(repo.work, "rev-parse", "HEAD") == git(repo.remote, "rev-parse", "main") == head
    assert git(repo.work, "symbolic-ref", "HEAD") == "refs/heads/main"
    assert git(repo.work, "status", "--porcelain") == ""
    assert (repo.work / "app.py").read_text() == "b\n"
    assert repo.sync() == "current"


def test_unrelated_untracked_and_ignored_files_survive_forward(repo):
    repo.advance()
    (repo.work / "note.txt").write_text("mine\n")
    (repo.work / "secret.local").write_text("mine\n")
    assert repo.sync() == "forwarded"
    assert (repo.work / "note.txt").read_text() == (repo.work / "secret.local").read_text() == "mine\n"


@pytest.mark.parametrize("name", ["app.py", "keep.txt"])
@pytest.mark.parametrize("staged", [False, True])
def test_behind_with_tracked_change_is_refused(repo, name, staged):
    repo.advance()
    (repo.work / name).write_text("edited\n")
    if staged:
        git(repo.work, "add", name)
    repo.refused("base_dirty")


def test_behind_with_colliding_untracked_file_is_refused(repo):
    repo.advance()
    (repo.work / "new.txt").write_text("mine\n")
    repo.refused("base_dirty")


def test_behind_with_colliding_ignored_file_is_refused(repo):
    (repo.other / "secret.local").write_text("theirs\n")
    git(repo.other, "add", "-f", "secret.local")
    repo.advance()
    (repo.work / "secret.local").write_text("mine\n")
    repo.refused("base_dirty")


def test_behind_with_hidden_tracked_change_is_refused(repo):
    """status가 숨기는 변경(assume-unchanged)도 덮지 않는다."""
    repo.advance()
    git(repo.work, "update-index", "--assume-unchanged", "app.py")
    (repo.work / "app.py").write_text("hidden\n")
    repo.refused("base_dirty")


def test_behind_with_unfinished_merge_is_refused(repo):
    repo.advance()
    (repo.work / ".git/MERGE_HEAD").write_text(repo.base + "\n")
    repo.refused("base_dirty")


def test_diverged_is_refused(repo):
    repo.advance()
    commit(repo.work, {"mine.txt": "m\n"})
    repo.refused("base_diverged")


def test_rewritten_remote_is_diverged(repo):
    repo.advance()
    assert repo.sync() == "forwarded"
    git(repo.other, "reset", "-q", "--hard", repo.base)
    commit(repo.other, {"app.py": "rewritten\n"})
    git(repo.other, "push", "-q", "--force", "origin", "main")
    repo.refused("base_diverged")


def test_behind_and_busy_is_refused(repo):
    repo.advance()
    repo.refused("base_busy", busy=True)


@pytest.mark.parametrize("detached", [False, True])
def test_other_branch(repo, detached):
    git(repo.work, "checkout", "-q", *(["--detach"] if detached else ["-b", "topic"]))
    before = repo.state()
    assert repo.sync() == "current"
    assert repo.state() == before
    repo.advance()
    repo.refused("base_branch")


def test_missing_remote_is_unreachable(repo):
    git(repo.work, "remote", "set-url", "origin", str(repo.tmp / "gone.git"))
    repo.refused("base_unreachable")


def test_missing_remote_branch_is_unreachable(repo):
    git(repo.remote, "update-ref", "-d", "refs/heads/main")
    repo.refused("base_unreachable")


def test_missing_checkout_is_unreachable(repo):
    assert repo.error(checkout=repo.tmp / "gone").details == {"hold": "base_unreachable"}


def test_folder_inside_another_repository_is_not_touched(repo):
    repo.advance()
    inner = repo.work / "inner"
    inner.mkdir()
    repo.refused("base_unreachable", checkout=inner)


def test_unreadable_remote_ref_is_unreachable(repo, monkeypatch):
    """fetch가 끝났어도 원격 커밋을 얻지 못했으면 원격을 읽지 못한 것이다."""
    repo.advance()
    real = basesync._git

    def unreadable(checkout, *args, **kw):
        if "refs/remotes/origin/main^{commit}" in args:
            return 1, b"", b""
        return real(checkout, *args, **kw)

    monkeypatch.setattr(basesync, "_git", unreadable)
    repo.refused("base_unreachable")


def test_leftover_index_lock_is_a_local_failure(repo):
    """원격은 읽었는데 남은 잠금 파일이 fast-forward를 막으면 원격 문제로 알리지 않는다."""
    head = repo.advance()
    lock = repo.work / ".git/index.lock"
    lock.touch()
    repo.refused("base_failed")
    assert git(repo.work, "rev-parse", "refs/remotes/origin/main") == head
    assert lock.exists()
    lock.unlink()
    assert repo.sync() == "forwarded"


def test_unreachable_remote_wins_over_leftover_lock(repo):
    """원격을 읽지 못했으면 사본에 잠금이 남아 있어도 원격 문제다."""
    (repo.work / ".git/index.lock").touch()
    git(repo.work, "remote", "set-url", "origin", str(repo.tmp / "gone.git"))
    repo.refused("base_unreachable")


def test_forward_that_did_not_reach_the_remote_commit_is_a_local_failure(repo, monkeypatch):
    """git이 성공이라고 해도 브랜치가 원격 커밋에 없으면 맞춘 것으로 보지 않는다."""
    repo.advance()
    real = basesync._git

    def idle(checkout, *args, **kw):
        return (0, b"", b"") if "merge" in args else real(checkout, *args, **kw)

    monkeypatch.setattr(basesync, "_git", idle)
    repo.refused("base_failed")


@pytest.mark.parametrize("command, code", [
    ("--show-toplevel", "base_unreachable"), ("fetch", "base_unreachable"),
    ("symbolic-ref", "base_failed"), ("status", "base_failed"), ("merge", "base_failed")])
def test_timeout_is_classified_by_whether_the_remote_was_read(repo, monkeypatch, command, code):
    repo.advance()
    real, seen = basesync._git, {}

    def slow(checkout, *args, **kw):
        if command in args:
            seen["timeout"] = kw.get("timeout", basesync._TIMEOUT)
            raise subprocess.TimeoutExpired(["git", "-C", checkout, *args], 1)
        return real(checkout, *args, **kw)

    monkeypatch.setattr(basesync, "_git", slow)
    repo.refused(code)
    assert seen["timeout"] == (20.0 if command == "fetch" else 15.0)


def test_stalled_fetch_is_stopped(repo, monkeypatch):
    """실제로 멈춘 전송을 한도 안에서 끊고 도우미 프로세스도 남기지 않는다."""
    repo.advance()
    pid = repo.tmp / "pid"
    script = repo.tmp / "stall.sh"
    script.write_text(f"#!/bin/sh\necho $$ > '{pid}'\nexec sleep 60\n")
    script.chmod(0o755)
    git(repo.work, "config", "remote.origin.uploadpack", str(script))
    monkeypatch.setattr(basesync, "FETCH_TIMEOUT", 1.5)
    started = time.monotonic()
    repo.refused("base_unreachable")
    assert time.monotonic() - started < 10
    child = int(pid.read_text())
    for _ in range(50):
        try:
            os.kill(child, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        pytest.fail("전송 도우미가 남았다")


def test_slow_forward_is_left_to_finish(repo, monkeypatch):
    """fast-forward가 한도를 넘으면 거절하되, 쓰는 도중에 죽이지 않아 사본이 온전히 맞춰진다."""
    head = repo.advance({"app.py": "b\n", ".gitattributes": "*.big filter=slow\n", "z.big": "z\n"})
    git(repo.work, "config", "filter.slow.smudge", "sleep 2; cat")
    real = basesync._git

    def short(checkout, *args, **kw):
        return real(checkout, *args, **({**kw, "timeout": 0.5} if "merge" in args else kw))

    monkeypatch.setattr(basesync, "_git", short)
    assert repo.error().details == {"hold": "base_failed"}
    for _ in range(100):
        if git(repo.work, "rev-parse", "HEAD") == head and not (repo.work / ".git/index.lock").exists():
            break
        time.sleep(0.1)
    assert git(repo.work, "rev-parse", "HEAD") == head
    assert (repo.work / "z.big").read_text() == "z\n"
    assert repo.sync() == "current"


def test_unexpected_failure_is_unreachable_without_path(repo, monkeypatch):
    def broken(checkout, *args, **kw):
        raise RuntimeError(checkout)

    monkeypatch.setattr(basesync, "_git", broken)
    assert repo.error().details == {"hold": "base_unreachable"}


def test_hooks_do_not_run_and_user_config_cannot_change_the_merge(repo):
    head = repo.advance()
    marker = repo.tmp / "hooked"
    hooks = repo.work / ".git/hooks"
    hooks.mkdir(exist_ok=True)
    for name in ("post-merge", "reference-transaction", "post-checkout"):
        (hooks / name).write_text(f"#!/bin/sh\ntouch '{marker}'\n")
        (hooks / name).chmod(0o755)
    git(repo.work, "config", "branch.main.mergeOptions", "--squash")
    git(repo.work, "config", "merge.ff", "false")
    assert repo.sync() == "forwarded"
    assert git(repo.work, "rev-parse", "HEAD") == head
    assert not marker.exists()


def test_fetch_config_cannot_move_local_branches(repo):
    """사본의 fetch 설정이 로컬 브랜치를 가리켜도(미러) 원격 추적 참조만 갱신한다."""
    git(repo.work, "checkout", "-q", "-b", "topic")
    git(repo.work, "config", "remote.origin.fetch", "+refs/heads/*:refs/heads/*")
    head = repo.advance()
    repo.refused("base_branch")
    assert git(repo.work, "rev-parse", "refs/remotes/origin/main") == head


def test_git_environment_is_not_inherited(repo, monkeypatch):
    """호출 환경의 GIT_*가 다른 저장소를 가리켜도 대상 사본만 다룬다."""
    head = repo.advance()
    monkeypatch.setenv("GIT_DIR", str(repo.other / ".git"))
    monkeypatch.setenv("GIT_WORK_TREE", str(repo.other))
    assert repo.sync() == "forwarded"
    monkeypatch.delenv("GIT_DIR")
    monkeypatch.delenv("GIT_WORK_TREE")
    assert git(repo.work, "rev-parse", "HEAD") == head


# ---- 푸시 재확인 ----

def pushed(repo, commit, checkout=None):
    """사본의 파일·색인·로컬 참조와 원격의 참조는 어느 경우에도 그대로다."""
    before, remote = repo.state(), git(repo.remote, "for-each-ref")
    found = basesync.pushed(str(checkout or repo.work), "main", commit)
    assert repo.state() == before and git(repo.remote, "for-each-ref") == remote
    return found


def test_pushed_when_the_remote_has_the_commit(repo):
    mine = commit(repo.work, {"mine.txt": "m\n"})
    # 푸시는 닿았지만 응답을 잃어 사본의 원격 추적 참조가 옛 값인 경우다.
    git(repo.work, "push", "-q", str(repo.remote), "main")
    assert git(repo.work, "rev-parse", "refs/remotes/origin/main") == repo.base
    assert pushed(repo, mine) is True
    git(repo.other, "pull", "-q", "--ff-only", "origin", "main")
    repo.advance()                                                    # 그 위에 다른 커밋이 더 올라갔다
    assert pushed(repo, mine) is True


def test_not_pushed_when_the_remote_lacks_the_commit(repo):
    mine = commit(repo.work, {"mine.txt": "m\n"})
    assert pushed(repo, mine) is False
    repo.advance()
    assert pushed(repo, mine) is False


@pytest.mark.parametrize("cause", ["remote", "branch", "checkout", "commit", "timeout"])
def test_push_is_unknown_when_it_cannot_be_read(repo, monkeypatch, cause):
    mine, checkout = commit(repo.work, {"mine.txt": "m\n"}), None
    if cause == "remote":
        git(repo.work, "remote", "set-url", "origin", str(repo.tmp / "gone.git"))
    elif cause == "branch":
        git(repo.remote, "update-ref", "-d", "refs/heads/main")
    elif cause == "checkout":
        checkout = repo.tmp / "gone"
    elif cause == "commit":
        mine = "f" * 40                                               # 이 사본에 없는 커밋(다른 저장소의 것)
    else:
        real = basesync._git

        def slow(checkout, *args, **kw):
            if "fetch" in args:
                raise subprocess.TimeoutExpired(["git", "-C", checkout, *args], 1)
            return real(checkout, *args, **kw)

        monkeypatch.setattr(basesync, "_git", slow)
    assert pushed(repo, mine, checkout) is None
