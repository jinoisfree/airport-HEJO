"""헤드 관리를 끄거나 주제를 지운 뒤 기억이 다시 보이거나 정리 모델에 넘어가지 않는다."""

import asyncio
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace

import pytest

from fake_hermes import Complete, Delta
from harness import async_test, make_env
from hejo_app.constants import HEAD_RESUMMARIZE_AFTER_REWRITES
from hejo_app.head.connect import Connector
from hejo_app.head.consolidate import Consolidator
from hejo_app.head.scope import Scope
from hejo_app.head.summarizer import Summarizer
from hejo_app.head.types import JOB_CONSOLIDATE, JOB_SUMMARIZE, ConnectResult

from .conftest import Seed
from .test_consolidate import _long_topic, _upsert, ops, verdicts
from .test_worker import Office, keep, make, office, op  # noqa: F401 - office는 고정 장치다


@pytest.mark.parametrize("step", ["restore", "delete_next", "managed_delete", "project_summary", "resummarize"])
@async_test
async def test_deleted_contributor_stays_with_the_text_while_managed(hermes_home, step):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        pid = w.seed.project("별도 프로젝트", members=("mira", "lead", "hera"))
        a, b = w.seed.topic(pid), w.seed.topic(pid)
        w.say(a, "직원표식", "mira")
        w.say(b, "다른 질문", "lead")
        sources = (w.src(a, 1, 2), w.src(b, 1, 2))
        if step == "delete_next":
            c = w.seed.topic(pid)
            w.say(c, "마지막 질문", "hera")
            sources += (w.src(c, 1, 2),)
        if step == "resummarize":
            mid = w.add("직원표식", *sources, kind="topic_summary", topic_id=b)
            w.mem.update(mid, rewrites=HEAD_RESUMMARIZE_AFTER_REWRITES + 1)
        else:
            mid = w.mem.add(kind="project_summary", project_id=pid, line="직원표식", sources=sources).id
        if step == "restore":
            w.mem.update(mid, line="직원표식 수정", run_id="c_new")
        elif step in ("delete_next", "managed_delete"):
            w.api.patch_memory(mid, {"body": "직접 쓴 내용"})

        if step != "managed_delete":
            w.scope.set_managed("mira", False)
        item, history = w.mem.get(mid), w.mem.history(mid)
        await env.ok(await env.delete(f"/topics/{a}"))
        assert w.mem.get(mid) == replace(item, zone="out") and w.mem.history(mid) == history
        if step != "managed_delete":
            assert not w.call("read", memory_id=mid)["ok"]
            w.scope.set_managed("mira", True)
        if step == "restore":
            assert w.cons.revert("c_new")["reverted"] == 1
            assert w.mem.get(mid).line == "직원표식"
        elif step == "delete_next":
            assert "mira" in w.mem.sources(mid)[0].profiles
            await env.ok(await env.delete(f"/topics/{b}"))
            assert w.mem.get(mid) == replace(item, zone="out") and w.mem.history(mid) == history
        elif step in ("project_summary", "resummarize"):
            if step == "project_summary":
                w.answers = [[{"op": "project_summary", "project_id": pid, "line": "직원표식 갱신", "body": "요약"}],
                             verdicts((1, True))]
            else:
                w.answers = [[], [_upsert("직원표식 갱신")]]
            await w.cons.run()
            assert "직원표식" in w.asked[0 if step == "project_summary" else 1]
            assert w.mem.get(mid).line == "직원표식 갱신"

        connector = Connector(w.mem, w.scope, lambda req: None, finance_lead=lambda: "")

        def visible():
            results = (w.call("read", memory_id=mid), w.call("search", query="직원표식"), w.call("index"),
                       connector._brief(w.mem.project(pid), "lead", (mid,), ""))
            return ["직원표식" in str(result) for result in results]

        assert visible() == [True] * 4
        assert all("mira" not in s["profiles"] for s in w.api.get_memory(mid)["sources"])
        w.scope.set_managed("mira", False)
        assert visible() == [False] * 4
        assert not w.scope.purge_plan("mira").rebuild_topics
        w.worker.request_purge("mira")
        await w.worker.drain()
        w.scope.set_managed("mira", True)
        assert visible() == [True] * 4


