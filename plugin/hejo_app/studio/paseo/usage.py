"""Paseo의 에이전트별 공개 사용량 보고서에서 제품과 남은 한도만 읽는다."""

from datetime import datetime, timezone
from math import isclose
from time import monotonic


_PRODUCTS = frozenset({"claude", "codex"})
_MAX_AGE_SECONDS = 300  # Paseo 기본 보고서 캐시의 유효 시간
LOOKUP_BUDGET_SECONDS = 0.6


def _scope(agent, session):
    if not isinstance(agent, dict) or agent.get("id") != session:
        return None
    provider, scope = agent.get("provider"), agent.get("usageScopeKey")
    if isinstance(provider, str) and provider in _PRODUCTS and isinstance(scope, str) and scope:
        return provider, scope
    return None


def _instant(value):
    if not isinstance(value, str) or len(value) > 64:
        return None
    try:
        parsed = datetime.fromisoformat(value)
        return parsed.astimezone(timezone.utc) if parsed.tzinfo is not None else None
    except (ValueError, OverflowError):
        return None


def _percent(value):
    return type(value) in (int, float) and 0 <= value <= 100


def _remaining(window):
    used, remaining = window.get("usedPct"), window.get("remainingPct")
    if (used is not None and not _percent(used)) or (remaining is not None and not _percent(remaining)):
        return None
    if remaining is None:
        return 100 - used if used is not None else None
    if used is not None and not isclose(remaining + used, 100, rel_tol=0, abs_tol=1e-6):
        return None
    return remaining


def _observation(entry, provider):
    # 이 소스가 해당 에이전트 계정에 대해 낸 최신 성공 보고서만 취한다.
    if entry.get("refreshDeferred") is not None:
        return None
    instances = entry.get("providerInstances")
    if instances is not None:
        if not isinstance(instances, list) or not any(isinstance(r, dict) and r.get("id") == provider for r in instances):
            return None
    report = entry.get("report")
    if not isinstance(report, dict) or report.get("status") != "available":
        return None
    windows = report.get("windows")
    if not isinstance(windows, list) or not all(isinstance(window, dict) for window in windows):
        return None
    candidates = windows if len(windows) == 1 else [window for window in windows if window.get("summary") is True]
    if len(candidates) != 1:
        return None
    window = candidates[0]
    observed = _instant(report.get("observedAt", entry.get("successfulAt", entry.get("fetchedAt"))))
    resets = _instant(window.get("resetsAt"))
    remaining = _remaining(window)
    if observed is None or resets is None or remaining is None:
        return None
    return remaining, observed, resets


def read_gauge(conn, session, fetch_agent, clock, *, deadline=None):
    """한 세션의 공식 보고서를 읽는다. 계정 식별자와 보고서의 진단·금액은 반환하거나 기록하지 않는다.

    request의 on_message는 같은 requestId로 확인된 메시지만 넘긴다. 읽기 실패는 부른 쪽에서 응답 필드 생략으로 처리한다.
    """
    if conn.features.get("usageSources") is not True:
        return None
    if deadline is None:
        deadline = monotonic() + LOOKUP_BUDGET_SECONDS
    timeout = deadline - monotonic()
    if timeout <= 0:
        return None
    scope = _scope(fetch_agent(conn, session, timeout=timeout), session)
    if scope is None:
        return None
    provider, _ = scope
    report_count = 0
    observation = None

    def collect(kind, payload):
        nonlocal report_count, observation
        if kind != "usage.list_reports.update":
            return
        entry = payload.get("report")
        if isinstance(entry, dict) and entry.get("sourceId") == provider:
            report_count += 1
            if report_count == 1:
                observation = _observation(entry, provider)

    timeout = deadline - monotonic()
    if timeout <= 0:
        return None
    result = conn.request({"type": "usage.list_reports.request", "agentId": session},
                          "usage.list_reports.response", timeout=timeout, on_message=collect)
    if "error" not in result or result["error"] is not None or report_count != 1 or observation is None:
        return None
    timeout = deadline - monotonic()
    if timeout <= 0:
        return None
    current_scope = _scope(fetch_agent(conn, session, timeout=timeout), session)
    if current_scope != scope or monotonic() >= deadline:
        return None
    remaining, observed, resets = observation
    now = clock()
    if not 0 <= now - observed.timestamp() <= _MAX_AGE_SECONDS or resets.timestamp() <= now:
        return None
    return {"product": provider, "remaining_percent": remaining,
            "observed_at": observed.isoformat().replace("+00:00", "Z"),
            "resets_at": resets.isoformat().replace("+00:00", "Z")}
