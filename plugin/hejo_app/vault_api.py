"""금고 전용 HTTP 경계. 요청이나 예외의 원문을 전달하지 않는다."""
import json

from fastapi import Request

from . import errors
from .vault_service import VaultService

_vault = VaultService()
_LIMIT = 32 * 1024


def _unique(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError
        value[key] = item
    return value


async def dispatch(request: Request, svc) -> dict:
    headers = request.headers
    # Hermes가 검증한 세션에 앱이 보낸 쿠키 묶음을 결속한다. 게이트웨이별 이름과
    # HTTPS 접두사가 달라지므로 특정 쿠키 이름을 인증 근거로 삼지 않는다.
    cookies = headers.getlist("cookie")
    cookie = cookies[0] if len(cookies) == 1 else None
    loopback = (request.client is not None and request.client.host in {"127.0.0.1", "::1"}
                and request.url.hostname in {"localhost", "127.0.0.1", "::1"}
                and not any(k.startswith(("forwarded", "x-forwarded-")) for k in headers))
    if (getattr(request.state, "session", None) is None or not cookie or "authorization" in headers
            or (request.url.scheme != "https" and not loopback)
            or request.url.query or "origin" in headers or "sec-fetch-site" in headers
            or headers.getlist("x-hejo-vault") != ["1"]
            or headers.get("content-type", "").split(";")[0].strip().lower() != "application/json"):
        raise errors.invalid_request("금고 요청을 확인해 주세요.")
    buf = bytearray()
    try:
        async for chunk in request.stream():
            if len(buf) + len(chunk) > _LIMIT:
                raise errors.invalid_request("금고 요청을 확인해 주세요.")
            buf.extend(chunk)
        body = json.loads(buf.decode("utf-8"), object_pairs_hook=_unique)
    except (ValueError, RecursionError):
        raise errors.invalid_request("금고 요청을 확인해 주세요.") from None
    finally:
        buf.clear()
    if not isinstance(body, dict):
        raise errors.invalid_request("금고 요청을 확인해 주세요.")
    version = svc.runner.compat_report().get("version")
    revisions = version in ("1.0.6", "v1.0.6", "1.0.7", "v1.0.7")
    if not revisions and version not in ("1.0.2", "v1.0.2"):
        raise errors.hermes_error("이 Hermes 버전에서 금고 지원을 확인하지 못했습니다.")
    if body.get("action") in ("approval.pending", "approval.decide", "approval.pending.v2", "approval.decide.v2"):
        try:
            return await svc.vault_requests.handle(cookie, body)
        except errors.ApiError:
            raise
        except Exception:
            raise errors.hermes_error("금고 승인 상태를 확인하지 못했습니다.") from None
    return await _vault.handle(svc, cookie, body, revisions=revisions)
