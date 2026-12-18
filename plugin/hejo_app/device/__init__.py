"""기기 채널과 실행은 이 런타임의 메모리에서만 유지한다."""

import re
import secrets
import time
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass, field
from threading import Event, Lock, Thread, Timer

from ..device_contract import ERRORS, valid
from ..device_lifecycle import WindowManager
from ..device_preview import Preview
from ..device_scheduling import choose_location

_TIMEOUT = 60
_LEASE = 4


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
class _Lease:
    deadline: float
    preview: Preview = field(default_factory=Preview)


@dataclass(repr=False)
class _Run:
    binding: _Binding
    request: dict
    deadline: float
    done: Event = field(default_factory=Event)
    result: dict | None = None

    def remaining(self) -> float:
        return min(self.deadline - time.monotonic(), self.request["expires_at"] - time.time())

    def snapshot(self) -> dict:
        return {**self.request, "payload": self.request["payload"].copy()}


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
            if not isinstance(body.get("ok"), bool):
                raise ValueError("ok")
            if not isinstance(body.get("output"), str) or len(body["output"]) > 4096:
                raise ValueError("output")
            if not isinstance(body.get("error"), str) or body["error"] not in ({""} if body["ok"] else ERRORS):
                raise ValueError("error")
        case "approve" | "deny" | "stop":
            keys.add("id")
        case "frame" | "unsubscribe":
            keys.update(("id", "subscription"))
            if type(body.get("subscription")) is not int or body["subscription"] <= 0:
                raise ValueError("subscription")
        case "close":
            pass
        case _:
            raise ValueError("action")
    if "id" in keys and (not isinstance(body.get("id"), str) or not body["id"]):
        raise ValueError("id")
    if body.keys() != keys:
        raise ValueError("body")


