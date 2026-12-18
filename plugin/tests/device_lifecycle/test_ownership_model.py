"""L1 구현 전 대역 시험 · 증거 수준 2.

실제 수명 관리자가 같은 사례를 직접 검증하는 시험으로 대체될 때 이 파일을 삭제한다.
"""

from asyncio import CancelledError
from hashlib import sha256

import pytest


class FakeBackend:
    def __init__(self):
        # 전달 키와 독립적으로 확인할 수 있는 기반 표식이 있다고 가정한다.
        self.markers = {"a": "first", "b": "other"}
        self.resources = {
            (delivery, kind): (marker, f"{delivery}-{kind}".encode())
            for delivery, marker in self.markers.items()
            for kind in ("process", "clone", "original", "output")
        }
        self.released = []

    def release(self, key):
        self.released.append(key)
        del self.resources[key]


class FakeManager:
    def __init__(self, backend):
        self.backend = backend
        self.handles = {}
        self.quarantined = set()

    def close(self, delivery):
        expected = self.handles.pop(delivery, self.backend.markers.get(delivery))
        for kind in ("process", "clone"):
            key = (delivery, kind)
            if key not in self.backend.resources:
                continue
            marker, _ = self.backend.resources[key]
            if not expected or marker != expected:
                self.quarantined.add(key)
                continue
            self.backend.release(key)


def snapshot(backend):
    return {
        key: (marker, sha256(payload).digest())
        for key, (marker, payload) in backend.resources.items()
    }


@pytest.mark.parametrize(
    "error", [None, RuntimeError, CancelledError], ids=["success", "failure", "cancel"]
)
def test_exit_and_duplicate_cleanup(error):
    backend = FakeBackend()
    manager = FakeManager(backend)
    manager.handles.update(backend.markers)
    preserved = snapshot(backend)
    del preserved["a", "process"], preserved["a", "clone"]

    def run():
        try:
            if error:
                raise error()
        finally:
            manager.close("a")

    if error:
        with pytest.raises(error):
            run()
    else:
        run()
    assert manager.handles == {"b": "other"}
    assert snapshot(backend) == preserved
    manager.close("a")
    assert sorted(backend.released) == [("a", "clone"), ("a", "process")]
    assert snapshot(backend) == preserved


def test_restart_after_partial_cleanup():
    backend = FakeBackend()
    preserved = snapshot(backend)
    del preserved["a", "process"], preserved["a", "clone"]
    backend.release(("a", "process"))
    FakeManager(backend).close("a")
    assert backend.released == [("a", "process"), ("a", "clone")]
    assert snapshot(backend) == preserved


@pytest.mark.parametrize("marker", [None, "other"], ids=["missing", "mismatch"])
def test_restart_does_not_reclaim_unproven_resources(marker):
    backend = FakeBackend()
    backend.markers["a"] = marker
    before = snapshot(backend)
    manager = FakeManager(backend)
    manager.close("a")
    assert manager.quarantined == {("a", "process"), ("a", "clone")}
    assert not backend.released
    assert snapshot(backend) == before


def test_restart_checks_each_resource():
    backend = FakeBackend()
    backend.resources["a", "clone"] = ("other", b"foreign")
    preserved = snapshot(backend)
    del preserved["a", "process"]
    manager = FakeManager(backend)
    manager.close("a")
    assert manager.quarantined == {("a", "clone")}
    assert backend.released == [("a", "process")]
    assert snapshot(backend) == preserved
