"""격리 탭을 인증 화면에 인계하고 검증을 마친 탭만 같은 세션에 돌려준다."""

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

    def handoff(self, sessions, key, live, *, resume_live=None):
        from .secure_screen import SecureScreen

        # 인증 중에는 세션 예약과 화면 등록을 함께 유지한다.
        with self._lock:
            if self._stopped or key in self._active:
                raise PermissionError
            self._active[key] = None

        def current():
            with self._lock:
                if self._stopped:
                    return False
            return live()

        tab = None

        def release():
            if tab is not None:
                sessions.release(key, tab)
            with self._lock:
                del self._active[key]

        def resume():
            if resume_live is None or not resume_live():
                raise PermissionError
            with self._lock:
                if self._stopped:
                    raise PermissionError
                sessions.return_idle(key, tab)

        with ExitStack() as cleanup:
            cleanup.callback(release)
            tab, binding = sessions.take(key, current)
            broker = tab.broker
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
                screen.resume_live = resume_live
                screen.on_resume = resume
                screen.on_closed = release
                cleanup.pop_all()
            return screen

    def shutdown(self):
        with ExitStack() as cleanup, self._lock:
            self._stopped = True
            for close in self._active.values():
                if close is not None:
                    cleanup.callback(close)
