"""푸시가 원격을 읽는 그 저장소 하나로만, 그리고 승인할 때 확인한 그 저장소로만 가는지 본다. 임시 git 저장소와 로컬 디스크의 bare 원격만
쓴다."""
import json
import secrets
import sqlite3
import subprocess

import pytest

from hejo_app.studio.development import remote
from hejo_app.studio.development.jobs import _sha
from hejo_app.studio.service import git_push
from test_basesync import commit, git, repo  # noqa: F401
from test_development import approve as approve_direct
from test_development import create as create_direct
from test_development import env as direct  # noqa: F401
from test_development import prepared
from test_development_flow import DEV, approve, built, create, denied, env, executions, landed, review  # noqa: F401
from test_development_flow import run, send_commit, shown_push, status, stored, watch


def bare(folder):
    git(folder.parent, "init", "-q", "--bare", str(folder))
    return folder


def refs(repository):
    """원격에 있는 모든 참조 {이름: 개체}."""
    rows = git(repository, "for-each-ref", "--format=%(refname) %(objectname)").splitlines()
    return dict(row.split(" ") for row in rows)


def send(repo, head, **changes):  # noqa: F811
    """작업 서비스처럼 보내는 곳을 읽어 그 주소를 실행기에 넘긴다."""
    return git_push(dict(dict(job_id="job", approval_id="ap", target="tool", remote="origin", branch="main", commit=head,
                              base=repo.base, checkout=str(repo.work), address=remote.destination(str(repo.work))),
                         **changes))


def twin(repository):
    """기록이 같은 다른 저장소. 변경·충돌 검사의 결과가 원래 저장소와 같다."""
    other = repository.with_name("twin.git")
    git(repository.parent, "clone", "-q", "--bare", str(repository), str(other))
    return other


def move(work, repository):
    """작업 사본의 원격(읽기와 보내기 모두)을 그 저장소로 바꾼다."""
    git(work, "remote", "set-url", "origin", str(repository))


@pytest.fixture
def pushes(monkeypatch):
    """git_push가 실제로 돌린 전송 명령 [(인자, 환경)]."""
    real, seen = subprocess.run, []

    def run(args, *rest, **options):
        if "--porcelain" in args and "push" in args:
            seen.append((list(args), dict(options["env"])))
        return real(args, *rest, **options)

    monkeypatch.setattr(subprocess, "run", run)
    return seen


def push_name(pushes):
    """전송 명령이 쓴 원격 이름."""
    [(args, _)] = pushes
    return args[-2]


def push_addresses(repo, pushes):  # noqa: F811
    """전송 명령의 환경 그대로 git이 푼 전송 주소들. `git remote get-url`은 작업 사본의 설정에 없는 원격을 모른다고 해서 쓰지 못한다."""
    [(_, given)], name = pushes, push_name(pushes)
    done = subprocess.run(["git", "-C", str(repo.work), "remote", "-v"], env=given, capture_output=True, text=True, check=True)
    return [line.removeprefix(name + "\t").removesuffix(" (push)") for line in done.stdout.splitlines()
            if line.startswith(name + "\t") and line.endswith(" (push)")]


# 읽는 곳과 보내는 곳이 달라지는 설정. origin은 읽는 저장소, other는 다른 저장소다.
def push_url(work, origin, other):
    git(work, "config", "remote.origin.pushurl", str(other))


def two_push_urls(work, origin, other):
    git(work, "config", "--add", "remote.origin.pushurl", str(origin))
    git(work, "config", "--add", "remote.origin.pushurl", str(other))


def two_urls(work, origin, other):
    git(work, "config", "--add", "remote.origin.url", str(other))


def push_rewrite(work, origin, other):
    git(work, "config", f"url.{other}.pushInsteadOf", str(origin))


SPLIT = [push_url, two_push_urls, two_urls, push_rewrite]


# ---- 판정 ----

