"""직원 홈의 금고 요청·결과 대기 도구 설치. 기존 설정 값은 설치 기록에 넣지 않는다."""

from __future__ import annotations

import fcntl
import hashlib
import os
import re
import stat
from contextlib import ExitStack
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import NamedTuple

from .hermes_gateway import profile_home

PLUGIN = "hejo_app"
TOOL = "hejo_vault_request"
_WAIT_LINE = b"  - hejo_vault_wait\n"
_MARKER = b"# hejo-staff-v1 "
_PROVIDES = f"  - {TOOL}\n".encode() + _WAIT_LINE + _MARKER
MANIFEST = f"""name: {PLUGIN}
version: 1.0.0
description: "HEJO 직원 금고 잠금 요청"
provides_tools:
""".encode() + _PROVIDES

# 기존 개발실 설치본이 남아 있는 동안만 이 진입점과 선언에 직원 도구를 덧붙인다.
_STUDIO_COMMIT = b"c42d76ec09b9c416d2164aeaeae6698808a81cd4\n"
_STUDIO_INIT = "e9233be58eaacca166fff6e391c9b8e11e7a80add775dd433d2be8655854ef75"
_STUDIO_MANIFEST = "86f53bac80660fe53fe0de6887ea3bce0da5d8c054aea108efba0d39f629eeb3"
_REGISTER = b"\n    from .vault_request_tool import register_staff\n    register_staff(ctx)\n"
_SOURCE = Path(__file__).resolve().parents[1]
_TOOL_FILE = "hejo_app/head/vault_request_tool.py"
_RECORD = ".vault-staff-v1"
# 직원 전용·개발실 설치에는 배포 커밋 대신 도구 원본 자체를 대조한다.
_LOCK_ONLY = "57f2a4401ded0d1afe9dabb17a9556e81a6c91dd0b500d0e0fa8cedaf4132e2f"
_UNLOCK = "88753218562566ba946d3a75ac0be9a3935269deec68ffba0109cabca5d28b3c"
_FIRST_WAIT = "f292c9f92d2cb25c063839fa57df548d0c69d6cca3d9ac285f8828ed4275e540"
_GUIDED_WAIT = "9226b251b7ef40160219629bcd2ab29e1b9e7ede8f3c9239ec9b24cc941f6988"
_WAIT_TOOLS = (_FIRST_WAIT, _GUIDED_WAIT)
_PREVIOUS_TOOLS = {
    # 과거 전체 설치본은 배포 커밋을 유지한 채 잠금 해제 도구로 갱신된 경우도 있다.
    b"4e367bff96e34466061926c7143d6234b8d24227\n": (_LOCK_ONLY, _UNLOCK, *_WAIT_TOOLS),
    b"eaab7362098acd0e6674ea782113bf98bbd69e19\n": (_UNLOCK, *_WAIT_TOOLS),
    b"c258db1a19ffb542bb158c658142b474c701fd25\n": _WAIT_TOOLS,
    b"5dc55bacb9f0dfe206921724f0befd6991788a0c\n": _WAIT_TOOLS,
    b"bfc3ee79e2cc969f59169891b450a6f096cd00dd\n": (_GUIDED_WAIT,),
    b"43acdab8f6384fbe8728fd711128232b9761fee2\n": (_GUIDED_WAIT,),
    b"5f8e21d472ac422332f627d984f109df9cfd9b42\n": (_GUIDED_WAIT,),
    b"8be533f670e1a78ba03dcda088194d9c19f16715\n": (_GUIDED_WAIT,),
    b"dec8eaae8598ef9741bc94f207a1858d731a4b61\n": (_GUIDED_WAIT,),
    b"869091004c4bd70645e670d4e4f715c7d71b2641\n": (_GUIDED_WAIT,),
    b"c01b71ea776dc8c0e83df048f5033ed07c99cd74\n": (_GUIDED_WAIT,),
    b"9d315f87828d413ab4d0fd921d0c04b80333181b\n": (_GUIDED_WAIT,),
    b"24d1636613a983c66aa3d8f945dc144ab0232053\n": (_GUIDED_WAIT,),
}


class StaffInstallError(RuntimeError):
    pass


class _Previous(NamedTuple):
    path: Path
    content: bytes
    manifest: bytes
    replacement: bytes


def _safe(path: Path, *, directory=False):
    info = path.lstat()
    valid = stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode) and info.st_nlink == 1
    if not valid or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise StaffInstallError("경로의 소유권과 권한을 확인하세요.")


