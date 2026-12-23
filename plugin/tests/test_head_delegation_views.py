"""헤드 위임의 응답 모양(REQ-HDG-04): `Message.route.authored`, `Message.delegations`, `Pending.origin`.

서비스 없이 임시 `Store`에 행을 직접 넣고 `Views`만 시험한다. 위임 줄의 원본(head 표)은 `head_links` 대역으로 대신한다.
"""

from __future__ import annotations

import json

import pytest

from harness import TestClock
from hejo_app.head.types import DelegationLink
from hejo_app.store import Store
from hejo_app.views import Views

T0 = "2026-01-01T00:00:00Z"


@pytest.fixture
def store(tmp_path):
    s = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    yield s
    s.close()


class Rows:
    """프로젝트·주제·세션·글·전달·대기를 직접 심는다."""

    def __init__(self, store: Store):
        self.store, self._n = store, 0

    def _id(self, prefix: str) -> str:
        self._n += 1
        return f"{prefix}_{self._n:04d}"

    def project(self) -> str:
        pid = self._id("p")
        self.store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES (?, ?, ?, ?)", (pid, pid, T0, T0))
        return pid

    def topic(self, project_id: str, flight_no: int, title: str = "주제") -> str:
        tid = self._id("t")
        self.store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                       (tid, project_id, flight_no, title, T0, T0))
        return tid

    def session(self, topic_id: str, profile: str) -> str:
        sid = self._id("ts")
        self.store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at) VALUES (?, ?, ?, ?)",
                       (sid, topic_id, profile, T0))
        return sid

    def message(self, topic_id: str, kind: str, *, profile: str | None = None, delivery_id: str | None = None,
                route: dict | None = None) -> str:
        mid = self._id("m")
        seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (topic_id,)))
        self.store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, head_route) "
            "VALUES (?, ?, ?, ?, ?, ?, '본문', 'completed', ?, ?)",
            (mid, topic_id, seq, kind, profile, delivery_id, T0, json.dumps(route) if route else None))
        return mid

    def delivery(self, message_id: str, topic_id: str, project_id: str, profile: str) -> str:
        did = self._id("d")
        sid = self.session(topic_id, profile)
        self.store.run(
            "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at) "
            "VALUES (?, ?, ?, ?, ?, ?, 'running', ?)", (did, message_id, topic_id, project_id, profile, sid, T0))
        return did

    def pending(self, kind: str, project_id: str, topic_id: str, delivery_id: str, profile: str) -> str:
        pid = self._id("pd")
        payload = {"command": "ls", "offers": ["once"]} if kind == "approval" else {"questions": [{"q": "어느 쪽?"}]}
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, payload, state, created_at) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?)", (pid, kind, project_id, topic_id, delivery_id, profile, json.dumps(payload), T0))
        return pid


@pytest.fixture
def rows(store):
    return Rows(store)


def _message(views: Views, store: Store, mid: str) -> dict:
    return views.message(store.one("SELECT * FROM messages WHERE id = ?", (mid,)))


def _route(origin_topic: str, origin_message: str, **extra) -> dict:
    return {"head_profile": "head", "origin_topic_id": origin_topic, "origin_message_id": origin_message,
            "new_topic": False, **extra}


# -- route ----------------------------------------------------------------------------------------------------
def test_route_authored_key_only_when_head_wrote_it(store, rows):
    views = Views(store)
    pid = rows.project()
    origin, target = rows.topic(pid, 1), rows.topic(pid, 2)
    om = rows.message(origin, "user")
    authored = rows.message(target, "user", route=_route(origin, om, authored="head"))
    verbatim = rows.message(target, "user", route=_route(origin, om))
    plain = rows.message(target, "user")

    assert _message(views, store, authored)["route"] == {
        "head_profile": "head", "origin_topic_id": origin, "origin_message_id": om, "authored": "head"}
    assert _message(views, store, verbatim)["route"] == {"head_profile": "head", "origin_topic_id": origin, "origin_message_id": om}
    assert "route" not in _message(views, store, plain)


