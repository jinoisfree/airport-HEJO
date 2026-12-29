"""임시 git 저장소와 로컬 디스크의 bare 원격에서 원격 읽기를 본다. 밖으로 나가는 네트워크는 쓰지 않는다."""
import os
import shutil
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest

from hejo_app.studio import conflicts
from hejo_app.studio.development import remote
from test_basesync import commit, git, repo  # noqa: F401

TRACKING = "refs/remotes/origin/main"


def script(path, body):
    path.write_text("#!/bin/sh\n" + body)
    path.chmod(0o755)
    return path


def untouched(repo, call, *args, **kw):  # noqa: F811
    """부른 뒤에도 작업 파일, 색인, HEAD, 로컬 브랜치가 그대로다."""
    before = repo.state()
    result = call(str(repo.work), *args, **kw)
    assert repo.state() == before
    return result


@pytest.fixture(params=["main", "topic", "detached"])
def anywhere(repo, request):  # noqa: F811
    """작업 사본이 대상 브랜치, 다른 브랜치, 분리된 HEAD에 있고 커밋하지 않은 변경도 있다."""
    if request.param != "main":
        git(repo.work, "checkout", "-q", *(["--detach"] if request.param == "detached" else ["-b", "topic"]))
    (repo.work / "keep.txt").write_text("edited\n")
    (repo.work / "note.txt").write_text("mine\n")
    return repo


def test_read_gives_the_current_remote_commit(anywhere):
    assert untouched(anywhere, remote.read, "main") == anywhere.base
    head = anywhere.advance()
    assert git(anywhere.work, "rev-parse", TRACKING) == anywhere.base
    assert untouched(anywhere, remote.read, "main") == head
    assert git(anywhere.work, "rev-parse", TRACKING) == head


def test_read_of_a_missing_branch_is_empty_and_drops_the_stale_reference(anywhere):
    assert untouched(anywhere, remote.read, "nowhere") == ""
    git(anywhere.remote, "update-ref", "-d", "refs/heads/main")
    assert untouched(anywhere, remote.read, "main") == ""
    assert git(anywhere.work, "for-each-ref", TRACKING) == ""


def test_unreadable_remote_is_none_and_keeps_the_reference(repo):  # noqa: F811
    git(repo.work, "remote", "set-url", "origin", str(repo.tmp / "gone.git"))
    assert untouched(repo, remote.read, "main") is None
    assert untouched(repo, remote.contains, "main", repo.base) is None
    assert git(repo.work, "rev-parse", TRACKING) == repo.base


def test_folder_that_is_not_the_checkout_is_none(repo):  # noqa: F811
    inner = repo.work / "inner"
    inner.mkdir()
    for checkout in (str(inner), str(repo.tmp / "gone"), "relative"):
        assert remote.read(checkout, "main") is None
        assert remote.contains(checkout, "main", repo.base) is None


def test_contains_a_commit_pushed_from_another_clone(anywhere):
    head = anywhere.advance()
    assert untouched(anywhere, remote.contains, "main", head) is True


def test_contains_after_the_remote_went_further(anywhere):
    head = anywhere.advance()
    anywhere.advance({"later.txt": "l\n"})
    assert untouched(anywhere, remote.contains, "main", head) is True


# ---- 정한 주소에서만 읽기 ----

def elsewhere(repo, head):  # noqa: F811
    """기록이 같고 head도 있는 다른 저장소."""
    other = repo.tmp / "elsewhere.git"
    git(repo.tmp, "clone", "-q", "--bare", str(repo.remote), str(other))
    git(repo.work, "push", "-q", str(other), f"{head}:refs/heads/main")
    return other


