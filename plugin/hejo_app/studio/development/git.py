"""작업 사본의 커밋과 변경 목록을 읽기만 한다. 네트워크·쓰기·외부 프로그램 호출 없음."""

from __future__ import annotations

import os
import re
import shutil
import subprocess

_TIMEOUT = 15.0
_OBJECT = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
_CONFIG = ("-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "diff.external=",
           "-c", "core.pager=cat", "-c", "core.hooksPath=/dev/null")
_LIMIT = 500


def _run(checkout: str, *args: str) -> str | None:
    git = shutil.which("git", path="/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin")
    if not git or not isinstance(checkout, str) or not os.path.isabs(checkout) or not os.path.isdir(checkout):
        return None
    env = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
           "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_REPLACE_OBJECTS": "1",
           "HOME": checkout}
    try:
        done = subprocess.run([git, *_CONFIG, "-C", checkout, *args], env=env, capture_output=True,
                              timeout=_TIMEOUT, stdin=subprocess.DEVNULL, check=False)
    except (OSError, subprocess.SubprocessError):
        return None
    return done.stdout.decode("utf-8", "replace") if done.returncode == 0 else None


def head(checkout: str, branch: str) -> str | None:
    """브랜치가 가리키는 커밋. 없거나 읽을 수 없으면 None."""
    out = _run(checkout, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}^{{commit}}")
    value = out.strip() if out else ""
    return value if _OBJECT.match(value) else None


def changes(checkout: str, base: str | None, commit: str) -> dict:
    """기준 이후 커밋과 변경 파일. 기준이 없으면 최초 커밋부터 본다."""
    span = f"{base}..{commit}" if base else commit
    commits = _run(checkout, "rev-list", f"--max-count={_LIMIT}", span)
    if base:
        files = _run(checkout, "diff", "--no-ext-diff", "--no-textconv", "--name-only", "-z", base, commit)
    else:
        files = _run(checkout, "ls-tree", "-r", "--name-only", "-z", commit)
    if commits is None or files is None:
        return {"files": [], "commits": [], "ok": False}
    return {"files": sorted(f for f in files.split("\0") if f)[:_LIMIT],
            "commits": [c for c in commits.split() if _OBJECT.match(c)], "ok": True}
