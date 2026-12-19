"""격리된 check-compat.sh 전용. 실제 도구 문맥과 공개 이벤트를 구분해 판정만 출력한다."""
import hashlib
import inspect
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import time
from concurrent.futures import ThreadPoolExecutor

from compat_vault import require, secret_markers


def _watch_start(ctx):
    # 시험 사본의 관찰자. 인자와 실제 식별자는 기록하지 않는다.
    import threading
    from contextvars import ContextVar
    execution = ContextVar("fixture_execution", default=None)
    local = threading.local()
    observed = threading.Event()
    matched = threading.Event()

    def started(**fields):
        if fields.get("tool_name") == "hejo_vault_request":
            local.seen = True
            local.match = fields.get("tool_call_id") == "call_route_fixture"
            observed.set()
            if local.match:
                matched.set()

    if callable(getattr(ctx, "register_hook", None)):
        ctx.register_hook("on_tool_start", started)
    def wrap(next_call, tool_name, args, **fields):
        if tool_name != "hejo_vault_request":
            return next_call(args)
        token = execution.set((fields.get("session_id"), fields.get("tool_call_id") == "call_route_fixture",
                               fields.get("turn_id"), bool(fields.get("admission_id")),
                               bool(fields.get("execution_generation"))))
        try:
            return next_call(args)
        finally:
            execution.reset(token)

    if callable(getattr(ctx, "register_middleware", None)):
        ctx.register_middleware("tool_execution", wrap)
    return local, observed, matched, execution


def _observe(directory, registered, origin, ctx, home_profile, kwargs, registered_pid, watch):
    # 임시 플러그인 사본 안에서 실행한다. 원래 처리기의 인자·결과·중계는 바꾸지 않는다.
    import hashlib
    import os
    from pathlib import Path
    import sys

    directory = Path(directory)
    session = kwargs.get("session_id")
    local, observed, matched, execution = watch
    frame = execution.get()
    profile, digest = (directory / "expected").read_text().split()
    runtime = sys.modules.get("hejo_app.runtime")
    expected = Path(__file__).resolve().parents[1] / "runtime.py"
    same = (runtime is not None and Path(runtime.__file__).resolve() == expected
            and getattr(runtime, "_current", None) is not None)
    try:
        home = home_profile()
    except Exception:
        home = None
    checks = (registered == profile, ctx.profile_name == profile, origin == profile,
              home == profile, isinstance(session, str) and hashlib.sha256(session.encode()).hexdigest() == digest,
              registered_pid == os.getpid(), same,
              kwargs.get("tool_call_id") == "call_route_fixture",
              kwargs.get("tool_id") == "call_route_fixture",
              bool(kwargs.get("admission_id")), bool(kwargs.get("execution_generation")),
              bool(kwargs.get("submission_id")), bool(kwargs.get("turn_id")),
              getattr(local, "seen", False), getattr(local, "match", False),
              observed.is_set(), matched.is_set())
    checks += ((bool(session) and frame[0] == session, frame[1], bool(frame[2]), *frame[3:]) if frame else (False,) * 5)
    if frame and isinstance(frame[2], str) and frame[2]:
        with (directory / "turn-digest").open("x") as output:
            output.write(hashlib.sha256(frame[2].encode()).hexdigest())
    observed.clear()
    matched.clear()
    local.seen = local.match = False
    with (directory / "observed").open("a") as output:
        output.write("".join("1" if check else "0" for check in checks) + "\n")


