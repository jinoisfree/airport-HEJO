"""전용 화면의 실행 파일과 공개 HTTPS 목적지를 검사한다."""

import ipaddress
import os
import re
import socket
from pathlib import Path


def browser_executable() -> str:
    """사용자 Playwright 캐시의 신뢰 가능한 최신 macOS headless shell만 사용한다."""
    home = Path.home()
    root = home / "Library" / "Caches" / "ms-playwright"
    candidates = []
    for binary in root.glob("chromium_headless_shell-*/chrome-headless-shell-mac-*/chrome-headless-shell"):
        revision = re.fullmatch(r"chromium_headless_shell-([0-9]+)", binary.parent.parent.name)
        if not revision or binary.parent.name not in (
            "chrome-headless-shell-mac-arm64", "chrome-headless-shell-mac-x64",
        ):
            continue
        try:
            if not binary.is_file() or not os.access(binary, os.X_OK):
                continue
            for item in (binary, *binary.parents):
                status = item.lstat()
                if item.is_symlink() or status.st_uid != os.getuid() or status.st_mode & 0o022:
                    break
                if item == home:
                    candidates.append((int(revision[1]), str(binary)))
                    break
        except OSError:
            continue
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
