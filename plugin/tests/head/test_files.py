"""헤드 저장소 디스크 쪽(`head/files.py`) 단위 시험. DB 대신 메모리 dict로 만든 가짜 `MemoryStoreP`를 쓴다."""

from __future__ import annotations

import os
import stat
from pathlib import Path

import pytest

from hejo_app import constants
from hejo_app.head import files as files_mod
from hejo_app.head.files import HeadFiles
from hejo_app.head.types import HeadFile, Refused


class FakeMem:
    """`MemoryStoreP`의 파일 메서드만 흉내 낸다."""

    def __init__(self) -> None:
        self.rows: dict[str, HeadFile] = {}
        self.order: list[str] = []
        self.n = 0
        self.fail_add = False

    def file_add(self, *, name, mime, size, kind, source, origin_topic_id=None, origin_message_id=None,
                 attachment_id=None) -> HeadFile:
        if self.fail_add:
            raise RuntimeError("boom")
        self.n += 1
        fid = f"hf_{self.n:04d}"
        row = HeadFile(id=fid, name=name, mime=mime, size=size, kind=kind, source=source,
                       origin_topic_id=origin_topic_id, origin_message_id=origin_message_id,
                       attachment_id=attachment_id, created_at=f"2026-12-17T00:00:{self.n:02d}Z")
        self.rows[fid] = row
        self.order.append(fid)
        return row

    def file_get(self, file_id):
        return self.rows.get(file_id)

    def file_by_attachment(self, attachment_id):
        return next((r for r in self.rows.values() if r.attachment_id == attachment_id), None)

    def files(self, limit):
        return [self.rows[i] for i in reversed(self.order) if i in self.rows][:limit]

    def files_of_message(self, message_id):
        return [self.rows[i] for i in self.order if i in self.rows and self.rows[i].origin_message_id == message_id]

    def file_ids(self):
        return set(self.rows)

    def file_delete(self, file_id):
        return self.rows.pop(file_id, None) is not None

    def file_totals(self):
        return len(self.rows), sum(r.size for r in self.rows.values())


@pytest.fixture
def env(tmp_path):
    private = tmp_path / "home" / "hejo_app"
    private.mkdir(parents=True)
    root = private / constants.HEAD_FILES_DIR
    mem = FakeMem()
    return mem, HeadFiles(mem, root, private), root, private


def _write(p: Path, data: bytes) -> Path:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data)
    return p


def _att(p: Path, aid: str, name: str = "a.txt", mime: str = "text/plain", kind: str = "file") -> dict:
    return {"id": aid, "name": name, "mime": mime, "size": p.stat().st_size, "kind": kind, "path": str(p)}


def _disk_files(root: Path) -> list[str]:
    return sorted(os.listdir(root)) if root.exists() else []


# -- 업로드 등록 ---------------------------------------------------------------------------------------------------------
def test_register_upload_and_duplicate_copies_once(env, tmp_path):
    mem, hf, root, _ = env
    a = _write(tmp_path / "up" / "a.txt", b"hello")
    b = _write(tmp_path / "up" / "b.png", b"\x89PNG")
    atts = [_att(a, "att_1"), _att(b, "att_2", name="b.png", mime="image/png", kind="image")]
    added, missed = hf.register_upload("t1", "m1", atts)
    assert missed == []
    assert [f.name for f in added] == ["a.txt", "b.png"]
    assert all(f.source == "upload" and f.origin_topic_id == "t1" and f.origin_message_id == "m1" for f in added)
    assert added[1].kind == "image"
    assert (root / added[0].id).read_bytes() == b"hello"

    again, missed2 = hf.register_upload("t1", "m1", atts)
    assert missed2 == []
    assert [f.id for f in again] == [f.id for f in added]
    assert mem.n == 2  # 행을 더 만들지 않았다
    assert _disk_files(root) == sorted(f.id for f in added)


def test_register_upload_limits_go_to_missed(env, tmp_path, monkeypatch):
    mem, hf, root, _ = env
    monkeypatch.setattr(constants, "HEAD_FILE_MAX_BYTES", 10)
    monkeypatch.setattr(constants, "HEAD_FILES_MAX_COUNT", 2)
    monkeypatch.setattr(constants, "HEAD_FILES_MAX_TOTAL_BYTES", 12)
    big = _write(tmp_path / "up" / "big.bin", b"x" * 11)
    ok1 = _write(tmp_path / "up" / "ok1.txt", b"12345")
    ok2 = _write(tmp_path / "up" / "ok2.txt", b"1234567")  # 5+7 = 12, 한도 안
    over_total = _write(tmp_path / "up" / "ok3.txt", b"1")   # 개수·전체 한도 초과
    atts = [_att(big, "a_big", "big.bin"), _att(ok1, "a1", "ok1.txt"), _att(ok2, "a2", "ok2.txt"),
            _att(over_total, "a3", "ok3.txt"),
            {"id": "a4", "name": "gone.txt", "mime": "text/plain", "size": 3, "kind": "file",
             "path": str(tmp_path / "up" / "gone.txt")}]
    added, missed = hf.register_upload("t1", "m1", atts)
    assert [f.name for f in added] == ["ok1.txt", "ok2.txt"]
    assert missed == ["big.bin", "ok3.txt", "gone.txt"]
    assert _disk_files(root) == sorted(f.id for f in added)


