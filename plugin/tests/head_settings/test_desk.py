"""설정 창구(`desk.py`)의 바로 적용, 카드, 되돌리기, 맥 앱 줄(계약 1.9.1절 **설정 다루기**, 6절 **헤드가 바꾸는 설정**).

설정 줄은 메모리에 값을 두는 가짜이고 맥 앱 쪽(`AppSync`)도 같은 서명의 가짜다. 서버 조립, 저장, 이벤트, HTTP 경로는 실제 것을 쓴다.
"""

from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from dataclasses import replace
from typing import Any

import pytest
from harness import async_test, wait_for

from hejo_app import errors
from hejo_app.head.types import Refused
from hejo_app.head_settings import desk as desk_module
from hejo_app.head_settings.app_sync import Settled
from hejo_app.head_settings.desk import SettingsDesk
from hejo_app.head_settings.row import UNKNOWN, At, Row, on_off

from .conftest import HEAD, settings_env

VIEW_KEYS = {"id", "card_id", "key", "label", "target_label", "before_label", "after_label", "area", "state", "can_undo", "created_at",
             "resolved_at"}


class FakeApp:
    """`AppSync`의 서명 그대로인 대역. 바라는 값을 적어 두고, 시험이 정한 결과를 `put`·`tick`에서 돌려준다."""

    def __init__(self) -> None:
        self.values: dict[str, Any] = {}
        self.wants: list[dict[str, Any]] = []
        self.dropped: list[str] = []
        self.settled: list[Settled] = []
        self.opens: list[tuple[str, str]] = []
        self.opened = True
        self.macs = 1

    def value(self, key: str) -> Any:
        return self.values.get(key, UNKNOWN)

    def known_macs(self) -> int:
        return self.macs

    def want(self, key: str, value: Any, *, change_id: str, undo: bool = False, device_id: str | None = None) -> int:
        self.wants.append({"key": key, "value": value, "change_id": change_id, "undo": undo, "device_id": device_id})
        return len(self.wants)

    def drop(self, change_id: str) -> None:
        self.dropped.append(change_id)

    async def open(self, screen: str, topic_id: str, announce=None) -> bool:
        self.opens.append((screen, topic_id))
        if announce is not None:
            announce()
        await asyncio.sleep(0)
        if self.opened:
            self.opens.clear()
        return self.opened

    def open_topics(self) -> list[str]:
        return [topic for _screen, topic in self.opens]

    def get(self, device_id: str | None) -> dict[str, Any]:
        return {"revision": len(self.wants), "values": {}, "device": device_id}

    def _take(self) -> list[Settled]:
        taken, self.settled = self.settled, []
        return taken

    def put(self, body: Any) -> tuple[dict[str, Any], list[Settled]]:
        return {"revision": len(self.wants), "values": {}}, self._take()

    def tick(self) -> list[Settled]:
        return self._take()


