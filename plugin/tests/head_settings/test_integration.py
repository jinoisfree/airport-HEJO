"""헤드가 바꾸는 설정의 전체 길(헤드 도구 → 설정 표 → 저장소 → 화면 응답·이벤트). 갈래별 시험은 서로를 대역으로 쓰고 여기서만 잇는다.

보호하는 계약: 1.9.1절 **설정 다루기**, 1.12절 **헤드에게 보낸 글**, 6절 **헤드가 바꾸는 설정**·**맥 앱 설정**, 11.4절 15번.
"""

from __future__ import annotations

import asyncio
import json
import re
from contextlib import asynccontextmanager
from pathlib import Path

import pytest

from fake_hermes import Complete, Wait
from harness import REPO_ROOT, async_test, make_env, new_topic, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.clock import format_ts
from hejo_app.head_settings.desk import all_rows
from hejo_app.head_settings.row import At
from hejo_app.head_settings.rows_app import SCREENS

from head.test_acceptance_delegation import ask_head, turns
from head.test_acceptance_head import HEAD, assign
from test_head_dev_integration import LEAD, attached

MAC = "mac-example-1"


class Office:
    """관제실에서 사용자 글 하나에 답하는 중인 헤드. 도구는 실제처럼 웹 루프 밖의 스레드에서 부른다."""

    def __init__(self, env, topic, session, gate):
        self.env, self.topic, self.session, self.gate = env, topic, session, gate
        self.desk = env.runtime.service.head_settings

    async def call(self, **command):
        return json.loads(await asyncio.to_thread(rt_mod.dispatch_head, HEAD, self.session, {"command": command}))

    async def set(self, key, value, **where):
        out = await self.call(action="settings_set", key=key, value=value, **where)
        assert out["ok"], out
        return out["rows"][0]

    async def finish(self):
        """헤드의 답을 끝내고 그 답의 설정 줄을 읽는다."""
        self.gate.open()
        await self.env.idle()
        return await self.changes()

    async def changes(self):
        page = await self.env.ok(await self.env.get(f"/topics/{self.topic}/messages"))
        return [c for item in page["items"] for c in item.get("setting_changes", [])]

    async def view(self):
        return await self.env.ok(await self.env.get(f"/topics/{self.topic}"))

    async def waits(self):
        return [c["topic_id"] for c in (await self.env.ok(await self.env.get("/pending")))["card_topics"]]

    async def answer(self, card, action="apply", **more):
        return await self.env.ok(await self.env.post(f"/head/setting-cards/{card}", {"action": action, **more}))

    async def report(self, seen=0, device=MAC, values=None, results=(), **more):
        body = {"device_id": device, "active_at": format_ts(self.env.clock.now()), "seen_revision": seen,
                "values": values or {}, "results": list(results), **more}
        return await self.env.ok(await self.env.put("/app-settings", body))

    def events(self, seq):
        return [e.data["topic"] for e in self.env.runtime.bus.replay_after(seq)
                if e.type == "topic.updated" and e.data["topic"]["id"] == self.topic]


@asynccontextmanager
async def office(home, text="설정을 바꿔 줘"):
    async with make_env(home) as env:
        env.runtime.service.head_desk.loop = asyncio.get_running_loop()
        room = (await assign(env, memory_profile=""))["project_id"]
        topic = await env.ok(await env.post(f"/projects/{room}/topics", {"title": "설정"}), 201)
        _origin, session, gate = await ask_head(env, topic["id"], text)
        try:
            yield Office(env, topic["id"], session, gate)
        finally:
            gate.open()
        await env.idle()


# -- 바로 적용과 되돌리기 ------------------------------------------------------------------------------------------------
@async_test
async def test_plain_setting_is_applied_shown_and_undone(hermes_home):
    """AC-2·8: 바로 적용하고, 화면 경로로 읽은 값이 바뀌고, 답 아래 줄로 남고, 되돌리면 이전 값이 된다."""
    async with office(hermes_home) as o:
        before = (await o.env.ok(await o.env.get("/agents/atlas/config")))["reasoning"]
        wanted = "high" if before != "high" else "low"
        row = await o.set("agent.reasoning", wanted, profile="atlas")
        assert row["state"] == "applied" and row["change_id"]
        assert (await o.env.ok(await o.env.get("/agents/atlas/config")))["reasoning"] == wanted
        change, = await o.finish()
        assert (change["id"], change["state"], change["card_id"], change["can_undo"]) == (row["change_id"], "applied", None, True)
        undone = await o.env.ok(await o.env.post(f"/head/setting-changes/{change['id']}", {"action": "undo"}))
        assert undone["changes"][0]["state"] == "undone" and undone["topic"]["id"] == o.topic
        assert (await o.env.ok(await o.env.get("/agents/atlas/config")))["reasoning"] == before


