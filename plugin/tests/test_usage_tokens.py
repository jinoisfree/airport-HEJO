"""프로젝트의 토큰 사용량(계약 2절 '턴 토큰 측정', 4·5·6절 `GET /projects/{project_id}/usage`, 10절 `deliveries.tokens`).

- 19.AC-01·03: 합계 경로(정상, `since` 없음·형식 오류 400, 없는 프로젝트 404, 기록 없음 0, `since` 경계(같은 시각 포함)).
- 19.AC-02: 어댑터의 턴 측정 규칙은 `test_hermes_gateway.py`(가짜 공유 게이트웨이)에서 본다. 여기서는 엔진이 그 값을 전달 행에 저장하고
  플러그인 재시작·자정 경계에서도 맞는지를 실제 어댑터(`GatewayRunner`)와 가짜 게이트웨이로 본다.
- 19 저장: 열이 없는 스키마 3 DB의 열 추가.
- 19.AC-05: DB·로그에 토큰 수 말고 사용량 세부가 없다.
"""

from __future__ import annotations

import io
import json
import logging
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path
from typing import Any, AsyncIterator

import pytest

import hejo_app.store as store_mod
from fake_hermes import Complete, FakeHermes
from harness import REPO_ROOT, TestClock, async_test, make_env, new_topic, wait_for
from fake_gateway import Complete as GwComplete
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import GatewayPool, HermesCompat
from hejo_app.runner import OpenedSession, SessionRef, TurnEvent, TurnRequest
from hejo_app.runtime import db_path_for
from hejo_app.store import Store
from seed import Seeder
from stage6_util import dump_database_text, ok_message



# -- 공용 준비 ------------------------------------------------------------------------------------------------------
def _tokens(env, *delivery_ids: str) -> list[Any]:
    return [env.runtime.store.scalar("SELECT tokens FROM deliveries WHERE id = ?", (d,)) for d in delivery_ids]


async def _send(env, tid: str, text: str = "일", **extra: Any) -> str:
    sent = await ok_message(env, tid, text=text, to=["mira"], **extra)
    return sent["deliveries"][0]["id"]


# -- 19.AC-01·03 합계 경로 ------------------------------------------------------------------------------------------
def _seed_world(env) -> None:
    seed = Seeder(env.runtime)
    seed.project("proj_u1", "사용량", lead="mira")
    seed.project("proj_u2", "다른 프로젝트", lead="mira")
    seed.project("proj_empty", "빈 프로젝트", lead="mira")
    for pid, tid in (("proj_u1", "topic_u1"), ("proj_u1", "topic_u1b"), ("proj_u2", "topic_u2")):
        seed.topic(tid, pid, 1 if tid != "topic_u1b" else 2, "주제")
        seed.session(f"tsess_{tid}", tid, "mira")
        seed.user_message(f"msg_{tid}", tid, 1, "질문", ["mira"])


def _delivery(env, did: str, topic_id: str, *, finished_at: str | None, tokens: int | None, state: str = "done") -> None:
    project_id = env.runtime.store.scalar("SELECT project_id FROM topics WHERE id = ?", (topic_id,))
    env.runtime.store.run(
        "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, finished_at, tokens) "
        "VALUES (?, ?, ?, ?, 'mira', ?, ?, '2026-01-01T00:00:00Z', ?, ?)",
        (did, f"msg_{topic_id}", topic_id, project_id, f"tsess_{topic_id}", state, finished_at, tokens),
    )


