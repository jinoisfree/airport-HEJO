"""아이폰 알림이 다른 기능과 만나는 자리(계약 6절 **아이폰 알림**, 8절 **고객 카드 대기**·**개발 결정 대기**).

고객 카드, 헤드가 맡긴 개발, 시크릿 대화를 한 서버에 함께 두고 무엇이 몇 번 울리는지 본다. 기능마다의 규칙은 `test_push.py`,
`test_customer_wait_return.py`, `test_dev_link_views.py`, `test_secret_topic.py`가 본다.
"""

from __future__ import annotations

import json

from fake_customers import card_board
from fake_hermes import Approval, Complete, Delta, FakeHermes, Question, Raise
from harness import async_test, new_topic, send, wait_for
from hejo_app.constants import CUSTOMER_RESULT_GRACE_SECONDS
from hejo_app.dev_announce import emit_dev
from hejo_app.runner import HermesError
from test_dev_link_views import card_topics, head_view, topic_of
from test_head_dev_integration import appoint
from test_push import CUSTOMER, card_arrives, connect_customer, sent_titles, world

MARK = "시크릿표식-4821"  # 시크릿 대화에만 있는 말
OFFERED = {"attention": "push", "stage": "push", "offers": [{"approval_id": "apr_example_1", "kind": "push"}],
           "offer_messages": {"apr_example_1": "msg_0"}, "sign_request": {"message_id": "msg_1", "approval_id": "apr_example_1"}}


@async_test
async def test_a_push_waiting_for_approval_is_quiet_while_answers_and_customer_cards_ring_once(hermes_home):
    """푸시 안내 글, 승인 기록, 서명 요청은 '내 답 필요'에만 나온다. 전달 없는 안내 글을 고객 카드로 보지 않는다."""
    fake = FakeHermes.with_team()
    fake.toolset_configured["hejo_head"] = True
    async with world(hermes_home, fake=fake) as w:
        await w.hidden()
        await appoint(w.env, "default")
        project, head = await new_topic(w.env, ("default", "atlas"), title="헤드 주제")
        lead = (await w.env.ok(await w.env.post(f"/projects/{project}/topics", {"title": "팀장 대화"}), 201))["id"]
        await send(w.env, head, "그거 푸시해", ["default"])
        await w.env.idle()
        await connect_customer(w, card_board("승인 대기"))
        rung = ["default · 답이 끝났어요", "승인 대기"]
        assert sent_titles(w) == rung

        rt = w.env.runtime
        notice = rt.service.head_desk.notice(head, "job_1:push", "푸시할까요?")
        rt.views.dev_links = lambda topic_id: head_view(lead, **OFFERED) if topic_id == head else None
        rt.views.dev_waits = lambda: [head]
        topic = emit_dev(rt.bus, rt.views, head)
        assert notice and topic["sign_request"] and topic["offers"]
        await w.time.advance(120)
        assert sent_titles(w) == rung
        assert head in [item["topic_id"] for item in await card_topics(w.env)]

        await card_arrives(w, card_board("확인 필요", next_buttons=("의견", "종결")))  # 대조: 같은 때에도 다음 카드는 울린다
        assert sent_titles(w) == [*rung, "확인 필요"]


@async_test
async def test_a_topic_waiting_for_several_reasons_is_listed_once_and_does_not_ring_again(hermes_home):
    """처리되지 않아 돌아온 고객 카드, 개발 결정, 설정 확인이 한 주제에 겹쳐도 '내 답 필요'는 한 줄이고 알림은 처음 온 카드 한 번이다."""
    fake = FakeHermes.with_team()
    async with world(hermes_home, fake=fake) as w:
        await w.hidden()
        topic = await connect_customer(w, card_board("승인 대기"))
        fake.bind_session(CUSTOMER, "mira")
        fake.script("mira", Delta("처리하지 못했어요."), Complete())
        await send(w.env, topic, "승인", ["mira"])
        await w.env.idle()
        await w.time.settle()
        rung = ["승인 대기", "답이 끝났어요"]
        assert sent_titles(w) == rung and await card_topics(w.env) == []

        views = w.env.runtime.views
        views.dev_waits = views.setting_waits = lambda: [topic]
        await w.time.advance(CUSTOMER_RESULT_GRACE_SECONDS)
        await w.env.runtime.customers.run_once()
        await w.time.advance(120)
        assert (await topic_of(w.env, topic))["status"] == "HOLDING"
        assert [item["topic_id"] for item in await card_topics(w.env)] == [topic]
        assert sent_titles(w) == rung


@async_test
async def test_a_secret_conversation_rings_without_its_text_or_its_name(hermes_home):
    fake = FakeHermes.with_team()
    async with world(hermes_home, fake=fake) as w:
        await w.hidden()
        project, _ = await new_topic(w.env, ("mira",), lead="mira")
        fake.script("mira", Delta(MARK), Complete())
        started = await w.env.ok(await w.env.post(f"/projects/{project}/topics/start", {"text": MARK, "secret": True}), 201)
        topic = started["topic"]["id"]
        await w.env.idle()
        await w.env.ok(await w.env.request("PATCH", f"/topics/{topic}", body={"title": MARK}))

        fake.script("mira", Approval(request_id="r1", command=MARK), Question(), Delta(MARK), Complete())
        await send(w.env, topic, MARK, ["mira"])
        for count, answer in ((2, {"choice": "allow_once"}), (3, {"answers": {"q1": MARK}})):
            await wait_for(lambda: len(w.apple.sent) == count)
            pending = w.store.scalar("SELECT id FROM pending WHERE state = 'pending'")
            await w.env.ok(await w.env.post(f"/pending/{pending}/respond", answer))
        await w.env.idle()
        fake.script("mira", Raise(HermesError(MARK)))
        await send(w.env, topic, MARK, ["mira"])
        await w.env.idle()
        await wait_for(lambda: len(w.apple.sent) == 5)

        assert (await topic_of(w.env, topic))["title"] == MARK
        payloads = [sent.payload for sent in w.apple.sent]
        assert [(p["kind"], p["topic_id"]) for p in payloads] == [
            (kind, topic) for kind in ("completed", "approval", "question", "completed", "failed")]
        assert MARK not in json.dumps(payloads, ensure_ascii=False)
