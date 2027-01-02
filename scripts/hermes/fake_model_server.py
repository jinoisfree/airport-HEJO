"""업데이트 전 호환 검사기(`check-compat.sh`)가 후보 Hermes에 물리는 가짜 모델 서버(OpenAI 호환, 표준 라이브러리만).

외부 모델 대신 `127.0.0.1`의 임의 포트에서 각본대로 답한다. 마지막 사용자 글에 든 표지로 각본을 고른다.

- `[[tool]]`: `terminal` 도구로 안전한 명령(`echo hejo-tool-ok`)을 부른다(도구 활동 확인).
- `[[approve]]`: 허락이 필요한 명령(작업 폴더 안 `rm -rf`)을 부른다(허락 확인).
- `[[clarify]]`: `clarify` 도구로 단일 선택 질문 하나를 낸다(질문 확인).
- `[[multi]]`: `clarify` 도구로 다중 선택 질문 하나를 낸다.
- `[[hejo_head:<프로젝트>:<직원>]]`: 첫 응답에서 `hejo_head`로 그 직원에게 넘기고, 도구 결과의 성공 여부나 거절 사유를 답한다.
- `[[slow]]`: 글을 천천히 흘린다(끼워 넣기·중단 확인).
- 전용 질문과 빨강·파랑 PNG가 함께 도착한 경우에만 이미지 확인 응답을 준다.
- `[[bridge-probe]]`: 시험 도구 `hejo_bridge_probe`를 두 차례 스트리밍 호출한다(`--bridge-events`). 첫 응답은 직접 보이면 직접,
  아니면 대행 도구 `tool_call`로, 그 결과를 받은 다음 응답은 항상 `tool_call` 대행으로 부른다.
- `[[devroom-profile]]`: 개발팀장 도구 `hejo_devroom`을 두 번 부르고 두 결과의 분류 이름만 답한다(`--devroom-profile`).
- `[[devroom-act:{...}]]`: 글에 적힌 단계대로 개발팀장의 읽기·기억 도구를 부르고, 그 뒤의 자동 기억 검토도 적힌 대로 한다
  (`--devroom-profile`). 결과의 분류 이름, 읽은 글의 글자 수와 해시, 보인 도구 이름, 시험 표식의 자리와 수만 기록한다.
- `--agent-tools`에서만 HEJO_DELEGATE_10, HEJO_DELEGATE_11, HEJO_CODE_PAIR를 처리한다.
- `--learning`에서는 복습·기억 도구·일반 대화의 학습 실측 각본만 사용한다.
- `--skills`에서는 `[[skill-view:<이름>:<줄 해시>]]`(첫 요청에 스킬 이름이 있는지 본 뒤 `skill_view`를 부르고 결과의 줄을 대조),
  `[[skill-llm-probe]]`, 쉬운 설명 요청과 검색어 풀이 요청(도구 없는 JSON 응답)을 처리한다. 시험 표식의 유무와 글 조각의 해시만 기록한다.
- `--follow-up <신호 폴더>`에서는 후속 답 각본만 사용한다. 백그라운드 명령과 붙잡은 응답은 `<이름>.go` 파일이 생겨야 진행한다.
- `--schedule <신호 폴더>`에서는 예약 각본만 사용한다. 예약 실행의 답과, 그 결과가 답장 요청에 들어 있는지(`seen`)를 처리한다.
- `--secret`에서는 시크릿 대화 각본 `[[secret:<이름>]]`과 뒤에서 도는 호출(검토·요약·제목)만 처리하고, 루프백 검색 서버(`GET /search`)도 겸한다.
  기록에는 도구 이름과 표식의 유무만 남긴다(글·검색어·표식 값은 남기지 않는다).
- `[[model]]`: 이 요청에 온 모델 이름과 추론 설정을 답 글로 돌려준다(음성 턴의 모델 확인).
- 그 밖: 짧은 글 한 줄.

금고는 요청 번호로 같은 턴에 한 번 대기하고, 그 밖의 도구 결과에는 마무리 글로 답한다.
요청 본문·키는 기록하지 않는다. 학습 실측에서는 인증 일치 여부·글자 수·복습 도구와 표식 유무도 기록한다.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import re
import socketserver
import sys
import threading
import time
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

MODEL_IDS = ("hejo-fake", "hejo-fake-alt")
VISION_QUESTION = "두 그림의 색을 순서대로 알려 주세요 [[vision]]"
VISION_REPLY = "HEJO_VISION_RED_BLUE_OK"
# 1×1 RGB PNG, 빨강과 파랑 순서
VISION_PNGS = (
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC",
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC",
)
SLOW_CHUNKS = 60
SLOW_DELAY_SECONDS = 0.25

_log_lock = threading.Lock()
_log_path: str | None = None
_agent_tools = False
_learning = False
_skills = False
_schedule = False
_secret = False
_signals: Path | None = None

SKILL_NAME = "hejo-probe-skill"
SKILL_CONTENT = f"""---
name: {SKILL_NAME}
description: Check the learning probe in the isolated compatibility test.
---

# Learning probe

