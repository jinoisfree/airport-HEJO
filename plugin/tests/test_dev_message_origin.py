"""개발실로 가는 글의 글쓴이(계약 10절 `messages.written_by`). 헤드의 지시와 개발 알림은 예약·설정처럼 보이는 문구가 들어 있어도
원문 그대로 팀장에게 가고, 사용자가 직접 쓴 글만 관리 입력으로 읽힌다(계약 1.12절).
"""

from __future__ import annotations

from head.test_acceptance_delegation import rows, turns
from test_devroom_finish import LEAD, world

# 막혔던 글과 같은 모양: 여러 줄 가운데 예약 한 줄, 그 아래 목록·확인·설정 문구
PHRASES = "이렇게 바꿔 주세요.\n매일 오전 9시 뉴스 검색해서 알려줘\n예약 목록\n모델 목록"


def lead_got(w) -> list[str]:
    return [t["text"] for t in turns(w.env, LEAD)]


def written(w, topic: str, part: str) -> list[str | None]:
    return [r["written_by"] for r in rows(
        w.env, "SELECT written_by FROM messages WHERE topic_id = ? AND author_kind = 'user' AND instr(text, ?) > 0 ORDER BY seq",
        (topic, part))]


def nothing_managed(w) -> None:
    assert rows(w.env, "SELECT * FROM daily_jobs") == []
    assert rows(w.env, "SELECT * FROM schedule_jobs") == []


@world
async def test_instructions_from_the_head_reach_the_lead_verbatim(w):
    _, started = await w.ask("개발실에 맡겨 줘", action="dev_start", title="알림 바꾸기", instruction=PHRASES)
    assert started["ok"], started
    await w.env.idle()
    topic = w.pair()["topic_id"]
    assert PHRASES in lead_got(w)[-1] and written(w, topic, PHRASES) == ["head"]
    more = PHRASES.replace("바꿔", "한 번 더 바꿔")
    _, told = await w.ask("이것도 전해 줘", action="dev_tell", instruction=more)
    assert told["ok"], told
    await w.env.idle()
    assert more in lead_got(w)[-1] and written(w, topic, more) == ["head"]
    nothing_managed(w)


@world
async def test_development_notices_reach_the_lead_verbatim(w):
    _, job_id, session = await w.begin()
    topic = w.job(job_id)["topic_id"]
    w.paseo.pending_questions = lambda _session: [{
        "id": "q-1", "kind": "question", "title": "물어볼 것",
        "questions": [{"question": PHRASES, "header": "확인", "options": [{"label": "네"}, {"label": "아니요"}]}]}]
    await w.tick()
    assert sum("매일 오전 9시 뉴스 검색해서 알려줘" in text for text in lead_got(w)) == 1
    assert written(w, topic, "매일 오전 9시") == ["system"]
    w.paseo.pending_questions = lambda _session: []
    w.pass_time()
    w.paseo.finish(session, "끝났습니다. " + PHRASES)
    for _ in range(3):
        await w.tick()
    assert "끝났습니다. " + PHRASES in "\n".join(lead_got(w)) and written(w, topic, "끝났습니다. ") == ["system"]
    nothing_managed(w)


@world
async def test_only_the_user_can_give_a_management_command(w):
    _, job_id, _ = await w.begin()
    topic, before = w.job(job_id)["topic_id"], len(lead_got(w))
    await w.do(w.service.studio_chat.send, topic, LEAD, "모델 목록", "req_notice_1")
    await w.env.idle()
    assert len(lead_got(w)) == before + 1 and "모델 목록" in lead_got(w)[-1]
    await w.env.ok(await w.env.post(f"/topics/{topic}/messages", {"text": "모델 목록", "to": [LEAD]}), 201)
    await w.env.idle()
    assert len(lead_got(w)) == before + 1                       # 서버가 바로 답하고 팀장에게 넘기지 않는다
    assert written(w, topic, "모델 목록") == ["system", "user"]


@world
async def test_what_the_user_writes_in_the_development_room_is_the_users(w):
    _, job_id, _ = await w.begin()
    await w.run(job_id, "message", to="lead", text="이 부분은 이렇게 해 줘")
    await w.env.idle()
    assert written(w, w.job(job_id)["topic_id"], "이 부분은 이렇게 해 줘") == ["user"]


