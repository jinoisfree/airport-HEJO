"""시험 과제의 답이 팀장에게 가는 길(계약 6절 **개발팀장과 외주**의 **시험 과제의 답**).

그 글에 이어진 수혜 직원의 답만 팀장 대화로 간다. 같은 주제에 쌓인 다른 대화의 답은 가지 않고, 팀장의 `material`에도 나오지 않는다.
실제 조립·실제 채팅 서비스·실제 헤드 모듈을 잇고 모델(Hermes)과 개발 세션(Paseo)만 가짜다.
"""

from __future__ import annotations

import asyncio
import json
import threading
from contextlib import asynccontextmanager

import pytest

from fake_hermes import Complete, Delta, Gate, Raise, Wait
from harness import make_env, send, wait_for
from head.test_acceptance_delegation import HEAD, rows
from hejo_app.runner import HermesError, HermesUnavailable
from stage6_util import ok_message, wait_running
from test_devroom_finish import LEAD, world
from test_lead_talk_reads import Talk

TASK = "예시 엑셀 파일의 시트 목록을 알려 줘"


class Trial:
    """사용자가 받아들인 시험 과제 하나. 그 주제에는 수혜 직원 말고 mira·nova·헤드도 있다. 글마다 그 글에만 있는 표식을 넣는다."""

    def __init__(self, w):
        self.w, self.env, self.store = w, w.env, w.env.runtime.store

    async def open(self, *answer, who="mira"):
        """`answer`는 수혜 직원의 첫 차례다. 없으면 `과제대답`이라고 답한다."""
        self.lead = await Talk(self.w).open()
        self.job, self.who = self.lead.job, who
        for _ in range(20):                            # 정하지 않으면 팀장이 받은 글을 되풀이해 찾은 수가 는다
            self.env.fake.script(LEAD, Complete(text="확인했어요"))
        made = await self.w.do(self.w.jobs.lead_propose, self.job, kind="trial", title="시트 읽기",
                               data={"beneficiary": who, "task": TASK})
        self.id = made["proposal"]["id"]
        self.env.fake.script(who, *(answer or (Complete(text="과제대답 시트는 둘입니다"),)))
        await self.w.run(self.job, "proposal", proposal_id=self.id, action="accept")
        self.topic = self.proposal()["topic"]
        [self.sent] = rows(self.env, "SELECT * FROM messages WHERE topic_id = ?  AND author_kind = 'user'", (self.topic,))
        project = rows(self.env, "SELECT project_id FROM topics WHERE id = ?", (self.topic,))[0]["project_id"]
        await self.env.ok(await self.env.post(f"/projects/{project}/members", {"profiles": ["mira", "nova", HEAD]}))
        return self

    def proposal(self):
        return next(p for p in json.loads(self.w.job(self.job)["proposals"]) if p["id"] == self.id)

    async def say(self, asked, who, answer):
        """사용자가 그 주제에서 직원 한 명에게 따로 묻고 답을 받는다."""
        self.env.fake.script(who, Complete(text=f"{answer} 답입니다"))
        await send(self.env, self.topic, f"{asked} 물어요", [who])
        await self.env.idle()

    def protect(self, who):
        """그 직원이 그 주제에서 개인 자료를 읽었다는 표시(`RecallService`가 적는 것)를 DB에 직접 남긴다."""
        mem = self.env.runtime.head.mem
        mem.protect_session(mem.session_for(self.topic, who))

    async def background(self, answer):
        """수혜 직원이 백그라운드 작업을 끝내고 스스로 이어 답한다(후속 답)."""
        [row] = rows(self.env, "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (self.topic, self.who))
        self.env.fake.auto_turn(row["hermes_session_id"], Delta(f"{answer} 답입니다"), Complete())
        await wait_for(lambda: rows(self.env, "SELECT 1 FROM messages WHERE topic_id = ? AND state = 'completed' AND instr(text, ?) > 0",
                                    (self.topic, answer)))
        await self.env.idle()

    async def steer(self, asked):
        """수혜 직원이 답하는 중에 사용자가 글을 끼워 넣고, Hermes가 받았는지(거절·모름 포함)가 정해졌다. 그 글의 전달을 준다."""
        sent = await ok_message(self.env, self.topic, text=f"{asked} 물어요", to=[self.who], mode="steer")
        await wait_for(lambda: not self.env.runtime.engine._steer_pending)
        return self.delivery(sent["deliveries"][0]["id"])

    def delivery(self, delivery_id):
        return rows(self.env, "SELECT * FROM deliveries WHERE id = ?", (delivery_id,))[0]

    @asynccontextmanager
    async def restarted(self):
        """같은 DB와 Hermes로 서버를 다시 켠다. 안에서는 새 서버를 본다."""
        await self.env.runtime.engine.shutdown()
        async with make_env(self.env.home, fake=self.env.fake, clock=self.env.clock) as env:
            self.env = self.w.env = self.lead.env = env
            self.store, self.lead.head = env.runtime.store, env.runtime.head
            self.w.attach()
            yield

    def notices(self):
        """합쳐진 답을 보내지 않았다고 팀장에게 간 글."""
        return [row["text"] for row in self.w.told(self.job, "보내지 않았어요")]

    def deliveries(self):
        """시험 과제로 보낸 글의 전달(온 순서)."""
        return rows(self.env, "SELECT * FROM deliveries WHERE message_id = ? ORDER BY seq", (self.sent["id"],))

    def forget(self, *, sent=False):
        """이전 판이 남긴 행으로 되돌린다: 제안에 보낸 글이 적혀 있지 않다. `sent`면 24시간이 지나 보낸 쪽 id의 기록도 없다."""
        kept = [{k: v for k, v in p.items() if k != "message"} for p in json.loads(self.w.job(self.job)["proposals"])]
        self.store.run("UPDATE studio_jobs SET proposals = ? WHERE job_id = ?", (json.dumps(kept), self.job))
        if sent:
            self.store.run("DELETE FROM client_messages")

    async def watch(self):
        """주기 감시를 더 보낼 알림이 없을 때까지 돌린다."""
        for _ in range(12):
            sent = await self.w.do(self.w.jobs.tick)
            await self.env.idle()
            if sent == 0:
                return
        raise AssertionError("알림이 끝나지 않는다")

    async def drain(self):
        """수혜 직원이 아직 답하는 동안 다른 알림을 먼저 다 보낸다. 다음 감시가 보낼 것은 시험 과제의 답 하나다."""
        sent = 1
        while sent:
            await wait_for(lambda: not self.w.service.studio_chat._busy(self.lead.topic))
            sent = await self.w.do(self.w.jobs.tick)

    async def watch_around(self, place, name, change):
        """주기 감시 한 번을 `place.name`이 끝난 직후에 멈추고, 그 사이에 `change`를 한 뒤 이어 돌린다."""
        reached, resume, real = threading.Event(), threading.Event(), getattr(place, name)

        def paused(*args, **kwargs):
            found = real(*args, **kwargs)
            reached.set()
            assert resume.wait(10)
            return found

        setattr(place, name, paused)
        tick = asyncio.create_task(self.w.do(self.w.jobs.tick))
        await wait_for(reached.is_set)
        await change()
        resume.set()
        await tick
        delattr(place, name)
        await self.env.idle()

    async def delete(self):
        """사용자가 시험 과제의 주제를 지운다(일반 주제 삭제 경로). 그 직원의 세션도 함께 없어진다."""
        await self.env.ok(await self.env.delete(f"/topics/{self.topic}"))
        assert rows(self.env, "SELECT 1 FROM topic_sessions WHERE topic_id = ?", (self.topic,)) == []

    async def reached(self, *marks):
        """{표식: (팀장 대화에 간 알림 수, 팀장이 material에서 찾은 수)}"""
        await self.watch()
        return {mark: (len(self.w.told(self.job, mark)), (await self.lead.read(find=mark, kind="talk"))["total"]) for mark in marks}


GIVEN, KEPT_OUT = (1, 1), (0, 0)


def only(*given, out=()):
    return dict(dict.fromkeys(given, GIVEN), **dict.fromkeys(out, KEPT_OUT))


# -- 같은 주제의 다른 대화 ------------------------------------------------------------------------------------------------
@world
async def test_only_the_answer_to_the_trial_reaches_the_lead(w):
    """검증자가 재현한 순서 그대로다: 시험 과제의 답 → 관리 밖 직원과의 별개 대화 → 다른 직원의 보호된 답 → 주기 감시."""
    t = await Trial(w).open()
    await t.lead.managed("nova", False)
    await t.say("별개물음", "nova", "관리밖대답")
    await t.say("개인물음", HEAD, "보호된대답")
    t.protect(HEAD)
    expected = only("과제대답", out=("관리밖대답", "보호된대답"))
    assert await t.reached(*expected) == expected
    assert await t.reached(*expected) == expected                      # 다시 돌아도 한 번이다


@world
async def test_other_answers_of_the_same_staff_stay_in_the_topic(w):
    """수혜 직원이 다른 질문에 한 답과, 관리 중인 다른 직원의 답도 시험 과제의 답이 아니다."""
    t = await Trial(w).open()
    await t.say("다른물음", "mira", "딴대답")
    await t.say("직원물음", "nova", "직원대답")
    expected = only("과제대답", out=("딴대답", "직원대답"))
    assert await t.reached(*expected) == expected


# -- 수혜 직원의 상태 ----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("managed, protected, expected", [
    (True, False, GIVEN), (False, False, GIVEN), (True, True, KEPT_OUT), (False, True, KEPT_OUT)])
