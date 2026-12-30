"""시크릿 대화의 글이 Hermes로 가는 길(계약 6절 **시크릿 대화**의 세션·맥락, secret-topic AC-2.2·3.1·3.3·6.1·6.2).

일반 주제를 나란히 두어 일반 주제의 맥락과 여는 방식이 그대로인지도 함께 본다.
"""

from __future__ import annotations

import logging
import threading
from contextlib import asynccontextmanager
from typing import Any

import pytest

from fake_gateway import Complete as WireComplete
from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, ToolEnd, ToolStart, Wait
from harness import Env, async_test, make_env, messages, new_topic, wait_for
from hejo_app import document_guide, format_guide, secret, topic_title
from hejo_app.adapter import GatewayRunner
from hejo_app.artifacts import guide as artifact_guide
from hejo_app.constants import HEAD_GUIDE_MARKER, HEAD_INDEX_MARKER, HEAD_RECALL_MARKER
from hejo_app.head.types import KIND_DECISION, KIND_TOPIC_SUMMARY, MemorySource
from hejo_app.runner import HermesError, HermesUnavailable, HermesUnsupported
from stage6_util import agent_replies, delivery_state, ok_message, wait_running
from test_follow_up_artifacts import DOC
from test_secret_topic import MARK, begin, head_room

LOGGED = 80  # Hermes가 로그에 적는 턴 글의 앞 글자 수
OUTSIDE_MEMORY = {"memory": {"provider": "example"}}  # 시크릿 대화를 할 수 없는 설정


@asynccontextmanager
async def secret_env(home, fake: FakeHermes | None = None):
    async with make_env(home, fake=fake) as env:
        env.runtime.engine.secret_toolsets = env.fake.secret_toolsets
        yield env


async def say(env: Env, topic: str, text: str = "글", to: str = "mira") -> str:
    """글을 보내고 답이 끝난 뒤 전달 id를 돌려준다."""
    sent = await ok_message(env, topic, text=text, to=[to])
    await env.idle()
    return sent["deliveries"][0]["id"]


def turns(env: Env, topic: str) -> list[dict[str, Any]]:
    """그 주제의 세션에서 돈 턴."""
    sessions = {r["hermes_session_id"] for r in env.runtime.store.all("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (topic,))}
    return [c for c in env.fake.calls_of("run_turn") if c["session"] in sessions]


def session_of(env: Env, topic: str) -> str | None:
    return env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (topic,))


def ledger(env: Env) -> list[tuple[str, str]]:
    return [tuple(r) for r in env.runtime.store.all("SELECT profile, hermes_session_id FROM secret_sessions")]


def failure(env: Env, delivery: str) -> tuple[str, str, str]:
    """답 자리에 보이는 실패: 상태, 코드, 이유."""
    return tuple(env.runtime.store.one(
        "SELECT m.state, m.error_code, m.error_message FROM messages m JOIN deliveries d ON d.reply_message_id = m.id WHERE d.id = ?", (delivery,)))


# -- 세션 열기와 매번 확인(AC-3.1, 6.1) ------------------------------------------------------------------------------------
@async_test
async def test_every_message_is_checked_and_only_the_first_opens_a_limited_session(hermes_home):
    fake = FakeHermes.with_team()
    fake.toolset_configured.update(web=True, clarify=True)
    fake.profile_toolsets["mira"] = {"web", "clarify", "memory", "terminal", "file"}
    async with secret_env(hermes_home, fake) as env:
        project, plain = await new_topic(env, lead="mira")
        fake.calls.clear()
        topic = (await begin(env, project))["topic"]["id"]
        await say(env, topic)
        names = [n for n, _ in fake.calls if n in ("secret_toolsets", "open_session", "run_turn")]
        assert names == ["secret_toolsets", "open_session", "run_turn", "secret_toolsets", "run_turn"]
        (opened,) = fake.calls_of("open_session")
        assert set(opened["toolsets"]) == {"search", "clarify"}

        fake.calls.clear()
        await say(env, plain)
        (opened,) = fake.calls_of("open_session")
        assert "toolsets" not in opened and fake.calls_of("secret_toolsets") == []
        assert ledger(env) == [("mira", session_of(env, topic))]


@async_test
async def test_an_agent_without_usable_tools_can_still_ask_back(hermes_home):
    async with secret_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        env.fake.profile_toolsets["mira"] = {"memory", "terminal"}
        await begin(env, project)
        assert [c["toolsets"] for c in env.fake.calls_of("open_session")] == [["clarify"]]


@async_test
async def test_a_session_opened_while_its_topic_is_deleted_stays_in_the_ledger(hermes_home):
    fake = FakeHermes.with_team()
    opening, release, original = threading.Event(), threading.Event(), fake.open_session

    def slow_open(*args: Any, **kwargs: Any) -> Any:
        opening.set()
        release.wait(5)
        return original(*args, **kwargs)

    fake.open_session = slow_open
    async with secret_env(hermes_home, fake) as env:
        project, _ = await new_topic(env, lead="mira")
        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "글", "secret": True}), 201)
        topic = started["topic"]["id"]
        await wait_for(opening.is_set)
        await env.ok(await env.post(f"/topics/{topic}/interrupt", {}))
        await env.ok(await env.delete(f"/topics/{topic}"))
        release.set()
        await env.idle()
        assert ledger(env) == [("mira", fake.calls_of("open_session")[0]["stored"])]
        assert fake.calls_of("run_turn") == []


