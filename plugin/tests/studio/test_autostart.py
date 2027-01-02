"""헤드가 맡긴 개발의 저절로 시작(계약 6절 **헤드가 맡긴 개발의 시작**·**개발 기본값**). 가짜 연결부·가짜 플러그인·가짜 대화, 실제
SQLite·임시 git 저장소·실제 개발 기본값.

보호하는 것: 허락한 값으로 정확히 한 번 시작(사용자가 먼저 고름, 답 유실, 저장 직후 끊김, 재시작), 거절의 세 갈래, 쓸 수 없는 모델이면
바꾸지 않고 멈추고 한 번만 알림, 그 카드로 사용자가 시작할 수 있음, 이 개발만의 값, 발주의 계획 모델, 허락이 없는 작업은 그대로임.
"""

import json
import sqlite3

import pytest

from harness import TestClock
from hejo_app.dev_defaults import DevDefaults
from hejo_app.studio.development import JobService
from hejo_app.studio.paseo import PaseoUnavailable
from hejo_app.store import Store
from test_development_lead import CHOICE, CREATE, START, command, create, denied, relays, run, status, titled
from test_head_link import (  # noqa: F401 (dev·env는 fixture)
    HEAD, OTHER, HeadChat, dev, env, job_of, listed, rows, start, tell, together, unlinked, values,
)
from test_head_link import place as ordered

# 계약 6절 **개발 기본값**의 처음 값.
INITIAL = {
    "method": "parallel", "build": None,
    "plan": {"model": "claude-opus-5-6", "thinking": "high"},
    "implement": {"provider": "claude", "model": "claude-opus-5-6", "thinking": "medium"},
    "review": {"provider": "codex", "model": "gpt-6.3-astra", "thinking": "high"},
}
# 처음 값과 같은 시작 카드의 선택(계약 begin_development의 input).
PARALLEL = {"method": "parallel", "build": None, "model": INITIAL["implement"], "review": INITIAL["review"],
            "placement": "wait", "scope": CREATE["prompt"]}
STARTED = """‘표 만들기’ 개발을 시작했습니다.
- 진행 방식: 병렬개발
- 계획: claude-opus-5-6 (high)
- 구현: claude-opus-5-6 (medium)
- 검증: gpt-6.3-astra (high)"""
CARD = "시작 카드에서 직접 골라 시작해 주세요."
BEGIN = "workflow.begin-development"


def offered(id, *thinking):
    """workflow.models의 항목 하나."""
    return {"id": id, "label": id, "isDefault": False, "thinkingOptions": [{"id": t, "label": t} for t in thinking]}


class Plugin:
    """개발 흐름 플러그인의 모델 목록과 시작 대역. 시작은 흐름마다 한 번이고, 받은 requestId가 다시 오면 접수했다고 답하며 다시
    시작하지 않는다. lists의 값이 예외이면 그 목록을 읽지 못한다."""

    def __init__(self, env):
        self.env = env
        self.lists = {"claude": [offered("claude-opus-5-6", "low", "medium", "high"), offered("model-plain")],
                      "codex": [offered("gpt-6.3-astra", "medium", "high")]}
        self.asked, self.begun = [], []                 # 받은 시작 요청, 실제로 시작한 선택
        self.lost = 0                                   # 이만큼은 시작하고도 답이 오지 않는다
        self.down = 0                                   # 이만큼은 받지도 못한다
        self.refusal = None                             # 거절 문장(예외이면 그 예외)
        self.first = None                               # 요청이 닿기 직전에 일어나는 일
        env.connector.replies = {"workflow.models": self.models, BEGIN: self.begin}

    def models(self, payload):
        found = self.lists[payload["provider"]]
        if isinstance(found, Exception):
            raise found
        return {"models": found}

    def begin(self, payload):
        choice, raw = payload["choice"], self.env.connector.raw
        assert payload["id"] == raw["id"]
        self.asked.append(choice)
        if self.first is not None:
            self.first()
        if self.down:
            self.down -= 1
            raise PaseoUnavailable("unreachable", code="unavailable")
        if isinstance(self.refusal, Exception):
            raise self.refusal
        if self.refusal is not None:
            return {"ok": False, "detail": self.refusal}
        if raw["startChoice"] is not None:
            same = raw["startChoice"].get("requestId") == choice["requestId"]
            return {"ok": same, "detail": "같은 시작 요청을 이미 접수했습니다." if same else "이미 시작한 개발입니다."}
        raw.update(startChoice=choice, mode="general", phase="execute")
        self.env.connector.status = "running"
        self.begun.append(choice)
        if self.lost:
            self.lost -= 1
            raise PaseoUnavailable("timed out", code="timeout")
        return {"ok": True, "detail": "개발을 시작했습니다."}


class NoticeChat(HeadChat):
    """안내 글도 받는 대화. notices는 헤드 주제에 들어간 글이고 key마다 하나다. 헤드의 차례(sent)를 만들지 않는다."""

    def __init__(self, clock):
        super().__init__(clock)
        self.notices, self.calls = {}, []
        self.broken = self.gone = False

    def notice(self, topic_id, key, text):
        self.calls.append(key)
        if self.broken:
            raise TimeoutError("down")
        if self.gone:
            return None
        self.notices.setdefault(key, (topic_id, text))
        return f"msg_{key}"


