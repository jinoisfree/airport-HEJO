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
# 계약 11절의 이벤트 11종(계약 순서).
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
    "topic_groups.updated",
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


AGENT_CONFIG_KEYS = ("profile", "model", "reasoning", "approvals", "toolsets", "skills", "format_guide", "format_guide_set")
APPROVAL_MODES = ("manual", "smart", "off")
AGENT_INFO_KEYS = {"profile", "display_name", "role", "toolsets", "skills"}
TOOLSET_ROW_KEYS = {"name", "enabled", "configured"}
TOOLSET_DESCRIPTION_MAX = 120


def toolset_row_ok(t):
    """직원 정보·직원 설정·툴셋 켜기 응답의 툴셋 한 줄(계약 6절): {name, enabled, configured, description}.
    description은 0~120자 문자열(모르는 툴셋은 "")이다. 옛 모양 {name, enabled, configured}도 받는다(하위 호환).
    그 밖의 키나 틀린 형식은 거부한다."""
    if not isinstance(t, dict):
        return False
    keys = set(t)
    if keys != TOOLSET_ROW_KEYS and keys != TOOLSET_ROW_KEYS | {"description"}:
        return False
    if not (isinstance(t["name"], str) and t["name"]
            and isinstance(t["enabled"], bool) and isinstance(t["configured"], bool)):
        return False
    if "description" in t:
        dsc = t["description"]
        if not (isinstance(dsc, str) and len(dsc) <= TOOLSET_DESCRIPTION_MAX):
            return False
    return True


AGENT_REASONING_PUT = ("minimal", "low", "medium", "high", "xhigh", "max", "ultra", "none")


def check_agent_config_put_request(where, d):
    """8단계: PUT /agents/{p}/config 요청 규칙(계약 6절). model: null은 400 invalid_value(details.field model)이고,
    성공 예시의 요청은 model: null이나 추론 허용 집합 밖의 값(빈 문자열 포함)을 보내지 않는다. format_guide는 true·false·null만
    받고(그 밖은 400 invalid_value, details.field format_guide), 성공 응답의 format_guide_set은 보낸 값이 null이 아닌지와 같고
    불리언을 보냈으면 응답 format_guide가 그 값과 같다."""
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
    if "format_guide" in body and body["format_guide"] is not None and not isinstance(body["format_guide"], bool):
        err = resp.get("error") if isinstance(resp, dict) else None
        details = err.get("details") if isinstance(err, dict) else None
        if not (st == 400 and isinstance(err, dict) and err.get("code") == "invalid_value"
                and isinstance(details, dict) and details.get("field") == "format_guide"):
            fail(where, "불리언도 null도 아닌 format_guide 요청은 400 invalid_value(details.field format_guide)여야 한다")
    if 200 <= st <= 299:
        if "model" in body and not (isinstance(body["model"], dict) and set(body["model"]) == {"provider", "id"}):
            fail(where, "성공 예시의 요청 model이 {provider, id}가 아니다(model: null·빈 문자열 금지)")
        if "reasoning" in body and body["reasoning"] is not None and body["reasoning"] not in AGENT_REASONING_PUT:
            fail(where, "성공 예시의 요청 reasoning이 null 또는 허용 집합(minimal~ultra, none)이 아니다")
        if "format_guide" in body and isinstance(resp, dict):
            if resp.get("format_guide_set") is not (body["format_guide"] is not None):
                fail(where, "PUT 응답의 format_guide_set이 보낸 format_guide(null이면 false, 불리언이면 true)와 맞지 않다")
            if isinstance(body["format_guide"], bool) and resp.get("format_guide") is not body["format_guide"]:
                fail(where, "PUT 응답의 format_guide가 요청에서 보낸 값과 다르다")


SETTINGS_KEYS = {"workspace_root", "format_guide"}


