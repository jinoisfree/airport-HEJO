"""업데이트 전 검사기의 세션 연속성 확인(REQ-HV15-02 AC-05, 후보 Hermes의 파이썬으로 돈다).

- `legacy-create <작업 폴더>`: 옛 HEJO 경로가 쓰던 처리기(`tui_gateway.server.dispatch`)를 그대로 쓰는 단독 stdio 게이트웨이
  (`python -m tui_gateway.entry`)로 세션을 만들고(`session.create {profile, idempotency_key, cwd}`) 턴 하나를 돌린다. 공유 게이트웨이가 뜨기
  전에 돈다(호스트에서 옛 경로로 만든 세션을 업그레이드 뒤 만나는 상황). 저장 id만 출력한다.
- `resume <플러그인 폴더> <저장 id>`: 새 경로(`hejo_app.adapter.GatewayRunner`, `hermes gateway attach --json`)로 같은 세션을
  `session.resume`해 턴 하나를 더 돌리고, 공개 저장 인터페이스로 그 세션 계보에 두 턴이 다 있는지 본다.
출력에는 글·경로·티켓을 쓰지 않는다(개수·상태만).
"""

from __future__ import annotations

import asyncio
import json
import os
import subprocess
import sys
import time
from pathlib import Path

LEGACY_TEXT = "옛 경로 턴"
NEW_TEXT = "새 경로 턴"


def legacy_create(workspace: str) -> int:
    proc = subprocess.Popen([sys.executable, "-m", "tui_gateway.entry"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True, env=dict(os.environ))
    assert proc.stdin and proc.stdout
    ids = iter(range(1, 1000))

    def send(method: str, params: dict) -> int:
        rid = next(ids)
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}) + "\n")
        proc.stdin.flush()
        return rid

    def until(pred, timeout: float = 120.0) -> dict:
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            line = proc.stdout.readline()
            if not line:
                raise SystemExit("legacy gateway closed")
            try:
                frame = json.loads(line)
            except ValueError:
                continue
            if pred(frame):
                return frame
        raise SystemExit("legacy gateway timeout")

    try:
        rid = send("session.create", {"idempotency_key": "hejo-legacy-1", "cwd": workspace})
        created = until(lambda f: f.get("id") == rid)
        if "error" in created:
            print(f"legacy create error code={created['error'].get('code')}")
            return 1
        runtime_id, stored = created["result"]["session_id"], created["result"]["stored_session_id"]
        rid = send("prompt.submit", {"session_id": runtime_id, "text": LEGACY_TEXT})
        until(lambda f: (f.get("params") or {}).get("type") == "message.complete")
        print(json.dumps({"stored_session_id": stored}))
        return 0
    finally:
        proc.terminate()
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()


async def _resume(plugin_dir: str, stored: str) -> int:
    sys.path.insert(0, plugin_dir)
    from hejo_app.adapter import GatewayRunner
    from hejo_app.runner import SessionRef, TurnRequest

    runner = GatewayRunner()
    try:
        events = [e async for e in runner.run_turn(TurnRequest(SessionRef("default", stored), "dlv_continuity_1", NEW_TEXT))]
    finally:
        runner.pool.close()
    completed = [e for e in events if e["type"] == "completed"]
    status = completed[-1]["status"] if completed else None
    from persistence.conversation.messages import TranscriptRead, TranscriptView
    from persistence_assembly import open_persistence_reader, profile_scope

    home = Path(os.environ["HERMES_HOME"])
    with open_persistence_reader(profile_scope(home=home).profile_dir) as store:
        user_texts = []
        for segment in store.lineage.chain(stored) or (stored,):
            for row in store.messages.read_transcript(segment, TranscriptRead(view=TranscriptView.DISPLAY)):
                wire = row.as_wire_row()
                if wire.get("role") == "user" and isinstance(wire.get("content"), str):
                    user_texts.append(wire["content"])
    has_old = any(LEGACY_TEXT in t for t in user_texts)
    has_new = any(NEW_TEXT in t for t in user_texts)
    print(json.dumps({"status": status, "old_turn_in_session": has_old, "new_turn_in_session": has_new}))
    return 0 if status == "complete" and has_old and has_new else 1


def main() -> int:
    if len(sys.argv) >= 3 and sys.argv[1] == "legacy-create":
        return legacy_create(sys.argv[2])
    if len(sys.argv) >= 4 and sys.argv[1] == "resume":
        return asyncio.run(_resume(sys.argv[2], sys.argv[3]))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