@pytest.fixture
def auto(dev):  # noqa: F811
    """개발 기본값과 개발 흐름 플러그인이 있는 서비스. 기본값은 조립부처럼 작업과 같은 DB를 다른 연결로 읽는다."""
    dev.chat = dev.options["chat"] = NoticeChat(dev.clock)
    dev.connector.models += [
        dict(id="claude-opus-5-6", label="Opus", reasoning=[dict(id="medium", label="Medium"), dict(id="high", label="High")],
             default_reasoning="medium"),
        dict(id="model-plain", label="Plain", reasoning=[], default_reasoning=None)]
    dev.plugin = Plugin(dev)
    dev.store = Store(dev.service.db_path, TestClock())
    rooms(dev, {HEAD: "prj_head", OTHER: "prj_other", "head_topic_c": "prj_third"})
    boot(dev)
    yield dev
    dev.store.close()


def boot(env):
    """서버를 (다시) 시작한다."""
    env.service = env.make(**env.options)
    env.service.defaults = DevDefaults(env.store, env.service.flow_models)


def place(env, job, **changes):
    """팀장이 헤드가 준 제목 그대로 발주한다."""
    return ordered(env, job, **dict(dict(title="표 만들기"), **changes))


def entrusted(env, begin=True, **changes):
    """헤드가 맡기고 팀장이 발주해 시작 선택을 기다리는 개발."""
    start(env, begin=begin)
    place(env, job_of(env), **changes)
    return job_of(env)


def allowance(env):
    return json.loads(rows(env)[0]["decisions"]).get("autostart")


def notices(env):
    return list(env.chat.notices.values())


def ours(env):
    """서버가 보낸 시작 요청(사용자가 카드로 보낸 것은 뺀다)."""
    return [c for c in env.plugin.asked if c["requestId"].startswith("autostart_")]


def ticks(env, count=3):
    """주기 감시를 몇 번 돌리고, 서버를 다시 시작해 또 돌린다."""
    for _ in range(count):
        env.service.tick()
    boot(env)
    for _ in range(count):
        env.service.tick()


def press(env, request_id="req_card"):
    """사용자가 시작 카드에서 골라 누른다."""
    return run(env, job_of(env), "flow", request_id, action="begin_development", input=START)["result"]


# ---- 기본값으로 한 번 ----

def test_it_starts_exactly_once_with_the_defaults(auto):
    assert start(auto, begin=True)["start"] == INITIAL
    auto.service.tick()
    assert auto.plugin.asked == [] and allowance(auto) == {"change": {}, "values": INITIAL}     # 아직 발주 전이다
    place(auto, job_of(auto))
    [session] = auto.connector.native
    assert (session["model"], session["reasoning"]) == ("claude-opus-5-6", "high")
    auto.told.clear()
    ticks(auto)
    [choice] = auto.plugin.asked
    request_id = choice.pop("requestId")
    assert choice == dict(PARALLEL, version=12)
    assert notices(auto) == [(HEAD, STARTED)] and len(auto.chat.calls) == 1
    saved = allowance(auto)
    request = saved.pop("request")
    binding = request.pop("binding")
    assert saved == {"change": {}, "values": INITIAL, "end": "started"}
    assert request == {"request_id": request_id, "input": PARALLEL}
    assert binding["workflow_id"] == auto.connector.raw["id"] and binding["session"] == "ses_example_1"
    assert binding["generation"]
    assert status(auto, job_of(auto))["job"]["flow"]["start"]["choice"]["method"] == "parallel"


def test_the_user_is_not_called_and_the_choice_is_not_told_as_paseo(auto):
    """저절로 시작할 개발은 시작 카드를 알리지 않고, 서버의 선택을 사용자가 Paseo 앱에서 고른 것으로 알리지 않는다."""
    entrusted(auto)
    auto.told.clear()
    auto.seen.clear()
    auto.service.tick()
    auto.connector.status = "idle"
    ticks(auto)
    assert relays(auto) == [] and len(auto.plugin.begun) == 1
    assert "start" not in [v["attention"] for v in [*auto.seen, values(auto)]]
    assert [s[0] for s in auto.chat.sent] == ["topic_1"]                      # 첫 글뿐이고 안내 글은 헤드의 차례가 아니다


# ---- 사용자가 먼저 ----

@pytest.mark.parametrize("chosen", [dict(startChoice=CHOICE, phase="execute"), dict(brainstorm=True), dict(mode="general")])
def test_a_choice_the_user_already_made_stays(auto, chosen):
    entrusted(auto)
    auto.connector.raw.update(chosen)
    ticks(auto)
    assert auto.plugin.asked == [] and notices(auto) == [] and allowance(auto)["end"] == "user"
    assert len(titled(auto, "Paseo 앱에서 진행 방식을 골랐어요")) == ("startChoice" in chosen)


def unreadable(*args, **kwargs):
    raise PaseoUnavailable("down", code="timeout")


@pytest.mark.parametrize("unread", [None, "pending_questions", "tabs"])
def test_after_brainstorming_the_user_starts_with_the_card(auto, monkeypatch, unread):
    entrusted(auto)
    auto.connector.raw["brainstorm"] = True
    with monkeypatch.context() as patch:
        if unread:
            patch.setattr(auto.connector, unread, unreadable)
        auto.service.tick()
    observed = allowance(auto)
    auto.connector.raw["brainstorm"] = False
    ticks(auto)
    assert auto.plugin.asked == [] and len(titled(auto, "시작 카드가 도착했어요")) == 1
    assert observed.get("end") == "user" and "request" not in observed
    assert values(auto)["attention"] == "start" and press(auto)["ok"] is True


def test_the_card_pressed_first_wins(auto):
    entrusted(auto)
    assert press(auto)["ok"] is True
    ticks(auto)
    assert ours(auto) == [] and len(auto.plugin.begun) == 1 and auto.plugin.begun[0]["method"] == START["method"]
    assert notices(auto) == [] and titled(auto, "Paseo 앱에서 진행 방식을 골랐어요") == []