def test_register_upload_never_raises(env, tmp_path):
    mem, hf, root, _ = env
    a = _write(tmp_path / "up" / "a.txt", b"hello")
    mem.fail_add = True
    added, missed = hf.register_upload("t1", "m1", [_att(a, "att_1")])
    assert added == [] and missed == ["a.txt"]
    assert _disk_files(root) == [] and mem.rows == {}


# -- save --------------------------------------------------------------------------------------------------------------
def test_save_ok_and_permissions(env, tmp_path):
    mem, hf, root, _ = env
    src = _write(tmp_path / "work" / "report.pdf", b"%PDF-1")
    f = hf.save(str(src), None)
    assert f.name == "report.pdf" and f.source == "head" and f.size == 6
    assert f.mime == "application/pdf" and f.kind == "file"
    assert stat.S_IMODE(os.stat(root).st_mode) == 0o700
    assert stat.S_IMODE(os.stat(root / f.id).st_mode) == 0o600
    img = hf.save(str(_write(tmp_path / "work" / "x.png", b"png")), "dir/../그림.png")
    assert img.name == "그림.png" and img.kind == "image"
    odd = hf.save(str(_write(tmp_path / "work" / "noext", b"z")), None)
    assert odd.mime == "application/octet-stream"
    long = hf.save(str(src), "a" * 400)
    assert len(long.name) == 255


def _assert_nothing_left(mem: FakeMem, root: Path) -> None:
    assert _disk_files(root) == []
    assert mem.rows == {}


def test_save_refusals_leave_nothing(env, tmp_path, monkeypatch):
    mem, hf, root, private = env
    monkeypatch.setattr(constants, "HEAD_FILE_MAX_BYTES", 10)
    work = tmp_path / "work"
    empty = _write(work / "empty.txt", b"")
    big = _write(work / "big.bin", b"x" * 11)
    folder = work / "folder"
    folder.mkdir()
    link_dir = work / "link_dir"
    link_dir.symlink_to(folder)
    dangling = work / "dangling"
    dangling.symlink_to(work / "nowhere")
    cases = {
        "rel/path.txt": files_mod.R_NOT_ABSOLUTE,
        "": files_mod.R_NOT_ABSOLUTE,
        str(work / "missing.txt"): files_mod.R_MISSING,
        str(dangling): files_mod.R_MISSING,
        str(folder): files_mod.R_NOT_FILE,
        str(link_dir): files_mod.R_NOT_FILE,
        str(empty): files_mod.R_EMPTY,
        str(big): files_mod.R_TOO_LARGE,
    }
    for path, reason in cases.items():
        with pytest.raises(Refused) as ei:
            hf.save(path, None)
        assert str(ei.value) == reason, path
        assert str(tmp_path) not in str(ei.value) and "/" not in str(ei.value)
        _assert_nothing_left(mem, root)


def test_save_refuses_when_store_full(env, tmp_path, monkeypatch):
    mem, hf, root, _ = env
    monkeypatch.setattr(constants, "HEAD_FILES_MAX_COUNT", 1)
    src = _write(tmp_path / "work" / "a.txt", b"abc")
    kept = hf.save(str(src), None)
    with pytest.raises(Refused) as ei:
        hf.save(str(src), None)
    assert str(ei.value) == files_mod.R_FULL_COUNT
    assert _disk_files(root) == [kept.id] and set(mem.rows) == {kept.id}

    hf.delete(kept.id)
    monkeypatch.setattr(constants, "HEAD_FILES_MAX_COUNT", 10)
    monkeypatch.setattr(constants, "HEAD_FILES_MAX_TOTAL_BYTES", 5)
    first = hf.save(str(src), None)
    with pytest.raises(Refused) as ei:
        hf.save(str(src), None)
    assert str(ei.value) == files_mod.R_FULL_BYTES
    assert _disk_files(root) == [first.id] and set(mem.rows) == {first.id}