def test_contains_reads_only_the_given_address(anywhere):
    """origin이 지금 어디를 가리키든 준 주소를 읽는다. 설정과 원격 참조에 아무것도 남기지 않는다."""
    head = commit(anywhere.other, {"app.py": "mine\n"})
    git(anywhere.work, "fetch", "-q", str(anywhere.other), "main")
    other = elsewhere(anywhere, head)
    before = (anywhere.work / ".git/config").read_bytes(), git(anywhere.work, "remote")
    assert untouched(anywhere, remote.contains, "main", head, address=str(other)) is True
    assert untouched(anywhere, remote.contains, "main", head, address=str(anywhere.remote)) is False
    git(anywhere.work, "remote", "set-url", "origin", str(other))
    assert untouched(anywhere, remote.contains, "main", head, address=str(anywhere.remote)) is False
    assert untouched(anywhere, remote.contains, "main", head, address=str(anywhere.tmp / "gone.git")) is None
    git(anywhere.work, "remote", "set-url", "origin", str(anywhere.remote))
    assert ((anywhere.work / ".git/config").read_bytes(), git(anywhere.work, "remote")) == before
    assert {line.split("\t")[1] for line in git(anywhere.work, "for-each-ref", "refs/remotes").splitlines()} <= {
        TRACKING, "refs/remotes/origin/HEAD"}


@pytest.mark.parametrize("there", [True, False], ids=["only_there", "only_elsewhere"])
def test_another_read_cannot_change_what_was_read_from_the_address(repo, monkeypatch, there):  # noqa: F811
    """가져온 뒤 판정하기 전에 origin이 바뀌고 다른 조회가 공용 추적 참조를 덮었다. 판정은 그 주소에서 가져온 커밋으로만 한다."""
    head = commit(repo.work, {"app.py": "mine\n"})
    given, moved = (elsewhere(repo, head), repo.remote)[::1 if there else -1]
    real, seen = remote.run, []

    def between(checkout, *args, **options):
        done = real(checkout, *args, **options)
        if "fetch" in args and not seen:
            seen.append(None)
            git(repo.work, "remote", "set-url", "origin", str(moved))
            seen[0] = remote.read(checkout, "main")
        return done

    monkeypatch.setattr(remote, "run", between)
    assert untouched(repo, remote.contains, "main", head, address=str(given)) is there
    assert seen == [git(repo.work, "rev-parse", TRACKING)] == [repo.base if there else head]


def own_refs(work):
    return git(work, "for-each-ref", "--format=%(refname)", "refs/hejo/").splitlines()


@pytest.mark.parametrize("stop", ["exit 1", "exec sleep 60"], ids=["failed", "timed_out"])
def test_a_read_that_stops_after_fetching_leaves_no_reference(repo, monkeypatch, stop):  # noqa: F811
    """가져오기가 참조를 다 쓴 뒤에 실패하거나 한도를 넘겨 멈춰도 이 읽기만 쓰던 참조가 남지 않는다. 성공과 없는 브랜치, 못 읽은 원격은
    untouched를 쓰는 시험들이 함께 본다."""
    real, seen, tools = shutil.which("git"), repo.tmp / "seen", repo.tmp / "tools"
    tools.mkdir()
    script(tools / "git", f"""case " $* " in *" fetch "*) ;; *) exec '{real}' "$@" ;; esac
'{real}' "$@"
'{real}' -C '{repo.work}' for-each-ref --format='%(refname)' refs/hejo/ > '{seen}'
{stop}
""")
    monkeypatch.setenv("PATH", f"{tools}:{os.environ['PATH']}")
    assert untouched(repo, remote.contains, "main", repo.base, address=str(repo.remote), timeout=3.0) is None
    [made] = seen.read_text().splitlines()                             # 멈추기 전에는 있었다
    assert made.startswith("refs/hejo/read/") and own_refs(repo.work) == []


def test_a_reference_left_by_a_dead_server_goes_with_the_next_read(repo):  # noqa: F811
    """서버가 읽는 도중에 죽으면 지울 사람이 없다. 다음 읽기가 오래된 것을 지우고, 지금 읽는 중인 다른 조회의 것은 두며, 어느 것도 답이
    되지 않는다."""
    head, now = commit(repo.work, {"app.py": "mine\n"}), int(time.time())
    old, reading = (f"refs/hejo/read/{at}-{'0' * 32}" for at in (now - 7200, now))
    for ref in (old, reading):
        git(repo.work, "update-ref", ref, head)
    assert remote.contains(str(repo.work), "main", head, address=str(repo.remote)) is False
    assert own_refs(repo.work) == [reading]


