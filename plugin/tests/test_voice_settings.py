"""`GET`·`PUT`·`DELETE /head/voice`(계약 6절 **헤드 음성대화**, 수락 시험 T-02).

실제 라우터(ASGI)와 실제 `HermesAdminAdapter`로 본다. Hermes 공개 모듈은 `test_hermes_admin`의 대역이라 `config.yaml`의 주석 보존은
여기서 확인하지 못한다(실제 `atomic_config_write`가 하는 일이다).
"""

from __future__ import annotations

import asyncio
import copy
import json
import logging
import threading
import time
from contextlib import asynccontextmanager

import pytest

from harness import async_test, make_env
from hejo_app.constants import HEAD_VOICE_INSTRUCTIONS_MAX_CHARS, HEAD_VOICE_PRIOR_META_KEY, HEAD_VOICES
from hejo_app.head.types import HeadState
from hejo_app.hermes_admin import HermesAdminAdapter
from hejo_app.runner import HermesError, HermesUnavailable, voice_config_values
from test_hermes_admin import _cfg_path, public  # noqa: F401 - 픽스처

API = "/head/voice"
AUTH = "voice.gpt_live.auth"
FULL = {"model": {"provider": "example-provider", "id": "model-example-fast"}, "voice": "maple", "instructions": "짧게 말해 주세요."}
BASE = {"model": {"provider": "p", "default": "m"}, "voice": {"gpt_live": {"auth": "api_key", "greeting": True}, "stop_phrases": ["그만"]},
        "auxiliary": {"voice_chat": {"model": "old-model", "reasoning_effort": "low"}, "vision": {"model": "v"}}}


class Admin(HermesAdminAdapter):
    """실제 어댑터에 실패·지연을 끼운다. `fail`은 프로필 → (쓰기 "before"|"after", 예외)."""

    def __init__(self, pool) -> None:
        super().__init__(pool)
        self.fail: dict = {}
        self.on_read = self.on_write = lambda profile: None

    def read_voice_config(self, profile):
        values = super().read_voice_config(profile)
        self.on_read(profile)
        return values

    def update_config(self, profile, patch):
        when, exc = self.fail.get(profile, (None, None))
        self.on_write(profile)
        if when == "before":
            raise exc
        super().update_config(profile, patch)
        if when == "after":
            raise exc


class World:
    def __init__(self, env, admin, modules) -> None:
        self.env, self.admin, self.public = env, admin, modules

    def config(self, profile: str = "atlas") -> dict:
        return self.public.configs.get(_cfg_path(self.public, profile), {})

    def write(self, config: dict, profile: str = "atlas") -> None:
        self.public.configs[_cfg_path(self.public, profile)] = copy.deepcopy(config)

    def values(self, profile: str = "atlas") -> dict:
        return voice_config_values(self.config(profile))

    def edit(self, section: str, key: str, value, profile: str = "atlas") -> None:
        """사용자가 Hermes 설정을 직접 고친다."""
        top, sub = section.split(".")
        self.public.configs.setdefault(_cfg_path(self.public, profile), {}).setdefault(top, {}).setdefault(sub, {})[key] = value

    def head(self, profile: str) -> None:
        self.env.runtime.service.head.mem.save_state(HeadState(profile=profile, revision=1))

    def prior(self) -> dict:
        raw = self.env.runtime.store.scalar("SELECT value FROM meta WHERE key = ?", (HEAD_VOICE_PRIOR_META_KEY,))
        return json.loads(raw) if raw else {}

    async def put(self, body: dict, status: int = 200) -> dict:
        return await self.env.ok(await self.env.put(API, body), status)

    async def get(self, status: int = 200) -> dict:
        return await self.env.ok(await self.env.get(API), status)

    async def delete(self, status: int = 200) -> dict:
        return await self.env.ok(await self.env.delete(API), status)


@pytest.fixture
def world(hermes_home, public, gateway_pool):  # noqa: F811
    @asynccontextmanager
    async def make(head: str = "atlas"):
        async with make_env(hermes_home) as env:
            admin = Admin(gateway_pool)
            env.runtime.service.admin = admin
            w = World(env, admin, public)
            if head:
                w.head(head)
            yield w

    return make


