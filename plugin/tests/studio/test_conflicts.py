"""임시 git 저장소(로컬 디스크의 bare 원격 포함)에서 충돌 사유 코드를 확인한다. 네트워크는 쓰지 않는다."""
import hashlib
import os
import subprocess

import pytest

from hejo_app.studio.conflicts import inspect
from hejo_app.studio.development import git as reads
from hejo_app.studio.development import remote as remotes

IDENTITY = ("-c", "user.name=Test", "-c", "user.email=user@example.com",
            "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false")


@pytest.fixture(autouse=True)
def git_env(tmp_path, monkeypatch):
    for key in list(os.environ):
        if key.startswith("GIT_"):
            monkeypatch.delenv(key)
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", os.devnull)
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    monkeypatch.setenv("GIT_TERMINAL_PROMPT", "0")
    monkeypatch.setenv("GIT_CEILING_DIRECTORIES", str(tmp_path))


def git(cwd, *args):
    done = subprocess.run(["git", *IDENTITY, "-C", str(cwd), *args], check=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return done.stdout.strip()


def commit(repo, files, message="change"):
    for name, content in files.items():
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", message)
    return git(repo, "rev-parse", "HEAD")


@pytest.fixture
def setup(tmp_path):
    """bare 원격에 기준 커밋을 올린 뒤 작업 사본에서 허용 경로 안의 커밋을 하나 더 만든다."""
    remote = tmp_path / "remote.git"
    git(tmp_path, "init", "-q", "--bare", str(remote))
    work = tmp_path / "work"
    git(tmp_path, "clone", "-q", str(remote), str(work))
    base = commit(work, {"src/app.py": "a\n", "docs/readme.txt": "r\n"}, "base")
    git(work, "push", "-q", "origin", "main")
    head = commit(work, {"src/app.py": "b\n"}, "job")
    return dict(tmp=tmp_path, remote=remote, work=work, base=base, head=head)


def run(s, **kw):
    args = dict(checkout=str(s["work"]), branch="main", base=s["base"], paths=("src",))
    args.update(kw)
    checkout, branch, base, paths = (args.pop(k) for k in ("checkout", "branch", "base", "paths"))
    return inspect(checkout, branch, base, paths, **args)


def test_clean(setup):
    assert run(setup) == []
    assert run(setup, paths=()) == []
    assert run(setup, paths=("./src/",)) == []


def test_not_a_repository(setup):
    plain = setup["tmp"] / "plain"
    plain.mkdir()
    assert run(setup, checkout=str(plain)) == ["not_a_repository"]
    assert run(setup, checkout=str(setup["tmp"] / "missing")) == ["not_a_repository"]
    assert run(setup, checkout=str(setup["work"] / "src")) == ["not_a_repository"]
    assert run(setup, checkout="relative") == ["not_a_repository"]


def test_wrong_branch(setup):
    assert "wrong_branch" in run(setup, branch="other")
    git(setup["work"], "checkout", "-q", "--detach")
    assert "wrong_branch" in run(setup)
    git(setup["work"], "checkout", "-q", "main")
    assert "wrong_branch" in run(setup, branch="-bad")


def test_base_moved(setup):
    work = setup["work"]
    git(work, "checkout", "-q", "-b", "side", setup["base"])
    side = commit(work, {"src/side.py": "s\n"}, "side")
    git(work, "checkout", "-q", "main")
    # 원격은 실제 기준에 있으므로 엉뚱한 기준과도 어긋난다.
    assert run(setup, base=side) == ["base_moved", "remote_moved"]
    assert run(setup, base="f" * 40) == ["base_moved", "remote_moved"]
    assert run(setup, base="HEAD") == ["base_moved", "remote_moved"]


def test_uncommitted_changes(setup):
    (setup["work"] / "src" / "app.py").write_text("dirty\n")
    assert run(setup) == ["uncommitted_changes"]


def test_uncommitted_merge_in_progress(setup):
    work = setup["work"]
    git(work, "checkout", "-q", "-b", "side", setup["base"])
    commit(work, {"src/app.py": "conflict\n"}, "side")
    git(work, "checkout", "-q", "main")
    subprocess.run(["git", *IDENTITY, "-C", str(work), "merge", "-q", "side"],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    assert (work / ".git" / "MERGE_HEAD").exists()
    assert "uncommitted_changes" in run(setup)
    git(work, "merge", "--abort")
    assert run(setup) == []


def test_other_task_files_left_untouched(setup):
    work = setup["work"]
    modified = work / "docs" / "readme.txt"
    modified.write_text("other task edit\n")
    untracked = work / "notes" / "draft.txt"
    untracked.parent.mkdir()
    untracked.write_text("other task draft\n")

    def snapshot():
        files = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in (modified, untracked)}
        return files, git(work, "status", "--porcelain=v1", "--untracked-files=all"), \
            (work / ".git" / "index").read_bytes()

    before = snapshot()
    assert run(setup) == ["uncommitted_changes"]
    assert snapshot() == before


def test_outside_paths(setup):
    commit(setup["work"], {"docs/readme.txt": "changed\n"}, "outside")
    assert run(setup) == ["outside_paths"]
    assert run(setup, paths=("src", "docs")) == []
    assert run(setup, paths=()) == []


def test_symlink_escaping_paths(setup):
    work = setup["work"]
    os.symlink("../docs/readme.txt", work / "src" / "link")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "link")
    assert run(setup) == ["outside_paths"]
    assert run(setup, paths=("src", "docs")) == []


