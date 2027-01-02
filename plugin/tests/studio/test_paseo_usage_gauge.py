"""Paseo 공개 사용량 응답을 제품별 잔여 한도로 제한한다."""

from datetime import datetime

import pytest

from hejo_app.studio.paseo import usage
from hejo_app.studio.paseo.usage import read_gauge


NOW = datetime.fromisoformat("2026-01-01T10:10:00Z").timestamp()
SESSION = "session-example"


def report(product="codex", *, used=25, remaining=None, fetched="2026-01-01T10:09:00Z",
           resets="2026-01-01T20:00:00+09:00", **changes):
    return {"id": "account-report", "sourceId": product, "fetchedAt": fetched,
            "account": {"label": "user@example.com"},
            "providerInstances": [{"id": product, "label": "표시 이름"}],
            "report": {"status": "available", "planLabel": "예시 요금제",
                       "windows": [{"id": "rolling", "usedPct": used, "remainingPct": remaining, "resetsAt": resets}],
                       "balances": [{"label": "예시 금액", "unit": "usd", "value": 4}]}, **changes}


class Connection:
    def __init__(self, entries, *, provider="codex", supported=True, error=None, new_scope="scope-one"):
        self.entries = entries
        self.features = {"usageSources": supported}
        self.error = error
        self.lookups = []
        self.requests = []
        self.provider = provider
        self.new_scope = new_scope

    def request(self, body, response_kind, *, timeout, on_message):
        self.requests.append((body, response_kind))
        for entry in self.entries:
            on_message("usage.list_reports.update", {"report": entry})
        return {"error": self.error}

    def agent(self, conn, session, *, timeout):
        assert conn is self
        self.lookups.append(session)
        return {"id": session, "provider": self.provider,
                "usageScopeKey": "scope-one" if len(self.lookups) == 1 else self.new_scope}

    def read(self):
        return read_gauge(self, SESSION, self.agent, lambda: NOW)


@pytest.mark.parametrize("product,used,expected", [("codex", 25, 75), ("claude", 0, 100), ("codex", 100, 0)])
def test_reads_matching_provider_account_once_without_refresh_or_private_fields(product, used, expected):
    other = "claude" if product == "codex" else "codex"
    port = Connection([report(other, used=50), report(product, used=used)], provider=product)
    assert port.read() == {"product": product, "remaining_percent": expected,
                           "observed_at": "2026-01-01T10:09:00Z", "resets_at": "2026-01-01T11:00:00Z"}
    assert port.lookups == [SESSION, SESSION]
    assert port.requests == [({"type": "usage.list_reports.request", "agentId": SESSION}, "usage.list_reports.response")]


def test_unique_provider_summary_window_wins_over_other_windows():
    entry = report(remaining=75)
    window = entry["report"]["windows"][0]
    window["summary"] = True
    entry["report"]["windows"].append(dict(window, id="weekly", summary=False, usedPct=50, remainingPct=50))
    assert Connection([entry]).read()["remaining_percent"] == 75
    window.pop("summary")
    assert Connection([entry]).read() is None


@pytest.mark.parametrize("entry", [
    report(used=True), report(used=-1), report(used=101), report(used=float("nan")),
    report(remaining=80), report(used=None), report(resets="2026-01-01T10:10:00Z"),
    report(fetched="2026-01-01T10:04:59Z"), report(fetched="2026-01-01T10:10:01Z"),
    report(fetched="2026-01-01T10:09:00"), report(refreshDeferred={"reason": "지연"}),
    dict(report(), providerInstances=[{"id": "claude"}]),
    dict(report(), report={"status": "error", "error": "조회 실패"}),
    dict(report(), report={"status": "not_fetched"}),
    dict(report(), report={"status": "unavailable"}),
])
def test_stale_missing_conflicting_and_failed_values_do_not_become_a_gauge(entry):
    assert Connection([entry]).read() is None


def test_previous_observation_time_is_not_replaced_by_later_fetch_time():
    entry = report()
    entry["report"]["observedAt"] = "2026-01-01T10:01:00Z"
    assert Connection([entry]).read() is None


def test_ambiguous_account_replaced_scope_unsupported_feature_and_final_error_are_omitted():
    assert Connection([report(), report()]).read() is None
    assert Connection([report()], new_scope="scope-two").read() is None
    assert Connection([report()], error="조회 실패").read() is None
    unsupported = Connection([report()], supported=False)
    assert unsupported.read() is None
    assert unsupported.lookups == [] and unsupported.requests == []


@pytest.mark.parametrize("steps,outgoing,shown", [
    ([0.20, 0.25, 0.10], [0.60, 0.40, 0.15], True),
    ([0.45, 0.20], [0.60, 0.15], False),
    ([0.20, 0.25, 0.20], [0.60, 0.40, 0.15], False),
])
def test_all_three_rpc_steps_share_one_deadline(monkeypatch, steps, outgoing, shown):
    elapsed, asked = [0.0], []
    monkeypatch.setattr(usage, "monotonic", lambda: elapsed[0])

    def spend(timeout):
        elapsed[0] += steps[len(asked)]
        asked.append(timeout)

    class TimedConnection(Connection):
        def request(self, body, response_kind, *, timeout, on_message):
            spend(timeout)
            return super().request(body, response_kind, timeout=timeout, on_message=on_message)

        def agent(self, conn, session, *, timeout):
            spend(timeout)
            return super().agent(conn, session, timeout=timeout)

    port = TimedConnection([report()])
    assert (port.read() is not None) == shown
    assert asked == pytest.approx(outgoing)