@async_test
async def test_list_tells_which_settings_may_ask(hermes_home):
    """목록의 `card`는 카드를 받을 수 있는 줄에만 참이다. 모델은 Hermes가 확인을 요구할 때만 받지만 미리 알린다."""
    async with office(hermes_home) as o:
        out = await o.call(action="settings_list", area="agent", profile="atlas")
        assert {line["key"] for line in out["rows"] if line["card"]} == {
            "agent.model", "agent.approval_mode", "agent.toolset", "agent.hire"}


# -- 확인 카드 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("template,source", [("", "hejo-hire"), ("base", "base")])
@async_test
async def test_head_hire_shows_the_profile_it_will_clone(hermes_home, template, source):
    async with office(hermes_home) as o:
        if template:
            o.env.fake.add_profile(template, template)
            await o.env.ok(await o.env.put("/hire-template", {"profile": template}))
        offered = await o.set("agent.hire/newbie", {"template": "writer"})
        change, = await o.finish()
        assert offered["state"] == change["state"] == "waiting"
        assert offered["target"] == change["target_label"] == ""
        assert offered["note"] == change["note"]
        assert f"{source} 프로필을 복제" in change["note"] and "되돌릴 수 없" in change["note"]
        assert o.desk.changes.get(change["id"])["after"]["clone_from"] == source
        assert not o.env.fake.calls_of("create_profile")
        result, = (await o.answer(change["card_id"]))["changes"]
        assert result["state"] == "applied" and not result["can_undo"]
        assert result["target_label"] == "" and result["note"] == change["note"]
        assert o.env.fake.calls_of("create_profile")[-1]["clone_from"] == source


@async_test
async def test_head_hire_cannot_override_the_source_in_tool_arguments(hermes_home):
    async with office(hermes_home) as o:
        result = await o.call(action="settings_set", key="agent.hire/newbie",
                              value={"template": "writer", "clone_from": "atlas"})
        assert not result["ok"]
        assert await o.finish() == []
        assert not o.env.fake.calls_of("create_profile")


@async_test
async def test_head_places_a_new_hire_only_after_hiring_is_confirmed(hermes_home):
    async with office(hermes_home, "작가 newbie를 고용해 줘") as o:
        project, _ = await new_topic(o.env, name="편집")
        await o.set("agent.hire/newbie", {"template": "writer"})
        change, = await o.finish()
        assert (await o.answer(change["card_id"]))["changes"][0]["state"] == "applied"

        def members():
            return {m["profile"] for m in o.env.runtime.service.get_project(project)["members"]}

        before = members()
        assert "newbie" not in before
        _, session, gate = await ask_head(o.env, o.topic, "편집 프로젝트에 newbie를 배치해 줘")
        try:
            second = Office(o.env, o.topic, session, gate)
            assert (await second.set("project.member/newbie", True, project_id=project))["state"] == "applied"
        finally:
            gate.open()
        assert members() == before | {"newbie"}


@async_test
async def test_head_hire_stops_when_clone_source_changed(hermes_home):
    async with office(hermes_home) as o:
        o.env.fake.add_profile("base", "base")
        await o.set("agent.hire/newbie", {"template": "writer"})
        change, = await o.finish()
        await o.env.ok(await o.env.put("/hire-template", {"profile": "base"}))
        result, = (await o.answer(change["card_id"]))["changes"]
        assert result["state"] == "stale"
        assert not o.env.fake.calls_of("create_profile")


@async_test
async def test_head_hire_rechecks_the_source_after_card_validation(hermes_home, monkeypatch):
    async with office(hermes_home) as o:
        o.env.fake.add_profile("base", "base")
        await o.set("agent.hire/newbie", {"template": "writer"})
        change, = await o.finish()
        hire = o.env.runtime.service.hire

        async def change_before_hire(body, **kwargs):
            await o.env.ok(await o.env.put("/hire-template", {"profile": "base"}))
            return await hire(body, **kwargs)

        monkeypatch.setattr(o.env.runtime.service, "hire", change_before_hire)
        result, = (await o.answer(change["card_id"]))["changes"]
        assert result["state"] == "failed" and "다시 요청" in result["note"]
        assert not o.env.fake.calls_of("create_profile")


