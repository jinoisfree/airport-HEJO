"""앞말은 표시 전용이다. 실제처럼 완료 때 마지막 보고만 오는 전달을 메시지 페이지와 이벤트 양쪽에서 확인한다."""

import pytest

from fake_hermes import Complete, Delta, Gate, Interim, Think, ToolEnd, ToolGenerating, ToolStart, Wait
from harness import async_test, make_env, messages, new_topic, send, wait_for
from stage6_util import dump_database_text
from test_secret_delivery import secret_env
from test_secret_topic import begin
from test_stage10_resume import _customer_topic


@async_test
async def test_tool_boundaries_survive_completion_and_reopen(hermes_home):
    first, second, report = "잠깐만요.", "확인할게요.", "결과입니다.\n\n세부 내용입니다."
    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta("잠깐"), Think(), Delta("만요."), Interim(first, True),
                        ToolGenerating("read_file"), ToolStart("a", "read_file"), ToolEnd("a", "read_file"),
                        ToolStart("b", "read_file"), Delta(second), ToolStart("b", "read_file"),
                        ToolStart("c", "skill_view"), Delta(report), Wait(gate), Complete(report))
        await send(env, topic, "확인", ["mira"])
        store = env.runtime.store
        await wait_for(lambda: store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == first + second + report)
        _, live = await messages(env, topic)
        gate.open()
        await env.idle()
        user, done = await messages(env, topic)
        events = env.runtime.engine.bus.replay_after(0)
        assert "preludes" not in user and done["text"] == report
        assert live["preludes"] == [{"index": 0, "text": first, "in_text": True}, {"index": 1, "text": second, "in_text": True}]
        assert [e.data["prelude"] for e in events if e.type == "message.activity" and "prelude" in e.data] == live["preludes"]
        assert done["preludes"] == [dict(p, in_text=False) for p in live["preludes"]]
        assert next(e.data["message"] for e in events if e.type == "message.completed")["preludes"] == done["preludes"]
    async with make_env(hermes_home) as env:
        assert (await messages(env, topic))[-1] == done


@async_test
async def test_unstreamed_commentary_is_display_only_and_replayed_once(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        seal = Interim("도구 앞말", False)
        env.fake.script("mira", seal, ToolStart("a", "read_file"), seal, ToolStart("b", "read_file"), Complete("보고"))
        await send(env, topic, "확인", ["mira"])
        await env.idle()
        _, done = await messages(env, topic)
        assert done["text"] == "보고"
        assert done["preludes"] == [{"index": 0, "text": "도구 앞말", "in_text": False}]
        await send(env, topic, "이어서", ["atlas"])
        await env.idle()
        block = env.fake.calls_of("run_turn")[-1]["context_block"]
        assert "mira: 보고" in block and "도구 앞말" not in block


@async_test
async def test_previously_sealed_text_survives_resume_during_a_tool(hermes_home):
    gate = Gate()
    async with make_env(hermes_home) as env:
        fake = env.fake
        _, topic = await new_topic(env)
        fake.script("mira", Delta("앞말"), ToolStart("a", "read_file"), Wait(gate),
                    ToolEnd("a", "read_file"), Delta("보고"), Complete("보고"))
        await send(env, topic, "확인", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT preludes FROM messages WHERE author_kind='agent'") is not None)
    async with make_env(hermes_home, fake=fake) as env:
        gate.open()
        await env.idle()
        _, done = await messages(env, topic)
        assert done["text"] == "보고"
        assert done["preludes"] == [{"index": 0, "text": "앞말", "in_text": False}]


@async_test
async def test_cancelled_and_fenced_text_do_not_duplicate_or_split_code(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta("앞"), ToolStart("a", "read_file"), Delta("\n```swift\n"),
                        ToolStart("b", "read_file"), Delta("let x = 1"), Complete("", status="interrupted"))
        await send(env, topic, "확인", ["mira"])
        await env.idle()
        _, done = await messages(env, topic)
        assert done["text"] == "앞\n```swift\nlet x = 1"
        assert done["preludes"] == [{"index": 0, "text": "앞", "in_text": True}]


@async_test
async def test_customer_has_no_prelude_in_message_or_replayed_events(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await _customer_topic(env)
        env.fake.script("mira", Delta("조각"), ToolStart("a", "read_file"), Interim("추가 앞말", False),
                        ToolStart("b", "read_file"), Complete("보낸 글"))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "승인"}), 201)
        await env.idle()
        done = (await messages(env, topic))[-1]
        assert done["text"] == "보낸 글" and "preludes" not in done
        assert "추가 앞말" not in dump_database_text(env)
        assert all("prelude" not in e.data for e in env.runtime.engine.bus.replay_after(0))


