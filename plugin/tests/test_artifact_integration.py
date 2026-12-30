"""아티팩트가 엔진과 서비스에 붙은 자리: 안내·요청 블록의 자리, 답 저장과 이벤트 순서, 파일 사본, 매일 새로 만들기."""

import os
import re
from pathlib import Path

from fake_hermes import Complete, Delta, Gate, Raise, Wait
from harness import async_test, make_env, messages, new_topic, send, settle, wait_for
from hejo_app.artifacts import files, intake
from hejo_app.constants import ARTIFACT_GUIDE_MARKER, FORMAT_GUIDE_MARKER, HEAD_RELAY_MARKER
from hejo_app.head.recall import GUIDE_TEXT
from hejo_app.runner import HermesUnavailable
from head.test_acceptance_delegation import ask_head, delegate, stage, tool
from test_stage10_resume import _customer_topic
from test_voice_turn import room

DOC = '정리했어요.\n\n````hejo-artifact id="plan" type="document" title="일정"\n# 첫날\n````\n'


def doc(text: str) -> str:
    return DOC.replace("# 첫날", text)


async def make(env, topic: str, text: str = "일정 짜줘", answer: str = DOC) -> dict:
    env.fake.script("mira", Complete(answer))
    await send(env, topic, text, ["mira"])
    await env.idle()
    return (await env.ok(await env.get("/artifacts")))["items"][0]


async def revise(env, artifact: dict, text: str = "더 짧게", expect: int = 201, **extra):
    body = {"text": text, "artifact_context": {"mode": "revise", "artifact_id": artifact["id"], "version": artifact["version"]}, **extra}
    return await env.ok(await env.post(f"/topics/{artifact['topic_id']}/messages", body), expect)


def blocks(env) -> list[str]:
    return [call["context_block"] or "" for call in env.fake.calls_of("run_turn")]


@async_test
async def test_reply_is_saved_before_completed_event(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        seen = []
        emit = env.runtime.engine.bus.emit

        def spy(name, data, *args, **kwargs):
            if name == "message.completed":
                seen.append((data["message"].get("artifacts"), env.runtime.store.scalar("SELECT COUNT(*) FROM artifacts")))
            return emit(name, data, *args, **kwargs)

        env.runtime.engine.bus.emit = spy
        artifact = await make(env, topic)
        ref = {"artifact_id": artifact["id"], "version": 1, "slug": "plan", "kind": "document", "title": "일정"}
        assert seen == [([ref], 1)]
        user, reply = await messages(env, topic)
        assert "artifacts" not in user and reply["artifacts"] == [ref] and reply["text"] == DOC


@async_test
async def test_failed_and_interrupted_replies_save_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Complete(DOC, status="error", error="멈춤"))
        await send(env, topic, "해줘", ["mira"])
        await env.idle()
        env.fake.script("mira", Delta(DOC), Raise(RuntimeError("끊김")))
        await send(env, topic, "해줘", ["mira"])
        await env.idle()
        gate = Gate()
        env.fake.script("mira", Delta(DOC), Wait(gate), Complete(DOC))
        await send(env, topic, "해줘", ["mira"])
        await wait_for(lambda: env.fake.active_turns == 1)
        await settle(env)
        await env.post(f"/topics/{topic}/interrupt", {"profiles": ["mira"]})
        gate.open()
        await env.idle()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM artifacts") == 0


