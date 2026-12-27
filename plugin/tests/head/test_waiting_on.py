"""헤드가 맡기고 기다리는 직원(`Topic.waiting_on`)과 직원별 답 수(`Member.reply_count`).

보호하는 계약: 5절 **WaitingOn**·**Member**, 6절 주제 목록의 `filter`·`counts`와 **위임과 자동 보고**의 알림 시점, 11.4절 14번의 이벤트 순서.
공개 라우터와 가짜 Hermes로 본다. "꺼짐"의 흉내와 위임 도우미는 `test_acceptance_delegation.py`의 것을 쓴다."""

from __future__ import annotations

import json
from typing import Any

import pytest

from fake_hermes import Complete, Gate, Raise, Wait
from harness import Env, async_test, make_env, new_topic, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.adapter import HermesError
from hejo_app.constants import HEAD_RELAY_MARKER
from seed import Seeder

from .test_acceptance_delegation import (
    HEAD, FakePhotos, ask_head, crash, delegate, delegations, reopen, reports, settle, stage, store_of, tool, turns,
)


# -- 도우미 ------------------------------------------------------------------------------------------------------------
def mark(env: Env) -> int:
    return int(store_of(env).scalar("SELECT COALESCE(MAX(seq), 0) FROM events"))


def since(env: Env, seq: int) -> list[tuple[str, dict[str, Any]]]:
    return [(e.type, e.data) for e in rt_mod.get_runtime().bus.replay_after(seq)]


def states(topic: dict[str, Any]) -> list[str] | None:
    return [w["state"] for w in topic["waiting_on"]] if "waiting_on" in topic else None


def trace(env: Env, seq: int) -> list[tuple]:
    """이벤트를 순서대로 짧게: 글은 (종류, 주제, 쓴 사람), 직원은 (종류, 직원, 상태), 주제는 (종류, 주제, 이유, 상태, 기다림)."""
    out: list[tuple] = []
    for kind, data in since(env, seq):
        if kind == "topic.updated":
            out.append((kind, data["topic"]["id"], data["reason"], data["topic"]["status"], states(data["topic"])))
        elif kind == "agent.status":
            out.append((kind, data["profile"], data["status"]))
        elif kind in ("message.created", "message.completed"):
            out.append((kind, data["message"]["topic_id"], data["message"]["author_profile"] or "user"))
    return out


def updates(env: Env, seq: int, topic: str) -> list[dict[str, Any]]:
    return [data for kind, data in since(env, seq) if kind == "topic.updated" and data["topic"]["id"] == topic]


def assert_item(env: Env, topic: dict[str, Any], state: str, *, stopped: bool = False) -> None:
    """기다림이 하나뿐인 주제의 항목 전체. `delivery_id`는 맡은 전달이고, 멈춘 일이 아니면 `stopped` 키가 없다."""
    (d,) = delegations(env)
    want = {"delegation_id": d["id"], "profile": d["target_profile"], "topic_id": d["target_topic_id"], "state": state,
            "delivery_id": d["target_delivery_id"]}
    assert topic["waiting_on"] == [want | ({"stopped": True} if stopped else {})]


def assert_waiting_only(event: dict[str, Any], status: str) -> None:
    """기다림만 바뀐 알림: 이유는 `status`, 앞 상태는 지금 상태 그대로, 이륙이 아니다."""
    assert (event["reason"], event["previous_status"], event["topic"]["status"], event["takeoff"]) == ("status", status, status, False)


async def topic_of(env: Env, topic: str) -> dict[str, Any]:
    return await env.ok(await env.get(f"/topics/{topic}"))


async def waiting(env: Env, topic: str) -> list[str] | None:
    return states(await topic_of(env, topic))


async def held(env: Env, topic: str, project: str, *, finish: Any = None, **kw: Any) -> tuple[Gate, dict[str, Any]]:
    """atlas에게 맡기고, atlas의 턴은 문 앞에 서 있고 헤드의 첫 턴은 끝난 상태로 만든다. (atlas의 문, 연결 결과 줄)."""
    gate = Gate()
    before = len(turns(env, "atlas"))
    env.fake.script("atlas", Wait(gate), finish or Complete(text="다 했습니다"))
    _, linked = await delegate(env, topic, project, instruction="해 줘", **kw)
    await wait_for(lambda: len(turns(env, "atlas")) > before and not busy(env, topic))
    return gate, linked


