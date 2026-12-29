"""헤드와 개발팀장은 한 직원이 함께 맡지 못한다(계약 6절 **헤드 에이전트**의 역할 겹침, **개발팀장과 외주**).

보호하는 것은 둘이다. 지정하는 길(앱의 두 명령, 고용 템플릿, 헤드의 설정 도구)이 모두 겸임을 거절한다. 겸임이 이미 저장된 서버에서도
그 직원의 팀장 대화에는 헤드 기억과 헤드 도구가 들어가지 않는다(팀장은 헤드 기억을 `knowledge`로, 개발 구역의 것만 받는다).
실제 조립(`runtime._attach_local_studio`)·실제 채팅 서비스·실제 헤드 모듈을 잇고 모델(Hermes)과 개발 세션(Paseo)만 가짜다.
"""

from __future__ import annotations

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import new_topic, wait_for
from head.test_acceptance_delegation import HEAD, ask_head, rows, tool, turns
from hejo_app.constants import HEAD_GUIDE_MARKER, HEAD_INDEX_MARKER, HEAD_RECALL_MARKER
from hejo_app.errors import ApiError
from hejo_app.head.tool import NOT_ALLOWED
from hejo_app.head.types import KIND_USER_FACT
from hejo_app.head_settings.row import At, Ctx
from hejo_app.head_settings.rows_agents import ROWS as AGENT_ROWS
from hejo_app.head_settings.rows_head import ROWS as HEAD_ROWS
from test_devroom_finish import CREATE, LEAD, world

DEVROOM = "hejo_devroom"
SECRET = "적금 만기는 삼월"                                      # 개발 구역 밖의 헤드 기억
HEAD_MARKERS = (HEAD_GUIDE_MARKER, HEAD_INDEX_MARKER, HEAD_RECALL_MARKER, SECRET, "hejo_head의", "hejo_secure_input")
ROW = {row.key: row for row in (*AGENT_ROWS, *HEAD_ROWS)}


def refusal(profile, role):
    return {"code": "role_conflict", "message": "이 프로필은 이미 다른 역할을 맡고 있어 지정할 수 없습니다.",
            "details": {"profile": profile, "role": role}}


async def lead_set(w, profile, request_id="req_lead_2"):
    return await w.env.post("/studio/jobs", {"command": "lead_set", "request_id": request_id, "profile": profile})


async def lead_of(w):
    lead = (await w.env.ok(await w.env.post("/studio/jobs", {"command": "lead"})))["lead"]
    return lead and lead["profile"]


async def put_head(w, profile, **more):
    revision = w.env.runtime.head.mem.state().revision
    return await w.env.put("/head", {"profile": profile, "revision": revision, **more})


def switched(w):
    return [(c["profile"], c["name"], c["enabled"]) for c in w.env.fake.calls_of("set_toolset")]


def forget_lead(w):
    with w.jobs._txn() as db:
        db.execute("DELETE FROM studio_leads")


def merge_roles(w):
    """겸임을 거절하기 전의 서버가 남긴 상태: 헤드가 개발팀장으로도 저장돼 있다."""
    with w.jobs._txn() as db:
        db.execute("UPDATE studio_leads SET profile = ?, display_name = ?", (HEAD, HEAD))


async def lead_talk(w, lead, request_id="req_job_1"):
    """그 팀장과의 새 개발 하나. 팀장 대화 주제의 id."""
    w.env.fake.script(lead, Complete(text="요청을 볼게요"))
    body = dict(CREATE, request_id=request_id, developer=lead, beneficiary="mira", target="public")
    made = await w.do(w.jobs.command, w.caller, body)
    await w.env.idle()
    return made["job"]["topic_id"]


async def ask(w, topic, who, text, *commands):
    """그 주제의 그 직원에게 묻고, 답하는 동안 헤드 도구를 부른다. (전달에 붙은 글, 도구 결과들)."""
    gate, before = Gate(), len(turns(w.env, who))
    w.env.fake.script(who, Wait(gate), Complete(text="답했습니다"))
    await w.env.ok(await w.env.post(f"/topics/{topic}/messages", {"text": text, "to": [who]}), 201)
    await wait_for(lambda: len(turns(w.env, who)) > before)
    turn = turns(w.env, who)[-1]
    found = [await w.do(tool, turn["session"], who, **command) for command in commands]
    gate.open()
    await w.env.idle()
    return turn["context_block"] or "", found


