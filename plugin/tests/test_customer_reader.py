"""고객 세션 읽기(HV15-03.T1 자동 부분·T2): 공개 저장 인터페이스(`persistence_assembly`·`persistence.conversation.*`) 대역 위에서
`PersistenceCustomerSessions`가 지금 계약과 같은 결과를 내는지 본다. 실제 Hermes 저장소로 읽는 것은 업데이트 전 검사기의 실제 시험이 맡는다.

같은 결과: 뿌리 세션만, 압축 계보 전체, 요약 행 제외, `message_uid`(없으면 행 id) 중복 제거, `display_metadata`·`tool_calls` 보존(계약 2·16절).
"""

from __future__ import annotations

import enum
import json
import re
import sys
import types
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path

import pytest

from fake_customers import card_board
from harness import async_test, make_env
from hejo_app.customer_channel import row_to_message
from hejo_app.customer_reader import PersistenceCustomerSessions
from hejo_app.hermes_gateway import HermesCompat
from hejo_app.runner import CustomerSessionsUnavailable
from test_stage10_sync import connect, messages_of, sid, topics_of

CARD_TOOL = "customer_card_show"  # 계약 1.9절. 읽기 구현과 별도로 고정한 입력이다.


class PersistenceError(Exception):
    pass


class StoreContention(PersistenceError):
    pass


@dataclass
class Row:
    id: int
    role: str
    content: object = None
    message_uid: str | None = None
    tool_calls: tuple = ()
    display_metadata: dict | None = None
    timestamp: float = 0.0
    summary: bool = False

    def as_wire_row(self) -> dict:
        row = {"id": self.id, "role": self.role, "content": self.content, "message_uid": self.message_uid, "tool_calls": list(self.tool_calls),
               "display_metadata": self.display_metadata, "timestamp": self.timestamp, "session_id": "x", "tool_name": None}
        if self.summary:
            row["_compressed_summary"] = True
        return row


@dataclass
class Store:
    sessions_rows: list = field(default_factory=list)       # (id, source, cwd, title, started_at)
    parents: dict = field(default_factory=dict)              # 자식 → 부모(압축)
    transcripts: dict = field(default_factory=dict)
    fail: Exception | None = None
    queries: list = field(default_factory=list)
    reads: list = field(default_factory=list)
    lineage_reads: list = field(default_factory=list)


class FakePersistence:
    def __init__(self) -> None:
        self.store = Store()
        self.exists = True
        self.opened: list[Path] = []

    def install(self, monkeypatch: pytest.MonkeyPatch, root: Path) -> None:
        fake = self

        class TranscriptView(enum.Enum):
            ACTIVE = "active"
            DISPLAY = "display"

        @dataclass(frozen=True)
        class TranscriptRead:
            view: object = TranscriptView.ACTIVE

        @dataclass(frozen=True)
        class SessionQuery:
            sources: tuple | None = None
            include_children: bool = False
            project_compression_tips: bool = True
            include_archived: bool = False
            include_hidden: bool = False

        @dataclass(frozen=True)
        class SessionWindow:
            limit: int | None = 20

        def lineage(session_id):
            fake.store.lineage_reads.append(session_id)
            chain = [session_id]
            while chain[0] in fake.store.parents:
                chain.insert(0, fake.store.parents[chain[0]])
            return tuple(chain)

        def chain(root_id):
            out = [root_id]
            children = {v: k for k, v in fake.store.parents.items()}
            while out[-1] in children:
                out.append(children[out[-1]])
            return tuple(out)

        def list_sessions(query, window):
            if fake.store.fail:
                raise fake.store.fail
            fake.store.queries.append(query)
            return tuple(types.SimpleNamespace(session=types.SimpleNamespace(session_id=i, source=src, cwd=cwd, title=title, started_at=at))
                         for i, src, cwd, title, at in fake.store.sessions_rows if src in (query.sources or ()))

        def read_transcript(session_id, request):
            fake.store.reads.append((session_id, request.view))
            return tuple(fake.store.transcripts.get(session_id, ()))

        handle = types.SimpleNamespace(sessions=types.SimpleNamespace(list_sessions=list_sessions),
                                       lineage=types.SimpleNamespace(lineage=lineage, chain=chain),
                                       messages=types.SimpleNamespace(read_transcript=read_transcript))

        @contextmanager
        def open_persistence_reader(target):
            fake.opened.append(Path(target))
            yield handle

        persistence = types.ModuleType("persistence")
        persistence.PersistenceError = PersistenceError
        conversation = types.ModuleType("persistence.conversation")
        sessions_mod = types.ModuleType("persistence.conversation.sessions")
        sessions_mod.SessionQuery, sessions_mod.SessionWindow = SessionQuery, SessionWindow
        messages_mod = types.ModuleType("persistence.conversation.messages")
        messages_mod.TranscriptRead, messages_mod.TranscriptView = TranscriptRead, TranscriptView
        conversation.sessions, conversation.messages = sessions_mod, messages_mod
        persistence.conversation = conversation
        assembly = types.ModuleType("persistence_assembly")
        assembly.open_persistence_reader = open_persistence_reader
        assembly.profile_scope = lambda profile=None, *, home=None: types.SimpleNamespace(profile_dir=home)
        assembly.store_exists = lambda scope: fake.exists
        constants = types.ModuleType("hermes_constants")
        constants.PROFILE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
        constants.get_default_hermes_root = lambda: root
        for name, module in {"persistence": persistence, "persistence.conversation": conversation, "persistence.conversation.sessions": sessions_mod,
                             "persistence.conversation.messages": messages_mod, "persistence_assembly": assembly, "hermes_constants": constants}.items():
            monkeypatch.setitem(sys.modules, name, module)


