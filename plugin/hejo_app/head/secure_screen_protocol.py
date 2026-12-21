"""서버가 소유한 격리 탭을 인증 화면에 한 번만 인계한다."""

from contextlib import ExitStack
from threading import Lock


class ScreenStale(Exception):
    """입력을 보내지 않았다. 새 화면이 필요하다."""


class ScreenUnconfirmed(Exception):
    """입력을 보냈을 수 있다. 재전송하지 않는다."""


class SecureScreens:
    def __init__(self):
        self._lock = Lock()
        self._active = {}
        self._stopped = False

    def blocks_preview(self, profile, topic_id):
        with self._lock:
            return any(key[0] == profile and key[2] == topic_id for key in self._active)

    def handoff(self, sessions, key, live):
        from .secure_screen import SecureScreen

        # 세션 표에서 빼기 전에 미리보기를 막는다. 종료 때는 파이프까지 닫은 뒤 푼다.
        with self._lock:
            if self._stopped or key in self._active:
                raise PermissionError
            self._active[key] = None

        def current():
            with self._lock:
                if self._stopped:
                    return False
            return live()

        def release():
            with self._lock:
                del self._active[key]

        with ExitStack() as cleanup:
            cleanup.callback(release)
            broker, binding = sessions.take(key, current)
            cleanup.callback(broker.shutdown)
            with self._lock:
                if self._stopped:
                    raise PermissionError
                self._active[key] = broker.shutdown
            screen = SecureScreen(broker, binding, current)
            with self._lock:
                if self._stopped:
                    raise PermissionError
                self._active[key] = screen.close
                screen.on_closed = release
                cleanup.pop_all()
            return screen

    def shutdown(self):
        with ExitStack() as cleanup, self._lock:
            self._stopped = True
            for close in self._active.values():
                if close is not None:
                    cleanup.callback(close)
