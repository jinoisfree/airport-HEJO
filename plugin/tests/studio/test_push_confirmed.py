"""푸시 완료의 근거가 서버가 원격에서 확인한 기록 하나인지(계약 6절 **푸시 완료**).

옛 행은 0.8.18의 jobs.py가 실제로 남기는 모양이다: 보내기 전에 적는 last_push, 원격에 없음을 확인하고 push_state만 비운 행, 흐름의
보고만 믿고 완료로 적은 행. 그 판에는 확인 기록이 없다.
"""

import json
import os
import sqlite3
from types import SimpleNamespace

import pytest

from hejo_app.studio.development import remote
from test_development_flow import (  # noqa: F401 (env는 fixture)
    DEV, LANDED, PUSH_ID, WORKFLOW, approve, built, by_hejo, by_paseo_app, by_terminal, counted, create, disconnect, env, git,
    pushed, reported, run, said_pushed, send_commit, shown_push, status, stored, watch,
)

NONE = "없음"
MANAGED = dict(workflow_id=WORKFLOW, id=PUSH_ID, epoch=1)
HOUR = 3600
# 같은 커밋이지만 이 작업의 대상이 아닌 곳.
ELSEWHERE = [dict(branch="release"), dict(remote="upstream"), dict(repository="/tmp/example-other-copy")]
PLACES = ["other_branch", "other_remote", "other_repository"]


def row(env, job):
    with sqlite3.connect(env.service.db_path) as db:
        db.row_factory = sqlite3.Row
        return dict(db.execute("SELECT * FROM studio_jobs WHERE job_id=?", (job["job_id"],)).fetchone())


def left(env, job, **values):
    """옛 서버가 남긴 행으로 바꾸고, 새 서비스로 다시 연다."""
    values = {k: json.dumps(v) if isinstance(v, dict) else v for k, v in values.items()}
    with sqlite3.connect(env.service.db_path) as db:
        db.execute(f"UPDATE studio_jobs SET {','.join(f'{k}=?' for k in values)} WHERE job_id=?",
                   (*values.values(), job["job_id"]))
    env.service = env.make()


def sent(env, head, **more):
    """HEJO가 보내기 전에 적는 기록."""
    return dict(dict(approval_id="apr_old", remote="origin", branch="main", commit=head, base=env.base), **more)


def reported_by_flow(env, head):
    """흐름의 보고만 믿고 적은 기록(0.8.18의 _absorb)."""
    return dict(managed=MANAGED, commit=head, external=True)


def finished(last):
    return dict(state="completed", completed=1, push_state="pushed", approval=None, last_push=last)


def reopened(last):
    return dict(state="active", completed=0, push_state=None, approval=None, last_push=last, decisions={"reopened": 1})


def outcome(env):
    [item] = env.service.lead_history(DEV.server_id)["items"]
    return item["outcome"]


# ---- 옛 서버가 남긴 행 ----

@pytest.mark.parametrize("target", [{}, *ELSEWHERE], ids=["same_target", *PLACES])
@pytest.mark.parametrize("more", [{}, dict(managed=MANAGED)], ids=["sent_by_server", "sent_by_flow"])
def test_a_push_the_old_server_found_unsent_is_not_pushed(env, target, more):
    """보내기 전에 적은 커밋이 원격에 없어 push_state만 비운 행이다. 보내려 한 기록은 완료의 근거가 아니다."""
    job = create(env)
    head = built(env)
    env.connector.raw["pushTargets"][0].update(target)
    left(env, job, push_state=None, last_push=sent(env, head, **more))
    back = disconnect(env)
    assert pushed(env, job) == NONE                                    # 원격을 읽지 않았다
    watch(env, 2)
    assert pushed(env, job) == NONE and stored(env, job)["state"] == "active"
    back()
    env.clock[0] += 300
    watch(env, 2)
    assert pushed(env, job) == NONE and stored(env, job)["state"] == "active"      # 원격에 없다
    send_commit(reported(env.repo, head)[0])                           # 그 뒤 사용자가 서버에서 직접 올렸다
    watch(env)
    assert pushed(env, job) == (NONE if target else True)
    assert stored(env, job)["state"] == ("active" if target else "completed")


