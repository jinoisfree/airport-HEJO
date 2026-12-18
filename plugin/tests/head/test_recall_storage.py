"""승인한 임시 저장소에서 실제 SQLite 트랜잭션을 검사한다."""

import pytest

from hejo_app import errors
from hejo_app.head.memory_store import RecallStore


NOW = "2026-05-01T00:00:00Z"
LATER = "2026-05-01T00:00:00.100000Z"
ROW = dict(id="opaque-original", conversation="dialog", branch="a", role="user",
           at=NOW, modified=NOW, text="연결 100% 비밀번호=sample")


@pytest.fixture
def recall(tmp_path):
    store = RecallStore(tmp_path / "vault", lambda: True)
    store.configure(0, "first", "claude_app", "local", True, True, owner="head")
    store.ingest(1, "first", "local", [ROW], NOW)
    yield store
    store.close()


def test_identities_dates_and_mask(recall):
    recall.configure(1, "second", "claude_code", "local", False, False)
    recall.ingest(2, "second", "local", [ROW], NOW)
    recall.ingest(2, "first", "local", [ROW, dict(ROW, branch="b", at=LATER),
                                       dict(ROW, branch="c", at="")], NOW)
    items = recall.search("100%")
    assert len({i["id"] for i in items}) == 4
    assert len({i["conversation"] for i in items}) == 2
    assert len({i["branch"] for i in items}) == 4
    assert "sample" not in str(items) and ROW["id"] not in str(items)
    assert recall.search("100_") == []
    assert recall.read(items[0]["id"]) == items[0]
    assert recall.export("first", offset=2, limit=1) == [items[0]]
    source = recall.status()["sources"][0]
    assert (source["count"], source["first"], source["last"]) == (3, NOW, LATER)


def test_conflict_rolls_back_whole_batch(recall):
    recall.refresh(1)
    recall.refresh(1, "first")
    before = recall.status()
    assert before["sources"][0]["state"] == "pending"
    with pytest.raises(ValueError):
        recall.ingest(1, "first", "local", [dict(ROW, id="new"), dict(ROW, text="conflict")], LATER)
    assert recall.status() == before
    with pytest.raises(ValueError):
        recall.ingest(1, "first", "wrong", [ROW], LATER)
    recall.ingest(1, "first", "local", [dict(ROW, text="updated", modified=LATER)], LATER)
    assert recall.export("first")[0]["text"] == "updated"
    with pytest.raises(errors.ApiError) as exc:
        recall.disconnect(0, "first")
    assert exc.value.status == 409


def test_grants_deletion_and_recovery(recall):
    recall.mark_private("session")
    assert recall.authorized("head") == ["first"] and recall.authorized("other") == []
    snapshot = recall.snapshot(1)
    with pytest.raises(ValueError):
        recall.restore(1, snapshot[:-1])
    recall.forget(1, recall.search("연결")[0]["id"])
    recall.restore(2, snapshot)
    assert recall.search("연결") == []
    recall.disconnect(3, "first")
    reopened = RecallStore(recall.root, lambda: True)
    assert reopened.is_private("session")
    reopened.configure(4, "first", "claude_app", "local", False, True)
    reopened.ingest(5, "first", "local", [ROW], NOW)
    assert reopened.export("first") == [] and reopened.authorized("head") == []
    reopened.close()


def test_backup_excludes_unapproved_and_revoked_sources(recall):
    recall.configure(1, "second", "paseo", "local", False, False)
    recall.ingest(2, "second", "local", [dict(ROW, text="excluded")], NOW)
    snapshot = recall.snapshot(2)
    assert b"excluded" not in snapshot
    recall.disconnect(2, "first")
    recall.configure(3, "first", "claude_app", "local", False, True)
    recall.restore(4, snapshot)
    assert recall.export("first") == []


def test_guard_and_symlink_fail_closed(tmp_path):
    location = tmp_path / "vault"
    active = False
    store = RecallStore(location, lambda: active)
    assert store.status()["storage"] == "unavailable"
    with pytest.raises(errors.ApiError):
        store.configure(0, "first", "paseo", "local", False, False)
    assert not location.exists()
    active = True
    assert store.status()["sources"] == [] and not location.exists()
    location.symlink_to(tmp_path)
    before = set(tmp_path.iterdir())
    with pytest.raises(errors.ApiError):
        store.configure(0, "first", "paseo", "local", False, False)
    assert set(tmp_path.iterdir()) == before


def test_volume_loss_before_commit(recall):
    active = True
    store = RecallStore(recall.root, lambda: active)

    def interrupted():
        nonlocal active
        yield dict(ROW, id="another")
        active = False

    with pytest.raises(errors.ApiError):
        store.ingest(1, "first", "local", interrupted(), LATER)
    assert store.status()["storage"] == "unavailable"
    assert recall.status()["sources"][0]["count"] == 1


def test_candidates_are_literal_and_complete(mem, seed):
    topic = seed.topic(seed.project())
    expected = seed.user(topic, "100%", ["mira"])
    seed.agent(topic, "mira", "100%", state="failed")
    seed.user(topic, "1000", ["mira"])
    assert [c.id for c in mem.hejo_candidates("100%")] == [expected]
