"""발주 전에 대상 작업 사본을 원격 대상 브랜치와 견준다. 깨끗하게 뒤처졌을 때만 fast-forward한다.
결과를 모르는 푸시가 원격에 닿았는지도 같은 원격 읽기로 본다.

사본에 쓰는 것은 fast-forward 하나다. 거절하거나 보기만 할 때 바뀌는 것은 원격 추적 참조뿐이다. 원격 읽기와
fast-forward는 푸시(`studio/service.py`의 `git_push`)처럼 사용자의 git 설정(자격 증명 도우미 등)으로 돌린다.
"""

from __future__ import annotations

import os
import re
import signal
import subprocess
import tempfile

from ...errors import ApiError

REASONS: dict[str, str] = {
    "base_dirty": "작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다.",
    "base_diverged": "작업 사본이 원격 main과 갈라졌습니다.",
    "base_busy": "작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다.",
    "base_branch": "작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다.",
    "base_unreachable": "원격 main을 읽지 못했습니다.",
    "base_failed": "작업 사본을 원격 main에 맞추지 못했습니다.",
}
FETCH_TIMEOUT = 20.0      # 원격 읽기 시간 한도(초)
_TIMEOUT = 15.0
_STOP_GRACE = 1.0         # 한도를 넘긴 git이 잠금 파일을 치우고 끝날 시간(초)
_REMOTE = "origin"        # 푸시 준비(jobs.REMOTE)와 같은 이름. jobs를 가져오면 순환 참조가 된다.
_OBJECT = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
_BRANCH = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._/-]{0,199}")
# 훅·fsmonitor·페이저가 끼어들지 못하게 하고, 자격 증명 도우미가 창을 띄우지 않게 한다.
_CONFIG = ("-c", "core.fsmonitor=false", "-c", "core.pager=cat", "-c", "core.hooksPath=/dev/null",
           "-c", "credential.interactive=false", "-c", "submodule.recurse=false")
_IN_PROGRESS = ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply")
# 사본의 파일이 막아 git이 아무것도 쓰지 않고 그만둔 경우의 문장(LC_ALL=C).
_BLOCKED = (b"overwritten by merge", b"would lose untracked files", b"have not concluded")


class _Failed(Exception):
    """git 결과를 믿을 수 없다. 문장·경로를 담지 않는다."""


def sync(target, busy: bool) -> str:
    """"current"(같거나 앞섬) 또는 "forwarded"(fast-forward함). 그 밖에는 ApiError(409)로 거절한다."""
    outcome = "base_unreachable"
    try:
        remote = _read_remote(target.checkout, target.branch)
        outcome = "base_failed"                   # 원격은 읽었다. 여기부터의 실패(시간 초과 포함)는 사본 쪽 문제다.
        outcome = _align(target.checkout, target.branch, remote, busy)
    except Exception:
        pass
    # except 밖에서 올린다. 명령줄(경로)을 담은 원래 예외가 __context__로 딸려 나가지 않는다.
    if outcome in REASONS:
        raise ApiError(409, "conflict", REASONS[outcome], {"hold": outcome})
    return outcome


def pushed(checkout: str, branch: str, commit: str) -> bool | None:
    """원격 대상 브랜치를 새로 읽어 그 커밋이 들어 있는지 본다. 읽지 못했거나 이 사본에 없는 커밋이면 None(모름)이다."""
    try:
        return _ancestor(checkout, commit, _read_remote(checkout, branch))
    except Exception:
        return None


def _read_remote(checkout: str, branch: str) -> str:
    """원격 대상 브랜치를 읽어 원격 추적 참조를 갱신하고 그 커밋을 준다."""
    if not os.path.isabs(checkout) or not _BRANCH.fullmatch(branch) or ".." in branch:
        raise _Failed
    # 사본이 저장소가 아니면 git은 상위 폴더의 저장소를 찾는다. 그 저장소를 건드리지 않게 최상위인지 본다.
    if not os.path.samefile(_line(checkout, "rev-parse", "--show-toplevel"), checkout):
        raise _Failed
    local_ref, remote_ref = f"refs/heads/{branch}", f"refs/remotes/{_REMOTE}/{branch}"
    # 앞의 +는 원격 추적 참조에만 걸린다(원격 기록이 다시 쓰였으면 갈라짐으로 판정하려고). 빈 refmap은
    # 사본의 fetch 설정이 다른 참조(로컬 브랜치 포함)를 함께 고치지 못하게 한다.
    _out(checkout, "fetch", "--quiet", "--no-tags", "--no-prune", "--no-recurse-submodules", "--no-write-fetch-head",
         "--no-auto-maintenance", "--refmap=", _REMOTE, f"+{local_ref}:{remote_ref}", timeout=FETCH_TIMEOUT)
    return _commit(checkout, remote_ref)


