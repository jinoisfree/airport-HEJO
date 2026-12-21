"""전용 화면의 실행 파일과 공개 HTTPS 목적지를 검사한다."""

import ipaddress
import os
import re
import socket
import stat
import subprocess
from pathlib import Path

_APPLICATIONS = Path("/Applications")
_CHROME = Path("Google Chrome.app/Contents/MacOS/Google Chrome")
_GOOGLE_REQUIREMENT = (
    '=anchor apple generic and identifier "com.google.Chrome" '
    'and certificate leaf[subject.OU] = "EQHXZ8M8AV"'
)


def _trusted_path(binary: Path, root: Path, *, system=False) -> bool:
    owners = {os.getuid(), 0} if system else {os.getuid()}
    try:
        if not binary.is_file() or not os.access(binary, os.X_OK):
            return False
        for item in (binary, *binary.parents):
            status = item.lstat()
            if stat.S_ISLNK(status.st_mode) or status.st_uid not in owners:
                return False
            # macOS의 시스템 Applications는 root:admin 그룹 쓰기를 허용한다.
            if system and item == root:
                return (status.st_uid == 0 and not status.st_mode & 0o002
                        and (not status.st_mode & 0o020 or status.st_gid == 80))  # admin
            if status.st_mode & 0o022:
                return False
            if item == root:
                return True
    except OSError:
        return False
    return False


def _trusted_chrome(binary: Path) -> bool:
    home = Path.home()
    if binary == _APPLICATIONS / _CHROME:
        if not _trusted_path(binary, _APPLICATIONS, system=True):
            return False
    elif binary != home / "Applications" / _CHROME or not _trusted_path(binary, home):
        return False
    try:
        check = subprocess.run(
            ["/usr/bin/codesign", "--verify", "--strict", "-R", _GOOGLE_REQUIREMENT,
             str(binary.parents[2])],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            timeout=5,
        )
        return check.returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def validate_executable(executable: str) -> Path:
    """실행 직전에 설치본을 다시 확인한다. 시험용 번들은 자동 탐색하지 않는다."""
    binary = Path(executable)
    if binary.is_absolute():
        if binary.name == "Google Chrome" and _trusted_chrome(binary):
            return binary
        if binary.name == "chrome-headless-shell" and _trusted_path(binary, binary.parent):
            return binary
        if (binary.name in {"Chromium", "Google Chrome for Testing", "Chrome for Testing"}
                and binary.parts[-4:] == (binary.name + ".app", "Contents", "MacOS", binary.name)
                and _trusted_path(binary, binary.parents[2])):
            return binary
    raise ValueError("격리 브라우저 실행 파일을 확인할 수 없습니다")


def browser_executable() -> str:
    """정식 Chrome을 먼저 찾고 기존 Playwright 설치에서는 최신 shell을 쓴다."""
    home = Path.home()
    for directory in (_APPLICATIONS, home / "Applications"):
        binary = directory / _CHROME
        if _trusted_chrome(binary):
            return str(binary)
    root = home / "Library" / "Caches" / "ms-playwright"
    candidates = []
    for binary in root.glob("chromium_headless_shell-*/chrome-headless-shell-mac-*/chrome-headless-shell"):
        revision = re.fullmatch(r"chromium_headless_shell-([0-9]+)", binary.parent.parent.name)
        if not revision or binary.parent.name not in (
            "chrome-headless-shell-mac-arm64", "chrome-headless-shell-mac-x64",
        ):
            continue
        if _trusted_path(binary, home):
            candidates.append((int(revision[1]), str(binary)))
    if not candidates:
        raise RuntimeError("격리 브라우저를 사용할 수 없습니다")
    return max(candidates)[1]


def public_addresses(host: str) -> list[str]:
    """DNS 응답 전체를 검사한다. 호출자는 다시 이름을 조회하지 않고 숫자 주소에 연결한다."""
    labels = host.split(".")
    if (len(host) > 253 or len(labels) < 2
            or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                       for label in labels)
            or labels[-1] in {"local", "localhost", "internal", "lan", "home", "arpa", "onion"}
            or re.fullmatch(r"[0-9]+|0x[0-9a-f]*", labels[-1])):
        raise ValueError
    try:
        records = socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
    except OSError:
        raise ValueError from None
    addresses = []
    for *_, address in records:
        ip = ipaddress.ip_address(address[0])
        if (not ip.is_global or ip.is_multicast or ip.is_reserved
                or (ip.version == 6 and (ip.ipv4_mapped or ip.sixtofour or ip.teredo
                                         or ip.is_site_local or ip.scope_id))):
            raise ValueError
        addresses.append(str(ip))
    if not addresses:
        raise ValueError
    return addresses


def validate_public_origin(origin: str) -> str:
    if type(origin) is not str or not re.fullmatch(r"https://[a-zA-Z0-9.-]{1,253}", origin):
        raise ValueError
    host = origin[8:].lower()
    public_addresses(host)
    return "https://" + host


def validate_public_url(url: str) -> str:
    """사이트 경로와 질의는 유지한다. 주소를 해석하기 전에 모호한 구분자를 거절한다."""
    if type(url) is not str or re.search(r"[\\\x00-\x20\x7f\ud800-\udfff]", url):
        raise ValueError
    match = re.fullmatch(r"(https://[a-zA-Z0-9.-]{1,253})(?::443)?([/?#].*)?", url)
    if not match:
        raise ValueError
    return validate_public_origin(match[1]) + (match[2] or "")
