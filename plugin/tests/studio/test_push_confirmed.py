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
    DEV, LANDED, PUSH_ID, WORKFLOW, approve, built, by_hejo, by_paseo_app, by_terminal, commit, counted, create, disconnect, env,
    git, landed, pushed, reported, reported_in_session, review, run, said_pushed, send_commit, shown_push, status, stored, watch,
)
from test_push_destination import move, twin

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
@pytest.mark.parametrize("opened", [{}, dict(decisions={"reopened": 1})], ids=["never_opened", "opened_again"])
def test_a_push_the_old_server_found_unsent_is_not_pushed(env, target, more, opened):
    """보내기 전에 적은 커밋이 원격에 없어 push_state만 비운 행이다. 보내려 한 기록은 완료의 근거가 아니다. 다시 연 작업에서도
    나중에 실제로 올라가면 끝난다."""
    job = create(env)
    head = built(env)
    env.connector.raw["pushTargets"][0].update(target)
    left(env, job, push_state=None, last_push=sent(env, head, **more), **opened)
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
    assert set(kept) == {"target", "repository", "remote", "address_sha256", "branch", "commit"}
    assert (kept["target"], kept["remote"], kept["branch"], kept["commit"]) == ("tool", "origin", "main", head)
    assert kept["address_sha256"] == remote.fingerprint(str(env.bare))
    assert str(env.repo) not in json.dumps(kept) and os.path.realpath(env.repo) not in json.dumps(kept)
    shown = json.dumps([status(env, job), env.service.command(DEV, dict(command="list", developer="dev"))])
    assert kept["repository"] not in shown and kept["address_sha256"] not in shown
    assert json.loads(row(env, job)["last_push"]).get("address_sha256") == (kept["address_sha256"] if push is by_hejo else None)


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


# ---- 확인한 원격 주소 ----
# env.bare가 승인한 저장소 A이고, 다른 저장소 B는 A의 사본이다. 작업 사본은 그대로이고 origin이 가리키는 곳만 바뀐다.

def other_repository(env, head=None):
    """A와 기록이 같은 다른 저장소 B. head를 주면 그 커밋이 이미 있다."""
    other = twin(env.bare)
    if head is not None:
        git(env.repo, "push", "-q", str(other), f"{head}:refs/heads/main")
    return other


def by_server(env):
    """흐름이 없는 작업의 커밋. 서버가 직접 보낸다."""
    env.connector.plugin = "missing"
    return commit(env.repo, "src/tool.py", "print('local')\n")


def failing(env, then=lambda: None):
    """보내는 명령이 원격에 아무것도 올리지 못하고 실패한다. 실패하는 순간 then을 부른다."""
    def lost(_):
        then()
        raise TimeoutError("lost")

    env.connector.replies["workflow.push-execute"] = env.service.pusher = lost


def moved_before_reading(env, monkeypatch, other):
    """서버가 원격을 읽는 명령을 돌리기 바로 앞에서 origin이 바뀐다."""
    real = remote.run

    def moving(checkout, *args, **options):
        if "fetch" in args:
            move(env.repo, other)
        return real(checkout, *args, **options)

    monkeypatch.setattr(remote, "run", moving)


def settled(env, job):
    return stored(env, job)["state"], stored(env, job)["push_state"], pushed(env, job)


UNSETTLED = ("active", "unknown", NONE)


@pytest.mark.parametrize("made", [built, by_server])
def test_a_failed_push_is_not_confirmed_in_another_repository(env, made):
    """A로 보내다 실패한 뒤 확인하기 전에 origin이 B로 바뀌었다. B에는 같은 커밋이 이미 있다."""
    job, head = create(env), made(env)
    record = review(env, job)["push"]["approval"]
    other = other_repository(env, head)
    failing(env, lambda: move(env.repo, other))
    answer = approve(env, record)["push"]
    assert (landed(env.bare), landed(other)) == (env.base, head)       # 승인한 A에는 올라가지 않았다
    assert (answer["state"], *settled(env, job)) == ("unknown", *UNSETTLED)
    watch(env, 3)
    env.service = env.make()
    watch(env, 2)
    assert settled(env, job) == UNSETTLED
    move(env.repo, env.bare)
    env.clock[0] += 300
    env.service.tick()
    assert settled(env, job) == ("active", None, NONE)                 # A에 없는 것을 확인했으니 새로 승인받게 푼다
    git(env.repo, "push", "-q", str(env.bare), f"{head}:refs/heads/main")
    watch(env)
    assert stored(env, job)["state"] == ("completed" if made is built else "active")   # 흐름이 없으면 올릴 커밋을 모른다


