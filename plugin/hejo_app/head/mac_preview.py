"""서버 주 화면을 전달의 살아 있는 호출에 한정해 본인에게 한 번에 한 장만 보낸다."""

import asyncio
import json
import re
import time
from contextlib import suppress
from dataclasses import dataclass, field
from threading import BoundedSemaphore, Lock

from .. import errors
from ..hermes_gateway import _unique_fields
from . import browser_cdp, mac_capture
from .mac_guard import BLOCK, UNVERIFIED
from .mac_motion import Motion

_HOLD_SECONDS = 3


@dataclass
class _Answer:
    profile: str
    session: str
    turn: object
    manual: bool = False
    # 자동 감지가 막는 중이라 사용자가 풀 수 있다 / 사용자가 이 답에서 자동 감지를 풀었다.
    auto: bool = False
    resumed: bool = False
    withheld: bool = False
    held: Motion | None = None
    checks: dict = field(default_factory=dict)
    # 넘기지 않을 호출과 까닭: True는 비밀 입력, None은 확인하지 못함.
    discard: dict = field(default_factory=dict)

    def taint(self, found):
        for call in self.checks:
            self.discard[call] = self.discard.get(call) or found

    def active(self):
        held = self.held
        if held and time.monotonic() < held.until and self.turn.mac_live():
            return held
        return self.turn.mac_activity()


def _empty(state, **extra):
    return dict(state=state, frame=None, **extra)


