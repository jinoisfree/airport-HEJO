"""프로젝트의 토큰 사용량(계약 2절 '턴 토큰 측정', 4·5·6절 `GET /projects/{project_id}/usage`, 10절 `deliveries.tokens`).

- 19.AC-01·03: 합계 경로(정상, `since` 없음·형식 오류 400, 없는 프로젝트 404, 기록 없음 0, `since` 경계(같은 시각 포함)).
- 19.AC-02: 어댑터의 턴 측정 규칙 ①–⑨와 호출 순서(기준 커밋의 어댑터와 같은 가짜 위에서 RPC 목록을 비교한다).
- 19 저장: 열이 없는 스키마 3 DB의 열 추가, 세 단계 되돌리기(기준 커밋의 플러그인 코드를 `git archive`로 임시 폴더에 꺼내 하위 프로세스로 돌림).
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
import usage_gateway
from fake_hermes import Complete, FakeHermes
from harness import REPO_ROOT, TestClock, async_test, make_env, new_topic, wait_for
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import OpenedSession, SessionRef, TurnEvent, TurnRequest
from hejo_app.runtime import db_path_for
from hejo_app.store import Store
from seed import Seeder
from stage6_util import dump_database_text, ok_message
from usage_gateway import UsageGateway, drive_turn

BASE_COMMIT = "83292e64c79d24b5dced5be8064a6422a601dda4"  # 이 기능 전의 기준 커밋(되돌리기·호출 순서 비교 대상)


# -- 공용 준비 ------------------------------------------------------------------------------------------------------
@pytest.fixture
def gateway(monkeypatch) -> UsageGateway:
    gw = UsageGateway()
    _install(monkeypatch, gw)
    return gw


def _install(monkeypatch: pytest.MonkeyPatch, gw: UsageGateway) -> None:
    import types

    package = types.ModuleType("tui_gateway")
    package.server = gw.module
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", gw.module)


class _AdapterBackedHermes(FakeHermes):
    """관리 호출은 가짜 Hermes 그대로, 세션 열기·턴 실행·끼워 넣기만 실제 어댑터(가짜 `tui_gateway` 위)로 보낸다."""

    def __init__(self) -> None:
        super().__init__()
        self.adapter = GatewayAdapter()
        self.add_profile("mira", "Mira", "writer")

    def open_session(self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None) -> OpenedSession:
        self._record("open_session", profile=profile)
        return self.adapter.open_session(profile, idempotency_key=idempotency_key, title=title, cwd=cwd)

    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        self._record("run_turn", profile=request.session.profile, delivery_id=request.delivery_id)
        async for event in self.adapter.run_turn(request):
            yield event

    def steer(self, session: SessionRef, text: str, attachments: tuple = ()) -> None:
        self._record("steer", profile=session.profile)
        self.adapter.steer(session, text, attachments)


def _tokens(env, *delivery_ids: str) -> list[Any]:
    return [env.runtime.store.scalar("SELECT tokens FROM deliveries WHERE id = ?", (d,)) for d in delivery_ids]


async def _send(env, tid: str, text: str = "일", **extra: Any) -> str:
    sent = await ok_message(env, tid, text=text, to=["mira"], **extra)
    return sent["deliveries"][0]["id"]


def _submits(gw: UsageGateway) -> list[str]:
    return [r["params"]["session_id"] for r in gw.requests if r["method"] == "prompt.submit"]


def _no_usage_rpc(gw: UsageGateway) -> None:
    assert "session.usage" not in gw.methods()  # 측정 때문에 `session.usage` RPC를 부르지 않는다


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


# -- 19.AC-02 턴 측정 규칙(어댑터) ----------------------------------------------------------------------------------
@async_test
async def test_rule_1_new_runtime_starts_at_zero_then_counts_the_difference(gateway):  # ①
    adapter = GatewayAdapter()
    ref = SessionRef("mira", adapter.open_session("mira", idempotency_key="tsess_1").hermes_session_id)
    gateway.turns = [(100, "ok"), (150, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") == 100
    assert await drive_turn(adapter, ref, TurnRequest, "d2") == 150
    _no_usage_rpc(gateway)
    assert len(_submits(gateway)) == 2


@async_test
async def test_rule_2_runtime_recreated_under_the_same_stored_id_starts_from_the_resume_response(gateway):  # ②
    first = GatewayAdapter()
    ref = SessionRef("mira", first.open_session("mira", idempotency_key="tsess_1").hermes_session_id)
    gateway.turns = [(1000, "ok")]
    assert await drive_turn(first, ref, TurnRequest, "d1") == 1000
    gateway.kill("rt_1")  # 런타임이 사라짐(이전 런타임의 마지막 값 1,000)
    gateway.resume_mode, gateway.new_runtime_total = "new", 0
    again = GatewayAdapter()  # 플러그인이 다시 시작됨: 메모리가 비었다
    gateway.turns = [(1200, "ok")]
    assert await drive_turn(again, ref, TurnRequest, "d2") == 1200  # 응답 0에서 시작, 첫 끝값 1,200
    resume = [r for r in gateway.requests if r["method"] == "session.resume"]
    assert len(resume) == 1 and resume[0]["params"] == {"session_id": ref.hermes_session_id, "profile": "mira"}
    _no_usage_rpc(gateway)


@async_test
async def test_rule_2_live_runtime_reused_by_resume_counts_only_this_turn(gateway):  # ③
    gateway.runtimes["rt_live"] = {"total": 1000, "count": 6, "dead": False, "running": False}
    gateway.by_key["stored_saved"] = "rt_live"
    adapter = GatewayAdapter()
    gateway.turns = [(100, "ok")]
    assert await drive_turn(adapter, SessionRef("mira", "stored_saved"), TurnRequest, "d1") == 100
    assert _submits(gateway) == ["rt_live"]


@async_test
async def test_rule_2_resume_without_info_usage_makes_the_first_turn_unknown_then_counts(gateway):  # ④
    gateway.resume_usage = False
    adapter = GatewayAdapter()
    ref = SessionRef("mira", "stored_saved")
    gateway.turns = [(40, "ok"), (25, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") is None
    assert await drive_turn(adapter, ref, TurnRequest, "d2") == 25
    assert len(_submits(gateway)) == 2  # 모른다고 기다리거나 다시 보내지 않는다
    _no_usage_rpc(gateway)


@async_test
async def test_rule_5_runtime_revived_after_4001_uses_the_revived_resume_response(gateway):  # ⑤
    gateway.resume_mode = "new"
    adapter = GatewayAdapter()
    ref = SessionRef("mira", "stored_saved")
    gateway.turns = [(100, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") == 100  # rt_1: 응답 0에서 100
    gateway.kill("rt_1")
    gateway.new_runtime_total = 500  # 되살린 런타임의 응답 값
    gateway.turns = [(70, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d2") == 70  # 500에서 570
    assert _submits(gateway) == ["rt_1", "rt_1", "rt_2"]  # 턴1 1회, 턴2는 옛 런타임 거절 1회 + 되살린 런타임 성공 1회
    _no_usage_rpc(gateway)


@async_test
async def test_rule_3_end_below_start_counts_the_end_value(gateway):  # ⑥
    gateway.runtimes["rt_live"] = {"total": 1000, "count": 6, "dead": False, "running": False}
    gateway.by_key["stored_saved"] = "rt_live"
    adapter = GatewayAdapter()
    ref = SessionRef("mira", "stored_saved")
    adapter._runtime_session(ref)  # 시작값 1,000을 받는다
    gateway.runtimes["rt_live"]["total"] = 0  # 집계가 다시 시작됨(에이전트를 새로 만듦)
    gateway.turns = [(80, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") == 80


@pytest.mark.parametrize("miss", ["no_total", "no_completion"])
@async_test
async def test_rule_4_1_turn_ending_without_end_value_and_the_next_one_are_not_counted(gateway, miss):  # ⑦
    adapter = GatewayAdapter()
    ref = SessionRef("mira", adapter.open_session("mira", idempotency_key="tsess_1").hermes_session_id)
    gateway.turns = [(100, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") == 100  # 시작 100
    if miss == "no_total":
        gateway.turns = [(40, "no_total")]  # 완료 이벤트에 usage.total이 없다
        assert await drive_turn(adapter, ref, TurnRequest, "d2") is None
    else:
        gateway.turns = [(40, "silent")]  # 완료 이벤트 자체를 받지 못함(연결 끊김·중지)
        assert await drive_turn(adapter, ref, TurnRequest, "d2", stop_after_start=True) == "stopped"
    gateway.turns = [(20, "ok"), (30, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d3") is None  # 끝 160: 60으로 세지 않는다
    assert await drive_turn(adapter, ref, TurnRequest, "d4") == 30  # 끝 190
    assert len(_submits(gateway)) == 4
    _no_usage_rpc(gateway)


@async_test
async def test_rule_4_2_steer_does_not_touch_the_start_value(gateway):  # ⑧ (어댑터 쪽)
    adapter = GatewayAdapter()
    ref = SessionRef("mira", adapter.open_session("mira", idempotency_key="tsess_1").hermes_session_id)
    gateway.turns = [(100, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") == 100
    gateway.auto_complete = False
    gateway.turns = [(20, "ok")]
    stream = adapter.run_turn(TurnRequest(ref, "d2", "일"))
    assert (await stream.__anext__())["type"] == "started"
    adapter.steer(ref, "끼워 넣기")  # 이미 도는 턴에 합쳐진다
    gateway.finish("rt_1", extra=10)  # 끼워 넣은 글까지 합쳐 30을 쓰고 끝
    completed = [e async for e in stream if e["type"] == "completed"]
    assert completed[0]["tokens"] == 30
    gateway.auto_complete = True
    gateway.turns = [(15, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d3") == 15


@async_test
async def test_rule_1_session_create_returning_an_existing_runtime(gateway):  # ⑨
    adapter = GatewayAdapter()
    ref = SessionRef("mira", adapter.open_session("mira", idempotency_key="tsess_1").hermes_session_id)
    gateway.turns = [(100, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d1") == 100
    adapter.open_session("mira", idempotency_key="tsess_1")  # 같은 키: 기존 런타임(message_count 2)을 돌려받음 → 아는 id라 보존
    gateway.turns = [(30, "ok")]
    assert await drive_turn(adapter, ref, TurnRequest, "d2") == 30  # 끝 130

    other = GatewayAdapter()  # 모르는 id인데 message_count > 0
    gateway.create_count = 4
    ref2 = SessionRef("mira", other.open_session("mira", idempotency_key="tsess_2").hermes_session_id)
    gateway.turns = [(50, "ok"), (60, "ok")]
    assert await drive_turn(other, ref2, TurnRequest, "d3") is None
    assert await drive_turn(other, ref2, TurnRequest, "d4") == 60


# -- 호출 순서: 기준 커밋의 어댑터와 같은 RPC ------------------------------------------------------------------------
@pytest.fixture(scope="module")
def base_plugin():
    """기준 커밋의 `plugin/`(과 그 시험 도우미가 읽는 `docs/api-examples/`)을 `git archive`로 임시 폴더에 꺼낸다(끝나면 지운다). 하위 프로세스 스크립트는 다른 폴더에 둔다."""
    root = Path(tempfile.mkdtemp(prefix="hejo_base_"))
    try:
        raw = subprocess.run(["git", "-C", str(REPO_ROOT), "archive", "--format=tar", BASE_COMMIT, "plugin", "docs/api-examples"],
                             check=True, capture_output=True).stdout
        extracted = root / "extracted"
        extracted.mkdir()
        with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
            tar.extractall(extracted, filter="data")
        scripts = root / "scripts"
        scripts.mkdir()
        shutil.copy(Path(usage_gateway.__file__), scripts / "usage_gateway.py")
        yield {"plugin": extracted / "plugin", "scripts": scripts}
    finally:
        shutil.rmtree(root, ignore_errors=True)
    assert not root.exists()


def _run_base(base: dict[str, Path], body: str, *args: str) -> Any:
    script = base["scripts"] / "driver.py"
    header = (
        "import sys, json, asyncio\n"
        "SCRIPTS, BASE = sys.argv[1], sys.argv[2]\n"
        "sys.path[:0] = [SCRIPTS, BASE, BASE + '/tests']\n"
    )
    script.write_text(header + body, encoding="utf-8")
    done = subprocess.run([sys.executable, "-I", str(script), str(base["scripts"]), str(base["plugin"]), *args],
                          cwd=str(base["scripts"]), capture_output=True, text=True, timeout=120)
    assert done.returncode == 0, done.stderr[-3000:]
    out = json.loads(done.stdout.strip().splitlines()[-1])
    import hejo_app

    assert out.pop("hejo_app_file").startswith(str(base["plugin"])), "하위 프로세스가 기준 커밋의 코드를 쓰지 않았다"
    assert Path(hejo_app.__file__).resolve().is_relative_to(REPO_ROOT / "plugin")
    return out


_CALL_ORDER = """
from usage_gateway import call_order_scenarios, dumps
import hejo_app
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import SessionRef, TurnRequest
out = asyncio.run(call_order_scenarios(GatewayAdapter, SessionRef, TurnRequest))
out["hejo_app_file"] = hejo_app.__file__
print(dumps(out))
"""


@async_test
async def test_call_order_is_unchanged_from_the_base_commit(monkeypatch, base_plugin):
    for name in ("tui_gateway", "tui_gateway.server"):  # 시나리오가 바꾸는 가짜 모듈을 시험 뒤에 되돌린다
        monkeypatch.delitem(sys.modules, name, raising=False)
    before = _run_base(base_plugin, _CALL_ORDER)
    now = await usage_gateway.call_order_scenarios(GatewayAdapter, SessionRef, TurnRequest)
    for name in ("normal", "unknown", "4001"):
        assert now[name]["methods"] == before[name]["methods"], f"{name}: RPC 목록이 기준 커밋과 다르다"
        assert "session.usage" not in now[name]["methods"]
    assert before["normal"]["tokens"] == ["absent", "absent"]  # 기준 커밋은 tokens를 싣지 않았다
    assert now["normal"]["tokens"] == [100, 150]
    assert now["unknown"]["tokens"] == [None, 25]
    assert now["4001"]["tokens"] == [100, 70]
    assert now["normal"]["methods"].count("prompt.submit") == 2  # 보통 턴: 턴마다 1회
    assert now["unknown"]["methods"].count("prompt.submit") == 2  # 시작값을 모르는 턴도 1회
    assert now["4001"]["submits"] == ["rt_1", "rt_1", "rt_2"]  # 4001 턴: 거절 1 + 성공 1(접수된 프롬프트는 하나)
    assert now["4001"]["submits"] == before["4001"]["submits"]


# -- 엔진: 전달 행에 저장, 자정 경계, 끼워 넣기·보내기 전 취소 ---------------------------------------------------------
@async_test
async def test_engine_stores_tokens_and_a_missed_turn_before_midnight_does_not_leak_into_today(hermes_home, gateway):  # ⑦ 자정
    clock = TestClock("2026-01-01T23:00:00+00:00")
    async with make_env(hermes_home / "h", fake=_AdapterBackedHermes(), clock=clock) as env:
        pid, tid = await new_topic(env, members=("mira",), lead="mira")
        gateway.turns = [(100, "ok"), (40, "no_total"), (20, "ok"), (30, "ok")]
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
        assert (today["total_tokens"], today["turns"]) == (30, 2)  # 놓친 턴의 60이 오늘에 들어가지 않는다
        whole = await env.ok(await env.get(f"/projects/{pid}/usage", since="2026-01-02T08:00:00+09:00"))
        assert (whole["total_tokens"], whole["turns"]) == (130, 4)
        assert len(_submits(gateway)) == 4
        _no_usage_rpc(gateway)


@async_test
async def test_engine_steered_and_cancelled_before_send_deliveries_are_null_and_keep_the_start(hermes_home, gateway):  # ⑧
    import threading

    async with make_env(hermes_home / "h", fake=_AdapterBackedHermes()) as env:
        pid, tid = await new_topic(env, members=("mira",), lead="mira")
        # 보내기 전 취소: 세션을 여는 동안 중단 → Hermes 턴을 시작하지 않음
        gate = threading.Event()
        original = gateway.dispatch

        opening = threading.Event()

        def blocking(req, transport):
            if req["method"] == "session.create":
                opening.set()
                gate.wait(5)
            return original(req, transport)

        gateway.module.dispatch = blocking
        cancelled = await _send(env, tid, "취소될 일")
        await wait_for(opening.is_set)
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        gate.set()
        await env.idle()
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (cancelled,)) == "failed"
        assert _submits(gateway) == []

        gateway.turns = [(100, "ok")]
        first = await _send(env, tid)
        await env.idle()
        assert _tokens(env, first) == [100]  # 취소된 전달이 시작값(0)을 건드리지 않았다

        gateway.auto_complete = False
        gateway.turns = [(20, "ok")]
        primary = await _send(env, tid, "원래 일")
        await wait_for(lambda: len(_submits(gateway)) == 2)
        steered = await _send(env, tid, "방향 바꿔", mode="steer")
        await wait_for(lambda: len(_submits(gateway)) == 3)
        gateway.finish("rt_1", extra=10)
        await env.idle()
        assert _tokens(env, primary, steered) == [30, None]  # 끼워 넣은 전달은 NULL
        assert env.runtime.store.scalar("SELECT steer_of FROM deliveries WHERE id = ?", (steered,)) == primary

        gateway.auto_complete = True
        gateway.turns = [(15, "ok")]
        last = await _send(env, tid)
        await env.idle()
        assert _tokens(env, cancelled, last) == [None, 15]
        usage = await env.ok(await env.get(f"/projects/{pid}/usage", since="2026-01-01T00:00:00Z"))
        assert (usage["total_tokens"], usage["turns"]) == (145, 5)
        _no_usage_rpc(gateway)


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
        assert set(cols) - before == {"tokens"}  # 더한 열은 하나뿐
        assert cols["tokens"]["type"] == "INTEGER" and cols["tokens"]["notnull"] == 0 and cols["tokens"]["dflt_value"] is None
        assert store.schema_version == 3
        assert [r["version"] for r in store.all("SELECT version FROM schema_version ORDER BY version")] == [1, 2, 3]
        assert store.epoch == "beef0003"
        row = store.one("SELECT * FROM deliveries WHERE id = 'dlv_v3'")
        assert (row["state"], row["finished_at"], row["tokens"]) == ("done", "2026-01-01T00:00:00Z", None)
        assert store.scalar("SELECT text FROM messages WHERE id = 'msg_v3'") == "질문"
        store.close()


def test_new_database_has_the_column_from_the_start(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    assert "tokens" in {r["name"] for r in store.all("PRAGMA table_info(deliveries)")}
    assert store.schema_version == 3
    store.close()


@async_test
async def test_health_still_reports_schema_3(hermes_home):
    async with make_env(hermes_home / "h") as env:
        assert (await env.ok(await env.get("/health")))["schema_version"] == 3


_BASE_STAGE = """
from pathlib import Path
from usage_gateway import UsageGateway, install
import hejo_app
HOME, STATE, TOPIC = sys.argv[3], sys.argv[4], sys.argv[5]
gw = UsageGateway(json.loads(Path(STATE).read_text(encoding="utf-8")))
gw.turns = [(200, "ok")]
install(sys.modules, gw)
from fake_hermes import FakeHermes
from harness import make_env
from hejo_app.adapter import GatewayAdapter


