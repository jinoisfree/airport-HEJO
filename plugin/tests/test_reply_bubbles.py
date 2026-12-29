"""앞말은 표시 전용이다. 실제처럼 완료 때 마지막 보고만 오는 전달을 메시지 페이지와 이벤트 양쪽에서 확인한다."""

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