class World:
    """창구 하나와 가짜 설정 값들. `values`의 키는 (줄 key, 대상)이다."""

    def __init__(self, env, ctx) -> None:
        self.env, self.topic, self.service = env, ctx.head_topic_id, ctx.service
        self.values: dict[tuple[str, At], Any] = {}
        self.writes: list[tuple[str, Any, bool]] = []
        self.on_write: dict[str, Any] = {}   # key → 쓰기 대신 부를 함수(world, at, value, confirmed)
        self.read_errors: set[str] = set()
        self.reads: list[str] = []
        self.events: list[dict[str, Any]] = []
        self.app = FakeApp()
        self.desk = self.build()
        emit = self.service.bus.emit

        def record(kind: str, data: dict[str, Any], **kwargs: Any) -> str:
            if kind == "topic.updated":
                self.events.append(data)
            return emit(kind, data, **kwargs)

        self.service.bus.emit = record

    def build(self) -> SettingsDesk:
        """창구를 새로 만든다(서버가 다시 시작된 것과 같다: 메모리의 상태는 사라지고 표만 남는다)."""
        desk = SettingsDesk(self.service, rows=self.rows())
        desk.app = self.app
        self.service.head_settings = self.desk = desk
        views = self.service.views
        views.setting_changes, views.setting_marks, views.setting_waits = desk.message_changes, desk.topic_marks, desk.waiting_topics
        return desk

    # -- 설정 줄 --------------------------------------------------------------------------------------------------------
    def row(self, key: str, label: str, area: str, default: Any, **extra: Any) -> Row:
        async def read(_ctx, at: At) -> Any:
            self.reads.append(key)
            if key in self.read_errors:
                raise RuntimeError("읽기 실패 /private/secret")
            return self.values.get((key, at), default)

        async def write(_ctx, at: At, value: Any, confirmed: bool) -> None:
            self.writes.append((key, value, confirmed))
            if key in self.on_write:
                await self.on_write[key](at, value, confirmed)
            else:
                self.values[(key, at)] = value

        async def choices(_ctx, _at: At) -> Any:
            return extra_choices

        extra_choices = extra.pop("options", ["a", "b", "c"])
        return Row(**{"key": key, "label": label, "area": area, "read": read, "write": write, "choices": choices, "show": str, **extra})

    def rows(self) -> tuple[Row, ...]:
        async def parse_tone(_ctx, _at, value: Any) -> str:
            if not isinstance(value, str) or not value.strip():
                raise Refused("말투는 글이어야 합니다.")
            return value.strip()

        async def tools(_ctx, at: At) -> dict[str, tuple[str, Any]]:
            return {item: (name, self.values.get(("agent.tool", replace(at, item=item)), False))
                    for item, name in (("web", "web"), ("t1", "메모장"))}

        async def nobody(_ctx, _at) -> dict[str, tuple[str, Any]]:
            return {}

        async def parse_hire(_ctx, at: At, value: Any) -> Any:
            if ("agent.hire", at) in self.values:
                raise Refused("같은 이름의 직원이 이미 있어요.")
            return value

        async def app_read(ctx, _at) -> Any:
            return ctx.app.value("app.size")

        async def unknown(_ctx, _at) -> Any:
            return UNKNOWN

        async def head_read(ctx, _at) -> Any:
            return ctx.service.head.mem.state().profile or None

        async def head_write(ctx, _at, value: Any, _confirmed: bool) -> None:
            self.writes.append(("head.profile", value, _confirmed))
            await ctx.service.head_desk.put({"profile": value or "", "revision": ctx.service.head.mem.state().revision})

        async def topic_read(ctx, at: At) -> Any:
            return "있음" if ctx.service.store.one("SELECT 1 FROM topics WHERE id = ?", (at.topic_id,)) else None

        async def topic_delete(_ctx, at: At, _value: Any, confirmed: bool) -> None:
            self.writes.append(("topic.delete", None, confirmed))
            await self.env.ok(await self.env.delete(f"/topics/{at.topic_id}"))

        async def nothing(_ctx, _at, _value: Any) -> None:
            return None

        always = lambda before, after: True  # noqa: E731
        never = lambda before, after: False  # noqa: E731
        return (
            self.row("agent.tone", "말투", "agent", "a", needs=("agent",), parse=parse_tone),
            self.row("agent.model", "모델", "agent", "a", needs=("agent",)),
            self.row("agent.guard", "승인 방식", "agent", "manual", needs=("agent",), card=always, options=["manual", "off"]),
            self.row("agent.tool", "도구 켜기·끄기", "agent", False, needs=("agent",), show=on_off, items=tools, options="켬 또는 끔",
                     card=lambda before, after: after is not False),
            self.row("agent.hire", "새 직원 고용", "agent", None, items=nobody, parse=parse_hire, card=always, undo=never,
                     options="역할"),
            self.row("project.note", "안내", "project", "a", needs=("project",)),
            self.row("project.make", "새 프로젝트", "project", None, same=lambda now, after: now is not None and now["name"] == after["name"],
                     undo=never),
            self.row("topic.note", "주제 안내", "topic", "a", needs=("topic",)),
            Row(key="topic.delete", label="주제 삭제", area="topic", needs=("topic",), read=topic_read, write=topic_delete, parse=nothing,
                choices=self.row("x", "x", "topic", None).choices, show=lambda v: v or "삭제", card=always, undo=never, last=True),
            Row(key="head.profile", label="헤드", area="head", read=head_read, write=head_write, show=lambda v: v or "없음",
                choices=self.row("x", "x", "head", None).choices, card=always, last=True),
            self.row("app.size", "글자 크기", "app", None, read=app_read, write=None, options=[13.5, 15, 17]),
            self.row("app.sign_out", "로그아웃", "app", None, read=unknown, write=None, mac_only=True, options="true"),
        )

    # -- 부르기 ---------------------------------------------------------------------------------------------------------
    async def set(self, key: str, value: Any, *, delivery: str = "dlv_1", origin: str = "msg_1", topic: str | None = None,
                  head: str = HEAD, **target: Any) -> dict[str, Any]:
        """헤드 도구처럼 다른 스레드에서 부른다."""
        return await asyncio.to_thread(self.desk.set, head_profile=head, topic_id=topic or self.topic, delivery_id=delivery,
                                       origin_key=origin, key=key, value=value, **target)

    async def list(self, **query: Any) -> dict[str, dict[str, Any]]:
        lines = await asyncio.to_thread(self.desk.list, topic_id=self.topic, **query)
        return {line["key"]: line for line in lines}

    async def card(self, card_id: str, action: str = "apply", status: int = 200, **body: Any) -> dict[str, Any]:
        return await self.env.ok(await self.env.post(f"/head/setting-cards/{card_id}", {"action": action, **body}), status)

    async def undo(self, change_id: str, status: int = 200) -> dict[str, Any]:
        return await self.env.ok(await self.env.post(f"/head/setting-changes/{change_id}", {"action": "undo"}), status)

    async def settle(self, *settled: Settled) -> None:
        """맥이 결과를 보고한다."""
        self.app.settled = list(settled)
        await self.env.ok(await self.env.put("/app-settings", {}))

    def change(self, change_id: str, delivery: str = "dlv_1") -> dict[str, Any]:
        """헤드 답에 붙는 줄."""
        return next(c for c in self.desk.message_changes(delivery) if c["id"] == change_id)

    def states(self, delivery: str = "dlv_1") -> list[str]:
        return [c["state"] for c in self.desk.message_changes(delivery)]

    def value(self, key: str, at: At = At(profile=HEAD)) -> Any:
        return self.values.get((key, at))

    def card_id(self, delivery: str = "dlv_1") -> str:
        ids = {c["card_id"] for c in self.desk.message_changes(delivery) if c["card_id"]}
        assert len(ids) == 1, ids
        return ids.pop()

    async def card_topics(self) -> list[str]:
        return [c["topic_id"] for c in (await self.env.ok(await self.env.get("/pending")))["card_topics"]]

    async def new_topic(self, title: str = "다른 주제") -> str:
        project = self.service.store.scalar("SELECT project_id FROM topics WHERE id = ?", (self.topic,))
        return (await self.env.ok(await self.env.post(f"/projects/{project}/topics", {"title": title}), 201))["id"]


