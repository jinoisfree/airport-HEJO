import asyncio
import json
import subprocess
from uuid import uuid4

from test_head_dev_integration import (Gate, Complete, Wait, HEAD_PROFILE, asked, attached,
                                       async_test, make_env, send, tool, turns, wait_for)
from hejo_app.studio.development import branches
from hejo_app.subtask_watch import SubtaskWatch
from test_subtask_watch import Port


@async_test
async def test_optional(hermes_home, tmp_path):
    repo = tmp_path.resolve() / "repo"
    repo.mkdir()
    for command in (["init", "-qb", "main"], ["-c", "user.name=Test", "-c", "user.email=user@example.com",
                                            "commit", "--allow-empty", "--no-gpg-sign", "-qm", "base"]):
        subprocess.run(["git", *command], cwd=repo, check=True, capture_output=True)
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, repo)
        head, _ = await asked(env)
        gate = Gate()
        env.fake.script(HEAD_PROFILE, Wait(gate), Complete(text="등록"))
        await send(env, head, "갈래를 등록해", to=[HEAD_PROFILE])
        await wait_for(lambda: len(turns(env, HEAD_PROFILE)) == 2)
        session = turns(env, HEAD_PROFILE)[-1]["session"]
        worker, verifier = str(uuid4()), str(uuid4())

        async def register(**fields):
            return await asyncio.to_thread(tool, session, HEAD_PROFILE, action="dev_branch", **fields)

        def row(key):
            return json.loads(service.store.scalar("SELECT data FROM studio_branches WHERE branch_id=?", (key,)))

        try:
            args = dict(title="작업", selector="main", implementation=worker, instruction="첫 지시")
            out = await register(**args)
            assert out["ok"], out
            key = out["rows"][0]["branch_id"]
            assert "아직" in branches.inspect(str(repo), row(key), "verification", None)["text"]
            jobs.connector = port = Port(worker, str(repo))
            watch = SubtaskWatch(service)
            await watch.tick()
            assert port.reads == 1
            item, = watch.get(head)["items"]
            assert (item["id"], item["title"], item["state"], item["phase"]) == (
                key, "작업", "working", "building")
            assert worker not in str(item) and str(repo) not in str(item)
            assert not (await register(branch_id=key, verification=worker))["ok"]
            assert not (await register(branch_id=key, verification="bad"))["ok"]
            assert (await register(branch_id=key, verification=verifier))["ok"]
            assert row(key)["verification"] == verifier
            other = str(uuid4())
            assert (await register(branch_id=key, verification=other))["ok"]
            assert row(key)["verification"] == other
            assert await register(**args) == out
            second = (await register(**dict(args, title="둘")))["rows"][0]["branch_id"]
            assert row(key)["batch"] == row(second)["batch"]
            for k in (key, second):
                assert (await register(branch_id=k, finish=True))["ok"]
            assert not (await register(branch_id=key, verification=verifier))["ok"]
            third = (await register(**dict(args, title="셋")))["rows"][0]["branch_id"]
            assert row(key)["batch"] != row(third)["batch"]
        finally:
            gate.open()
        await env.idle()
