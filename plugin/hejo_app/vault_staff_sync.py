"""승인된 시험 직원 또는 현재 관리 직원의 잠금 요청 도구를 설치한다."""

from __future__ import annotations

import threading

from .hermes_gateway import profile_home
from .runner import HermesError, HermesUnavailable
from .vault_staff_install import StaffInstallError, inspect_staff, install_staff


class VaultStaffSync:
    def __init__(self, service, *, pilot: str | None = None, all_managed: bool = False):
        self._service = service
        self._pilot = pilot
        self._enabled = bool(pilot) if pilot is not None else all_managed is True
        self._running = threading.Lock()
        self._snapshot = None

    def _eligible(self, scope, profile):
        return (
            (self._pilot is None or profile == self._pilot)
            and profile.casefold() not in {"default", scope.head().casefold()}
            and profile not in self._service._internal_profiles()
            and scope.is_managed(profile)
        )

    async def reconcile(self) -> None:
        if not self._enabled or not self._running.acquire(blocking=False):
            return
        refreshed = None
        try:
            service = self._service
            if service.head is None:
                return
            scope = service.head.scope
            epoch = scope.approval_epoch
            head = scope.head()
            if not head:
                return
            try:
                profiles = await service._profiles()
            except Exception:
                # 조회 실패 후에는 전 회차의 설치 결과도 허용 근거가 될 수 없다.
                return
            if not isinstance(profiles, dict) or head not in profiles or any(
                not isinstance(name, str) or not name or getattr(info, "name", None) != name
                for name, info in profiles.items()
            ):
                return
            states = {}
            for profile in profiles:
                # 관리 해제와 내부 프로필 변경도 같은 저장소에서 직렬화한다.
                # 트랜잭션 중에는 이벤트 루프에 제어를 돌려주지 않는다.
                with service.store.txn():
                    if service.head is None or service.head.scope is not scope or scope.approval_epoch != epoch:
                        return
                    if not self._eligible(scope, profile):
                        continue
                    try:
                        home = profile_home(profile)
                        state = inspect_staff(home)
                        if state in {"ready", "upgrade"}:
                            install_staff(home)
                            state = inspect_staff(home)
                        states[profile] = "installed" if state == "installed" else "blocked"
                    except (StaffInstallError, HermesError, HermesUnavailable, OSError):
                        states[profile] = "blocked"
            refreshed = scope, epoch, states
        finally:
            self._snapshot = refreshed
            self._running.release()

    def status(self) -> dict[str, str]:
        """설치 확인만 제공한다. 실제 전달 관측은 요청을 접수한 VaultRequests가 맡는다."""
        snapshot = self._snapshot
        if snapshot is None:
            return {}
        scope, epoch, states = snapshot
        service = self._service
        if service.head is None or service.head.scope is not scope or epoch != scope.approval_epoch:
            return {}
        current = {name: "installed" if self.allowed(name) else "blocked"
                   for name in states if self._eligible(scope, name)}
        return current if epoch == scope.approval_epoch and snapshot is self._snapshot else {}

    def allowed(self, profile: str) -> bool:
        snapshot = self._snapshot
        if snapshot is None:
            return False
        scope, epoch, states = snapshot
        if states.get(profile) != "installed" or scope.approval_epoch != epoch:
            return False
        # 설치 뒤 비활성화하거나 수정한 도구는 다음 동기화 전에도 차단한다.
        try:
            if inspect_staff(profile_home(profile)) != "installed":
                return False
        except (StaffInstallError, HermesError, HermesUnavailable, OSError):
            return False
        head = self._service.head
        return (head is not None and head.scope is scope and self._eligible(scope, profile)
                and scope.approval_epoch == epoch and self._snapshot is snapshot)