@pytest.mark.parametrize("last", [reported_by_flow, sent], ids=["said_by_flow", "sent_by_hejo"])
def test_an_old_completion_is_pushed_only_after_the_remote_is_read(env, last):
    """옛 판의 완료는 완료로 남지만, 원격에서 확인하기 전에는 푸시 완료가 아니다. 확인되면 조용히 푸시 완료가 된다."""
    job = create(env)
    said_pushed(env)
    head = env.connector.raw["pushTargets"][0]["commit"]
    left(env, job, **finished(last(env, head)))
    assert pushed(env, job) == NONE and outcome(env) == "completed"
    before, shown = row(env, job), status(env, job)["job"]
    assert (shown["state"], shown["completed"], shown["flow"]) == ("completed", True, None)
    assert shown["capabilities"] == LANDED                             # 결과를 확인하는 중으로 보이지 않고 막힌 명령도 없다
    for _ in range(3):
        env.clock[0] += HOUR
        env.service.tick()
        assert pushed(env, job) == NONE and outcome(env) == "completed"            # 원격에 없다
    send_commit(reported(env.repo, head)[0])
    assert pushed(env, job) == NONE                                    # 조회는 원격을 읽지 않는다
    env.clock[0] += HOUR
    env.service.tick()
    assert pushed(env, job) is True and outcome(env) == "pushed"
    after = row(env, job)
    assert {k for k in after if after[k] != before[k]} == {"landed"}   # 다시 알리지도, 명령의 revision을 올리지도 않는다


def test_an_old_completion_stays_only_completed_while_the_remote_cannot_be_read(env):
    job = create(env)
    head = built(env)
    send_commit(reported(env.repo, head)[0])
    left(env, job, **finished(reported_by_flow(env, head)))
    back = disconnect(env)
    watch(env, 3)
    assert pushed(env, job) == NONE and status(env, job)["job"]["state"] == "completed"
    back()
    env.clock[0] += HOUR
    env.service.tick()
    assert pushed(env, job) is True


@pytest.mark.parametrize("last", [
    None, dict(managed=MANAGED, external=True), lambda env, head: sent(env, head, remote="upstream"),
    lambda env, head: sent(env, env.base),
], ids=["no_record", "no_commit", "other_remote", "nothing_new"])
def test_an_old_completion_without_a_sure_target_is_never_pushed(env, last):
    job = create(env)
    head = built(env)
    send_commit(reported(env.repo, head)[0])
    left(env, job, **finished(last(env, head) if callable(last) else last))
    for _ in range(3):
        env.clock[0] += HOUR
        env.service.tick()
    assert pushed(env, job) == NONE and status(env, job)["job"]["state"] == "completed"


@pytest.mark.parametrize("busy", [False, True], ids=["resting", "running"])
def test_an_old_job_opened_again_is_not_finished_again_by_the_same_commit(env, busy):
    """옛 판에서 끝내고 다시 연 작업이다. 확인하면 푸시 완료로 보이되, 사용자가 다시 연 작업을 서버가 도로 끝내지 않는다."""
    job = create(env)
    said_pushed(env)
    head = env.connector.raw["pushTargets"][0]["commit"]
    env.connector.status = "running" if busy else "idle"
    left(env, job, **reopened(reported_by_flow(env, head)))
    assert pushed(env, job) == NONE
    watch(env, 2)
    assert pushed(env, job) == NONE                                    # 흐름은 올렸다고 하지만 원격에 없다
    assert set(status(env, job)["job"]["capabilities"]) >= (
        {"archive", "message", "cancel"} | (set() if busy else {"prepare_push", "complete"}))      # 벗어날 길은 그대로다
    send_commit(reported(env.repo, head)[0])
    watch(env)
    assert pushed(env, job) is True
    watch(env, 2)
    assert (stored(env, job)["state"], stored(env, job)["revision"]) == ("active", job["revision"])
    env.connector.raw["pushTargets"][0].update(branch="release")
    assert pushed(env, job) == NONE


# ---- 확인한 대상 전체 ----

