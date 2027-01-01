"""작업 사본의 커밋과 변경 목록, 커밋 트리의 파일을 읽기만 한다. 네트워크·쓰기 없음."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from typing import NamedTuple

_TIMEOUT = 15.0
_OBJECT = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
_CONFIG = ("-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "diff.external=",
           "-c", "core.pager=cat", "-c", "core.hooksPath=/dev/null")
_LIMIT = 500


def _call(checkout: str, *args: str, data: bytes | None = None, timeout: float = _TIMEOUT,
          more: dict[str, str] | None = None) -> tuple[int, bytes] | None:
    """git 한 번의 (종료 코드, 표준 출력). 실행하지 못했거나 시간이 넘으면 None."""
    git = shutil.which("git", path="/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin")
    if not git or not isinstance(checkout, str) or not os.path.isabs(checkout) or not os.path.isdir(checkout):
        return None
    env = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
           "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1",
           "HOME": checkout, **(more or {})}
    given = {"stdin": subprocess.DEVNULL} if data is None else {"input": data}
    try:
        done = subprocess.run([git, *_CONFIG, "-C", checkout, *args], env=env, capture_output=True,
                              timeout=timeout, check=False, **given)
    except (OSError, subprocess.SubprocessError):
        return None
    return done.returncode, done.stdout


def _exec(checkout: str, *args: str) -> bytes | None:
    done = _call(checkout, *args)
    return done[1] if done is not None and done[0] == 0 else None


def _run(checkout: str, *args: str) -> str | None:
    out = _exec(checkout, *args)
    return out.decode("utf-8", "replace") if out is not None else None


def dirty(checkout: str) -> bool | None:
    status = _exec(checkout, "status", "--porcelain=v1", "-z", "--untracked-files=normal")
    return None if status is None else bool(status)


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


# ---- 팀장의 전문 읽기(material.py) ----
# 커밋된 것은 git 개체에서만 읽는다. 작업 사본의 파일은 열지 않는다. 속성(.gitattributes)도 읽을 커밋의 것을 쓴다.

_READ_TIMEOUT = 10.0


class Entry(NamedTuple):
    """커밋 트리의 파일 하나. size는 바이트이고 하위 저장소는 0이다."""
    mode: str
    kind: str
    obj: str
    size: int


class Change(NamedTuple):
    """두 커밋 사이에 바뀐 파일 하나. status는 A·M·D·R·T이고 old는 이름이 바뀌었을 때만 path와 다르다.
    objs는 (기준, 커밋)의 파일 개체이고 그쪽에 파일이 없으면 None이다."""
    status: str
    old: str
    path: str
    modes: tuple[str, str]
    text: str
    objs: tuple[str | None, str | None]


def _read(checkout: str, *args: str, data: bytes | None = None, commit: str | None = None) -> tuple[int, bytes] | None:
    more = {"GIT_ATTR_SOURCE": commit} if commit else {}
    return _call(checkout, *args, data=data, timeout=_READ_TIMEOUT, more=more)


def _full(value) -> bool:
    return isinstance(value, str) and _OBJECT.fullmatch(value) is not None and not value.endswith("\n")


def commits(checkout: str, hashes) -> set[str] | None:
    """hashes 가운데 이 저장소에 실제로 있는 커밋. 읽지 못하면 None."""
    asked = sorted({h for h in hashes if _full(h)})
    if not asked:
        return set()
    done = _read(checkout, "cat-file", "--batch-check=%(objectname) %(objecttype)",
                 data="".join(h + "\n" for h in asked).encode())
    if done is None or done[0] != 0:
        return None
    return {h for h, _, kind in (row.partition(" ") for row in done[1].decode("utf-8", "replace").splitlines())
            if kind == "commit"}


def tree(checkout: str, commit: str) -> dict[str, Entry] | None:
    """커밋의 모든 파일 {경로: Entry}. 링크는 mode 120000, 하위 저장소는 160000이다. 읽지 못하면 None."""
    done = _read(checkout, "ls-tree", "-r", "-l", "-z", "--full-tree", commit) if _full(commit) else None
    if done is None or done[0] != 0:
        return None
    found = {}
    for record in done[1].split(b"\0"):
        meta, tab, name = record.partition(b"\t")
        fields = meta.split()
        if tab and len(fields) == 4:
            mode, kind, obj, size = (f.decode() for f in fields)
            found[name.decode("utf-8", "replace")] = Entry(mode, kind, obj, int(size) if size.isdigit() else 0)
    return found


def blobs(checkout: str, objs) -> dict[str, bytes] | None:
    """파일 개체 여러 개의 원래 바이트 {개체: 내용}. 하나라도 읽지 못하면 None."""
    asked = sorted(set(objs))
    if not asked:
        return {}
    if not all(_full(o) for o in asked):
        return None
    done = _read(checkout, "cat-file", "--batch", data="".join(o + "\n" for o in asked).encode())
    if done is None or done[0] != 0:
        return None
    out, at, found = done[1], 0, {}
    for obj in asked:
        end = out.find(b"\n", at)
        fields = out[at:end].split() if end >= 0 else []
        if len(fields) != 3 or fields[1] != b"blob":
            return None
        size = int(fields[2])
        found[obj] = out[end + 1:end + 1 + size]
        at = end + 1 + size + 1
    return found


def grep(checkout: str, commit: str, word: str, specs) -> list[tuple[str, int, str]] | None:
    """커밋에서 word가 글자 그대로 든 줄 [(경로, 줄 번호, 줄)]. 없으면 빈 목록이고, 찾지 못했으면(실패) None이다."""
    if not _full(commit) or not word or "\n" in word or "\0" in word:
        return None
    done = _read(checkout, "grep", "-n", "-I", "-F", "-z", "--full-name", "--no-color", "--no-column", "--no-heading",
                 "--no-break", "--no-textconv", "-e", word, commit, "--", *specs, commit=commit)
    if done is None or done[0] not in (0, 1):                        # 종료 1은 "없음"이고 그 밖은 실패다
        return None
    out, at, found, head_ = done[1], 0, [], f"{commit}:".encode()
    while at < len(out):
        name_end = out.find(b"\0", at)
        line_end = out.find(b"\0", name_end + 1)
        end = out.find(b"\n", line_end + 1)
        name, number = out[at:name_end], out[name_end + 1:line_end]
        if min(name_end, line_end) < 0 or not name.startswith(head_) or not number.isdigit():
            return None
        end = len(out) if end < 0 else end
        found.append((name[len(head_):].decode("utf-8", "replace"), int(number),
                      out[line_end + 1:end].decode("utf-8", "replace")))
        at = end + 1
    return found


def diff(checkout: str, base: str, commit: str) -> list[Change] | None:
    """기준에서 커밋까지 바뀐 파일마다의 diff 글(`git diff -M`과 같은 글). 읽지 못하면 None."""
    if not (_full(base) and _full(commit)):
        return None
    common = ("-c", "core.quotePath=false", "diff", "-M", "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative",
              "--src-prefix=a/", "--dst-prefix=b/", "--submodule=short", "--ignore-submodules=none")
    raw = _read(checkout, *common, "--raw", "--no-abbrev", "-z", base, commit, "--", commit=commit)
    patch = _read(checkout, *common, "--patch", base, commit, "--", commit=commit)
    if raw is None or patch is None or raw[0] != 0 or patch[0] != 0:
        return None
    fields, rows = [f.decode("utf-8", "replace") for f in raw[1].split(b"\0")], []
    at = 0
    while at < len(fields) and fields[at].startswith(":"):
        old_mode, new_mode, *objs, status = fields[at][1:].split(" ")
        two = status[0] in "RC"
        old, new = fields[at + 1], fields[at + 2 if two else at + 1]
        rows.append((status[0], old, new, (old_mode, new_mode), tuple(o if o.strip("0") else None for o in objs)))
        at += 3 if two else 2
    # 덩이 안의 줄은 늘 빈칸·+·-·\로 시작하므로 줄 머리의 "diff --git "은 파일의 시작뿐이다.
    starts = [m.start() for m in re.finditer(rb"^diff --git ", patch[1], re.M)]
    parts = [patch[1][a:b].decode("utf-8", "replace") for a, b in zip(starts, [*starts[1:], len(patch[1])])]
    found, at = [], 0
    for status, old, new, modes, objs in rows:
        count = 2 if status == "T" else 1                            # 종류가 바뀐 파일은 지움과 만듦 두 덩이로 나온다
        found.append(Change(status, old, new, modes, "".join(parts[at:at + count]), objs))
        at += count
    return found if at == len(parts) else None
