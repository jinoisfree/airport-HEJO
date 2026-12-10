"""오류 본문 형식과 요청 검사(계약 3절): 플러그인이 내는 모든 오류는 `{"error": {code, message, details?}}` 한 모양이고
FastAPI의 422 형식이 새어 나가지 않는다. DB 오류는 503 `db_unavailable`, 그 밖은 500 `internal_error`."""

from __future__ import annotations

import sqlite3

from harness import async_test, make_env, new_topic
from hejo_app.errors import ApiError


def assert_error_shape(response, status: int, code: str) -> None:
    assert response.status_code == status, response.text
    body = response.json()
    assert set(body) == {"error"} and set(body["error"]) <= {"code", "message", "details"}
    assert body["error"]["code"] == code and isinstance(body["error"]["message"], str) and body["error"]["message"]
    assert "detail" not in body  # Hermes 본체의 {"detail": ...} 형식이 아니다


@async_test
async def test_malformed_bodies_are_400_invalid_request_never_422(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, lead="mira")
        raw_cases = [
            ("POST", "/projects", b"", "application/json"),
            ("POST", "/projects", b"{not json", "application/json"),
            ("POST", "/projects", b"\xff\xfe", "application/json"),
            ("POST", "/projects", b"[1,2]", "application/json"),
            ("POST", "/projects", b'"text"', "application/json"),
            ("POST", f"/topics/{tid}/messages", b"null", "application/json"),
            ("PUT", f"/topics/{tid}/agents/mira/settings", b"{", "application/json"),
            ("POST", "/hire", b"1", "text/plain"),
        ]
        for method, path, raw, ctype in raw_cases:
            response = await env.client.request(method, "/api/plugins/hejo_app" + path, content=raw, headers={"Content-Type": ctype})
            assert_error_shape(response, 400, "invalid_request")
        wrong_types = [
            ("POST", "/projects", {"name": 3}), ("POST", "/projects", {"name": "x", "members": "mira"}),
            ("POST", "/projects", {"name": "x", "description": 3}), ("POST", f"/projects/{pid}/members", {"profiles": "mira"}),
            ("POST", f"/projects/{pid}/topics", {"title": ["x"]}), ("POST", "/hire", {"template": 1, "name": "x"}),
        ]
        for method, path, body in wrong_types:
            assert_error_shape(await env.request(method, path, body=body), 400, "invalid_request")
        for path, query in [("/projects", {"limit": "x"}), (f"/topics/{tid}/messages", {"limit": "0"}), ("/summary", {"utc_offset_minutes": "x"})]:
            assert_error_shape(await env.get(path, **query), 400, "invalid_request")


@async_test
async def test_known_errors_use_the_single_error_shape_with_expected_status(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, lead="mira")
        cases = [
            (await env.get("/projects/proj_x"), 404, "project_not_found"),
            (await env.get("/topics/topic_x"), 404, "topic_not_found"),
            (await env.post("/pending/pnd_x/respond", {"choice": "deny"}), 404, "pending_not_found"),
            (await env.post(f"/projects/{pid}/members", {"profiles": ["ghost"]}), 404, "profile_not_found"),
            (await env.put(f"/projects/{pid}/lead", {"profile": "nova"}), 422, "not_a_member"),
            (await env.post("/hire", {"template": "pilot", "name": "p1"}), 404, "template_not_found"),
            (await env.post("/hire", {"template": "developer", "name": "atlas"}), 409, "profile_exists"),
            (await env.get("/events", since="oops"), 400, "invalid_cursor"),
            (await env.get("/projects", after="zzz"), 400, "invalid_cursor"),
        ]
        for response, status, code in cases:
            assert_error_shape(response, status, code)


@async_test
async def test_database_errors_are_503_and_unexpected_errors_are_500_with_the_same_shape(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env)
        real_all = env.runtime.store.all

        def broken(*args, **kwargs):
            raise sqlite3.OperationalError("disk I/O error")

        monkeypatch.setattr(env.runtime.store, "all", broken)
        assert_error_shape(await env.get("/projects"), 503, "db_unavailable")
        monkeypatch.setattr(env.runtime.store, "all", real_all)

        def boom(*args, **kwargs):
            raise RuntimeError("예상 못 한 오류 — 내용이 응답에 새면 안 된다")

        monkeypatch.setattr(env.runtime.service, "get_project", boom)
        response = await env.get(f"/projects/{pid}")
        assert_error_shape(response, 500, "internal_error")
        assert "예상 못 한" not in response.text


@async_test
async def test_api_error_body_omits_details_when_absent():
    assert ApiError(409, "x", "메시지").body() == {"error": {"code": "x", "message": "메시지"}}
    assert ApiError(409, "x", "메시지", {"a": 1}).body()["error"]["details"] == {"a": 1}


def test_router_is_the_only_public_surface_and_has_no_auth_of_its_own():
    """인증은 Hermes 본체가 앞단에서 처리한다(계약 1.2절). 플러그인 라우터에는 따로 만든 인증 의존성이 없다."""
    from hejo_app.api import router

    assert all(not route.dependencies for route in router.routes)
    assert router.dependencies == []