class MacPreview:
    """공개 훅은 통로 스레드, 도구 이벤트는 연결 루프, API는 웹 루프에서 온다."""

    def __init__(self, service):
        self._service = service
        self._head = service.head
        self._lock = Lock()
        self._answers = {}
        self._slots = BoundedSemaphore(2)
        self._epoch = 0

    def attach(self, delivery, profile, session, turn):
        with self._lock:
            self._answers[delivery] = _Answer(profile, session, turn)

    def detach(self, delivery, turn):
        with self._lock:
            if (answer := self._answers.get(delivery)) and answer.turn is turn:
                del self._answers[delivery]

    def shutdown(self):
        with self._lock:
            self._answers.clear()
            self._epoch += 1

    def _card(self, name):
        """열린 카드의 보호. 카드에서만 끝나고 미니 모니터에서는 풀 수 없다."""
        svc = self._service
        return (svc.secure_inputs.desktop_ticket() is None or svc.vault_requests.blocks_desktop()
                or svc.secure_screens.blocks_preview(None, None)
                or (name != "hejo_browser" and svc.secure_browser_sessions.blocks_preview(None, None)))

    def _inspect(self, answer, name):
        """(True 비밀 입력 / None 확인하지 못함 / False 아님, 사용자가 풀 수 있는가)"""
        if self._card(name):
            return True, False
        if answer.resumed:
            return False, False
        found = mac_capture.sensitive()
        # tool_call 하나에 여러 브라우저 호출이 들어갈 수 있어 바깥 결과도 검사한다.
        if found is not True and (name == "tool_call" or name.startswith("browser_")):
            browser = browser_cdp.sensitive_browser(answer.profile)
            found = browser if browser is not False else found
        return found, found is not False

    def hook(self, profile, session, query):
        """호출 도중 한 번이라도 가렸으면 해제 뒤에도 그 결과를 폐기한다."""
        phase, call = query.get("phase"), query.get("call")
        with self._lock:
            matches = [(k, v) for k, v in self._answers.items() if (v.profile, v.session) == (profile, session)]
        if phase == "after":
            return self._after(matches, call)
        if not matches:
            return None
        # 헤드인지 확인하지 못한 경우와 확인된 헤드의 화면을 판정하지 못한 경우를 구별한다.
        try:
            flags = self._head.mem.head_session(profile, session)
            if not flags or not self._head.scope.is_head(profile, flags.topic_id):
                return None
        except Exception:
            return None
        # 같은 세션에 다음 전달이 미리 붙을 수 있다. 추적이 살아 있는 답을 고르고, 없으면 먼저 붙은 답을 본다.
        delivery, answer = next((m for m in matches if m[1].turn.mac_live()), matches[0])
        if query.get("copy") is True:
            return BLOCK

        def manual():
            return any(v.manual for _, v in matches)

        installed = mac_capture.installed()
        if not installed and not manual():
            return None
        if phase == "confirm":
            return {"head": True}
        if query.get("filter") is not True or not isinstance(call, str) or not 0 < len(call) <= 256:
            return UNVERIFIED
        name = query.get("name")
        ticket = self._service.secure_inputs.desktop_ticket()
        probe = query.get("probe") is True
        found, auto = self._inspect(answer, name) if installed and not probe else (False, False)
        with self._lock:
            if self._answers.get(delivery) is not answer:
                return UNVERIFIED
            if probe:
                # 작업 탭 확인은 화면을 돌려주지 않는다. 결과는 훅이 정해진 한 줄만 남긴다.
                answer.checks[call] = (name, ticket)
                return {"check_result": True}
            if manual() or ticket is None or ticket != self._service.secure_inputs.desktop_ticket():
                found = True
            answer.withheld = found is not False
            answer.auto = auto and not answer.resumed
            if found is False:
                answer.checks[call] = (name, ticket)
                return {"check_result": True}
            answer.taint(found)
            verdict = BLOCK if found else UNVERIFIED
            if (name != "computer_use" or query.get("local") is not True or answer.held
                    or not answer.turn.mac_live() or answer.turn.mac_activity() is not None):
                return verdict
            # pre_tool_call에서 거절하면 Hermes는 tool.start를 보내지 않는다.
            kind = "type" if query.get("typing") is True else "watch"
            held = answer.held = Motion(answer.turn.mac_step(), time.monotonic() + _HOLD_SECONDS, kind)
        try:
            while answer.active() is held and self._head.mem.mac_preview_enabled():
                time.sleep(0.05)
        finally:
            with self._lock:
                answer.held = None
        return verdict

    def _after(self, matches, call):
        with self._lock:
            delivery, answer = next((m for m in matches if call in m[1].checks), (None, None))
            name, ticket = answer.checks[call] if answer else (None, None)
        if not answer:
            return {"release": False, "unknown": True}
        found, auto = self._inspect(answer, name)
        with self._lock:
            known = self._answers.get(delivery) is answer and call in answer.checks
            earlier = answer.discard.pop(call, False)
            answer.checks.pop(call, None)
            if (any(v.manual for _, v in matches) or earlier or ticket is None
                    or ticket != self._service.secure_inputs.desktop_ticket()):
                found = True
            elif not known or earlier is None:
                found = found or None
            answer.withheld = found is not False
            answer.auto = auto and not answer.resumed
            if found is False:
                return {"release": True}
            return {"release": False} if found else {"release": False, "unknown": True}

    def _owner(self, topic, delivery):
        with self._lock:
            answer = self._answers.get(delivery)
        if not answer:
            return None
        head, profile = self._head, answer.profile
        if (not head.scope.is_head(profile, topic) or head.scope.private_answers(topic, profile)
                or not head.mem.mac_preview_origin(profile, answer.session, topic, delivery)):
            return None
        return answer

    def setting(self, enabled=None):
        if enabled is None:
            return {"enabled": self._head.mem.mac_preview_enabled()}
        with self._lock:
            self._epoch += 1
            self._head.mem.set_mac_preview(enabled)
        return {"enabled": enabled}

    def shield(self, topic, delivery, enabled):
        answer = self._owner(topic, delivery)
        with self._lock:
            if not answer or self._answers.get(delivery) is not answer:
                return {"manual": False}
            answer.manual = enabled
            if enabled:
                answer.resumed = False
                answer.taint(True)
            elif answer.auto:
                answer.auto, answer.resumed = False, True
            return {"manual": answer.manual}

    def _seen(self, answer, found):
        """본인에게 보일 그림을 찍으며 함께 확인한 화면 상태를 진행 중인 호출에 반영한다."""
        card = self._card("")
        with self._lock:
            if found is False:
                answer.auto = answer.auto and answer.withheld
            elif not answer.resumed:
                answer.taint(found)
                answer.auto = not card

    def _status(self, answer, motion, failed=False):
        with self._lock:
            held = answer.manual or answer.auto
            if (not answer.checks and answer.withheld
                    and (answer.held is motion and motion is not None or motion is None and held)):
                shield = "protected"
            elif held or failed or answer.discard:
                shield = "pending" if answer.checks else "limited"
            else:
                shield = "clear"
            return dict(manual=answer.manual, shield=shield, **({"auto": True} if answer.auto else {}))

    async def read(self, request, topic, delivery):
        with self._lock:
            answer = self._answers.get(delivery)
        held = bool(answer) and (answer.manual or answer.auto)
        installed = not answer or await asyncio.to_thread(mac_capture.installed)
        if not installed and not held:
            return _empty("idle", available=False)
        enabled = await asyncio.to_thread(self._head.mem.mac_preview_enabled)
        if not answer or not enabled and not held:
            return _empty("idle" if enabled else "off")
        answer = await asyncio.to_thread(self._owner, topic, delivery)
        if not enabled:
            # 끈다고 보호가 풀리지 않는다. 풀 단추를 보일 수 있게 상태만 준다.
            held = answer and (answer.manual or answer.auto)
            return _empty("off", **(self._status(answer, None) if held else {}))
        if not answer:
            return _empty("idle")
        motion = answer.active()
        if not motion or not installed:
            return _empty("idle", **self._status(answer, None))
        if motion.kind in ("terminal", "hidden"):
            return _empty(motion.kind, **self._status(answer, motion))
        with self._lock:
            epoch = self._epoch

        def live():
            return epoch == self._epoch and answer.active() is motion and _authorized(request)

        if not self._slots.acquire(blocking=False):
            return _empty("hidden", **self._status(answer, motion))
        try:
            data = await _take(request, motion, live)
        finally:
            self._slots.release()
        # 끝난 호출의 촬영 취소를 다음 호출의 보호 감지로 처리하지 않는다.
        if data is None and answer.active() is not motion:
            return _empty("idle")
        # 그림을 못 찍은 것은 AI 결과에 비밀이 있다는 뜻이 아니다. 결과 직전 검사는 훅이 따로 한다.
        checked = mac_capture.checked(data)
        if checked:
            self._seen(answer, data["sensitive"])
        status = self._status(answer, motion, not checked)
        if (not live() or await request.is_disconnected()
                or await asyncio.to_thread(self._owner, topic, delivery) is not answer
                or not await asyncio.to_thread(self._head.mem.mac_preview_enabled) or not live()):
            return _empty("idle")
        blocked = isinstance(data, dict) and data.get("blocked") is True
        result = mac_capture.decode(data, motion) or _empty("blocked" if blocked else "hidden")
        if result["state"] == "visible" and (status["shield"] != "clear" or data["sensitive"] is not False):
            result["pointer"] = None
        return dict(result, **status)