def test_one_address_is_the_destination(repo):  # noqa: F811
    assert remote.destination(str(repo.work)) == str(repo.remote)
    git(repo.work, "config", "remote.origin.pushurl", str(repo.remote))
    assert remote.destination(str(repo.work)) == str(repo.remote)


@pytest.mark.parametrize("split", SPLIT)
def test_other_or_more_addresses_have_no_destination(repo, split):  # noqa: F811
    split(repo.work, repo.remote, bare(repo.tmp / "elsewhere.git"))
    assert remote.destination(str(repo.work)) is None


def test_unreadable_settings_have_no_destination(repo):  # noqa: F811
    git(repo.work, "remote", "rename", "origin", "upstream")
    for checkout in (str(repo.work), str(repo.tmp / "gone"), "relative"):
        assert remote.destination(checkout) is None


# ---- 서버가 직접 보내기 ----

def test_direct_push_sends_the_commit_to_the_one_address(repo):  # noqa: F811
    head = commit(repo.work, {"app.py": "mine\n"})
    assert send(repo, head) == {"state": "pushed", "commit": head}
    assert refs(repo.remote) == {"refs/heads/main": head}


@pytest.mark.parametrize("split", SPLIT)
def test_direct_push_sends_nothing_when_the_addresses_differ(repo, split):  # noqa: F811
    elsewhere = bare(repo.tmp / "elsewhere.git")
    split(repo.work, repo.remote, elsewhere)
    head = commit(repo.work, {"app.py": "mine\n"})
    with pytest.raises(ValueError):
        send(repo, head)
    assert refs(elsewhere) == {} and refs(repo.remote) == {"refs/heads/main": repo.base}


@pytest.mark.parametrize("key", ["push.followTags", "remote.origin.mirror"])
def test_direct_push_sends_no_other_reference(repo, key):  # noqa: F811
    head = commit(repo.work, {"app.py": "mine\n"})
    git(repo.work, "tag", "-a", "v1", "-m", "v1")
    git(repo.work, "branch", "side")
    git(repo.work, "config", key, "true")
    assert send(repo, head)["state"] == "pushed"
    assert refs(repo.remote) == {"refs/heads/main": head}


@pytest.mark.parametrize("key, value", [("push.recurseSubmodules", "on-demand"), ("push.recurseSubmodules", "only"),
                                        ("submodule.recurse", "true")])