@pytest.mark.parametrize("made", [built, by_server])
def test_an_unknown_push_is_not_confirmed_in_another_repository_after_a_restart(env, made):
    """A로 보낸 결과를 모르는 채 서버가 다시 시작됐고 그동안 origin이 B로 바뀌었다."""
    job, head = create(env), made(env)
    record = review(env, job)["push"]["approval"]
    failing(env)
    assert approve(env, record)["push"]["state"] == "unknown"
    env.service = env.make()
    move(env.repo, other_repository(env, head))
    watch(env, 3)
    assert settled(env, job) == UNSETTLED
    git(env.repo, "push", "-q", str(env.bare), f"{head}:refs/heads/main")          # 늦게 A에 도착했다
    watch(env, 2)
    assert settled(env, job) == UNSETTLED                              # 지금은 A를 읽지 않으므로 아직 모른다
    move(env.repo, env.bare)
    env.clock[0] += 300
    env.service.tick()
    assert settled(env, job) == ("completed", "pushed", True)


@pytest.mark.parametrize("there", [False, True], ids=["missing_there", "also_there"])
@pytest.mark.parametrize("back", [False, True], ids=["a_to_b", "b_to_a"])
def test_a_job_opened_again_is_not_pushed_once_origin_is_another_repository(env, back, there):
    """한 저장소에서 확인한 뒤 다시 열었고 origin의 주소만 바뀌었다. 원격 이름·브랜치·커밋·작업 사본은 그대로다."""
    job, head = create(env), built(env)
    first, second = (env.bare, other_repository(env))[::-1 if back else 1]
    move(env.repo, first)
    send_commit(*env.connector.raw["pushTargets"])
    watch(env)
    assert settled(env, job) == ("completed", "pushed", True)
    revision = run(env, status(env, job)["job"], "reopen", "r1")["job"]["revision"]
    assert pushed(env, job) is True
    if there:
        git(env.repo, "push", "-q", str(second), f"{head}:refs/heads/main")
    move(env.repo, second)
    assert pushed(env, job) == NONE                                    # 새 저장소는 아직 읽지 않았다
    watch(env, 2)
    assert pushed(env, job) == (True if there else NONE)
    move(env.repo, first)
    assert pushed(env, job) == (NONE if there else True)               # 기록은 마지막에 확인한 저장소 하나다
    watch(env)
    assert pushed(env, job) is True
    assert (stored(env, job)["state"], stored(env, job)["revision"]) == ("active", revision)


def test_a_finished_push_stays_confirmed_when_origin_moves_later(env):
    """완료는 그때 확인한 사실이다. 다시 열지 않은 작업은 나중에 origin이 바뀌어도 그대로다."""
    job, _, record = shown_push(env)
    by_hejo(env, record)
    before = row(env, job)
    move(env.repo, other_repository(env))
    for _ in range(3):
        env.clock[0] += HOUR
        env.service.tick()
    assert pushed(env, job) is True and outcome(env) == "pushed"
    assert all(row(env, job)[k] == before[k] for k in ("state", "push_state", "last_push", "landed", "revision"))


@pytest.mark.parametrize("made", [built, by_server])
def test_origin_moved_between_the_address_check_and_the_read_after_sending(env, monkeypatch, made):
    """보낸 뒤 주소를 A로 확인했는데, 원격을 읽는 명령이 돌기 바로 앞에서 origin이 B로 바뀌었다."""
    job, head = create(env), made(env)
    record = review(env, job)["push"]["approval"]
    other = other_repository(env, head)
    failing(env, lambda: moved_before_reading(env, monkeypatch, other))
    answer = approve(env, record)["push"]
    assert landed(env.bare) == env.base
    assert (answer["state"], *settled(env, job)) == ("unknown", *UNSETTLED)


def test_origin_moved_between_the_address_check_and_the_read_of_the_watch(env, monkeypatch):
    """감시가 A를 읽기로 했으면 B에 있는 커밋으로 끝내지 않는다. B는 다음에 B로 읽어 확인한다."""
    job, head = create(env), built(env)
    other = other_repository(env, head)
    moved_before_reading(env, monkeypatch, other)
    watch(env)
    assert settled(env, job) == ("active", None, NONE)
    watch(env)
    assert settled(env, job) == ("completed", "pushed", True)
    assert json.loads(row(env, job)["landed"])["address_sha256"] == remote.fingerprint(str(other))


