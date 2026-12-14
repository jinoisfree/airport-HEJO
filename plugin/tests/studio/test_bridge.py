"""임시 설치 사본과 실제 로컬 소켓을 쓰고 신원과 승인 서비스만 대역으로 둔다."""
import base64
import hashlib
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest
from harness import async_test, make_env
from hejo_app.errors import ApiError
from hejo_app.studio.bridge import StudioBridge
from hejo_app.studio.ipc import StudioListener, UnixRelay, receive, send


class Helper:
    def __init__(self, folder, kind="skill"):
        metadata = dict(kind=kind, name="demo", version="1.0.0", features=[], scopes=[],
                        service="", dependencies=[], description="test")
        source = "SKILL.md" if kind == "skill" else "src/demo.py"
        files = {source: base64.b64encode(b"example").decode(),
                 "manifest.json": base64.b64encode(json.dumps(metadata).encode()).decode()}
        data = json.dumps(files, sort_keys=True, separators=(",", ":")).encode()
        sha = hashlib.sha256(data).hexdigest()
        self.path = folder / "Artifacts" / sha
        self.path.parent.mkdir(mode=0o700)
        self.path.write_bytes(data)
        self.path.chmod(0o400)
        self.manifest = dict(metadata, sha256=sha, commit="c" * 40)
        self.permits = set()
        self.approved = True
        self.repo = f"example-{kind}s"

    def serve_peer(self, sock, policy):
        request = receive(sock)
        if request["action"] == "verification":
            result = dict(approved=self.approved, repository=self.repo, manifest=self.manifest, private=True,
                          commit=self.manifest["commit"], sha256=self.manifest["sha256"],
                          checks=dict(privacy=True, history=True, tests=True, review=True))
        elif request["action"] == "consume-consent":
            digest = request["payload"]["sha256"]
            result = dict(consumed=digest if digest in self.permits else None)
            self.permits.discard(digest)
        else:
            job = request["payload"]
            result = dict(id=job["id"], commit=job["commit"], sha256=job["sha256"], output="done",
                          outputSHA256=hashlib.sha256(b"done").hexdigest(), writersStopped=True, exitCode=0)
        send(sock, dict(id=request["id"], status=200, result=result))


@async_test
async def test_bound_skill_and_explicit_consent(hermes_home, monkeypatch):
    from hejo_app.studio import evidence
    targets = {k: evidence.Target(k, f"example-{k}s", "private", "main", (), "/tmp/example") for k in ("tool", "skill")}
    monkeypatch.setattr(evidence, "load_targets", lambda root=None: targets)
    with TemporaryDirectory(dir="/tmp") as tmp:
        folder = Path(tmp)
        helper = Helper(folder)
        signed = lambda pid: pid == os.getpid()
        bridge = StudioBridge(folder, signed, lambda pid: "atlas" if signed(pid) else None)
        server = StudioListener(folder / "IPC/helper.sock", helper, signed).start()
        try:
            async with make_env(hermes_home) as env:
                env.fake.add_profile("atlas", "Atlas")
                env.runtime.attach_studio(bridge)
                studio = env.runtime.service.studio
                with pytest.raises(RuntimeError):
                    env.runtime.attach_studio(bridge)
                helper.approved = False
                assert (await env.post("/studio/packages", helper.manifest)).status_code == 403
                helper.approved = True
                helper.repo = "example-tools"
                assert (await env.post("/studio/packages", helper.manifest)).status_code == 403
                helper.repo = "example-skills"
                assert (await env.post("/studio/packages", helper.manifest)).status_code == 200
                body = dict(action="grant", kind="skill", name="demo", version="1.0.0", revision=0)
                url = "/agents/atlas/studio/grants"
                assert (await env.put(url, body)).status_code == 403
                data = dict(body=body, operation="grants", profile="atlas")
                helper.permits.add(hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest())
                assert (await env.put(url, body)).status_code == 200
                assert not helper.permits
                assert (await env.put(url, body)).status_code == 409
                store = env.runtime.store
                store.run("INSERT INTO projects(id,name,created_at,updated_at) VALUES ('p','p','t','t')")
                store.run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) VALUES ('t','p',1,'x','t','t')")
                store.run("INSERT INTO messages(id,topic_id,seq,author_kind,state,created_at) VALUES ('m','t',1,'user','done','t')")
                store.run("INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at) VALUES ('s','t','atlas','stored','t')")
                store.run("""INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,topic_session,state,created_at)
                            VALUES ('d','m','t','p','atlas','s','running','t')""")
                token = studio.bind("atlas", "stored", "active", "d")
                relay = UnixRelay(folder / "IPC/gateway.sock", signed)
                args = dict(action="read_skill", name="demo")
                assert relay("atlas", "active", args) == dict(version="1.0.0", instructions="example")
                helper.path.chmod(0o600)
                with pytest.raises(ApiError):
                    relay("atlas", "active", args)
                helper.path.write_bytes(b"changed")
                helper.path.chmod(0o400)
                with pytest.raises(ApiError):
                    relay("atlas", "active", args)
                studio.unbind(token)
                with pytest.raises(ApiError):
                    relay("atlas", "active", dict(action="list"))
            assert not (folder / "IPC/gateway.sock").exists()
        finally:
            server.close()


def test_local_tool_only_and_untrusted_peer():
    with TemporaryDirectory(dir="/tmp") as tmp:
        folder = Path(tmp)
        helper = Helper(folder, "tool")
        signed = lambda pid: pid == os.getpid()
        bridge = StudioBridge(folder, signed, lambda _: None)
        server = StudioListener(folder / "IPC/helper.sock", helper, signed).start()
        try:
            tool = dict(helper.manifest, kind="tool")
            args = {"action": "invoke", "input": "sample"}
            assert bridge.execute(tool, args, lambda: tool) == {"version": tool["version"], "output": "done"}
            with pytest.raises(ApiError) as denied:
                bridge.execute(dict(tool, service="reports", scopes=["read"]), args, lambda: tool)
            assert denied.value.status == 403
            with pytest.raises(ApiError) as denied:
                StudioBridge(folder, lambda _: False, lambda _: None).verified("skill", "demo", "1.0.0")
            assert denied.value.status == 403
        finally:
            server.close()


@async_test
async def test_untrusted_endpoint_cannot_break_existing_runtime(hermes_home):
    from fake_hermes import FakeHermes
    from hejo_app.runtime import build_runtime

    with TemporaryDirectory(dir="/tmp") as tmp:
        folder = Path(tmp)
        directory = folder / "IPC"
        directory.mkdir(mode=0o700)
        marker = directory / "gateway.sock"
        marker.write_bytes(b"reserved")
        fake = FakeHermes.with_team()
        bridge = StudioBridge(folder, lambda _: False, lambda _: None)
        runtime = build_runtime(hermes_home, fake, fake, studio_bridge=bridge)
        try:
            assert runtime.studio_listener is None
            assert runtime.service.studio.verified is None
            assert marker.read_bytes() == b"reserved"
            assert (await runtime.service.list_agents())["items"]
        finally:
            await runtime.shutdown()
