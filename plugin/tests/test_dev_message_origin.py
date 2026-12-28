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