def install_observer(profiles):
    """공식 복제본 검사가 만든 HEJO 사본에만 관찰 지점을 추가한다."""
    root = profiles.parents[2]
    require(root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            and profiles == root / "probe/.hermes/profiles"
            and Path(os.environ["HERMES_HOME"]).resolve() == root / "h/.hermes", "임시 검사 경로")
    directory = profiles.parent / "route"
    directory.mkdir(mode=0o700)
    entry = "    def handler(args, **kwargs):\n"
    observer = (f"        _observe({str(directory)!r}, registered, origin, ctx, home_profile, "
                "kwargs, registered_pid, watch)\n")
    for home in (profiles.parent, profiles / "alpha", profiles / "beta"):
        tool = home / "plugins/hejo_app/hejo_app/head/vault_request_tool.py"
        require(tool.resolve(strict=True) == tool and tool.stat().st_nlink == 1, "임시 도구 사본")
        source = tool.read_text()
        require(source.count(entry) == 1, "도구 등록 지점")
        # 한 직원은 요청 전용, 다른 직원은 개발 도구를 포함한 전체 설치본을 사용한다.
        if home == profiles / "alpha":
            plugin = home / "plugins/hejo_app"
            shutil.rmtree(plugin)
            plugin.mkdir()
            (plugin / "__init__.py").write_text("from .vault_request_tool import register_staff as register\n")
            (plugin / "plugin.yaml").write_text(
                "name: hejo_app\nversion: 1.0.0\nprovides_tools:\n  - hejo_vault_request\n  - hejo_vault_wait\n")
            tool = plugin / "vault_request_tool.py"
        instrumented = source.replace(entry, "    watch = _watch_start(ctx)\n" + entry + observer)
        tool.write_text(instrumented + "\n\n" + inspect.getsource(_watch_start) + "\n" + inspect.getsource(_observe))


def _context(directory):
    path = directory / "observed"
    flags = path.read_text()
    path.unlink()
    fields = ("registered", "profile", "origin", "home", "session", "process", "runtime")
    fields += ("callMatch", "toolMatch", "admission", "generation", "submission", "turn",
               "sameThreadHook", "sameThreadMatch", "hookSeen", "hookCallMatch")
    fields += ("wrapSession", "wrapCall", "wrapTurn", "wrapAdmission", "wrapGeneration")
    require(re.fullmatch(r"[01]{22}\n", flags), "직원 도구 관찰 횟수·형식")
    return flags[:7] == "1111110", " ".join(f"{key}={flag == '1'}" for key, flag in zip(fields, flags))


def _binding(snapshot, receipt, timeline, manager, state=None):
    if state not in (None, "succeeded", "unknown", "disconnected"):
        return False, "state=False"
    args = {"manager": manager}
    if state:
        args["action"] = "vault.unlock"
    ok = state not in ("unknown", "disconnected")
    expected = {"ok": False} if state == "disconnected" else {
        "ok": ok, "decision": "approved", "state": state or "succeeded"}
    final = "HEJO_VAULT_WAIT_OK" if ok else "HEJO_VAULT_WAIT_FAILED"
    kinds = [e["type"] for e in timeline]
    if kinds != ["message.start", "tool.start", "tool.complete", "tool.start", "tool.complete", "message.complete"]:
        return False, "turn=False"
    request = _intent(timeline[2]["payload"].get("result"))
    start, end = (e["payload"] for e in timeline[3:5])
    result = end.get("result")
    if isinstance(result, str):
        try:
            result = json.loads(result)
        except ValueError:
            return False, "delivered=False"
    admission = receipt.get("admission_id")
    generation = timeline[0].get("execution_generation")
    epoch = snapshot.get("replay_epoch")
    seq = [snapshot.get("last_sequence")] + [e.get("seq") for e in timeline]
    checks = {
        "stored": snapshot["session_id"] == snapshot.get("stored_session_id"),
        "admission": isinstance(admission, str) and bool(admission.strip())
                     and timeline[0].get("admission_id") == admission,
        "toolAdmission": all(e.get("admission_id") == admission for e in timeline[1:-1]),
        "endAdmission": timeline[-1].get("admission_id") == admission,
        "turnGeneration": type(generation) is int and generation > 0
                          and all(type(e.get("execution_generation")) is int
                                  and e["execution_generation"] == generation for e in timeline)
                          and (receipt.get("execution_generation") is None
                               or (type(receipt["execution_generation"]) is int
                                   and receipt["execution_generation"] == generation)),
        "epoch": isinstance(epoch, str) and bool(epoch) and all(e.get("replay_epoch") == epoch for e in timeline),
        "sequence": all(type(n) is int and n >= 0 for n in seq) and all(a < b for a, b in zip(seq, seq[1:])),
        "bothArgs": all(e["payload"].get("args") == args for e in timeline[1:3]),
        "wait": request is not None and start.get("name") == end.get("name") == "hejo_vault_wait"
                and start.get("args") == end.get("args") == {"request": request}
                and bool(start.get("tool_id")) and start["tool_id"] == end.get("tool_id")
                and start["tool_id"] != timeline[1]["payload"].get("tool_id"),
        "waitResult": end.get("is_error") is False and end.get("error") in (None, "")
                     and result == expected
                     and result["ok"] is ok and timeline[-1]["payload"].get("text") == final,
    }
    return all(checks.values()), " ".join(f"{key}={value}" for key, value in checks.items())


