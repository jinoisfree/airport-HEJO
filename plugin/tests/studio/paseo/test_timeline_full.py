"""세션 기록의 전문 선택(AC-1g의 연결부 쪽). 임시 PASEO_HOME과 임의 루프백 포트의 가짜 데몬만 쓴다."""

from __future__ import annotations

import secrets

import pytest

from hejo_app.studio.paseo import PaseoConnector
from hejo_app.studio.paseo.connector import TEXT_CHARS, timeline_item
from paseo_fake_daemon import FakeDaemon

MARK = "끝에서천자앞표식"
SIZE = 45000
REPORT = "보" * (SIZE - 1000 - len(MARK)) + MARK + "고" * 1000


@pytest.fixture
def daemon(tmp_path):
    token = "cred-" + secrets.token_hex(16)
    home = tmp_path / "paseo-home"
    home.mkdir()
    (home / "local-credential").write_text(token + "\n")
    d = FakeDaemon(token)
    d.home = home
    yield d
    d.stop()


@pytest.fixture
def conn(daemon):
    return PaseoConnector(daemon.home, daemon.endpoint, timeout=5.0)


def entry(seq, item):
    return {"provider": "claude", "item": item, "timestamp": f"2026-12-29T00:00:{seq % 60:02d}Z", "seqStart": seq,
            "seqEnd": seq, "sourceSeqRanges": [], "collapsed": []}


def seeded(daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [
        entry(1, {"type": "user_message", "text": "시작", "messageId": "hejo-1"}),
        entry(2, {"type": "assistant_message", "text": REPORT}),
        entry(3, {"type": "tool_call", "callId": "c1", "name": "Read", "status": "completed"}),
    ]
    return aid


def test_ac1g_full_returns_the_whole_text(conn, daemon):
    """AC-1g ①의 연결부 쪽: 4만 5천 자 보고가 잘리지 않는다."""
    assert len(REPORT) == SIZE
    items = conn.timeline(seeded(daemon), limit=1000, full=True)
    assert items[1]["text"] == REPORT
    assert items[1]["text"].index(MARK) == SIZE - 1000 - len(MARK)
    assert items[0]["text"] == "시작" and items[2]["text"] is None


def test_ac1g_default_call_is_unchanged(conn, daemon):
    """AC-1g ②: 기본 호출은 20000자까지이고, full은 그 글 말고 아무 값도 바꾸지 않는다."""
    aid = seeded(daemon)
    items = conn.timeline(aid)
    assert TEXT_CHARS == 20000
    assert items[1]["text"] == REPORT[:20000]
    assert MARK not in items[1]["text"]
    full = conn.timeline(aid, full=True)
    assert [dict(i, text=None) for i in full] == [dict(i, text=None) for i in items]


def test_ac1g_full_covers_subagent_rows(conn, daemon):
    """하위 에이전트의 글도 같은 선택을 따른다."""
    aid = seeded(daemon)
    daemon.subagents[aid] = [{"id": "sub1"}]
    daemon.sub_rows[(aid, "sub1")] = [{"seq": 1, "timestamp": "2026-12-29T00:00:09Z",
                                       "item": {"type": "assistant_message", "text": REPORT}}]
    child = [i for i in conn.timeline(aid, full=True) if i["actor"] == "child"]
    assert [i["text"] for i in child] == [REPORT]
    child = [i for i in conn.timeline(aid) if i["actor"] == "child"]
    assert [i["text"] for i in child] == [REPORT[:20000]]


def test_ac1g_no_new_request_kind(conn, daemon):
    """새 연결이나 새 요청 종류가 없다. 한도도 그대로 1000이다."""
    aid = seeded(daemon)
    conn.timeline(aid)
    before = daemon.types()
    daemon.requests.clear()
    conn.timeline(aid, limit=5000, full=True)
    assert daemon.types() == before
    assert [r["limit"] for r in daemon.of_type("fetch_agent_timeline_request")] == [1000]


def test_timeline_item_default_is_cut():
    item = {"type": "assistant_message", "text": REPORT}
    assert timeline_item(item, 1, "parent")["text"] == REPORT[:20000]
    assert timeline_item(item, 1, "parent", full=True)["text"] == REPORT