def test_symlink_escaping_repository(setup):
    work = setup["work"]
    os.symlink("../../outside", work / "src" / "link")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "link")
    assert run(setup, paths=()) == ["outside_paths"]


def test_shared_checkout_same_folder(setup):
    assert run(setup, others=[str(setup["work"])]) == ["shared_checkout"]
    assert run(setup, others=[str(setup["work"] / "src" / "..")]) == ["shared_checkout"]


def test_linked_worktrees(setup):
    work, tmp = setup["work"], setup["tmp"]
    git(work, "worktree", "add", "-q", "-b", "job-a", str(tmp / "wa"), "main")
    git(work, "worktree", "add", "-q", "-b", "job-b", str(tmp / "wb"), "main")
    git(work, "update-ref", "refs/remotes/origin/job-a", setup["head"])
    git(work, "update-ref", "refs/remotes/origin/job-b", setup["head"])
    a = inspect(str(tmp / "wa"), "job-a", setup["head"], ("src",), others=[str(tmp / "wb")])
    b = inspect(str(tmp / "wb"), "job-b", setup["head"], ("src",), others=[str(tmp / "wa")])
    assert a == [] and b == []
    # 연결 폴더의 본 작업 폴더가 다른 작업에 배정되어 있으면 공유다(양방향).
    assert inspect(str(tmp / "wa"), "job-a", setup["head"], ("src",),
                   others=[str(work)]) == ["shared_checkout"]
    assert run(setup, others=[str(tmp / "wa")]) == ["shared_checkout"]


def test_remote_moved(setup):
    tmp, work = setup["tmp"], setup["work"]
    second = tmp / "second"
    git(tmp, "clone", "-q", str(setup["remote"]), str(second))
    moved = commit(second, {"src/other.py": "x\n"}, "elsewhere")
    git(second, "push", "-q", "origin", "main")
    assert run(setup) == []  # 로컬은 아직 모른다
    # fetch 대신 bare 원격의 객체 폴더를 대체 저장소로 걸고 추적 참조만 옮긴다.
    alternates = work / ".git" / "objects" / "info" / "alternates"
    alternates.write_text(str(setup["remote"] / "objects") + "\n")
    git(work, "update-ref", "refs/remotes/origin/main", moved)
    assert run(setup) == ["remote_moved"]


def test_remote_already_contains_part_of_job(setup):
    git(setup["work"], "update-ref", "refs/remotes/origin/main", setup["head"])
    assert run(setup) == []


def test_remote_unknown(setup):
    work = setup["work"]
    git(work, "update-ref", "-d", "refs/remotes/origin/main")
    assert run(setup) == ["remote_unknown"]
    assert run(setup, remote="nowhere") == ["remote_unknown"]


def test_empty_remote_first_commit(tmp_path):
    remote = tmp_path / "empty.git"
    git(tmp_path, "init", "-q", "--bare", str(remote))
    work = tmp_path / "fresh"
    git(tmp_path, "clone", "-q", str(remote), str(work))
    commit(work, {"src/app.py": "first\n"}, "first")
    assert inspect(str(work), "main", None, ("src",)) == []
    # 최초 커밋이 아니면 확인할 수 없다.
    commit(work, {"src/app.py": "second\n"}, "second")
    assert inspect(str(work), "main", None, ("src",)) == ["remote_unknown"]


def test_base_none_but_remote_exists(setup):
    assert "remote_moved" in run(setup, base=None, paths=())


@pytest.mark.parametrize("bad", [("/abs",), ("../up",), ("src/../../x",), ("",), "src"])
def test_invalid_paths(setup, bad):
    with pytest.raises(ValueError):
        run(setup, paths=bad)


def test_deterministic_multiple(setup):
    work = setup["work"]
    commit(work, {"docs/readme.txt": "changed\n"}, "outside")
    (work / "src" / "app.py").write_text("dirty\n")
    first = run(setup, branch="other", others=[str(work)])
    assert first == sorted(set(first))
    assert first == ["outside_paths", "remote_unknown", "shared_checkout",
                     "uncommitted_changes", "wrong_branch"]
    assert run(setup, branch="other", others=[str(work)]) == first


# ---- 승인할 커밋(commit)을 준 검사 ----

