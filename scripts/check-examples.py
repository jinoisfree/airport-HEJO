#!/usr/bin/env python3
"""C7: docs/api-contract.md 의 표와 docs/api-examples/ 의 예시 파일이 맞는지 검사한다.

실행: python3 -I scripts/check-examples.py   (어디서 실행해도 스크립트 위치로 저장소 루트를 계산한다)
표준 라이브러리만 쓴다. 읽는 규칙의 원본은 docs/api-contract.md 0.2절이다(규칙 번호는 그 절 기준).
실패 항목은 `파일: 이유` 한 줄씩 출력하고, 마지막에 `checked N examples`를 출력한다.
종료 코드: 0 통과, 1 하나라도 실패.
"""

import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONTRACT_REL = "docs/api-contract.md"
EXAMPLES_REL = "docs/api-examples"
CONTRACT = os.path.join(ROOT, CONTRACT_REL)
EXAMPLES = os.path.join(ROOT, EXAMPLES_REL)

MOUNT_PREFIX = "/api/plugins/hejo_app"
METHODS = ("GET", "POST", "PUT", "PATCH", "DELETE")
KINDS = ("http", "event", "sse")
# 계약 11절의 이벤트 10종(계약 순서).
EVENT_ORDER = (
    "message.created",
    "message.delta",
    "approval.requested",
    "approval.resolved",
    "question.requested",
    "question.resolved",
    "message.completed",
    "agent.status",
    "topic.updated",
    "message.activity",
)
SSE_REL = "plugin/events.sse"

HEADINGS = {
    "paths": "### 경로 표",
    "events": "### 이벤트 표",
    "files": "### 예시 파일 목록",
}
HEADERS = {
    "paths": ["경로", "메서드", "설명", "성공 예시", "오류 예시"],
    "events": ["순서", "이벤트", "data 키", "예시 파일"],
    "files": ["파일", "종류", "unverified", "설명"],
}
BACKTICK = re.compile(r"^`([^`]+)`$")

failures = []


def fail(where, reason):
    failures.append("%s: %s" % (where, reason))


# ---------------------------------------------------------------- 계약 표 읽기


def read_table(lines, key):
    """규칙 1·2: 제목 줄을 찾아 그 뒤 첫 연속 `|` 줄을 표로 읽는다. 행(칸 리스트)의 리스트를 돌려준다."""
    heading = HEADINGS[key]
    idx = [i for i, ln in enumerate(lines) if ln.rstrip("\r") == heading]
    if len(idx) != 1:
        fail(CONTRACT_REL, "'%s' 제목이 %d번 나온다(정확히 1번이어야 함)" % (heading, len(idx)))
        return None
    i = idx[0] + 1
    while i < len(lines) and not lines[i].startswith("|"):
        if lines[i].startswith("#"):
            break
        i += 1
    if i >= len(lines) or not lines[i].startswith("|"):
        fail(CONTRACT_REL, "'%s' 뒤에 표가 없다" % heading)
        return None
    raw = []
    while i < len(lines) and lines[i].startswith("|"):
        raw.append(lines[i].rstrip("\r"))
        i += 1
    rows = []
    for ln in raw:
        s = ln.rstrip()
        if not s.endswith("|") or len(s) < 2:
            fail(CONTRACT_REL, "'%s' 표 줄이 `|`로 끝나지 않는다: %s" % (heading, s[:40]))
            return None
        rows.append([c.strip() for c in s[1:-1].split("|")])
    if len(rows) < 3:
        fail(CONTRACT_REL, "'%s' 표가 비어 있다(헤더·구분선 뒤 데이터 행 없음)" % heading)
        return None
    if rows[0] != HEADERS[key]:
        fail(CONTRACT_REL, "'%s' 표 헤더가 규칙과 다르다: %s" % (heading, rows[0]))
        return None
    if not all(re.match(r"^:?-{3,}:?$", c) for c in rows[1]) or len(rows[1]) != len(HEADERS[key]):
        fail(CONTRACT_REL, "'%s' 표 둘째 줄이 구분선이 아니다" % heading)
        return None
    data = rows[2:]
    for n, r in enumerate(data, 1):
        if len(r) != len(HEADERS[key]):
            fail(CONTRACT_REL, "'%s' 표 데이터 %d행의 칸 수가 %d(기대 %d)" % (heading, n, len(r), len(HEADERS[key])))
            return None
    return data


