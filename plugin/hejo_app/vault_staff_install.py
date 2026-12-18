"""직원 홈의 잠금 요청 전용 플러그인. 기존 설정 값은 설치 기록에 넣지 않는다."""

from __future__ import annotations

import fcntl
import os
import re
import stat
from contextlib import ExitStack
from pathlib import Path

from .hermes_gateway import profile_home

PLUGIN = "hejo_app"
TOOL = "hejo_vault_request"
MANIFEST = f"""name: {PLUGIN}
version: 1.0.0
description: "HEJO 직원 금고 잠금 요청"
provides_tools:
  - {TOOL}
# hejo-staff-v1 """


class StaffInstallError(RuntimeError):
    pass


def _safe(path: Path, *, directory=False):
    info = path.lstat()
    valid = stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode) and info.st_nlink == 1
    if not valid or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise StaffInstallError("경로의 소유권과 권한을 확인하세요.")


def _package(added: set[str]) -> dict[str, bytes]:
    source = Path(__file__).parent / "head" / "vault_request_tool.py"
    return {
        "__init__.py": b"from .vault_request_tool import register_staff as register\n",
        "vault_request_tool.py": source.read_bytes(),
        "plugin.yaml": (MANIFEST + ",".join(sorted(added)) + "\n").encode(),
    }


def _owned(target: Path) -> set[str]:
    _safe(target, directory=True)
    manifest = target / "plugin.yaml"
    _safe(manifest)
    # 설치 시 추가한 키 이름만 기록한다. 제거 때 직원이 원래 쓰던 항목은 유지한다.
    added = set(filter(None, manifest.read_text().removeprefix(MANIFEST).strip().split(",")))
    files = _package(added)
    if not added <= {"plugins", "enabled", "plugin", "toolsets", "cli"}:
        raise StaffInstallError("기존 플러그인의 설치 기록을 확인할 수 없습니다.")
    for name, expected in files.items():
        path = target / name
        _safe(path)
        if path.read_bytes() != expected:
            raise StaffInstallError("변경된 플러그인은 자동으로 교체하지 않습니다.")
    for item in target.iterdir():
        if item.name == "__pycache__":
            _safe(item, directory=True)
            for cache in item.iterdir():
                _safe(cache)
                if not re.fullmatch(r"(__init__|vault_request_tool)\.cpython-\d+(\.opt-\d+)?\.pyc", cache.name):
                    raise StaffInstallError("다른 파일이 있습니다.")
        elif item.name not in files:
            raise StaffInstallError("다른 파일이 있습니다.")
    return added


def _list(data, key):
    value = data.get(key, [])
    if not isinstance(value, list) or not all(isinstance(name, str) for name in value):
        raise StaffInstallError("플러그인 또는 도구 목록을 확인하세요.")
    return value


def _settings(raw, remove=None):
    plugins = raw.get("plugins", {})
    platforms = raw.get("platform_toolsets", {})
    if not isinstance(plugins, dict) or not isinstance(platforms, dict):
        raise StaffInstallError("프로필 설정 형식을 확인하세요.")
    if remove is None:
        if PLUGIN in _list(plugins, "disabled") or TOOL in _list(raw, "disabled_toolsets"):
            raise StaffInstallError("비활성화 설정이 있습니다.")
        if "cli" not in platforms and "toolsets" not in raw:
            raise StaffInstallError("기본 도구 목록을 확인할 수 없습니다.")
    added = set()
    data = dict(raw)

    def change(values, key, name):
        if remove is None and name not in values:
            added.add(key)
            return [*values, name]
        if remove is not None and key in remove and name in values:
            values = values.copy()
            values.remove(name)
        return values

    if remove is None or "enabled" in plugins:
        enabled = change(_list(plugins, "enabled"), "plugin", PLUGIN)
        changed = {**plugins, "enabled": enabled}
        if remove is None:
            if "plugins" not in raw:
                added.add("plugins")
            if "enabled" not in plugins:
                added.add("enabled")
        elif not enabled and "enabled" in remove:
            del changed["enabled"]
        if remove is not None and "plugins" in remove and not changed:
            del data["plugins"]
        else:
            data["plugins"] = changed
    if "cli" in platforms:
        data["platform_toolsets"] = {**platforms, "cli": change(_list(platforms, "cli"), "cli", TOOL)}
    if "toolsets" in raw:
        data["toolsets"] = change(_list(raw, "toolsets"), "toolsets", TOOL)
    return data, added