@pytest.mark.parametrize("push", [by_hejo, by_paseo_app, by_terminal])
@pytest.mark.parametrize("target", [{}, *ELSEWHERE], ids=["same_target", *PLACES])
def test_a_job_opened_again_is_pushed_only_for_the_whole_confirmed_target(env, push, target):
    """같은 커밋이라도 다른 브랜치·원격·저장소의 대상이면 확인한 푸시가 아니다. 원격의 그 브랜치에 있어도 그렇다."""
    job, head, record = shown_push(env)
    push(env, record)
    watch(env)
    assert pushed(env, job) is True
    run(env, status(env, job)["job"], "reopen", "r1")
    env.connector.raw["pushTargets"] = [dict(reported(env.repo, head)[0], **target)]
    assert pushed(env, job) == (NONE if target else True)
    send_commit(dict(reported(env.repo, head)[0], branch="release"))
    watch(env, 2)
    env.service = env.make()
    assert pushed(env, job) == (NONE if target else True) and stored(env, job)["state"] == "active"
    env.connector.raw["pushTargets"] = reported(env.repo, head)
    assert pushed(env, job) is True


def test_the_same_commit_in_another_checkout_is_confirmed_anew(env, tmp_path):
    """대상 정책의 작업 사본이 바뀌었다. 흐름과 정책이 서로 맞아도 확인한 저장소가 아니므로 원격을 새로 읽은 뒤에만 푸시 완료다."""
    job, head, record = shown_push(env)
    by_hejo(env, record)
    first, copy = env.targets["tool"], tmp_path / "work" / "copy"
    git(env.repo, "clone", "-q", str(env.bare), str(copy))
    env.targets["tool"] = SimpleNamespace(**dict(vars(first), checkout=str(copy)))
    assert pushed(env, job) is True                                    # 이미 끝난 작업의 완료는 그대로다
    run(env, status(env, job)["job"], "reopen", "r1")
    assert pushed(env, job) == NONE                                    # 흐름은 아직 옛 사본을 보고한다
    env.connector.raw["pushTargets"] = reported(copy, head)
    assert pushed(env, job) == NONE
    watch(env)
    assert pushed(env, job) is True and stored(env, job)["state"] == "active"
    env.targets.clear()
    assert pushed(env, job) == NONE                                    # 대상을 알 수 없다


def test_a_newer_unconfirmed_completion_does_not_borrow_an_older_confirmation(env):
    """새 판이 확인한 뒤 옛 서버로 되돌린 동안, 옛 서버가 원격을 읽지 않고 다음 커밋으로 끝냈다."""
    job, head, record = shown_push(env)
    by_hejo(env, record)
    assert pushed(env, job) is True
    newer = built(env, "print('more')\n")
    left(env, job, last_push=reported_by_flow(env, newer))
    assert pushed(env, job) == NONE and outcome(env) == "completed"
    env.service.tick()
    assert pushed(env, job) == NONE
    send_commit(reported(env.repo, newer)[0])
    env.clock[0] += HOUR
    env.service.tick()
    assert pushed(env, job) is True


@pytest.mark.parametrize("push", [by_hejo, by_paseo_app, by_terminal])
def test_the_confirmation_names_the_whole_target_and_no_path(env, push):
    job, head, record = shown_push(env)
    push(env, record)
    if push is not by_hejo:
        assert row(env, job)["landed"] is None                         # 올라갔어도 아직 원격을 읽지 않았다
        watch(env)
    kept = json.loads(row(env, job)["landed"])
    assert set(kept) == {"target", "repository", "remote", "branch", "commit"}
    assert (kept["target"], kept["remote"], kept["branch"], kept["commit"]) == ("tool", "origin", "main", head)
    assert str(env.repo) not in json.dumps(kept) and os.path.realpath(env.repo) not in json.dumps(kept)
    shown = json.dumps([status(env, job), env.service.command(DEV, dict(command="list", developer="dev"))])
    assert kept["repository"] not in shown


def test_a_released_push_leaves_no_confirmation(env):
    job, head, record = shown_push(env)

    def refused(payload):
        env.connector.raw["managedPush"]["state"] = "failed"
        return env.connector.raw["managedPush"]

    env.connector.replies["workflow.push-execute"] = refused
    env.connector.replies["workflow.push-recheck"] = lambda _: env.connector.raw["managedPush"]
    assert approve(env, record)["push"] == {"state": "unknown", "commit": head}
    assert row(env, job)["landed"] is None and pushed(env, job) == NONE
    watch(env)
    after = row(env, job)
    assert (after["push_state"], after["last_push"], after["landed"]) == (None, None, None) and pushed(env, job) == NONE


