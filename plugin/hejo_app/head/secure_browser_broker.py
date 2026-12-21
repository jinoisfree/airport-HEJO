"""격리 브라우저의 유일한 pipe 소유자. AI에는 세션·CDP·이벤트를 주지 않는다."""

from __future__ import annotations

import re
import secrets
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass
from functools import partial
from typing import TYPE_CHECKING
from urllib.parse import urlsplit

from .secure_screen_guard import ScreenGuard

if TYPE_CHECKING:
    from .secure_browser_runtime import SecureBrowserRuntime


@dataclass(frozen=True, slots=True)
class SecureBrowserAI:
    """신뢰한 호출부에서 사용자 지정 URL을 전달한다. 외부 도구에 객체를 직렬화하지 않는다."""

    open: Callable[[str], str]
    tabs: Callable[[], list[str]]
    binding: Callable[[str], tuple[str, str]]
    act: Callable[[str, dict], dict]


# 최상위 격리 세계 안에만 노드와 클릭 함수를 둔다. 페이지 속성·URL·폼 값은 반환하지 않는다.
_READ = r"""function () {
    const excluded = 'input,textarea,select,option,[contenteditable],iframe,script,style,code,pre,' +
                     'output,[role=textbox],[aria-hidden=true],[inert]';
    const sensitive = /password|passcode|secret|cookie|token|otp|\bpin\b|verification\s*code|비밀|인증\s*(번호|코드)|쿠키|토큰|(?:\d[\s-]*){4}|[A-Za-z0-9_-]{24,}/i;
    const visible = el => !el.closest(excluded) && !el.isContentEditable &&
        el.checkVisibility({opacityProperty:true, visibilityProperty:true}) &&
        getComputedStyle(el).webkitTextSecurity === 'none';
    const inView = r => r.width && r.height && r.bottom > 0 && r.right > 0 &&
                        r.top < innerHeight && r.left < innerWidth;
    function text(root, limit) {
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const range = document.createRange();
        let result = '';
        for (let node, i = 0; i < 5000 && (node = walker.nextNode()); i++) {
            const value = node.data.trim();
            if (!value || !visible(node.parentElement)) continue;
            range.selectNodeContents(node);
            const r = range.getBoundingClientRect();
            if (!inView(r)) continue;
            const hit = document.elementFromPoint(
                (Math.max(0,r.left)+Math.min(innerWidth,r.right))/2,
                (Math.max(0,r.top)+Math.min(innerHeight,r.bottom))/2);
            if (hit !== node.parentElement) continue;
            if (sensitive.test(value)) continue;
            result += (result ? ' ' : '') + value;
            if (result.length >= limit) break;
        }
        return sensitive.test(result) ? '' : result.slice(0, limit);
    }
    function destination(el) {
        if (el instanceof HTMLAnchorElement) return el.href;
        if (el.form && el.type === 'submit') return el.hasAttribute('formaction') ? el.formAction : el.form.action;
        return location.href;
    }
    function label(el) {
        if (!el.isConnected || el.ownerDocument !== document || !visible(el) ||
            el.matches(':disabled,[aria-disabled=true]') || el.querySelector(excluded)) return '';
        const url = destination(el);
        const target = el.target || el.formTarget || el.form?.target ||
                       document.querySelector('base[target]')?.target;
        if (!url.startsWith(location.origin + '/') && !url.startsWith('https://') ||
            target && target.toLowerCase() !== '_self' || el.hasAttribute('download')) return '';
        const r = el.getBoundingClientRect();
        if (!inView(r) || !el.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2))) return '';
        return text(el, 100);
    }
    const nodes = [], labels = [];
    for (const el of document.querySelectorAll('button,a[href]')) {
        if (!(el instanceof HTMLElement)) continue;
        const name = label(el);
        if (!name) continue;
        labels.push(name);
        nodes.push({el, href:destination(el)});
        if (labels.length === 40) break;
    }
    globalThis.clickSaved = index => {
        const {el, href} = nodes[index];
        if (label(el) !== labels[index] || href !== destination(el)) return false;
        HTMLElement.prototype.click.call(el);
        return true;
    };
    return {text:text(document.body, 4000), labels};
}"""
_CLICK = "function (index) { return globalThis.clickSaved(index); }"
_SCROLL = "function (delta) { window.scrollBy({top:delta, behavior:'instant'}); return true; }"