@asynccontextmanager
async def world_env(home):
    async with settings_env(home) as (env, ctx):
        yield World(env, ctx)


def error(response: dict[str, Any]) -> str:
    return response["error"]["code"]


# -- 바로 적용 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_direct_setting_is_applied_and_recorded(hermes_home):
    async with world_env(hermes_home) as world:
        result = await world.set("agent.tone", " b ", profile="atlas")
        name = (await world.service._known_profile("atlas")).display_name
        assert result == {"change_id": result["change_id"], "key": "agent.tone", "label": "말투", "target": name,
                          "before": "a", "after": "b", "state": "applied"}
        assert world.value("agent.tone", At(profile="atlas")) == "b" and world.writes == [("agent.tone", "b", False)]
        view = world.change(result["change_id"])
        assert set(view) == VIEW_KEYS and result["change_id"].startswith("set_")
        assert (view["area"], view["state"], view["can_undo"], view["card_id"]) == ("server", "applied", True, None)
        assert view["target_label"] == name and view["resolved_at"]
        assert world.events == []  # 답이 끝날 때 message.completed에 실린다


@async_test
async def test_same_value_does_nothing(hermes_home):
    async with world_env(hermes_home) as world:
        result = await world.set("agent.tone", "a")
        assert (result["state"], result["change_id"], result["before"], result["after"]) == ("same", None, "a", "a")
        assert world.writes == [] and world.desk.message_changes("dlv_1") == []


@async_test
async def test_targets_default_to_the_head_and_the_current_topic(hermes_home):
    async with world_env(hermes_home) as world:
        project = world.service.store.scalar("SELECT project_id FROM topics WHERE id = ?", (world.topic,))
        other = await world.new_topic()
        await world.set("agent.tone", "b")
        assert (await world.set("project.note", "b"))["target"] == "프로젝트"
        assert (await world.set("topic.note", "b"))["target"] == "설정 바꾸기"
        assert (await world.set("topic.note", "c", target_topic_id=other))["target"] == "다른 주제"
        assert set(world.values) == {("agent.tone", At(profile=HEAD)), ("project.note", At(project_id=project)),
                                     ("topic.note", At(topic_id=world.topic)), ("topic.note", At(topic_id=other))}


@async_test
async def test_unusable_requests_are_refused_without_a_record(hermes_home):
    async with world_env(hermes_home) as world:
        await world.env.ok(await world.env.put("/head", {
            "profile": HEAD, "memory_profile": "nova", "revision": world.service.head.mem.state().revision}))
        for key, value, target in (("agent.none", "b", {}), ("agent.tone/web", "b", {}), ("agent.tool", True, {}), (None, "b", {}),
                                   ("agent.tone", 3, {}), ("agent.tone", "b", {"profile": "ghost"}),
                                   ("agent.tone", "b", {"profile": "nova"}),  # 정리 담당은 없는 직원과 같다
                                   ("project.note", "b", {"project_id": "proj_none"}),
                                   ("topic.note", "b", {"target_topic_id": "topic_none"})):
            with pytest.raises(Refused) as refused:
                await world.set(key, value, **target)
            assert "proj_none" not in str(refused.value) and "topic_none" not in str(refused.value)
        with pytest.raises(Refused):
            await world.set("agent.tone", "b", head="atlas")  # 부탁받은 헤드가 지금 헤드가 아니다
        with pytest.raises(Refused):
            await world.set("agent.tone", "b", topic="topic_none")
        world.read_errors.add("agent.tone")
        with pytest.raises(Refused) as refused:
            await world.set("agent.tone", "b")
        assert "secret" not in str(refused.value)
        assert world.writes == [] and world.desk.message_changes("dlv_1") == []


