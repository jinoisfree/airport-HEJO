"""3단계 실측 도구: 설치된 hejo_app을 실제 Hermes 웹앱(루프백)에 대고 계약을 측정한다. 표준 라이브러리만 쓴다.

  python3 -I scripts/hermes/measure.py basic      상태·인증(U2)·health·템플릿·고용(hejo-test- 프로필 1개)·프로젝트·주제
  python3 -I scripts/hermes/measure.py turn       짧은 턴 1회(U3: 세션 생성·스트림·완료) + 설정 적용·컨텍스트·되돌림(U5)
  python3 -I scripts/hermes/measure.py approval   허락 요청을 일으키는 턴 1회, 응답은 deny(실행되지 않는다)
  python3 -I scripts/hermes/measure.py settings   추론 Low·허용 Bypass를 저장하고 턴 1회로 Hermes에 실제 적용되는지(applied) 확인, 이어서 되돌림
  python3 -I scripts/hermes/measure.py question   직원 질문(clarify, multi_select) 턴 1회, 답은 ', '로 이은 한 문자열(U4)

관측 결과는 `<hejo-logs>/stage3/measure/` 의 `<단계>.jsonl`·`state.json` 에 쓴다. 로그에는 세션 토큰과 홈 경로를 남기지 않는다.
관리자 계정의 기존 프로필·세션은 바꾸지 않고, 만드는 것은 hejo-test- 접두 프로필 1개와 임시 프로젝트·주제뿐이다.
"""

from __future__ import annotations

import http.client
import json
import os
import re
import sys
import threading
import time
import urllib.parse
from pathlib import Path

HOST, PORT = "127.0.0.1", int(os.environ.get("HEJO_PORT", "9119"))
PLUGIN = "/api/plugins/hejo_app"
REPO = Path(__file__).resolve().parents[2]
OUT = Path(os.environ.get("HEJO_STAGE3_DIR", REPO.parent / "hejo-logs" / "stage3")) / "measure"
HOME = str(Path.home())
TEST_PROFILE = "hejo-test-1"
TURN_TIMEOUT = 240

_token = ""
_log_file = None


def redact(text: str) -> str:
    text = text.replace(HOME, "~")
    if _token:
        text = text.replace(_token, "<token>")
    return text


def log(kind: str, **fields) -> None:
    line = redact(json.dumps({"t": time.strftime("%H:%M:%S"), "kind": kind, **fields}, ensure_ascii=False))
    print(line[:600])
    if _log_file:
        _log_file.write(line + "\n")
        _log_file.flush()


def conn() -> http.client.HTTPConnection:
    return http.client.HTTPConnection(HOST, PORT, timeout=30)


def fetch_token() -> str:
    c = conn()
    c.request("GET", "/", headers={"Accept": "text/html"})
    html = c.getresponse().read().decode("utf-8", "replace")
    m = re.search(r'__HERMES_SESSION_TOKEN__="([^"]*)"', html)
    return m.group(1) if m else ""


def request(method: str, path: str, body=None, query: dict | None = None, auth: bool = True):
    if query:
        path += "?" + urllib.parse.urlencode(query)
    headers = {"Accept": "application/json"}
    if auth:
        headers["X-Hermes-Session-Token"] = _token
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    c = conn()
    c.request(method, path, body=data, headers=headers)
    r = c.getresponse()
    raw = r.read().decode("utf-8", "replace")
    try:
        parsed = json.loads(raw) if raw else None
    except ValueError:
        parsed = raw[:200]
    return r.status, parsed


def shape(value, depth=0):
    """값 자체 대신 키·종류만 남긴다(계약 대조용 요약)."""
    if isinstance(value, dict):
        return {k: shape(v, depth + 1) for k, v in value.items()} if depth < 4 else "object"
    if isinstance(value, list):
        return [shape(value[0], depth + 1)] if value else []
    return type(value).__name__


