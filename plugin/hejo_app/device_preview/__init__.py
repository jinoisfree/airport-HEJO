"""One on-demand preview per broker channel. Never cache an image."""

from collections.abc import Callable
from threading import Lock

from .jpeg import valid_jpeg


class Preview:
    def __init__(self):
        self._lock = Lock()
        self._subscription = 0
        self._run: str | None = None
        self._sequence = 0
        self._pending = False

    def _accept(self, id: str, subscription: int) -> bool:
        # Called under the channel lock. A closed subscription cannot be reopened.
        if not id or type(subscription) is not int or subscription < self._subscription:
            return False
        if subscription > self._subscription:
            self._subscription = subscription
            self._run = id
        return self._run == id

    def frame(self, id: str, subscription: int, capture: Callable[[], str | None]) -> dict:
        with self._lock:
            # A newer subscription supersedes even an in-flight capture.
            if not self._accept(id, subscription) or self._pending:
                return {"frame": None}
            self._pending = True
        try:
            jpeg = capture()
            if not valid_jpeg(jpeg):
                return {"frame": None}
            with self._lock:
                if self._run != id or self._subscription != subscription:
                    return {"frame": None}
                self._sequence += 1
                return {"frame": {"sequence": self._sequence, "jpeg": jpeg}}
        finally:
            with self._lock:
                self._pending = False

    def unsubscribe(self, id: str, subscription: int) -> bool:
        with self._lock:
            # The first frame request may still be in transit.
            if not self._accept(id, subscription):
                return False
            self._run = None
            return True

    def clear(self, id: str) -> None:
        with self._lock:
            if self._run == id:
                self._run = None
