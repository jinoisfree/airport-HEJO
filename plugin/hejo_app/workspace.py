"""프로젝트 작업 폴더(SPEC 11절): 기본 폴더 만들기, 사용자 지정 폴더 검증, 폴더 이름 자동완성.

- "홈"은 플러그인 프로세스의 `~`(`HOME`)다. 호출할 때마다 읽는다(시험은 임시 HOME으로 바꾼다).
- 폴더는 모두 실제 경로(realpath)로 비교한다(심볼릭 링크로 홈 밖을 가리키는 것을 막고, 같은 폴더의 다른 표기를 같은 것으로 본다).
- 폴더 안의 내용은 읽지 않는다(이름만 나열한다).
"""

from __future__ import annotations

import os
import re
from pathlib import Path
from typing import Any

from . import errors
from .constants import FS_COMPLETE_MAX_ITEMS, HEAD_PROJECT_KIND, WORKSPACE_ROOT_META_KEY
from .store import Store

DEFAULT_ROOT_NAME = "HEJO"
_UNSAFE = re.compile(r"[/\\:\x00-\x1f\x7f]")


def home_dir() -> str:
    """홈 폴더의 실제 경로."""
    return os.path.realpath(os.path.expanduser("~"))


def safe_name(name: str) -> str:
    """프로젝트 이름 → 폴더 이름: `/`·`:`·제어 문자는 `-`, 앞뒤 공백·점을 없애고, 비면 `project`."""
    cleaned = _UNSAFE.sub("-", name).strip().strip(".").strip()
    return cleaned or "project"


def _within_home(real: str, home: str) -> bool:
    return real.startswith(home.rstrip(os.sep) + os.sep)  # 홈 폴더 자체는 작업 폴더로 쓰지 않는다


def _expand(raw: str) -> str | None:
    """`~`를 펼친 절대 경로. 절대 경로가 아니면 `None`."""
    expanded = os.path.expanduser(raw.strip())
    return expanded if os.path.isabs(expanded) else None


def used_by(store: Store, real: str, exclude_project: str | None = None) -> str | None:
    """그 실제 경로를 작업 폴더로 쓰는 (다른) 프로젝트의 id."""
    for row in store.all("SELECT id, workspace_path FROM projects WHERE workspace_path IS NOT NULL AND workspace_path <> ''"):
        if row["id"] != exclude_project and os.path.realpath(row["workspace_path"]) == real:
            return row["id"]
    return None


def validate(store: Store, raw: Any, *, exclude_project: str | None = None) -> str:
    """사용자가 준 작업 폴더를 검사해 실제 경로를 돌려준다.

    400 `invalid_workspace`(`details.reason`: `outside_home`·`not_found`·`not_a_directory`), 다른 프로젝트가 쓰면 409 `workspace_in_use`.
    """
    if not isinstance(raw, str) or not raw.strip():
        raise errors.invalid_request("workspace_path는 비어 있지 않은 문자열이어야 합니다.", "workspace_path")
    expanded = _expand(raw)
    if expanded is None:
        raise errors.invalid_workspace("workspace_path", "not_found")  # 상대 경로는 어디인지 알 수 없다
    real = os.path.realpath(expanded)
    if not _within_home(real, home_dir()):
        raise errors.invalid_workspace("workspace_path", "outside_home")
    if not os.path.exists(real):
        raise errors.invalid_workspace("workspace_path", "not_found")
    if not os.path.isdir(real):
        raise errors.invalid_workspace("workspace_path", "not_a_directory")
    other = used_by(store, real, exclude_project)
    if other is not None:
        raise errors.workspace_in_use("workspace_path", other)
    return real


def default_root() -> str:
    """기본 프로젝트 폴더 위치 `~/HEJO`(펼친 절대 경로)."""
    return str(Path(home_dir()) / DEFAULT_ROOT_NAME)


def get_root(store: Store) -> str:
    """새 프로젝트 기본 폴더의 부모(설정 창에서 바꾼 값, 플러그인 DB `meta`). 없거나 지금 홈 밖이면 `~/HEJO`."""
    saved = store.scalar("SELECT value FROM meta WHERE key = ?", (WORKSPACE_ROOT_META_KEY,))
    if isinstance(saved, str) and saved and _within_home(os.path.realpath(saved), home_dir()):
        return saved
    return default_root()