@async_test
async def test_a_secret_topic_is_refused_like_a_topic_that_does_not_exist(hermes_home):
    async with world_env(hermes_home) as world:
        hidden = await world.new_topic()
        world.service.store.run("UPDATE topics SET secret = 1 WHERE id = ?", (hidden,))
        said = []
        for target in (hidden, "topic_none"):
            with pytest.raises(Refused) as refused:
                await world.set("topic.note", "b", target_topic_id=target)
            said.append(str(refused.value))
        assert said[0] == said[1] and world.writes == []


@async_test
async def test_result_follows_the_value_read_back(hermes_home, caplog):
    """쓰기가 예외로 끝나도 다시 읽은 값으로 정한다: 새 값이면 applied, 이전 값이면 failed, 모르면 unconfirmed."""
    async with world_env(hermes_home) as world:
        async def half(at, value, _confirmed):
            world.values[("agent.tone", at)] = value
            raise RuntimeError("/private/secret")

        async def reject(_at, _value, _confirmed):
            raise errors.ApiError(409, "role_conflict", "이 직원은 바꿀 수 없습니다.", {"path": "/private/secret"})

        async def crash(_at, _value, _confirmed):
            raise RuntimeError("/private/secret")

        async def silent(_at, _value, _confirmed):
            return None

        async def other(at, _value, _confirmed):
            world.values[("agent.tone", at)] = "z"

        async def blind(at, value, _confirmed):
            world.values[("agent.tone", at)] = value
            world.read_errors.add("agent.tone")

        results = {}
        for number, (name, write) in enumerate((("half", half), ("reject", reject), ("crash", crash), ("silent", silent),
                                                ("other", other), ("blind", blind))):
            world.values.clear()
            world.on_write["agent.tone"] = write
            results[name] = await world.set("agent.tone", "b", origin=f"msg_{number}")
        assert {name: r["state"] for name, r in results.items()} == {
            "half": "applied", "reject": "failed", "crash": "failed", "silent": "failed", "other": "unconfirmed", "blind": "unconfirmed"}
        assert results["reject"]["note"] == "이 직원은 바꿀 수 없습니다."
        assert all("secret" not in str(r) for r in results.values()) and "secret" not in caplog.text
        assert len(world.writes) == 6  # 자동으로 다시 쓰지 않는다
        assert not any(c["can_undo"] for c in world.desk.message_changes("dlv_1") if c["state"] != "applied")


@async_test
async def test_row_decides_whether_the_value_was_reached(hermes_home):
    """만들기 줄: 다시 읽은 값에는 더 많은 필드가 있어도 `Row.same`이 같다고 하면 적용이다."""
    async with world_env(hermes_home) as world:
        async def make(at, value, _confirmed):
            world.values[("project.make", at)] = {**value, "lead": "atlas"}

        world.on_write["project.make"] = make
        assert (await world.set("project.make", {"name": "새 일"}))["state"] == "applied"


@async_test
async def test_retry_returns_the_first_change_and_follows_the_delivery(hermes_home):
    async with world_env(hermes_home) as world:
        first = await world.set("agent.tone", "b")
        card = await world.set("agent.guard", "off")
        world.values[("agent.tone", At(profile=HEAD))] = "a"  # 그 뒤에 값이 바뀌었어도 같은 부탁은 다시 적용하지 않는다
        again = await world.set("agent.tone", "b", delivery="dlv_2")
        assert again == first and len(world.writes) == 1
        other = await world.set("agent.tool/web", True, delivery="dlv_2")
        assert (await world.set("agent.guard", "off", delivery="dlv_2"))["change_id"] == card["change_id"]
        assert world.desk.message_changes("dlv_1") == []
        assert [c["id"] for c in world.desk.message_changes("dlv_2")] == [first["change_id"], card["change_id"], other["change_id"]]
        assert world.card_id("dlv_2")  # 옮겨 온 줄도 한 카드에 묶인다
        assert (await world.set("agent.tone", "b", origin="msg_2"))["change_id"] != first["change_id"]


@async_test
async def test_going_back_to_a_value_in_one_message_is_not_reported_as_applied(hermes_home):
    """한 글에서 b → c → b: 처음 줄을 그대로 돌려주면 값은 c인데 b로 바꿨다고 말하게 된다."""
    async with world_env(hermes_home) as world:
        first = await world.set("agent.tone", "b")
        assert (await world.set("agent.tone", "c"))["state"] == "applied"
        with pytest.raises(Refused, match="다시 바꿨습니다"):
            await world.set("agent.tone", "b")
        assert world.value("agent.tone") == "c" and len(world.writes) == 2
        assert (await world.set("agent.tone", "b", origin="msg_2"))["change_id"] != first["change_id"]  # 사용자가 다시 말하면 된다