@async_test
async def test_save_failure_keeps_the_reply_completed(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        monkeypatch.setattr(env.runtime.service.artifacts, "record", lambda **_: 1 / 0)
        monkeypatch.setattr(intake, "file_fences", lambda _text: 1 / 0)
        env.fake.script("mira", Complete(DOC))
        await send(env, topic, "해줘", ["mira"])
        await env.idle()
        reply = (await messages(env, topic))[-1]
        assert reply["state"] == "completed" and "artifacts" not in reply


@async_test
async def test_guide_once_after_format_guide_and_blocks_at_the_end(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        artifact = await make(env, topic)
        first, = blocks(env)
        assert first.index(FORMAT_GUIDE_MARKER) == 0 < first.index(ARTIFACT_GUIDE_MARKER)
        assert first.count(ARTIFACT_GUIDE_MARKER) == 1 and 'type="file"' in first  # 작업 폴더가 있는 프로젝트다

        env.fake.script("mira", Complete(doc("# 첫날 아침")))
        await revise(env, artifact)
        await env.idle()
        second = blocks(env)[1]
        assert ARTIFACT_GUIDE_MARKER not in second
        assert second.split("[HEJO 아티팩트 고치기]")[1].rstrip().endswith("````text\n# 첫날\n````")
        page = await env.ok(await env.get("/artifacts"))
        assert page["items"][0]["version"] == 2 and page["requests"] == []

        # 사용자가 고친 판은 다음 전달에 한 번만 간다
        await env.ok(await env.post(f"/artifacts/{artifact['id']}/versions", {"base_version": 2, "content": "# 내가 고침"}), 201)
        for text in ("고마워", "또 고마워"):
            env.fake.script("mira", Complete("네"))
            await send(env, topic, text, ["mira"])
            await env.idle()
        third, fourth = blocks(env)[2:]
        assert third.rstrip().endswith("````text\n# 내가 고침\n````") and "# 내가 고침" not in fourth
        assert all("[HEJO" not in m["text"] for m in await messages(env, topic))

        # 압축하면 안내를 다시 붙인다
        await env.ok(await env.post(f"/topics/{topic}/agents/mira/compress"))
        env.fake.script("mira", Complete("네"))
        await send(env, topic, "계속", ["mira"])
        await env.idle()
        assert ARTIFACT_GUIDE_MARKER in blocks(env)[-1]


@async_test
async def test_untold_edit_stays_when_the_turn_never_started(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        artifact = await make(env, topic)
        await env.ok(await env.post(f"/artifacts/{artifact['id']}/versions", {"base_version": 1, "content": "# 내가 고침"}), 201)
        env.fake.unavailable = True
        await send(env, topic, "하나", ["mira"])
        await env.idle()
        env.fake.unavailable = False
        assert (await messages(env, topic))[-1]["state"] == "failed" and len(blocks(env)) == 1
        env.fake.script("mira", Complete("네"))
        await send(env, topic, "둘", ["mira"])
        await env.idle()
        assert "# 내가 고침" in blocks(env)[-1]


@async_test
async def test_finance_turns_have_no_guide_and_no_save(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        env.runtime.store.run("UPDATE projects SET kind = 'finance' WHERE id = ?", (project,))
        env.fake.script("mira", Complete(DOC))
        await send(env, topic, "해줘", ["mira"])
        await env.idle()
        assert ARTIFACT_GUIDE_MARKER not in blocks(env)[0]
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM artifacts") == 0
        response = await env.post(f"/topics/{topic}/messages", {"text": "x", "artifact_context": {"mode": "revise", "artifact_id": "a", "version": 1}})
        assert response.status_code == 400


@async_test
async def test_customer_topic_is_left_alone(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await _customer_topic(env)
        env.fake.script("mira", Complete(DOC))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "승인"}), 201)
        await env.idle()
        assert blocks(env) == [""] and env.runtime.store.scalar("SELECT COUNT(*) FROM artifacts") == 0
        context = {"mode": "revise", "artifact_id": "a", "version": 1}
        assert (await env.post(f"/topics/{topic}/messages", {"text": "x", "artifact_context": context})).status_code == 400


@async_test
async def test_head_report_turn_has_no_guide_and_saves_nothing(hermes_home):
    """헤드가 넘긴 일의 보고 턴은 사용자가 부탁한 답이 아니다. 그 답의 펜스는 저장하지 않는다."""
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        await delegate(env, topic, project)
        env.fake.script("default", Complete(doc("# 보고")))
        await env.idle()
        await settle(env)
        await env.idle()
        turns = [c for c in env.fake.calls_of("run_turn") if c["profile"] == "default"]
        assert len(turns) == 2 and turns[1]["text"].startswith(HEAD_RELAY_MARKER)
        assert ARTIFACT_GUIDE_MARKER in turns[0]["context_block"] and ARTIFACT_GUIDE_MARKER not in (turns[1]["context_block"] or "")
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM artifacts") == 0


@async_test
async def test_revise_goes_only_to_its_owner_as_a_new_delivery(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env, lead="atlas")
        artifact = await make(env, topic)
        before = env.runtime.store.scalar("SELECT COUNT(*) FROM messages")
        assert (await revise(env, artifact, expect=400, to=["atlas"]))["error"]["code"] == "invalid_request"
        assert (await revise(env, artifact, expect=400, mode="steer"))["error"]["code"] == "invalid_request"
        await env.ok(await env.post("/artifacts/batch", {"action": "trash", "ids": [artifact["id"]]}))
        assert (await revise(env, artifact, expect=409))["error"]["details"]["reason"] == "trashed"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages") == before
        await env.ok(await env.post("/artifacts/batch", {"action": "restore", "ids": [artifact["id"]]}))

        gate = Gate()
        env.fake.script("mira", Delta("고치는 중"), Wait(gate), Complete("바꿀 것이 없어요"))
        sent = await revise(env, artifact)  # `to`가 없으면 담당(atlas)이 아니라 만든 직원에게 간다
        assert [d["recipient_profile"] for d in sent["deliveries"]] == ["mira"]
        await wait_for(lambda: env.fake.active_turns == 1)
        detail = await env.ok(await env.get(f"/artifacts/{artifact['id']}"))
        assert detail["working"]["message_id"] == sent["message"]["id"]
        gate.open()
        await env.idle()
        request, = (await env.ok(await env.get("/artifacts")))["requests"]
        assert request["state"] == "empty" and request["title"] == "일정"


@async_test
async def test_create_request_starts_one_topic_and_replays(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env)
        body = {"text": "여행 일정", "to": ["mira"], "artifact_context": {"mode": "create"}, "client_message_id": "c-1"}
        env.fake.script("mira", Complete(DOC))
        first = await env.ok(await env.post(f"/projects/{project}/topics/start", body), 201)
        await env.idle()
        assert await env.ok(await env.post(f"/projects/{project}/topics/start", body), 201) == first
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM artifact_requests") == 1
        assert "[HEJO 아티팩트 만들기]" in blocks(env)[-1]
        page = await env.ok(await env.get("/artifacts"))
        assert page["items"][0]["topic_id"] == first["topic"]["id"] and page["requests"] == []
        both = await env.post(f"/projects/{project}/topics/start", {**body, "to": ["mira", "atlas"], "client_message_id": "c-2"})
        assert both.status_code == 400
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 2


@async_test
async def test_only_files_made_during_this_reply_are_copied(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        folder = Path(env.runtime.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (project,)))
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "old.csv").write_text("a,b\n1,2\n")
        os.utime(folder / "old.csv", (1_600_000_000, 1_600_000_000))
        (folder / "new.csv").write_text("a,b\n3,4\n")
        answer = "".join(f'````hejo-artifact id="{n}" type="file" title="{n}" path="{n}.csv"\n````\n' for n in ("old", "new", "missing"))
        gate = Gate()
        env.fake.script("mira", Delta("쓰는 중"), Wait(gate), Complete(answer))
        await send(env, topic, "표로 줘", ["mira"])
        gate.open()
        await env.idle()
        item, = (await env.ok(await env.get("/artifacts")))["items"]
        assert item["file"] == {"name": "new.csv", "mime": "text/csv", "size": 8}
        assert (await messages(env, topic))[-1]["state"] == "completed"
        assert (folder / "new.csv").read_text() == "a,b\n3,4\n" and len(list(folder.iterdir())) == 2


def pdf_line(path: str) -> str:
    """헤드 안내에 적힌 예시 줄에 받은 file_id만 바꿔 넣은 답."""
    line, = re.findall(r'````hejo-artifact [^`]*path="받은 file_id"', GUIDE_TEXT)
    return f"만들었어요.\n\n{line.replace('받은 file_id', path)}\n````\n"


@async_test
async def test_head_attaches_a_stored_file_where_there_is_no_work_folder(hermes_home):
    async with make_env(hermes_home) as env:
        topic = await room(env, "보고서")
        made = hermes_home / "made.pdf"
        made.write_bytes(b"%PDF-1.7\n")
        _, session, gate = await ask_head(env, topic, "보고서 만들어 줘")
        file_id = tool(session, action="file_save", path=str(made), name="보고서.pdf")["rows"][0]["file_id"]
        gate.open()
        await env.idle()
        os.utime(hermes_home / "hejo_app" / "head_files" / file_id, (1_600_000_000, 1_600_000_000))  # 저장한 때는 보지 않는다
        for path in (file_id, "hfile_000000000000"):
            env.fake.script("default", Complete(pdf_line(path)))
            await send(env, topic, "붙여 줘", ["default"])
            await env.idle()
        item, = (await env.ok(await env.get("/artifacts")))["items"]
        assert item["file"] == {"name": "보고서.pdf", "mime": "application/pdf", "size": 9}
        listed = await messages(env, topic)
        assert [m["state"] for m in listed if m["author_kind"] == "agent"] == ["completed"] * 3
        assert "artifacts" in listed[-3] and "artifacts" not in listed[-1]


@async_test
async def test_other_staff_cannot_attach_a_file_of_the_head(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        made = hermes_home / "made.pdf"
        made.write_bytes(b"%PDF-1.7\n")
        _, session, gate = await ask_head(env, topic, "보고서 만들어 줘")
        file_id = tool(session, action="file_save", path=str(made), name="보고서.pdf")["rows"][0]["file_id"]
        gate.open()
        await env.idle()
        env.fake.script("mira", Complete(pdf_line(file_id)))
        await send(env, topic, "붙여 줘", ["mira"])
        await env.idle()
        assert (await env.ok(await env.get("/artifacts")))["items"] == []
        assert (await messages(env, topic))[-1]["state"] == "completed"


@async_test
async def test_reply_stopped_while_reading_files_saves_nothing(hermes_home, monkeypatch):
    import threading
    started, release = threading.Event(), threading.Event()
    real = files.collect

    def slow(*args):
        started.set()
        release.wait(5)
        return real(*args)

    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        monkeypatch.setattr(files, "collect", slow)
        env.fake.script("mira", Complete(DOC + '````hejo-artifact id="f" type="file" title="f" path="f.csv"\n````\n'))
        sent = await send(env, topic, "해줘", ["mira"])
        await wait_for(started.is_set)
        env.runtime.engine._finish(sent["deliveries"][0]["id"], message_state="cancelled", delivery_state="failed",
                                   error_code="interrupted", error_message=None, text="")
        release.set()
        await env.idle()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM artifacts") == 0


@async_test
async def test_turning_off_stops_delivery_even_if_hermes_is_offline(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        artifact = await make(env, topic)
        path = f"/artifacts/{artifact['id']}"
        tick = env.runtime.service.schedules.tick
        await env.ok(await env.request("PATCH", path, body={"daily": True}))
        await tick()
        job, = env.cron.jobs("mira")
        before = await messages(env, topic)
        env.cron.fail("remove", HermesUnavailable("끊김"))
        detail = await env.ok(await env.request("PATCH", path, body={"daily": False}))
        assert detail["artifact"]["daily"] is False and "remove" not in env.cron.names()
        env.clock.advance(86400)
        assert env.cron.fire_due() == [("mira", job.id)]
        await tick()
        await env.idle()
        assert "remove" in env.cron.names() and ("mira", job.id) in env.cron.stored
        assert await messages(env, topic) == before
        await tick()
        await env.idle()
        assert not env.cron.stored and env.runtime.store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0
        assert await messages(env, topic) == before


@async_test
async def test_daily_refresh_revises_the_latest_version(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        artifact = await make(env, topic)
        detail = await env.ok(await env.request("PATCH", f"/artifacts/{artifact['id']}", body={"daily": True}))
        assert detail["artifact"]["daily"] is True
        tick = env.runtime.service.schedules.tick
        await tick()
        job, = env.cron.jobs("mira")
        assert job.name == "아티팩트 새로 만들기" and job.enabled
        await env.ok(await env.request("PATCH", f"/artifacts/{artifact['id']}", body={"title": "새 일정"}))

        async def next_day():
            env.clock.advance(86400)
            assert env.cron.fire_due() == [("mira", job.id)]
            await tick()
            await env.idle()

        env.fake.script("mira", Complete(doc("# 둘째 날")))
        await next_day()
        assert env.fake.calls_of("run_turn")[-1]["text"] == f"[HEJO 매일 실행 {job.id}] 아티팩트 새로 만들기 {artifact['id']}: 새 일정"
        assert "[HEJO 아티팩트 고치기]" in blocks(env)[-1] and "# 첫날" in blocks(env)[-1]
        assert (await env.ok(await env.get(f"/artifacts/{artifact['id']}")))["artifact"]["version"] == 2
        await tick()  # 같은 날 두 번 실행하지 않는다
        await env.idle()
        assert len(blocks(env)) == 2

        await env.ok(await env.post("/artifacts/batch", {"action": "trash", "ids": [artifact["id"]]}))
        await next_day()
        assert len(blocks(env)) == 2 and env.runtime.store.scalar("SELECT COUNT(*) FROM schedule_jobs WHERE signal='artifact'") == 1
        await env.ok(await env.post("/artifacts/batch", {"action": "restore", "ids": [artifact["id"]]}))
        env.fake.script("mira", Complete(doc("# 넷째 날")))
        await next_day()
        assert len(blocks(env)) == 3 and "# 둘째 날" in blocks(env)[-1]
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        await next_day()
        assert len(blocks(env)) == 3
        await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        env.runtime.store.run("DELETE FROM project_members WHERE project_id=? AND profile='mira'", (project,))
        await next_day()
        assert len(blocks(env)) == 3


@async_test
async def test_daily_refresh_does_not_read_the_title_as_a_search_request(hermes_home):
    """웹 도구 확인은 사용자가 쓴 예약 글에만 한다. 직원이 지은 제목의 '뉴스'는 검색 부탁이 아니다."""
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        artifact = await make(env, topic, answer=DOC.replace('title="일정"', 'title="뉴스 기사 검색 정리"'))
        assert artifact["title"] == "뉴스 기사 검색 정리"
        await env.ok(await env.request("PATCH", f"/artifacts/{artifact['id']}", body={"daily": True}))
        await env.runtime.service.schedules.tick()
        env.clock.advance(86400)
        env.fake.script("mira", Complete(doc("# 둘째 날")))
        assert len(env.cron.fire_due()) == 1
        await env.runtime.service.schedules.tick()
        await env.idle()
        assert (await env.ok(await env.get(f"/artifacts/{artifact['id']}")))["artifact"]["version"] == 2