def check_settings_put_request(where, d):
    """10단계 추가 7: PUT /settings는 부분 저장 {workspace_root?, format_guide?}(계약 6절). 성공 예시는 알려진 키만 하나 이상
    보내고 보낸 format_guide가 응답과 같다. format_guide가 불리언이 아니면 400 invalid_value(details.field format_guide)다."""
    path = d.get("path")
    if d.get("method") != "PUT" or not isinstance(path, str):
        return
    base = path[len(MOUNT_PREFIX):] if path.startswith(MOUNT_PREFIX) else path
    if base != "/settings":
        return
    req = d.get("request")
    body = req.get("body") if isinstance(req, dict) else None
    st, resp = d.get("status"), d.get("response")
    if not (isinstance(body, dict) and is_int(st)):
        fail(where, "PUT /settings 예시에 요청 본문(객체)이 없다")
        return
    if "format_guide" in body and not isinstance(body["format_guide"], bool):
        err = resp.get("error") if isinstance(resp, dict) else None
        details = err.get("details") if isinstance(err, dict) else None
        if not (st == 400 and isinstance(err, dict) and err.get("code") == "invalid_value"
                and isinstance(details, dict) and details.get("field") == "format_guide"):
            fail(where, "불리언이 아닌 format_guide 요청은 400 invalid_value(details.field format_guide)여야 한다")
    if 200 <= st <= 299:
        if not body or not set(body) <= SETTINGS_KEYS:
            fail(where, "성공한 PUT /settings 요청이 workspace_root·format_guide 중 하나 이상만 담지 않았다")
        if isinstance(resp, dict) and "format_guide" in body and resp.get("format_guide") != body["format_guide"]:
            fail(where, "PUT /settings 응답의 format_guide가 요청에서 보낸 값과 다르다")


def check_stage7_shapes(where, d):
    """7단계: 직원 기본 설정(AgentConfig)·툴셋·스킬 켜기·앱 공통 설정(WorkspaceSettings) 응답 모양(계약 5절·6절)."""
    check_agent_config_put_request(where, d)
    check_settings_put_request(where, d)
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
        if not (isinstance(ap, dict) and set(ap) == {"mode", "timeout", "question_timeout"}
                and ap["mode"] in APPROVAL_MODES
                and is_int(ap["timeout"]) and 1 <= ap["timeout"] <= 3600
                and is_int(ap["question_timeout"]) and ap["question_timeout"] >= 0):
            fail(where, "AgentConfig.approvals가 {mode(manual·smart·off), timeout(1~3600 정수), "
                        "question_timeout(0 이상 정수)}가 아니다")
        for t in resp["toolsets"] if isinstance(resp["toolsets"], list) else [None]:
            if not toolset_row_ok(t):
                fail(where, "AgentConfig.toolsets 원소가 {name, enabled, configured, description(0~120자)}가 아니다")
        for k in resp["skills"] if isinstance(resp["skills"], list) else [None]:
            if not (isinstance(k, dict) and set(k) == {"name", "enabled"} and isinstance(k["enabled"], bool)):
                fail(where, "AgentConfig.skills 원소가 {name, enabled}가 아니다")
        if not (isinstance(resp["format_guide"], bool) and isinstance(resp["format_guide_set"], bool)):
            fail(where, "AgentConfig.format_guide·format_guide_set이 불리언이 아니다")
    elif re.fullmatch(r"/agents/[^/]+/toolsets/[^/]+", base):
        if not toolset_row_ok(resp):
            fail(where, "툴셋 켜기 응답이 {name, enabled, configured, description(0~120자)}가 아니다")
    elif re.fullmatch(r"/agents/[^/]+/skills/[^/]+", base):
        if set(resp.keys()) != {"name", "enabled"}:
            fail(where, "스킬 켜기 응답 키 집합이 name, enabled가 아니다")
    elif d.get("method") == "GET" and re.fullmatch(r"/agents/[^/]+", base):
        if set(resp.keys()) != AGENT_INFO_KEYS:
            fail(where, "직원 정보 키 집합이 %s가 아니다" % ", ".join(sorted(AGENT_INFO_KEYS)))
            return
        for t in resp["toolsets"] if isinstance(resp["toolsets"], list) else [None]:
            if not toolset_row_ok(t):
                fail(where, "직원 정보 toolsets 원소가 {name, configured, enabled, description(0~120자)}가 아니다")
        for k in resp["skills"] if isinstance(resp["skills"], list) else [None]:
            if not (isinstance(k, dict) and set(k) == {"name", "enabled"} and isinstance(k["enabled"], bool)):
                fail(where, "직원 정보 skills 원소가 {name, enabled}가 아니다")
    elif base == "/settings":
        wr = resp.get("workspace_root")
        if (set(resp.keys()) != SETTINGS_KEYS or not (isinstance(wr, str) and wr.startswith("/"))
                or not isinstance(resp.get("format_guide"), bool)):
            fail(where, "WorkspaceSettings가 {workspace_root: 절대 경로 문자열, format_guide: bool}이 아니다")
    elif base == "/agents":
        items = resp.get("items")
        if set(resp.keys()) != {"items"} or not isinstance(items, list) or any(
                not (isinstance(i, dict) and set(i) == AGENT_SUMMARY_KEYS) for i in items):
            fail(where, "직원 목록이 {items: [{profile, display_name, role, avatar_version}]}가 아니다")
        elif any(not (i["avatar_version"] is None or (isinstance(i["avatar_version"], str) and i["avatar_version"]))
                 for i in items):
            fail(where, "AgentSummary.avatar_version이 null 또는 비지 않은 문자열이 아니다")