def overtaken(env, monkeypatch, job, other, back):
    """완료 확인이 원격을 가져온 뒤 커밋을 확인하기 바로 앞에서 origin이 other로 바뀌고, 다른 푸시 검사(_review)가 그곳을 읽어 같은 추적
    참조를 덮는다. 두 조회는 모두 실제 git이고 끼어드는 자리만 정한다. back이면 검사 뒤에 origin을 돌려놓는다. 검사가 추적 참조에 남긴
    커밋을 준다."""
    real, seen, service = remote.run, [], env.service

    def between(checkout, *args, **options):
        done = real(checkout, *args, **options)
        if "fetch" in args and not seen:
            seen.append(None)                                          # 검사의 가져오기에는 끼어들지 않는다
            first = remote.source(str(env.repo))
            move(env.repo, other)
            with service._txn() as db:
                current = service._row(db, DEV.server_id, job_id=job["job_id"])
            service._review(current, service._push_flow(current), service._targets())
            seen[0] = git(env.repo, "rev-parse", "refs/remotes/origin/main")
            if back:
                move(env.repo, first)
        return done

    monkeypatch.setattr(remote, "run", between)
    return seen


@pytest.mark.parametrize("back", [False, True], ids=["left_at_b", "back_at_a"])
@pytest.mark.parametrize("made", [built, by_server])
def test_another_check_between_the_read_and_the_verdict_after_sending(env, monkeypatch, made, back):
    """A로 보내다 실패했다. 완료 확인이 A를 가져온 뒤 커밋을 확인하기 전에 다른 푸시 검사가 B를 읽었고 B에는 그 커밋이 있다."""
    job, head = create(env), made(env)
    record = review(env, job)["push"]["approval"]
    other, seen = other_repository(env, head), []
    failing(env, lambda: seen.append(overtaken(env, monkeypatch, job, other, back)))
    answer = approve(env, record)["push"]
    assert seen == [[head]] and landed(env.bare) == env.base           # 끼어든 검사가 B에서 읽은 커밋이고, A에는 없다
    assert (answer["state"], *settled(env, job)) == ("unknown", *UNSETTLED)
    assert row(env, job)["landed"] is None


@pytest.mark.parametrize("back", [False, True], ids=["left_at_b", "back_at_a"])
@pytest.mark.parametrize("made", [built, by_server])
@pytest.mark.parametrize("arrived", [False, True], ids=["only_in_b", "only_in_a"])
def test_another_check_between_the_read_and_the_verdict_of_the_watch(env, monkeypatch, made, back, arrived):
    """감시가 결과를 모르는 푸시를 A에서 확인하는 사이다. A에 없으면 B에 있어도 끝나지 않고, A에 늦게 도착했으면 B에 없어도 끝난다."""
    job, head = create(env), made(env)
    record = review(env, job)["push"]["approval"]
    failing(env)
    assert approve(env, record)["push"]["state"] == "unknown"
    other = other_repository(env, None if arrived else head)
    if arrived:
        git(env.repo, "push", "-q", str(env.bare), f"{head}:refs/heads/main")
    seen = overtaken(env, monkeypatch, job, other, back)
    watch(env)
    assert seen == [env.base if arrived else head]
    assert settled(env, job) == (("completed", "pushed", True) if arrived else ("active", None, NONE))
    kept = json.loads(row(env, job)["landed"] or "{}")
    assert kept.get("address_sha256") == (remote.fingerprint(str(env.bare)) if arrived else None)


@pytest.mark.parametrize("opened", [False, True], ids=["finished", "opened_again"])
def test_a_confirmation_that_names_no_address_is_read_again(env, opened):
    """주소를 적지 않던 판이 남긴 확인 기록은 없는 것과 같다. 원격을 새로 읽은 뒤에만 푸시 완료이고 기록만 바뀐다."""
    job, _, record = shown_push(env)
    by_hejo(env, record)
    if opened:
        run(env, status(env, job)["job"], "reopen", "r1")
    kept = {k: {n: v for n, v in json.loads(row(env, job)[k]).items() if n != "address_sha256"} for k in ("landed", "last_push")}
    left(env, job, **kept)
    assert pushed(env, job) == NONE and (opened or outcome(env) == "completed")
    before = row(env, job)
    back = disconnect(env)
    watch(env)
    assert pushed(env, job) == NONE                                    # 읽지 못했다
    back()
    env.clock[0] += HOUR
    env.service.tick()
    assert pushed(env, job) is True
    after = row(env, job)
    assert {k for k in after if after[k] != before[k]} == {"landed"}
    assert json.loads(after["landed"]) == dict(kept["landed"], address_sha256=remote.fingerprint(str(env.bare)))