# -- 읽기와 켜기 -------------------------------------------------------------------------------------------------------
@async_test
async def test_get_reads_without_writing(world):
    async with world() as w:
        assert await w.get() == {"profile": "atlas", "ready": False, "auth": "auto", "model": None, "voice": "",
                                 "voices": list(HEAD_VOICES), "instructions": "", "restorable": False}
        w.write({"voice": {"gpt_live": {"auth": "weird", "voice": "unknown", "instructions": None}}})
        got = await w.get()
        assert (got["auth"], got["voice"], got["instructions"]) == ("auto", "", "")
        assert w.public.writes == [] and w.prior() == {}


@async_test
async def test_put_changes_only_the_five_values(world):
    async with world() as w:
        w.write(BASE)
        w.write(BASE, "mira")
        got = await w.put(FULL)
        assert got == {"profile": "atlas", "ready": True, "auth": "subscription", "model": FULL["model"], "voice": "maple",
                       "voices": list(HEAD_VOICES), "instructions": FULL["instructions"], "restorable": True}
        assert got == await w.get()
        expected = copy.deepcopy(BASE)
        expected["voice"]["gpt_live"].update(auth="subscription", voice="maple", instructions=FULL["instructions"])
        expected["auxiliary"]["voice_chat"].update(provider="example-provider", model="model-example-fast")
        assert w.config() == expected
        assert w.config("mira") == BASE


@async_test
async def test_empty_put_turns_on_and_missing_fields_stay(world):
    async with world() as w:
        assert (await w.put({}))["ready"] is True
        assert w.values() == {AUTH: "subscription"}
        assert w.prior() == {"atlas": {AUTH: {"before": None, "written": "subscription"}}}
        await w.put({"voice": "sol"})
        await w.put({"instructions": "천천히"})
        got = await w.get()
        assert (got["voice"], got["instructions"], got["model"]) == ("sol", "천천히", None)
        await w.put(FULL)
        assert (await w.put({"model": None, "voice": "", "instructions": ""}))["model"] is None
        assert set(w.values().values()) == {"subscription", ""}


@async_test
async def test_values_already_there_leave_no_record(world):
    async with world() as w:
        w.write({"voice": {"gpt_live": {"auth": "subscription"}}})
        got = await w.put({})
        assert got["ready"] is True and got["restorable"] is False
        assert w.public.writes == [] and w.prior() == {}


@pytest.mark.parametrize("body, field", [
    ([], None), ({"auth": "auto"}, "auth"), ({"profile": "mira"}, "profile"),
    ({"voice": "unknown"}, "voice"), ({"voice": None}, "voice"), ({"voice": ["sol"]}, "voice"),
    ({"model": "x"}, "model"), ({"model": {}}, "model"), ({"model": {"provider": "p"}}, "model"),
    ({"model": {"provider": " ", "id": "m"}}, "model"), ({"model": {"provider": "p", "id": ""}}, "model"),
    ({"model": {"provider": "p", "id": 1}}, "model"), ({"model": {"provider": "p", "id": "m", "extra": 1}}, "model"),
    ({"instructions": None}, "instructions"), ({"instructions": 3}, "instructions"), ({"instructions": "\ud800"}, "instructions"),
    ({"voice": "sol", "instructions": "가" * (HEAD_VOICE_INSTRUCTIONS_MAX_CHARS + 1)}, "instructions"),
])
@async_test
async def test_invalid_put_changes_nothing(world, body, field):
    async with world() as w:
        w.write(BASE)
        response = await w.env.client.put("/api/plugins/hejo_app" + API, content=json.dumps(body))
        error = (await w.env.ok(response, 400))["error"]
        assert error["code"] == "invalid_request" and (error.get("details") or {}).get("field") == field
        assert w.config() == BASE and w.prior() == {} and w.public.writes == []


@async_test
async def test_instructions_at_the_limit_are_accepted(world):
    async with world() as w:
        text = "가" * HEAD_VOICE_INSTRUCTIONS_MAX_CHARS
        assert (await w.put({"instructions": text}))["instructions"] == text


@async_test
async def test_without_head(world):
    async with world(head="") as w:
        assert (await w.get(409))["error"]["code"] == "head_not_assigned"
        assert (await w.put({}, 409))["error"]["code"] == "head_not_assigned"
        assert await w.delete() == {"voice": None}
        assert w.public.writes == []