AGENT_SUMMARY_KEYS = {"profile", "display_name", "role", "avatar_version"}
AVATAR_HEADERS = {"Cache-Control": "private, no-store"}


def check_avatar_shape(where, d):
    """직원 사진: 성공 예시는 바이너리 응답이라 `response: null`, `response_content_type: image/png`, `Cache-Control: private, no-store`(계약 0.3절·6절)."""
    st, path = d.get("status"), d.get("path")
    if not (is_int(st) and 200 <= st <= 299 and isinstance(path, str)):
        return
    base = path[len(MOUNT_PREFIX):] if path.startswith(MOUNT_PREFIX) else path
    if not re.fullmatch(r"/agents/[^/]+/avatar", base):
        return
    if (d.get("response") is not None or d.get("response_content_type") != "image/png"
            or d.get("response_headers") != AVATAR_HEADERS):
        fail(where, "직원 사진 성공 예시가 response null·response_content_type image/png·Cache-Control private, no-store가 아니다")


# ---------------------------------------------------------------- 10단계(고객 채널) 모양 검사

CUSTOMER_SOURCES = ("instagram", "naver_talk")
CUSTOMER_UNREADABLE_TEXT = "카드를 읽지 못했어요"
PROFILE_NAME = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
TS_FORMAT = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
CARD_TEXT_ROLES = ("caption", "body", "heading")
CARD_TEXT_TONES = ("accent",)
CARD_BADGE_TONES = ("warning", "good", "bad")


def check_customer_channel_value(where, cc, members):
    """5절 CustomerChannel: null 또는 {profile, sources, connected_at}. profile은 그 프로젝트 멤버, sources는 비지 않은 중복 없는 부분집합, connected_at은 ts."""
    if cc is None:
        return
    if not (isinstance(cc, dict) and set(cc) == {"profile", "sources", "connected_at"}):
        fail(where, "Project.customer_channel이 null 또는 {profile, sources, connected_at}가 아니다")
        return
    prof, srcs, conn = cc["profile"], cc["sources"], cc["connected_at"]
    if not (isinstance(conn, str) and TS_FORMAT.match(conn)):
        fail(where, "customer_channel.connected_at이 ts(YYYY-MM-DDTHH:MM:SSZ) 문자열이 아니다")
    if not (isinstance(prof, str) and PROFILE_NAME.match(prof)):
        fail(where, "customer_channel.profile이 프로필 이름 규칙에 맞는 문자열이 아니다")
    elif members is not None and prof not in members:
        fail(where, "customer_channel.profile %r가 그 프로젝트의 멤버가 아니다" % prof)
    if not (isinstance(srcs, list) and srcs and all(isinstance(x, str) and x in CUSTOMER_SOURCES for x in srcs)
            and len(set(srcs)) == len(srcs)):
        fail(where, "customer_channel.sources가 instagram·naver_talk의 비지 않은 중복 없는 배열이 아니다")


def check_topic_origin_value(where, origin, topic_id):
    """5절 TopicOrigin: null 또는 {kind: customer, source, hermes_session_id}."""
    if origin is None:
        return
    if not (isinstance(origin, dict) and set(origin) == {"kind", "source", "hermes_session_id"}):
        fail(where, "Topic(id=%r).origin이 null 또는 {kind, source, hermes_session_id}가 아니다" % topic_id)
        return
    if origin["kind"] != "customer":
        fail(where, "Topic(id=%r).origin.kind가 customer가 아니다" % topic_id)
    if origin["source"] not in CUSTOMER_SOURCES:
        fail(where, "Topic(id=%r).origin.source가 instagram·naver_talk가 아니다" % topic_id)
    if not (isinstance(origin["hermes_session_id"], str) and origin["hermes_session_id"]):
        fail(where, "Topic(id=%r).origin.hermes_session_id가 비어 있지 않은 문자열이 아니다" % topic_id)


DEV_LINK_KEYS = {"job_id", "topic_id", "flight", "title", "lead", "attention", "stage", "status", "hold"}
DEV_ATTENTIONS = ("start", "question", "review", "push")
DEV_STAGES = ("intake", "plan", "build", "review", "push", "landed", "done")
DEV_STATUSES = ("boarding", "paging", "departed", "delayed")
DEV_HOLDS = ("base_dirty", "base_diverged", "base_busy", "base_branch", "base_unreachable", "base_failed", "not_ready",
             "order_failed")