def test_an_old_completion_that_names_an_address_is_confirmed_only_there(env):
    """이 판이 A로 보낸 뒤 옛 서버로 되돌린 동안 옛 서버가 원격을 읽지 않고 끝냈다. 그 뒤 origin은 B이고 B에는 그 커밋이 있다."""
    job, head = create(env), built(env)
    left(env, job, **finished(sent(env, head, address_sha256=remote.fingerprint(str(env.bare)))))
    move(env.repo, other_repository(env, head))
    for _ in range(3):
        env.clock[0] += HOUR
        env.service.tick()
    assert pushed(env, job) == NONE and outcome(env) == "completed"
    move(env.repo, env.bare)
    send_commit(reported(env.repo, head)[0])
    env.clock[0] += HOUR
    env.service.tick()
    assert pushed(env, job) is True


@pytest.mark.parametrize("more", [{}, dict(managed=MANAGED)], ids=["sent_by_server", "sent_by_flow"])
def test_an_old_unknown_push_is_settled_by_the_repository_read_now(env, more):
    """옛 판이 보낸 푸시는 어느 주소로 갔는지 적혀 있지 않다. 지금 주소에서 새로 확인된 때에만 끝나고 그 주소가 기록에 남는다."""
    job, head = create(env), built(env)
    left(env, job, push_state="unknown", last_push=sent(env, head, **more))
    env.connector.replies["workflow.push-recheck"] = TimeoutError("down")
    back = disconnect(env)
    watch(env)
    assert settled(env, job) == UNSETTLED
    back()
    send_commit(reported(env.repo, head)[0])
    env.clock[0] += 300
    env.service.tick()
    assert settled(env, job) == ("completed", "pushed", True)
    assert json.loads(row(env, job)["landed"])["address_sha256"] == remote.fingerprint(str(env.bare))


def test_a_push_waiting_for_its_repository_does_not_hold_the_others(env):
    """보낸 주소가 아니어서 확인하지 않은 것은 원격을 읽지 못한 것이 아니다. 같은 작업 사본의 다른 작업은 쉬지 않는다."""
    job, head, record = shown_push(env)
    failing(env)
    assert approve(env, record)["push"]["state"] == "unknown"
    move(env.repo, other_repository(env, head))
    env.clock[0] += 1
    other = create(env, request_id="req_other")
    reported_in_session(env, other, head)
    left(env, other, base=env.base)                                    # 그 커밋 앞에서 시작한 작업이다
    env.service.tick()                                                 # 오래된 작업부터 하나씩 본다
    env.service.tick()
    assert (stored(env, job)["state"], stored(env, job)["push_state"]) == ("active", "unknown")
    assert stored(env, other)["state"] == "completed"


def test_a_list_reads_the_address_only_for_a_job_that_would_still_be_pushed(env, monkeypatch):
    """목록은 자주 불린다. 주소를 읽는 git은 다시 연 작업의 흐름이 확인한 커밋을 그대로 보고할 때만 부른다. 원격은 읽지 않는다."""
    job, _, record = shown_push(env)
    calls, real = [], remote.run
    monkeypatch.setattr(remote, "run", lambda checkout, *args, **options: calls.append(args[:2]) or real(checkout, *args, **options))

    def listing():
        calls.clear()
        env.service.command(DEV, dict(command="list", developer="dev"))
        return list(calls)

    assert listing() == []
    by_hejo(env, record)
    assert listing() == []
    run(env, status(env, job)["job"], "reopen", "r1")
    assert listing() == [("remote", "get-url")]
    built(env, "print('more')\n")
    assert listing() == []


# ---- 다시 연 작업: 끝냈던 커밋과 그 뒤의 전송 시도 ----

def opened_again(env, job, request_id="r1"):
    run(env, status(env, job)["job"], "reopen", request_id)


def ended_with(env, job, head):
    """그 커밋이 원격에 올라가 푸시 완료로 끝났다."""
    send_commit(reported(env.repo, head)[0])
    watch(env)
    assert settled(env, job) == ("completed", "pushed", True)


def told_again(env, head):
    """흐름이 그 커밋을 다시 올릴 커밋으로 보고한다."""
    env.connector.raw["pushTargets"] = reported(env.repo, head)
    watch(env, 2)


