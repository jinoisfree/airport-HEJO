"""Own only the child process and pipes created for each delivery."""

import ctypes
import math
import sys
import threading
import time

from .. import device_contract, device_isolation
from .pipe import Deadline, Window


def _memory_available():
    if sys.platform != "darwin":
        return False
    level = ctypes.c_int()
    size = ctypes.c_size_t(ctypes.sizeof(level))
    status = ctypes.CDLL(None).sysctlbyname(
        b"kern.memorystatus_vm_pressure_level", ctypes.byref(level), ctypes.byref(size), None, 0
    )
    return status == 0 and level.value == 1  # DISPATCH_MEMORYPRESSURE_NORMAL


def _failure(error):
    return {"ok": False, "error": error}


class WindowManager:
    def __init__(self, limit=2):
        self._limit = limit
        self._changed = threading.Condition()
        self._windows = {}
        self._closed = {}
        self._shutdown = False

    def execute(self, delivery_id: str, request: dict) -> dict:
        op, payload = request.get("op"), request.get("payload")
        expires, key = request.get("expires_at"), request.get("id")
        if (not delivery_id or not isinstance(key, str) or not key
                or request.get("delivery_id", delivery_id) != delivery_id
                or op not in ("observe", "click", "type")
                or not device_contract.valid(dict(op=op, payload=payload))
                or type(expires) not in (int, float) or not math.isfinite(expires)
                or expires > time.time() + 60):
            return _failure("denied")
        deadline = Deadline(expires)
        app = payload["app"]
        with self._changed:
            while True:
                self._expire()
                if self._shutdown or delivery_id in self._closed:
                    return _failure("cancelled")
                remaining = deadline.remaining()
                if remaining <= 0:
                    return _failure("timeout")
                window = self._windows.get(delivery_id)
                if window is not None:
                    if window.app != app:
                        return _failure("denied")
                    break
                target = device_isolation.resolve(app)
                if target is None:
                    return _failure("unavailable")
                if len(self._windows) >= self._limit:
                    self._reap_exited()
                if len(self._windows) < self._limit and _memory_available():
                    window = Window(app, target)
                    self._windows[delivery_id] = window
                    break
                self._changed.wait(min(remaining, 0.25))

        if not window.lock.acquire(timeout=max(0, deadline.remaining())):
            return _failure("timeout")
        try:
            if key in window.requests:
                return _failure("denied")
            window.requests.add(key)
            return self._run(delivery_id, window, op, payload, deadline)
        finally:
            window.lock.release()

    def frame(self, delivery_id: str) -> str | None:
        with self._changed:
            window = self._windows.get(delivery_id)
        # Never queue a preview behind a command or create a window for it.
        if window is None or not window.lock.acquire(blocking=False):
            return None
        try:
            if window.process is None:
                return None
            return self._run(delivery_id, window, "frame", {}, Deadline(time.time() + 5)).get("jpeg")
        finally:
            window.lock.release()

    def _run(self, delivery_id, window, op, payload, deadline):
        try:
            window.check(deadline)
            if device_isolation.resolve(window.app) != window.target:
                self._retire(delivery_id, window)
                return _failure("unavailable")
            if window.process is None:
                window.start()
                opening = window.exchange("open", {"app": window.app, "url": window.target[1]}, deadline)
                if not opening["ok"]:
                    self._retire(delivery_id, window)
                    return opening
            reply = window.exchange(op, payload, deadline)
            if reply.get("error") == "timeout":
                self._retire(delivery_id, window)
            return reply
        except InterruptedError:
            error = "cancelled"
        except TimeoutError:
            error = "timeout"
        except (OSError, ValueError, RecursionError, MemoryError):
            error = "failed"
        self._retire(delivery_id, window)
        return _failure(error)

    def _reap_exited(self):
        # Never wait for a busy window while holding the registry lock.
        for delivery_id, window in list(self._windows.items()):
            if window.lock.acquire(blocking=False):
                try:
                    if window.process is not None and window.process.poll() is not None:
                        self._retire(delivery_id, window)
                finally:
                    window.lock.release()

    def _retire(self, delivery_id, window):
        # Caller holds this window's lock. Keep its slot until wait() reaps it.
        window.cancelled.set()
        window.stop()
        with self._changed:
            if self._windows.get(delivery_id) is not window:
                return
            self._mark_closed(delivery_id)
            self._windows.pop(delivery_id, None)
            self._changed.notify_all()

    def _expire(self):
        while self._closed:
            oldest = next(iter(self._closed))
            if self._closed[oldest] > time.monotonic():
                break
            del self._closed[oldest]

    def _mark_closed(self, delivery_id):
        # The broker revokes further dispatches. Cover requests already handed
        # off to a worker for their entire maximum remaining lifetime.
        self._expire()
        self._closed.pop(delivery_id, None)
        self._closed[delivery_id] = time.monotonic() + 60

    def close(self, delivery_id: str):
        with self._changed:
            self._mark_closed(delivery_id)
            window = self._windows.get(delivery_id)
            if window is not None:
                window.cancelled.set()
            self._changed.notify_all()
        if window is not None:
            with window.lock:
                self._retire(delivery_id, window)

    def shutdown(self):
        with self._changed:
            self._shutdown = True
            deliveries = list(self._windows)
            for window in self._windows.values():
                window.cancelled.set()
            self._changed.notify_all()
        for delivery_id in deliveries:
            self.close(delivery_id)