def test_a_choice_made_while_sending_wins(auto):
    """읽은 뒤 요청이 닿기 전에 사용자가 Paseo 앱에서 골랐다: 플러그인의 거절을 보고 그 선택을 그대로 둔다."""
    entrusted(auto)
    auto.plugin.first = lambda: auto.connector.raw.update(startChoice=CHOICE, phase="execute")
    ticks(auto)
    assert len(ours(auto)) == 1 and auto.plugin.begun == [] and auto.connector.raw["startChoice"] == CHOICE
    assert notices(auto) == [] and allowance(auto)["end"] == "user"
    assert len(titled(auto, "Paseo 앱에서 진행 방식을 골랐어요")) == 1


@pytest.mark.parametrize("attempt", range(5))
def test_the_card_and_the_server_together_start_it_once(auto, attempt):
    entrusted(auto)
    job = job_of(auto)
    _, pressed = together(auto.service.tick, lambda: run(auto, job, "flow", "req_card", action="begin_development", input=START))
    assert isinstance(pressed, dict) or pressed.status == 409
    ticks(auto)
    [choice] = auto.plugin.begun
    by_server = choice["requestId"].startswith("autostart_")
    assert allowance(auto)["end"] == ("started" if by_server else "user") and len(notices(auto)) == by_server
    assert (isinstance(pressed, dict) and pressed["result"]["ok"]) is not by_server


# ---- 결과를 모름 ----

@pytest.mark.parametrize("restart", [False, True])
@pytest.mark.parametrize("fault", ["lost", "down"])
def test_an_unknown_result_sends_the_same_request_again(auto, fault, restart):
    """시작했는데 답이 오지 않았거나(lost) 닿지 못했거나(down) 같은 요청을 다시 보낸다."""
    entrusted(auto)
    setattr(auto.plugin, fault, 1)
    auto.service.tick()
    assert len(auto.plugin.asked) == 1 and notices(auto) == [] and "end" not in allowance(auto)
    assert relays(auto) == []                                                 # 누가 골랐는지 아직 모른다
    auto.service.defaults.put({"method": "solo"})                             # 그 뒤 바꾼 기본값은 이 개발에 쓰지 않는다
    if restart:
        boot(auto)
    ticks(auto)
    first, second = auto.plugin.asked
    assert first == second == dict(PARALLEL, version=12, requestId=first["requestId"])
    assert len(auto.plugin.begun) == 1 and notices(auto) == [(HEAD, STARTED)] and relays(auto) == []


def cut_after_saving(env):
    """요청을 적은 직후, 보내기 전에 서버가 죽는다."""
    seen = []

    def dies(*_):
        seen.append(allowance(env))
        raise RuntimeError("killed")

    env.service.command = dies
    env.service.tick()
    [saved] = seen
    assert saved["request"]["input"] == PARALLEL and env.plugin.asked == []
    env.connector.status = "idle"
    boot(env)
    return saved["request"]["request_id"]


def test_a_cut_right_after_saving_sends_the_saved_request(auto):
    entrusted(auto)
    request_id = cut_after_saving(auto)
    auto.service.defaults.put({"method": "solo"})
    ticks(auto)
    assert auto.plugin.asked == [dict(PARALLEL, version=12, requestId=request_id)] and notices(auto) == [(HEAD, STARTED)]


@pytest.mark.parametrize("saved", [False, True], ids=["first", "retry"])
@pytest.mark.parametrize("unread", ["pending_questions", "tabs", "both", "snapshot", "flow_state"])
def test_autostart_waits_for_readable_state(auto, monkeypatch, saved, unread):
    entrusted(auto)
    request_id = cut_after_saving(auto) if saved else None
    original = allowance(auto).get("request")
    if saved:
        assert original["request_id"] == request_id and original["input"] == PARALLEL

    with monkeypatch.context() as patch:
        for method in (["pending_questions", "tabs"] if unread == "both" else [unread]):
            patch.setattr(auto.connector, method, unreadable)
        auto.service.tick()
        assert auto.plugin.asked == [] and notices(auto) == []
        assert allowance(auto).get("request") == original
    ticks(auto)
    [choice] = auto.plugin.begun
    assert choice["requestId"] == (request_id or allowance(auto)["request"]["request_id"])
    assert notices(auto) == [(HEAD, STARTED)]


@pytest.mark.parametrize("unread", ["pending_questions", "tabs"])
def test_a_choice_after_a_lost_reply_still_waits_for_readable_state(auto, monkeypatch, unread):
    entrusted(auto)
    auto.plugin.lost = 1
    auto.service.tick()
    [first] = auto.plugin.asked
    with monkeypatch.context() as patch:
        patch.setattr(auto.connector, unread, unreadable)
        auto.service.tick()
        assert auto.plugin.asked == [first] and "end" not in allowance(auto)
    ticks(auto)
    assert auto.plugin.asked == [first, first] and allowance(auto)["end"] == "started"


@pytest.mark.parametrize("method, value", [
    ("pending_questions", None), ("tabs", None), ("tabs", []),
    ("tabs", [{"id": "ses_example_1", "state": "waiting", "pending": 0},
              {"id": "side", "state": "unknown", "pending": 0}]),
])
def test_incomplete_reads_do_not_save_a_start(auto, monkeypatch, method, value):
    entrusted(auto)
    monkeypatch.setattr(auto.connector, method, lambda *args, **kwargs: value)
    auto.service.tick()
    assert auto.plugin.asked == [] and "request" not in allowance(auto)


