"""F3: `mode: steer`(⌥↩)가 실제로 어떻게 처리되는지 실측한다. measure-steer.sh 가 부른다(직접 부르지 않는다).

  measure_steer.py --base URL --real

대상 프로필은 상수 TARGET(`hejo-test-1`) 하나, 모델 호출은 메시지 2개(A는 queue, B는 steer)뿐이다. `display.busy_input_mode`는 읽기만 한다.
프로젝트는 만들지 않는다: `hejo-test-1`이 멤버인 기존 프로젝트가 없으면 사유를 출력하고 멈춘다(종료 코드 4).
출력(세 줄): `busy_input_mode: <값 하나>`, `결과: .steers|.interrupts|.unknown`, `근거: <한 줄>`. 메시지 본문·직원 답·토큰·경로는 출력하지 않는다.
종료 코드: 0 분류 완료(결과가 .unknown 이어도 0), 2 사용법, 4 가드 실패(모델 호출 전), 1 실행 중 오류.
"""
import argparse
import json
import os
import secrets
import signal
import sys
import threading
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hejo_rest import PLUGIN_PREFIX, Api, error_code, loopback_only, main_guard, say  # noqa: E402

TARGET = "hejo-test-1"
MAX_TURNS = 2
POLL_SECONDS = 1.0
GRACE_SECONDS = float(os.environ.get("HEJO_STEER_GRACE_SECONDS", "8"))
SETTLE_TIMEOUT = float(os.environ.get("HEJO_STEER_SETTLE_TIMEOUT", "180"))
LIVE_TIMEOUT = float(os.environ.get("HEJO_STEER_LIVE_TIMEOUT", "60"))
MIN_LIVE_SECONDS = float(os.environ.get("HEJO_STEER_MIN_LIVE_SECONDS", "1.5"))

TEXT_A = "1부터 12까지 숫자를 한 줄에 하나씩 천천히 세어 줘."


def text_b(marker):
    return "추가 부탁: 답의 마지막 줄에 %s 라고만 적어 줘." % marker


class Stop(Exception):
    """측정을 계속할 수 없다(가드·중단). 사유는 한 줄. code 4 = 모델 호출 전 가드 실패, 1 = 실행 중 오류."""

    def __init__(self, msg, code=4):
        super().__init__(msg)
        self.code = code


# ---- 분류(순수 함수) ----------------------------------------------------------------------------------------------------
def classify(facts):
    """facts → (결과, 근거 한 줄). 결과는 .steers / .interrupts / .unknown.

    facts: a_done_before_b(bool), a_state(str|None), b_merged(bool), b_state_at_send(str|None), a_has_marker(bool),
           replies(list of {id, state, has_marker}), a_reply_id(str|None), busy_input_mode(str)
    """
    mode = facts.get("busy_input_mode") or "unknown"
    suffix = " (busy_input_mode=%s)" % mode
    a_state = facts.get("a_state")
    others = [r for r in facts.get("replies", []) if r["id"] != facts.get("a_reply_id")]
    if facts.get("a_done_before_b"):
        return ".unknown", "A 답이 B 전송 전에 끝나 끼워 넣기가 일어나지 않았다(측정 무효, 모델 호출 한도라 재시도하지 않음)" + suffix
    if a_state == "cancelled":
        more = ", 이어서 새 답 %d개" % len(others) if others else ""
        return ".interrupts", "A 답이 cancelled(interrupted)로 끊김%s" % more + suffix
    if a_state == "completed":
        if others:
            return ".unknown", "따로 이어짐(queued): A 답은 정상 완료되고 B는 별도 답 %d개로 처리됨, 끼워 넣기 보장 아님" % len(others) + suffix
        if facts.get("b_merged") and facts.get("a_has_marker"):
            note = ""
            if mode == "interrupt":
                note = ", busy_input_mode=interrupt 이므로 제자리 redirect일 수 있음(구현 담당 판단)"
            return ".steers", "하나의 답에 합쳐짐(steered): B 전달이 진행 중인 A 답에 붙고 A 답 하나가 B 요청을 반영해 완료됨" + note + suffix
        if facts.get("b_merged"):
            return ".unknown", "B 전달은 A 답에 붙었지만 A 답이 B 요청을 반영하지 않고 끝남(Hermes 내부에서 queued 되었거나 무시되었을 수 있음)" + suffix
        return ".unknown", "B 전달이 진행 중인 A 답에 붙지 않았다(B 전달 상태=%s)" % (facts.get("b_state_at_send") or "?") + suffix
    return ".unknown", "관찰이 불충분하다(A 답 상태=%s)" % (a_state or "없음") + suffix