def test_a_protected_answer_is_not_sent(isolated_home, tmp_path, managed, protected, expected):
    """답한 세션이 개인 자료를 읽었으면 보내지 않는다. 헤드 관리가 꺼진 것만으로는 막지 않는다(사용자가 그 직원의 과제를 승인했다)."""
    @world
    async def body(w):
        t = await Trial(w).open()
        await t.lead.managed("mira", managed)
        if protected:
            t.protect("mira")
        assert await t.reached("과제대답") == {"과제대답": expected}

    body(isolated_home, tmp_path)


# -- 여러 글로 나뉜 답 ----------------------------------------------------------------------------------------------------
@world
async def test_a_later_answer_from_the_same_task_is_sent_too(w):
    """백그라운드 작업이 끝난 뒤 이어진 답도 한 번 간다. 그 세션에는 시험 과제밖에 없었으므로 그 과제의 답이다."""
    t = await Trial(w).open()
    assert await t.reached("과제대답") == only("과제대답")
    await t.background("뒤이은대답")
    assert await t.reached("과제대답", "뒤이은대답") == only("과제대답", "뒤이은대답")


@pytest.mark.parametrize("borrowed", ["head_relay", "head_wake"])
def test_a_turn_that_only_borrows_the_message_is_not_its_answer(isolated_home, tmp_path, borrowed):
    """보고·깨우기 전달은 주제의 글을 빌려 쓸 뿐이다. 그 답도, 거기에 이어진 답도 가지 않는다. 표시는 DB에 직접 남긴다."""
    @world
    async def body(w):
        t = await Trial(w).open(Raise(HermesError("대역 오류")))
        await t.env.idle()
        t.env.fake.script("mira", Complete(text="빌린대답 입니다"))
        await t.env.ok(await t.env.post(f"/deliveries/{t.deliveries()[0]['id']}/retry"), 201)
        await t.env.idle()
        t.store.run(f"UPDATE deliveries SET {borrowed} = 'example_1' WHERE id = ?", (t.deliveries()[-1]["id"],))
        await t.background("모를대답")
        expected = only(out=("빌린대답", "모를대답"))
        assert await t.reached(*expected) == expected

    body(isolated_home, tmp_path)


