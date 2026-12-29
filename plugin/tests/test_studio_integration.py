"""개발실 요청과 응답을 계약 예제와 대조한다."""
import json
import os

import pytest
from harness import REPO_ROOT, DeviceKey, async_test, make_env
from hejo_app.studio.consent import fingerprint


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
        service.consent = lambda profile, operation, body, proof: profile == "atlas"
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
    from hejo_app import runtime

    assert json.loads(runtime.dispatch_studio("atlas", "absent", {"action": "list"})) == {"status": 503}


@async_test
async def test_startup_needs_a_registered_device_and_admin_evidence(hermes_home, monkeypatch, tmp_path):
    """시작 경로가 연결하는 동의와 검증 자료. 등록된 기기가 없으면 어떤 변경도 되지 않고, 관리자 자료가 없으면 설치본을 등록하지 않는다."""
    from hejo_app import runtime
    from hejo_app.studio import device_check, evidence
    from unittest.mock import Mock

    monkeypatch.setattr(device_check, "ROOT", tmp_path / "registry")  # 실제 관리자 폴더를 읽지 않는다
    monkeypatch.setattr(evidence, "_read", Mock(side_effect=FileNotFoundError))
    async with make_env(hermes_home) as env:
        assert (await env.post("/studio/consent", {})).status_code == 503
        runtime._attach_local_studio(env.runtime)
        env.fake.add_profile("atlas", "Atlas")
        assert (await env.post("/studio/consent", {"device": "x"})).status_code == 422
        ticket = await env.ok(await env.post("/studio/consent", {}))
        assert ticket["devices"] == [] and (ticket["uid"], ticket["gid"]) == (os.geteuid(), os.getegid())
        key = DeviceKey(tmp_path)
        body = dict(revision=0, service="calendar", scopes=["read"])
        digest = fingerprint("atlas", "connections", body)
        path = "/agents/atlas/studio/connections"
        for change in (body, dict(body, consent=key.proof(ticket, digest))):
            assert (await env.put(path, change)).status_code == 403
        assert (await env.get(path)).json() == {"revision": 0, "items": []}
        assert (await env.post("/studio/packages", example("packages-post")["request"]["body"])).status_code == 503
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
    request = dict(job_id="job", approval_id="ap", target="tool", remote="origin", branch="main", commit=first, base="", checkout=str(work),
                   address=str(remote))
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
    for bad in (dict(commit="HEAD"), dict(branch="--force"), dict(remote="-x"), dict(checkout="relative"), dict(address=""),
                dict(address=None)):
        with pytest.raises(ValueError):
            git_push(dict(request, **bad))


def _missing_discovery(home):
    """Paseo 홈·앱·명령이 모두 없는 사용자. 실제 기기의 설치 여부와 무관하게 재현한다."""
    from hejo_app.studio.paseo.discovery import Discovery

    def refuse(*_):
        raise AssertionError("Paseo에 연결하면 안 된다")

    return Discovery({}, user_home=home, targets=lambda: {}, connect=refuse, paseo_apps=(), which=lambda _: None)


def test_jobs_without_paseo_report_readiness_and_never_connect(tmp_path):
    """Paseo가 없으면 목록이 원인과 공식 안내를 알리고 기본 데몬에 붙지 않는다. 대화 연결이 없으면 생성은 503이다."""
    from hejo_app.errors import ApiError
    from hejo_app.studio.development import Caller
    from hejo_app.studio.service import build_jobs

    jobs = build_jobs(tmp_path / "hejo.db", lambda *a: False, environ={}, discovery=_missing_discovery(tmp_path))
    caller = Caller(server_id="local", profiles=frozenset({"atlas"}))
    listed = jobs.command(caller, {"command": "list", "developer": "atlas"})
    assert listed["items"] == [] and listed["models"] == []
    assert listed["readiness"]["state"] == "paseo_missing"
    assert listed["readiness"]["guide_url"] == "https://paseo.sh/download"
    with pytest.raises(ApiError) as failure:
        jobs.command(caller, dict(command="create", request_id="r1", developer="atlas", beneficiary="atlas", target="tool",
                                  title="t", prompt="p"))
    assert failure.value.status == 503 and failure.value.details.get("reason") == "paseo_missing"


@async_test
async def test_chat_mode_uses_general_chat_once_and_never_touches_paseo(hermes_home, tmp_path):
    """미설치 사용자의 개발실 대화: 일반 채팅 프로젝트의 주제 하나, 안내가 붙은 첫 메시지 하나, 직원 답 하나."""
    from hejo_app.studio.service import CHAT_PROJECT, ServiceChat, build_jobs

    async with make_env(hermes_home) as env:
        env.fake.add_profile("atlas", "Atlas")
        service = env.runtime.service
        service.studio_chat = ServiceChat(service)
        service.studio_jobs = build_jobs(tmp_path / "jobs.db", lambda *a: False, environ={}, chat=service.studio_chat,
                                         discovery=_missing_discovery(tmp_path))
        body = dict(command="create", request_id="req_chat_1", developer="atlas", beneficiary="atlas", target="tool",
                    title="Paseo 설치 문의", prompt="Paseo는 어떻게 설치해?", model=None, reasoning=None)
        first = await env.post("/studio/jobs", body)
        assert first.status_code == 200, first.text
        job = first.json()["job"]
        assert job["mode"] == "chat" and job["topic_id"] and job["models"] == [] and job["session"] is None
        again = await env.post("/studio/jobs", body)
        assert again.json()["job"]["job_id"] == job["job_id"] and again.json()["job"]["topic_id"] == job["topic_id"]
        await env.idle()
        store = env.runtime.store
        project = store.one("SELECT id FROM projects WHERE name = ?", (CHAT_PROJECT,))
        assert project is not None
        assert store.scalar("SELECT COUNT(*) FROM topics WHERE project_id = ?", (project["id"],)) == 1
        users = store.all("SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'user'", (job["topic_id"],))
        assert len(users) == 1
        assert "https://paseo.sh/download" in users[0]["text"] and users[0]["text"].endswith("Paseo는 어떻게 설치해?")
        assert store.scalar("SELECT COUNT(*) FROM deliveries WHERE topic_id = ?", (job["topic_id"],)) == 1
        status = (await env.post("/studio/jobs", dict(command="status", job_id=job["job_id"]))).json()
        assert [i["actor"] for i in status["timeline"]][:2] == ["user", "parent"]
        times = store.all("SELECT created_at FROM messages WHERE topic_id = ? ORDER BY seq", (job["topic_id"],))
        assert [i["at"] for i in status["timeline"]] == [row["created_at"] for row in times]
        assert status["job"]["state"] == "waiting" and "complete" in status["job"]["capabilities"]
        assert status["changes"] == {"files": [], "commits": []}
        refused = await env.post("/studio/jobs", dict(command="prepare_push", request_id="req_chat_2", job_id=job["job_id"],
                                                      revision=status["job"]["revision"]))
        assert refused.status_code == 409
        listed = (await env.post("/studio/jobs", dict(command="list", developer="atlas"))).json()
        assert listed["readiness"]["state"] == "paseo_missing" and listed["items"][0]["mode"] == "chat"
