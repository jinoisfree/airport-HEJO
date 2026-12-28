"""설정 줄 `studio.dev_defaults`(계약 6절 **개발 기본값**·**헤드가 바꾸는 설정**, 1.9.1절 **설정 다루기**).

헤드 도구처럼 다른 스레드에서 창구를 부르고, 저장된 값은 `DevDefaults`로 다시 읽는다. 모델 목록만 대역이다.
"""

from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager

import pytest

from harness import async_test
from hejo_app.dev_defaults import DevDefaults
from hejo_app.head.types import Refused
from hejo_app.head_settings.row import At
from hejo_app.head_settings.rows_studio import ROWS
from test_dev_defaults import CLAUDE, CODEX, SAVED, UNREADABLE, Lists, save

from .conftest import HEAD, settings_env

KEY = "studio.dev_defaults"
ROW, = ROWS
SAVED_LABEL = "병렬개발 · 계획 model-example (high) · 구현 model-example (medium) · 검증 model-example-2 (high)"


class Room:
    def __init__(self, env, ctx) -> None:
        self.env, self.ctx, self.lists = env, ctx, Lists()
        self.desk = ctx.service.head_settings
        save(ctx.service.store, SAVED)
        self.defaults = ctx.service.dev_defaults = DevDefaults(ctx.service.store, self.lists)

    async def set(self, value, origin: str = "msg_1") -> dict:
        return await asyncio.to_thread(self.desk.set, head_profile=HEAD, topic_id=self.ctx.head_topic_id, delivery_id="dlv_1",
                                       origin_key=origin, key=KEY, value=value)

    async def line(self) -> dict:
        lines = await asyncio.to_thread(self.desk.list, topic_id=self.ctx.head_topic_id, area="studio")
        return next(line for line in lines if line["key"] == KEY)

    async def undo(self, change_id: str, status: int = 200) -> dict:
        return await self.env.ok(await self.env.post(f"/head/setting-changes/{change_id}", {"action": "undo"}), status)

    async def refused(self, value) -> str:
        """거절되고 값도 기록도 남지 않는다."""
        now = self.defaults.get()
        with pytest.raises(Refused) as caught:
            await self.set(value, origin="msg_refused")
        assert self.defaults.get() == now
        assert self.ctx.service.store.one("SELECT 1 FROM head_setting_changes WHERE origin_key = 'msg_refused'") is None
        return str(caught.value)


@asynccontextmanager
async def room(home):
    async with settings_env(home) as (env, ctx):
        yield Room(env, ctx)


# -- 보기 ----------------------------------------------------------------------------------------------------------------
@async_test
async def test_the_line_shows_the_values_and_the_real_models(hermes_home):
    async with room(hermes_home) as r:
        line = await r.line()
        assert (line["value"], line["value_label"], line["card"]) == (SAVED, SAVED_LABEL, False)
        assert line["choices"] == [
            {"provider": "claude", "models": [
                {"id": "model-example", "label": "Example One", "thinking": ["low", "medium", "high"]},
                {"id": "model-example-mini", "label": "Example Mini", "thinking": ["low"]},
                {"id": "model-plain", "label": "Plain", "thinking": []}]},
            {"provider": "codex", "models": [
                {"id": "model-example-2", "label": "Example Two", "thinking": ["medium", "high"]},
                {"id": "model-other", "label": "Other", "thinking": ["high"]}]}]
        r.lists.by_provider["codex"] = UNREADABLE["error"]
        claude, codex = (await r.line())["choices"]
        assert len(claude["models"]) == 3 and codex == {"provider": "codex", "error": "개발실 연결을 확인하세요."}


@pytest.mark.parametrize("change,label", [
    ({"method": "cross", "build": "single", "implement": CODEX, "review": None},
     "교차개발(단일모델구현) · 계획 model-example (high) · 구현 model-example-2 (high) · 검증 끔"),
    ({"method": "cross", "build": "parallel", "plan": {"model": "model-plain", "thinking": ""}},
     "교차개발(병렬모델구현) · 계획 model-plain (추론 없음) · 구현 model-example (medium) · 검증 model-example-2 (high)"),
    ({"method": "solo"},
     "단독개발 · 계획 model-example (high) · 쓰지 않음: 구현 model-example (medium), 검증 model-example-2 (high)"),
])
def test_labels_are_readable(change, label):
    assert ROW.show(SAVED) == SAVED_LABEL and ROW.show(None) == "알 수 없음"
    assert ROW.show(SAVED | change) == label


