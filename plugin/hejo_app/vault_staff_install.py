"""직원 홈의 잠금 요청 도구 설치. 기존 설정 값은 설치 기록에 넣지 않는다."""

from __future__ import annotations

import fcntl
import hashlib
import os
import re
import stat
from contextlib import ExitStack
from pathlib import Path
from tempfile import NamedTemporaryFile

from .hermes_gateway import profile_home

PLUGIN = "hejo_app"
TOOL = "hejo_vault_request"
MANIFEST = f"""name: {PLUGIN}
version: 1.0.0
description: "HEJO 직원 금고 잠금 요청"
provides_tools:
  - {TOOL}
# hejo-staff-v1 """

# 기존 개발실 설치본이 남아 있는 동안만 이 진입점과 선언에 직원 도구를 덧붙인다.
_STUDIO_COMMIT = b"c42d76ec09b9c416d2164aeaeae6698808a81cd4\n"
_STUDIO_INIT = "e9233be58eaacca166fff6e391c9b8e11e7a80add775dd433d2be8655854ef75"
_STUDIO_MANIFEST = "86f53bac80660fe53fe0de6887ea3bce0da5d8c054aea108efba0d39f629eeb3"
_REGISTER = b"\n    from .vault_request_tool import register_staff\n    register_staff(ctx)\n"
_PROVIDES = f"  - {TOOL}\n# hejo-staff-v1 ".encode()
_SOURCE = Path(__file__).resolve().parents[1]
_TOOL_FILE = "hejo_app/head/vault_request_tool.py"
_RECORD = ".vault-staff-v1"


class StaffInstallError(RuntimeError):
    pass


def _safe(path: Path, *, directory=False):
    info = path.lstat()
    valid = stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode) and info.st_nlink == 1
    if not valid or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise StaffInstallError("경로의 소유권과 권한을 확인하세요.")


def _request_tool():
    return (_SOURCE / _TOOL_FILE).read_bytes()


def _package(added: set[str]) -> dict[str, bytes]:
    return {
        "__init__.py": b"from .vault_request_tool import register_staff as register\n",
        "vault_request_tool.py": _request_tool(),
        "plugin.yaml": MANIFEST.encode() + _keys(added),
    }


def _full_install(target):
    commit = target / ".installed-commit"
    init = target / "__init__.py"
    _safe(commit)
    _safe(init)
    version = commit.read_bytes()
    if version != _STUDIO_COMMIT:
        _safe(_SOURCE / ".installed-commit")
        if (not re.fullmatch(rb"[0-9a-f]{40}\n", version)
                or version != (_SOURCE / ".installed-commit").read_bytes()):
            raise StaffInstallError("확인되지 않은 플러그인 버전입니다.")
        for folder in (_SOURCE, target):
            _safe(folder / "hejo_app", directory=True)
            _safe(folder / "hejo_app/head", directory=True)
            _safe(folder / _TOOL_FILE)
        for name in ("__init__.py", "plugin.yaml", _TOOL_FILE):
            if name != _TOOL_FILE:
                _safe(_SOURCE / name)
            if (target / name).read_bytes() != (_SOURCE / name).read_bytes():
                raise StaffInstallError("배포 원본과 플러그인이 다릅니다.")
        record = target / _RECORD
        if not os.path.lexists(record):
            return record, None
        _safe(record)
        return record, _read_keys(record.read_bytes())

    entry = init.read_bytes()
    original, marker, keys = (target / "plugin.yaml").read_bytes().partition(_PROVIDES)
    base = entry.removesuffix(_REGISTER) if marker else entry
    if (hashlib.sha256(base).hexdigest() != _STUDIO_INIT
            or hashlib.sha256(original).hexdigest() != _STUDIO_MANIFEST):
        raise StaffInstallError("확인되지 않은 개발실 설치본입니다.")
    tool = target / "vault_request_tool.py"
    if not marker:
        if os.path.lexists(tool):
            raise StaffInstallError("기존 도구 파일은 교체하지 않습니다.")
        return (base, original), None
    _safe(tool)
    if entry != base + _REGISTER or tool.read_bytes() != _request_tool():
        raise StaffInstallError("변경된 개발실 설치본입니다.")
    return (base, original), _read_keys(keys)