def check_topic_dev_link_value(where, link, topic_id):
    """5절 DevLink: null 또는 {job_id, topic_id, flight, title, lead, attention, stage, status, hold}. 값은 화면 값 규칙과 맞는다."""
    if link is None:
        return
    tag = "Topic(id=%r).dev_link" % topic_id
    if not (isinstance(link, dict) and set(link) == DEV_LINK_KEYS):
        fail(where, "%s이 null 또는 {%s}가 아니다" % (tag, ", ".join(sorted(DEV_LINK_KEYS))))
        return
    for key in ("job_id", "topic_id", "flight", "title", "lead"):
        if not (isinstance(link[key], str) and link[key]):
            fail(where, "%s.%s가 비어 있지 않은 문자열이 아니다" % (tag, key))
    if link["topic_id"] == topic_id:
        fail(where, "%s.topic_id가 헤드 주제 자신이다(팀장 대화 주제여야 한다)" % tag)
    if link["attention"] is not None and link["attention"] not in DEV_ATTENTIONS:
        fail(where, "%s.attention이 null 또는 %s가 아니다" % (tag, "·".join(DEV_ATTENTIONS)))
    if link["stage"] not in DEV_STAGES:
        fail(where, "%s.stage가 %s 중 하나가 아니다" % (tag, "·".join(DEV_STAGES)))
    if link["status"] not in DEV_STATUSES:
        fail(where, "%s.status가 %s 중 하나가 아니다" % (tag, "·".join(DEV_STATUSES)))
    if link["hold"] is not None and link["hold"] not in DEV_HOLDS:
        fail(where, "%s.hold가 null 또는 멈춤 사유 코드가 아니다" % tag)
    if (link["attention"] is not None) != (link["status"] == "paging"):
        fail(where, "%s: attention이 있을 때만 status가 paging이어야 한다" % tag)
    if link["hold"] is not None and link["attention"] is None and link["status"] != "delayed":
        fail(where, "%s: 결정 대기 없이 hold가 있으면 status가 delayed여야 한다" % tag)


WAITING_KEYS = {"delegation_id", "profile", "topic_id", "state"}
WAITING_OPTIONAL_KEYS = {"delivery_id", "stopped"}
WAITING_STATES = ("working", "reporting", "failed")


def check_topic_waiting_on_value(where, waiting, topic_id):
    """5절 WaitingOn: 비지 않은 [{delegation_id, profile, topic_id, state, delivery_id?, stopped?}]. 기다리는 것이 없으면 키 자체가 없어야 한다."""
    tag = "Topic(id=%r).waiting_on" % topic_id
    if not (isinstance(waiting, list) and waiting):
        fail(where, "%s이 비지 않은 배열이 아니다(없으면 키를 생략한다)" % tag)
        return
    for item in waiting:
        if not (isinstance(item, dict) and WAITING_KEYS <= set(item) <= WAITING_KEYS | WAITING_OPTIONAL_KEYS):
            fail(where, "%s 항목이 {%s}에 선택 키 {%s}만 더한 것이 아니다"
                 % (tag, ", ".join(sorted(WAITING_KEYS)), ", ".join(sorted(WAITING_OPTIONAL_KEYS))))
            continue
        for key, prefix in (("delegation_id", "dlg_"), ("profile", ""), ("topic_id", "topic_")):
            if not (isinstance(item[key], str) and item[key].startswith(prefix) and len(item[key]) > len(prefix)):
                fail(where, "%s.%s가 %s비어 있지 않은 문자열이 아니다" % (tag, key, prefix and prefix + "로 시작하는 "))
        if item["topic_id"] == topic_id:
            fail(where, "%s.topic_id가 이 값을 실은 원래 주제다(맡은 직원이 일하는 대상 주제여야 한다)" % tag)
        if item["state"] not in WAITING_STATES:
            fail(where, "%s.state가 %s 중 하나가 아니다" % (tag, "·".join(WAITING_STATES)))
        if "delivery_id" in item:
            delivery = item["delivery_id"]
            if not (isinstance(delivery, str) and delivery.startswith("dlv_") and len(delivery) > len("dlv_")):
                fail(where, "%s.delivery_id가 dlv_로 시작하는 비어 있지 않은 문자열이 아니다(없으면 키를 생략한다)" % tag)
        if "stopped" in item and not (item["stopped"] is True and item["state"] == "reporting"):
            fail(where, "%s.stopped는 state가 reporting일 때 true로만 싣는다(거짓이면 키를 생략한다)" % tag)
    ids = [item["delegation_id"] for item in waiting if isinstance(item, dict) and isinstance(item.get("delegation_id"), str)]
    if len(set(ids)) != len(ids):
        fail(where, "%s에 같은 delegation_id가 두 번 있다" % tag)


