"""프로필의 Hermes 브라우저 설정(`browser.cdp_url`)이 가리키는 CDP 주소에서 현재 페이지 화면만 메모리로 읽는다.

특정 브라우저 제품에 묶이지 않는다(CDP를 여는 브라우저면 된다). 루프백 주소만 쓰고, 화면은 DB·디스크·로그에 남기지 않는다.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import json
import logging
import os
import ssl
from pathlib import Path
from urllib.parse import urlsplit

log = logging.getLogger(__name__)

MAX_FRAME_BYTES = 512 * 1024
LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})
_QUALITY = 60
_RETRY_QUALITY = 30
_MAX_LIST_BYTES = 1024 * 1024        # `/json/list` 응답 한도
_MAX_MESSAGE_BYTES = 16 * 1024 * 1024  # 한 번 넘쳐도 같은 연결에서 낮은 품질로 다시 찍을 수 있게 넉넉히 받는다
_HTTP_SCHEMES = {"http": False, "https": True, "ws": False, "wss": True}


class _Refused(Exception):
    """조건이 맞지 않아 화면을 읽지 않는다(원인 문구는 로그에 쓰지 않는다)."""


def _endpoint(cdp_url: str) -> tuple[str, int, bool] | None:
    """CDP 주소 → (호스트, 포트, TLS). 루프백 http(s)/ws(s)가 아니면 None."""
    if not isinstance(cdp_url, str) or not cdp_url.strip():
        return None
    try:
        parts = urlsplit(cdp_url.strip())
        port = parts.port
    except ValueError:
        return None
    scheme = parts.scheme.lower()
    host = (parts.hostname or "").lower()
    if scheme not in _HTTP_SCHEMES or host not in LOOPBACK_HOSTS or parts.username or parts.password:
        return None
    secure = _HTTP_SCHEMES[scheme]
    return host, port or (443 if secure else 80), secure


def _host_header(host: str, port: int) -> str:
    return f"[{host}]:{port}" if ":" in host else f"{host}:{port}"


def _complete(raw: bytes) -> bool:
    """머리와 Content-Length만큼의 본문을 모두 받았는가. 길이가 없으면 연결이 닫힐 때까지 읽는다."""
    head, sep, body = raw.partition(b"\r\n\r\n")
    if not sep:
        return False
    for line in head.split(b"\r\n")[1:]:
        name, _, value = line.partition(b":")
        if name.strip().lower() == b"content-length":
            try:
                return len(body) >= int(value.strip())
            except ValueError:
                return False
    return False


async def _get_json(host: str, port: int, secure: bool, path: str) -> object:
    """루프백 CDP의 HTTP 목록 하나를 읽는다(프록시 환경 변수를 따르지 않는다)."""
    context = ssl.create_default_context() if secure else None
    reader, writer = await asyncio.open_connection(host, port, ssl=context, server_hostname=host if secure else None)
    try:
        writer.write((f"GET {path} HTTP/1.1\r\nHost: {_host_header(host, port)}\r\nAccept: application/json\r\n"
                      "Connection: close\r\n\r\n").encode("ascii"))
        await writer.drain()
        raw = await reader.read(_MAX_LIST_BYTES + 1)
        # Chrome 계열은 `Connection: close`를 받아도 연결을 열어 둔다. Content-Length만큼 받으면 멈춘다.
        while raw and len(raw) <= _MAX_LIST_BYTES and not _complete(raw):
            more = await reader.read(_MAX_LIST_BYTES + 1 - len(raw))
            if not more:
                break
            raw += more
    finally:
        writer.close()
        try:
            await writer.wait_closed()
        except (OSError, ssl.SSLError):
            pass
    if len(raw) > _MAX_LIST_BYTES:
        raise _Refused("list too large")
    head, sep, body = raw.partition(b"\r\n\r\n")
    status = head.split(b"\r\n", 1)[0].split()
    if not sep or len(status) < 2 or status[1] != b"200":
        raise _Refused("list status")
    if b"transfer-encoding: chunked" in head.lower():
        raise _Refused("chunked list")
    return json.loads(body.decode("utf-8"))


def _pick(targets: object, host: str, port: int, secure: bool) -> str | None:
    """`type == "page"`이고 http(s) 페이지인 첫 대상(Chrome은 최근 활성 순)의 디버거 주소. 다른 호스트·포트면 None."""
    if not isinstance(targets, list):
        return None
    for target in targets:
        if not isinstance(target, dict) or target.get("type") != "page":
            continue
        url = target.get("url")
        if not isinstance(url, str) or urlsplit(url).scheme.lower() not in ("http", "https"):
            continue
        ws_url = target.get("webSocketDebuggerUrl")
        if not isinstance(ws_url, str):
            return None
        try:
            parts = urlsplit(ws_url)
            ws_port = parts.port
        except ValueError:
            return None
        if (parts.scheme.lower() != ("wss" if secure else "ws") or (parts.hostname or "").lower() != host
                or (ws_port or (443 if secure else 80)) != port or parts.username or parts.password):
            return None
        return ws_url
    return None


def _jpeg(data: object) -> bytes | None:
    if not isinstance(data, str):
        return None
    try:
        frame = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        return None
    if not frame.startswith(b"\xff\xd8\xff") or not frame.endswith(b"\xff\xd9"):
        return None
    return frame


async def _shoot(ws, call_id: int, quality: int) -> object:
    await ws.send(json.dumps({"id": call_id, "method": "Page.captureScreenshot",
                              "params": {"format": "jpeg", "quality": quality, "captureBeyondViewport": False}}))
    while True:
        message = json.loads(await ws.recv())
        if isinstance(message, dict) and message.get("id") == call_id:
            result = message.get("result")
            return result.get("data") if isinstance(result, dict) else None


async def _capture(cdp_url: str) -> bytes | None:
    endpoint = _endpoint(cdp_url)
    if endpoint is None:
        return None
    host, port, secure = endpoint
    ws_url = _pick(await _get_json(host, port, secure, "/json/list"), host, port, secure)
    if ws_url is None:
        return None
    from websockets.asyncio.client import connect  # 플러그인 의존성(plugin/pyproject.toml)

    # Origin을 보내지 않고 프록시 환경 변수를 따르지 않는다(루프백 직접 연결).
    async with connect(ws_url, proxy=None, compression=None, max_size=_MAX_MESSAGE_BYTES, open_timeout=None,
                       ping_interval=None, close_timeout=1, logger=log) as ws:
        for call_id, quality in ((1, _QUALITY), (2, _RETRY_QUALITY)):
            frame = _jpeg(await _shoot(ws, call_id, quality))
            if frame is None:
                return None
            if len(frame) <= MAX_FRAME_BYTES:
                return frame
    return None


async def capture(cdp_url: str, *, timeout: float = 4.0) -> bytes | None:
    """루프백 CDP 주소의 현재 페이지 JPEG(최대 `MAX_FRAME_BYTES`). 거절·실패·시간 초과·크기 초과는 None."""
    try:
        async with asyncio.timeout(timeout):
            return await _capture(cdp_url)
    except asyncio.CancelledError:
        raise
    except Exception as exc:  # noqa: BLE001 - 원인 문구(주소·페이지 값이 섞일 수 있음)는 남기지 않는다
        log.debug("브라우저 화면을 읽지 못했습니다: %s", type(exc).__name__)
        return None


def cdp_url_for(profile: str) -> str | None:
    """그 프로필의 Hermes 설정 `browser.cdp_url`. 없으면 헤드 프로세스 공통 `BROWSER_CDP_URL`, 그것도 없으면 None."""
    value = None
    try:
        from ..hermes_admin import _in_profile_home

        def work(_home: Path) -> object:
            from hermes_cli.config import load_config  # type: ignore[import-not-found]

            section = load_config().get("browser")
            return section.get("cdp_url") if isinstance(section, dict) else None

        value = _in_profile_home(profile, work)
    except Exception as exc:  # noqa: BLE001 - 설정을 읽지 못하면 화면이 없을 뿐이다
        log.debug("프로필 브라우저 설정을 읽지 못했습니다: %s", type(exc).__name__)
    url = value.strip() if isinstance(value, str) else ""
    if not url:
        url = os.environ.get("BROWSER_CDP_URL", "").strip()
    return url or None


async def capture_profile(profile: str) -> bytes | None:
    """그 프로필의 CDP 주소에서 화면 한 장(`cdp_url_for` + `capture`). 주소가 없으면 None."""
    url = await asyncio.to_thread(cdp_url_for, profile)
    return await capture(url) if url else None
