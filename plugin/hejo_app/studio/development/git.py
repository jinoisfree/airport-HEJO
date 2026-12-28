"""작업 사본의 커밋과 변경 목록, 커밋 트리의 파일을 읽기만 한다. 네트워크·쓰기 없음."""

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


def _exec(checkout: str, *args: str) -> bytes | None:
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
    return done.stdout if done.returncode == 0 else None


def _run(checkout: str, *args: str) -> str | None:
    out = _exec(checkout, *args)
    return out.decode("utf-8", "replace") if out is not None else None


def head(checkout: str, branch: str | None = None) -> str | None:
    """브랜치가 가리키는 커밋. 브랜치를 주지 않으면 작업 사본의 HEAD다. 없거나 읽을 수 없으면 None."""
    ref = "HEAD" if branch is None else f"refs/heads/{branch}"
    out = _run(checkout, "rev-parse", "--verify", "--quiet", ref + "^{commit}")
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


def entries(checkout: str, commit: str, paths: list[str]) -> dict[str, tuple[str, str, str]] | None:
    """커밋 트리에서 정확히 그 경로들의 항목 {경로: (모드, 종류, 개체)}. 없는 경로는 빠진다. 읽지 못하면 None.

    경로는 글자 그대로 맞춘다(--literal-pathspecs). -t로 상위 폴더 항목도 받는다.
    """
    if not _OBJECT.match(commit or ""):
        return None
    if not paths:
        return {}
    out = _exec(checkout, "--literal-pathspecs", "ls-tree", "-r", "-t", "-z", "--full-tree", commit, "--", *paths)
    if out is None:
        return None
    wanted, found = set(paths), {}
    for record in out.split(b"\0"):
        meta, tab, name = record.partition(b"\t")
        fields = meta.split(b" ")
        if not tab or len(fields) != 3:
            continue
        path = name.decode("utf-8", "replace")
        if path in wanted:
            found[path] = (fields[0].decode(), fields[1].decode(), fields[2].decode())
    return found


def blob(checkout: str, obj: str) -> bytes | None:
    """개체 하나의 원래 바이트(변환·필터 없음). 읽지 못하면 None."""
    if not _OBJECT.match(obj or ""):
        return None
    return _exec(checkout, "cat-file", "blob", obj)