@async_test
async def test_retry_of_a_finished_hire_is_not_reported_as_a_refusal(hermes_home):
    """고용한 뒤에는 같은 값이 거절된다. 재시도 확인이 값 검사보다 먼저다."""
    async with world_env(hermes_home) as world:
        first = await world.set("agent.hire/zoe", {"template": "writer"})
        assert first["state"] == "waiting" and first["label"] == "새 직원 고용: zoe"  # 목록에 없는 새 이름
        done = await world.card(world.card_id())
        assert (done["changes"][0]["state"], done["changes"][0]["can_undo"]) == ("applied", False)
        again = await world.set("agent.hire/zoe", {"template": "writer"})
        assert (again["change_id"], again["state"]) == (first["change_id"], "applied")
        assert len(world.writes) == 1


@async_test
async def test_slow_write_is_unconfirmed_until_it_finishes(hermes_home, monkeypatch):
    async with world_env(hermes_home) as world:
        monkeypatch.setattr(desk_module, "HEAD_SETTING_TIMEOUT_SECONDS", 0.1)
        gate = asyncio.Event()

        async def slow(at, value, _confirmed):
            await gate.wait()
            world.values[("agent.tone", at)] = value

        world.on_write["agent.tone"] = slow
        result = await world.set("agent.tone", "b")
        assert result["state"] == "unconfirmed" and world.states() == ["unconfirmed"]
        with pytest.raises(Refused):  # 앞의 일이 잠금을 쥐고 있는 동안 기다리다 그만둔 부탁은 나중에도 적용되지 않는다
            await world.set("agent.model", "b", origin="msg_2")
        gate.set()
        await wait_for(lambda: world.states() == ["applied"])
        await wait_for(lambda: len(world.events) == 1)
        async with world.desk._lock:
            pass
        assert world.change(result["change_id"])["can_undo"] is True
        assert world.value("agent.model") is None and [w[0] for w in world.writes] == ["agent.tone"]


@async_test
async def test_tools_are_refused_without_the_server_loop(hermes_home):
    async with world_env(hermes_home) as world:
        loop, world.service.head_desk.loop = world.service.head_desk.loop, None
        with pytest.raises(Refused):
            await world.set("agent.tone", "b")
        with pytest.raises(Refused):
            await world.list()
        world.service.head_desk.loop = loop
        with pytest.raises(Refused):  # 서버의 이벤트 루프 안에서 부르면 자기를 기다리게 된다
            world.desk.open(screen="vault", topic_id=world.topic, origin_key="msg_1")
        assert world.writes == [] and world.app.opens == []


# -- 카드 ---------------------------------------------------------------------------------------------------------------
@async_test
async def test_card_setting_changes_only_after_the_press(hermes_home):
    async with world_env(hermes_home) as world:
        result = await world.set("agent.guard", "off")
        assert result["state"] == "waiting" and world.writes == []
        view = world.change(result["change_id"])
        assert view["card_id"].startswith("scd_") and view["can_undo"] is False and view["resolved_at"] is None
        assert await world.card_topics() == [world.topic]
        assert [e["topic"]["setting_waiting"] for e in world.events] == [True]
        assert {k: world.events[0][k] for k in ("reason", "takeoff")} == {"reason": "status", "takeoff": False}

        done = await world.card(view["card_id"])
        assert [(c["state"], c["can_undo"], c["card_id"]) for c in done["changes"]] == [("applied", True, view["card_id"])]
        assert done["topic"]["id"] == world.topic and "setting_waiting" not in done["topic"]
        assert world.writes == [("agent.guard", "off", True)]
        assert await world.card_topics() == [] and len(world.events) == 2 and "setting_waiting" not in world.events[1]["topic"]


