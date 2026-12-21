"""이미 복사 설치한 hejo_app만 교체한다. 서비스와 설정은 변경하지 않는다.

HERMES_HOME을 명시하고 Git 전체 해시를 사용한다.
verify OLD → stage OLD NEW → install OLD NEW → verify NEW
복구는 rollback OLD NEW. 설치와 복구는 같은 두 폴더를 교환하며
비활성 사본은 $HERMES_HOME/.hejo-screen-OLD-NEW에 보존한다.
"""

import argparse
import ctypes
import fcntl
import io
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parents[2]
RECORD = Path(".installed-commit")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def snapshot(commit):
    require(re.fullmatch("[0-9a-f]{40}", commit), "Git 전체 해시가 필요합니다")

    def git(*args):
        return subprocess.run(
            ["git", "--no-replace-objects", *args], cwd=ROOT,
            capture_output=True, check=True,
        ).stdout

    require(git("cat-file", "-t", commit) == b"commit\n", "커밋이 아닙니다")
    raw = git("archive", "--format=tar", commit, "plugin")
    files = {RECORD: ((commit + "\n").encode(), False)}
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
        for item in archive:
            path = Path(item.name).relative_to("plugin")
            require(".." not in path.parts and path not in files, "잘못된 아카이브 경로")
            if item.isdir():
                continue
            require(item.isreg(), "아카이브에 일반 파일 이외의 항목이 있습니다")
            files[path] = (archive.extractfile(item).read(), bool(item.mode & 0o111))
    require(b"name: hejo_app" in files.get(Path("plugin.yaml"), (b"",))[0].splitlines()
            and Path("__init__.py") in files, "hejo_app 플러그인이 아닙니다")
    return files


def check_directory(path):
    require(stat.S_ISDIR(path.lstat().st_mode), "실제 디렉터리가 필요합니다")


def verify(root, files, *, allow_cache=True):
    check_directory(root)
    pending = set(files)
    directories = {parent for path in files for parent in path.parents}

    def walk(folder):
        for path in folder.iterdir():
            name = path.relative_to(root)
            info = path.lstat()
            if stat.S_ISDIR(info.st_mode):
                require(name in directories or (
                    allow_cache and name.name == "__pycache__" and name.parent in directories
                ), "예상하지 못한 폴더입니다")
                walk(path)
                continue
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1,
                    "링크 또는 특수 파일이 있습니다")
            if allow_cache and name.parent.name == "__pycache__" and name.suffix == ".pyc":
                continue
            require(name in pending, "예상하지 못한 파일입니다")
            data, executable = files[name]
            require(info.st_size == len(data) and bool(info.st_mode & 0o111) == executable
                    and path.read_bytes() == data, "설치 내용과 커밋이 다릅니다")
            pending.remove(name)

    walk(root)
    require(not pending, "설치 파일이 누락되었습니다")


def exchange(left, right):
    # 같은 파일시스템에서만 원자적으로 교체한다. 미지원 환경에서는 중단한다.
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin":
        result = libc.renamex_np(os.fsencode(left), os.fsencode(right), 2)  # RENAME_SWAP
    elif sys.platform == "linux" and hasattr(libc, "renameat2"):
        result = libc.renameat2(-100, os.fsencode(left), -100, os.fsencode(right), 2)
    else:
        raise ValueError("폴더 원자 교환을 지원하지 않습니다")
    if result:
        raise OSError(ctypes.get_errno(), "폴더 교환 실패")


def run(home, command, old, new):
    live = home / "plugins" / "hejo_app"
    check_directory(live.parent)
    baseline = snapshot(old)
    if command == "verify":
        verify(live, baseline)
        return
    require(old != new, "두 커밋이 같습니다")
    target = snapshot(new)
    spare = home / f".hejo-screen-{old}-{new}"
    if command == "rollback":
        baseline, target = target, baseline
    verify(live, baseline)
    if command == "stage":
        if os.path.lexists(spare):
            verify(spare, target, allow_cache=False)
            return
        with tempfile.TemporaryDirectory(dir=home, prefix=".hejo-stage-") as temp:
            staged = Path(temp) / "plugin"
            staged.mkdir(mode=0o700)
            for name, (data, executable) in target.items():
                path = staged / name
                path.parent.mkdir(parents=True, exist_ok=True)
                with path.open("xb") as stream:
                    stream.write(data)
                path.chmod(0o700 if executable else 0o600)
            verify(staged, target, allow_cache=False)
            staged.rename(spare)
        return

    verify(spare, target, allow_cache=command == "rollback")
    exchange(live, spare)
    try:
        verify(live, target)
        verify(spare, baseline)
    except BaseException:
        exchange(live, spare)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["verify", "stage", "install", "rollback"])
    parser.add_argument("old")
    parser.add_argument("new", nargs="?")
    args = parser.parse_args()
    if (args.command == "verify") != (args.new is None):
        parser.error("verify에는 커밋 하나, 나머지에는 두 개가 필요합니다")
    home = Path(os.environ.get("HERMES_HOME", ""))
    require(home.is_absolute() and home != Path("/") and home.resolve(strict=True) == home,
            "HERMES_HOME에 링크 없는 절대 경로를 지정하세요")
    fd = os.open(home, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run(home, args.command, args.old, args.new)
    finally:
        os.close(fd)
    print(args.command, "OK")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, tarfile.TarError) as error:
        sys.exit(str(error) if isinstance(error, ValueError) else type(error).__name__)