# -- delegations ----------------------------------------------------------------------------------------------
def _head_answer(rows: Rows):
    """헤드 주제의 사용자 글·전달·헤드 답, 그리고 위임 대상 주제 둘."""
    pid, other = rows.project(), rows.project()
    head_topic = rows.topic(pid, 1)
    user = rows.message(head_topic, "user")
    did = rows.delivery(user, head_topic, pid, "head")
    answer = rows.message(head_topic, "agent", profile="head", delivery_id=did)
    t_sent = rows.topic(other, 7, "보고서 정리")
    t_report = rows.topic(pid, 12, "자료 찾기")
    return pid, other, head_topic, user, did, answer, t_sent, t_report


def test_delegations_absent_without_head_links_or_with_empty_list(store, rows):
    views = Views(store)
    *_, answer, _, _ = _head_answer(rows)
    assert "delegations" not in _message(views, store, answer)
    views.head_links = lambda delivery_id: []
    assert "delegations" not in _message(views, store, answer)


def test_delegations_keep_order_and_seven_keys(store, rows):
    views = Views(store)
    pid, other, _, _, did, answer, t_sent, t_report = _head_answer(rows)
    calls: list[str] = []

    def links(delivery_id: str) -> list[DelegationLink]:
        calls.append(delivery_id)
        return [DelegationLink(id="dg_1", role="sent", profile="atlas", project_id=other, topic_id=t_sent),
                DelegationLink(id="dg_2", role="report", profile="mira", project_id=pid, topic_id=t_report)]

    views.head_links = links
    got = _message(views, store, answer)["delegations"]
    assert calls == [did]
    assert got == [
        {"id": "dg_1", "role": "sent", "profile": "atlas", "project_id": other, "topic_id": t_sent,
         "flight_code": "HJ007", "title": "보고서 정리"},
        {"id": "dg_2", "role": "report", "profile": "mira", "project_id": pid, "topic_id": t_report,
         "flight_code": "HJ012", "title": "자료 찾기"},
    ]
    assert [d["flight_code"] for d in got] == [views.topic_by_id(t_sent)["flight_code"], views.topic_by_id(t_report)["flight_code"]]


def test_delegations_drop_deleted_topic_and_omit_key_when_all_gone(store, rows):
    views = Views(store)
    pid, other, _, _, _, answer, t_sent, t_report = _head_answer(rows)
    views.head_links = lambda d: [DelegationLink("dg_1", "sent", "atlas", other, t_sent),
                                  DelegationLink("dg_2", "report", "mira", pid, t_report)]
    store.run("DELETE FROM topics WHERE id = ?", (t_sent,))
    assert [d["id"] for d in _message(views, store, answer)["delegations"]] == ["dg_2"]
    store.run("DELETE FROM topics WHERE id = ?", (t_report,))
    assert "delegations" not in _message(views, store, answer)


def test_delegations_not_called_for_user_message(store, rows):
    views = Views(store)
    _, _, _, user, _, _, _, _ = _head_answer(rows)
    called: list[str] = []
    views.head_links = lambda d: called.append(d) or []
    assert "delegations" not in _message(views, store, user)
    assert called == []


def test_delegations_error_keeps_message(store, rows):
    views = Views(store)
    *_, answer, _, _ = _head_answer(rows)
    plain = _message(views, store, answer)

    def boom(delivery_id: str):
        raise RuntimeError("head store busy")

    views.head_links = boom
    got = _message(views, store, answer)
    assert "delegations" not in got
    assert got == plain


# -- pending.origin -------------------------------------------------------------------------------------------
@pytest.mark.parametrize("kind", ["approval", "question"])
def test_pending_origin_for_routed_message(store, rows, kind):
    views = Views(store)
    head_project, target_project = rows.project(), rows.project()
    origin = rows.topic(head_project, 1)
    om = rows.message(origin, "user")
    target = rows.topic(target_project, 3)
    routed = rows.message(target, "user", route=_route(origin, om))
    did = rows.delivery(routed, target, target_project, "atlas")
    pd = rows.pending(kind, target_project, target, did, "atlas")

    got = views.pending_by_id(pd)
    assert got["origin"] == {"topic_id": origin, "project_id": head_project, "message_id": om}
    assert list(got)[-1] == "origin" and list(got)[-2] == "created_at"  # 기존 키 순서는 그대로, 새 키는 끝에


@pytest.mark.parametrize("kind", ["approval", "question"])
def test_pending_origin_absent_for_plain_message(store, rows, kind):
    views = Views(store)
    pid = rows.project()
    tid = rows.topic(pid, 1)
    mid = rows.message(tid, "user")
    did = rows.delivery(mid, tid, pid, "atlas")
    assert "origin" not in views.pending_by_id(rows.pending(kind, pid, tid, did, "atlas"))