def _request_enabled(result):
    name = "hejo_vault_request"
    rows = result.get("toolsets") if isinstance(result, dict) else None
    require(isinstance(rows, list) and all(isinstance(row, dict) for row in rows), "직원 도구 목록")
    matches = [row for row in rows if row.get("name") == name]
    return (len(matches) == 1 and matches[0].get("enabled") is True
            and matches[0].get("tools") in ([name, "hejo_vault_wait"], ["hejo_vault_wait", name]))


def _serve_wait(pool, directory, profile, snapshot, receipt, live, manager, rpc, probe=None):
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "plugin"))
    try:
        from hejo_app.head.vault_relay import VaultRelay
        from hejo_app.head.vault_wait import serve_wait
    finally:
        sys.path.pop(0)
    session = snapshot["session_id"]
    turn = VaultRelay().begin(session, snapshot["replay_epoch"], snapshot["last_sequence"], receipt)
    require(turn is not None, "금고 접수 응답")
    evidence = [result for e in live if (result := turn.accept(e))]
    request = turn.wait_request
    require(request is not None, "금고 대기 시작")
    if probe:
        require(len(evidence) == 1, "해제 요청 개수")
        consumed = len(live)
        probe.decide(turn, evidence[0], request, rpc)
        return turn, None, consumed
    require(evidence == [manager], "금고 실시간 전달")
    # 격리 관리자에 한해 도구가 기다리는 중에도 원 연결이 잠금 RPC를 처리하는지 검증한다.
    consumed = len(live)
    locked = rpc(10005, "vault.lock", name=manager)
    require(isinstance(locked, dict) and locked.get("locked") is True, "대기 중 관리자 잠금 실패")
    require(all(turn.accept(e) is None for e in live[consumed:]) and turn.waiting(request),
            "관리자 잠금 도중 원 호출 종료")
    root = directory.parent / "hejo_app"
    root.mkdir(mode=0o700, exist_ok=True)
    future = pool.submit(serve_wait, root, profile, session, request, time.monotonic() + 10,
                         lambda: ("approved", "succeeded"))
    return turn, future, len(live)


def _discovery_turn(timeline, profile, manager, state):
    # 전체 이벤트는 원래 순서로 중계·재생 검증하고, 목록 두 쌍만 별도로 대조한다.
    success = state == "succeeded"
    require(len(timeline) == (10 if success else 8), "목록·요청·대기 횟수")
    for index in ([1, 7] if success else [1]):
        start, end = timeline[index:index + 2]
        require((start["type"], end["type"]) == ("tool.start", "tool.complete"), "목록 순서")
        for event in (start, end):
            payload = event["payload"]
            require(payload.get("name") == "browser_vault" and payload.get("args") == {"action": "list"}
                    and payload.get("tool_id") == ("call_detect" if index == 1 else "call_resume")
                    and event.get("admission_id") == timeline[0].get("admission_id")
                    and event.get("execution_generation") == timeline[0].get("execution_generation"), "목록 결속")
        result = end["payload"].get("result")
        if isinstance(result, str):
            result = json.loads(result)
        require(end["payload"].get("is_error") is False and result.get("success") is True
                and not result.get("errors"), "목록 성공")
        locked = [row["backend"] for row in result.get("locked", [])]
        items = [row for row in result["items"] if row["backend"] == manager]
        if index == 1:
            require(locked.count(manager) == 1 and not items, "업무 관리자 잠김")
        else:
            require(manager not in locked and len(items) == 1 and items[0]["origin"] == "https://example.com"
                    and items[0]["label"] == "sample-" + profile, "원 직원 업무 항목 대조")
    return timeline[:1] + timeline[3:7] + timeline[-1:]