@pytest.mark.parametrize("chosen", [dict(startChoice=CHOICE, phase="execute"), dict(brainstorm=True), dict(mode="general")])
def test_a_choice_made_while_the_server_was_down_stays(auto, chosen):
    entrusted(auto)
    cut_after_saving(auto)
    saved = allowance(auto)["request"]
    auto.connector.raw.update(chosen)
    ticks(auto)
    assert auto.plugin.asked == [] and auto.plugin.begun == [] and notices(auto) == []
    assert allowance(auto)["end"] == "user" and allowance(auto)["request"] == saved
    assert len(titled(auto, "Paseo 앱에서 진행 방식을 골랐어요")) == ("startChoice" in chosen)


def test_a_choice_after_recording_the_flow_request_is_not_overridden(auto, monkeypatch):
    entrusted(auto)
    cut_after_saving(auto)
    original = auto.service._record

    def choose(*args, **options):
        record = original(*args, **options)
        auto.connector.raw["brainstorm"] = True
        return record

    monkeypatch.setattr(auto.service, "_record", choose)
    ticks(auto)
    assert auto.plugin.asked == [] and auto.plugin.begun == [] and notices(auto) == []
    assert allowance(auto)["end"] == "user" and auto.connector.raw["brainstorm"] is True


# ---- 거절 ----

def test_a_refusal_of_our_own_start_counts_as_started(auto):
    """시작했는데 답이 유실됐고 다시 보낸 요청은 거절됐다: 흐름의 선택이 우리 요청의 것이면 시작한 것이다."""
    entrusted(auto)
    auto.plugin.lost = 1
    auto.service.tick()
    auto.plugin.refusal = "이미 시작한 개발입니다."
    ticks(auto)
    assert len(auto.plugin.begun) == 1 and allowance(auto)["end"] == "started"
    assert notices(auto) == [(HEAD, STARTED)] and relays(auto) == []


def test_a_start_receipt_confirms_our_own_request_after_the_executor_is_assigned(auto):
    entrusted(auto)
    auto.plugin.lost = 1
    auto.service.tick()
    [first] = auto.plugin.asked
    auto.connector.raw["executeAgentId"] = "ses_execute"

    ticks(auto)

    assert auto.plugin.asked == auto.plugin.begun == [first]
    assert allowance(auto)["end"] == "started" and notices(auto) == [(HEAD, STARTED)]


@pytest.mark.parametrize("refusal, reason", [
    ("먼저 저장소를 정리해 주세요.", "먼저 저장소를 정리해 주세요."),
    (PaseoUnavailable("no", code="rejected"), "개발 흐름이 이 요청을 받지 않았어요."),
])
def test_a_refused_start_stops_and_leaves_the_card(auto, refusal, reason):
    entrusted(auto)
    auto.plugin.refusal = refusal
    ticks(auto)
    assert len(auto.plugin.asked) == 1 and allowance(auto)["end"] == "stopped"
    [(topic, text)] = notices(auto)
    assert topic == HEAD and text.startswith("‘표 만들기’ 개발을 시작하지 못했습니다.\n이유: " + reason) and text.endswith(CARD)
    assert values(auto)["attention"] == "start" and len(titled(auto, "시작 카드가 도착했어요")) == 1
    auto.plugin.refusal = None
    ticks(auto)
    assert len(auto.plugin.asked) == 1                                        # 다시 시도하지 않는다
    assert press(auto)["ok"] is True and auto.plugin.begun[0]["method"] == START["method"]
    ticks(auto)
    assert len(notices(auto)) == 1 and titled(auto, "Paseo 앱에서 진행 방식을 골랐어요") == []


# ---- 쓸 수 없는 모델 ----

@pytest.mark.parametrize("codex, reason", [
    ([offered("model-other", "high")], "gpt-6.3-astra 모델은 지금 쓸 수 있는 목록에 없습니다."),
    ([offered("gpt-6.3-astra", "medium")], "gpt-6.3-astra 모델의 추론(thinking)은 medium 가운데 하나여야 합니다."),
])
def test_an_unusable_model_never_starts_with_another(auto, codex, reason):
    entrusted(auto)
    usable = auto.plugin.lists["codex"]
    auto.plugin.lists["codex"] = codex
    ticks(auto)
    assert notices(auto) == [(HEAD, f"‘표 만들기’ 개발을 시작하지 못했습니다.\n이유: {reason}\n{CARD}")]
    assert auto.plugin.asked == [] and allowance(auto)["end"] == "stopped"
    auto.plugin.lists["codex"] = usable                                       # 다시 쓸 수 있어도 저절로 시작하지 않는다
    ticks(auto)
    assert auto.plugin.asked == [] and len(auto.chat.calls) == 1
    assert values(auto)["attention"] == "start" and press(auto)["ok"] is True
    assert len(auto.plugin.begun) == 1 and ours(auto) == []


@pytest.mark.parametrize("unread", [PaseoUnavailable("down", code="timeout"), []])
def test_an_unreadable_model_list_only_waits(auto, unread):
    entrusted(auto)
    usable = auto.plugin.lists["codex"]
    auto.plugin.lists["codex"] = unread
    ticks(auto)
    assert auto.plugin.asked == [] and notices(auto) == [] and relays(auto) == [] and "end" not in allowance(auto)
    auto.plugin.lists["codex"] = usable
    ticks(auto)
    assert len(auto.plugin.begun) == 1 and notices(auto) == [(HEAD, STARTED)]


def test_solo_ignores_the_models_it_does_not_use(auto):
    entrusted(auto, begin={"method": "solo"})
    auto.plugin.lists["codex"] = [offered("model-other", "high")]
    ticks(auto)
    [choice] = auto.plugin.begun
    assert choice == dict(PARALLEL, method="solo", model=None, review=None, version=12, requestId=choice["requestId"])
    assert notices(auto) == [(HEAD, "‘표 만들기’ 개발을 시작했습니다.\n- 진행 방식: 단독개발\n- 계획: claude-opus-5-6 (high)")]


