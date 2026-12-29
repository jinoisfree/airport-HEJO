"""실제 Hermes 관리 어댑터: `HermesAdmin`(runner.py)을 공개 모듈과 공유 게이트웨이 RPC로 구현한다(계약 1.4절·2절).

- 고용: 게이트웨이 `profiles.create`(장부 `keep-host-wide`).
- 전용 프로필 비우기: 공식 명령 `hermes -p <이름> memory reset --yes`·`memory off`와 아래 툴셋 끄기.
- 직원 설정 읽기·쓰기·스킬: 공개 `hermes_cli.config`·`tools.skills_tool`. 그 프로필의 홈을 `hermes_constants.set_hermes_home_override`로,
  비밀 범위를 `agent.secret_scope`로 지정한 **별도 스레드**에서 부른다(요청 스레드의 범위를 건드리지 않는다).
- 툴셋·직원 기본 모델·Hermes 프로젝트 등록: 선택 표면(`profiles.describe`·`profiles.configure`·`projects.for_cwd`·`projects.create`,
  장부 `undecided`). `-32601`이면 `HermesUnsupported`(그 기능만 '이 Hermes에서 지원 안 함').

Hermes 모듈은 함수 안에서만 지연 import한다.
"""

from __future__ import annotations

import copy
import hashlib
import os
import re
import stat
import subprocess
import threading
from pathlib import Path
from typing import Any, Callable

from . import secret
from .adapter import external_process, process_hermes_home
from .constants import AVATAR_MAX_BYTES, FINANCE_TOOLSET, HEAD_TOOLSET, HIRE_PROFILE, MEMORY_PROFILE, PROFILE_NAME_PATTERN
from .hermes_gateway import GatewayPool, RpcError, profile_home, unavailable
from .hire import valid_profile_name
from .machines import _kill_group
from .runner import (
    AgentConfigSnapshot,
    HermesConfirmationRequired,
    HermesError,
    HermesProfileExists,
    HermesUnavailable,
    ModelRef,
    Skill,
    Toolset,
    read_question_timeout,
    voice_config_values,
)

APPROVAL_MODES = ("manual", "smart", "off")
DEFAULT_APPROVAL_MODE = "smart"      # Hermes 기본값(config_defaults `approvals.mode`)
DEFAULT_APPROVAL_TIMEOUT = 300       # Hermes 기본값(config_defaults `approvals.timeout`, 초)
MEMORY_COMMAND_SECONDS = 20.0        # 기억 명령 하나의 제한. 둘 다 늦어도 맥 앱이 고용을 기다리는 60초 안에 실패를 답한다


def _memory_command(profile: str, *args: str) -> None:
    """`hermes -p <이름> memory <args>`를 그 프로필의 홈에서 셸 없이 돌린다. 종료 코드가 0이 아니면 실패다. 출력은 읽지 않는다."""
    try:
        from hermes_cli.chat_launch import hermes_command  # type: ignore[import-not-found]
    except ImportError as exc:
        raise unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed") from exc
    env = {**os.environ, "HERMES_HOME": str(profile_home(profile))}
    try:
        process = subprocess.Popen(hermes_command(["-p", profile, "memory", *args]), stdin=subprocess.DEVNULL,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env, start_new_session=True)
    except OSError as exc:
        raise unavailable("Hermes 기억 명령을 실행하지 못했습니다.", f"command_{type(exc).__name__}") from exc
    try:
        code = process.wait(MEMORY_COMMAND_SECONDS)
    except subprocess.TimeoutExpired:
        _kill_group(process)
        raise unavailable("Hermes 기억 명령의 응답 시간이 지났습니다.", "command_timeout") from None
    if code != 0:
        raise HermesError("Hermes가 기억 명령을 끝내지 못했습니다.")