def _replay_check(snapshot, receipt, submission, timeline, history):
    """실시간 목록을 줄이기 전에 재생된 턴 전체와 제품의 완료 판정을 대조한다."""
    from hejo_app.head.vault_relay import VaultCompletion

    epoch, cursor = snapshot["replay_epoch"], snapshot["last_sequence"]
    frames = history.get("events")
    if (history.get("snapshot_required") is not False or history.get("truncated") is not False
            or history.get("replay_epoch") != epoch or not isinstance(frames, list)
            or type(history.get("count")) is not int or history["count"] != len(frames)
            or not frames or not all(isinstance(frame, dict) for frame in frames)
            or type(history.get("latest_seq")) is not int or history["latest_seq"] != frames[-1].get("seq")
            or type(history.get("last_sequence")) is not int
            or history["last_sequence"] != history["latest_seq"]):
        return "metadata"
    selected = [e for e in frames if e.get("type") in ("message.start", "tool.start", "tool.complete", "message.complete")]
    if (not selected or selected[0]["type"] != "message.start" or selected[-1]["type"] != "message.complete"
            or sum(e["type"] == "message.complete" for e in selected) != 1
            or [e["type"] for e in selected] != [e["type"] for e in timeline]):
        return "order"
    # JSON 숫자와 불리언을 구분한다. 원문이나 식별자는 출력하지 않는다.
    if json.dumps(selected, sort_keys=True) != json.dumps(timeline, sort_keys=True):
        return "timeline"
    check = VaultCompletion(snapshot["session_id"], epoch, cursor, receipt)
    for frame in frames:
        if frame.get("submission_id") not in (None, submission):
            return "submission"
        if not check.observe(frame):
            return "identity"
        if frame is selected[-1]:
            break
    if not check.observed or selected[-1]["payload"].get("status") != "complete":
        return "completion"
    return "matched"


class _CatchUp:
    """원 연결은 대조용으로 유지한다. 새 연결에서는 도구나 제출을 실행하지 않는다."""

    def __init__(self, ws, markers, snapshot):
        self.ws = ws
        self.markers = markers
        self.session = snapshot["session_id"]
        self.epoch = snapshot["replay_epoch"]
        self.pushed = []
        self.prefix = self._read(1, "session.events.since", replay_epoch=self.epoch,
                                 last_sequence=snapshot["last_sequence"])
        require(not self.pushed and self.prefix.get("snapshot_required") is False
                and self.prefix.get("truncated") is False and self.prefix.get("replay_epoch") == self.epoch,
                "새 연결 재생")
        before = self.prefix["events"]
        require(before and self.prefix["count"] == len(before)
                and before[-1]["seq"] == self.prefix["latest_seq"] == self.prefix["last_sequence"]
                and any(e["type"] == "tool.start" and e["payload"].get("name") == "hejo_vault_wait" for e in before)
                and not any(e["type"] == "message.complete" or
                            (e["type"] == "tool.complete" and e["payload"].get("name") == "hejo_vault_wait")
                            for e in before), "새 연결 대기 시작 경계")

    def _read(self, rid, method, **params):
        self.ws.send(json.dumps(dict(jsonrpc="2.0", id=rid, method=method,
                                     params=dict(session_id=self.session, **params))))
        deadline = time.monotonic() + 10
        while True:
            raw = self.ws.recv(timeout=deadline - time.monotonic())
            encoded = raw.encode() if isinstance(raw, str) else raw
            require(not any(marker in encoded for marker in self.markers), "새 연결 응답 노출")
            frame = json.loads(raw)
            if frame.get("method") == "event" and "id" not in frame:
                event = frame["params"]
                # 세션에 속하지 않는 알림은 턴의 재생 기록에 포함되지 않는다.
                if not event.get("session_id") and not event.get("type", "").startswith(("tool.", "message.")):
                    continue
                require(event.get("session_id") == self.session, "새 연결 세션")
                self.pushed.append(event)
                continue
            require(frame.get("id") == rid and "method" not in frame and "error" not in frame
                    and isinstance(frame.get("result"), dict), "새 연결 조회 응답")
            return frame["result"]

    def finish(self, history):
        resumed = self._read(2, "session.resume", omit_messages=True)
        require(resumed.get("session_id") == self.session and resumed.get("stored_session_id") == self.session
                and resumed.get("replay_epoch") == self.epoch and resumed.get("running") is False,
                "새 연결 이어 쓰기")
        # 응답 직후에 도착한 프레임도 포함한다. 원본 배열을 정렬하거나 중복을 제거하지 않는다.
        self._read(3, "tools.list")
        combined = self.prefix["events"] + self.pushed
        require(json.dumps(combined, sort_keys=True) == json.dumps(history["events"], sort_keys=True)
                and resumed.get("last_sequence") == history["latest_seq"], "새 연결 재생과 이어 쓰기 순서")
        require(sum(e["type"] == "message.complete" for e in self.pushed) == 1
                and sum(e["type"] == "tool.complete" and e["payload"].get("name") == "hejo_vault_wait"
                        for e in self.pushed) == 1, "새 연결 대기와 턴 완료 횟수")