class Backed(FakeHermes):
    def __init__(self):
        super().__init__()
        self.adapter = GatewayAdapter()
        self.add_profile("mira", "Mira", "writer")

    def open_session(self, profile, *, idempotency_key, title=None, cwd=None):
        return self.adapter.open_session(profile, idempotency_key=idempotency_key, title=title, cwd=cwd)

    async def run_turn(self, request):
        async for event in self.adapter.run_turn(request):
            yield event


async def main():
    async with make_env(Path(HOME), fake=Backed()) as env:
        topic = (await env.client.get(f"/api/plugins/hejo_app/topics/{TOPIC}")).json()
        before = (await env.client.get(f"/api/plugins/hejo_app/topics/{TOPIC}/messages")).json()["items"]
        sent = await env.client.post(f"/api/plugins/hejo_app/topics/{TOPIC}/messages", json={"text": "이전 판", "to": ["mira"]})
        assert sent.status_code == 201, sent.text
        await env.idle()
        after = (await env.client.get(f"/api/plugins/hejo_app/topics/{TOPIC}/messages")).json()["items"]
        rows = [dict(r) for r in env.runtime.store.all("SELECT id, state, tokens FROM deliveries ORDER BY seq")]
        version = env.runtime.store.schema_version
    print(json.dumps({"topic": topic["id"], "before": len(before), "after": [m["state"] for m in after], "rows": rows,
                      "version": version, "state": gw.dump(), "methods": gw.methods(), "hejo_app_file": hejo_app.__file__}))


