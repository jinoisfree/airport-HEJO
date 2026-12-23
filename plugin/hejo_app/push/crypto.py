"""알림의 암호화(RFC 8291 `aes128gcm`)와 서명(RFC 8292 VAPID, ES256), 서명 열쇠 파일. 계산은 모두 `cryptography`의 것을 쓴다."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import stat
from datetime import datetime, timedelta
from pathlib import Path
from urllib.parse import urlsplit

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

RECORD_SIZE = 4096
KEY_FILE_MAX_BYTES = 4096
TOKEN_LIFE = timedelta(hours=12)
TOKEN_REUSE = timedelta(hours=11)  # Apple은 서명을 한 시간에 한 번보다 자주 새로 만들지 말라고 한다
SUBJECT = "mailto:hejo@example.com"


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def _point(key: ec.EllipticCurvePublicKey) -> bytes:
    return key.public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)


def device_key(point: bytes) -> ec.EllipticCurvePublicKey:
    """아이폰의 공개 열쇠. P-256 위의 점이 아니면 `ValueError`."""
    return ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), point)


def _derive(secret: bytes, salt: bytes, info: bytes, length: int) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=info).derive(secret)


def encrypt(plain: bytes, point: bytes, auth: bytes, *, private: ec.EllipticCurvePrivateKey | None = None,
            salt: bytes | None = None) -> bytes:
    """그 아이폰만 풀 수 있는 본문. `private`와 `salt`는 RFC 예제 값과 대조할 때만 준다."""
    private = private or ec.generate_private_key(ec.SECP256R1())
    salt = salt or os.urandom(16)
    sender = _point(private.public_key())
    shared = private.exchange(ec.ECDH(), device_key(point))
    secret = _derive(shared, auth, b"WebPush: info\0" + point + sender, 32)
    key = _derive(secret, salt, b"Content-Encoding: aes128gcm\0", 16)
    nonce = _derive(secret, salt, b"Content-Encoding: nonce\0", 12)
    header = salt + RECORD_SIZE.to_bytes(4, "big") + bytes([len(sender)]) + sender
    return header + AESGCM(key).encrypt(nonce, plain + b"\x02", None)


class SigningKey:
    """이 서버가 보낸 알림임을 증명하는 P-256 열쇠 하나."""

    def __init__(self, private: ec.EllipticCurvePrivateKey):
        self._private = private
        self._tokens: dict[str, tuple[datetime, str]] = {}
        point = _point(private.public_key())
        self.public = b64(point)
        self.id = hashlib.sha256(point).hexdigest()[:16]

    def authorization(self, endpoint: str, now: datetime) -> str:
        audience = f"https://{urlsplit(endpoint).hostname}"
        made, token = self._tokens.get(audience, (None, ""))
        if made is None or not made <= now < made + TOKEN_REUSE:
            token = self._sign({"aud": audience, "exp": int((now + TOKEN_LIFE).timestamp()), "sub": SUBJECT})
            self._tokens[audience] = (now, token)
        return f"vapid t={token}, k={self.public}"

    def _sign(self, claims: dict) -> str:
        head, body = (b64(json.dumps(part, separators=(",", ":")).encode()) for part in ({"typ": "JWT", "alg": "ES256"}, claims))
        r, s = decode_dss_signature(self._private.sign(f"{head}.{body}".encode(), ec.ECDSA(hashes.SHA256())))
        return f"{head}.{body}.{b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


def open_key(path: Path) -> SigningKey:
    """서명 열쇠를 읽는다. 파일이 없을 때만 만든다. 권한이나 모양이 틀리면 파일을 건드리지 않고 예외를 낸다."""
    try:
        return _read(path)
    except FileNotFoundError:
        pass
    private = ec.generate_private_key(ec.SECP256R1())
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except FileExistsError:  # 그 사이 다른 프로세스가 만들었다
        return _read(path)
    try:
        with os.fdopen(fd, "wb") as file:
            os.fchmod(fd, 0o600)
            file.write(private.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                             serialization.NoEncryption()))
            file.flush()
            os.fsync(fd)
    except OSError:
        os.unlink(path)  # 쓰다 만 파일이 남으면 다음부터 틀린 열쇠로 보인다
        raise
    return SigningKey(private)


def _read(path: Path) -> SigningKey:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o600
                or info.st_nlink != 1):
            raise PermissionError("알림 서명 열쇠 파일의 권한이 올바르지 않습니다.")
        pem = os.read(fd, KEY_FILE_MAX_BYTES)
    finally:
        os.close(fd)
    private = serialization.load_pem_private_key(pem, password=None)
    if not isinstance(private, ec.EllipticCurvePrivateKey) or not isinstance(private.curve, ec.SECP256R1):
        raise ValueError("알림 서명 열쇠의 종류가 올바르지 않습니다.")
    return SigningKey(private)