@async_test
async def test_secret_preludes_are_archived_and_erased_with_reply(hermes_home):
    async with secret_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        env.fake.script("mira", Delta("비밀앞말"), ToolStart("a", "read_file"), Complete("최종"))
        topic = (await begin(env, project))["topic"]["id"]
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        assert (await messages(env, topic))[-1]["preludes"][0]["text"] == "비밀앞말"
        await env.ok(await env.delete(f"/topics/{topic}"))
        assert "비밀앞말" not in dump_database_text(env)


@async_test
async def test_existing_schema_four_messages_keep_their_text(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Complete("기존 글"))
        await send(env, topic, "질문", ["mira"])
        await env.idle()
        old = await messages(env, topic)
        store = env.runtime.store
        store.run("ALTER TABLE messages DROP COLUMN preludes")
    async with make_env(hermes_home) as env:
        assert env.runtime.store.schema_version == 4
        assert await messages(env, topic) == old
        assert "preludes" in {r["name"] for r in env.runtime.store.all("PRAGMA table_info(messages)")}


@async_test
async def test_comment_after_tool_generation_belongs_to_the_actual_start(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", ToolGenerating("read_file"), Interim("읽어 볼게요.", False),
                        ToolStart("a", "read_file"), ToolEnd("a", "read_file"), Complete("결과입니다."))
        await send(env, topic, "확인", ["mira"])
        await env.idle()
        _, done = await messages(env, topic)
        assert len(done["activities"]) == 1
        assert done["preludes"] == [{"index": 0, "text": "읽어 볼게요.", "in_text": False}]
        events = env.runtime.engine.bus.replay_after(0)
        assert [e.data["prelude"] for e in events if "prelude" in e.data] == done["preludes"]


@async_test
async def test_title_marker_is_never_in_a_prelude(hermes_home):
    from test_hv12_topic_title import MARK, make_project, start

    async with make_env(hermes_home) as env:
        project = await make_project(env)
        env.fake.script("mira", Delta(MARK + "\n앞말"), ToolStart("a", "read_file"), Complete("보고"))
        topic = (await start(env, project))["topic"]["id"]
        await env.idle()
        _, done = await messages(env, topic)
        assert done["text"] == "보고"
        assert done["preludes"] == [{"index": 0, "text": "앞말", "in_text": False}]


@async_test
async def test_auto_turn_only_releases_preludes_with_a_visible_reply(hermes_home):
    from test_follow_up import answered, row_made

    async with make_env(hermes_home) as env:
        topic, base, sid = await answered(env)
        env.fake.auto_turn(sid, Interim("후속 앞말", False), ToolStart("a", "read_file"), Complete("후속 보고"), after=base)
        await row_made(env)
        await env.idle()
        reply = (await messages(env, topic))[-1]
        assert reply["text"] == "후속 보고"
        assert reply["preludes"] == [{"index": 0, "text": "후속 앞말", "in_text": False}]


@async_test
async def test_auto_turn_blank_completion_keeps_held_tail_and_shows_prelude_once(hermes_home):
    """빈 완료는 누적 글이 답이다. 침묵 표식일 수 있어 붙잡아 둔 끝 글자도 누적 글이므로 앞말은 본문 안에 남는다."""
    from test_follow_up import answered, row_made

    async with make_env(hermes_home) as env:
        topic, base, sid = await answered(env)
        env.fake.auto_turn(sid, Delta("앞말입니다."), ToolStart("a", "read_file"), Delta("결과입니다.\nNO"), Complete(""), after=base)
        await row_made(env)
        await env.idle()
        reply = (await messages(env, topic))[-1]
        assert reply["text"] == "앞말입니다.결과입니다.\nNO"
        assert reply["preludes"] == [{"index": 0, "text": "앞말입니다.", "in_text": True}]


