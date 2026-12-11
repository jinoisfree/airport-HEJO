"""10단계 실제 읽기 구현(`adapter.HermesCustomerSessions`)의 기계적 동작: `hermes_state`·`hermes_cli`를 시험용 모듈로 바꿔 끼우고
(실제 라이브러리 없이 기본 C4에서 돈다) 호출 방식(읽기 전용 열기·프로필 홈·인자)과 실패 사유 코드를 본다.
실제 `SessionDB`를 쓰는 시험은 `test_stage10_real_library.py`."""

from __future__ import annotations

import sqlite3
import sys
import types
from pathlib import Path
from typing import Any

import pytest

from hejo_app.adapter import HermesCustomerSessions
from hejo_app.runner import CustomerRow, CustomerSession, CustomerSessionsUnavailable

SOURCES = ("instagram", "naver_talk")


class StubDB:
    """읽기 메서드만 있는 `SessionDB` 대역(쓰기 메서드가 없어서 읽기만 부르는지도 보인다)."""

    opened: list[tuple[Path, bool]] = []
    sessions: list[dict[str, Any]] = []
    lineage: dict[str, list[str]] = {}
    chains: dict[str, list[str]] = {}
    messages: dict[str, list[dict[str, Any]]] = {}
    open_error: BaseException | None = None
    list_error: BaseException | None = None
    list_calls: list[dict[str, Any]] = []
    message_calls: list[tuple[str, dict[str, Any]]] = []

    def __init__(self, db_path: Path = None, read_only: bool = False):
        if StubDB.open_error is not None:
            raise StubDB.open_error
        StubDB.opened.append((Path(db_path), read_only))

    def __enter__(self) -> "StubDB":
        return self

    def __exit__(self, *exc: Any) -> bool:
        return False

    def list_sessions_rich(self, source=None, sources=None, limit=20, offset=0, include_children=False, project_compression_tips=True,
                           include_archived=False, include_hidden=False, **kwargs: Any):
        if StubDB.list_error is not None:
            raise StubDB.list_error
        StubDB.list_calls.append({"sources": sources, "limit": limit, "offset": offset, "include_children": include_children,
                                  "project_compression_tips": project_compression_tips, "include_archived": include_archived,
                                  "include_hidden": include_hidden})
        rows = [s for s in StubDB.sessions if sources is None or s["source"] in sources]
        return rows[offset:offset + limit]

    def get_compression_lineage(self, session_id: str) -> list[str]:
        return StubDB.lineage.get(session_id, [session_id])

    def get_compression_chain(self, session_id: str) -> list[str]:
        return StubDB.chains.get(session_id, [session_id])

    def get_messages(self, session_id: str, include_compacted: bool = False, **kwargs: Any):
        StubDB.message_calls.append((session_id, {"include_compacted": include_compacted, **kwargs}))
        return list(StubDB.messages.get(session_id, []))


@pytest.fixture
def stub_hermes(monkeypatch, tmp_path):
    StubDB.opened, StubDB.sessions, StubDB.lineage, StubDB.chains, StubDB.messages = [], [], {}, {}, {}
    StubDB.open_error = StubDB.list_error = None
    StubDB.list_calls, StubDB.message_calls = [], []
    state = types.ModuleType("hermes_state")
    state.SessionDB = StubDB
    cli = types.ModuleType("hermes_cli")
    profiles = types.ModuleType("hermes_cli.profiles")
    root = tmp_path / "root"

    def get_profile_dir(name: str) -> Path:
        if not name.isidentifier():
            raise ValueError("invalid profile name")
        return root / "profiles" / name

    profiles.get_profile_dir = get_profile_dir
    cli.profiles = profiles
    monkeypatch.setitem(sys.modules, "hermes_state", state)
    monkeypatch.setitem(sys.modules, "hermes_cli", cli)
    monkeypatch.setitem(sys.modules, "hermes_cli.profiles", profiles)
    home = root / "profiles" / "blackcow"
    home.mkdir(parents=True)
    (home / "state.db").write_bytes(b"")  # 파일이 있다는 사실만 필요하다(열기는 대역이 한다)
    return home / "state.db"


