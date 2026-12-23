"""check-compat.sh --follow-up 전용. 백그라운드 완료 뒤의 후속 답(계약 6절)을 임시 환경의 실제 게이트웨이에서 검사한다.

복사한 HEJO 플러그인의 제품 경로(`runtime.get_runtime()`: GatewayPool·GatewayRunner·Engine·Store)를 이 프로세스의 웹 서버(임의 루프백 포트)에
마운트하고, 앱처럼 REST로 보내고 SSE로 듣는다. 기록은 셋이며 서로 독립이다.
- 원본: 이 파일의 별도 WebSocket이 같은 세션을 구독해 받은 게이트웨이 이벤트(HEJO 코드를 거치지 않는다)
- DB: 읽기 전용 연결로 짧게 훑은 전달 행과 처음 본 시각
- SSE·REST: 화면이 받는 메시지
시점은 가짜 모델(`fake_model_server.py --follow-up`)과 백그라운드 명령이 기다리는 신호 파일로 정한다. 모든 기다림에 상한이 있다.

일으키려던 일이 원본 이벤트에 없으면 결과와 무관하게 `FAIL … 조건 미발생`이다. 새 함수·열이 없는 옛 플러그인에서도 준비되고 결과로 실패한다.
출력에는 이름·상태·고정 표식만 쓴다(본문·식별자·경로 없음). 판정 함수 자체 시험은 `test_follow_up_compat.py`.
"""
from __future__ import annotations

import argparse
import ast
import asyncio
import json
import os
import re
import socket
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
import urllib.request
from pathlib import Path

from check_compat import PLUGIN_PREFIX, Api, wait_until

# 출력 무늬 관측(`watch_kind`)이 내부 이름 f6을 쓰므로 F6은 비워 둔다.
SCENES = {"F1": "뒤늦은 완료", "F2": "겹친 질문", "F3": "알림 합치기", "F4": "침묵", "F5": "재시작",
          "F7": "겹친 질문의 보안 입력"}
SECURE_TOOL = "hejo_secure_input"  # 도구와 툴셋의 이름이 같다
AUTO_KIND = "process_complete"
SILENT = "NO_REPLY"
MARK = re.compile(r"HEJO_F\d_[A-Z]+|HEJO_FOLLOW_RESULT|\bNO_REPLY\b")
EMPLOYEE = "hejo-follow"
# F7 전용. 새로 채용한 직원의 프로필에는 HEJO 플러그인이 없어 보안 입력 도구도 없다. 플러그인이 설치된 임시 홈의 기본 프로필을 쓴다.
SECURE_EMPLOYEE = "default"
TURN_SECONDS = 90     # 내 질문 한 턴
NOTICE_SECONDS = 45   # 명령 종료 → 알림(Hermes가 5초마다 확인) → 자동 차례 끝
SHOW_SECONDS = 10     # 원본 완료 → HEJO 표시
SETTLE_SECONDS = 2    # 늦은 중복이 없는지 더 보는 시간
UNMET = "조건 미발생: "


class ProbeFailure(Exception):
    """정해진 사유만 전달한다. 외부 예외 메시지를 넣지 않는다."""


def marks(text):
    return MARK.findall(text) if isinstance(text, str) else []


# -- 판정(순수 함수) -------------------------------------------------------------------------------------------------
def turns(raw):
    """원본 이벤트를 접수별 차례로 묶는다(처음 나온 순서)."""
    table = {}
    for event in raw:
        key = event.get("admission_id")
        if not key or event["type"] not in ("message.start", "tool.start", "message.complete"):
            continue
        turn = table.setdefault(key, dict(id=key, kind=None, start=None, tool=None, secure=None, done=None, outcome=None,
                                          status=None, empty=True, marks=[]))
        if event["type"] == "message.start":
            turn["start"], turn["kind"] = event["at"], event.get("display_kind")
        elif event["type"] == "tool.start":
            turn["tool"] = turn["tool"] or event["at"]
            if event.get("secure"):
                turn["secure"] = turn["secure"] or event["at"]
        elif turn["done"] is None:
            turn.update(done=event["at"], outcome=event.get("outcome"), status=event.get("status"),
                        empty=event.get("empty", True), marks=event.get("marks") or [])
    return list(table.values())


def _auto(rec, mark=None):
    """끝까지 돈 백그라운드 완료 차례(표식이 있으면 그 답을 낸 것)."""
    return next((t for t in turns(rec["raw"]) if t["kind"] == AUTO_KIND and t["start"] and t["done"]
                 and (mark is None or mark in t["marks"])), None)


def waiting(raw, automation, after, before=float("inf")):
    """두 시각 사이의 원본에서 Hermes 대기열에 알림(True)이나 질문(False)이 줄 서 있었는가."""
    return any(automation in e.get("queued", ()) and after < e["at"] < before for e in raw)