@world
async def test_a_later_answer_is_not_sent_when_another_question_came_between(w):
    """수혜 직원이 그 사이 다른 글을 받았으면 뒤이은 답이 어느 글의 것인지 모른다. 바로 앞에 돈 것이 시험 과제의 다시 시도여도 같다."""
    t = await Trial(w).open(Raise(HermesError("대역 오류")))
    await t.env.idle()
    [failed] = t.deliveries()
    assert failed["state"] == "failed"
    await t.say("다른물음", "mira", "딴대답")
    await t.background("모를대답1")
    t.env.fake.script("mira", Complete(text="과제대답 시트는 둘입니다"))
    await t.env.ok(await t.env.post(f"/deliveries/{failed['id']}/retry"), 201)
    await t.env.idle()
    await t.background("모를대답2")
    assert t.deliveries()[-1]["follow_up_of"] == t.deliveries()[-2]["id"]      # 채팅은 시험 과제의 전달 뒤에 이은 것으로 적는다
    expected = only("과제대답", out=("딴대답", "모를대답1", "모를대답2"))
    assert await t.reached(*expected) == expected


# -- 끼워 넣은 글과 합쳐진 답 ----------------------------------------------------------------------------------------------
MERGED = "과제대답 시트는 둘입니다. 끼운대답 고객은 셋이고 고객표식 입니다"
NOTICE = "[개발 진행 알림] 시험 과제 답을 보내지 않았어요(mira)\n과제: 시트 읽기\n답이 다른 글과 합쳐져 내용을 보내지 않았어요."


