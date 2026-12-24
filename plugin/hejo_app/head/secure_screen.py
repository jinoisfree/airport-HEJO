"""전용 브라우저에서만 한 장씩 캡처하고 그 화면에 한 번 입력한다."""

import base64
import hashlib
import secrets
import struct
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass

from .browser_cdp import _ACTIVE_JS, _MAX_FRAMES, _USABLE_JS
from .secure_browser_broker import SecureBrowserBroker
from .secure_screen_protocol import ScreenStale, ScreenUnconfirmed


_FRAME_SECONDS = 15
# 승인된 새 문서에서만 실행한다. 폼 값이나 본문은 중계기로 가져오지 않는다.
_SAFE_RETURN = """(() => {
    if (!document.hasFocus() || document.readyState !== 'complete' ||
        document.contentType !== 'text/html' || !document.body ||
        document.designMode !== 'off' || window.frames.length ||
        document.querySelector('form,input,textarea,select,[contenteditable],[role=textbox],' +
            'iframe,frame,object,embed,canvas,meta[http-equiv=refresh i]')) return false;
    for (const node of document.querySelectorAll('*')) {
        if (node.shadowRoot || node.isContentEditable) return false;
    }
    return true;
})()"""

_EDITABLE = """(() => {
    if (!document.hasFocus()) return false;
    const editable = function () {""" + _USABLE_JS + """
        return usable() && this.checkVisibility({opacityProperty: true, visibilityProperty: true});
    };
    """ + _ACTIVE_JS + """
    const node = active();
    return node && editable.call(node) ? node : null;
})()"""

# 브라우저 전역의 현재 초점에 비동기 키를 보내면 그 사이 다른 문서로 전달될 수 있다.
# 격리 세계에서 같은 노드와 초점을 검사하고 한 번에 입력한다. 입력값은 반환하지 않는다.
# Chromium은 여러 줄을 줄마다 나눠 넣고 줄바꿈의 data는 null이다. 한 줄 입력칸에는 줄바꿈 대신 공백을 넣는다.
# 들어간 조각을 이은 글이 보낸 글과 같을 때만 성공이다.
_INSERT = r"""function (value) {
    if (this !== """ + _EDITABLE + r""") return 'stale';
    const expected = this.tagName === 'INPUT' ? value.replaceAll('\n', ' ') : value;
    let text = '', inserted = false;
    const received = e => {
        if (!e.isTrusted || e.target !== this) return;
        text += e.data ?? '\n';
        if (text === expected) inserted = true;
    };
    this.addEventListener('input', received, true);
    try {
        document.execCommand('insertText', false, value);
        return inserted ? 'applied' : 'unknown';
    } finally {
        this.removeEventListener('input', received, true);
    }
}"""


@dataclass(frozen=True, repr=False)
class _Frame:
    identifier: str
    expires: float
    state: tuple
    pixels: bytes


