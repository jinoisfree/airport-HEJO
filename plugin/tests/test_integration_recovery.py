"""작업 공간 생성과 재조회에서 같은 짝을 확인한다."""
import pytest

from harness import async_test, make_env
from seed import Seeder, customer_world
from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable

SESSION = "3b7f6e2e-0000-4000-8000-00000000abcd"


@pytest.mark.parametrize("existing", [False, True])
@pytest.mark.parametrize("defect", ["workspace", "session", "bad-id", "blank-workspace", None])
def test_workspace_and_agent_identity_before_link(monkeypatch, existing, defect):
    workspace = " " if defect == "blank-workspace" else "room"
    agent = {"id": "bad" if defect == "bad-id" else SESSION,
             "workspaceId": "other" if defect == "workspace" else workspace}
    record = {"phase": "completed", "workspaceId": workspace, "agentId": agent["id"]}
    if defect == "session":
        agent["id"] = "3b7f6e2e-0000-4000-8000-00000000abce"

    class Connection:
        created = 0

        def request(self, payload, response, **kwargs):
            if response == "creation.subscribe.response":
                return {"snapshot": record if existing else None}
            assert response == "workspace.create.response" and not existing
            self.created += 1
            return {"workspace": {"id": workspace}, "agent": agent, "creation": record}

    conn = Connection()
    client = PaseoConnector()
    monkeypatch.setattr(client, "_with", lambda action: action(conn))
    monkeypatch.setattr(client, "_fetch_agent", lambda connection, key: agent)

    def ensure():
        return client.ensure_workspace_session("one", cwd="/work/tool", title="작업",
                                               model=None, reasoning=None, prompt="확인", message_id="message")

    if defect:
        with pytest.raises(PaseoUnavailable) as caught:
            ensure()
        assert caught.value.code == "protocol"
    else:
        assert ensure() == {"workspace": workspace, "session": SESSION, "created": not existing}
    assert conn.created == int(not existing)


@async_test
async def test_queue_snapshot_and_steer_rejection_signal(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        rt = env.runtime
        seed = Seeder(rt)
        customer_world(seed)
        topic = "topic_example_11"
        for key in ("auto", "wake", "first", "second", "main", "steer"):
            seed.delivery(key, "msg_example_43", topic, "proj_example_5", "mira", "tsess_example_11",
                          "running" if key in ("main", "steer") else "queued")
        rt.store.run("UPDATE deliveries SET head_relay='report' WHERE id='auto'")
        rt.store.run("UPDATE deliveries SET head_wake='reminder' WHERE id='wake'")
        rt.store.run("UPDATE deliveries SET steer_of='main' WHERE id='steer'")

        def queue():
            page = rt.service.list_messages(topic, {"include_queue": "1"})
            return [d["id"] for d in page["delivery_queue"]]

        assert "delivery_queue" not in rt.service.list_messages(topic, {})
        assert queue() == ["main", "first", "second"]
        rt.announcer.topic(topic)
        seen = []
        monkeypatch.setattr(rt.bus, "emit", lambda event, data, **kw: seen.append((event, data)))
        rt.engine._detach_steer("steer", after="main")
        assert queue() == ["main", "first", "second", "steer"]
        assert [(e, d["reason"], d["takeoff"]) for e, d in seen if e == "topic.updated"] == [
            ("topic.updated", "status", False)]
        rt.store.run("UPDATE deliveries SET state='failed' WHERE id='first'")
        assert queue() == ["main", "second", "steer"]


@pytest.mark.parametrize("scope", ["topics", "projects"])
@async_test
async def test_delete_removes_derived_topic_markers(hermes_home, scope):
    from cost.test_status_path import only_record, open_approval, release_approval, stage

    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        approval, gate = await open_approval(env, topic, "atlas", "status-delete")
        await release_approval(env, approval, gate)
        item = await only_record(env, topic)
        await env.ok(await env.delete(f"/head/memory/{item['id']}"))
        store = env.runtime.store
        markers = ("head_status." + topic, "head_status_deleted." + topic)
        count = "SELECT COUNT(*) FROM meta WHERE key IN (?,?)"
        assert store.scalar(count, markers) == 2
        origin = store.one("SELECT id,seq FROM messages WHERE topic_id=? ORDER BY seq LIMIT 1", (topic,))
        env.runtime.head.mem.save_summary_gaps(topic, {origin["id"]: origin["seq"]})
        assert topic in env.runtime.head.mem.summary_gaps()
        target = topic if scope == "topics" else project
        await env.ok(await env.delete(f"/{scope}/{target}"))
        assert store.scalar(count, markers) == 0
        assert topic not in env.runtime.head.mem.summary_gaps()
    async with make_env(hermes_home) as reopened:
        assert reopened.runtime.store.scalar(count, markers) == 0
        assert topic not in reopened.runtime.head.mem.summary_gaps()