def test_an_unusable_plan_model_stops_the_order(auto):
    """허락한 계획 모델을 쓸 수 없으면 세션을 열지 않는다. 팀장이 다른 모델을 적어도 바뀌지 않는다."""
    start(auto, begin=True)
    job, usable = job_of(auto), auto.connector.models
    auto.connector.models = usable[:1]
    assert denied(503, place, auto, job).details["hold"] == "order_failed"
    assert denied(503, place, auto, job, model="model-example").details["hold"] == "order_failed"
    ticks(auto)
    assert auto.connector.native == [] and values(auto)["hold"] == "order_failed"
    [(topic, text)] = notices(auto)
    assert topic == HEAD and "계획에 쓸 claude-opus-5-6 (high) 모델을 지금 쓸 수 없습니다." in text
    assert len(auto.chat.calls) == 1
    auto.connector.models = usable                                            # 다시 쓸 수 있으면 발주는 되고 시작은 카드다
    place(auto, job)
    ticks(auto)
    assert auto.connector.native[0]["model"] == "claude-opus-5-6" and auto.plugin.asked == []
    assert values(auto)["attention"] == "start" and len(notices(auto)) == 1


# ---- 이 개발만의 값 ----

def test_the_start_object_changes_only_this_development(auto):
    change = {"method": "cross", "build": "parallel", "plan": {"model": "model-plain", "thinking": ""}, "review": None}
    result = start(auto, begin=change)
    assert result["start"] == dict(INITIAL, **change)
    assert auto.service.defaults.get() == {"values": INITIAL, "revision": 0}
    place(auto, job_of(auto))
    assert (auto.connector.native[0]["model"], auto.connector.native[0]["reasoning"]) == ("model-plain", None)
    ticks(auto)
    [choice] = auto.plugin.begun
    assert choice == dict(PARALLEL, method="cross", build="parallel", review=None, version=12, requestId=choice["requestId"])
    assert notices(auto) == [(HEAD, "‘표 만들기’ 개발을 시작했습니다.\n- 진행 방식: 교차개발(병렬모델구현)\n- 계획: model-plain\n"
                                    "- 구현: claude-opus-5-6 (medium)\n- 검증: 안 함")]
    assert start(auto, head=OTHER, origin="msg_2", begin=True)["start"] == INITIAL     # 다음 개발은 기본값 그대로다


def test_changed_defaults_apply_from_the_next_development(auto):
    first = start(auto, begin=True)
    auto.service.defaults.put({"review": None})
    assert start(auto, begin=True) == first                                   # 같은 글의 같은 요청은 처음 값이다
    assert start(auto, head=OTHER, origin="msg_2", begin=True)["start"] == dict(INITIAL, review=None)
    place(auto, job_of(auto))
    ticks(auto)
    assert auto.plugin.begun[0]["review"] == INITIAL["review"]


@pytest.mark.parametrize("first, second", [(True, False), (False, True), (True, {"method": "solo"}), ({"method": "solo"}, True),
                                           ({"review": None}, {"method": "solo"})])
def test_the_same_message_cannot_change_how_it_starts(auto, first, second):
    result = start(auto, begin=first)
    denied(409, start, auto, begin=second)
    assert start(auto, begin=first) == result and len(rows(auto)) == 1 and len(auto.chat.sent) == 1


def test_an_empty_object_is_the_same_as_the_defaults(auto):
    result = start(auto, begin={})
    assert result["start"] == INITIAL and start(auto, begin=True) == result


@pytest.mark.parametrize("code, begin, words", [
    (400, {"review": {"provider": "codex", "model": "model-ghost", "thinking": "high"}}, "model-ghost 모델은"),
    (400, {"method": "cross"}, "구현 방식(build)"),
    (400, {"scope": "전부"}, "바꿀 항목은"),
    (400, {"plan": None}, "계획(plan)은"),
    (503, True, "목록을 읽지 못했으니"),
])
def test_a_start_it_cannot_do_is_refused_before_anything_is_made(auto, code, begin, words):
    if code == 503:
        auto.plugin.lists["claude"] = []
    refused = denied(code, start, auto, begin=begin)
    assert refused.details == {"head": "start"} and words in refused.message       # 헤드 도구는 이 표시가 있어야 문장을 그대로 전한다
    assert rows(auto) == [] and auto.chat.opened == [] and auto.chat.sent == [] and auto.told == []


def test_without_defaults_only_the_card_is_possible(auto):
    auto.service.defaults = None
    assert denied(503, start, auto, begin=True).details["head"] == "start" and rows(auto) == []
    assert start(auto, begin=False)["start"] is None


# ---- 허락이 없는 작업 ----

def test_false_leaves_the_card_to_the_user(auto):
    assert start(auto, begin=False)["start"] is None
    place(auto, job_of(auto))
    ticks(auto)
    assert allowance(auto) is None and auto.plugin.asked == [] and notices(auto) == []
    assert values(auto)["attention"] == "start" and len(titled(auto, "시작 카드가 도착했어요")) == 1


def test_a_job_the_user_opened_never_starts_by_itself(auto):
    """사용자가 연 작업은 나중에 헤드의 지시로 짝이 되어도 저절로 시작하지 않는다."""
    job = create(auto, target="public")
    place(auto, job)
    ticks(auto)
    tell(auto, topic=job["topic_id"])
    ticks(auto)
    assert rows(auto)[0]["head_topic_id"] == HEAD and allowance(auto) is None
    assert auto.plugin.asked == [] and notices(auto) == [] and values(auto)["attention"] == "start"


