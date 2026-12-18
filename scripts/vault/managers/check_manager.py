"""서버 소유자가 선택한 직원의 전용 CLI 설정에서 상태만 한 번 확인한다."""
import json
import os
import re
import stat
import subprocess
import sys
from pathlib import Path


COMMANDS = {
    "onepassword": ("OP_CONFIG_DIR", ["/opt/homebrew/bin/op", "whoami", "--format=json"]),
    "bitwarden": ("BITWARDENCLI_APPDATA_DIR", ["/opt/homebrew/bin/bw", "status"]),
}


def unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError
    return fields


def classify(manager, result):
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
                isinstance(data.get(key), str) and re.fullmatch("[a-z2-7]{26}", data[key])
                for key in ("account_uuid", "user_uuid"))):
            return "cli_identity"
    else:
        status = data.get("status")
        if status == "unauthenticated":
            return status
        if status in ("locked", "unlocked") and isinstance(data.get("userId"), str) and data["userId"].strip():
            return status
    return "unknown"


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


def check(profile, manager):
    if manager not in COMMANDS or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", profile):
        return "invalid_selection"
    variable, command = COMMANDS[manager]
    try:
        selected = Path(os.environ["HERMES_HOME"])
        configured = Path(os.environ[variable])
        # 일반 홈 별칭은 허용하되 다른 직원 이름을 거쳐 같은 폴더로 연결하지 않는다.
        if (not selected.is_absolute() or ".." in selected.parts or ".." in configured.parts
                or (selected.parent.name == "profiles" and selected.name != profile)):
            return "invalid_selection"
        home = selected.resolve(strict=True)
        directory = home / manager
        if (home.name != profile or home.parent.name != "profiles"
                or configured not in (selected / manager, directory) or configured.is_symlink()
                or configured.resolve(strict=True) != directory
                or not directory.is_dir() or directory.is_symlink()
                or any(p.stat().st_uid != os.getuid() or p.stat().st_mode & 0o077
                       for p in (home, directory)) or not private_tree(directory)):
            return "invalid_selection"
    except (KeyError, OSError, ValueError, RuntimeError):
        return "invalid_selection"
    # 로그인 세션과 공용 데스크톱 통합을 상속하지 않는다.
    env = {"HOME": str(home), "HERMES_HOME": str(home), variable: str(directory),
           "PATH": "/usr/bin:/bin", "OP_BIOMETRIC_UNLOCK_ENABLED": "false"}
    try:
        result = subprocess.run(command, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=10, start_new_session=True)
        return classify(manager, result)
    except FileNotFoundError:
        return "missing"
    except (OSError, subprocess.TimeoutExpired, ValueError, RecursionError):
        return "unknown"


if __name__ == "__main__":
    status = check(*sys.argv[1:]) if len(sys.argv) == 3 else "invalid_selection"
    print(status)
    sys.exit(1 if status in ("invalid_selection", "missing", "unknown") else 0)
