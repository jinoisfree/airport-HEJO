"""`GET`·`PUT /head/proactive`(먼저 말 걸기 설정, REQ-B6DB-06 AC-01~04)와 깨우기 전달의 다시 시도 거절(REQ-B6DB-04 AC-06) 시험.

단위 층은 실제 `MemoryStore`와 시험 시계, HTTP 층은 `make_env`(가짜 Hermes, 임시 HERMES_HOME)로 본다.
"""

from __future__ import annotations

import json

import httpx
import pytest

from fake_hermes import FakeHermes, Raise
from harness import REPO_ROOT, TestClock, async_test, make_env, mounted_app, new_topic, send
from hejo_app import runtime as rt_mod
from hejo_app.adapter import HermesError
from hejo_app.errors import ApiError
from hejo_app.head.proactive_api import ProactiveApi
from hejo_app.runtime import build_runtime

API = "/head/proactive"
EXAMPLES = REPO_ROOT / "docs" / "api-examples" / "plugin"
DEFAULT = {"revision": 0, "enabled": True, "daily_limit": 3, "quiet_start": "22:00", "quiet_end": "08:00", "sent_today": 0,
           "hold": None}


def _example(name: str) -> dict:
    return json.loads((EXAMPLES / name).read_text(encoding="utf-8"))


def _err(exc_info) -> tuple[int, str, dict | None]:
    e = exc_info.value
    return e.status, e.code, e.details


@pytest.fixture
def api(mem, clock) -> ProactiveApi:
    return ProactiveApi(mem, clock)


def _saved(mem) -> tuple:
    s = mem.proactive_settings()
    return s.revision, s.enabled, s.daily_limit, s.quiet_start, s.quiet_end


# -- AC-01 기본값과 상태 -------------------------------------------------------------------------------------------------
def test_get_defaults(api):
    got = api.get()
    assert got == DEFAULT
    assert list(got) == list(DEFAULT)  # 키 순서도 예시와 같다


def test_sent_today_follows_head_timezone_day(mem, clock, api):
    # 시험 시계 2026-01-01T00:00Z = 한국 시간 1월 1일 09:00
    mem.wake_claim("wake_a", [], True, "2026-01-01")
    mem.wake_claim("wake_b", [], True, "2026-01-01")
    mem.wake_claim("wake_c", [], False, "2026-01-01")  # 부탁한 알림만 묶은 깨우기는 세지 않는다
    assert api.get()["sent_today"] == 2
    clock.advance(14 * 3600 + 59 * 60)  # 14:59Z = 한국 23:59, 아직 같은 날
    assert api.get()["sent_today"] == 2
    clock.advance(60)  # 15:00Z = 한국 1월 2일 0시
    assert api.get()["sent_today"] == 0


def test_hold_reflects_callback(mem, clock):
    reasons = iter(["guard_unavailable", "retry_wait", None])
    api = ProactiveApi(mem, clock, lambda: next(reasons))
    assert [api.get()["hold"] for _ in range(3)] == ["guard_unavailable", "retry_wait", None]


# -- AC-02 저장 ----------------------------------------------------------------------------------------------------------
def test_put_updates_and_keeps_others(api, mem):
    got = api.put({"revision": 0, "daily_limit": 5, "quiet_start": "23:00", "quiet_end": "07:30"})
    assert got == {"revision": 1, "enabled": True, "daily_limit": 5, "quiet_start": "23:00", "quiet_end": "07:30", "sent_today": 0,
                   "hold": None}
    got = api.put({"revision": 1, "enabled": False})
    assert (got["revision"], got["enabled"], got["daily_limit"], got["quiet_start"], got["quiet_end"]) == (2, False, 5, "23:00", "07:30")
    assert api.get() == got
    assert _saved(mem) == (2, False, 5, "23:00", "07:30")


