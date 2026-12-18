"""Install or remove the HEJO wake-up job using the public Hermes CLI."""

import argparse
import fcntl
import os
from pathlib import Path
import re
import stat
import subprocess
import sys


NAME = "hejo-recall"
SCRIPT = NAME + ".py"
SCHEDULE = "every 10m"


def cron(*args):
    result = subprocess.run(
        ["hermes", "cron", *args], capture_output=True, text=True, check=True,
        timeout=60, stdin=subprocess.DEVNULL, env=dict(os.environ, NO_COLOR="1"),
    )
    return re.sub(r"\x1b\[[0-9;]*m", "", result.stdout)


def find_job():
    # cron list has human-readable output. Refuse changes on ambiguous formats.
    listing = cron("list", "--all")
    if re.search(r"(?m)^No scheduled jobs(?: in profile '[^'\n]+')?\.$", listing):
        return None
    blocks = re.split(r"(?m)^  ([\w-]+) \[(\w+)\]$", listing)
    if len(blocks) == 1 or listing.count("    Name:") != len(blocks) // 3:
        raise ValueError
    found = None
    for job_id, state, body in zip(blocks[1::3], blocks[2::3], blocks[3::3]):
        rows = dict(re.findall(r"(?m)^    (\w+):[ \t]*(.*)$", body))
        if rows.get("Name") != NAME and Path(rows.get("Script", "")).name != SCRIPT:
            continue
        if (found or not re.fullmatch("[a-f0-9]{12}", job_id)
                or rows.get("Name") != NAME or rows.get("Script") != SCRIPT
                or rows.get("Schedule") != SCHEDULE or rows.get("Deliver") != "local"
                or not rows.get("Mode", "").startswith("no-agent")):
            raise ValueError
        found = (job_id, state)
    return found


def manage(action, home):
    if not home.is_absolute():
        raise ValueError
    scripts = home / "scripts"
    for folder in (home, scripts):
        if folder == scripts and action == "install":
            folder.mkdir(mode=0o700, exist_ok=True)
        info = folder.lstat()
        if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o022):
            raise PermissionError
    lock = os.open(scripts, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        job = find_job()
        script = scripts / SCRIPT
        data = Path(__file__).with_name(SCRIPT).read_bytes()
        try:
            info = script.lstat()
        except FileNotFoundError:
            info = None
        if info and (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                     or info.st_nlink != 1 or info.st_mode & 0o022
                     or info.st_size != len(data) or script.read_bytes() != data):
            raise PermissionError
        if action == "uninstall":
            if job:
                cron("remove", job[0])
                if find_job():
                    raise ValueError
            if info:
                script.unlink()
            return
        if not info:
            with script.open("xb") as output:
                os.fchmod(output.fileno(), 0o600)
                output.write(data)
        if job is None:
            cron("create", SCHEDULE, "--no-agent", "--script", SCRIPT,
                 "--deliver", "local", "--name", NAME)
            job = find_job()
        if not job or job[1] != "active":
            raise ValueError
    finally:
        os.close(lock)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "uninstall"))
    try:
        manage(parser.parse_args().action, Path(os.environ.get("HERMES_HOME", "")))
    except (ValueError, OSError, subprocess.SubprocessError):
        sys.exit("예약 설정을 확인할 수 없습니다. HERMES_HOME, 파일 권한과 hermes cron list --all을 확인하세요.")