def test_a_read_of_the_address_is_what_the_push_check_sees(repo):  # noqa: F811
    """푸시 감시는 원격을 한 번만 읽는다. 이어지는 푸시 검사(conflicts.inspect)는 그 읽기가 맞춰 둔 공용 추적 참조를 본다."""
    head, check = commit(repo.work, {"app.py": "mine\n"}), (str(repo.work), "main", repo.base, ("app.py",))
    assert remote.contains(str(repo.work), "main", head, address=str(repo.remote)) is False
    assert conflicts.inspect(*check, commit=head) == []
    repo.advance()
    assert remote.contains(str(repo.work), "main", head, address=str(repo.remote)) is False
    assert conflicts.inspect(*check, commit=head) == ["remote_moved"]
    git(repo.remote, "update-ref", "-d", "refs/heads/main")
    assert remote.contains(str(repo.work), "main", head, address=str(repo.remote)) is False
    assert conflicts.inspect(*check, commit=head) == ["remote_unknown"]


@pytest.mark.parametrize("rule", ["{remote}", "{tmp}/", "hejo", "/"])
def test_the_given_address_is_not_rewritten_again(repo, rule):  # noqa: F811
    """확인한 주소에 다시 걸릴 바꾸기 규칙이 있어도(주소 전체를 바꾸는 것까지) 그 주소를 읽는다."""
    head = commit(repo.work, {"app.py": "mine\n"})
    other = elsewhere(repo, head)
    prefix = rule.format(remote=repo.remote, tmp=repo.tmp)
    git(repo.work, "config", f"url.{other}{'/' if prefix.endswith('/') else ''}.insteadOf", prefix)
    assert untouched(repo, remote.contains, "main", head, address=str(repo.remote)) is False
    assert untouched(repo, remote.contains, "main", repo.base, address=str(repo.remote)) is True


def test_the_given_address_is_read_with_the_other_settings_of_origin(repo):  # noqa: F811
    """프록시나 전송 도우미처럼 origin에 붙인 설정으로만 읽을 수 있는 원격도 그대로 읽는다."""
    used = repo.tmp / "used"
    helper = script(repo.tmp / "helper.sh", f"touch '{used}'\nexec git-upload-pack \"$@\"\n")
    git(repo.work, "config", "remote.origin.uploadpack", str(helper))
    with (repo.work / ".git/config").open("a") as config:
        config.write('[remote "origin"]\n\tskipFetchAll\n')               # 값이 없는 설정
    head = repo.advance()
    assert remote.contains(str(repo.work), "main", head, address=str(repo.remote)) is True
    assert used.exists()


def test_source_is_where_git_reads(repo):  # noqa: F811
    other = str(repo.tmp / "elsewhere.git")
    assert remote.source(str(repo.work)) == str(repo.remote)
    git(repo.work, "config", "remote.origin.pushurl", other)
    git(repo.work, "config", "--add", "remote.origin.url", other)
    assert remote.source(str(repo.work)) == str(repo.remote)               # 보내는 곳이 달라도 읽는 곳은 하나다
    git(repo.work, "config", f"url.{other}.insteadOf", str(repo.remote))
    assert remote.source(str(repo.work)) == other
    git(repo.work, "remote", "rename", "origin", "upstream")
    for checkout in (str(repo.work), str(repo.tmp / "gone"), "relative"):
        assert remote.source(checkout) is None


def test_does_not_contain_an_unpushed_commit(repo):  # noqa: F811
    head = commit(repo.work, {"app.py": "mine\n"})
    assert untouched(repo, remote.contains, "main", head) is False
    # 원격이 다른 커밋으로 나아가도 마찬가지다.
    repo.advance()
    assert untouched(repo, remote.contains, "main", head) is False


def test_does_not_contain_a_commit_nobody_knows(repo):  # noqa: F811
    assert untouched(repo, remote.contains, "main", "f" * 40) is False