def _request_tool():
    return (_SOURCE / _TOOL_FILE).read_bytes()


def _previous_tool(path, manifest, expected, *, allowed=(_LOCK_ONLY, _UNLOCK, *_WAIT_TOOLS)):
    """이전 도구와 당시 선언이 함께 일치해야 두 파일을 일괄 교체할 수 있다."""
    _safe(path)
    content = path.read_bytes()
    actual = manifest.read_bytes()
    if content == _request_tool():
        if actual != expected:
            raise StaffInstallError("도구 선언이 배포 원본과 다릅니다.")
        return None
    digest = hashlib.sha256(content).hexdigest()
    original = expected if digest in _WAIT_TOOLS else expected.replace(_WAIT_LINE, b"")
    if digest in allowed and actual == original:
        return _Previous(path, content, actual, expected)
    raise StaffInstallError("변경된 요청 도구는 교체하지 않습니다.")


def _package(added: set[str]) -> dict[str, bytes]:
    return {
        "__init__.py": b"from .vault_request_tool import register_staff as register\n",
        "vault_request_tool.py": _request_tool(),
        "plugin.yaml": MANIFEST + _keys(added),
    }


def _full_install(target):
    commit = target / ".installed-commit"
    init = target / "__init__.py"
    _safe(commit)
    _safe(init)
    version = commit.read_bytes()
    if version != _STUDIO_COMMIT:
        if version not in _PREVIOUS_TOOLS:
            # 본체의 기록은 게이트웨이를 다시 켠 뒤에 생긴다(install.sh). 그때까지는 아래의 파일 대조로 판정한다.
            source = _SOURCE / ".installed-commit"
            installed = os.path.lexists(source)
            if installed:
                _safe(source)
            if not re.fullmatch(rb"[0-9a-f]{40}\n", version) or installed and version != source.read_bytes():
                raise StaffInstallError("확인되지 않은 플러그인 버전입니다.")
        for folder in (_SOURCE, target):
            _safe(folder / "hejo_app", directory=True)
            _safe(folder / "hejo_app/head", directory=True)
            _safe(folder / _TOOL_FILE)
        _safe(_SOURCE / "__init__.py")
        _safe(_SOURCE / "plugin.yaml")
        if init.read_bytes() != (_SOURCE / "__init__.py").read_bytes():
            raise StaffInstallError("배포 원본과 플러그인이 다릅니다.")
        previous = _previous_tool(target / _TOOL_FILE, target / "plugin.yaml",
                                  (_SOURCE / "plugin.yaml").read_bytes(), allowed=_PREVIOUS_TOOLS.get(version, ()))
        record = target / _RECORD
        if not os.path.lexists(record):
            return record, None, previous
        _safe(record)
        return record, _read_keys(record.read_bytes()), previous

    entry = init.read_bytes()
    manifest = target / "plugin.yaml"
    original, marker, keys = manifest.read_bytes().partition(_PROVIDES)
    if not marker:
        original, marker, keys = original.partition(_PROVIDES.replace(_WAIT_LINE, b""))
    base = entry.removesuffix(_REGISTER) if marker else entry
    if (hashlib.sha256(base).hexdigest() != _STUDIO_INIT
            or hashlib.sha256(original).hexdigest() != _STUDIO_MANIFEST):
        raise StaffInstallError("확인되지 않은 개발실 설치본입니다.")
    tool = target / "vault_request_tool.py"
    if not marker:
        if os.path.lexists(tool):
            raise StaffInstallError("기존 도구 파일은 교체하지 않습니다.")
        return (base, original), None, None
    if entry != base + _REGISTER:
        raise StaffInstallError("변경된 개발실 설치본입니다.")
    return (base, original), _read_keys(keys), _previous_tool(tool, manifest, original + _PROVIDES + keys)


def _keys(added):
    return (",".join(sorted(added)) + "\n").encode()


def _read_keys(keys):
    added = set(filter(None, keys.decode().strip().split(",")))
    if not added <= {"cli", "toolsets"} or keys != _keys(added):
        raise StaffInstallError("도구 설치 기록을 확인할 수 없습니다.")
    return added


