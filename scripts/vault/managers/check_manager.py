"""선택한 직원의 전용 CLI 상태를 읽고 요청 시 사용자 ID를 한 번 대조한다."""
import getpass
import json
import os
import re
import stat
import subprocess
import sys
import termios
import warnings
from pathlib import Path


COMMANDS = {
    "onepassword": ("OP_CONFIG_DIR", ["/opt/homebrew/bin/op", "whoami", "--format=json"]),
    "bitwarden": ("BITWARDENCLI_APPDATA_DIR", ["/opt/homebrew/bin/bw", "status"]),
}
USER_IDS = {
    "onepassword": re.compile("[a-z2-7]{26}"),
    "bitwarden": re.compile("[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}"),
}


def unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError
    return fields


def classify(manager, result, expected=None):
    if result.returncode:
        if (manager == "onepassword" and result.returncode == 1 and not result.stdout
                and re.fullmatch(rb'(?:Using configuration at non-standard location "[^\r\n"]+"\n)?'
                                 rb'\[ERROR\] \d{4}/\d\d/\d\d \d\d:\d\d:\d\d no account found for filter',
                                 result.stderr.strip())):
            return "no_account"
        return "unknown"
    data = json.loads(result.stdout.decode("utf-8"), object_pairs_hook=unique_fields)
    if not isinstance(data, dict) or "error" in data or "errors" in data:
        return "unknown"
    if manager == "onepassword":
        if (data.get("type") == "USER" and all(
                isinstance(data.get(key), str) and USER_IDS[manager].fullmatch(data[key])
                for key in ("account_uuid", "user_uuid"))):
            status, identity = "cli_identity", data["user_uuid"]
        else:
            return "unknown"
    else:
        status = data.get("status")
        if status == "unauthenticated":
            return status
        identity = data.get("userId")
        if status not in ("locked", "unlocked") or not isinstance(identity, str) or not identity.strip():
            return "unknown"
    if expected is None:
        return status
    if not USER_IDS[manager].fullmatch(identity):
        return "unknown"
    return "owner_match" if identity == expected else "owner_mismatch"


def private_tree(directory):
    # 설정 안에 다른 직원의 파일을 연결해 둔 경우에도 실행하지 않는다.
    pending = [directory]
    while pending:
        with os.scandir(pending.pop()) as entries:
            for entry in entries:
                info = entry.stat(follow_symlinks=False)
                if info.st_uid != os.getuid() or info.st_mode & 0o022:
                    return False
                if stat.S_ISDIR(info.st_mode):
                    pending.append(entry.path)
                elif not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    return False
    return True


def local_terminal():
    if any(key in os.environ for key in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY")):
        return False
    try:
        terminal = os.fstat(0)
        return (terminal.st_uid == os.getuid() and os.tcgetpgrp(0) == os.getpgrp()
                and all(os.isatty(fd) and os.path.samestat(terminal, os.fstat(fd)) for fd in (0, 1, 2)))
    except OSError:
        return False


def validated_selection(profile, manager):
    try:
        selected = Path(os.environ["HERMES_HOME"])
        configured = Path(os.environ[COMMANDS[manager][0]])
        # 일반 홈 별칭은 허용하되 다른 직원 이름을 거쳐 같은 폴더로 연결하지 않는다.
        if (not selected.is_absolute() or ".." in selected.parts or ".." in configured.parts
                or (selected.parent.name == "profiles" and selected.name != profile)):
            return None
        home = selected.resolve(strict=True)
        directory = home / manager
        if (home.name != profile or home.parent.name != "profiles"
                or configured not in (selected / manager, directory) or configured.is_symlink()
                or configured.resolve(strict=True) != directory):
            return None
        entries = (home.lstat(), directory.lstat())
        if (any(not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077
                for info in entries) or not private_tree(directory)):
            return None
        return home, directory, tuple((info.st_dev, info.st_ino) for info in entries)
    except (KeyError, OSError, ValueError, RuntimeError):
        return None


def check(profile, manager, *, verify_owner=False):
    if manager not in COMMANDS or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", profile):
        return "invalid_selection"
    variable, command = COMMANDS[manager]
    selection = validated_selection(profile, manager)
    if selection is None:
        return "invalid_selection"
    home, directory, _ = selection
    expected = None
    if verify_owner:
        if not local_terminal():
            return "tty_required"
        try:
            with warnings.catch_warnings():
                # 에코 제어가 실패하면 getpass의 일반 입력 대체 경로도 차단한다.
                warnings.simplefilter("error", getpass.GetPassWarning)
                expected = getpass.getpass(f"{profile} · {manager} 사용자 ID (숨김): ")
        except (getpass.GetPassWarning, EOFError, KeyboardInterrupt, OSError, termios.error, ValueError):
            return "input_failed"
        if not USER_IDS[manager].fullmatch(expected):
            return "input_failed"
        if validated_selection(profile, manager) != selection:
            return "invalid_selection"
    # 로그인 세션과 공용 데스크톱 통합을 상속하지 않는다.
    env = {"HOME": str(home), "HERMES_HOME": str(home), variable: str(directory),
           "PATH": "/usr/bin:/bin", "OP_BIOMETRIC_UNLOCK_ENABLED": "false"}
    try:
        result = subprocess.run(command, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=10, start_new_session=True)
        return classify(manager, result, expected)
    except FileNotFoundError:
        return "missing"
    except (OSError, subprocess.TimeoutExpired, ValueError, RecursionError):
        return "unknown"


def main(args):
    verify = args[2:] == ["--verify-owner"]
    status = check(*args[:2], verify_owner=verify) if len(args) == 2 or verify else "invalid_selection"
    print(status)
    if verify:
        return int(status != "owner_match")
    return int(status in ("invalid_selection", "missing", "unknown"))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