@async_test
async def test_without_the_studio_it_is_refused(hermes_home):
    async with room(hermes_home) as r:
        r.ctx.service.dev_defaults = None
        with pytest.raises(Refused) as caught:
            await r.set({"method": "solo"})
        assert "AI 개발실이 아직 준비되지 않아" in str(caught.value)
        assert (await r.line())["value_label"] == "알 수 없음"


# -- 바꾸기와 되돌리기 ----------------------------------------------------------------------------------------------------
@async_test
async def test_one_item_is_applied_at_once_and_undone(hermes_home):
    async with room(hermes_home) as r:
        result = await r.set({"implement": {"thinking": "high"}})
        after = SAVED | {"implement": CLAUDE | {"thinking": "high"}}
        assert result == {
            "change_id": result["change_id"], "key": KEY, "label": "개발 기본값", "target": "", "state": "applied", "before": SAVED_LABEL,
            "after": "병렬개발 · 계획 model-example (high) · 구현 model-example (high) · 검증 model-example-2 (high)"}
        assert r.defaults.get() == {"values": after, "revision": 1}
        change, = (await r.undo(result["change_id"]))["changes"]
        assert change["state"] == "undone" and r.defaults.get() == {"values": SAVED, "revision": 2}


@async_test
async def test_several_items_change_together_and_go_back_together(hermes_home):
    async with room(hermes_home) as r:
        change = {"method": "cross", "build": "single", "implement": CODEX, "review": None}
        result = await r.set(change)
        assert result["state"] == "applied" and r.defaults.get()["values"] == SAVED | change
        assert (await r.set(change, origin="msg_2"))["state"] == "same" and r.defaults.get()["revision"] == 1
        await r.undo(result["change_id"])
        assert r.defaults.get()["values"] == SAVED


@async_test
async def test_undo_stops_when_the_old_model_is_gone_or_the_value_moved(hermes_home):
    async with room(hermes_home) as r:
        result = await r.set({"review": {"model": "other"}})
        r.lists.drop("codex", "model-example-2")
        change, = (await r.undo(result["change_id"]))["changes"]
        assert (change["state"], change["note"]) == ("applied", "model-example-2 모델은 지금 쓸 수 있는 목록에 없습니다.")
        assert r.defaults.get()["revision"] == 1 and change["can_undo"] is True
        await asyncio.to_thread(r.defaults.put, {"plan": {"model": "model-example", "thinking": "low"}})  # 앱에서 다른 항목을 바꿨다
        assert (await r.undo(result["change_id"], 409))["error"]["code"] == "setting_conflict"
        assert r.defaults.get()["revision"] == 2


@async_test
async def test_a_change_from_the_app_during_the_check_is_kept(hermes_home):
    """이름을 찾는 사이 앱에서 다른 항목을 바꿔도 둘 다 남는다. 저장 직전의 검사 중이면 앱의 값을 덮지 않고 까닭을 알린다."""
    async with room(hermes_home) as r:
        app = DevDefaults(r.ctx.service.store, Lists())

        def meanwhile(change: dict, at: int):
            reads = []

            def models(provider: str) -> list[dict]:
                reads.append(provider)
                if len(reads) == at:
                    app.put(change)
                return r.lists(provider)
            return models

        r.defaults.models = meanwhile({"review": None}, 1)
        assert (await r.set({"plan": {"thinking": "low"}}))["state"] == "applied"
        kept = SAVED | {"plan": {"model": "model-example", "thinking": "low"}, "review": None}
        assert r.defaults.get() == {"values": kept, "revision": 2}

        r.defaults.models = meanwhile({"review": CODEX}, 2)  # 검증을 껐으니 찾을 때 한 번, 저장할 때 한 번 읽는다
        result = await r.set({"plan": {"thinking": "medium"}}, origin="msg_2")
        assert result["state"] != "applied" and result["note"] == "기본값이 그사이 바뀌었습니다. 다시 확인하세요."
        assert r.defaults.get() == {"values": kept | {"review": CODEX}, "revision": 3}