def _own(rec, mark):
    return next((t for t in turns(rec["raw"]) if t["kind"] is None and t["start"] and t["done"] and mark in t["marks"]), None)


def _agent(rec):
    return [m for m in rec["messages"] if m["author"] == "agent"]


def _answered(rec, delivery, mark):
    """내 질문의 전달이 자기 답으로 끝났는가. 어긋난 이유 또는 None."""
    row = rec["deliveries"].get(delivery)
    if row is None:
        return "전달 행이 없음"
    if row["state"] != "done" or row["error"]:
        return f"전달이 {row['state']}({row['error'] or '오류 없음'})"
    replies = [m for m in _agent(rec) if m["delivery"] == delivery]
    if len(replies) != 1 or replies[0]["state"] != "completed":
        return "완료된 답이 하나가 아님"
    if replies[0]["marks"] != [mark]:
        return "다른 답이 붙음" if replies[0]["marks"] else "빈 답으로 닫힘"
    return None


def _followed(rec, mark, first):
    """자동 차례의 답이 후속 전달로 정확히 한 번 떴는가. 어긋난 이유 또는 None."""
    shown = [m for m in _agent(rec) if mark in m["marks"]]
    if len(shown) != 1:
        return "자동 차례는 끝났으나 답이 뜨지 않음" if not shown else f"답이 {len(shown)}번 뜸"
    message = shown[0]
    if message["marks"] != [mark] or message["state"] != "completed":
        return f"답이 다른 답과 섞였거나 완료되지 않음({message['state']})"
    row = rec["deliveries"].get(message["delivery"]) or {}
    if message["delivery"] == first or row.get("follow_up_of") != first:
        return "답이 첫 전달을 가리키는 후속 전달에 있지 않음"
    completed = sum(1 for e in rec["sse"] if e["type"] == "message.completed" and e["message"] == message["id"])
    if completed != 1:
        return f"message.completed가 {completed}개"
    return None


def _count(rec, users, agents):
    have = len(rec["messages"]) - len(_agent(rec)), len(_agent(rec))
    return None if have == (users, agents) else f"메시지 수가 다름(내 글 {have[0]}/{users}, 답 {have[1]}/{agents})"


def _verdict(*reasons):
    found = [reason for reason in reasons if reason]
    return not found, "; ".join(found)


def judge_f1(rec):
    first = rec["sent"][0]
    own, auto = _own(rec, "HEJO_F1_FIRST"), _auto(rec, "HEJO_FOLLOW_RESULT")
    if not own or not auto or auto["start"] < own["done"]:
        return False, UNMET + "첫 답이 끝난 뒤 시작해 끝난 백그라운드 완료 차례가 없음"
    return _verdict(_answered(rec, first, "HEJO_F1_FIRST"), _followed(rec, "HEJO_FOLLOW_RESULT", first), _count(rec, 1, 2))


def judge_f2(rec):
    auto, times = _auto(rec, "HEJO_F2_AUTO"), rec["times"]
    if (not auto or not auto["tool"] or "sent2" not in times or "sent3" not in times
            or not auto["start"] < times["sent2"] < times["sent3"] < auto["done"]):
        return False, UNMET + "도구를 부른 자동 차례가 도는 동안 질문 둘을 보내지 못함"
    first, second, third = rec["sent"]
    follow = [row for row in rec["deliveries"].values() if row["follow_up_of"] == first]
    late = None
    if not follow:
        late = "후속 전달 행이 없음"
    elif min(row["seen"] for row in follow) >= auto["tool"]:
        late = "후속 전달 행이 첫 tool.start보다 늦음"
    cancelled = any(t["outcome"] in ("cancelled", "steered") for t in turns(rec["raw"]))
    return _verdict(*(why and f"질문 {n}: {why}" for n, why in (
        (2, _answered(rec, second, "HEJO_F2_SECOND")), (3, _answered(rec, third, "HEJO_F2_THIRD")))),
        "취소되거나 합쳐진 접수가 있음" if cancelled else None,
        _followed(rec, "HEJO_F2_AUTO", first), late, _count(rec, 3, 4))


def judge_f3(rec):
    own, auto = _own(rec, "HEJO_F3_OWN"), _auto(rec, "HEJO_F3_RESULT")
    folded = [t for t in turns(rec["raw"]) if own and t["id"] != own["id"] and t["outcome"] == "cancelled" and t["empty"]
              and t["start"] is None and own["start"] < t["done"] < own["done"]]
    if not own or not auto or not folded:
        return False, UNMET + "내 차례가 도는 동안 다른 접수의 빈 취소 완료와 합쳐진 완료 차례가 없음"
    first = rec["sent"][0]
    closed = (rec["deliveries"].get(first) or {}).get("closed")
    early = closed is not None and closed < rec["times"]["released"]
    return _verdict("내 답이 나오기 전에 전달이 일찍 닫힘" if early else None, _answered(rec, first, "HEJO_F3_OWN"),
                    _followed(rec, "HEJO_F3_RESULT", first), _count(rec, 1, 2))


