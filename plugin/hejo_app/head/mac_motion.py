"""공개 도구 이벤트에서 수명과 그림에 얹을 숫자만 추린다. 입력·결과 원문은 보관하지 않는다."""

import json
import re
from dataclasses import dataclass
from time import monotonic

from ..hermes_gateway import _unique_fields

_CALL_SECONDS = 10
_CLICKS = ("click", "double_click", "right_click", "middle_click")


def unpack(name, args):
    """Tool Search 다리에서 명시적인 단일 호출만 인식한다. 문자열이나 여러 호출은 추정하지 않는다."""
    if name == "tool_call" and isinstance(args, dict):
        entries = args.get("calls", [args])
        if isinstance(entries, list) and len(entries) == 1 and isinstance(entries[0], dict):
            item = entries[0]
            if isinstance(item.get("arguments"), dict) and isinstance(item.get("name"), str):
                return item["name"], item["arguments"]
    return name, args


def _parsed(value):
    if isinstance(value, str):
        try:
            return json.loads(value, strict=False)
        except (ValueError, RecursionError):
            return None
    return value


def calls(name, args):
    args = args if isinstance(args, dict) else {}
    if name != "tool_call":
        yield name, args
        return
    entries = _parsed(args.get("calls", args))
    for item in entries if isinstance(entries, list) else [entries]:
        if isinstance(item, dict) and isinstance(item.get("name"), str):
            inner = _parsed(item.get("arguments"))
            yield item["name"].strip(), inner if isinstance(inner, dict) else {}


def contains_input(name, args):
    """활동 문맥에 입력 문자열이 포함될 수 있는 동작만 가린다."""
    for tool, params in calls(name, args):
        if tool == "computer_use" and typing_action(params):
            return True
        if tool == "terminal" and screen_command(params) and re.search(
                r"\b(?:keystroke|key\s+code|set\s+value)\b", params["command"], re.I):
            return True
    return False


def typing_action(args):
    return args.get("action") in ("type", "key", "set_value") or any(k in args for k in ("text", "keys", "value"))


def screen_command(args):
    command = args.get("command") if isinstance(args, dict) else None
    return isinstance(command, str) and re.match(
        r"\s*(?:/usr/(?:s)?bin/)?(?:osascript|screencapture)(?:\s|$)", command) is not None


def _pair(args):
    if isinstance(args, dict) and args.get("action") == "capture" and not args.get("app"):
        pid, window = args.get("pid"), args.get("window_id")
        if all(type(n) is int and 0 < n < 2**31 for n in (pid, window)):
            return pid, window
    return None


def _geometry(pair, payload):
    # capture 결과는 JSON 문자열 또는 멀티모달 봉투다. 잘린 결과에서 일부 숫자를 건지지 않는다.
    raw = payload.get("result")
    name, args = unpack(payload.get("name"), payload.get("args"))
    if (not pair or name != "computer_use" or _pair(args) != pair or payload.get("is_error") is not False
            or not isinstance(raw, str) or len(raw) > 65536):
        return None
    try:
        data = json.loads(raw, object_pairs_hook=_unique_fields)
    except (ValueError, RecursionError):
        return None
    if not isinstance(data, dict) or data.get("truncated") or data.get("error"):
        return None
    if data.get("_multimodal") is True:
        data = data.get("meta")
    if (not isinstance(data, dict) or data.get("mode") not in ("vision", "som")
            or data.get("bounds_scale") is not None or data.get("error") or data.get("truncated")):
        return None
    width, height = data.get("width"), data.get("height")
    if all(type(n) is int and 0 < n <= 32768 for n in (width, height)):
        return dict(pid=pair[0], window_id=pair[1], width=width, height=height)
    return None


def _location(geometry, args, drag):
    if not geometry or any(k in args for k in ("element", "from_element", "to_element", "app", "pid", "window_id")):
        return None
    result = dict(geometry)
    for prefix in (("from_", "to_") if drag else ("",)):
        pos = args.get(prefix + "coordinate")
        if (not isinstance(pos, list) or len(pos) != 2 or not all(type(n) is int for n in pos)
                or not 0 <= pos[0] < geometry["width"] or not 0 <= pos[1] < geometry["height"]):
            return None
        key = "from_" if prefix == "from_" else ""
        result[key + "x"], result[key + "y"] = pos
    return result


@dataclass(frozen=True)
class Motion:
    step: int
    until: float
    kind: str
    location: dict | None = None


class MacActivity:
    """SecureInputTurn의 잠금 안에서만 접근한다. 호출 일치 검사는 그쪽에서 한 번만 한다."""

    def __init__(self):
        self._motion = self._pair = self._geometry = None
        self._expires = 0

    def current(self):
        if self._motion and monotonic() < self._motion.until:
            return self._motion
        return None

    def start(self, seq, name, args):
        name, args = unpack(name, args)
        previous = self._geometry if monotonic() < self._expires else None
        self._motion = self._pair = self._geometry = None
        until = monotonic() + _CALL_SECONDS
        if name == "terminal" and screen_command(args):
            self._motion = Motion(seq, until, "terminal")
        if name != "computer_use":
            return
        if not isinstance(args, dict) or args.get("device", "agent") != "agent":
            self._motion = Motion(seq, until, "hidden")
            return
        action, location = args.get("action"), None
        if typing_action(args):
            kind = "type"
        elif action in _CLICKS or action == "drag":
            kind = "drag" if action == "drag" else "click"
            location = _location(previous, args, kind == "drag")
        elif action == "scroll":
            direction = args.get("direction")
            kind = direction if direction in ("up", "down", "left", "right") else "watch"
        elif action in ("capture", "focus_app", "wait", "list_apps", "list_windows"):
            self._pair = _pair(args)
            kind = "watch"
        else:
            kind = "hidden"
        self._motion = Motion(seq, until, kind, location)

    def complete(self, payload):
        geometry = _geometry(self._pair, payload) if self._pair and self.current() else None
        self._motion = self._pair = None
        self._geometry = geometry
        self._expires = monotonic() + _CALL_SECONDS
