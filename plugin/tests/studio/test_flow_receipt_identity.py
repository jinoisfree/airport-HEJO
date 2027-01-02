"""미확정 개발 흐름 명령은 최초 작업과 할당에만 속한다."""

import json
import sqlite3

import pytest

from hejo_app.studio.development import jobs as job_service
from hejo_app.studio.paseo import PaseoUnavailable
from test_autostart import allowance, auto, cut_after_saving, dev, entrusted, notices, ticks  # noqa: F401 (fixtures)
from test_development_flow import DEV, OTHER, START, WORKFLOW, create, denied
from test_development_flow import env as flow_env  # noqa: F401 (fixture)
from test_development_lead import ME, env  # noqa: F401 (fixture for auto)


CANCEL = "workflow.cancel-implementation-reservation"
BEGIN = "workflow.begin-development"
SELECT = "workflow.select-executor"
NEXT_WORKFLOW = "replacement-workflow"


def recorded(env, job):
    with sqlite3.connect(env.service.db_path) as db:
        commands = db.execute("SELECT commands FROM studio_jobs WHERE job_id=?", (job["job_id"],)).fetchone()[0]
    return json.loads(commands)


@pytest.mark.parametrize("action,method,options", [
    ("cancel_reservation", CANCEL, {}),
    ("begin_development", BEGIN, START),
])
@pytest.mark.parametrize("replace_workflow", [False, True])
def test_restarted_pending_request_stays_with_original_workflow(flow_env, action, method, options, replace_workflow):
    env = flow_env
    job = create(env)
    body = dict(command="flow", job_id=job["job_id"], revision=job["revision"], request_id="original-request",
                action=action, input=options)
    env.connector.replies[method] = PaseoUnavailable("응답 유실", code="timeout")
    denied(503, env.service.command, DEV, body)
    [first] = env.connector.calls(method)
    assert first["id"] == WORKFLOW
    if action == "begin_development":
        assert first["choice"]["requestId"] == body["request_id"]

    restarted = env.make()
    env.connector.replies[method] = {"ok": True, "detail": "예약 처리"}
    if replace_workflow:
        env.connector.raw["id"] = NEXT_WORKFLOW
    denied(403, restarted.command, OTHER, body)
    denied(409, restarted.command, DEV, dict(body, input=dict(options, scope="다른 요청")))
    assert env.connector.calls(method) == [first]

    if replace_workflow:
        denied(409, restarted.command, DEV, body)
        assert env.connector.calls(method) == [first]
    else:
        assert restarted.command(DEV, body)["result"] == {"ok": True, "detail": "예약 처리"}
        assert env.connector.calls(method) == [first, first]


def test_restarted_completed_request_returns_saved_result_without_using_new_workflow(flow_env):
    env = flow_env
    job = create(env)
    body = dict(command="flow", job_id=job["job_id"], revision=job["revision"], request_id="original-request",
                action="cancel_reservation", input={})
    env.connector.replies[CANCEL] = {"ok": True, "detail": "이전 예약 취소"}
    result = env.service.command(DEV, body)["result"]
    env.connector.raw["id"] = NEXT_WORKFLOW
    restarted = env.make()
    denied(403, restarted.command, OTHER, body)
    denied(409, restarted.command, DEV, dict(body, input={"reason": "변경"}))
    assert restarted.command(DEV, body)["result"] == result
    assert env.connector.calls(CANCEL) == [{"id": WORKFLOW}]


@pytest.mark.parametrize("action,method,options", [
    ("cancel_reservation", CANCEL, {}),
    ("select_executor", SELECT, {"provider": "codex", "model": "model-next", "thinking": "high"}),
])
@pytest.mark.parametrize("selection_change", [
    {"provider": "claude"}, {"model": "model-other"}, {"thinking": "low"}, {"error": "일시 조회 오류"},
])
def test_restarted_request_rechecks_the_executor_selection_before_an_agent_exists(flow_env, action, method, options,
                                                                                   selection_change):
    env = flow_env
    job = create(env)
    env.connector.raw["selection"] = {"stage": "ready", "provider": "codex", "model": "model-first", "thinking": "medium"}
    body = dict(command="flow", job_id=job["job_id"], revision=job["revision"], request_id="reserved",
                action=action, input=options)
    env.connector.replies[method] = PaseoUnavailable("응답 유실", code="timeout")
    denied(503, env.service.command, DEV, body)
    kept = recorded(env, job)

    env.connector.raw["selection"].update(selection_change)
    assert env.connector.raw["executeAgentId"] is None
    env.connector.replies[method] = {"ok": True, "detail": "예약 처리"}
    restarted = env.make()

    if "error" in selection_change:
        assert restarted.command(DEV, body)["result"]["ok"] is True
        assert env.connector.calls(method) == [dict(options, id=WORKFLOW)] * 2
    else:
        denied(409, restarted.command, DEV, body)
        assert recorded(env, job) == kept and env.connector.calls(method) == [dict(options, id=WORKFLOW)]


