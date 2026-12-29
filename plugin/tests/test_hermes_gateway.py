"""공유 게이트웨이 연결 계층과 세션 어댑터(HV15-02.T1·T2, HV15-05.T1 일부).

가짜 게이트웨이(`fake_gateway.py`)는 실제 WebSocket 서버이고, 클라이언트가 보낸 요청 파라미터를 Hermes v1.0.2 OpenRPC의 닫힌 키
집합으로 검사한다. 각 시험은 `violations == []`로 보낸 요청이 명세를 통과했는지 본다. 기대값은 계약(1.5·2절)에서 정했다.
"""

from __future__ import annotations

import asyncio
import threading
from unittest.mock import Mock

import pytest

from fake_gateway import Approve, Clarify, Complete, Delta, Drop, Hold, Sleep, Tool
from fake_hermes import model_provider
from harness import async_test, wait_for
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import RPC_TIMEOUT_SECONDS, Connection, GatewayPool, HermesCompat
from hejo_app.runner import (
    HermesError,
    HermesUnavailable,
    HermesUnsupported,
    ModelRef,
    RunnerAttachment,
    RunnerSettings,
    SessionRef,
    TurnRequest,
)


async def _collect(runner: GatewayRunner, request: TurnRequest, on_event=None) -> list[dict]:
    events = []
    async for event in runner.run_turn(request):
        events.append(event)
        if on_event is not None:
            await on_event(event)
    return events


def _open(runner: GatewayRunner, profile: str = "mira", key: str = "tsess_1", cwd: str | None = None) -> SessionRef:
    opened = runner.open_session(profile, idempotency_key=key, title="HJ001", cwd=cwd)
    return SessionRef(profile, opened.hermes_session_id)