# -- 지킬 수 없으면 보내지 않는다(AC-6.1, 6.2) ----------------------------------------------------------------------------
@async_test
async def test_a_refused_agent_gets_nothing_and_the_reason_is_shown_as_the_answer(hermes_home):
    async with secret_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        env.fake.profile_config["mira"] = OUTSIDE_MEMORY
        started = await begin(env, project, MARK)
        assert failure(env, started["deliveries"][0]["id"]) == ("failed", "hermes_error", secret.refusal(OUTSIDE_MEMORY))
        (reply,) = await agent_replies(env, started["topic"]["id"])
        assert reply["error"]["message"] == secret.refusal(OUTSIDE_MEMORY)
        assert env.fake.calls_of("open_session") == env.fake.calls_of("run_turn") == [] and ledger(env) == []
        assert delivery_state(env, await say(env, plain)) == "done"  # 일반 주제는 그 설정과 상관없다


@async_test
async def test_a_setting_changed_after_the_session_opened_stops_the_next_message(hermes_home):
    async with secret_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        env.fake.profile_config["mira"] = config = {"compression": {"in_place": False}}
        refused = await say(env, topic, MARK)
        assert failure(env, refused) == ("failed", "hermes_error", secret.refusal(config))
        assert len(turns(env, topic)) == 1

        env.fake.profile_config["mira"] = {}
        retried = await env.ok(await env.post(f"/deliveries/{refused}/retry"), 201)
        await env.idle()
        assert delivery_state(env, retried["deliveries"][0]["id"]) == "done"
        assert [c["text"] for c in turns(env, topic)] == ["안녕", MARK] and len(env.fake.calls_of("open_session")) == 1


@pytest.mark.parametrize("check,shown", [
    (None, ("failed", "hermes_error", secret.refusal(None))),
    (HermesUnavailable("Hermes에 연결할 수 없습니다."), ("failed", "hermes_unavailable", "Hermes에 연결할 수 없습니다.")),
    (KeyError("x"), ("failed", "hermes_error", "내부 오류: KeyError")),
], ids=["not_connected", "hermes_off", "broken"])
@async_test
async def test_nothing_is_sent_when_the_check_cannot_be_made(hermes_home, check, shown):
    async with secret_env(hermes_home) as env:
        def broken(profile: str) -> list[str]:
            raise check

        env.runtime.engine.secret_toolsets = check and broken
        project, _ = await new_topic(env, lead="mira")
        started = await begin(env, project)
        assert failure(env, started["deliveries"][0]["id"]) == shown
        assert env.fake.calls_of("open_session") == env.fake.calls_of("run_turn") == []


@async_test
async def test_a_limited_session_that_cannot_open_is_not_replaced_by_a_plain_one(hermes_home):
    async with secret_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        tried: list[Any] = []

        def refuse(profile: str, **kwargs: Any) -> Any:
            tried.append(kwargs.get("toolsets"))
            raise HermesUnsupported("이 Hermes는 시크릿 대화를 지원하지 않습니다.")

        env.fake.open_session = refuse
        started = await begin(env, project)
        assert failure(env, started["deliveries"][0]["id"]) == ("failed", "hermes_error", "이 Hermes는 시크릿 대화를 지원하지 않습니다.")
        assert tried == [["clarify"]] and env.fake.calls_of("run_turn") == []
        assert session_of(env, started["topic"]["id"]) is None and ledger(env) == []


@pytest.mark.parametrize("received", [True, False], ids=["received", "never_received"])
@async_test
async def test_after_a_restart_only_what_is_still_to_be_sent_is_checked_again(hermes_home, received):
    """꺼지기 전에 확인하고 보낸 글은 그 답을 끝까지 듣는다. Hermes가 받은 적 없는 글과 줄 선 글은 새로 확인한다."""
    fake = FakeHermes.with_team()
    async with secret_env(hermes_home, fake) as env:
        project, _ = await new_topic(env, lead="mira")
        gate = Gate()
        fake.script("mira", Delta("앞 "), Wait(gate), Delta("뒤"), Complete())
        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "하나", "secret": True}), 201)
        topic, first = started["topic"]["id"], started["deliveries"][0]["id"]
        await wait_running(env, first)
        second = (await ok_message(env, topic, text="둘"))["deliveries"][0]["id"]
    if not received:
        fake._turns.clear()
    fake.profile_config["mira"] = OUTSIDE_MEMORY
    async with secret_env(hermes_home, fake) as env:
        gate.open()
        await env.idle()
        refused = ("failed", "hermes_error", secret.refusal(OUTSIDE_MEMORY))
        assert failure(env, second) == refused
        assert failure(env, first) == (("completed", None, None) if received else refused)
        assert [c["text"] for c in fake.calls_of("run_turn")] == ["하나"]