@world
async def test_lead_status_before_order_does_not_wait_for_paseo_models(w):
    """발주 전 팀장 대화는 목록에서 읽은 모델을 쓰고, 답변 중에도 바로 읽는다."""
    from fake_hermes import Complete, Gate, Wait
    from harness import wait_for

    gate = Gate()
    instruction, answer, more = "요청 사항 " * 500, "긴 답입니다. " * 2000, "추가 " * 1000
    w.env.fake.script(LEAD, Complete(text=answer))
    _, started = await w.ask("개발", action="dev_start", title="알림", instruction=instruction)
    assert started["ok"]
    await w.env.idle()
    w.env.fake.script(LEAD, Wait(gate), Complete(text="끝"))
    try:
        _, told = await w.ask("추가", action="dev_tell", instruction=more)
        assert told["ok"]
        await wait_for(lambda: len(turns(w.env, LEAD)) >= 2)
        models = w.paseo.catalog()
        calls = []
        w.paseo.catalog = lambda: calls.append(True) or models
        response = await w.env.post("/studio/jobs", dict(command="status", job_id=w.pair()["job_id"]))
        data = await w.env.ok(response)
        assert not calls
        assert data["job"]["session"] is None and data["job"]["busy"]
        assert data["job"]["models"] == models
        texts = [line["text"] for line in data["timeline"] if line["text"]]
        assert len(texts) == 3 and instruction.strip() in texts[0] and answer.strip() in texts[1] and more.strip() in texts[2]
    finally:
        gate.open()
        await w.env.idle()


@world
async def test_model_check_does_not_block_conversation_or_sequence_numbers(w):
    import asyncio
    import threading
    from test_devroom_finish import CREATE

    _, started = await w.ask("개발", action="dev_start", title="조회", instruction="조회 확인")
    assert started["ok"]
    await w.env.idle()
    job = w.pair()["job_id"]
    direct = (await w.do(w.jobs.command, w.caller, dict(CREATE, developer="mira", target="public",
                                                       beneficiary=LEAD)))["job"]["job_id"]
    original = w.paseo.catalog
    checking, release = threading.Event(), threading.Event()

    def catalog():
        checking.set()
        assert release.wait(10)
        return original()

    async def post(command, **body):
        return await w.env.ok(await w.env.post("/studio/jobs", dict(command=command, **body)))

    w.paseo.catalog = catalog
    try:
        before = await asyncio.wait_for(post("status", job_id=job), 3)
        await asyncio.wait_for(post("list", developer=LEAD), 3)
        await asyncio.wait_for(post("message", job_id=job, revision=before["job"]["revision"], to="lead",
                                    text="추가 요청", request_id="req_extra_1"), 3)
        await w.env.idle()
        placing = asyncio.create_task(w.do(w.jobs.lead_order, job, title="조회", target="public", brief="조회 확인"))
        assert await w.do(checking.wait, 3)
        during = await asyncio.wait_for(post("status", job_id=job), 3)
        assert during["timeline"][0]["seq"] == before["timeline"][0]["seq"]
        assert not placing.done()
    finally:
        release.set()
    await placing
    release.clear()
    try:
        after = await asyncio.wait_for(post("status", job_id=job), 3)
        assert after["timeline"][0]["seq"] == before["timeline"][0]["seq"]
        await asyncio.wait_for(post("status", job_id=job, tab=after["job"]["session"]), 3)
        await asyncio.wait_for(post("list", developer=LEAD), 3)
        await asyncio.wait_for(post("status", job_id=direct), 3)
    finally:
        release.set()


@world
async def test_direct_status_while_send_checks_models(w):
    import asyncio
    import threading
    from test_devroom_finish import CREATE

    job = (await w.do(w.jobs.command, w.caller, dict(CREATE, developer="mira", target="public",
                                                    beneficiary=LEAD)))["job"]
    original = w.paseo.catalog
    checking, release = threading.Event(), threading.Event()

    def catalog():
        checking.set()
        assert release.wait(10)
        return original()

    w.paseo.catalog = catalog
    sending = asyncio.create_task(w.run(job["job_id"], "message", text="모델 확인", model="model-example"))
    try:
        assert await w.do(checking.wait, 3)
        shown = await asyncio.wait_for(w.status(job["job_id"]), 3)
        assert shown["revision"] == job["revision"] and not sending.done()
    finally:
        release.set()
        await sending