def _in_profile_home(profile: str, work: Callable[[Path], Any]) -> Any:
    """`work(홈)`을 그 프로필의 홈·비밀 범위를 정한 새 스레드에서 부른다. 새 스레드는 요청 스레드의 문맥 변수를 물려받지 않는다."""
    home = profile_home(profile)
    box: dict[str, Any] = {}

    def run() -> None:
        try:
            from hermes_constants import reset_hermes_home_override, set_hermes_home_override  # type: ignore[import-not-found]

            from agent.secret_scope import refresh_installed_secret_scope, reset_secret_scope, set_secret_scope  # type: ignore[import-not-found]
        except ImportError as exc:
            box["error"] = unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed")
            box["error"].__cause__ = exc
            return
        try:
            token = set_hermes_home_override(str(home))
        except Exception as exc:  # noqa: BLE001 - 범위를 바꿀 수 없으면 Hermes 오류다
            box["error"] = HermesError(f"프로필 범위를 지정하지 못했습니다: {type(exc).__name__}")
            return
        try:
            # 홈만 정하면 프로필이 여럿인 서버에서 툴셋 연결 검사가 비밀값을 읽지 못한다(계약 2절 직원 설정 어댑터).
            # 빈 범위를 정하고 Hermes가 채우게 한다: 서버를 켠 프로필만 서버의 환경 변수도 받는데, 그 판정은 Hermes가 한다.
            try:
                secret_token = set_secret_scope({}, profile_home=str(home))
            except Exception as exc:  # noqa: BLE001 - 종류만 남긴다(값·경로는 올리지 않는다)
                box["error"] = HermesError(f"프로필 범위를 지정하지 못했습니다: {type(exc).__name__}")
                return
            try:
                try:
                    filled, reason = refresh_installed_secret_scope(home), "비밀 범위 없음"
                except Exception as exc:  # noqa: BLE001 - 위와 같다
                    filled, reason = False, type(exc).__name__
                if filled:
                    box["value"] = work(home)
                else:
                    box["error"] = HermesError(f"프로필 범위를 지정하지 못했습니다: {reason}")
            except BaseException as exc:  # noqa: BLE001 - 호출한 스레드에서 다시 올린다
                box["error"] = exc
            finally:
                reset_secret_scope(secret_token)
                del secret_token  # 올린 예외는 이 프레임도 들고 간다. 비밀값에 닿는 것을 남기지 않는다.
        finally:
            reset_hermes_home_override(token)

    thread = threading.Thread(target=run, name="hejo-profile-scope", daemon=True)
    thread.start()
    thread.join()
    if "error" in box:
        raise box["error"]
    return box.get("value")


def _deep_merge(base: dict[str, Any], patch: dict[str, Any]) -> dict[str, Any]:
    merged = dict(base)
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = _deep_merge(merged[key], value)
        else:
            merged[key] = value
    return merged


def _normalize_mode(mode: Any) -> str:
    """Hermes `approval.context._normalize_approval_mode`와 같다: YAML `false`→`off`, `true`→`manual`, 모르는 값→`manual`."""
    if mode is False:
        return "off"
    if mode is True:
        return "manual"
    if isinstance(mode, str) and mode.strip().lower() in APPROVAL_MODES:
        return mode.strip().lower()
    return "manual"


_PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def avatar_profile_home(hermes_home: Path, profile: str) -> Path | None:
    """계약 6절 직원 사진의 프로필 홈: `default`는 `$HERMES_HOME` 자체, 그 밖은 `$HERMES_HOME/profiles/<이름>`. 이름 규칙에 안 맞으면 `None`."""
    if profile == "default":
        return hermes_home
    if not re.fullmatch(PROFILE_NAME_PATTERN, profile):
        return None
    return hermes_home / "profiles" / profile


