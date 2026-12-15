"""확정 범위 파일만 대상 작업 사본에 쓰고 커밋 하나를 만든다. 푸시·강제·훅 우회 없음.

호출자(JobService.apply)가 세대·범위·해시를 이미 확인했다. 여기서는 작업 사본 상태를 다시 보고, 그 파일들에
미커밋 변경이 있거나 경로가 링크·폴더를 지나면 아무것도 쓰지 않는다. 쓰다가 실패하면 원래 내용으로 되돌린다.
"""

from __future__ import annotations

import os
import re
import shutil
import stat
import subprocess

from ...errors import ApiError

_TIMEOUT = 60.0
_COMMIT = re.compile(r"^[0-9a-f]{40}$")


def _conflict(reason: str) -> ApiError:
    return ApiError(409, "conflict", "개발실 목록을 다시 확인하세요.", {"reason": reason})


def _unavailable() -> ApiError:
    return ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {})


def _git(root: str, *args: str) -> subprocess.CompletedProcess:
    git = shutil.which("git", path="/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin")
    if not git:
        raise _unavailable()
    # 호출 환경의 GIT_* 값(다른 저장소·색인 지정 등)은 버리고 사용자의 git 설정·훅은 그대로 둔다.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_TERMINAL_PROMPT="0", LC_ALL="C")
    try:
        return subprocess.run([git, "-c", "core.fsmonitor=false", "-C", root, "--literal-pathspecs", *args],
                              env=env, capture_output=True, timeout=_TIMEOUT, stdin=subprocess.DEVNULL, check=False)
    except (OSError, subprocess.SubprocessError):
        raise _unavailable() from None


def _out(root: str, *args: str) -> str:
    done = _git(root, *args)
    if done.returncode != 0:
        raise _unavailable()
    return done.stdout.decode("utf-8", "replace").strip()


def _head(root: str) -> str:
    value = _out(root, "rev-parse", "--verify", "HEAD^{commit}")
    if not _COMMIT.match(value):
        raise _unavailable()
    return value


def _open_dir(root_fd: int, parts: list[str], *, create: bool, made: list[str]) -> int:
    """링크를 따라가지 않고 폴더를 하나씩 연다. 없으면 만들고(create) 만든 경로를 made에 남긴다."""
    fd = os.dup(root_fd)
    try:
        for i, part in enumerate(parts):
            try:
                nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            except FileNotFoundError:
                if not create:
                    raise
                os.mkdir(part, 0o755, dir_fd=fd)
                made.append("/".join(parts[:i + 1]))
                nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
        return fd
    except BaseException:
        os.close(fd)
        raise


def _inspect(root_fd: int, path: str) -> bytes | None:
    """쓰기 전 확인: 상위는 링크 아닌 폴더(없어도 됨), 파일은 링크 아닌 일반 파일(없어도 됨). 지금 내용을 돌려준다."""
    parts = path.split("/")
    fd = os.dup(root_fd)
    try:
        for part in parts[:-1]:
            try:
                info = os.stat(part, dir_fd=fd, follow_symlinks=False)
            except FileNotFoundError:
                return None
            if not stat.S_ISDIR(info.st_mode):
                raise _conflict("invalid_path")
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
        try:
            info = os.stat(parts[-1], dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            return None
        if not stat.S_ISREG(info.st_mode):
            raise _conflict("invalid_path")
        handle = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW, dir_fd=fd)
        with os.fdopen(handle, "rb") as stream:
            return stream.read()
    finally:
        os.close(fd)


def _write(root_fd: int, path: str, data: bytes | None, made: list[str]) -> None:
    """data가 None이면 파일을 지운다(되돌리기 전용)."""
    parts = path.split("/")
    fd = _open_dir(root_fd, parts[:-1], create=data is not None, made=made)
    try:
        if data is None:
            try:
                os.unlink(parts[-1], dir_fd=fd)
            except FileNotFoundError:
                pass
            return
        handle = os.open(parts[-1], os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o644, dir_fd=fd)
        with os.fdopen(handle, "wb") as stream:
            stream.write(data)
    finally:
        os.close(fd)


def _restore(root: str, root_fd: int, originals: dict[str, bytes | None], made: list[str]) -> None:
    paths = list(originals)
    _git(root, "reset", "-q", "--", *paths)
    for path, data in originals.items():
        try:
            _write(root_fd, path, data, [])
        except OSError:
            pass
    for folder in reversed(made):
        try:
            os.rmdir(os.path.join(root, folder))
        except OSError:
            pass


def commit_files(checkout: str, branch: str, files: dict[str, bytes], message: str) -> str:
    """files(경로 → 내용)만 쓰고 그 경로만 커밋한다. 바뀐 것이 없으면 커밋하지 않고 지금 HEAD를 돌려준다.

    대상 브랜치가 체크아웃돼 있어야 하고(아니면 409 wrong_branch), 그 경로에 미커밋·무시된 로컬 변경이
    있으면 409 uncommitted_changes로 아무것도 쓰지 않는다. 다른 파일의 변경은 건드리지 않는다.
    """
    if not isinstance(checkout, str) or not os.path.isabs(checkout) or not os.path.isdir(checkout):
        raise _unavailable()
    root = os.path.realpath(checkout)
    top = _git(root, "rev-parse", "--show-toplevel")
    if top.returncode != 0 or os.path.realpath(top.stdout.decode("utf-8", "replace").strip()) != root:
        raise _conflict("not_a_repository")
    symbolic = _git(root, "symbolic-ref", "-q", "HEAD")
    if symbolic.returncode != 0 or symbolic.stdout.decode("utf-8", "replace").strip() != f"refs/heads/{branch}":
        raise _conflict("wrong_branch")
    tip = _head(root)
    paths = sorted(files)
    status = _git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignored=matching", "--",
                  *paths)
    if status.returncode != 0:
        raise _unavailable()
    if status.stdout.strip(b"\0"):
        raise _conflict("uncommitted_changes")
    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        originals = {path: _inspect(root_fd, path) for path in paths}
        made: list[str] = []
        try:
            for path in paths:
                _write(root_fd, path, files[path], made)
        except OSError:
            _restore(root, root_fd, originals, made)
            raise _conflict("invalid_path") from None
        try:
            if _git(root, "add", "--", *paths).returncode != 0:
                raise _conflict("commit_failed")
            staged = _git(root, "diff", "--cached", "--quiet", "--", *paths)
            if staged.returncode == 0:
                return tip                                   # 내용이 같아 바뀐 것이 없다
            if staged.returncode != 1:
                raise _unavailable()
            done = _git(root, "commit", "-q", "-m", message, "--", *paths)
            if done.returncode != 0:
                raise _conflict("commit_failed")
        except ApiError:
            _restore(root, root_fd, originals, made)
            raise
    finally:
        os.close(root_fd)
    created = _head(root)
    if created == tip or _out(root, "rev-parse", "--verify", f"{created}^") != tip:
        raise _unavailable()
    return created