def remember(w):
    return w.env.runtime.head.mem.add(kind=KIND_USER_FACT, line=SECRET, body="은행 이름", keywords=("적금", "만기")).id


# -- 지정 --------------------------------------------------------------------------------------------------------------
@world
async def test_the_head_cannot_become_the_lead(w):
    before = switched(w)
    for lead in (LEAD, None):                                     # 팀장이 있을 때도, 아직 없을 때도
        if lead is None:
            forget_lead(w)
        response = await lead_set(w, HEAD)
        assert response.status_code == 409 and response.json()["error"] == refusal(HEAD, "head")
        assert await lead_of(w) == lead
    assert switched(w) == before                                  # 툴셋을 켜지도 끄지도 않았다
    await w.env.ok(await lead_set(w, "mira"))                     # 거절된 요청은 남지 않아 같은 번호로 다른 직원을 고를 수 있다
    assert await lead_of(w) == "mira" and (HEAD, DEVROOM, True) not in switched(w)


@world
async def test_the_lead_cannot_become_the_head(w):
    state, before = w.env.runtime.head.mem.state(), switched(w)
    response = await put_head(w, LEAD)
    assert response.status_code == 409 and response.json()["error"] == refusal(LEAD, "dev_lead")
    assert w.env.runtime.head.mem.state() == state and switched(w) == before
    await w.env.ok(await lead_set(w, "mira"))                     # 팀장을 다른 직원으로 바꾸면 헤드가 될 수 있다
    assert (await w.env.ok(await put_head(w, LEAD)))["profile"] == LEAD


@world
async def test_another_role_held_by_the_lead_does_not_hide_the_clash(w):
    """금융 총괄은 두 역할 모두와 함께 맡을 수 있다. 셋을 겹쳐 맡으려 해도 헤드와 팀장의 겹침을 놓치지 않는다."""
    w.env.runtime.service._assigned_roles = (lambda real: lambda: {**real(), "finance_lead": LEAD})(
        w.env.runtime.service._assigned_roles)
    response = await put_head(w, LEAD)
    assert response.status_code == 409 and response.json()["error"] == refusal(LEAD, "dev_lead")


@world
async def test_a_hired_lead_that_is_the_head_is_not_adopted(w):
    """헤드로 지정된 이름의 프로필이 Hermes에서 지워진 뒤 같은 이름으로 개발팀장을 고용했다. 고용은 되고 지정은 되지 않는다."""
    forget_lead(w)
    w.env.fake.add_profile("nova2", "Nova2")
    await w.env.ok(await put_head(w, "nova2"))
    del w.env.fake.profiles["nova2"]
    await w.env.ok(await w.env.post("/hire", {"template": "dev_lead", "name": "nova2"}), 201)
    assert await lead_of(w) is None and w.env.runtime.head.scope.head() == "nova2"
    await w.env.ok(await w.env.post("/hire", {"template": "dev_lead", "name": "lead2"}), 201)
    assert await lead_of(w) == "lead2"                            # 헤드가 아닌 새 팀장은 전처럼 지정된다


@world
async def test_settings_tool_is_refused_before_the_card(w):
    """헤드의 설정 도구: 헤드 지정은 확인 카드를 만들기 전에, 카드가 없는 팀장 지정은 바로 거절된다."""
    ctx = Ctx(service=w.service, app=w.service.head_settings.app, head_profile=HEAD, head_topic_id=w.head)
    with pytest.raises(ApiError) as caught:
        await ROW["head.profile"].parse(ctx, At(), LEAD)
    assert (caught.value.code, caught.value.details) == ("role_conflict", {"profile": LEAD, "role": "dev_lead"})
    with pytest.raises(ApiError) as caught:
        await ROW["studio.lead"].write(ctx, At(), HEAD, False)
    assert (caught.value.code, caught.value.details) == ("role_conflict", {"profile": HEAD, "role": "head"})
    assert await lead_of(w) == LEAD and w.env.runtime.head.scope.head() == HEAD