def test_an_unpaired_job_is_left_to_the_user(auto):
    """헤드 주제가 지워져 짝이 풀리면 저절로 시작하지 않고 팀장이 시작 카드를 알린다."""
    entrusted(auto)
    with sqlite3.connect(auto.service.db_path) as db:
        db.row_factory = sqlite3.Row
        JobService.unlink_head(db, HEAD)
    ticks(auto)
    assert auto.plugin.asked == [] and notices(auto) == [] and len(titled(auto, "시작 카드가 도착했어요")) == 1


def while_models_are_read(env, change):
    """시작을 판정한 뒤 쓸 모델의 목록을 읽는 사이에 change가 한 번 일어난다."""
    read, left = env.plugin.models, [change]

    def models(payload):
        if left:
            left.pop()()
        return read(payload)

    env.connector.replies["workflow.models"] = models


def test_a_pair_broken_while_the_models_are_read_is_left_to_the_user(auto):
    """판정한 뒤 요청을 적기 전에 헤드 주제가 지워졌다: 요청을 적지도 보내지도 않고 팀장이 시작 카드를 알린다."""
    entrusted(auto)
    while_models_are_read(auto, lambda: unlinked(auto, "unlink_head", HEAD))
    ticks(auto)
    assert rows(auto)[0]["head_topic_id"] is None
    assert auto.plugin.asked == [] and notices(auto) == []
    assert allowance(auto) == {"change": {}, "values": INITIAL, "end": "unpaired"}
    assert len(titled(auto, "시작 카드가 도착했어요")) == 1 and press(auto)["ok"] is True
    assert ours(auto) == [] and len(auto.plugin.begun) == 1


@pytest.mark.parametrize("unread", ["snapshot", "pending_questions", "tabs"])
def test_autostart_losing_contact_during_model_lookup_keeps_its_request(auto, monkeypatch, unread):
    entrusted(auto)
    with monkeypatch.context() as patch:
        while_models_are_read(auto, lambda: patch.setattr(auto.connector, unread, lambda *a, **kw: None))
        auto.service.tick()
        assert auto.plugin.asked == [] and notices(auto) == []
        saved = allowance(auto)["request"]
    boot(auto)
    ticks(auto)
    assert auto.plugin.asked == [dict(PARALLEL, version=12, requestId=saved["request_id"])]


@pytest.mark.parametrize("stop, back, started", [("cancel", None, 0), ("archive", "unarchive", 0), ("pause", "resume", 1)])
def test_a_job_stopped_while_the_models_are_read_is_not_started(auto, stop, back, started):
    """요청을 적기 전에 멈춘 작업은 시작하지 않는다. 다시 움직이면 짝이 남은 작업(멈춤)만 저절로 시작한다."""
    entrusted(auto)
    auto.connector.archive = auto.connector.unarchive = lambda target: None
    job = job_of(auto)

    def stopped():
        auto.connector.status = "running"                                     # 멈춤은 일하는 중에만 받는다
        run(auto, job, stop, "req_stop")
        auto.connector.status = "idle"

    while_models_are_read(auto, stopped)
    ticks(auto)
    assert auto.plugin.asked == [] and notices(auto) == []
    assert allowance(auto) == dict({"change": {}, "values": INITIAL}, **({} if stop == "pause" else {"end": "unpaired"}))
    if back is not None:
        run(auto, status(auto, rows(auto)[0])["job"], back, "req_back")
        ticks(auto)
    assert len(auto.plugin.begun) == len(notices(auto)) == started


def test_an_unpaired_job_still_settles_the_request_it_sent(auto):
    entrusted(auto)
    auto.plugin.lost = 1
    auto.service.tick()
    with sqlite3.connect(auto.service.db_path) as db:
        db.row_factory = sqlite3.Row
        JobService.unlink_head(db, HEAD)
    ticks(auto)
    assert len(auto.plugin.begun) == 1 and allowance(auto)["end"] == "started" and "notice" not in allowance(auto)
    assert auto.chat.calls == [] and relays(auto) == []


# ---- 풀린 짝을 다른 헤드 주제가 다시 맺음 ----

def ask_from(env, head=OTHER, origin="msg_ask"):
    """다른 헤드 주제가 풀린 개발을 골라 상태만 묻는다. 그 개발이 이 주제의 짝이 된다."""
    [item] = listed(env, head)
    assert item["linked"] is False
    return tell(env, head, origin, "현재 상태만 알려 주세요. 개발을 시작하지 마세요.", topic=item["topic_id"])


def left_to_the_card(env, head=OTHER):
    """head의 짝이지만 저절로 시작하지 않고 안내도 없으며, 사용자는 시작 카드로 시작할 수 있다."""
    assert rows(env)[0]["head_topic_id"] == head
    assert env.plugin.asked == [] and notices(env) == [] and env.chat.calls == []
    assert values(env, head)["attention"] == "start" and press(env)["ok"] is True
    ticks(env)
    assert len(env.plugin.begun) == 1 and ours(env) == [] and notices(env) == []


def rooms(env, topics):
    """채팅 저장소의 주제 행. topics는 {주제: 프로젝트}다."""
    with sqlite3.connect(env.service.db_path) as db:
        for number, (topic, project) in enumerate(topics.items(), 1):
            db.execute("INSERT INTO projects (id, name, created_at, updated_at) VALUES (?, ?, '', '')", (project, project))
            db.execute("INSERT INTO topics (id, project_id, flight_no, title, created_at, updated_at) VALUES (?, ?, ?, '', '', '')",
                       (topic, project, number))


def delete_head(env):
    with sqlite3.connect(env.service.db_path) as db:
        db.row_factory = sqlite3.Row
        JobService.unlink_head(db, HEAD)
        assert db.execute("DELETE FROM topics WHERE id=?", (HEAD,)).rowcount == 1


