"""격리 브라우저의 권한 전환과 실패 시 차단을 실제 스레드로 확인한다."""

import threading
from concurrent.futures import ThreadPoolExecutor

import pytest

from hejo_app.head.secure_screen_guard import ScreenGuard


def assert_blocked(guard: ScreenGuard) -> None:
    with pytest.raises(PermissionError), guard.ai():
        pytest.fail("AI 접근 허용")
    with pytest.raises(PermissionError):
        guard.open_ai()
    with pytest.raises(PermissionError):
        guard.acquire(lambda: pytest.fail("중복 회수"))


def test_default_deny_and_one_way_transition():
    guard = ScreenGuard()
    with pytest.raises(PermissionError), guard.ai():
        pytest.fail()
    with pytest.raises(PermissionError):
        guard.acquire(lambda: None)
    guard.open_ai()
    token = guard.acquire(lambda: None)
    assert_blocked(guard)
    for invalid in (None, "", "가", token[::-1] + "x"):
        with pytest.raises(PermissionError), guard.user(invalid):
            pytest.fail()
        with pytest.raises(PermissionError):
            guard.close(invalid)
    with guard.user(token):
        assert_blocked(guard)
    guard.close(token)
    assert_blocked(guard)
    for instance in (guard, ScreenGuard()):
        with pytest.raises(PermissionError), instance.user(token):
            pytest.fail()


def test_revoke_outside_lock_blocks_new_work_and_waits_for_all_ai():
    guard = ScreenGuard()
    guard.open_ai()
    revoking = threading.Event()
    released = threading.Event()

    def revoke():
        revoking.set()
        assert released.wait(2)

    with ThreadPoolExecutor() as pool:
        with guard.ai():
            with guard.ai():
                transfer = pool.submit(guard.acquire, revoke)
                assert revoking.wait(2)
                assert_blocked(guard)
            released.set()
            assert not transfer.done()
        guard.close(transfer.result(2))


def test_drain_timeout_and_revoke_failure_never_reopen():
    guard = ScreenGuard()
    guard.open_ai()
    with guard.ai(), pytest.raises(TimeoutError):
        guard.acquire(lambda: None, timeout=0.01)
    assert_blocked(guard)

    def revoke():
        raise ConnectionError

    guard = ScreenGuard()
    guard.open_ai()
    with pytest.raises(ConnectionError):
        guard.acquire(revoke)
    assert_blocked(guard)


def test_failed_ai_during_handoff_denies_user():
    guard = ScreenGuard()
    guard.open_ai()
    revoking = threading.Event()
    with ThreadPoolExecutor() as pool:
        with pytest.raises(ConnectionError), guard.ai():
            transfer = pool.submit(guard.acquire, revoking.set)
            assert revoking.wait(2)
            raise ConnectionError
        with pytest.raises(PermissionError):
            transfer.result(2)
    assert_blocked(guard)


def test_close_rejects_waiting_user_and_serializes_input():
    guard = ScreenGuard()
    guard.open_ai()
    token = guard.acquire(lambda: None)
    waiting = threading.Event()

    def queued():
        waiting.set()
        with guard.user(token):
            pytest.fail("종료된 입력 허용")

    with ThreadPoolExecutor() as pool:
        with guard.user(token):
            future = pool.submit(queued)
            assert waiting.wait(2)
            assert not future.done()
            guard.close(token)
        with pytest.raises(PermissionError):
            future.result(2)


def test_user_failure_invalidates_token():
    guard = ScreenGuard()
    guard.open_ai()
    token = guard.acquire(lambda: None)
    with pytest.raises(ConnectionError), guard.user(token):
        raise ConnectionError
    with pytest.raises(PermissionError), guard.user(token):
        pytest.fail()
    assert_blocked(guard)


def test_resume_rotates_generation_and_consumes_token_once():
    guard = ScreenGuard()
    guard.open_ai()
    with guard.ai() as first:
        pass
    token = guard.acquire(lambda: None)
    guard.resume(token, lambda: None)
    with pytest.raises(PermissionError), guard.ai(first):
        pytest.fail()
    with pytest.raises(PermissionError):
        guard.resume(token, lambda: pytest.fail())
    with guard.ai() as second:
        assert first != second
    token = guard.acquire(lambda: None)
    guard.resume(token, lambda: None)
    for generation in (first, second):
        with pytest.raises(PermissionError), guard.ai(generation):
            pytest.fail()
    with guard.ai():
        pass


def test_cancel_during_resume_prevents_reopening():
    guard = ScreenGuard()
    guard.open_ai()
    token = guard.acquire(lambda: None)
    checking = threading.Event()
    release = threading.Event()

    def verify():
        checking.set()
        assert release.wait(2)

    with ThreadPoolExecutor() as pool:
        with guard.user(token):
            future = pool.submit(guard.resume, token, verify)
            assert not future.done()
        assert checking.wait(2)
        assert_blocked(guard)
        guard.close(token)
        release.set()
        with pytest.raises(PermissionError):
            future.result(2)
    assert_blocked(guard)