def test_managed_last_source_does_not_delete_or_prevent_restore(office):
    w = office
    w.scope.set_managed("atlas", False)
    mid = w.mem.add(kind="project_summary", line="이전 요약", project_id=w.mem.topic(w.t1).project_id,
                    sources=(w.src(w.t5, 1, 2),)).id
    item = w.mem.update(mid, line="현재 요약", run_id="c_new")
    with w.mem.txn():
        w.mem.out_zone(topic_ids=[w.t5], unmanaged={"atlas"})
        w.raw("DELETE FROM topics WHERE id = ?", w.t5)
    assert w.mem.get(mid) == item and not w.mem.sources(mid)
    assert w.cons.revert("c_new")["reverted"] == 1
    assert "이전 요약" in str(w.call("read", memory_id=mid))


@async_test
async def test_hidden_project_line_is_not_a_source_of_a_fresh_summary(office):
    w = office
    pid = w.mem.topic(w.t1).project_id
    mid = w.mem.add(kind="project_summary", line="직원표식", project_id=pid,
                    sources=(w.src(w.t5, 1, 2), w.src(w.t1, 1, 2))).id
    w.scope.set_managed("mira", False)
    w.answers = [[{"op": "project_summary", "project_id": pid, "line": "새로 쓴 요약", "body": "본문"}],
                 verdicts((1, True))]
    await w.cons.run()
    assert all("직원표식" not in prompt for prompt in w.asked)
    assert "새로 쓴 요약" in str(w.call("read", memory_id=mid))
    assert all("mira" not in s.profiles for s in w.mem.sources(mid))


@pytest.mark.parametrize("same_range", [False, True])
@async_test
async def test_merged_contributor_keeps_carried_profiles(hermes_home, same_range):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        keep_id = w.add("남은 결정", w.src(w.t1, 3, 4) if same_range else w.src(w.t1, 1, 2))
        drop = w.add("직원표식", w.src(w.t1, 3, 4), w.src(w.t5, 1, 2))
        w.scope.set_managed("mira", False)
        await env.ok(await env.delete(f"/topics/{w.t5}"))
        w.scope.set_managed("mira", True)
        w.answers = [[{"op": "merge", "keep": keep_id, "drop": [drop], "line": "직원표식 합침", "body": "본문"}],
                     verdicts((1, True))]
        await w.cons.run()
        assert w.mem.get(keep_id).line == "직원표식 합침"
        assert len(w.api.get_memory(keep_id)["sources"]) == (1 if same_range else 2)
        w.scope.set_managed("mira", False)
        assert not w.call("read", memory_id=keep_id)["ok"]
        w.scope.set_managed("mira", True)
        assert "직원표식 합침" in str(w.call("read", memory_id=keep_id))


