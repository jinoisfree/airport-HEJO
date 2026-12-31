"""등록부터 개발팀장의 읽기까지 실제 도구와 임시 DB로 확인한다."""

import asyncio
import json
import subprocess
from uuid import uuid4

from test_head_dev_integration import (Gate, Complete, Wait, HEAD_PROFILE, LEAD, asked, attached,
                                       async_test, make_env, send, start, tool, turns, wait_for)
from hejo_app.studio.devroom import DevroomOps


@async_test
async def test_direct_branches(hermes_home, tmp_path):
    repo = tmp_path.resolve() / "repo"
    repo.mkdir()
    for command in (["init", "-qb", "main"], ["-c", "user.name=Test", "-c", "user.email=user@example.com",
                                            "commit", "--allow-empty", "--no-gpg-sign", "-qm", "base"]):
        subprocess.run(["git", *command], cwd=repo, check=True, capture_output=True)
    (repo / "code.py").write_text("개발 표식")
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

        try:
            args = dict(title="작업", selector="main", implementation=worker, verification=verifier, instruction="첫 지시 " + worker + "가" * 42000)
            assert not (await register(**dict(args, selector="/other")))["ok"]
            out = await register(**args)
            assert out["ok"], out
            key = out["rows"][0]["branch_id"]
            assert (await register(**args)) == out
            assert env.runtime.store.scalar("SELECT count(*) FROM studio_branches") == 1
            listing = await asyncio.to_thread(tool, session, HEAD_PROFILE, action="dev_list")
            assert key in str(listing) and worker not in str(listing) and verifier not in str(listing)
            assert (await register(branch_id=key, instruction="추가 지시"))["ok"]
            assert (await register(branch_id=key, finish=True))["ok"]
            assert not (await register(branch_id=key, instruction="늦은 지시"))["ok"]
        finally:
            gate.open()
        await env.idle()
        await start(service, head)
        await env.idle()
        lead_session = turns(env, LEAD)[-1]["session"]
        ops = DevroomOps(jobs)

        async def read(**fields):
            raw = await asyncio.to_thread(ops.handle, LEAD, lead_session, dict(op="branch", **fields))
            assert worker not in raw and verifier not in raw and str(repo) not in raw
            return json.loads(raw)

        listing = await read()
        assert listing["ok"], listing
        assert key in str(listing) and "closed" in str(listing)
        result = (await read(branch_id=key, part="instructions"))["result"]
        text = result["text"]
        while "next" in result:
            result = (await read(branch_id=key, part="instructions", **{"from": result["next"]}))["result"]
            text += result["text"]
        assert "가" * 42000 in text and text.endswith("추가 지시")
        assert "개발 표식" in (await read(branch_id=key, part="changes"))["result"]["text"]
        files = (await read(branch_id=key, part="files"))["result"]["text"]
        document = files.split(" | ")[0]
        selected = await read(branch_id=key, part="changes", document=document)
        assert "개발 표식" in selected["result"]["text"]
        assert not (await read(branch_id=key, part="changes", document="code.py"))["ok"]
        assert not (await read(branch_id=key, part="instructions", document=document))["ok"]
        assert "읽지 못함" in (await read(branch_id=key, part="implementation"))["result"]["text"]
        # 팀장에게는 헤드가 등록한 갈래를 읽는 권한만 있다.
        before = env.runtime.store.scalar("SELECT data FROM studio_branches WHERE branch_id=?", (key,))
        for fields in (dict(args, implementation=str(uuid4())), dict(branch_id=key, verification=verifier),
                       dict(branch_id=key, finish=True), dict(session=worker), dict(branch_id=worker, part="changes"),
                       dict(branch_id=key, part="tell"), dict(branch_id=key, path="code.py")):
            assert not (await read(**fields))["ok"]
        store = env.runtime.store
        assert store.scalar("SELECT count(*) FROM studio_branches") == 1
        assert store.scalar("SELECT data FROM studio_branches WHERE branch_id=?", (key,)) == before
        for change, reset in [
            ("UPDATE projects SET customer_channel='example' WHERE id=(SELECT project_id FROM topics WHERE id=?)",
             "UPDATE projects SET customer_channel=NULL WHERE id=(SELECT project_id FROM topics WHERE id=?)"),
            ("UPDATE projects SET kind='finance' WHERE id=(SELECT project_id FROM topics WHERE id=?)",
             "UPDATE projects SET kind='general' WHERE id=(SELECT project_id FROM topics WHERE id=?)"),
            ("UPDATE studio_jobs SET beneficiary='other' WHERE head_topic_id=?",
             "UPDATE studio_jobs SET beneficiary='mira' WHERE head_topic_id=?"),
            ("UPDATE studio_jobs SET head_topic_id=NULL WHERE head_topic_id=?",
             "UPDATE studio_jobs SET head_topic_id=? WHERE lead='atlas'"),
        ]:
            store.run(change, (head,))
            assert key not in str(await read())
            assert not (await read(branch_id=key, part="instructions"))["ok"]
            store.run(reset, (head,))
        assert key in str(await read())
        env.runtime.store.run("UPDATE topics SET secret=1 WHERE id=?", (head,))
        assert key not in str(await read())
        assert not (await read(branch_id=key, part="changes"))["ok"]
        env.runtime.store.run("DELETE FROM topics WHERE id=?", (head,))
        assert env.runtime.store.scalar("SELECT count(*) FROM studio_branches") == 0


@async_test
async def test_material_keeps_shared_connection(hermes_home, tmp_path):
    from contextlib import contextmanager
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        head, _ = await asked(env)
        await start(service, head)
        await env.idle()
        session = turns(env, LEAD)[-1]["session"]
        events = []

        @contextmanager
        def shared():
            events.append("open")
            yield
            events.append("close")

        jobs._shared = shared
        jobs.reads.ask_material = lambda *a, **kw: events.append("material") or {}
        result = await asyncio.to_thread(DevroomOps(jobs).handle, LEAD, session, dict(op="material"))
        assert json.loads(result)["ok"] and events == ["open", "material", "close"]