def _owned(target: Path):
    """배포 형식별 원본 정보, 설치 때 추가한 설정 키, 교체 가능한 이전 도구를 반환한다."""
    _safe(target, directory=True)
    manifest = target / "plugin.yaml"
    _safe(manifest)
    if os.path.lexists(target / ".installed-commit"):
        return _full_install(target)
    # 설치 시 추가한 키 이름만 기록한다. 제거 때 직원이 원래 쓰던 항목은 유지한다.
    keys = manifest.read_bytes().partition(_MARKER)[2]
    added = set(filter(None, keys.decode().strip().split(",")))
    files = _package(added)
    if not added <= {"plugins", "enabled", "plugin", "toolsets", "cli"}:
        raise StaffInstallError("기존 플러그인의 설치 기록을 확인할 수 없습니다.")
    entry = target / "__init__.py"
    _safe(entry)
    if entry.read_bytes() != files[entry.name]:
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
    return None, added, _previous_tool(target / "vault_request_tool.py", manifest, files["plugin.yaml"])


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
            # 저장된 목록이 없으면 Hermes는 플러그인 도구를 기본으로 켠다(tools/toolsets.py의
            # _enabled_plugin_toolsets). 사용자가 한 번 끈 기록(known_plugin_toolsets)이 있으면 켜지지 않으므로 거절한다.
            known = raw.get("known_plugin_toolsets", {})
            if not isinstance(known, dict):
                raise StaffInstallError("기본 도구 목록을 확인할 수 없습니다.")
            if TOOL in _list(known, "cli"):
                raise StaffInstallError("직원 설정에서 요청 도구가 꺼져 있습니다.")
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
                raise StaffInstallError("설치 파일이 변경됐습니다.")
            tmp.chmod(stat.S_IMODE(path.lstat().st_mode))
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def _change_full(target, installation, added, rollback, *, remove, previous=None):
    if isinstance(installation, Path):
        # 현재 배포본은 직원 도구가 내장되어 있다. 추가한 설정 이름만 관리한다.
        if remove:
            if _owned(target) != (installation, added, previous):
                raise StaffInstallError("제거 중 설치 기록이 변경됐습니다.")
            installation.unlink()
            rollback.callback(_restore_file, installation, _keys(added))
        else:
            with installation.open("xb") as stream:
                rollback.callback(installation.unlink)
                stream.write(_keys(added))
    else:
        _change_studio(target, installation, added, rollback, remove=remove, previous=previous)
        previous = None
    if _owned(target) != (installation, None if remove else added, previous):
        raise StaffInstallError("설치 기록을 확인하지 못했습니다.")


def _change_studio(target, studio, added, rollback, *, remove, previous):
    entry, manifest = studio
    tool = target / "vault_request_tool.py"
    content = previous.content if previous else _request_tool()
    if not remove:
        with tool.open("xb") as stream:
            rollback.callback(tool.unlink)
            stream.write(content)
    for path, base, installed in (
        (target / "__init__.py", entry, entry + _REGISTER),
        (target / "plugin.yaml", manifest, previous.manifest if previous else manifest + _PROVIDES + _keys(added)),
    ):
        before, after = (installed, base) if remove else (base, installed)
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
        full, record, previous = _owned(target) if os.path.lexists(target) else (None, None, None)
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
            if previous:
                return "upgrade"
            return "installed" if installed else "ready"
        if installed and action == "install" and not previous:
            return False
        with ExitStack() as rollback:
            if previous and action == "install":
                tool, content, old_manifest, new_manifest = previous
                for path, before, after in ((tool, content, _request_tool()),
                                            (target / "plugin.yaml", old_manifest, new_manifest)):
                    if before == after:
                        continue
                    _replace(path, before, after)
                    rollback.callback(_replace, path, after, before)
                _safe(config)
                if _owned(target) != (full, record, None) or read_user_config_raw(config) != raw:
                    raise StaffInstallError("도구 교체 중 설치 상태가 변경됐습니다.")
            if action == "install" and installed:
                rollback.pop_all()
                return True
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
                _change_full(target, full, record, rollback, remove=True, previous=previous)
            elif action == "remove":
                if _owned(target) != (None, record, previous):
                    raise StaffInstallError("제거 중 설치 기록이 변경됐습니다.")
                cache = target / "__pycache__"
                if cache.exists():
                    for file in cache.iterdir():
                        file.unlink()
                    cache.rmdir()
                files = _package(record)
                if previous:
                    files[previous.path.name] = previous.content
                    files["plugin.yaml"] = previous.manifest
                for name, content in reversed(files.items()):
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
