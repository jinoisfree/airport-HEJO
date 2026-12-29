"""푸시가 원격을 읽는 그 저장소 하나로만 가는지 본다. 임시 git 저장소와 로컬 디스크의 bare 원격만 쓴다."""
import pytest

from hejo_app.studio.development import remote
from hejo_app.studio.service import git_push
from test_basesync import commit, git, repo  # noqa: F401
from test_development import approve as approve_direct
from test_development import create as create_direct
from test_development import env as direct  # noqa: F401
from test_development import prepared
from test_development_flow import DEV, approve, built, create, denied, env, executions, landed, review  # noqa: F401
from test_development_flow import shown_push, stored


def bare(folder):
    git(folder.parent, "init", "-q", "--bare", str(folder))
    return folder


def refs(repository):
    """원격에 있는 모든 참조 {이름: 개체}."""
    rows = git(repository, "for-each-ref", "--format=%(refname) %(objectname)").splitlines()
    return dict(row.split(" ") for row in rows)


def send(repo, head, **changes):  # noqa: F811
    return git_push(dict(dict(job_id="job", approval_id="ap", target="tool", remote="origin", branch="main", commit=head,
                              base=repo.base, checkout=str(repo.work)), **changes))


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