# ---- SSE ----------------------------------------------------------------------------------------------------------------
class EventTap(threading.Thread):
    """`GET /events` 를 읽어 (이벤트 이름, 주제 id, 단순화한 필드)만 모은다. 본문 텍스트는 모으지 않는다."""

    def __init__(self, base, token):
        super().__init__(daemon=True)
        self.url = base.rstrip("/") + PLUGIN_PREFIX + "/events"
        self.token = token
        self.events = []
        self.stop_flag = threading.Event()
        self.connected = threading.Event()
        self.lock = threading.Lock()

    def run(self):
        req = urllib.request.Request(self.url, headers={"Accept": "text/event-stream", "X-Hermes-Session-Token": self.token})
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                self.connected.set()
                name, data = None, []
                while not self.stop_flag.is_set():
                    try:
                        line = resp.readline()
                    except (TimeoutError, OSError):
                        continue
                    if not line:
                        break
                    line = line.decode("utf-8", "replace").rstrip("\r\n")
                    if line == "":
                        if name and data:
                            self._push(name, "\n".join(data))
                        name, data = None, []
                    elif line.startswith("event:"):
                        name = line[6:].strip()
                    elif line.startswith("data:"):
                        data.append(line[5:].lstrip())
        except (urllib.error.URLError, OSError):
            pass
        finally:
            self.connected.set()

    def _push(self, name, raw):
        try:
            d = json.loads(raw)
        except ValueError:
            return
        item = {"event": name, "t": time.time(), "topic_id": d.get("topic_id")}
        if name in ("message.created", "message.completed"):
            m = d.get("message") or {}
            item.update(message_id=m.get("id"), author_kind=m.get("author_kind"), state=m.get("state"), delivery_id=m.get("delivery_id"))
        elif name in ("message.delta", "message.activity"):
            item.update(message_id=d.get("message_id"), delivery_id=d.get("delivery_id"))
        with self.lock:
            self.events.append(item)

    def snapshot(self, topic_id):
        with self.lock:
            return [e for e in self.events if e.get("topic_id") == topic_id]

    def stop(self):
        self.stop_flag.set()


# ---- 보조 ---------------------------------------------------------------------------------------------------------------
def read_busy_mode(api):
    """`display.busy_input_mode`(읽기만). Hermes(`_load_busy_input_mode`)처럼 queue·steer·interrupt 가 아니거나 비어 있으면 실효 값은
    interrupt 다. 읽지 못하면 unknown."""
    status, cfg = api.call("GET", "/api/config", query={"profile": TARGET})
    if status != 200 or not isinstance(cfg, dict):
        return "unknown"
    display = cfg.get("display")
    value = display.get("busy_input_mode") if isinstance(display, dict) else None
    value = value.strip().lower() if isinstance(value, str) else ""
    return value if value in ("queue", "steer", "interrupt") else "interrupt"


def find_project(api):
    after = None
    for _ in range(50):
        status, page = api.plugin("GET", "/projects", query={"limit": 100, **({"after": after} if after else {})})
        if status != 200 or not isinstance(page, dict):
            raise Stop("프로젝트 목록을 읽지 못했다(HTTP %s)" % status)
        for p in page.get("items", []):
            if any(isinstance(m, dict) and m.get("profile") == TARGET for m in p.get("members", [])):
                return p["id"]
        after = (page.get("page") or {}).get("after")
        if not after:
            return None
    return None


