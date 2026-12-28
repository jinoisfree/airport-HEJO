"""헤드 도구의 설정 동작 `settings_list`·`settings_set`·`settings_open`과 개발 거절 문장 시험(T-2, REQ-3·REQ-6의 헤드 쪽, AC-6·9).

설정 창구는 가짜다. 가짜의 오류에는 일부러 경로와 값을 넣는다(도구가 옮기면 시험이 잡는다).
"""

from __future__ import annotations

import pytest

from harness import async_test
from hejo_app.errors import ApiError
from hejo_app.head.connect import PRIVATE_SESSION
from hejo_app.head.recall import GUIDE_TEXT, SETTINGS_GUIDE
from hejo_app.head.tool import (
    DEV_LEAD_CHAT,
    DEV_NO_LEAD,
    DEV_NO_TARGET,
    DEV_NOT_READY,
    DEV_REJECTED,
    INVALID_ARGS,
    NOT_ALLOWED,
    SETTINGS_NO_ORIGIN,
    SETTINGS_RELAY_TURN,
    SETTINGS_UNAVAILABLE,
    TOOL_SCHEMA,
    UNAVAILABLE,
    WAKE_ACTIONS,
    WAKE_TURN,
    HeadOps,
)
from hejo_app.head.types import Refused
from hejo_app.head_settings.rows_app import SCREENS

from .test_tool import World, clean
from .test_tool_dev import START, TELL, FakeDev, Private, api_error
from .test_tool_dev import refused as dev_refused
from .test_tool_schedule import office

SECRET = "/" + "work/secret/값"
LIST = {"action": "settings_list"}
SET = {"action": "settings_set", "key": "agent.model", "value": "m-large"}
OPEN = {"action": "settings_open", "screen": "vault"}
ACTIONS = [LIST, SET, OPEN]
WRITES = [SET, OPEN]


def by_action(command: dict) -> str:
    return command["action"]


class FakeSettings:
    """`SettingsP`의 대역. 받은 인자를 그대로 적는다."""

    def __init__(self):
        self.calls: list[tuple[str, dict]] = []
        self.error: Exception | None = None

    def _take(self, name: str, args: dict) -> None:
        self.calls.append((name, args))
        if self.error:
            raise self.error

    def list(self, **args):
        self._take("list", args)
        return [{"key": "agent.model", "value": "m-small", "card": False}, {"key": "studio.lead", "value": None, "card": False}]

    def set(self, **args):
        self._take("set", args)
        return {"change_id": "hsc_1", "key": args["key"], "state": "applied"}

    def open(self, **args):
        self._take("open", args)
        return {"screen": args["screen"], "label": "직원별 금고", "place": "설정 > 금고", "opened": True}


def running(w: World, message_id: str, **values) -> str:
    """헤드가 그 글에 답하기 시작한다. 실제 엔진처럼 전달에 쓰는 중인 답 메시지를 단다."""
    w.store.run("UPDATE deliveries SET state = 'done' WHERE state = 'running'")
    w.delivery = w.seed.delivery(message_id, w.ts)
    reply = w.seed.agent(w.t_head, "hera", "", state="streaming")
    w.store.run("UPDATE messages SET delivery_id = ? WHERE id = ?", (w.delivery, reply))
    turn(w, reply_message_id=reply, **values)
    return w.delivery


def turn(w: World, **values) -> None:
    """지금 답하고 있는 전달의 값을 바꾼다."""
    w.store.run(f"UPDATE deliveries SET {', '.join(f'{k} = ?' for k in values)} WHERE id = ?", (*values.values(), w.delivery))


@pytest.fixture
def s(mem, seed, store) -> World:
    """hera가 t_head에서 사용자 글 하나에 답하는 중이고 설정 창구와 개발 어댑터가 붙은 세계."""
    w = World(mem, seed, store)
    w.settings, w.dev = FakeSettings(), FakeDev()
    w.ops = HeadOps(mem, w.scope, w.search, w.connector, clean, dev=lambda: w.dev, settings=lambda: w.settings)
    running(w, w.origin)
    return w


def refused(out: dict) -> str:
    """거절 한 줄. 가짜 오류의 경로와 값이 없어야 한다."""
    assert set(out) == {"ok", "error"} and out["ok"] is False
    assert "secret" not in out["error"] and "conflict" not in out["error"]
    return out["error"]