def test_direct_push_leaves_submodules_alone(repo, key, value):  # noqa: F811
    library, source = bare(repo.tmp / "library.git"), repo.tmp / "source"
    git(repo.tmp, "clone", "-q", str(library), str(source))
    first = commit(source, {"lib.py": "1\n"})
    git(source, "push", "-q", "origin", "main")
    git(repo.work, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", str(library), "library")
    commit(repo.work / "library", {"lib.py": "2\n"})
    head = commit(repo.work, {"app.py": "mine\n"})
    git(repo.work, "config", key, value)
    assert send(repo, head)["state"] == "pushed"
    assert refs(library) == {"refs/heads/main": first} and refs(repo.remote) == {"refs/heads/main": head}


def test_direct_push_keeps_the_address_it_checked(repo, monkeypatch):  # noqa: F811
    """확인한 뒤 보내기 전에 설정이 바뀌어도 확인한 곳으로만 간다."""
    elsewhere, check = bare(repo.tmp / "elsewhere.git"), remote.destination

    def changed_after(checkout):
        address = check(checkout)
        for split in (push_url, push_rewrite):
            split(repo.work, repo.remote, elsewhere)
        return address

    monkeypatch.setattr(remote, "destination", changed_after)
    head = commit(repo.work, {"app.py": "mine\n"})
    assert send(repo, head)["state"] == "pushed"
    assert refs(elsewhere) == {} and refs(repo.remote) == {"refs/heads/main": head}


@pytest.mark.parametrize("rule", ["insteadOf", "pushInsteadOf"])
def test_direct_push_does_not_rewrite_the_checked_address_again(repo, rule):  # noqa: F811
    """줄임 주소를 쓰는 사본: 원격 이름으로 읽고 보낼 때는 걸리지 않는 바꾸기 규칙이 풀어 쓴 주소에 다시 걸리지 않는다."""
    elsewhere = bare(repo.tmp / "elsewhere-remote.git")
    git(repo.work, "config", f"url.{repo.remote}.insteadOf", "short:tool")
    git(repo.work, "remote", "set-url", "origin", "short:tool")
    git(repo.work, "config", f"url.{repo.tmp}/elsewhere-.{rule}", f"{repo.tmp}/")
    head = commit(repo.work, {"app.py": "mine\n"})
    assert send(repo, head)["state"] == "pushed"
    assert refs(elsewhere) == {} and refs(repo.remote) == {"refs/heads/main": head}


def test_direct_push_only_uses_the_checked_remote(repo):  # noqa: F811
    git(repo.work, "remote", "add", "mirror", str(bare(repo.tmp / "elsewhere.git")))
    head = commit(repo.work, {"app.py": "mine\n"})
    with pytest.raises(ValueError):
        send(repo, head, remote="mirror")
    assert refs(repo.tmp / "elsewhere.git") == {}


@pytest.mark.parametrize("where", ["--local", "--global"])
def test_direct_push_does_not_join_a_remote_the_user_already_has(repo, pushes, where):  # noqa: F811
    """사용자의 설정에 hejo-push라는 원격과 그 전송 주소가 있어도 확인한 저장소 하나로만 간다."""
    elsewhere = twin(repo.remote)
    git(repo.work, "config", where, "remote.hejo-push.url", str(elsewhere))
    git(repo.work, "config", where, "remote.hejo-push.pushurl", str(elsewhere))
    head = commit(repo.work, {"app.py": "mine\n"})
    assert send(repo, head) == {"state": "pushed", "commit": head}
    assert push_addresses(repo, pushes) == [str(repo.remote)]
    assert refs(elsewhere) == {"refs/heads/main": repo.base} and refs(repo.remote) == {"refs/heads/main": head}


@pytest.mark.parametrize("rule", ["insteadOf", "pushInsteadOf"])
def test_direct_push_ignores_a_rule_for_its_name(repo, pushes, rule):  # noqa: F811
    elsewhere = twin(repo.remote)
    git(repo.work, "config", f"url.{elsewhere}.{rule}", "hejo-push")
    head = commit(repo.work, {"app.py": "mine\n"})
    assert send(repo, head)["state"] == "pushed"
    assert push_addresses(repo, pushes) == [str(repo.remote)]
    assert refs(elsewhere) == {"refs/heads/main": repo.base} and refs(repo.remote) == {"refs/heads/main": head}


def test_direct_push_never_uses_the_same_name_twice(repo, pushes):  # noqa: F811
    for text in ("one\n", "two\n"):
        send(repo, commit(repo.work, {"app.py": text}))
    first, second = (args[-2] for args, _ in pushes)
    assert first != second


@pytest.mark.parametrize("taken", ["remote.{name}.pushurl", "remote.{name}.mirror", "url.{elsewhere}.insteadOf"])
def test_direct_push_sends_nothing_when_its_name_is_in_the_settings(repo, monkeypatch, pushes, taken):  # noqa: F811
    """임의로 지은 이름이 그래도 사용자의 설정에 있으면 보내지 않는다."""
    monkeypatch.setattr(secrets, "token_hex", lambda size=None: "0" * 32)
    elsewhere, before = twin(repo.remote), commit(repo.work, {"app.py": "mine\n"})
    send(repo, before)
    name = push_name(pushes)
    value = {"remote.{name}.pushurl": str(elsewhere), "remote.{name}.mirror": "true"}.get(taken, name)
    git(repo.work, "config", taken.format(name=name, elsewhere=elsewhere), value)
    with pytest.raises(ValueError):
        send(repo, commit(repo.work, {"app.py": "again\n"}))
    assert len(pushes) == 1
    assert refs(elsewhere) == {"refs/heads/main": repo.base} and refs(repo.remote) == {"refs/heads/main": before}


def test_direct_push_sends_nothing_when_git_would_still_rewrite_the_address(repo, pushes):  # noqa: F811
    """확인한 주소 전체를 다른 저장소로 바꾸는 규칙은 막을 수 없으므로 보내지 않는다."""
    elsewhere = twin(repo.remote)
    git(repo.work, "config", f"url.{elsewhere}.insteadOf", str(repo.remote))
    git(repo.work, "config", f"url.{repo.remote}.insteadOf", "short:tool")
    git(repo.work, "remote", "set-url", "origin", "short:tool")
    assert remote.destination(str(repo.work)) == str(repo.remote)       # origin의 주소는 한 번만 바뀐다
    head = commit(repo.work, {"app.py": "mine\n"})
    with pytest.raises(ValueError):
        send(repo, head)
    assert pushes == []
    assert refs(elsewhere) == refs(repo.remote) == {"refs/heads/main": repo.base}


def test_direct_push_uses_only_the_address_it_is_given(repo):  # noqa: F811
    """승인과 맞춰 본 뒤 원격이 통째로 바뀌었다. 다시 조회하지 않고 받은 주소로만 보낸다."""
    checked, elsewhere = remote.destination(str(repo.work)), twin(repo.remote)
    move(repo.work, elsewhere)
    head = commit(repo.work, {"app.py": "mine\n"})
    assert send(repo, head, address=checked)["state"] == "pushed"
    assert refs(elsewhere) == {"refs/heads/main": repo.base} and refs(repo.remote) == {"refs/heads/main": head}


# ---- 푸시 검사(승인 때와 실행 직전) ----

@pytest.mark.parametrize("split", SPLIT)
def test_review_offers_no_approval_when_the_addresses_differ(env, split):  # noqa: F811
    """Paseo가 보내는 작업도 같은 검사를 거친다."""
    elsewhere = bare(env.repo.with_name("elsewhere.git"))
    split(env.repo, env.bare, elsewhere)
    job = create(env)
    built(env)
    push = review(env, job)["push"]
    assert push["conflicts"] == [r["code"] for r in push["reasons"]] == ["remote_mismatch"]
    assert push["approval"] is None and push["expires_at"] is None
    assert str(elsewhere) not in str(push) and str(env.bare) not in str(push)


@pytest.mark.parametrize("split", SPLIT)
def test_addresses_changed_after_the_approval_stop_the_push(env, split):  # noqa: F811
    job, head, record = shown_push(env)
    elsewhere = bare(env.repo.with_name("elsewhere.git"))
    split(env.repo, env.bare, elsewhere)
    error = denied(409, approve, env, record)
    assert [r["code"] for r in error.details["reasons"]] == ["remote_mismatch"]
    assert executions(env) == 0 and env.connector.invokes == []
    assert refs(elsewhere) == {} and landed(env.bare) == env.base and stored(env, job)["push_state"] is None


def test_unread_remote_is_still_the_only_reason(env):  # noqa: F811
    """원격을 못 읽는 동안은 전처럼 그 이유 하나다."""
    job = create(env)
    built(env)
    git(env.repo, "config", "remote.origin.pushurl", str(env.bare))
    git(env.repo, "remote", "set-url", "origin", str(env.bare) + ".missing")
    assert review(env, job)["push"]["conflicts"] == ["remote_unknown"]


def test_watch_does_not_call_a_split_remote_ready(env):  # noqa: F811
    """감시는 방금 읽은 원격의 결과를 넘겨 검사한다. 그 길에서도 같은 판정이다."""
    job = create(env)
    built(env)
    push_url(env.repo, env.bare, bare(env.repo.with_name("elsewhere.git")))
    with env.service._txn() as db:
        row = env.service._row(db, DEV.server_id, job_id=job["job_id"])
    targets = env.service._targets()
    assert env.service._review(row, env.connector.raw, targets, readable=True)["conflicts"] == ["remote_mismatch"]
    assert env.service._review(row, env.connector.raw, targets, readable=False)["conflicts"] == ["remote_unknown"]


def test_job_without_a_flow_is_pushed_by_the_server(direct):  # noqa: F811
    """흐름이 없는 작업: 검토, 서명, 실제 실행기의 전송, 완료까지."""
    direct.service.pusher = git_push
    job = create_direct(direct)
    git(direct.repo, "config", "push.followTags", "true")
    push = prepared(direct, job)["push"]
    git(direct.repo, "tag", "-a", "v1", "-m", "v1")
    done = approve_direct(direct, push["approval"])
    assert done["push"] == {"state": "pushed", "commit": push["commit"]} and done["job"]["state"] == "completed"
    assert refs(direct.bare) == {"refs/heads/main": push["commit"]}


def test_job_without_a_flow_is_stopped_the_same_way(direct):  # noqa: F811
    direct.service.pusher = git_push
    job = create_direct(direct)
    record = prepared(direct, job)["push"]["approval"]
    elsewhere = bare(direct.repo.with_name("elsewhere.git"))
    two_push_urls(direct.repo, direct.bare, elsewhere)
    error = denied(409, approve_direct, direct, record)
    assert [r["code"] for r in error.details["reasons"]] == ["remote_mismatch"]
    assert refs(elsewhere) == {} and landed(direct.bare) == direct.base


# ---- 승인한 주소(검토, 승인, 보내기) ----

def job_row(env, job):  # noqa: F811
    with env.service._txn() as db:
        return env.service._row(db, DEV.server_id, job_id=job["job_id"])


def checked_now(env, job):  # noqa: F811
    """감시와 승인이 쓰는 검사(JobService._review)를 지금 돌린 결과."""
    return env.service._review(job_row(env, job), env.connector.raw, env.service._targets())


def test_reviews_of_two_repositories_are_never_the_same(env):  # noqa: F811
    """변경·충돌 검사의 결과와 커밋이 같아도 보내는 저장소가 다르면 검사값이 다르다."""
    job = create(env)
    built(env)
    here = checked_now(env, job)
    move(env.repo, twin(env.bare))
    there = checked_now(env, job)
    assert here["conflicts"] == there["conflicts"] == [] and here["commit"] == there["commit"]
    assert here["checks_sha256"] != there["checks_sha256"]
    move(env.repo, env.bare)
    assert checked_now(env, job) == here                              # 같은 주소면 같은 값이라 보여 준 승인이 그대로다


def test_remote_moved_after_the_approval_is_reviewed_again(env):  # noqa: F811
    """승인을 기다리는 동안 원격이 통째로 같은 기록의 다른 저장소로 바뀌었다. 새로 승인받아야 그 저장소로 간다."""
    job, head, record = shown_push(env)
    other = twin(env.bare)
    move(env.repo, other)
    error = denied(409, approve, env, record)
    assert [r["code"] for r in error.details["reasons"]] == ["remote_changed"]
    assert executions(env) == 0 and env.connector.invokes == []       # 플러그인의 푸시 준비도 만들지 않는다
    assert landed(other) == landed(env.bare) == env.base and stored(env, job)["push_state"] is None
    again = review(env, job, "prep_2")["push"]["approval"]
    assert again["approval_id"] != record["approval_id"]
    denied(409, approve, env, record)
    assert approve(env, again)["push"] == {"state": "pushed", "commit": head}
    assert landed(other) == head and landed(env.bare) == env.base


def test_open_review_does_not_keep_an_approval_for_another_repository(env):  # noqa: F811
    job, head, record = shown_push(env)
    move(env.repo, twin(env.bare))
    assert review(env, job, "prep_2")["push"]["approval"]["approval_id"] != record["approval_id"]
    denied(409, approve, env, record)
    assert executions(env) == 0


def test_approval_that_never_checked_an_address_is_reviewed_again(env):  # noqa: F811
    """주소를 검사값에 넣지 않던 판이 남긴 승인으로는 보내지 않는다."""
    job, head, record = shown_push(env)
    push = checked_now(env, job)
    old = dict(record, checks_sha256=_sha({k: push[k] for k in push if k not in ("summary", "checks_sha256")}))
    row = job_row(env, job)
    with env.service._txn() as db:
        env.service._update(db, row, approval=dict(row["approval"], record=old), updated_at=row["updated_at"])
    error = denied(409, approve, env, old)
    assert [r["code"] for r in error.details["reasons"]] == ["remote_changed"]
    assert env.connector.invokes == [] and landed(env.bare) == env.base
    again = review(env, job, "prep_2")["push"]["approval"]
    assert approve(env, again)["push"] == {"state": "pushed", "commit": head}


@pytest.mark.parametrize("told, code", [
    (lambda env: "https://example.com/other.git", "remote_changed"),
    (lambda env: f"file://{env.bare}", "remote_changed"),             # 같은 저장소라도 표기가 다르면 같다고 보지 않는다
    (lambda env: None, "remote_unreported"), (lambda env: "", "remote_unreported"),
    (lambda env: [str(env.bare)], "remote_unreported")], ids=["other", "other_notation", "missing", "empty", "not_text"])
def test_paseo_must_prepare_the_approved_address(env, told, code):  # noqa: F811
    """Paseo는 전송 주소를 스스로 읽는다. 준비한 주소가 승인할 때 확인한 주소가 아니면 실행시키지 않는다."""
    job, head, record = shown_push(env)
    prepare = env.connector.replies["workflow.push-prepare"]

    def elsewhere(payload):
        push = json.loads(json.dumps(prepare(payload)))
        push["targets"][0]["remoteUrl"] = told(env)
        if told(env) is None:
            del push["targets"][0]["remoteUrl"]
        return push

    env.connector.replies["workflow.push-prepare"] = elsewhere
    error = denied(409, approve, env, record)
    assert [r["code"] for r in error.details["reasons"]] == [code]
    after = stored(env, job)
    assert (after["approval"], after["push_state"], after["last_push"]) == (None, None, None)
    assert executions(env) == 0 and landed(env.bare) == env.base


def test_direct_job_is_reviewed_again_when_the_remote_moved(direct):  # noqa: F811
    direct.service.pusher = git_push
    job = create_direct(direct)
    record = prepared(direct, job)["push"]["approval"]
    other = twin(direct.bare)
    move(direct.repo, other)
    error = denied(409, approve_direct, direct, record)
    assert [r["code"] for r in error.details["reasons"]] == ["remote_changed"]
    assert landed(other) == landed(direct.bare) == direct.base


def test_remote_moved_after_the_last_check_does_not_move_the_direct_push(direct):  # noqa: F811
    """마지막 재검사가 끝나고 보내기 바로 앞에서 원격이 바뀌었다. 승인과 맞춰 본 주소로만 간다."""
    other = twin(direct.bare)

    def moved(request):
        move(direct.repo, other)
        return git_push(request)

    direct.service.pusher = moved
    job = create_direct(direct)
    push = prepared(direct, job)["push"]
    approve_direct(direct, push["approval"])
    assert landed(other) == direct.base and landed(direct.bare) == push["commit"]


# ---- 주소를 남기지 않기 ----

SECRET = "x" + "7secret" + "word"
ACCOUNT = "user:" + SECRET + "@example.com"


def with_account(state):
    """원격을 인증 정보가 든 주소로 바꾼다. 그 글자들이 경로에 든 로컬 저장소라 실제로 읽고 보낼 수 있다."""
    folder = state.bare.parent / ACCOUNT
    folder.mkdir()
    git(state.bare.parent, "clone", "-q", "--bare", str(state.bare), str(folder / "tools.git"))
    move(state.repo, folder / "tools.git")
    return folder / "tools.git"


def leaks(state, caplog, capfd, **shown):
    """인증 정보가 나온 자리의 이름. 시험이 실패해도 값은 보이지 않는다."""
    with sqlite3.connect(state.service.db_path) as db:
        shown["db"] = "\n".join(db.iterdump())
    shown.update(log=caplog.text, output="".join(capfd.readouterr()))
    return [name for name, value in shown.items() if SECRET in str(value)]


def test_the_address_is_not_answered_stored_or_logged(env, caplog, capfd):  # noqa: F811
    caplog.set_level(0)
    where = with_account(env)
    job, head, record = shown_push(env)
    prepare = env.connector.replies["workflow.push-prepare"]
    env.connector.replies["workflow.push-prepare"] = lambda payload: json.loads(
        json.dumps(prepare(payload)).replace("tools.git", "others.git"))
    refused = denied(409, approve, env, record)
    env.connector.replies["workflow.push-prepare"] = prepare
    again = review(env, job, "prep_2")
    move(env.repo, env.bare)
    moved = denied(409, approve, env, again["push"]["approval"])
    move(env.repo, where)
    last = review(env, job, "prep_3")
    offered = leaks(env, caplog, capfd, review=again, refused=(refused.message, refused.details, refused.__context__),
                    moved=(moved.message, moved.details, moved.__context__))
    done = approve(env, last["push"]["approval"])
    assert done["push"] == {"state": "pushed", "commit": head} and landed(where) == head
    assert offered == leaks(env, caplog, capfd, done=done, status=status(env, job)) == []


def test_confirming_a_push_keeps_the_address_out_of_arguments_and_records(env, monkeypatch, caplog, capfd):  # noqa: F811
    """확인한 주소를 정해 원격을 읽을 때도(실패, 성공, 다시 연 뒤 주소가 바뀜) 주소는 메모리와 그 명령의 환경에만 있다."""
    caplog.set_level(0)
    where, seen, real = with_account(env), [], remote.run

    def recorded(checkout, *args, **options):
        seen.append(args)
        return real(checkout, *args, **options)

    monkeypatch.setattr(remote, "run", recorded)
    job = create(env)
    built(env)
    gone = where.rename(where.with_name("gone.git"))                  # git의 오류 출력에는 주소가 나온다
    watch(env)
    unread = status(env, job)
    gone.rename(where)
    send_commit(*env.connector.raw["pushTargets"])
    env.clock[0] += 300
    env.service.tick()
    done = status(env, job)
    again = run(env, done["job"], "reopen", "r1")
    move(env.repo, env.bare)
    watch(env)
    assert "pushed" not in unread["job"] and done["job"]["pushed"] is again["job"]["pushed"] is True
    assert "pushed" not in status(env, job)["job"] and sum("fetch" in args for args in seen) == 3
    assert leaks(env, caplog, capfd, unread=unread, done=done, again=again, arguments=seen) == []


def test_direct_push_keeps_the_address_out_of_errors_and_arguments(direct, pushes, caplog, capfd):  # noqa: F811
    """받은 주소는 메모리와 전송 명령의 환경에만 있다. 명령의 인자(다른 프로그램이 볼 수 있다)와 예외, 저장되는 값에는 없다."""
    caplog.set_level(0)
    where, errors, given = with_account(direct), [], []

    def failing(request):
        given.append(request["address"] == str(where))
        where.rename(where.with_name("gone.git"))                     # git의 오류 출력에는 주소가 나온다
        try:
            return git_push(request)
        except Exception as error:
            errors.append(error)
            raise

    direct.service.pusher = failing
    job = create_direct(direct)
    push = prepared(direct, job)["push"]
    done = approve_direct(direct, push["approval"])
    [error], [(args, _)] = errors, pushes
    assert given == [True] and done["push"]["state"] == "unknown" and type(error) is RuntimeError
    assert leaks(direct, caplog, capfd, review=push, done=done, error=(error.args, error.__cause__, error.__context__),
                 arguments=args) == []