asyncio.run(main())
"""


@async_test
async def test_three_stage_rollback_with_the_base_commit_code(hermes_home, monkeypatch, base_plugin):
    home = hermes_home / "h"
    gw = UsageGateway()
    _install(monkeypatch, gw)
    # 1) 새 판: 턴 하나(끝 100 → 100)
    async with make_env(home, fake=_AdapterBackedHermes()) as env:
        pid, tid = await new_topic(env, members=("mira",), lead="mira")
        gw.turns = [(100, "ok")]
        d1 = await _send(env, tid)
        await env.idle()
        assert _tokens(env, d1) == [100]
    state = hermes_home / "gateway_state.json"
    state.write_text(json.dumps(gw.dump()), encoding="utf-8")

    # 2) 기준 커밋의 플러그인 코드로 같은 DB를 연다: 읽기·새 전달 쓰기가 되고 그 전달의 tokens는 NULL, 가짜 Hermes 누적은 300
    out = _run_base(base_plugin, _BASE_STAGE, str(home), str(state), tid)
    assert out["topic"] == tid and out["before"] == 2 and out["after"] == ["completed"] * 4
    assert out["version"] == 3
    assert [(r["id"], r["state"], r["tokens"]) for r in out["rows"]][0] == (d1, "done", 100)  # 이전 판은 열을 건드리지 않는다
    assert [(r["state"], r["tokens"]) for r in out["rows"][1:]] == [("done", None)]
    assert out["state"]["runtimes"]["rt_1"]["total"] == 300
    assert out["methods"].count("session.resume") == 1 and "session.usage" not in out["methods"]

    # 3) 다시 새 판: 메모리가 비었으므로 session.resume 응답 300에서 시작 → 끝 350 → 50, 끝 380 → 30
    gw2 = UsageGateway(out["state"])
    _install(monkeypatch, gw2)
    async with make_env(home, fake=_AdapterBackedHermes()) as env:
        gw2.turns = [(50, "ok"), (30, "ok")]
        d3 = await _send(env, tid)
        await env.idle()
        d4 = await _send(env, tid)
        await env.idle()
        rows = env.runtime.store.all("SELECT id, tokens FROM deliveries ORDER BY seq")
        assert [r["tokens"] for r in rows] == [100, None, 50, 30]  # 이전 판 동안의 200이 섞이지 않는다
        assert [r["id"] for r in rows][2:] == [d3, d4]
        assert env.runtime.store.schema_version == 3
        usage = await env.ok(await env.get(f"/projects/{pid}/usage", since="2026-01-01T00:00:00Z"))
        assert (usage["total_tokens"], usage["turns"]) == (180, 4)
        assert [r["method"] for r in gw2.requests if r["method"].startswith("session.")] == ["session.resume"]
        _no_usage_rpc(gw2)


@async_test
async def test_plugin_restart_with_a_live_runtime_counts_only_the_next_turn(hermes_home, monkeypatch):
    home = hermes_home / "h"
    gw = UsageGateway()
    _install(monkeypatch, gw)
    async with make_env(home, fake=_AdapterBackedHermes()) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        gw.turns = [(100, "ok"), (250, "ok")]
        for _ in range(2):
            await _send(env, tid)
            await env.idle()
    gw.turns = [(40, "ok")]  # 런타임(누적 350)은 살아 있고 플러그인만 다시 시작한다
    async with make_env(home, fake=_AdapterBackedHermes()) as env:
        d = await _send(env, tid)
        await env.idle()
        assert [r["tokens"] for r in env.runtime.store.all("SELECT tokens FROM deliveries ORDER BY seq")] == [100, 250, 40]
        assert _tokens(env, d) == [40]


# -- 19.AC-05 토큰 수 말고는 저장·기록하지 않는다 ---------------------------------------------------------------------
@async_test
async def test_only_the_token_count_is_stored_and_no_values_are_logged(hermes_home, gateway, caplog):
    caplog.set_level(logging.DEBUG)
    async with make_env(hermes_home / "h", fake=_AdapterBackedHermes()) as env:
        pid, tid = await new_topic(env, members=("mira",), lead="mira")
        gateway.turns = [(7340001, "ok"), (7340002, "ok")]
        for _ in range(2):
            await _send(env, tid)
            await env.idle()
        await env.ok(await env.get(f"/projects/{pid}/usage", since="2026-01-01T00:00:00Z"))
        dump = dump_database_text(env)
        for detail in (usage_gateway.DETAIL_INPUT, usage_gateway.DETAIL_OUTPUT, usage_gateway.DETAIL_COST, 14680003):
            assert str(detail) not in dump  # 세부 항목·비용·누적 끝값은 DB에 없다
        assert "7340001" in dump and "7340002" in dump  # 전달의 토큰 수만 있다
        columns = {r["name"] for r in env.runtime.store.all("PRAGMA table_info(deliveries)")}
        assert not {c for c in columns if any(w in c for w in ("input", "output", "cost", "usage"))}
    logged = "\n".join(r.getMessage() for r in caplog.records)
    for value in ("7340001", "7340002", "14680003", str(usage_gateway.DETAIL_INPUT), usage_gateway.DETAIL_COST):
        assert value not in logged
