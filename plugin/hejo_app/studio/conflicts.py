"""푸시 전 작업 사본 충돌 검사. 읽기 전용 git 명령만 쓰고 네트워크·파일 변경은 하지 않는다."""
import os
import posixpath
import re
import shutil
import subprocess
from collections.abc import Sequence

_TIMEOUT = 15.0
_OBJECT = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
_SYMLINK = "120000"
# 진행 중인 병합·재배치·골라 담기·되돌리기는 미커밋 변경으로 본다.
_IN_PROGRESS = ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply")
# 저장소 설정이 외부 프로그램을 부르지 않게 한다(fsmonitor, 텍스트 변환, 외부 diff, 페이저).
_CONFIG = ("-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false",
           "-c", "diff.external=", "-c", "core.pager=cat")


def _paths(paths: Sequence[str]) -> tuple[str, ...]:
    """허용 경로를 저장소 기준 상대 경로로 정규화한다. 빈 튜플은 저장소 전체다."""
    if isinstance(paths, str):
        raise ValueError("paths must be a sequence of strings")
    result = set()
    for entry in paths:
        if not isinstance(entry, str) or not entry or "\0" in entry or "\\" in entry:
            raise ValueError("invalid path entry")
        if entry.startswith("/") or ".." in entry.split("/"):
            raise ValueError("path must stay inside the repository")
        normal = posixpath.normpath(entry)
        if normal == ".":
            return ()
        result.add(normal)
    return tuple(sorted(result))


def _allowed(path: str, allowed: tuple[str, ...]) -> bool:
    return not allowed or any(path == a or path.startswith(a + "/") for a in allowed)


def _env(checkout: str) -> dict[str, str]:
    env = {key: value for key, value in os.environ.items()
           if key in ("PATH", "HOME", "TMPDIR", "USER", "LOGNAME")}
    env.update(LC_ALL="C", GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0",
               GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ATTR_NOSYSTEM="1",
               GIT_NO_REPLACE_OBJECTS="1", GIT_CEILING_DIRECTORIES=os.path.dirname(checkout))
    return env


class _Git:
    def __init__(self, checkout: str):
        self.checkout = checkout
        self.env = _env(checkout)
        self.binary = shutil.which("git", path=self.env.get("PATH")) or "git"

    def run(self, *args: str) -> tuple[int | None, bytes]:
        argv = [self.binary, "--no-pager", "-C", self.checkout, *_CONFIG, *args]
        try:
            done = subprocess.run(argv, env=self.env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                  timeout=_TIMEOUT, check=False, shell=False)
        except (OSError, subprocess.TimeoutExpired):
            return None, b""
        return done.returncode, done.stdout

    def text(self, *args: str) -> str | None:
        code, out = self.run(*args)
        if code != 0:
            return None
        try:
            return out.decode().rstrip("\n")
        except UnicodeDecodeError:
            return None

    def commit(self, ref: str) -> str | None:
        value = self.text("rev-parse", "-q", "--verify", "--end-of-options", ref + "^{commit}")
        return value if value and _OBJECT.match(value) else None

    def ancestor(self, older: str, newer: str) -> bool:
        return self.run("merge-base", "--is-ancestor", older, newer)[0] == 0


def _valid_ref_part(git: _Git, name: str) -> bool:
    return (isinstance(name, str) and bool(name) and not name.startswith("-")
            and git.run("check-ref-format", "refs/x/" + name)[0] == 0)


def _changed(git: _Git, base: str | None, head: str) -> list[tuple[str, str, str]] | None:
    """기준 이후 바뀐 (경로, 새 모드, 새 객체) 목록. 실패하면 None."""
    if base is None:
        code, out = git.run("ls-tree", "-r", "-z", "--full-tree", head)
        if code != 0:
            return None
        result = []
        for record in filter(None, out.split(b"\0")):
            meta, _, path = record.partition(b"\t")
            mode, _, obj = meta.decode().split(" ")
            result.append((path.decode("utf-8", "surrogateescape"), mode, obj))
        return result
    code, out = git.run("diff-tree", "-r", "-z", "--no-renames", "--no-ext-diff",
                        "--no-textconv", "--raw", base, head)
    if code != 0:
        return None
    fields = out.split(b"\0")
    if fields and fields[-1] == b"":
        fields.pop()
    result = []
    for meta, path in zip(fields[0::2], fields[1::2]):
        _, new_mode, _, new_obj, _ = meta.decode().lstrip(":").split(" ")
        result.append((path.decode("utf-8", "surrogateescape"), new_mode, new_obj))
    return result


def _outside(git: _Git, changes, allowed: tuple[str, ...]) -> bool:
    for path, mode, obj in changes:
        if not _allowed(path, allowed):
            return True
        if mode != _SYMLINK:
            continue
        code, target = git.run("cat-file", "blob", obj)
        if code != 0:
            return True
        target = target.decode("utf-8", "surrogateescape")
        if target.startswith("/"):
            return True
        resolved = posixpath.normpath(posixpath.join(posixpath.dirname(path), target))
        if resolved == ".." or resolved.startswith("../"):
            return True
        if not _allowed(resolved, allowed) and not (resolved == "." and not allowed):
            return True
    return False