@pytest.mark.parametrize("purge_first", [True, False])
@async_test
async def test_delete_one_source_keeps_edited_summary_hidden_until_managed(hermes_home, purge_first):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        pid = w.mem.topic(w.t1).project_id
        kept = w.src(w.t1, 1, 2)
        other = w.add("남는 결정", kept)
        mid = w.mem.add(kind="project_summary", line="직원표식", project_id=pid,
                        sources=(w.src(w.t5, 1, 2), kept)).id
        w.mem.link(mid, other, "related", "연결 유지")
        w.api.patch_memory(mid, {"body": "직접 쓴 내용"})
        connector = Connector(w.mem, w.scope, lambda req: None, finance_lead=lambda: "")

        def reads():
            return (str(w.call("read", memory_id=mid)), str(w.call("search", query="직원표식")),
                    str(w.call("index")), connector._brief(w.mem.project(pid), "lead", (mid,), ""))

        assert all("직원표식" in result for result in reads())
        item, history, links = w.mem.get(mid), w.mem.history(mid), w.mem.links(mid)
        w.scope.set_managed("mira", False)
        w.worker.request_purge("mira")
        if purge_first:
            await w.worker.drain()
        await env.ok(await env.delete(f"/topics/{w.t5}"))
        assert w.mem.get(mid) == replace(item, zone="out")
        assert not w.scope.purge_plan("mira").rebuild_topics
        await w.worker.drain()
        assert w.mem.history(mid) == history and w.mem.links(mid) == links
        assert w.mem.get(other) is not None
        assert all("직원표식" not in result and "직접 쓴 내용" not in result for result in reads())
        w.scope.set_managed("mira", True)
        assert all("직원표식" in result for result in reads())
        assert "직접 쓴 내용" in str(w.call("read", memory_id=mid))
        assert w.api.get_memory(mid)["sources"] == [
            {"topic_id": w.t1, "seq_from": 1, "seq_to": 2, "profiles": ["lead"]}]
        assert "mira" not in str(w.call("read", memory_id=mid))
        # 남은 대화의 질문을 지워도 그 주제에 없던 직원을 참여자로 돌려주지 않는다.
        w.raw("UPDATE messages SET cleared = 1, text = '' WHERE topic_id = ? AND seq = 1", w.t1)
        assert w.api.get_memory(mid)["sources"][0]["profiles"] == ["lead"]
        w.scope.set_managed("mira", False)
        assert not w.scope.purge_plan("mira").rebuild_topics
        assert not w.call("read", memory_id=mid)["ok"]


@pytest.mark.parametrize("mixed", [True, False])
@async_test
async def test_deleted_source_keeps_removed_project_summary_from_regenerating(hermes_home, mixed):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        pid = w.mem.topic(w.t1).project_id
        sources = (w.src(w.t5, 1, 2),) + ((w.src(w.t1, 1, 2),) if mixed else ())
        mid = w.mem.add(kind="project_summary", line="지운표식", project_id=pid, sources=sources).id
        w.api.delete_memory(mid)
        removed = w.mem.get(mid)
        w.scope.set_managed("mira", False)
        await env.ok(await env.delete(f"/topics/{w.t5}"))
        assert w.mem.get(mid) == (replace(removed, zone="out") if mixed else removed)
        w.worker.request_purge("mira")
        await w.worker.drain()
        w.scope.set_managed("mira", True)
        w.answers = [[{"op": "project_summary", "project_id": pid, "line": "재생성", "body": "요약"}],
                     '{"verdicts":[{"index":1,"ok":true}]}']
        await w.cons.run()
        assert pid in w.asked[-1] and "지운표식" not in w.asked[-1]
        assert not w.mem.items(kinds=("project_summary",), project_id=pid)
        assert w.mem.get(mid).status == "removed"


@async_test
async def test_edited_summary_without_remaining_source_stays_private(hermes_home):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        mid = w.mem.add(kind="project_summary", line="직원표식", project_id=w.mem.topic(w.t1).project_id,
                        sources=(w.src(w.t5, 1, 2),)).id
        w.api.patch_memory(mid, {"body": "직접 쓴 내용"})
        w.scope.set_managed("mira", False)
        await env.ok(await env.delete(f"/topics/{w.t5}"))
        assert not w.call("read", memory_id=mid)["ok"]
        assert not w.search.search("직원표식")
        assert w.mem.get(mid) is None


@pytest.mark.parametrize("change_source", [False, True])
@async_test
async def test_revert_retains_hidden_profile_of_deleted_source(hermes_home, change_source):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        mid = w.mem.add(kind="project_summary", line="이전 요약", project_id=w.mem.topic(w.t1).project_id,
                        sources=(w.src(w.t5, 1, 2), w.src(w.t1, 1, 2))).id
        if change_source:
            w.say(w.t2, "새 출처", "mira")
            w.mem.update(mid, line="최근 요약", run_id="c_new", sources=(w.src(w.t2, 7, 8), w.src(w.t1, 1, 2)))
        else:
            w.mem.update(mid, line="최근 요약", run_id="c_new")
        w.scope.set_managed("mira", False)
        await env.ok(await env.delete(f"/topics/{w.t5}"))
        assert w.cons.revert("c_new")["reverted"] == 1
        assert not w.call("read", memory_id=mid)["ok"]
        w.scope.set_managed("mira", True)
        assert "이전 요약" in str(w.call("read", memory_id=mid))