@pytest.mark.parametrize("made", [built, by_server])
def test_a_push_that_failed_after_reopening_finishes_the_job_when_it_lands(env, made):
    job = create(env)
    first = built(env)
    ended_with(env, job, first)
    opened_again(env, job)
    head = made(env, "print('more')\n") if made is built else made(env)
    failing(env)
    assert approve(env, review(env, status(env, job)["job"])["push"]["approval"])["push"]["state"] == "unknown"
    watch(env)
    assert settled(env, job) == ("active", None, NONE)                 # 올라가지 않은 것을 확인했다
    env.connector.plugin = "running"
    told_again(env, first)
    assert stored(env, job)["state"] == "active"                       # 끝냈던 커밋은 다시 끝내지 않는다
    env.connector.raw["pushTargets"] = reported(env.repo, head)
    ended_with(env, job, head)


def test_a_job_opened_twice_is_not_finished_by_either_commit_it_ended_with(env):
    job = create(env)
    first = built(env)
    ended_with(env, job, first)
    opened_again(env, job)
    second = built(env, "print('more')\n")
    ended_with(env, job, second)
    opened_again(env, job, "r2")
    for head in (second, first, second):
        told_again(env, head)
        assert stored(env, job)["state"] == "active"
    run(env, status(env, job)["job"], "complete", "c1")                # 손으로 끝냈다가 다시 열어도 같다
    opened_again(env, job, "r3")
    for head in (second, first):
        told_again(env, head)
        assert stored(env, job)["state"] == "active"
    ended_with(env, job, built(env, "print('last')\n"))


def test_the_same_commit_sent_again_to_another_repository_finishes_the_job_there(env):
    """A에서 끝낸 커밋을 다시 연 뒤 B로 보내다 실패했다. 끝냈던 커밋과 같지만 다시 연 뒤에 승인받아 보낸 것이다."""
    job = create(env)
    head = built(env)
    ended_with(env, job, head)
    opened_again(env, job)
    other = other_repository(env)
    git(other, "update-ref", "refs/heads/main", env.base)
    move(env.repo, other)
    record = review(env, status(env, job)["job"])["push"]["approval"]
    failing(env)
    assert approve(env, record)["push"]["state"] == "unknown"
    watch(env)
    assert settled(env, job) == ("active", None, NONE)
    move(env.repo, env.bare)
    watch(env, 2)
    assert stored(env, job)["state"] == "active"                       # A에 있는 것은 다시 열기 전에 끝낸 그 푸시다
    move(env.repo, other)
    ended_with(env, job, head)


def without_it(env):
    """A와 기준까지 기록이 같고 그 뒤의 커밋은 없는 다른 저장소 B."""
    other = other_repository(env)
    git(other, "update-ref", "refs/heads/main", env.base)
    return other


def failed_in(env, job, repository, head, plugin="running"):
    """그 커밋을 그 저장소로 승인받아 보냈지만 올라가지 않았고, 감시가 그곳에 없는 것을 확인해 결과 불명을 풀었다. 흐름 플러그인이 없으면
    서버가 직접 보낸다."""
    move(env.repo, repository)
    git(env.repo, "checkout", "-q", head)
    env.connector.raw["pushTargets"] = reported(env.repo, head)
    env.connector.plugin = plugin
    failing(env)
    answer = approve(env, review(env, status(env, job)["job"])["push"]["approval"])["push"]
    assert answer == {"state": "unknown", "commit": head} and landed(repository) == env.base
    watch(env)
    assert settled(env, job)[:2] == ("active", None)
    env.connector.plugin = "running"


def history(env, job):
    """적힌 (끝냈던 커밋들, 없는 것을 확인한 푸시들)."""
    kept = json.loads(row(env, job)["decisions"]).get("ended") or {}
    return set(kept.get("commits", ())), kept.get("absent", [])


@pytest.mark.parametrize("plugin", ["running", "missing"], ids=["sent_by_flow", "sent_by_server"])
def test_an_ended_commit_that_failed_in_another_repository_does_not_finish_the_job_again(env, plugin):
    """A에서 C1과 C2로 끝내고 두 번 다시 열었다. C1을 C1이 없는 B로 다시 보내다 실패했고 origin은 A로 돌아왔다. A의 C1은 전에 끝낸 그
    푸시다."""
    job, other = create(env), other_repository(env)
    first = built(env)
    ended_with(env, job, first)
    opened_again(env, job)
    second = built(env, "print('more')\n")
    ended_with(env, job, second)
    opened_again(env, job, "r2")
    failed_in(env, job, other, first, plugin)
    move(env.repo, env.bare)
    told_again(env, first)
    assert stored(env, job)["state"] == "active"
    assert history(env, job)[0] == {first, second}
    told_again(env, second)
    assert stored(env, job)["state"] == "active"
    env.connector.raw["pushTargets"] = reported(env.repo, first)
    move(env.repo, other)                                              # 승인받아 보내려 한 B에 정말 올라가면 끝난다
    ended_with(env, job, first)


