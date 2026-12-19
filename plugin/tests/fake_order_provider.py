"""주문 버전 대조와 일회 확정을 같은 잠금에서 수행하는 메모리 시험 대역."""

from threading import Lock


def _same(left: dict, right: dict) -> bool:
    # 평면 주문의 버전 1과 True처럼 값만 같은 다른 타입도 구분한다.
    return left == right and all(type(left[k]) is type(right[k]) for k in left)


class FakeOrderProvider:
    def __init__(self, order: dict, clock):
        self.clock = clock
        self._order = order.copy()
        self._lock = Lock()
        self._results: dict[str, tuple[dict, str]] = {}
        self._confirmed = set()
        self.submissions = self.confirmations = self.lookups = 0

    def snapshot(self) -> dict:
        with self._lock:
            return self._order.copy()

    def change(self, **changes) -> None:
        with self._lock:
            self._order.update(changes, version=self._order["version"] + 1)

    def submit(self, key: str, expected: dict, deadline: int) -> str:
        with self._lock:
            self.submissions += 1
            expected = expected.copy()
            if key in self._results:
                previous, result = self._results[key]
                return result if _same(previous, expected) else "conflict"
            if expected.get("order_id") in self._confirmed:
                result = "conflict"
            elif self.clock.now().timestamp() >= min(self._order["expires"], deadline):
                result = "expired"
            elif not _same(self._order, expected):
                result = "changed"
            else:
                self._confirmed.add(expected["order_id"])
                self.confirmations += 1
                result = "confirmed"
            self._results[key] = (expected, result)
            return result

    def lookup(self, key: str) -> str:
        with self._lock:
            self.lookups += 1
            return self._results[key][1] if key in self._results else "unknown"
