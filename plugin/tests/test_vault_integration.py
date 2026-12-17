"""실제 플러그인 라우팅·티켓·어댑터를 통과하고 Hermes 전송만 대체한다."""
import base64
import secrets
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from harness import async_test
from hejo_app import api
from hejo_app.hermes_gateway import GatewayPool, RpcError, unavailable


def test_secret_canaries(monkeypatch, caplog):
    marker = secrets.token_hex(24)
    pool = Mock()
    pool.call.side_effect = RuntimeError(marker)
    runner = SimpleNamespace(pool=pool, compat_report=lambda: {"version": "1.0.2"})
    svc = SimpleNamespace(runner=runner, _known_profile=AsyncMock())
    monkeypatch.setattr(api, "_svc", lambda: svc)
    app = FastAPI()

    @app.middleware("http")
    async def authenticate(request, call_next):
        if request.cookies.get("__Host-hermes_session_at_0000000000000000") == "test":
            request.state.session = object()
        return await call_next(request)

    app.include_router(api.router)
    with TestClient(app, base_url="https://example.com", headers={
        "Cookie": "__Host-hermes_session_at_0000000000000000=test", "X-Hejo-Vault": "1",
    }) as client:
        prepare = dict(profile="atlas", action="prepare", params={"action": "unlock"})
        for headers in ({"Origin": "https://example.com"}, {"Cookie": "hermes_session_at=other"},
                        {"Authorization": "Bearer example"}, {"X-Hejo-Vault": "0"}):
            assert client.post("/vault", json=prepare, headers=headers).status_code == 400
        duplicate = [("Cookie", "__Host-hermes_session_at_0000000000000000=test"), ("Cookie", "other=value")]
        assert client.post("/vault", json=prepare, headers=duplicate).status_code == 400
        ticket = client.post("/vault", json=prepare).json()["ticket"]
        body = dict(profile="atlas", action="unlock", ticket=ticket,
                    params={"name": "bitwarden", "password": marker})
        failed = client.post("/vault", json=body)
        assert failed.status_code == 502
        replay = client.post("/vault", json=body)
        malformed = client.post("/vault", content=marker, headers={"Content-Type": "application/json"})
        assert replay.status_code == malformed.status_code == 400
        assert pool.call.call_count == 1
        for response in (failed, replay, malformed):
            assert response.headers["cache-control"] == "no-store"
            for value in (marker, base64.b64encode(marker.encode()).decode(), marker.encode().hex()):
                assert value not in response.text + caplog.text


@pytest.mark.parametrize("reason", ["send_failed", "runtime_draining"])
@async_test
async def test_no_gateway_resend(reason):
    failure = (unavailable("failed", reason) if reason == "send_failed"
               else RpcError("vault.add", -1, reason, "restart"))
    conn = Mock(request=AsyncMock(side_effect=failure))
    pool = SimpleNamespace(connection=AsyncMock(return_value=conn))
    with pytest.raises(type(failure)):
        await GatewayPool.rpc(pool, "atlas", "vault.add", {})
    conn.request.assert_awaited_once()