# -- 이전 값 저장 ------------------------------------------------------------------------------------------------------
@async_test
async def test_settings_stay_when_the_prior_value_cannot_be_saved(world):
    async with world() as w:
        w.write(BASE)
        for event in ("INSERT", "UPDATE"):
            w.env.runtime.store.run(f"CREATE TRIGGER block_{event} BEFORE {event} ON meta WHEN NEW.key = '{HEAD_VOICE_PRIOR_META_KEY}' "
                                    "BEGIN SELECT RAISE(ABORT, 'full'); END")
        assert (await w.put(FULL, 503))["error"]["code"] == "db_unavailable"
        assert w.config() == BASE and w.public.writes == [] and w.prior() == {}


@async_test
async def test_prior_value_is_saved_before_the_settings(world):
    async with world() as w:
        w.write(BASE)
        seen = []
        w.admin.on_write = lambda profile: seen.append((w.prior(), copy.deepcopy(w.config())))
        await w.put(FULL)
        assert seen == [({"atlas": {
            AUTH: {"before": "api_key", "written": "subscription"},
            "voice.gpt_live.voice": {"before": None, "written": "maple"},
            "voice.gpt_live.instructions": {"before": None, "written": FULL["instructions"]},
            "auxiliary.voice_chat.provider": {"before": None, "written": "example-provider"},
            "auxiliary.voice_chat.model": {"before": "old-model", "written": "model-example-fast"},
        }}, BASE)]


@async_test
async def test_second_put_keeps_the_first_prior_value(world):
    async with world() as w:
        w.edit("voice.gpt_live", "voice", "ember")
        await w.put({"voice": "maple"})
        await w.put({"voice": "sol"})
        assert w.prior()["atlas"]["voice.gpt_live.voice"] == {"before": "ember", "written": "sol"}
        await w.put({"voice": "ember"})  # 켜기 전 값으로 돌아오면 되돌릴 것이 없다
        assert set(w.prior()["atlas"]) == {AUTH}
        await w.delete()
        assert w.values() == {AUTH: "", "voice.gpt_live.voice": "ember"}


# -- 되돌리기 ----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("before, after, shown", [
    ("api_key", "api_key", "api_key"), ("auto", "auto", "auto"), ("nous", "nous", "nous"),
    ("", "", "auto"), (None, "", "auto"), ("없음", "", "auto"),
])
@async_test
async def test_delete_restores_the_original_auth(world, before, after, shown):
    async with world() as w:
        config = copy.deepcopy(BASE)
        config["voice"]["gpt_live"]["auth"] = before
        if before == "없음":
            del config["voice"]["gpt_live"]["auth"]
        w.write(config)
        await w.put(FULL)
        voice = (await w.delete())["voice"]
        assert (voice["auth"], voice["ready"], voice["restorable"]) == (shown, False, False)
        config["voice"]["gpt_live"].update(auth=after, voice="", instructions="")
        config["auxiliary"]["voice_chat"]["provider"] = ""
        assert w.config() == config and w.prior() == {}
        writes = len(w.public.writes)
        assert (await w.delete())["voice"] == voice  # 되돌릴 것이 없어도 200
        assert len(w.public.writes) == writes


@async_test
async def test_delete_keeps_values_the_user_changed_later(world):
    async with world() as w:
        w.write(BASE)
        await w.put(FULL)
        w.edit("voice.gpt_live", "auth", "nous")
        w.edit("auxiliary.voice_chat", "model", "my-model")
        del w.config()["voice"]["gpt_live"]["voice"]
        voice = (await w.delete())["voice"]
        assert voice["auth"] == "nous" and voice["restorable"] is False
        assert w.values() == {AUTH: "nous", "voice.gpt_live.instructions": "", "auxiliary.voice_chat.provider": "",
                              "auxiliary.voice_chat.model": "my-model"}


@async_test
async def test_value_the_user_changed_between_puts_comes_back(world):
    async with world() as w:
        await w.put({"voice": "maple"})
        w.edit("voice.gpt_live", "voice", "cove")
        w.edit("voice.gpt_live", "auth", "api_key")
        await w.put({"voice": "sol"})
        await w.delete()
        assert w.values() == {AUTH: "api_key", "voice.gpt_live.voice": "cove"}


