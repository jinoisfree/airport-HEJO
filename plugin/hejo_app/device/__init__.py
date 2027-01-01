"""기기 채널과 실행은 이 런타임의 메모리에서만 유지한다."""

import re
import secrets
import time
from dataclasses import dataclass, field
from threading import Event, Lock

from ..device_contract import ERRORS, valid
from ..device_scheduling import choose_location

_TIMEOUT = 60


def valid_channel(value: object) -> bool:
    return isinstance(value, str) and re.fullmatch("[a-f0-9]{64}", value) is not None


def _error(reason: str) -> dict:
    return {"ok": False, "error": reason}


@dataclass(frozen=True, repr=False)
class _Binding:
    topic: str
    profile: str
    channel: str
    workspace: str | None


@dataclass(repr=False)
class _PendingSteer:
    primary: str
    seq: int
    binding: _Binding | None


@dataclass(repr=False)
class _Run:
    binding: _Binding
    request: dict
    deadline: float
    done: Event = field(default_factory=Event)
    result: dict | None = None

    def remaining(self) -> float:
        return min(self.deadline - time.monotonic(), self.request["expires_at"] - time.time())


def _validate(body: dict) -> None:
    if not isinstance(body, dict):
        raise ValueError("body")
    if not valid_channel(body.get("channel")):
        raise ValueError("channel")
    keys = {"action", "channel"}
    match body.get("action"):
        case "poll":
            keys.update(("profiles", "workspace"))
            profiles = body.get("profiles")
            if not isinstance(profiles, list) or not all(isinstance(p, str) and p for p in profiles):
                raise ValueError("profiles")
            if body.get("workspace") not in ("auto", "desktop", "isolated"):
                raise ValueError("workspace")
        case "result":
            keys.update(("id", "ok", "output", "error"))
            if not isinstance(body.get("id"), str) or not body["id"]:
                raise ValueError("id")
            if not isinstance(body.get("ok"), bool):
                raise ValueError("ok")
            if not isinstance(body.get("output"), str) or len(body["output"]) > 4096:
                raise ValueError("output")
            if not isinstance(body.get("error"), str) or body["error"] not in ({""} if body["ok"] else ERRORS):
                raise ValueError("error")
        case "close":
            pass
        case _:
            raise ValueError("action")
    if body.keys() != keys:
        raise ValueError("body")