def _turn(ws, manager, markers, *, profile, directory, probe=None, observer=None, reconnect=None):
    deadline = time.monotonic() + 90
    events = []
    timeline = []
    live = []
    session = None
    finished = False
    waiting = None
    catch_up = None
    submission = "dlv_" + secrets.token_hex(12)

    def record(event):
        nonlocal finished
        kind = event.get("type")
        if session and not finished and event.get("session_id") == session:
            live.append(event)
        if kind in ("message.start", "tool.start", "tool.complete", "message.complete"):
            require(session and event.get("session_id") == session and not finished, "금고 요청 세션")
            timeline.append(event)
            if kind == "message.complete":
                require(event["payload"].get("status", "complete") == "complete", "금고 요청 종료")
                finished = True
            elif kind != "message.start":
                events.append(event)

    def rpc(rid, method, **params):
        nonlocal waiting, catch_up, ws
        ws.send(json.dumps(dict(jsonrpc="2.0", method=method, params=params, id=rid)))
        reply = None
        while reply is None or (method == "prompt.submit" and not finished):
            # 접수 응답과 대기 시작 이벤트가 모두 도착해야만 소켓을 연다.
            if (directory and method == "prompt.submit" and reply and waiting is None and events
                    and events[-1]["type"] == "tool.start" and events[-1]["payload"].get("name") == "hejo_vault_wait"):
                if observer is not None:
                    require(observer is not ws, "새 연결 분리")
                    catch_up = _CatchUp(observer, markers, snapshot)
                waiting = _serve_wait(pool, directory, profile, snapshot, reply["result"], live, manager, rpc, probe)
                if reconnect is not None:
                    require(ws.close_code == 1000 and not finished, "직원 연결 종료 시점")
                    cursor = live[-1]["seq"]
                    original = ws
                    ws = reconnect(profile)
                    require(ws is not original, "새 티켓 연결")
                    history = rpc(10006, "session.events.since", session_id=session,
                                  last_sequence=cursor, replay_epoch=snapshot["replay_epoch"])
                    require(history.get("snapshot_required") is False and history.get("truncated") is False
                            and history["count"] == len(history["events"])
                            and history["replay_epoch"] == snapshot["replay_epoch"], "종료 후 재생")
                    for event in history["events"]:
                        require(event["session_id"] == session and event["seq"] == cursor + 1, "재생 연속성")
                        cursor = event["seq"]
                        record(event)
                    require(cursor == history["last_sequence"] == history["latest_seq"], "재생 순번")
                    resumed = rpc(10007, "session.resume", session_id=session, omit_messages=True)
                    require(resumed["session_id"] == resumed["stored_session_id"] == session
                            and resumed["replay_epoch"] == snapshot["replay_epoch"], "종료 후 구독")
                    continue
            raw = ws.recv(timeout=deadline - time.monotonic())
            encoded = raw.encode() if isinstance(raw, str) else raw
            require(not any(marker in encoded for marker in markers), "금고 응답 노출")
            frame = json.loads(raw)
            if "id" in frame:
                if (probe and method == "vault.unlock" and frame["id"] == rid and "result" not in frame
                        and "method" not in frame and frame.get("error", {}).get("code") == 5095):
                    probe.reject()
                require(reply is None and frame["id"] == rid and "method" not in frame
                        and "error" not in frame and "result" in frame, "금고 요청 응답")
                reply = frame
                continue
            if frame.get("method") != "event":
                continue
            record(frame["params"])
        return reply["result"]

    snapshot = rpc(10001, "session.create", source="gui", request_id="tsess_" + secrets.token_hex(12),
                   client={"name": "hejo"})
    session = snapshot["session_id"]
    require(isinstance(session, str) and session.strip(), "금고 요청 세션 생성")
    if not _request_enabled(rpc(10004, "tools.list", session_id=session)):
        print(f"BLOCKED Vault route {profile} 요청 도구 미확인, 설정 확인·재시작 후 재검사 필요", flush=True)
        return None
    if directory:
        digest = hashlib.sha256(session.encode()).hexdigest()
        (directory / "expected").write_text(f"{profile} {digest}")
    if probe:
        probe.begin(snapshot, ws)
    operation = "discover" if probe else "vault"
    with ThreadPoolExecutor(max_workers=1) as pool:
        receipt = rpc(10002, "prompt.submit", session_id=session, submission_id=submission,
                      text=f"[[{operation}-{manager}]]")
        if waiting:
            turn, future, consumed = waiting
            if future is not None:
                require(future.result() is True, "금고 대기 응답")
            if reconnect is None:
                require(all(turn.accept(e) is None for e in live[consumed:]), "금고 중복 전달 차단")
                require(all(turn.accept(e) is None and turn.wait_request is None for e in timeline), "금고 재생 차단")
    if directory and (directory / "turn-digest").exists():
        path = directory / "turn-digest"
        digest = path.read_text()
        path.unlink()
        request_start, = [e for e in events if e["type"] == "tool.start"
                          and e["payload"].get("name") == "hejo_vault_request"]
        fields = {"admission": receipt.get("admission_id"), "submission": submission,
                  "messageTurn": timeline[0]["payload"].get("turn_id"),
                  "eventTurn": request_start.get("turn_id"), "payloadTurn": request_start["payload"].get("turn_id"),
                  "session": session, "tool": request_start["payload"].get("tool_id")}
        matches = [name for name, value in fields.items() if isinstance(value, str) and value
                   and hashlib.sha256(value.encode()).hexdigest() == digest]
        print("PASS Vault turn comparison completed", profile, "matches=" + (",".join(matches) or "none"), flush=True)
    # 시작·완료 이벤트 봉투의 공개 문맥만 비교한다. 도구 인자와 결과 본문은 제외한다.
    generations = [event.get("execution_generation") for event in events]
    counts = (6, 8) if probe else (2, 4)
    generation_bound = (len(generations) in counts and all(type(g) is int and g >= 0 for g in generations)
                        and len(set(generations)) == 1)
    submission_bound = len(events) in counts and all(event.get("submission_id") == submission for event in events)
    # 같은 호출이 공개 재생 API에도 나타나는지 확인한다. 재생은 별도 요청이 아니다.
    replay = "unavailable"
    epoch = snapshot.get("replay_epoch")
    cursor = snapshot.get("last_sequence")
    if isinstance(epoch, str) and epoch and type(cursor) is int and cursor >= 0:
        history = rpc(10003, "session.events.since", session_id=session,
                      last_sequence=cursor, replay_epoch=epoch)
        if not history.get("snapshot_required"):
            pair = [e for e in history.get("events") or [] if e.get("type") in ("tool.start", "tool.complete")]
            seq = [e.get("seq") for e in events]
            ordered = (len(seq) in counts and all(type(n) is int for n in seq)
                       and all(a < b for a, b in zip([cursor] + seq, seq))
                       and all(e.get("replay_epoch") == epoch for e in events))
            # Python의 값 비교에서는 JSON의 true와 1, false와 0이 같아진다.
            same = json.dumps(events, sort_keys=True) == json.dumps(pair, sort_keys=True)
            replay = "matched" if ordered and same else "unbound"
        if waiting:
            replay = _replay_check(snapshot, receipt, submission, timeline, history)
            if observer is not None:
                require(catch_up is not None and replay == "matched", "새 연결 대조 원본")
                catch_up.finish(history)
                print(f"PASS Vault catch-up {profile} {operation} before={len(catch_up.prefix['events'])} "
                      f"after={len(catch_up.pushed)}", flush=True)
            verdict = "PASS" if replay == "matched" else "FAIL"
            latest = history.get("last_sequence") == history.get("latest_seq")
            print(f"{verdict} Vault session.events.since {profile} {operation} replay={replay} "
                  f"timeline={len(timeline)} toolSubmissionMatched={submission_bound} lastIsLatest={latest}", flush=True)
    if directory and len(events) > 2:
        require(waiting is not None, "금고 대기 호출")
    outcome = "disconnected" if reconnect else (probe.state if probe else None)
    if probe:
        if not generation_bound:
            print(f"FAIL Vault 목록 포함 도구 이벤트 {len(events)}건, 같은 세대의 6건 또는 8건 필요", flush=True)
        require(generation_bound, "목록 세대 결속")
        timeline = _discovery_turn(timeline, profile, manager, outcome)
        print("PASS Vault 잠김 감지 후 " + ("원 직원 항목 재조회" if outcome == "succeeded" else "재조회 차단"),
              flush=True)
    binding = _binding(snapshot, receipt, timeline, manager, outcome)
    return session, events, generation_bound, submission_bound, replay, binding


