"""서버의 현재 탭 제어권과 격리 탭 인계의 수명을 관리한다."""

from contextlib import ExitStack
from threading import Event, Lock


class ScreenStale(Exception):
    """입력을 보내지 않았다. 새 화면이 필요하다."""


class ScreenUnavailable(ScreenStale):
    """문서를 확인하기 전에 브라우저 연결이 끊기거나 지연됐다."""


class ScreenUnconfirmed(Exception):
    """입력을 보냈을 수 있다. 재전송하지 않는다."""


class _PendingTab:
    """도움 요청을 먼저 알린다. 첫 화면이 올 때까지 GET마다 원래 탭 증명을 확인한다."""

    def __init__(self, connect):
        self._connect = connect
        self._lock = Lock()
        self._tab = None
        self._ready = False
        self.on_closed = None

    def stream_capture(self):
        return self.capture(stream=True)

    def stop_stream(self):
        if self._tab is not None:
            self._tab.stop_stream()

    @property
    def live(self):
        """연속 전송 중인 탭(표시 전용 그림을 받을 수 있음). 첫 화면 전이거나 연속 전송이 끝났으면 None."""
        tab = self._tab
        return tab if tab is not None and getattr(tab, "streaming", False) else None

    def capture(self, *, stream=False):
        # 단건 조회와 입력은 SecureInputs가 직렬화한다. 연결을 기다리는 동안에도 취소할 수 있다.
        # 연속 전송의 재확인(stream)은 휠과 겹칠 수 있어 확인이 끝날 때까지 이전 판정을 유지한다(탭이 휠을 다시 확인한다).
        if self._tab is not None:
            if not stream:
                self._ready = False
            try:
                frame = self._tab.stream_capture() if stream else self._tab.capture()
            except BaseException:
                self._ready = False
                raise
            if frame is not None:
                # 연속 전송의 휠은 재확인과 겹칠 수 있다. 이번에 발급하지 않은 화면(None)은 이전 판정을 유지한다.
                self._ready = "frame_id" in frame
            return frame
        self._ready = False
        with ExitStack() as cleanup:
            tab = self._connect()
            cleanup.callback(tab.close)
            # 연결 확인과 첫 화면 사이의 문서 전환도 허용하지 않는다.
            frame = tab.stream_capture() if stream else tab.capture()
            if frame is None or ("frame_id" not in frame and frame.get("state") != "preview"):
                raise ScreenStale
            with self._lock:
                if self.on_closed is None:
                    raise ScreenStale
                tab.on_closed = self.on_closed
                self._tab = tab
                self._ready = "frame_id" in frame
                cleanup.pop_all()
            return frame

    def apply(self, body):
        if self._tab is None or (not self._ready and "confirmation_id" not in body):
            raise ScreenStale
        self._tab.apply(body)

    @property
    def wheel_target(self):
        return self._tab.wheel_target if self._ready else None

    def wheel(self, body):
        if not self._ready:
            raise ScreenStale
        self._tab.wheel(body)

    def complete(self):
        self.close()
        if not self._ready:
            raise ScreenStale

    def close(self):
        with self._lock:
            release, self.on_closed = self.on_closed, None
        if release is not None:
            try:
                if self._tab is not None:
                    self._tab.close()
            finally:
                release()


class SecureScreens:
    def __init__(self):
        self._lock = Lock()
        self._active = {}
        self._direct = None
        self._stopped = False

    def blocks_preview(self, profile, topic_id):
        with self._lock:
            if profile is None:  # 주 화면 전체
                return self._stopped or self._direct is not None or bool(self._active)
            # 서로 다른 프로필도 같은 브라우저에 연결될 수 있다.
            return self._direct is not None or any(
                key[0] == profile and key[2] == topic_id for key in self._active)

    def direct(self, key, cdp_url, binding, live, *, allow_delay=False):
        from .browser_cdp import DirectTab

        # CDP 연결 중에도 다른 요청이나 일반 미리보기가 끼어들지 못하게 한다.
        reservation = object()
        with self._lock:
            if self._stopped or self._active:
                raise PermissionError
            self._direct = reservation
            self._active[key] = None

        def current():
            if not live():
                return False
            with self._lock:
                return not self._stopped and self._direct is reservation

        def release():
            with self._lock:
                if self._direct is reservation:
                    self._direct = None
                    del self._active[key]

        activation = Event()

        def connect():
            if not current():
                raise PermissionError
            return DirectTab(cdp_url, binding, current, activation=activation)

        with ExitStack() as cleanup:
            cleanup.callback(release)
            # 도움 요청은 첫 화면을 받기 전까지 입력과 완료를 모두 잠근다.
            tab = _PendingTab(connect) if allow_delay else connect()
            cleanup.callback(tab.close)
            if not current():
                raise PermissionError
            with self._lock:
                if self._stopped:
                    raise PermissionError
                tab.on_closed = release
                self._active[key] = tab.close
                cleanup.pop_all()
            return tab

    def handoff(self, sessions, key, live, *, resume_live=None):
        from .secure_screen import SecureScreen

        # 인증 중에는 세션 예약과 화면 등록을 함께 유지한다.
        with self._lock:
            if self._stopped or self._direct is not None or key in self._active:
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