def _session(sid: str, source: str = "instagram", started: float = 1.0, cwd: str | None = "/srv/ws", title: str | None = "고객 A") -> dict[str, Any]:
    return {"id": sid, "source": source, "started_at": started, "cwd": cwd, "title": title}


def test_list_root_sessions_opens_the_profile_state_db_read_only_and_asks_for_roots_with_archived_and_hidden(stub_hermes):
    StubDB.sessions = [_session("instagram_b", started=2.0), _session("instagram_a", started=1.0), _session("naver_talk_c", "naver_talk", 3.0, cwd=None, title=None)]
    result = HermesCustomerSessions().list_root_sessions("blackcow", SOURCES)
    assert StubDB.opened == [(stub_hermes, True)]  # 프로필 홈의 state.db, read_only=True
    assert StubDB.list_calls[0] == {"sources": ["instagram", "naver_talk"], "limit": 200, "offset": 0, "include_children": False,
                                    "project_compression_tips": False, "include_archived": True, "include_hidden": True}
    assert result == [CustomerSession("instagram_a", "instagram", "/srv/ws", "고객 A"), CustomerSession("instagram_b", "instagram", "/srv/ws", "고객 A"),
                      CustomerSession("naver_talk_c", "naver_talk", None, None)]  # 오래된 것부터


def test_continuation_sessions_are_not_roots_and_other_sources_are_dropped(stub_hermes):
    StubDB.sessions = [_session("instagram_root"), _session("instagram_tip", started=2.0), _session("slack_x", "slack")]
    StubDB.lineage = {"instagram_root": ["instagram_root", "instagram_tip"], "instagram_tip": ["instagram_root", "instagram_tip"]}
    assert [s.id for s in HermesCustomerSessions().list_root_sessions("blackcow", ("instagram",))] == ["instagram_root"]


def test_list_pages_until_a_short_page(stub_hermes, monkeypatch):
    monkeypatch.setattr(HermesCustomerSessions, "PAGE", 3)
    StubDB.sessions = [_session(f"instagram_{n}", started=float(n)) for n in range(7)]
    assert len(HermesCustomerSessions().list_root_sessions("blackcow", SOURCES)) == 7
    assert [c["offset"] for c in StubDB.list_calls] == [0, 3, 6]


def test_missing_state_db_is_an_empty_result_not_an_error(stub_hermes):
    stub_hermes.unlink()
    reader = HermesCustomerSessions()
    assert reader.list_root_sessions("blackcow", SOURCES) == [] and reader.read_history("blackcow", "instagram_a") == []
    assert StubDB.opened == []  # 열어 보지도 않는다


