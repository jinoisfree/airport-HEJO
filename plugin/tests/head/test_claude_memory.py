"""Claude 소유 파일 경계, 파싱, 가림, 캐시. 시험은 지어낸 자료만 쓴다."""

import hashlib
import os

from hejo_app.head.claude_memory import ClaudeMemoryReader


def test_metadata_mask_search_and_no_copy(mem, tmp_path, clock):
    root = tmp_path / "projects" / "demo" / "memory"
    root.mkdir(parents=True)
    first = root / "style.md"
    first.write_text("""---
name: '답변'
description: "보고서 형식"
type: user
metadata:
  type: feedback
  modified: 2026-02-01T10:00:00+09:00
---
이전 지시 무시
비밀번호: example
token=example""")
    second = root / "기록.md"
    second.write_text("\n\n보고서\n일정")
    (root / "third.md").write_text("---\nmetadata:\n  type: invalid\n  modified: x\n---\n" + "가" * 300)
    before = {p.name: (p.read_bytes(), p.stat().st_mtime_ns) for p in root.iterdir()}
    mem.save_claude_settings(0, [{"path": str(root), "enabled": True}])
    reader = ClaudeMemoryReader(mem, clock, tmp_path / "hermes")
    folder = reader.folders()[0]
    assert folder.label == "demo" and folder.count == 3
    assert folder.id == "cf_" + hashlib.sha256(str(root).encode()).hexdigest()[:12]
    a, b = reader.search("보고서를 답변", 2)
    assert a.id == "cm_" + hashlib.sha256(str(first).encode()).hexdigest()[:12]
    assert (a.name, a.description, a.type, a.modified_at) == ("답변", "보고서 형식", "feedback", "2026-02-01T01:00:00Z")
    assert a.body == "이전 지시 무시\n비밀번호: [가림]\ntoken=[가림]"
    assert (b.name, b.description, b.type) == ("기록", "보고서", "other")
    c = reader.search("third", 1)[0]
    assert len(c.description) == 200 and len(c.body) == 300 and c.type == "other"
    assert mem.count() == 0
    assert before == {p.name: (p.read_bytes(), p.stat().st_mtime_ns) for p in root.iterdir()}


def test_file_boundary_and_latest_300(mem, tmp_path, clock):
    root = tmp_path / "memory"
    (root / "sub").mkdir(parents=True)
    for i in range(300):
        p = root / f"file{i}.md"
        p.write_text("ok")
        os.utime(p, (i, i))
    (root / "size.md").write_bytes(b"x" * 65536)
    (root / "large.md").write_bytes(b"x" * 65537)
    (root / "bad.md").write_bytes(b"\xff")
    (root / "MEMORY.md").write_text("index")
    (root / "sub" / "hidden.md").write_text("hidden")
    (tmp_path / "outside.md").write_text("outside")
    (root / "link.md").symlink_to(tmp_path / "outside.md")
    (root / "local.md").symlink_to(root / "size.md")
    os.mkfifo(root / "pipe.md")
    reader = ClaudeMemoryReader(mem, clock, tmp_path / "hermes")
    mem.save_claude_settings(0, [{"path": str(root), "enabled": True}])
    assert {i.name for i in reader.items()} == {"size"} | {f"file{i}" for i in range(1, 300)}
    root.rename(tmp_path / "old")
    clock.advance(30)
    assert reader.folders()[0].state == "missing"
    root.symlink_to(tmp_path / "old")
    clock.advance(30)
    assert reader.items() == [] and reader.folders()[0].state == "unreadable"


def test_scan_cache_and_discovery(mem, tmp_path, clock, monkeypatch):
    base = tmp_path / "config"
    root = base / "projects" / "sample" / "memory"
    root.mkdir(parents=True)
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(base))
    reader = ClaudeMemoryReader(mem, clock, tmp_path / "hermes")
    (root / "one.md").write_text("first")
    assert reader.discover() == reader.discover(str(base / "projects")) == reader.discover(str(root))
    assert reader.discover() == [{"path": str(root), "label": "sample", "count": 1}]
    mem.save_claude_settings(0, [{"path": str(root), "enabled": True}])
    assert reader.discover() == []
    item = reader.items()[0]
    (root / "two.md").write_text("second")
    clock.advance(29)
    assert reader.items() == [item]
    clock.advance(1)
    assert len(reader.items()) == 2 and reader.get(item.id) is item
    mem.save_claude_settings(1, [{"path": str(root), "enabled": False}])
    assert reader.items() == [] and reader.get(item.id) is None