def check_member_reply_count(where, member):
    """5절 Member.reply_count: 항상 있는 0 이상의 정수."""
    count = member.get("reply_count")
    if not (isinstance(count, int) and not isinstance(count, bool) and count >= 0):
        fail(where, "Member(profile=%r).reply_count가 0 이상의 정수가 아니다" % member.get("profile"))


def check_card_board(where, mid, card):
    """5절 CustomerCard: {cards, next, markdown}. 예시는 소스로 확인한 부분집합(composed·text·badge·divider)만 쓴다."""
    tag = "Message(id=%r).card" % mid
    if not (isinstance(card, dict) and set(card) == {"cards", "next", "markdown"}):
        fail(where, "%s 키 집합이 cards, next, markdown이 아니다" % tag)
        return
    if not (isinstance(card["next"], list) and all(isinstance(x, str) and x for x in card["next"])):
        fail(where, "%s.next가 비어 있지 않은 문자열의 배열이 아니다" % tag)
    if not isinstance(card["markdown"], str):
        fail(where, "%s.markdown이 문자열이 아니다" % tag)
    cards = card["cards"]
    if not (isinstance(cards, list) and cards):
        fail(where, "%s.cards가 비지 않은 배열이 아니다" % tag)
        return
    for c in cards:
        if not (isinstance(c, dict) and isinstance(c.get("type"), str)):
            fail(where, "%s의 카드에 type 문자열이 없다" % tag)
            continue
        if c["type"] != "composed":
            fail(where, "%s 예시의 카드 type이 composed가 아니다(예시는 소스로 확인한 모양만 쓴다)" % tag)
            continue
        sections = c.get("sections")
        if not (isinstance(sections, list) and sections and len(sections) <= 8):
            fail(where, "%s composed 카드의 sections가 1~8개 배열이 아니다" % tag)
            continue
        for sec in sections:
            if not (isinstance(sec, dict) and set(sec) <= {"layout", "items"} and "items" in sec):
                fail(where, "%s 섹션 키가 layout(선택)·items가 아니다" % tag)
                continue
            if "layout" in sec and sec["layout"] != "row":
                fail(where, "%s 섹션 layout이 row가 아니다" % tag)
            items = sec["items"]
            if not (isinstance(items, list) and items and len(items) <= 6):
                fail(where, "%s 섹션 items가 1~6개 배열이 아니다" % tag)
                continue
            for it in items:
                check_card_item(where, tag, it)


def check_card_item(where, tag, it):
    kind = it.get("kind") if isinstance(it, dict) else None
    if kind == "text":
        ok = (set(it) <= {"kind", "role", "text", "tone"} and {"kind", "role", "text"} <= set(it)
              and it["role"] in CARD_TEXT_ROLES and isinstance(it["text"], str) and len(it["text"]) <= 500
              and it.get("tone", "accent") in CARD_TEXT_TONES)
    elif kind == "badge":
        ok = (set(it) <= {"kind", "text", "tone"} and "text" in it and isinstance(it["text"], str)
              and it.get("tone", "good") in CARD_BADGE_TONES)
    elif kind == "divider":
        ok = set(it) == {"kind"}
    else:
        ok = False
    if not ok:
        fail(where, "%s 항목이 text(role·text·tone?)·badge(text·tone?)·divider 모양이 아니다: %r" % (tag, it))