@pytest.mark.parametrize("changed", ["executor", "revision", "legacy"])
def test_pending_receipt_does_not_attach_to_a_new_assignment_or_backfill_missing_proof(flow_env, changed):
    env = flow_env
    job = create(env)
    body = dict(command="flow", job_id=job["job_id"], revision=job["revision"], request_id="retained",
                action="cancel_reservation", input={})
    env.connector.replies[CANCEL] = PaseoUnavailable("응답 유실", code="timeout")
    denied(503, env.service.command, DEV, body)
    if changed == "executor":
        env.connector.raw["executeAgentId"] = "ses_replacement"
    else:
        with sqlite3.connect(env.service.db_path) as db:
            if changed == "revision":
                db.execute("UPDATE studio_jobs SET revision=revision+1 WHERE job_id=?", (job["job_id"],))
            else:
                commands = recorded(env, job)
                commands["retained"].pop("binding")
                db.execute("UPDATE studio_jobs SET commands=? WHERE job_id=?", (json.dumps(commands), job["job_id"]))
    kept = recorded(env, job)
    env.connector.replies[CANCEL] = {"ok": True}
    denied(409, env.make().command, DEV, body)
    assert recorded(env, job) == kept and env.connector.calls(CANCEL) == [{"id": WORKFLOW}]


def test_first_flow_is_rechecked_after_the_receipt_is_saved(flow_env, monkeypatch):
    env = flow_env
    job = create(env)
    original = env.service._record

    def replaced(*args, **options):
        receipted = original(*args, **options)
        env.connector.raw["id"] = NEXT_WORKFLOW
        return receipted

    monkeypatch.setattr(env.service, "_record", replaced)
    body = dict(command="flow", job_id=job["job_id"], revision=job["revision"], request_id="retained",
                action="cancel_reservation", input={})
    denied(409, env.service.command, DEV, body)
    assert recorded(env, job)["retained"]["binding"]["workflow_id"] == WORKFLOW
    assert env.connector.calls(CANCEL) == []


@pytest.mark.parametrize("changed", ["workflow", "executor", "selection", "legacy"])
def test_a_saved_automatic_start_does_not_move_to_another_assignment(auto, changed):
    job = entrusted(auto)
    cut_after_saving(auto)
    saved = allowance(auto)["request"]
    if changed == "workflow":
        auto.connector.raw["id"] = NEXT_WORKFLOW
    elif changed == "executor":
        auto.connector.raw["executeAgentId"] = "ses_replacement"
    elif changed == "selection":
        auto.connector.raw["selection"] = {"stage": "ready", "provider": "codex", "model": "model-next", "thinking": "high"}
    else:
        saved.pop("binding")
        with auto.service._txn() as db:
            row = auto.service._row(db, ME.server_id, job_id=job["job_id"])
            decisions = dict(row["decisions"], autostart=dict(row["decisions"]["autostart"], request=saved))
            auto.service._update(db, row, decisions=decisions)

    ticks(auto)

    assert allowance(auto)["request"] == saved and "end" not in allowance(auto)
    assert auto.plugin.asked == [] and notices(auto) == []


def test_pending_flow_receipt_is_kept_when_completed_history_fills(flow_env, monkeypatch):
    env = flow_env
    monkeypatch.setattr(job_service, "_COMMAND_HISTORY", 2)
    job = create(env)
    body = dict(command="flow", job_id=job["job_id"], revision=job["revision"], request_id="retained",
                action="cancel_reservation", input={})
    env.connector.replies[CANCEL] = PaseoUnavailable("응답 유실", code="timeout")
    denied(503, env.service.command, DEV, body)
    for number in range(3):
        result = env.service.command(DEV, dict(body, request_id=f"done-{number}", revision=job["revision"],
                                                action="control", input={"action": "pause"}))
        job = result["job"]
    env.connector.raw["id"] = NEXT_WORKFLOW
    env.connector.replies[CANCEL] = {"ok": True}

    denied(409, env.make().command, DEV, body)

    assert recorded(env, job)["retained"]["binding"]["workflow_id"] == WORKFLOW
    assert env.connector.calls(CANCEL) == [{"id": WORKFLOW}]