@world
async def test_an_answer_merged_with_a_steered_question_is_not_sent(w):
    """검증자가 재현한 순서 그대로다: 관리 밖 수혜 직원이 과제에 답하는 중 → 사용자가 무관한 질문을 끼워 넣음(접수됨) → 두 답을 한 글로 냄 →
    주기 감시. 팀장은 내용 없는 안내만 한 번 받는다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text=MERGED))
    await t.lead.managed("mira", False)
    [running] = t.deliveries()
    await wait_running(t.env, running["id"])
    steered = await t.steer("끼운물음")
    assert (steered["steer_of"], steered["state"]) == (running["id"], "running") and steered["started_at"]      # Hermes가 받았다
    gate.open()
    await t.env.idle()
    expected = only(out=("과제대답", "끼운대답", "고객표식", "끼운물음"))
    assert await t.reached(*expected) == expected
    assert t.notices() == [NOTICE]
    assert await t.reached(*expected, "합쳐져") == dict(expected, 합쳐져=GIVEN)      # 다시 돌아도 한 번이고, 팀장이 찾는 것도 안내뿐이다
    w.attach()
    await t.watch()
    assert t.notices() == [NOTICE]


OK, FAILED, STOPPED = (Complete(text="과제대답 시트는 둘입니다"), Complete(text="과제대답 시트는 둘", status="error", error="대역 오류"),
                       Complete(text="멈춰서 나오지 않는 답"))
REFUSED, UNHEARD, UNKNOWN = HermesError("거부됨"), HermesUnavailable("끊김"), TimeoutError()


@pytest.mark.parametrize("steered, answer, merged", [
    (None, FAILED, True), (None, STOPPED, True),                 # 받은 뒤 답이 실패하거나 사용자가 멈췄다
    (UNHEARD, OK, True), (UNKNOWN, OK, True),                    # 받았는지 모른다
    (UNKNOWN, FAILED, True),                                     # 모르는 채로 답의 오류를 물려받았다
    (REFUSED, OK, False), (REFUSED, FAILED, False)])             # 받지 않았다. 그 답에는 과제의 답만 있다
def test_only_a_refused_question_leaves_the_answer_as_it_was(isolated_home, tmp_path, steered, answer, merged):
    """끼워 넣기가 실패한 것이 확인된 답만 전처럼 가고, 합쳐졌는지 모르는 답은 합쳐진 것으로 본다."""
    @world
    async def body(w):
        gate = Gate()
        t = await Trial(w).open(Delta("과제대답 시트는"), Wait(gate), answer)
        first = t.deliveries()[0]["id"]
        await wait_for(lambda: rows(t.env, "SELECT 1 FROM messages WHERE delivery_id=? AND text=?", (first, "과제대답 시트는")))
        t.env.fake.steer_error = steered
        await t.steer("끼운물음")
        if answer is STOPPED:
            await t.env.ok(await t.env.post(f"/topics/{t.topic}/interrupt", {}))
        gate.open()
        await t.env.idle()
        parts = rows(t.env, "SELECT text FROM messages WHERE delivery_id=? OR reply_part_of=? ORDER BY seq", (first, first))
        assert parts[0]["text"].startswith("과제대답")
        if answer is STOPPED:
            assert [part["text"] for part in parts] == ["과제대답 시트는", ""]
        assert await t.reached("과제대답") == {"과제대답": KEPT_OUT if merged else GIVEN}
        assert t.notices() == ([NOTICE] if merged else [])

    body(isolated_home, tmp_path)


@world
async def test_a_protected_merged_answer_is_not_even_mentioned(w):
    """개인 자료를 읽은 세션의 답은 합쳐진 답이어도 전처럼 알리지 않는다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text=MERGED))
    await wait_running(t.env, t.deliveries()[0]["id"])
    await t.steer("끼운물음")
    gate.open()
    await t.env.idle()
    t.protect("mira")
    assert await t.reached("과제대답") == only(out=("과제대답",)) and t.notices() == []


