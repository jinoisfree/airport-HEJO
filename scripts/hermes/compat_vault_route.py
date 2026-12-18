"""격리된 check-compat.sh 전용. 공개 이벤트에서 관측한 증거의 종류만 출력한다."""
import json
import secrets
import time

from compat_vault import require, secret_markers


def _turn(ws, manager, markers):
    deadline = time.monotonic() + 90
    events = []
    session = None
    finished = False
    submission = "dlv_" + secrets.token_hex(12)

    def rpc(rid, method, **params):
        nonlocal finished
        ws.send(json.dumps(dict(jsonrpc="2.0", method=method, params=params, id=rid)))
        reply = None
        while reply is None or (session and not finished):
            raw = ws.recv(timeout=deadline - time.monotonic())
            encoded = raw.encode() if isinstance(raw, str) else raw
            require(not any(marker in encoded for marker in markers), "금고 응답 노출")
            frame = json.loads(raw)
            if "id" in frame:
                require(reply is None and frame["id"] == rid and "method" not in frame
                        and "error" not in frame and "result" in frame, "금고 요청 응답")
                reply = frame
                continue
            if frame.get("method") != "event":
                continue
            event = frame["params"]
            kind = event.get("type")
            if kind in ("tool.start", "tool.complete", "message.complete"):
                require(session and event.get("session_id") == session and not finished, "금고 요청 세션")
                if kind == "message.complete":
                    require(event["payload"].get("status", "complete") == "complete", "금고 요청 종료")
                    finished = True
                else:
                    events.append(event)
        return reply["result"]

    snapshot = rpc(10001, "session.create", source="gui", request_id="tsess_" + secrets.token_hex(12),
                   client={"name": "hejo"})
    session = snapshot["session_id"]
    require(isinstance(session, str) and session.strip(), "금고 요청 세션 생성")
    rpc(10002, "prompt.submit", session_id=session, submission_id=submission,
        text=f"[[vault-{manager}]]")
    # 시작·완료 이벤트 봉투의 공개 문맥만 비교한다. 도구 인자와 결과 본문은 제외한다.
    generations = [event.get("execution_generation") for event in events]
    generation_bound = (len(generations) == 2 and all(type(g) is int and g >= 0 for g in generations)
                        and generations[0] == generations[1])
    submission_bound = len(events) == 2 and all(event.get("submission_id") == submission for event in events)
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
            ordered = (len(seq) == 2 and all(type(n) is int for n in seq) and cursor < seq[0] < seq[1]
                       and all(e.get("replay_epoch") == epoch for e in events))
            # Python의 값 비교에서는 JSON의 true와 1, false와 0이 같아진다.
            same = json.dumps(events, sort_keys=True) == json.dumps(pair, sort_keys=True)
            replay = "matched" if ordered and same else "unbound"
    return session, events, generation_bound, submission_bound, replay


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
    elif result == '{"ok":false}' or (isinstance(result, dict) and result.keys() == {"ok"}
                                      and result["ok"] is False):
        outcome = "rejected"
    elif result == '{"ok":true}' or (isinstance(result, dict) and result.keys() == {"ok"}
                                     and result["ok"] is True):
        outcome = "already-accepted"
    else:
        outcome = "unknown"
    return identity, bound, outcome


def probe_route(sockets, canary):
    """호출자가 attach의 profile_id와 프로토콜을 확인한 두 연결만 사용한다."""
    require(set(sockets) == {"alpha", "beta"} and sockets["alpha"] is not sockets["beta"], "금고 직원 연결")
    seen, sessions = set(), set()
    for profile, manager in (("alpha", "onepassword"), ("beta", "bitwarden")):
        session, events, generation, submission, replay = _turn(sockets[profile], manager, secret_markers(canary))
        require(session not in sessions, "금고 직원 세션 격리")
        sessions.add(session)
        identity, bound, outcome = _evidence(events, manager, seen)
        print(f"OBSERVED Vault route session=matched call={identity} manager={bound} result={outcome} "
              f"generation={generation} submission={submission} replay={replay}",
              flush=True)
    # 현 도구 계약의 거절은 중계 허가가 아니며 접수 성공을 다시 전달하면 중복이다.
    print("BLOCKED Vault route 별도 전달 허가 근거 없음", flush=True)
    return False