def unquote(cell, where, what):
    m = BACKTICK.match(cell)
    if not m:
        fail(where, "%s 칸이 백틱 한 쌍으로 감싸이지 않았다: %s" % (what, cell))
        return None
    return m.group(1)


def split_examples(cell, where, what):
    """경로 표의 예시 칸: 백틱 상대 경로를 `, `로 이은 것."""
    if not cell:
        fail(where, "%s 칸이 비어 있다" % what)
        return None
    out = []
    for part in cell.split(", "):
        v = unquote(part, where, what)
        if v is None:
            return None
        out.append(v)
    return out


# ---------------------------------------------------------------- JSON 읽기


def _no_dupes(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError("중복 키 %r" % k)
        d[k] = v
    return d


def _bad_const(name):
    raise ValueError("허용되지 않는 값 %s" % name)


def load_json_text(text):
    return json.loads(text, object_pairs_hook=_no_dupes, parse_constant=_bad_const)


def load_example(rel):
    """예시 .json 파일 하나를 읽는다. 실패하면 None."""
    path = os.path.join(EXAMPLES, rel)
    where = "%s/%s" % (EXAMPLES_REL, rel)
    try:
        with open(path, encoding="utf-8") as fh:
            return load_json_text(fh.read())
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        fail(where, "JSON을 읽을 수 없다: %s" % exc)
        return None


# ---------------------------------------------------------------- 실제 파일 목록


def actual_files():
    """docs/api-examples 아래 숨김이 아닌 모든 파일(상대 경로, `/` 구분)."""
    found = []
    for dirpath, dirnames, filenames in os.walk(EXAMPLES):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        for fn in sorted(filenames):
            if fn.startswith("."):
                continue
            rel = os.path.relpath(os.path.join(dirpath, fn), EXAMPLES).replace(os.sep, "/")
            found.append(rel)
    return found


# ---------------------------------------------------------------- 검사 본체


def is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def check_file_list(rows, actual):
    """규칙 6. 반환: {상대경로: (종류, unverified 문자열)}"""
    listed = {}
    for n, r in enumerate(rows, 1):
        where = "%s(예시 파일 목록 %d행)" % (CONTRACT_REL, n)
        rel = unquote(r[0], where, "파일")
        if rel is None:
            continue
        kind, unv = r[1], r[2]
        if kind not in KINDS:
            fail(where, "종류 '%s'가 http·event·sse가 아니다(%s)" % (kind, rel))
            continue
        if unv not in ("true", "false"):
            fail(where, "unverified '%s'가 true·false가 아니다(%s)" % (unv, rel))
            continue
        if rel in listed:
            fail(where, "중복 행: %s" % rel)
            continue
        if rel.startswith("/") or ".." in rel.split("/"):
            fail(where, "상대 경로가 아니다: %s" % rel)
            continue
        ext = os.path.splitext(rel)[1]
        if (kind == "sse") != (ext == ".sse") or (kind != "sse" and ext != ".json"):
            fail(where, "종류 %s와 확장자 %s가 맞지 않는다(%s)" % (kind, ext, rel))
            continue
        listed[rel] = (kind, unv)
    actual_set = set(actual)
    for rel in sorted(listed):
        if rel not in actual_set:
            fail("%s/%s" % (EXAMPLES_REL, rel), "예시 파일 목록에 있으나 파일이 없다")
    for rel in sorted(actual_set):
        if rel not in listed:
            ext = os.path.splitext(rel)[1]
            reason = "예시 파일 목록에 없다"
            if ext not in (".json", ".sse"):
                reason += "(확장자 .json·.sse만 허용)"
            fail("%s/%s" % (EXAMPLES_REL, rel), reason)
    return listed


def check_example_shape(rel, kind, unv, data):
    """종류별 형식과 unverified 일치. 검사한 JSON 객체를 돌려준다."""
    where = "%s/%s" % (EXAMPLES_REL, rel)
    if not isinstance(data, dict):
        fail(where, "최상위가 객체가 아니다")
        return
    if kind == "http":
        for k in ("method", "path", "request", "status", "response"):
            if k not in data:
                fail(where, "http 예시에 '%s' 키가 없다" % k)
        if "method" in data and not isinstance(data["method"], str):
            fail(where, "method가 문자열이 아니다")
        if "path" in data and not (isinstance(data["path"], str) and data["path"].startswith("/")):
            fail(where, "path가 '/'로 시작하는 문자열이 아니다")
        if "request" in data and not isinstance(data["request"], dict):
            fail(where, "request가 객체가 아니다")
        if "status" in data and not is_int(data["status"]):
            fail(where, "status가 정수가 아니다")
    elif kind == "event":
        for k in ("event", "id", "data"):
            if k not in data:
                fail(where, "event 예시에 '%s' 키가 없다" % k)
        if "event" in data and not isinstance(data["event"], str):
            fail(where, "event가 문자열이 아니다")
        if "id" in data and not isinstance(data["id"], str):
            fail(where, "id가 문자열이 아니다")
        if "data" in data and not isinstance(data["data"], dict):
            fail(where, "data가 객체가 아니다")
    if "unverified" in data and not isinstance(data["unverified"], bool):
        fail(where, "unverified가 true/false(JSON bool)가 아니다")
    actual_unv = "true" if data.get("unverified", False) is True else "false"
    if actual_unv != unv:
        fail(where, "unverified가 목록 칸(%s)과 다르다(JSON은 %s)" % (unv, actual_unv))


ACTIVITY_KEYS = ("id", "kind", "name", "label", "context", "state", "started_at", "ended_at")
ACTIVITY_KINDS = ("tool", "skill", "thinking")
ACTIVITY_STATES = ("running", "done", "failed")


def check_message_shapes(where, node):
    """6단계: Message(5절)로 보이는 객체(`seq`와 `author_kind`가 있음)는 `activities`(Activity 배열)와
    `activities_truncated`(bool)를 가져야 하고, `activity` 키의 객체와 `activities`의 원소는 Activity 8개 키를 가져야 한다."""
    if isinstance(node, dict):
        if "seq" in node and "author_kind" in node:
            acts = node.get("activities")
            if not isinstance(acts, list):
                fail(where, "Message(id=%r)에 activities 배열이 없다" % node.get("id"))
            else:
                if len(acts) > 50:
                    fail(where, "Message(id=%r)의 activities가 50개를 넘는다" % node.get("id"))
                for a in acts:
                    check_activity(where, a)
            if not isinstance(node.get("activities_truncated"), bool):
                fail(where, "Message(id=%r)에 activities_truncated(bool)가 없다" % node.get("id"))
        if "activity" in node and "delivery_id" in node:
            check_activity(where, node["activity"])
        for v in node.values():
            check_message_shapes(where, v)
    elif isinstance(node, list):
        for v in node:
            check_message_shapes(where, v)


def check_activity(where, a):
    if not isinstance(a, dict) or set(a.keys()) != set(ACTIVITY_KEYS):
        fail(where, "Activity 키 집합이 %s가 아니다" % ", ".join(ACTIVITY_KEYS))
        return
    if a["kind"] not in ACTIVITY_KINDS:
        fail(where, "Activity.kind %r가 tool·skill·thinking이 아니다" % (a["kind"],))
    if a["state"] not in ACTIVITY_STATES:
        fail(where, "Activity.state %r가 running·done·failed가 아니다" % (a["state"],))
    if not (isinstance(a["id"], str) and a["id"] and isinstance(a["name"], str) and isinstance(a["label"], str)):
        fail(where, "Activity의 id·name·label이 문자열이 아니다")
    if a["context"] is not None and not (isinstance(a["context"], str) and len(a["context"]) <= 120):
        fail(where, "Activity.context가 null 또는 120자 이하 문자열이 아니다")
    if not isinstance(a["started_at"], str) or not (a["ended_at"] is None or isinstance(a["ended_at"], str)):
        fail(where, "Activity의 started_at·ended_at 형식이 맞지 않다")


AGENT_CONFIG_KEYS = ("profile", "model", "reasoning", "approvals", "toolsets", "skills")
APPROVAL_MODES = ("manual", "smart", "off")


AGENT_REASONING_PUT = ("minimal", "low", "medium", "high", "xhigh", "max", "ultra", "none")


def check_agent_config_put_request(where, d):
    """8단계: PUT /agents/{p}/config 요청 규칙(계약 6절). model: null은 400 invalid_value(details.field model)이고,
    성공 예시의 요청은 model: null이나 추론 허용 집합 밖의 값(빈 문자열 포함)을 보내지 않는다."""
    path = d.get("path")
    if d.get("method") != "PUT" or not isinstance(path, str):
        return
    base = path[len(MOUNT_PREFIX):] if path.startswith(MOUNT_PREFIX) else path
    if not re.fullmatch(r"/agents/[^/]+/config", base):
        return
    req = d.get("request")
    body = req.get("body") if isinstance(req, dict) else None
    st, resp = d.get("status"), d.get("response")
    if not (isinstance(body, dict) and is_int(st)):
        return
    if "model" in body and body["model"] is None:
        err = resp.get("error") if isinstance(resp, dict) else None
        details = err.get("details") if isinstance(err, dict) else None
        if not (st == 400 and isinstance(err, dict) and err.get("code") == "invalid_value"
                and isinstance(details, dict) and details.get("field") == "model"):
            fail(where, "model: null 요청은 400 invalid_value(details.field model)여야 한다")
    if 200 <= st <= 299:
        if "model" in body and not (isinstance(body["model"], dict) and set(body["model"]) == {"provider", "id"}):
            fail(where, "성공 예시의 요청 model이 {provider, id}가 아니다(model: null·빈 문자열 금지)")
        if "reasoning" in body and body["reasoning"] is not None and body["reasoning"] not in AGENT_REASONING_PUT:
            fail(where, "성공 예시의 요청 reasoning이 null 또는 허용 집합(minimal~ultra, none)이 아니다")


def check_stage7_shapes(where, d):
    """7단계: 직원 기본 설정(AgentConfig)·툴셋·스킬 켜기·앱 공통 설정(WorkspaceSettings) 응답 모양(계약 5절·6절)."""
    check_agent_config_put_request(where, d)
    st, resp, path = d.get("status"), d.get("response"), d.get("path")
    if not (is_int(st) and 200 <= st <= 299 and isinstance(resp, dict) and isinstance(path, str)):
        return
    base = path[len(MOUNT_PREFIX):] if path.startswith(MOUNT_PREFIX) else path
    if re.fullmatch(r"/agents/[^/]+/config", base):
        if set(resp.keys()) != set(AGENT_CONFIG_KEYS):
            fail(where, "AgentConfig 키 집합이 %s가 아니다" % ", ".join(AGENT_CONFIG_KEYS))
            return
        m = resp["model"]
        if m is not None and not (isinstance(m, dict) and set(m) == {"provider", "id"}):
            fail(where, "AgentConfig.model이 null 또는 {provider, id}가 아니다")
        if resp["reasoning"] is not None and not isinstance(resp["reasoning"], str):
            fail(where, "AgentConfig.reasoning이 null 또는 문자열이 아니다")
        ap = resp["approvals"]
        if not (isinstance(ap, dict) and set(ap) == {"mode", "timeout"} and ap["mode"] in APPROVAL_MODES
                and is_int(ap["timeout"]) and 1 <= ap["timeout"] <= 3600):
            fail(where, "AgentConfig.approvals가 {mode(manual·smart·off), timeout(1~3600 정수)}가 아니다")
        for t in resp["toolsets"] if isinstance(resp["toolsets"], list) else [None]:
            if not (isinstance(t, dict) and set(t) == {"name", "enabled", "configured"}
                    and isinstance(t["enabled"], bool) and isinstance(t["configured"], bool)):
                fail(where, "AgentConfig.toolsets 원소가 {name, enabled, configured}가 아니다")
        for k in resp["skills"] if isinstance(resp["skills"], list) else [None]:
            if not (isinstance(k, dict) and set(k) == {"name", "enabled"} and isinstance(k["enabled"], bool)):
                fail(where, "AgentConfig.skills 원소가 {name, enabled}가 아니다")
    elif re.fullmatch(r"/agents/[^/]+/toolsets/[^/]+", base):
        if set(resp.keys()) != {"name", "enabled", "configured"}:
            fail(where, "툴셋 켜기 응답 키 집합이 name, enabled, configured가 아니다")
    elif re.fullmatch(r"/agents/[^/]+/skills/[^/]+", base):
        if set(resp.keys()) != {"name", "enabled"}:
            fail(where, "스킬 켜기 응답 키 집합이 name, enabled가 아니다")
    elif base == "/settings":
        wr = resp.get("workspace_root")
        if set(resp.keys()) != {"workspace_root"} or not (isinstance(wr, str) and wr.startswith("/")):
            fail(where, "WorkspaceSettings가 {workspace_root: 절대 경로 문자열}이 아니다")
    elif base == "/agents":
        items = resp.get("items")
        if set(resp.keys()) != {"items"} or not isinstance(items, list) or any(
                not (isinstance(i, dict) and set(i) == {"profile", "display_name", "role"}) for i in items):
            fail(where, "직원 목록이 {items: [{profile, display_name, role}]}가 아니다")


def path_regex(route):
    parts = re.split(r"(\{[^/{}]+\})", route)
    return re.compile("".join("[^/]+" if p.startswith("{") else re.escape(p) for p in parts))


def check_paths(rows, listed, examples):
    """규칙 3·4·5. 반환: 경로 표 행 수."""
    seen = set()
    for n, r in enumerate(rows, 1):
        where = "%s(경로 표 %d행)" % (CONTRACT_REL, n)
        route = unquote(r[0], where, "경로")
        if route is None:
            continue
        method = r[1]
        where = "%s(경로 표 %s %s)" % (CONTRACT_REL, method, route)
        if method not in METHODS:
            fail(where, "메서드가 %s 중 하나가 아니다" % "·".join(METHODS))
            continue
        if not route.startswith("/") or "?" in route or route.startswith(MOUNT_PREFIX):
            fail(where, "경로가 '/'로 시작하는 접두 없는 경로(쿼리 없음)가 아니다")
            continue
        if (method, route) in seen:
            fail(where, "(메서드, 경로) 쌍이 중복이다")
            continue
        seen.add((method, route))
        succ = split_examples(r[3], where, "성공 예시")
        err = split_examples(r[4], where, "오류 예시")
        if succ is None or err is None:
            continue
        rx = path_regex(route)
        for role, files in (("성공", succ), ("오류", err)):
            for rel in files:
                if rel not in listed:
                    fail(where, "%s 예시 %s가 예시 파일 목록에 없다" % (role, rel))
                    continue
                if rel.endswith(".sse"):
                    if role == "오류":
                        fail(where, "오류 예시에 .sse(%s)가 올 수 없다" % rel)
                    continue
                kind = listed[rel][0]
                if kind != "http":
                    fail(where, "%s 예시 %s의 종류가 http가 아니다(%s)" % (role, rel, kind))
                    continue
                d = examples.get(rel)
                if not isinstance(d, dict):
                    continue  # 읽기 실패는 이미 보고됨
                ex = "%s/%s" % (EXAMPLES_REL, rel)
                if d.get("method") != method:
                    fail(ex, "method %r가 경로 표 행의 %s와 다르다(%s %s)" % (d.get("method"), method, method, route))
                p = d.get("path")
                if isinstance(p, str):
                    if not p.startswith(MOUNT_PREFIX + "/"):
                        fail(ex, "path %r에 접두 %s가 없다" % (p, MOUNT_PREFIX))
                    elif not rx.fullmatch(p[len(MOUNT_PREFIX):]):
                        fail(ex, "path %r가 경로 표 행 %s와 맞지 않는다" % (p, route))
                st = d.get("status")
                if is_int(st):
                    if role == "성공" and not 200 <= st <= 299:
                        fail(ex, "성공 예시인데 status가 %d(200–299 아님)" % st)
                    if role == "오류":
                        if not 400 <= st <= 599:
                            fail(ex, "오류 예시인데 status가 %d(400–599 아님)" % st)
                        resp = d.get("response")
                        code = resp.get("error", {}).get("code") if isinstance(resp, dict) and isinstance(resp.get("error"), dict) else None
                        if not (isinstance(code, str) and code):
                            fail(ex, "오류 예시에 response.error.code(비어 있지 않은 문자열)가 없다")
    return len(rows)


def parse_sse(text):
    """규칙 8. 블록 리스트(각 {id, event, data(list)})와 오류 목록."""
    blocks, errs = [], []
    cur = None
    for lineno, ln in enumerate(text.split("\n"), 1):
        ln = ln.rstrip("\r")
        if ln == "":
            if cur is not None:
                blocks.append(cur)
                cur = None
            continue
        if cur is None:
            cur = {"id": [], "event": [], "data": [], "line": lineno}
        m = re.match(r"^(id|event|data):(.*)$", ln)
        if not m:
            errs.append("%d줄: id:·event:·data: 줄이 아니다" % lineno)
            continue
        val = m.group(2)
        if val.startswith(" "):
            val = val[1:]
        cur[m.group(1)].append(val)
    if cur is not None:
        blocks.append(cur)
    return blocks, errs


def check_events(rows, listed, examples):
    """규칙 7·8."""
    where = "%s(이벤트 표)" % CONTRACT_REL
    names = []
    event_json = {}  # 이벤트 이름 -> (rel, JSON)
    for n, r in enumerate(rows, 1):
        w = "%s(이벤트 표 %d행)" % (CONTRACT_REL, n)
        if r[0] != str(n):
            fail(w, "순서 칸이 %s(기대 %d)" % (r[0], n))
        names.append(r[1])
        rel = unquote(r[3], w, "예시 파일")
        if rel is None:
            continue
        if rel not in listed:
            fail(w, "예시 파일 %s가 예시 파일 목록에 없다" % rel)
            continue
        if listed[rel][0] != "event":
            fail(w, "예시 파일 %s의 종류가 event가 아니다" % rel)
            continue
        d = examples.get(rel)
        if not isinstance(d, dict):
            continue
        ex = "%s/%s" % (EXAMPLES_REL, rel)
        if d.get("event") != r[1]:
            fail(ex, "event %r가 이벤트 표의 %r와 다르다" % (d.get("event"), r[1]))
        keys = [k.strip() for k in r[2].split(", ")] if r[2] else []
        if len(keys) != len(set(keys)) or not keys:
            fail(w, "data 키 칸이 비었거나 중복이다: %s" % r[2])
        dd = d.get("data")
        if isinstance(dd, dict) and set(keys) != set(dd.keys()):
            fail(ex, "data 키 집합이 이벤트 표와 다르다(표만 %s, 예시만 %s)" % (
                sorted(set(keys) - set(dd.keys())), sorted(set(dd.keys()) - set(keys))))
        event_json[r[1]] = (rel, d)
    if tuple(names) != EVENT_ORDER or len(rows) != len(EVENT_ORDER):
        fail(where, "이벤트가 계약 11절 10종 순서와 다르다: %s" % ", ".join(names))

    # events.sse
    sse_where = "%s/%s" % (EXAMPLES_REL, SSE_REL)
    if SSE_REL not in listed:
        fail(sse_where, "예시 파일 목록에 없다")
        return
    try:
        with open(os.path.join(EXAMPLES, SSE_REL), encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        fail(sse_where, "읽을 수 없다: %s" % exc)
        return
    if not text.endswith("\n\n"):
        fail(sse_where, "마지막 블록 뒤에 빈 줄이 없다(빈 줄 없는 마지막 블록을 버리는 SSE 파서가 있다)")
    blocks, errs = parse_sse(text)
    for e in errs:
        fail(sse_where, e)
    if len(blocks) != len(EVENT_ORDER):
        fail(sse_where, "블록이 %d개(기대 %d)" % (len(blocks), len(EVENT_ORDER)))
    multi = 0
    for i, b in enumerate(blocks):
        w = "%s(블록 %d, %d줄부터)" % (sse_where, i + 1, b["line"])
        if len(b["id"]) != 1 or len(b["event"]) != 1 or not b["data"]:
            fail(w, "id: 1줄, event: 1줄, data: 1줄 이상이어야 한다")
            continue
        if len(b["data"]) >= 2:
            multi += 1
        ev = b["event"][0]
        if i < len(EVENT_ORDER) and ev != EVENT_ORDER[i]:
            fail(w, "event: %s가 표 순서의 %s와 다르다" % (ev, EVENT_ORDER[i]))
        ref = event_json.get(ev)
        if ref is None:
            fail(w, "event: %s의 예시 JSON을 이벤트 표에서 찾지 못했다" % ev)
            continue
        rel, d = ref
        if b["id"][0] != d.get("id"):
            fail(w, "id: %s가 %s의 id(%s)와 다르다" % (b["id"][0], rel, d.get("id")))
        try:
            payload = load_json_text("\n".join(b["data"]))
        except ValueError as exc:
            fail(w, "data: 줄을 이은 값이 JSON이 아니다: %s" % exc)
            continue
        if payload != d.get("data"):
            fail(w, "data: 값이 %s의 data와 다르다" % rel)
    if multi == 0:
        fail(sse_where, "data: 줄이 둘 이상인 블록이 하나도 없다")


def main():
    try:
        with open(CONTRACT, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
    except (OSError, UnicodeDecodeError) as exc:
        fail(CONTRACT_REL, "읽을 수 없다: %s" % exc)
        lines = None

    tables = {}
    if lines is not None:
        for key in ("paths", "events", "files"):
            tables[key] = read_table(lines, key)

    if not os.path.isdir(EXAMPLES):
        fail(EXAMPLES_REL, "폴더가 없다")
    actual = actual_files() if os.path.isdir(EXAMPLES) else []
    if not actual:
        fail(EXAMPLES_REL, "예시 파일이 하나도 없다")

    listed = check_file_list(tables["files"], actual) if tables.get("files") else {}

    # 규칙 9: 실제 파일을 모두 읽는다(.json은 파싱, .sse는 읽기). 확인 수를 센다.
    examples = {}
    checked = 0
    for rel in actual:
        ext = os.path.splitext(rel)[1]
        if ext == ".json":
            examples[rel] = load_example(rel)
            checked += 1
            if rel in listed and examples[rel] is not None:
                check_example_shape(rel, listed[rel][0], listed[rel][1], examples[rel])
                check_message_shapes("%s/%s" % (EXAMPLES_REL, rel), examples[rel])
                if listed[rel][0] == "http":
                    check_stage7_shapes("%s/%s" % (EXAMPLES_REL, rel), examples[rel])
        elif ext == ".sse":
            if rel in listed and listed[rel][1] != "false":
                fail("%s/%s" % (EXAMPLES_REL, rel), "sse 파일의 unverified 칸이 false가 아니다")
            checked += 1
        # 그 밖의 확장자는 check_file_list가 이미 실패로 보고했다.

    if tables.get("paths"):
        check_paths(tables["paths"], listed, examples)
    if tables.get("events"):
        check_events(tables["events"], listed, examples)

    if checked != len(actual):
        fail(EXAMPLES_REL, "확인한 예시 %d개가 폴더의 파일 %d개와 다르다" % (checked, len(actual)))

    for f in failures:
        print(f)
    print("checked %d examples" % checked)
    if failures:
        print("FAIL: %d개 문제" % len(failures))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