@pytest.mark.parametrize("last", ["ended", "unknown"])
def test_an_old_commit_missing_in_another_repository_does_not_finish_the_job_again(env, last):
    """0.8.18에서 A에 올려 끝내고 다시 연 작업이다. 그 판은 보낸 주소를 적지 않았다. 감시가 처음 볼 때 origin은 그 커밋이 없는 B이고(그 판이 B로
    다시 보낸 결과를 모르는 채일 수도 있다), 그 뒤 A로 돌아왔다."""
    job, head = create(env), built(env)
    send_commit(reported(env.repo, head)[0])
    left(env, job, **dict(reopened(sent(env, head)), push_state="unknown" if last == "unknown" else None))
    other = without_it(env)
    move(env.repo, other)
    watch(env)
    assert settled(env, job) == ("active", None, NONE)
    move(env.repo, env.bare)
    watch(env, 2)
    assert stored(env, job)["state"] == "active"
    move(env.repo, other)
    ended_with(env, job, head)


def test_an_old_commit_sent_again_to_another_repository_does_not_finish_the_job_in_the_first(env):
    """0.8.18에서 A에 올려 끝내고 다시 연 작업을 이 판에서 B로 다시 보내다 실패했다."""
    job, head = create(env), built(env)
    send_commit(reported(env.repo, head)[0])
    left(env, job, **reopened(sent(env, head)))
    other = without_it(env)
    failed_in(env, job, other, head)
    move(env.repo, env.bare)
    watch(env, 2)
    assert stored(env, job)["state"] == "active"
    move(env.repo, other)
    ended_with(env, job, head)


def test_an_old_push_that_names_its_address_is_settled_only_there(env):
    """이 판이 A로 보내다 실패한 뒤 되돌린 옛 서버가 결과 불명을 풀고, 손으로 끝낸 작업을 다시 열었다. B에 없는 것은 A로 보낸 푸시의 결과가
    아니다. A에 없는 것을 확인하면 A에 올라올 때 끝난다."""
    job, head = create(env), built(env)
    last = sent(env, head, address_sha256=remote.fingerprint(str(env.bare)))
    left(env, job, **dict(reopened(last), decisions={"reopened": 2, "ended": {"count": 1, "commits": []}}))
    before = row(env, job)
    move(env.repo, without_it(env))
    watch(env, 2)
    assert row(env, job)["decisions"] == before["decisions"]
    move(env.repo, env.bare)
    watch(env)
    assert settled(env, job) == ("active", None, NONE)
    ended_with(env, job, head)


def test_an_ended_commit_removed_from_the_remote_finishes_the_job_when_it_lands_again(env):
    """끝낸 커밋이 원격에서 지워져 같은 저장소로 다시 보내다 실패했다. 없는 것을 확인한 뒤에 올라온 것은 새 푸시다."""
    job, head = create(env), built(env)
    ended_with(env, job, head)
    opened_again(env, job)
    git(env.bare, "update-ref", "refs/heads/main", env.base)
    failed_in(env, job, env.bare, head)
    assert history(env, job) == ({head}, [json.loads(row(env, job)["landed"])])
    assert pushed(env, job) == NONE
    env.service = env.make()
    assert pushed(env, job) == NONE and "prepare_push" in status(env, job)["job"]["capabilities"]
    ended_with(env, job, head)
    opened_again(env, job, "r2")
    told_again(env, head)
    assert stored(env, job)["state"] == "active"                       # 이번에는 그 커밋으로 끝낸 것이다


def test_a_missing_commit_is_forgotten_once_the_job_ends_with_a_push(env):
    """B에 없던 C1 위의 C2가 B에 올라가 작업이 끝났다. C1도 그때 함께 올라간 것이라, 다시 연 작업을 C1로 도로 끝내지 않는다."""
    job, first = create(env), built(env)
    ended_with(env, job, first)
    opened_again(env, job)
    failed_in(env, job, without_it(env), first)
    second = built(env, "print('more')\n")
    ended_with(env, job, second)
    opened_again(env, job, "r2")
    told_again(env, first)
    assert stored(env, job)["state"] == "active"
    assert history(env, job) == ({first, second}, [])


