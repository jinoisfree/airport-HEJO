"""전용 저장소의 장치·폴더 경계를 임시 디렉터리와 diskutil 대역으로 검사한다."""

import os
import plistlib
import subprocess
from pathlib import Path
from types import SimpleNamespace
from uuid import uuid4

import pytest

from hejo_app.head.recall_volume import resolve_volume


@pytest.fixture
def volume(tmp_path, monkeypatch):
    mount = tmp_path.resolve() / "external"
    mount.mkdir()
    folder = mount / "hejo_app"
    folder.mkdir(mode=0o700)
    identity = str(uuid4())
    meta = dict(VolumeUUID=identity, Internal=False, FileVault=True, SolidState=True,
                MountPoint=str(mount), GlobalPermissionsEnabled=True)
    monkeypatch.setattr(Path, "is_mount", lambda path: path == mount)

    def diskutil(args, **kwargs):
        assert args == ["/usr/sbin/diskutil", "info", "-plist", str(mount)]
        return SimpleNamespace(stdout=plistlib.dumps(meta))

    monkeypatch.setattr(subprocess, "run", diskutil)
    return mount, folder, identity, meta


def test_only_absent_mount_uses_legacy(hermes_home, volume):
    mount, folder, identity, _ = volume
    assert resolve_volume(hermes_home, identity, None)[0] == hermes_home
    link = mount.parent / "link"
    link.symlink_to(mount)
    for path in ("", "/", "//", "external", str(link), str(mount) + "/.", str(mount) + "/",
                 str(mount / ".." / "external"), str(mount) + "\0", str(folder)):
        root, guard = resolve_volume(hermes_home, identity, path)
        assert root != hermes_home and not guard()
    for missing in (None, "", "bad", identity.replace("-", "")):
        assert not resolve_volume(hermes_home, missing, str(mount))[1]()
    assert resolve_volume(hermes_home, identity.upper(), str(mount))[1]()


@pytest.mark.parametrize("key,bad", [("Locked", True), ("Writable", False), ("Encryption", False)])
def test_incompatible_volume_state(hermes_home, volume, key, bad):
    mount, _, identity, meta = volume
    meta[key] = bad
    assert not resolve_volume(hermes_home, identity, str(mount))[1]()


@pytest.mark.parametrize("key,bad", [
    ("VolumeUUID", str(uuid4())), ("Internal", True), ("SolidState", False),
    ("FileVault", 1), ("GlobalPermissionsEnabled", False), ("MountPoint", "/"),
])
def test_rechecks_volume_after_success(hermes_home, volume, key, bad):
    mount, folder, identity, meta = volume
    root, guard = resolve_volume(hermes_home, identity, str(mount))
    assert root == folder and guard()
    meta[key] = bad
    assert not guard()
    del meta[key]
    assert not guard()


def test_private_directory_required(hermes_home, volume, monkeypatch):
    mount, folder, identity, _ = volume
    _, guard = resolve_volume(hermes_home, identity, str(mount))
    folder.rmdir()
    assert not guard() and not folder.exists()
    folder.symlink_to(hermes_home)
    assert not guard()
    folder.unlink()
    folder.mkdir(mode=0o700)
    assert guard()
    folder.chmod(0o750)
    assert not guard()
    folder.chmod(0o700)
    uid = os.getuid()
    with monkeypatch.context() as patch:
        patch.setattr(os, "getuid", lambda: uid + 1)
        assert not guard()
    assert guard()
    monkeypatch.setattr(Path, "is_mount", lambda path: False)
    assert not guard()
    assert not (hermes_home / "recall").exists()


def test_folder_replaced_during_verification(hermes_home, volume, monkeypatch):
    mount, folder, identity, meta = volume
    _, guard = resolve_volume(hermes_home, identity, str(mount))
    assert guard()

    def replace(*args, **kwargs):
        folder.rename(mount / "original")
        folder.mkdir(mode=0o700)
        return SimpleNamespace(stdout=plistlib.dumps(meta))

    with monkeypatch.context() as patch:
        patch.setattr(subprocess, "run", replace)
        assert not guard()
    assert not guard()


def test_same_volume_plugged_in_again_with_another_device_number(hermes_home, volume, monkeypatch):
    mount, _, identity, meta = volume
    _, guard = resolve_volume(hermes_home, identity, str(mount))
    assert guard()

    def renumbered(read):
        def call(path):
            info = read(path)
            return SimpleNamespace(st_dev=info.st_dev + 1, st_ino=info.st_ino, st_uid=info.st_uid, st_mode=info.st_mode,
                                   st_birthtime=info.st_birthtime)
        return call

    monkeypatch.setattr(Path, "stat", renumbered(os.stat))
    monkeypatch.setattr(Path, "lstat", renumbered(os.lstat))
    assert guard()
    meta["VolumeUUID"] = str(uuid4())
    assert not guard()


@pytest.mark.parametrize("child", [False, True])
def test_folder_on_different_device(hermes_home, volume, monkeypatch, child):
    mount, folder, identity, _ = volume
    if child:
        folder = folder / "recall"
        folder.mkdir(mode=0o700)
    _, guard = resolve_volume(hermes_home, identity, str(mount))
    lstat = Path.lstat

    def other_device(path):
        info = lstat(path)
        if path == folder:
            return SimpleNamespace(st_dev=info.st_dev + 1, st_uid=info.st_uid, st_mode=info.st_mode)
        return info

    monkeypatch.setattr(Path, "lstat", other_device)
    assert not guard()


@pytest.mark.parametrize("data", [b"invalid", b"<?xml version='1.0'?><plist>", plistlib.dumps([])])
def test_unreadable_volume_info(hermes_home, volume, monkeypatch, data):
    mount, _, identity, _ = volume
    _, guard = resolve_volume(hermes_home, identity, str(mount))
    monkeypatch.setattr(subprocess, "run", lambda *a, **kw: SimpleNamespace(stdout=data))
    assert not guard()
