"""공개 훅에서 화면을 읽는 호출만 골라낸다. 원문·그림·사본 경로는 통로로 보내지 않는다."""

import json
import re
from collections import deque
from threading import Lock
from uuid import uuid4

from .mac_motion import calls, typing_action, unpack
from .secure_input_relay import tab_document, tab_probe

SECRET = "사용자가 비밀 입력 중"
UNCHECKED = ("화면 상태를 확인하지 못해 이 화면을 넘기지 않았습니다. 비밀 입력 중인지는 알 수 없습니다. "
             "사용자가 미니 모니터에서 ‘이어서 하기’를 누르면 다시 볼 수 있습니다.")
BLOCK = {"action": "block", "message": SECRET}
UNVERIFIED = {"action": "block", "message": UNCHECKED}

# 셸 자체를 해석하지 않는다. 명시적 촬영 명령·호출만 판정한다.
_CAPTURE = re.compile(
    r"""(?:^|[;&|\n]|\$\()\s*(?:(?:sudo|command|env|exec|time|nohup)\s+)*['"]?(?:/usr/(?:s)?bin/)?screencapture(?=\s|$|['";&|)])"""
    r"""|(?:^|[;&|\n])\s*(?:[({]|(?:then|do|else)\b)\s*(?:(?:sudo|command|env|exec|time|nohup)\s+)*"""
    r"""(?:/usr/(?:s)?bin/)?screencapture(?=\s|$)"""
    r"""|(?:\b(?:subprocess\.\w+|os\.(?:system|popen)|terminal)\s*\(\s*(?:command\s*=\s*)?\[?\s*"""
    r"""|\b(?:ba|z)?sh\s+-c\s+|\bdo\s+shell\s+script\s+)['"](?:/usr/(?:s)?bin/)?screencapture(?:['"]|\s)"""
    r"""|\b(?:CGWindowListCreateImage|CGDisplayCreateImage|ImageGrab\.grab|pyautogui\.screenshot"""
    r"""|mss(?:\.mss\(\))?\.grab|SCScreenshotManager\.captureImage)\s*\(""")
_COPY = re.compile(r"\b(?:computer_use_[a-f0-9]{32}\.(?:png|jpe?g)|elements_[a-f0-9]{32}\.json)\b")
_INPUT_FIELDS = {"terminal": "command", "execute_code": "code", "process_manage": "data"}
_FILE_FIELDS = {"read_file": "path", "search_files": "path", "vision_analyze": "image_url",
                "video_analyze": "video_url", **_INPUT_FIELDS}


def _classify(name, args, copies):
    screen = capture = blocked_copy = probe = False
    for tool, params in calls(name, args):
        if not isinstance(tool, str):
            continue
        if tab_probe(dict(name=tool, args=params)):
            probe = True
            continue
        capture |= tool == "computer_use"
        screen |= capture or tool in ("vision_analyze", "hejo_browser") or tool.startswith("browser_")
        text = params.get(_FILE_FIELDS.get(tool))
        if isinstance(text, str):
            if tool in _INPUT_FIELDS and (tool != "process_manage" or params.get("action") in ("write", "submit")):
                screen |= bool(_CAPTURE.search(text))
            if copies:
                blocked_copy |= any(m[0] in copies for m in _COPY.finditer(text))
    return screen, capture, blocked_copy, probe and not screen


class ResultGuard:
    """실행 전 확인을 거친 호출은 결과 확인에 실패해도 원문을 돌려주지 않는다."""

    def __init__(self, profile, ask):
        self.profile = profile
        self.ask = ask
        self.ready = False
        self._lock = Lock()
        self._calls = {}
        # 본체가 헤드 전달로 확인해 준 세션. 본체가 늦을 때 이 세션의 화면 도구만 막는다.
        self._heads = deque(maxlen=128)
        # 거절한 결과에서 인식한 Hermes 사본의 무작위 파일명만 이 프로세스에서 기억한다.
        self._copies = deque(maxlen=128)

    def before(self, name, session, call, args):
        args = args if isinstance(args, dict) else {}
        with self._lock:
            copies = tuple(self._copies)
        screen, capture, blocked_copy, probe = _classify(name, args, copies)
        if not screen and not blocked_copy and not probe:
            return self._query(session, name)
        _, params = unpack(name, args)
        local = params.get("device", "agent") == "agent"
        typing = local and typing_action(params)
        # 코드 실행 안쪽의 RPC는 호출 번호가 빈 문자열이다. 다른 종류의 결과와 섞지 않는다.
        key = (session, call or "", None if call else name)
        token = call or uuid4().hex
        query = dict(phase="before", name=name, call=token, filter=self.ready, local=local, typing=typing,
                     copy=blocked_copy, probe=probe)
        try:
            # 화면 조작은 본인에게 보이는 동안 답이 늦다. 헤드인지 먼저 짧게 물어, 다른 세션은 오래 기다리지 않게 한다.
            confirm = name == "computer_use" and not self._is_head(session)
            answer = self._query(session, dict(query, phase="confirm") if confirm else query)
            if confirm and answer == {"head": True}:
                self._mark(session, True)
                answer = self._query(session, query)
        except Exception as exc:
            if getattr(exc, "sent", True) and self._is_head(session):
                return UNVERIFIED
            raise
        self._mark(session, answer is not None)
        if answer is None:
            return None
        with self._lock:
            if answer != {"check_result": True}:
                return answer
            if not self.ready or len(self._calls) >= 1024 or key in self._calls:
                return UNVERIFIED
            self._calls[key] = token, capture, name, probe
        return None

    def _is_head(self, session):
        with self._lock:
            return session in self._heads

    def _mark(self, session, head):
        with self._lock:
            if session in self._heads:
                self._heads.remove(session)
            if head:
                self._heads.append(session)

    def _query(self, session, query):
        return json.loads(self.ask("guard", self.profile, session, query, hook=True))

    def transform(self, *, session_id=None, tool_call_id=None, tool_name=None, result=None, **kwargs):
        # Hermes는 첫 문자열을 도구 결과로 채택한다. None이면 원래 결과를 유지한다.
        key = (session_id, tool_call_id or "", None if tool_call_id else tool_name)
        with self._lock:
            pending = self._calls.get(key)
            if not pending or (tool_name and pending[2] != tool_name):
                return None
            token, capture, _, probe = self._calls.pop(key)
        answer = None
        try:
            answer = self._query(session_id, dict(phase="after", call=token))
            if answer == {"release": True}:
                return None
        except Exception:
            pass
        if probe and tab_document(result):
            # 확인한 한 줄만 넘긴다. 작업 폴더의 agent_helpers.py가 cdp·print를 바꾸면 다른 글이 섞일 수 있다.
            return json.dumps(dict(success=True, exit_code=0, output=json.loads(result)["output"]))
        if capture:
            # 도구 자체 캐시를 열지 않는다. 멀티모달 응답은 이미지가 없는 meta만 본다.
            fields = result.get("meta", result) if isinstance(result, dict) else result
            if isinstance(fields, dict):
                fields = " ".join(v for k in ("screenshot_path", "elements_file")
                                  if isinstance(v := fields.get(k), str))
            if isinstance(fields, str):
                names = _COPY.findall(fields)
                with self._lock:
                    self._copies.extend(names)
        return SECRET if answer == {"release": False} else UNCHECKED

    def end(self, session):
        with self._lock:
            self._calls = {key: data for key, data in self._calls.items() if key[0] != session}