def test_a_missing_commit_is_kept_when_the_job_is_finished_by_hand(env):
    """손으로 끝낸 것은 그 푸시가 올라간 것이 아니다. 다시 연 뒤 B에 올라가면 끝나고, A에 있는 것으로는 끝나지 않는다."""
    job, head = create(env), built(env)
    ended_with(env, job, head)
    opened_again(env, job)
    other = without_it(env)
    failed_in(env, job, other, head)
    run(env, status(env, job)["job"], "complete", "c1")
    opened_again(env, job, "r2")
    move(env.repo, env.bare)
    told_again(env, head)
    assert stored(env, job)["state"] == "active"
    move(env.repo, other)
    ended_with(env, job, head)


def test_a_missing_commit_noted_before_an_old_server_opened_the_job_is_not_read(env):
    """B에 없는 것을 확인한 뒤 옛 서버로 되돌린 동안 B에 올라가 끝났고 옛 서버가 다시 열었다. 그 기록은 이번에 다시 열기 전의 것이다."""
    job, head = create(env), built(env)
    ended_with(env, job, head)
    opened_again(env, job)
    failed_in(env, job, without_it(env), head)
    send_commit(reported(env.repo, head)[0])
    left(env, job, decisions=dict(json.loads(row(env, job)["decisions"]), reopened=2), last_push=reported_by_flow(env, head))
    watch(env, 2)
    assert stored(env, job)["state"] == "active"


def test_the_missing_commit_is_noted_once_by_the_fingerprint_of_the_target(env):
    """없는 것을 확인한 기록은 확인한 기록(landed)과 같은 모양이다. 주소와 경로는 적지 않고, 같은 푸시를 두 번 적지 않는다."""
    job, head = create(env), built(env)
    ended_with(env, job, head)
    opened_again(env, job)
    other = without_it(env)
    for _ in range(2):
        failed_in(env, job, other, head)
    confirmed = json.loads(row(env, job)["landed"])
    assert history(env, job) == ({head}, [dict(confirmed, address_sha256=remote.fingerprint(str(other)))])
    kept, shown = row(env, job)["decisions"], json.dumps(status(env, job))
    assert not any(str(path) in kept for path in (other, env.repo, os.path.realpath(env.repo)))
    assert remote.fingerprint(str(other)) not in shown


@pytest.mark.parametrize("when", ["at_once", "late"])
def test_an_ended_commit_sent_again_finishes_the_job_where_it_lands(env, when):
    """다시 연 뒤 끝냈던 커밋을 B로 승인받아 보냈고 정말 올라갔다(보낸 직후, 결과를 모르는 동안 늦게)."""
    job, head = create(env), built(env)
    ended_with(env, job, head)
    opened_again(env, job)
    move(env.repo, without_it(env))
    if when == "late":
        failing(env)
    answer = approve(env, review(env, status(env, job)["job"])["push"]["approval"])["push"]
    if when == "late":
        assert answer["state"] == "unknown"
        send_commit(reported(env.repo, head)[0])
        watch(env)
    assert settled(env, job) == ("completed", "pushed", True)
    opened_again(env, job, "r2")
    for repository in (env.bare, env.bare.with_name("twin.git")):
        move(env.repo, repository)
        told_again(env, head)
        assert stored(env, job)["state"] == "active"


def test_an_old_failed_push_is_not_an_ending_after_the_job_was_finished_by_hand(env):
    """옛 서버에서 올라가지 않은 푸시의 기록이 남은 작업을 손으로 끝냈다가 다시 열었다. 그 커밋으로 끝낸 적은 없다."""
    job = create(env)
    head = built(env)
    left(env, job, push_state=None, last_push=sent(env, head))
    run(env, status(env, job)["job"], "complete", "c1")
    opened_again(env, job)
    ended_with(env, job, head)