def judge_f4(rec):
    auto = _auto(rec)
    if not auto or not rec["silent_served"] or not (auto["empty"] or auto["marks"] == [SILENT]):
        return False, UNMET + "침묵 표식으로 끝난 백그라운드 완료 차례가 없음"
    first = rec["sent"][0]
    created = {e["message"] for e in rec["sse"] if e["type"] == "message.created"}
    return _verdict(_answered(rec, first, "HEJO_F4_FIRST"), _count(rec, 1, 1),
                    "후속 전달 행이 남음" if len(rec["deliveries"]) != 1 else None,
                    "화면에 새 메시지 이벤트가 나감" if len(created) > 2 else None)


def judge_f5(rec):
    first, auto = rec["sent"][0], _auto(rec, "HEJO_F5_RESULT")
    if not auto or "rebuilt" not in rec["times"] or auto["start"] < rec["times"]["rebuilt"]:
        return False, UNMET + "HEJO를 다시 만든 뒤 시작해 끝난 백그라운드 완료 차례가 없음"
    return _verdict(_answered(rec, first, "HEJO_F5_FIRST"), _followed(rec, "HEJO_F5_RESULT", first), _count(rec, 1, 2))


def judge_f7(rec):
    own, auto = _own(rec, "HEJO_F7_FIRST"), _auto(rec, "HEJO_F7_AUTO")
    # 질문 1이 끝난 뒤에 시작한 자동 차례 동안 줄 선 질문은 질문 2뿐이다(질문 1의 옛 대기 상태는 그 전에만 있다)
    if not own or not auto or auto["start"] < own["done"] or not waiting(rec["raw"], False, auto["start"], auto["done"]):
        return False, UNMET + "자동 차례가 도는 동안 질문 2가 Hermes 대기열에 없었음"
    # 이 세션에서 자동 차례 뒤에 도는 질문은 질문 2뿐이다
    if not any(t["kind"] is None and t["start"] and t["start"] > auto["start"] and t["secure"] for t in turns(rec["raw"])):
        return False, UNMET + "질문 2의 접수로 찍힌 보안 입력 도구의 tool.start가 없음"
    first, second = rec["sent"]
    calls = rec["calls"]
    linked = None
    if len(calls) != 1:
        linked = f"보안 입력 연결 함수가 {len(calls)}회 불림"
    elif calls[0]["delivery"] != second:
        linked = "보안 입력 연결 함수가 질문 2가 아닌 전달로 불림"
    elif calls[0]["live"] is not True:
        linked = "보안 입력 연결 함수가 불릴 때 권한이 살아 있지 않음"
    second_answer = _answered(rec, second, "HEJO_F7_SECOND")
    return _verdict(linked, second_answer and f"질문 2: {second_answer}",
                    _followed(rec, "HEJO_F7_AUTO", first), _count(rec, 2, 3))


JUDGES = {"F1": judge_f1, "F2": judge_f2, "F3": judge_f3, "F4": judge_f4, "F5": judge_f5, "F7": judge_f7}


def order(raw):
    """접수를 a1, a2…로 바꾼 시작·첫 도구·완료 순서. 식별자와 본문은 담지 않는다."""
    names, rows, tools = {}, [], set()  # tools: 이미 적은 (접수, 보안 입력 도구인가)
    for event in raw:
        key = event.get("admission_id")
        if not key or event["type"] not in ("message.start", "tool.start", "message.complete"):
            continue
        name = names.setdefault(key, f"a{len(names) + 1}")
        if event["type"] == "message.start":
            rows.append(f"{name}:start({event.get('display_kind') or '-'})")
        elif event["type"] == "message.complete":
            state = event.get("outcome") or event.get("status") or "-"
            rows.append(f"{name}:complete({state}{',빈 글' if event.get('empty', True) else ''})")
        elif (key, bool(event.get("secure"))) not in tools:
            tools.add((key, bool(event.get("secure"))))
            rows.append(f"{name}:tool" + ("(보안 입력)" if event.get("secure") else ""))
    return " ".join(rows) or "(없음)"


# -- 침묵 목록 ------------------------------------------------------------------------------------------------------
def literal_names(path, name):
    """소스의 `이름 = frozenset({...})`(또는 집합·튜플·목록)을 import 없이 읽는다. 없으면 None."""
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"))
    except (OSError, SyntaxError):
        return None
    for node in tree.body:
        targets = node.targets if isinstance(node, ast.Assign) else [node.target] if isinstance(node, ast.AnnAssign) else []
        if not any(isinstance(t, ast.Name) and t.id == name for t in targets):
            continue
        value = node.value
        if isinstance(value, ast.Call) and len(value.args) == 1:
            value = value.args[0]
        try:
            return frozenset(ast.literal_eval(value))
        except (ValueError, TypeError):
            return None
    return None


