"""고객 카드의 버튼 글자와 맥락 붙이기(계약 9.3절 **카드 버튼의 글자**).

고객 채널의 도구는 버튼 글자와 정확히 같은 글만 선택으로 받는다. 그래서 다른 직원을 부른 뒤에도 버튼 글자는 맥락 없이 가고,
붙이지 않은 발화는 다음 전달에 붙는다. `mira`가 고객 채널에 연결된 직원, `atlas`가 부른 직원이다.
"""

from __future__ import annotations

import json
from typing import Any

import pytest

from fake_customers import card_board
from fake_hermes import Complete, Delta, Gate, Wait
from harness import async_test, attached, make_env, new_topic, send, wait_for
from hejo_app.head.connect import BRIEF_HEADER
from stage6_util import delivery_state, ok_message, upload, wait_running
from test_stage10_resume import _customer_topic
from test_stage10_sync import sid

ASKED = "@atlas 재고 확인해줘"
ANSWER = "재고 있어요."
CONTEXT = f"사용자: {ASKED}\natlas: {ANSWER}"


def turns(env, profile: str = "mira") -> list[tuple[str, str | None]]:
    """그 직원에게 간 (글, 맥락 블록)."""
    return [(c["text"], c["context_block"]) for c in env.fake.calls_of("run_turn") if c["profile"] == profile]


async def ask_atlas(env, tid: str) -> None:
    env.fake.script("atlas", Delta(ANSWER), Complete())
    await send(env, tid, ASKED, ["atlas"])
    await env.idle()


async def say(env, tid: str, text: str, **body: Any) -> None:
    await ok_message(env, tid, text=text, to=["mira"], **body)
    await env.idle()


async def new_card(env, uid: str, *buttons: str) -> None:
    env.customers.add_card("mira", sid(1), card_board("새 카드", next_buttons=buttons), uid=uid)
    await env.runtime.customers.run_once()


@async_test
async def test_button_goes_alone_and_the_other_members_words_follow_with_the_next_message(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        await say(env, tid, "승인")
        await say(env, tid, "거절")  # 이어서 눌러도 붙지 않은 채로 남는다
        await say(env, tid, "재고 얘기도 넣어줘")
        await say(env, tid, "고마워")  # 한 번 붙은 뒤에는 되풀이하지 않는다
        assert turns(env) == [("승인", None), ("거절", None), ("재고 얘기도 넣어줘", CONTEXT), ("고마워", None)]


@async_test
async def test_words_that_arrive_while_the_button_turn_runs_are_also_kept(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete("보냈어요."))
        sent = await ok_message(env, tid, text="승인", to=["mira"])
        await wait_running(env, sent["deliveries"][0]["id"])
        env.fake.script("atlas", Delta(ANSWER), Complete())
        asked = await send(env, tid, ASKED, ["atlas"])
        await wait_for(lambda: delivery_state(env, asked["deliveries"][0]["id"]) == "done")
        gate.open()
        await env.idle()
        await say(env, tid, "다음은?")
        assert turns(env) == [("승인", None), ("다음은?", CONTEXT)]


@pytest.mark.parametrize("text, context", [
    (" 승인 ", None), ("승인\n", None), ("의견", None),
    ("승인해", CONTEXT), ("이렇게 답해", CONTEXT), ("승인 거절", CONTEXT), ("승", CONTEXT),
])
@async_test
async def test_only_the_exact_button_text_goes_without_context(tmp_path, text, context):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        await say(env, tid, text)
        assert turns(env) == [(text, context)]  # 글은 보낸 그대로다. 앞뒤 공백은 고객 채널의 도구가 뗀다


@async_test
async def test_only_the_last_imported_card_before_the_message_counts(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        await new_card(env, "u2", "의견", "종결")
        await say(env, tid, "종결")
        await say(env, tid, "승인")  # 앞 카드에만 있던 버튼
        assert turns(env) == [("종결", None), ("승인", CONTEXT)]


@async_test
async def test_a_retry_is_judged_by_the_card_the_message_answered(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        env.fake.script("mira", Complete(status="error", error="실패"))
        sent = await ok_message(env, tid, text="승인", to=["mira"])
        await env.idle()
        await new_card(env, "u2")
        await env.ok(await env.post(f"/deliveries/{sent['deliveries'][0]['id']}/retry"), 201)
        await env.idle()
        assert turns(env) == [("승인", None), ("승인", None)]


@async_test
async def test_a_plain_text_after_the_card_leaves_no_button(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        env.customers.add_text("mira", sid(1), "직접 답장함", uid="t1")
        await env.runtime.customers.run_once()
        await ask_atlas(env, tid)
        await say(env, tid, "승인")
        assert turns(env) == [("승인", CONTEXT)]


@pytest.mark.parametrize("board", [
    None, "승인", ["승인"], {}, {"next": None}, {"next": "승인"}, {"next": {"승인": 1}}, {"next": [None, 1, ["승인"]]}])
@async_test
async def test_a_card_without_readable_buttons_changes_nothing(tmp_path, board):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        env.runtime.store.run("UPDATE messages SET card = ? WHERE topic_id = ? AND card IS NOT NULL",
                              (None if board is None else json.dumps(board, ensure_ascii=False), tid))
        await say(env, tid, "승인")
        assert turns(env) == [("승인", CONTEXT)]


@async_test
async def test_an_ordinary_topic_keeps_its_context(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await new_topic(env)
        await ask_atlas(env, tid)
        await say(env, tid, "승인")
        (text, context), = turns(env)
        assert text == "승인" and CONTEXT in attached(context)


@async_test
async def test_a_message_handed_over_by_the_head_keeps_its_context(tmp_path):
    """헤드의 말이 고객 답장 승인이 되면 안 되므로 버튼 글자와 같아도 지금처럼 맥락이 붙는다."""
    async with make_env(tmp_path / "h") as env:
        pid, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        service, store = env.runtime.service, env.runtime.store
        route = {"head_profile": "default", "origin_topic_id": tid, "origin_message_id": "msg_origin", "new_topic": False}
        with store.txn():
            message, deliveries = service._insert_user_message(
                tid, pid, "승인", ["mira"], [], "queue", store.now_ts(), head_route=json.dumps(route))
        env.runtime.engine.schedule_after_send(message, deliveries)
        await env.idle()
        assert turns(env) == [("승인", f"{BRIEF_HEADER}\n\n{CONTEXT}")]


@async_test
async def test_a_button_text_with_an_attachment_also_goes_without_context(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await ask_atlas(env, tid)
        photo = await upload(env, tid)
        await say(env, tid, "승인", attachments=[photo["id"]])
        assert turns(env) == [("승인", None)]
        assert len(env.fake.calls_of("run_turn")[-1]["attachments"]) == 1