@pytest.mark.parametrize("last", ["kept", "failed"])
def test_a_job_opened_by_a_version_without_the_ended_commits(env, last):
    """다시 열 때 끝냈던 커밋을 적지 않던 판의 행이다. 확인한 기록의 커밋으로는 다시 끝나지 않고, 그 뒤 실패한 커밋으로는 끝난다."""
    job = create(env)
    first = built(env)
    ended_with(env, job, first)
    opened_again(env, job)
    head = built(env, "print('more')\n")
    left(env, job, decisions={"reopened": 1}, **({} if last == "kept" else dict(last_push=sent(env, head))))
    told_again(env, first)
    assert stored(env, job)["state"] == "active"
    told_again(env, head)
    assert stored(env, job)["state"] == "active"                       # 원격에 없다
    ended_with(env, job, head)


def test_the_ended_commits_of_an_earlier_opening_are_not_the_whole_answer(env):
    """이 판에서 두 번 끝내고 다시 연 작업을 옛 서버로 되돌린 동안 또 끝내고 열었다. 적힌 커밋에 그 뒤의 끝남을 더해 본다."""
    job = create(env)
    first = built(env)
    ended_with(env, job, first)
    opened_again(env, job)
    second = built(env, "print('more')\n")
    ended_with(env, job, second)
    opened_again(env, job, "r2")
    third = built(env, "print('third')\n")
    send_commit(reported(env.repo, third)[0])
    kept = json.loads(row(env, job)["decisions"])
    left(env, job, decisions=dict(kept, reopened=3), last_push=sent(env, third))
    for head in (third, first, second):
        told_again(env, head)
        assert stored(env, job)["state"] == "active"
    ended_with(env, job, built(env, "print('last')\n"))


def unsure(env):
    """옛 서버의 다시 연 작업이고, 마지막으로 보낸 커밋이 업데이트 전부터 원격에 있다. 그 커밋으로 끝낸 뒤 다시 연 것인지, 다시 연 뒤
    실패했다가 나중에 올라간 것인지 행만으로는 모른다."""
    job, head = create(env), built(env)
    send_commit(reported(env.repo, head)[0])
    left(env, job, **reopened(sent(env, head)))
    before = row(env, job)
    watch(env, 3)
    after = row(env, job)
    assert {k for k in after if after[k] != before[k]} == {"landed"}   # 도로 끝내지 않고 확인한 기록만 더한다
    assert settled(env, job) == ("active", None, True)
    return status(env, job)["job"], head


def test_an_unsure_old_job_can_be_pushed_again(env):
    job, head = unsure(env)
    answer = approve(env, review(env, job)["push"]["approval"])["push"]
    assert answer == {"state": "pushed", "commit": head} and settled(env, job) == ("completed", "pushed", True)


def test_an_unsure_old_job_finishes_with_a_new_commit(env):
    job, _ = unsure(env)
    ended_with(env, job, built(env, "print('more')\n"))


@pytest.mark.parametrize("command, state", [("complete", "completed"), ("cancel", "cancelled"), ("archive", "active")])
def test_an_unsure_old_job_can_be_closed_by_the_user(env, command, state):
    job, _ = unsure(env)
    assert command in job["capabilities"]
    env.connector.archive = lambda target: None
    run(env, job, command, "c1")
    assert (stored(env, job)["state"], row(env, job)["archived"]) == (state, int(command == "archive"))


def test_an_unsure_old_push_is_still_settled_by_the_remote_after_another_opening(env):
    """옛 서버의 다시 연 작업을 이 판에서 원격을 읽기 전에 손으로 끝내고 다시 열었다. 모르는 것을 끝냈던 커밋으로 굳히지 않는다."""
    job, head = create(env), built(env)
    left(env, job, **reopened(sent(env, head)))
    run(env, status(env, job)["job"], "complete", "c1")
    opened_again(env, job)
    watch(env)
    assert settled(env, job) == ("active", None, NONE)                 # 원격에 없다
    ended_with(env, job, head)


def test_an_unsure_old_commit_missing_on_another_branch_stays_unsure(env):
    """대상 정책의 브랜치가 바뀌었다. 새 브랜치에 없다고 보냈던 브랜치에 올라가지 않았던 것은 아니다."""
    job, head = create(env), built(env)
    send_commit(reported(env.repo, head)[0])
    git(env.repo, "push", "-q", str(env.bare), f"{env.base}:refs/heads/release")
    left(env, job, **reopened(sent(env, head)))
    env.targets["tool"] = SimpleNamespace(**dict(vars(env.targets["tool"]), branch="release"))
    env.connector.raw["pushTargets"][0].update(branch="release")
    watch(env, 2)
    send_commit(dict(reported(env.repo, head)[0], branch="release"))
    watch(env, 2)
    assert stored(env, job)["state"] == "active"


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
    reported_in_session(env, waiting, newer)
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