def set_root(store: Store, raw: Any) -> str:
    """`PUT /settings`: 홈 폴더 아래의 폴더를 새 프로젝트 기본 폴더로 저장한다. 없으면 만든다(홈 밖이면 아무것도 만들지 않는다).
    400 `invalid_workspace`(`details.field`=`workspace_root`, `reason`: `outside_home`·`not_found`·`not_a_directory`)."""
    if not isinstance(raw, str) or not raw.strip():
        raise errors.invalid_request("workspace_root는 비어 있지 않은 문자열이어야 합니다.", "workspace_root")
    expanded = _expand(raw)
    if expanded is None:
        raise errors.invalid_workspace("workspace_root", "not_found")  # 상대 경로는 어디인지 알 수 없다
    real = os.path.realpath(expanded)
    if not _within_home(real, home_dir()):
        raise errors.invalid_workspace("workspace_root", "outside_home")
    if os.path.exists(real) and not os.path.isdir(real):
        raise errors.invalid_workspace("workspace_root", "not_a_directory")
    try:
        os.makedirs(real, exist_ok=True)
    except OSError:
        raise errors.invalid_workspace("workspace_root", "not_found") from None  # 만들 수 없는 위치
    store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
              (WORKSPACE_ROOT_META_KEY, real))
    return real


def create_default(store: Store, name: str) -> str:
    """`<기본 폴더>/<안전한 이름>` 폴더를 만든다(기본 폴더는 `~/HEJO`, 설정 창에서 바꿀 수 있다). 디스크에 있거나 다른 프로젝트가 쓰면
    ` 2`, ` 3`을 붙인다. 실제 경로를 돌려준다."""
    root = Path(get_root(store))
    root.mkdir(parents=True, exist_ok=True)
    base = safe_name(name)
    n = 1
    while True:
        candidate = root / (base if n == 1 else f"{base} {n}")
        real = os.path.realpath(candidate)
        if not os.path.lexists(candidate) and used_by(store, real) is None:
            candidate.mkdir()
            return os.path.realpath(candidate)
        n += 1


def ensure_all(store: Store) -> int:
    """작업 폴더가 없는 프로젝트마다 기본 폴더를 만든다(스키마 이행 직후·플러그인 시작 때). 채운 프로젝트 수.
    작업 폴더가 없는 것이 정상인 관제실(`kind = 'head'`, 계약 6절 **관제실**)은 뺀다."""
    rows = store.all("SELECT id, name FROM projects WHERE (workspace_path IS NULL OR workspace_path = '') AND kind <> ? ORDER BY seq",
                     (HEAD_PROJECT_KIND,))
    for row in rows:
        path = create_default(store, row["name"])
        store.run("UPDATE projects SET workspace_path = ? WHERE id = ?", (path, row["id"]))
    return len(rows)


def complete(raw: Any) -> dict[str, Any]:
    """`GET /fs/complete`: 접두의 부모 폴더 안에서 이름이 접두의 마지막 부분으로 시작하는 **폴더만**(이름순 최대 20개).
    숨김 폴더는 접두가 `.`로 시작할 때만. 홈 밖이면 400 `invalid_workspace`, 부모 폴더가 없으면 빈 목록."""
    if not isinstance(raw, str) or not raw.strip():
        raise errors.invalid_request("path 쿼리가 필요합니다.", "path")
    text = raw.strip()
    if text == "~":
        text = "~/"
    expanded = _expand(text)
    if expanded is None:
        raise errors.invalid_workspace("path", "outside_home")
    parent, prefix = os.path.split(expanded) if not expanded.endswith(os.sep) else (expanded, "")
    parent = parent or os.sep
    home = home_dir()
    real_parent = os.path.realpath(parent)
    if real_parent != home and not _within_home(real_parent, home):
        raise errors.invalid_workspace("path", "outside_home")
    names: list[str] = []
    if os.path.isdir(real_parent):
        try:
            with os.scandir(real_parent) as entries:
                for entry in entries:
                    if not entry.name.startswith(prefix):
                        continue
                    if entry.name.startswith(".") and not prefix.startswith("."):
                        continue
                    try:
                        if entry.is_dir():
                            names.append(entry.name)
                    except OSError:
                        continue
        except OSError:
            names = []
    names.sort()
    shown = names[:FS_COMPLETE_MAX_ITEMS]
    abs_parent = parent.rstrip(os.sep) or os.sep
    return {
        "path": raw,
        "items": [{"name": n, "path": os.path.join(abs_parent, n)} for n in shown],
        "truncated": len(names) > FS_COMPLETE_MAX_ITEMS,
    }