def compare_silence(hermes, hejo):
    if not hermes:
        return False, "후보 Hermes에서 목록을 읽지 못함"
    if not hejo:
        return False, "HEJO에 침묵 목록이 없음"
    if hermes != hejo:
        return False, f"목록이 다름(Hermes에만 {len(hermes - hejo)}개, HEJO에만 {len(hejo - hermes)}개)"
    return True, ""


# -- 관측 ----------------------------------------------------------------------------------------------------------
def trim(params, at):
    """원본 이벤트에서 판정에 쓰는 값만 남긴다. 글은 고정 표식과 빈 글 여부만 본다."""
    payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
    text = payload.get("text")
    event = {"at": at, "type": str(params.get("type")), "seq": params.get("seq"), "epoch": params.get("replay_epoch"),
             "admission_id": params.get("admission_id") or payload.get("admission_id"), "outcome": payload.get("outcome"),
             "status": payload.get("status"), "display_kind": payload.get("display_kind"),
             "empty": not (isinstance(text, str) and text.strip()), "marks": marks(text)}
    if event["type"] == "tool.start":
        event["secure"] = payload.get("name") == SECURE_TOOL
    if isinstance(payload.get("pending"), list):
        event["queued"] = [bool(row.get("automation")) for row in payload["pending"]
                           if isinstance(row, dict) and row.get("status") == "queued"]
    return event


def in_order(events):
    """발생 순서(`seq`). 재생분은 실시간분보다 늦게 받을 수 있다. 순번이 새로 시작한 구간(epoch)은 처음 받은 순서로 잇는다."""
    epochs = {}
    for event in events:
        epochs.setdefault(event["epoch"], len(epochs))
    return sorted(events, key=lambda e: (epochs[e["epoch"]], e["seq"] or 0))


class Observer:
    """HEJO와 별도로 붙는 두 번째 뷰어. 자기 스레드에서 받은 시각을 적는다."""

    def __init__(self, home):
        from hermes_cli.chat_launch import hermes_command
        from websockets.sync.client import connect

        attach = subprocess.run(hermes_command(["gateway", "attach", "--json"]), env=dict(os.environ, HERMES_HOME=str(home)),
                                capture_output=True, text=True, timeout=60)
        if attach.returncode:
            raise ProbeFailure("관측 연결 실패")
        info = json.loads(attach.stdout.strip().splitlines()[-1])
        self.ws = connect(info["url"], subprotocols=info["protocols"], open_timeout=20, max_size=None)
        self.lock, self.changed = threading.Lock(), threading.Condition()
        self.replies, self.events, self.seen, self.rid = {}, {}, set(), 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        try:
            for frame in self.ws:
                at, data = time.monotonic(), json.loads(frame)
                if data.get("method") == "event":
                    self._keep(data.get("params") or {}, at)
                elif "id" in data and "method" not in data:
                    with self.changed:
                        self.replies[data["id"]] = data
                        self.changed.notify_all()
        except Exception:  # noqa: BLE001 - 끊기면 조건 미발생으로 드러난다
            pass

    def _keep(self, params, at):
        session = params.get("session_id")
        key = (session, params.get("replay_epoch"), params.get("seq"))
        with self.changed:
            if not session or key in self.seen:
                return
            self.seen.add(key)
            self.events.setdefault(session, []).append(trim(params, at))

    def call(self, method, **params):
        with self.lock:
            self.rid += 1
            rid = self.rid
            self.ws.send(json.dumps(dict(jsonrpc="2.0", id=rid, method=method, params=params)))
        with self.changed:
            if not self.changed.wait_for(lambda: rid in self.replies, 30):
                raise ProbeFailure("관측 응답 없음")
            reply = self.replies.pop(rid)
        if "error" in reply:
            raise ProbeFailure("관측 요청 거절 " + method)
        return reply.get("result") or {}

    def watch(self, stored):
        """구독한 뒤 처음부터 재생해, 구독 전에 지나간 이벤트도 채운다. 이벤트에 쓰이는 세션 id를 돌려준다."""
        at = time.monotonic()  # 재생분은 구독보다 앞선 일이다
        snapshot = self.call("session.resume", session_id=stored, omit_messages=True)
        session = snapshot.get("session_id") or stored
        since = self.call("session.events.since", session_id=session, last_sequence=0, replay_epoch=snapshot.get("replay_epoch"))
        for params in since.get("events") or []:
            self._keep(params, at)
        return session

    def raw(self, session):
        with self.changed:
            return in_order(self.events.get(session, []))


