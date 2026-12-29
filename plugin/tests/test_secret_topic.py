"""시크릿 대화를 시작하고, 받지 않을 것을 거절하고, 지우는 서버 쪽(계약 6절 **시크릿 대화**). 공개 라우터와 가짜 Hermes로 확인한다."""

from __future__ import annotations

from typing import Any

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, ToolEnd, ToolStart, Wait
from finance_agent_util import assign
from harness import Env, async_test, make_env, messages, new_topic, wait_for
from hejo_app import secret
from hejo_app.attachments import attachments_dir
from hejo_app.runner import HermesError, HermesUnavailable, ModelOption
from hejo_app.topic_title import pending_key
from stage6_util import delivery_state, dump_database_text, ok_message, post_message, stored_events, upload, wait_running

MARK = "시크릿표식-4821"  # 시크릿 대화에만 있는 말
FILE = {"name": "a.png", "mime": "image/png", "data_base64": "iVBORw0KGgo="}
JOB = "a1b2c3d4e5f6"


async def begin(env: Env, project: str, text: str = "안녕", **body: Any) -> dict[str, Any]:
    """시크릿 대화를 시작하고 첫 답이 끝난 뒤 시작 응답을 돌려준다."""
    started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": text, "secret": True, **body}), 201)
    await env.idle()
    return started


async def head_room(env: Env) -> str:
    """mira를 헤드로 지정하고 관제실의 프로젝트 id를 돌려준다."""
    env.fake.toolset_configured["hejo_head"] = True
    revision = (await env.ok(await env.get("/head")))["revision"]
    return (await env.ok(await env.put("/head", {"profile": "mira", "revision": revision})))["project_id"]


def stored(env: Env) -> dict[str, Any]:
    """거절한 요청이 바꾸면 안 되는 것 전부: 표마다 행 수, 첨부 파일, 다음 편명."""
    store, folder = env.runtime.store, attachments_dir(env.runtime.store)
    counts: dict[str, Any] = {table: store.scalar(f"SELECT COUNT(*) FROM {table}") for table in (
        "topics", "messages", "deliveries", "topic_sessions", "attachments", "client_messages", "meta", "events", "answer_ratings",
        "agent_settings")}
    counts["files"] = sorted(p.name for p in folder.iterdir()) if folder.is_dir() else []
    counts["flights"] = [r["next_flight_no"] for r in store.all("SELECT next_flight_no FROM projects ORDER BY id")]
    return counts


def refused(response: Any, status: int, code: str, field: str | None = None) -> str:
    assert response.status_code == status, response.text
    error = response.json()["error"]
    assert (error["code"], (error.get("details") or {}).get("field")) == (code, field), error
    return error["message"]


# -- 켜기(AC-1.1~1.4) -------------------------------------------------------------------------------------------------
@async_test
async def test_secret_shows_in_the_start_response_every_list_and_the_event(hermes_home):
    async with make_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        started = await begin(env, project)
        topic = started["topic"]["id"]
        assert started["topic"]["secret"] is True

        for path in (f"/projects/{project}/topics", "/recent-topics"):
            items = {t["id"]: t for t in (await env.ok(await env.get(path)))["items"]}
            assert items[topic]["secret"] is True and "secret" not in items[plain], path
        assert (await env.ok(await env.get(f"/topics/{topic}")))["secret"] is True
        updated = {e["data"]["topic"]["id"]: e["data"]["topic"] for e in stored_events(env, "topic.updated")}
        assert updated[topic]["secret"] is True and "secret" not in updated[plain]


@pytest.mark.parametrize("body", [{}, {"secret": False}])
@async_test
async def test_a_topic_started_without_secret_has_no_key_and_keeps_its_own_title(hermes_home, body):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        topic = (await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "메일 확인해 줘", **body}), 201))["topic"]
        assert "secret" not in topic and topic["title"] == "메일 확인해 줘"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM meta WHERE key = ?", (pending_key(topic["id"]),)) == 1
        await env.idle()