class SecureScreen:
    def __init__(self, broker: SecureBrowserBroker, binding: tuple[str, str], live: Callable[[], bool],
                 *, approved_origin: str | None = None):
        self._broker = broker
        self._binding = binding
        self._live = live
        self._serial = threading.Lock()
        self._closing = threading.Lock()
        self._closed = threading.Event()
        self.on_closed: Callable[[], None] | None = None
        self.resume_live: Callable[[], bool] | None = None
        self.on_resume: Callable[[], None] | None = None
        self._private_loaders = {binding[1]}
        self._last: _Frame | None = None
        self._pending: tuple[str, str, str] | None = None
        self._sessions: dict[str, str] = {}
        self._steady_caret: set[str] = set()
        self._token = broker.acquire(binding)
        try:
            self._session = self._attach(binding[0])
            self.origin = broker.requested_origin if approved_origin is None else approved_origin
            tree, _ = self._read_top()
            self._private_loaders.add(tree["frame"]["loaderId"])
            self._check()
        except BaseException:
            self.close()
            raise

    def close(self) -> None:
        # 캡처·입력 직렬화 잠금을 기다리지 않고 진행 중인 파이프부터 닫는다.
        with self._closing:
            if not self._closed.is_set():
                self._closed.set()
                self._last = None
                self._pending = None
                try:
                    self._broker.close(self._token)
                except PermissionError:
                    # 파이프 호출이 실패하면 중계기가 이미 토큰을 회수한다.
                    self._broker.shutdown()
                if self.on_closed is not None:
                    self.on_closed()

    def complete(self) -> None:
        # DONE 이후에는 카드가 이미 닫혀 있으므로 원 전달의 권한만 따로 확인한다.
        with self._serial:
            if self._closed.is_set():
                return
            last, self._last = self._last, None
            try:
                if (not last or self._pending or self.on_resume is None
                        or self._binding[1] in self._private_loaders
                        or time.monotonic() >= last.expires):
                    raise ScreenStale
                state, pixels, *_ = self._snapshot(resuming=True)
                if state != last.state or pixels != last.pixels or time.monotonic() >= last.expires:
                    raise ScreenStale
                self._check_resume()
            except Exception:
                self.close()
                return
            with self._closing:
                if self._closed.is_set():
                    return
                self._closed.set()
                try:
                    self._broker.resume(self._token, self._binding)
                    self.on_resume()
                except Exception:
                    self._broker.shutdown()
                finally:
                    if self.on_closed is not None:
                        self.on_closed()

    def _check_resume(self) -> None:
        if self._closed.is_set() or self.resume_live is None or not self.resume_live():
            raise PermissionError

    def _check(self) -> None:
        if self._closed.is_set() or not self._live():
            raise PermissionError

    def _attach(self, target: str) -> str:
        self._check()
        return self._broker.user_cdp(self._token, "Target.attachToTarget", {
            "targetId": target, "flatten": True,
        })["sessionId"]

    def _call(self, method, params=None, session=None):
        return self._broker.user_cdp(self._token, method, params, session or self._session)

    def _read_top(self) -> tuple[dict, list]:
        # 중계기는 목록을 읽을 때마다 격리 탭이 정확히 하나인지 확인한다.
        targets = self._broker.user_cdp(self._token, "Target.getTargets")["targetInfos"]
        target = self._call("Target.getTargetInfo")["targetInfo"]
        tree = self._call("Page.getFrameTree")["frameTree"]
        frame = tree["frame"]
        if (target["type"] != "page" or target["targetId"] != self._binding[0]
                or frame["id"] != self._binding[0] or not frame["loaderId"]
                or "parentId" in frame or frame.get("unreachableUrl")):
            raise ScreenStale
        self._broker.document_origin(frame)
        return tree, targets

    def _top(self) -> tuple[dict, list]:
        tree, targets = self._read_top()
        frame = tree["frame"]
        if frame["loaderId"] != self._binding[1] or frame["securityOrigin"] != self.origin:
            raise ScreenStale
        return tree, targets

    def _stabilize_caret(self, session, frame):
        # 글자를 입력하는 동안 커서 깜박임만으로 모든 픽셀 비교가 달라지는 것을 막는다.
        # CDP 검사기 스타일로 커서를 계속 보이게 한다. 실제 화면 비교는 그대로 유지한다.
        if frame["loaderId"] in self._steady_caret:
            return
        self._call("DOM.enable", session=session)
        self._call("CSS.enable", session=session)
        sheet = self._call("CSS.createStyleSheet", {"frameId": frame["id"]}, session)
        self._call("CSS.setStyleSheetText", {
            "styleSheetId": sheet["styleSheetId"], "text": "* { caret-animation: manual !important }",
        }, session)
        self._call("CSS.disable", session=session)
        self._call("DOM.disable", session=session)
        self._steady_caret.add(frame["loaderId"])

    def _focus(self, session, frame, *, resuming=False):
        context = self._call("Page.createIsolatedWorld", {
            "frameId": frame["id"], "worldName": "hejo_secure_screen",
        }, session)["executionContextId"]
        if frame["id"] == self._binding[0] and frame["loaderId"] not in self._private_loaders:
            safe = self._call("Runtime.evaluate", {
                "expression": _SAFE_RETURN, "contextId": context, "silent": True, "returnByValue": True,
            }, session)
            if "exceptionDetails" in safe or safe["result"].get("value") is not True:
                # 인증 UI를 숨긴 같은 문서도 이후 재개하지 않는다.
                self._private_loaders.add(frame["loaderId"])
        if resuming and frame["loaderId"] in self._private_loaders:
            raise ScreenStale
        result = self._call("Runtime.evaluate", {
            "expression": _EDITABLE, "contextId": context, "silent": True,
        }, session)
        if "exceptionDetails" in result:
            raise PermissionError
        if frame["id"] == self._binding[0] and result["result"].get("value") is False:
            raise ScreenStale
        obj = result["result"].get("objectId")
        if obj is None:
            return None
        try:
            self._stabilize_caret(session, frame)
            node = self._call("DOM.describeNode", {"objectId": obj, "depth": 0}, session)["node"]
            return session, context, node["backendNodeId"]
        finally:
            self._call("Runtime.releaseObject", {"objectId": obj}, session)

    def _state(self, *, resuming=False):
        if resuming:
            self._check_resume()
        else:
            self._check()
        # 별도 프로세스 iframe은 최상위 세션의 트리에 나타나지 않는다.
        top, targets = self._top()
        children = {t["targetId"] for t in targets if t["type"] == "iframe"}
        if children or top.get("childFrames"):
            self._private_loaders.add(self._binding[1])
            if resuming:
                raise ScreenStale
        if len(children) >= _MAX_FRAMES:
            raise PermissionError
        trees = [(self._session, top)]
        for child in sorted(children):
            if child not in self._sessions:
                self._sessions[child] = self._attach(child)
            session = self._sessions[child]
            tree = self._call("Page.getFrameTree", session=session)["frameTree"]
            if tree["frame"]["id"] != child:
                raise ScreenStale
            trees.append((session, tree))
        self._sessions = {key: self._sessions[key] for key in children}
        frames = []
        focus = None
        for session, tree in trees:
            frame = tree["frame"]
            if len(frames) >= _MAX_FRAMES or not frame["loaderId"]:
                raise PermissionError
            frames.append((frame["id"], frame.get("parentId"), frame["loaderId"],
                           frame["securityOrigin"], frame["url"], frame.get("urlFragment")))
            editable = self._focus(session, frame, resuming=resuming)
            if editable:
                if focus:
                    raise ScreenStale
                focus = editable
            trees.extend((session, child) for child in tree.get("childFrames", ()))
        self._steady_caret.intersection_update(frame[2] for frame in frames)
        parents = {frame[0]: frame[1] for frame in frames}
        for child in children:
            for _ in range(len(frames)):
                child = parents.get(child)
                if child == self._binding[0]:
                    break
            else:
                raise ScreenStale
        view = self._call("Page.getLayoutMetrics")["cssVisualViewport"]
        return frames, focus, view

    def _snapshot(self, *, resuming=False):
        state = self._state(resuming=resuming)
        png = self._call("Page.captureScreenshot", {
            "format": "png", "captureBeyondViewport": False, "fromSurface": True,
        })["data"]
        raw = base64.b64decode(png, validate=True)
        if raw[:16] != b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR":
            raise RuntimeError
        width, height = struct.unpack_from(">II", raw, 16)
        if not width or not height:
            raise RuntimeError
        if state != self._state(resuming=resuming):
            raise ScreenStale
        return state, hashlib.sha256(raw).digest(), png, width, height

    def capture(self) -> dict:
        with self._serial:
            self._check()
            self._last = None
            self._pending = None
            tree, _ = self._read_top()
            frame = tree["frame"]
            origin = frame["securityOrigin"]
            identifier = secrets.token_hex(24)
            if origin != self.origin:
                self._check()
                with self._closing:
                    if self._closed.is_set():
                        raise PermissionError
                    self._pending = identifier, frame["loaderId"], origin
                return {"state": "confirm", "origin": origin, "confirmation_id": identifier}
            # 같은 출처의 새 문서로 옮겨가는 것은 새 화면 조회 때만 허용한다.
            self._bind(frame)
            state, pixels, png, width, height = self._snapshot()
            self._top()
            self._check()
            with self._closing:
                if self._closed.is_set():
                    raise PermissionError
                self._last = _Frame(identifier, time.monotonic() + _FRAME_SECONDS, state, pixels)
            return {"frame_id": identifier, "png": png, "width": width, "height": height,
                    "origin": origin}

    def _confirm(self, identifier: str) -> None:
        if self._pending is None or self._pending[0] != identifier:
            raise ScreenStale
        pending, self._pending = self._pending, None
        tree, _ = self._read_top()
        frame = tree["frame"]
        if pending != (identifier, frame["loaderId"], frame["securityOrigin"]):
            raise ScreenStale
        self._check()
        self.origin = frame["securityOrigin"]
        self._bind(frame)

    def _bind(self, frame: dict) -> None:
        # 뒤로 가기로 이전 인증 문서가 복원돼도 재개 대상으로 쓰지 않는다.
        if frame["loaderId"] != self._binding[1]:
            self._private_loaders.add(self._binding[1])
            self._binding = frame["id"], frame["loaderId"]

    def apply(self, body: dict) -> None:
        with self._serial:
            self._check()
            if "confirmation_id" in body:
                return self._confirm(body["confirmation_id"])
            last = self._last
            if not last or body.get("frame_id") != last.identifier:
                raise ScreenStale
            self._last = None
            if time.monotonic() >= last.expires:
                raise ScreenStale
            state, pixels, *_ = self._snapshot()
            if state != last.state or pixels != last.pixels:
                raise ScreenStale
            _, focus, view = state
            if "text" in body:
                if not focus:
                    raise ScreenStale
                session, context, node = focus
                obj = self._call("DOM.resolveNode", {
                    "backendNodeId": node, "executionContextId": context,
                }, session)["object"]["objectId"]
            self._top()
            self._check()
            if time.monotonic() >= last.expires:
                raise ScreenStale
            self._private_loaders.add(self._binding[1])
            try:
                if "text" in body:
                    result = self._call("Runtime.callFunctionOn", {
                        "objectId": obj, "functionDeclaration": _INSERT, "silent": True,
                        "arguments": [{"value": body["text"]}], "returnByValue": True,
                    }, session)
                    self._call("Runtime.releaseObject", {"objectId": obj}, session)
                    status = result["result"].get("value")
                    if status == "stale":
                        raise ScreenStale
                    if status != "applied":
                        raise ScreenUnconfirmed
                elif "scroll" in body:
                    self._call("Input.dispatchMouseEvent", {
                        "type": "mouseWheel", "x": view["clientWidth"] / 2,
                        "y": view["clientHeight"] / 2, "deltaX": 0, "deltaY": body["scroll"],
                    })
                else:
                    point = {"x": view["clientWidth"] * body["x"], "y": view["clientHeight"] * body["y"],
                             "button": "left", "clickCount": 1}
                    self._call("Input.dispatchMouseEvent", {**point, "type": "mousePressed", "buttons": 1})
                    self._check()
                    self._top()
                    self._check()
                    self._call("Input.dispatchMouseEvent", {**point, "type": "mouseReleased"})
                self._check()
            except ScreenStale:
                if "text" in body:
                    raise
                raise ScreenUnconfirmed from None
            except Exception:
                raise ScreenUnconfirmed from None