@world
async def test_a_question_that_came_too_late_to_be_steered_in_does_not_hold_the_answer(w):
    """끼워 넣기 전에 답이 끝나면 그 글은 자기 차례로 돈다. 과제의 답은 전처럼 가고 그 글의 답은 가지 않는다."""
    gate, late = Gate(), asyncio.Event()
    t = await Trial(w).open(Wait(gate), Complete(text="과제대답 시트는 둘입니다"))
    [running] = t.deliveries()
    await wait_running(t.env, running["id"])
    engine, t.env.fake.steer_error = t.env.runtime.engine, AssertionError("끼워 넣지 않아야 한다")
    steer = engine._run_steer

    async def delayed(delivery_id):
        await late.wait()
        await steer(delivery_id)

    engine._run_steer = delayed
    t.env.fake.script("mira", Complete(text="끼운대답 입니다"))
    await ok_message(t.env, t.topic, text="끼운물음", to=["mira"], mode="steer")
    gate.open()
    await wait_for(lambda: t.deliveries()[0]["state"] == "done")
    late.set()
    await t.env.idle()
    expected = only("과제대답", out=("끼운대답",))
    assert await t.reached(*expected) == expected and t.notices() == []


@world
async def test_a_refused_question_gets_its_own_turn_after_the_answer(w):
    """Hermes가 거절한 글은 그 답 뒤에 자기 차례로 간다. 줄 선 동안에는 어느 답에 한 말인지 남는다. 과제의 답은 그 차례까지 끝난 뒤에 가고, 그
    글의 답은 가지 않는다."""
    gate, own = Gate(), Gate()
    t = await Trial(w).open(Wait(gate), Complete(text="과제대답 시트는 둘입니다"))
    [running] = t.deliveries()
    await wait_running(t.env, running["id"])
    t.env.fake.steer_error = REFUSED
    t.env.fake.script("mira", Wait(own), Complete(text="끼운대답 입니다"))
    waiting = await t.steer("끼운물음")
    assert (waiting["state"], waiting["steer_of"], waiting["started_at"]) == ("queued", running["id"], None)
    gate.open()
    await wait_running(t.env, waiting["id"])
    started = t.delivery(waiting["id"])
    assert started["steer_of"] is None and started["started_at"] and t.deliveries()[0]["state"] == "done"
    await t.drain()
    assert w.told(t.job, "과제대답") == []
    own.open()
    await t.env.idle()
    expected = only("과제대답", out=("끼운대답", "끼운물음"))
    assert await t.reached(*expected) == expected and t.notices() == []


