"""격리 탭을 전달 사이에 유지하고 인증 화면에 인계한 동안에는 예약을 유지한다."""

from contextlib import ExitStack
from dataclasses import dataclass
from threading import Lock, Timer
from time import monotonic, sleep

from . import secure_screen_launch
from .secure_browser_broker import SecureBrowserBroker
from .secure_browser_runtime import SecureBrowserRuntime

_MAX_SESSIONS = 4
_IDLE_SECONDS = 300
_LOAD_SECONDS = 10


@dataclass
class _Tab:
    broker: SecureBrowserBroker | None = None
    target: str | None = None
    timer: Timer | None = None  # None이면 열기·조작·인계 중
    deadline: float = 0


class SecureBrowserSessions:
    """키는 호출자가 원 전달에서 검증한 (프로필, 세션, 주제, 개정 번호)다."""

    def __init__(self):
        self._lock = Lock()
        self._tabs = {}
        self._stopped = False

    def blocks_preview(self, profile, topic_id):
        with self._lock:
            if profile is None:  # 주 화면 전체
                return self._stopped or any(tab.timer is None for tab in self._tabs.values())
            return any(key[0] == profile and key[2] == topic_id for key in self._tabs)

    def _expire(self, key, tab):
        with self._lock:
            if (self._tabs.get(key) is not tab or tab.timer is None
                    or monotonic() < tab.deadline):
                return
            del self._tabs[key]
        tab.broker.shutdown()

    def _reserve(self, key, opening):
        with self._lock:
            if self._stopped:
                raise PermissionError
            tab = self._tabs.get(key)
            if opening:
                if tab is not None or len(self._tabs) >= _MAX_SESSIONS:
                    raise PermissionError
                self._tabs[key] = tab = _Tab()
            else:
                if tab is None or tab.timer is None or monotonic() >= tab.deadline:
                    raise PermissionError
                tab.timer.cancel()
                tab.timer = None
            return tab

    def _check(self, key, tab, live):
        if not live():
            raise PermissionError
        with self._lock:
            if self._tabs.get(key) is not tab:
                raise PermissionError

    def _open(self, key, tab, url, live):
        url = secure_screen_launch.validate_public_url(url)
        self._check(key, tab, live)
        runtime = SecureBrowserRuntime(secure_screen_launch.browser_executable())
        try:
            broker = SecureBrowserBroker(runtime)
            with self._lock:
                if self._tabs.get(key) is not tab:
                    raise PermissionError
                tab.broker = broker
        except BaseException:
            runtime.close()
            raise
        client = broker.connect_ai()
        self._check(key, tab, live)
        tab.target = client.open(url)
        deadline = monotonic() + _LOAD_SECONDS
        while True:
            self._check(key, tab, live)
            try:
                client.binding(tab.target)
                return {"status": "ok"}
            except RuntimeError:
                if not runtime.alive or monotonic() >= deadline:
                    raise
                sleep(0.05)

    def execute(self, key, args, live) -> dict:
        opening = args["action"] == "open"
        if not live() or (opening and args.keys() != {"action", "url"}):
            raise PermissionError
        tab = self._reserve(key, opening)
        try:
            if opening:
                result = self._open(key, tab, args["url"], live)
            else:
                client = tab.broker.connect_ai()
                self._check(key, tab, live)
                result = client.act(tab.target, args)
            if not live():
                raise PermissionError
            self.return_idle(key, tab)
            return result
        except BaseException:
            self._discard(key, tab)
            raise

    def take(self, key, live):
        if not live():
            raise PermissionError
        tab = self._reserve(key, False)
        try:
            binding = tab.broker.connect_ai().binding(tab.target)
            self._check(key, tab, live)
            return tab, binding
        except BaseException:
            self._discard(key, tab)
            raise

    def return_idle(self, key, tab):
        # 예약 객체를 교체해 이전 만료 콜백과 화면 종료가 복귀한 탭에 닿지 않게 한다.
        with self._lock:
            if self._tabs.get(key) is not tab:
                raise PermissionError
            idle = _Tab(tab.broker, tab.target, deadline=monotonic() + _IDLE_SECONDS)
            idle.timer = Timer(_IDLE_SECONDS, self._expire, (key, idle))
            idle.timer.daemon = True
            idle.timer.start()
            self._tabs[key] = idle

    def release(self, key, tab):
        with self._lock:
            if self._tabs.get(key) is not tab:
                return False
            del self._tabs[key]
            return True

    def _discard(self, key, tab):
        if self.release(key, tab) and tab.broker is not None:
            tab.broker.shutdown()

    def shutdown(self):
        with ExitStack() as cleanup, self._lock:
            self._stopped = True
            for tab in self._tabs.values():
                if tab.timer is not None:
                    tab.timer.cancel()
                if tab.broker is not None:
                    cleanup.callback(tab.broker.shutdown)
            self._tabs.clear()