@pytest.fixture
def store(tmp_path, monkeypatch):
    fake = FakePersistence()
    fake.install(monkeypatch, tmp_path / "hroot")
    return fake


def _card(uid: str) -> Row:
    return Row(10, "assistant", None, uid, ({"id": f"call_{uid}", "type": "function", "function": {"name": CARD_TOOL, "arguments": "{\"cards\": []}"}},),
               {"customer_delivery_id": "cd_1"}, 200.0)


def test_lists_only_roots_of_the_given_sources_oldest_first_in_the_profile_home(store, tmp_path):
    store.store.sessions_rows = [("instagram_b", "instagram", "/w", "고객 B", 20.0), ("instagram_a", "instagram", None, "", 10.0),
                                 ("instagram_a2", "instagram", "/w", "고객 A", 30.0), ("cli_x", "cli", "/w", "x", 1.0)]
    store.store.parents = {"instagram_a2": "instagram_a"}  # 압축으로 이어진 뒤쪽 세션
    found = PersistenceCustomerSessions().list_root_sessions("black-cow", ("instagram",))
    assert [(s.id, s.cwd, s.title) for s in found] == [("instagram_a", None, None), ("instagram_b", "/w", "고객 B")]
    query = store.store.queries[0]
    assert (query.include_children, query.project_compression_tips, query.include_archived, query.include_hidden) == (False, False, True, True)
    assert store.opened == [tmp_path / "hroot" / "profiles" / "black-cow"]


def test_answered_customers_stay_listed_under_the_source_in_their_id(store):
    """HEJO에서 답하면 Hermes가 `source`를 `desktop`으로 바꾼다. 출처는 세션 id의 앞부분으로 가린다."""
    store.store.sessions_rows = [
        ("naver_talk_b", "desktop", "/w", "고객 B", 30.0), ("instagram_a", "desktop", "/w", "고객 A", 10.0),
        ("instagram_c", "instagram", "/w", "고객 C", 20.0), ("instagram_a2", "desktop", "/w", "고객 A", 40.0),
        ("20260101_chat", "desktop", "/w", "일반 대화", 5.0), ("instagramx", "desktop", "/w", "일반 대화", 6.0),
        ("20260101_odd", "instagram", "/w", "고객 대화가 아님", 7.0)]
    store.store.parents = {"instagram_a2": "instagram_a", "20260101_chat": "20260101_root"}
    found = PersistenceCustomerSessions().list_root_sessions("black-cow", ("instagram", "naver_talk"))
    assert [(s.id, s.source) for s in found] == [
        ("instagram_a", "instagram"), ("instagram_c", "instagram"), ("naver_talk_b", "naver_talk")]
    # 5초마다 도는 조회라 고객 대화가 아닌 세션의 계보는 읽지 않는다
    assert sorted(store.store.lineage_reads) == ["instagram_a", "instagram_a2", "instagram_c", "naver_talk_b"]


def test_answered_customers_of_a_source_that_is_not_connected_are_left_out(store):
    store.store.sessions_rows = [("instagram_a", "desktop", "/w", "고객 A", 10.0), ("naver_talk_b", "desktop", "/w", "고객 B", 20.0)]
    found = PersistenceCustomerSessions().list_root_sessions("black-cow", ("naver_talk",))
    assert [s.id for s in found] == ["naver_talk_b"]
    assert store.store.lineage_reads == ["naver_talk_b"]