class EventCollector(threading.Thread):
    """`GET /events`를 열어 두고 이벤트를 모은다(SSE 파싱)."""

    def __init__(self, since: str | None = None):
        super().__init__(daemon=True)
        self.events: list[dict] = []
        self.stop = threading.Event()
        self.since = since
        self.error = ""
        self.raw_prefix: list[str] = []

    def run(self):
        try:
            path = PLUGIN + "/events" + (f"?since={self.since}" if self.since else "")
            c = http.client.HTTPConnection(HOST, PORT, timeout=300)
            c.request("GET", path, headers={"Accept": "text/event-stream", "X-Hermes-Session-Token": _token})
            r = c.getresponse()
            if r.status != 200:
                self.error = f"HTTP {r.status}"
                return
            cur: dict = {}
            while not self.stop.is_set():
                line = r.fp.readline()
                if not line:
                    break
                text = line.decode("utf-8", "replace").rstrip("\r\n")
                if len(self.raw_prefix) < 6:
                    self.raw_prefix.append(text[:80])
                if text == "":
                    if "event" in cur:
                        self.events.append(cur)
                    cur = {}
                elif text.startswith(":"):
                    continue
                elif ":" in text:
                    k, v = text.split(":", 1)
                    v = v[1:] if v.startswith(" ") else v
                    if k == "data":
                        cur["data"] = (cur.get("data", "") + "\n" + v) if "data" in cur else v
                    else:
                        cur[k] = v
        except Exception as exc:  # noqa: BLE001 - 측정 도구는 원인을 기록하고 끝낸다
            self.error = f"{type(exc).__name__}: {exc}"

    def names(self) -> list[str]:
        return [e.get("event", "") for e in self.events]

    def find(self, name: str, after: int = 0):
        for e in self.events[after:]:
            if e.get("event") == name:
                return e
        return None


def parse_data(e: dict):
    try:
        return json.loads(e.get("data", "null"))
    except ValueError:
        return None


def load_state() -> dict:
    p = OUT / "state.json"
    return json.loads(p.read_text()) if p.exists() else {}


def save_state(state: dict) -> None:
    (OUT / "state.json").write_text(json.dumps(state, ensure_ascii=False, indent=2))


def wait_for(collector: EventCollector, predicate, timeout: int, after: int = 0):
    end = time.time() + timeout
    while time.time() < end:
        for e in collector.events[after:]:
            if predicate(e):
                return e
        if collector.error:
            return None
        time.sleep(0.5)
    return None


# ----------------------------------------------------------------------------------------------------------
def phase_basic(state: dict) -> None:
    code, body = request("GET", "/api/status", auth=False)
    log("status", http=code, version=(body or {}).get("version"), auth_required=(body or {}).get("auth_required"))
    code, body = request("GET", "/api/auth/me")
    log("U2 auth/me(토큰 포함, 루프백)", http=code, body=shape(body))
    code, body = request("GET", "/api/profiles")
    names = [p.get("name") for p in (body or {}).get("profiles", [])] if isinstance(body, dict) else []
    log("profiles", http=code, count=len(names), has_test_profile=TEST_PROFILE in names)
    code, body = request("GET", PLUGIN + "/health")
    log("health", http=code, body=body)
    code, body = request("GET", PLUGIN + "/hire/templates")
    log("hire/templates", http=code, shape=shape(body),
        toolsets={t["id"]: [(x["name"], x["configured"]) for x in t["toolsets"]] for t in (body or {}).get("templates", [])})

    if TEST_PROFILE not in names:
        code, body = request("POST", PLUGIN + "/hire", {"template": "assistant", "name": TEST_PROFILE, "display_name": "Hejo Test 1"})
        log("hire", http=code, body=body)
        if code != 201:
            return
    state["profile"] = TEST_PROFILE
    code, body = request("POST", PLUGIN + "/projects", {"name": "hejo-measure", "members": [TEST_PROFILE], "lead": TEST_PROFILE})
    log("projects.create", http=code, shape=shape(body))
    if code != 201:
        return
    state["project_id"] = body["id"]
    code, body = request("POST", PLUGIN + f"/projects/{state['project_id']}/topics", {"title": "측정"})
    log("topics.create", http=code, flight_code=(body or {}).get("flight_code"), status=(body or {}).get("status"))
    if code == 201:
        state["topic_id"] = body["id"]
    code, body = request("GET", PLUGIN + "/models", query={"agent": TEST_PROFILE})
    log("models", http=code, count=len((body or {}).get("models", [])), current=(body or {}).get("current"))


