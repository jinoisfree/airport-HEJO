"""서버의 검증·동의·실행 중계. 요청 본문에서 경로나 프로세스 권한을 받지 않는다."""
from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import socket
import stat
import uuid
from pathlib import Path
from typing import Callable

from ..errors import ApiError
from .consent import fingerprint
from .guard import require
from .identity import pinned_peer
from .ipc import LIMIT, AuditTokenPolicy, StudioListener, peer, receive, send


def _digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _canonical(value) -> bytes:
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def _artifact(directory: Path, digest: str) -> dict[str, str]:
    """서명 확인된 해시 하나만 파일명으로 사용한다. 검사한 열린 사본만 소비한다."""
    require(isinstance(digest, str) and re.fullmatch("[a-f0-9]{64}", digest), 403)
    root = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(root)
        require(info.st_uid == os.getuid() and not info.st_mode & 0o077, 403)
        fd = os.open(digest, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=root)
    finally:
        os.close(root)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_uid == os.getuid()
                and stat.S_IMODE(info.st_mode) == 0o400 and 0 < info.st_size <= LIMIT, 403)
        data = stream.read(LIMIT + 1)
    require(len(data) <= LIMIT and _digest(data) == digest, 403)
    files = json.loads(data)
    require(isinstance(files, dict) and 0 < len(files) <= 128 and _canonical(files) == data, 403)
    require(len({name.casefold() for name in files}) == len(files), 403)
    for path, payload in files.items():
        require(len(path) <= 240 and all(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", part)
                                         for part in path.split("/")), 403)
        require(isinstance(payload, str) and len(base64.b64decode(payload, validate=True)) <= 512 * 1024, 403)
    return files


class StudioBridge:
    """서버가 시작할 때 고정한 경로·신원 정책만 사용한다. 앱 변경 요청으로 교체할 수 없다."""

    def __init__(self, directory: Path, helper_peer: Callable[[int], bool] | AuditTokenPolicy,
                 gateway_peer: Callable[[int], str | None] | AuditTokenPolicy, *,
                 consent_pin: tuple[bytes, str] | None = None):
        require(directory.is_absolute() and callable(helper_peer) and callable(gateway_peer), 403)
        self.directory = directory
        self.helper_peer = helper_peer
        self.gateway_peer = gateway_peer
        self._consent_peer = None if consent_pin is None else pinned_peer(*consent_pin)

    def listen(self, studio):
        return StudioListener(self.directory / "IPC" / "gateway.sock", studio, self.gateway_peer).start()

    def _request(self, action, payload, before_send=None):
        request_id = str(uuid.uuid4())
        try:
            if before_send is not None:
                before_send()
            # Swift 확인 창 전용 소켓을 선택하면 실패해도 다른 공급자로 재시도하지 않는다.
            separate = action == "consume-consent" and self._consent_peer is not None
            endpoint = "consent.sock" if separate else "helper.sock"
            policy = self._consent_peer if separate else self.helper_peer
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
                sock.settimeout(3)
                sock.connect(os.fspath(self.directory / "IPC" / endpoint))
                require(peer(sock, policy) is True, 403)
                send(sock, dict(version=1, id=request_id, action=action, payload=payload))
                reply = receive(sock, timeout=60 if action == "invoke" else 3)
                require(reply.keys() == {"id", "status", "result"} and reply["id"] == request_id, 403)
                require(reply["status"] == 200, 403 if reply["status"] == 403 else 503)
                return reply["result"]
        except (OSError, ValueError, TypeError):
            require(False, 503)

    def verified(self, kind, name, version):
        key = dict(kind=kind, name=name, version=version)
        evidence = self._request("verification", key)
        require(isinstance(evidence, dict) and evidence.keys() == {"manifest", "approved", "repository"}, 403)
        require(evidence["approved"] is True, 403)
        require(evidence["repository"] == {"skill": "HEJO-skills-private", "tool": "HEJO-tools-private"}[kind], 403)
        manifest = evidence["manifest"]
        require(isinstance(manifest, dict) and key.items() <= manifest.items(), 403)
        _artifact(self.directory / "Artifacts", manifest["sha256"])
        return manifest

    def consent(self, profile, operation, body):
        # 승인 원문은 앱이 보유한다. 서버는 특정 변경과 리비전에 대한 일회성 승인만 소비한다.
        digest = fingerprint(profile, operation, body)
        result = self._request("consume-consent", {"sha256": digest})
        return result == {"consumed": digest}

    def execute(self, manifest, args, check_access):
        try:
            check_access()
            if args["action"] == "read_skill":
                files = _artifact(self.directory / "Artifacts", manifest["sha256"])
                require("SKILL.md" in files, 403)
                return {"version": manifest["version"], "instructions": base64.b64decode(
                    files["SKILL.md"], validate=True).decode("utf-8")}
            require(args["action"] == "invoke", 403)
            # 개인 서비스 호출에는 별도의 실시간 재인가 중계가 필요하다.
            require(not manifest["service"] and not manifest["scopes"], 503)
            result = self._request("invoke", {"sha256": manifest["sha256"], "input": args.get("input", "")},
                                   before_send=check_access)
            require(isinstance(result, dict) and result.keys() == {"sha256", "output"}
                    and result["sha256"] == manifest["sha256"] and isinstance(result["output"], str), 403)
            return {"version": manifest["version"], "output": result["output"]}
        except ApiError:
            raise
        except (OSError, ValueError, KeyError, TypeError):
            require(False, 503)