def test_stale_reference_does_not_answer_for_the_remote(repo):  # noqa: F811
    """전에 읽은 원격에는 있었지만 원격 기록이 다시 쓰여 지금은 없다."""
    head = repo.advance()
    assert remote.contains(str(repo.work), "main", head) is True
    git(repo.other, "push", "-q", "--force", "origin", f"{repo.base}:main")
    assert untouched(repo, remote.contains, "main", head) is False


def test_remote_without_the_branch_does_not_contain_it(repo):  # noqa: F811
    git(repo.remote, "update-ref", "-d", "refs/heads/main")
    assert untouched(repo, remote.contains, "main", repo.base) is False


def test_shallow_checkout_cannot_deny_the_hidden_past(repo):  # noqa: F811
    head = repo.advance()
    shallow = repo.tmp / "shallow"
    git(repo.tmp, "clone", "-q", "--depth", "1", f"file://{repo.remote}", str(shallow))
    assert remote.contains(str(shallow), "main", head) is True
    assert remote.contains(str(shallow), "main", repo.base) is None


def test_stalled_remote_ends_within_the_limit(repo):  # noqa: F811
    pid = repo.tmp / "pid"
    stall = script(repo.tmp / "stall.sh", f"echo $$ > '{pid}'\nexec sleep 60\n")
    git(repo.work, "config", "remote.origin.uploadpack", str(stall))
    for call, args in ((remote.read, ()), (remote.contains, (repo.base,))):
        started = time.monotonic()
        assert untouched(repo, call, "main", *args, timeout=2.0) is None
        assert time.monotonic() - started < 10
        with pytest.raises(ProcessLookupError):
            for _ in range(50):
                os.kill(int(pid.read_text()), 0)
                time.sleep(0.1)


def test_limit_covers_every_command_of_contains(repo, monkeypatch):  # noqa: F811
    """명령 하나하나는 한도 안이어도 모두 합쳐 한도를 넘으면 끝낸다."""
    head = repo.advance()
    tools = repo.tmp / "tools"
    tools.mkdir()
    script(tools / "git", f"sleep 0.4\nexec '{shutil.which('git')}' \"$@\"\n")
    monkeypatch.setenv("PATH", f"{tools}:{os.environ['PATH']}")
    assert remote.contains(str(repo.work), "main", head, timeout=1.0) is None
    assert remote.contains(str(repo.work), "main", head) is True


@pytest.mark.parametrize("value", ["--help", "--upload-pack=touch hooked", "-x", "a..b", "main:refs/heads/main", ""])
def test_arguments_are_never_options(repo, value):  # noqa: F811
    assert untouched(repo, remote.read, value) is None
    assert untouched(repo, remote.contains, value, repo.base) is None
    assert untouched(repo, remote.contains, "main", value) is None


@pytest.mark.parametrize("value", ["HEAD", "main", "abc1234"])
def test_commit_must_be_a_full_hash(repo, value):  # noqa: F811
    assert remote.contains(str(repo.work), "main", value) is None


def test_remote_that_wants_a_login_is_not_asked_for_one(repo, monkeypatch):  # noqa: F811
    class Login(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="example"')
            self.send_header("Content-Length", "0")
            self.end_headers()

        def log_message(self, *args):
            pass

    asked = repo.tmp / "asked"
    ask = script(repo.tmp / "ask.sh", f"touch '{asked}'\necho example\n")
    for name in ("GIT_ASKPASS", "SSH_ASKPASS"):
        monkeypatch.setenv(name, str(ask))
    git(repo.work, "config", "core.askPass", str(ask))
    server = HTTPServer(("127.0.0.1", 0), Login)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        git(repo.work, "remote", "set-url", "origin", f"http://127.0.0.1:{server.server_port}/x.git")
        started = time.monotonic()
        assert untouched(repo, remote.read, "main") is None
        assert time.monotonic() - started < 10
    finally:
        server.shutdown()
        server.server_close()
    assert not asked.exists()
