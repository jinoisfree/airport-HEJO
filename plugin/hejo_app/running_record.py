"""실행 기록(`$HERMES_HOME/hejo_app/running.json`): 이 프로세스가 올린 플러그인 코드의 커밋을 적는다.

Hermes가 플러그인 API를 마운트할 때(`dashboard/plugin_api.py`가 읽힐 때) 한 번 쓴다. 게시 스크립트가 읽기만 해서
"설치는 했지만 서비스를 다시 시작하지 않은" 경우를 잡는다. 모양은 정확히 세 키
`{"commit": "<40자리 소문자 16진수>" | null, "pid": <정수>, "started_at": "<UTC ISO 8601>"}`이다.

- `commit`은 플러그인 루트(설치 뒤 `$HERMES_HOME/plugins/hejo_app/`)의 `.installed-commit` 첫 줄이다. 파일이 없거나
  40자리 소문자 16진수가 아니면 `null`(개발용 복사 설치 등).
- 권한 600, 같은 폴더의 임시 파일에 쓴 뒤 `os.replace`로 원자적으로 바꾼다. 대상이 심볼릭 링크여도 링크 자체만 바뀌고
  링크 너머는 덮어쓰지 않는다.
- 어떤 실패도 예외로 새지 않는다. 경로·값 없이 예외 종류 이름만 담은 경고 한 줄을 남긴다(시작을 막지 않는다).
"""

from __future__ import annotations

import json
import logging
import os
import re
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from .clock import format_ts

RECORD_RELATIVE_PATH = Path("hejo_app") / "running.json"
INSTALLED_COMMIT_NAME = ".installed-commit"
DEFAULT_PLUGIN_ROOT = Path(__file__).resolve().parent.parent
_COMMIT_RE = re.compile(r"[0-9a-f]{40}")
_READ_LIMIT = 4096

log = logging.getLogger("hejo_app")


def installed_commit(plugin_root: Path | str) -> str | None:
    """플러그인 루트의 `.installed-commit` 첫 줄. 없거나 읽을 수 없거나 40자리 소문자 16진수가 아니면 `None`."""
    try:
        with open(Path(plugin_root) / INSTALLED_COMMIT_NAME, "rb") as fh:
            data = fh.read(_READ_LIMIT)
        lines = data.decode("utf-8").splitlines()
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    first = lines[0].strip() if lines else ""
    return first if _COMMIT_RE.fullmatch(first) else None


def build_record(plugin_root: Path | str) -> dict:
    return {
        "commit": installed_commit(plugin_root),
        "pid": os.getpid(),
        "started_at": format_ts(datetime.now(timezone.utc)),
    }


def _write_atomic(path: Path, record: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)  # DB(`Store`)와 같은 방식으로 폴더를 만든다
    fd, tmp_name = tempfile.mkstemp(prefix=".running.", suffix=".tmp", dir=str(path.parent))  # mkstemp는 0600으로 만든다
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            os.fchmod(fh.fileno(), 0o600)
            json.dump(record, fh, ensure_ascii=False)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def write_running_record(home: Path | str | None = None, plugin_root: Path | str | None = None) -> Path | None:
    """실행 기록을 쓰고 그 경로를 돌려준다. 실패하면 경고 한 줄만 남기고 `None`(예외는 새지 않는다).

    `home`이 없으면 프로세스 시작 프로필의 홈(`adapter.process_hermes_home()`), `plugin_root`가 없으면 이 패키지의 부모 폴더.
    """
    try:
        if home is None:
            from .adapter import process_hermes_home

            home = process_hermes_home()
        root = DEFAULT_PLUGIN_ROOT if plugin_root is None else Path(plugin_root)
        path = Path(home) / RECORD_RELATIVE_PATH
        _write_atomic(path, build_record(root))
        return path
    except Exception as exc:  # noqa: BLE001 - 시작을 막지 않는다
        log.warning("실행 기록을 쓰지 못했습니다: %s", type(exc).__name__)
        return None