def _shared(git: _Git, checkout: str, others: Sequence[str]) -> bool:
    mine = {checkout}
    git_dir = git.text("rev-parse", "--path-format=absolute", "--git-dir")
    common = git.text("rev-parse", "--path-format=absolute", "--git-common-dir")
    if git_dir and common and os.path.realpath(git_dir) != os.path.realpath(common):
        # 연결된 작업 폴더라면 본 작업 폴더도 같은 쓰기 영역으로 본다.
        mine.add(os.path.realpath(os.path.dirname(os.path.realpath(common))))
    elif common:
        # 본 작업 폴더라면 연결된 작업 폴더 목록을 본다(형제 연결 폴더끼리는 공유가 아니다).
        code, out = git.run("worktree", "list", "--porcelain", "-z")
        if code == 0:
            for record in out.split(b"\0"):
                if record.startswith(b"worktree "):
                    mine.add(os.path.realpath(record[9:].decode("utf-8", "surrogateescape")))
    for other in others:
        if not isinstance(other, str) or not other:
            continue
        other = os.path.realpath(other)
        if other in mine:
            return True
        if other.startswith(checkout + os.sep) or checkout.startswith(other + os.sep):
            return True
    return False


def inspect(checkout: str, branch: str, base: str | None, paths: Sequence[str], *,
            remote: str = "origin", others: Sequence[str] = (), commit: str | None = None) -> list[str]:
    """푸시를 막는 이유 코드. commit이 없으면 대상 브랜치에 있는지 보고 작업 사본의 HEAD를 검사한다.

    commit이 있으면 브랜치 이름 대신 HEAD가 그 커밋인지 보고(다르면 head_moved) 그 커밋을 검사한다.
    원격은 추적 참조로만 본다. 부르는 쪽이 `development/remote.py`로 먼저 새로 읽고, 못 읽었으면
    remote_unknown으로 막는다.
    """
    allowed = _paths(paths)
    if not isinstance(checkout, str) or not checkout or not os.path.isabs(checkout):
        return ["not_a_repository"]
    checkout = os.path.realpath(checkout)
    if not os.path.isdir(checkout):
        return ["not_a_repository"]
    git = _Git(checkout)
    top = git.text("rev-parse", "--path-format=absolute", "--show-toplevel")
    if not top or os.path.realpath(top) != checkout:
        return ["not_a_repository"]

    reasons = set()
    branch_ok = _valid_ref_part(git, branch)
    head = git.commit("HEAD")
    if commit is None:
        current = git.text("symbolic-ref", "-q", "HEAD")
        if not branch_ok or current != "refs/heads/" + branch:
            reasons.add("wrong_branch")
    else:
        if head != commit:
            reasons.add("head_moved")
            # 아래의 head는 검사할 커밋이다.
            head = git.commit(commit) if isinstance(commit, str) and _OBJECT.match(commit) else None
        if base is not None and base == head:
            reasons.add("no_changes")

    if base is not None and not (isinstance(base, str) and _OBJECT.match(base)):
        base_ok = False
    elif base is not None:
        base_ok = head is not None and git.commit(base) == base and git.ancestor(base, head)
    else:
        base_ok = True
    if not base_ok:
        reasons.add("base_moved")

    code, status = git.run("status", "--porcelain=v1", "-z", "--untracked-files=all",
                           "--ignore-submodules=none", "--no-renames")
    if code != 0 or status:
        reasons.add("uncommitted_changes")
    for marker in _IN_PROGRESS:
        marker_path = git.text("rev-parse", "--path-format=absolute", "--git-path", marker)
        if marker_path is None or os.path.lexists(marker_path):
            reasons.add("uncommitted_changes")

    if head is not None and (base is None or base_ok):
        changes = _changed(git, base, head)
        if changes is None or _outside(git, changes, allowed):
            reasons.add("outside_paths")

    if _shared(git, checkout, others):
        reasons.add("shared_checkout")

    configured = (_valid_ref_part(git, remote)
                  and git.run("config", "--get", "remote." + remote + ".url")[0] == 0)
    tracked = git.commit("refs/remotes/" + remote + "/" + branch) if configured and branch_ok else None
    if not configured:
        reasons.add("remote_unknown")
    elif tracked is None:
        # 빈 원격의 최초 커밋: 원격 브랜치가 없고 로컬 커밋이 뿌리 커밋일 때만 허용한다.
        parents = git.text("rev-list", "--parents", "-n", "1", head) if head else None
        first = base is None and parents is not None and parents.split(" ") == [head]
        exists = git.run("rev-parse", "-q", "--verify",
                         "refs/remotes/" + remote + "/" + branch)[0] == 0 if branch_ok else True
        if not first or exists:
            reasons.add("remote_unknown")
    elif base is None:
        reasons.add("remote_moved")
    elif tracked != base and not (head is not None and git.ancestor(base, tracked)
                                  and git.ancestor(tracked, head)):
        reasons.add("remote_moved")
    return sorted(reasons)