# -- 스키마와 안내 -------------------------------------------------------------------------------------------------------
def test_schema_fields():
    props = TOOL_SCHEMA["parameters"]["properties"]["command"]["properties"]
    assert props["area"]["enum"] == ["studio", "agent", "head", "project", "topic", "app"]
    assert "type" not in props["value"]  # 아무 JSON 값
    assert props["key"]["type"] == props["screen"]["type"] == "string"
    assert not any(action.startswith("settings") for action in WAKE_ACTIONS)


def test_description_and_guide_explain_settings():
    description = TOOL_SCHEMA["description"]
    for text in (description, GUIDE_TEXT):
        assert SETTINGS_GUIDE in text
        for phrase in ("설정 화면으로 보내지 않고", "settings_list로 key를 찾아 settings_set으로", "꺼진 도구 켜기도 여기서",
                       "부탁한 것만 바꾸고", "한 답에서 모두 부릅니다", "applied나 same일 때만 바꿨다고", "확인 카드를 눌러 달라고 말하고 다시 부르지",
                       "아직 확인되지 않았다는", "다시 시도하지 않습니다", "settings_open으로 화면만", "대신 누르거나 승인할 수 없습니다"):
            assert phrase in text, phrase
        assert "켜줘" not in text
    for phrase in ("settings_list {area?, profile?, project_id?}", "settings_set {key, value, profile?, project_id?, topic_id?}",
                   "settings_open {screen}", "settings_set과 settings_open은 사용자 글에 답하는 턴에서만"):
        assert phrase in description, phrase


def test_screens_named_in_the_description_exist():
    for screen in ("vault", "login", "permission", "studioAccounts", "employee", "preview", "headMemory"):
        assert f"{screen}(" in TOOL_SCHEMA["description"] and screen in SCREENS


# -- 인자 전달 ------------------------------------------------------------------------------------------------------------
def test_list_passes_the_current_topic_and_filters(s):
    rows = s.call(LIST)
    assert rows == {"ok": True, "rows": [{"key": "agent.model", "value": "m-small", "card": False},
                                         {"key": "studio.lead", "value": None, "card": False}]}
    s.call({**LIST, "area": "agent", "profile": "mira", "project_id": s.p1})
    assert s.settings.calls == [
        ("list", {"topic_id": s.t_head, "area": None, "profile": None, "project_id": None}),
        ("list", {"topic_id": s.t_head, "area": "agent", "profile": "mira", "project_id": s.p1})]


def test_set_passes_identity_origin_and_target(s):
    assert s.call(SET) == {"ok": True, "rows": [{"change_id": "hsc_1", "key": "agent.model", "state": "applied"}]}
    here = {"head_profile": "hera", "topic_id": s.t_head, "delivery_id": s.delivery, "origin_key": s.origin}
    assert s.settings.calls == [
        ("set", {**here, "key": "agent.model", "value": "m-large", "profile": None, "project_id": None, "target_topic_id": None})]
    s.call({**SET, "profile": "atlas", "project_id": s.p1, "topic_id": s.t_work})  # 관리를 끈 직원도 설정 대상이다
    assert s.settings.calls[1:] == [
        ("set", {**here, "key": "agent.model", "value": "m-large", "profile": "atlas", "project_id": s.p1, "target_topic_id": s.t_work})]


def test_open_passes_the_screen_and_origin(s):
    assert s.call(OPEN) == {"ok": True, "rows": [{"screen": "vault", "label": "직원별 금고", "place": "설정 > 금고", "opened": True}]}
    assert s.settings.calls == [("open", {"screen": "vault", "topic_id": s.t_head, "origin_key": s.origin})]


@pytest.mark.parametrize("value", [None, False, True, 0, 13.5, "", "글", [], ["a", None], {"on": True, "names": ["a"]}])
def test_value_is_any_json_value(s, value):
    assert s.call({**SET, "value": value})["ok"] is True
    got = s.settings.calls[0][1]["value"]
    assert got == value and type(got) is type(value)


def test_missing_value_is_not_null(s):
    assert s.call({"action": "settings_set", "key": "studio.lead"}) == {"ok": False, "error": INVALID_ARGS}
    assert s.settings.calls == []
    assert s.call({"action": "settings_set", "key": "studio.lead", "value": None})["ok"] is True


