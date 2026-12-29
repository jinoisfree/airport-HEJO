"""인증된 소유자 앱 전용. 본문은 검증 전 로깅하거나 디스크에 풀지 않는다."""
import asyncio
import json

from .. import errors


def invalid():
    return errors.invalid_request("기억 요청을 확인해 주세요.")


def _unique(pairs):
    result = dict(pairs)
    if len(pairs) != len(result):
        raise ValueError
    return result


async def owner_body(request, limit):
    """헤드 개인 자료를 읽는 앱 요청. 인증과 전송 조건을 먼저 확인한다."""
    h = request.headers
    local = (request.client and request.client.host in ("127.0.0.1", "::1")
             and request.url.hostname in ("localhost", "127.0.0.1", "::1")
             and not any(k.startswith(("forwarded", "x-forwarded-")) for k in h))
    if (getattr(request.state, "session", None) is None or len(h.getlist("cookie")) != 1
            or not h.get("cookie", "").strip() or request.url.query
            or request.url.scheme != "https" and not local
            or any(k in h for k in ("origin", "authorization", "referer", "content-encoding"))
            or any(k.startswith("sec-fetch-") for k in h)
            or len(h.getlist("content-type")) != 1
            or h["content-type"].split(";")[0].strip().lower() != "application/json"):
        raise invalid()
    buf = bytearray()
    try:
        async for chunk in request.stream():
            if len(buf) + len(chunk) > limit:
                raise invalid()
            buf.extend(chunk)
        return json.loads(buf.decode(), object_pairs_hook=_unique)
    except (TypeError, ValueError, RecursionError, OverflowError):
        raise invalid() from None
    except OSError:
        raise errors.db_unavailable() from None
    finally:
        buf.clear()


async def dispatch(request, service):
    body = await owner_body(request, 48 * 1024 * 1024)
    try:
        return await asyncio.to_thread(service.handle, body)
    except (TypeError, ValueError, RecursionError, OverflowError):
        raise invalid() from None
    except OSError:
        raise errors.db_unavailable() from None
