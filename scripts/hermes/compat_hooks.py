"""check-compat.sh 전용. 임시 직원의 execute_code 훅을 CLI에서 하나씩 승인한다."""

from __future__ import annotations

import argparse
import json
import os
import pty
import select
import subprocess
import sys
import time
from pathlib import Path

import yaml


EVENTS = ("pre_tool_call", "post_tool_call")
SCRIPT = """import json, sys
from pathlib import Path

payload = json.load(sys.stdin)
event = payload["hook_event_name"]
with Path(__file__).with_suffix(".log").open("a", encoding="utf-8") as log:
    if payload["tool_name"] == "execute_code" and event in ("pre_tool_call", "post_tool_call"):
        print(event, file=log)
    else:
        print("unexpected", file=log)
"""


def _hooks(workspace: Path) -> dict:
    command = f'{sys.executable} -I {workspace / "compat_hook.py"}'
    return {event: [{"matcher": "^execute_code$", "command": command}] for event in EVENTS}


def _config(home: Path) -> dict:
    path = home / "config.yaml"
    if path.is_symlink() or os.environ.get("HERMES_ACCEPT_HOOKS"):
        raise RuntimeError("시험 설정 격리 실패")
    cfg = yaml.safe_load(path.read_text(encoding="utf-8"))
    if cfg.get("hooks_auto_accept"):
        raise RuntimeError("자동 승인 설정 감지")
    return cfg


def _approved(home: Path) -> set:
    path = home / "shell-hooks-allowlist.json"
    if path.is_symlink():
        raise RuntimeError("허용 목록 격리 실패")
    if not path.exists():
        return set()
    entries = json.loads(path.read_text(encoding="utf-8"))["approvals"]
    return {(entry["event"], entry["command"]) for entry in entries}


def prepare(home: Path, workspace: Path) -> None:
    cfg = _config(home)
    if cfg.get("hooks") or _approved(home):
        raise RuntimeError("기존 훅 또는 승인 발견")
    with (workspace / "compat_hook.py").open("x", encoding="utf-8") as script:
        script.write(SCRIPT)
    cfg["hooks"] = _hooks(workspace)
    (home / "config.yaml").write_text(yaml.safe_dump(cfg, sort_keys=False), encoding="utf-8")


def verify(workspace: Path, *, approved: bool = True) -> None:
    log = workspace / "compat_hook.log"
    if log.is_symlink():
        raise RuntimeError("훅 표식 격리 실패")
    if approved:
        if log.read_text(encoding="utf-8").splitlines() != list(EVENTS):
            raise RuntimeError("도구 전후 표식 누락 또는 순서·횟수 오류")
    elif log.exists():
        raise RuntimeError("미승인 훅 실행 감지")


def _consent(process, terminal: int, home: Path, workspace: Path) -> None:
    # 다른 질문에는 입력하지 않는다. 후보 CLI가 쓴 허용 목록은 읽기만 한다.
    hooks = _hooks(workspace)
    expected = {(event, hooks[event][0]["command"]) for event in EVENTS}
    seen = set()
    prompt = b"Allow this hook to run? [y/N]: "
    buffer = b""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if seen == expected and _approved(home) == expected:
            return
        if not select.select([process.stdout], [], [], 0.1)[0]:
            continue
        chunk = os.read(process.stdout.fileno(), 8192)
        if not chunk:
            break
        buffer = (buffer + chunk)[-8192:]
        if not buffer.endswith(prompt):
            continue
        script = workspace / "compat_hook.py"
        if (script.is_symlink() or script.read_text(encoding="utf-8") != SCRIPT
                or _config(home).get("hooks") != hooks or _approved(home) != seen):
            raise RuntimeError("시험 훅 또는 승인 상태 변경 감지")
        for event, command in expected - seen:
            question = (f"    Event:   {event}\n    Command: {command}\n\n"
                        "  Commands run with your full user credentials.  Only approve\n"
                        "  commands you trust.\n")
            if buffer.endswith(question.encode() + prompt):
                os.write(terminal, b"y\n")
                seen.add((event, command))
                buffer = b""
                break
        else:
            raise RuntimeError("지정한 훅과 다른 승인 질문")
    raise RuntimeError("대화형 훅 개별 승인 차단")


def approve(home: Path, workspace: Path, hermes_bin: Path) -> None:
    verify(workspace, approved=False)
    if _approved(home) or _config(home).get("hooks") != _hooks(workspace):
        raise RuntimeError("미승인 시험 훅 구성 불일치")
    # CLI의 첫 사용 확인까지만 진행한다. 채팅이나 게이트웨이 기동은 요청하지 않는다.
    master, slave = pty.openpty()
    try:
        with subprocess.Popen([hermes_bin, "chat"], stdin=slave, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, cwd=workspace) as process:
            try:
                _consent(process, master, home, workspace)
            finally:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
    finally:
        os.close(master)
        os.close(slave)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("step", choices=("prepare", "verify-unapproved", "approve", "verify"))
    parser.add_argument("home", type=Path)
    parser.add_argument("workspace", type=Path)
    parser.add_argument("--hermes-bin", type=Path, default=Path(sys.executable).with_name("hermes"))
    args = parser.parse_args()
    root = Path(os.environ["HOME"]).resolve()
    home, workspace = args.home.resolve(), args.workspace.resolve()
    if (root.name != "h" or not root.parent.match("hcc.*")
            or root.parent.parent != Path("/tmp").resolve()
            or home.parent != root / ".hermes/profiles"
            or home != Path(os.environ["HERMES_HOME"]).resolve()
            or not workspace.is_relative_to(root / "work")
            or not args.hermes_bin.resolve().is_relative_to(root.parent)):
        raise RuntimeError("임시 직원·작업 폴더·실행 파일 격리 실패")
    if args.step == "prepare":
        prepare(home, workspace)
    elif args.step == "approve":
        approve(home, workspace, args.hermes_bin)
    else:
        verify(workspace, approved=args.step == "verify")


if __name__ == "__main__":
    main()