@pytest.mark.parametrize("command", [
    {**LIST, "area": "vault"},
    {**LIST, "area": 1},
    {**LIST, "topic_id": "t"},
    {**LIST, "key": "agent.model"},
    {**LIST, "profile": "mi\x00ra"},
    {"action": "settings_set", "value": 1},
    {**SET, "key": 3},
    {**SET, "key": None},
    {**SET, "key": "agent\x00model"},
    {**SET, "value": "글\ud800"},
    {**SET, "value": {"names": ["a\x00"]}},
    {**SET, "value": {"a\x00": 1}},
    {**SET, "profile": ["mira"]},
    {**SET, "confirm": True},       # 카드를 건너뛰는 인자는 없다
    {**SET, "card": False},
    {**SET, "area": "agent"},
    {**SET, "turn": "d_1"},         # 안에서 쓰는 이름도 인자로 받지 않는다
    {**SET, "origin_key": "m_1"},
    {"action": "settings_open"},
    {**OPEN, "screen": 1},
    {**OPEN, "screen": "vault\x00"},
    {**OPEN, "value": 1},
    {**OPEN, "profile": "mira"},
])
def test_bad_arguments(s, command):
    assert s.call(command) == {"ok": False, "error": INVALID_ARGS}
    assert s.settings.calls == []


# -- 신원과 턴 조건(AC-6). 거절하면 창구를 부르지 않는다 -----------------------------------------------------------------------
@pytest.mark.parametrize("command", ACTIONS, ids=by_action)
def test_only_the_head_in_its_topic_session(s, command):
    s.seed.session(s.t_work, "mira", "hs-m")
    denied = {"ok": False, "error": NOT_ALLOWED}
    assert s.call(command, profile="mira", session="hs-m") == denied     # 헤드가 아닌 프로필
    assert s.call(command, profile="hera", session="hs-free") == denied  # 헤드의 HEJO 주제가 아닌 세션
    assert s.call(command, profile="hera", session="hs-m") == denied     # 다른 직원의 세션
    assert s.settings.calls == []


@pytest.mark.parametrize("command", ACTIONS, ids=by_action)
def test_wake_turn_is_refused(s, command):
    turn(s, head_wake="wake_0001")
    assert refused(s.call(command)) == WAKE_TURN
    assert s.settings.calls == []


@pytest.mark.parametrize("command", WRITES, ids=by_action)
def test_turn_answering_a_staff_report_is_refused(s, command):
    turn(s, head_relay="dg_0001")
    assert refused(s.call(command)) == SETTINGS_RELAY_TURN
    assert s.settings.calls == []


@pytest.mark.parametrize("command", WRITES, ids=by_action)
def test_private_conversation_turn_is_refused(s, command):
    s.ops.external = Private()
    assert refused(s.call(command)) == PRIVATE_SESSION
    assert s.settings.calls == []


@pytest.mark.parametrize("command", WRITES, ids=by_action)
def test_follow_up_turn_is_refused(s, command):
    """후속 답 차례의 전달은 원래 사용자 글을 가리키지만 사용자가 지금 부탁한 것이 아니다."""
    base = s.delivery
    running(s, s.origin, follow_up_of=base)
    assert s.mem.answering_turn(s.ts).message.id == s.origin
    assert refused(s.call(command)) == SETTINGS_NO_ORIGIN
    assert s.settings.calls == []


@pytest.mark.parametrize("command", WRITES, ids=by_action)
def test_turn_without_the_users_own_message_is_refused(s, command):
    for writer in ("head", "system", None):                # 헤드가 대신 쓴 글, 알림, 글쓴이를 모르는 글
        s.store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, s.origin))
        assert refused(s.call(command)) == SETTINGS_NO_ORIGIN, writer
    s.store.run("UPDATE messages SET written_by = 'user' WHERE id = ?", (s.origin,))
    turn(s, state="done")
    assert refused(s.call(command)) == SETTINGS_NO_ORIGIN  # 답하는 중이 아니다
    running(s, s.seed.agent(s.t_head, "hera", "헤드가 쓴 글"))
    assert refused(s.call(command)) == SETTINGS_NO_ORIGIN  # 사용자 글이 아닌 글에 답하는 전달
    assert s.settings.calls == []
    running(s, s.seed.user(s.t_head, "설정 바꿔 줘", ["hera"]))
    assert s.call(command)["ok"] is True                   # 다음 사용자 글에서는 된다


