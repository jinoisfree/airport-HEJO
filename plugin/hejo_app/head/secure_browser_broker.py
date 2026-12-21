"""격리 브라우저의 유일한 pipe 소유자. AI에는 세션·CDP·이벤트를 주지 않는다."""

from __future__ import annotations

import re
import threading
from collections.abc import Callable
from dataclasses import dataclass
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
        self._opening = threading.Lock()
        self._page: tuple[str, str] | None = None
        self._guard.open_ai()

    def _check_ai(self) -> None:
        if self._revoked.is_set() or not self._runtime.alive:
            raise PermissionError

    def connect_ai(self) -> SecureBrowserAI:
        with self._guard.ai():
            self._check_ai()
            return SecureBrowserAI(self._open, self._tabs, self._binding)

    def _open(self, url: str) -> str:
        with self._opening, self._guard.ai():
            self._check_ai()
            if self._page is not None:
                raise PermissionError
            origin = _origin(url, self._test_origin)
            target = self._runtime.call("Target.createTarget", {"url": url})["targetId"]
            if not isinstance(target, str) or not target:
                raise RuntimeError
            self._page = target, origin
            return target

    def _pages(self) -> list[str]:
        targets = self._runtime.call("Target.getTargets")["targetInfos"]
        return [info["targetId"] for info in targets if info["type"] == "page"]

    def _tabs(self) -> list[str]:
        with self._guard.ai():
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

    def _document(self, target: str) -> tuple[str, str] | None:
        if (type(target) is not str or not self._page or self._page[0] != target
                or self._pages().count(target) != 1):
            raise PermissionError
        session = self._runtime.call(
            "Target.attachToTarget", {"targetId": target, "flatten": True},
        )["sessionId"]
        if not isinstance(session, str) or not session:
            raise RuntimeError
        try:
            frame = self._runtime.call("Page.getFrameTree", None, session)["frameTree"]["frame"]
            loader = frame.get("loaderId")
            if (frame["id"] != target or "parentId" in frame or frame.get("unreachableUrl")
                    or frame["url"] in ("", ":", "about:blank")
                    or not isinstance(loader, str) or not loader):
                return None
            self.document_origin(frame)
            return target, loader
        finally:
            self._runtime.call("Target.detachFromTarget", {"sessionId": session})

    def _binding(self, target_id: str) -> tuple[str, str]:
        with self._guard.ai():
            self._check_ai()
            binding = self._document(target_id)
        if binding is None:
            # createTarget 직후 빈 문서는 다시 확인할 수 있다.
            raise RuntimeError
        return binding

    def acquire(self, binding: tuple[str, str]) -> str:
        # 모든 AI 객체를 취소한 뒤 임시 세션의 detach 응답까지 기다린다.
        try:
            token = self._guard.acquire(self._revoked.set)
        except TimeoutError:
            self.shutdown()
            raise
        try:
            with self._guard.user(token):
                if (type(binding) is not tuple or len(binding) != 2
                        or any(type(item) is not str or not item for item in binding)
                        or not self._runtime.alive or self._document(binding[0]) != binding):
                    raise PermissionError
            return token
        except Exception:
            self.shutdown()
            raise

    def user_cdp(self, token: str, method: str, params: dict | None = None,
                 session_id: str | None = None) -> dict:
        with self._guard.user(token):
            try:
                return self._runtime.call(method, params, session_id)
            except Exception:
                self.shutdown()
                raise

    def close(self, token: str) -> None:
        self._guard.close(token)
        self.shutdown()

    def shutdown(self) -> None:
        self._revoked.set()
        self._runtime.close()