@async_test
async def test_deny_changes_nothing(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        card_id = world.card_id()
        done = await world.card(card_id, "deny")
        assert [c["state"] for c in done["changes"]] == ["denied"]
        assert [c["state"] for c in (await world.card(card_id))["changes"]] == ["denied"]  # 이미 처리된 카드
        assert world.writes == [] and await world.card_topics() == [] and len(world.events) == 2


@async_test
async def test_expired_card_is_not_applied(hermes_home):
    """주기 작업이 아직 닫지 않은 카드도 누를 때 만료를 다시 본다."""
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        world.env.clock.advance(24 * 3600)
        done = await world.card(world.card_id())
        assert [c["state"] for c in done["changes"]] == ["expired"] and world.writes == []


@async_test
async def test_card_is_stale_when_the_value_moved(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        world.values[("agent.guard", At(profile=HEAD))] = "smart"
        done = await world.card(world.card_id())
        assert [c["state"] for c in done["changes"]] == ["stale"]
        assert world.writes == [] and world.value("agent.guard") == "smart"


@async_test
async def test_card_is_not_applied_when_the_value_cannot_be_read(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        world.read_errors.add("agent.guard")
        done = await world.card(world.card_id())
        assert done["changes"][0]["state"] == "failed" and "secret" not in str(done) and world.writes == []


@async_test
async def test_pressing_twice_applies_once(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        card_id = world.card_id()

        async def slow(at, value, _confirmed):
            await asyncio.sleep(0.02)
            world.values[("agent.guard", at)] = value

        world.on_write["agent.guard"] = slow
        both = await asyncio.gather(world.card(card_id), world.card(card_id))
        assert [r["changes"][0]["state"] for r in both] == ["applied", "applied"] and len(world.writes) == 1
        world.values[("agent.guard", At(profile=HEAD))] = "manual"
        assert (await world.card(card_id))["changes"][0]["state"] == "applied"  # 나중에 다시 눌러도 다시 쓰지 않는다
        assert len(world.writes) == 1


@async_test
async def test_one_card_keeps_a_result_per_line(hermes_home):
    """한 답의 카드 줄은 한 카드다. 하나가 실패해도 나머지는 적용하고, `last` 줄은 먼저 부탁했어도 맨 뒤다."""
    async with world_env(hermes_home) as world:
        async def reject(_at, _value, _confirmed):
            raise errors.ApiError(502, "hermes_error", "Hermes가 거절했습니다.")

        world.on_write["agent.guard"] = reject
        other = await world.new_topic()
        for key, value, target in (("topic.delete", True, {"target_topic_id": other}), ("agent.guard", "off", {}),
                                   ("agent.tool/t1", True, {"profile": "atlas"})):
            await world.set(key, value, **target)
        done = await world.card(world.card_id())
        assert [(c["key"], c["state"]) for c in done["changes"]] == [
            ("topic.delete", "applied"), ("agent.guard", "failed"), ("agent.tool/t1", "applied")]
        assert done["changes"][1]["note"] == "Hermes가 거절했습니다." and done["changes"][2]["label"] == "도구 켜기·끄기: 메모장"
        assert [w[0] for w in world.writes] == ["agent.guard", "agent.tool", "topic.delete"]


@async_test
async def test_only_applies_the_picked_lines(hermes_home):
    async with world_env(hermes_home) as world:
        guard = await world.set("agent.guard", "off")
        await world.set("agent.tool/web", True)
        card_id = world.card_id()
        bad = await world.card(card_id, only=[guard["change_id"], "set_example_9"], status=400)
        assert error(bad) == "invalid_request" and world.states() == ["waiting", "waiting"]
        done = await world.card(card_id, only=[guard["change_id"]])
        assert [c["state"] for c in done["changes"]] == ["applied", "denied"]
        assert [w[0] for w in world.writes] == ["agent.guard"]


@async_test
async def test_wrong_bodies_and_missing_ids(hermes_home):
    async with world_env(hermes_home) as world:
        change = await world.set("agent.guard", "off")
        card_id = world.card_id()
        for body in ({}, [], {"action": "undo"}, {"action": "apply", "only": "all"}, {"action": "apply", "only": [1]},
                     {"action": "apply", "device_id": ""}, {"action": "apply", "device_id": None}, {"action": "apply", "confirm": True}):
            assert error(await world.env.ok(await world.env.post(f"/head/setting-cards/{card_id}", body), 400)) == "invalid_request"
        assert error(await world.env.ok(
            await world.env.post(f"/head/setting-changes/{change['change_id']}", {"action": "apply"}), 400)) == "invalid_request"
        assert error(await world.card("scd_none", status=404)) == "setting_not_found"
        assert error(await world.undo("set_none", status=404)) == "setting_not_found"
        assert error(await world.undo(change["change_id"], status=409)) == "setting_conflict"
        assert world.writes == [] and world.states() == ["waiting"]


@async_test
async def test_confirmation_asked_by_hermes_becomes_a_card(hermes_home):
    async with world_env(hermes_home) as world:
        async def costly(at, value, confirmed):
            if not confirmed:
                raise errors.confirmation_required("비싼 모델입니다.")
            world.values[("agent.model", at)] = value

        world.on_write["agent.model"] = costly
        result = await world.set("agent.model", "b")
        assert (result["state"], result["note"]) == ("waiting", "비싼 모델입니다.")
        assert world.value("agent.model") is None and await world.card_topics() == [world.topic] and len(world.events) == 1
        done = await world.card(world.card_id())
        assert done["changes"][0]["state"] == "applied" and world.value("agent.model") == "b"
        # 이전 모델도 확인을 요구할 수 있다. 되돌리기는 사용자가 직접 누른 것이라 확인한 것으로 보낸다
        back = await world.undo(result["change_id"])
        assert back["changes"][0]["state"] == "undone" and world.writes[-1] == ("agent.model", "a", True)


@async_test
async def test_new_request_closes_the_old_one(hermes_home):
    async with world_env(hermes_home) as world:
        other = await world.new_topic()
        await world.set("agent.guard", "off")
        await world.set("agent.guard", "smart", delivery="dlv_2", origin="msg_2", topic=other)
        assert world.states("dlv_1") == ["stale"] and world.states("dlv_2") == ["waiting"]
        assert await world.card_topics() == [other]
        assert {e["topic"]["id"] for e in world.events[1:]} == {world.topic, other}
        await world.set("agent.guard", "manual", delivery="dlv_3", origin="msg_3")  # '그대로 두라'는 부탁도 기다리던 카드를 닫는다
        assert world.states("dlv_2") == ["stale"] and await world.card_topics() == []
        assert (await world.card(world.card_id("dlv_2")))["changes"][0]["state"] == "stale" and world.writes == []


# -- 되돌리기 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_undo_restores_the_previous_value(hermes_home):
    async with world_env(hermes_home) as world:
        change = await world.set("agent.tone", "b")
        done = await world.undo(change["change_id"])
        assert [(c["state"], c["can_undo"]) for c in done["changes"]] == [("undone", False)]
        assert done["topic"]["id"] == world.topic and world.value("agent.tone") == "a" and len(world.events) == 1
        assert error(await world.undo(change["change_id"], status=409)) == "setting_conflict"
        assert len(world.writes) == 2


@async_test
async def test_undo_is_refused_after_another_change(hermes_home):
    async with world_env(hermes_home) as world:
        change = await world.set("agent.tone", "b")
        world.values[("agent.tone", At(profile=HEAD))] = "c"
        assert error(await world.undo(change["change_id"], status=409)) == "setting_conflict"
        assert world.value("agent.tone") == "c" and len(world.writes) == 1


@async_test
async def test_failed_undo_keeps_the_change_applied(hermes_home):
    async with world_env(hermes_home) as world:
        change = await world.set("agent.tone", "b")

        async def reject(_at, _value, _confirmed):
            raise errors.ApiError(502, "hermes_error", "Hermes가 거절했습니다.")

        world.on_write["agent.tone"] = reject
        view = (await world.undo(change["change_id"]))["changes"][0]
        assert (view["state"], view["can_undo"], view["note"]) == ("applied", True, "Hermes가 거절했습니다.")


# -- 맥 앱 --------------------------------------------------------------------------------------------------------------
@async_test
async def test_app_setting_is_sent_and_settled_by_the_report(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        result = await world.set("app.size", 17)
        assert (result["state"], result["before"], result["after"]) == ("sent", "15", "17") and "note" not in result
        assert world.app.wants == [{"key": "app.size", "value": 17, "change_id": result["change_id"], "undo": False, "device_id": None}]
        assert world.events[-1]["topic"]["app_request"] is True and "setting_waiting" not in world.events[-1]["topic"]
        assert await world.card_topics() == []

        await world.settle(Settled(result["change_id"], "failed", reason="지금은 바꿀 수 없어요."))
        view = world.change(result["change_id"])
        assert (view["area"], view["state"], view["note"], view["can_undo"]) == ("app", "failed", "지금은 바꿀 수 없어요.", False)
        await world.settle(Settled(result["change_id"], "applied"))  # 다른 맥이 뒤에 성공했다
        view = world.change(result["change_id"])
        assert (view["state"], view["can_undo"]) == ("applied", True) and "note" not in view
        await world.settle(Settled(result["change_id"], "failed"))
        assert world.states() == ["applied"] and len(world.events) == 3


@async_test
async def test_app_undo_waits_for_the_report(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        change_id = (await world.set("app.size", 17))["change_id"]
        await world.settle(Settled(change_id, "applied"))
        world.app.values["app.size"] = 17

        view = (await world.undo(change_id))["changes"][0]
        assert (view["state"], view["can_undo"]) == ("applied", False)
        assert world.app.wants[-1] == {"key": "app.size", "value": 15, "change_id": change_id, "undo": True, "device_id": None}
        assert world.events[-1]["topic"]["app_request"] is True
        assert error(await world.undo(change_id, status=409)) == "setting_conflict"
        await world.settle(Settled(change_id, "failed", undo=True, reason="실패했어요."))
        assert (world.change(change_id)["state"], world.change(change_id)["can_undo"]) == ("applied", True)

        await world.undo(change_id)
        await world.settle(Settled(change_id, "applied", undo=True))
        assert (world.change(change_id)["state"], world.change(change_id)["can_undo"]) == ("undone", False)


@async_test
async def test_app_undo_is_refused_when_the_user_changed_it_again(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        change_id = (await world.set("app.size", 17))["change_id"]
        await world.settle(Settled(change_id, "applied"))
        world.app.values["app.size"] = 13.5
        assert error(await world.undo(change_id, status=409)) == "setting_conflict"
        world.app.values["app.size"] = 17
        await world.set("app.size", 13.5, origin="msg_2")  # 더 새로운 값이 가고 있다
        assert error(await world.undo(change_id, status=409)) == "setting_conflict"
        assert [w["value"] for w in world.app.wants] == [17, 13.5]


@async_test
async def test_unknown_previous_app_value_cannot_be_undone(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.macs = 0
        result = await world.set("app.size", 17)
        assert (result["state"], result["before"], result["note"]) == ("sent", "알 수 없음", "맥 앱이 연결되면 바꿔요.")
        await world.settle(Settled(result["change_id"], "applied"))
        view = world.change(result["change_id"])
        assert (view["state"], view["before_label"], view["can_undo"]) == ("applied", "알 수 없음", False) and "note" not in view
        assert error(await world.undo(result["change_id"], status=409)) == "setting_conflict"


@async_test
async def test_new_app_request_replaces_the_one_on_its_way(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        first = await world.set("app.size", 17)
        # 맥이 아직 15를 보고하고 있어도 17이 가고 있으므로 '그대로'가 아니라 새 요청으로 덮는다
        second = await world.set("app.size", 15, origin="msg_2")
        assert world.states() == ["stale", "sent"] and world.app.dropped == [first["change_id"]]
        await world.settle(Settled(first["change_id"], "applied"))
        assert world.states() == ["stale", "sent"]
        await world.settle(Settled(second["change_id"], "applied"))
        world.app.values["app.size"] = 15
        assert (await world.set("app.size", 15, origin="msg_3"))["state"] == "same"


@async_test
async def test_mac_only_runs_only_on_the_pressed_mac(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        out = await world.set("app.sign_out", True)
        assert out["state"] == "waiting" and world.change(out["change_id"])["mac_only"] is True and world.app.wants == []
        card_id = world.card_id()
        web = await world.card(card_id)  # 웹앱에는 device_id가 없다
        assert [c["state"] for c in web["changes"]] == ["applied", "waiting"] and world.app.wants == []
        assert web["topic"]["setting_waiting"] is True
        mac = await world.card(card_id, device_id="mac-1")
        assert [c["state"] for c in mac["changes"]] == ["applied", "sent"] and len(world.writes) == 1
        assert [(w["key"], w["device_id"]) for w in world.app.wants] == [("app.sign_out", "mac-1")]
        await world.card(card_id, device_id="mac-1")
        assert len(world.app.wants) == 1
        await world.settle(Settled(out["change_id"], "applied"))
        view = world.change(out["change_id"])
        assert (view["state"], view["can_undo"]) == ("applied", False)


# -- 목록과 화면 열기 ---------------------------------------------------------------------------------------------------
@async_test
async def test_list_shows_every_row_even_when_one_fails(hermes_home):
    async with world_env(hermes_home) as world:
        name = (await world.service._known_profile("atlas")).display_name
        world.read_errors.add("agent.model")
        world.values[("agent.tool", At(profile="atlas", item="web"))] = True
        world.app.values["app.size"] = 15
        lines = await world.list(profile="atlas")
        assert set(lines) == set(world.desk.rows)
        assert lines["agent.tone"] == {"key": "agent.tone", "label": "말투", "area": "agent", "target": name, "value": "a",
                                       "value_label": "a", "choices": ["a", "b", "c"], "card": False}
        assert (lines["agent.model"]["value"], lines["agent.model"]["value_label"]) == (None, "알 수 없음")
        assert lines["agent.tool"]["items"] == [{"item": "web", "value": True, "value_label": "켬"},
                                                {"item": "t1", "label": "메모장", "value": False, "value_label": "끔"}]
        assert "value" not in lines["agent.tool"] and "agent.tool" not in world.reads  # 항목마다 다시 읽지 않는다
        assert lines["agent.hire"]["items"] == []
        assert {k: lines[k]["card"] for k in ("agent.guard", "agent.tool", "agent.hire", "app.size", "app.sign_out")} == {
            "agent.guard": True, "agent.tool": True, "agent.hire": True, "app.size": False, "app.sign_out": True}
        assert "target" not in lines["app.size"] and lines["topic.note"]["target"] == "설정 바꾸기"
        for item in ("web", "t1"):
            world.values[("agent.tool", At(profile="atlas", item=item))] = True
        assert (await world.list(area="agent", profile="atlas"))["agent.tool"]["card"] is False  # 끄기만 남았다
        assert set(await world.list(area="project")) == {"project.note", "project.make"}
        for query in ({"area": "nope"}, {"profile": "ghost"}, {"project_id": "proj_none"}):
            with pytest.raises(Refused):
                await world.list(**query)
        assert world.writes == []


@async_test
async def test_open_announces_the_request_while_it_waits(hermes_home):
    async with world_env(hermes_home) as world:
        def ask(screen: str) -> Any:
            return asyncio.to_thread(world.desk.open, screen=screen, topic_id=world.topic, origin_key="msg_1")

        assert await ask("vault") == {"screen": "vault", "label": "직원별 금고", "place": "설정 > 금고", "opened": True}
        assert [e["topic"]["app_request"] for e in world.events] == [True]
        world.app.opened = False
        assert (await ask("login"))["opened"] is False
        with pytest.raises(Refused):
            await ask("nowhere")
        assert (await world.env.ok(await world.env.get("/app-settings", device_id="mac-1")))["device"] == "mac-1"
