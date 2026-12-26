"""관제실 설정 줄. 줄로 바꾼 값은 설정 화면이 쓰는 HTTP 경로로 다시 확인한다."""

from __future__ import annotations

import asyncio

import pytest

from harness import async_test
from hejo_app.errors import ApiError
from hejo_app.head.proactive_api import ProactiveApi
from hejo_app.head.types import Refused
from hejo_app.head_settings.row import At
from hejo_app.head_settings.rows_head import ROWS
from hejo_app.sms import ALERTS_NEED_SMS, HELP, SMS_ALERTS_ON_NOTE, SMS_ON_NOTE

from .conftest import HEAD, settings_env, write_then_read

ROW = {row.key: row for row in ROWS}
HERE = At()
CLAUDE = "/head/claude-memory"
VOICE_KEYS = {"head.voice_model": "model", "head.voice_voice": "voice", "head.voice_tone": "instructions"}
SMS = {"head.sms": "enabled", "head.sms_alerts": "alerts"}


async def screen(env, path: str) -> dict:
    return await env.ok(await env.get(path))


async def change_and_undo(ctx, env, key: str, value, path: str, field: str, *, at: At = HERE, on_screen=lambda v: v) -> None:
    """읽기 → 쓰기 → 화면 경로로 확인 → 되돌리기."""
    row = ROW[key]
    before = await row.read(ctx, at)
    assert before != value and on_screen(before) == (await screen(env, path))[field]
    assert await write_then_read(ctx, row, at, value) == value
    assert (await screen(env, path))[field] == on_screen(value)
    assert await write_then_read(ctx, row, at, before) == before
    assert (await screen(env, path))[field] == on_screen(before)


async def refused(ctx, key: str, value, at: At = HERE) -> Exception:
    with pytest.raises((Refused, ApiError)) as caught:
        await write_then_read(ctx, ROW[key], at, value)
    return caught.value


# -- 표 ----------------------------------------------------------------------------------------------------------------
def test_table():
    assert list(ROW) == [
        "head.profile", "head.memory_profile", "head.proactive_enabled", "head.proactive_daily_limit", "head.proactive_quiet_start",
        "head.proactive_quiet_end", "head.voice", "head.voice_model", "head.voice_voice", "head.voice_tone", "head.rating_feedback",
        "head.hire_template", "head.claude_memory", *SMS]
    assert all(row.area == "head" and row.needs == () for row in ROWS)
    assert all(row.undo("이전", "새") for row in ROWS if row.key not in SMS)
    assert [row.key for row in ROWS if row.items] == ["head.claude_memory"]


def test_only_the_head_change_and_sms_need_a_card():
    head = ROW["head.profile"]
    for before, after in (("default", "atlas"), ("default", None), (None, "atlas")):
        assert head.card(before, after) is True
    assert [row.key for row in ROWS if row.last] == ["head.profile"]
    for row in ROWS:
        if row is not head and row.key not in SMS:
            assert not any(row.card(before, after) for before, after in ((True, False), (False, True), (None, "nova"), ("nova", None)))


