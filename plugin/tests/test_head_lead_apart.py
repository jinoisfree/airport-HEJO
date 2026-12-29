"""헤드와 개발팀장은 한 직원이 함께 맡지 못한다(계약 6절 **헤드 에이전트**의 역할 겹침, **개발팀장과 외주**).

보호하는 것은 셋이다. 지정하는 길(앱의 두 명령, 고용 템플릿, 헤드의 설정 도구)이 모두 겸임을 거절하고, 두 지정이 겹쳐 와도 그렇다.
겸임이 이미 저장된 서버에서도 그 직원의 팀장 대화에는 헤드 기억과 헤드 도구가 들어가지 않는다(팀장은 헤드 기억을 `knowledge`로, 개발
구역의 것만 받는다). 거절하기 전의 서버에서 헤드에게만 주는 글이 이미 들어간 팀장의 Hermes 세션은 한 번 바꾼다.
실제 조립(`runtime._attach_local_studio`)·실제 채팅 서비스·실제 헤드 모듈을 잇고 모델(Hermes)과 개발 세션(Paseo)만 가짜다.
"""

from __future__ import annotations

import asyncio
import threading

import pytest

from fake_hermes import Complete, Delta, Gate, Wait
from harness import new_topic, send, wait_for
from head.test_acceptance_delegation import HEAD, ask_head, crash, reopen, rows, tool, turns
from hejo_app.constants import HEAD_GUIDE_GEN, HEAD_GUIDE_MARKER, HEAD_INDEX_MARKER, HEAD_RECALL_MARKER, HEAD_TOOLSET
from hejo_app.errors import ApiError
from hejo_app.head.tool import NOT_ALLOWED
from hejo_app.head.types import KIND_USER_FACT
from hejo_app.head_settings.row import At, Ctx
from hejo_app.head_settings.rows_agents import ROWS as AGENT_ROWS
from hejo_app.head_settings.rows_head import ROWS as HEAD_ROWS
from hejo_app.studio.development.lead import lead_guide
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


# -- 겹쳐 온 두 지정 ------------------------------------------------------------------------------------------------------
def tools_of(w, name):
    """그 툴셋이 지금 켜진 직원들."""
    return {profile for profile, on in w.env.fake.profile_toolsets.items() if name in on}


def hold_lead_check(w):
    """팀장 지정이 헤드인지 확인을 마친 자리에서 한 번 멈춘다. (멈춘 신호, 다시 가게 하는 신호)."""
    admin, stopped, go = w.jobs.admin, threading.Event(), threading.Event()
    real = admin.check_lead

    def check(*args):
        real(*args)
        if not stopped.is_set():
            stopped.set()
            assert go.wait(10)

    admin.check_lead = check
    return stopped, go


@world
async def test_a_head_assigned_while_a_lead_is_being_set_keeps_the_roles_apart(w):
    """팀장 지정이 상대 역할 확인을 마치고 저장하기 전에 같은 직원이 헤드가 됐다. 나중에 저장하는 팀장 지정이 거절된다."""
    stopped, go = hold_lead_check(w)
    setting = asyncio.create_task(lead_set(w, "mira"))
    assert await asyncio.to_thread(stopped.wait, 10)
    assert (await w.env.ok(await put_head(w, "mira")))["profile"] == "mira"
    go.set()
    response = await setting
    assert response.status_code == 409 and response.json()["error"] == refusal("mira", "head")
    assert (await lead_of(w), w.env.runtime.head.scope.head()) == (LEAD, "mira")
    assert tools_of(w, DEVROOM) == {LEAD} and tools_of(w, HEAD_TOOLSET) == {"mira"}  # 켜고 끈 툴셋도 지정대로 돌아왔다
    await w.env.ok(await lead_set(w, HEAD))                       # 거절된 요청은 남지 않는다. 헤드였던 직원은 이제 팀장이 될 수 있다
    assert await lead_of(w) == HEAD and tools_of(w, DEVROOM) == {HEAD}