def check_customer_shapes(where, node):
    """10단계: Project.customer_channel·Topic.origin·Message.card 모양과 Topic.dev_link·Topic.waiting_on·Member.reply_count 모양(5절).
    Project·Member·Topic·Message로 보이는 객체마다 검사한다."""
    if isinstance(node, dict):
        if "profile" in node and "joined_at" in node:
            check_member_reply_count(where, node)
        if "workspace_path" in node and "lead_profile" in node and "members" in node:
            if "customer_channel" not in node:
                fail(where, "Project(id=%r)에 customer_channel 키가 없다" % node.get("id"))
            else:
                members = {m.get("profile") for m in node["members"] if isinstance(m, dict)} \
                    if isinstance(node["members"], list) else None
                check_customer_channel_value(where, node["customer_channel"], members)
                cc = node["customer_channel"]
                if isinstance(cc, dict) and isinstance(cc.get("connected_at"), str) \
                        and isinstance(node.get("created_at"), str) and TS_FORMAT.match(cc["connected_at"]) \
                        and TS_FORMAT.match(node["created_at"]) and cc["connected_at"] < node["created_at"]:
                    fail(where, "Project(id=%r)의 customer_channel.connected_at이 created_at보다 앞선다" % node.get("id"))
        if "flight_code" in node and "default_recipient" in node:
            if "origin" not in node:
                fail(where, "Topic(id=%r)에 origin 키가 없다" % node.get("id"))
            else:
                check_topic_origin_value(where, node["origin"], node.get("id"))
            if "dev_link" not in node:
                fail(where, "Topic(id=%r)에 dev_link 키가 없다" % node.get("id"))
            else:
                check_topic_dev_link_value(where, node["dev_link"], node.get("id"))
            if "waiting_on" in node:
                check_topic_waiting_on_value(where, node["waiting_on"], node.get("id"))
        if "seq" in node and "author_kind" in node:
            if "card" not in node:
                fail(where, "Message(id=%r)에 card 키가 없다" % node.get("id"))
            else:
                card, mid = node["card"], node.get("id")
                if card is not None:
                    check_card_board(where, mid, card)
                    if not (node.get("author_kind") == "agent" and node.get("delivery_id") is None
                            and node.get("state") == "completed"):
                        fail(where, "Message(id=%r): card가 있는 메시지는 전달 없는 완료된 직원 메시지여야 한다" % mid)
                    if isinstance(card, dict) and node.get("text") != card.get("markdown"):
                        fail(where, "Message(id=%r): card가 있으면 text가 card.markdown과 같아야 한다" % mid)
                elif node.get("text") == CUSTOMER_UNREADABLE_TEXT:
                    if not (node.get("author_kind") == "agent" and node.get("delivery_id") is None):
                        fail(where, "Message(id=%r): '카드를 읽지 못했어요' 메시지는 전달 없는 직원 메시지여야 한다" % mid)
        for v in node.values():
            check_customer_shapes(where, v)
    elif isinstance(node, list):
        for v in node:
            check_customer_shapes(where, v)


def collect_connected_at(node, found):
    """(프로젝트 id, 연결 프로필) -> 예시에 나온 connected_at 값 집합."""
    if isinstance(node, dict):
        cc = node.get("customer_channel")
        if "workspace_path" in node and isinstance(cc, dict) and isinstance(cc.get("connected_at"), str):
            found.setdefault((node.get("id"), cc.get("profile")), set()).add(cc["connected_at"])
        for v in node.values():
            collect_connected_at(v, found)
    elif isinstance(node, list):
        for v in node:
            collect_connected_at(v, found)


def check_connected_at_consistency(examples):
    """보완 1: 같은 프로젝트·같은 프로필의 예시는 connected_at이 모두 같다(같은 프로필로 다시 PUT해도 바뀌지 않는다)."""
    found = {}
    for rel, d in examples.items():
        if isinstance(d, dict) and rel.startswith("plugin/"):
            per = {}
            collect_connected_at(d, per)
            for k, vals in per.items():
                found.setdefault(k, {})[rel] = vals
    for (pid, prof), by_file in found.items():
        allvals = set().union(*by_file.values())
        if len(allvals) > 1:
            fail("%s/%s" % (EXAMPLES_REL, sorted(by_file)[0]),
                 "프로젝트 %r·프로필 %r의 connected_at이 예시마다 다르다(%s): 같은 프로필의 재PUT은 값을 바꾸지 않는다"
                 % (pid, prof, ", ".join(sorted(by_file))))


def check_customer_event(where, d):
    """10단계 이벤트 변형: 새 고객 주제의 topic.updated, 가져온 메시지의 message.created."""
    ev, data = d.get("event"), d.get("data")
    if not isinstance(data, dict):
        return
    if ev == "topic.updated":
        topic = data.get("topic")
        if isinstance(topic, dict) and topic.get("origin") is not None and data.get("reason") == "created":
            if data.get("previous_status") is not None or data.get("takeoff") is not False:
                fail(where, "새 고객 주제 topic.updated는 previous_status null·takeoff false여야 한다")
            if topic.get("last_message_at") is not None:
                fail(where, "새 고객 주제를 만들 때의 topic.last_message_at은 null이어야 한다")
            if not (isinstance(topic.get("agents"), list) and len(topic["agents"]) == 1):
                fail(where, "새 고객 주제의 agents는 미리 묶인 연결 프로필 하나여야 한다")
    elif ev == "message.created":
        msg = data.get("message")
        if isinstance(msg, dict) and msg.get("card") is not None and data.get("deliveries") != []:
            fail(where, "가져온 카드 메시지의 message.created는 deliveries가 빈 배열이어야 한다")


CUSTOMER_PATH = re.compile(r"/projects/([^/]+)/customer-channel")


