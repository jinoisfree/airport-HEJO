"""공개 라우터와 임시 SQLite로 답 평가와 관제 기록부의 요청·응답을 확인한다."""

from threading import get_ident

from harness import async_test, make_env, new_topic
from hejo_app.runner import HermesError, HermesUnavailable, Skill
from seed import Seeder


def _error(response, status, code):
    assert response.status_code == status, response.text
    assert response.json()["error"]["code"] == code


@async_test
async def test_rating_changes_cancel_and_summary(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        seed = Seeder(env.runtime)
        seed.user_message("msg_q", topic, 1, "질문", ["mira", "atlas"])
        seed.agent_message("msg_a", topic, 2, "mira", None, "첫 답")
        seed.agent_message("msg_b", topic, 3, "atlas", None, "둘째 답")
        await env.ok(await env.put("/messages/msg_b/rating", {"rating": "bad"}))
        for rating in ("good", "good", "neutral", "bad", None):
            body = {"rating": rating}
            assert await env.ok(await env.put("/messages/msg_a/rating", body)) == body
            page = await env.ok(await env.get(f"/topics/{topic}/messages"))
            assert {m["id"]: m.get("rating") for m in page["items"]} == {
                "msg_q": None, "msg_a": rating, "msg_b": "bad",
            }
        assert await env.ok(await env.get("/ratings/summary")) == {
            "overall": {"count": 1, "score": None},
            "employees": [{"profile": "atlas", "count": 1, "score": None}],
            "head_with_memory": {"count": 0, "score": None},
            "head_without_memory": {"count": 0, "score": None},
            "bad_memories": [],
        }


@async_test
async def test_invalid_rating_never_cancels_existing_choice(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        seed = Seeder(env.runtime)
        seed.user_message("msg_q", topic, 1, "질문", ["mira"])
        seed.agent_message("msg_a", topic, 2, "mira", None, "답")
        path = "/messages/msg_a/rating"
        await env.ok(await env.put(path, {"rating": "good"}))
        for body in (None, [], {}, {"rating": None, "extra": True}):
            _error(await env.put(path, body), 400, "invalid_request")
        for value in ("", "GOOD", 0, False, [], {}):
            _error(await env.put(path, {"rating": value}), 400, "invalid_value")
        for target in ("msg_q", "missing"):
            _error(await env.put(f"/messages/{target}/rating", {"rating": "bad"}), 400, "invalid_value")
        summary = await env.ok(await env.get("/ratings/summary"))
        assert summary["overall"] == {"count": 1, "score": None}


@async_test
async def test_feedback_requires_exact_boolean_and_defaults_on(hermes_home):
    async with make_env(hermes_home) as env:
        path = "/ratings/feedback"
        assert await env.ok(await env.get(path)) == {"enabled": True}
        for body in ({}, {"enabled": 0}, {"enabled": "false"}, {"enabled": False, "extra": 1}):
            _error(await env.put(path, body), 400, "invalid_request")
        assert await env.ok(await env.get(path)) == {"enabled": True}
        for enabled in (False, True):
            assert await env.ok(await env.put(path, {"enabled": enabled})) == {"enabled": enabled}
            assert await env.ok(await env.get(path)) == {"enabled": enabled}


@async_test
async def test_head_usage_and_public_skills(hermes_home, monkeypatch, caplog):
    async with make_env(hermes_home) as env:
        for path in ("/head/usage", "/head/skills"):
            _error(await env.get(path), 409, "head_not_assigned")
        await env.ok(await env.put("/head", {"profile": "mira", "revision": 0}))
        assert await env.ok(await env.get("/head/usage")) == {"recent": 0, "unused": 0, "archived": 0}
        loop_thread = get_ident()

        def public_skills(profile):
            assert profile == "mira" and get_ident() != loop_thread
            return [Skill("format", description="서식")]

        monkeypatch.setattr(env.fake, "list_skills", public_skills)
        response = await env.get("/head/skills")
        assert response.headers["Cache-Control"] == "no-store"
        assert await env.ok(response) == {
            "items": [{"name": "format", "description": "서식", "is_new": False}],
        }
        for exc, status, code in ((HermesUnavailable, 503, "hermes_unavailable"),
                                  (HermesError, 502, "hermes_error"), (RuntimeError, 500, "internal_error")):
            def broken(profile, error=exc):
                raise error("비공개_스킬_경로")

            monkeypatch.setattr(env.fake, "list_skills", broken)
            response = await env.get("/head/skills")
            _error(response, status, code)
            assert "비공개_스킬_경로" not in response.text + caplog.text