# -- AC-03 거절 ----------------------------------------------------------------------------------------------------------
def test_put_revision_conflict_keeps_saved(api, mem):
    api.put({"revision": 0, "daily_limit": 4})
    before = _saved(mem)
    with pytest.raises(ApiError) as ei:
        api.put({"revision": 0, "enabled": False})
    assert _err(ei) == (409, "revision_conflict", {"revision": 1})
    assert ei.value.body() == _example("head-proactive-put-conflict.json")["response"]
    assert _saved(mem) == before


@pytest.mark.parametrize("body, field", [
    ({"revision": 0, "enabled": True, "mode": "x"}, "mode"),
    ({"revision": 0, "hold": None}, "hold"),
    ({"revision": 0, "sent_today": 0}, "sent_today"),
    ({"enabled": True}, "revision"),
    ({"revision": -1, "enabled": True}, "revision"),
    ({"revision": True, "enabled": True}, "revision"),
    ({"revision": "0", "enabled": True}, "revision"),
    ({"revision": 0.0, "enabled": True}, "revision"),
    ({"revision": None, "enabled": True}, "revision"),
    ({"revision": 0}, ""),
    ({"revision": 0, "enabled": 1}, "enabled"),
    ({"revision": 0, "enabled": "true"}, "enabled"),
    ({"revision": 0, "enabled": None}, "enabled"),
    ({"revision": 0, "daily_limit": -1}, "daily_limit"),
    ({"revision": 0, "daily_limit": 21}, "daily_limit"),
    ({"revision": 0, "daily_limit": 1.5}, "daily_limit"),
    ({"revision": 0, "daily_limit": 3.0}, "daily_limit"),
    ({"revision": 0, "daily_limit": True}, "daily_limit"),
    ({"revision": 0, "daily_limit": "3"}, "daily_limit"),
    ({"revision": 0, "quiet_start": "24:00"}, "quiet_start"),
    ({"revision": 0, "quiet_start": "7:30"}, "quiet_start"),
    ({"revision": 0, "quiet_start": "0730"}, "quiet_start"),
    ({"revision": 0, "quiet_start": 730}, "quiet_start"),
    ({"revision": 0, "quiet_start": "07:60"}, "quiet_start"),
    ({"revision": 0, "quiet_start": "07:30:00"}, "quiet_start"),
    ({"revision": 0, "quiet_start": " 07:30"}, "quiet_start"),
    ({"revision": 0, "quiet_start": "０７:３０"}, "quiet_start"),
    ({"revision": 0, "quiet_end": "24:00"}, "quiet_end"),
    ({"revision": 0, "quiet_end": None}, "quiet_end"),
    ({"revision": 0, "enabled": False, "quiet_end": "8:00"}, "quiet_end"),  # 앞의 값이 맞아도 전부 적용하지 않는다
])
def test_put_invalid_keeps_saved(api, mem, body, field):
    before = _saved(mem)
    with pytest.raises(ApiError) as ei:
        api.put(body)
    assert _err(ei) == (400, "invalid_request", {"field": field})
    assert _saved(mem) == before


@pytest.mark.parametrize("body", [None, [], "revision", 3])
def test_put_body_not_object(api, mem, body):
    with pytest.raises(ApiError) as ei:
        api.put(body)
    assert _err(ei)[:2] == (400, "invalid_request")
    assert _saved(mem) == (0, True, 3, "22:00", "08:00")


def test_put_invalid_message_matches_example(api):
    ex = _example("head-proactive-put-invalid.json")
    with pytest.raises(ApiError) as ei:
        api.put(ex["request"]["body"])
    assert ei.value.body() == ex["response"]


# -- AC-04 경계값 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("changes", [
    {"daily_limit": 0}, {"daily_limit": 20}, {"quiet_start": "08:00", "quiet_end": "08:00"},
    {"quiet_start": "00:00"}, {"quiet_end": "23:59"}, {"quiet_start": "23:59", "quiet_end": "00:00"}, {"enabled": False},
])
def test_put_boundaries_accepted(api, mem, changes):
    got = api.put({"revision": 0, **changes})
    assert got["revision"] == 1 and all(got[k] == v for k, v in changes.items())
    assert _saved(mem)[0] == 1