@async_test
async def test_hire_card_without_a_source_from_older_server_is_stale(hermes_home):
    async with office(hermes_home) as o:
        # 0.8.19의 고용 카드에는 복제 원본이 없다. 원본을 알 수 없으므로 그대로 고용하지 않는다.
        old = o.desk.changes.add(
            head_profile=HEAD, topic_id=o.topic, delivery_id="old", origin_key="old", digest="old",
            key="agent.hire/newbie", area="agent", at=At(item="newbie"), label="새 직원 고용: newbie", target_label="",
            before=None, after={"template": "writer", "display_name": "newbie"}, before_label="없음",
            after_label="newbie (작가)", note="고용은 되돌릴 수 없어요.", mac_only=False, undoable=False, state="waiting")
        result, = (await o.answer(old["card_id"]))["changes"]
        assert result["state"] == "stale"
        assert not o.env.fake.calls_of("create_profile")


@async_test
async def test_risky_settings_wait_for_one_card(hermes_home):
    """AC-3·5·10·11: 카드 항목은 말만으로 바뀌지 않고, 한 답의 카드는 하나이며, 고른 줄만 한 번 적용된다."""
    async with office(hermes_home) as o:
        async def config():
            return await o.env.ok(await o.env.get("/agents/atlas/config"))
        before = await config()
        mode = "smart" if before["approvals"]["mode"] != "smart" else "manual"
        first = await o.set("agent.approval_mode", mode, profile="atlas")
        second = await o.set("agent.approval_mode", mode, profile="mira")
        assert first["state"] == second["state"] == "waiting"
        assert (await config())["approvals"]["mode"] == before["approvals"]["mode"]
        changes = await o.finish()
        card, = {c["card_id"] for c in changes}
        assert (await o.view())["setting_waiting"] is True and await o.waits() == [o.topic]
        done = await o.answer(card, only=[first["change_id"]])
        assert {c["id"]: c["state"] for c in done["changes"]} == {first["change_id"]: "applied", second["change_id"]: "denied"}
        assert (await config())["approvals"]["mode"] == mode
        assert "setting_waiting" not in done["topic"] and await o.waits() == []
        writes = len(o.env.fake.calls_of("update_config"))
        again = await o.answer(card)
        assert {c["state"] for c in again["changes"]} == {"applied", "denied"}
        assert len(o.env.fake.calls_of("update_config")) == writes


@async_test
async def test_card_expires_without_a_press(hermes_home):
    """AC-4·14: 아무도 누르지 않아도 24시간 뒤 주기 작업이 닫고, 갱신 이벤트가 나가고, '내 답 필요'에서 빠진다."""
    async with office(hermes_home) as o:
        await o.set("agent.approval_mode", "off", profile="atlas")
        change, = await o.finish()
        seq = o.env.runtime.bus.last_seq
        o.env.clock.advance(24 * 3600 + 1)
        await o.desk.tick()
        assert (await o.changes())[0]["state"] == "expired" and await o.waits() == []
        assert [("setting_waiting" in t) for t in o.events(seq)] == [False]
        late = await o.answer(change["card_id"])
        assert late["changes"][0]["state"] == "expired"


@async_test
async def test_archiving_the_topic_closes_its_card(hermes_home):
    """AC-14: 카드만 기다리는 주제는 보관할 수 있고, 보관을 풀어도 카드는 되살아나지 않는다."""
    async with office(hermes_home) as o:
        await o.set("agent.approval_mode", "off", profile="atlas")
        await o.finish()
        await o.env.ok(await o.env.post(f"/topics/{o.topic}/archive"))
        await o.env.ok(await o.env.post(f"/topics/{o.topic}/unarchive"))
        assert (await o.changes())[0]["state"] == "expired" and await o.waits() == []


@async_test
async def test_switching_the_head_by_card(hermes_home):
    """AC-14: 카드로 헤드를 바꾼 줄은 적용됨으로 남고, 이전 헤드의 다른 줄은 되돌릴 수 없다."""
    async with office(hermes_home) as o:
        await o.set("agent.reasoning", "high", profile="atlas")
        row = await o.set("head.profile", "mira")
        assert row["state"] == "waiting"
        await o.finish()
        card = next(c["card_id"] for c in await o.changes() if c["card_id"])
        done = await o.answer(card)
        assert done["changes"][0]["state"] == "applied"
        assert (await o.env.ok(await o.env.get("/head")))["profile"] == "mira"
        plain = next(c for c in await o.changes() if c["key"] == "agent.reasoning")
        assert plain["state"] == "applied" and plain["can_undo"] is False


