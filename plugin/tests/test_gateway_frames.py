"""계약 1.5·2절 '실제 어댑터가 하는 일'의 순수 부분: 공유 게이트웨이(`hermes-gateway-v1`) 이벤트 프레임 → `TurnEvent` 변환.
입력은 `docs/api-examples/hermes/ws-push-*.json`의 프레임이다(실제 Hermes는 쓰지 않는다)."""

from __future__ import annotations

import copy

from fake_hermes import example
from hejo_app.gateway_frames import FrameTranslator, usage_from_payload, usage_total_from_frame, usage_total_from_info


def frame(name: str) -> dict:
    return copy.deepcopy(example(f"hermes/{name}.json")["response"])


def test_message_start_delta_complete_frames_become_turn_events():
    t = FrameTranslator()
    assert t.translate(frame("ws-push-message-start")) == [{"type": "started"}]
    assert t.translate(frame("ws-push-message-delta")) == [{"type": "delta", "text": "프리뷰 "}]
    done = t.translate(frame("ws-push-message-complete"))
    assert done == [{"type": "completed", "status": "complete", "text": "프리뷰 페이지를 띄웠습니다.", "error": None,
                     "usage": {"used": 12840, "limit": 200000}}]
    assert usage_total_from_frame(frame("ws-push-message-complete")) == 1280


def test_segment_boundary_delta_without_text_is_dropped():
    f = frame("ws-push-message-delta")
    f["params"]["payload"]["text"] = None
    assert FrameTranslator().translate(f) == []


def test_complete_error_and_interrupted_statuses_and_missing_usage():
    t = FrameTranslator()
    f = frame("ws-push-message-complete")
    f["params"]["payload"].update(status="error", failure_reason="provider_error")
    f["params"]["payload"].pop("usage")
    (ev,) = t.translate(f)
    assert (ev["status"], ev["error"], ev["usage"]) == ("error", "provider_error", None)
    f["params"]["payload"]["status"] = "interrupted"
    assert t.translate(f)[0]["status"] == "interrupted"


def test_usage_context_values_are_optional():
    assert usage_from_payload({"total": 5}) is None
    assert usage_from_payload({"context_used": 7}) == {"used": 7, "limit": None}
    assert usage_from_payload({"context_max": 0, "context_used": 3}) == {"used": 3, "limit": None}  # 0은 모름
    resumed = example("hermes/ws-session-resume.json")["response"]["result"]
    assert usage_total_from_info(resumed["info"]) == 1280


def test_approval_request_uses_prompt_id_and_description_as_the_pattern_key():
    (ev,) = FrameTranslator().translate(frame("ws-push-approval-request"))
    assert ev == {"type": "approval", "request_id": "prm_example_1", "tool_name": None, "command": "rm -rf ./build",
                  "description": "recursive delete", "pattern_key": "recursive delete", "offers": ["once", "deny", "session", "always"]}


def test_private_tools_hide_context_even_inside_a_batch():
    for name in ("hejo_choice", "hejo_device", "hejo_vault_request", "hejo_vault_wait", "hejo_secure_input", "hejo_browser"):
        batch = {"calls": [{"name": "read_file", "arguments": {}}, {"name": name, "arguments": {}}]}
        for tool, args in ((name, {}), ("tool_call", batch)):
            payload = {"name": tool, "args": args, "context": "가릴 내용"}
            activity, = FrameTranslator().translate({"method": "event", "params": {"type": "tool.start", "payload": payload}})
            assert activity["context"] is None


def test_approval_tool_name_comes_from_the_running_tool_start():
    t = FrameTranslator()
    t.translate({"jsonrpc": "2.0", "method": "event", "params": {"type": "tool.start", "payload": {"tool_id": "c1", "name": "terminal"}}})
    (ev,) = t.translate(frame("ws-push-approval-request"))
    assert ev["tool_name"] == "terminal"
    t.translate({"jsonrpc": "2.0", "method": "event", "params": {"type": "tool.complete", "payload": {"tool_id": "c1", "name": "terminal"}}})
    assert t.translate(frame("ws-push-approval-request"))[0]["tool_name"] is None


def test_clarify_request_is_one_question_with_qid_q1():
    (ev,) = FrameTranslator().translate(frame("ws-push-clarify-request"))
    assert ev == {"type": "question", "request_id": "prm_example_2",
                  "questions": [{"qid": "q1", "question": "어느 색으로 할까요?", "choices": ["파랑 (Recommended)", "빨강"], "multi_select": False}]}


def test_settled_is_cancelled_only_when_hejo_did_not_answer():
    answered: set[str] = set()
    t = FrameTranslator(answered=answered.__contains__)
    t.translate(frame("ws-push-approval-request"))
    assert t.translate(frame("ws-push-approval-settled")) == [{"type": "request_cancelled", "request_id": "prm_example_1", "reason": "cancelled"}]
    assert t.translate(frame("ws-push-approval-settled")) == []  # 이미 닫힌 요청의 풀림은 다시 알리지 않는다
    t2 = FrameTranslator(answered=answered.__contains__)
    t2.translate(frame("ws-push-approval-request"))
    answered.add("prm_example_1")
    assert t2.translate(frame("ws-push-approval-settled")) == []  # HEJO가 답한 요청


def test_unknown_frames_are_ignored():
    t = FrameTranslator()
    assert t.translate(frame("ws-gateway-ready")) == []
    assert t.translate({"jsonrpc": "2.0", "method": "event", "params": {"type": "agent.step", "payload": {"iteration": 1}}}) == []
    assert t.translate({"jsonrpc": "2.0", "id": 1, "result": {}}) == []


def test_session_usage_tick_becomes_usage_event():
    f = {"jsonrpc": "2.0", "method": "event", "params": {"type": "session.usage", "session_id": "s", "payload": {"usage": {"context_used": 5, "context_max": 10}}}}
    assert FrameTranslator().translate(f) == [{"type": "usage", "used": 5, "limit": 10}]