class Ledger:
    """HEJO DB의 전달 행을 읽기 전용으로 훑어 처음 본 시각과 닫힌 시각을 적는다."""

    def __init__(self, path):
        self.path, self.rows, self.lock, self.stop = path, {}, threading.Lock(), threading.Event()
        threading.Thread(target=self._poll, daemon=True).start()

    def _open(self):
        db = sqlite3.connect(self.path.resolve().as_uri() + "?mode=ro", uri=True, timeout=1)
        db.row_factory = sqlite3.Row
        return db

    def _poll(self):
        db = None
        while not self.stop.wait(0.005):
            try:
                db = db or self._open()
                found, at = db.execute("SELECT * FROM deliveries").fetchall(), time.monotonic()
            except (sqlite3.Error, OSError):
                db = None
                continue
            with self.lock:
                for row in found:
                    have = self.rows.setdefault(row["id"], {"seen": at, "closed": None})
                    # 옛 플러그인에는 follow_up_of 열이 없다
                    have.update(topic=row["topic_id"], state=row["state"], error=row["error_code"], gone=False,
                                follow_up_of=row["follow_up_of"] if "follow_up_of" in row.keys() else None)
                    if have["closed"] is None and row["state"] in ("done", "failed"):
                        have["closed"] = at
                for key in self.rows.keys() - {row["id"] for row in found}:
                    self.rows[key]["gone"] = True

    def topic(self, topic, *, gone=False):
        with self.lock:
            return {key: dict(row) for key, row in self.rows.items() if row["topic"] == topic and row["gone"] == gone}

    def session(self, topic):
        try:
            db = self._open()
            try:
                row = db.execute("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (topic,)).fetchone()
            finally:
                db.close()
        except (sqlite3.Error, OSError):
            return None
        return row[0] if row else None


class Hejo:
    """복사한 플러그인의 API를 띄운 웹 서버와 SSE를 듣는 화면. `restart()`는 HEJO 실행 환경만 닫고 다시 만든다."""

    def __init__(self):
        self.api = Api("http://127.0.0.1:0", "")
        self.events, self.lock, self.last, self.closing = [], threading.Lock(), None, False
        self._start()
        threading.Thread(target=self._listen, daemon=True).start()

    def _start(self):
        import uvicorn
        from fastapi import FastAPI
        from hejo_app.api import router

        app = FastAPI()
        app.include_router(router, prefix=PLUGIN_PREFIX)
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        while sock.getsockname()[1] == 9119:
            sock = socket.socket()
            sock.bind(("127.0.0.1", 0))
        self.server = uvicorn.Server(uvicorn.Config(app, log_level="critical", lifespan="off", timeout_graceful_shutdown=2))

        async def serve():
            self.loop = asyncio.get_running_loop()
            await self.server.serve(sockets=[sock])

        self.thread = threading.Thread(target=lambda: asyncio.run(serve()), daemon=True)
        self.thread.start()
        self.api.base = f"http://127.0.0.1:{sock.getsockname()[1]}"
        if not wait_until(lambda: self.api.call("GET", "/health")[0] == 200, 60):
            raise ProbeFailure("HEJO 웹 서버 준비 실패")

    def stop(self):
        from hejo_app import runtime

        current = runtime.get_runtime()
        asyncio.run_coroutine_threadsafe(current.shutdown(), self.loop).result(60)
        current.runner.pool.close()
        runtime.reset()
        self.server.should_exit = True
        self.thread.join(20)
        if self.thread.is_alive():
            raise ProbeFailure("HEJO 웹 서버 종료 실패")

    def restart(self):
        self.stop()
        self._start()

    def subscribed(self, session):
        """다시 만든 HEJO가 그 세션을 듣기 시작했는가(신호를 놓는 시점을 정하는 데만 쓰고 판정에는 쓰지 않는다)."""
        from hejo_app import runtime

        conns = list(getattr(runtime.get_runtime().runner.pool, "_conns", {}).values())
        return any(getattr(conn.sessions.get(session), "subscribed", False) for conn in conns)

    def _listen(self):
        while not self.closing:
            url = self.api.base + PLUGIN_PREFIX + "/events" + (f"?since={self.last}" if self.last else "")
            try:
                with urllib.request.urlopen(url, timeout=60) as stream:
                    self._events(stream)
            except (OSError, ValueError):
                pass
            time.sleep(0.1)

    def _events(self, stream):
        event = {}
        for line in stream:
            key, _, value = line.decode("utf-8").rstrip("\n").partition(": ")
            if key in ("id", "event", "data"):
                event[key] = value
            elif not key and event:
                data = json.loads(event.get("data") or "{}")
                self.last = event.get("id") or self.last
                message = data.get("message") or {}
                with self.lock:
                    self.events.append({"type": event.get("event"), "topic": data.get("topic_id"),
                                        "message": message.get("id") or data.get("message_id")})
                event = {}

    def sse(self, topic):
        with self.lock:
            return [e for e in self.events if e["topic"] == topic]


# -- 장면 ----------------------------------------------------------------------------------------------------------
class Probe:
    def __init__(self, args):
        self.args = args
        self.hejo = Hejo()
        self.ledger = Ledger(args.home / "hejo_app/hejo.db")
        self.post("/hire", {"template": "developer", "name": EMPLOYEE, "display_name": "시험 직원"})
        work = args.work / "follow-up"
        work.mkdir(parents=True, exist_ok=True)
        self.project = self.post("/projects", {"name": "후속 답 검사", "members": [EMPLOYEE], "lead": EMPLOYEE,
                                               "workspace_path": str(work)})["id"]
        self.observer = Observer(args.home / "profiles" / EMPLOYEE)

    def post(self, path, body):
        status, data = self.hejo.api.call("POST", path, body)
        if status != 201:
            raise ProbeFailure(f"HEJO 요청 실패(HTTP {status})")
        return data

    def go(self, name):
        (self.args.signals / f"{name}.go").touch()

    def held(self, name):
        return wait_until(lambda: (self.args.signals / f"{name}.held").exists(), TURN_SECONDS, 0.05)

    def begin(self, name, employee=EMPLOYEE, project=None, observer=None):
        """새 주제에서 질문을 보내고 그 세션의 원본 이벤트를 듣는다."""
        observer = observer or self.observer
        started = self.post(f"/projects/{project or self.project}/topics/start", {"text": f"시험 질문 [[follow:{name}]]", "to": [employee]})
        topic = started["topic"]["id"]
        stored = wait_until(lambda: self.ledger.session(topic), 60, 0.05)
        if not stored:
            raise ProbeFailure("세션 생성 미확인")
        return {"topic": topic, "stored": stored, "session": observer.watch(stored), "employee": employee, "observer": observer,
                "sent": [started["deliveries"][0]["id"]], "times": {}}

    def ask(self, rec, name):
        sent = self.post(f"/topics/{rec['topic']}/messages", {"text": f"시험 질문 [[follow:{name}]]", "to": [rec["employee"]]})
        rec["sent"].append(sent["deliveries"][0]["id"])
        return time.monotonic()

    def raw(self, rec, check, seconds, interval=0.05):
        return wait_until(lambda: check(rec["observer"].raw(rec["session"])), seconds, interval)

    def closed(self, rec, delivery, seconds=TURN_SECONDS):
        return wait_until(lambda: (self.ledger.topic(rec["topic"]).get(delivery) or {}).get("closed"), seconds, 0.05)

    def first_answer(self, rec, mark):
        """첫 답이 원본과 HEJO 양쪽에서 끝날 때까지 기다린다."""
        self.raw(rec, lambda raw: _own({"raw": raw}, mark), TURN_SECONDS)
        self.closed(rec, rec["sent"][0], SHOW_SECONDS)

    def auto_done(self, rec, mark=None):
        return self.raw(rec, lambda raw: _auto({"raw": raw}, mark), NOTICE_SECONDS)

    def read(self, rec):
        status, page = self.hejo.api.call("GET", f"/topics/{rec['topic']}/messages", query={"limit": "50"})
        if status != 200:
            raise ProbeFailure(f"메시지 조회 실패(HTTP {status})")
        rec["messages"] = [{"id": m["id"], "author": m["author_kind"], "delivery": m["delivery_id"], "state": m["state"],
                            "marks": marks(m["text"])} for m in page["items"]]
        rec["deliveries"], rec["gone"] = self.ledger.topic(rec["topic"]), len(self.ledger.topic(rec["topic"], gone=True))
        rec["sse"], rec["raw"] = self.hejo.sse(rec["topic"]), rec["observer"].raw(rec["session"])
        rec["silent_served"] = " scenario=follow_f4_auto " in self.args.model_log.read_text(encoding="utf-8")
        return rec

    def settle(self, scene, rec):
        """화면이 통과 모양이 되거나 상한이 지난 뒤, 늦은 중복까지 조금 더 보고 마지막 기록을 돌려준다."""
        wait_until(lambda: JUDGES[scene](self.read(rec))[0], SHOW_SECONDS, 0.2)
        time.sleep(SETTLE_SECONDS)
        return self.read(rec)

    def f1(self):
        rec = self.begin("f1")
        self.first_answer(rec, "HEJO_F1_FIRST")
        self.go("f1")
        self.auto_done(rec, "HEJO_FOLLOW_RESULT")
        return rec

    def f2(self):
        rec = self.begin("f2")
        self.first_answer(rec, "HEJO_F2_FIRST")
        self.go("f2")
        if self.held("f2-auto"):  # 자동 차례가 도구를 부른 뒤 두 번째 모델 응답에서 멈춰 있다
            before = time.monotonic()
            rec["times"]["sent2"] = self.ask(rec, "f2b")
            rec["times"]["sent3"] = self.ask(rec, "f2c")
            # 자동 차례가 먼저 시작했으면 HEJO가 질문을 자기 대기열에 둔다. 관측만 한다(Hermes 대기열의 겹침은 F7이 맡는다).
            queued = self.raw(rec, lambda raw: waiting(raw, False, before), 3)
            rec["note"] = "질문 2가 자동 차례 뒤 Hermes 대기열에 " + ("있었음" if queued else "없었음(HEJO가 붙잡음)")
        self.go("f2-auto")
        self.auto_done(rec, "HEJO_F2_AUTO")
        for delivery in rec["sent"][1:]:
            self.closed(rec, delivery)
        return rec

    def f3(self):
        rec = self.begin("f3")
        if self.held("f3-turn"):  # 내 차례가 명령 둘을 띄우고 마지막 모델 응답에서 멈춰 있다
            self.go("f3a")
            self.raw(rec, lambda raw: any(True in e.get("queued", ()) for e in raw), NOTICE_SECONDS)
            self.go("f3b")
            if self.raw(rec, lambda raw: any(e["outcome"] == "cancelled" for e in raw), NOTICE_SECONDS):
                self.closed(rec, rec["sent"][0], 3)  # 빈 완료로 일찍 닫히는 결함이면 여기서 닫힌다
        rec["times"]["released"] = time.monotonic()
        self.go("f3-turn")
        self.auto_done(rec, "HEJO_F3_RESULT")
        self.closed(rec, rec["sent"][0], SHOW_SECONDS)
        return rec

    def f4(self):
        rec = self.begin("f4")
        self.first_answer(rec, "HEJO_F4_FIRST")
        self.go("f4")
        self.auto_done(rec)
        return rec

    def f5(self):
        rec = self.begin("f5")
        self.first_answer(rec, "HEJO_F5_FIRST")
        self.hejo.restart()
        rec["times"]["rebuilt"] = time.monotonic()
        heard = wait_until(lambda: self.hejo.subscribed(rec["stored"]), SHOW_SECONDS, 0.1)
        rec["note"] = "다시 만든 HEJO가 질문 없이 세션을 " + ("들음" if heard else "듣지 않음")
        self.go("f5")
        self.auto_done(rec, "HEJO_F5_RESULT")
        return rec

    def secure_toolset(self):
        """보안 입력 툴셋이 그 직원에게 켜져 있는가(관측만 한다)."""
        status, agent = self.hejo.api.call("GET", f"/agents/{SECURE_EMPLOYEE}")
        found = [t["enabled"] for t in (agent or {}).get("toolsets") or [] if t["name"] == SECURE_TOOL] if status == 200 else []
        return "목록에 없음" if not found else "켜짐" if found[0] else "꺼짐"

    def f7(self):
        from hejo_app import runtime

        toolset = self.secure_toolset()
        work = self.args.work / "follow-up-secure"
        work.mkdir(exist_ok=True)
        project = self.post("/projects", {"name": "보안 입력 검사", "members": [SECURE_EMPLOYEE], "lead": SECURE_EMPLOYEE,
                                          "workspace_path": str(work)})["id"]
        # F5가 실행 환경을 다시 만들므로 지금의 러너를 감싼다. 러너는 턴을 시작할 때 연결 함수를 읽는다.
        runner, calls = runtime.get_runtime().runner, []
        original = runner.secure_input_listener
        if original is None:
            raise ProbeFailure("HEJO에 보안 입력 연결 함수가 없음")

        def recorder(_profile, _session, delivery, _args, _binding, live):
            calls.append({"delivery": delivery, "live": live()})  # None을 돌려 실제 연결과 입력 화면을 만들지 않는다

        rec = self.begin("f7", SECURE_EMPLOYEE, project, Observer(self.args.home))
        rec["calls"] = calls
        runner.secure_input_listener = recorder
        try:
            # 자동 차례가 먼저 시작하면 후속 전달이 세션 잠금을 잡아 질문 2가 HEJO에서 기다린다. 그래서 질문 1이 도는 동안
            # 알림을 Hermes에, 질문 2를 HEJO 잠금에 줄 세운다. 질문 1을 놓으면 질문 2가 자동 차례 뒤의 Hermes 대기열로 간다.
            if self.held("f7-turn"):
                self.go("f7")
                if self.raw(rec, lambda raw: waiting(raw, True, 0), NOTICE_SECONDS):
                    self.ask(rec, "f7b")
            released = time.monotonic()
            self.go("f7-turn")
            if len(rec["sent"]) == 2 and self.held("f7-auto"):
                self.raw(rec, lambda raw: waiting(raw, False, released), SHOW_SECONDS)
            self.go("f7-auto")
            self.auto_done(rec, "HEJO_F7_AUTO")
            for delivery in rec["sent"][1:]:
                self.closed(rec, delivery)
        finally:
            runner.secure_input_listener = original
        ways = set(re.findall(r" scenario=follow_f7b_(direct|bridged|hidden) ", self.args.model_log.read_text(encoding="utf-8")))
        shown = {"direct": "직접 보임", "bridged": "tool_call 대행", "hidden": "보이지 않음"}
        rec["note"] = f"보안 입력 툴셋 {toolset}, 부른 방식 " + (",".join(shown[way] for way in sorted(ways)) or "부르지 않음")
        return rec

    def watch_kind(self):
        """출력 무늬 알림(watch_patterns)의 display_kind. 관측만 하고 판정하지 않는다."""
        rec = self.begin("f6")
        self.first_answer(rec, "HEJO_F6_FIRST")
        self.go("f6")
        found = self.raw(rec, lambda raw: next((t for t in turns(raw) if t["start"] and "HEJO_F6_WATCH" in t["marks"]), None),
                         NOTICE_SECONDS)
        return "미관측" if not found else str(found["kind"] or "없음(값 없이 시작)")


def failure(exc):
    """예외를 고정 사유와 이 파일의 줄 번호로만 옮긴다."""
    lines = [str(f.lineno) for f in traceback.extract_tb(exc.__traceback__) if Path(f.filename) == Path(__file__)]
    return (str(exc) if isinstance(exc, ProbeFailure) else type(exc).__name__) + " 위치 " + "/".join(lines)


def say(line):
    print("OBSERVED follow-up " + line, flush=True)


def report(name, ok, reason=""):
    print(f"{'PASS' if ok else 'FAIL'} follow-up {name}" + (f": {reason}" if not ok else ""), flush=True)
    return ok


def observe(scene, rec):
    say(f"{scene} order {order(rec['raw'])}")
    if rec.get("note"):
        say(f"{scene} {rec['note']}")
    if "calls" in rec:
        say(f"{scene} 연결 함수 {len(rec['calls'])}회 질문 2의 전달={sum(c['delivery'] in rec['sent'][1:] for c in rec['calls'])}"
            f" 권한 살아 있음={sum(c['live'] is True for c in rec['calls'])}")
    rows = sorted(rec["deliveries"].values(), key=lambda row: row["seen"])
    say(f"{scene} hejo deliveries=" + ",".join(row["state"] + ("(후속)" if row["follow_up_of"] else "") for row in rows)
        + f" 지워진 행={rec['gone']}"
        + " replies=" + (",".join("+".join(m["marks"]) or "빈 답" for m in _agent(rec)) or "없음"))
    auto = _auto(rec)
    follow = [row["seen"] for row in rows if row["follow_up_of"]]
    if auto and auto["tool"] and follow:
        say(f"{scene} 후속 행 생성 → 첫 tool.start {round((auto['tool'] - min(follow)) * 1000)}ms")


def run(args):
    plugin = args.home / "plugins/hejo_app"
    ok = report("침묵 목록", *compare_silence(
        literal_names(args.src / "gateway/response_filters.py", "LIVE_GATEWAY_SILENT_MARKERS"),
        literal_names(plugin / "hejo_app/follow_up.py", "SILENCE_MARKERS")))
    sys.path.insert(0, str(plugin))
    try:
        probe = Probe(args)
    except Exception as exc:  # noqa: BLE001 - 준비 실패는 모든 장면의 실패다
        return report("준비", False, failure(exc))
    kinds = {}
    for scene, title in SCENES.items():
        try:
            rec = probe.settle(scene, getattr(probe, scene.lower())())
            kinds[scene] = sorted({str(t["kind"]) for t in turns(rec["raw"]) if t["kind"]})
            observe(scene, rec)
            ok = report(f"{scene} {title}", *JUDGES[scene](rec)) and ok
        except Exception as exc:  # noqa: BLE001 - 한 장면의 중단이 다음 장면을 막지 않는다
            ok = report(f"{scene} {title}", False, "검사 중단 " + failure(exc))
    try:
        kinds["watch_patterns"] = [probe.watch_kind()]
    except Exception:  # noqa: BLE001 - 관측 전용
        kinds["watch_patterns"] = ["미관측"]
    say("display_kind " + " ".join(f"{name}={','.join(found) or '없음'}" for name, found in kinds.items()))
    probe.hejo.closing = True
    try:
        probe.hejo.stop()
    except Exception as exc:  # noqa: BLE001
        ok = report("정리", False, failure(exc))
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    for name in ("--src", "--home", "--work", "--signals", "--model-log"):
        parser.add_argument(name, required=True, type=Path)
    args = parser.parse_args()
    if (args.home.resolve() != Path(os.environ["HERMES_HOME"]).resolve() or args.src.name != "hermes"
            or not re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", args.src.resolve().parent.name)):
        report("준비", False, "격리 경로가 아님")
        return 1
    return 0 if run(args) else 1


if __name__ == "__main__":
    code = main()
    sys.stdout.flush()
    os._exit(code)  # 남은 관측 스레드를 기다리지 않는다
