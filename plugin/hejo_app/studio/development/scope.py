"""개발 작업의 파일 범위: 제안 검사, 제안 지문, 세대, 화면용 모양.

저장 모양은 {"proposal", "approved", "seen", "seq"}다. proposal은 아직 확정하지 않은 마지막 제안(없으면 None),
approved는 확정된 범위와 그 세대(없으면 None)다. 새 제안이 와도 확정 범위는 새 제안을 확정할 때까지 그대로
유효하다. 저장소는 읽지 않는다. 대상 사본의 트리는 호출자가 함수로 넘긴다.
"""

from __future__ import annotations

import hashlib
import json
import secrets
import unicodedata
from typing import Callable

FILE_LIMIT = 64
DEPTH_LIMIT = 8
PATH_BYTES = 240
REASON_LIMIT = 1000
PROBLEMS = ("outside_paths", "too_many_files", "invalid_path")
# 트리 항목 중 내용을 쓰고 읽을 수 있는 일반 파일. 링크(120000)·하위 모듈(160000)·폴더는 거절한다.
FILE_MODES = ("100644", "100755")


SEEN_LIMIT = 200


def empty() -> dict:
    # seen은 이미 받은 제안 호출 ID(최근 SEEN_LIMIT개). 같은 호출을 두 번 받지 않는다.
    return {"proposal": None, "approved": None, "seen": [], "seq": -1}


def seen(stored: dict, tool_use_id: str) -> bool:
    return tool_use_id in stored["seen"]


def generation() -> str:
    return "gen_" + secrets.token_hex(16)


def digest(files: list[str], reason: str | None) -> str:
    """제안 지문. 파일은 정렬해 넣으므로 순서만 다른 같은 제안은 같은 지문이다."""
    value = {"files": sorted(files), "reason": reason}
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
                          .encode()).hexdigest()


def _printable(text: str) -> str:
    return "".join(c for c in text if c == "\n" or (ord(c) >= 0x20 and ord(c) != 0x7F))


def reason(value) -> str | None:
    if not isinstance(value, str):
        return None
    text = _printable(value).strip()[:REASON_LIMIT]
    return text or None


def valid_path(path) -> bool:
    """저장소 기준 상대 경로: "/" 구분, 빈·숨김·"."·".." 조각 없음, 역슬래시·NUL·제어 문자 없음, 깊이·길이 상한."""
    if not isinstance(path, str) or not path or "\\" in path:
        return False
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return False
    try:
        size = len(path.encode("utf-8"))
    except UnicodeEncodeError:
        return False
    parts = path.split("/")
    if size > PATH_BYTES or len(parts) > DEPTH_LIMIT:
        return False
    return all(part and not part.startswith(".") for part in parts)


def inside(path: str, paths) -> bool:
    """대상 정책의 허용 경로 안인지. 허용 경로가 비어 있으면 사본 전체가 허용이다."""
    roots = [p.rstrip("/") for p in paths or ()]
    if not roots:
        return True
    return any(root and (path == root or path.startswith(root + "/")) for root in roots)


def prefixes(path: str) -> list[str]:
    parts = path.split("/")
    return ["/".join(parts[:i]) for i in range(1, len(parts))]


def _shown(raw) -> list[str]:
    """확정할 수 없는 제안도 이유와 함께 보이도록 문자열만 잘라서 남긴다."""
    if not isinstance(raw, list):
        return []
    return [_printable(item)[:PATH_BYTES] for item in raw if isinstance(item, str)][:FILE_LIMIT]


def check(raw, paths, tree: Callable[[list[str]], dict | None]) -> tuple[list[str], str | None]:
    """제안 파일을 검사해 (정렬한 파일, 문제 코드 또는 None)을 돌려준다.

    tree(경로 목록)은 대상 브랜치 끝 커밋에서 그 경로들의 {경로: (모드, 종류)}를 준다(없는 경로는 빠진다).
    트리를 읽지 못하면 tree가 예외를 낸다. 검사를 끝내지 못한 제안은 저장하지 않게 호출자가 처리한다.
    """
    if not isinstance(raw, list) or not raw:
        return _shown(raw), "invalid_path"
    if len(raw) > FILE_LIMIT:
        return _shown(raw), "too_many_files"
    if not all(valid_path(item) for item in raw):
        return _shown(raw), "invalid_path"
    files = sorted(raw)
    folded = [unicodedata.normalize("NFC", item).casefold() for item in files]
    seen = set(folded)
    # 대소문자만 다른 중복, 한 파일이 다른 파일의 상위 폴더가 되는 제안은 같은 자리를 두 번 가리킨다.
    if len(seen) != len(folded) or any(p in seen for item in folded for p in prefixes(item)):
        return files, "invalid_path"
    if not all(inside(item, paths) for item in files):
        return files, "outside_paths"
    entries = tree(sorted({*files, *(p for item in files for p in prefixes(item))}))
    for item in files:
        if any(p in entries and entries[p][1] != "tree" for p in prefixes(item)):
            return files, "invalid_path"
        if item in entries and (entries[item][1] != "blob" or entries[item][0] not in FILE_MODES):
            return files, "invalid_path"
    return files, None


def receive(stored: dict, files: list[str], why: str | None, problem: str | None, tool_use_id: str,
            seq: int) -> dict:
    """새 제안을 받는다. 확정 범위와 파일이 같은 문제없는 제안이면 다시 묻지 않는다."""
    scope = dict(stored, seen=[*stored["seen"], tool_use_id][-SEEN_LIMIT:], seq=seq)
    approved = scope["approved"]
    if approved is not None and problem is None and sorted(approved["files"]) == files:
        scope["proposal"] = None
    else:
        scope["proposal"] = dict(files=files, reason=why, sha256=digest(files, why), problem=problem,
                                 tool_use_id=tool_use_id)
    return scope


def approve(stored: dict) -> dict:
    """현재 제안을 확정한다. 확정할 때마다 새 세대이며 이전 세대는 더는 맞지 않는다."""
    proposal = stored["proposal"]
    approved = dict(files=list(proposal["files"]), reason=proposal["reason"], sha256=proposal["sha256"],
                    generation=generation())
    return dict(stored, proposal=None, approved=approved)


def rotate(stored: dict) -> dict:
    """같은 확정 범위로 새 세대를 만든다(반영 뒤·재개 때 앱이 새 격리 환경을 시작하게 한다)."""
    if stored["approved"] is None:
        return stored
    return dict(stored, approved=dict(stored["approved"], generation=generation()))


def current(stored: dict, value) -> dict | None:
    """요청 세대가 지금 세대면 확정 범위를 돌려준다."""
    approved = stored["approved"]
    if approved is None or not isinstance(value, str) or approved["generation"] != value:
        return None
    return approved


def view(stored: dict | None) -> dict:
    """응답의 scope 객체. 제안이 있으면 proposed이고 generation은 아직 유효한 확정 범위의 세대다."""
    scope = stored or empty()
    proposal, approved = scope["proposal"], scope["approved"]
    if proposal is not None:
        return dict(state="proposed", files=list(proposal["files"]), reason=proposal["reason"],
                    generation=approved["generation"] if approved else None,
                    proposal_sha256=proposal["sha256"], problem=proposal["problem"])
    if approved is not None:
        return dict(state="approved", files=list(approved["files"]), reason=approved["reason"],
                    generation=approved["generation"], proposal_sha256=approved["sha256"], problem=None)
    return dict(state="none", files=[], reason=None, generation=None, proposal_sha256=None, problem=None)