# -- HTTP 층(공개 라우터)과 계약 예시 ----------------------------------------------------------------------------------------
@async_test
async def test_http_get_put_match_examples(hermes_home):
    async with make_env(hermes_home) as env:
        for name in ("head-proactive-get-ok.json", "head-proactive-put-ok.json", "head-proactive-put-invalid.json",
                     "head-proactive-put-conflict.json"):
            ex = _example(name)
            req = ex["request"]
            if name == "head-proactive-put-conflict.json":  # 다른 창이 먼저 한 번 저장해 판이 1이다
                assert env.runtime.head.mem.proactive_settings().revision == 1
            response = await env.request(ex["method"], ex["path"], body=req.get("body"), headers=req["headers"])
            assert response.status_code == ex["status"], (name, response.text)
            assert response.json() == ex["response"], name
            if name == "head-proactive-get-ok.json":
                assert list(response.json()) == list(ex["response"])
        # 충돌·형식 오류 뒤 저장값은 put-ok가 정한 그대로다
        assert await env.ok(await env.get(API)) == _example("head-proactive-put-ok.json")["response"]


@async_test
async def test_http_hold_from_head_reminders(hermes_home):
    class Reminders:
        def hold_reason(self) -> str | None:
            return "guard_unavailable"

    async with make_env(hermes_home) as env:
        env.runtime.head.reminders = Reminders()
        assert (await env.ok(await env.get(API)))["hold"] == "guard_unavailable"
        env.runtime.head.reminders = None  # 깨우기 담당이 없으면 보류 아님
        assert (await env.ok(await env.get(API)))["hold"] is None


@async_test
async def test_http_db_unavailable(tmp_path):
    ex = _example("head-proactive-get-db-unavailable.json")
    blocked = tmp_path / "blocked_home"
    blocked.mkdir()
    (blocked / "hejo_app").write_text("디렉터리가 있어야 할 자리에 파일이 있어 DB를 만들 수 없다")
    fake = FakeHermes.with_team()
    rt_mod.configure(lambda: build_runtime(blocked, fake, fake, clock=TestClock()))
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=mounted_app()), base_url="http://127.0.0.1:9119") as client:
        for method, body in (("GET", None), ("PUT", {"revision": 0, "enabled": False})):
            response = await client.request(method, ex["path"], headers=ex["request"]["headers"], json=body)
            assert response.status_code == 503 and response.json() == ex["response"], method


# -- 깨우기 전달의 다시 시도(REQ-B6DB-04 AC-06) ------------------------------------------------------------------------------
@async_test
async def test_wake_delivery_retry_is_rejected(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env, members=("atlas",), lead="atlas")
        env.fake.script("atlas", Raise(HermesError("실패")))
        sent = await send(env, topic, "atlas에게", ["atlas"])
        await env.idle()
        store = env.runtime.store
        failed = sent["deliveries"][0]["id"]
        assert store.scalar("SELECT state FROM deliveries WHERE id = ?", (failed,)) == "failed"
        store.run("UPDATE deliveries SET head_wake = 'wake_example' WHERE id = ?", (failed,))
        count = store.scalar("SELECT COUNT(*) FROM deliveries")
        response = await env.post(f"/deliveries/{failed}/retry")
        assert response.status_code == 409
        assert response.json()["error"] == {"code": "delivery_not_retryable", "message": "실패한 전달만 다시 시도할 수 있습니다.",
                                             "details": {"delivery_id": failed, "state": "failed"}}
        await env.idle()
        assert store.scalar("SELECT COUNT(*) FROM deliveries") == count
        # 열 값이 없는(옛 행과 같은) 실패 전달은 지금처럼 다시 시도된다
        store.run("UPDATE deliveries SET head_wake = NULL WHERE id = ?", (failed,))
        retried = await env.ok(await env.post(f"/deliveries/{failed}/retry"), 201)
        assert retried["recipient_rule"] == "retry"
        await env.idle()
        assert store.scalar("SELECT COUNT(*) FROM deliveries") == count + 1