@pytest.mark.parametrize("gone", ["DELETE FROM topics WHERE id = ?", "UPDATE topics SET archived = 1 WHERE id = ?"], ids=["deleted", "archived"])
@pytest.mark.parametrize("kind", ["approval", "question"])
def test_pending_origin_absent_when_origin_topic_is_gone(store, rows, kind, gone):
    views = Views(store)
    head_project, target_project = rows.project(), rows.project()
    origin = rows.topic(head_project, 1)
    om = rows.message(origin, "user")
    target = rows.topic(target_project, 3)
    routed = rows.message(target, "user", route=_route(origin, om))
    did = rows.delivery(routed, target, target_project, "atlas")
    pd = rows.pending(kind, target_project, target, did, "atlas")
    store.run(gone, (origin,))
    got = views.pending_by_id(pd)
    assert "origin" not in got
    assert got["topic_id"] == target and got["flight_code"] == "HJ003"


def test_report_line_carries_payment_screen_of_its_own_topic(store, rows, payment_delegation):
    """카드 입력을 허용한 위임의 결제 후 화면은 그 답 주제의 첨부로만 보고 줄에 붙는다(sent 줄·다른 위임에는 없다)."""
    from hejo_app import attachments
    from hejo_app.head.vault_requests import payment_screen_name

    views = Views(store)
    pid, other, _, _, did, answer, t_sent, t_report = _head_answer(rows)
    head_topic = store.scalar("SELECT topic_id FROM messages WHERE id = ?", (answer,))
    views.head_links = lambda d: [DelegationLink("dg_1", "sent", "atlas", other, t_sent),
                                  DelegationLink("dg_2", "report", "mira", pid, t_report)]
    assert all("screen_attachment_id" not in d for d in _message(views, store, answer)["delegations"])
    # 다른 주제에 같은 이름이 있어도 붙지 않는다.
    attachments.save(store, t_sent, payment_screen_name("dg_2"), "image/jpeg", b"\xff\xd8\xffother", "image")
    assert all("screen_attachment_id" not in d for d in _message(views, store, answer)["delegations"])
    payment_delegation(store, "dg_2", head_topic, t_report)
    saved = attachments.save(store, head_topic, payment_screen_name("dg_2"), "image/jpeg", b"\xff\xd8\xffscreen", "image",
                             payment_delegation_id="dg_2")
    attachments.save(store, head_topic, payment_screen_name("dg_2"), "image/jpeg", b"other", "image")
    store.run("UPDATE attachments SET created_at = ? WHERE id = ?", ("2099-01-01T00:00:00Z", saved["id"]))
    store.run("UPDATE attachments SET created_at = ? WHERE id <> ?", ("2100-01-01T00:00:00Z", saved["id"]))
    sent, report = _message(views, store, answer)["delegations"]
    assert "screen_attachment_id" not in sent and report["screen_attachment_id"] == saved["id"]
    store.run("DELETE FROM attachments WHERE id = ?", (saved["id"],))
    assert all("screen_attachment_id" not in d for d in _message(views, store, answer)["delegations"])


def test_sweep_during_screen_save(store, rows, monkeypatch, payment_delegation):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Event
    from hejo_app import attachments

    _, _, _, _, _, answer, _, target = _head_answer(rows)
    topic = store.scalar("SELECT topic_id FROM messages WHERE id = ?", (answer,))
    payment_delegation(store, "dlg", topic, target)
    written, sweeping = Event(), Event()
    write = attachments.write_file

    def pause_after_write(db, data):
        aid = write(db, data)
        written.set()
        assert sweeping.wait(5)
        return aid

    monkeypatch.setattr(attachments, "write_file", pause_after_write)
    with ThreadPoolExecutor(max_workers=1) as pool:
        saving = pool.submit(attachments.save, store, topic, "screen.jpg", "image/jpeg", b"abc", "image",
                             payment_delegation_id="dlg")
        assert written.wait(5)
        sweeping.set()
        attachments.sweep(store)
        aid = saving.result(timeout=5)["id"]
    assert attachments.find_live(store, topic, aid)
    assert attachments.read_bytes(store, aid, 3) == b"abc"
