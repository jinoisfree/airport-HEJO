"""계약 2절 '실제 어댑터가 하는 일'의 순수 부분: `tui_gateway` 프레임 ↔ `TurnEvent`·설정 호출 변환.
입력은 `docs/api-examples/hermes/`의 프레임이다(실제 Hermes는 쓰지 않는다)."""

from __future__ import annotations

import copy

from fake_hermes import example
from hejo_app.gateway_frames import FrameTranslator, config_set_calls, usage_from_payload
from hejo_app.runner import ModelRef, RunnerSettings


def frame(name: str) -> dict:
    return copy.deepcopy(example(f"hermes/{name}.json")["response"])


def test_message_start_delta_complete_frames_become_turn_events():
    t = FrameTranslator()
    assert t.translate(frame("ws-push-message-start")) == [{"type": "started"}]
    assert t.translate(frame("ws-push-message-delta")) == [{"type": "delta", "text": "프리뷰 페이지를 "}]
    done = t.translate(frame("ws-push-message-complete"))
    assert done == [{"type": "completed", "status": "complete", "text": "프리뷰 페이지를 띄웠습니다.", "error": None,
                     "usage": {"used": 12840, "limit": 200000}}]


def test_complete_error_and_interrupted_statuses_and_missing_usage():
    t = FrameTranslator()
    f = frame("ws-push-message-complete")
    f["params"]["payload"].update(status="error", error="boom")
    f["params"]["payload"].pop("usage")
    (ev,) = t.translate(f)
    assert (ev["status"], ev["error"], ev["usage"]) == ("error", "boom", None)
    f["params"]["payload"]["status"] = "interrupted"
    assert t.translate(f)[0]["status"] == "interrupted"


def test_usage_context_values_are_optional():
    assert usage_from_payload({"total": 5}) is None
    assert usage_from_payload({"context_used": 7}) == {"used": 7, "limit": None}
    assert usage_from_payload({"context_max": 0, "context_used": 3}) == {"used": 3, "limit": None}  # 0은 모름


def test_approval_request_keeps_request_id_and_offers():
    (ev,) = FrameTranslator().translate(frame("ws-push-approval-request"))
    assert ev == {"type": "approval", "request_id": "req_example_1", "tool_name": "terminal", "command": "rm -rf ./build",
                  "description": "빌드 폴더를 지우는 명령", "pattern_key": "terminal:rm", "offers": ["once", "session", "always", "deny"]}


def test_clarify_request_uses_rpc_id_as_request_id():
    (ev,) = FrameTranslator().translate(frame("ws-push-clarify-request"))
    assert ev["type"] == "question" and ev["request_id"] == "srv_example_2"
    assert ev["questions"] == [{"qid": "q1", "question": "지출 분류를 어떤 단위로 나눌까요?", "choices": ["월별", "카테고리별"], "multi_select": False}]


def test_request_cancel_maps_rpc_id_back_to_the_approval_request_id():
    t = FrameTranslator()
    t.translate(frame("ws-push-approval-request"))  # rpc id srv_example_1 ↔ request_id req_example_1
    cancel = frame("ws-push-request-cancel")
    cancel["params"]["payload"].update(id="srv_example_1", method="approval")
    assert t.translate(cancel) == [{"type": "request_cancelled", "request_id": "req_example_1", "reason": "timeout"}]
    t.translate(frame("ws-push-clarify-request"))
    assert t.translate(frame("ws-push-request-cancel")) == [{"type": "request_cancelled", "request_id": "srv_example_2", "reason": "timeout"}]


def test_unknown_frames_are_ignored():
    t = FrameTranslator()
    assert t.translate(frame("ws-gateway-ready")) == []
    assert t.translate({"jsonrpc": "2.0", "method": "event", "params": {"type": "tool.progress", "payload": {}}}) == []


def test_session_usage_tick_becomes_usage_event():
    f = {"jsonrpc": "2.0", "method": "event", "params": {"type": "session.usage", "session_id": "s", "payload": {"usage": {"context_used": 5, "context_max": 10}}}}
    assert FrameTranslator().translate(f) == [{"type": "usage", "used": 5, "limit": 10}]


def test_config_set_calls_follow_the_contract_table():
    """1.6절: 모델은 `/model` 문법, 추론은 소문자, Ask=yolo off, Bypass=yolo on. `None` 항목은 부르지 않는다."""
    settings = RunnerSettings(model=ModelRef("example-provider", "model-example-2"), reasoning="max", yolo=True)
    assert config_set_calls(settings) == [
        ("model", "model-example-2 --provider example-provider"), ("reasoning", "max"), ("yolo", "on")]
    assert config_set_calls(RunnerSettings(yolo=False)) == [("yolo", "off")]
    assert config_set_calls(RunnerSettings()) == []
    # 예시 프레임의 요청 값과 같은 모양
    assert example("hermes/ws-config-set-yolo.json")["request"]["body"]["params"]["value"] == "on"
    assert example("hermes/ws-config-set-reasoning.json")["request"]["body"]["params"]["value"] == "high"