@pytest.mark.parametrize("change,attempt", [("delete", 1), ("delete", 2), ("revoke", 1), ("revoke", 2), ("none", 0)])
@async_test
async def test_worker_checks_before_each_submit(mem, seed, clock, monkeypatch, change, attempt):
    scope = Scope(mem)
    scope.assign("default", "")
    worker, fake, _ = make(mem, clock, scope)
    worker.summarizer = Summarizer(mem, keep, scope)
    tid = seed.topic(seed.project())
    seed.agent(tid, "mira", "미전송표식")
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    sent = []

    async def delayed(request):
        for n in (1, 2):  # 최초 제출과 연결 복구 뒤의 재제출
            if n == attempt:
                if change == "delete":
                    mem.store.run("DELETE FROM topics WHERE id = ?", (tid,))
                else:
                    scope.set_managed("mira", False)
            check = getattr(request, "before_submit", None)
            if check:
                check()
            sent.append(request.text)
        yield {"type": "completed", "status": "complete", "text": ops()}

    monkeypatch.setattr(fake, "run_turn", delayed)
    assert await worker.run_once()
    assert len(sent) == (attempt - 1 if attempt else 2)
    assert all("미전송표식" in text for text in sent)
    assert mem.state().hour_turns == 1 and not mem.state().pause_reason
    if attempt:
        pending = mem.job(job.id)
        assert (pending.state, pending.attempts, mem.cursor(tid)) == ("queued", 0, 0)
    else:
        assert mem.cursor(tid) == 1


@pytest.mark.parametrize("case", ["mixed", "single", "project", "revert", "still_hidden"])
@async_test
async def test_delete_source_does_not_unhide_memory(hermes_home, case):
    async with make_env(hermes_home) as env:
        w = Office(env.runtime.head.mem, Seed(env.runtime.store, env.clock), env.clock)
        gone = w.t5
        if case == "project":
            gone = w.seed.topic(w.seed.project())
            w.say(gone, "직원표식", "mira")
        kept = w.src(w.t1, 1, 2)
        sources = (w.src(gone, 1, 2),) + (() if case == "single" else (kept,))
        if case == "still_hidden":
            w.say(w.t2, "직원표식", "mira")
            sources += (w.src(w.t2, 7, 8),)
        if case == "project":
            mid = w.mem.add(kind="user_fact", line="직원표식", sources=sources).id
        else:
            mid = w.mem.add(kind="project_summary", line="직원표식", project_id=w.mem.topic(w.t1).project_id,
                            sources=sources).id
        assert w.call("read", memory_id=mid)["ok"]
        if case == "still_hidden":
            w.api.patch_memory(mid, {"body": "직접 쓴 내용"})
        w.scope.set_managed("mira", False)
        w.worker.request_purge("mira")
        if case != "single":
            await w.worker.drain()
            assert w.mem.get(mid) is not None
        assert not w.call("read", memory_id=mid)["ok"]
        if case == "revert":
            w.mem.update(mid, line="허용된 새 요약", sources=(kept,), run_id="c_new")
        path = f"/projects/{w.mem.topic(gone).project_id}" if case == "project" else f"/topics/{gone}"
        await env.ok(await env.delete(path))
        assert w.mem.topic(gone) is None
        if case == "revert":
            assert w.cons.revert("c_new")["reverted"] == 0
            assert "허용된 새 요약" in str(w.call("read", memory_id=mid))
        else:
            assert not w.call("read", memory_id=mid)["ok"]
        await w.worker.drain()
        assert "직원표식" not in str(w.call("read", memory_id=mid))
        if case == "still_hidden":
            w.scope.set_managed("mira", True)
            assert "직접 쓴 내용" in str(w.call("read", memory_id=mid))


