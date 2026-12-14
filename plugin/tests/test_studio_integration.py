"""개발실 요청과 응답을 계약 예제와 대조한다."""
import json
import os

import pytest
from harness import REPO_ROOT, async_test, make_env


def example(name):
    path = REPO_ROOT / "docs/api-examples/plugin" / f"studio-{name}-ok.json"
    return json.loads(path.read_text())


@async_test
async def test_studio_contract(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.add_profile("atlas", "Atlas")
        service = env.runtime.service.studio
        package = example("packages-post")["request"]["body"]
        assert (await env.post("/studio/packages", package)).status_code == 503
        assert (await env.get("/studio/packages")).json() == {"items": []}
        service.verified = lambda *key: package
        service.consent = lambda profile, operation, body: profile == "atlas"
        for case in ("packages-post", "packages-get", "grants-get", "grants-put",
                     "connections-get", "connections-put", "connections-delete"):
            data = example(case)
            response = await env.request(data["method"], data["path"], body=data["request"].get("body"))
            assert response.status_code == 200, case
            assert response.headers["cache-control"] == "no-store"
            assert response.json() == data["response"], case
        assert (await env.get("/agents/mira/studio/grants")).json()["items"] == []
        assert (await env.get("/agents/missing/studio/grants")).status_code == 404


def test_studio_does_not_open_another_runtime():
    import pytest
    from hejo_app.errors import ApiError
    from hejo_app import runtime

    with pytest.raises(ApiError) as denied:
        runtime.dispatch_studio("atlas", "absent", {"action": "list"})
    assert denied.value.status == 503


@async_test
async def test_local_consent_is_checked_per_change_without_enabling_execution(hermes_home, monkeypatch):
    from hejo_app import runtime
    from hejo_app.studio import trust

    async with make_env(hermes_home) as env:
        env.fake.add_profile("atlas", "Atlas")
        service = env.runtime.service.studio
        service.consent = runtime._local_studio_consent
        path = "/agents/atlas/studio/connections"
        body = dict(revision=0, service="calendar", scopes=["read"])
        monkeypatch.setattr(trust, "load_consent", lambda: None)
        assert (await env.put(path, body)).status_code == 503
        assert service.connections("atlas") == dict(revision=0, items=[])
        monkeypatch.setattr(trust, "load_consent", lambda: lambda *args: args == ("atlas", "connections", body))
        assert (await env.put(path, body)).status_code == 200
        monkeypatch.setattr(trust, "load_consent", lambda: None)
        assert (await env.put(path, dict(body, revision=1))).status_code == 503
        assert service.connections("atlas")["revision"] == 1
        assert service.execute is None and service.verified is None
        assert env.runtime.studio_listener is None


@async_test
async def test_local_package_startup_requires_trust_and_evidence(hermes_home, monkeypatch):
    from hejo_app import runtime
    from hejo_app.studio import evidence, trust
    from unittest.mock import Mock

    # 임시 홈은 루트 소유가 아니므로 파일 부재와 상위 경로의 권한 오류를 구분한다.
    monkeypatch.setattr(trust, "_snapshot", Mock(side_effect=FileNotFoundError))
    monkeypatch.setattr(evidence, "_read", Mock(side_effect=FileNotFoundError))
    async with make_env(hermes_home) as env:
        runtime._attach_local_studio(env.runtime)
        package = example("packages-post")["request"]["body"]
        response = await env.post("/studio/packages", package)
        assert response.status_code == 503
        evidence._read.assert_not_called()
        assert (await env.get("/studio/packages")).json() == {"items": []}
        monkeypatch.setattr(trust, "_snapshot", lambda: (hermes_home, "fixture"))
        assert (await env.post("/studio/packages", package)).status_code == 503
        evidence._read.assert_called_once()
        assert (await env.get("/studio/packages")).json() == {"items": []}
        assert env.runtime.studio_listener is None


def _git(cwd, *args):
    import subprocess

    env = {"PATH": os.environ["PATH"], "HOME": str(cwd), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}
    return subprocess.run(["git", "-C", str(cwd), "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                          env=env, capture_output=True, text=True, check=True).stdout.strip()


def test_push_executor_sends_exact_commit_once_and_never_forces(tmp_path, monkeypatch):
    """확인된 푸시의 실제 실행기. 임시 로컬 원격에만 보낸다."""
    from hejo_app.studio.service import git_push

    monkeypatch.setenv("GIT_CONFIG_GLOBAL", "/dev/null")
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    remote, work = tmp_path / "remote.git", tmp_path / "work"
    remote.mkdir(), work.mkdir()
    _git(remote, "init", "--bare", "-b", "main")
    _git(work, "init", "-b", "main")
    _git(work, "remote", "add", "origin", str(remote))
    (work / "a.txt").write_text("1")
    _git(work, "add", "a.txt"), _git(work, "commit", "-m", "one")
    first = _git(work, "rev-parse", "HEAD")
    request = dict(job_id="job", approval_id="ap", target="tool", remote="origin", branch="main", commit=first, base="", checkout=str(work))
    assert git_push(request) == {"state": "pushed", "commit": first}
    assert _git(remote, "rev-parse", "refs/heads/main") == first
    # 원격이 앞서 나간 뒤에는 강제 옵션이 없으므로 거절되고 원격은 그대로다.
    other = tmp_path / "other"
    other.mkdir()
    _git(other, "clone", str(remote), ".")
    (other / "b.txt").write_text("2")
    _git(other, "add", "b.txt"), _git(other, "commit", "-m", "two"), _git(other, "push", "origin", "HEAD:refs/heads/main")
    ahead = _git(remote, "rev-parse", "refs/heads/main")
    (work / "c.txt").write_text("3")
    _git(work, "add", "c.txt"), _git(work, "commit", "-m", "three")
    with pytest.raises(RuntimeError):
        git_push(dict(request, commit=_git(work, "rev-parse", "HEAD")))
    assert _git(remote, "rev-parse", "refs/heads/main") == ahead
    for bad in (dict(commit="HEAD"), dict(branch="--force"), dict(remote="-x"), dict(checkout="relative")):
        with pytest.raises(ValueError):
            git_push(dict(request, **bad))


def test_jobs_are_unavailable_until_the_session_host_is_configured(tmp_path):
    """운영자가 개발 세션 위치를 지정하기 전에는 기본 데몬에 붙지 않는다."""
    from hejo_app.errors import ApiError
    from hejo_app.studio.development import Caller
    from hejo_app.studio.service import build_jobs

    jobs = build_jobs(tmp_path / "hejo.db", lambda *a: False, environ={})
    caller = Caller(server_id="local", profiles=frozenset({"atlas"}))
    assert jobs.command(caller, {"command": "list", "developer": "atlas"}) == {"items": [], "models": []}
    with pytest.raises(ApiError) as failure:
        jobs.command(caller, dict(command="create", request_id="r1", developer="atlas", beneficiary="atlas", target="tool",
                                  title="t", prompt="p"))
    assert failure.value.status in (403, 503)
