"""변경 기록의 수명(계약 6절 **헤드가 바꾸는 설정**의 수명, 설계 4절 수명 표): 만료, 헤드 교체, 보관, 삭제, 재시작, 맥 전용 실행의 결과 없음."""

from __future__ import annotations

import asyncio

from harness import async_test, wait_for

from hejo_app.head_settings.app_sync import Settled
from hejo_app.head_settings.row import At

from .conftest import HEAD
from .test_desk import World, error, world_env

DAY = 24 * 3600


async def change_head(world: World, profile: str) -> None:
    await world.env.ok(await world.env.put("/head", {"profile": profile, "revision": world.service.head.mem.state().revision}))


# -- 만료 ---------------------------------------------------------------------------------------------------------------
@async_test
async def test_waiting_card_expires_without_a_press(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        world.events.clear()
        world.env.clock.advance(DAY - 1)
        await world.desk.tick()
        assert world.states() == ["waiting"] and world.events == []
        world.env.clock.advance(1)
        await world.desk.tick()
        assert world.states() == ["expired"] and await world.card_topics() == []
        assert [(e["topic"]["id"], e["reason"], "setting_waiting" in e["topic"]) for e in world.events] == [(world.topic, "status", False)]
        await world.desk.tick()
        assert len(world.events) == 1 and world.writes == []
        assert (await world.card(world.card_id()))["changes"][0]["state"] == "expired" and world.writes == []


@async_test
async def test_mac_only_without_a_report_becomes_unconfirmed(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        await world.set("app.size", 17)
        out = await world.set("app.sign_out", True)
        world.env.clock.advance(DAY - 60)
        await world.card(world.card_id(), device_id="mac-1")
        world.env.clock.advance(DAY - 1)  # 기한은 만든 때가 아니라 보낸 때부터다
        await world.desk.tick()
        assert world.states() == ["sent", "sent"]
        world.env.clock.advance(1)
        world.events.clear()
        await world.desk.tick()
        assert world.states() == ["sent", "unconfirmed"]  # 꺼진 맥을 기다리는 보통 항목은 그대로다
        assert world.app.dropped == [out["change_id"]] and len(world.events) == 1


@async_test
async def test_tick_applies_results_judged_again(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        change_id = (await world.set("app.size", 17))["change_id"]
        world.events.clear()
        world.app.settled = [Settled(change_id, "failed", reason="실패했어요."), Settled("set_gone", "applied")]
        await world.desk.tick()
        assert world.states() == ["failed"] and len(world.events) == 1


@async_test
async def test_one_broken_step_does_not_stop_the_tick(hermes_home, monkeypatch):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        monkeypatch.setattr(world.app, "tick", lambda: 1 / 0)
        world.env.clock.advance(DAY)
        await world.desk.tick()
        assert world.states() == ["expired"]


# -- 헤드 교체 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_head_change_closes_cards_and_removes_undo(hermes_home):
    async with world_env(hermes_home) as world:
        tone = await world.set("agent.tone", "b", profile="atlas")
        await world.set("agent.guard", "off")
        world.events.clear()
        await change_head(world, "mira")
        assert world.states() == ["applied", "expired"] and world.change(tone["change_id"])["can_undo"] is False
        assert [e["topic"]["id"] for e in world.events if e["reason"] == "status"] == [world.topic]
        assert await world.card_topics() == []
        assert error(await world.undo(tone["change_id"], status=409)) == "setting_conflict"
        await change_head(world, HEAD)  # 다시 헤드가 돼도 되살아나지 않는다
        assert world.states() == ["applied", "expired"] and world.change(tone["change_id"])["can_undo"] is False
        assert (await world.card(world.card_id()))["changes"][0]["state"] == "expired"
        assert world.value("agent.tone", At(profile="atlas")) == "b" and len(world.writes) == 1


@async_test
async def test_head_change_by_card_keeps_its_own_line(hermes_home):
    """헤드 교체 줄은 맨 뒤에 적용되고 자기 자신과 같은 카드의 줄을 닫지 않는다. 다른 카드는 닫힌다. 그 줄만 되돌릴 수 있다."""
    async with world_env(hermes_home) as world:
        other = await world.new_topic()
        await world.set("agent.tool/web", True, delivery="dlv_0", origin="msg_0")
        head = await world.set("head.profile", "mira")
        await world.set("agent.guard", "off", profile="atlas")
        await world.set("topic.delete", True, target_topic_id=other)
        done = await world.card(world.card_id())
        assert [(c["key"], c["state"], c["can_undo"]) for c in done["changes"]] == [
            ("head.profile", "applied", True), ("agent.guard", "applied", False), ("topic.delete", "applied", False)]
        assert [w[0] for w in world.writes] == ["agent.guard", "head.profile", "topic.delete"]
        assert world.states("dlv_0") == ["expired"] and world.service.head.scope.head() == "mira"
        back = await world.undo(head["change_id"])
        assert back["changes"][0]["state"] == "undone" and world.service.head.scope.head() == HEAD


@async_test
async def test_head_line_loses_undo_when_the_head_changes_again(hermes_home):
    async with world_env(hermes_home) as world:
        head = await world.set("head.profile", "mira")
        await world.card(world.card_id())
        await change_head(world, "atlas")
        assert error(await world.undo(head["change_id"], status=409)) == "setting_conflict"
        assert world.service.head.scope.head() == "atlas"


@async_test
async def test_request_queued_behind_a_head_change_leaves_no_card(hermes_home):
    """잠금을 기다리는 사이 헤드가 바뀌면 옛 헤드의 카드가 새로 생기지 않는다."""
    async with world_env(hermes_home) as world:
        async with world.desk._lock:
            waiting = asyncio.create_task(world.set("agent.guard", "off"))
            await asyncio.sleep(0.05)
            await change_head(world, "mira")
        result = (await asyncio.gather(waiting, return_exceptions=True))[0]
        assert type(result).__name__ == "Refused"
        assert world.desk.message_changes("dlv_1") == [] and await world.card_topics() == []


# -- 보관과 삭제 --------------------------------------------------------------------------------------------------------
@async_test
async def test_archive_closes_the_cards(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.guard", "off")
        world.events.clear()
        topic = await world.env.ok(await world.env.post(f"/topics/{world.topic}/archive"))
        assert topic["archived"] is True and "setting_waiting" not in topic
        assert world.states() == ["expired"] and await world.card_topics() == []
        assert ["setting_waiting" in e["topic"] for e in world.events] == [False]
        await world.env.ok(await world.env.post(f"/topics/{world.topic}/unarchive"))
        assert world.states() == ["expired"] and await world.card_topics() == []


@async_test
async def test_archive_and_tick_leave_the_line_being_applied(hermes_home):
    async with world_env(hermes_home) as world:
        gate, started = asyncio.Event(), asyncio.Event()

        async def slow(at, value, _confirmed):
            started.set()
            await gate.wait()
            world.values[("agent.guard", at)] = value

        world.on_write["agent.guard"] = slow
        await world.set("agent.guard", "off")
        await world.set("agent.tool/web", True)
        press = asyncio.create_task(world.card(world.card_id()))
        await asyncio.wait_for(started.wait(), 5)
        world.env.clock.advance(DAY)
        await world.desk.tick()
        world.desk.topic_archived(world.topic)
        gate.set()
        assert [c["state"] for c in (await press)["changes"]] == ["applied", "applied"]


@async_test
async def test_deleted_topic_takes_its_records(hermes_home):
    async with world_env(hermes_home) as world:
        await world.set("agent.tone", "b")
        change = await world.set("agent.guard", "off")
        card_id = world.card_id()
        await world.env.ok(await world.env.delete(f"/topics/{world.topic}"))
        assert error(await world.card(card_id, status=404)) == "setting_not_found"
        assert error(await world.undo(change["change_id"], status=404)) == "setting_not_found"
        assert world.value("agent.tone") == "b" and await world.card_topics() == []


@async_test
async def test_card_that_deletes_its_own_topic_still_answers(hermes_home):
    """자기 주제를 지우는 줄은 다른 `last` 줄보다도 뒤다. 기록이 사라져도 마지막 상태로 답한다."""
    async with world_env(hermes_home) as world:
        other = await world.new_topic()
        await world.set("topic.delete", True)
        await world.set("topic.delete", True, target_topic_id=other)
        await world.set("agent.guard", "off")
        done = await world.card(world.card_id())
        assert done["topic"] is None and [c["state"] for c in done["changes"]] == ["applied"] * 3
        assert world.service.store.scalar("SELECT COUNT(*) FROM topics WHERE id IN (?, ?)", (world.topic, other)) == 0
        assert world.desk.message_changes("dlv_1") == []


# -- 재시작 -------------------------------------------------------------------------------------------------------------
@async_test
async def test_restart_keeps_open_lines_and_never_writes_again(hermes_home):
    async with world_env(hermes_home) as world:
        world.app.values["app.size"] = 15
        sent = await world.set("app.size", 17)
        await world.set("agent.guard", "off")
        never = asyncio.Event()

        async def stuck(_at, _value, _confirmed):
            await never.wait()

        world.on_write["agent.tone"] = stuck
        task = asyncio.create_task(world.desk._set({}, head_profile=HEAD, topic_id=world.topic, delivery_id="dlv_1", origin_key="msg_1",
                                                   key="agent.tone", value="b", profile=None, project_id=None, target_topic_id=None))
        await wait_for(lambda: len(world.writes) == 1)
        task.cancel()  # 쓰는 도중에 서버가 꺼졌다
        await asyncio.gather(task, return_exceptions=True)
        del world.on_write["agent.tone"]

        world.build()
        await world.desk.tick()
        assert world.states() == ["sent", "waiting", "unconfirmed"]
        again = await world.set("agent.tone", "b", delivery="dlv_1")
        assert again["state"] == "unconfirmed" and len(world.writes) == 1
        assert error(await world.undo(again["change_id"], status=409)) == "setting_conflict"
        await world.settle(Settled(sent["change_id"], "applied"))
        assert (await world.card(world.card_id()))["changes"][0]["state"] == "applied"
        assert world.states() == ["applied", "applied", "unconfirmed"]