def test_deletion_during_initial_registration_prevents_autostart(auto):
    def deleted():
        assert rows(auto) == []
        delete_head(auto)

    while_models_are_read(auto, deleted)
    denied(409, start, auto, begin=True)
    ticks(auto)
    assert rows(auto) == [] and auto.chat.opened == [] and auto.chat.sent == [] and auto.plugin.asked == []


def break_pair(env, path):
    """작업이 남는 길 하나로 짝을 푼다(계약 6절 **유지와 풀림**)."""
    if path in ("project", "lead_project"):
        rooms(env, {"topic_1": "prj_lead"})
        unlinked(env, "unlink_head_project", "prj_head" if path == "project" else "prj_lead")
    elif path == "archive":
        env.connector.archive = env.connector.unarchive = lambda target: None
        run(env, job_of(env), "archive", "req_archive")
        run(env, status(env, rows(env)[0])["job"], "unarchive", "req_back")
    elif path == "paseo":
        # Paseo에서 직접 보관했다가 푼다. 보관은 주기 처리가 알아채고, 푼 것은 상태 조회가 알아챈다(주기 처리는 보관된 작업 때문에
        # Paseo에 접속하지 않는다. 계약 6절 **보관**의 양방향).
        env.connector.archived_of = lambda targets: dict.fromkeys(targets, True)
        env.service.tick()
        assert rows(env)[0]["archived"] == 1
        env.connector.archived_of = lambda targets: dict.fromkeys(targets, False)
        env.service.tick()
        assert rows(env)[0]["archived"] == 1                                  # 주기 처리는 보관된 작업을 읽지 않는다
        status(env, rows(env)[0])
        assert rows(env)[0]["archived"] == 0
        del env.connector.archived_of
    elif path == "replaced":
        run(env, job_of(env), "complete", "req_done")
        start(env, origin="msg_next", title="다음 일")
    else:
        unlinked(env, "unlink_head", HEAD)
    if path == "refused":                                                     # 다른 주제가 새로 맺은 짝도 거절로 풀린다
        env.chat.fail = "rejected"
        denied(409, ask_from, env, "head_topic_c", "msg_refused")
        env.chat.fail = None
    assert rows(env)[0]["head_topic_id"] is None


def test_another_head_topic_does_not_inherit_the_allowance(auto):
    """시작을 판정하는 사이 헤드 주제가 지워졌고, 다른 헤드 주제가 상태만 물으며 다시 짝을 맺었다."""
    entrusted(auto)
    while_models_are_read(auto, lambda: unlinked(auto, "unlink_head", HEAD))
    auto.service.tick()
    assert rows(auto)[0]["head_topic_id"] is None and auto.plugin.asked == []
    boot(auto)
    ask_from(auto)
    ticks(auto)
    left_to_the_card(auto)


@pytest.mark.parametrize("path", ["topic", "project", "lead_project", "archive", "paseo", "replaced", "refused"])
def test_every_way_a_pair_breaks_ends_the_allowance(auto, path):
    entrusted(auto)
    break_pair(auto, path)
    boot(auto)
    ask_from(auto)
    ticks(auto)
    left_to_the_card(auto)
    assert allowance(auto) == {"change": {}, "values": INITIAL, "end": "unpaired"}