# -- 맥 앱 설정 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_app_setting_is_done_only_after_the_mac_reports(hermes_home):
    """AC-7: 맥에 보낸 것은 `sent`이고, 맥이 다시 읽은 값을 보고해야 `applied`다. 맥은 갱신 이벤트로 읽을 때를 안다."""
    async with office(hermes_home) as o:
        await o.report(values={"app.theme": "light"})
        seq = o.env.runtime.bus.last_seq
        row = await o.set("app.theme", "dark")
        assert row["state"] == "sent" and row["before"] != "알 수 없음"
        assert any(t.get("app_request") for t in o.events(seq))
        wanted = await o.env.ok(await o.env.get("/app-settings", device_id=MAC))
        revision = wanted["values"]["app.theme"]["revision"]
        assert wanted["values"]["app.theme"]["value"] == "dark"
        assert (await o.finish())[0]["state"] == "sent" and await o.waits() == []
        await o.report(seen=revision, values={"app.theme": "dark"}, results=[{"key": "app.theme", "revision": revision, "ok": True}])
        change, = await o.changes()
        assert change["state"] == "applied" and change["can_undo"] and "app_request" not in await o.view()


@async_test
async def test_mac_only_step_runs_on_the_mac_that_pressed(hermes_home):
    """서버 전환·로그아웃·업데이트: 웹앱에서 누르면 기다리는 채로 남고, 맥에서 누르면 그 맥에만 간다. 24시간 보고가 없으면 결과 미확인."""
    async with office(hermes_home) as o:
        await o.report()
        await o.report(device="mac-example-2")
        assert (await o.set("app.logout", True))["state"] == "waiting"
        change, = await o.finish()
        assert change["mac_only"] is True
        assert (await o.answer(change["card_id"]))["changes"][0]["state"] == "waiting"
        assert (await o.answer(change["card_id"], device_id=MAC))["changes"][0]["state"] == "sent"
        assert "app.logout" in (await o.env.ok(await o.env.get("/app-settings", device_id=MAC)))["values"]
        assert "app.logout" not in (await o.env.ok(await o.env.get("/app-settings", device_id="mac-example-2")))["values"]
        o.env.clock.advance(24 * 3600 + 1)
        await o.desk.tick()
        assert (await o.changes())[0]["state"] == "unconfirmed"


@pytest.mark.parametrize("screen,place", [("vault", "설정 > 금고"), ("macPreview", "설정 > 관제실")])
@async_test
async def test_open_a_screen_on_the_mac(hermes_home, screen, place):
    """AC-12: 가장 최근에 쓴 맥 하나만 화면 열기를 받고, 열었다고 알리면 헤드가 안다."""
    async with office(hermes_home) as o:
        await o.report(device="mac-example-2")
        o.env.clock.advance(5)
        await o.report()
        seq = o.env.runtime.bus.last_seq
        asked = asyncio.create_task(o.call(action="settings_open", screen=screen))
        await wait_for(lambda: any(t.get("app_request") for t in o.events(seq)))
        assert "open" not in await o.env.ok(await o.env.get("/app-settings", device_id="mac-example-2"))
        request = (await o.env.ok(await o.env.get("/app-settings", device_id=MAC)))["open"]
        assert request["screen"] == screen
        await o.report(opened=request["id"])
        row, = (await asked)["rows"]
        assert row["opened"] is True and row["place"] == place


# -- 처음 문제: 개발팀장 -------------------------------------------------------------------------------------------------
@async_test
async def test_head_assigns_the_dev_lead_then_starts_development(hermes_home, tmp_path):
    """T-6: 팀장이 없다는 사유를 받은 헤드가 스스로 지정하고 이어서 개발을 맡긴다."""
    async with office(hermes_home) as o:
        _service, jobs = await attached(o.env, tmp_path)
        with jobs._txn() as db:
            db.execute("DELETE FROM studio_leads")  # 아직 지정하지 않은 상태(앱과 도구에는 지정 해제가 없다)
        refused = await o.call(action="dev_start", title="글자 크기", instruction="키워 주세요")
        assert refused["ok"] is False and "studio.lead" in refused["error"]
        assert (await o.set("studio.lead", LEAD))["state"] == "applied"
        started = await o.call(action="dev_start", title="글자 크기", instruction="키워 주세요")
        assert started["ok"], started
        assert o.env.runtime.store.scalar("SELECT COUNT(*) FROM studio_jobs WHERE head_topic_id = ?", (o.topic,)) == 1