class DeviceBroker:
    def __init__(self):
        self._lock = Lock()
        self._bindings: dict[str, _Binding] = {}
        self._runs: dict[str, _Run] = {}
        self._sessions: dict[str, _Run] = {}  # 전달별 마지막 승인. 호출 사이에도 유지한다.
        self._leases: dict[str, _Lease] = {}
        self._windows = WindowManager()
        self._stopped = False

    def bind(self, delivery_id: str, topic_id: str, profile: str, channel: str,
             workspace: str | None = None) -> None:
        with self._lock:
            if not self._stopped and delivery_id and topic_id and profile and valid_channel(channel):
                self._bindings.setdefault(delivery_id, _Binding(topic_id, profile, channel, workspace))

    def dispatch(self, delivery_id: str, args: dict) -> dict:
        if not valid(args):
            return _error("unavailable")
        with self._lock:
            binding = self._bindings.get(delivery_id)
            if binding is None or any(run.binding is binding for run in self._runs.values()):
                return _error("unavailable")
            key = secrets.token_hex(16)
            run = _Run(binding, {
                "id": key, "profile": binding.profile, "topic_id": binding.topic,
                "delivery_id": delivery_id, "op": args["op"], "payload": args["payload"].copy(),
                "expires_at": time.time() + _TIMEOUT,
            }, time.monotonic() + _TIMEOUT)
            self._runs[key] = run
        while True:
            run.done.wait(run.remaining())
            with self._state(binding.channel):
                if run.result is not None:
                    return run.result

    def _finish(self, run: _Run, result: dict) -> None:
        del self._runs[run.request["id"]]
        run.result = result
        run.done.set()

    @contextmanager
    def _state(self, channel: str):
        # 만료된 연결은 늦은 poll로 복원하지 않는다. 창 회수는 잠금 해제 후 진행한다.
        with ExitStack() as cleanup, self._lock:
            lease = self._leases.get(channel)
            if lease and time.monotonic() >= lease.deadline:
                for delivery, binding in list(self._bindings.items()):
                    if binding.channel == channel:
                        self._cancel(delivery, cleanup)
                self._leases.pop(channel)
            for run in list(self._runs.values()):
                if run.binding.channel == channel and run.remaining() <= 0:
                    self._finish(run, _error("timeout"))
                    delivery = run.request["delivery_id"]
                    if self._sessions.get(delivery) is run:
                        self._cancel(delivery, cleanup)
            yield cleanup

    def _watch(self, channel: str, lease: _Lease) -> None:
        # poll마다 스레드를 만들지 않고 기존 기한에 한 번만 새 기한을 확인한다.
        with self._state(channel):
            if self._leases.get(channel) is lease:
                self._arm(channel, lease)

    def _arm(self, channel: str, lease: _Lease) -> None:
        timer = Timer(lease.deadline - time.monotonic(), self._watch, (channel, lease))
        timer.daemon = True
        timer.start()

    def _cancel(self, delivery: str, cleanup: ExitStack) -> None:
        binding = self._bindings.pop(delivery, None)
        if binding is None:
            return
        for run in list(self._runs.values()):
            if run.binding is binding:
                self._finish(run, _error("timeout" if run.remaining() <= 0 else "cancelled"))
        session = self._sessions.pop(delivery, None)
        if session:
            cleanup.callback(self._windows.close, delivery)
            cleanup.callback(self._leases[binding.channel].preview.clear, session.request["id"])

    def cancel(self, delivery_id: str) -> None:
        with ExitStack() as cleanup, self._lock:
            self._cancel(delivery_id, cleanup)

    def shutdown(self) -> None:
        with ExitStack() as cleanup, self._lock:
            self._stopped = True
            for delivery in list(self._bindings):
                self._cancel(delivery, cleanup)
            self._leases.clear()
        self._windows.shutdown()

    def exchange(self, body: dict) -> dict:
        _validate(body)
        channel, action = body["channel"], body["action"]
        if action in ("frame", "unsubscribe"):
            return self._preview(body)
        if action == "poll":
            return self._poll(channel, body["workspace"], set(body["profiles"]))

        with self._state(channel) as cleanup:
            if action == "close":
                for delivery, binding in list(self._bindings.items()):
                    if binding.channel == channel:
                        self._cancel(delivery, cleanup)
                self._leases.pop(channel, None)
                return {"accepted": not self._stopped}

            key = body["id"]
            run = self._runs.get(key)
            if action == "stop":
                session = self._session(channel, key)
                if session:
                    self._cancel(session.request["delivery_id"], cleanup)
                    return {"accepted": True}
            if not run or run.binding.channel != channel or "location" not in run.request:
                return {"accepted": False}
            if run.request["location"] != "isolated":
                if action != "result":
                    return {"accepted": False}
                result = {"ok": True, "output": body["output"]} if body["ok"] else _error(body["error"])
                self._finish(run, result)
                return {"accepted": True}

            delivery = run.request["delivery_id"]
            previous = self._sessions.get(delivery)
            if action == "result" or previous is run:
                return {"accepted": False}
            if action == "stop":
                self._cancel(delivery, cleanup)
            elif action == "deny":
                self._finish(run, _error("denied"))
            else:
                self._sessions[delivery] = run
                if previous:
                    cleanup.callback(self._leases[channel].preview.clear, previous.request["id"])
                Thread(target=self._execute, args=(run,), daemon=True).start()
            return {"accepted": True}

    def _execute(self, run: _Run) -> None:
        channel, delivery = run.binding.channel, run.request["delivery_id"]
        with self._state(channel):
            if self._sessions.get(delivery) is not run:
                return
        try:
            result = self._windows.execute(delivery, run.snapshot())
        except (OSError, ValueError, RuntimeError):
            result = _error("failed")
        with self._state(channel) as cleanup:
            if self._sessions.get(delivery) is run:
                self._finish(run, result)
                if not result["ok"]:
                    self._cancel(delivery, cleanup)

    def _session(self, channel: str, key: str) -> _Run | None:
        return next((run for run in self._sessions.values()
                     if run.binding.channel == channel and run.request["id"] == key), None)

    def _preview(self, body: dict) -> dict:
        channel, key, subscription = body["channel"], body["id"], body["subscription"]
        empty = {"frame": None} if body["action"] == "frame" else {"accepted": False}
        with self._state(channel):
            session = self._session(channel, key)
            if not session:
                return empty
            preview = self._leases[channel].preview

        def capture():
            with self._state(channel):
                if self._session(channel, key) is not session:
                    return None
            return self._windows.frame(session.request["delivery_id"])

        if body["action"] == "frame":
            result = preview.frame(key, subscription, capture)
        else:
            result = {"accepted": preview.unsubscribe(key, subscription)}
        with self._state(channel):
            if self._session(channel, key) is session:
                return result
        preview.clear(key)
        return empty

    def _poll(self, channel: str, workspace: str, allowed: set[str]) -> dict:
        with self._state(channel) as cleanup:
            for delivery, binding in list(self._bindings.items()):
                if binding.channel != channel:
                    continue
                if binding.profile not in allowed or binding.workspace not in (None, workspace):
                    self._cancel(delivery, cleanup)
            lease = self._leases.get(channel)
            if lease:
                lease.deadline = time.monotonic() + _LEASE
            pending = [run for run in self._runs.values()
                       if run.binding.channel == channel and "location" not in run.request]

        # 대상 설정과 실행 파일 확인은 공유 잠금 밖에서 한다.
        locations = {run.request["id"]: choose_location(run.request["op"], workspace,
                                                       bound_workspace=run.binding.workspace)
                     for run in pending}
        request = None
        with self._state(channel):
            active = []
            for key, run in list(self._runs.items()):
                if run.binding.channel != channel:
                    continue
                if "location" not in run.request:
                    if request is not None or key not in locations:
                        continue
                    location = locations[key]
                    if location is None:
                        self._finish(run, _error("unavailable"))
                        continue
                    if location == "isolated" and channel not in self._leases:
                        lease = self._leases[channel] = _Lease(time.monotonic() + _LEASE)
                        self._arm(channel, lease)
                    run.request["location"] = location
                    request = run.snapshot()
                active.append(key)
            sessions = [run.snapshot() for run in self._sessions.values() if run.binding.channel == channel]
            return {"request": request, "active_ids": active, "sessions": sessions, "device_version": 2}