def busy(env: Env, topic: str) -> bool:
    return bool(store_of(env).scalar("SELECT COUNT(*) FROM deliveries WHERE topic_id = ? AND state IN ('queued','running')", (topic,)))


def hold_report(env: Env, finish: Any = None) -> Gate:
    """헤드의 다음 턴(보고)을 문 앞에 세운다."""
    gate = Gate()
    env.fake.script(HEAD, Wait(gate), finish or Complete(text="보고합니다"))
    return gate


async def reporting_now(env: Env) -> None:
    await wait_for(lambda: len(reports(env, "running")) == 1 and turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER))


# -- 맡김 → 대상 끝 → 보고 끝: 값과 순서 (AC-1.1·1.2·1.3, 11.4절 14번) -------------------------------------------------------
@async_test
async def test_delegation_is_announced_in_contract_order_from_start_to_report(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        _, session, head_turn = await ask_head(env, origin, "atlas에게 맡겨 줘")
        work = Gate()
        env.fake.script("atlas", Wait(work), Complete(text="다 했습니다"))

        # (a) 맡김: 새 대상 주제 → 원래 주제의 기다림 → 대상 주제의 사용자 글
        at = mark(env)
        linked = tool(session, action="connect", profile="atlas", project_id=project, title="넘긴 일", instruction="해 줘")["rows"][0]
        target = linked["topic_id"]
        await wait_for(lambda: bool(turns(env, "atlas")))
        assert trace(env, at)[:3] == [
            ("topic.updated", target, "created", "BOARDING", None),
            ("topic.updated", origin, "status", "BOARDING", ["working"]),
            ("message.created", target, "user"),
        ]
        (started,) = updates(env, at, origin)
        assert_waiting_only(started, "BOARDING")
        assert delegations(env)[0]["target_topic_id"] == target
        assert_item(env, started["topic"], "working")
        assert (await topic_of(env, origin))["waiting_on"] == started["topic"]["waiting_on"]
        assert "waiting_on" not in await topic_of(env, target)  # 맡은 쪽 주제에는 실리지 않는다

        # 헤드의 첫 답이 끝나도 계속 기다린다. 주제 자신의 상태와 이륙은 지금까지와 같다
        at = mark(env)
        head_turn.open()
        await wait_for(lambda: not busy(env, origin))
        (landed,) = updates(env, at, origin)
        assert (landed["topic"]["status"], states(landed["topic"]), landed["takeoff"]) == ("DEPARTED", ["working"], True)

        # (b) 대상 끝: 대상의 완료 → 직원 상태 → 대상 주제 → 헤드의 상태 → 원래 주제의 기다림
        at = mark(env)
        report = hold_report(env)
        work.open()
        await reporting_now(env)
        assert trace(env, at) == [
            ("message.completed", target, "atlas"),
            ("agent.status", "atlas", "STANDBY"),
            ("topic.updated", target, "status", "DEPARTED", None),
            ("agent.status", HEAD, "BOARDING"),
            ("topic.updated", origin, "status", "BOARDING", ["reporting"]),
            ("message.created", origin, HEAD),
        ]
        assert_item(env, updates(env, at, origin)[0]["topic"], "reporting")  # 보고 전달이 아니라 맡은 전달의 번호 그대로다

        # (c) 보고 끝: 원래 주제의 완료 → 직원 상태 → 기다림이 없는 주제(이륙)
        at = mark(env)
        report.open()
        await env.idle()
        assert trace(env, at) == [
            ("message.completed", origin, HEAD),
            ("agent.status", HEAD, "STANDBY"),
            ("topic.updated", origin, "status", "DEPARTED", None),
        ]
        assert updates(env, at, origin)[0]["takeoff"] is True
        assert await waiting(env, origin) is None


@async_test
async def test_existing_target_topic_and_unchanged_values_emit_nothing_extra(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        target = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "하던 일"}), 201))["id"]
        _, session, head_turn = await ask_head(env, origin, "이어서 맡겨 줘")
        work = Gate()
        env.fake.script("atlas", Wait(work), Complete(text="끝"))
        at = mark(env)
        assert tool(session, action="connect", profile="atlas", topic_id=target, instruction="해 줘")["ok"]
        await wait_for(lambda: bool(turns(env, "atlas")))
        assert trace(env, at)[:2] == [("topic.updated", origin, "status", "BOARDING", ["working"]), ("message.created", target, "user")]

        # 같은 연결을 다시 불러도, 다시 알리려 해도 값이 같으면 이벤트가 없다
        at = mark(env)
        assert tool(session, action="connect", profile="atlas", topic_id=target, instruction="해 줘")["ok"]
        assert env.runtime.announcer.topic(origin) is False and trace(env, at) == []
        head_turn.open()
        work.open()
        await env.idle()
        assert len(delegations(env)) == 1 and await waiting(env, origin) is None