@async_test
async def test_report_that_starts_like_the_prelude_is_not_cut(hermes_home):
    """보고가 조각 없이 완료 때만 오면 누적 글은 앞말뿐이다. 보고가 같은 문장으로 시작해도 앞말을 본문의 일부로 보지 않는다."""
    from test_follow_up import answered, row_made

    first, report = "확인했습니다.", "확인했습니다. 결과는 셋입니다."
    steps = (Delta(first), ToolStart("a", "read_file"), Complete(report))
    async with make_env(hermes_home) as env:
        topic, base, sid = await answered(env)
        env.fake.auto_turn(sid, *steps, after=base)
        await row_made(env)
        await env.idle()
        env.fake.script("mira", *steps)
        await send(env, topic, "확인", ["mira"])
        await env.idle()
        items = await messages(env, topic)
        for reply in (items[-3], items[-1]):
            assert reply["text"] == report
            assert reply["preludes"] == [{"index": 0, "text": first, "in_text": False}]


async def correct(env, topic, text):
    from stage6_util import ok_message

    sent = await ok_message(env, topic, text=text, to=["mira"], mode="steer")
    key = sent["deliveries"][0]["id"]
    await wait_for(lambda: any(c["text"] == text for c in env.fake.calls_of("steer")))
    await wait_for(lambda: key not in getattr(env.runtime.engine, "_steer_pending", {}))


@async_test
async def test_redirect_keeps_numbered_deltas_and_filters_second_title(hermes_home):
    from test_hv12_topic_title import MARK, drain, make_project, start, title_of

    first = "\n".join(f"{i}. 바다에 대한 사실" for i in range(1, 13)).ljust(440, "가")
    tail = "끊긴 13번부터 이어서 씁니다.\n13. 해빙"
    gate, finish = Gate(), Gate()
    async with make_env(hermes_home) as env:
        project = await make_project(env)
        queue = env.runtime.bus.subscribe()
        env.fake.script("mira", Delta(MARK + "\n" + first), Wait(gate), Delta("\n\n[[주"), Delta("제: {G0} 바다]]\n"),
                        Delta(tail), Wait(finish), Complete(tail))
        topic = (await start(env, project))["topic"]["id"]
        store = env.runtime.store
        await wait_for(lambda: store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == first)
        await correct(env, topic, "어서 이어 써 줘")
        gate.open()
        await wait_for(lambda: store.scalar("SELECT text FROM messages WHERE author_kind='agent' ORDER BY seq DESC LIMIT 1").endswith(tail))
        live = (await messages(env, topic))[-1]
        deltas = "".join(d["text"] for kind, d in drain(queue) if kind == "message.delta")
        finish.open()
        await env.idle()
        done = (await messages(env, topic))[-1]
        assert "[[주제" not in deltas and live["text"] == tail
        assert done["text"] == tail and first + tail == deltas
        assert [r["text"] for r in await messages(env, topic)][1:] == [first, "어서 이어 써 줘", tail]
        assert title_of(env, topic) == "메일 정리"
    async with make_env(hermes_home) as env:
        assert (await messages(env, topic))[-1] == done


@async_test
async def test_redirect_twice_retains_prefix_once_across_restart(hermes_home):
    one, two = Gate(), Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        fake = env.fake
        fake.script("mira", Delta("앞"), Wait(one), Delta("\n\n가운데"), Wait(two), Delta("\n\n끝"), Complete("끝"))
        await send(env, topic, "시작", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == "앞")
        await correct(env, topic, "첫 번째")
        one.open()
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_kind='agent' ORDER BY seq DESC LIMIT 1").endswith("가운데"))
        await correct(env, topic, "두 번째")
    async with make_env(hermes_home, fake=fake) as env:
        two.open()
        await env.idle()
        done = (await messages(env, topic))[-1]
        assert [r["text"] for r in await messages(env, topic)] == ["시작", "앞", "첫 번째", "가운데", "두 번째", "끝"]
        assert not done.get("preludes")
        assert len(fake.calls_of("steer")) == 2


