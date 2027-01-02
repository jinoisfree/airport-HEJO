"""상태 기억은 승인 원본만 읽고 화면에서 고친 판을 가로채지 않는다."""

import pytest

from hejo_app.head.scope import Scope
from hejo_app.head.status_note import StatusNote
from hejo_app.head.types import KIND_RECORD, STATUS_REMOVED, STATUSES


def _approval(seed, topic, profile):
    message = seed.user(topic, "도구 실행 여부를 확인해 주세요.", [profile])
    delivery = seed.delivery(message, seed.session(topic, profile))
    return seed.pending(topic, profile, delivery_id=delivery,
                        payload={"tool_name": "내부도구", "command": "복사 금지", "description": "내부 설명"})


def test_unchanged_status_after_user_edit_is_not_a_new_turn(mem, seed, clock, store):
    scope = Scope(mem)
    scope.assign("default", "")
    topic = seed.topic(seed.project())
    approval = _approval(seed, topic, "atlas")
    note = StatusNote(mem, scope, clock=clock)
    assert note.refresh(topic)
    first, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    assert all(word not in first.body for word in ("내부도구", "복사 금지", "내부 설명"))
    edited = mem.update(first.id, body="기록을 직접 편집함", user_confirmed=True)

    StatusNote(mem, scope, clock=clock).rebuild()
    assert mem.items(topic_id=topic, kinds=(KIND_RECORD,)) == [edited]

    store.run("UPDATE pending SET state='resolved', resolution=?, resolved_by='user', resolved_at=? WHERE id=?",
              ('{"choice":"deny"}', mem.now(), approval))
    assert note.refresh(topic)
    assert mem.get(first.id) == edited
    assert len(mem.items(topic_id=topic, kinds=(KIND_RECORD,))) == 2
    assert not note.refresh(topic)


def test_scope_change_removes_revoked_status_and_its_history(mem, seed, clock):
    scope = Scope(mem)
    scope.assign("default", "")
    topic = seed.topic(seed.project())
    _approval(seed, topic, "atlas")
    _approval(seed, topic, "mira")
    note = StatusNote(mem, scope, clock=clock)
    mem.status_rebuild = note.rebuild
    assert note.refresh(topic)
    old, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    assert "atlas" in old.body and "mira" in old.body

    scope.set_managed("atlas", False)
    current, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    assert "atlas" not in current.body and "mira" in current.body
    for item in mem.items(topic_id=topic, statuses=STATUSES):
        assert "atlas" not in item.body
        assert all("atlas" not in repr(entry.snapshot) for entry in mem.history(item.id))


def test_deleted_turn_stays_deleted_but_a_new_source_starts_a_new_turn(mem, seed, clock, store):
    scope = Scope(mem)
    scope.assign("default", "")
    topic = seed.topic(seed.project())
    first = _approval(seed, topic, "atlas")
    note = StatusNote(mem, scope, clock=clock)
    assert note.refresh(topic)
    old, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    mem.update(old.id, status=STATUS_REMOVED, user_confirmed=True, reason="user_delete")
    store.run("UPDATE pending SET state='resolved', resolution=?, resolved_by='user', resolved_at=? WHERE id=?",
              ('{"choice":"deny"}', mem.now(), first))
    StatusNote(mem, scope, clock=clock).rebuild()
    assert mem.items(topic_id=topic, kinds=(KIND_RECORD,)) == []

    # 시각이 같아도 다른 승인 원본은 새 차례다.
    second = _approval(seed, topic, "mira")
    assert note.refresh(topic)
    created, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    assert created.id != old.id and "mira" in created.body and "atlas" not in created.body
    store.run("UPDATE pending SET state='resolved', resolution=?, resolved_by='user', resolved_at=? WHERE id=?",
              ('{"choice":"deny"}', mem.now(), second))
    assert note.refresh(topic)
    current, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    assert current.id == created.id and "거절" in current.body


def test_topic_deletion_removes_only_its_status_and_recovery_metadata(mem, seed, clock, store):
    scope = Scope(mem)
    scope.assign("default", "")
    project = seed.project()
    removed, kept = seed.topic(project), seed.topic(project)
    note = StatusNote(mem, scope, clock=clock)
    for topic in (removed, kept):
        _approval(seed, topic, "atlas")
        assert note.refresh(topic)
        (item,) = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
        mem.update(item.id, status=STATUS_REMOVED, user_confirmed=True, reason="user_delete")
        pending = seed.agent(topic, "atlas", "대기 중", state="streaming")
        mem.set_cursor(topic, 2)
        mem.save_summary_gaps(topic, {pending: 2})
    mark = mem.summary_gap_generation()

    with mem.txn():
        store.run("DELETE FROM topics WHERE id=?", (removed,))
        mem.delete_topic_metadata([removed])

    assert {tid for tid in mem.summary_gaps()} == {kept}
    assert mem.summary_gap_generation() == mem.state().late_mark == mark
    assert removed not in store.scalar("SELECT value FROM meta WHERE key='head_late'")
    for prefix in ("head_status.", "head_status_deleted."):
        assert store.scalar("SELECT value FROM meta WHERE key=?", (prefix + removed,)) is None
        assert store.scalar("SELECT value FROM meta WHERE key=?", (prefix + kept,)) is not None


def test_failed_projection_does_not_partially_write_inside_the_source_transaction(mem, seed, clock, store, monkeypatch):
    scope = Scope(mem)
    scope.assign("default", "")
    topic = seed.topic(seed.project())
    approval = _approval(seed, topic, "atlas")
    note = StatusNote(mem, scope, clock=clock)
    assert note.refresh(topic)
    old, = mem.items(topic_id=topic, kinds=(KIND_RECORD,))
    run = store.run

    def fail_receipt(sql, params=()):
        if sql.startswith("INSERT INTO meta") and params[0] == f"head_status.{topic}":
            raise RuntimeError("합성 저장 실패")
        return run(sql, params)

    with monkeypatch.context() as changed:
        changed.setattr(store, "run", fail_receipt)
        with mem.txn():
            store.run("UPDATE pending SET state='resolved', resolution=?, resolved_by='user', resolved_at=? WHERE id=?",
                      ('{"choice":"deny"}', mem.now(), approval))
            with pytest.raises(RuntimeError, match="합성 저장 실패"):
                note.refresh(topic)

    assert store.scalar("SELECT state FROM pending WHERE id=?", (approval,)) == "resolved"
    assert mem.get(old.id) == old
    assert note.refresh(topic)
    assert "거절" in mem.get(old.id).body