@world
async def test_a_question_that_may_have_been_lost_is_tried_again_apart_from_the_answer(w):
    """받았는지 모르는 글은 자기 답으로 실패하고 다시 시도할 수 있다. 앞 답은 합쳐졌을 수 있으므로 안내만 가고, 다시 시도한 답은 가지 않는다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text=MERGED))
    [running] = t.deliveries()
    await wait_running(t.env, running["id"])
    t.env.fake.steer_error = UNHEARD
    lost = await t.steer("끼운물음")
    assert (lost["state"], lost["error_code"], lost["steer_of"]) == ("failed", "hermes_unavailable", running["id"])
    assert lost["started_at"] and lost["reply_message_id"] not in (None, t.deliveries()[0]["reply_message_id"])
    gate.open()
    await t.env.idle()
    t.env.fake.script("mira", Complete(text="다시한대답 입니다"))
    await t.env.ok(await t.env.post(f"/deliveries/{lost['id']}/retry"), 201)
    await t.env.idle()
    expected = only(out=("과제대답", "끼운대답", "고객표식", "다시한대답"))
    assert await t.reached(*expected) == expected and t.notices() == [NOTICE]


@pytest.mark.parametrize("sent", [True, False], ids=["sent", "not sent"])
def test_a_restart_does_not_change_what_the_answer_holds(isolated_home, tmp_path, sent):
    """답하는 중에 서버가 다시 켜져 그 답을 이어 듣는다. 보낸 글은 그 답과 합쳐진 것이고, 보내기 전이었던 글은 답 뒤에 자기 차례로 간다."""
    @world
    async def body(w):
        gate = Gate()
        t = await Trial(w).open(Wait(gate), Complete(text=MERGED if sent else "과제대답 시트는 둘입니다"))
        [running] = t.deliveries()
        await wait_running(t.env, running["id"])
        if sent:
            steered = (await t.steer("끼운물음"))["id"]
        else:
            t.env.fake.script("mira", Complete(text="끼운대답 입니다"))
            t.env.runtime.engine._run_steer = lambda _: asyncio.Event().wait()          # 보내기 전에 꺼진다
            steered = (await ok_message(t.env, t.topic, text="끼운물음", to=["mira"], mode="steer"))["deliveries"][0]["id"]
        async with t.restarted():
            row = t.delivery(steered)
            assert (row["state"], row["steer_of"], bool(row["started_at"])) == ("running" if sent else "queued", running["id"], sent)
            gate.open()
            await t.env.idle()
            assert (t.delivery(steered)["state"], t.delivery(steered)["steer_of"]) == ("done", running["id"] if sent else None)
            assert len(t.deliveries()) == 1 and len(t.env.fake.calls_of("resume_turn")) == 1
            expected = only(out=("과제대답", "끼운대답")) if sent else only("과제대답", out=("끼운대답",))
            assert await t.reached(*expected) == expected and t.notices() == ([NOTICE] if sent else [])

    body(isolated_home, tmp_path)


@world
async def test_a_refused_question_left_by_the_previous_version_leaves_the_answer_as_it_was(w):
    """이전 판은 거절된 글을 다시 보내지 않고 `hermes_error`로 끝냈다. 그 줄은 DB에 직접 남긴다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text="과제대답 시트는 둘입니다"))
    await wait_running(t.env, t.deliveries()[0]["id"])
    old = await t.steer("끼운물음")
    t.store.run("UPDATE deliveries SET state = 'failed', error_code = 'hermes_error', error_message = '거부됨' WHERE id = ?", (old["id"],))
    gate.open()
    await t.env.idle()
    assert await t.reached("과제대답") == only("과제대답") and t.notices() == []