@async_test
async def test_redirect_after_tool_keeps_display_and_full_completion_once(hermes_home):
    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta("도구 앞"), ToolStart("t", "terminal"), Wait(gate), ToolEnd("t", "terminal"),
                        Delta("결과"), Complete("도구 앞결과"))
        await send(env, topic, "시작", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT preludes FROM messages WHERE author_kind='agent'"))
        await correct(env, topic, "추가")
        gate.open()
        await env.idle()
        done = (await messages(env, topic))[-1]
        assert done["text"] == "결과" and not done.get("preludes")
        assert (await messages(env, topic))[1]["preludes"] == [{"index": 0, "text": "도구 앞", "in_text": True}]


@async_test
async def test_redirect_between_tool_and_report_keeps_both_without_repeating(hermes_home):
    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta("시작"), ToolStart("t", "terminal"), ToolEnd("t", "terminal"),
                        Delta("첫 결과"), Wait(gate), Delta("\n\n둘째 결과"), Complete("둘째 결과"))
        await send(env, topic, "확인", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == "시작첫 결과")
        await correct(env, topic, "다음")
        gate.open()
        await env.idle()
        done = (await messages(env, topic))[-1]
        assert done["text"] == "둘째 결과" and not done.get("preludes")
        assert (await messages(env, topic))[1]["preludes"] == [{"index": 0, "text": "시작", "in_text": True}]


@async_test
async def test_auto_turn_title_never_streams(hermes_home):
    from test_follow_up import answered, row_made
    from test_hv12_topic_title import drain

    async with make_env(hermes_home) as env:
        topic, base, sid = await answered(env)
        queue = env.runtime.bus.subscribe()
        env.fake.auto_turn(sid, Delta("[[주"), Delta("제: {G0} 자동]]\n보고"), Complete("[[주제: {G0} 자동]]\n보고"), after=base)
        await row_made(env)
        await env.idle()
        assert "".join(d["text"] for kind, d in drain(queue) if kind == "message.delta") == "보고"
        assert (await messages(env, topic))[-1]["text"] == "보고"


@async_test
async def test_three_breaks_and_restart_in_second_bubble(hermes_home):
    a, b = Gate(), Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        fake = env.fake
        fake.script("mira", Delta("앞"), Wait(a), Delta("\n\n\n새 답 1"), Wait(b), Complete("새 답 1\n새 답 2"))
        await send(env, topic, "일", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == "앞")
        await correct(env, topic, "질문")
        a.open()
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text LIKE '%새 답 1'"))
    async with make_env(hermes_home, fake=fake) as env:
        b.open()
        await env.idle()
        assert [m["text"] for m in await messages(env, topic)] == ["일", "앞", "질문", "새 답 1\n새 답 2"]


@async_test
async def test_second_redirect_discards_unfinished_title(hermes_home):
    from test_hv12_topic_title import MARK, drain, make_project, start

    a, b = Gate(), Gate()
    async with make_env(hermes_home) as env:
        project = await make_project(env)
        queue = env.runtime.bus.subscribe()
        env.fake.script("mira", Delta(MARK + "\n앞"), Wait(a), Delta("\n\n[[주제: {G0} 끊긴"), Wait(b),
                        Delta("\n\n[[주제: {G0} 다음]]\n뒤"), Complete("뒤"))
        topic = (await start(env, project))["topic"]["id"]
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == "앞")
        await correct(env, topic, "첫 질문")
        a.open()
        await wait_for(lambda: any(st.mark and "끊긴" in st.mark.head for st in env.runtime.engine._streams.values()))
        await correct(env, topic, "다음 질문")
        b.open()
        await env.idle()
        assert "[[주" not in "".join(d["text"] for kind, d in drain(queue) if kind == "message.delta")
        assert [m["text"] for m in await messages(env, topic) if m["author_kind"] == "agent"] == ["앞", "뒤"]