def _restore_file(path, content):
    with path.open("xb") as stream:
        stream.write(content)


def _run(home, action):
    from hermes_cli.config import atomic_config_write, read_user_config_raw

    if (not home.is_absolute() or home.name.casefold() == "default" or home.parent.name != "profiles"
            or home != profile_home(home.name) or home.resolve(strict=True) != home):
        raise StaffInstallError("직원 프로필 홈을 확인하세요.")
    _safe(home.parent, directory=True)
    _safe(home, directory=True)
    config = home / "config.yaml"
    plugins = home / "plugins"
    target = plugins / PLUGIN
    with ExitStack() as stack:
        fd = os.open(home, os.O_DIRECTORY | os.O_NOFOLLOW)
        stack.callback(os.close, fd)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        _safe(config)
        if os.path.lexists(plugins):
            _safe(plugins, directory=True)
        installed = os.path.lexists(target)
        record = _owned(target) if installed else None
        if action == "remove" and not installed:
            return False
        raw = read_user_config_raw(config)
        if not isinstance(raw, dict) or not raw:
            raise StaffInstallError("프로필 설정을 확인할 수 없습니다.")
        data, added = _settings(raw, record if action == "remove" else None)
        if installed and action != "remove" and data != raw:
            raise StaffInstallError("설치 후 도구 설정이 바뀌었습니다.")
        if action == "inspect":
            return "installed" if installed else "ready"
        if installed and action == "install":
            return False
        with ExitStack() as rollback:
            if action == "install":
                if not plugins.exists():
                    plugins.mkdir(mode=0o700)
                    rollback.callback(plugins.rmdir)
                target.mkdir(mode=0o700)
                rollback.callback(target.rmdir)
                for name, content in _package(added).items():
                    path = target / name
                    with path.open("xb") as stream:
                        rollback.callback(path.unlink)
                        stream.write(content)
                _owned(target)
            if raw != data:
                _safe(config)
                if read_user_config_raw(config) != raw:
                    raise StaffInstallError("설치 중 프로필 설정이 변경됐습니다.")
                def restore_config():
                    # 원자적 교체 직후의 오류도 되돌리되 다른 작성자의 후속 변경은 보존한다.
                    _safe(config)
                    if read_user_config_raw(config) == data:
                        atomic_config_write(config, raw)

                rollback.callback(restore_config)
                atomic_config_write(config, data)
                if read_user_config_raw(config) != data:
                    raise StaffInstallError("설정 저장을 확인하지 못했습니다.")
            if action == "remove":
                if _owned(target) != record:
                    raise StaffInstallError("제거 중 설치 기록이 변경됐습니다.")
                cache = target / "__pycache__"
                if cache.exists():
                    for file in cache.iterdir():
                        file.unlink()
                    cache.rmdir()
                for name, content in reversed(_package(record).items()):
                    path = target / name
                    path.unlink()
                    rollback.callback(_restore_file, path, content)
                target.rmdir()
            rollback.pop_all()
        return True


def _apply(home: Path, action: str):
    try:
        return _run(home, action)
    except StaffInstallError:
        raise
    except Exception:
        raise StaffInstallError("직원 설치 경로와 Hermes 설정을 확인하세요.") from None


def inspect_staff(home: Path) -> str:
    return _apply(home, "inspect")


def install_staff(home: Path) -> bool:
    return _apply(home, "install")


def uninstall_staff(home: Path) -> bool:
    return _apply(home, "remove")