class DeviceBroker:
    def __init__(self):
        self._lock = Lock()
        self._bindings: dict[str, _Binding] = {}
        self._pending: dict[str, _PendingSteer] = {}
        self._latest: dict[str, int] = {}  # 채널이 폐기돼도 차례가 끝날 때까지 마지막 접수 글의 순번을 유지한다.
        self._runs: dict[str, _Run] = {}
        self._stopped = False

    def bind(self, delivery_id: str, topic_id: str, profile: str, channel: str,
             workspace: str | None = None) -> None:
        with self._lock:
            if not self._stopped and delivery_id and topic_id and profile and valid_channel(channel):
                self._bindings.setdefault(delivery_id, _Binding(topic_id, profile, channel, workspace))

    def reserve_steer(self, delivery: str, primary: str, topic: str, profile: str, channel: str,
                      workspace: str | None, *, seq: int) -> None:
        """거래가 끝난 뒤 보관한다. 아직 어느 차례에서도 이 예약으로 기기를 쓸 수 없다."""
        with self._lock:
            if not self._stopped and valid_channel(channel):
                self._pending[delivery] = _PendingSteer(primary, seq, _Binding(topic, profile, channel, workspace))

    def resolve_steer(self, delivery: str, *, accepted: bool) -> None:
        with self._lock:
            pending = self._pending.pop(delivery, None)
            if pending is None:
                return
            binding = pending.binding
            if not accepted:  # 거절된 글은 자기 차례의 채널만 갖는다.
                if binding is not None:
                    self._bindings.setdefault(delivery, binding)
                return
            primary = pending.primary
            if pending.seq <= self._latest.get(primary, 0):
                return
            self._latest[primary] = pending.seq
            old = self._bindings.get(primary)
            if old and binding and old.channel == binding.channel:
                if old.workspace == binding.workspace:
                    return
                # 작업 위치 변경은 새 채널을 사용한다. 같은 채널로 권한을 바꾸지 않는다.
                binding = None
            self._cancel(primary)  # 배포된 요청도 옛 id로 끝낸다. 새 채널에는 재배포하지 않는다.
            if binding is not None:
                self._bindings[primary] = binding

    def has_accepted_channel(self, delivery_id: str) -> bool:
        with self._lock:
            return delivery_id in self._latest and delivery_id in self._bindings

    def dispatch(self, delivery_id: str, args: dict) -> dict:
        if not valid(args):
            return _error("unavailable")
        with self._lock:
            binding = self._bindings.get(delivery_id)
            if binding is None or any(run.binding is binding for run in self._runs.values()):
                return _error("unavailable")
            if choose_location(args["op"], binding.workspace or "auto", bound_workspace=binding.workspace) is None:
                return _error("unavailable")
            key = secrets.token_hex(16)
            run = _Run(binding, {
                "id": key, "profile": binding.profile, "topic_id": binding.topic,
                "delivery_id": delivery_id, "op": args["op"], "payload": args["payload"].copy(),
                "expires_at": time.time() + _TIMEOUT,
            }, time.monotonic() + _TIMEOUT)
            self._runs[key] = run
        run.done.wait(run.remaining())
        with self._lock:
            self._runs.pop(key, None)
            return run.result or _error("timeout")

    def inherit_batch(self, primary: str, topic: str, profile: str, earlier: list[str]) -> None:
        """직접 쓴 대기 글을 묶을 때 아직 유효한 가장 최근 연결을 작업 위치 그대로 옮긴다."""
        with self._lock:
            if self._stopped or primary in self._bindings:
                return
            for delivery in reversed(earlier):
                binding = self._bindings.get(delivery)
                if binding and binding.topic == topic and binding.profile == profile:
                    self._bindings[primary] = self._bindings.pop(delivery)
                    return

    def _finish(self, run: _Run, result: dict) -> None:
        del self._runs[run.request["id"]]
        run.result = result
        run.done.set()

    def _cancel(self, delivery_id: str) -> None:
        self._bindings.pop(delivery_id, None)
        for run in list(self._runs.values()):
            if run.request["delivery_id"] == delivery_id:
                self._finish(run, _error("timeout" if run.remaining() <= 0 else "cancelled"))

    def cancel(self, delivery_id: str) -> None:
        with self._lock:
            self._pending.pop(delivery_id, None)
            self._latest.pop(delivery_id, None)
            self._cancel(delivery_id)

    def shutdown(self) -> None:
        with self._lock:
            self._stopped = True
            self._pending.clear()
            self._latest.clear()
            for delivery in list(self._bindings):
                self._cancel(delivery)

    def exchange(self, body: dict) -> dict:
        _validate(body)
        channel = body["channel"]
        with self._lock:
            if body["action"] == "result":
                run = self._runs.get(body["id"])
                if not run or run.binding.channel != channel or "location" not in run.request:
                    return {"accepted": False}
                if run.remaining() <= 0:
                    self._finish(run, _error("timeout"))
                    return {"accepted": False}
                result = {"ok": True, "output": body["output"]} if body["ok"] else _error(body["error"])
                self._finish(run, result)
                return {"accepted": True}

            allowed = set(body.get("profiles", []))
            workspace = body.get("workspace")

            def withdrawn(binding: _Binding) -> bool:
                return binding.channel == channel and (
                    binding.profile not in allowed or binding.workspace not in (None, workspace)
                )

            for pending in self._pending.values():
                if pending.binding is not None and withdrawn(pending.binding):
                    pending.binding = None
            for delivery, binding in list(self._bindings.items()):
                if withdrawn(binding):
                    self._cancel(delivery)
            if body["action"] == "close":
                return {"accepted": not self._stopped}
            return self._poll(channel, body["workspace"])

    def _poll(self, channel: str, workspace: str) -> dict:
        request = None
        active = []
        for key, run in list(self._runs.items()):
            if run.binding.channel != channel:
                continue
            if run.remaining() <= 0:
                self._finish(run, _error("timeout"))
                continue
            # 위치가 붙은 실행은 이미 배포됐다. 응답 유실 시에도 반복하지 않는다.
            location = choose_location(run.request["op"], workspace, bound_workspace=run.binding.workspace)
            if location is None:
                self._finish(run, _error("unavailable"))
                continue
            if "location" not in run.request:
                if request is not None:
                    continue
                run.request["location"] = location
                request = {**run.request, "payload": run.request["payload"].copy()}
            active.append(key)
        return {"request": request, "active_ids": active, "device_version": 2}
