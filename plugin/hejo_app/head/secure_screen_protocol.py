"""웹 UI가 소유하는 격리 작업 탭. 모델이나 일반 CDP 주소로 브라우저를 등록하지 않는다."""

import json
import logging
import secrets
from contextlib import contextmanager
from threading import Lock, Thread
from time import monotonic, sleep


class ScreenStale(Exception):
    """입력을 보내지 않았다. 새 화면이 필요하다."""


class ScreenUnconfirmed(Exception):
    """입력을 보냈을 수 있다. 재전송하지 않는다."""


class _TabProbe:
    """호스트가 작업 측에 넘기는 한 번의 Page.getFrameTree 전용 채널."""

    def __init__(self, client, binding):
        from websockets.sync.server import serve

        self._client = client
        self._binding = binding
        self._lock = Lock()
        self._closed = False
        self._connection = None
        self.confirmed = False
        path = "/devtools/page/" + secrets.token_urlsafe(32)

        def authorize(connection, request):
            if not secrets.compare_digest(request.path.encode(), path.encode()):
                return connection.respond(404, "")
            with self._lock:
                if self._closed or self._connection is not None:
                    return connection.respond(404, "")
                self._connection = connection
            return None

        # 프레임·주소를 진단 기록에 남기지 않는다.
        quiet = logging.Logger("secure-screen-probe")
        quiet.disabled = True
        self._server = serve(self._probe, "127.0.0.1", 0, process_request=authorize,
                             origins=[None], compression=None, max_size=1024, max_queue=1,
                             open_timeout=2, close_timeout=1, logger=quiet)
        port = self._server.socket.getsockname()[1]
        self.endpoint = f"ws://127.0.0.1:{port}{path}"
        self._thread = Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def _probe(self, connection):
        # 원격 명령을 전달하지 않는다. 필요한 두 필드만 새 응답으로 만든다.
        packet = json.loads(connection.recv(timeout=5), object_pairs_hook=tuple)
        if not isinstance(packet, tuple):
            return
        request = dict(packet)
        if (len(packet) != len(request) or type(request.get("id")) is not int
                or request.keys() - {"method", "id", "params"} or request.get("params", ()) != ()
                or request.get("method") != "Page.getFrameTree"):
            return
        frame, document = self._client.binding(self._binding[0])
        if (frame, document) != self._binding:
            return
        with self._lock:
            if self._closed:
                return
            result = {"frameTree": {"frame": {"id": frame, "loaderId": document}}}
            connection.send(json.dumps({"id": request["id"], "result": result}))
            self.confirmed = True

    def close(self):
        with self._lock:
            if self._closed:
                return
            self._closed = True
            connection = self._connection
        self._server.shutdown()
        if connection is not None:
            connection.close()
        self._thread.join(3)
        if self._thread.is_alive():
            raise TimeoutError


class SecureScreens:
    """신뢰한 실행기가 전달별로 등록하고, 확인된 도구 호출이 한 번 인계받는다."""

    def __init__(self):
        self._lock = Lock()
        self._pending = {}
        self._claimed = set()
        self._probes = {}
        self._stopped = False

    def shutdown(self):
        with self._lock:
            self._stopped = True
            active = tuple(self._pending.values())
            probes = tuple(self._probes.values())
            self._probes.clear()
            self._pending.clear()
            self._claimed.clear()
        for broker in active:
            broker.shutdown()
        for probe in probes:
            probe.close()

    @contextmanager
    def work_tab(self, profile, session, delivery_id, **options):
        """실행기는 작업 도구에 이 주소만 전달한다. 카드 종료까지 문맥을 유지한다."""
        key = (profile, session, delivery_id)
        with self._launch(*key, **options) as (client, binding):
            probe = _TabProbe(client, binding)
            try:
                with self._lock:
                    if self._stopped or key in self._claimed:
                        raise PermissionError
                    self._probes[key] = probe
                yield probe.endpoint
            finally:
                with self._lock:
                    self._probes.pop(key, None)
                probe.close()

    @contextmanager
    def _launch(self, profile, session, delivery_id, *, executable, url, test_origin=None):
        """신뢰한 호스트가 작업 시작 전에 선택한 사이트를 연다. 기존 브라우저 상태는 복사하지 않는다."""
        from .secure_browser_broker import SecureBrowserBroker
        from .secure_browser_runtime import SecureBrowserRuntime

        runtime = SecureBrowserRuntime(executable)
        try:
            broker = SecureBrowserBroker(runtime, test_origin=test_origin)
            with self._provision(profile, session, delivery_id, broker) as client:
                target = client.open(url)
                deadline = monotonic() + 10
                while True:
                    try:
                        binding = client.binding(target)
                        break
                    except RuntimeError:
                        if not runtime.alive or monotonic() >= deadline:
                            raise
                        sleep(0.05)
                yield client, binding
        finally:
            runtime.close()

    @contextmanager
    def _provision(self, profile, session, delivery_id, broker):
        key = (profile, session, delivery_id)
        with self._lock:
            if self._stopped or key in self._pending or not all(key):
                raise PermissionError
            self._pending[key] = broker
        try:
            yield broker.connect_ai()
        finally:
            with self._lock:
                if self._pending.get(key) is broker:
                    del self._pending[key]
                    self._claimed.discard(key)
            broker.shutdown()

    def claim(self, profile, session, delivery_id, binding, live):
        from .secure_screen import SecureScreen

        key = (profile, session, delivery_id)
        if not live():
            raise PermissionError
        with self._lock:
            broker = self._pending.get(key)
            if broker is None or key in self._claimed:
                raise PermissionError
            self._claimed.add(key)
            probe = self._probes.pop(key, None)
        try:
            if probe is None:
                raise PermissionError
            probe.close()
            if not probe.confirmed:
                raise PermissionError

            def active():
                with self._lock:
                    registered = self._pending.get(key) is broker
                return registered and live()

            return SecureScreen(broker, binding, active)
        except BaseException:
            broker.shutdown()
            raise