# -- 옛 채팅 관리 --------------------------------------------------------------------------------------------------------
@async_test
async def test_head_gets_the_sentence_and_the_new_tool_guide(hermes_home):
    """AC-13·R6: 헤드에게 보낸 설정 문장은 헤드의 턴이 되고 안내문이 새 도구를 가리킨다. 다른 직원에게는 옛 안내 그대로다."""
    old = "‘도구 이름 켜줘’로 요청하도록"
    async with office(hermes_home, "web 도구 검색이 왜 안 되는지 보고 켜줘") as o:
        head_turn = turns(o.env, HEAD)[-1]
        assert "settings_set으로 켜고" in head_turn["context_block"] and old not in head_turn["context_block"]
        await o.finish()
        before = len(turns(o.env, HEAD))
        o.env.fake.script(HEAD, Complete(text="확인했어요"))
        await o.env.ok(await o.env.post(f"/topics/{o.topic}/messages", {"text": "web 도구 켜줘", "to": [HEAD]}), 201)
        await wait_for(lambda: len(turns(o.env, HEAD)) > before)
        await o.env.idle()
        _project, topic = await new_topic(o.env, title="다른 직원", name="다른 일")
        before = len(turns(o.env, "atlas"))
        await o.env.ok(await o.env.post(f"/topics/{topic}/messages", {"text": "오늘 뉴스 검색해 줘", "to": ["atlas"]}), 201)
        await wait_for(lambda: len(turns(o.env, "atlas")) > before)
        assert old in turns(o.env, "atlas")[-1]["context_block"]
        await o.env.idle()


# -- 빠진 설정 막기(T-5) -------------------------------------------------------------------------------------------------
# 설정 화면의 항목마다 헤드가 바꾸는 줄이거나, 화면만 열어 주거나, 정보만 보이는 것이어야 한다.
ANCHOR_ROWS = {
    "bodySize": "app.body_size", "sendKey": "app.send_key", "sendMode": "app.send_mode", "toolDisplay": "app.tool_display",
    "retry": "app.message_buttons", "formatGuide": "project.format_guide", "events": "app.notify_kinds",
    "display": "app.notify_display", "sound": "app.notify_sound", "petName": "app.pet_name", "petSize": "app.pet_size",
    "bubble": "app.pet_bubble", "reply": "app.pet_reply", "threeTap": "app.three_tap", "resetPet": "app.pet_position",
    "employee": "agent.hire", "approval": "agent.approval_mode", "timeout": "agent.approval_timeout", "model": "agent.model",
    "reasoning": "agent.reasoning", "tools": "agent.toolset", "skills": "agent.skill", "agentFormat": "agent.format_guide",
    "studioDevelopment": "studio.lead", "studioDefaults": "studio.dev_defaults", "folder": "project.default_folder",
    "archive": "topic.archived",
    "loginItem": "app.login_item", "menuBar": "app.menu_bar", "hotKey": "app.hot_key", "keyCombo": "app.hot_key_combo",
    "theme": "app.theme", "motion": "app.reduce_motion", "servers": "app.server_switch", "login": "app.logout",
    "update": "app.update", "head": "head.profile", "headMemoryProfile": "head.memory_profile", "headScope": "agent.managed",
    "hireTemplate": "head.hire_template", "agentHeadManaged": "agent.managed", "controlRoomBox": "app.control_room_box",
    "headProactive": "head.proactive_enabled", "ratingFeedback": "head.rating_feedback", "headVoice": "head.voice",
}
OPEN_ONLY = {"permission", "preview", "macPreview", "headMemory", "vault", "studioAccounts", "studioDevices"}
INFO_ONLY = {"status", "version", "logs", "diagnostics"}


def test_every_setting_on_screen_is_covered():
    swift = REPO_ROOT / "apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/SettingsAnchor.swift"
    body = Path(swift).read_text(encoding="utf-8").split("var tab:", 1)[0]
    anchors = {name.strip() for line in re.findall(r"^    case (.+)$", body, re.MULTILINE) for name in line.split(",")}
    assert anchors == set(ANCHOR_ROWS) | OPEN_ONLY | INFO_ONLY
    keys = {row.key for row in all_rows()}
    assert set(ANCHOR_ROWS.values()) <= keys, set(ANCHOR_ROWS.values()) - keys
    assert OPEN_ONLY <= set(SCREENS) <= anchors


def test_cards_are_only_for_the_agreed_settings():
    """사용자가 정한 확인 카드 목록(2026-12-25, 문자는 2026-12-26)과 표가 같다. 카드가 늘거나 줄면 여기서 걸린다."""
    agreed = {"agent.model", "agent.approval_mode", "agent.toolset", "agent.hire", "head.profile", "project.delete", "topic.delete",
              "app.server_add", "app.server_switch", "app.server_remove", "app.logout", "app.update",
              "head.sms", "head.sms_alerts"}
    risky = {row.key for row in all_rows() if any(row.card(a, b) for a, b in ((False, True), ("a", "b"), ("a", None), (False, None)))}
    assert risky == agreed
