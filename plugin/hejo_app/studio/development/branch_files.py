"""HEJO public 대상에 등록된 작업 사본에서만 갈래 변경과 코드를 읽는다."""

from __future__ import annotations

import difflib
import os
import subprocess
import sys
import threading
from pathlib import Path
from typing import NamedTuple

from ...errors import ApiError
from . import git, material
from .material import Denied, veil


class Snapshot(NamedTuple):
    basis: str
    text: str


def _query(root, *args):
    raw = git._exec(root, *args)
    if raw is None:
        raise Denied("unavailable")
    try:
        return raw.decode()
    except UnicodeError:
        raise Denied("unavailable") from None


def bind(public: str, selector: str, base: str | None = None) -> dict:
    """입력 경로에서 git을 먼저 실행하지 않는다. 신뢰하는 public의 등록 목록에서 정확히 찾는다."""
    rows = _query(public, "worktree", "list", "--porcelain", "-z")
    for row in rows.split("\0\0"):
        info = dict(part.split(" ", 1) for part in row.split("\0") if " " in part)
        root = info.get("worktree")
        branch = info.get("branch", "").removeprefix("refs/heads/")
        if not root or not branch or "HEAD" not in info or selector not in (root, branch):
            continue
        if root != os.path.realpath(root) or os.path.islink(os.path.join(root, ".git")):
            break
        common = ("rev-parse", "--path-format=absolute", "--git-common-dir")
        if (_query(public, *common) != _query(root, *common)
                or _query(root, "rev-parse", "--show-toplevel") != root + "\n"
                or _query(root, "symbolic-ref", "HEAD") != info["branch"] + "\n"):
            break
        start = info["HEAD"] if base is None else base
        if not git._full(start) or not git._full(info["HEAD"]):
            break
        if git._exec(public, "merge-base", "--is-ancestor", start, info["HEAD"]) is None:
            break
        return dict(root=root, branch=branch, base=start)
    raise Denied("invalid")


def _compare(before: str, after: str, fmt: str) -> str:
    # 가린 전문끼리 비교해야 여러 줄 비밀이나 변경 경계의 비밀도 남지 않는다.
    left, right = (veil(data, fmt=fmt)[0] for data in (before, after))
    diff = difflib.unified_diff(left.splitlines(), right.splitlines(), lineterm="")
    newline = "줄바꿈 변경\n" if left.splitlines() == right.splitlines() and left != right else ""
    return newline + "\n".join(diff) + "\n현재 코드\n" + right