# -- 맥락(AC-2.2, 3.3) --------------------------------------------------------------------------------------------------
@async_test
async def test_context_is_the_secret_guide_then_earlier_messages_then_the_format_guide(hermes_home):
    async with secret_env(hermes_home) as env:
        project, plain = await new_topic(env, members=("mira", "atlas"), lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        await say(env, topic, "아틀라스에게", "atlas")
        await say(env, topic, "다시 미라에게")
        guide, form = secret.guide(head=False), format_guide.with_guide(None, "mira")
        earlier = "사용자: 안녕\nmira: mira의 답: 안녕"
        later = "사용자: 아틀라스에게\natlas: atlas의 답: 아틀라스에게"
        assert [(c["context_block"], c["text"]) for c in turns(env, topic)] == [
            (f"{guide}\n\n{form}", "안녕"),
            (f"{guide}\n\n{earlier}\n\n{form}", "아틀라스에게"),
            (f"{guide}\n\n{later}", "다시 미라에게"),
        ]

        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "일반 글"}), 201)
        await env.idle()
        block = turns(env, started["topic"]["id"])[0]["context_block"]
        order = [block.index(text) for text in (form, artifact_guide.GUIDE_TEXT, document_guide.GUIDE_TEXT, topic_title.GUIDE_TEXT_CODED)]
        assert order == sorted(order) and order[0] == 0 and "시크릿" not in block
        await say(env, plain)
        assert turns(env, plain)[0]["context_block"].startswith(form)


@async_test
async def test_the_head_gets_the_index_and_related_memory_but_not_the_role_guide(hermes_home):
    async with secret_env(hermes_home) as env:
        room = await head_room(env)
        plain = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "일반 주제"}), 201))["id"]
        await say(env, plain, "견적 이야기")
        mem = env.runtime.head.mem
        source = (MemorySource(plain, 1, 2, ("mira",)),)
        mem.add(kind=KIND_TOPIC_SUMMARY, line="견적 요약", topic_id=plain, project_id=room, sources=source)
        mem.add(kind=KIND_DECISION, line="견적은 금요일에 보낸다", topic_id=plain, project_id=room, sources=source)

        topic = (await begin(env, room, "견적은 언제 보내지?"))["topic"]["id"]
        await say(env, topic, "견적 다시 알려 줘")
        first, second = (c["context_block"] for c in turns(env, topic))
        guide = secret.guide(head=True)
        order = [first.index(text) for text in (guide, HEAD_INDEX_MARKER, HEAD_RECALL_MARKER, format_guide.GUIDE_TEXT)]
        assert order == sorted(order) and order[0] == 0
        assert "일반 주제 — 견적 요약" in first and "견적은 금요일에 보낸다" in first
        assert second == guide  # 붙인 목차와 기억을 적어 두어 되풀이하지 않는다
        assert HEAD_GUIDE_MARKER not in first and document_guide.GUIDE_TEXT not in first and "browser_vault" not in first

        await say(env, plain, "견적은 언제 보내지?")
        block = turns(env, plain)[-1]["context_block"]
        assert HEAD_INDEX_MARKER in block and "browser_vault" in block and guide not in block
        assert HEAD_GUIDE_MARKER in turns(env, plain)[0]["context_block"]


@async_test
async def test_a_status_notice_is_not_added_to_the_head_context(hermes_home):
    async with secret_env(hermes_home) as env:
        room = await head_room(env)
        plain = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "일반 주제"}), 201))["id"]
        env.runtime.head.external.export_notice = lambda flags, query: "내보내기 상태 안내"
        topic = (await begin(env, room, "클로드 메일 왔어?"))["topic"]["id"]
        await say(env, plain, "클로드 메일 왔어?")
        assert "내보내기 상태 안내" in turns(env, plain)[0]["context_block"]
        assert "내보내기 상태 안내" not in turns(env, topic)[0]["context_block"]