# ---- 손으로 끝낸 작업 ----

def test_a_job_finished_by_hand_is_never_looked_up_on_the_remote(env, monkeypatch):
    """커밋이 원격에 있어도 손으로 끝낸 작업은 완료일 뿐이다."""
    job = create(env)
    said_pushed(env)
    send_commit(*env.connector.raw["pushTargets"])
    run(env, job, "complete", "c1")
    reads = counted(monkeypatch)
    for _ in range(3):
        env.clock[0] += HOUR
        env.service.tick()
    assert reads == [] and pushed(env, job) == NONE and outcome(env) == "completed"


def test_a_job_opened_again_and_finished_by_hand_is_not_pushed(env):
    job, _, record = shown_push(env)
    by_hejo(env, record)
    again = run(env, status(env, job)["job"], "reopen", "r1")["job"]
    assert again["pushed"] is True
    run(env, again, "complete", "c1")
    env.clock[0] += HOUR
    env.service.tick()
    assert pushed(env, job) == NONE and outcome(env) == "completed"


# ---- 감시의 몫 ----

def test_old_completions_are_confirmed_one_a_cycle_and_after_the_waiting_jobs(env, monkeypatch):
    """원격은 한 주기에 하나만 읽고, 푸시를 기다리는 작업이 먼저다. 조회는 읽지 않는다."""
    old = []
    for n in range(2):
        env.clock[0] += 1
        old.append(create(env, request_id=f"req_old_{n}"))
    head = built(env)
    send_commit(reported(env.repo, head)[0])
    for job in old:
        left(env, job, **finished(reported_by_flow(env, head)))
    env.clock[0] += 1
    waiting = create(env, request_id="req_waiting")
    newer = built(env, "print('more')\n")
    reads = counted(monkeypatch)

    def shown():
        return [status(env, job)["job"].get("pushed", NONE) for job in old]

    assert shown() == [NONE, NONE] and reads == []
    env.service.tick()
    assert [c for c, _ in reads] == [newer]
    env.service.tick()
    assert reads[1:] == [(head, {"timeout": 10.0})] and shown() == [NONE, True]    # 최근 것부터
    env.service.tick()
    assert len(reads) == 3 and shown() == [True, True]
    env.service.tick()
    assert len(reads) == 3 and stored(env, waiting)["state"] == "active"           # 확인한 작업은 더 보지 않는다


def test_an_old_completion_missing_on_the_remote_is_read_again_only_hourly(env, monkeypatch):
    job = create(env)
    head = built(env)
    left(env, job, **finished(reported_by_flow(env, head)))
    reads = counted(monkeypatch)
    for step, count in ((0, 1), (60, 1), (HOUR - 61, 1), (1, 2), (1, 2)):
        env.clock[0] += step
        env.service.tick()
        assert len(reads) == count
    assert pushed(env, job) == NONE


def test_an_unreadable_remote_rests_for_old_completions_too(env, monkeypatch):
    for n in range(3):
        env.clock[0] += 1
        left(env, create(env, request_id=f"req_{n}"), **finished(None))
    head = built(env)
    with sqlite3.connect(env.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET last_push=?", (json.dumps(reported_by_flow(env, head)),))
    disconnect(env)
    reads = counted(monkeypatch)
    env.service.tick()
    env.clock[0] += 299
    env.service.tick()
    assert len(reads) == 1
    env.clock[0] += 1
    env.service.tick()
    assert len(reads) == 2


def test_an_old_completion_the_user_opens_while_it_is_read_is_left_alone(env, monkeypatch):
    """원격을 읽는 사이 사용자가 다시 열었다. 읽은 결과를 바뀐 행에 적지 않는다."""
    job = create(env)
    head = built(env)
    send_commit(reported(env.repo, head)[0])
    left(env, job, **finished(reported_by_flow(env, head)))
    contains = remote.contains

    def opened(*args, **options):
        found = contains(*args, **options)
        if stored(env, job)["state"] == "completed":
            run(env, status(env, job)["job"], "reopen", "r1")
        return found

    monkeypatch.setattr(remote, "contains", opened)
    env.service.tick()
    assert row(env, job)["landed"] is None and stored(env, job)["state"] == "active"