@async_test
async def test_wait_is_announced_before_the_photo_request_and_survives_a_failed_start(tmp_path, monkeypatch):
    """결과 사진을 부탁한 맡김: 대상 주제 → 원래 주제의 기다림 → 사진 요청 → 시작 예약. 예약이 실패하면 사진 요청만 지운다.
    맡긴 전달은 이미 저장돼 `queued`로 남으므로 기다림은 사실 그대로 둔다."""
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        photos = FakePhotos().install(env)
        _, session, head_turn = await ask_head(env, origin, "예약하고 화면을 사진으로 남겨 줘")
        at = mark(env)
        seen: list[tuple[str, list[tuple]]] = []
        request = photos.request

        def requested(delivery_id: str) -> None:
            seen.append(("photo", trace(env, at)))
            request(delivery_id)

        def broken(message_id: str, delivery_ids: list[str]) -> None:
            seen.append(("schedule", trace(env, at)))
            assert photos.wanted == set(delivery_ids)
            raise RuntimeError("예약 실패")

        monkeypatch.setattr(photos, "request", requested)
        with monkeypatch.context() as patch:
            patch.setattr(env.runtime.engine, "schedule_after_send", broken)
            assert tool(session, action="connect", profile="atlas", project_id=project, title="예약", photo=True)["ok"] is False
        (d,) = delegations(env)
        announced = [("topic.updated", d["target_topic_id"], "created", "BOARDING", None),
                     ("topic.updated", origin, "status", "BOARDING", ["working"])]
        assert seen == [("photo", announced), ("schedule", announced)]
        assert photos.wanted == set() and trace(env, at) == announced
        assert store_of(env).scalar("SELECT state FROM deliveries WHERE id = ?", (d["target_delivery_id"],)) == "queued"
        assert_item(env, await topic_of(env, origin), "working")
        head_turn.open()
        await env.idle()