def rendered(rows):
    out = []
    for row in rows:
        text = row["text"]
        for part in row.get("preludes", []):
            assert row["delivery_id"]  # 맥 0.8.20도 앞말을 나눠 그리는 조건
            if part["in_text"]:
                assert text.startswith(part["text"])
                text = text[len(part["text"]):]
            out.append(part["text"])
        if text.strip():
            out.append(text.strip())
    return out


@pytest.mark.parametrize("between", [False, True])
@async_test
async def test_head_answers_in_spoken_order(hermes_home, between):
    a, b, c = Gate(), Gate(), Gate()
    ask = "어느 정도 진행 중이냐 맥북 써도 된다"
    first, second = "알았어 맥북도 바로 쓸게.", "고치게 할게. 시험도 준비할게."
    lead, other = "개발팀장도 일하고 있냐?", "또 하나 궁금한 게 있어."
    checking, later, result = "그건 지금 바로 확인해 볼게.", "그 질문도 볼게.", "진행 상황은 새로 만드는 게 거의 끝났어."
    expected = [ask, first, second, lead, *([checking] if between else []), other, later if between else checking, result]
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta(first), ToolStart("a", "read_file"), ToolEnd("a", "read_file"),
                        Interim(second, False), ToolStart("b", "terminal"), Wait(a), ToolEnd("b", "terminal"),
                        *([Delta(checking), Wait(b)] if between else []),
                        Delta(later if between else checking), ToolStart("c", "read_file"), Wait(c),
                        ToolEnd("c", "read_file"), Delta(result), Complete(result))
        await send(env, topic, ask, ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE preludes LIKE ?", ("%시험도%",)))
        await correct(env, topic, lead)
        if between:
            a.open()
            await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text LIKE ?", ("%확인해%",)))
        await correct(env, topic, other)
        b.open()
        a.open()
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE preludes LIKE ?", ("%질문도%" if between else "%확인해%",)))
        live = await messages(env, topic)
        assert env.runtime.service.unread_topics()["items"] == []
        c.open()
        await env.idle()
        assert rendered(live) == expected[:-1]
        assert rendered(await messages(env, topic)) == expected
    async with make_env(hermes_home) as env:
        assert rendered(await messages(env, topic)) == expected


@pytest.mark.parametrize("stop", [True, False])
@async_test
async def test_split_time_and_terminal_state(hermes_home, stop):
    start, a, b = Gate(), Gate(), Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Think(), Wait(start), Delta("```python\nprint(1)"), Wait(a),
                        Delta("바로 볼게요"), Wait(b), Complete(status="error", error="오류"))
        await send(env, topic, "일", ["mira"])
        store = env.runtime.store
        await wait_for(lambda: store.scalar("SELECT 1 FROM messages WHERE author_kind='agent'"))
        env.clock.advance(45)
        before = store.now_ts()
        start.open()
        await wait_for(lambda: store.scalar("SELECT 1 FROM messages WHERE text LIKE '%print%'"))
        assert (await messages(env, topic))[-1]["created_at"] == before
        env.clock.advance(60)
        await correct(env, topic, "질문")
        env.clock.advance(5)
        after = store.now_ts()
        a.open()
        await wait_for(lambda: store.scalar("SELECT 1 FROM messages WHERE text='바로 볼게요'"))
        if stop:
            await env.ok(await env.post(f"/topics/{topic}/interrupt", {}))
        b.open()
        await env.idle()
        _, old, _, new = await messages(env, topic)
        assert old["reply_part"] and old["state"] == "completed" and old["created_at"] == before
        assert new["created_at"] == after and new["state"] == ("cancelled" if stop else "failed")
        assert old["text"] == "```python\nprint(1)" and new["text"] == "바로 볼게요"


