"""관리자가 배포한 파일의 읽기와 승인 기기의 서명 확인. 표준 라이브러리와 `/usr/bin/openssl`만 쓴다."""
import base64
import hashlib
import os
import re
import stat
import subprocess
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path("/private/var/db/hejo-studio")
_FILE_LIMIT = 1024 * 1024
_MAX_DEVICES = 16
# P-256 공개키(x963) 앞에 붙는 SubjectPublicKeyInfo의 고정 머리말(RFC 5480).
_SPKI = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
_KEY_SIZE = 65
_SIGNATURE_LIMIT = 72  # P-256 DER 서명의 최대 길이
_CREDENTIAL_LIMIT = 1024
_LABEL = "[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
# 마지막 칸이 글자로 시작해야 이름이다. 브라우저는 마지막 칸이 숫자인 주소를 IP로 읽는다.
_ORIGIN = rf"https://(?:{_LABEL}\.)*(?=[a-z]){_LABEL}(?::[1-9][0-9]{{0,4}})?"


@dataclass(frozen=True)
class Passkey:
    """아이폰의 passkey. origin은 열쇠를 만든 웹앱의 주소이고 그 주소에서 한 서명만 받는다."""
    key: bytes
    credential_id: str
    origin: str


@dataclass(frozen=True)
class Registry:
    """지문별 등록 기기. 맥은 공개키 그대로다. too_many면 어느 것이 넘친 기기인지 알 수 없어 모든 서명을 거절한다."""
    devices: dict[str, bytes | Passkey]
    too_many: bool = False


def _need(condition) -> None:
    if not condition:
        raise PermissionError("관리자가 배포한 형식이 아닙니다.")


@contextmanager
def _admin_directory(directory: Path):
    """모든 상위 폴더가 루트 소유이고 그룹·기타가 쓸 수 없을 때만 연다."""
    _need(directory.is_absolute())
    with ExitStack() as stack:
        parent = None
        for part in directory.parts:
            parent = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            stack.callback(os.close, parent)
            info = os.fstat(parent)
            _need(info.st_uid == 0 and not info.st_mode & 0o022)
        yield parent


def _read(parent: int, filename: str) -> bytes:
    fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    try:
        info = os.fstat(fd)
        _need(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o440
              and info.st_uid == 0 and info.st_gid == os.getegid()
              and info.st_nlink == 1 and 0 < info.st_size <= _FILE_LIMIT)
        data = os.read(fd, info.st_size + 1)
        after = os.fstat(fd)
        _need(len(data) == info.st_size and info.st_ctime_ns == after.st_ctime_ns
              and info.st_mtime_ns == after.st_mtime_ns)
        return data
    finally:
        os.close(fd)


def admin_file(directory: Path, filename: str) -> bytes:
    """폴더와 파일이 모두 관리자 배포 형식일 때만 읽는다. 아니면 OSError다."""
    with _admin_directory(directory) as parent:
        return _read(parent, filename)


def _public_key(name: str, text: str) -> bytes:
    """파일 이름이 지문인 P-256 공개키(x963)의 base64."""
    key = base64.b64decode(text, validate=True)
    _need(base64.b64encode(key).decode() == text and len(key) == _KEY_SIZE and key[0] == 4
          and hashlib.sha256(key).hexdigest() == name)
    return key


def _passkey(name: str, key: str, credential_id: str, origin: str) -> Passkey:
    raw = base64.urlsafe_b64decode(credential_id + "=" * (-len(credential_id) % 4))
    _need(0 < len(raw) <= _CREDENTIAL_LIMIT
          and base64.urlsafe_b64encode(raw).decode().rstrip("=") == credential_id)
    # 브라우저는 기본 포트를 주소에 쓰지 않는다. 65535를 넘는 포트는 읽을 때 ValueError다.
    _need(re.fullmatch(_ORIGIN, origin) and urlsplit(origin).port != 443)
    return Passkey(_public_key(name, key), credential_id, origin)


def _device(parent: int, name: str) -> bytes | Passkey | None:
    """맥은 공개키만, 아이폰은 등록 값 한 줄이다. 하나라도 다르면 없는 기기다."""
    try:
        first, *rest = _read(parent, name).decode("ascii").split(" ")
        if not rest:
            return _public_key(name, first)
        _need(first == "HEJO-passkey-v1" and len(rest) == 3)
        return _passkey(name, *rest)
    except (OSError, ValueError):
        return None


def read_registry() -> Registry:
    """이 사용자의 기기 등록부. 폴더가 없거나 권한이 느슨하면 등록된 기기가 없는 것이다."""
    try:
        with _admin_directory(ROOT / str(os.geteuid()) / "Devices") as parent:
            names = [name for name in os.listdir(parent) if re.fullmatch("[a-f0-9]{64}", name)]
            devices = {name: _device(parent, name) for name in sorted(names)}
    except OSError:
        return Registry({})
    return Registry({name: device for name, device in devices.items() if device is not None},
                    len(names) > _MAX_DEVICES)


def _pipe(stack: ExitStack, data: bytes) -> int:
    """내용을 담고 쓰는 쪽을 닫은 파이프. 같은 계정의 다른 프로그램이 바꿔치기할 임시 파일을 만들지 않는다."""
    reader, writer = os.pipe()
    stack.callback(os.close, reader)
    with open(writer, "wb") as stream:
        stream.write(data)
    return reader


def verify(public_key: bytes, message: bytes, signature: bytes) -> bool:
    """ECDSA P-256 SHA-256(DER) 서명이 맞다고 openssl이 분명히 답할 때만 참이다."""
    if len(public_key) != _KEY_SIZE or public_key[0] != 4 or not 0 < len(signature) <= _SIGNATURE_LIMIT:
        return False
    try:
        with ExitStack() as stack:
            key, sign = _pipe(stack, _SPKI + public_key), _pipe(stack, signature)
            done = subprocess.run(
                ["/usr/bin/openssl", "dgst", "-sha256", "-keyform", "DER", "-verify", f"/dev/fd/{key}",
                 "-signature", f"/dev/fd/{sign}"],
                input=message, pass_fds=(key, sign), env={"OPENSSL_CONF": "/dev/null"},
                capture_output=True, timeout=5, check=False)
    except (OSError, subprocess.SubprocessError):
        return False
    return done.returncode == 0 and done.stdout == b"Verified OK\n"