@async_test
async def test_usage_sums_finished_deliveries_since_inclusive_with_null_as_zero(hermes_home):
    async with make_env(hermes_home / "h") as env:
        _seed_world(env)
        _delivery(env, "d_before", "topic_u1", finished_at="2026-03-01T14:59:59Z", tokens=1000)  # since 1초 전 → 빠짐
        _delivery(env, "d_edge", "topic_u1", finished_at="2026-03-01T15:00:00Z", tokens=200)  # since와 같은 시각 → 포함
        _delivery(env, "d_null", "topic_u1b", finished_at="2026-03-01T16:00:00Z", tokens=None)  # 모름 → 0, 수에는 들어감
        _delivery(env, "d_fail", "topic_u1b", finished_at="2026-03-01T17:00:00Z", tokens=30, state="failed")
        _delivery(env, "d_running", "topic_u1", finished_at=None, tokens=None, state="running")  # 끝나지 않음 → 빠짐
        _delivery(env, "d_other", "topic_u2", finished_at="2026-03-01T16:00:00Z", tokens=5000)  # 다른 프로젝트 → 빠짐

        body = await env.ok(await env.get("/projects/proj_u1/usage", since="2026-03-02T00:00:00+09:00"))
        assert body == {"project_id": "proj_u1", "since": "2026-03-01T15:00:00Z", "total_tokens": 230, "turns": 3}
        body = await env.ok(await env.get("/projects/proj_u1/usage", since="2026-03-01T15:00:00Z"))
        assert (body["total_tokens"], body["turns"]) == (230, 3)
        body = await env.ok(await env.get("/projects/proj_u1/usage", since="2026-03-01T15:00:01Z"))  # 경계 바로 뒤
        assert (body["total_tokens"], body["turns"]) == (30, 2)
        body = await env.ok(await env.get("/projects/proj_u1/usage", since="2026-03-01T14:59:59.500Z"))  # 초 미만: 다음 초부터
        assert (body["total_tokens"], body["turns"]) == (230, 3) and body["since"] == "2026-03-01T14:59:59Z"
        body = await env.ok(await env.get("/projects/proj_u1/usage", since="2026-01-01T00:00:00Z"))
        assert (body["total_tokens"], body["turns"]) == (1230, 4)


@async_test
async def test_usage_since_at_utc_limits(hermes_home):
    async with make_env(hermes_home / "h") as env:
        _seed_world(env)
        response = await env.get("/projects/proj_u1/usage", since="0001-01-01T00:00:00+09:00")
        assert response.status_code == 400
        assert response.json()["error"]["details"] == {"field": "since"}
        body = await env.ok(await env.get("/projects/proj_u1/usage", since="9999-12-31T23:59:59.5Z"))
        assert (body["total_tokens"], body["turns"]) == (0, 0)


@async_test
async def test_usage_without_records_is_zero(hermes_home):
    async with make_env(hermes_home / "h") as env:
        _seed_world(env)
        body = await env.ok(await env.get("/projects/proj_empty/usage", since="2026-01-01T00:00:00Z"))
        assert body == {"project_id": "proj_empty", "since": "2026-01-01T00:00:00Z", "total_tokens": 0, "turns": 0}


@pytest.mark.parametrize("query", [None, "", "yesterday", "2026-03-01", "2026-03-01T00:00:00", "2026-13-01T00:00:00Z", "2026-03-01 00:00:00Z"])
@async_test
async def test_usage_rejects_missing_or_malformed_since_with_400(hermes_home, query):
    async with make_env(hermes_home / "h") as env:
        _seed_world(env)
        response = await env.get("/projects/proj_u1/usage", **({} if query is None else {"since": query}))
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_request"
        assert response.json()["error"]["details"] == {"field": "since"}


@async_test
async def test_usage_of_unknown_project_is_404(hermes_home):
    async with make_env(hermes_home / "h") as env:
        response = await env.get("/projects/proj_missing/usage", since="2026-01-01T00:00:00Z")
        assert response.status_code == 404
        assert response.json()["error"] == {"code": "project_not_found", "message": "프로젝트를 찾을 수 없습니다.",
                                            "details": {"project_id": "proj_missing"}}


