"""외부 기억 저장 위치와 볼륨 검증. 전용 마운트 설정은 기존 경로로 대체하지 않는다."""

import os
import plistlib
import stat
import subprocess
from collections.abc import Callable
from pathlib import Path
from threading import Lock
from uuid import UUID
from xml.parsers.expat import ExpatError


def _mount(path: Path) -> Path:
    path = path.resolve(strict=True)
    while not path.is_mount():
        if path == path.parent:
            raise OSError
        path = path.parent
    return path


def _verified_mount(mount: Path, identity: UUID, dedicated: bool) -> Path:
    device = subprocess.run(
        ["/usr/sbin/diskutil", "info", "-plist", str(mount)],
        capture_output=True, timeout=3, check=True)
    meta = plistlib.loads(device.stdout)
    if (not isinstance(meta, dict) or not isinstance(meta.get("VolumeUUID"), str)
            or UUID(meta["VolumeUUID"]) != identity or meta.get("Internal") is not False
            or meta.get("SolidState") is not True or meta.get("FileVault") is not True
            or not isinstance(meta.get("MountPoint"), str)
            or dedicated and (meta["VolumeUUID"].lower() != str(identity)
                              or meta.get("GlobalPermissionsEnabled") is not True
                              or meta.get("Locked", False) is not False
                              or meta.get("Writable", True) is not True
                              or meta.get("Encryption", True) is not True
                              or meta["MountPoint"] != str(mount))):
        raise ValueError
    return Path(meta["MountPoint"])


def _private_folder(parent: Path, mount: Path):
    if mount.resolve(strict=True) != mount or not mount.is_mount():
        raise OSError
    root = mount.stat()
    info = parent.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or stat.S_IMODE(info.st_mode) != 0o700 or root.st_dev != info.st_dev):
        raise OSError
    try:
        recall = (parent / "recall").lstat()
    except FileNotFoundError:
        pass  # 최초 승인 시 RecallStore가 생성한다.
    else:
        if (not stat.S_ISDIR(recall.st_mode) or recall.st_uid != os.getuid()
                or stat.S_IMODE(recall.st_mode) != 0o700 or recall.st_dev != root.st_dev):
            raise OSError
    # 장치 번호는 다시 꽂으면 달라지므로 넣지 않는다. 같은 볼륨인지는 매번 UUID로 본다.
    return root.st_ino, info.st_ino, getattr(info, "st_birthtime", None)


def volume_guard(parent: Path, identity: str | None, mount: Path | None = None) -> Callable[[], bool]:
    """기존 경로는 장치별로 검사하고, 전용 경로는 소유권 설정까지 매번 확인한다."""
    checked = None
    lock = Lock()
    try:
        if not identity:
            return lambda: False
        expected = UUID(identity)
        if mount is not None and str(expected) != identity.lower():
            return lambda: False
    except ValueError:
        return lambda: False

    def guard():
        nonlocal checked
        try:
            if mount is not None:
                with lock:
                    folder = _private_folder(parent, mount)
                    if checked is not None and checked != folder:
                        return False
                    _verified_mount(mount, expected, True)
                    if folder != _private_folder(parent, mount):
                        return False
                    checked = folder
                    return True
            info = parent.stat()
            pinned = info.st_dev, info.st_ino, parent.resolve(strict=True)
            if checked != pinned:
                actual = _verified_mount(_mount(parent), expected, False)
                if info.st_dev != actual.stat().st_dev:
                    return False
                checked = pinned
            return True
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError,
                plistlib.InvalidFileException, ExpatError):
            return False

    return guard


def resolve_volume(parent: Path, identity: str | None, mount: str | None) -> tuple[Path, Callable[[], bool]]:
    if mount is None:
        return parent, volume_guard(parent, identity)
    path = Path(mount)
    folder = path / "hejo_app"
    if (not path.is_absolute() or not path.name or mount.startswith("//")
            or str(path) != mount or ".." in path.parts or "\0" in mount):
        return folder, lambda: False
    return folder, volume_guard(folder, identity, path)