def _compare_large(before, after, fmt):
    """큰 정규식 한 번이 서버의 다른 스레드를 막지 않게 별도 인터프리터에서 실행한다.

    파일 경로·세션·환경 설정을 넘기지 않는다. 고정된 모듈만 불러오며 코드는 표준 입력의 자료다.
    """
    package = Path(__file__).resolve().parents[3]
    program = ("import sys; sys.path.insert(0, sys.argv[1]); "
               "from hejo_app.studio.development.branch_files import _compare; "
               "sys.stdout.buffer.write(_compare(*sys.stdin.buffer.read().decode().split(chr(0), 1), sys.argv[2]).encode())")
    try:
        result = subprocess.run([sys.executable, "-I", "-B", "-c", program, str(package), fmt], cwd="/",
                                env={"PATH": "/usr/bin:/bin"}, input=(before + "\0" + after).encode(),
                                capture_output=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        raise Denied("unavailable") from None
    if result.returncode:
        raise Denied("unavailable")
    return result.stdout.decode()


def _allowed(name):
    return (not any(part.startswith(".") for part in name.split("/"))
            and (material._is_code(name) or name in material._FIXED
                 or material._PAST.fullmatch(name) or material._PLAN.fullmatch(name)))


def _names(root, tree):
    # Git에는 이름만 묻는다. 작업 파일을 Git에 비교시키면 clean 필터가 실행되고 인덱스가 갱신될 수 있다.
    names = _query(root, "ls-files", "--cached", "--others", "--exclude-standard", "-z")
    return sorted((set(names.split("\0")) | tree.keys()) - {""})


def _number(ref, name):
    return "f" + material._digest(ref["root"], ref["base"], name)[:24]


def _scan(root, tree, names):
    """파일을 경계 안에서 직접 읽어 기준 blob과 비교한다. 한 번에 한 파일만 메모리에 둔다."""
    for name in names:
        old = tree.get(name)
        if not _allowed(name) or old and (old.mode not in material._FILE_MODES or old.size > material._FILE_BYTES):
            if not old or not material.unchanged_unreadable(root, name, old):
                yield name, "blocked", None, None
            continue
        modes = []
        data = material.working_text_file(root, name, modes=modes)
        if data is None:
            yield name, "blocked", None, None
            continue
        mode = modes[0]
        obj = material._blob_id(data, old.obj if old else "")
        if old and (mode, obj) == (old.mode, old.obj):
            continue
        yield name, mode, obj, data


def _text_pair(root, old, data):
    if data is None:
        return None
    before = git.blob(root, old.obj) if old else b""
    if before is None or b"\0" in before or b"\0" in data:
        return None
    try:
        return before.decode(), data.decode()
    except UnicodeError:
        return None


def read(public: str, ref: dict, *, listing=False, document=None) -> Snapshot:
    root, base = ref["root"], ref["base"]
    if bind(public, root, base) != ref:
        raise Denied("invalid")
    head = git.head(root)
    tree = git.tree(public, base)
    if not head or tree is None:
        raise Denied("unavailable")

    def selected():
        names = _names(root, tree)
        if document is None:
            return names
        return [n for n in names if _number(ref, n) == document]

    rows, stamps = [], []
    for name, mode, obj, data in _scan(root, tree, selected()):
        stamps.append((name, mode, obj))
        old = tree.get(name)
        pair = _text_pair(root, old, data)
        title = veil(name)[0]
        if listing:
            status = "읽지 못함" if pair is None else mode
            rows.append(f"{_number(ref, name)} | {title} | {status}")
        elif pair is None:
            rows.append(f"{title} 읽지 못함")
        else:
            compare = _compare_large if len(data) + (old.size if old else 0) > 256 * 1024 else _compare
            text = compare(*pair, material.data_type(name))
            rows.append(f"변경 {title} ({old.mode if old else 'new'} → {mode})\n{text}")
    if document is not None and not rows:
        raise Denied("not_found")
    # 첫 파일을 읽고 마지막 파일을 비교하는 사이의 변경도 확인한다.
    if stamps != [(n, m, o) for n, m, o, _ in _scan(root, tree, selected())]:
        raise Denied("restart")
    if (document is None and head != git.head(root)) or bind(public, root, base) != ref:
        raise Denied("restart")
    basis = document if document is not None else head
    stamp = material._digest(*stamps)
    return Snapshot(f"{base}..{basis}/{stamp}", "\n".join(rows))


WAIT = 1.5
_slots = threading.BoundedSemaphore(4)


def report(port, session: str, root: str) -> str:
    """팀장 요청에서만 조회한다. 느린 연결이 쌓여도 대기 중인 호출 수에 상한을 둔다."""
    missing = "Paseo 보고를 읽지 못함"
    if not _slots.acquire(blocking=False):
        return missing
    result = []

    def fetch():
        try:
            result.append(port("branch_report", session, root))
        except ApiError:
            pass
        finally:
            _slots.release()

    worker = threading.Thread(target=fetch, daemon=True)
    try:
        worker.start()
    except RuntimeError:
        _slots.release()
        return missing
    worker.join(WAIT)
    if not result or not result[0]:
        return missing
    row = result[0]
    return veil(row["status"] + "\n" + (row["report"] or missing))[0]


def page(basis: str, text: str, cursor: str | None = None) -> dict:
    """가린 전문과 원본 판이 그대로일 때만 다음 조각을 준다."""
    stamp = material._digest(basis, text)
    at = 0
    if cursor is not None:
        match = material._FROM.fullmatch(cursor) if isinstance(cursor, str) else None
        if not match or match[2] != stamp[:10] or int(match[1]) >= len(text):
            raise Denied("restart")
        at = int(match[1])
    end = min(at + material.CHUNK, len(text))
    result = dict(basis=basis, version=stamp, start=at, size=len(text), text=text[at:end])
    if end < len(text):
        result["next"] = f"{end}.{stamp[:10]}"
    return result