@async_test
async def test_delta_just_before_redirect_receipt(hermes_home, monkeypatch):
    import asyncio
    import time

    loop = asyncio.get_running_loop()
    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        steer = env.fake.steer

        def delayed(*args, **kwargs):
            steer(*args, **kwargs)
            loop.call_soon_threadsafe(gate.open)
            time.sleep(.06)

        monkeypatch.setattr(env.fake, "steer", delayed)
        env.fake.script("mira", Delta("먼저"), Wait(gate), Delta("새 답"), Complete("새 답"))
        await send(env, topic, "일", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='먼저'"))
        await correct(env, topic, "질문")
        await env.idle()
        assert rendered(await messages(env, topic)) == ["일", "먼저", "질문", "새 답"]


@pytest.mark.parametrize("already_waiting", [False, True])
@async_test
async def test_split_preserves_approval_and_one_notification(hermes_home, already_waiting):
    from fake_hermes import Approval

    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        approval = Approval(command="echo example", description="가짜 도구", pattern_key="test:echo")
        env.fake.script("mira", Delta("첫 설명"), *([approval] if already_waiting else [Wait(gate)]),
                        Delta("새 설명"), *([] if already_waiting else [approval]), Complete("새 설명"))
        await send(env, topic, "작업", ["mira"])
        store = env.runtime.store

        def pending():
            return store.scalar("SELECT id FROM pending WHERE state='pending'")

        await wait_for(lambda: store.scalar("SELECT 1 FROM messages WHERE text='첫 설명'"))
        if already_waiting:
            await wait_for(pending)
        await correct(env, topic, "다른 질문")
        gate.open()
        await wait_for(pending)
        original = store.scalar("SELECT delivery_id FROM pending WHERE id=?", (pending(),))
        assert env.runtime.head.mem.bound_message(original) is None
        await env.ok(await env.post(f"/pending/{pending()}/respond", {"choice": "allow_once"}))
        await env.idle()
        rows = await messages(env, topic)
        assert rendered(rows) == ["작업", "첫 설명", "다른 질문", "새 설명"]
        assert not rows[1]["cleared"] and rows[3]["cleared"] and not pending()
        assert rows[3]["delivery_id"] == original
        assert env.runtime.service.unread_topics()["items"][0]["seq"] == rows[3]["seq"]
        events = env.runtime.engine.bus.replay_after(0)
        # 같은 답의 완료 이벤트가 전달마다 오므로 알림 수신기까지 통과시킨다.
        push = env.runtime.push
        push._handled.clear()
        for event in events:
            if event.type in ("message.created", "message.completed"):
                push._on_event(event)
        assert list(push._handled) == ["completed:" + rows[3]["id"]]


@async_test
async def test_same_opening_is_not_proof_of_a_combined_report(hermes_home):
    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        result = "네. 결과는 세 건입니다."
        env.fake.script("mira", Delta("네."), ToolStart("a", "terminal"), Wait(gate), ToolEnd("a", "terminal"),
                        Delta("확인할게요."), ToolStart("b", "read_file"), ToolEnd("b", "read_file"),
                        Delta(result), Complete(result))
        await send(env, topic, "일", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE preludes IS NOT NULL"))
        await correct(env, topic, "몇 건이야?")
        gate.open()
        await env.idle()
        rows = await messages(env, topic)
        assert rendered(rows) == ["일", "네.", "몇 건이야?", "확인할게요.", result]
        assert [a["name"] for a in rows[1]["activities"]] == ["terminal"]
        assert [a["name"] for a in rows[-1]["activities"]] == ["read_file"]


@pytest.mark.parametrize("plain", [False, True])
@async_test
async def test_first_public_words_reposition_an_empty_reply(hermes_home, plain):
    from hejo_app.runner import HermesError
    from stage6_util import ok_message

    gate, end = Gate(), Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        fake, store = env.fake, env.runtime.store
        fake.steer_error = HermesError("거절")
        words = [Delta("첫 글")] if plain else [Interim("첫 글", False), ToolStart("b", "read_file")]
        fake.script("mira", ToolStart("a", "terminal"), Wait(gate), ToolEnd("a", "terminal"),
                    *words, Wait(end), Complete("마침"))
        await send(env, topic, "일", ["mira"])
        await wait_for(lambda: store.scalar("SELECT 1 FROM message_activities"))
        env.clock.advance(120)
        await ok_message(env, topic, text="질문", to=["mira"], mode="steer")
        await wait_for(lambda: not env.runtime.engine._steer_pending)
        env.clock.advance(180)
        at = store.now_ts()
        gate.open()
        await wait_for(lambda: store.scalar("SELECT 1 FROM messages WHERE text='첫 글' OR preludes IS NOT NULL"))
        rows = await messages(env, topic)
        live = {}
        for event in env.runtime.bus.replay_after(0):
            if event.type not in ("message.created", "message.completed"):
                continue
            m = event.data["message"]
            # 0.8.20은 같은 id의 created에서 순번만, completed에서 전체를 바꾼다.
            if event.type == "message.completed" or m["id"] not in live:
                live[m["id"]] = dict(m)
            else:
                live[m["id"]]["seq"] = m["seq"]
        end.open()
        await env.idle()
        assert rendered(rows) == ["일", "질문", "첫 글"]
        assert live[rows[-1]["id"]]["created_at"] == rows[-1]["created_at"] == at
        assert live[rows[-1]["id"]]["seq"] == rows[-1]["seq"]


@async_test
async def test_voice_turn_does_not_end_on_text_redirect(hermes_home):
    from stage6_util import ok_message
    from test_voice_turn import HEAD, room

    gate, end = Gate(), Gate()
    async with make_env(hermes_home) as env:
        topic = await room(env)
        env.fake.script(HEAD, Delta("첫 말."), Wait(gate), Delta("새 답."), Wait(end), Complete("새 답."))
        await ok_message(env, topic, text="통화", to=[HEAD], voice={"route": "fast", "context": ""})
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='첫 말.'"))
        await ok_message(env, topic, text="질문", to=[HEAD], mode="steer")
        await wait_for(lambda: env.fake.calls_of("steer") and not env.runtime.engine._steer_pending)
        gate.open()
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='새 답.'"))
        live = await messages(env, topic)
        early = [e for e in env.runtime.bus.replay_after(0) if e.type == "message.completed"]
        end.open()
        await env.idle()
        assert not early
        assert rendered(live) == rendered(await messages(env, topic)) == ["통화", "첫 말.", "질문", "새 답."]


@pytest.mark.parametrize("before", [False, True])
@async_test
async def test_short_answer_after_restart_and_redirect(hermes_home, before):
    resumed, gate, end = Gate(), Gate(), Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        fake = env.fake
        fake.script("mira", Delta("첫 말"), Wait(resumed), Think(), Wait(gate), Delta("먼저 확인할게요."), ToolStart("a", "terminal"),
                    Wait(end), ToolEnd("a", "terminal"), Delta("마침"), Complete("마침"))
        await send(env, topic, "일", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='첫 말'"))
        if before:
            await correct(env, topic, "질문")
    async with make_env(hermes_home, fake=fake) as env:
        resumed.open()
        await wait_for(lambda: bool(env.runtime.engine._streams))
        if not before:
            await correct(env, topic, "질문")
        gate.open()
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM message_activities WHERE name='terminal'"))
        live = rendered(await messages(env, topic))
        end.open()
        await env.idle()
        assert live == ["일", "첫 말", "질문", "먼저 확인할게요."]
        assert rendered(await messages(env, topic)) == live + ["마침"]


@pytest.mark.parametrize("stop", [True, False])
@async_test
async def test_error_before_first_redirect_word_follows_question(hermes_home, stop):
    gate = Gate()
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta("먼저 볼게요."), ToolStart("a", "terminal"), Wait(gate),
                        ToolEnd("a", "terminal"), Complete(status="error", error="오류"))
        await send(env, topic, "일", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE preludes IS NOT NULL"))
        await correct(env, topic, "질문")
        if stop:
            await env.ok(await env.post(f"/topics/{topic}/interrupt", {}))
        gate.open()
        await env.idle()
        rows = await messages(env, topic)
        assert [m["text"] for m in rows] == ["일", "먼저 볼게요.", "질문", ""]
        assert rows[1]["state"] == "completed" and rows[1]["error"] is None
        assert rows[3]["state"] == ("cancelled" if stop else "failed")