# -- 엔진: 전달 행에 저장, 자정 경계, 끼워 넣기·보내기 전 취소 ---------------------------------------------------------
@async_test
async def test_engine_keeps_null_when_the_event_has_no_tokens_or_an_invalid_value(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home / "h", fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        fake.script("mira", Complete())
        fake.script("mira", Complete(tokens=-5))
        fake.script("mira", Complete(tokens=0))
        fake.script("mira", Complete(status="error", error="실패", tokens=12))
        ids = []
        for _ in range(4):
            ids.append(await _send(env, tid))
            await env.idle()
        assert _tokens(env, *ids) == [None, None, 0, 12]


# -- 19 저장: 열 추가와 세 단계 되돌리기 ---------------------------------------------------------------------------
def _make_v3_database_without_tokens(path: Path) -> None:
    """번호 3이지만 `deliveries.tokens`가 없는 DB(이 기능 전의 판이 만든 모양)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = sqlite3.connect(path)
    for sql in (store_mod._SCHEMA_V1, store_mod._SCHEMA_V2, store_mod._SCHEMA_V3):
        for statement in [s.strip() for s in sql.split(";") if s.strip()]:
            raw.execute(statement)
    raw.execute("ALTER TABLE topic_sessions ADD COLUMN format_guide_sent_at TEXT")
    for version in (1, 2, 3):
        raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (?, 't')", (version,))
    raw.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', 'beef0003')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('ord', '4')")
    raw.execute("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('proj_v3', '3판', 't', 't')")
    raw.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('topic_v3', 'proj_v3', 1, '주제', 't', 't')")
    raw.execute("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) VALUES ('tsess_v3', 'topic_v3', 'mira', 'hs', 't')")
    raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES ('msg_v3', 'topic_v3', 1, 'user', '질문', 'completed', 't')")
    raw.execute("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, finished_at, finished_ord) "
                "VALUES ('dlv_v3', 'msg_v3', 'topic_v3', 'proj_v3', 'mira', 'tsess_v3', 'done', 't', '2026-01-01T00:00:00Z', 4)")
    raw.commit()
    raw.close()


def test_schema_3_database_without_the_column_gains_it_keeping_version_and_rows(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    _make_v3_database_without_tokens(path)
    before = {r[1] for r in sqlite3.connect(path).execute("PRAGMA table_info(deliveries)")}
    assert "tokens" not in before
    for _ in range(2):  # 두 번 열어도 같다
        store = Store(path, TestClock())
        cols = {r["name"]: r for r in store.all("PRAGMA table_info(deliveries)")}
        # 이 기능이 더한 열은 `tokens` 하나다. `head_relay`(V7.7 위임 보고)와 `head_wake`(V7.8 먼저 말 걸기)는 같은
        # "번호를 올리지 않는 추가" 방식으로 더한 열이다. `browser_used`(브라우저 사용 표시, 계약 10절), `follow_up_of`(후속 답), `choice_card_id`(고르기 카드)도 같다.
        assert set(cols) - before == {"tokens", "head_relay", "head_wake", "browser_used", "follow_up_of", "choice_card_id"}
        assert cols["tokens"]["type"] == "INTEGER" and cols["tokens"]["notnull"] == 0 and cols["tokens"]["dflt_value"] is None
        assert store.schema_version == 4
        assert [r["version"] for r in store.all("SELECT version FROM schema_version ORDER BY version")] == [1, 2, 3, 4]
        assert store.epoch == "beef0003"
        row = store.one("SELECT * FROM deliveries WHERE id = 'dlv_v3'")
        assert row["choice_card_id"] is None
        assert (row["state"], row["finished_at"], row["tokens"]) == ("done", "2026-01-01T00:00:00Z", None)
        assert store.scalar("SELECT text FROM messages WHERE id = 'msg_v3'") == "질문"
        store.close()


def test_new_database_has_the_column_from_the_start(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    assert "tokens" in {r["name"] for r in store.all("PRAGMA table_info(deliveries)")}
    assert store.schema_version == 4
    store.close()


@async_test
async def test_health_still_reports_schema_3(hermes_home):
    async with make_env(hermes_home / "h") as env:
        assert (await env.ok(await env.get("/health")))["schema_version"] == 4


# -- 19.AC-05 토큰 수 말고는 저장·기록하지 않는다 ---------------------------------------------------------------------


class _GatewayBackedHermes(FakeHermes):
    """관리 호출은 가짜 Hermes 그대로, 세션 열기·턴 실행·끼워 넣기만 실제 어댑터(가짜 공유 게이트웨이 위)로 보낸다."""

    def __init__(self, gateway) -> None:
        super().__init__()
        self.pool = GatewayPool(attach=gateway.attach, compat=HermesCompat())
        self.adapter = GatewayRunner(self.pool)
        self.add_profile("mira", "Mira", "writer")

    def open_session(self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None) -> OpenedSession:
        self._record("open_session", profile=profile)
        return self.adapter.open_session(profile, idempotency_key=idempotency_key, title=title, cwd=cwd)

    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        self._record("run_turn", profile=request.session.profile, delivery_id=request.delivery_id)
        async for event in self.adapter.run_turn(request):
            yield event

    def steer(self, session: SessionRef, text: str, attachments: tuple = (), *sending) -> None:
        self._record("steer", profile=session.profile)
        self.adapter.steer(session, text, attachments, *sending)


# -- 실제 어댑터 + 가짜 공유 게이트웨이 -------------------------------------------------------------------------------
@async_test
async def test_engine_stores_tokens_and_a_missed_turn_before_midnight_does_not_leak_into_today(hermes_home, fake_gateway):  # ⑦ 자정
    clock = TestClock("2026-01-01T23:00:00+00:00")
    hermes = _GatewayBackedHermes(fake_gateway)
    try:
        async with make_env(hermes_home / "h", fake=hermes, clock=clock) as env:
            pid, tid = await new_topic(env, members=("mira",), lead="mira")
            for total in (100, None, 160, 190):  # 둘째 턴은 끝값이 없다 → 그 턴과 다음 턴은 모름
                fake_gateway.script("mira", GwComplete(total=total))
            d1 = await _send(env, tid)
            await env.idle()
            clock.advance(59 * 60)  # 23:59
            d2 = await _send(env, tid)
            await env.idle()
            clock.advance(2 * 60)  # 다음 날 00:01
            d3 = await _send(env, tid)
            await env.idle()
            d4 = await _send(env, tid)
            await env.idle()
            assert _tokens(env, d1, d2, d3, d4) == [100, None, None, 30]
            today = await env.ok(await env.get(f"/projects/{pid}/usage", since="2026-01-02T00:00:00Z"))
            assert (today["total_tokens"], today["turns"]) == (30, 2)
            assert len(fake_gateway.calls_of("prompt.submit")) == 4
            assert fake_gateway.calls_of("session.info") == []  # 측정 때문에 Hermes를 더 부르지 않는다
            assert fake_gateway.violations == []
    finally:
        hermes.pool.close()


@async_test
async def test_plugin_restart_resumes_and_counts_only_the_next_turn(hermes_home, fake_gateway):
    home = hermes_home / "h"
    first = _GatewayBackedHermes(fake_gateway)
    try:
        async with make_env(home, fake=first) as env:
            _, tid = await new_topic(env, members=("mira",), lead="mira")
            for total in (100, 350):
                fake_gateway.script("mira", GwComplete(total=total))
                await _send(env, tid)
                await env.idle()
    finally:
        first.pool.close()
    second = _GatewayBackedHermes(fake_gateway)  # 세션 에이전트(누적 350)는 살아 있고 플러그인만 다시 시작한다
    try:
        fake_gateway.script("mira", GwComplete(total=390))
        async with make_env(home, fake=second) as env:
            d = await _send(env, tid)
            await env.idle()
            assert [r["tokens"] for r in env.runtime.store.all("SELECT tokens FROM deliveries ORDER BY seq")] == [100, 250, 40]
            assert _tokens(env, d) == [40]
    finally:
        second.pool.close()


@async_test
async def test_only_the_token_count_is_stored_and_no_values_are_logged(hermes_home, fake_gateway, caplog):
    caplog.set_level(logging.DEBUG)
    hermes = _GatewayBackedHermes(fake_gateway)
    try:
        async with make_env(hermes_home / "h", fake=hermes) as env:
            pid, tid = await new_topic(env, members=("mira",), lead="mira")
            for total in (7340001, 14680003):
                fake_gateway.script("mira", GwComplete(total=total))
                await _send(env, tid)
                await env.idle()
            dump = dump_database_text(env)
            assert "14680003" not in dump  # 누적 끝값은 DB에 없다
            assert "7340001" in dump and "7340002" in dump  # 전달의 토큰 수만 있다
            columns = {r["name"] for r in env.runtime.store.all("PRAGMA table_info(deliveries)")}
            assert not {c for c in columns if any(w in c for w in ("input", "output", "cost", "usage"))}
    finally:
        hermes.pool.close()
    logged = "\n".join(r.getMessage() for r in caplog.records)
    for value in ("7340001", "7340002", "14680003", "hermes-gateway-ticket"):
        assert value not in logged  # 토큰 값·티켓을 기록하지 않는다