@async_test
async def test_the_title_never_comes_from_the_text_or_from_the_agent(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        env.fake.script("mira", Delta(f"[[주제: {MARK}]]\n답"), Complete())
        topic = (await begin(env, project, MARK))["topic"]
        assert topic["title"] == secret.TITLE
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM meta WHERE key = ?", (pending_key(topic["id"]),)) == 0
        assert (await env.ok(await env.get(f"/topics/{topic['id']}")))["title"] == secret.TITLE


@async_test
async def test_secret_cannot_be_changed_after_the_topic_is_made(hermes_home):
    async with make_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        refused(await env.post(f"/projects/{project}/topics", {"title": "새 주제", "secret": True}), 400, "invalid_request", "secret")
        for target, value in ((plain, True), (topic, False)):
            refused(await env.request("PATCH", f"/topics/{target}", body={"title": "이름", "secret": value}), 400, "invalid_request", "secret")
            refused(await post_message(env, target, text="글", to=["mira"], secret=value), 400, "invalid_request", "secret")
        renamed = await env.ok(await env.request("PATCH", f"/topics/{topic}", body={"title": "내가 지은 이름"}))
        archived = await env.ok(await env.post(f"/topics/{topic}/archive"))
        restored = await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        assert renamed["title"] == "내가 지은 이름"
        assert renamed["secret"] is archived["secret"] is restored["secret"] is True
        assert "secret" not in await env.ok(await env.get(f"/topics/{plain}"))


@pytest.mark.parametrize("body,field", [
    ({"secret": None}, "secret"),
    ({"secret": 1}, "secret"),
    ({"secret": "true"}, "secret"),
    ({"secret": True, "attachments": [FILE]}, "attachments"),
    ({"secret": True, "artifact_context": {"mode": "create"}}, "artifact_context"),
])
@async_test
async def test_a_refused_start_saves_nothing(hermes_home, body, field):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        before = stored(env)
        request = {"text": "글", "client_message_id": "same", **body}
        refused(await env.post(f"/projects/{project}/topics/start", request), 400, "invalid_request", field)
        assert stored(env) == before
        await begin(env, project, client_message_id="same", attachments=[])  # 거절은 기록을 남기지 않는다. 빈 첨부는 없는 것과 같다


@async_test
async def test_the_finance_space_refuses_secret_and_saves_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        space = await assign(env, "mira")
        before = stored(env)
        refused(await env.post(f"/projects/{space}/topics/start", {"text": "글", "secret": True}), 400, "invalid_request", "secret")
        assert stored(env) == before
        plain = await env.ok(await env.post(f"/projects/{space}/topics/start", {"text": "글"}), 201)
        assert "secret" not in plain["topic"]


@async_test
async def test_sending_the_same_start_again_returns_the_first_answer(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        first = await begin(env, project, client_message_id="once")
        before = stored(env)
        body = {"text": "안녕", "client_message_id": "once"}
        for again in ({**body, "secret": True}, body):  # 값이 달라도 처음 응답 그대로다(계약 6절의 멱등)
            assert await env.ok(await env.post(f"/projects/{project}/topics/start", again), 201) == first
        assert stored(env) == before


# -- 대화 중에 받지 않는 것(AC-1.5, 7.5, 3.3) ----------------------------------------------------------------------------
@async_test
async def test_files_and_artifacts_are_refused_in_a_secret_topic(hermes_home):
    async with make_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        other = await upload(env, plain)
        before = stored(env)
        message = refused(await env.post(f"/topics/{topic}/attachments", FILE), 400, "invalid_request", "attachments")
        assert message == "시크릿 대화에는 파일과 사진을 붙일 수 없습니다."
        refused(await post_message(env, topic, text="글", attachments=[other["id"]]), 400, "invalid_request", "attachments")
        context = {"mode": "revise", "artifact_id": "art_none", "version": 1}
        refused(await post_message(env, topic, text="글", artifact_context=context), 400, "invalid_request", "artifact_context")
        assert stored(env) == before
        await ok_message(env, topic, text="글", attachments=[])
        await env.idle()


@async_test
async def test_a_voice_message_is_refused_only_in_a_secret_topic(hermes_home):
    async with make_env(hermes_home) as env:
        room = await head_room(env)
        topic = (await begin(env, room))["topic"]["id"]
        before = stored(env)
        voice = {"route": "fast", "context": MARK}
        refused(await post_message(env, topic, text="글", voice=voice), 400, "invalid_request", "voice")
        assert stored(env) == before
        plain = (await env.ok(await env.post(f"/projects/{room}/topics", {"title": "음성대화"}), 201))["id"]
        await ok_message(env, plain, text="글", voice=voice)
        await env.idle()


@async_test
async def test_a_steer_waits_for_its_own_turn(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project, _ = await new_topic(env, lead="mira")
        gate = Gate()
        fake.script("mira", Delta("앞 "), Wait(gate), Delta("뒤"), Complete())
        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "첫 글", "secret": True}), 201)
        topic, first = started["topic"]["id"], started["deliveries"][0]["id"]
        await wait_running(env, first)
        # 일반 주제라면 끼워 넣을 수 있는 때다: 실행 중인 차례에 답이 이미 있다
        await wait_for(lambda: env.runtime.store.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", (first,)) is not None)
        fake.script("mira", Delta("둘째 답"), Complete())
        sent = await ok_message(env, topic, text="방향 바꿔", mode="steer")
        (second,) = sent["deliveries"]
        assert second["state"] == "queued" and second["reply_message_id"] is None and "moved" not in sent
        gate.open()
        await env.idle()
        assert fake.calls_of("steer") == [] and delivery_state(env, second["id"]) == "done"
        assert [m["text"] for m in await messages(env, topic) if m["author_kind"] == "agent"] == ["앞 뒤", "둘째 답"]


@async_test
async def test_an_answer_in_a_secret_topic_cannot_be_rated(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        (answer,) = [m for m in await messages(env, topic) if m["author_kind"] == "agent"]
        before = stored(env)
        for rating in ("good", None):
            refused(await env.put(f"/messages/{answer['id']}/rating", {"rating": rating}), 400, "invalid_value", "message_id")
        assert stored(env) == before
        assert (await env.ok(await env.get("/ratings/summary")))["overall"]["count"] == 0


@async_test
async def test_a_secret_topic_cannot_receive_schedule_results(hermes_home):
    async with make_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        await env.ok(await env.put(f"/schedules/mira/{JOB}", {"name": "아침", "topic_id": plain}))
        refused(await env.put(f"/schedules/mira/{JOB}", {"name": "바뀐 이름", "topic_id": topic}), 409, "conflict")
        (link,) = (await env.ok(await env.get("/schedules")))["schedules"]
        assert (link["name"], link["topic_id"]) == ("아침", plain)


# -- 모델(AC-6.3) -----------------------------------------------------------------------------------------------------
@async_test
async def test_an_external_model_can_be_chosen_only_in_a_plain_topic(hermes_home):
    fake = FakeHermes.with_team()
    fake.models["mira"] = [
        ModelOption("inside", "model-a", "A", None, "안", True),
        ModelOption("outside", "model-b", "B", None, "밖", external=True),
    ]
    async with make_env(hermes_home, fake=fake) as env:
        project, plain = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        path = "/topics/{}/agents/mira/settings"
        inside, outside = {"provider": "inside", "id": "model-a"}, {"provider": "outside", "id": "model-b"}

        assert (await env.ok(await env.put(path.format(topic), {"model": inside})))["model"]["value"] == inside
        refused(await env.put(path.format(topic), {"model": outside, "reasoning": "High"}), 400, "invalid_value", "model")
        kept = await env.ok(await env.get(path.format(topic)))
        assert kept["model"]["value"] == inside and kept["reasoning"]["value"] is None
        assert (await env.ok(await env.put(path.format(topic), {"model": None})))["model"]["value"] is None
        assert (await env.ok(await env.put(path.format(plain), {"model": outside})))["model"]["value"] == outside

        listed = (await env.ok(await env.get("/models", agent="mira")))["models"]
        assert [m["id"] for m in listed] == ["model-a", "model-b"]
        assert all(set(m) == {"provider", "provider_name", "id", "label", "context_window", "subscription_route"} for m in listed)


# -- 사용자가 누르는 압축(AC-6.1) -----------------------------------------------------------------------------------------
@async_test
async def test_compress_checks_the_agent_right_before_hermes_compresses(hermes_home):
    fake = FakeHermes.with_team()
    fake.compress_result = {"used": 100, "limit": 200000}
    async with make_env(hermes_home, fake=fake) as env:
        project, plain = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        await ok_message(env, plain, text="글")
        await env.idle()

        fake.calls.clear()
        assert (await env.ok(await env.post(f"/topics/{topic}/agents/mira/compress")))["compressed"] is True
        names = [name for name, _ in fake.calls]
        assert names[names.index("compress") - 1] == "secret_toolsets"

        fake.calls.clear()
        await env.ok(await env.post(f"/topics/{plain}/agents/mira/compress"))
        assert fake.calls_of("compress") and fake.calls_of("secret_toolsets") == []


@async_test
async def test_compress_stops_with_the_reason_when_the_setting_changed_after_the_session_opened(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project, _ = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        path = f"/topics/{topic}/agents/mira/compress"
        fake.profile_config["mira"] = config = {"compression": {"in_place": False}}
        assert refused(await env.post(path), 502, "hermes_error") == secret.refusal(config)
        fake.unavailable = True
        refused(await env.post(path), 503, "hermes_unavailable")
        assert fake.calls_of("compress") == []


# -- 다시 시도와 지우기(AC-5.5) ------------------------------------------------------------------------------------------
@async_test
async def test_a_failed_answer_can_be_tried_again_in_the_same_secret_topic(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project, _ = await new_topic(env, lead="mira")
        fake.script("mira", Raise(HermesError("실패")))
        started = await begin(env, project)
        old = started["deliveries"][0]["id"]
        assert delivery_state(env, old) == "failed"
        retried = await env.ok(await env.post(f"/deliveries/{old}/retry"), 201)
        await env.idle()
        assert delivery_state(env, retried["deliveries"][0]["id"]) == "done"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics WHERE secret = 1") == 1


@async_test
async def test_deleting_the_project_leaves_no_text_of_its_secret_topics(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project, plain = await new_topic(env, lead="mira")
        _, elsewhere = await new_topic(env, lead="mira", name="다른 프로젝트")
        await ok_message(env, plain, text="일반 글")
        await ok_message(env, elsewhere, text="다른 글")
        await env.idle()
        topics = []
        for number in range(2):
            fake.script("mira", ToolStart("t1", "web_search", MARK), ToolEnd("t1", "web_search"), Delta(f"{MARK} 답"), Complete())
            topics.append((await begin(env, project, f"{MARK} 질문", client_message_id=f"start-{number}"))["topic"]["id"])
        await env.ok(await env.request("PATCH", f"/topics/{topics[0]}", body={"title": f"{MARK} 이름"}))
        events = stored_events(env)
        assert {t for t in topics if any(t in str(e["data"]) and MARK in str(e["data"]) for e in events)} == set(topics)
        kept = [e for e in events if not any(t in str(e["data"]) for t in topics)]

        await env.ok(await env.delete(f"/projects/{project}"))
        assert stored_events(env) == kept  # 일반 주제의 기록은 지금처럼 남는다
        assert any(elsewhere in str(e["data"]) for e in kept) and any(plain in str(e["data"]) for e in kept)
        assert MARK not in dump_database_text(env)


@async_test
async def test_deleting_one_secret_topic_leaves_no_text_and_the_start_cannot_be_replayed(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        topic = (await begin(env, project, MARK, client_message_id="once"))["topic"]["id"]
        await env.ok(await env.delete(f"/topics/{topic}"))
        assert MARK not in dump_database_text(env)
        again = await env.post(f"/projects/{project}/topics/start", {"text": MARK, "secret": True, "client_message_id": "once"})
        refused(again, 409, "topic_deleted")
        assert MARK not in dump_database_text(env)
