"""루프백 대역에서 사용량 업데이트와 종결을 같은 요청 ID로 모은다."""

from datetime import datetime

import pytest

from hejo_app.studio.paseo import PaseoConnector
from paseo_fake_daemon import FakeDaemon


class UsageDaemon(FakeDaemon):
    def _handle(self, peer, message):
        if message["type"] != "usage.list_reports.request":
            return super()._handle(peer, message)
        report = {"id": "example-account", "account": {"label": "user@example.com"}, "sourceId": "claude",
                  "fetchedAt": "2026-01-01T10:09:00Z", "report": {"status": "available", "windows": [
                      {"id": "rolling", "usedPct": 35, "resetsAt": "2026-01-01T11:00:00Z"}]}}
        request = message["requestId"]
        if not self._reply(peer, "usage.list_reports.update", {"requestId": request, "report": report}, message["type"]):
            return False
        return self._reply(peer, "usage.list_reports.response", {"requestId": request, "error": None}, message["type"])


@pytest.fixture
def site(tmp_path):
    daemon = UsageDaemon("example", features={"usageSources": True})
    try:
        (tmp_path / "local-credential").write_text("example")
        connector = PaseoConnector(home=tmp_path, endpoint=daemon.endpoint, timeout=0.5)
        session = daemon.add_agent()
        daemon.agents[session]["usageScopeKey"] = "example-scope"
        yield daemon, connector, session
    finally:
        daemon.stop()


def test_usage_updates_from_other_request_ids_do_not_change_the_gauge(site):
    daemon, connector, session = site
    now = datetime.fromisoformat("2026-01-01T10:10:00Z").timestamp()
    assert connector.usage_gauge(session, clock=lambda: now) == {
        "product": "claude", "remaining_percent": 65, "observed_at": "2026-01-01T10:09:00Z",
        "resets_at": "2026-01-01T11:00:00Z",
    }
    assert daemon.types() == ["fetch_agent_request", "usage.list_reports.request", "fetch_agent_request"]
    [request] = daemon.of_type("usage.list_reports.request")
    assert request["agentId"] == session and "forceRefresh" not in request


def test_optional_status_usage_connection_loss_does_not_retry(site):
    daemon, connector, session = site
    now = datetime.fromisoformat("2026-01-01T10:10:00Z").timestamp()
    with connector.shared():
        assert connector.snapshot(session)["exists"]
        daemon.drop_response["usage.list_reports.request"] = 1
        assert connector.usage_gauge(session, clock=lambda: now) is None

    assert len(daemon.of_type("usage.list_reports.request")) == 1