async def _take(request, motion, live):
    if not live() or await request.is_disconnected():
        return None
    task = asyncio.create_task(mac_capture.capture(motion.location))
    try:
        async with asyncio.timeout(1.5):
            while not task.done():
                await asyncio.wait({task}, timeout=0.05)
                if not live() or await request.is_disconnected():
                    return None
            return task.result()
    except (OSError, ValueError, RuntimeError, RecursionError):
        return None
    finally:
        task.cancel()
        with suppress(asyncio.CancelledError, OSError, ValueError, RuntimeError):
            await task


def _authorized(request):
    h, url, session = request.headers, request.url, getattr(request.state, "session", None)
    local = (request.client and request.client.host in ("127.0.0.1", "::1")
             and url.hostname in ("localhost", "127.0.0.1", "::1")
             and not any(k.startswith(("forwarded", "x-forwarded-")) for k in h))
    expiry = getattr(session, "expires_at", None)
    user = getattr(session, "user_id", None)
    return (getattr(session, "provider", None) == "basic" and isinstance(user, str) and user.strip()
            and type(expiry) is int and expiry > time.time()
            and (url.scheme == "https" or local) and len(h.getlist("host")) == 1
            and len(h.getlist("cookie")) == 1 and "authorization" not in h
            and any(re.fullmatch(r"(?:__Host-|__Secure-)?hermes_session_at(?:_[A-Za-z0-9_-]+)?", k) and v
                    for k, v in request.cookies.items())
            and h.getlist("origin") in ([], [f"{url.scheme}://{url.netloc}"])
            and h.getlist("sec-fetch-site") in ([], ["same-origin"]))


async def dispatch(request, preview):
    if not _authorized(request):
        raise errors.ApiError(403, "forbidden", "본인의 로그인과 연결을 확인해 주세요.")
    invalid = errors.invalid_request("미니 모니터 요청을 확인해 주세요.", "body")
    h = request.headers
    if (request.url.query or "content-encoding" in h or len(h.getlist("content-type")) != 1
            or h["content-type"].split(";")[0].strip().lower() != "application/json"):
        raise invalid
    data = bytearray()
    async for chunk in request.stream():
        if len(data) + len(chunk) > 1024:
            raise invalid
        data.extend(chunk)
    try:
        body = json.loads(data.decode(), object_pairs_hook=_unique_fields)
    except (ValueError, RecursionError):
        raise invalid from None
    if not isinstance(body, dict):
        raise invalid
    action, enabled = body.get("action"), body.get("enabled")
    if body == {"action": "get"}:
        return await asyncio.to_thread(preview.setting)
    if action == "set" and set(body) == {"action", "enabled"} and type(enabled) is bool:
        return await asyncio.to_thread(preview.setting, enabled)
    topic, delivery = body.get("topic_id"), body.get("delivery_id")
    if not all(isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", v) for v in (topic, delivery)):
        raise invalid
    keys = {"action", "topic_id", "delivery_id"}
    if action == "read" and body.keys() == keys:
        return await preview.read(request, topic, delivery)
    if action == "shield" and body.keys() == keys | {"enabled"} and type(enabled) is bool:
        return await asyncio.to_thread(preview.shield, topic, delivery, enabled)
    raise invalid