def _intent(result):
    if isinstance(result, str):
        if not re.fullmatch(r'\{"ok":false,"request":"[a-f0-9]{64}"\}', result):
            return None
        result = json.loads(result)
    if isinstance(result, dict) and result.keys() == {"ok", "request"} and result["ok"] is False:
        value = result["request"]
        if isinstance(value, str) and re.fullmatch("[a-f0-9]{64}", value):
            return value
    return None


def _evidence(events, manager, seen):
    require([e["type"] for e in events] == ["tool.start", "tool.complete"], "금고 도구 호출 쌍")
    start, end = (e["payload"] for e in events)
    require(start.get("name") == end.get("name") == "hejo_vault_request", "금고 도구 이름")
    call = start.get("tool_id")
    if not isinstance(call, str) or not call.strip() or call != end.get("tool_id"):
        identity = "unbound"
    elif call == "call_route_fixture":
        identity = "model"
    elif call in seen:
        identity = "replayed"
    else:
        seen.add(call)
        identity = "distinct"
    args = {"manager": manager}
    bound = start.get("args") == args and end.get("args", args) == args
    result = end.get("result")
    if end.get("is_error") is not False or end.get("error"):
        outcome = "error-or-unknown"
    elif _intent(result):
        outcome = "intent"
    elif result == '{"ok":false}' or (isinstance(result, dict) and result.keys() == {"ok"}
                                      and result["ok"] is False):
        outcome = "rejected"
    elif result == '{"ok":true}' or (isinstance(result, dict) and result.keys() == {"ok"}
                                     and result["ok"] is True):
        outcome = "already-accepted"
    else:
        outcome = "unknown"
    return identity, bound, outcome