def _keys(added):
    return (",".join(sorted(added)) + "\n").encode()


def _read_keys(keys):
    added = set(filter(None, keys.decode().strip().split(",")))
    if not added <= {"cli", "toolsets"} or keys != _keys(added):
        raise StaffInstallError("도구 설치 기록을 확인할 수 없습니다.")
    return added


def _owned(target: Path) -> tuple[Path | tuple[bytes, bytes] | None, set[str] | None]:
    """전체 배포본의 기록 경로 또는 개발실 원본 두 파일과, 설치 시 추가된 키를 반환한다."""
    _safe(target, directory=True)
    manifest = target / "plugin.yaml"
    _safe(manifest)
    if os.path.lexists(target / ".installed-commit"):
        return _full_install(target)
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
    return None, added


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


def _replace(path, before, after):
    with NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        tmp = Path(stream.name)
        try:
            stream.write(after)
            stream.close()
            _safe(path)
            if path.read_bytes() != before:
                raise StaffInstallError("개발실 파일이 변경됐습니다.")
            tmp.chmod(stat.S_IMODE(path.lstat().st_mode))
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def _change_full(target, installation, added, rollback, *, remove):
    if isinstance(installation, Path):
        # 현재 배포본은 직원 도구가 내장되어 있다. 추가한 설정 이름만 관리한다.
        if remove:
            if _owned(target) != (installation, added):
                raise StaffInstallError("제거 중 설치 기록이 변경됐습니다.")
            installation.unlink()
            rollback.callback(_restore_file, installation, _keys(added))
        else:
            with installation.open("xb") as stream:
                rollback.callback(installation.unlink)
                stream.write(_keys(added))
    else:
        _change_studio(target, installation, added, rollback, remove=remove)
    if _owned(target) != (installation, None if remove else added):
        raise StaffInstallError("설치 기록을 확인하지 못했습니다.")


def _change_studio(target, studio, added, rollback, *, remove):
    entry, manifest = studio
    tool = target / "vault_request_tool.py"
    content = _request_tool()
    if not remove:
        with tool.open("xb") as stream:
            rollback.callback(tool.unlink)
            stream.write(content)
    for path, base, suffix in (
        (target / "__init__.py", entry, _REGISTER),
        (target / "plugin.yaml", manifest, _PROVIDES + _keys(added)),
    ):
        before, after = (base + suffix, base) if remove else (base, base + suffix)
        _replace(path, before, after)
        rollback.callback(_replace, path, after, before)
    if remove:
        _safe(tool)
        if tool.read_bytes() != content:
            raise StaffInstallError("도구 파일이 변경됐습니다.")
        tool.unlink()
        rollback.callback(_restore_file, tool, content)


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
        full, record = _owned(target) if os.path.lexists(target) else (None, None)
        installed = record is not None
        if action == "remove" and not installed:
            return False
        raw = read_user_config_raw(config)
        if not isinstance(raw, dict) or not raw:
            raise StaffInstallError("프로필 설정을 확인할 수 없습니다.")
        data, added = _settings(raw, record if action == "remove" else None)
        if full and "plugin" in added:
            raise StaffInstallError("기존 개발실 플러그인이 활성화되어 있지 않습니다.")
        if installed and action != "remove" and data != raw:
            raise StaffInstallError("설치 후 도구 설정이 바뀌었습니다.")
        if action == "inspect":
            return "installed" if installed else "ready"
        if installed and action == "install":
            return False
        with ExitStack() as rollback:
            if action == "install" and full:
                _change_full(target, full, added, rollback, remove=False)
            elif action == "install":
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
            if action == "remove" and full:
                _change_full(target, full, record, rollback, remove=True)
            elif action == "remove":
                if _owned(target) != (None, record):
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
