"""임시 SQLite에 합성 대화를 넣고 복구본의 실제 게시와 복원을 검사한다."""

import os
import sqlite3
from contextlib import closing
from datetime import date
from unittest.mock import patch

import pytest

from hejo_app import errors
from hejo_app.head import recall_backup
from hejo_app.head.memory_store import RecallStore
from hejo_app.head.recall_backup import RecallBackup


NOW = "2026-01-01T00:00:00Z"
ROW = dict(id="a", conversation="chat", branch="main", role="user", at=NOW, modified=NOW, text="합성 대화")


@pytest.fixture
def vault(tmp_path):
    root = tmp_path / "vault"
    store = RecallStore(root, lambda: True)
    backup = RecallBackup(root, store, lambda: True)
    assert backup.names() == [] and not root.exists()
    store.configure(0, "app", "claude_app", "local", False, True)
    store.ingest(1, "app", "local", [ROW], NOW)
    yield store, backup, root / "backups"
    store.close()


def test_recovery_preserves_forget_and_approval(vault):
    store, backup, folder = vault
    store.configure(1, "other", "paseo", "local", False, False)
    store.ingest(2, "other", "local", [dict(ROW, text="excluded")], NOW)
    name = backup.create(2, manual=True)
    assert b"excluded" not in (folder / name).read_bytes()
    store.forget(2, store.export("app")[0]["id"])
    with pytest.raises(errors.ApiError) as error:
        backup.restore(2, name)
    assert error.value.status == 409
    backup.restore(3, name)
    assert store.export("app") == [] and store.status()["revision"] == 4
    with pytest.raises(ValueError):
        backup.create(4)


def test_retention_only_after_verified_publish(vault):
    store, backup, folder = vault
    with patch.object(recall_backup, "date", wraps=date) as clock:
        clock.today.return_value = date(2026, 1, 1)
        manual = backup.create(1, manual=True)
        first = backup.create(1)
        clock.today.return_value = date(2026, 1, 2)
        assert backup.create(1) == first
        store.ingest(1, "app", "local", [dict(ROW, id="b")], NOW)
        second = backup.create(1)
        clock.today.return_value = date(2026, 1, 8)
        store.ingest(1, "app", "local", [dict(ROW, id="c")], NOW)
        with patch.object(os, "replace", side_effect=OSError), pytest.raises(OSError):
            backup.create(1)
        assert set(os.listdir(folder)) == {manual, first, second, "current.json"}
        latest = backup.create(1)
        assert set(backup.names()) == {manual, second, latest}
        assert (folder / latest).read_bytes() == store.snapshot(1)


def test_unchanged_snapshot_ages_out_only_after_replacement(vault):
    store, backup, folder = vault
    with patch.object(recall_backup, "date", wraps=date) as clock:
        clock.today.return_value = date(2026, 1, 1)
        first = backup.create(1)
        clock.today.return_value = date(2026, 1, 2)
        store.ingest(1, "app", "local", [dict(ROW, id="b")], NOW)
        second = backup.create(1)
        clock.today.return_value = date(2026, 1, 8)
        assert backup.create(1) == second
        assert not (folder / first).exists()
        clock.today.return_value = date(2026, 1, 9)
        with patch.object(os, "replace", side_effect=OSError), pytest.raises(OSError):
            backup.create(1)
        assert backup.names() == [second]
        current = backup.create(1)
        assert current != second and backup.names() == [current]
        assert (folder / current).read_bytes() == store.snapshot(1)


def test_the_other_data_in_the_folder_is_never_touched(vault):
    """HEJO 자료(`data`)와 외부 대화(`auto`·`manual`)는 서로의 목록, 복원, 7일 정리, 업로드 지시에 들어가지 않는다."""
    store, backup, folder = vault

    class Data:
        root = store.root
        snapshot = staticmethod(lambda revision: os.urandom(40))
        verify_snapshot = staticmethod(lambda payload: True)

    data = RecallBackup(store.root, Data, lambda: True, kinds=("data",), manifest="data.json")
    with patch.object(recall_backup, "date", wraps=date) as clock:
        clock.today.return_value = date(2026, 1, 1)
        manual, first = backup.create(1, manual=True), backup.create(1)
        ours = data.create(0)
        assert ours == "data-2026-01-01.bin"
        assert backup.names() == [manual, first] and data.names() == [ours]
        with pytest.raises(ValueError):
            backup.restore(1, ours)
        clock.today.return_value = date(2026, 1, 9)
        latest = data.create(0)
        assert set(os.listdir(folder)) == {manual, first, latest, "current.json", "data.json"}
        clock.today.return_value = date(2026, 1, 20)
        renewed = backup.create(1)
        assert set(os.listdir(folder)) == {manual, renewed, latest, "current.json", "data.json"}
    backup.invalidate()
    assert set(os.listdir(folder)) == {manual, renewed, latest, "data.json"}


def test_reject_corruption_foreign_key_and_links(vault, tmp_path):
    store, backup, folder = vault
    name = backup.create(1)
    path = folder / name
    saved = path.read_bytes()
    foreign = RecallStore(tmp_path / "other", lambda: True)
    foreign.configure(0, "app", "claude_app", "local", False, True)
    path.write_bytes(foreign.snapshot(1))
    foreign.close()
    with pytest.raises(ValueError):
        backup.restore(1, name)
    path.write_bytes(saved[:-1])
    with pytest.raises(ValueError):
        backup.restore(1, name)
    path.unlink()
    path.symlink_to(store.root / "recall.db")
    assert backup.names() == []
    for bad in [name, "../recall.db"]:
        with pytest.raises(ValueError):
            backup.restore(1, bad)
    with pytest.raises(OSError):
        backup.create(1)
    assert store.snapshot(1) == saved


def test_volume_loss_and_directory_link(vault, tmp_path):
    store, _, folder = vault
    with pytest.raises(OSError):
        RecallBackup(store.root, store, lambda: False).create(1)
    assert not folder.exists()
    folder.symlink_to(tmp_path)
    before = set(tmp_path.iterdir())
    with pytest.raises(OSError):
        RecallBackup(store.root, store, lambda: True).create(1)
    assert set(tmp_path.iterdir()) == before


def test_missing_deletion_history_prevents_restore(vault):
    store, backup, _ = vault
    name = backup.create(1)
    store.forget(1, store.export("app")[0]["id"])
    with closing(sqlite3.connect(store.root / "recall.db")) as db:
        db.execute("DROP TABLE forgotten")
    with pytest.raises(errors.ApiError) as error:
        backup.restore(2, name)
    assert error.value.status == 503
    assert store.export("app") == [] and store.status()["revision"] == 2