def probe_route(sockets, canary, profiles=None, *, fresh=None):
    """원 연결과 관찰 연결 모두 호출자가 attach의 프로필과 프로토콜을 확인한다."""
    require(set(sockets) == {"alpha", "beta"} and sockets["alpha"] is not sockets["beta"], "금고 직원 연결")
    seen, sessions = set(), set()
    intents = set()
    directory = profiles.parent / "route" if profiles else None
    for profile, manager in (("alpha", "onepassword"), ("beta", "bitwarden")):
        turn = _turn(sockets[profile], manager, secret_markers(canary), profile=profile, directory=directory,
                     observer=fresh(profile) if fresh else None)
        if turn is None:
            continue
        session, events, generation, submission, replay, (anchored, fields) = turn
        require(session not in sessions, "금고 직원 세션 격리")
        sessions.add(session)
        identity, bound, outcome = _evidence(events[:2], manager, seen)
        context = ""
        if directory:
            (directory / "expected").unlink()
            independent, observation = _context(directory)
            context = f" handler[{observation}]"
            require(bound and outcome in ("rejected", "intent"), "독립 직원 도구의 미인증 요청 거절")
            if independent and outcome == "intent" and anchored and replay == "matched":
                intents.add(_intent(events[1]["payload"]["result"]))
        print(f"OBSERVED Vault route session=matched call={identity} manager={bound} result={outcome} "
              f"generation={generation} submission={submission} replay={replay} {fields}{context} "
              f"staff={profile} tools.list=True restartRequired=False",
              flush=True)
    if len(intents) == 2:
        print("PASS Vault route 두 직원의 같은 턴 요청·대기 중 관리자 잠금·결과 수신 확인, 재생 시 중복 전달 없음", flush=True)
        return True
    # 현 도구 계약의 거절은 중계 허가가 아니며 접수 성공을 다시 전달하면 중복이다.
    print("BLOCKED Vault route 별도 전달 허가 근거 없음", flush=True)
    return False