def check_customer_channel_route(where, d):
    """10단계: PUT·DELETE /projects/{id}/customer-channel 요청·응답·오류(계약 6절)."""
    path, method = d.get("path"), d.get("method")
    if not isinstance(path, str):
        return
    base = path[len(MOUNT_PREFIX):] if path.startswith(MOUNT_PREFIX) else path
    m = CUSTOMER_PATH.fullmatch(base)
    if not m or method not in ("PUT", "DELETE"):
        return
    pid = m.group(1)
    st, resp = d.get("status"), d.get("response")
    req = d.get("request")
    body = req.get("body") if isinstance(req, dict) else None
    code = None
    err = resp.get("error") if isinstance(resp, dict) else None
    if isinstance(err, dict):
        code = err.get("code")
    details = err.get("details") if isinstance(err, dict) else None
    if method == "DELETE" and body is not None:
        fail(where, "DELETE customer-channel 요청에 본문이 있다")
    if method == "PUT" and code != "invalid_request":
        if not (isinstance(body, dict) and set(body) == {"profile", "sources"}):
            fail(where, "PUT customer-channel 요청 본문이 {profile, sources}가 아니다")
            body = None
    if not is_int(st):
        return
    if 200 <= st <= 299:
        if st != 200:
            fail(where, "customer-channel 성공 상태가 200이 아니다(첫 연결도 200)")
        if not (isinstance(resp, dict) and resp.get("id") == pid and "customer_channel" in resp):
            fail(where, "customer-channel 성공 응답이 그 프로젝트의 Project가 아니다")
            return
        cc = resp["customer_channel"]
        if method == "DELETE":
            if cc is not None:
                fail(where, "DELETE 성공 응답의 customer_channel이 null이 아니다")
        elif isinstance(body, dict):
            want = list(dict.fromkeys(body["sources"])) if isinstance(body["sources"], list) else None
            if not (isinstance(cc, dict) and cc.get("profile") == body["profile"] and cc.get("sources") == want):
                fail(where, "PUT 성공 응답의 customer_channel이 요청한 {profile, sources}(중복 제거)와 다르다")
        return
    allowed = {400: ("invalid_request", "invalid_value"), 404: ("project_not_found",),
               422: ("not_a_member",), 409: ("customer_channel_in_use",)}
    if method == "DELETE":
        allowed = {404: ("project_not_found",)}
    if code not in allowed.get(st, ()):
        fail(where, "customer-channel 오류 (%s, %s)가 계약 6절·12절에 없다" % (st, code))
        return
    if code == "invalid_value" and not (isinstance(details, dict) and details.get("field") == "sources"):
        fail(where, "customer-channel invalid_value의 details.field가 sources가 아니다")
    if code == "project_not_found" and not (isinstance(details, dict) and details.get("project_id") == pid):
        fail(where, "project_not_found의 details.project_id가 경로의 프로젝트와 다르다")
    if code == "not_a_member" and not (isinstance(details, dict) and isinstance(details.get("profiles"), list)
                                      and isinstance(body, dict) and body.get("profile") in details["profiles"]):
        fail(where, "not_a_member의 details.profiles에 요청한 profile이 없다")
    if code == "customer_channel_in_use" and not (
            isinstance(details, dict) and isinstance(body, dict) and details.get("profile") == body.get("profile")
            and isinstance(details.get("project_id"), str) and details["project_id"] != pid):
        fail(where, "customer_channel_in_use의 details가 {profile(요청값), project_id(다른 프로젝트)}가 아니다")


HERMES_STATUS_VALUES = ("ok", "incompatible", "unknown")


def check_health_schema(where, d):
    """/health 성공 예시: schema_version은 4(답 평가 이행), hermes는 {status, version, missing}(hejo-v1-5, 계약 6절)."""
    path, st, resp = d.get("path"), d.get("status"), d.get("response")
    if d.get("method") == "GET" and path == MOUNT_PREFIX + "/health" and is_int(st) and 200 <= st <= 299:
        if not (isinstance(resp, dict) and resp.get("schema_version") == 4):
            fail(where, "/health 성공 예시의 schema_version이 4가 아니다")
        hermes = resp.get("hermes") if isinstance(resp, dict) else None
        if not isinstance(hermes, dict) or set(hermes) != {"status", "version", "missing"}:
            fail(where, "/health 성공 예시의 hermes가 {status, version, missing} 객체가 아니다")
            return
        if hermes["status"] not in HERMES_STATUS_VALUES:
            fail(where, "/health의 hermes.status가 ok·incompatible·unknown 중 하나가 아니다")
        if hermes["version"] is not None and not (isinstance(hermes["version"], str) and hermes["version"]):
            fail(where, "/health의 hermes.version이 비지 않은 문자열이나 null이 아니다")
        missing = hermes["missing"]
        if not (isinstance(missing, list) and all(isinstance(m, str) and m for m in missing)):
            fail(where, "/health의 hermes.missing이 문자열 목록이 아니다")
        elif hermes["status"] == "incompatible" and not missing:
            fail(where, "/health의 hermes.status가 incompatible인데 missing이 비었다")


