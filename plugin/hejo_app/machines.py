"""작업을 맡길 컴퓨터(계약 6절): `hermes machines list`·`test`의 출력에서 SSH 컴퓨터의 이름·허용·연결 여부만 읽는다.

등록부는 Hermes 소유다. 파일을 직접 열지 않고 결과를 보관하지 않는다. 명령의 출력·예외 본문·컴퓨터 이름은 로그에 남기지 않는다.
"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import threading
import time
from concurrent.futures import Future
from pathlib import Path
from typing import Any

COMMAND_BUDGET_SECONDS = 11.5  # 계약의 전체 12초에서 프로세스 정리 시간을 뺀 값

_lock = threading.Lock()
_running: dict[str, Future] = {}  # 홈 → 진행 중인 실행


def _monotonic() -> float:
    return time.monotonic()


def _run_cli(args: list[str], hermes_home: Path, timeout: float) -> str:
    """Hermes 명령의 stdout을 종료 코드와 상관없이 돌려준다. 시간을 넘기면 자식(`ssh`)까지 끝내고 `TimeoutExpired`를 낸다."""
    from hermes_cli.chat_launch import hermes_command  # type: ignore[import-not-found]

    env = dict(os.environ)
    env["HERMES_HOME"] = str(hermes_home)
    process = subprocess.Popen(hermes_command(args), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               env=env, start_new_session=True, text=True, encoding="utf-8", errors="replace")
    try:
        return process.communicate(timeout=timeout)[0]
    except BaseException as exc:
        _kill_group(process)
        if isinstance(exc, subprocess.TimeoutExpired):
            raise subprocess.TimeoutExpired(args, timeout) from None  # 읽다 만 출력을 예외에 담지 않는다
        raise


def _kill_group(process: subprocess.Popen) -> None:
    try:
        os.killpg(process.pid, signal.SIGKILL)  # 새 세션이라 그룹 번호가 명령의 프로세스 ID와 같다
    except (ProcessLookupError, PermissionError):  # 이미 끝났다(macOS는 회수 전 프로세스만 남은 그룹에 PermissionError를 낸다)
        pass
    if process.stdout is not None:
        process.stdout.close()
    process.wait()


def read(hermes_home: Path) -> dict:
    """계약 6절의 응답. 같은 홈에서 겹친 호출은 진행 중인 실행 하나의 결과를 나눠 받는다."""
    key = str(hermes_home)
    with _lock:
        running = _running.get(key)
        if running is None:
            mine = _running[key] = Future()
    if running is not None:
        return running.result()
    result = _unsupported()
    try:
        result = _read(hermes_home)
    finally:
        with _lock:
            del _running[key]
        mine.set_result(result)
    return result


def _unsupported() -> dict:
    return {"supported": False, "items": []}


def _read(hermes_home: Path) -> dict:
    deadline = _monotonic() + COMMAND_BUDGET_SECONDS
    listed = _rows("list", "machines", hermes_home, deadline)
    if listed is None:
        return _unsupported()
    ssh = [row for row in listed if row.get("kind") == "ssh"]
    checked = _rows("test", "results", hermes_home, deadline) if ssh else None
    # 이름은 겹칠 수 있어 id로만 맞춘다
    reachable = {row["id"]: row["ok"] for row in checked or []
                 if isinstance(row.get("id"), str) and isinstance(row.get("ok"), bool)}
    return {"supported": True, "items": [
        {"name": _text(row.get("label")), "allowed": row.get("agent_exec") is True,
         "reachable": reachable.get(row["id"]) if isinstance(row.get("id"), str) else None}
        for row in ssh
    ]}


def _rows(command: str, field: str, hermes_home: Path, deadline: float) -> list[dict[str, Any]] | None:
    """`hermes machines <command> --json` 출력의 `field` 배열. 실행하지 못했거나 모양이 다르면 `None`."""
    remaining = deadline - _monotonic()
    if remaining <= 0:
        return None
    try:
        data = json.loads(_run_cli(["machines", command, "--json"], hermes_home, remaining))
    except Exception:  # noqa: BLE001 - 선택 기능이라 어떤 실패든 '확인 못 함'이다. 본문에 주소가 섞일 수 있어 기록하지 않는다
        return None
    rows = data.get(field) if isinstance(data, dict) else None
    return [row for row in rows if isinstance(row, dict)] if isinstance(rows, list) else None


def _text(value: Any) -> str:
    """응답으로 보낼 수 있는 문자열(문자열이 아니면 빈 글, 짝 없는 서로게이트는 `?`)."""
    return value.encode("utf-8", "replace").decode("utf-8") if isinstance(value, str) else ""