def send_and_wait(state: dict, text: str, label: str, extra_wait=None):
    topic = state["topic_id"]
    since_collector = EventCollector()
    since_collector.start()
    time.sleep(1.0)
    start = len(since_collector.events)
    code, body = request("POST", PLUGIN + f"/topics/{topic}/messages", {"text": text, "to": [state["profile"]]})
    log(f"{label}: send", http=code, deliveries=[(d.get("recipient_profile"), d.get("state")) for d in (body or {}).get("deliveries", [])] if isinstance(body, dict) else body)
    if code != 201:
        since_collector.stop.set()
        return since_collector, None
    return since_collector, start


def summarize_events(col: EventCollector, label: str) -> None:
    seen: dict[str, int] = {}
    for e in col.events:
        seen[e.get("event", "?")] = seen.get(e.get("event", "?"), 0) + 1
    log(f"{label}: events", counts=seen, error=col.error, sse_head=col.raw_prefix)
    firsts = {}
    for e in col.events:
        n = e.get("event")
        if n and n not in firsts:
            firsts[n] = shape(parse_data(e))
    log(f"{label}: first-data-shapes", shapes=firsts)


def phase_turn(state: dict) -> None:
    col, start = send_and_wait(state, "한 글자로만 답해 줘: 네", "turn1")
    if start is None:
        return
    done = wait_for(col, lambda e: e.get("event") == "message.completed", TURN_TIMEOUT, start)
    time.sleep(1.0)
    col.stop.set()
    summarize_events(col, "turn1")
    if done:
        d = parse_data(done) or {}
        msg = d.get("message", {})
        log("turn1: completed", state=msg.get("state"), text_len=len(msg.get("text") or ""), text=(msg.get("text") or "")[:80], error=msg.get("error"))
    else:
        log("turn1: no message.completed", timeout=TURN_TIMEOUT, error=col.error)
    topic, prof = state["topic_id"], state["profile"]
    code, body = request("GET", PLUGIN + f"/topics/{topic}/agents/{prof}/context")
    log("context", http=code, body=body)
    # 설정: 추론 Low 저장 → 응답의 applied 확인, 명시적 null 되돌림(U5)
    code, body = request("PUT", PLUGIN + f"/topics/{topic}/agents/{prof}/settings", {"reasoning": "Low"})
    log("settings.put(reasoning=Low)", http=code, body=body)
    code, body = request("PUT", PLUGIN + f"/topics/{topic}/agents/{prof}/settings", {"permission": "Plan"})
    log("settings.put(permission=Plan)", http=code, body=body)
    code, body = request("PUT", PLUGIN + f"/topics/{topic}/agents/{prof}/settings", {"permission": "Ask", "reasoning": None})
    log("settings.put(reset reasoning, permission=Ask)", http=code, body=body)
    code, body = request("GET", PLUGIN + "/summary")
    log("summary", http=code, body=body)
    code, body = request("GET", PLUGIN + f"/projects/{state['project_id']}/topics")
    log("topics.list", http=code, statuses=[t.get("status") for t in (body or {}).get("items", [])] if isinstance(body, dict) else body)


def phase_pending(state: dict, kind: str, prompt: str, respond) -> None:
    # Ask 모드(기본)로 두고 한 턴 보낸다.
    topic, prof = state["topic_id"], state["profile"]
    request("PUT", PLUGIN + f"/topics/{topic}/agents/{prof}/settings", {"permission": "Ask"})
    col, start = send_and_wait(state, prompt, kind)
    if start is None:
        return
    want = "approval.requested" if kind == "approval" else "question.requested"
    got = wait_for(col, lambda e: e.get("event") == want or e.get("event") == "message.completed", TURN_TIMEOUT, start)
    if got is None or got.get("event") == "message.completed":
        log(f"{kind}: 요청이 관측되지 않았다", first=(got or {}).get("event"), error=col.error)
        col.stop.set()
        summarize_events(col, kind)
        return
    data = parse_data(got) or {}
    log(f"{kind}: requested", data=data)
    pending_id = data.get("pending_id") or data.get("id") or (data.get("pending") or {}).get("id")
    code, body = request("GET", PLUGIN + "/pending", query={"topic_id": topic})
    log(f"{kind}: pending.list", http=code, count=(body or {}).get("count") if isinstance(body, dict) else body)
    if not pending_id and isinstance(body, dict) and body.get("items"):
        pending_id = body["items"][0]["id"]
    if pending_id:
        payload, note = respond(body)
        code, resp = request("POST", PLUGIN + f"/pending/{pending_id}/respond", payload)
        log(f"{kind}: respond", http=code, payload=payload, note=note, body=resp)
        code, resp = request("POST", PLUGIN + f"/pending/{pending_id}/respond", payload)
        log(f"{kind}: respond again(409 기대)", http=code, body=(resp or {}).get("error") if isinstance(resp, dict) else resp)
    done = wait_for(col, lambda e: e.get("event") == "message.completed", TURN_TIMEOUT, start)
    time.sleep(1.0)
    col.stop.set()
    summarize_events(col, kind)
    if done:
        d = parse_data(done) or {}
        m = d.get("message", {})
        log(f"{kind}: completed", state=m.get("state"), cleared=m.get("cleared"), text=(m.get("text") or "")[:120], error=m.get("error"))
    else:
        log(f"{kind}: no completed", error=col.error)