def read_avatar_file(profile_home: Path, *, whole: bool) -> tuple[os.stat_result, bytes] | None:
    """`<profile_home>/assets/avatar.png`가 읽을 수 있는 사진이면 `(stat, 바이트)`, 아니면 `None`(예외를 올리지 않는다).

    실제 경로가 `assets`(실제 경로) 안의 일반 파일이고 크기가 1..`AVATAR_MAX_BYTES`이며 PNG 서명으로 시작해야 한다.
    `whole`이 거짓이면 서명만 읽는다. 읽기만 하고, 경로·바이트는 로그에 남기지 않는다."""
    try:
        assets = os.path.realpath(profile_home / "assets")
        target = os.path.realpath(profile_home / "assets" / "avatar.png")
        if target == assets or os.path.commonpath([assets, target]) != assets:
            return None
        fd = os.open(target, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or not 1 <= info.st_size <= AVATAR_MAX_BYTES:
                return None
            want = AVATAR_MAX_BYTES + 1 if whole else len(_PNG_SIGNATURE)
            chunks: list[bytes] = []
            size = 0
            while size < want:
                chunk = os.read(fd, want - size)
                if not chunk:
                    break
                chunks.append(chunk)
                size += len(chunk)
        finally:
            os.close(fd)
    except (OSError, ValueError):
        return None
    data = b"".join(chunks)
    if not data.startswith(_PNG_SIGNATURE) or len(data) > AVATAR_MAX_BYTES:
        return None
    return info, data


class HermesAdminAdapter:
    """`HermesAdmin` 구현. 세션 어댑터와 같은 연결 계층(`GatewayPool`)을 쓴다."""

    def __init__(self, pool: GatewayPool) -> None:
        self.pool = pool
        self.blanked: set[str] = set()
        # 툴셋과 설정은 전체 목록·문서를 다시 쓰므로 같은 어댑터의 변경을 직렬화한다. 비우기는 잠근 채 툴셋을 끈다.
        self._writes = threading.RLock()

    def _avatar(self, profile: str, *, whole: bool) -> tuple[os.stat_result, bytes] | None:
        """직원 사진(계약 6절): Hermes 모듈 없이 파일만 읽는다. 홈을 모르거나 판정에 걸리면 `None`."""
        try:
            home = avatar_profile_home(process_hermes_home(), profile)
        except HermesUnavailable:
            return None
        return read_avatar_file(home, whole=whole) if home is not None else None

    def avatar_version(self, profile: str) -> str | None:
        found = self._avatar(profile, whole=False)
        if found is None:
            return None
        info = found[0]
        return hashlib.sha256(f"{info.st_size}:{info.st_mtime_ns}".encode()).hexdigest()[:16]

    def read_avatar(self, profile: str) -> bytes | None:
        found = self._avatar(profile, whole=True)
        return found[1] if found is not None else None

    # -- 고용 --------------------------------------------------------------------------------------------------
    def create_profile(self, name: str, *, description: str | None, clone_from: str = "default", soul: str | None = None) -> None:
        if not valid_profile_name(name) or name == "default":
            raise HermesError("새 프로필 이름이 Hermes 규칙에 맞지 않습니다.")
        params: dict[str, Any] = {"name": name, "clone_from": clone_from}
        if description:
            params["description"] = description
        if soul:
            params["soul"] = soul
        try:
            result = self.pool.call("default", "profiles.create", params)
        except RpcError as exc:
            if str(exc.data.get("type") or "") == "FileExistsError":
                raise HermesProfileExists("같은 이름의 프로필이 이미 있습니다.") from exc
            raise
        if not isinstance(result, dict) or result.get("ok") is not True or result.get("name") != name:
            raise HermesError("Hermes가 프로필 생성을 확인하지 못했습니다.")
        listing = self.pool.call("default", "profiles.list", {"include_sessions": False})
        rows = listing.get("profiles") if isinstance(listing, dict) else None
        if not isinstance(rows, list) or not any(isinstance(row, dict) and row.get("name") == name for row in rows):
            raise HermesError("생성한 프로필을 Hermes 목록에서 확인하지 못했습니다.")

    def blank_profile(self, name: str) -> None:
        if name not in (HIRE_PROFILE, MEMORY_PROFILE):  # 다른 직원의 기억을 지우는 길을 만들지 않는다
            raise HermesError("비울 수 없는 프로필입니다.")
        with self._writes:
            _memory_command(name, "reset", "--yes")
            _memory_command(name, "off")
            states = self._toolset_states(name)
            for toolset in (HEAD_TOOLSET, FINANCE_TOOLSET, "hejo_devroom", "hejo_secure_input"):  # 지정된 담당만 쓰는 도구
                if states.get(toolset):
                    self.set_toolset(name, toolset, False)
        self.blanked.add(name)

    # -- 툴셋(선택 표면) -----------------------------------------------------------------------------------------
    def _toolset_states(self, profile: str) -> dict[str, bool]:
        data = self.pool.call("default", "profiles.describe", {"name": profile})
        if not isinstance(data, dict) or data.get("name") != profile or not isinstance(data.get("toolsets"), list):
            raise HermesError("Hermes 툴셋 목록을 확인하지 못했습니다.")
        states = {}
        for row in data["toolsets"]:
            name = row.get("name") if isinstance(row, dict) else None
            if not isinstance(name, str) or not name.strip() or name in states or not isinstance(row.get("enabled"), bool):
                raise HermesError("Hermes 툴셋 상태가 불분명합니다.")
            states[name] = row["enabled"]
        return states

    def _configure(self, params: dict[str, Any], field: str) -> None:
        result = self.pool.call("default", "profiles.configure", params)
        if not isinstance(result, dict) or result.get("ok") is not True:
            raise HermesError("Hermes가 프로필 변경을 확인하지 못했습니다.")
        if field == "model" and result.get("confirm_required") is True:
            raise HermesConfirmationRequired(str(result.get("confirm_message") or "확인이 필요한 변경입니다."))
        applied = result.get("applied")
        if not isinstance(applied, dict) or applied.get(field) is not True:
            raise HermesError("Hermes가 프로필 변경을 적용하지 못했습니다.")

    @staticmethod
    def _available_toolsets(_home: Path) -> dict[str, bool]:
        """연결 여부(`configured`): 공개 `tools.registry.registry.get_available_toolsets()`의 `available`.

        레지스트리 표에는 이 프로세스에서 도구 모듈을 이미 import한 툴셋만 있다(앱 서버에서는 file·memory·clarify·web 같은
        기본 툴셋이 아예 빠진다). 그래서 표에 있는 툴셋만 `available`이 정확히 True일 때 True, 아니면 False로 돌려주고,
        표에 없는 툴셋은 돌려주지 않는다. 표에 없거나 레지스트리를 읽지 못하면 이 프로세스에서는 모르는 것이므로 연결 필요로
        단정하지 않고 연결된 것으로 본다(`list_toolsets`의 기본값 True, `hire.py`의 "Hermes 목록에 보이기만 하면 연결된 것"과 같다).
        """
        try:
            from tools.registry import registry  # type: ignore[import-not-found]

            table = registry.get_available_toolsets()
        except Exception:  # noqa: BLE001 - 보조 정보: 모르면 연결 필요로 단정하지 않는다(빈 표 → 모두 연결됨)
            return {}
        if not isinstance(table, dict):
            return {}
        return {str(k): isinstance(v, dict) and v.get("available") is True for k, v in table.items()}

    def list_toolsets(self, profile: str) -> list[Toolset]:
        states = self._toolset_states(profile)
        available = self._public(profile, self._available_toolsets)
        # 레지스트리 표에 없는 툴셋 = 이 프로세스에서 모름 → 연결된 것으로 본다(연결 필요로 보이지 않게).
        return [Toolset(name=name, configured=available.get(name, True), enabled=enabled) for name, enabled in states.items()]

    def secret_toolsets(self, profile: str) -> list[str]:
        """시크릿 세션에 넘길 도구 묶음(계약 6절 **시크릿 대화**). 거절할 직원이거나 설정·모델 목록을 읽지 못하면 `HermesError`다."""
        def work(home: Path) -> dict[str, Any] | None:
            from hermes_cli.config import load_config, read_user_config_raw  # type: ignore[import-not-found]

            try:
                read_user_config_raw(home / "config.yaml")  # `load_config`는 깨진 파일을 알리지 않고 기본값이나 예전 값을 준다
                return load_config()
            except Exception:  # noqa: BLE001 - 읽지 못한 이유는 `secret.refusal`이 한 문장으로 준다
                return None

        config = self._public(profile, work)
        options = self.pool.call(profile, "model.options", {})
        providers = options.get("providers") if isinstance(options, dict) else None
        if not isinstance(providers, list):
            raise HermesError("이 직원의 모델 목록을 읽지 못해 시크릿 대화를 시작하지 않았습니다.")
        rows = sorted((row for row in providers if isinstance(row, dict) and row.get("slug")), key=external_process)  # 이름이 겹치면 외부 실행기로 본다
        # 설정에는 제공자의 별명이 적혀 있을 수 있다.
        known = {name: external_process(row) for row in rows for name in (row["slug"], *(row.get("aliases") or []))}
        given = secret.toolsets(self.list_toolsets(profile))
        reason = secret.refusal(config, known, given)
        if reason is not None:
            raise HermesError(reason)
        return given

    def set_toolset(self, profile: str, name: str, enabled: bool) -> None:
        with self._writes:
            states = self._toolset_states(profile)
            if name not in states or not isinstance(enabled, bool):
                raise HermesError("변경할 툴셋을 확인하지 못했습니다.")
            if states[name] is enabled:
                return
            states[name] = enabled
            wanted = sorted(key for key, value in states.items() if value)
            self._configure({"name": profile, "enabled_toolsets": wanted}, "toolsets")
            if self._toolset_states(profile) != states:
                raise HermesError("저장한 툴셋 상태가 요청과 다릅니다.")

    # -- 스킬(공개 모듈) -----------------------------------------------------------------------------------------
    def list_skills(self, profile: str) -> list[Skill]:
        def work(_home: Path) -> list[Skill]:
            from hermes_cli.config import load_config  # type: ignore[import-not-found]
            from tools.skills_tool import find_all_skills  # type: ignore[import-not-found]

            disabled = (load_config().get("skills") or {}).get("disabled") or []
            disabled = {str(s).lower() for s in disabled} if isinstance(disabled, list) else set()
            descriptions: dict[str, str] = {}
            for row in find_all_skills(skip_disabled=True):
                name = row.get("name") if isinstance(row, dict) else None
                if not isinstance(name, str) or not name.strip():
                    continue
                description = row.get("description")
                descriptions.setdefault(name, description if isinstance(description, str) else "")
            return [
                Skill(name=name, enabled=name.lower() not in disabled, description=description)
                for name, description in sorted(descriptions.items())
            ]

        return self._public(profile, work)

    def set_skill(self, profile: str, name: str, enabled: bool) -> None:
        def work(home: Path) -> None:
            from hermes_cli.config import atomic_config_write, read_user_config_raw  # type: ignore[import-not-found]

            path = home / "config.yaml"
            raw = read_user_config_raw(path)
            data = copy.deepcopy(dict(raw))
            skills = data.get("skills", {})
            disabled = skills.get("disabled", []) if isinstance(skills, dict) else None
            if not isinstance(disabled, list) or not all(isinstance(s, str) for s in disabled):
                raise HermesError("Hermes 스킬 설정을 확인하지 못했습니다.")
            keep = [s for s in disabled if s.lower() != name.lower()]
            if not enabled:
                keep.append(name)
            data["skills"] = {**skills, "disabled": sorted(set(keep))}
            atomic_config_write(path, data)

        with self._writes:
            current = {s.name: s.enabled for s in self.list_skills(profile)}
            if name not in current or not isinstance(enabled, bool):
                raise HermesError("변경할 스킬을 확인하지 못했습니다.")
            if current[name] is enabled:
                return
            self._public(profile, work)
            if not any(s.name == name and s.enabled is enabled for s in self.list_skills(profile)):
                raise HermesError("저장한 스킬 상태가 요청과 다릅니다.")

    # -- 직원 설정(공개 모듈 + 선택 표면) ---------------------------------------------------------------------------
    def get_agent_config(self, profile: str) -> AgentConfigSnapshot:
        def work(_home: Path) -> AgentConfigSnapshot:
            from hermes_cli.config import load_config  # type: ignore[import-not-found]

            config = load_config()
            section = config.get("model")
            section = section if isinstance(section, dict) else {"default": section} if isinstance(section, str) else {}
            model_id = str(section.get("default") or "").strip()
            model = ModelRef(provider=str(section.get("provider") or ""), id=model_id) if model_id else None
            agent = config.get("agent") if isinstance(config.get("agent"), dict) else {}
            raw_effort = agent.get("reasoning_effort")
            if raw_effort is False:
                reasoning: str | None = "none"  # YAML `false` = 추론 끔(Hermes `parse_reasoning_effort`)
            else:
                reasoning = (str(raw_effort).strip().lower() or None) if isinstance(raw_effort, str) else None
            approvals = config.get("approvals") if isinstance(config.get("approvals"), dict) else {}
            timeout = approvals.get("timeout", DEFAULT_APPROVAL_TIMEOUT)
            timeout = timeout if isinstance(timeout, int) and not isinstance(timeout, bool) else DEFAULT_APPROVAL_TIMEOUT
            question_timeout, question_timeout_key = read_question_timeout(config)
            return AgentConfigSnapshot(model=model, reasoning=reasoning,
                                       approvals_mode=_normalize_mode(approvals.get("mode", DEFAULT_APPROVAL_MODE)), approvals_timeout=timeout,
                                       question_timeout=question_timeout, question_timeout_key=question_timeout_key)

        return self._public(profile, work)

    def set_model(self, profile: str, provider: str, model: str, *, confirm: bool = False) -> None:
        if not all(isinstance(s, str) and s.strip() for s in (provider, model)) or not isinstance(confirm, bool):
            raise HermesError("모델 변경 요청을 확인하지 못했습니다.")
        params: dict[str, Any] = {"name": profile, "model": model, "provider": provider}
        if confirm:
            params["confirm_expensive_model"] = True
        with self._writes:
            if self.get_agent_config(profile).model != ModelRef(provider, model):
                self._configure(params, "model")

    def read_voice_config(self, profile: str) -> dict[str, Any]:
        """기본값을 섞지 않은 `config.yaml`의 음성 값 다섯 개(되돌리기에 쓰므로 적히지 않은 값과 빈 값을 구분한다)."""
        def work(home: Path) -> dict[str, Any]:
            from hermes_cli.config import read_user_config_raw  # type: ignore[import-not-found]

            return voice_config_values(read_user_config_raw(home / "config.yaml"))

        return self._public(profile, work)

    def update_config(self, profile: str, patch: dict[str, Any]) -> None:
        """그 프로필 `config.yaml`을 있는 그대로 읽어 `patch`를 깊게 합쳐 저장한다(공개 `atomic_config_write`, 주석 보존).
        `None`은 Hermes 기본값 표기(빈 문자열)로 보낸다. **`model` 키는 받지 않는다**(`ValueError`): 모델은 `set_model`로만 바꾼다."""
        if "model" in patch:
            raise ValueError("update_config는 model 키를 보내지 않습니다(모델은 set_model로만 바꿉니다).")

        def blank(node: Any) -> Any:
            if node is None:
                return ""
            return {k: blank(v) for k, v in node.items()} if isinstance(node, dict) else node

        def work(home: Path) -> None:
            from hermes_cli.config import atomic_config_write, read_user_config_raw  # type: ignore[import-not-found]

            path = home / "config.yaml"
            raw = dict(read_user_config_raw(path))
            changes = blank(patch)
            data = _deep_merge(copy.deepcopy(raw), changes)
            if data == raw:
                return
            atomic_config_write(path, data)
            stored = dict(read_user_config_raw(path))
            if _deep_merge(stored, changes) != stored:
                raise HermesError("저장한 프로필 설정이 요청과 다릅니다.")

        with self._writes:
            self._public(profile, work)

    # -- Hermes 프로젝트 등록(선택 표면) ------------------------------------------------------------------------------
    def register_project(self, profile: str, name: str, path: str) -> None:
        """같은 폴더가 이미 그 프로필의 Hermes 프로젝트면 건너뛰고, 아니면 만든다. 실패는 호출한 쪽이 경고만 남긴다."""
        found = self.pool.call(profile, "projects.for_cwd", {"cwd": path}) or {}
        project = found.get("project") if isinstance(found, dict) else None
        if isinstance(project, dict) and path in {str(project.get("primary_path") or ""), *(
                str(f.get("path") or "") for f in project.get("folders") or [] if isinstance(f, dict))}:
            return
        self.pool.call(profile, "projects.create", {"name": name, "primary_path": path})

    # -- 공통 ----------------------------------------------------------------------------------------------------
    def _public(self, profile: str, work: Callable[[Path], Any]) -> Any:
        """공개 모듈 호출을 그 프로필 범위에서 하고, Hermes 쪽 예외를 `HermesError`로 바꾼다(종류만 남긴다)."""
        try:
            return _in_profile_home(profile, work)
        except (HermesError, ValueError):
            raise
        except ImportError as exc:
            raise unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed") from exc
        except Exception as exc:  # noqa: BLE001 - Hermes 설정 오류의 종류만 올린다(값·경로는 올리지 않는다)
            raise HermesError(f"Hermes 설정을 다루지 못했습니다: {type(exc).__name__}") from exc