def test_list_reads_in_the_same_turns_as_other_reads(s):
    """`schedule_list`·`dev_list`처럼 읽기는 보고·후속 답·개인 대화 참고 턴에서도 된다."""
    turn(s, head_relay="dg_0001")
    assert s.call(LIST)["ok"] is True
    turn(s, head_relay=None)
    running(s, s.origin, follow_up_of=s.delivery)
    assert s.call(LIST)["ok"] is True
    s.ops.external = Private()
    assert s.call(LIST)["ok"] is True


@async_test
async def test_a_real_running_turn_is_accepted(hermes_home):
    """실제 엔진이 만든 헤드의 답하는 중인 전달에서 받고, 보고 전달로 바꾸면 거절한다."""
    async with office(hermes_home) as w:
        desk = FakeSettings()
        w.env.runtime.head.ops.settings = lambda: desk
        for command in ACTIONS:
            assert (await w.call(command))["ok"] is True, command
        assert desk.calls[1][1]["origin_key"] == w.origin and desk.calls[1][1]["topic_id"] == w.topic
        w.delivery(head_relay="dg_0001")
        for command in WRITES:
            assert await w.no(command) == SETTINGS_RELAY_TURN
        assert len(desk.calls) == 3
        w.delivery(head_relay=None)


# -- 창구의 거절과 오류 -----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("command", ACTIONS, ids=by_action)
def test_without_the_settings_desk(s, command):
    desk, s.settings = s.settings, None
    assert refused(s.call(command)) == SETTINGS_UNAVAILABLE   # 부를 때 None
    s.settings = desk
    assert s.call(command)["ok"] is True                      # 부를 때마다 찾는다
    s.ops.settings = None
    assert refused(s.call(command)) == SETTINGS_UNAVAILABLE   # 주입 없음


@pytest.mark.parametrize("command", ACTIONS, ids=by_action)
def test_refusal_passes_and_unexpected_errors_hide_details(s, command, caplog):
    s.settings.error = Refused("그런 설정이 없습니다.")
    assert refused(s.call(command)) == "그런 설정이 없습니다."
    for error in (RuntimeError(SECRET), ApiError(409, "conflict", SECRET, {"path": SECRET})):
        s.settings.error = error
        assert refused(s.call(command)) == UNAVAILABLE
    assert "secret" not in caplog.text


# -- 개발팀장 거절 사유(AC-9) -----------------------------------------------------------------------------------------------
@pytest.mark.parametrize("status", [403, 404, 409, 422, 503])
@pytest.mark.parametrize("mark,reason", [("no_lead", DEV_NO_LEAD), ("no_target", DEV_NO_TARGET), ("lead_chat", DEV_LEAD_CHAT)])
def test_dev_refusal_by_cause(s, status, mark, reason):
    """상태 코드가 아니라 서비스가 밝힌 원인으로 문장을 고른다."""
    s.dev.error = api_error(status, {"head": mark})
    assert dev_refused(s.call(START)) == reason
    assert dev_refused(s.call({**TELL, "topic_id": "t_any"})) == reason


def test_dev_refusal_sentences():
    assert len({DEV_NO_LEAD, DEV_NO_TARGET, DEV_LEAD_CHAT, DEV_REJECTED}) == 4
    assert "settings_set의 studio.lead" in DEV_NO_LEAD and "사용자에게 물으세요" in DEV_NO_LEAD
    assert "서버 관리자가 서버에서 등록" in DEV_NO_TARGET and "바꿀 수 없다고" in DEV_NO_TARGET and "studio.lead" not in DEV_NO_TARGET
    assert "잠시 뒤 다시 시도" in DEV_LEAD_CHAT


@pytest.mark.parametrize("details", [None, {"head": "something_new"}, {"head": None}])
def test_unmarked_dev_refusal_does_not_guess(s, details):
    for status in (403, 404, 422):
        s.dev.error = api_error(status, details)
        assert dev_refused(s.call(START)) == DEV_REJECTED
    assert "팀장" not in DEV_REJECTED and "저장소" not in DEV_REJECTED
    s.dev.error = api_error(503, {"head": "refused", "reason": "daemon_stopped"})  # 준비 미충족은 그대로 준비 미충족이다
    assert dev_refused(s.call({**TELL, "topic_id": "t_any"})) == DEV_NOT_READY