@world
async def test_a_lead_set_while_a_head_is_being_assigned_keeps_the_roles_apart(w):
    """반대 순서: 헤드 지정이 확인을 마치고 저장하기 전에 같은 직원이 팀장이 됐다. 나중에 저장하는 헤드 지정이 거절된다."""
    desk, state, stopped, go = w.service.head_desk, w.env.runtime.head.mem.state(), asyncio.Event(), asyncio.Event()
    real = desk._listed

    async def listed(profile):                                    # 확인 바로 다음에 하는 일(새 헤드의 툴셋 찾기)
        if not stopped.is_set():
            stopped.set()
            await go.wait()
        return await real(profile)

    desk._listed = listed
    assigning = asyncio.create_task(put_head(w, "mira"))
    await asyncio.wait_for(stopped.wait(), 10)
    await w.env.ok(await lead_set(w, "mira"))
    go.set()
    response = await assigning
    assert response.status_code == 409 and response.json()["error"] == refusal("mira", "dev_lead")
    assert await lead_of(w) == "mira" and w.env.runtime.head.mem.state() == state
    assert tools_of(w, DEVROOM) == {"mira"} and tools_of(w, HEAD_TOOLSET) == {HEAD}


@world
async def test_a_hired_lead_that_becomes_the_head_meanwhile_is_not_adopted(w):
    """고용으로 생기는 지정도 저장할 때 다시 본다."""
    forget_lead(w)
    stopped, go = hold_lead_check(w)
    adopting = asyncio.create_task(w.do(w.jobs.adopt_hired_lead, "local", "mira"))
    assert await asyncio.to_thread(stopped.wait, 10)
    await w.env.ok(await put_head(w, "mira"))
    go.set()
    with pytest.raises(ApiError) as caught:
        await adopting
    assert (caught.value.code, caught.value.details) == ("role_conflict", {"profile": "mira", "role": "head"})
    assert await lead_of(w) is None and w.env.runtime.head.scope.head() == "mira"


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


# -- 거절하기 전의 서버가 남긴 팀장 세션 -----------------------------------------------------------------------------------
def reopening(fn):
    """`restart`로 다시 켠 서버들을 끝에 닫는다."""
    async def run(w):
        w.opened = []
        try:
            await fn(w)
        finally:
            for runtime in w.opened:
                await runtime.shutdown()
    run.__name__, run.__doc__ = fn.__name__, fn.__doc__
    return world(run)


async def restart(w, *, updated=False):
    """서버를 다시 켠다. DB와 Hermes 세션은 그대로다. `updated`면 헤드 안내문의 판이 다른 서버에서 올라온 것이다."""
    if updated:
        w.env.runtime.store.run("UPDATE meta SET value = ? WHERE key = 'head_guide_gen'", (str(HEAD_GUIDE_GEN - 1),))
    await crash(w.env)
    w.env.runtime = reopen(w.env)
    w.opened.append(w.env.runtime)
    w.attach()