@pytest.fixture(params=["branch", "detached"])
def moved(setup, request):
    """작업 사본은 main이 아닌 곳에서 승인할 커밋에 있고, 로컬 main은 허용 경로 밖을 바꾼 다른 커밋을 가리킨다."""
    work = setup["work"]
    git(work, "checkout", "-q", "-b", "elsewhere", setup["base"])
    commit(work, {"docs/readme.txt": "elsewhere\n"}, "elsewhere")
    git(work, "checkout", "-q", *(["-b", "job"] if request.param == "branch" else ["--detach"]), setup["head"])
    git(work, "branch", "-q", "-f", "main", "elsewhere")
    return setup


def approve(s, **kw):
    return run(s, **{"commit": s["head"], **kw})


def test_commit_is_judged_whatever_the_branches_are(moved):
    assert run(moved) == ["wrong_branch"]
    assert approve(moved) == []
    git(moved["work"], "branch", "-q", "-D", "main")
    assert approve(moved) == []


def test_head_is_read_from_the_checkout_unless_a_branch_is_given(moved):
    work = str(moved["work"])
    assert reads.head(work) == moved["head"]
    assert reads.head(work, "main") == git(work, "rev-parse", "elsewhere")
    assert reads.head(work, "nowhere") is None


def test_commit_head_moved(moved):
    """승인 뒤에 더한 커밋은 검사 대상이 아니다. 그 내용이 아니라 달라졌다는 것만 알린다."""
    commit(moved["work"], {"docs/readme.txt": "later\n"}, "later")
    assert approve(moved) == ["head_moved"]


@pytest.mark.parametrize("bad", ["f" * 40, "HEAD", "main", "--all", ""])
def test_commit_must_be_the_full_hash_of_head(moved, bad):
    assert "head_moved" in approve(moved, commit=bad)


def test_commit_uncommitted_changes(moved):
    (moved["work"] / "src" / "app.py").write_text("dirty\n")
    assert approve(moved) == ["uncommitted_changes"]


def test_commit_outside_paths(moved):
    outside = commit(moved["work"], {"docs/readme.txt": "changed\n"}, "outside")
    assert approve(moved, commit=outside) == ["outside_paths"]
    assert approve(moved, commit=outside, paths=("src", "docs")) == []


def test_commit_shared_checkout(moved):
    assert approve(moved, others=[str(moved["work"])]) == ["shared_checkout"]


def test_commit_not_a_repository(moved):
    assert approve(moved, checkout=str(moved["work"] / "src")) == ["not_a_repository"]


def test_commit_without_new_commits(moved):
    git(moved["work"], "checkout", "-q", "--detach", moved["base"])
    assert approve(moved, commit=moved["base"]) == ["no_changes"]
    assert "no_changes" not in run(moved)


def test_commit_not_built_on_the_base(moved):
    """기준이 원격에 있는데 승인할 커밋이 그 기준 위에 있지 않다."""
    work = moved["work"]
    git(work, "push", "-q", "origin", "elsewhere:main")
    assert approve(moved, base=git(work, "rev-parse", "elsewhere")) == ["base_moved"]


def test_commit_remote_moved(moved):
    second = moved["tmp"] / "second"
    git(moved["tmp"], "clone", "-q", str(moved["remote"]), str(second))
    ahead = commit(second, {"src/other.py": "x\n"}, "ahead")
    git(second, "push", "-q", "origin", "main")
    assert remotes.read(str(moved["work"]), "main") == ahead
    assert approve(moved) == ["remote_moved"]


def test_commit_remote_unknown(moved):
    """한 번도 읽지 못한 원격이다. 읽은 적이 있으면 `remote.read`의 None으로만 알 수 있다."""
    work = moved["work"]
    git(work, "remote", "set-url", "origin", str(moved["tmp"] / "gone.git"))
    git(work, "update-ref", "-d", "refs/remotes/origin/main")
    assert remotes.read(str(work), "main") is None
    assert approve(moved) == ["remote_unknown"]
    assert approve(moved, branch="-bad") == ["remote_unknown"]


def test_commit_remote_branch_deleted(moved):
    """원격에서 지워진 브랜치를 낡은 추적 참조로 통과시키지 않는다."""
    git(moved["remote"], "update-ref", "-d", "refs/heads/main")
    assert remotes.read(str(moved["work"]), "main") == ""
    assert approve(moved) == ["remote_unknown"]


def test_commit_first_commit_of_an_empty_remote(tmp_path):
    remote, work = tmp_path / "empty.git", tmp_path / "fresh"
    git(tmp_path, "init", "-q", "--bare", str(remote))
    git(tmp_path, "clone", "-q", str(remote), str(work))
    first = commit(work, {"src/app.py": "first\n"}, "first")
    git(work, "checkout", "-q", "--detach")
    assert remotes.read(str(work), "main") == ""
    assert inspect(str(work), "main", None, ("src",), commit=first) == []