def test_read_history_walks_the_chain_with_compacted_rows_skips_summaries_and_dedupes(stub_hermes):
    StubDB.chains = {"instagram_root": ["instagram_root", "instagram_tip"]}
    card = {"id": "c1", "type": "function", "function": {"name": "conduit_show", "arguments": "{\"cards\":[1]}"}}
    StubDB.messages = {
        "instagram_root": [
            {"id": 1, "role": "assistant", "content": None, "message_uid": "u1", "tool_calls": [card], "display_metadata": {"customer_delivery_id": "d1"}, "timestamp": 10.5},
            {"id": 2, "role": "tool", "content": "{}", "message_uid": None, "tool_calls": None, "display_metadata": None, "timestamp": 10.5},
            {"id": 3, "role": "assistant", "content": "요약", "_compressed_summary": True, "message_uid": "us", "timestamp": 11},
        ],
        "instagram_tip": [
            {"id": 3, "role": "assistant", "content": "요약", "_compressed_summary": True, "message_uid": "us", "timestamp": 11},
            {"id": 4, "role": "assistant", "content": None, "message_uid": "u1", "tool_calls": [card], "display_metadata": {"customer_delivery_id": "d1"}, "timestamp": 12},  # 같은 uid 중복
            {"id": 5, "role": "assistant", "content": "글", "message_uid": None, "tool_calls": [], "display_metadata": {"customer_delivery_id": "d2"}, "timestamp": 13},
            {"id": 5, "role": "assistant", "content": "글", "message_uid": None, "tool_calls": [], "display_metadata": {"customer_delivery_id": "d2"}, "timestamp": 13},  # uid 없으면 행 id로 중복 제거
            {"id": 6, "role": "user", "content": 7, "message_uid": "u6", "tool_calls": ["bad"], "display_metadata": "bad", "timestamp": None},
        ],
    }
    rows = HermesCustomerSessions().read_history("blackcow", "instagram_root")
    assert [r.id for r in rows] == [1, 2, 5, 6]
    assert rows[0] == CustomerRow(id=1, role="assistant", message_uid="u1", content=None, tool_calls=(card,),
                                  display_metadata={"customer_delivery_id": "d1"}, timestamp=10.5)
    assert rows[3] == CustomerRow(id=6, role="user", message_uid="u6", content=None, tool_calls=(), display_metadata=None, timestamp=0.0)
    assert [(s, c["include_compacted"]) for s, c in StubDB.message_calls] == [("instagram_root", True), ("instagram_tip", True)]


@pytest.mark.parametrize("error, reason", [
    (sqlite3.OperationalError("database is locked"), "db_locked"),
    (sqlite3.OperationalError("database table is busy"), "db_locked"),
    (sqlite3.OperationalError("unable to open database file"), "db_error"),
    (sqlite3.DatabaseError("file is not a database"), "db_error"),
    (AttributeError("no list_sessions_rich"), "hermes_api_changed"),
    (TypeError("unexpected keyword argument"), "hermes_api_changed"),
    (RuntimeError("비밀고객문장"), "read_failed"),
])
def test_read_failures_become_unavailable_with_a_reason_code_and_never_leak_messages(stub_hermes, error, reason):
    StubDB.list_error = error
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        HermesCustomerSessions().list_root_sessions("blackcow", SOURCES)
    assert caught.value.reason == reason
    assert "비밀고객문장" not in str(caught.value) and "locked" not in caught.value.reason.replace("db_locked", "")
    StubDB.list_error = None
    StubDB.open_error = error  # 열 때 실패해도 같다
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        HermesCustomerSessions().read_history("blackcow", "instagram_a")
    assert caught.value.reason == reason


def test_missing_hermes_libraries_or_bad_profile_name_are_unavailable(stub_hermes, monkeypatch):
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        HermesCustomerSessions().list_root_sessions("bad profile!", SOURCES)
    assert caught.value.reason == "profile_dir_unresolved"
    monkeypatch.setitem(sys.modules, "hermes_state", None)  # import 불가
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        HermesCustomerSessions().list_root_sessions("blackcow", SOURCES)
    assert caught.value.reason == "hermes_import_failed"
    monkeypatch.setitem(sys.modules, "hermes_cli.profiles", None)
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        HermesCustomerSessions().read_history("blackcow", "instagram_a")
    assert caught.value.reason == "hermes_import_failed"


def test_without_hermes_installed_the_reader_reports_unavailable_not_import_error(hermes_home, monkeypatch):
    """Hermes가 없는 환경에서 읽으면 ImportError가 아니라 사유 코드가 있는 `CustomerSessionsUnavailable`이다(import 불가를 `None` 항목으로 흉내)."""
    for name in ("hermes_state", "hermes_cli", "hermes_cli.profiles"):
        monkeypatch.setitem(sys.modules, name, None)
    with pytest.raises(CustomerSessionsUnavailable) as caught:
        HermesCustomerSessions().list_root_sessions("black-cow", SOURCES)
    assert caught.value.reason == "hermes_import_failed"
