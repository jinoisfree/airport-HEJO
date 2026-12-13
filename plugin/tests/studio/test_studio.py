"""AC4. 계약 예제와 임시 DB, 검증 기록·격리 실행 대역."""

import json
import os
import socket
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

import pytest

from hejo_app.clock import SystemClock
from hejo_app.errors import ApiError
from hejo_app.store import Store
from hejo_app.studio import StudioService, make_handler
from hejo_app.studio.ipc import receive, send


def example(name):
    directory = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
    return json.loads((directory / f"studio-{name}-ok.json").read_text())


PACKAGE = example("packages-post")["request"]["body"]
UPDATE = dict(PACKAGE, version="2.0.0", sha256="c" * 64, commit="d" * 40)
GRANT = example("grants-put")["request"]["body"]
CONNECT = example("connections-put")["request"]["body"]
DELETE = example("connections-delete")["request"]["body"]
CALL = dict(action="invoke", name="daily-report")


@pytest.fixture
def studio(hermes_home):
    store = Store(hermes_home / "hejo.db", SystemClock())
    records = {("tool", "daily-report", i["version"]): i for i in (PACKAGE, UPDATE)}
    service = StudioService(store, verified=lambda *key: records.get(key),
                            consent=lambda *_: True, execute=lambda manifest, *_: manifest["version"])
    store.run("INSERT INTO projects(id,name,created_at,updated_at) VALUES ('p','p','t','t')")
    store.run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) VALUES ('t','p',1,'x','t','t')")
    store.run("INSERT INTO messages(id,topic_id,seq,author_kind,state,created_at) VALUES ('m','t',1,'user','done','t')")
    for name in ("atlas", "mira"):
        store.run("""INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at)
            VALUES (?,'t',?,?,'t')""", (name, name, name + "-stored"))
        store.run("""INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,topic_session,state,created_at)
            VALUES (?,'m','t','p',?,?,'running','t')""", (name, name, name))
        assert service.bind(name, name + "-stored", name + "-active", name)
    yield service
    store.close()


def denied(status, fn, *args):
    with pytest.raises(ApiError) as exc:
        fn(*args)
    assert exc.value.status == status


def test_examples_and_live_versions(studio):
    assert studio.register(PACKAGE) == example("packages-post")["response"]
    assert studio.register(PACKAGE) == example("packages-get")["response"]
    studio.register(UPDATE)
    for name in ("atlas", "mira"):
        assert studio.grants(name) == example("grants-get")["response"]
        assert studio.change_grant(name, GRANT) == example("grants-put")["response"]
        denied(403, studio.dispatch, name, name + "-active", CALL)
        assert studio.connections(name) == example("connections-get")["response"]
        assert studio.change_connection(name, CONNECT) == example("connections-put")["response"]
    change = dict(GRANT, action="update", version="2.0.0", revision=1)
    studio.change_grant("atlas", change)
    assert studio.dispatch("atlas", "atlas-active", CALL) == "2.0.0"
    assert studio.dispatch("mira", "mira-active", CALL) == "1.0.0"
    studio.change_grant("atlas", dict(GRANT, action="rollback", revision=2))
    assert studio.dispatch("atlas", "atlas-active", CALL) == "1.0.0"
    studio.change_grant("atlas", dict(GRANT, action="revoke", revision=3))
    denied(403, studio.dispatch, "atlas", "atlas-active", CALL)
    assert studio.dispatch("mira", "mira-active", CALL) == "1.0.0"


def test_denied_writes_and_concurrency(studio):
    denied(503, StudioService(studio.store).register, PACKAGE)
    denied(403, studio.register, dict(PACKAGE, sha256="d" * 64))
    denied(422, studio.register, dict(PACKAGE, path="extra"))
    studio.register(PACKAGE)
    denied(409, studio.register, dict(PACKAGE, description="changed"))
    studio.verified = lambda *_: dict(UPDATE, dependencies=["skill:missing@1.0.0"])
    denied(404, studio.register, studio.verified())
    studio.verified = lambda *_: dict(UPDATE, dependencies=["tool:daily-report@2.0.0"])
    denied(409, studio.register, studio.verified())
    assert studio.packages() == {"items": [PACKAGE]}
    studio.verified = lambda *_: PACKAGE
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = [pool.submit(studio.change_grant, "atlas", GRANT) for _ in range(2)]
    assert sorted(f.exception().status if f.exception() else 200 for f in futures) == [200, 409]
    studio.consent = lambda *_: False
    denied(403, studio.change_grant, "atlas", dict(GRANT, action="revoke", revision=1))
    assert studio.grants("atlas") == example("grants-put")["response"]