def test_save_refuses_private_root_and_symlink_into_it(env, tmp_path):
    mem, hf, root, private = env
    secret = _write(private / "hejo.db", b"secret-db")
    inside_store = hf.save(str(_write(tmp_path / "w" / "a.txt", b"a")), None)
    link = tmp_path / "w" / "innocent.txt"
    link.symlink_to(secret)
    for p in (secret, link, root / inside_store.id, private):
        with pytest.raises(Refused) as ei:
            hf.save(str(p), None)
        assert str(ei.value) == files_mod.R_PRIVATE
        assert str(private) not in str(ei.value)
    assert _disk_files(root) == [inside_store.id] and set(mem.rows) == {inside_store.id}


def test_save_cleans_up_when_row_add_fails(env, tmp_path):
    mem, hf, root, _ = env
    mem.fail_add = True
    with pytest.raises(Refused) as ei:
        hf.save(str(_write(tmp_path / "w" / "a.txt", b"abc")), None)
    assert str(ei.value) == files_mod.R_WRITE
    _assert_nothing_left(mem, root)


def test_save_cleans_up_row_when_move_fails(env, tmp_path, monkeypatch):
    mem, hf, root, _ = env

    def bad_replace(a, b):
        raise OSError("nope")

    monkeypatch.setattr(files_mod.os, "replace", bad_replace)
    with pytest.raises(Refused):
        hf.save(str(_write(tmp_path / "w" / "a.txt", b"abc")), None)
    _assert_nothing_left(mem, root)


# -- list / get / path / delete ------------------------------------------------------------------------------------------
def test_list_skips_rows_without_disk_file(env, tmp_path):
    mem, hf, root, _ = env
    src = _write(tmp_path / "w" / "a.txt", b"abc")
    a = hf.save(str(src), None)
    b = hf.save(str(src), "b.txt")
    os.unlink(root / a.id)
    assert [f.id for f in hf.list()] == [b.id]
    with pytest.raises(Refused):
        hf.get(a.id)
    with pytest.raises(Refused):
        hf.path(a.id)
    assert hf.get(b.id) == b
    assert hf.path(b.id) == root / b.id
    for bad in ("nope", "../x", ".tmp-x", ""):
        with pytest.raises(Refused):
            hf.get(bad)


def test_delete_removes_row_and_disk(env, tmp_path):
    mem, hf, root, _ = env
    f = hf.save(str(_write(tmp_path / "w" / "a.txt", b"abc")), None)
    assert hf.delete(f.id) is True
    assert hf.list() == [] and _disk_files(root) == [] and mem.rows == {}
    assert hf.delete(f.id) is False


# -- note --------------------------------------------------------------------------------------------------------------
def test_read_returns_name_and_content_within_the_limit(env, tmp_path, monkeypatch):
    _, hf, root, _ = env
    row = hf.save(str(_write(tmp_path / "made" / "a.pdf", b"%PDF-1")), "보고서.pdf")
    assert hf.read(row.id) == ("보고서.pdf", b"%PDF-1")
    monkeypatch.setattr(constants, "ARTIFACT_FILE_MAX_BYTES", 5)
    with pytest.raises(Refused):
        hf.read(row.id)
    monkeypatch.undo()
    for missing in ("hf_none", "../a.pdf", ""):
        with pytest.raises(Refused):
            hf.read(missing)
    (root / row.id).unlink()
    (root / row.id).symlink_to(tmp_path / "made" / "a.pdf")
    with pytest.raises(Refused):
        hf.read(row.id)


def test_note_text(env, tmp_path):
    mem, hf, root, _ = env
    a = _write(tmp_path / "up" / "a.txt", b"hello")
    added, _ = hf.register_upload("t1", "m1", [_att(a, "att_1")])
    text = hf.note("m1", ("big.bin", "c.txt"))
    lines = text.split("\n")
    assert lines[0].startswith(constants.HEAD_FILES_MARKER)
    assert "file_ids" in lines[0]
    assert lines[1] == f"- {added[0].id} · a.txt · 5B"
    assert lines[2] == "저장소가 가득 차 이번 첨부는 들어가지 못했습니다: big.bin, c.txt (file_delete로 비우세요)"
    assert str(root) not in text and str(tmp_path) not in text
    assert hf.note("m_other") == ""
    only_missed = hf.note("m_other", ("x.txt",))
    assert only_missed.startswith(constants.HEAD_FILES_MARKER) and "x.txt" in only_missed


# -- sweep -------------------------------------------------------------------------------------------------------------
def test_sweep_removes_only_orphans(env, tmp_path):
    mem, hf, root, _ = env
    assert hf.sweep() == 0  # root가 아직 없다
    f = hf.save(str(_write(tmp_path / "w" / "a.txt", b"abc")), None)
    _write(root / ".tmp-deadbeef", b"half")
    _write(root / "hf_orphan", b"orphan")
    assert hf.sweep() == 2
    assert _disk_files(root) == [f.id]
    assert hf.sweep() == 0