@async_test
async def test_the_text_hermes_receives_starts_with_the_guide_every_turn(hermes_home, fake_gateway, gateway_pool):
    """Hermes는 받은 글의 앞 80자를 로그에 적는다. 실제 어댑터가 접수하는 글에서 그 자리는 늘 안내다."""
    runner, fake = GatewayRunner(gateway_pool), FakeHermes.with_team()
    fake.open_session = lambda profile, *, toolsets=None, **kwargs: runner.open_session(profile, **kwargs)
    fake.run_turn = runner.run_turn
    async with secret_env(hermes_home, fake) as env:
        project, _ = await new_topic(env, lead="mira")
        for _ in range(2):
            fake_gateway.script("mira", WireComplete(text="답"))
        topic = (await begin(env, project, f"{MARK} 하나"))["topic"]["id"]
        await say(env, topic, f"{MARK} 둘")
        texts = [call["text"] for call in fake_gateway.calls_of("prompt.submit")]
        assert [t.endswith(f"\n\n{MARK} {n}") for t, n in zip(texts, ("하나", "둘"), strict=True)] == [True, True]
        assert {t[:LOGGED] for t in texts} == {secret.guide(head=False)[:LOGGED]} and len(secret.guide(head=False)) > LOGGED


@async_test
async def test_a_spoken_command_is_only_a_message_in_a_secret_topic(hermes_home):
    async with secret_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        await say(env, plain, "내 도구 보여줘")
        assert turns(env, plain) == []  # 일반 주제에서는 HEJO가 바로 답한다
        topic = (await begin(env, project, "내 도구 보여줘"))["topic"]["id"]
        assert [c["text"] for c in turns(env, topic)] == ["내 도구 보여줘"]


# -- 다른 곳에 남기지 않는다(AC-3.3) ---------------------------------------------------------------------------------------
@async_test
async def test_answers_and_follow_ups_leave_no_artifact_and_no_summary_job(hermes_home):
    async with secret_env(hermes_home) as env:
        room = await head_room(env)
        store = env.runtime.store
        plain = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "일반 주제"}), 201))["id"]

        def left() -> tuple[list[str], list[str]]:
            return ([r["topic_id"] for r in store.all("SELECT topic_id FROM artifact_versions v JOIN artifacts a ON a.id = v.artifact_id")],
                    [r["target"] for r in store.all("SELECT target FROM head_jobs")])

        for topic in ((await begin(env, room))["topic"]["id"], plain):
            env.fake.script("mira", Delta(DOC), Complete())
            await say(env, topic, "정리해 줘")
            env.fake.auto_turn(session_of(env, topic), Delta(DOC.replace("첫날", "둘째 날")), Complete())
            await env.idle()
            assert (await agent_replies(env, topic))[-1]["text"].count("둘째 날") == 1
            if topic != plain:
                assert left() == ([], [])
        artifacts, jobs = left()
        assert artifacts == [plain, plain] and set(jobs) == {plain}


@async_test
async def test_a_search_photo_is_attached_only_in_a_plain_topic(hermes_home):
    fake = FakeHermes.with_team()
    original, taken = fake.run_turn, []

    async def run_turn(request):  # 브라우저로 검색을 끝낸 턴처럼 보이게 한다
        async for ev in original(request):
            yield {**ev, "search_url_sha256": "0" * 64} if ev["type"] == "completed" else ev

    async def photo(d, *args):
        taken.append(d["topic_id"])
        return b"\xff\xd8\xffpixels\xff\xd9", lambda: True

    fake.run_turn = run_turn
    async with secret_env(hermes_home, fake) as env:
        env.runtime.engine._search_photo = photo
        room = await head_room(env)
        plain = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "일반 주제"}), 201))["id"]
        topic = (await begin(env, room))["topic"]["id"]
        await say(env, plain)
        assert taken == [plain]
        assert ["attachments" in (await messages(env, t))[-1] for t in (topic, plain)] == [False, True]
        assert [r["topic_id"] for r in env.runtime.store.all("SELECT topic_id FROM attachments")] == [plain]


@async_test
async def test_neither_the_message_nor_the_answer_is_logged(hermes_home, caplog):
    caplog.set_level(logging.DEBUG)
    async with secret_env(hermes_home) as env:
        room = await head_room(env)
        env.fake.script("mira", ToolStart("t1", "web_search", MARK), ToolEnd("t1", "web_search", error=MARK), Delta(f"{MARK} 답"), Complete())
        topic = (await begin(env, room, f"{MARK} 질문"))["topic"]["id"]
        env.fake.script("mira", Delta(MARK), Raise(HermesError(MARK)))
        await say(env, topic, f"{MARK} 다시")
        env.fake.auto_turn(session_of(env, topic), Delta(f"{MARK} 이어서"), Complete())
        await env.idle()
        env.fake.profile_config["mira"] = OUTSIDE_MEMORY
        await say(env, topic, f"{MARK} 또")
        assert [m["state"] for m in await agent_replies(env, topic)] == ["completed", "failed", "completed", "failed"]
    assert MARK not in caplog.text