# -- 대상의 끝난 모습 (AC-1.2) ---------------------------------------------------------------------------------------------
@async_test
async def test_failed_target_waits_as_failed_until_the_report_ends(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, _ = await held(env, origin, project, finish=Raise(HermesError("boom")))
        report, at = hold_report(env), mark(env)
        work.open()
        await reporting_now(env)
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [["failed"]]
        assert_item(env, await topic_of(env, origin), "failed")
        report.open()
        await env.idle()
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [["failed"], None]


@async_test
async def test_user_stopped_target_is_reporting_not_failed(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        _, linked = await held(env, origin, project)
        report, at = hold_report(env), mark(env)
        await env.ok(await env.post(f"/topics/{linked['topic_id']}/interrupt", {"profiles": ["atlas"]}))
        await reporting_now(env)
        assert store_of(env).scalar("SELECT error_code FROM deliveries WHERE id = ?", (delegations(env)[0]["target_delivery_id"],)) == "interrupted"
        # 상태와 멈춤 표시는 한 이벤트로 함께 바뀐다
        (stopped,) = updates(env, at, origin)
        assert_item(env, stopped["topic"], "reporting", stopped=True)
        assert (await topic_of(env, origin))["waiting_on"] == stopped["topic"]["waiting_on"]
        assert env.runtime.announcer.topic(origin) is False
        report.open()
        await env.idle()
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [["reporting"], None]
        assert await waiting(env, origin) is None


# -- 기다림이 끝나는 다른 길 (AC-1.3·1.7) -----------------------------------------------------------------------------------
@pytest.mark.parametrize("how", ["skipped", "not_made", "relay_broken"])
@async_test
async def test_waiting_ends_with_one_event_when_no_report_comes(tmp_path, monkeypatch, how):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, linked = await held(env, origin, project)
        if how == "skipped":
            await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        elif how == "not_made":
            monkeypatch.setattr(env.runtime.head.relay, "post", lambda request: None)
        else:
            def broken(delivery_id):
                raise RuntimeError("헤드 고장")
            monkeypatch.setattr(env.runtime.head.relay, "completed", broken)
        at = mark(env)
        work.open()
        await env.idle()
        assert reports(env) == [] and await waiting(env, origin) is None
        assert trace(env, at) == [
            ("message.completed", linked["topic_id"], "atlas"),
            ("agent.status", "atlas", "STANDBY"),
            ("topic.updated", linked["topic_id"], "status", "DEPARTED", None),
            ("topic.updated", origin, "status", "DEPARTED", None),
        ]
        assert_waiting_only(updates(env, at, origin)[0], "DEPARTED")


@async_test
async def test_failed_report_ends_the_wait_and_its_retry_brings_it_back_once(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, linked = await held(env, origin, project)
        env.fake.script(HEAD, Raise(HermesError("보고 실패")))
        work.open()
        await env.idle()
        (failed,) = reports(env, "failed")
        assert delegations(env)[0]["state"] == "reporting" and await waiting(env, origin) is None  # 저장된 위임은 열려 있어도 기다림은 끝났다

        report, at = hold_report(env), mark(env)
        await env.ok(await env.post(f"/deliveries/{failed['id']}/retry"), 201)
        await reporting_now(env)
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [["reporting"]]
        report.open()
        await env.idle()
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [["reporting"], None]


@async_test
async def test_retried_target_has_no_automatic_report_and_is_not_waited_for(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, linked = await held(env, origin, project, finish=Raise(HermesError("boom")))
        work.open()
        await env.idle()
        again, at = Gate(), mark(env)
        env.fake.script("atlas", Wait(again), Complete(text="이번엔 됐습니다"))
        await env.ok(await env.post(f"/deliveries/{delegations(env)[0]['target_delivery_id']}/retry"), 201)
        await wait_for(lambda: len(turns(env, "atlas")) == 2)
        assert (await topic_of(env, linked["topic_id"]))["status"] == "BOARDING" and await waiting(env, origin) is None
        again.open()
        await env.idle()
        assert updates(env, at, origin) == []


@async_test
async def test_delegation_into_the_origin_topic_itself_is_not_waited_for(tmp_path):
    async with make_env(tmp_path) as env:
        _, origin = await stage(env)
        _, session, head_turn = await ask_head(env, origin, "여기서 atlas가 이어서 해 줘")
        work, at = Gate(), mark(env)
        env.fake.script("atlas", Wait(work), Complete(text="끝"))
        assert tool(session, action="connect", profile="atlas", topic_id=origin, instruction="해 줘")["ok"]
        await wait_for(lambda: bool(turns(env, "atlas")))
        assert trace(env, at)[0] == ("message.created", origin, "user")  # 사용자 글이 상태 알림보다 먼저다(11.4절 1번)
        assert delegations(env)[0]["target_topic_id"] == origin and (await topic_of(env, origin))["status"] == "BOARDING"
        head_turn.open()
        work.open()
        await env.idle()
        assert len(reports(env, "done")) == 1
        assert all(states(u["topic"]) is None for u in updates(env, at, origin))


@async_test
async def test_two_delegations_keep_their_order_and_end_one_by_one(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        _, session, head_turn = await ask_head(env, origin, "둘에게 나눠 맡겨 줘")
        first, second = Gate(), Gate()
        env.fake.script("atlas", Wait(first), Complete(text="첫째 끝"))
        env.fake.script("mira", Wait(second), Complete(text="둘째 끝"))
        for profile, title in (("atlas", "첫째"), ("mira", "둘째")):
            assert tool(session, action="connect", profile=profile, project_id=project, title=title, instruction="해 줘")["ok"]
        head_turn.open()
        await wait_for(lambda: bool(turns(env, "atlas")) and bool(turns(env, "mira")) and not busy(env, origin))

        async def shown() -> list[tuple[str, str]]:
            return [(w["profile"], w["state"]) for w in (await topic_of(env, origin)).get("waiting_on", [])]

        assert await shown() == [("atlas", "working"), ("mira", "working")]
        report = hold_report(env)
        second.open()
        await reporting_now(env)
        assert await shown() == [("atlas", "working"), ("mira", "reporting")]
        report.open()
        await wait_for(lambda: not busy(env, origin))
        assert await shown() == [("atlas", "working")]
        first.open()
        await env.idle()
        assert await shown() == []


# -- 저장된 비교값 (AC-1.4) ------------------------------------------------------------------------------------------------
@async_test
async def test_stored_snapshot_has_the_key_only_while_waiting(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)

        def announced() -> dict[str, Any]:
            return json.loads(store_of(env).scalar("SELECT announced FROM topics WHERE id = ?", (origin,)))

        before = announced()
        assert set(before) == {"status", "pending_count", "default_recipient", "agents", "archived"}  # 이 판 이전에 저장된 값과 같다
        at = mark(env)
        assert env.runtime.announcer.topic(origin) is False and trace(env, at) == []
        work, _ = await held(env, origin, project)
        assert [w["state"] for w in announced()["waiting_on"]] == ["working"]
        work.open()
        await env.idle()
        assert set(announced()) == set(before)


@async_test
async def test_unreadable_waiting_is_treated_as_no_waiting(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, _ = await held(env, origin, project)

        def broken(topic_ids):
            raise RuntimeError("위임 읽기 실패")

        for reader in (broken, None):
            env.runtime.views.head_waiting = reader
            assert await waiting(env, origin) is None
            page = await env.ok(await env.get(f"/projects/{project}/topics", filter="done"))
            assert origin in [t["id"] for t in page["items"]]  # 주제 자신의 상태만 따른다
        work.open()
        await env.idle()


# -- 다시 켤 때 (AC-1.5) ---------------------------------------------------------------------------------------------------
@async_test
async def test_restart_while_the_target_runs_keeps_the_wait_until_its_report_ends(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, _ = await held(env, origin, project)
        await crash(env)
        at = mark(env)
        rt = reopen(env)
        report = hold_report(env)
        assert rt.head_catch_up() == 0 and updates(env, at, origin) == []  # 맡은 일은 계속 돌고 있다
        assert_item(env, await topic_of(env, origin), "working")
        work.open()
        await reporting_now(env)
        (told,) = updates(env, at, origin)
        assert_item(env, told["topic"], "reporting")
        report.open()
        await settle(rt)
        assert await waiting(env, origin) is None and [r["state"] for r in reports(env)] == ["done"]

        # 끝난 위임은 다음 시작에서 알림을 내지 않는다
        at = mark(env)
        await rt.shutdown()
        rt = reopen(env)
        assert rt.head_catch_up() == 0 and trace(env, at) == []
        await rt.shutdown()


@async_test
async def test_restart_while_the_report_runs_keeps_the_wait_until_it_ends(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, _ = await held(env, origin, project)
        report = hold_report(env)
        work.open()
        await reporting_now(env)
        await crash(env)
        at = mark(env)
        rt = reopen(env)
        assert rt.head_catch_up() == 0 and updates(env, at, origin) == []
        assert_item(env, await topic_of(env, origin), "reporting")
        report.open()
        await settle(rt)
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [None]
        assert await waiting(env, origin) is None and delegations(env)[0]["state"] == "reported"
        await rt.shutdown()


@async_test
async def test_stopped_stays_while_the_report_is_heard_again_after_a_restart(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        _, linked = await held(env, origin, project)
        report = hold_report(env)
        await env.ok(await env.post(f"/topics/{linked['topic_id']}/interrupt", {"profiles": ["atlas"]}))
        await reporting_now(env)
        await crash(env)
        at = mark(env)
        rt = reopen(env)
        assert rt.head_catch_up() == 0 and updates(env, at, origin) == []
        assert_item(env, await topic_of(env, origin), "reporting", stopped=True)
        report.open()
        await settle(rt)
        assert [states(u["topic"]) for u in updates(env, at, origin)] == [None]
        await rt.shutdown()


@pytest.mark.parametrize("cut, state", [("target", "working"), ("report", "reporting")])
@async_test
async def test_snapshot_saved_before_the_new_keys_is_told_once_on_restart(tmp_path, cut, state):
    """이전 판이 저장한 비교값에는 `delivery_id`가 없다. 판을 올린 첫 시작에서 그 값이 실린 알림이 한 번만 나가고 상태는 그대로다."""
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, _ = await held(env, origin, project)
        report = hold_report(env)
        if cut == "report":
            work.open()
            await reporting_now(env)
        await crash(env)
        store = store_of(env)
        saved = json.loads(store.scalar("SELECT announced FROM topics WHERE id = ?", (origin,)))
        for item in saved["waiting_on"]:
            del item["delivery_id"]
        store.run("UPDATE topics SET announced = ? WHERE id = ?", (json.dumps(saved), origin))
        at = mark(env)
        rt = reopen(env)
        assert rt.head_catch_up() == 0 and rt.announcer.topic(origin) is False
        (told,) = updates(env, at, origin)
        assert_item(env, told["topic"], state)
        assert_waiting_only(told, told["topic"]["status"])
        work.open()
        report.open()
        await settle(rt)
        assert await waiting(env, origin) is None
        await rt.shutdown()


@async_test
async def test_restart_that_skips_the_delegation_still_announces_the_origin(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        work, _ = await held(env, origin, project)
        await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        env.runtime.engine._tell_head = lambda delivery_id: None  # 맡은 답이 끝난 직후, 헤드에 알리기 전에 꺼진다
        work.open()
        await env.idle()
        await crash(env)
        rt = reopen(env)
        at = mark(env)
        assert rt.head_catch_up() == 0 and delegations(env)[0]["state"] == "skipped"
        (ended,) = updates(env, at, origin)
        assert states(ended["topic"]) is None
        assert_waiting_only(ended, "DEPARTED")
        await rt.shutdown()


# -- 목록의 필터와 개수 (AC-1.6) --------------------------------------------------------------------------------------------
@async_test
async def test_waiting_topic_is_active_and_not_done_regardless_of_its_own_status(tmp_path):
    async with make_env(tmp_path) as env:
        project, origin = await stage(env)
        other = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "끝난 주제"}), 201))["id"]
        elsewhere, _ = await new_topic(env, members=("atlas",), name="다른 프로젝트")
        reads: list[list[str]] = []
        real = env.runtime.views.head_waiting

        def counted(topic_ids):
            reads.append(list(topic_ids))
            return real(topic_ids)

        env.runtime.views.head_waiting = counted

        async def listing(**query: Any) -> dict[str, Any]:
            found: dict[str, Any] = {}
            for flt in ("all", "active", "done"):
                reads.clear()
                page = await env.ok(await env.get(f"/projects/{project}/topics", filter=flt, **query))
                assert len(reads) == 1  # 주제마다 읽지 않는다
                found[flt] = [t["id"] for t in page["items"]]
                found["counts"] = page["counts"]
            return found

        assert await listing() == {"all": [other, origin], "active": [], "done": [other, origin], "counts": {"all": 2, "active": 0, "done": 2}}
        work, _ = await held(env, origin, elsewhere)
        assert (await topic_of(env, origin))["status"] == "DEPARTED"  # 주제 자신의 상태 값은 그대로다
        assert await listing() == {"all": [other, origin], "active": [origin], "done": [other], "counts": {"all": 2, "active": 1, "done": 1}}
        page = await env.ok(await env.get(f"/projects/{project}/topics"))
        assert [states(t) for t in page["items"]] == [None, ["working"]]

        # 보관해도 판정은 같고, 개수는 보관되지 않은 주제만 센다. 보관은 막히지 않는다
        await env.ok(await env.post(f"/topics/{origin}/archive"))
        assert await listing() == {"all": [other], "active": [], "done": [other], "counts": {"all": 1, "active": 0, "done": 1}}
        assert await listing(include_archived="true") == {
            "all": [other, origin], "active": [origin], "done": [other], "counts": {"all": 1, "active": 0, "done": 1}}
        await env.ok(await env.post(f"/topics/{origin}/unarchive"))
        work.open()
        await env.idle()
        assert await listing() == {"all": [other, origin], "active": [], "done": [other, origin], "counts": {"all": 2, "active": 0, "done": 2}}


# -- 대상 프로젝트 삭제 (AC-1.8) --------------------------------------------------------------------------------------------
@async_test
async def test_deleting_the_target_project_announces_only_the_surviving_origin(tmp_path):
    async with make_env(tmp_path) as env:
        _, origin = await stage(env)
        elsewhere, inside = await new_topic(env, members=(HEAD, "atlas"), name="맡긴 프로젝트", title="안쪽 헤드 주제")
        work, _ = await held(env, origin, elsewhere, title="밖에서 맡긴 일")
        refused = await env.delete(f"/projects/{elsewhere}")
        assert refused.status_code == 409 and await waiting(env, origin) == ["working"]  # 도는 중에는 지워지지 않는다

        report = hold_report(env)
        work.open()
        await reporting_now(env)
        # 같은 프로젝트 안에서 맡긴 위임(보고가 실패해 열린 채)도 함께 지워진다. 지워진 주제로는 아무것도 내지 않는다
        env.runtime.store.run(
            "INSERT INTO head_delegations(id, head_profile, origin_topic_id, origin_message_id, origin_delivery_id, origin_session_id, "
            "target_profile, target_topic_id, target_message_id, target_delivery_id, digest, state, created_at) "
            "SELECT 'dlg_inside', head_profile, ?, origin_message_id, origin_delivery_id, origin_session_id, target_profile, "
            "target_topic_id, target_message_id, 'dlv_inside', digest, 'reporting', created_at FROM head_delegations", (inside,))
        at = mark(env)
        await env.ok(await env.delete(f"/projects/{elsewhere}"))
        assert [data["topic"]["id"] for kind, data in since(env, at) if kind == "topic.updated"] == [origin]
        (ended,) = updates(env, at, origin)
        assert states(ended["topic"]) is None
        assert_waiting_only(ended, "BOARDING")
        assert delegations(env) == [] and await waiting(env, origin) is None
        report.open()
        await env.idle()


# -- 직원별 답 수 (AC-2.1·2.2) ---------------------------------------------------------------------------------------------
async def reply_counts(env: Env, project: str) -> dict[str, int]:
    return {m["profile"]: m["reply_count"] for m in (await env.ok(await env.get(f"/projects/{project}")))["members"]}


@async_test
async def test_reply_count_counts_distinct_finished_replies_in_the_project(tmp_path):
    async with make_env(tmp_path) as env:
        seed = Seeder(env.runtime)
        for pid in ("p", "q"):
            seed.project(pid, pid, members=[("mira", "Mira", None), ("atlas", "Atlas", None)])
        for tid, pid, no in (("t1", "p", 1), ("t2", "p", 2), ("t3", "q", 1)):
            seed.topic(tid, pid, no, "주제")
            seed.session("s_" + tid, tid, "mira")
            seed.user_message("u_" + tid, tid, 1, "글", ["mira"])
        for n, (tid, pid, state, reply) in enumerate((
                ("t1", "p", "done", "r1"), ("t1", "p", "done", "r1"),  # 끼워 넣은 글은 같은 답에 붙는다
                ("t1", "p", "done", "r2"), ("t1", "p", "failed", "r3"), ("t2", "p", "done", "r4"), ("t3", "q", "done", "r5"))):
            seed.delivery(f"d{n}", "u_" + tid, tid, pid, "mira", "s_" + tid, state, reply)
        assert await reply_counts(env, "p") == {"mira": 3, "atlas": 0}
        assert await reply_counts(env, "q") == {"mira": 1, "atlas": 0}
        listed = (await env.ok(await env.get("/projects")))["items"]
        assert {p["id"]: [m["reply_count"] for m in p["members"]] for p in listed} == {"p": [3, 0], "q": [1, 0]}
        await env.ok(await env.delete("/topics/t2"))  # 지워진 주제의 답은 세지 않는다
        assert await reply_counts(env, "p") == {"mira": 2, "atlas": 0}


@async_test
async def test_reply_count_follows_real_answers_and_steered_messages(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await new_topic(env)
        assert await reply_counts(env, project) == {"mira": 0, "atlas": 0}
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete(text="답"))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "해 줘", "to": ["mira"]}), 201)
        await wait_for(lambda: bool(turns(env, "mira")))
        assert await reply_counts(env, project) == {"mira": 0, "atlas": 0}  # 쓰는 중인 답은 세지 않는다
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "이렇게", "to": ["mira"], "mode": "steer"}), 201)
        await wait_for(lambda: env.fake.calls_of("steer") != [])
        gate.open()
        await env.idle()
        assert store_of(env).scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'done'") == 2
        assert await reply_counts(env, project) == {"mira": 1, "atlas": 0}


@async_test
async def test_reply_count_is_read_once_per_project_whatever_the_member_count(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        seed, store = Seeder(env.runtime), env.runtime.store
        for size in (1, 5):
            seed.project(f"p{size}", "프로젝트", members=[(f"staff{n}", "직원", None) for n in range(size)])
        real, seen = store.all, []

        def counted(sql, params=()):
            seen.append(sql)
            return real(sql, params)

        monkeypatch.setattr(store, "all", counted)
        for size in (1, 5):
            seen.clear()
            assert len(env.runtime.views.project_by_id(f"p{size}")["members"]) == size
            assert sum("reply_message_id" in sql for sql in seen) == 1