@world
async def test_a_later_answer_is_not_sent_when_a_question_was_steered_in(w):
    """합쳐진 답 뒤에 이어진 답은 어느 글의 것인지 몰라 가지 않는다. 안내도 다시 가지 않는다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text="과제대답 시트는 둘입니다"))
    [running] = t.deliveries()
    await wait_running(t.env, running["id"])
    await t.steer("끼운물음")
    gate.open()
    await t.env.idle()
    await t.background("모를대답")
    expected = only(out=("과제대답", "모를대답"))
    assert await t.reached(*expected) == expected and t.notices() == [NOTICE]


@world
async def test_a_later_answer_merged_with_a_steered_question_is_not_sent(w):
    """과제의 답은 이미 갔고, 뒤이은 답을 하는 중에 글이 끼워 넣어졌다. 그 뒤이은 답에도 같은 판정을 쓴다."""
    t = await Trial(w).open()
    assert await t.reached("과제대답") == only("과제대답")
    gate = Gate()
    [row] = rows(t.env, "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = 'mira'", (t.topic,))
    t.env.fake.auto_turn(row["hermes_session_id"], Delta("뒤이은대답 입니다. "), Wait(gate), Delta("끼운대답 입니다"), Complete())
    await wait_for(lambda: t.deliveries()[-1]["follow_up_of"] and t.deliveries()[-1]["reply_message_id"])
    assert (await t.steer("끼운물음"))["steer_of"] == t.deliveries()[-1]["id"]
    gate.open()
    await t.env.idle()
    expected = only("과제대답", out=("뒤이은대답", "끼운대답"))
    assert await t.reached(*expected) == expected and t.notices() == [NOTICE]


@world
async def test_a_merged_answer_sent_before_the_update_is_not_followed_by_a_notice(w):
    """이전 판이 합쳐진 답을 이미 보냈으면 같은 열쇠라서 안내를 더 보내지 않는다. 이전 판의 읽기는 대역이다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text=MERGED))
    [running] = t.deliveries()
    await wait_running(t.env, running["id"])
    await t.steer("끼운물음")
    gate.open()
    await t.env.idle()
    [answer] = rows(t.env, "SELECT seq, text FROM messages WHERE topic_id = ? AND author_kind = 'agent'", (t.topic,))
    w.service.studio_chat._answers = lambda *args: [dict(answer)]
    assert await t.reached("끼운대답") == only("끼운대답")
    w.attach()
    assert await t.reached("끼운대답") == only("끼운대답") and t.notices() == []


# -- 감시가 읽은 뒤 지워지거나 보호된 답 ------------------------------------------------------------------------------------
@world
async def test_a_protected_answer_stays_in_when_its_topic_is_deleted_right_after_reading(w):
    """검증자가 재현한 순서 그대로다: 수혜 직원이 헤드이고 보호된 답은 정상 감시에서 막힘 → 다음 감시가 답을 읽은 직후 주제를 지움 → 감시 재개."""
    t = await Trial(w).open(who=HEAD)
    t.protect(HEAD)
    expected = only(out=("과제대답",))
    assert await t.reached(*expected) == expected
    await t.watch_around(w.service.studio_chat, "answers", t.delete)
    assert await t.reached(*expected) == expected and t.notices() == []


@pytest.mark.parametrize("merged", [False, True])
@pytest.mark.parametrize("change", ["delete", "protect"])
def test_an_answer_deleted_or_protected_before_it_is_sent_stays_in(isolated_home, tmp_path, change, merged):
    """보낼 답을 정한 뒤 실제로 보내기 전에 주제가 지워지거나 그 세션이 개인 자료를 읽었다. 합쳐진 답의 안내도 가지 않는다."""
    @world
    async def body(w):
        gate = Gate()
        t = await Trial(w).open(Wait(gate), Complete(text=MERGED))
        await wait_running(t.env, t.deliveries()[0]["id"])
        if merged:
            await t.steer("끼운물음")
        await t.drain()
        gate.open()
        await t.env.idle()

        async def protect():
            t.protect("mira")

        await t.watch_around(w.jobs, "_remember", t.delete if change == "delete" else protect)
        assert t.notices() == []
        assert await t.reached("과제대답") == only(out=("과제대답",)) and t.notices() == []

    body(isolated_home, tmp_path)


