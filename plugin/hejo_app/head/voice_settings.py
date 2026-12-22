"""`GET`·`PUT`·`DELETE /head/voice`(헤드 음성대화 설정, 계약 5절 **HeadVoice**·6절 **헤드 음성대화**).

헤드 프로필에서 바꾸는 값은 `VOICE_CONFIG_PATHS` 다섯 개뿐이다. 켜기 전 값은 `meta.head_voice_prior`(10절)에 먼저 남긴다.
SQL을 쓰지 않는다(저장은 `head/memory_store.py`). 모델·말투와 이전 값을 로그에 남기지 않는다.

모두 동기 함수다. 부르는 쪽(`api.py`)이 작업 하나를 통째로 `asyncio.to_thread`에 넘긴다. 요청이 끊겨도 저장과 쓰기가 중간에 갈라지지 않는다.
"""

from __future__ import annotations

import json
import logging
import sqlite3
import threading
from typing import Any, Callable

from .. import errors
from ..constants import HEAD_VOICE_INSTRUCTIONS_MAX_CHARS, HEAD_VOICE_PRIOR_META_KEY, HEAD_VOICES
from ..runner import VOICE_CONFIG_PATHS, HermesAdmin, HermesError, HermesRunner, HermesUnavailable

log = logging.getLogger("hejo_app")

AUTH, VOICE, INSTRUCTIONS, PROVIDER, MODEL = VOICE_CONFIG_PATHS
_SUBSCRIPTION = "subscription"
_AUTH_MODES = ("auto", _SUBSCRIPTION, "api_key", "nous")
_ALLOWED_KEYS = ("model", "voice", "instructions")

_lock = threading.Lock()  # PUT·DELETE는 하나씩 한다(이전 값 기록과 설정 쓰기가 섞이지 않게)


# -- 입력 ------------------------------------------------------------------------------------------------------------
def _is_text(value: Any) -> bool:
    """UTF-8로 저장할 수 있는 문자열인가(짝 없는 대리 문자는 Hermes 설정에 쓸 수 없다)."""
    if not isinstance(value, str):
        return False
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return True


def parse_voice_put(body: Any) -> dict[str, str]:
    """`PUT /head/voice` 본문 → 쓸 값(설정 이름 → 값). 계정 방식은 본문과 상관없이 넣는다. 틀리면 `400 invalid_request`(`details.field`)."""
    if not isinstance(body, dict):
        raise errors.invalid_request("요청 본문은 JSON 객체여야 합니다.")
    for key in body:
        if key not in _ALLOWED_KEYS:
            raise errors.ApiError(400, "invalid_request", "알 수 없는 필드입니다.", {"field": key})
    wanted = {AUTH: _SUBSCRIPTION}
    if "model" in body:
        model = body["model"]
        if model is None:
            wanted.update({PROVIDER: "", MODEL: ""})
        elif (isinstance(model, dict) and model.keys() == {"provider", "id"}
              and all(_is_text(v) and v.strip() for v in model.values())):
            wanted.update({PROVIDER: model["provider"], MODEL: model["id"]})
        else:
            raise errors.invalid_request("model은 비어 있지 않은 {provider, id} 객체이거나 null이어야 합니다.", "model")
    if "voice" in body:
        voice = body["voice"]
        if not isinstance(voice, str) or voice not in ("", *HEAD_VOICES):
            raise errors.invalid_request("고를 수 없는 목소리입니다.", "voice")
        wanted[VOICE] = voice
    if "instructions" in body:
        text = body["instructions"]
        if not _is_text(text) or len(text) > HEAD_VOICE_INSTRUCTIONS_MAX_CHARS:
            raise errors.invalid_request(f"말투는 {HEAD_VOICE_INSTRUCTIONS_MAX_CHARS}자까지의 글이어야 합니다.", "instructions")
        wanted[INSTRUCTIONS] = text
    return wanted


# -- 이전 값 기록 ------------------------------------------------------------------------------------------------------
# 항목은 `{before, written}`이다. `before`가 `None`이면 적히지 않았던 값이다. `written`은 HEJO가 쓴 값이다. 이미 HEJO가 쓴 값을
# 다시 바꾸는 동안에만 `[지금 값, 새 값]`이다. 이때 프로세스가 죽으면 둘 중 무엇이 적혔는지 알 수 없으므로 둘 다 HEJO의 값으로 본다.
def _ours(entry: dict | None) -> list[str]:
    if entry is None:
        return []
    written = entry["written"]
    return written if isinstance(written, list) else [written]


