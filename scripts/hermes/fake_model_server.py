"""업데이트 전 호환 검사기(`check-compat.sh`)가 후보 Hermes에 물리는 가짜 모델 서버(OpenAI 호환, 표준 라이브러리만).

외부 모델 대신 `127.0.0.1`의 임의 포트에서 각본대로 답한다. 마지막 사용자 글에 든 표지로 각본을 고른다.

- `[[tool]]`: `terminal` 도구로 안전한 명령(`echo hejo-tool-ok`)을 부른다(도구 활동 확인).
- `[[approve]]`: 허락이 필요한 명령(작업 폴더 안 `rm -rf`)을 부른다(허락 확인).
- `[[clarify]]`: `clarify` 도구로 단일 선택 질문 하나를 낸다(질문 확인).
- `[[multi]]`: `clarify` 도구로 다중 선택 질문 하나를 낸다.
- `[[slow]]`: 글을 천천히 흘린다(끼워 넣기·중단 확인).
- 전용 질문과 빨강·파랑 PNG가 함께 도착한 경우에만 이미지 확인 응답을 준다.
- `[[bridge-probe]]`: 시험 도구 `hejo_bridge_probe`를 두 차례 스트리밍 호출한다(`--bridge-events`). 첫 응답은 직접 보이면 직접,
  아니면 대행 도구 `tool_call`로, 그 결과를 받은 다음 응답은 항상 `tool_call` 대행으로 부른다.
- `--agent-tools`에서만 HEJO_DELEGATE_10, HEJO_DELEGATE_11, HEJO_CODE_PAIR를 처리한다.
- `--learning`에서는 복습·기억 도구·일반 대화의 학습 실측 각본만 사용한다.
- `--follow-up <신호 폴더>`에서는 후속 답 각본만 사용한다. 백그라운드 명령과 붙잡은 응답은 `<이름>.go` 파일이 생겨야 진행한다.
- 그 밖: 짧은 글 한 줄.

금고는 요청 번호로 같은 턴에 한 번 대기하고, 그 밖의 도구 결과에는 마무리 글로 답한다.
요청 본문·키는 기록하지 않는다. 학습 실측에서는 인증 일치 여부·글자 수·복습 도구와 표식 유무도 기록한다.
"""

from __future__ import annotations

import argparse
import base64
import json
import re
import socketserver
import sys
import threading
import time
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


def _learning_result(text: str) -> str:
    try:
        result = json.loads(text)
    except json.JSONDecodeError:
        return "ok" if text.strip().lower() == "ok" else "error"
    if isinstance(result, dict) and result.get("success") is True and not result.get("error"):
        return "ok"
    return "error"


AUTO_SUMMARY = "hejo-auto-checkpoint"


def _learning_plan(body: dict, authorization: str) -> tuple[str, dict, str]:
    messages = body.get("messages") or []
    texts = [_message_text(message) for message in messages]
    user_index = next((i for i in reversed(range(len(messages))) if messages[i].get("role") == "user"), -1)
    text = texts[user_index] if user_index >= 0 else ""
    auth = "none" if not authorization else "match" if authorization == "Bearer fake-model-key" else "mismatch"
    fields = f"auth={auth} chars={sum(map(len, texts))}"
    functions = {tool["function"]["name"]: tool["function"] for tool in body.get("tools") or []
                 if "function" in tool}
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


def _follow_plan(body: dict) -> tuple[str, dict]:
    messages = body.get("messages") or []
    names = {(item.get("function") or {}).get("name") for item in body.get("tools") or [] if isinstance(item, dict)}
    if "terminal" not in names:  # 제목 짓기 같은 보조 요청에도 질문 글이 들어온다: 각본을 돌리지 않는다
        return "follow_aux", {"text": "보조 응답"}
    last = next((i for i in reversed(range(len(messages))) if messages[i].get("role") == "user"), -1)
    text = _message_text(messages[last]) if last >= 0 else ""
    asked = re.findall(r"\[\[follow:(\w+)\]\]", text)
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


def _hold(name: str) -> None:
    """응답을 붙잡았다고 알리고(`<이름>.held`) `<이름>.go`가 생길 때까지 기다린다."""
    assert _signals is not None
    (_signals / f"{name}.held").touch()
    end = time.monotonic() + HOLD_SECONDS
    while not (_signals / f"{name}.go").exists() and time.monotonic() < end:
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
    if BRIDGE_MARKER in text:
        return _bridge_plan(body, messages)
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
    if "[[slow]]" in text:
        return "slow", {"text": "천천히 " * SLOW_CHUNKS, "slow": True}
    return "text", {"text": "안녕하세요. 가짜 모델의 답입니다."}


def _usage(plan: dict) -> dict:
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
        if _learning:
            name, plan, fields = _learning_plan(body, self.headers.get("Authorization", ""))
        else:
            name, plan = _follow_plan(body) if _signals else _plan(body)
            fields = ""
        stream = bool(body.get("stream"))
        line = f"POST {path} scenario={name} stream={stream} messages={len(body.get('messages') or [])}"
        _log(f"{line} {fields}" if fields else line)
        if "hold" in plan:
            _hold(plan["hold"])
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
                chunk({}, "tool_calls", _usage())
            elif "tool" in plan:
                tool_name, args = plan["tool"]
                chunk({"tool_calls": [{"index": 0, "id": plan.get("call_id", f"call_{int(time.time() * 1000)}"), "type": "function",
                                       "function": {"name": tool_name, "arguments": json.dumps(args, ensure_ascii=False)}}]})
                chunk({}, "tool_calls", _usage(plan))
            elif plan.get("slow"):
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
    global _log_path, _agent_tools, _learning, _signals
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, default=0, help="0이면 임의 포트")
    parser.add_argument("--port-file", required=True, help="실제 포트를 적을 파일")
    parser.add_argument("--log", default=None)
    parser.add_argument("--agent-tools", action="store_true", help="위임·코드 실행 검사 각본 사용")
    parser.add_argument("--learning", action="store_true", help="학습 실측 각본 사용")
    parser.add_argument("--follow-up", type=Path, metavar="신호 폴더", help="후속 답 각본 사용")
    args = parser.parse_args()
    _signals = args.follow_up
    _log_path = args.log
    _agent_tools = args.agent_tools
    _learning = args.learning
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