def fetch_replies(api, topic_id, marker):
    """주제의 직원 답 목록: [{id, state, has_marker, delivery_id}]. 본문은 마커 포함 여부만 계산하고 버린다."""
    status, page = api.plugin("GET", "/topics/%s/messages" % topic_id, query={"limit": 50})
    if status != 200 or not isinstance(page, dict):
        return None
    out = []
    for m in page.get("items", []):
        if m.get("author_kind") == "agent":
            out.append({"id": m.get("id"), "state": m.get("state"), "delivery_id": m.get("delivery_id"),
                        "has_marker": marker in (m.get("text") or ""), "seq": m.get("seq", 0)})
    out.sort(key=lambda r: r["seq"])
    return out


def archive_topic(api, topic_id):
    for attempt in range(4):
        status, _ = api.plugin("POST", "/topics/%s/archive" % topic_id, {})
        if status == 200:
            return True
        if status == 409:  # 진행 중: 중단하고 다시 시도(이 주제는 시험 전용)
            api.plugin("POST", "/topics/%s/interrupt" % topic_id, {"profiles": [TARGET]})
        time.sleep(2)
    return False


# ---- 본 측정 ------------------------------------------------------------------------------------------------------------
def measure(api, base, token):
    sent = 0
    status, st = api.call("GET", "/api/status")
    if status != 200 or not isinstance(st, dict):
        raise Stop("웹앱이 응답하지 않는다(/api/status HTTP %s)" % status)
    if st.get("auth_required"):
        raise Stop("게이트 모드(auth_required: true) 웹앱이다. 루프백 모드에서만 돈다")
    status, _ = api.plugin("GET", "/health")
    if status != 200:
        raise Stop("플러그인 /health 가 200 이 아니다(HTTP %s)" % status)
    status, agents = api.plugin("GET", "/agents")
    names = [a.get("profile") for a in (agents or {}).get("items", []) if isinstance(a, dict)] if status == 200 else []
    if TARGET not in names:
        raise Stop("%s 프로필이 없다" % TARGET)
    mode = read_busy_mode(api)
    say("busy_input_mode: %s" % mode)
    project_id = find_project(api)
    if project_id is None:
        raise Stop("%s 가 멤버인 기존 프로젝트가 없다. 프로젝트는 만들지 않는다: 구현 담당이 사전 준비(그 프로젝트에 %s 배치) 뒤 다시 실행" % (TARGET, TARGET))
    say("가드 통과: 대상 %s, 기존 프로젝트 1개 사용(새 프로젝트 없음), 모델 호출은 메시지 %d개까지" % (TARGET, MAX_TURNS))

    marker = "HJ" + secrets.token_hex(2).upper()
    tap = EventTap(base, token)
    tap.start()
    tap.connected.wait(10)
    topic_id = None
    result = None
    try:
        status, topic = api.plugin("POST", "/projects/%s/topics" % project_id, {"title": "HEJO steer 실측 " + secrets.token_hex(3)})
        if status != 201 or not isinstance(topic, dict):
            raise Stop("시험 주제를 만들지 못했다(HTTP %s)" % status, 1)
        topic_id = topic["id"]
        say("시험 주제 만듦(시험 전용 제목)")

        def send(text, mode_, label):
            nonlocal sent
            if sent >= MAX_TURNS:
                raise Stop("모델 호출 한도(%d)에 도달" % MAX_TURNS)
            sent += 1
            st, resp = api.plugin("POST", "/topics/%s/messages" % topic_id,
                                  {"text": text, "to": [TARGET], "mode": mode_, "client_message_id": "steer-%s-%s" % (label, secrets.token_hex(3))})
            if st != 201 or not isinstance(resp, dict) or not resp.get("deliveries"):
                raise Stop("메시지 %s 전송 실패(HTTP %s, 오류 코드 %s)" % (label, st, error_code(resp)), 1)
            return resp["deliveries"][0]

        a = send(TEXT_A, "queue", "A")
        say("메시지 A 전송(mode=queue)")
        # A 가 진행 중(답 메시지가 만들어지고 조각·활동이 오거나 MIN_LIVE_SECONDS 가 지남)일 때까지 기다린다. 먼저 끝나면 무효.
        a_reply_id = None
        a_done_before_b = False
        t0 = time.time()
        live_since = None
        while time.time() - t0 < LIVE_TIMEOUT:
            evs = [e for e in tap.snapshot(topic_id) if e.get("delivery_id") == a["id"] or (a_reply_id is not None and e.get("message_id") == a_reply_id)]
            for e in evs:
                if e["event"] == "message.created" and e.get("author_kind") == "agent":
                    a_reply_id = e["message_id"]
                    live_since = live_since or e["t"]
            if a_reply_id is not None and any(e["event"] == "message.completed" and e.get("message_id") == a_reply_id for e in tap.snapshot(topic_id)):
                a_done_before_b = True
                break
            progressed = any(e["event"] in ("message.delta", "message.activity") for e in evs)
            if live_since and (progressed or time.time() - live_since >= MIN_LIVE_SECONDS):
                break
            time.sleep(0.2)
        else:
            raise Stop("A 답이 %d초 안에 시작되지 않았다" % LIVE_TIMEOUT, 1)

        if a_done_before_b:  # B 를 보내도 끼워 넣기가 일어나지 않으므로 두 번째 모델 호출을 아낀다
            say("A 답이 B 전송 전에 끝남: B 는 보내지 않는다")
            return (classify({"a_done_before_b": True, "busy_input_mode": mode}), sent)
        b = send(text_b(marker), "steer", "B")
        say("메시지 B 전송(mode=steer)")
        b_merged = b.get("state") == "running" and a_reply_id is not None and b.get("reply_message_id") == a_reply_id

        # 끝날 때까지 기다린 뒤 짧은 여유 후 한 번 더 읽는다(뒤늦게 이어지는 답을 잡기 위해).
        replies = None
        t1 = time.time()
        while time.time() - t1 < SETTLE_TIMEOUT:
            replies = fetch_replies(api, topic_id, marker)
            if replies and a_reply_id and all(r["state"] != "streaming" for r in replies) and any(r["id"] == a_reply_id for r in replies):
                break
            time.sleep(POLL_SECONDS)
        else:
            raise Stop("답이 %d초 안에 끝나지 않았다" % SETTLE_TIMEOUT, 1)
        time.sleep(GRACE_SECONDS)
        replies = fetch_replies(api, topic_id, marker) or replies
        a_row = next((r for r in replies if r["id"] == a_reply_id), None)
        facts = {
            "a_done_before_b": a_done_before_b,
            "a_state": a_row["state"] if a_row else None,
            "a_reply_id": a_reply_id,
            "a_has_marker": bool(a_row and a_row["has_marker"]),
            "b_merged": b_merged,
            "b_state_at_send": b.get("state"),
            "replies": [{"id": r["id"], "state": r["state"], "has_marker": r["has_marker"]} for r in replies],
            "busy_input_mode": mode,
        }
        result = classify(facts)
    finally:
        tap.stop()
        if topic_id:
            ok = archive_topic(api, topic_id)
            say("시험 주제 보관: %s" % ("성공" if ok else "실패(수동으로 보관 필요)"))
    return result, sent


def main():
    main_guard()
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--real", action="store_true", required=True)
    args = ap.parse_args()
    loopback_only(args.base)
    token = os.environ["HEJO_E2E_TOKEN"]
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    signal.signal(signal.SIGINT, lambda *_: sys.exit(130))
    api = Api(args.base, token)
    try:
        result, sent = measure(api, args.base, token)
    except Stop as exc:
        say("중단: %s" % exc)
        return exc.code
    verdict, why = result
    say("결과: %s" % verdict)
    say("근거: %s" % why)
    say("모델 호출: 메시지 %d개" % sent)
    return 0


if __name__ == "__main__":
    sys.exit(main())