def _next_entry(entry: dict | None, now: Any, new: str) -> dict:
    """새 값을 쓰기 전에 남길 항목. 지금 값이 HEJO가 쓴 값이 아니면 사용자가 고친 값이므로 그 값이 새 이전 값이 된다."""
    if entry is not None and now in _ours(entry):
        return {"before": entry["before"], "written": [now, new]}
    return {"before": now, "written": new}


def _nest(values: dict[str, Any]) -> dict[str, Any]:
    """`{"a.b": 값}` → `update_config`가 깊게 합칠 `{"a": {"b": 값}}`."""
    patch: dict[str, Any] = {}
    for path, value in values.items():
        *parents, leaf = path.split(".")
        node = patch
        for part in parents:
            node = node.setdefault(part, {})
        node[leaf] = value
    return patch


def _hermes(fn: Callable[..., Any], *args: Any) -> Any:
    """Hermes 오류를 계약 오류로 바꾼다. 원문에는 설정 값이 섞일 수 있어 전달하지 않는다."""
    try:
        return fn(*args)
    except HermesUnavailable:
        raise errors.hermes_unavailable() from None
    except (HermesError, ValueError):
        raise errors.hermes_error() from None


class VoiceSettings:
    """`head`는 `head.Head`(기억 저장소와 헤드 지정), `admin`·`runner`는 Hermes 창구다."""

    def __init__(self, head: Any, admin: HermesAdmin, runner: HermesRunner):
        self.mem, self.scope, self.admin, self.runner = head.mem, head.scope, admin, runner

    # -- 요청 --------------------------------------------------------------------------------------------------------
    def get(self) -> dict[str, Any]:
        profile = self._head()
        return self._view(profile, self._read(profile))

    def put(self, body: Any) -> dict[str, Any]:
        wanted = parse_voice_put(body)
        with _lock:
            profile = self._head()
            if profile not in self._known():  # 없는 프로필에 쓰면 설정 파일이 새로 생긴다
                raise errors.hermes_error("Hermes에서 헤드 프로필을 찾지 못했습니다.")
            now = self._read(profile)
            changes = {path: new for path, new in wanted.items() if path not in now or now[path] != new}
            if changes:
                old = self._prior().get(profile, {})
                pending = {path: _next_entry(old.get(path), now.get(path), new) for path, new in changes.items()}
                with self.mem.txn():
                    if self.scope.head() != profile:  # Hermes를 읽는 사이 지정이 바뀌었다. 옛 헤드에 쓰지 않는다
                        raise errors.head_not_assigned()
                    self._save(profile, {**old, **pending})
                try:
                    _hermes(self.admin.update_config, profile, _nest(changes))
                except errors.ApiError:
                    self._settle(profile, old, pending, changes, None)
                    raise
                now = {**now, **changes}
                self._settle(profile, old, pending, changes, now)
            return self._view(profile, now)

    def delete(self) -> dict[str, Any]:
        """기록이 있는 모든 프로필을 되돌린다. 실패한 프로필의 기록은 남기고 나머지를 마저 한 뒤 첫 오류를 낸다."""
        with _lock:
            prior = self._prior()
            known = self._known() if prior else set()
            failure: errors.ApiError | None = None
            for profile, entries in prior.items():
                try:
                    if profile in known:
                        self._restore(profile, entries)
                except errors.ApiError as exc:
                    failure = failure or exc
                else:
                    self._save(profile, {})
            if failure is not None:
                raise failure
            profile = self.scope.head()
            return {"voice": self._view(profile, self._read(profile)) if profile else None}

    # -- Hermes ------------------------------------------------------------------------------------------------------
    def _head(self) -> str:
        profile = self.scope.head()
        if not profile:
            raise errors.head_not_assigned()
        return profile

    def _read(self, profile: str) -> dict[str, Any]:
        return _hermes(self.admin.read_voice_config, profile)

    def _known(self) -> set[str]:
        """Hermes에 있는 프로필 이름. 항상 있는 `default`가 빠진 목록은 믿지 않는다(멀쩡한 프로필을 사라진 것으로 보지 않게)."""
        names = {p.name for p in _hermes(self.runner.list_profiles)}
        if "default" not in names:
            raise errors.hermes_error()
        return names

    def _restore(self, profile: str, entries: dict[str, dict]) -> None:
        """지금 값이 HEJO가 쓴 값인 항목만 이전 값으로 돌린다. 없던 값은 빈 값이다(`update_config`는 키를 지우지 못한다)."""
        now = self._read(profile)
        changes = {}
        for path, entry in entries.items():
            before = "" if entry["before"] is None else entry["before"]
            if path in now and now[path] in _ours(entry) and now[path] != before:
                changes[path] = before
        if changes:
            _hermes(self.admin.update_config, profile, _nest(changes))

    def _view(self, profile: str, now: dict[str, Any]) -> dict[str, Any]:
        """HeadVoice 모양(키 순서는 계약 예시 그대로)."""
        def text(path: str) -> str:
            value = now.get(path)
            return value if isinstance(value, str) else ""

        auth = text(AUTH) if text(AUTH) in _AUTH_MODES else "auto"
        return {
            "profile": profile, "ready": auth == _SUBSCRIPTION, "auth": auth,
            "model": {"provider": text(PROVIDER), "id": text(MODEL)} if text(MODEL).strip() else None,
            "voice": text(VOICE) if text(VOICE) in HEAD_VOICES else "", "voices": list(HEAD_VOICES),
            "instructions": text(INSTRUCTIONS),
            "restorable": bool(self._prior()),  # 헤드가 바뀌었어도 되돌릴 예전 헤드가 있으면 참이다
        }

    # -- 기록 --------------------------------------------------------------------------------------------------------
    def _prior(self) -> dict[str, dict[str, dict]]:
        """프로필 → 설정 이름 → 항목. 다섯 설정 밖의 이름은 읽지 않는다(되돌리기가 다른 설정에 닿지 않게)."""
        found = {}
        for profile, entries in self.mem._meta_json(HEAD_VOICE_PRIOR_META_KEY).items():
            if isinstance(entries, dict):
                found[profile] = {path: entry for path, entry in entries.items()
                                  if path in VOICE_CONFIG_PATHS and isinstance(entry, dict) and entry.keys() == {"before", "written"}}
        return found

    def _save(self, profile: str, entries: dict[str, dict]) -> None:
        """그 프로필의 기록을 바꾼다. 비면 지운다."""
        with self.mem.txn():
            prior = {name: kept for name, kept in self._prior().items() if name != profile}
            if entries:
                prior[profile] = entries
            try:
                raw = json.dumps(prior) if prior else None
            except TypeError:  # 이전 값이 날짜처럼 JSON에 담을 수 없는 값이면 되돌릴 수 없으므로 바꾸지 않는다
                raise errors.hermes_error() from None
            self.mem._set_meta(HEAD_VOICE_PRIOR_META_KEY, raw)

    def _settle(self, profile: str, old: dict[str, dict], pending: dict[str, dict], changes: dict[str, str],
                now: dict[str, Any] | None) -> None:
        """쓰기가 끝난 뒤 실제로 적힌 값에 맞춰 기록을 정리한다(`now`가 없으면 다시 읽는다). 쓰이지 않은 항목은 쓰기 전 기록으로 돌린다.
        정리하지 못해도 미리 남긴 기록으로 되돌릴 수 있으므로 요청의 결과는 바꾸지 않는다."""
        try:
            now = self._read(profile) if now is None else now
            entries = dict(old)
            for path, new in changes.items():
                if now.get(path) != new:
                    continue
                if pending[path]["before"] == new:
                    entries.pop(path, None)  # 켜기 전 값으로 돌아왔다. 되돌릴 것이 없다
                else:
                    entries[path] = {"before": pending[path]["before"], "written": new}
            self._save(profile, entries)
        except (errors.ApiError, sqlite3.Error) as exc:
            log.warning("음성대화 기록을 정리하지 못했습니다: %s", type(exc).__name__)