@pytest.mark.parametrize("action", ["read", "search", "index", "connect"])
def test_purge_between_memory_and_sources_does_not_disclose(office, action, monkeypatch):
    w = office
    mid = w.add("직원표식", w.src(w.t5, 1, 2), kind="topic_summary")
    own = w.add("직접메모")
    sent = []

    def send(req):
        sent.append(req.brief)
        return ConnectResult(req.topic_id, "m_test", "d_test", False)

    w.ops.connector = Connector(w.mem, w.scope, send, finance_lead=lambda: "")
    w.reply_to(w.head[0])

    def read():
        if action == "connect":
            assert w.call("connect", topic_id=w.t1, profile="lead", memory_ids=[mid, own])["ok"]
            brief = sent.pop()
            assert "직접메모" in brief
            return brief
        args = {"read": {"memory_id": mid}, "search": {"query": "직원표식"}, "index": {}}
        return str(w.call(action, **args[action]))

    assert "직원표식" in read()
    w.scope.set_managed("mira", False)
    assert "직원표식" not in read()
    w.worker.request_purge("mira")
    method = "sources_of" if action in ("search", "index") else "sources"
    sources = getattr(w.mem, method)
    with ThreadPoolExecutor(max_workers=1) as pool:
        def overlap(ids):
            monkeypatch.setattr(w.mem, method, sources)
            # 읽기가 아직 트랜잭션 안이면 쓰기는 그 뒤 끝난다. 아니면 삭제부터 끝내고 출처를 읽는다.
            locked = w.mem.store.conn.in_transaction
            deletion = pool.submit(asyncio.run, w.worker.drain())
            if not locked:
                deletion.result(timeout=3)
            return sources(ids)

        monkeypatch.setattr(w.mem, method, overlap)
        result = read()
    assert w.mem.get(mid) is None
    assert "직원표식" not in result
    assert w.call("read", memory_id=own)["ok"]


@async_test
async def test_mixed_user_edits_and_removals_stay_out_of_rebuild(office):
    w = office
    w.say(w.t1, "직원표식", "mira")
    src = w.src(w.t1, 1, 8)
    for kind in ("decision", "open_item", "record", "topic_summary"):
        mid = w.add("원래 줄", src, kind=kind)
        w.api.patch_memory(mid, {"line": "직원표식 " + kind})
    removed = w.add("직원표식 삭제", src)
    w.api.delete_memory(removed)
    w.api.delete_memory(w.add("지운항목유지", w.src(w.t1, 1, 2)))
    w.scope.set_managed("mira", False)
    w.worker.request_purge("mira")
    w.answers = [lambda prompt: [op("add_record", "직원표식 복사")] if "직원표식" in prompt else []]
    assert await w.worker.drain() == 2
    assert w.mem.get(mid).user_confirmed and "지운항목유지" in w.asked[0]
    assert "직원표식" not in w.asked[0]
    assert not w.search.search("직원표식")


@async_test
async def test_pending_summary_cannot_copy_unmanaged_customer_text(office):
    w = office
    w.seed.agent(w.t5, "mira", "고객표식")
    await w.summarize(w.t5, op("upsert_summary", "고객표식"))
    assert "고객표식" in w.asked[0]
    w.say(w.t5, "일반요청", "lead")
    w.mem.enqueue(JOB_SUMMARIZE, w.t5)
    w.scope.set_managed("mira", False)
    w.worker.request_purge("mira")
    w.answers = [lambda prompt: [op("add_decision", "고객표식 복사")] if "고객표식" in prompt else []]
    assert await w.worker.drain() == 2
    assert "일반요청" in w.asked[1]
    assert "고객표식" not in w.asked[1]
    assert not w.search.search("고객표식")


