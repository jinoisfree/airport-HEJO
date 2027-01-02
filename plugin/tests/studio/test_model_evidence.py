"""개발실 응답에서 모델 설정과 컨텍스트 사용량의 공개 경계를 검사한다."""

import pytest

from hejo_app.studio.development.flow import primary_execution
from hejo_app.studio.paseo import PaseoUnavailable
from hejo_app.studio.paseo.connector import usage_of
from test_development_flow import DEV, OTHER, create, denied, env, status  # noqa: F401


PRIVATE_USAGE = {"account": "user@example.com", "windows": [{"usedPercent": 25, "resetsAt": 1900000000}]}


def test_development_status_keeps_session_configuration_and_workflow_selection_separate(env, monkeypatch):
    job = create(env)
    plan = {"provider": "claude", "model": "next-model", "thinking": "high"}
    env.connector.raw["startChoice"] = {"method": "cross", "build": "single", "model": plan, "placement": "wait"}
    env.connector.raw["selection"] = dict(plan, stage="ready")
    env.connector.items = [
        {"kind": "assistant_message", "seq": 1, "actor": "child", "text": "보조 답변",
         "observedModel": {"provider": "claude", "model": "auxiliary-model", "thinking": "low"}},
        {"kind": "assistant_message", "seq": 2, "actor": "parent", "text": "최종 답변"},
    ]
    first = status(env, job)
    assert first["job"]["model"] == "model-example"
    assert first["job"]["reasoning"] == "medium"
    assert first["job"]["flow"]["start"]["choice"]["model"] == plan
    assert first["job"]["flow"]["selection"]["model"] == "next-model"
    assert [row["text"] for row in first["timeline"]] == ["보조 답변", "최종 답변"]
    assert "auxiliary-model" not in str(first)
    assert "execution" not in first["job"] and "usage_gauge" not in first["job"]

    monkeypatch.setattr(env.connector, "snapshot", lambda session: {"exists": True, "status": "idle"})
    second = status(env, job)
    assert second["job"]["flow"]["start"]["choice"]["model"] == plan
    assert second["timeline"] == first["timeline"]


def _snapshot(session, **changes):
    return {"exists": True, "status": "idle", "model": "configured-model", "reasoning": "high",
            "primary_turn_id": "turn-1", "primary_execution": {
                "session": session, "turn_id": "turn-1", "provider": "codex", "model": "observed-model",
                "source": "primary_turn", **changes}}


def test_status_displays_matching_primary_execution_with_unknown_reasoning(env, monkeypatch):
    job = create(env)
    monkeypatch.setattr(env.connector, "snapshot", _snapshot)
    shown = status(env, job)["job"]
    assert shown["execution"] == {"provider": "codex", "model": "observed-model", "reasoning": None,
                                  "source": "primary_turn"}
    assert shown["model"] == "configured-model" and shown["reasoning"] == "high"


@pytest.mark.parametrize("changes", [
    {"source": "auxiliary"}, {"session": "different-session"}, {"turn_id": "previous-turn"},
    {"model": ""}, {"model": "user@example.com"}, {"model": "/private/setting"}, {"provider": None},
])
def test_primary_execution_needs_matching_turn_and_session_public_evidence(changes):
    snapshot = _snapshot("session-example")
    snapshot["primary_execution"].update(changes)
    assert primary_execution(snapshot, session="session-example") is None


def test_only_authorized_status_reads_usage_and_failed_read_omits_it(env, monkeypatch):
    job = create(env)
    calls = []
    gauge = {"product": "codex", "remaining_percent": 75, "observed_at": "2026-01-01T00:00:00Z",
             "resets_at": "2026-01-01T05:00:00Z"}

    def read(session, *, clock):
        calls.append(session)
        if len(calls) > 1:
            raise PaseoUnavailable("조회 실패")
        return gauge

    monkeypatch.setattr(env.connector, "usage_gauge", read, raising=False)
    request = {"command": "status", "job_id": job["job_id"]}
    denied(403, env.service.command, OTHER, request)
    assert not calls
    shown = status(env, job)["job"]
    assert shown["usage_gauge"] == gauge
    assert shown["usage"] == {"used": 25000, "max": 200000}
    assert "usage_gauge" not in status(env, job)["job"]
    assert calls == [job["session"], job["session"]]


def test_development_options_do_not_turn_private_usage_into_public_quota(env):
    job = create(env)
    env.connector.replies["workflow.models"] = {
        "models": [{"id": "candidate", "label": "다음 모델", "usage": PRIVATE_USAGE}],
        "usage": PRIVATE_USAGE,
    }
    request = {"command": "flow_options", "job_id": job["job_id"], "what": "models", "provider": "codex"}
    assert env.service.command(DEV, request) == {"options": {"models": [
        {"id": "candidate", "label": "다음 모델", "is_default": False, "thinking": []},
    ], "error": None}}
    denied(403, env.service.command, OTHER, request)
    assert env.connector.calls("workflow.models") == [{"provider": "codex"}]
    assert env.connector.calls("workflow.begin-development") == []


@pytest.mark.parametrize("context,expected", [
    ({}, None),
    ({"contextWindowUsedTokens": -1, "contextWindowMaxTokens": 200}, None),
    ({"contextWindowUsedTokens": 50, "contextWindowMaxTokens": 200}, {"used": 50, "max": 200}),
])
def test_context_usage_ignores_quota_even_when_context_is_valid(context, expected):
    assert usage_of(dict(context, usage=PRIVATE_USAGE)) == expected