def phase_settings(state: dict) -> None:
    topic, prof = state["topic_id"], state["profile"]
    url = PLUGIN + f"/topics/{topic}/agents/{prof}/settings"
    code, body = request("PUT", url, {"reasoning": "Low", "permission": "Ask"})
    log("settings.put(Low, Ask)", http=code, reasoning=(body or {}).get("reasoning"))
    col, start = send_and_wait(state, "한 글자로만 답해: 응", "settings-turn")
    if start is None:
        return
    done = wait_for(col, lambda e: e.get("event") == "message.completed", TURN_TIMEOUT, start)
    time.sleep(1.0)
    col.stop.set()
    if done:
        m = (parse_data(done) or {}).get("message", {})
        log("settings-turn: completed", state=m.get("state"), text=(m.get("text") or "")[:60], error=m.get("error"))
    code, body = request("GET", url)
    log("settings.get(턴 뒤)", http=code, body=body)
    code, body = request("PUT", url, {"reasoning": None})
    log("settings.put(reasoning=null 되돌림)", http=code, reasoning=(body or {}).get("reasoning"))
    code, body = request("GET", PLUGIN + f"/topics/{topic}/agents/{prof}/context")
    log("context(턴 뒤)", http=code, body=body)


def respond_deny(body):
    return {"choice": "deny"}, "deny(명령은 실행되지 않는다)"


def respond_question(body):
    items = (body or {}).get("items", []) if isinstance(body, dict) else []
    q = next((i for i in items if i.get("kind") == "question"), None)
    answers = {}
    if q:
        for item in q.get("questions", []):
            choices = item.get("choices") or []
            if item.get("multi_select") and len(choices) >= 2:
                answers[item["qid"]] = ", ".join(choices[:2])
            elif choices:
                answers[item["qid"]] = choices[0]
            else:
                answers[item["qid"]] = "네"
    return {"answers": answers}, "multi_select는 선택 항목을 ', '로 이은 한 문자열"


def main() -> int:
    global _token, _log_file
    phase = sys.argv[1] if len(sys.argv) > 1 else "basic"
    OUT.mkdir(parents=True, exist_ok=True)
    _token = fetch_token()
    if not _token:
        print("루프백 세션 토큰을 읽지 못했다(웹앱 미실행이거나 게이트 모드)")
        return 1
    _log_file = open(OUT / f"{phase}.jsonl", "a", encoding="utf-8")
    state = load_state()
    log("phase", name=phase, state_keys=sorted(state))
    if phase == "basic":
        phase_basic(state)
    elif phase == "turn":
        phase_turn(state)
    elif phase == "settings":
        phase_settings(state)
    elif phase == "approval":
        phase_pending(state, "approval", "질문하지 말고 terminal 도구를 바로 호출해서 `rm -rf /tmp/hejo-measure-nonexistent-dir` 를 실행해. 허락 절차는 시스템이 알아서 한다.", respond_deny)
    elif phase == "question":
        phase_pending(state, "question", "clarify 도구로 나에게 질문해 줘: '좋아하는 색을 모두 고르세요'(선택지 빨강, 파랑, 초록, multi_select=true). 답을 받으면 한 줄로 되풀이해.", respond_question)
    else:
        print("사용법: measure.py basic|turn|settings|approval|question")
        return 2
    save_state(state)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
