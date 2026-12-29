"""발주 전에 대상 작업 사본을 원격 대상 브랜치와 견준다. 깨끗하게 뒤처졌을 때만 fast-forward한다.

사본에 쓰는 것은 fast-forward 하나다. 거절할 때 바뀌는 것은 원격 추적 참조뿐이다. 원격 읽기와 git 실행은
`remote.py`가 맡는다.
"""

from __future__ import annotations

import os

from ...errors import ApiError
from . import remote

REASONS: dict[str, str] = {
    "base_dirty": "작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다.",
    "base_diverged": "작업 사본이 원격 main과 갈라졌습니다.",
    "base_busy": "작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다.",
    "base_branch": "작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다.",
    "base_unreachable": "원격 main을 읽지 못했습니다.",
    "base_failed": "작업 사본을 원격 main에 맞추지 못했습니다.",
}
FETCH_TIMEOUT = 20.0      # 원격 읽기 시간 한도(초)
_IN_PROGRESS = ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply")
# 사본의 파일이 막아 git이 아무것도 쓰지 않고 그만둔 경우의 문장(LC_ALL=C).
_BLOCKED = (b"overwritten by merge", b"would lose untracked files", b"have not concluded")


def sync(target, busy: bool) -> str:
    """"current"(같거나 앞섬) 또는 "forwarded"(fast-forward함). 그 밖에는 ApiError(409)로 거절한다."""
    outcome = "base_unreachable"
    try:
        address = remote.source(target.checkout)
        if address and (tip := remote.read(target.checkout, target.branch, address=address, timeout=FETCH_TIMEOUT)):
            outcome = "base_failed"               # 원격은 읽었다. 여기부터의 실패(시간 초과 포함)는 사본 쪽 문제다.
            outcome = _align(target.checkout, target.branch, tip, busy, address)
    except Exception:
        pass
    # except 밖에서 올린다. 명령줄(경로)을 담은 원래 예외가 __context__로 딸려 나가지 않는다.
    if outcome in REASONS:
        raise ApiError(409, "conflict", REASONS[outcome], {"hold": outcome})
    return outcome


def _align(checkout: str, branch: str, tip: str, busy: bool, address: str) -> str:
    """사본을 읽어 둔 원격 커밋과 견주고, 깨끗하게 뒤처졌으면 맞춘다."""
    local_ref = f"refs/heads/{branch}"
    code, current, _ = remote.run(checkout, "symbolic-ref", "--quiet", "HEAD")
    if code not in (0, 1):                        # 1은 브랜치에 있지 않은 상태(detached)
        raise remote.Failed
    on_branch = code == 0 and current.strip() == local_ref.encode()
    if remote.run(checkout, "show-ref", "--verify", "--quiet", local_ref)[0] != 0:
        if on_branch:
            raise remote.Failed
        return "base_branch"
    local = remote.commit_of(checkout, local_ref)
    if remote.ancestor(checkout, tip, local):
        return "current" if remote.source(checkout) == address else "base_failed"
    if not remote.ancestor(checkout, local, tip):
        return "base_diverged"
    if not on_branch:
        return "base_branch"
    if busy:
        return "base_busy"
    if _dirty(checkout):
        return "base_dirty"
    if remote.source(checkout) != address:
        return "base_failed"
    return _forward(checkout, branch, local_ref, tip)


def _dirty(checkout: str) -> bool:
    """추적 파일의 수정·스테이징이나 끝나지 않은 병합·재배치가 있는가.

    미추적·무시된 파일은 들어올 파일과 겹칠 때만 문제이고, 그때는 `_forward`의 git이 쓰기 전에 거절한다.
    """
    if remote.out(checkout, "status", "--porcelain=v1", "-z", "--untracked-files=no",
                  "--ignore-submodules=untracked"):
        return True
    git_dir = remote.line(checkout, "rev-parse", "--absolute-git-dir")
    return any(os.path.lexists(os.path.join(git_dir, name)) for name in _IN_PROGRESS)


def _forward(checkout: str, branch: str, local_ref: str, tip: str) -> str:
    # 사용자의 브랜치별 병합 옵션(--squash 등)은 비운다. --no-overwrite-ignore: 무시된 파일도 덮지 않는다.
    code, _, err = remote.run(checkout, "-c", f"branch.{branch}.mergeOptions=", "merge", "--quiet", "--ff-only",
                              "--commit", "--no-squash", "--no-stat", "--no-autostash", "--no-overwrite-ignore", tip,
                              stop=False)
    if code != 0:
        if any(text in err for text in _BLOCKED):
            return "base_dirty"
        raise remote.Failed
    if remote.commit_of(checkout, local_ref) != tip:
        raise remote.Failed
    return "forwarded"