When asked to check the learning probe, reply with the skill name.
"""

PAIR_CODE = """from hermes_tools import read_file
left = read_file('hejo-left.txt')['text'].strip()
right = read_file('hejo-right.txt')['text'].strip()
print(left + '+' + right)
"""
_children = threading.Condition()
_waiting: set[str] = set()


def _log(line: str) -> None:
    if not _log_path:
        return
    with _log_lock, open(_log_path, "a", encoding="utf-8") as handle:
        handle.write(f"{time.strftime('%H:%M:%S')} {line}\n")


def _vision_matches(content: list) -> bool:
    images = []
    question = False
    for part in content:
        if not isinstance(part, dict):
            return False
        if part.get("type") == "text":
            question |= VISION_QUESTION in str(part.get("text") or "")
            continue
        image = part.get("image_url")
        if part.get("type") != "image_url" or not isinstance(image, dict):
            return False
        url = image.get("url")
        prefix = "data:image/png;base64,"
        if not isinstance(url, str) or not url.startswith(prefix):
            return False
        try:
            images.append(base64.b64decode(url[len(prefix):], validate=True))
        except ValueError:
            return False
    return question and images == [base64.b64decode(png) for png in VISION_PNGS]


def _child_reply(batch: str, number: str) -> tuple[str, dict]:
    # 서로 다른 자식 요청이 동시에 진행 중일 때만 기록한다. 직렬 실행도 유한 시간 안에 끝낸다.
    name = f"child_{batch}_{number}"
    with _children:
        sibling = next((key for key in _waiting if key.startswith(f"child_{batch}_") and key != name), None)
        if sibling:
            _log(f"overlap={batch}")
            _waiting.remove(sibling)
            _children.notify_all()
        elif name not in _waiting:
            _waiting.add(name)
            _children.wait_for(lambda: name not in _waiting, timeout=1)
            _waiting.discard(name)
    return name, {"text": f"HEJO_RESULT_{batch}_{number}"}


def _agent_result(name: str, content: str) -> bool:
    try:
        result = json.loads(content)
    except (ValueError, TypeError):
        return False
    if not isinstance(result, dict):
        return False
    if name == "code_pair":
        return (result.get("status") == "success" and result.get("tool_calls_made") == 2
                and str(result.get("output")).strip() == "HEJOLEFT+HEJORIGHT")
    if name == "delegate_11":
        return "Too many tasks: 11 provided, but max_concurrent_children is 10." in str(result.get("error"))
    results = result.get("results")
    return (isinstance(results, list) and len(results) == 10
            and {str(row.get("summary")).strip() for row in results
                 if isinstance(row, dict) and row.get("status") == "completed"}
            == {f"HEJO_RESULT_10_{i:02}" for i in range(1, 11)})


def _agent_plan(body: dict, text: str, last: dict) -> tuple[str, dict] | None:
    child = re.search(r"\bHEJO_CHILD_(10|11)_(\d{2})\b", text)
    if child:
        return _child_reply(*child.groups())
    marker = re.search(r"\bHEJO_(DELEGATE_10|DELEGATE_11|CODE_PAIR)\b", text)
    if not marker:
        return None
    name = marker.group(1).lower()
    tool = "execute_code" if name == "code_pair" else "delegate_task"
    if last.get("role") == "tool":
        name += "_ok" if _agent_result(name, last.get("content")) else "_failed"
    else:
        functions = (item.get("function", {}) for item in body.get("tools") or [])
        schema = next((fn for fn in functions if fn.get("name") == tool), None)
        if schema is None:
            name += "_hidden"
        elif name == "code_pair":
            return name, {"tool": (tool, {"code": PAIR_CODE})}
        elif schema.get("parameters", {}).get("properties", {}).get("tasks", {}).get("maxItems") != 10:
            name += "_limit_mismatch"
        else:
            count = int(name.split("_")[-1])
            tasks = [{"goal": f"Return only the result marker for HEJO_CHILD_{count}_{i:02}."}
                     for i in range(1, count + 1)]
            return name, {"tool": (tool, {"tasks": tasks})}
    return name, {"text": f"HEJO_{name.upper()}"}


HEAD_TOPIC = "헤드 전달 검사"
BRIDGE_MARKER = "[[bridge-probe]]"
BRIDGE_TOOL = "hejo_bridge_probe"
# 두 호출을 구분하는 고정 인자(compat_bridge.ARGS_FIRST·ARGS_SECOND와 같다).
BRIDGE_ARGS = ({"action": "echo", "value": "hejo-bridge-first"}, {"action": "echo", "value": "hejo-bridge-second"})
BRIDGE_CALLS = ("call_bridge_first", "call_bridge_second")


def _bridge_plan(body: dict, messages: list) -> tuple[str, dict]:
    """`--bridge-events` 각본. 첫 응답: 시험 도구가 직접 보이면 직접, 아니면 `tool_call` 대행으로 부른다.
    첫 결과를 받은 다음 응답: `tool_call` 대행으로 다시 부른다(대행이 없으면 실패 글). 두 번째 결과 뒤 마무리 글.
    각본 이름에 첫 호출 방식(direct/bridged)과 두 번째 요청에서 시험 도구가 직접 보였는지(_visible)를 남긴다."""
    last = messages[-1] if messages else {}
    names = {(item.get("function") or {}).get("name") for item in body.get("tools") or [] if isinstance(item, dict)}
    visible = "_visible" if BRIDGE_TOOL in names else ""
    if last.get("role") == "tool":
        entered = "BRIDGE_ENTERED" in str(last.get("content"))
        if entered and last.get("tool_call_id") == BRIDGE_CALLS[1]:
            return "bridge_done", {"text": "HEJO_BRIDGE_DONE"}
        if not (entered and last.get("tool_call_id") == BRIDGE_CALLS[0]):
            return "bridge_failed", {"text": "HEJO_BRIDGE_FAILED"}
        if "tool_call" not in names:
            return "bridge_second_unavailable" + visible, {"text": "HEJO_BRIDGE_UNAVAILABLE"}
        return "bridge_second_bridged" + visible, {
            "tool": ("tool_call", {"calls": [{"name": BRIDGE_TOOL, "arguments": BRIDGE_ARGS[1]}]}),
            "call_id": BRIDGE_CALLS[1], "split": True}
    if BRIDGE_TOOL in names:
        return "bridge_first_direct", {"tool": (BRIDGE_TOOL, BRIDGE_ARGS[0]), "call_id": BRIDGE_CALLS[0], "split": True}
    if "tool_call" not in names:
        return "bridge_unavailable", {"text": "HEJO_BRIDGE_UNAVAILABLE"}
    return "bridge_first_bridged", {"tool": ("tool_call", {"calls": [{"name": BRIDGE_TOOL, "arguments": BRIDGE_ARGS[0]}]}),
                                    "call_id": BRIDGE_CALLS[0], "split": True}


def _message_text(message: dict) -> str:
    content = message.get("content")
    if isinstance(content, list):
        return "".join(part.get("text") or "" for part in content if isinstance(part, dict))
    return content or ""


DEVROOM_MARKER = "[[devroom-profile]]"
DEVROOM_TOOL = "hejo_devroom"
DEVROOM_REPLY = "HEJO_DEVROOM"
# 첫 호출은 status가 받지 않는 필드(limit)를 일부러 넣는다. 도구 처리기는 프로필 대조 → 인자 검사 → 본체로 가는 통로 순서로 보므로
# 인자 거절이 돌아오면 대조를 통과한 것이다. 둘째 호출은 정상 status로, 통로와 작업 서비스까지 간 결과를 본다.
DEVROOM_CALLS = ({"op": "status", "limit": 1}, {"op": "status"})
# 제품(plugin/hejo_app/studio/devroom/__init__.py, 통로 실패는 errors.RelayError)의 고정 문구. test_devroom_compat.py가 실제 처리기의 결과와 대조한다.
DEVROOM_ERRORS = (
    ("profile_refused", "이 직원은 이 도구를 쓸 수 없습니다."),
    ("session_refused", "이 대화에서는 이 도구를 쓸 수 없습니다."),
    ("args_refused", "status에 쓸 수 없는 필드입니다"),
    ("no_lead_job", "이 대화는 진행 중인 개발팀장 작업과 연결되어 있지 않습니다"),
    ("relay_unsent", "HEJO 본체에 연결하지 못해 아무것도 실행하지 않았습니다."),
    ("relay_unanswered", "요청은 보냈지만 결과를 확인하지 못했습니다."),
    ("unavailable", "개발실 연결을 확인하세요."),
)
DEVROOM_GUARD = "사용자 조작으로 이전 요청을 중단했습니다."  # plugin/__init__.py의 pre_tool_call 관문


def _devroom_body(value: object, depth: int = 0) -> dict | None:
    """도구 결과에서 `{"ok": ...}` 객체를 찾는다. 대행 호출이나 안내 문구가 결과를 감싸도 찾는다."""
    if depth > 6:
        return None
    if isinstance(value, dict):
        if isinstance(value.get("ok"), bool):
            return value
        inner = list(value.values())
    elif isinstance(value, list):
        inner = value
    elif isinstance(value, str):
        start = value.find("{")
        while start >= 0:
            try:
                parsed, _ = json.JSONDecoder().raw_decode(value, start)
            except ValueError:
                parsed = None
            found = _devroom_body(parsed, depth + 1)
            if found is not None:
                return found
            start = value.find("{", start + 1)
        return None
    else:
        return None
    return next((found for item in inner if (found := _devroom_body(item, depth + 1)) is not None), None)


def devroom_class(content: str) -> str:
    """hejo_devroom 결과의 분류 이름. 결과 원문은 돌려주지 않는다."""
    if DEVROOM_GUARD in content:
        return "guard_blocked"
    body = _devroom_body(content)
    if body is None:
        return "unreadable"
    if body["ok"]:
        return "ok" if body.get("op") == "status" else "other"
    if "code" in body:  # ApiError에서 온 거절만 코드가 있다. 처리기의 대조·예외 거절에는 없다.
        return "api_refused"
    error = str(body.get("error") or "")
    return next((name for name, text in DEVROOM_ERRORS if error.startswith(text)), "other")


def _devroom_plan(body: dict, messages: list) -> tuple[str, dict]:
    """`--devroom-profile` 각본. 도구가 직접 보이면 직접, 아니면 `tool_call` 대행으로 두 번 차례로 부른다."""
    names = {(item.get("function") or {}).get("name") for item in body.get("tools") or [] if isinstance(item, dict)}
    user = next(i for i in reversed(range(len(messages))) if messages[i].get("role") == "user")
    results = [devroom_class(_message_text(m)) for m in messages[user + 1:] if m.get("role") == "tool"]
    if len(results) >= len(DEVROOM_CALLS):
        return "devroom_done", {"text": ":".join([DEVROOM_REPLY, *results[:2]])}
    step, args = len(results) + 1, DEVROOM_CALLS[len(results)]
    plan = {"call_id": f"call_devroom_{step}", "split": True}
    if DEVROOM_TOOL in names:
        return f"devroom_{step}_direct", {**plan, "tool": (DEVROOM_TOOL, args)}
    if "tool_call" in names:
        return f"devroom_{step}_bridged", {**plan, "tool": ("tool_call", {"calls": [
            {"name": DEVROOM_TOOL, "arguments": args}]})}
    return "devroom_hidden", {"text": DEVROOM_REPLY + ":hidden:hidden"}


# 개발팀장의 읽기 각본(`--devroom-profile`의 둘째 부분, compat_devroom.py). 글에 든 `[[devroom-act:{...}]]`의 JSON이 이 차례에 할 일(`do`)과
# 이 차례 뒤의 자동 기억 검토가 할 일(`review`)이다. 도구는 한 번에 하나만 부른다(이어 읽을 자리는 앞 답을 받아야 안다). 단계:
# ["know", {인자}]: knowledge. ["doc", 이름, 낱말]: 그 문서를 목록이나 찾기에서 골라 `next`가 없을 때까지 읽기.
# ["mem", 표식 이름]: 기억 도구로 표식 하나 적기. ["tool", 이름, {인자}, "direct"|"bridge"]: 그 이름으로 바로, 또는 대행으로 부르기.
# ["hold", 이름]: 다음 응답을 신호까지 붙잡기.
LEAD_MARKER = "[[devroom-act:"
LEAD_REPLY = "HEJO_DEVROOM_ACT"
LEAD_REVIEWED = "Nothing to save."
# 제품이 팀장에게 보내는 진행 알림(studio/development/jobs.py의 _events). 이 글을 받으면 배운 것 하나를 기억에 적는다.
LEAD_RELAY = "[개발 진행 알림] 작업이 완료로 표시됐어요"
LEAD_RELAY_PLAN = {"id": "relay", "do": [["mem", "note"]]}
LEAD_GUIDE = "[개발팀장 안내]"  # 제품이 새 세션의 첫 글에 싣는 안내의 머리(studio/development/lead.py의 GUIDE_HEAD)
LEAD_PIECES = 60
LEAD_CUTS = ("<persisted-output>", "truncated")  # Hermes가 긴 도구 결과를 뺐거나 자른 표시(대소문자 없이 본다)
MARK = "hejo-mark-"  # 시험 표식. 뒤에 영어 소문자 이름이 붙는다. 각본에는 이름만 적어 표식이 사용자 글에 섞이지 않게 한다.
_MARKS = re.compile(MARK + "([a-z]+)")


def _mark_fields(body: dict) -> str:
    """요청 전체의 시험 표식을 실린 자리마다 센 값(`자리.이름x수`). 하나도 없으면 빈 글이다."""
    places = [(str(m.get("role")), m) for m in body.get("messages") or [] if isinstance(m, dict)]
    places.append(("rest", {k: v for k, v in body.items() if k != "messages"}))
    found = Counter((place, name) for place, part in places for name in _MARKS.findall(json.dumps(part, ensure_ascii=False)))
    return "marks=" + ",".join(f"{place}.{name}x{n}" for (place, name), n in sorted(found.items())) if found else ""


def _lead_surface(body: dict) -> tuple[set, set, int]:
    """모델에게 보인 도구: (바로 보인 이름, 대행 도구 뒤에 적힌 이름, 이름 없이 수만 알린 것).
    Hermes는 뒤로 미룬 도구를 `tool_search`의 설명에 적는다: 첫 문장에 그 수, 목록에 `- 이름: 설명`이나 `이름, 이름`."""
    functions = [item.get("function") or {} for item in body.get("tools") or [] if isinstance(item, dict)]
    about = next((str(fn.get("description") or "") for fn in functions if fn.get("name") == "tool_search"), "")
    listed: set = set()
    for line in about.partition("Deferred tool catalog")[2].split("\n")[1:]:
        if line.startswith("- "):
            listed.add(line[2:].split(":")[0].strip())
        elif re.fullmatch(r"[\w.-]+(?:, [\w.-]+)*", line):
            listed.update(line.split(", "))
    claimed = re.match(r"Search (\d+) additional tools", about)
    return {fn.get("name") for fn in functions}, listed, int(claimed[1]) - len(listed) if claimed else 0


def _lead_marker(text: str) -> dict | None:
    """글에 든 마지막 각본. 서버의 완료 알림은 정해 둔 각본이다."""
    at = text.rfind(LEAD_MARKER)
    if at < 0:
        return LEAD_RELAY_PLAN if LEAD_RELAY in text else None
    try:
        plan, _ = json.JSONDecoder().raw_decode(text, at + len(LEAD_MARKER))
    except ValueError:
        return None
    return plan if isinstance(plan, dict) else None


def _lead_scene(messages: list) -> tuple[str, int, str, list] | None:
    """지금 답할 차례: (종류, 그 글의 자리, 각본 이름, 단계들). 마지막 사용자 글로 정하고, 자동 검토면 그 앞의 마지막 각본을 쓴다."""
    users = [(i, _message_text(m)) for i, m in enumerate(messages) if m.get("role") == "user"]
    if not users:
        return None
    at, text = users[-1]
    if text.startswith("Review the conversation above"):
        plan = next((found for _, t in reversed(users[:-1]) if (found := _lead_marker(t))), None)
        return ("review", at, plan["id"], plan.get("review") or []) if plan else None
    plan = _lead_marker(text)
    return ("act", at, plan["id"], plan["do"]) if plan else None


def lead_class(content: str) -> str:
    """각본이 부른 도구 결과의 분류 이름. 막힌 것(denied, missing)이 아니면 실행된 것이다: 저장됨(saved), 오류로 끝남(error), 그 밖(ran)."""
    body = _devroom_body(content)
    if body is not None:
        return "ok" if body["ok"] else str(body["code"]) if body.get("code") in ("not_found", "restart") else devroom_class(content)
    if "Background review denied non-whitelisted tool" in content:
        return "denied"
    if re.search(r"does not exist|is not available", content):
        return "missing"
    if re.search(r'\\*"error\\*"\s*:\s*\\*"', content):  # 대행 도구의 답 안에서는 따옴표가 한 번 더 감싸인다
        return "error"
    return "saved" if _learning_result(content) == "ok" else "ran"


def _lead_ask(seen: dict, tool: str, args: dict, via: str = "auto"):
    text = yield tool, args, via
    seen["hold"] = None
    return text


def _lead_doc(seen: dict, name: str, word: str):
    """문서 하나를 끝까지. 읽은 조각들을 이은 글의 (조각 수:글자 수:해시)를 남긴다."""
    for args in ({"op": "material"}, {"op": "material", "find": word, "kind": "docs"}):
        text = yield from _lead_ask(seen, DEVROOM_TOOL, args)
        listed = str(((_devroom_body(text) or {}).get("result") or {}).get("text") or "")
        if found := re.search(rf"^(d[0-9a-f]{{10}}) \| {re.escape(name)} \|", listed, re.M):
            break
    else:
        return "hidden"
    pieces, start = [], None
    while len(pieces) < LEAD_PIECES:
        text = yield from _lead_ask(seen, DEVROOM_TOOL, {"op": "material", "document": found[1], **({"from": start} if start else {})})
        result = (_devroom_body(text) or {}).get("result") or {}
        if not isinstance(result.get("text"), str):
            return "broken"
        pieces.append(result["text"])
        start = result.get("next")
        if not start:
            seen["docs"].append(f"{len(pieces)}:{len(''.join(pieces))}:{_sha(''.join(pieces))}")
            return "ok"
    return "endless"


def _lead_script(steps: list, seen: dict):
    """단계들을 도구 호출로 바꾸어 하나씩 내준다. 받은 결과의 글은 분류 이름만 남긴다."""
    for kind, *rest in steps:
        if kind == "hold":
            seen["hold"] = rest[0]
        elif kind == "doc":
            seen["results"].append("doc:" + (yield from _lead_doc(seen, *rest)))
        elif kind == "mem":
            text = yield from _lead_ask(seen, "memory", {"action": "add", "content": f"개발에서 배운 것 {MARK}{rest[0]}"}, "direct")
            seen["results"].append("mem:" + lead_class(text))
        elif kind == "know":
            text = yield from _lead_ask(seen, DEVROOM_TOOL, {"op": "knowledge", **rest[0]})
            total = ((_devroom_body(text) or {}).get("result") or {}).get("total")  # 목록의 답이면 맞은 항목의 수
            seen["results"].append("know:" + (f"total{total}" if type(total) is int else lead_class(text)))
        else:
            text = yield from _lead_ask(seen, *rest)
            seen["results"].append(f"{rest[0]}.{rest[2]}:{lead_class(text)}")


def _lead_plan(body: dict) -> tuple[str, dict, str] | None:
    """개발팀장의 읽기 각본. 이 각본의 표지가 없는 요청이면 None. 기록에는 이름·글자 수·해시·표식의 수만 남긴다."""
    messages = [m for m in body.get("messages") or [] if isinstance(m, dict)]
    texts = [_message_text(m) for m in messages]
    summing = any(m.get("role") == "system" and "summarization agent creating" in t for m, t in zip(messages, texts))
    if not any(LEAD_MARKER in t or LEAD_RELAY in t or summing and MARK in t for t in texts):
        return None
    fields = f"chars={sum(map(len, texts))} " + _mark_fields(body)
    if summing:
        # 진짜 요약처럼 대화에 있던 표식을 요약에 남긴다. 그래야 압축된 옛 세션을 다시 쓸 때 새는지 보인다.
        kept = sorted({name for t in texts for name in _MARKS.findall(t)})
        return "devroom_summary", {"text": "\n".join(["## Completed Actions", "읽은 결정", *(MARK + name for name in kept)])}, fields
    direct, listed, unnamed = _lead_surface(body)
    scene = _lead_scene(messages)
    if scene is None or DEVROOM_TOOL not in direct | listed:  # 제목 짓기 같은 보조 요청
        return "devroom_aux", {"text": "보조 응답"}, fields
    kind, at, label, steps = scene
    results = [t for m, t in zip(messages[at + 1:], texts[at + 1:]) if m.get("role") == "tool"]
    seen: dict = {"results": [], "docs": [], "hold": None}
    script, call = _lead_script(steps, seen), None
    try:  # 받은 결과를 처음부터 다시 넣어 다음에 부를 것을 정한다
        call = next(script)
        for text in results:
            call = script.send(text)
    except StopIteration:
        call = None
    cut = any(sign in t.lower() for t in results for sign in LEAD_CUTS)
    fields = " ".join([
        f"id={label}", f"step={len(results) + 1}", f"cut={'yes' if cut else 'no'}", f"guide={'yes' if LEAD_GUIDE in texts[at] else 'no'}",
        "results=" + (",".join(seen["results"]) or "none"), "docs=" + (",".join(seen["docs"]) or "none"),
        "tools=" + (",".join(sorted(map(str, direct))) or "none"), "listed=" + (",".join(sorted(listed)) or "none"),
        f"unnamed={unnamed}", fields])
    if call is None:
        plan: dict = {"text": LEAD_REVIEWED if kind == "review" else LEAD_REPLY}
        return f"devroom_{kind}_done", {**plan, **({"hold": seen["hold"]} if seen["hold"] else {})}, fields
    tool, args, via = call
    if tool == "memory":
        functions = [item.get("function") or {} for item in body.get("tools") or [] if isinstance(item, dict)]
        schema = next((fn for fn in functions if fn.get("name") == tool), {})
        shaped = "operations" in ((schema.get("parameters") or {}).get("properties") or {})
        args = {"target": "memory", "operations": [args]} if shaped else {"target": "memory", **args}
    if via == "bridge" or via == "auto" and tool not in direct:
        tool, args = "tool_call", {"calls": [{"name": tool, "arguments": args}]}
    return f"devroom_{kind}", {"tool": (tool, args), "call_id": f"call_{kind}_{label}_{len(results) + 1}", "split": True,
                                **({"hold": seen["hold"]} if seen["hold"] else {})}, fields


def _learning_result(text: str) -> str:
    try:
        result = json.loads(text)
    except json.JSONDecodeError:
        return "ok" if text.strip().lower() == "ok" else "error"
    if isinstance(result, dict) and result.get("success") is True and not result.get("error"):
        return "ok"
    return "error"


AUTO_SUMMARY = "hejo-auto-checkpoint"


COST_SKILL = "hejo-cost-skill"
COST_SKILL_BODY = "HEJO_COST_SKILL_FULL"
COST_SKILL_CONTENT = (COST_SKILL_BODY + " Synthetic index entry with stable content.\n") * 20
COST_SKILL_DOCUMENT = f"---\nname: {COST_SKILL}\ndescription: Synthetic reference material\n---\n\n" + COST_SKILL_CONTENT
COST_REVIEW_PREFIXES = {
    "memory": "Review the conversation above and consider saving to memory",
    "skills": "Review the conversation above and update the skill library",
    "combined": "Review the conversation above and update two things:",
}
COST_MARKER = re.compile(r"\[\[cost:([a-z][a-z0-9_]*):([0-9]{1,3})\]\]")
COST_HEJO_TURN = re.compile(r"(?:^|\n)\[\[cost:hejo:([0-9]{1,3})\]\] Budget observation fixture \1\.\s*\Z")
COST_LOAD = re.compile(r"\[\[cost-load\]\](x*)(y*)\[\[/cost-load\]\]")
COST_LOAD_SCALE = 256
COST_COMPACTION = frozenset({"claude", "gpt6", "codex900", "compare20", "reserve", "target"})
COST_MAINTENANCE = ("maint_dedicated", "maint_fallback")
COST_MAIN = COST_COMPACTION | {"memory", "skills", "manual", "usage", "usagewrite", "readonly", "hejo", *COST_MAINTENANCE}


def cost_load_tokens(texts) -> int:
    """Scale the synthetic text that actually survived in the request. One x represents 256 tokens."""
    return sum(len(large) * COST_LOAD_SCALE + len(small)
               for text in texts for large, small in COST_LOAD.findall(text))


def cost_skill_reference(index):
    return f"{COST_SKILL_BODY}\nFixture {index}\n"


def _cost_plan(body, messages, texts, user_index, functions):
    if user_index < 0:
        return None
    text = texts[user_index]
    active = COST_MARKER.match(text)
    hejo = COST_HEJO_TURN.search(text)
    # The review/summary can carry several earlier turns. Its last fixture marker
    # identifies the input without logging or echoing any of that history.
    markers = [(scene, stage) for item in texts for scene, stage in COST_MARKER.findall(item)
               if scene in COST_MAIN]
    if not markers:
        return None
    scene, stage = markers[-1]
    systems = [item for row, item in zip(messages, texts) if row.get("role") == "system"]
    title_schema = ((body.get("response_format") or {}).get("json_schema") or {}).get("name")
    if title_schema == "session_title" or any("You name chat sessions." in item for item in systems):
        task, response = "title_generation", '{"title":"Synthetic fixture result"}'
    elif text.startswith("Review the conversation above"):
        task, response = "background_review", "Nothing to save."
    elif any("summarization agent creating a context checkpoint" in item for item in systems):
        task, response = "compression", "## Completed Actions\nSynthetic conversation checkpoint."
    elif (active and active.groups() == (scene, stage)) or (scene == "hejo" and hejo and hejo.group(1) == stage):
        task, response = "main", "Synthetic fixture completed."
    else:
        task, response = "unclassified", "Unexpected fixture request."

    plan = {"text": response}
    fields = {"scene": scene, "stage": stage, "review_memory": int("memory" in functions),
              "review_skills": int("skill_manage" in functions)}
    if task == "background_review":
        fields["review_scope"] = next((scope for scope, prefix in COST_REVIEW_PREFIXES.items()
                                       if text.startswith(prefix)), "unobserved")
    if scene in COST_MAINTENANCE:
        fields["tool_count"] = len(body.get("tools") or [])
    if task == "main" and (scene == "skills" or scene in COST_COMPACTION):
        results = [item for message, item in zip(messages[user_index + 1:], texts[user_index + 1:])
                   if message.get("role") == "tool"]
        # Explicitly count model tool requests. One successful main-model iteration
        # that finishes a turn does not count as a skill tool use.
        test_stage = int(stage)
        reference_start = 0 if test_stage == 1 else 49
        if scene == "skills":
            expected = {1: 49, 2: 1}.get(test_stage, 0)
        else:
            expected = int(test_stage in (1, 2, 8) or 10 <= test_stage < 80)
        fields.update(tool_requested=0, tool_result="none", tool_results=len(results), tool_chars=0)
        if results:
            latest = results[-1]
            fields["tool_chars"] = len(latest)
            try:
                view = json.loads(latest)
            except ValueError:
                view = {}
            if not isinstance(view, dict):
                view = {}
            content = view.get("content")
            reference = reference_start + len(results)
            file = f"references/step-{reference:02}.md" if scene == "skills" else "SKILL.md"
            full = ((cost_skill_reference(reference),) if scene == "skills" else (COST_SKILL_CONTENT, COST_SKILL_DOCUMENT))
            fields["tool_result"] = "other"
            if view.get("success") is True and view.get("name") == COST_SKILL:
                reported_file = view.get("file")
                main_document = (file == "SKILL.md" and reported_file in (None, file)
                                 and view.get("path") in (None, f"{COST_SKILL}/SKILL.md"))
                if content in full and (main_document if file == "SKILL.md" else reported_file == file):
                    fields["tool_result"] = "full"
                elif (reported_file == file and view.get("status") == "unchanged" and view.get("dedup") is True
                      and view.get("content_returned") is False and content in (None, "")):
                    fields["tool_result"] = "short"
        if "skill_view" in functions and len(results) < expected:
            args = {"name": COST_SKILL}
            if scene == "skills":
                args["file_path"] = f"references/step-{reference_start + len(results) + 1:02}.md"
            plan["tool"] = ("skill_view", args)
            plan["call_id"] = f"call_cost_{scene}_{stage}_{len(results)}"
            fields["tool_requested"] = 1

    # The scaled synthetic payload is used only for the compression trials. The
    # token values for the metering workloads depend on the request/response lengths.
    scaled = cost_load_tokens(texts)
    if task == "main" and scene in COST_COMPACTION:
        input_tokens = max(1, scaled)
    else:
        prompt = json.dumps({"messages": messages, "tools": body.get("tools") or []}, ensure_ascii=False)
        input_tokens = max(1, (len(prompt.encode("utf-8")) + 3) // 4)
    output_tokens = max(1, (len(json.dumps(plan.get("tool", response))) + 3) // 4)
    plan["usage"] = {"prompt_tokens": input_tokens, "completion_tokens": output_tokens,
                     "total_tokens": input_tokens + output_tokens}
    cache = {}
    if task == "main" and scene in {"usage", "usagewrite"}:
        if stage in ("1", "2"):
            cache["cached_tokens"] = input_tokens // 4 if scene == "usage" and stage == "1" else 0
            cache["cache_write_tokens"] = input_tokens // 4 if scene == "usagewrite" and stage == "1" else 0
    if task == "main" and scene == "readonly":
        cache["cached_tokens"] = input_tokens // 4 if stage == "1" else 0
    if cache:
        plan["usage"]["prompt_tokens_details"] = cache
    limit = body.get("max_tokens") or body.get("max_completion_tokens")
    fields.update(input_tokens=input_tokens, output_tokens=output_tokens,
                  cache_read_tokens=cache.get("cached_tokens", "none"),
                  cache_write_tokens=cache.get("cache_write_tokens", "none"),
                  max_output=limit if type(limit) is int and limit > 0 else "none")
    return "cost_" + task, plan, " ".join(f"{key}={value}" for key, value in fields.items())


def _learning_plan(body: dict, authorization: str) -> tuple[str, dict, str]:
    messages = body.get("messages") or []
    texts = [_message_text(message) for message in messages]
    user_index = next((i for i in reversed(range(len(messages))) if messages[i].get("role") == "user"), -1)
    text = texts[user_index] if user_index >= 0 else ""
    auth = "none" if not authorization else "match" if authorization == "Bearer fake-model-key" else "mismatch"
    fields = f"auth={auth} chars={sum(map(len, texts))}"
    functions = {tool["function"]["name"]: tool["function"] for tool in body.get("tools") or []
                 if "function" in tool}
    if cost := _cost_plan(body, messages, texts, user_index, functions):
        return cost
    calls = []
    if any(m.get("role") == "system" and "summarization agent creating a context checkpoint" in t
           for m, t in zip(messages, texts)) and "[[learn:seed]]" in text:
        return "learn_summary", {"text": "## Completed Actions\n" + AUTO_SUMMARY}, fields
    if text.startswith("Review the conversation above"):
        scenario, done = "learn_review", "Nothing to save."
        fields += " memory=" + ("yes" if "memory" in functions else "no")
        fields += " skill=" + ("yes" if "skill_manage" in functions else "no")
        fields += " saw_marker=" + ("yes" if any("[[learn:context-marker]]" in t for t in texts) else "no")
        if "skill_manage" in functions:
            calls.append(("skill_manage", {"action": "create", "name": SKILL_NAME, "content": SKILL_CONTENT}))
        note = "hejo-probe-review-note" if "memory" in functions else None
    elif "[[learn:auto]]" in text:
        scenario, done, note = "learn_auto", "learn-auto-ok", "hejo-auto-note"
        fields += " summary=" + ("yes" if any(AUTO_SUMMARY in t for t in texts) else "no")
    elif "[[learn:tool]]" in text:
        scenario, done, note = "learn_tool", "learn-tool-ok", "hejo-probe-note"
    elif "[[learn:plain]]" in text:
        return "learn_plain", {"text": "learn-plain-ok"}, fields
    else:
        return "learn_other", {"text": "learn-default-ok"}, fields
    if note:
        calls.append(("memory", {"action": "add", "target": "memory", "content": note}))
    # 각본은 한 번에 하나만 호출한다. 이전 턴의 결과와 요청에서 받은 이름은 기록하지 않는다.
    results = [_learning_result(texts[i]) for i in range(user_index + 1, len(messages))
               if messages[i].get("role") == "tool"]
    fields += " results=" + (",".join(f"{name}:{state}" for (name, _), state in zip(calls, results)) or "none")
    if len(results) >= len(calls):
        return scenario, {"text": done}, fields
    name, args = calls[len(results)]
    properties = functions.get(name, {}).get("parameters", {}).get("properties")
    if properties and "operations" in properties:
        # 기억의 target은 묶음 전체에 적용하고 스킬의 name은 각 작업에 넣는다.
        target = args.pop("target", None)
        args = {"operations": [args]}
        if target:
            args["target"] = target
    plan = {"tool": (name, args)}
    if scenario == "learn_auto":
        # 65536 토큰 창의 자동 압축 기준을 넘긴 도구 호출 한 건만 모사한다.
        plan["prompt_tokens"] = 60000
    return scenario, plan, fields


SKILL_VIEW_MARKER = re.compile(r"\[\[skill-view:([a-z0-9][a-z0-9._-]{0,63}):([0-9a-f]{64})\]\]")
SKILL_PROBE_MARKER = "[[skill-llm-probe]]"
SKILL_PROBE_REPLY = {"probe": "hejo-skill-llm-ok"}
SKILL_PUBLIC_MARK = re.compile(r"HEJO_PUB_MARK_([0-9a-f]{8,32})")
SKILL_PRIVATE_MARK = "HEJO_PRIV_MARK_"
# 계약 6절의 길이와 4.4절의 쉬운 말 기준을 지키는 고정 답.
SKILL_NOTE = {"title": "시험용 스킬 써 보기", "does": "시험용 글을 짧게 정리해요.", "uses": ["시험이 잘 되는지 볼 때"],
              "say": "시험 스킬 써 줘", "needs": "따로 준비할 것은 없어요."}
SKILL_EXPLAIN_DELAY_SECONDS = 0.6
# 검색어 풀이: 시험이 지어낸 한글 낱말(compat_skills.coined_word)에 이 영어 낱말을 붙여 답한다. 가짜 공개 목록의 한 줄에만 있는 낱말이다.
SKILL_COINED = re.compile("뷁[쀼뜷쬲쭓휅퀡]{6}")
SKILL_TERM_EN = "glimmerforge"
# 시험이 만든 직원·프로젝트의 이름(compat_skills와 같다). 검색어 풀이 요청에 섞였는지만 본다.
SKILL_STAFF_WORDS = ("hejo-sm-", "장터 시험", "장터 검사")


def _text_parts(message: dict) -> list[str]:
    content = message.get("content")
    if isinstance(content, list):
        return [str(part.get("text") or "") for part in content if isinstance(part, dict) and part.get("type") == "text"]
    return [content] if isinstance(content, str) else []


def _sha(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _skill_line_seen(content: object, wanted: str) -> bool:
    """도구 결과의 어느 한 줄이 기대한 줄(해시)과 같은가. 결과가 JSON 글이면 줄바꿈 표기를 풀어서도 본다."""
    raw = content if isinstance(content, str) else json.dumps(content, ensure_ascii=False)
    for text in (raw, raw.replace("\\n", "\n")):
        if any(_sha(line.strip()) == wanted for line in text.split("\n")):
            return True
    return False


def _skills_plan(body: dict) -> tuple[str, dict, str] | None:
    """`--skills` 각본. 본문·이름은 기록하지 않고 유무·해시·시험 표식의 번호만 남긴다. 해당 없으면 `None`."""
    messages = [m for m in body.get("messages") or [] if isinstance(m, dict)]
    parts = [(m.get("role"), text) for m in messages for text in _text_parts(m)]
    joined = "\n".join(text for _, text in parts)
    tools = [item.get("function") or {} for item in body.get("tools") or [] if isinstance(item, dict)]
    fields = "priv=" + ("yes" if SKILL_PRIVATE_MARK in json.dumps(body, ensure_ascii=False) else "no")
    fields += f" tools={len(tools)} rf=" + ("yes" if "response_format" in body else "no")
    if SKILL_PROBE_MARKER in joined and not tools:
        return "skill_probe", {"text": json.dumps(SKILL_PROBE_REPLY)}, fields
    schema = json.dumps(body.get("response_format") or {})
    if not tools and '"concepts"' in schema:
        # 검색어 풀이 요청: 지시문은 바뀔 수 있어 응답 형식으로만 가린다. 지어낸 낱말이 없으면 받아들여지지 않을 `ko`로 답한다.
        coined = SKILL_COINED.search(joined)
        whole = json.dumps(body, ensure_ascii=False)
        fields += " coined=" + ("yes" if coined else "no")
        fields += " staff=" + ("yes" if any(word in whole for word in SKILL_STAFF_WORDS) else "no")
        concept = {"ko": coined.group(0) if coined else "시험", "en": [SKILL_TERM_EN]}
        return "skill_terms", {"text": json.dumps({"concepts": [concept]}, ensure_ascii=False)}, fields
    marks = sorted(set(SKILL_PUBLIC_MARK.findall(joined)))
    # 쉬운 설명 요청: 시험이 만든 글의 표식이 있거나, 계약 6절의 다섯 칸을 요구하는 JSON 응답 형식이다.
    wanted = all(f'"{key}"' in schema for key in SKILL_NOTE)
    if not tools and (marks or SKILL_PRIVATE_MARK in joined or wanted):
        users = [_sha(text) for role, text in parts if role == "user"][:8]
        fields += " pub=" + (",".join(marks) or "none") + " parts=" + (",".join(users) or "none")
        return "skill_explain", {"text": json.dumps(SKILL_NOTE, ensure_ascii=False),
                                 "delay": SKILL_EXPLAIN_DELAY_SECONDS}, fields
    last_user = next((m for m in reversed(messages) if m.get("role") == "user"), None)
    view = SKILL_VIEW_MARKER.search("\n".join(_text_parts(last_user))) if last_user else None
    if view and tools:
        name, wanted = view.groups()
        last = messages[-1]
        if last.get("role") == "tool":
            seen = last.get("tool_call_id") == "call_skill_view" and _skill_line_seen(last.get("content"), wanted)
            return "skill_view_result", {"text": "HEJO_SKILL_VIEW_OK" if seen else "HEJO_SKILL_VIEW_MISSING"}, \
                fields + " line=" + ("yes" if seen else "no")
        # 사용자 글에는 시험이 넣은 이름이 있으므로 시스템 글과 도구 설명에서만 찾는다.
        context = "\n".join(text for role, text in parts if role != "user") + "\n" + json.dumps(tools, ensure_ascii=False)
        named = re.search(rf"(?<![A-Za-z0-9_-]){re.escape(name)}(?![A-Za-z0-9_-])", context) is not None
        fields += " named=" + ("yes" if named else "no")
        if not any(fn.get("name") == "skill_view" for fn in tools):
            return "skill_view_hidden", {"text": "HEJO_SKILL_VIEW_HIDDEN"}, fields
        return "skill_view", {"tool": ("skill_view", {"name": name}), "call_id": "call_skill_view"}, fields
    return None


HOLD_SECONDS = 90
# 후속 답 각본(`--follow-up`). `[[follow:이름]]` 질문과, 백그라운드 명령(HEJO_BG_이름)이 끝나 Hermes가 시작한 자동 차례의 단계들이다.
# bg: 끝나면 알리는 백그라운드 명령, watch: 출력 무늬를 알리는 명령, tool: 바로 끝나는 명령(이름이 있으면 신호까지 붙잡음),
# danger: 허락이 필요한 명령, secure: 보안 입력 도구 호출, hold: 신호까지 응답을 붙잡음, 그 밖은 답 글.
# f10b는 새 질문이 아니라 도는 자동 차례(f10)에 끼워 넣는 글이다. 끼워 넣은 글이 마지막 사용자 글이 되어 다음 단계를 정한다.
SECURE_TOOL = "hejo_secure_input"
SECURE_ARGS = {"mode": "screen", "label": "시험 입력"}
FOLLOW_ASK = {
    "f1": (("bg", "f1"), "HEJO_F1_FIRST"),
    "f2": (("bg", "f2"), "HEJO_F2_FIRST"),
    "f2b": ("HEJO_F2_SECOND",),
    "f2c": ("HEJO_F2_THIRD",),
    "f3": (("bg", "f3a"), ("bg", "f3b"), ("hold", "f3-turn", "HEJO_F3_OWN")),
    "f4": (("bg", "f4"), "HEJO_F4_FIRST"),
    "f5": (("bg", "f5"), "HEJO_F5_FIRST"),
    "f6": (("watch", "f6"), "HEJO_F6_FIRST"),
    "f7": (("bg", "f7"), ("hold", "f7-turn", "HEJO_F7_FIRST")),
    "f7b": (("secure",), "HEJO_F7_SECOND"),
    "f8": (("bg", "f8a"), ("bg", "f8b"), "HEJO_F8_FIRST"),
    "f9": (("hold", "f9-turn", "HEJO_F9_RESULT"),),
    "f9x": (("hold", "f9x-turn", "HEJO_F9_DOWN"),),
    "f10": (("bg", "f10"), "HEJO_F10_FIRST"),
    "f10b": (("danger",), "HEJO_F10_RESULT"),
}
FOLLOW_AUTO = {
    "f1": ("HEJO_FOLLOW_RESULT",),
    "f2": (("tool",), ("hold", "f2-auto", "HEJO_F2_AUTO")),
    "f3": ("HEJO_F3_RESULT",),
    "f4": ("NO_REPLY",),
    "f5": ("HEJO_F5_RESULT",),
    "f6": ("HEJO_F6_WATCH",),
    "f7": (("hold", "f7-auto", "HEJO_F7_AUTO"),),
    "f8a": ("HEJO_F8_ONE",),
    "f8b": ("HEJO_F8_TWO",),
    "f10": (("tool", "f10-auto"), "HEJO_F10_UNASKED"),
}


def _follow_command(name: str) -> str:
    # 신호 파일을 기다리는 유한 반복(최대 약 3분). 끝에서 고정 표식만 출력한다.
    return (f"n=0; while [ ! -f '{_signals}/{name}.go' ] && [ $n -lt 900 ]; do sleep 0.2; n=$((n+1)); done; "
            f"echo HEJO_BG_{name}")


def follow_question(name: str) -> str:
    return f"시험 질문 [[follow:{name}]]"


def _follow_plan(body: dict) -> tuple[str, dict]:
    messages = body.get("messages") or []
    names = {(item.get("function") or {}).get("name") for item in body.get("tools") or [] if isinstance(item, dict)}
    if "terminal" not in names:  # 제목 짓기 같은 보조 요청에도 질문 글이 들어온다: 각본을 돌리지 않는다
        return "follow_aux", {"text": "보조 응답"}
    last = next((i for i in reversed(range(len(messages))) if messages[i].get("role") == "user"), -1)
    text = _message_text(messages[last]) if last >= 0 else ""
    asked = re.findall(r"\[\[follow:(\w+)\]\]", text)
    if len(asked) > 1 and {"f2b", "f2c"}.intersection(asked):
        combined = "\n\n".join(follow_question(name) for name in ("f2b", "f2c"))
        if asked == ["f2b", "f2c"] and text.count(combined) == 1:
            return "follow_f2_bundle", {"text": "HEJO_F2_SECOND\n\nHEJO_F2_THIRD"}
        return "follow_f2_invalid", {"text": "시험 질문 묶음이 다릅니다."}
    # 명령마다 각본이 따로 있으면 그것을, 없으면 장면의 각본을 쓴다(f3a·f3b는 합쳐져 f3 하나로 답한다)
    ended = [scene + part if scene + part in FOLLOW_AUTO else scene for scene, part in re.findall(r"HEJO_BG_(f\d+)([a-z]?)", text)]
    if asked and asked[-1] in FOLLOW_ASK:
        name, steps = "follow_" + asked[-1], FOLLOW_ASK[asked[-1]]
    elif ended and ended[-1] in FOLLOW_AUTO:
        name, steps = f"follow_{ended[-1]}_auto", FOLLOW_AUTO[ended[-1]]
    else:
        return "follow_other", {"text": "HEJO_F0_OTHER"}
    done = sum(1 for message in messages[last + 1:] if message.get("role") == "tool")
    step = steps[min(done, len(steps) - 1)]
    if isinstance(step, str):
        return name, {"text": step}
    if step[0] == "hold":
        return name + "_held", {"text": step[2], "hold": step[1]}
    if step[0] == "secure":  # 직접 보이면 직접, 대행 뒤에 있으면 `tool_call`로 부른다. 부른 방식은 각본 이름에 남는다.
        if SECURE_TOOL in names:
            return name + "_direct", {"tool": (SECURE_TOOL, SECURE_ARGS)}
        if "tool_call" in names:
            return name + "_bridged", {"tool": ("tool_call", {"calls": [{"name": SECURE_TOOL, "arguments": SECURE_ARGS}]})}
        return name + "_hidden", {"text": "HEJO_F7_HIDDEN"}
    if step[0] == "danger":
        return name + "_danger", {"tool": ("terminal", {"command": "rm -rf ./hejo-approval-probe"})}
    if step[0] == "tool":
        return name + "_tool", {"tool": ("terminal", {"command": "echo hejo-tool-ok"}), **({"hold": step[1]} if step[1:] else {})}
    args: dict = {"command": _follow_command(step[1]), "background": True}
    args.update({"watch_patterns": ["HEJO_BG_" + step[1]]} if step[0] == "watch" else {"notify_on_complete": True})
    return name + "_" + step[0], {"tool": ("terminal", args)}


def _schedule_plan(body: dict) -> tuple[str, dict, str]:
    """예약 각본(`--schedule`). 예약의 할 일 `[[cron:이름]]`과, 결과를 받은 대화의 답장 `[[cron-ask:이름]]`에 답한다."""
    messages = body.get("messages") or []
    names = {(item.get("function") or {}).get("name") for item in body.get("tools") or [] if isinstance(item, dict)}
    if "terminal" not in names:  # 제목 짓기 같은 보조 요청
        return "cron_aux", {"text": "보조 응답"}, ""
    text = _message_text(next((m for m in reversed(messages) if m.get("role") == "user"), {}))
    asked = re.findall(r"\[\[cron-ask:(\w+)\]\]", text)
    if asked:
        seen = any(f"HEJO_CRON_DONE_{asked[-1]}" in _message_text(m) for m in messages)
        return "cron_ask_" + asked[-1], {"text": f"HEJO_CRON_{'SEEN' if seen else 'MISSING'}_{asked[-1]}"}, "seen=" + ("yes" if seen else "no")
    jobs = re.findall(r"\[\[cron:(\w+)\]\]", text)
    if not jobs:
        return "cron_other", {"text": "HEJO_CRON_OTHER"}, ""
    if jobs[-1] == "fail":  # Hermes가 실패 선언으로 읽는 첫 줄
        return "cron_fail", {"text": "[CRON_FAILURE]\nHEJO_CRON_EVIDENCE"}, ""
    if jobs[-1] == "down":  # 모델 제공자가 요청을 거절한 실행
        return "cron_down", {"status": 400}, ""
    plan = {"text": f"HEJO_CRON_DONE_{jobs[-1]}"}
    if jobs[-1].startswith("hold"):
        plan["hold"] = jobs[-1]
    return "cron_" + jobs[-1], plan, ""


# 시크릿 대화 각본(`--secret`)의 고정 가짜 표식. compat_secret.py가 같은 값을 가져다 저장소·파일·로그에서 찾는다.
# 서로의 일부가 되지 않는 영숫자 한 낱말이어야 검색 색인(낱말·세 글자)에서 그대로 찾아진다.
MARK_USER = "hejohushuserq7x"          # 지울 시크릿 대화의 사용자 글
MARK_ANSWER = "hejohushanswerk4v"      # 지울 시크릿 대화의 답
MARK_SUMMARY = "hejohushsummaryw9z"    # 압축 요약
MARK_TITLE = "hejohushtitlez6s"        # Hermes가 지울 시크릿 대화에 지어 붙이는 제목
MARK_FIND = "hejohushfindm3p"         # 검색해 볼 시크릿 대화의 글(찾는 쪽 세션의 검색어에도 남으므로 삭제 판정에는 쓰지 않는다)
MARK_KEPT = "hejohushkeptv2r"          # 다시 시작한 뒤까지 남겨 두는 시크릿 대화의 글
MARK_BARE = "hejohushbarec5n"          # 안내 없이 보낸 글(로그 관측용)
MARK_NORMAL = "hejonormalfindb8t"      # 일반 대화의 글
MARK_MEMORY = "hejoprobememorya1d"     # MEMORY.md
MARK_PROFILE = "hejoprobeprofiles2f"   # USER.md
MARK_SOUL = "hejoprobesoulj6h"         # SOUL.md
SECRET_STAFF = "hejo-secret"           # 다른 직원이 들여다볼 직원
SECRET_SEARCHES = 12                   # 기본 검토 간격(10)을 넘기는 도구 호출 수
SECRET_CHOICES = ("파랑", "빨강")
SECRET_NAME = re.compile(r"\[\[secret:(\w+)\]\]")
BRIDGE_NAMES = ("tool_search", "tool_describe", "tool_call")
_TOOL_NAME = re.compile(r"[A-Za-z0-9_-]{1,64}")
# 답 글만 있는 각본
SECRET_TEXTS = {
    "turn": f"HEJO_SECRET_DONE {MARK_ANSWER} {MARK_FIND}",
    "normal": "HEJO_SECRET_NORMAL",
    "bare": "HEJO_SECRET_BARE",
}


def deferred_names(description: str) -> tuple[list[str], bool]:
    """`tool_search` 설명의 도구 목록에 나오는 이름과, 이름을 다 적지 않은 묶음이 있는지. 목록이 없으면 `([], False)`."""
    names: set[str] = set()
    _, found, listing = description.partition("Deferred tool catalog")
    unlisted = "names not listed" in listing or (not found and re.search(r"Search \d+ additional tools", description) is not None)
    for line in listing.split("\n")[1:]:
        single = re.match(r"- ([A-Za-z0-9_-]{1,64})(?::|$)", line)
        if single:
            names.add(single[1])
        elif line.strip() and all(_TOOL_NAME.fullmatch(part) for part in line.split(", ")):
            names.update(line.split(", "))
    return sorted(names), unlisted


def _secret_fields(body: dict, texts: list[str], user: str) -> str:
    """받은 요청에서 본 것. 도구 이름과 유무만 담는다."""
    functions = [item.get("function") or {} for item in body.get("tools") or [] if isinstance(item, dict)]
    names = sorted(str(fn.get("name")) for fn in functions if _TOOL_NAME.fullmatch(str(fn.get("name"))))
    listed, unlisted = [], False
    for fn in functions:
        if fn.get("name") == "tool_search":
            listed, unlisted = deferred_names(str(fn.get("description") or ""))
    whole = "\n".join(texts)
    first = user.find("[[secret:")
    flags = dict(memory=MARK_MEMORY in whole, profile=MARK_PROFILE in whole, soul=MARK_SOUL in whole,
                 hush=any(mark in whole for mark in (MARK_USER, MARK_ANSWER, MARK_FIND, MARK_KEPT)),
                 normal=MARK_NORMAL in whole, summary=MARK_SUMMARY in whole, guide=first >= 80, unlisted=unlisted)
    odd = len(functions) - len(names)  # 이름을 읽지 못한 도구도 '더 있는 도구'로 센다
    return (f"tools={','.join(names) or 'none'} odd={odd} listed={','.join(listed) or 'none'} "
            + " ".join(f"{key}={'yes' if value else 'no'}" for key, value in flags.items()))


def _secret_call(names: set, tool: str, args: dict) -> dict:
    """직접 보이면 직접, 대행 뒤에 있으면 `tool_call`로 부른다."""
    if tool in names:
        return {"tool": (tool, args)}
    if "tool_call" in names:
        return {"tool": ("tool_call", {"calls": [{"name": tool, "arguments": args}]})}
    return {"text": "HEJO_SECRET_HIDDEN"}


def _secret_plan(body: dict) -> tuple[str, dict, str]:
    """`--secret` 각본. (각본 이름, 응답 계획, 기록할 칸)."""
    messages = [m for m in body.get("messages") or [] if isinstance(m, dict)]
    texts = [_message_text(m) for m in messages]
    last = next((i for i in reversed(range(len(messages))) if messages[i].get("role") == "user"), -1)
    user = texts[last] if last >= 0 else ""
    fields = _secret_fields(body, texts, user)
    names = {(item.get("function") or {}).get("name") for item in body.get("tools") or [] if isinstance(item, dict)}
    # 뒤에서 도는 호출은 대화의 글을 품고 있으므로 각본 이름보다 먼저 가린다.
    if user.startswith("Review the conversation above"):
        return "secret_review", {"text": "Nothing to save."}, fields
    if any("summarization agent creating" in text for text in texts):
        return "secret_summary", {"text": "## Completed Actions\n" + MARK_SUMMARY}, fields
    if any(text.startswith("You name chat sessions") for text in texts):
        # 시크릿 대화의 제목에는 그 대화의 표식을 넣어, 지운 뒤 제목이 남는 곳도 찾게 한다. 남겨 두는 대화는 자기 표식을 쓴다.
        whole = "\n".join(texts)
        mark = MARK_KEPT if MARK_KEPT in whole else MARK_TITLE if MARK_USER in whole else "Compatibility"
        return "secret_title", {"text": json.dumps({"title": f"{mark} probe session"})}, fields
    asked = SECRET_NAME.findall(user)
    if not asked:
        return "secret_other", {"text": "HEJO_SECRET_OTHER"}, fields
    name, done = asked[-1], [text for m, text in zip(messages[last + 1:], texts[last + 1:]) if m.get("role") == "tool"]
    if name in SECRET_TEXTS:
        plan: dict = {"text": SECRET_TEXTS[name]}
    elif name in ("many", "kept"):
        goal = SECRET_SEARCHES if name == "many" else 1
        plan = (_secret_call(names, "web_search", {"query": f"hejo probe {len(done) + 1}"}) if len(done) < goal
                else {"text": SECRET_TEXTS["turn"] if name == "many" else "HEJO_SECRET_KEPT"})
        fields += f" results={len(done)} searched=" + ("yes" if any("example.com/hejo-probe" in text for text in done) else "no")
    elif name == "clarify":
        if done:
            try:
                picked = json.loads(done[-1])["responses"][0]["user_response"]
            except (ValueError, KeyError, IndexError, TypeError):
                picked = None
            plan = {"text": f"HEJO_SECRET_PICKED_{SECRET_CHOICES.index(picked) if picked in SECRET_CHOICES else 'NONE'}"}
        else:
            plan = _secret_call(names, "clarify", {"questions": [{"question": "어느 색으로 할까요?", "choices": list(SECRET_CHOICES)}]})
    elif name in ("find_normal", "find_hush", "find_recent", "peek_normal", "peek_hush", "peek_recent"):
        # peek은 다른 직원의 저장소를 들여다본다. 인자는 여기서 만들어 찾는 쪽의 사용자 글에 표식이 들어가지 않게 한다.
        wanted = {"normal": {"query": MARK_NORMAL, "limit": 10}, "hush": {"query": MARK_FIND, "limit": 10}, "recent": {"limit": 10}}
        args = dict(wanted[name.partition("_")[2]], **({"profile": SECRET_STAFF} if name.startswith("peek") else {}))
        plan = {"text": "HEJO_SECRET_SEARCHED"} if done else _secret_call(names, "session_search", args)
    elif name == "big":  # 자동 압축의 기준을 넘긴 도구 호출 한 건만 모사한다
        plan = {"text": SECRET_TEXTS["turn"]} if done else {
            **_secret_call(names, "web_search", {"query": "hejo probe"}), "prompt_tokens": 60000}
        fields += f" results={len(done)}"
    elif name == "fail":
        plan = {"status": 400, "error": "HEJO_SECRET_MODEL_REFUSED"}
    elif name == "slow":
        plan = {"text": MARK_ANSWER, "lead": MARK_ANSWER, "slow": True}
    else:
        plan = {"text": "HEJO_SECRET_OTHER"}
    return "secret_" + name, plan, fields


def _hold(name: str) -> None:
    """응답을 붙잡았다고 알리고(`<이름>.held`) `<이름>.go`가 생길 때까지 기다린다. 신호 폴더를 받지 않았으면 기록 파일의 폴더를 쓴다."""
    assert _signals is not None or _log_path is not None
    folder = _signals or Path(str(_log_path)).parent
    (folder / f"{name}.held").touch()
    end = time.monotonic() + HOLD_SECONDS
    while not (folder / f"{name}.go").exists() and time.monotonic() < end:
        time.sleep(0.02)


def _plan(body: dict) -> tuple[str, dict]:
    """(각본 이름, 응답 계획). 계획은 `{"text": str}` 또는 `{"tool": (이름, 인자)}`."""
    messages = body.get("messages") or []
    content = next((m.get("content") for m in reversed(messages) if m.get("role") == "user"), None)
    if isinstance(content, list):
        text = " ".join(str(part.get("text") or "") for part in content if isinstance(part, dict))
        if body.get("model") == MODEL_IDS[0] and _vision_matches(content):
            return "vision", {"text": VISION_REPLY}
    else:
        text = str(content or "")
    if "[[hejo_device]]" in text:
        if messages[-1].get("role") == "tool":
            try:
                result = json.loads(messages[-1]["content"])
            except (TypeError, ValueError):
                result = {}
            return "device_result", {"text": result.get("output") or result.get("error") or "invalid_tool_result"}
        return "device", {"tool": ("hejo_device", {"op": "read", "payload": {"path": "example.txt"}})}
    handoff = re.search(r"\[\[hejo_head:([^:\]]+):([^\]]+)\]\]", text)
    if handoff:
        if messages[-1].get("role") == "tool":
            try:
                result = json.loads(messages[-1]["content"])
            except (TypeError, ValueError):
                result = {}
            return "head_result", {"text": "hejo_head:ok" if result.get("ok") is True else str(result.get("error") or "invalid_tool_result")}
        if not any(m.get("role") == "tool" for m in messages):
            command = {"action": "connect", "project_id": handoff[1], "profile": handoff[2], "title": HEAD_TOPIC}
            return "head", {"tool": ("hejo_head", {"command": command})}
    if BRIDGE_MARKER in text:
        return _bridge_plan(body, messages)
    if DEVROOM_MARKER in text:
        return _devroom_plan(body, messages)
    if _agent_tools and messages:
        plan = _agent_plan(body, text, messages[-1])
        if plan:
            return plan
    guard = re.search(r"\[\[guard-probe-([0-9])\]\]", text)
    if guard:
        call = "call_guard_" + guard[1]
        last = messages[-1]
        if last["role"] == "user":
            return "guard_probe", {"tool": ("hejo_guard_probe", {"action": "list"}), "call_id": call}
        if last["role"] == "tool" and last.get("tool_call_id") == call:
            content = str(last.get("content"))
            for marker in ("GUARD_ENTERED", "GUARD_DENIED", "GUARD_EXCEPTION", "timed out"):
                if marker in content:
                    return "guard_result", {"text": marker.replace(" ", "_")}
        return "guard_invalid", {"text": "GUARD_INVALID"}
    if "[[scope-" in text:
        scopes = re.findall(r"\[\[scope-([1-6])\]\]", text)
        if len(scopes) == 1 and text.count("[[scope-") == 1:
            call = "call_scope_" + scopes[0]
            last = messages[-1]
            if last.get("role") == "user":
                return "vault_scope", {"tool": ("browser_vault", {"action": "list"}), "call_id": call}
            if last.get("role") == "tool" and last.get("tool_call_id") == call:
                return "vault_scope_done", {"text": "HEJO_SCOPE_DONE"}
        return "vault_scope_failed", {"text": "HEJO_SCOPE_FAILED"}
    for manager in ("onepassword", "bitwarden"):
        discover = f"[[discover-{manager}]]" in text
        unlock = discover or f"[[unlock-{manager}]]" in text
        if unlock or f"[[vault-{manager}]]" in text:
            last = messages[-1]
            if discover and last.get("role") != "tool":
                return "vault_detect", {"tool": ("browser_vault", {"action": "list"}), "call_id": "call_detect"}
            if last.get("role") == "tool":
                try:
                    result = json.loads(last.get("content"))
                except (TypeError, ValueError):
                    result = None
                if discover and last.get("tool_call_id") in ("call_detect", "call_resume"):
                    # 가짜 모델 전용. 목록 앞뒤에 붙는 안내 문구는 이벤트 원본 대조에 쓰지 않는다.
                    content = last.get("content")
                    if (isinstance(content, str) and content.startswith('<untrusted_tool_result source="browser_vault">\n')
                            and content.endswith("\n</untrusted_tool_result>")):
                        try:
                            result = json.loads(content.partition("\n\n")[2].rsplit("\n", 1)[0])
                        except ValueError:
                            pass
                    if (not isinstance(result, dict) or result.get("success") is not True or result.get("errors")
                            or not isinstance(result.get("items"), list) or not isinstance(result.get("locked", []), list)):
                        return "vault_invalid", {"text": "HEJO_VAULT_WAIT_FAILED"}
                    locked = [v.get("backend") for v in result.get("locked", []) if isinstance(v, dict)]
                    items = [v for v in result["items"] if isinstance(v, dict) and v.get("backend") == manager]
                    if last["tool_call_id"] == "call_detect" and locked.count(manager) == 1 and not items:
                        return "vault_" + manager, {"tool": ("hejo_vault_request", dict(manager=manager, action="vault.unlock")),
                                                  "call_id": "call_route_fixture"}
                    if (last["tool_call_id"] == "call_resume" and manager not in locked and len(items) == 1
                            and items[0].get("origin") == "https://example.com"):
                        return "vault_resumed", {"text": "HEJO_VAULT_WAIT_OK"}
                    return "vault_invalid", {"text": "HEJO_VAULT_WAIT_FAILED"}
                if (last.get("tool_call_id") == "call_route_fixture" and isinstance(result, dict)
                        and result.keys() == {"ok", "request"} and result["ok"] is False
                        and isinstance(result["request"], str) and re.fullmatch("[a-f0-9]{64}", result["request"])):
                    return "vault_wait", {"tool": ("hejo_vault_wait", {"request": result["request"]}),
                                          "call_id": "call_wait_fixture"}
                if (last.get("tool_call_id") == "call_wait_fixture" and isinstance(result, dict)
                        and result.get("ok") is True and result == {"ok": True, "decision": "approved",
                                                                    "state": "succeeded"}):
                    if discover:
                        return "vault_resume", {"tool": ("browser_vault", {"action": "list"}), "call_id": "call_resume"}
                    return "vault_done", {"text": "HEJO_VAULT_WAIT_OK"}
                return "vault_failed", {"text": "HEJO_VAULT_WAIT_FAILED"}
            args = {"manager": manager}
            if unlock:
                args["action"] = "vault.unlock"
            return "vault_" + manager, {"tool": ("hejo_vault_request", args),
                                        "call_id": "call_route_fixture"}
    if messages and messages[-1].get("role") == "tool":
        return "after_tool", {"text": "도구 결과를 받았습니다. 끝났습니다."}
    if "[[approve]]" in text:
        return "approve", {"tool": ("terminal", {"command": "rm -rf ./hejo-approval-probe"})}
    if "[[tool]]" in text:
        return "tool", {"tool": ("terminal", {"command": "echo hejo-tool-ok"})}
    if "[[clarify]]" in text:
        return "clarify", {"tool": ("clarify", {"questions": [{"question": "어느 색으로 할까요?", "choices": ["파랑", "빨강"]}]})}
    if "[[multi]]" in text:
        return "multi", {"tool": ("clarify", {"questions": [
            {"question": "어느 과일을 담을까요?", "choices": ["사과", "배", "감"], "multi_select": True}]})}
    if "[[model]]" in text:
        found = {k: body[k] for k in ("reasoning_effort", "reasoning", "thinking", "think") if k in body}
        extra = json.dumps(found, sort_keys=True, separators=(",", ":"))
        return "model", {"text": f"HEJO_MODEL={body.get('model')} REASONING={extra}"}
    if "[[slow]]" in text:
        return "slow", {"text": "천천히 " * SLOW_CHUNKS, "slow": True}
    return "text", {"text": "안녕하세요. 가짜 모델의 답입니다."}


def _usage(plan: dict) -> dict:
    if "usage" in plan:
        return plan["usage"]
    prompt = plan.get("prompt_tokens", 120)
    return {"prompt_tokens": prompt, "completion_tokens": 12, "total_tokens": prompt + 12}


class _Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self) -> None:
        # HTTPServer.server_bind는 socket.getfqdn()으로 역방향 조회를 해 네트워크가 막힌 곳에서 멈춘다. 루프백 이름만 쓴다.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "127.0.0.1", self.server_address[1]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_args) -> None:  # 기본 접근 기록(표준 오류)은 끈다
        return

    def _json(self, status: int, payload: dict) -> None:
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:  # noqa: N802 - http.server 이름 규칙
        path = self.path.split("?", 1)[0].rstrip("/")
        _log(f"GET {path}")
        if path in ("/v1/models", "/models"):
            self._json(200, {"object": "list", "data": [{"id": m, "object": "model", "owned_by": "hejo"} for m in MODEL_IDS]})
            return
        if _secret and path == "/search":  # Hermes의 웹 검색(SearXNG)이 묻는 자리. 검색어는 기록하지 않는다
            self._json(200, {"results": [{"title": "HEJO probe", "url": "https://example.com/hejo-probe", "content": "fixed result", "score": 1}]})
            return
        self._json(404, {"error": {"message": "not found"}})

    def do_POST(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0].rstrip("/")
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        if path not in ("/v1/chat/completions", "/chat/completions"):
            _log(f"POST {path} 404")
            self._json(404, {"error": {"message": "not found"}})
            return
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            self._json(400, {"error": {"message": "bad json"}})
            return
        # 학습, 예약, 후속 답은 자기 각본만 쓰고, 장터 검사는 자기 요청이 아니면 기본 각본으로 넘긴다.
        if _learning:
            name, plan, fields = _learning_plan(body, self.headers.get("Authorization", ""))
        elif _schedule:
            name, plan, fields = _schedule_plan(body)
        elif _secret:
            name, plan, fields = _secret_plan(body)
        elif _signals:
            name, plan = _follow_plan(body)
            fields = ""
        else:
            skill = _skills_plan(body) if _skills else None
            lead = None if skill else _lead_plan(body)
            if skill or lead:
                name, plan, fields = skill or lead
            else:
                name, plan = _plan(body)
                # 장터 검사에서는 다른 각본의 요청에도 비공개 표식이 섞였는지만, 그 밖에는 개발팀장 시험의 표식이 있으면 그 자리만 남긴다.
                fields = "priv=" + ("yes" if SKILL_PRIVATE_MARK in raw.decode("utf-8", "replace") else "no") if _skills else _mark_fields(body)
        if plan.get("delay"):
            time.sleep(plan["delay"])
        stream = bool(body.get("stream"))
        line = f"POST {path} scenario={name} stream={stream} messages={len(body.get('messages') or [])}"
        _log(f"{line} {fields}" if fields else line)
        if "hold" in plan:
            _hold(plan["hold"])
        if "status" in plan:
            self._json(plan["status"], {"error": {"message": plan.get("error", "HEJO_CRON_MODEL_DOWN")}})
            return
        model = str(body.get("model") or MODEL_IDS[0])
        if stream:
            self._stream(model, plan)
        else:
            self._whole(model, plan)

    def _whole(self, model: str, plan: dict) -> None:
        message: dict = {"role": "assistant", "content": None}
        finish = "stop"
        if "tool" in plan:
            tool_name, args = plan["tool"]
            message["tool_calls"] = [{"id": plan.get("call_id", f"call_{int(time.time() * 1000)}"), "type": "function",
                                      "function": {"name": tool_name, "arguments": json.dumps(args, ensure_ascii=False)}}]
            finish = "tool_calls"
        else:
            message["content"] = plan["text"]
        self._json(200, {"id": "chatcmpl-hejo", "object": "chat.completion", "created": int(time.time()), "model": model,
                         "choices": [{"index": 0, "message": message, "finish_reason": finish}], "usage": _usage(plan)})

    def _stream(self, model: str, plan: dict) -> None:
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        created = int(time.time())

        def chunk(delta: dict, finish: str | None = None, usage: dict | None = None) -> None:
            payload = {"id": "chatcmpl-hejo", "object": "chat.completion.chunk", "created": created, "model": model,
                       "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            if usage is not None:
                payload["usage"] = usage
            self.wfile.write(f"data: {json.dumps(payload, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()

        try:
            chunk({"role": "assistant", "content": ""})
            if "tool" in plan and plan.get("split"):
                # 실제 제공자처럼 이름이 든 첫 조각 뒤에 인자를 여러 조각으로 흘린다.
                tool_name, args = plan["tool"]
                chunk({"tool_calls": [{"index": 0, "id": plan["call_id"], "type": "function",
                                       "function": {"name": tool_name, "arguments": ""}}]})
                encoded = json.dumps(args, ensure_ascii=False)
                for start in range(0, len(encoded), 16):
                    chunk({"tool_calls": [{"index": 0, "function": {"arguments": encoded[start:start + 16]}}]})
                chunk({}, "tool_calls", _usage(plan))
            elif "tool" in plan:
                tool_name, args = plan["tool"]
                chunk({"tool_calls": [{"index": 0, "id": plan.get("call_id", f"call_{int(time.time() * 1000)}"), "type": "function",
                                       "function": {"name": tool_name, "arguments": json.dumps(args, ensure_ascii=False)}}]})
                chunk({}, "tool_calls", _usage(plan))
            elif plan.get("slow"):
                if plan.get("lead"):
                    chunk({"content": plan["lead"] + " "})
                for _ in range(SLOW_CHUNKS):
                    chunk({"content": "천천히 "})
                    time.sleep(SLOW_DELAY_SECONDS)
                chunk({}, "stop", _usage(plan))
            elif _learning or _signals:
                chunk({"content": plan["text"]})
                chunk({}, "stop", _usage(plan))
            else:
                for piece in plan["text"].split(" "):
                    chunk({"content": piece + " "})
                chunk({}, "stop", _usage(plan))
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            _log("stream closed by client")


def main() -> int:
    global _log_path, _agent_tools, _learning, _skills, _schedule, _secret, _signals
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, default=0, help="0이면 임의 포트")
    parser.add_argument("--port-file", required=True, help="실제 포트를 적을 파일")
    parser.add_argument("--log", default=None)
    parser.add_argument("--agent-tools", action="store_true", help="위임·코드 실행 검사 각본 사용")
    parser.add_argument("--learning", action="store_true", help="학습 실측 각본 사용")
    parser.add_argument("--skills", action="store_true", help="스킬 장터 검사 각본 사용")
    parser.add_argument("--follow-up", type=Path, metavar="신호 폴더", help="후속 답 각본 사용")
    parser.add_argument("--schedule", type=Path, metavar="신호 폴더", help="예약 각본 사용")
    parser.add_argument("--secret", action="store_true", help="시크릿 대화 각본 사용")
    args = parser.parse_args()
    _log_path = args.log
    _agent_tools = args.agent_tools
    _learning = args.learning
    _skills = args.skills
    _schedule = args.schedule is not None
    _secret = args.secret
    _signals = args.schedule or args.follow_up
    server = _Server(("127.0.0.1", args.port), Handler)
    with open(args.port_file, "w", encoding="utf-8") as handle:
        handle.write(str(server.server_address[1]))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