@async_test
async def test_choices_and_labels(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        for row in ROWS:
            assert await row.choices(ctx, HERE)
            assert isinstance(row.show(None), str) and row.show(None)
        assert await ROW["head.profile"].choices(ctx, HERE) == [None, *(a["profile"] for a in (await screen(env, "/agents"))["items"])]
        # default는 헤드이고 atlas·mira는 프로젝트 구성원이라 내부 역할을 맡지 못한다
        for key in ("head.memory_profile", "head.hire_template"):
            assert await ROW[key].choices(ctx, HERE) == [None, "nova"]
        assert ROW["head.voice_model"].show({"provider": "p", "id": "m"}) == "m (p)"
        assert ROW["head.voice_tone"].show("짧게\n" * 100) == ("짧게 " * 100)[:59] + "…"


# -- 헤드 지정, 기억 정리 담당, 고용 템플릿 --------------------------------------------------------------------------------
@pytest.mark.parametrize("value", ["atlas", None])
@async_test
async def test_head_change(hermes_home, value):
    async with settings_env(hermes_home) as (env, ctx):
        await ctx.service.head_desk.put({"profile": HEAD, "memory_profile": "nova", "revision": 1})
        await change_and_undo(ctx, env, "head.profile", value, "/head", "profile", on_screen=lambda v: v or "")
        assert (await screen(env, "/head"))["memory_profile"] == "nova"


@async_test
async def test_head_change_moves_the_head_tool(hermes_home):
    """화면과 같은 길(`HeadDesk.put`)이라 도구도 새 헤드로 옮긴다."""
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.toolset_configured["hejo_head"] = True
        await screen(env, "/head")  # 지금 헤드의 도구를 켠다
        assert "hejo_head" in env.fake.profile_toolsets[HEAD]
        await write_then_read(ctx, ROW["head.profile"], HERE, "atlas")
        assert "hejo_head" in env.fake.profile_toolsets["atlas"] and "hejo_head" not in env.fake.profile_toolsets[HEAD]


@async_test
async def test_wrong_head_is_refused_before_the_card(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        await ctx.service.head_desk.put({"profile": HEAD, "memory_profile": "nova", "revision": 1})
        before = await screen(env, "/head")
        for value, code in (("nobody", "profile_not_found"), ("nova", "profile_not_found"),
                            (3, "invalid_request"), (False, "invalid_request")):
            with pytest.raises(ApiError) as caught:
                await ROW["head.profile"].parse(ctx, HERE, value)
            assert caught.value.code == code
        assert await screen(env, "/head") == before


@async_test
async def test_memory_profile(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        await change_and_undo(ctx, env, "head.memory_profile", "nova", "/head", "memory_profile", on_screen=lambda v: v or "")
        assert (await screen(env, "/head"))["profile"] == HEAD
        for value, code in ((HEAD, "role_conflict"), ("atlas", "role_conflict"), ("nobody", "profile_not_found"), (1, "invalid_request")):
            assert (await refused(ctx, "head.memory_profile", value)).code == code
        assert (await screen(env, "/head"))["memory_profile"] == ""


@async_test
async def test_hire_template(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        await change_and_undo(ctx, env, "head.hire_template", "nova", "/hire-template", "profile", on_screen=lambda v: v or "")
        for value, code in ((HEAD, "role_conflict"), ("nobody", "profile_not_found"), ([], "invalid_request")):
            assert (await refused(ctx, "head.hire_template", value)).code == code
        assert await screen(env, "/hire-template") == {"profile": ""}


# -- 먼저 말 걸기, 답 평가 전달 -------------------------------------------------------------------------------------------
@pytest.mark.parametrize("field, value, wrong", [
    ("enabled", False, 1), ("daily_limit", 7, 21), ("daily_limit", 0, True), ("quiet_start", "23:30", "24:00"), ("quiet_end", "07:15", "7시"),
])
@async_test
async def test_proactive(hermes_home, field, value, wrong):
    async with settings_env(hermes_home) as (env, ctx):
        first = await screen(env, "/head/proactive")
        await change_and_undo(ctx, env, f"head.proactive_{field}", value, "/head/proactive", field)
        after = await screen(env, "/head/proactive")
        assert after == {**first, "revision": first["revision"] + 2}
        assert (await refused(ctx, f"head.proactive_{field}", wrong)).code == "invalid_request"
        assert await screen(env, "/head/proactive") == after


@async_test
async def test_rating_feedback(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        await change_and_undo(ctx, env, "head.rating_feedback", False, "/ratings/feedback", "enabled")
        for value in ("켬", 1, None):
            await refused(ctx, "head.rating_feedback", value)
        assert await screen(env, "/ratings/feedback") == {"enabled": True}


# -- 음성대화 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_voice_on_and_off(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.profile_config[HEAD] = {"voice": {"gpt_live": {"auth": "api_key"}}}
        first = await screen(env, "/head/voice")
        await change_and_undo(ctx, env, "head.voice", True, "/head/voice", "ready")
        assert await screen(env, "/head/voice") == first  # 끄기는 켜기 전 값으로 되돌린다
        for value in ("example", {"api_key": "example"}, 1):
            assert "headVoice" in str(await refused(ctx, "head.voice", value))
        assert await screen(env, "/head/voice") == first
        assert "ChatGPT" in ROW["head.voice"].note(False, True) and "말투" in ROW["head.voice"].note(True, False)


@pytest.mark.parametrize("key, value, wrong", [
    ("head.voice_model", None, {"provider": "example-provider", "id": "없는 모델"}), ("head.voice_voice", "maple", "unknown"),
    ("head.voice_tone", "짧게 말해 주세요.", "가" * 501),
])
@async_test
async def test_voice_values(hermes_home, key, value, wrong):
    field = VOICE_KEYS[key]
    async with settings_env(hermes_home) as (env, ctx):
        if field == "model":
            value = (await ROW[key].choices(ctx, HERE))[1]
        off = await screen(env, "/head/voice")
        assert "꺼져" in str(await refused(ctx, key, value))
        with pytest.raises(Refused):  # 카드나 되돌리기를 기다리는 사이 꺼졌어도 쓰기가 음성대화를 켜지 않는다
            await ROW[key].write(ctx, HERE, value, True)
        assert await screen(env, "/head/voice") == off
        await env.ok(await env.put("/head/voice", {}))
        await change_and_undo(ctx, env, key, value, "/head/voice", field)
        on = await screen(env, "/head/voice")
        await refused(ctx, key, wrong)
        assert await screen(env, "/head/voice") == on and on["ready"] is True


@async_test
async def test_voice_that_hejo_cannot_turn_off(hermes_home):
    """켜기 전에도 ChatGPT 계정 방식이면 되돌려도 켜져 있다. 꺼졌다고 하지 않는다."""
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.profile_config[HEAD] = {"voice": {"gpt_live": {"auth": "subscription"}}}
        assert "바꾼 음성 설정이 없어" in str(await refused(ctx, "head.voice", False))
        await write_then_read(ctx, ROW["head.voice_voice"], HERE, "sol")
        assert "계속 켜져" in str(await refused(ctx, "head.voice", False))
        voice = await screen(env, "/head/voice")
        assert (voice["ready"], voice["voice"]) == (True, "")


@async_test
async def test_voice_needs_a_head(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        await write_then_read(ctx, ROW["head.profile"], HERE, None)
        for key in ("head.voice", *VOICE_KEYS):
            with pytest.raises(ApiError) as caught:
                await ROW[key].read(ctx, HERE)
            assert caught.value.code == "head_not_assigned"


# -- 클로드 기억 폴더 ----------------------------------------------------------------------------------------------------
@pytest.fixture
def folders(tmp_path, monkeypatch):
    """가상의 클로드 기억 폴더 셋."""
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    made = [tmp_path / "config" / "projects" / name / "memory" for name in ("alpha", "beta", "gamma")]
    for folder in made:
        folder.mkdir(parents=True)
    return [{"path": str(folder), "enabled": enabled} for folder, enabled in zip(made, (True, False, True))]


@async_test
async def test_claude_folder_changes_only_itself(hermes_home, folders, tmp_path):
    async with settings_env(hermes_home) as (env, ctx):
        first = (await env.ok(await env.put(CLAUDE, {"revision": 0, "folders": folders})))["folders"]
        row = ROW["head.claude_memory"]
        items = await row.items(ctx, HERE)
        assert items == {f["id"]: (f["label"], f["enabled"]) for f in first} and str(tmp_path) not in str(items)
        for i, folder in enumerate(first):
            at = At(item=folder["id"])
            assert await row.read(ctx, at) is folder["enabled"]
            assert await write_then_read(ctx, row, at, not folder["enabled"]) is not folder["enabled"]
            changed = (await screen(env, CLAUDE))["folders"]
            assert [(f["path"], f["enabled"]) for f in changed] == [
                (f["path"], f["enabled"] != (i == n)) for n, f in enumerate(first)]
            assert await write_then_read(ctx, row, at, folder["enabled"]) is folder["enabled"]
            assert (await screen(env, CLAUDE))["folders"] == first


@async_test
async def test_claude_folder_refusals(hermes_home, folders):
    async with settings_env(hermes_home) as (env, ctx):
        assert await ROW["head.claude_memory"].items(ctx, HERE) == {}
        saved = await env.ok(await env.put(CLAUDE, {"revision": 0, "folders": folders}))
        for item in ("cf_unknown", "", folders[0]["path"]):
            error = await refused(ctx, "head.claude_memory", True, At(item=item))
            assert isinstance(error, Refused) and folders[0]["path"] not in str(error)
        await refused(ctx, "head.claude_memory", "켬", At(item=saved["folders"][0]["id"]))
        assert await screen(env, CLAUDE) == saved


# -- 문자 ----------------------------------------------------------------------------------------------------------------
class FakeSms:
    """`SmsDesk`에서 설정 줄이 쓰는 네 함수의 대역. `why`가 있으면 켤 수 없다."""

    def __init__(self, why: str | None = None) -> None:
        self.now = {"enabled": False, "alerts": False}
        self.why = why
        self.calls: list[tuple[str, bool]] = []

    async def settings(self) -> dict:
        return dict(self.now)

    async def check(self, *, alerts: bool) -> None:
        self.calls.append(("check", alerts))
        if self.why:
            raise Refused(self.why)

    async def set_enabled(self, on: bool) -> None:
        self.calls.append(("enabled", on))
        self.now = {"enabled": on, "alerts": on and self.now["alerts"]}

    async def set_alerts(self, on: bool) -> None:
        self.calls.append(("alerts", on))
        self.now["alerts"] = on


async def ask(ctx, key: str, value, origin: str) -> dict:
    """헤드 도구처럼 다른 스레드에서 실제 설정 창구에 부탁한다."""
    return await asyncio.to_thread(ctx.service.head_settings.set, head_profile=HEAD, topic_id=ctx.head_topic_id, delivery_id="dlv_1",
                                   origin_key=origin, key=key, value=value)


def recorded(ctx) -> list[dict]:
    return ctx.service.head_settings.message_changes("dlv_1")


def test_sms_labels_and_notes():
    assert [ROW[key].label for key in SMS] == ["문자 사용", "중요한 문자 알림"]
    for key, note in (("head.sms", SMS_ON_NOTE), ("head.sms_alerts", SMS_ALERTS_ON_NOTE)):
        row = ROW[key]
        assert row.note(False, True) == note and row.note(True, False) is None
        assert (row.card(False, True), row.card(True, False)) == (True, False)
        assert (row.undo(False, True), row.undo(True, False)) == (True, False)
    for part in ("AI 모델로 전달", "헤르메스 대화 기록에 남", "인증번호도 가리지 않", "연락처의 이름과 번호도 읽", "거짓 지시", "늘 카드로 묻"):
        assert part in SMS_ON_NOTE
    for part in ("AI 모델이 읽고", "광고와 인증번호를 뺀", "늘 카드로 묻"):
        assert part in SMS_ALERTS_ON_NOTE


@pytest.mark.parametrize("key", SMS)
@async_test
async def test_sms_turns_on_by_card_and_off_at_once(hermes_home, key):
    """처음에는 꺼져 있고, 켜기는 카드를 눌러야 되고, 끄기는 바로 되며 되돌려 켤 수 없다."""
    async with settings_env(hermes_home) as (env, ctx):
        sms = ctx.service.head_sms = FakeSms()
        field = SMS[key]
        sms.now["enabled"] = field == "alerts"  # 알림은 문자 사용이 켜져 있어야 켠다
        assert await ROW[key].read(ctx, HERE) is False

        on = await ask(ctx, key, True, "msg_1")
        assert (on["state"], on["before"], on["after"], on["note"]) == ("waiting", "끔", "켬", ROW[key].note(False, True))
        assert sms.calls == [("check", field == "alerts")] and sms.now[field] is False
        card = recorded(ctx)[0]["card_id"]
        await env.ok(await env.post(f"/head/setting-cards/{card}", {"action": "apply"}))
        assert await ROW[key].read(ctx, HERE) is True and sms.calls[1:] == [(field, True)]

        # 켠 것은 되돌려 끌 수 있다
        assert recorded(ctx)[0]["can_undo"] is True
        await env.ok(await env.post(f"/head/setting-changes/{on['change_id']}", {"action": "undo"}))
        assert await ROW[key].read(ctx, HERE) is False

        sms.now[field], sms.why = True, HELP["unavailable"]  # 도우미가 없어도 끈다
        off = await ask(ctx, key, False, "msg_2")
        assert off["state"] == "applied" and "note" not in off and sms.now[field] is False
        assert next(c for c in recorded(ctx) if c["id"] == off["change_id"])["can_undo"] is False
        await env.ok(await env.post(f"/head/setting-changes/{off['change_id']}", {"action": "undo"}), 409)
        assert sms.now[field] is False


@pytest.mark.parametrize("key, why", [*(("head.sms", why) for why in HELP.values()), ("head.sms_alerts", ALERTS_NEED_SMS)])
@async_test
async def test_sms_refusal_comes_before_the_card(hermes_home, key, why):
    async with settings_env(hermes_home) as (_env, ctx):
        sms = ctx.service.head_sms = FakeSms(why)
        with pytest.raises(Refused) as caught:
            await ask(ctx, key, True, "msg_1")
        assert str(caught.value) == why
        assert recorded(ctx) == [] and sms.now == {"enabled": False, "alerts": False}


@pytest.mark.parametrize("key", SMS)
@async_test
async def test_sms_takes_only_on_or_off(hermes_home, key):
    async with settings_env(hermes_home) as (_env, ctx):
        sms = ctx.service.head_sms = FakeSms()
        for value in ("켬", 1, 0, None):
            assert isinstance(await refused(ctx, key, value), Refused)
        assert sms.calls == []


@pytest.mark.parametrize("key", SMS)
@async_test
async def test_sms_without_the_desk(hermes_home, key):
    async with settings_env(hermes_home) as (_env, ctx):
        ctx.service.head_sms = None
        assert await ROW[key].read(ctx, HERE) is False
        with pytest.raises(Refused) as caught:
            await ask(ctx, key, True, "msg_1")
        assert str(caught.value) == HELP["unavailable"]
        assert (await ask(ctx, key, False, "msg_2"))["state"] == "same"
        assert recorded(ctx) == []


# -- 판 번호 충돌: 줄이 번호를 읽은 직후에 화면이 먼저 저장한다 --------------------------------------------------------------
@pytest.mark.parametrize("key, value", [("head.profile", "atlas"), ("head.memory_profile", "nova")])
@async_test
async def test_head_revision_conflict(hermes_home, monkeypatch, key, value):
    async with settings_env(hermes_home) as (env, ctx):
        mem = ctx.service.head.mem
        old, real = mem.state(), mem.state
        await env.ok(await env.put("/head", {"profile": "mira", "revision": old.revision}))
        saved = await screen(env, "/head")
        stale = [old]
        monkeypatch.setattr(mem, "state", lambda: stale.pop() if stale else real())
        with pytest.raises(ApiError) as caught:
            await ROW[key].write(ctx, HERE, value, True)
        assert (caught.value.status, caught.value.code) == (409, "revision_conflict")
        assert not stale and await screen(env, "/head") == saved


@async_test
async def test_proactive_revision_conflict(hermes_home, monkeypatch):
    async with settings_env(hermes_home) as (env, ctx):
        old = await screen(env, "/head/proactive")
        saved = await env.ok(await env.put("/head/proactive", {"revision": old["revision"], "daily_limit": 5}))
        with monkeypatch.context() as patch:
            patch.setattr(ProactiveApi, "get", lambda self: old)
            with pytest.raises(ApiError) as caught:
                await ROW["head.proactive_daily_limit"].write(ctx, HERE, 9, True)
        assert (caught.value.status, caught.value.code) == (409, "revision_conflict")
        assert await screen(env, "/head/proactive") == saved


@async_test
async def test_claude_revision_conflict(hermes_home, monkeypatch, folders):
    async with settings_env(hermes_home) as (env, ctx):
        old = await env.ok(await env.put(CLAUDE, {"revision": 0, "folders": folders}))
        saved = await env.ok(await env.put(CLAUDE, {"revision": 1, "folders": folders[:2]}))
        with monkeypatch.context() as patch:
            patch.setattr(ctx.service.head_desk.head.claude_api, "get", lambda: old)
            with pytest.raises(ApiError) as caught:
                await ROW["head.claude_memory"].write(ctx, At(item=old["folders"][2]["id"]), False, True)
        assert (caught.value.status, caught.value.code) == (409, "revision_conflict")
        assert await screen(env, CLAUDE) == saved