def test_revoked_during_call(studio):
    studio.register(PACKAGE)
    studio.change_grant("atlas", GRANT)
    studio.change_connection("atlas", CONNECT)

    def execute(manifest, args, check_access):
        result = studio.change_connection("atlas", DELETE, revoke=True)
        assert result == example("connections-delete")["response"]
        check_access()
        pytest.fail("철회 후 서비스 호출 허용")

    studio.execute = execute
    denied(403, studio.dispatch, "atlas", "atlas-active", CALL)


def test_skill_dependency_requires_current_grant_and_verified_install(studio):
    skill = dict(PACKAGE, kind="skill", name="format-report", scopes=[], service="",
                 dependencies=["tool:daily-report@1.0.0"])
    installed = {"tool": PACKAGE, "skill": skill}
    studio.verified = lambda kind, *_: installed[kind]
    studio.register(PACKAGE)
    studio.register(skill)
    studio.change_grant("atlas", dict(GRANT, kind="skill", name="format-report"))
    studio.change_connection("atlas", CONNECT)
    args = {"action": "read_skill", "name": "format-report"}
    denied(403, studio.dispatch, "atlas", "atlas-active", args)
    studio.change_grant("atlas", dict(GRANT, revision=1))
    assert studio.dispatch("atlas", "atlas-active", args) == "1.0.0"
    installed["tool"] = dict(PACKAGE, sha256="e" * 64)
    denied(403, studio.dispatch, "atlas", "atlas-active", args)


def test_failed_update_preserves_pointer_and_old_scope_is_insufficient(studio):
    expanded = dict(UPDATE, scopes=["read", "export"])
    records = {"1.0.0": PACKAGE, "2.0.0": expanded}
    studio.verified = lambda kind, name, version: records[version]
    studio.register(PACKAGE)
    studio.register(expanded)
    studio.change_grant("atlas", GRANT)
    studio.change_connection("atlas", CONNECT)
    update = dict(GRANT, action="update", version="2.0.0", revision=1)
    records["2.0.0"] = None
    denied(403, studio.change_grant, "atlas", update)
    assert studio.dispatch("atlas", "atlas-active", CALL) == "1.0.0"
    records["2.0.0"] = expanded
    studio.change_grant("atlas", update)
    denied(403, studio.dispatch, "atlas", "atlas-active", CALL)
    studio.change_connection("atlas", dict(CONNECT, scopes=["read", "export"], revision=1))
    assert studio.dispatch("atlas", "atlas-active", CALL) == "2.0.0"


def test_identity_and_reconnection(studio):
    ctx = SimpleNamespace(profile_name="atlas")
    tool = make_handler(ctx, lambda: "atlas", studio.dispatch)
    args = {"action": "list"}
    assert json.loads(tool(args, session_id="atlas-active")) == {"items": [], "revision": 0}
    assert json.loads(tool(args))["status"] == 403
    assert json.loads(tool(dict(args, profile="atlas"), session_id="atlas-active"))["status"] == 403
    assert json.loads(tool(args, session_id="mira-active"))["status"] == 403
    assert json.loads(tool(args, session_id="atlas-stored"))["status"] == 403
    studio.bind("mira", "mira-stored", "atlas-active", "mira")
    assert json.loads(tool(args, session_id="atlas-active"))["status"] == 403
    token = studio.bind("atlas", "atlas-stored", "new", "atlas")
    assert json.loads(tool(args, session_id="atlas-active"))["status"] == 403
    ctx.profile_name = "mira"
    assert json.loads(tool(args, session_id="new"))["status"] == 403
    studio.unbind(token)
    denied(403, studio.dispatch, "atlas", "new", args)


def test_peer_profile_and_replay(studio):
    req = dict(version=1, id=str(uuid.uuid4()), action="list", session_id="atlas-active",
               profile="atlas", args={"action": "list"})

    def invoke(profile):
        client, server = socket.socketpair()
        with client, server:
            send(client, req)
            studio.serve_peer(server, lambda pid: profile if pid == os.getpid() else None)
            return receive(client)["status"]

    assert invoke("mira") == 403
    assert invoke("atlas") == 200
    assert invoke("atlas") == 403