def test_an_allowance_left_by_an_older_server_ends_when_it_is_paired_again(auto):
    """이전 판은 짝만 풀고 허락을 행에 남겼다."""
    entrusted(auto)
    with sqlite3.connect(auto.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET head_topic_id=NULL, head_view=NULL, head_hold=NULL")
    boot(auto)
    assert allowance(auto) == {"change": {}, "values": INITIAL}
    ask_from(auto)
    ticks(auto)
    left_to_the_card(auto)


def test_the_same_dev_start_allows_it_again_after_a_failed_first_delivery(auto):
    """첫 전달이 실패하면 짝과 함께 허락도 끝난다. 같은 글의 같은 dev_start가 다시 오면 그 요청의 허락으로 시작한다."""
    auto.chat.fail = "rejected"
    denied(409, start, auto, begin=True)
    auto.chat.fail = None
    assert allowance(auto) == {"change": {}, "values": INITIAL, "end": "unpaired"}
    denied(404, tell, auto, OTHER, "msg_ask", topic="topic_1")                # 다른 주제는 이 작업을 고를 수 없다
    assert start(auto, begin=True)["start"] == INITIAL
    place(auto, job_of(auto))
    ticks(auto)
    assert len(auto.plugin.begun) == len(ours(auto)) == 1 and notices(auto) == [(HEAD, STARTED)]


def test_a_head_topic_deleted_while_handing_over_is_not_paired_again(auto):
    """작업을 만든 뒤 첫 글을 보내기 전에 헤드 주제가 지워졌다: 지워진 주제와 다시 짝을 맺거나 허락을 되살리지 않는다."""
    hand_over = auto.service._start_head

    def deleted(*args):
        delete_head(auto)
        return hand_over(*args)

    auto.service._start_head = deleted
    denied(409, start, auto, begin=True)
    [row] = rows(auto)
    assert row["head_topic_id"] is None and row["started"] == 0 and auto.chat.sent == []
    assert allowance(auto)["end"] == "unpaired"


@pytest.mark.parametrize("settled", [True, False])
def test_a_request_already_sent_is_settled_once_even_when_paired_again(auto, settled):
    """이미 적은 요청은 짝이 바뀌어도 그 결과만 확인하고 끝낸다. settled는 다시 짝을 맺기 전에 확인했는지다."""
    entrusted(auto)
    auto.plugin.lost = 1
    auto.service.tick()
    request = allowance(auto)["request"]
    unlinked(auto, "unlink_head", HEAD)
    assert allowance(auto) == {"change": {}, "values": INITIAL, "request": request}
    boot(auto)
    if settled:
        auto.service.tick()
        assert allowance(auto)["end"] == "started"
    ask_from(auto)
    auto.service.tick()
    assert allowance(auto) == {"change": {}, "values": INITIAL, "request": request, "end": "started"}
    asked = len(auto.plugin.asked)
    ticks(auto)
    assert len(auto.plugin.asked) == asked and {c["requestId"] for c in auto.plugin.asked} == {request["request_id"]}
    assert len(auto.plugin.begun) == 1 and relays(auto) == []


def test_an_ended_allowance_still_gives_the_plan_model(auto):
    """발주 전에 짝이 풀려도 사용자가 정한 계획 모델로 세션을 연다. 시작은 카드다."""
    start(auto, begin={"plan": {"model": "model-plain", "thinking": ""}})
    unlinked(auto, "unlink_head", HEAD)
    place(auto, job_of(auto), model="model-example")
    ticks(auto)
    assert (auto.connector.native[0]["model"], auto.connector.native[0]["reasoning"]) == ("model-plain", None)
    assert auto.plugin.asked == [] and len(titled(auto, "시작 카드가 도착했어요")) == 1


# ---- 발주의 계획 모델 ----

@pytest.mark.parametrize("written, used", [
    ({}, ("claude-opus-5-6", "high")),                                        # 적지 않으면 개발 기본값
    (dict(model="model-example"), ("model-example", None)),
    (dict(model="model-example", reasoning="medium"), ("model-example", "medium")),
    (dict(reasoning="medium"), ("claude-opus-5-6", "medium")),
])
def test_the_leads_model_comes_before_the_default_in_a_job_the_user_opened(auto, written, used):
    place(auto, create(auto, target="public"), **written)
    assert (auto.connector.native[0]["model"], auto.connector.native[0]["reasoning"]) == used


def test_the_allowed_plan_comes_before_the_leads_model(auto):
    entrusted(auto, model="model-example", reasoning="medium")
    assert (auto.connector.native[0]["model"], auto.connector.native[0]["reasoning"]) == ("claude-opus-5-6", "high")


def test_an_unusable_default_stops_the_order_but_a_wrong_argument_is_only_refused(auto):
    job = create(auto, target="public")
    auto.connector.models = auto.connector.models[:1]
    denied(422, place, auto, job, model="model-ghost")
    assert rows(auto)[0]["head_hold"] is None
    assert denied(503, place, auto, job).details["hold"] == "order_failed"
    assert auto.connector.native == [] and notices(auto) == []


def test_a_repeated_order_keeps_the_first_model(auto):
    """결과를 모르는 발주를 다시 하면 그 사이 기본값이 바뀌어도 처음 보낸 모델 그대로다."""
    job = create(auto, target="public")
    opens, sent = auto.connector.ensure_workspace_session, []

    def lost(request_id, **sending):
        sent.append((sending["model"], sending["reasoning"]))
        if len(sent) == 1:
            raise PaseoUnavailable("timed out", code="timeout")
        return opens(request_id, **sending)

    auto.connector.ensure_workspace_session = lost
    denied(503, place, auto, job)
    auto.service.defaults.put({"plan": {"model": "model-plain", "thinking": ""}})
    place(auto, job)
    assert sent == [("claude-opus-5-6", "high")] * 2


# ---- 안내 글 ----

def test_a_failed_notice_is_sent_again_until_it_is_in(auto):
    entrusted(auto)
    auto.chat.broken = True
    ticks(auto)
    assert notices(auto) == [] and allowance(auto)["notice"] == STARTED and len(auto.plugin.asked) == 1
    auto.chat.broken = False
    ticks(auto)
    assert notices(auto) == [(HEAD, STARTED)] and "notice" not in allowance(auto) and len(set(auto.chat.calls)) == 1
    count = len(auto.chat.calls)
    ticks(auto)
    assert len(auto.chat.calls) == count


def test_a_head_topic_that_takes_no_notice_is_not_asked_again(auto):
    entrusted(auto)
    auto.chat.gone = True
    ticks(auto)
    assert len(auto.chat.calls) == 1 and notices(auto) == [] and allowance(auto)["end"] == "started"


# ---- 모델 목록과 옛 값 ----

def test_the_model_list_needs_no_flow_and_is_the_one_the_card_reads(auto):
    level = dict(id="high", label="high", is_default=False)
    auto.plugin.lists["codex"] = [offered("gpt-6.3-astra", "high")]
    expected = [dict(id="gpt-6.3-astra", label="gpt-6.3-astra", is_default=False, thinking=[level])]
    assert rows(auto) == [] and auto.service.flow_models("codex") == expected
    entrusted(auto, begin=False)
    options = command(auto, dict(command="flow_options", job_id=job_of(auto)["job_id"], what="models", provider="codex"))["options"]
    assert options == {"models": expected, "error": None}
    for code in ("rejected", "timeout"):
        auto.plugin.lists["codex"] = PaseoUnavailable("x", code=code)
        denied(503, auto.service.flow_models, "codex")


def test_an_old_recommendation_is_neither_read_nor_shown(auto):
    """이전 판의 DB에는 recommendation 열이 있고 값이 남아 있다."""
    with sqlite3.connect(auto.service.db_path) as db:
        db.execute("ALTER TABLE studio_jobs ADD COLUMN recommendation TEXT")
    entrusted(auto, begin=False)
    with sqlite3.connect(auto.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET recommendation='{broken'")
    boot(auto)
    auto.service.tick()
    assert "recommendation" not in job_of(auto) and "recommendation" not in auto.service.lead_status(job_of(auto)["job_id"])
    assert press(auto)["ok"] is True and rows(auto)[0]["recommendation"] == "{broken"
    assert not hasattr(auto.service, "lead_recommend")