# -- 이미 겸임인 서버 ----------------------------------------------------------------------------------------------------
@world
async def test_head_memory_and_tool_stay_out_of_the_lead_talk(w):
    memory = remember(w)
    merge_roles(w)
    topic = await lead_talk(w, HEAD)
    first = turns(w.env, HEAD)[-1]["context_block"] or ""
    block, found = await ask(
        w, topic, HEAD, "적금 만기가 언제야? 검색해서 뉴스도 보여 줘",
        dict(action="index"), dict(action="search", query="적금"), dict(action="read", memory_id=memory), dict(action="files"),
        dict(action="note", kind="record", line="적어 두기"), dict(action="settings_list"), dict(action="schedule_list"),
        dict(action="connect", profile="mira", project_id=w.project, title="넘기기"))
    for text in (first, block):
        assert not [marker for marker in HEAD_MARKERS if marker in text], text
    assert found == [{"ok": False, "error": NOT_ALLOWED}] * len(found)
    assert "‘도구 이름 켜줘’로 요청하도록" in block                 # 다른 직원의 도구 안내를 받는다
    [session] = rows(w.env, "SELECT * FROM topic_sessions WHERE topic_id = ?", (topic,))
    assert (session["head_guide_sent_at"], session["head_index_sent_at"], session["head_recall"], session["head_turn_no"]) == (
        None, None, None, 0)


@world
async def test_the_same_person_is_still_the_head_elsewhere(w):
    """겸임인 직원의 다른 대화(관제실과 일반 주제)는 헤드 그대로다. 팀장 대화를 사이에 두고 오가도 같다."""
    remember(w)
    merge_roles(w)
    _, other = await new_topic(w.env, members=(HEAD, "mira"), title="다른 헤드 대화", name="다른 일")
    talk = await lead_talk(w, HEAD)
    for topic in (w.head, other):
        block, [index, search] = await ask(w, topic, HEAD, "적금 만기가 언제야?", dict(action="index"), dict(action="search", query="적금"))
        assert HEAD_GUIDE_MARKER in block and HEAD_RECALL_MARKER in block and SECRET in block
        assert index["ok"] and [row["line"] for row in search["rows"]] == [SECRET]
        block, [refused] = await ask(w, talk, HEAD, "적금 만기가 언제야?", dict(action="index"))
        assert SECRET not in block and refused == {"ok": False, "error": NOT_ALLOWED}


@world
async def test_management_text_in_the_lead_talk_is_not_left_to_the_head(w):
    """헤드 도구가 없는 팀장 대화에서는 설정 문장을 다른 직원의 대화처럼 HEJO가 처리한다."""
    merge_roles(w)
    topic, control, text = await lead_talk(w, HEAD), w.service.control, "이 주제에서만 추론을 중간으로 바꿔줘"
    assert "2분 안에 ‘설정 확인 " in await control.handle(w.service, topic, HEAD, text)
    assert await control.handle(w.service, w.head, HEAD, text) is None


@world
async def test_a_merged_server_can_still_change_what_it_should(w):
    """겸임인 채로도 헤드 지정이 바뀌지 않는 `PUT /head`(정리 담당 바꾸기)는 되고, 두 역할을 나눌 수 있다."""
    merge_roles(w)
    w.env.fake.add_profile("scribe", "Scribe")
    assert (await w.env.ok(await put_head(w, HEAD, memory_profile="scribe")))["memory_profile"] == "scribe"
    talk = await lead_talk(w, HEAD)
    await w.env.ok(await lead_set(w, LEAD))
    assert await lead_of(w) == LEAD
    remember(w)
    block, [refused] = await ask(w, talk, HEAD, "적금 만기가 언제야?", dict(action="index"))  # 그때의 팀장 대화는 헤드 대화가 되지 않는다
    assert SECRET not in block and refused == {"ok": False, "error": NOT_ALLOWED}


# -- 겸임이 아닌 서버 ----------------------------------------------------------------------------------------------------
@world
async def test_separate_roles_work_as_before(w):
    remember(w)
    talk = await lead_talk(w, LEAD)
    block, [refused] = await ask(w, talk, LEAD, "적금 만기가 언제야?", dict(action="index"))
    assert not [marker for marker in HEAD_MARKERS if marker in block] and refused == {"ok": False, "error": NOT_ALLOWED}
    message, session, gate = await ask_head(w.env, w.head, "적금 만기가 언제야?")
    assert SECRET in turns(w.env, HEAD)[-1]["context_block"]
    assert (await w.do(tool, session, action="index"))["ok"]
    gate.open()
    await w.env.idle()
    assert w.delivery(message["id"])["state"] == "done"