@async_test
async def test_delete_restores_every_former_head(world):
    async with world() as w:
        w.write(BASE)
        w.edit("voice.gpt_live", "auth", "nous", "mira")
        await w.put(FULL)
        w.head("mira")
        got = await w.get()
        assert (got["profile"], got["ready"], got["auth"], got["restorable"]) == ("mira", False, "nous", True)
        await w.put({"voice": "sol"})
        w.head("nova")
        voice = (await w.delete())["voice"]
        assert voice["profile"] == "nova" and voice["restorable"] is False
        assert w.values()[AUTH] == "api_key" and w.values()["auxiliary.voice_chat.model"] == "old-model"
        assert w.values("mira") == {AUTH: "nous", "voice.gpt_live.voice": ""}
        assert w.config("nova") == {} and w.prior() == {}


@async_test
async def test_delete_after_the_head_was_cleared(world):
    async with world() as w:
        w.write(BASE)
        await w.put({})
        w.head("")
        assert await w.delete() == {"voice": None}
        assert w.config() == BASE and w.prior() == {}


@async_test
async def test_partial_failure_keeps_only_the_failed_record(world):
    async with world() as w:
        w.write(BASE)
        w.write(BASE, "mira")
        await w.put({})
        w.head("mira")
        await w.put({})
        w.admin.fail["atlas"] = ("before", HermesError("비밀 원문"))
        response = await w.delete(502)
        assert response["error"]["code"] == "hermes_error" and "비밀" not in json.dumps(response, ensure_ascii=False)
        assert w.config("mira") == BASE and set(w.prior()) == {"atlas"} and w.values()[AUTH] == "subscription"
        w.admin.fail.clear()
        assert (await w.delete())["voice"]["restorable"] is False
        assert w.config() == BASE and w.prior() == {}


@async_test
async def test_delete_retries_when_the_record_could_not_be_removed(world):
    async with world() as w:
        w.write(BASE)
        await w.put({})
        store = w.env.runtime.store
        store.run(f"CREATE TRIGGER keep BEFORE DELETE ON meta WHEN OLD.key = '{HEAD_VOICE_PRIOR_META_KEY}' BEGIN SELECT RAISE(ABORT, 'x'); END")
        assert (await w.delete(503))["error"]["code"] == "db_unavailable"
        store.run("DROP TRIGGER keep")
        await w.delete()
        assert w.config() == BASE and w.prior() == {}


# -- 쓰기 실패와 중단 ---------------------------------------------------------------------------------------------------
# RuntimeError는 어댑터가 올리지 않는 예외다. 기록 정리 없이 끝나므로 그 자리에서 프로세스가 죽은 것과 같은 상태가 남는다.
@pytest.mark.parametrize("exc, status", [(HermesError("x"), 502), (HermesUnavailable("x"), 503), (RuntimeError("x"), 500)])
@pytest.mark.parametrize("when", ["before", "after"])
@pytest.mark.parametrize("second", [False, True])
@async_test
async def test_interrupted_put_can_still_be_undone(world, second, when, exc, status):
    async with world() as w:
        config = copy.deepcopy(BASE)
        config["voice"]["gpt_live"].update(voice="ember", instructions="원래 말투")
        config["auxiliary"]["voice_chat"]["provider"] = "old-provider"
        w.write(config)
        if second:
            await w.put({"voice": "sol", "instructions": "첫 말투"})
        w.admin.fail["atlas"] = (when, exc)
        await w.put(FULL, status)
        w.admin.fail.clear()
        await w.delete()
        assert w.config() == config and w.prior() == {}


@async_test
async def test_put_after_an_interrupted_put_keeps_the_original_value(world):
    async with world() as w:
        w.edit("voice.gpt_live", "voice", "ember")
        await w.put({"voice": "maple"})
        for when, voice in (("before", "sol"), ("after", "cove")):
            w.admin.fail["atlas"] = (when, RuntimeError("x"))
            await w.put({"voice": voice}, 500)
        w.admin.fail.clear()
        await w.put({"voice": "vale"})
        assert w.prior()["atlas"]["voice.gpt_live.voice"] == {"before": "ember", "written": "vale"}
        await w.delete()
        assert w.values()["voice.gpt_live.voice"] == "ember"