def _align(checkout: str, branch: str, remote: str, busy: bool) -> str:
    """사본을 읽어 둔 원격 커밋과 견주고, 깨끗하게 뒤처졌으면 맞춘다."""
    local_ref = f"refs/heads/{branch}"
    code, current, _ = _git(checkout, "symbolic-ref", "--quiet", "HEAD")
    if code not in (0, 1):                        # 1은 브랜치에 있지 않은 상태(detached)
        raise _Failed
    on_branch = code == 0 and current.strip() == local_ref.encode()
    if _git(checkout, "show-ref", "--verify", "--quiet", local_ref)[0] != 0:
        if on_branch:
            raise _Failed
        return "base_branch"
    local = _commit(checkout, local_ref)
    if _ancestor(checkout, remote, local):
        return "current"
    if not _ancestor(checkout, local, remote):
        return "base_diverged"
    if not on_branch:
        return "base_branch"
    if busy:
        return "base_busy"
    if _dirty(checkout):
        return "base_dirty"
    return _forward(checkout, branch, local_ref, remote)


def _dirty(checkout: str) -> bool:
    """추적 파일의 수정·스테이징이나 끝나지 않은 병합·재배치가 있는가.

    미추적·무시된 파일은 들어올 파일과 겹칠 때만 문제이고, 그때는 `_forward`의 git이 쓰기 전에 거절한다.
    """
    if _out(checkout, "status", "--porcelain=v1", "-z", "--untracked-files=no", "--ignore-submodules=untracked"):
        return True
    git_dir = _line(checkout, "rev-parse", "--absolute-git-dir")
    return any(os.path.lexists(os.path.join(git_dir, name)) for name in _IN_PROGRESS)


def _forward(checkout: str, branch: str, local_ref: str, remote: str) -> str:
    # 사용자의 브랜치별 병합 옵션(--squash 등)은 비운다. --no-overwrite-ignore: 무시된 파일도 덮지 않는다.
    code, _, err = _git(checkout, "-c", f"branch.{branch}.mergeOptions=", "merge", "--quiet", "--ff-only", "--commit",
                        "--no-squash", "--no-stat", "--no-autostash", "--no-overwrite-ignore", remote, stop=False)
    if code != 0:
        if any(text in err for text in _BLOCKED):
            return "base_dirty"
        raise _Failed
    if _commit(checkout, local_ref) != remote:
        raise _Failed
    return "forwarded"


def _ancestor(checkout: str, older: str, newer: str) -> bool:
    code = _git(checkout, "merge-base", "--is-ancestor", older, newer)[0]
    if code not in (0, 1):
        raise _Failed
    return code == 0


def _commit(checkout: str, ref: str) -> str:
    value = _line(checkout, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}")
    if not _OBJECT.fullmatch(value):
        raise _Failed
    return value


def _line(checkout: str, *args: str) -> str:
    return os.fsdecode(_out(checkout, *args).removesuffix(b"\n"))


def _out(checkout: str, *args: str, timeout: float = _TIMEOUT) -> bytes:
    code, out, _ = _git(checkout, *args, timeout=timeout)
    if code != 0:
        raise _Failed
    return out


def _env() -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_") and k != "SSH_ASKPASS"}
    env.update(GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0", GIT_NO_REPLACE_OBJECTS="1", GIT_ASKPASS="",
               SSH_ASKPASS_REQUIRE="never", LC_ALL="C")
    return env


def _git(checkout: str, *args: str, timeout: float = _TIMEOUT, stop: bool = True) -> tuple[int, bytes, bytes]:
    """git 하나를 돌려 (종료 코드, 출력, 오류 출력)을 준다. 한도를 넘으면 TimeoutExpired.

    새 세션에서 돌려 ssh가 터미널에 암호를 묻지 못하게 하고, 한도를 넘기면 전송 도우미까지 함께 멈춘다.
    `stop=False`(fast-forward)는 한도를 넘겨도 죽이지 않는다. 파일을 쓰는 도중에 죽이면 사본이 반쯤 바뀐 채
    남기 때문이다. 출력을 파이프가 아니라 파일로 받아 기다리기를 그만둬도 git이 끝까지 간다.
    """
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        process = subprocess.Popen(["git", *_CONFIG, "-C", checkout, *args], env=_env(), stdin=subprocess.DEVNULL,
                                   stdout=out, stderr=err, start_new_session=True)
        try:
            code = process.wait(timeout)
        except BaseException:
            if stop:
                _stop(process)
            raise
        out.seek(0)
        err.seek(0)
        return code, out.read(), err.read()


def _stop(process: subprocess.Popen) -> None:
    for number in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, number)
        except OSError:
            pass
        try:
            process.wait(_STOP_GRACE)
            return
        except subprocess.TimeoutExpired:
            continue