@world
async def test_nothing_comes_between_the_last_reading_and_the_sending(w):
    """팀장에게 글을 적는 순간에는 원본 주제가 남아 있다. 그때 다른 스레드가 지우려 하면 다 보낸 뒤에야 지워진다."""
    t = await Trial(w).open()
    send, there = w.service.send_message, []

    def remove():
        with t.store.txn():
            t.store.run("DELETE FROM topics WHERE id = ?", (t.topic,))

    def racing(topic_id, body, **kwargs):
        if "과제대답" in body["text"]:
            other = threading.Thread(target=remove)
            other.start()
            other.join(0.5)
            there.append(t.store.scalar("SELECT COUNT(*) FROM topics WHERE id = ?", (t.topic,)))
        return send(topic_id, body, **kwargs)

    w.service.send_message = racing
    assert await t.reached("과제대답") == only("과제대답")
    assert there == [1]
    await wait_for(lambda: rows(t.env, "SELECT 1 FROM topics WHERE id = ?", (t.topic,)) == [])


@world
async def test_an_answer_that_waited_for_the_lead_is_read_again(w):
    """팀장이 답하는 중이라 미룬 답은 다음 주기에 새로 읽는다. 그 사이 주제가 지워졌으면 가지 않는다."""
    gate = Gate()
    t = await Trial(w).open(Wait(gate), Complete(text="과제대답 시트는 둘입니다"))
    await wait_running(t.env, t.deliveries()[0]["id"])
    await t.drain()
    t.env.fake._scripts.pop(LEAD)
    hold = await w.lead_busy(t.job)
    gate.open()
    await wait_for(lambda: t.deliveries()[0]["state"] == "done")
    assert await w.do(w.jobs.tick) == 0 and w.told(t.job, "과제대답") == []
    await t.delete()
    hold.open()
    await t.env.idle()
    assert await t.reached("과제대답") == only(out=("과제대답",))


# -- 이전 판이 남긴 행 ----------------------------------------------------------------------------------------------------
@world
async def test_an_old_row_finds_its_message_by_the_id_it_was_sent_with(w):
    """보낸 글이 적혀 있지 않은 행은 보낸 쪽 id로 그 글을 찾는다."""
    t = await Trial(w).open()
    await t.say("직원물음", "nova", "직원대답")
    t.forget()
    expected = only("과제대답", out=("직원대답",))
    assert await t.reached(*expected) == expected


@world
async def test_an_old_row_without_its_message_sends_nothing(w):
    """어느 글이었는지 알 근거가 없으면 주제 전체로 대신하지 않는다."""
    t = await Trial(w).open()
    await t.say("직원물음", "nova", "직원대답")
    t.forget(sent=True)
    expected = only(out=("과제대답", "직원대답"))
    assert await t.reached(*expected) == expected


@world
async def test_an_answer_sent_before_the_update_is_not_sent_again(w):
    """이미 보낸 답은 업데이트 뒤에도 같은 열쇠다(`trial:<제안>:<그 답의 순번>`)."""
    t = await Trial(w).open()
    assert await t.reached("과제대답") == only("과제대답")
    [answer] = rows(t.env, "SELECT seq FROM messages WHERE topic_id = ? AND author_kind = 'agent'", (t.topic,))
    trials = [key for key in json.loads(w.job(t.job)["relays"]) if key.startswith("trial:")]
    assert trials == [f"trial:{t.id}:{answer['seq']}"]
    t.forget()
    w.attach()
    assert await t.reached("과제대답") == only("과제대답")


@world
async def test_the_message_is_known_after_its_sending_id_expired(w):
    """보낸 쪽 id의 기록은 하루 뒤 지워진다. 그 뒤에 온 답(다시 시도)도 한 번 간다."""
    t = await Trial(w).open(Raise(HermesError("대역 오류")))
    await t.env.idle()
    t.store.run("DELETE FROM client_messages")
    t.env.fake.script("mira", Complete(text="과제대답 시트는 둘입니다"))
    await t.env.ok(await t.env.post(f"/deliveries/{t.deliveries()[0]['id']}/retry"), 201)
    await t.env.idle()
    assert await t.reached("과제대답") == only("과제대답")