# -- 모델 이름 찾기 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("change,item,saved", [
    ({"plan": {"model": "MODEL-EXAMPLE"}}, "plan", {"model": "model-example", "thinking": "high"}),     # 같은 id가 먼저다
    ({"plan": {"model": "example one", "thinking": "low"}}, "plan", {"model": "model-example", "thinking": "low"}),
    ({"implement": {"model": "Mini", "thinking": "low"}}, "implement", CLAUDE | {"model": "model-example-mini", "thinking": "low"}),
    ({"review": {"model": "other"}}, "review", CODEX | {"model": "model-other"}),                       # 추론은 지금 값 그대로
    ({"review": {"model": "one"}}, "review", CLAUDE | {"thinking": "high"}),                            # 다른 제공자에만 있다
    ({"review": {"provider": "claude", "model": "mini", "thinking": "low"}}, "review",
     CLAUDE | {"model": "model-example-mini", "thinking": "low"}),
    ({"method": "cross", "build": "single", "implement": {"model": "two"}}, "implement", CODEX | {"thinking": "medium"}),
], ids=str)
@async_test
async def test_a_model_is_found_by_part_of_its_name(hermes_home, change, item, saved):
    async with room(hermes_home) as r:
        assert (await r.set(change))["state"] in ("applied", "same")
        assert r.defaults.get()["values"][item] == saved


@async_test
async def test_a_review_that_was_off_needs_every_part(hermes_home):
    async with room(hermes_home) as r:
        r.defaults.put({"review": None})
        assert "thinking" in await r.refused({"review": {"model": "two"}})
        await r.set({"review": {"model": "two", "thinking": "high"}})
        assert r.defaults.get()["values"]["review"] == CODEX


@pytest.mark.parametrize("change,told", [
    ({"plan": {"model": "model-ex"}}, ("model-example", "model-example-mini")),                         # 여럿이면 후보
    ({"plan": {"model": "missing"}}, ("missing 모델은 지금 쓸 수 있는 목록에 없습니다.",)),
    ({"plan": {"model": "two"}}, ("two 모델은 지금 쓸 수 있는 목록에 없습니다.",)),                      # 계획은 Claude만
    ({"implement": {"provider": "claude", "model": "two"}}, ("two 모델은 지금 쓸 수 있는 목록에 없습니다.",)),
    ({"implement": {"model": "mini"}}, ("model-example-mini", "low")),                                  # 지금 추론(medium)을 지원하지 않는다
    ({"implement": {"model": "two"}}, ("병렬개발",)),
    ({"method": "cross"}, ("single", "parallel")),
    ({"plan": {"model": " "}}, ("계획",)), ({"plan": {"model": 3}}, ("계획",)), ({"review": {"provider": "other"}}, ("claude", "codex")),
    ("solo", ("method",)), ({"stage": 1}, ("method",)),
], ids=str)
@async_test
async def test_what_cannot_be_used_is_refused_with_a_reason(hermes_home, change, told):
    async with room(hermes_home) as r:
        reason = await r.refused(change)
        assert all(part in reason for part in told), reason


@pytest.mark.parametrize("why", UNREADABLE)
@async_test
async def test_an_unreadable_list_changes_nothing(hermes_home, why):
    async with room(hermes_home) as r:
        r.lists.by_provider["claude"] = UNREADABLE[why]
        assert await r.refused({"plan": {"model": "one"}}) and await r.refused({"review": None})


# -- 표 ------------------------------------------------------------------------------------------------------------------
def test_there_is_one_line_without_a_card():
    assert (ROW.key, ROW.area, ROW.needs, ROW.items) == (KEY, "studio", (), None)
    assert ROW.card(SAVED, SAVED | {"method": "solo"}) is False and ROW.undo(SAVED, SAVED | {"method": "solo"}) is True


@async_test
async def test_the_lists_are_read_once_per_provider_to_find_a_name(hermes_home):
    async with room(hermes_home) as r:
        await ROW.parse(r.ctx, At(), {"plan": {"model": "one"}, "review": {"model": "two"}})
        assert sorted(r.lists.reads) == ["claude", "codex"]
