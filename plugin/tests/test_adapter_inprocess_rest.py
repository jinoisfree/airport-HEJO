"""어댑터의 관리 호출(프로필·툴셋·스킬)은 같은 프로세스 안에서 Hermes 라우터를 직접 부르므로, 게이트 모드(모든 `/api/**`가
로그인 쿠키를 요구하고 루프백 세션 토큰은 거부)에서도 동작한다(계약 1.8절 '관리 호출').

보호하는 계약: 계약 1.8절. 고장: 어댑터가 루프백 토큰·소켓에 의존하면 게이트 모드에서 고용(프로필 생성)이 401로 실패한다.
관측: 모든 요청을 401로 막는 게이트 미들웨어가 달린 가짜 Hermes 앱에 어댑터를 붙이고, 바깥 연결을 막은 채 호출 결과를 본다."""

from __future__ import annotations

import socket
import sys
import types

import pytest
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse

from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import HermesError, HermesProfileExists, HermesUnavailable


def make_gated_app(seen: list[dict]) -> FastAPI:
    app = FastAPI()

    @app.middleware("http")
    async def gate(request: Request, call_next):  # 게이트 모드: 세션 쿠키가 없으면 전부 401(루프백 토큰도 거부)
        if "cookie" not in request.headers:
            return JSONResponse({"error": "unauthenticated", "detail": "Unauthorized"}, status_code=401)
        return await call_next(request)

    @app.get("/api/profiles")
    async def profiles():
        return {"profiles": [{"name": "default", "display_name": "Default"}, {"name": "atlas"}]}

    @app.post("/api/profiles")
    async def create(request: Request):
        body = await request.json()
        seen.append({"create": body, "app_is_set": request.app is app})
        if body["name"] == "dup":
            raise HTTPException(status_code=400, detail="Profile 'dup' already exists.")
        return {"ok": True, "name": body["name"]}

    @app.get("/api/tools/toolsets")
    def toolsets(profile: str = ""):  # 동기 핸들러(스레드풀)도 지나간다
        seen.append({"toolsets_profile": profile})
        return [{"name": "web", "configured": True, "enabled": False}]

    @app.put("/api/tools/toolsets/{name}")
    async def set_toolset(name: str, request: Request):
        seen.append({"toggle": name, "body": await request.json()})
        return {"ok": True}

    @app.get("/api/skills")
    async def skills(profile: str = ""):
        raise HTTPException(status_code=404, detail="Profile not found")

    return app


@pytest.fixture
def gated_hermes(monkeypatch):
    seen: list[dict] = []
    app = make_gated_app(seen)
    module = types.ModuleType("hermes_cli.web_server")
    module.app = app
    package = types.ModuleType("hermes_cli")
    monkeypatch.setitem(sys.modules, "hermes_cli", package)
    monkeypatch.setitem(sys.modules, "hermes_cli.web_server", module)

    def no_outbound(*args, **kwargs):  # 어댑터가 어디로든 연결하면 실패한다(asyncio 내부 소켓쌍은 연결하지 않는다)
        raise AssertionError("관리 호출이 네트워크 연결을 열었다")

    monkeypatch.setattr(socket.socket, "connect", no_outbound)
    monkeypatch.setattr(socket.socket, "connect_ex", no_outbound)
    monkeypatch.setattr(socket, "create_connection", no_outbound)
    return app, seen


def test_admin_calls_work_in_gate_mode_without_a_token_or_a_connection(gated_hermes):
    _, seen = gated_hermes
    adapter = GatewayAdapter()
    assert [p.name for p in adapter.list_profiles()] == ["default", "atlas"]
    adapter.create_profile("hejo-test-x", description="설명")
    assert {"create": {"name": "hejo-test-x", "clone_from_default": True, "description": "설명"}, "app_is_set": True} in seen
    assert [t.name for t in adapter.list_toolsets("atlas")] == ["web"]
    assert {"toolsets_profile": "atlas"} in seen  # 쿼리가 핸들러까지 간다
    adapter.set_toolset("atlas", "web", True)
    assert {"toggle": "web", "body": {"enabled": True, "profile": "atlas"}} in seen  # 본문이 핸들러까지 간다


def test_http_errors_from_handlers_keep_their_meaning(gated_hermes):
    adapter = GatewayAdapter()
    with pytest.raises(HermesProfileExists):
        adapter.create_profile("dup", description=None)  # 400 + 'exists' → 같은 이름 프로필
    with pytest.raises(HermesError, match="HTTP 404"):
        adapter.list_skills("ghost")


def test_without_hermes_the_admin_calls_report_unavailable(monkeypatch):
    monkeypatch.setitem(sys.modules, "hermes_cli", None)  # import 불가
    with pytest.raises(HermesUnavailable):
        GatewayAdapter().list_profiles()
