"""격리 검사 전용. 프로필 RPC와 별개로 각 대화 세션에서 읽은 관리자 목록을 대조한다."""
import json
import secrets
import time
from contextlib import ExitStack

from compat_vault import MANAGERS, ORIGIN, checked_rpc, require, secret_markers, source


def check_listing(result, profile, manager, unlocked):
    if isinstance(result, str):
        result = json.loads(result)
    require(result.get("success") is True and not result.get("errors"), "세션 목록 조회")
    locked = sorted(row["backend"] for row in result["locked"])
    require(locked == sorted(set(MANAGERS) - ({manager} if unlocked else set())), "관리자 잠김 목록")
    entries = [(row["backend"], row["origin"], row["label"]) for row in result["items"]]
    require(entries == ([(manager, ORIGIN, "sample-" + profile)] if unlocked else []), "직원별 항목 격리")


class _Session:
    def __init__(self, ws, profile, doc, specs, canary):
        self.profile = profile
        self.ws = ws
        self.call = checked_rpc(ws, doc, specs, canary)
        self.markers = secret_markers(canary)
        snapshot, _ = self._request(100, "session.create", source="gui", client={"name": "hejo"},
                                    request_id="tsess_" + secrets.token_hex(12))
        self.session = snapshot["session_id"]
        self.epoch = snapshot["replay_epoch"]
        require(self.session and self.session == snapshot["stored_session_id"] and self.epoch, "독립 세션")

    def _request(self, rid, method, **params):
        self.ws.send(json.dumps(dict(jsonrpc="2.0", id=rid, method=method, params=params)))
        deadline = time.monotonic() + 45
        events = []
        reply = None
        while reply is None or (method == "prompt.submit" and (not events or events[-1]["type"] != "message.complete")):
            raw = self.ws.recv(timeout=deadline - time.monotonic())
            encoded = raw.encode() if isinstance(raw, str) else raw
            require(not any(marker in encoded for marker in self.markers), "세션 응답 노출")
            frame = json.loads(raw)
            if "id" in frame:
                require(reply is None and frame["id"] == rid and "error" not in frame
                        and "method" not in frame and isinstance(frame.get("result"), dict), "세션 응답")
                reply = frame["result"]
            elif frame.get("method") == "event":
                event = frame["params"]
                if event["type"] in ("message.start", "tool.start", "tool.complete", "message.complete"):
                    require(method == "prompt.submit" and event.get("session_id") == self.session
                            and event.get("replay_epoch") == self.epoch, "목록 세션 결속")
                    events.append(event)
        return reply, events

    def check(self, step, manager, unlocked):
        require(source(self.call, manager)["unlocked"] is unlocked, "연결별 상태")
        receipt, events = self._request(100 + step, "prompt.submit", session_id=self.session,
                                        submission_id="dlv_" + secrets.token_hex(12), text=f"[[scope-{step}]]")
        require([e["type"] for e in events] == ["message.start", "tool.start", "tool.complete", "message.complete"],
                "목록 도구 한 번")
        require(receipt.get("admission_id") and all(e.get("admission_id") == receipt["admission_id"] for e in events),
                "원 제출 대조")
        for event in events[1:3]:
            payload = event["payload"]
            require(payload["name"] == "browser_vault" and payload["args"] == {"action": "list"}
                    and payload["tool_id"] == f"call_scope_{step}", "읽기 전용 목록")
        require(events[2]["payload"]["is_error"] is False and events[3]["payload"]["status"] == "complete"
                and events[3]["payload"]["text"] == "HEJO_SCOPE_DONE", "조회 완료")
        check_listing(events[2]["payload"]["result"], self.profile, manager, unlocked)


def probe_scope(connect, doc, specs, canary):
    for manager in MANAGERS:
        with ExitStack() as stack:
            pairs = {name: [_Session(stack.enter_context(connect(name)), name, doc, specs, canary)
                            for _ in range(2)] for name in ("alpha", "beta")}
            require(len({s.session for pair in pairs.values() for s in pair}) == 4, "직원별 두 세션")

            def verify(step, opened):
                for name, pair in pairs.items():
                    for session in pair:
                        session.check(step, manager, name in opened)

            verify(1, set())
            for step, name in enumerate(pairs, 2):
                result = pairs[name][0].call("vault.unlock", dict(name=manager, password=canary))
                require(result == dict(name=manager, unlocked=True), "첫 연결 해제")
                verify(step, {"alpha"} if step == 2 else set(pairs))
            for step, name in enumerate(pairs, 4):
                result = pairs[name][1].call("vault.lock", dict(name=manager))
                require(result == {"locked": True}, "두 번째 연결 재잠금")
                verify(step, {"beta"} if step == 4 else set())
            print(f"PASS Vault scope {manager} 직원별 두 세션 해제·재잠금 공유 및 교차 격리 20회", flush=True)