@async_test
async def test_failed_first_put_leaves_no_claim_on_a_later_user_value(world):
    async with world() as w:
        w.write(BASE)
        w.admin.fail["atlas"] = ("before", HermesError("x"))
        await w.put({}, 502)
        assert w.prior() == {} and w.config() == BASE
        w.edit("voice.gpt_live", "auth", "subscription")  # 사용자가 직접 켰다
        await w.delete()
        assert w.values()[AUTH] == "subscription"


@async_test
async def test_prior_value_that_cannot_be_recorded_is_not_overwritten(world):
    import datetime

    async with world() as w:
        w.edit("voice.gpt_live", "instructions", datetime.date(2026, 1, 1))
        assert (await w.put({"instructions": "짧게"}, 502))["error"]["code"] == "hermes_error"
        assert w.public.writes == [] and w.prior() == {}


# -- 사라진 프로필 -----------------------------------------------------------------------------------------------------
@async_test
async def test_record_of_a_removed_profile_is_dropped_without_writing(world):
    async with world() as w:
        await w.put({})
        w.head("mira")
        del w.env.fake.profiles["atlas"]
        writes = len(w.public.writes)
        assert (await w.delete())["voice"]["restorable"] is False
        assert w.prior() == {} and len(w.public.writes) == writes


@pytest.mark.parametrize("outage, status, code", [("down", 503, "hermes_unavailable"), ("empty", 502, "hermes_error")])
@async_test
async def test_hermes_outage_is_not_a_removed_profile(world, outage, status, code):
    async with world() as w:
        w.write(BASE)
        await w.put({})
        prior, profiles = w.prior(), w.env.fake.profiles
        if outage == "down":
            w.env.fake.unavailable = True
        else:
            w.env.fake.profiles = {}
        assert (await w.delete(status))["error"]["code"] == code
        assert w.prior() == prior and w.values()[AUTH] == "subscription"
        w.env.fake.unavailable, w.env.fake.profiles = False, profiles
        await w.delete()
        assert w.config() == BASE


@async_test
async def test_put_does_not_recreate_a_missing_head_profile(world):
    async with world(head="gone") as w:
        assert (await w.put({}, 502))["error"]["code"] == "hermes_error"
        assert w.public.writes == [] and w.prior() == {}


# -- 동시성과 기록 -----------------------------------------------------------------------------------------------------
@async_test
async def test_head_change_while_reading_writes_nothing(world):
    async with world() as w:
        w.admin.on_read = lambda profile: w.head("mira")
        assert (await w.put(FULL, 409))["error"]["code"] == "head_not_assigned"
        assert w.public.writes == [] and w.prior() == {}


@async_test
async def test_changes_run_one_at_a_time(world):
    async with world() as w:
        w.write(BASE)
        running, peak = [], []

        def slow(profile):
            running.append(1)
            peak.append(len(running))
            time.sleep(0.02)
            running.pop()

        w.admin.on_write = slow
        puts = [w.put({"voice": voice}) for voice in HEAD_VOICES]
        await asyncio.gather(*puts[:5], w.delete(), *puts[5:])
        assert max(peak) == 1
        await w.delete()
        expected = copy.deepcopy(BASE)
        expected["voice"]["gpt_live"]["voice"] = ""
        assert w.config() == expected and w.prior() == {}


@async_test
async def test_slow_hermes_does_not_block_other_requests(world):
    async with world() as w:
        entered, release = threading.Event(), threading.Event()

        def wait(profile):
            entered.set()
            assert release.wait(5)

        w.admin.on_write = wait
        task = asyncio.create_task(w.put({}))
        try:
            assert await asyncio.to_thread(entered.wait, 5)
            await w.env.ok(await asyncio.wait_for(w.env.get("/health"), 2))
            assert not task.done()
        finally:
            release.set()
        assert (await task)["ready"] is True


@pytest.mark.parametrize("exc", [HermesError("model-example-fast"), RuntimeError("짧게 말해 주세요.")])
@async_test
async def test_values_never_reach_the_log(world, caplog, exc):
    async with world() as w:
        caplog.set_level(logging.DEBUG)
        w.edit("voice.gpt_live", "instructions", "예전 비밀 말투")
        w.admin.fail["atlas"] = ("before", exc)
        assert (await w.env.put(API, FULL)).status_code in (500, 502)
        w.admin.fail.clear()
        await w.put(FULL)
        await w.delete()
        for value in ("model-example-fast", "짧게 말해", "예전 비밀 말투", "maple"):
            assert value not in caplog.text