@async_test
async def test_an_answered_customer_comes_back_with_only_the_new_card_after_the_topic_is_deleted(store, tmp_path):
    def card(n: int, label: str) -> Row:
        call = {"id": f"call_{n}", "type": "function",
                "function": {"name": CARD_TOOL, "arguments": json.dumps(card_board(label, next_buttons=()), ensure_ascii=False)}}
        return Row(n, "assistant", None, f"c{n}", (call,), {"customer_delivery_id": f"cd_{n}"}, 1767225630.0 + n)

    async with make_env(tmp_path / "h", customers=PersistenceCustomerSessions()) as env:
        pid, ws = await connect(env)
        root = sid(1)
        store.store.sessions_rows = [(root, "instagram", ws, "고객 A", 1.0)]
        store.store.transcripts[root] = [card(1, "보냄")]
        await env.runtime.customers.run_once()
        first, = await topics_of(env, pid)
        store.store.sessions_rows = [(root, "desktop", ws, "고객 A", 1.0), ("20260101_chat", "desktop", ws, "일반 대화", 2.0)]
        await env.ok(await env.delete(f"/topics/{first['id']}"))
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []
        store.store.transcripts[root].append(card(2, "새 문의"))
        await env.runtime.customers.run_once()
        second, = await topics_of(env, pid)
        assert second["id"] != first["id"]
        assert second["origin"] == {"kind": "customer", "source": "instagram", "hermes_session_id": root}
        assert [m["text"] for m in await messages_of(env, second["id"])] == [card_board("새 문의")["markdown"]]


def test_history_walks_the_lineage_skips_summaries_and_dedupes_by_message_uid(store):
    store.store.parents = {"seg2": "root"}
    store.store.transcripts = {
        "root": [Row(1, "user", "배송은?", "u1", timestamp=100.0), Row(2, "assistant", "확인할게요", "a1", timestamp=101.0)],
        "seg2": [Row(3, "assistant", "요약", None, summary=True), Row(4, "assistant", "확인할게요", "a1", timestamp=101.0), _card("c1"),
                 Row(11, "tool", "{\"ok\": true}", None, timestamp=201.0)],
    }
    rows = PersistenceCustomerSessions().read_history("black-cow", "root")
    assert [(r.id, r.role, r.message_uid) for r in rows] == [(1, "user", "u1"), (2, "assistant", "a1"), (10, "assistant", "c1"), (11, "tool", None)]
    card = rows[2]
    assert card.display_metadata == {"customer_delivery_id": "cd_1"} and card.tool_calls[0]["function"]["name"] == CARD_TOOL
    assert all(view.value == "display" for _, view in store.store.reads)  # 압축으로 보관된 행도 읽는다


def test_unreadable_nested_card_does_not_block_later_messages(store):
    card = _card("nested")
    card.tool_calls[0]["function"]["arguments"] = "[" * 100_000
    store.store.transcripts["root"] = [card, Row(11, "assistant", "다음 문의", "next")]
    rows = PersistenceCustomerSessions().read_history("black-cow", "root")
    assert [row_to_message(row) for row in rows] == [
        ("카드를 읽지 못했어요", None, "invalid_json"), ("다음 문의", None, None)]


def test_missing_store_is_empty_not_an_error(store):
    store.exists = False
    compat = HermesCompat({"imports": [], "gateway": {}})
    assert PersistenceCustomerSessions(compat).list_root_sessions("black-cow", ("instagram",)) == []
    assert store.opened == []
    assert "customer_reader" not in str(compat.report()["missing"])


@pytest.mark.parametrize("error, reason", [(StoreContention("locked"), "db_locked"), (PersistenceError("bad"), "db_error"),
                                           (AttributeError("renamed"), "hermes_api_changed"), (RuntimeError("x"), "read_failed")])
def test_read_failures_become_reason_codes_and_show_in_health(store, error, reason):
    store.store.fail = error
    compat = HermesCompat({"imports": [], "gateway": {}})
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        PersistenceCustomerSessions(compat).list_root_sessions("black-cow", ("instagram",))
    assert caught.value.reason == reason
    assert f"customer_reader:{reason}" in compat.report()["missing"]
    store.store.fail = None
    PersistenceCustomerSessions(compat).list_root_sessions("black-cow", ("instagram",))
    assert compat.report()["missing"] == []  # 다음 주기에 성공하면 사유가 빠진다


def test_without_hermes_the_reason_is_import_failed(monkeypatch):
    for name in ("persistence", "persistence_assembly", "hermes_constants"):
        monkeypatch.setitem(sys.modules, name, None)
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        PersistenceCustomerSessions().read_history("black-cow", "root")
    assert caught.value.reason == "hermes_import_failed"