def session_row(w, topic, profile=HEAD):
    [row] = rows(w.env, "SELECT * FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic, profile))
    return row


def opens(w, row):
    """그 주제 세션이 연 Hermes 세션들의 열쇠."""
    keys = [c["idempotency_key"] for c in w.env.fake.calls_of("open_session")]
    return [key for key in keys if key.split(":")[0] == row["id"]]


async def old_lead_talk(w):
    """겸임을 거절하기 전의 서버에서 하던 팀장 대화. 팀장 대화도 헤드의 대화로 보아 헤드 안내·목차·개인 기억이 붙었다.
    (주제, 그때의 세션 행). `restart`하면 지금의 판정으로 돌아온다."""
    remember(w)
    merge_roles(w)
    w.env.runtime.head.scope.lead_talk = lambda topic_id, profile: False
    topic = await lead_talk(w, HEAD)
    first = turns(w.env, HEAD)[-1]["context_block"]
    block, _ = await ask(w, topic, HEAD, "적금 만기가 언제야?")
    assert HEAD_GUIDE_MARKER in first and HEAD_INDEX_MARKER in first and HEAD_RECALL_MARKER in block and SECRET in block
    row = session_row(w, topic)
    assert row["head_guide_sent_at"] and row["head_index_sent_at"] and row["head_recall"] and row["head_turn_no"] == 2
    return topic, row


async def moves_once(w, **how):
    topic, old = await old_lead_talk(w)
    await ask(w, w.head, HEAD, "안녕")
    room = session_row(w, w.head)
    w.env.runtime.store.run("UPDATE studio_jobs SET head_topic_id = ? WHERE topic_id = ?", (w.head, topic))
    await restart(w, **how)
    assert session_row(w, topic)["hermes_session_id"] == old["hermes_session_id"]
    assert bool(session_row(w, topic)["head_guide_sent_at"]) is not how.get("updated", False)

    first, [refused] = await ask(w, topic, HEAD, "이어서 하자", dict(action="index"))
    now = session_row(w, topic)
    assert now["id"] == old["id"] and now["hermes_session_id"] != old["hermes_session_id"]
    assert turns(w.env, HEAD)[-1]["session"] == now["hermes_session_id"] and opens(w, old) == [old["id"], f"{old['id']}:1"]
    assert not [marker for marker in HEAD_MARKERS if marker in first] and first.count(lead_guide()) == 1
    assert refused == {"ok": False, "error": NOT_ALLOWED}

    again, _ = await ask(w, topic, HEAD, "그다음은?")
    await restart(w, **how)
    later, _ = await ask(w, topic, HEAD, "또 그다음은?")
    assert session_row(w, topic)["hermes_session_id"] == now["hermes_session_id"] and opens(w, old) == [old["id"], f"{old['id']}:1"]
    assert lead_guide() not in again + later

    # 헤드 자신의 대화는 그대로이고, 헤드에게는 안내 글 하나만 간다
    block, [index] = await ask(w, w.head, HEAD, "적금 만기가 언제야?", dict(action="index"))
    assert session_row(w, w.head)["hermes_session_id"] == room["hermes_session_id"] and opens(w, room) == [room["id"]]
    assert SECRET in block and index["ok"]
    [notice] = [r["text"] for r in rows(w.env, "SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'agent' "
                                        "AND delivery_id IS NULL", (w.head,))]
    assert CREATE["title"] in notice and "새 세션" in notice and "0개" not in notice and SECRET not in notice


@reopening
async def test_an_old_merged_lead_talk_moves_to_a_new_session_once(w):
    """검증자의 순서: 팀장 대화에 헤드 안내·목차·개인 기억이 들어감 → 지금의 판정으로 바뀜 → 같은 개발의 대화를 이어 감. 첫 전달 전에
    세션이 한 번 바뀌고, 그 다음 전달과 서버를 다시 켠 뒤에는 바뀌지 않는다."""
    await moves_once(w)


@reopening
async def test_an_update_that_renews_the_guides_does_not_hide_the_old_session(w):
    """0.8.18까지의 서버에서 올라오면 안내문의 판이 달라, 시작할 때 모든 세션의 안내·목차 표시가 지워진다. 그래도 한 번 바뀐다."""
    await moves_once(w, updated=True)


@reopening
async def test_a_lead_who_used_to_be_the_head_goes_on_in_a_new_session(w):
    """헤드에서 내려온 뒤에도 팀장 대화는 "새 주제를 열어 주세요"로 막히지 않고 새 세션으로 이어진다. 개인 자료를 참고한 지난 답은
    계속 기억 정리와 맥락에서 빠진다."""
    topic, old = await old_lead_talk(w)
    w.env.runtime.head.mem.protect_session(w.env.runtime.head.mem.session_for(topic, HEAD))
    await restart(w)
    await w.env.ok(await put_head(w, "mira"))
    for text in ("이어서 하자", "그다음은?"):
        block, _ = await ask(w, topic, HEAD, text)
        assert not [marker for marker in HEAD_MARKERS if marker in block]
    now, mem = session_row(w, topic), w.env.runtime.head.mem
    assert opens(w, old) == [old["id"], f"{old['id']}:1"] and now["hermes_session_id"] != old["hermes_session_id"]
    assert [d["state"] for d in rows(w.env, "SELECT state FROM deliveries WHERE topic_id = ?", (topic,))] == ["done"] * 4
    assert mem.protected("session." + old["id"]) and mem.protected("topic." + topic)
    w.env.fake.auto_turn(now["hermes_session_id"], Delta("시험이 끝났습니다"), Complete())  # 새 세션의 후속 답도 보인다
    await wait_for(lambda: rows(w.env, "SELECT 1 FROM messages WHERE topic_id = ? AND text = '시험이 끝났습니다'", (topic,)))
    await w.env.idle()


@reopening
async def test_a_message_steered_into_the_old_session_waits_for_the_new_one(w):
    """옛 세션에서 Hermes가 스스로 시작한 차례가 도는 동안 끼워 넣은 글도 그 세션에 넣지 않는다."""
    topic, old = await old_lead_talk(w)
    await restart(w)
    await w.env.ok(await w.env.get(f"/topics/{topic}"))           # 첫 요청이 자동 차례를 받을 이벤트 루프를 잇는다
    gate = Gate()
    w.env.fake.auto_turn(old["hermes_session_id"], Delta("백그라운드 일이 "), Wait(gate), Complete(text="백그라운드 일이 끝났어요"))
    await wait_for(lambda: rows(w.env, "SELECT 1 FROM deliveries WHERE topic_id = ? AND follow_up_of IS NOT NULL "
                                       "AND reply_message_id IS NOT NULL", (topic,)))
    w.env.fake.script(HEAD, Complete(text="뒤의 답"))
    steered = await w.env.ok(await w.env.post(f"/topics/{topic}/messages", {"text": "끼워 넣는 것", "to": [HEAD], "mode": "steer"}), 201)
    delivery = steered["deliveries"][0]["id"]
    assert rows(w.env, "SELECT steer_of FROM deliveries WHERE id = ?", (delivery,))[0]["steer_of"] is not None
    await wait_for(lambda: w.env.fake.calls_of("steer") or rows(w.env, "SELECT 1 FROM deliveries WHERE id = ? AND steer_of IS NULL",
                                                                (delivery,)))
    assert w.env.fake.calls_of("steer") == []
    gate.open()
    await w.env.idle()
    last = turns(w.env, HEAD)[-1]
    assert last["text"].endswith("끼워 넣는 것") and last["session"] == session_row(w, topic)["hermes_session_id"]
    assert last["session"] != old["hermes_session_id"] and opens(w, old) == [old["id"], f"{old['id']}:1"]


@reopening
async def test_an_old_session_left_half_way_is_changed_again(w):
    """세션을 비운 뒤 비움을 적기 전에 끊기면 옛 세션으로 가지 않고, 다음 글이 한 번 더 바꾼다. 안내 글은 한 번뿐이다."""
    topic, old = await old_lead_talk(w)
    await ask(w, w.head, HEAD, "안녕")
    w.env.runtime.store.run("UPDATE studio_jobs SET head_topic_id = ? WHERE topic_id = ?", (w.head, topic))
    await restart(w)
    reads = w.jobs.reads
    write, reads._write = reads._write, lambda *a: (_ for _ in ()).throw(RuntimeError("끊김"))
    await send(w.env, topic, "이 글은 닿지 않는다", [HEAD])
    await w.env.idle()
    reads._write = write
    assert not [t for t in turns(w.env, HEAD) if "이 글은 닿지 않는다" in t["text"]]
    await restart(w)
    for text in ("다시 묻는다", "그다음은?"):
        await ask(w, topic, HEAD, text)
    assert opens(w, old) == [old["id"], f"{old['id']}:2"]
    assert len(rows(w.env, "SELECT 1 FROM messages WHERE topic_id = ? AND author_kind = 'agent' AND delivery_id IS NULL", (w.head,))) == 1


@reopening
async def test_lead_talks_without_head_text_keep_their_session(w):
    """헤드에게만 주는 글이 들어간 적 없는 팀장 대화는 겸임이 아니어도, 겸임이 저장된 채여도 세션이 바뀌지 않는다."""
    talks = {LEAD: await lead_talk(w, LEAD)}
    merge_roles(w)
    talks[HEAD] = await lead_talk(w, HEAD, "req_job_2")
    before = {who: session_row(w, topic, who) for who, topic in talks.items()}
    for updated in (False, True):
        for who, topic in talks.items():
            await ask(w, topic, who, "이어서 하자")
        await restart(w, updated=updated)
        for who, topic in talks.items():
            await ask(w, topic, who, "그다음은?")
    for who, topic in talks.items():
        assert session_row(w, topic, who)["hermes_session_id"] == before[who]["hermes_session_id"]
        assert opens(w, before[who]) == [before[who]["id"]]


@world
async def test_another_talk_of_a_former_head_is_still_refused(w):
    """팀장 대화가 아닌 곳에서는 개인 기억을 참고한 이전 헤드의 세션에 새 질문을 보내지 않는다(전과 같다)."""
    _, other = await new_topic(w.env, members=(HEAD, "mira"), title="다른 헤드 대화", name="다른 일")
    await ask(w, other, HEAD, "안녕")
    before = session_row(w, other)
    w.env.runtime.head.mem.protect_session(w.env.runtime.head.mem.session_for(other, HEAD))
    await w.env.ok(await put_head(w, "mira"))
    sent = await send(w.env, other, "이어서 하자", [HEAD])
    await w.env.idle()
    [delivery] = rows(w.env, "SELECT * FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],))
    assert (delivery["state"], delivery["error_message"]) == ("failed", "개인 기억을 참고한 이전 헤드 세션입니다. 새 주제를 열어 주세요.")
    assert session_row(w, other)["hermes_session_id"] == before["hermes_session_id"] and len(turns(w.env, HEAD)) == 1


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
