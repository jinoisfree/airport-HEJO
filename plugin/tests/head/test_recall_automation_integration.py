"""합성 신호와 실제 서버 저장소·헤드 조립을 연결한다."""
import base64
import json
import os
from pathlib import Path
import subprocess
import sys

from hejo_app.head.recall import Recall
from hejo_app.head.recall_service import RecallService
from hejo_app.head.scope import Scope
from hejo_app.head.search import Search
from hejo_app.head.types import SessionFlags


def write(path, body):
    path.write_bytes(json.dumps(body).encode())
    path.chmod(0o600)


def test_cron_to_head(tmp_path, mem, clock):
    import time

    service = RecallService(tmp_path / "hejo_app", mem, clock, guard=lambda: True)
    scope = Scope(mem, external=service)
    scope.assign("hera", "")
    recall = Recall(mem, scope, Search(mem, scope), external=service)
    flags = SessionFlags("session", "topic", "hera", None, None)
    staff = SessionFlags("staff", "topic", "atlas", None, None)
    service.handle(dict(op="configure", source="chat", kind="claude_app", device="test",
                        revision=0, consent=True, model=True, backup=False))
    root = service.store.root
    nonce = "f" * 32
    now = int(time.time())
    from datetime import datetime, timezone
    clock.now = lambda: datetime.fromtimestamp(now, timezone.utc)
    write(root / "cron-request.json", dict(nonce=nonce, expires=now + 1000))
    job = Path(__file__).resolve().parents[3] / "scripts/hermes/recall-cron/hejo-recall.py"
    run = subprocess.run([sys.executable, "-I", str(job)], env=dict(os.environ, HERMES_HOME=str(tmp_path)),
                         capture_output=True, check=True)
    assert not run.stdout and not run.stderr
    assert json.loads((root / "cron-tick.json").read_bytes())["nonce"] == nonce
    event = dict(source="chat", device="test", revision=1, nonce=nonce,
                 digest="a" * 64, sent=now - 2, state="ready")
    path = root / "mail-event.json"
    write(path, event)
    query = "클로드 내보내기 상태 알려줘"
    assert service.export_notice(staff, query) == ""
    assert service.export_notice(flags, "사업 계획") == ""
    assert not service.is_private(flags)
    block = recall.plan(flags, query).block
    assert "미확인" in block and "준비" in block
    assert nonce not in block and event["digest"] not in block
    assert service.is_private(flags) and not service.is_private(staff)
    assert "미확인" not in recall.plan(staff, query).block
    assert service.head_search(flags, "사업 방향", 3) == []
    chat = [dict(uuid="demo", chat_messages=[dict(uuid="one", sender="human", text="사업 방향 결정")])]
    request = dict(op="ingest", source="chat", device="test", revision=1, confirmed=True,
                   format="json", data=base64.b64encode(json.dumps(chat).encode()).decode())
    for _ in range(2):
        assert service.handle(request)["sources"][0]["count"] == 1
    assert "반영됐습니다" in service.export_notice(flags, query)
    assert service.export_notice(staff, query) == ""
    row, = service.head_search(flags, "사업 방향", 3)
    assert row["text"] == "사업 방향 결정"
    assert service.head_search(staff, "사업 방향", 3) == []
    service.handle(dict(op="refresh", revision=1, source="chat"))
    assert "반영됐습니다" not in service.export_notice(flags, query)
    path.chmod(0o644)
    assert not service.export_notice(flags, query)
    write(path, dict(event, state="imported"))
    assert not service.export_notice(flags, query)
    write(path, event)
    service.handle(dict(op="disconnect", revision=1, source="chat", confirm=True))
    assert service.head_search(flags, "사업 방향", 3) == []
    assert not service.export_notice(flags, query)
    assert service.store.status()["sources"] == []