def test_prompt_without_dev_links_still_checks_management(office):
    w = office
    w.add("직원표식", w.src(w.t5, 1, 2))
    w.scope.set_managed("mira", False)
    assert "직원표식" not in Summarizer(w.mem, keep).prompt(w.mem.topic(w.t5), [])


@pytest.mark.parametrize("stage", ["summary", "consolidate", "resummarize"])
@async_test
async def test_revocation_while_preparing_summary_invalidates_the_batch(mem, seed, clock, monkeypatch, stage):
    scope = Scope(mem)
    scope.assign("default", "")
    worker, fake, _ = make(mem, clock, scope)
    summ = worker.summarizer = Summarizer(mem, keep, scope)
    cons = worker.consolidator = Consolidator(mem, scope, worker.call_model, summ, clock=clock, clean=keep)
    if stage == "resummarize":
        tid, _ = _long_topic(mem, seed, seed.project())
        fake.script("hejo-memory", Delta(ops()), Complete())
    else:
        tid = seed.topic(seed.project())
        seed.user(tid, "직원표식", ["atlas"])
    owner, method = (cons, "_prompt") if stage == "consolidate" else (summ, "prompt")
    original = getattr(owner, method)

    def revoke(*args, **kwargs):
        prompt = original(*args, **kwargs)
        scope.set_managed("atlas", False)
        return prompt

    monkeypatch.setattr(owner, method, revoke)
    if stage == "summary":
        mem.enqueue(JOB_SUMMARIZE, tid)
    else:
        mem.enqueue(JOB_CONSOLIDATE)
    await worker.drain()
    assert not scope.is_managed("atlas")
    assert len(fake.calls_of("run_turn")) == (1 if stage == "resummarize" else 0)
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}


@pytest.mark.parametrize("hide", ["delete", "secret", "consolidate", "resummarize", "retry"])
@async_test
async def test_topic_hidden_during_profile_lookup_is_not_sent(mem, seed, clock, monkeypatch, hide):
    scope = Scope(mem)
    scope.assign("default", "")
    worker, fake, _ = make(mem, clock, scope)
    worker.summarizer = Summarizer(mem, keep, scope)
    worker.consolidator = Consolidator(mem, scope, worker.call_model, worker.summarizer, clock=clock, clean=keep)
    if hide == "resummarize":
        tid, _ = _long_topic(mem, seed, seed.project())
    else:
        tid = seed.topic(seed.project())
        seed.user(tid, "미전송표식", ["mira"])
    names = worker._profile_names
    expected = 1 if hide in ("resummarize", "retry") else 0
    if expected:
        fake.script("hejo-memory", Delta("형식 오류" if hide == "retry" else ops()), Complete())

    async def hide_topic():
        if len(fake.calls_of("run_turn")) == expected:
            sql = "UPDATE topics SET secret = 1" if hide == "secret" else "DELETE FROM topics"
            mem.store.run(sql + " WHERE id = ?", (tid,))
        return await names()

    monkeypatch.setattr(worker, "_profile_names", hide_topic)
    if hide in ("consolidate", "resummarize"):
        mem.enqueue(JOB_CONSOLIDATE)
    else:
        mem.enqueue(JOB_SUMMARIZE, tid)
    await worker.drain()
    assert mem.topic(tid) is None
    assert len(fake.calls_of("run_turn")) == expected
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}


@async_test
async def test_deleted_topic_stops_remaining_resummary_chunks(office):
    w = office
    tid, _ = _long_topic(w.mem, w.seed, w.seed.project())

    def delete_after_first(prompt):
        assert "[대화 전체]" in prompt and "다" * 100 not in prompt
        w.raw("DELETE FROM topics WHERE id = ?", tid)
        return ops(_upsert("앞 묶음 요약"))

    w.answers = [[], delete_after_first]
    assert (await w.cons.run())["changes"] == []
    assert w.mem.topic(tid) is None
    assert len(w.asked) == 2