@dataclass
class _Snapshot:
    session: str
    context: int
    binding: tuple[str, str]
    refs: dict[str, int]


def _origin(url: str, test_origin: str | None) -> str:
    if type(url) is not str or re.search(r"[\\\x00-\x20\x7f]", url):
        raise PermissionError
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError:
        raise PermissionError from None
    if not parts.hostname or parts.username is not None or port == 0:
        raise PermissionError
    if parts.scheme == "https" and re.fullmatch(r"[a-zA-Z0-9.-]+(:[0-9]+)?", parts.netloc):
        suffix = "" if port in (None, 443) else f":{port}"
        return f"https://{parts.hostname}{suffix}"
    if test_origin and f"{parts.scheme}://{parts.netloc}" == test_origin:
        return test_origin
    raise PermissionError


class SecureBrowserBroker:
    """한 런타임을 한 번만 소유한다. 호출부는 사용하지 않은 런타임도 shutdown으로 버린다."""

    def __init__(self, runtime: SecureBrowserRuntime, *, test_origin: str | None = None):
        if test_origin is not None:
            if not re.fullmatch(r"http://127\.0\.0\.1:[1-9][0-9]{0,4}", test_origin):
                raise ValueError
            if urlsplit(test_origin).port == 9119:
                raise ValueError
            if hasattr(runtime, "allow_test_origin"):
                runtime.allow_test_origin(test_origin)
        self._test_origin = test_origin
        self._runtime = runtime
        self._guard = ScreenGuard()
        self._revoked = threading.Event()
        self._serial = threading.Lock()
        self._snapshot: _Snapshot | None = None
        self._user_sessions: set[str] = set()
        self._protected: set[tuple[str, str]] = set()
        self._observed: set[tuple[str, str]] = set()
        self._page: tuple[str, str] | None = None
        self._guard.open_ai()

    def _check_ai(self) -> None:
        if self._revoked.is_set() or not self._runtime.alive:
            raise PermissionError

    def connect_ai(self) -> SecureBrowserAI:
        with self._guard.ai() as generation:
            self._check_ai()
            return SecureBrowserAI(
                partial(self._open, generation), partial(self._tabs, generation),
                partial(self._binding, generation), partial(self._act, generation),
            )

    def _open(self, generation: int, url: str) -> str:
        with self._serial, self._guard.ai(generation):
            self._check_ai()
            if self._page is not None:
                raise PermissionError
            origin = _origin(url, self._test_origin)
            # 새 런타임의 시작 탭만 닫는다. 사이트가 연 창은 빈 창도 모호한 대상으로 본다.
            initial = self._runtime.call("Target.getTargets")["targetInfos"]
            pages = [info for info in initial if info["type"] == "page"]
            if len(pages) > 1 or (pages and pages[0]["url"] != "about:blank"):
                raise PermissionError
            target = self._runtime.call("Target.createTarget", {"url": url})["targetId"]
            if not isinstance(target, str) or not target:
                raise RuntimeError
            if pages:
                blank = pages[0]["targetId"]
                self._runtime.call("Target.closeTarget", {"targetId": blank})
                deadline = time.monotonic() + 2
                while (remaining := self._pages()) != [target]:
                    if sorted(remaining) != sorted([target, blank]) or time.monotonic() >= deadline:
                        raise PermissionError
                    time.sleep(0.01)
            self._page = target, origin
            return target

    def _pages(self) -> list[str]:
        targets = self._runtime.call("Target.getTargets")["targetInfos"]
        return [info["targetId"] for info in targets if info["type"] == "page"]

    def _tabs(self, generation: int) -> list[str]:
        with self._serial, self._guard.ai(generation):
            self._check_ai()
            return self._pages()

    @property
    def requested_origin(self) -> str:
        if self._page is None:
            raise PermissionError
        return self._page[1]

    def document_origin(self, frame: dict) -> str:
        # 시작 직후 리디렉션도 문서 출처만 검증한다. 사용자 승인은 화면에서 따로 확인한다.
        origin = _origin(frame["url"], self._test_origin)
        if frame["securityOrigin"] != origin:
            raise PermissionError
        return origin

    def _require_page(self, target: str) -> None:
        if (type(target) is not str or not self._page or self._page[0] != target
                or self._pages() != [target]):
            raise PermissionError

    def _attach(self, target: str) -> str:
        self._require_page(target)
        session = self._runtime.call(
            "Target.attachToTarget", {"targetId": target, "flatten": True},
        )["sessionId"]
        if not isinstance(session, str) or not session:
            raise RuntimeError
        return session

    def _frame(self, session: str, target: str) -> tuple[str, str] | None:
        frame = self._runtime.call("Page.getFrameTree", None, session)["frameTree"]["frame"]
        loader = frame.get("loaderId")
        if (frame["id"] != target or "parentId" in frame or frame.get("unreachableUrl")
                or frame["url"] in ("", ":", "about:blank")
                or not isinstance(loader, str) or not loader):
            return None
        self.document_origin(frame)
        # 탐색 기록에서 인증 문서가 복구돼도 AI가 다시 읽거나 조작할 수 없다.
        if (target, loader) in self._protected:
            raise PermissionError
        return target, loader

    def _document(self, target: str) -> tuple[str, str] | None:
        session = self._attach(target)
        try:
            return self._frame(session, target)
        finally:
            self._runtime.call("Target.detachFromTarget", {"sessionId": session})

    def _binding(self, generation: int, target_id: str) -> tuple[str, str]:
        with self._serial, self._guard.ai(generation):
            self._check_ai()
            binding = self._document(target_id)
        if binding is None:
            # createTarget 직후 빈 문서는 다시 확인할 수 있다.
            raise RuntimeError
        return binding

    def _detach_snapshot(self) -> None:
        if self._snapshot is not None:
            snapshot, self._snapshot = self._snapshot, None
            self._runtime.call("Target.detachFromTarget", {"sessionId": snapshot.session})

    def _new_snapshot(self, target: str) -> _Snapshot:
        session = self._attach(target)
        try:
            binding = self._frame(session, target)
            if binding is None:
                raise PermissionError
            context = self._runtime.call("Page.createIsolatedWorld", {
                "frameId": target,
            }, session)["executionContextId"]
            return _Snapshot(session, context, binding, {})
        except BaseException:
            self._runtime.call("Target.detachFromTarget", {"sessionId": session})
            raise

    def _act(self, generation: int, target: str, args: dict) -> dict:
        with self._serial, self._guard.ai(generation):
            self._check_ai()
            if type(args) is not dict:
                raise PermissionError
            action = args.get("action")
            if action == "click" and args.keys() == {"action", "ref"}:
                snapshot = self._snapshot
                ref = args["ref"]
                if snapshot is None or type(ref) is not str or ref not in snapshot.refs:
                    raise PermissionError
                function, values = _CLICK, [snapshot.refs[ref]]
            else:
                self._detach_snapshot()
                delta = args.get("delta")
                if action == "read" and args.keys() == {"action"}:
                    function, values = _READ, []
                elif (action == "scroll" and args.keys() == {"action", "delta"}
                      and type(delta) is int and 0 < abs(delta) <= 800):
                    function, values = _SCROLL, [delta]
                else:
                    raise PermissionError
                snapshot = self._snapshot = self._new_snapshot(target)
            keep = False
            try:
                self._require_page(target)
                if self._frame(snapshot.session, target) != snapshot.binding:
                    raise PermissionError
                self._check_ai()
                result = self._runtime.call("Runtime.callFunctionOn", {
                    "executionContextId": snapshot.context, "functionDeclaration": function,
                    "arguments": [{"value": value} for value in values], "returnByValue": True,
                }, snapshot.session)
                self._require_page(target)
                self._check_ai()
                if "exceptionDetails" in result:
                    raise PermissionError
                value = result["result"]["value"]
                if action != "read":
                    if value is not True:
                        raise PermissionError
                    return {"status": "ok"}
                if self._frame(snapshot.session, target) != snapshot.binding:
                    raise PermissionError
                if (type(value) is not dict or type(value.get("text")) is not str
                        or len(value["text"]) > 4000 or type(value.get("labels")) is not list
                        or len(value["labels"]) > 40
                        or any(type(label) is not str or not 0 < len(label) <= 100
                               for label in value["labels"])):
                    raise PermissionError
                controls = []
                for index, label in enumerate(value["labels"]):
                    ref = secrets.token_hex(16)
                    snapshot.refs[ref] = index
                    controls.append({"ref": ref, "label": label})
                keep = bool(controls)
                return {"status": "ok", "text": value["text"], "controls": controls}
            finally:
                if not keep:
                    self._detach_snapshot()

    def _verify_binding(self, binding: tuple[str, str]) -> None:
        if (type(binding) is not tuple or len(binding) != 2
                or any(type(item) is not str or not item for item in binding)
                or not self._runtime.alive or self._document(binding[0]) != binding):
            raise PermissionError

    def acquire(self, binding: tuple[str, str]) -> str:
        # 모든 AI 객체를 취소한 뒤 임시 세션의 detach 응답까지 기다린다.
        try:
            token = self._guard.acquire(self._revoked.set)
        except TimeoutError:
            self.shutdown()
            raise
        try:
            with self._guard.user(token):
                self._detach_snapshot()
                self._verify_binding(binding)
                self._protected.add(binding)
            return token
        except Exception:
            self.shutdown()
            raise

    def user_cdp(self, token: str, method: str, params: dict | None = None,
                 session_id: str | None = None) -> dict:
        with self._guard.user(token):
            try:
                result = self._runtime.call(method, params, session_id)
                if method == "Target.attachToTarget":
                    self._user_sessions.add(result["sessionId"])
                elif method == "Target.detachFromTarget":
                    self._user_sessions.discard(params["sessionId"])
                elif method == "Page.getFrameTree":
                    frame = result["frameTree"]["frame"]
                    if frame["id"] == self._page[0]:
                        self._observed.add((frame["id"], frame["loaderId"]))
                elif method == "Target.getTargets":
                    pages = [item["targetId"] for item in result["targetInfos"] if item["type"] == "page"]
                    if pages != [self._page[0]]:
                        raise PermissionError
                return result
            except Exception:
                self.shutdown()
                raise

    def resume(self, token: str, binding: tuple[str, str]) -> None:
        """화면 담당이 승인한 새 문서를 다시 확인하고 새 연결만 허용한다."""
        def verify() -> None:
            try:
                for session in self._user_sessions:
                    self._runtime.call("Target.detachFromTarget", {"sessionId": session})
                self._user_sessions.clear()
                self._verify_binding(binding)
                self._require_page(binding[0])
                self._observed.discard(binding)
                self._protected.update(self._observed)
                self._observed.clear()
                self._revoked.clear()
            except BaseException:
                self.shutdown()
                raise

        self._guard.resume(token, verify)

    def close(self, token: str) -> None:
        self._guard.close(token)
        self.shutdown()

    def shutdown(self) -> None:
        self._revoked.set()
        self._runtime.close()