def check_no_loopback_token(where, d):
    """hejo-v1-5: 루프백 접속(세션 토큰 헤더)은 계약에서 없어졌다(1.2절). 예시 요청은 로그인 쿠키만 쓴다."""
    request = d.get("request") if isinstance(d, dict) else None
    headers = request.get("headers") if isinstance(request, dict) else None
    if isinstance(headers, dict) and any(str(k).lower() == "x-hermes-session-token" for k in headers):
        fail(where, "예시 요청에 루프백 세션 토큰 헤더(X-Hermes-Session-Token)가 있다")


def contract_error_codes(lines):
    """계약 12절 오류 코드 표 첫 칸의 백틱 코드 집합. 표를 못 찾으면 None."""
    start = next((i for i, ln in enumerate(lines) if ln.startswith("## 12.")), None)
    if start is None:
        return None
    codes = set()
    for ln in lines[start + 1:]:
        if ln.startswith("## "):
            break
        if ln.startswith("| `"):
            first = ln.split("|")[1]
            codes.update(re.findall(r"`([^`]+)`", first))
    return codes


def check_error_codes_listed(where, d, codes):
    """플러그인 http 오류 예시의 error.code는 계약 12절 표에 있어야 한다."""
    resp = d.get("response")
    err = resp.get("error") if isinstance(resp, dict) else None
    st = d.get("status")
    if isinstance(err, dict) and isinstance(err.get("code"), str) and is_int(st) and st >= 400:
        if err["code"] not in codes:
            fail(where, "오류 코드 %r가 계약 12절 오류 코드 표에 없다" % err["code"])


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
        fail(where, "이벤트가 계약 11절 11종 순서와 다르다: %s" % ", ".join(names))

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


FORMAT_CONTRACT_TERMS = ("format_guide_sent_at", "hejo_app:format", "[HEJO 서식 안내]", "FORMAT_GUIDE_MAX_LINES",
                         "### 9.4 ", "### 1.10 ", "### 1.11 ")


def check_format_contract_terms(lines):
    """10단계 추가 7: 첫 전달 서식 안내(9.4절)·공용 서식 스킬(1.10절)·렌더링 지원 목록(1.11절)의 핵심 이름이 계약 본문에 있다."""
    text = "\n".join(lines)
    for term in FORMAT_CONTRACT_TERMS:
        if term not in text:
            fail(CONTRACT_REL, "10단계 추가 7의 핵심 이름이 계약에 없다: %s" % term)


def main():
    try:
        with open(CONTRACT, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
    except (OSError, UnicodeDecodeError) as exc:
        fail(CONTRACT_REL, "읽을 수 없다: %s" % exc)
        lines = None

    tables = {}
    if lines is not None:
        check_format_contract_terms(lines)
        for key in ("paths", "events", "files"):
            tables[key] = read_table(lines, key)

    if not os.path.isdir(EXAMPLES):
        fail(EXAMPLES_REL, "폴더가 없다")
    actual = actual_files() if os.path.isdir(EXAMPLES) else []
    if not actual:
        fail(EXAMPLES_REL, "예시 파일이 하나도 없다")

    listed = check_file_list(tables["files"], actual) if tables.get("files") else {}

    codes = contract_error_codes(lines) if lines is not None else None
    if lines is not None and not codes:
        fail(CONTRACT_REL, "12절 오류 코드 표를 읽지 못했다")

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
                w = "%s/%s" % (EXAMPLES_REL, rel)
                check_customer_shapes(w, examples[rel])
                if listed[rel][0] == "http":
                    check_stage7_shapes(w, examples[rel])
                    check_avatar_shape(w, examples[rel])
                    check_customer_channel_route(w, examples[rel])
                    check_health_schema(w, examples[rel])
                    check_no_loopback_token(w, examples[rel])
                    if rel.startswith("plugin/") and codes is not None and isinstance(examples[rel], dict):
                        check_error_codes_listed(w, examples[rel], codes)
                elif listed[rel][0] == "event" and isinstance(examples[rel], dict):
                    check_customer_event(w, examples[rel])
        elif ext == ".sse":
            if rel in listed and listed[rel][1] != "false":
                fail("%s/%s" % (EXAMPLES_REL, rel), "sse 파일의 unverified 칸이 false가 아니다")
            checked += 1
        # 그 밖의 확장자는 check_file_list가 이미 실패로 보고했다.

    check_connected_at_consistency(examples)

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