# -- 연결·시작 확인 ------------------------------------------------------------------------------------------------
def test_connect_sends_capabilities_then_describe_and_reports_ok(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    assert [p.name for p in runner.list_profiles()] == ["default", "mira"]
    methods = [m for _, m, _ in fake_gateway.calls]
    assert methods[:3] == ["client.capabilities", "runtime.describe", "profiles.list"]
    assert fake_gateway.calls[0][2] == {"server_requests": True}
    assert gateway_pool.compat.report() == {"status": "ok", "version": None, "missing": []}
    assert fake_gateway.violations == []


def test_missing_required_capability_is_incompatible_and_creates_no_session(fake_gateway, gateway_pool):
    fake_gateway.capabilities.remove("event-replay-v1")
    runner = GatewayRunner(gateway_pool)
    with pytest.raises(HermesUnavailable) as caught:
        runner.open_session("mira", idempotency_key="k")
    assert caught.value.reason == "hermes_incompatible"
    assert fake_gateway.calls_of("session.create") == []
    report = gateway_pool.compat.report()
    assert report["status"] == "incompatible" and report["missing"] == ["capability:event-replay-v1"]


def test_missing_gui_source_is_incompatible(fake_gateway, gateway_pool):
    fake_gateway.sources.remove("gui")
    with pytest.raises(HermesUnavailable):
        GatewayRunner(gateway_pool).open_session("mira", idempotency_key="k")
    assert gateway_pool.compat.report()["missing"] == ["session_source:gui"]


def test_attach_failure_is_hermes_unavailable(fake_gateway, gateway_pool):
    fake_gateway.attach_fail = True
    with pytest.raises(HermesUnavailable):
        GatewayRunner(gateway_pool).list_profiles()


def test_required_method_unknown_is_incompatible_and_optional_is_unsupported(fake_gateway, gateway_pool):
    fake_gateway.unknown |= {"model.options", "profiles.describe"}
    runner = GatewayRunner(gateway_pool)
    with pytest.raises(HermesUnavailable) as caught:
        runner.list_models("mira")
    assert caught.value.reason == "hermes_incompatible"
    assert "method:model.options" in gateway_pool.compat.report()["missing"]
    with pytest.raises(HermesUnsupported):
        gateway_pool.call("default", "profiles.describe", {"name": "mira"})


def test_compat_report_collects_imports_reader_reason_and_version():
    compat = HermesCompat({"imports": [{"module": "no_such_hermes_module", "name": "x", "required": True}], "gateway": {}})
    assert compat.check_imports() == ["import:no_such_hermes_module:x"]
    compat.note_reader("db_locked")
    compat.note_version("1.0.2")
    assert compat.report() == {"status": "incompatible", "version": "1.0.2",
                               "missing": ["import:no_such_hermes_module:x", "customer_reader:db_locked"]}
    transient = HermesCompat({"imports": [], "gateway": {"required_capabilities": []}})
    transient.check_describe("mira", {"capabilities": [], "session_create": {"sources": ["gui"]}})
    transient.note_reader("db_locked")
    assert transient.report() == {"status": "ok", "version": None, "missing": ["customer_reader:db_locked"]}  # 일시 사유는 상태를 바꾸지 않는다
    transient.note_reader("hermes_api_changed")
    assert transient.report()["status"] == "incompatible"
    assert HermesCompat({"imports": [], "gateway": {}}).report()["status"] == "unknown"


# -- 세션 열기 ---------------------------------------------------------------------------------------------------
def test_open_session_creates_with_request_id_cwd_client_and_sets_verbose(fake_gateway, gateway_pool, tmp_path):
    runner = GatewayRunner(gateway_pool)
    ref = _open(runner, key="tsess_7", cwd=str(tmp_path))
    create = fake_gateway.calls_of("session.create")[0]
    assert create == {"source": "gui", "request_id": "tsess_7", "cwd": str(tmp_path), "client": {"name": "hejo"}}  # title은 보내지 않는다
    assert ref.hermes_session_id.startswith("local-")
    assert fake_gateway.calls_of("config.set") == [{"session_id": ref.hermes_session_id, "key": "verbose", "value": "all"}]
    assert _open(runner, key="tsess_7", cwd=str(tmp_path)).hermes_session_id == ref.hermes_session_id  # 같은 request_id → 같은 세션
    assert fake_gateway.calls_of("session.prune") == []  # 일반 세션은 지우기를 확인하지 않는다
    assert fake_gateway.violations == []


# -- 시크릿 세션(계약 6절 **시크릿 대화**) ---------------------------------------------------------------------------
def _secret(runner: GatewayRunner, key: str = "tsess_s", toolsets: tuple[str, ...] = ("search", "clarify"), profile: str = "mira") -> SessionRef:
    return SessionRef(profile, runner.open_session(profile, idempotency_key=key, toolsets=toolsets).hermes_session_id)


@pytest.mark.parametrize("toolsets", [["search", "clarify"], []])
def test_secret_session_checks_deletion_first_then_opens_with_only_those_tools(fake_gateway, gateway_pool, toolsets):
    runner = GatewayRunner(gateway_pool)
    opened = runner.open_session("mira", idempotency_key="tsess_s", toolsets=toolsets)
    sent = [(method, params) for _, method, params in fake_gateway.calls if method in ("session.prune", "session.create")]
    assert sent == [("session.prune", {"ids": []}), ("session.create", {
        "source": "tool", "request_id": "tsess_s", "client": {"name": "hejo"}, "toolsets": toolsets})]  # 빈 목록도 그대로 보낸다
    again = runner.open_session("mira", idempotency_key="tsess_s", toolsets=toolsets)
    assert again == opened and len(fake_gateway.sessions) == 1
    assert fake_gateway.violations == []


@pytest.mark.parametrize("lacks", ["prune", "parameter", "source", "toolset"])
def test_secret_session_is_not_opened_when_this_hermes_cannot_keep_the_promise(fake_gateway, gateway_pool, lacks):
    if lacks == "prune":
        fake_gateway.unknown.add("session.prune")
    elif lacks == "parameter":
        fake_gateway.create_parameters.remove("toolsets")
    elif lacks == "source":
        fake_gateway.sources.remove("tool")
    else:
        fake_gateway.known_toolsets.remove("search")
    runner = GatewayRunner(gateway_pool)
    with pytest.raises(HermesUnsupported) as caught:
        _secret(runner)
    assert "시크릿 대화를 시작하지 않았습니다" in str(caught.value)
    assert ("agent.disabled_toolsets" in str(caught.value)) is (lacks == "toolset")
    assert fake_gateway.sessions == {}  # 일반 세션으로 대신 열지 않는다
    assert gateway_pool.compat.report()["status"] == "ok"
    _open(runner)  # 일반 대화는 그대로다
    assert len(fake_gateway.sessions) == 1


def test_a_session_opened_without_the_limit_is_never_returned_as_a_secret_one(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    _open(runner, key="tsess_same")
    with pytest.raises(HermesError, match="새 시크릿 대화를 시작해 주세요"):
        _secret(runner, key="tsess_same")
    assert [s.request["source"] for s in fake_gateway.sessions.values()] == ["gui"]


def test_changed_tools_after_a_lost_reply_are_explained_and_open_nothing_more(fake_gateway, gateway_pool):
    """세션은 열렸는데 응답을 잃고, 다시 열기 전에 직원의 도구가 바뀐 때. 같은 번호의 다른 요청은 Hermes가 받지 않는다."""
    runner = GatewayRunner(gateway_pool)
    _secret(runner)
    with pytest.raises(HermesError, match="도구 설정이나 작업 폴더가 달라져"):
        _secret(runner, toolsets=("clarify",))
    assert len(fake_gateway.sessions) == 1


def test_delete_sessions_removes_only_the_named_ones_and_counts_missing_as_deleted(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ordinary, gone, kept = _open(runner), _secret(runner), _secret(runner, key="tsess_t")
    other = _secret(runner, profile="default")
    for _ in range(2):  # 이미 지운 세션을 다시 지워도 같다. 구독 중이어도 지워진다
        assert runner.delete_sessions("mira", [gone.hermes_session_id, "local-none"]) == []
        assert set(fake_gateway.sessions) == {ref.hermes_session_id for ref in (ordinary, kept, other)}
    assert [call["ids"] for call in fake_gateway.calls_of("session.prune")[-2:]] == [[gone.hermes_session_id, "local-none"]] * 2
    assert fake_gateway.violations == []


@async_test
async def test_a_session_whose_answer_died_with_the_gateway_is_deleted_without_running_the_waiting_question(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_secret, runner)
    fake_gateway.script("mira", Hold(threading.Event()))
    session = fake_gateway.sessions[ref.hermes_session_id]
    for delivery in ("dlv_1", "dlv_2"):
        await asyncio.to_thread(gateway_pool.call, "mira", "prompt.submit", {"session_id": session.id, "submission_id": delivery, "text": "글"})
    await wait_for(lambda: session.running)
    fake_gateway.crash()
    assert [row["status"] for row in session.rows.values()] == ["unknown", "queued"]
    assert await asyncio.to_thread(runner.delete_sessions, "mira", [session.id]) == []
    assert fake_gateway.sessions == {}
    assert [m for _, m, _ in fake_gateway.calls if m.startswith("prompt.")][-2:] == ["prompt.cancel", "prompt.resolve_unknown"]
    assert [m["role"] for m in session.messages] == ["user"]  # 줄 선 글은 실행되지 않았다
    assert fake_gateway.violations == []


@async_test
async def test_a_question_that_cannot_be_withdrawn_keeps_the_dead_answer_and_the_session_for_the_next_time(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref, free = await asyncio.to_thread(_secret, runner), await asyncio.to_thread(_secret, runner, "tsess_t")
    fake_gateway.script("mira", Hold(threading.Event()))
    session = fake_gateway.sessions[ref.hermes_session_id]
    for delivery in ("dlv_1", "dlv_2"):
        await asyncio.to_thread(gateway_pool.call, "mira", "prompt.submit", {"session_id": session.id, "submission_id": delivery, "text": "글"})
    await wait_for(lambda: session.running)
    fake_gateway.crash()
    fake_gateway.trouble("prompt.cancel", "storage_unavailable")
    ids = [session.id, free.hermes_session_id]
    assert await asyncio.to_thread(runner.delete_sessions, "mira", ids) == [session.id]  # 다른 세션은 지운다
    assert fake_gateway.calls_of("prompt.resolve_unknown") == [] and [m["role"] for m in session.messages] == ["user"]
    assert await asyncio.to_thread(runner.delete_sessions, "mira", ids) == []


@async_test
async def test_a_running_answer_is_stopped_and_its_session_is_deleted_later(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_secret, runner)
    fake_gateway.script("mira", Clarify("무엇을?"))  # 답할 사람이 없어 스스로 끝나지 않는다
    await asyncio.to_thread(gateway_pool.call, "mira", "prompt.submit", {"session_id": ref.hermes_session_id, "submission_id": "dlv_1", "text": "글"})
    session = fake_gateway.sessions[ref.hermes_session_id]
    await wait_for(lambda: session.running)
    await asyncio.to_thread(runner.delete_sessions, "mira", [session.id])
    await wait_for(lambda: not session.rows)
    assert await asyncio.to_thread(runner.delete_sessions, "mira", [session.id]) == [] and fake_gateway.sessions == {}


def test_a_session_waiting_on_another_screen_stays_undeleted(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = _secret(runner)
    fake_gateway.hold_queue(ref.hermes_session_id)
    fake_gateway.typed_turn(ref.hermes_session_id)
    assert runner.delete_sessions("mira", [ref.hermes_session_id]) == [ref.hermes_session_id]
    assert fake_gateway.calls_of("prompt.cancel") == []  # HEJO의 접수가 아니다


@pytest.mark.parametrize("result", [None, {}, {"deleted": 1}])
def test_an_unreadable_prune_result_is_not_taken_as_deleted(result):
    pool = GatewayPool(attach=Mock(side_effect=AssertionError("붙지 않는다")))

    async def rpc(*_args):
        return result

    pool.rpc = rpc
    try:
        with pytest.raises(HermesError):
            GatewayRunner(pool).delete_sessions("mira", ["s1"])
    finally:
        pool.close()


def test_delete_sessions_reports_when_hermes_is_off(fake_gateway, gateway_pool):
    fake_gateway.attach_fail = True
    with pytest.raises(HermesUnavailable):
        GatewayRunner(gateway_pool).delete_sessions("mira", ["s1"])


def test_clear_deleted_matches_no_session(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    _open(runner), _secret(runner)
    before = set(fake_gateway.sessions)
    runner.clear_deleted("mira")
    assert fake_gateway.calls_of("session.prune")[-1] == {"filters": {"source": "hejo-none", "older_than_days": 36500}}
    assert set(fake_gateway.sessions) == before and fake_gateway.violations == []


# -- 턴 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_turn_streams_deltas_activity_usage_and_completes_with_tokens(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("안녕 "), Tool("skill_view", "format"), Delta("하세요"), Complete(text="안녕 하세요", total=120))
    events = await _collect(runner, TurnRequest(ref, "dlv_1", "인사", context_block="맥락"))
    kinds = [e["type"] for e in events]
    assert kinds == ["started", "delta", "activity", "activity", "delta", "usage", "completed"]
    assert events[2] == {"type": "activity", "key": events[2]["key"], "kind": "skill", "name": "skill_view", "context": "format", "state": "running"}
    assert events[3]["state"] == "done" and "args" not in str(events)  # 인자 원문은 싣지 않는다
    assert events[-1] == {"type": "completed", "status": "complete", "text": "안녕 하세요", "error": None,
                          "usage": {"used": 1000, "limit": 128000}, "tokens": 120}  # 새 세션의 시작값 0
    submit = fake_gateway.calls_of("prompt.submit")[0]
    assert submit == {"session_id": ref.hermes_session_id, "text": "맥락\n\n인사", "submission_id": "dlv_1"}
    fake_gateway.script("mira", Complete(total=150))
    second = await _collect(runner, TurnRequest(ref, "dlv_2", "다음"))
    assert second[-1]["tokens"] == 30  # 늘어난 만큼
    assert fake_gateway.violations == []


@async_test
async def test_button_word_is_submitted_byte_for_byte_without_a_context_block(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    await _collect(runner, TurnRequest(ref, "dlv_1", "승인", context_block=None))
    assert fake_gateway.calls_of("prompt.submit")[0]["text"] == "승인"


@async_test
async def test_approval_and_clarify_round_trip_with_prompt_id_and_generation(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Approve("rm -rf ./build"), Clarify("색은?", ("파랑", "빨강")), Clarify("과일은?", ("사과", "배"), multi_select=True),
                        Complete())

    async def answer(event):
        if event["type"] == "approval":
            await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "once")
        elif event["type"] == "question":
            q = event["questions"][0]
            value = "파랑" if not q["multi_select"] else "사과, 배"
            await asyncio.to_thread(runner.answer_question, ref, event["request_id"], {q["qid"]: value})

    events = await _collect(runner, TurnRequest(ref, "dlv_1", "일"), answer)
    approval = next(e for e in events if e["type"] == "approval")
    assert approval == {"type": "approval", "request_id": approval["request_id"], "tool_name": None, "command": "rm -rf ./build",
                        "description": "recursive delete", "pattern_key": "recursive delete", "offers": ["once", "deny", "session", "always"]}
    questions = [e for e in events if e["type"] == "question"]
    assert [q["questions"][0]["multi_select"] for q in questions] == [False, True]
    assert not any(e["type"] == "request_cancelled" for e in events)  # 우리가 답한 요청의 풀림은 알리지 않는다
    responds = fake_gateway.calls_of("approval.respond")
    assert responds[0]["choice"] == "once" and isinstance(responds[0]["execution_generation"], int)
    assert [c["answer"] for c in fake_gateway.calls_of("clarify.respond")] == ["파랑", "사과, 배"]
    assert events[-1]["status"] == "complete"
    assert fake_gateway.violations == []


@async_test
async def test_prompt_settled_elsewhere_is_request_cancelled(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Approve("rm -rf ./x", settle=True), Complete())
    events = await _collect(runner, TurnRequest(ref, "dlv_1", "일"))
    approval = next(e for e in events if e["type"] == "approval")
    assert {"type": "request_cancelled", "request_id": approval["request_id"], "reason": "cancelled"} in events


@async_test
async def test_attachments_upload_images_and_files_then_submit_paths_and_refs(fake_gateway, gateway_pool, tmp_path):
    image = tmp_path / "a.png"
    image.write_bytes(b"\x89PNG\r\n\x1a\nxx")
    doc = tmp_path / "n.txt"
    doc.write_text("hello")
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    attachments = (RunnerAttachment("image", "a.png", "image/png", str(image)), RunnerAttachment("file", "n.txt", "text/plain", str(doc)))
    await _collect(runner, TurnRequest(ref, "dlv_1", "보세요", attachments=attachments))
    submit = fake_gateway.calls_of("prompt.submit")[0]
    assert submit["attachments"] == [{"path": "/fake/mira/cache/images/upload_1.png", "mime": "image/png"}]
    assert submit["text"] == "@file:/fake/mira/attachments/n.txt\n보세요"
    assert fake_gateway.violations == []


@async_test
async def test_unreadable_attachment_is_a_hermes_error_without_the_path(fake_gateway, gateway_pool, tmp_path):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    missing = tmp_path / "secret-name.png"
    with pytest.raises(HermesError) as caught:
        await _collect(runner, TurnRequest(ref, "dlv_1", "x", attachments=(RunnerAttachment("image", "a.png", "image/png", str(missing)),)))
    assert "secret-name" not in str(caught.value)
    assert fake_gateway.calls_of("prompt.submit") == []


@async_test
async def test_interrupt_and_steer_use_the_running_generation(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("천천히"), Sleep(5), Complete())

    async def act(event):
        if event["type"] == "delta":
            await asyncio.to_thread(runner.steer, ref, "짧게")
            await asyncio.to_thread(runner.interrupt, ref)

    events = await _collect(runner, TurnRequest(ref, "dlv_1", "일"), act)
    assert events[-1]["status"] == "interrupted"
    steer, intr = fake_gateway.calls_of("session.steer")[0], fake_gateway.calls_of("session.interrupt")[0]
    assert steer["text"] == "짧게" and steer["execution_generation"] == intr["execution_generation"]
    with pytest.raises(HermesError):  # 진행 중인 턴이 없으면 끼워 넣을 수 없다(stale_generation)
        await asyncio.to_thread(runner.steer, ref, "늦음")
    assert fake_gateway.violations == []


def test_settings_mutate_model_with_auto_confirm_reasoning_and_yolo(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = _open(runner)
    fake_gateway.expensive.add("model-example-2")
    applied = runner.apply_settings(ref, RunnerSettings(model=ModelRef("example-provider", "model-example-2"), reasoning="high", yolo=True))
    assert applied.model.applied and applied.reasoning.applied and applied.yolo.applied
    mutates = fake_gateway.calls_of("session.mutate")
    assert [m["operation"] for m in mutates] == ["model", "model", "reasoning"]
    assert mutates[1]["payload"] == {"model": "model-example-2", "provider": "example-provider", "confirm": "cfm-1"}
    assert mutates[2]["payload"] == {"effort": "high"} and mutates[2]["expected_revision"] == 1  # 앞 변경의 revision을 따라간다
    assert fake_gateway.calls_of("config.set")[-1] == {"session_id": ref.hermes_session_id, "key": "yolo", "value": "on"}
    assert fake_gateway.violations == []


def test_mutate_retries_once_on_revision_conflict(fake_gateway, gateway_pool, tmp_path):
    runner = GatewayRunner(gateway_pool)
    ref = _open(runner)
    fake_gateway.sessions[ref.hermes_session_id].revision = 5  # 다른 클라이언트가 바꿨다
    runner.set_cwd(ref, str(tmp_path))
    mutates = fake_gateway.calls_of("session.mutate")
    assert [m["expected_revision"] for m in mutates] == [0, 5]
    assert fake_gateway.sessions[ref.hermes_session_id].cwd == str(tmp_path)


def test_compress_returns_usage_or_none_for_noop(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = _open(runner)
    assert runner.compress(ref) == {"used": 4200, "limit": 128000}
    fake_gateway.compress_noop = True
    assert runner.compress(ref) is None
    assert [m["operation"] for m in fake_gateway.calls_of("session.mutate")] == ["compress", "compress"]


def test_only_compress_waits_for_eleven_minutes(fake_gateway, gateway_pool, monkeypatch, tmp_path):
    """압축의 요청은 660초, 바깥 실행은 붙기 30초와 연결 15초를 더한 705초다. 다른 변경은 120초와 165초 그대로다."""
    runner = GatewayRunner(gateway_pool)
    ref = _open(runner)
    inner, outer, request, submit = [], [], Connection.request, gateway_pool.submit

    async def timed(self, method, params, timeout=RPC_TIMEOUT_SECONDS):
        if method == "session.mutate":
            inner.append((params["operation"], timeout))
        return await request(self, method, params, timeout)

    def submitted(coro):
        future = submit(coro)
        return Mock(result=lambda timeout: outer.append(timeout) or future.result(5))

    monkeypatch.setattr(Connection, "request", timed)
    monkeypatch.setattr(gateway_pool, "submit", submitted)
    runner.compress(ref)
    runner.set_cwd(ref, str(tmp_path))
    runner.apply_settings(ref, RunnerSettings(reasoning="high"))
    assert inner == [("compress", 660), ("workspace", 120), ("reasoning", 120)]
    assert outer == [705, 165, 165]


def test_list_models_reads_model_options_and_context_window(fake_gateway, gateway_pool):
    models = GatewayRunner(gateway_pool).list_models("mira")
    assert [(m.id, m.context_window, m.current) for m in models] == [("model-example-1", None, True), ("model-example-2", 900000, False)]


def test_list_models_marks_only_external_process_providers(fake_gateway, gateway_pool):
    fake_gateway.providers = [model_provider("example-provider", auth_type="api_key", models=["m1"]), model_provider("plain", models=["m2"]),
                              model_provider("agent-cli", auth_type="external_process", models=["m3"])]
    assert [(m.id, m.external) for m in GatewayRunner(gateway_pool).list_models("mira")] == [("m1", False), ("m2", False), ("m3", True)]


@pytest.mark.parametrize("slug,auth", [("anthropic", "oauth"), ("openai-codex", "oauth_external")])
@pytest.mark.parametrize("usage", [None, {}, {"windows": []}])
def test_subscription_route_accepts_explicit_oauth_before_usage_arrives(slug, auth, usage):
    pool = Mock(spec=GatewayPool)
    provider = model_provider(slug, auth_type=auth, usage=usage)
    if usage is None:
        del provider["usage"]
    pool.call.return_value = {"providers": [provider]}
    assert [m.subscription_route for m in GatewayRunner(pool).list_models("mira")] == [True, True]


@pytest.mark.parametrize("fields", [
    {"auth_type": "api_key"}, {"auth_type": None}, {"auth_type": "unknown"}, {"auth_type": "external_process"},
    {"authenticated": False}, {"is_user_defined": True}, {"usage": {"unavailable": True}},
    {"usage": {"provider": "openai-codex"}}, {"usage": {"windows": [{"used_percent": False}]}},
])
def test_subscription_route_does_not_guess_or_override_conflicts(fields):
    pool = Mock(spec=GatewayPool)
    provider = model_provider("anthropic", **{"auth_type": "oauth", "usage": {}, **fields})
    pool.call.return_value = {"providers": [provider]}
    assert [m.subscription_route for m in GatewayRunner(pool).list_models("mira")] == [False, False]


def test_subscription_route_is_scoped_to_each_provider():
    pool = Mock(spec=GatewayPool)
    providers = [
        model_provider("anthropic", auth_type="oauth", usage={
            "windows": [{"used_percent": 12.5}], "model_shares": {"model-example-1": 1},
        }),
        model_provider("openai-codex", is_user_defined=False, auth_type="oauth_external"),
        model_provider("example-provider", is_current=True),
    ]
    pool.call.return_value = {"providers": providers, "model": "model-example-1", "provider": "example-provider"}
    models = GatewayRunner(pool).list_models("mira")
    assert [m.subscription_route for m in models] == [True, True, True, True, False, False]
    assert [(m.provider, m.id) for m in models if m.current] == [("example-provider", "model-example-1")]
    pool.call.assert_called_once_with("mira", "model.options", {})


@pytest.mark.parametrize("fields", [
    {"authenticated": False}, {"authenticated": 1}, {"is_user_defined": True}, {"is_user_defined": None},
    {"auth_type": "api_key"}, {"auth_type": "unknown"}, {"usage": None}, {"usage": "invalid"},
    {"usage": {"on_demand": True}}, {"usage": {"windows": []}},
    *[{"usage": {"windows": [{"used_percent": 0}], **conflict}} for conflict in (
        {"unavailable": True}, {"last_known": True}, {"accounts": [{}, {}]}, {"provider": "openai-codex"},
    )],
    *[{"usage": {"windows": [{"used_percent": value}]}} for value in (
        True, False, None, "0", float("inf"), float("nan"),
    )],
])
def test_subscription_route_rejects_ambiguous_signals(fields):
    pool = Mock(spec=GatewayPool)
    pool.call.return_value = {"providers": [model_provider("anthropic", **fields)]}
    models = GatewayRunner(pool).list_models("mira")
    assert [m.subscription_route for m in models] == [False, False]


_LAST_KNOWN = {"windows": [], "last_known": {
    "windows": [{"label": "5h", "used_percent": 0, "scope": "session", "resets_at": None}],
    "as_of": None, "expires_at": None, "reason": "rate_limited", "retry_at": None,
}}
_ACCOUNTS = {"accounts": [
    {"id": "a1", "label": "A", "windows": [{"used_percent": 40.5}], "state": "ready", "resets_at": None},
    {"id": "a2", "label": "B", "windows": [], "state": "unknown", "resets_at": None},
]}


@pytest.mark.parametrize("slug", ["anthropic", "openai-codex"])
@pytest.mark.parametrize("usage", [
    _LAST_KNOWN, {"last_known": _LAST_KNOWN["last_known"]}, _ACCOUNTS, {"windows": [], **_ACCOUNTS},
], ids=["last_known", "last_known_without_windows", "accounts", "accounts_with_empty_windows"])
def test_subscription_route_accepts_last_known_and_accounts(slug, usage):
    pool = Mock(spec=GatewayPool)
    pool.call.return_value = {"providers": [model_provider(slug, auth_type="oauth", usage=usage)]}
    models = GatewayRunner(pool).list_models("mira")
    assert [m.subscription_route for m in models] == [True, True]


@pytest.mark.parametrize("fields", [
    {"usage": {**_LAST_KNOWN, **_ACCOUNTS}},
    {"usage": {"last_known": _LAST_KNOWN["last_known"], **_ACCOUNTS}},
    *[{"usage": {"windows": [], "last_known": value}} for value in (
        True, [{"used_percent": 1}], "windows", None,
    )],
    {"usage": {"windows": [], "last_known": {"windows": []}}},
    {"usage": {"windows": [], "last_known": {}}},
    *[{"usage": {"windows": [], "last_known": {"windows": [{"used_percent": value}]}}} for value in (
        True, "1", float("inf"), float("nan"),
    )],
    {"usage": {**_LAST_KNOWN, "windows": None}},
    {"usage": {**_LAST_KNOWN, "windows": [{"used_percent": 0}]}}, {"usage": {**_ACCOUNTS, "windows": [{"used_percent": 0}]}},
    {"usage": {"accounts": []}}, {"usage": {"accounts": {}}},
    {"usage": {"accounts": [*_ACCOUNTS["accounts"], "a3"]}},
    {"usage": {"accounts": [{"state": "unknown", "windows": []}, {"state": "ready"}]}},
    {"usage": {"accounts": [{"state": "unavailable", "windows": [{"used_percent": 5}]}, {"state": "unknown", "windows": []}]}},
    {"usage": {"accounts": [{"state": "ready", "windows": [{"used_percent": float("nan")}]}]}},
    {"usage": {"on_demand": True, "windows": []}},
    *[{"usage": usage, **conflict} for usage in (_LAST_KNOWN, _ACCOUNTS) for conflict in (
        {"auth_type": "api_key"}, {"authenticated": False}, {"is_user_defined": True},
    )],
    {"usage": {**_LAST_KNOWN, "unavailable": True}}, {"usage": {**_ACCOUNTS, "unavailable": True}},
    {"usage": {**_LAST_KNOWN, "provider": "openai-codex"}},
    {"slug": "example-provider", "usage": _LAST_KNOWN}, {"slug": "example-provider", "usage": _ACCOUNTS},
])
def test_subscription_route_rejects_mixed_or_invalid_usage_shapes(fields):
    pool = Mock(spec=GatewayPool)
    pool.call.return_value = {"providers": [model_provider(**{"slug": "anthropic", **fields})]}
    models = GatewayRunner(pool).list_models("mira")
    assert [m.subscription_route for m in models] == [False, False]


def test_subscription_route_ignores_is_current_and_exposes_only_a_bool():
    pool = Mock(spec=GatewayPool)
    pool.call.return_value = {"providers": [
        model_provider("anthropic", is_current=True, auth_type="api_key", usage=_ACCOUNTS),
        model_provider("openai-codex", is_current=False, usage=_ACCOUNTS),
    ], "model": "model-example-1", "provider": "anthropic"}
    models = GatewayRunner(pool).list_models("mira")
    assert [(m.provider, m.current, m.subscription_route) for m in models] == [
        ("anthropic", True, False), ("anthropic", False, False),
        ("openai-codex", False, True), ("openai-codex", False, True),
    ]
    assert all(type(m.subscription_route) is bool for m in models)
    assert {f for m in models for f in vars(m)} == {
        "provider", "id", "label", "context_window", "provider_name", "current", "subscription_route", "external",
    }


@pytest.mark.parametrize("slug", ["anthropic", "openai-codex"])
def test_subscription_route_recovers_when_usage_arrives(slug):
    pool = Mock(spec=GatewayPool)
    provider = model_provider(slug)
    usage = provider.pop("usage")
    pool.call.return_value = {"providers": [provider]}
    runner = GatewayRunner(pool)
    assert not runner.list_models("mira")[0].subscription_route
    provider["usage"] = usage
    assert runner.list_models("mira")[0].subscription_route
    del provider["authenticated"]
    assert not runner.list_models("mira")[0].subscription_route


# -- 이어 쓰기·재연결(HV15-02.T2) ---------------------------------------------------------------------------------------
@async_test
async def test_resume_of_a_stored_session_from_a_new_process_uses_resume_and_snapshot_tokens(fake_gateway, gateway_pool):
    first = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, first)
    fake_gateway.sessions[ref.hermes_session_id].usage_total = 500
    other = GatewayPool(attach=fake_gateway.attach, compat=HermesCompat())
    try:
        runner = GatewayRunner(other)  # 플러그인 재시작: 이 연결은 세션을 구독하지 않았다
        fake_gateway.script("mira", Complete(total=540))
        events = await _collect(runner, TurnRequest(ref, "dlv_1", "다시"))
        assert events[-1]["tokens"] == 40
        resume = [c for c in fake_gateway.calls_of("session.resume")][-1]
        assert resume == {"session_id": ref.hermes_session_id, "omit_messages": False}  # 처음 붙을 때는 놓친 답을 찾을 기록까지 받는다
    finally:
        other.close()


@async_test
async def test_replay_reports_server_sequence_even_when_snapshot_required(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("진행"), Complete(text="끝"))
    await _collect(runner, TurnRequest(ref, "dlv_1", "확인"))
    session = fake_gateway.sessions[ref.hermes_session_id]
    assert session.seq > 1
    for epoch, needs_snapshot in ((session.epoch, False), ("old", True)):
        result = await asyncio.to_thread(gateway_pool.call, "mira", "session.events.since",
                                         dict(session_id=ref.hermes_session_id, last_sequence=1, replay_epoch=epoch))
        assert result["last_sequence"] == result["latest_seq"] == session.seq
        assert result["snapshot_required"] is needs_snapshot
        assert result["events"] == ([] if needs_snapshot else [e for e in session.ring if e["seq"] > 1])
    assert fake_gateway.violations == []


@async_test
async def test_drop_mid_turn_reconnects_and_finishes_the_same_turn_without_duplicates(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("하나 "), Drop(), Delta("둘 "), Sleep(1.5), Delta("셋"), Complete(text="하나 둘 셋"))  # 다시 붙는 동안 턴이 이어진다
    attaches = fake_gateway.attach_count
    events = await _collect(runner, TurnRequest(ref, "dlv_1", "일"))
    deltas = [e["text"] for e in events if e["type"] == "delta"]
    assert deltas == ["하나 ", "둘 ", "셋"]  # 놓친 조각을 받고, 같은 조각은 한 번만
    assert [e["type"] for e in events].count("completed") == 1 and events[-1]["text"] == "하나 둘 셋"
    assert fake_gateway.attach_count == attaches + 1  # 새 티켓
    since = fake_gateway.calls_of("session.events.since")[0]
    assert since["session_id"] == ref.hermes_session_id and since["last_sequence"] >= 1
    assert len(fake_gateway.calls_of("prompt.submit")) == 1  # 다시 보내지 않는다(중복 전달 없음)
    assert fake_gateway.violations == []


@async_test
async def test_replay_after_another_session_replaces_the_profile_connection(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("A"), Drop(), Delta("B"), Sleep(1.5), Delta("C"), Complete(text="ABC"))

    async def on_event(event):
        if event["type"] == "delta" and event["text"] == "A":
            await asyncio.sleep(0.1)
            await asyncio.to_thread(_open, runner, "mira", "tsess_2")

    events = await _collect(runner, TurnRequest(ref, "dlv_1", "일"), on_event)
    assert [e["text"] for e in events if e["type"] == "delta"] == ["A", "B", "C"]
    assert [e["text"] for e in events if e["type"] == "completed"] == ["ABC"]
    assert len(fake_gateway.calls_of("prompt.submit")) == 1
    since, = fake_gateway.calls_of("session.events.since")
    assert since["session_id"] == ref.hermes_session_id and since["last_sequence"] >= 1
    assert fake_gateway.violations == []


@pytest.mark.parametrize("down", [True, {"mira"}])  # 게이트웨이 전체가 꺼짐, 그 직원에게만 붙지 못함
@async_test
async def test_turn_keeps_reattaching_for_as_long_as_it_takes(fake_gateway, gateway_pool, monkeypatch, down):
    """몇 번을 실패해도 실패로 닫지 않는다. 닫으면 다시 시도가 새 번호로 가서 같은 글이 두 번 실행된다."""
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0.001,))
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("하나"), Drop(), Delta("둘"), Complete("하나둘"))

    async def on_event(event):
        if event["type"] == "delta" and event["text"] == "하나":
            fake_gateway.attach_fail = down

    turn = asyncio.create_task(_collect(runner, TurnRequest(ref, "dlv_1", "일"), on_event))
    async with asyncio.timeout(10):
        await wait_for(lambda: fake_gateway.attach_count > 30)
        assert not turn.done()
        fake_gateway.attach_fail = False
        events = await turn
    assert [e["text"] for e in events if e["type"] in ("delta", "completed")] == ["하나", "둘", "하나둘"]
    assert len(fake_gateway.calls_of("prompt.submit")) == 1


def test_server_requests_are_refused_and_unknown_sessions_fail(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    runner.list_profiles()
    assert fake_gateway.server_request("device.execute")["error"]["code"] == -32601
    with pytest.raises(HermesError):
        runner.interrupt(SessionRef("mira", "local-unknown"))


@async_test
async def test_customer_session_is_resumed_with_its_stored_root_id_and_calls_use_the_attached_id(fake_gateway, gateway_pool):
    fake_gateway.add_session("black-cow", "instagram_root", effective="instagram_attached")
    fake_gateway.profiles["black-cow"] = {"description": ""}
    runner = GatewayRunner(gateway_pool)
    ref = SessionRef("black-cow", "instagram_root")
    events = await _collect(runner, TurnRequest(ref, "dlv_1", "승인"))
    assert events[-1]["type"] == "completed"
    assert fake_gateway.calls_of("session.resume")[0] == {"session_id": "instagram_root", "omit_messages": False}  # 저장한 뿌리 id 그대로
    assert fake_gateway.calls_of("session.create") == []
    assert fake_gateway.calls_of("prompt.submit")[0]["session_id"] == "instagram_attached"  # 붙은 세션 id로 보낸다(저장 id는 바꾸지 않는다)
    assert all(call[0] == "black-cow" for call in fake_gateway.calls if call[1] in ("session.resume", "prompt.submit"))  # 그 프로필의 연결


@async_test
async def test_steer_with_attachments_puts_uploaded_refs_in_the_steer_text(fake_gateway, gateway_pool, tmp_path):
    image = tmp_path / "s.png"
    image.write_bytes(b"\x89PNG\r\n\x1a\nxx")
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Delta("천천히"), Sleep(2), Complete())

    async def act(event):
        if event["type"] == "delta":
            await asyncio.to_thread(runner.steer, ref, "이것도", (RunnerAttachment("image", "s.png", "image/png", str(image)),))
            await asyncio.to_thread(runner.interrupt, ref)

    await _collect(runner, TurnRequest(ref, "dlv_1", "일"), act)
    assert fake_gateway.calls_of("session.steer")[0]["text"] == "@file:/fake/mira/cache/images/upload_1.png\n이것도"
    assert len(fake_gateway.calls_of("prompt.submit")) == 1  # 끼워 넣기는 새 턴을 만들지 않는다


@async_test
async def test_token_rules_end_below_start_and_missing_end(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    for total in (500, 80, None, 120, 150):
        fake_gateway.script("mira", Complete(total=total))
    tokens = [(await _collect(runner, TurnRequest(ref, f"dlv_{i}", "일")))[-1]["tokens"] for i in range(5)]
    assert tokens == [500, 80, None, None, 30]  # 규칙 3(끝 < 시작이면 끝값), 4-1(끝값 없음 → 그 턴과 다음 턴은 모름)
