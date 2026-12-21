"""공개 라우터: 계약 4절 경로 표을 `/api/plugins/hejo_app` 접두 아래에 노출한다(접두는 마운트하는 쪽이 붙인다).

- 요청 본문·쿼리는 서비스가 직접 검사한다(FastAPI 422가 새어 나가지 않게 핸들러는 `Request`만 받는다).
- 모든 오류는 `{"error": {code, message, details?}}` 한 모양이다(`HejoRoute`가 예외를 이 모양으로 바꾼다).
- 인증은 Hermes 본체가 앞단에서 처리한다. 플러그인은 따로 만들지 않는다.
"""

from __future__ import annotations

import asyncio
import json
import logging
import sqlite3
from typing import Any, Awaitable, Callable

from fastapi import APIRouter, Request, Response
from fastapi.responses import JSONResponse, StreamingResponse
from fastapi.routing import APIRoute
from starlette.background import BackgroundTask

from . import agent_photo, errors, ratings, runtime
from .runner import HermesError, HermesUnavailable
from .store import StoreError

log = logging.getLogger("hejo_app")


class HejoRoute(APIRoute):
    """핸들러에서 난 예외를 계약 3절의 오류 본문으로 바꾼다."""

    def get_route_handler(self) -> Callable[[Request], Awaitable[Response]]:
        original = super().get_route_handler()

        async def handler(request: Request) -> Response:
            sensitive = self.endpoint in (device_exchange, send_message, browser_preview, agent_photo_request, finance, vault, recall_action, get_claude_memory, put_claude_memory,
                                          discover_claude_memory, list_claude_items, get_claude_item, get_head_skills, get_head_usage,
                                          list_messages, put_rating, get_rating_summary, get_rating_feedback, put_rating_feedback)
            try:
                response = await original(request)
            except errors.ApiError as exc:
                response = JSONResponse(exc.body(), status_code=exc.status)
            except (StoreError, sqlite3.Error):
                log.error("플러그인 DB 오류", exc_info=not sensitive)
                err = errors.db_unavailable()
                response = JSONResponse(err.body(), status_code=err.status)
            except Exception:
                log.error("플러그인 내부 오류", exc_info=not sensitive)
                response = JSONResponse(
                    {"error": {"code": "internal_error", "message": "플러그인 내부 오류가 났습니다."}}, status_code=500
                )
            if sensitive:
                response.headers["Cache-Control"] = "no-store"
            return response

        return handler


# 경로 변수 이름에 `profile`을 쓰지 않는다: Hermes가 플러그인 라우트마다 붙이는 범위 의존성(`_plugin_route_secret_scope(profile=…)`)이
# 같은 이름의 경로 변수를 프로필 범위로 읽어, 직원 이름을 프로필 범위로 바꾸고 그 프로필에서 플러그인이 꺼져 있으면 404를 낸다(v1.0.2 실행 확인).
# URL 모양은 계약 그대로다(`/agents/<직원>/config`). 계약 표의 `{profile}`은 이 `{agent_profile}`이다.
router = APIRouter(route_class=HejoRoute)


def _svc():
    return runtime.get_runtime().service


@router.post("/head/recall", include_in_schema=False)
async def recall_action(request: Request):
    from .head.recall_api import dispatch

    return _ok(await dispatch(request, _svc().head.external))


@router.post("/vault")
async def vault(request: Request):
    from .vault_api import dispatch

    return _ok(await dispatch(request, _svc()))


@router.post("/finance")
async def finance(request: Request):
    from .finance import command
    from .finance_lead import FinanceLead

    svc = _svc()
    try:
        result = await command(svc.store, svc.runner, await _body(request), lead=FinanceLead(svc))
    except ValueError:
        raise errors.invalid_request("가계부 입력값과 거래 상태를 확인해 주세요.") from None
    return JSONResponse({"rows": result})


async def _body(request: Request) -> Any:
    raw = await request.body()
    if not raw.strip():
        raise errors.invalid_request("요청 본문이 필요합니다.")
    try:
        return json.loads(raw)
    except (ValueError, UnicodeDecodeError):
        raise errors.invalid_request("요청 본문이 올바른 JSON이 아닙니다.") from None


async def _optional_body(request: Request) -> Any:
    """본문이 비어 있어도 되는 요청(`interrupt`): 비면 `None`."""
    raw = await request.body()
    if not raw.strip():
        return None
    return await _body(request)


def _query(request: Request) -> dict[str, str]:
    return dict(request.query_params)


def _ok(data: Any, status: int = 200) -> JSONResponse:
    return JSONResponse(data, status_code=status)


def _p(request: Request, name: str) -> str:
    return request.path_params[name]


# -- health ---------------------------------------------------------------------------------------------------
@router.get("/health", include_in_schema=False)
async def health(request: Request) -> Response:
    rt = runtime.get_runtime()
    rt.store.check()
    return _ok(rt.service.health())


# -- 프로젝트 ---------------------------------------------------------------------------------------------------
@router.get("/projects", include_in_schema=False)
async def list_projects(request: Request) -> Response:
    return _ok(_svc().list_projects(_query(request)))


@router.post("/projects", include_in_schema=False)
async def create_project(request: Request) -> Response:
    return _ok(await _svc().create_project(await _body(request)), 201)


@router.get("/projects/{project_id}", include_in_schema=False)
async def get_project(request: Request) -> Response:
    return _ok(_svc().get_project(_p(request, "project_id")))


@router.patch("/projects/{project_id}", include_in_schema=False)
async def update_project(request: Request) -> Response:
    return _ok(await _svc().update_project(_p(request, "project_id"), await _body(request)))


@router.delete("/projects/{project_id}", include_in_schema=False)
async def delete_project(request: Request) -> Response:
    return _ok(_svc().delete_project(_p(request, "project_id")))


@router.post("/projects/{project_id}/members", include_in_schema=False)
async def add_members(request: Request) -> Response:
    return _ok(await _svc().add_members(_p(request, "project_id"), await _body(request)))


@router.delete("/projects/{project_id}/members/{agent_profile}", include_in_schema=False)
async def remove_member(request: Request) -> Response:
    return _ok(_svc().remove_member(_p(request, "project_id"), _p(request, "agent_profile")))


@router.put("/projects/{project_id}/lead", include_in_schema=False)
async def set_lead(request: Request) -> Response:
    return _ok(_svc().set_lead(_p(request, "project_id"), await _body(request)))


@router.delete("/projects/{project_id}/lead", include_in_schema=False)
async def clear_lead(request: Request) -> Response:
    return _ok(_svc().clear_lead(_p(request, "project_id")))


@router.put("/projects/{project_id}/customer-channel", include_in_schema=False)
async def put_customer_channel(request: Request) -> Response:
    return _ok(_svc().put_customer_channel(_p(request, "project_id"), await _body(request)))


@router.delete("/projects/{project_id}/customer-channel", include_in_schema=False)
async def clear_customer_channel(request: Request) -> Response:
    return _ok(_svc().clear_customer_channel(_p(request, "project_id")))


@router.get("/projects/{project_id}/usage", include_in_schema=False)
async def project_usage(request: Request) -> Response:
    return _ok(_svc().project_usage(_p(request, "project_id"), _query(request)))


# -- 주제 -------------------------------------------------------------------------------------------------------
@router.get("/projects/{project_id}/topics", include_in_schema=False)
async def list_topics(request: Request) -> Response:
    return _ok(_svc().list_topics(_p(request, "project_id"), _query(request)))


@router.post("/projects/{project_id}/topics", include_in_schema=False)
async def create_topic(request: Request) -> Response:
    return _ok(_svc().create_topic(_p(request, "project_id"), await _body(request)), 201)


@router.post("/projects/{project_id}/topics/start", include_in_schema=False)
async def start_topic(request: Request) -> Response:
    return _ok(_svc().start_topic(_p(request, "project_id"), await _body(request)), 201)


@router.get("/topics/{topic_id}", include_in_schema=False)
async def get_topic(request: Request) -> Response:
    return _ok(_svc().get_topic(_p(request, "topic_id")))


@router.delete("/topics/{topic_id}", include_in_schema=False)
async def delete_topic(request: Request) -> Response:
    from .topic_delete import delete_topic as remove

    if (await request.body()).strip():
        raise errors.invalid_request("주제 삭제에는 본문을 받지 않습니다.")
    return _ok(await remove(_svc(), _p(request, "topic_id"), _studio_caller))


@router.patch("/topics/{topic_id}", include_in_schema=False)
async def rename_topic(request: Request) -> Response:
    return _ok(_svc().rename_topic(_p(request, "topic_id"), await _body(request)))


@router.post("/topics/{topic_id}/archive", include_in_schema=False)
async def archive_topic(request: Request) -> Response:
    return _ok(_svc().archive_topic(_p(request, "topic_id")))


@router.post("/topics/{topic_id}/unarchive", include_in_schema=False)
async def unarchive_topic(request: Request) -> Response:
    return _ok(_svc().unarchive_topic(_p(request, "topic_id")))


# -- 메시지 -----------------------------------------------------------------------------------------------------
@router.get("/topics/{topic_id}/messages", include_in_schema=False)
async def list_messages(request: Request) -> Response:
    return _ok(_svc().list_messages(_p(request, "topic_id"), _query(request)))


@router.put("/messages/{id}/rating", include_in_schema=False)
async def put_rating(request: Request) -> Response:
    body = await _body(request)
    if not isinstance(body, dict) or body.keys() != {"rating"}:
        raise errors.invalid_request("rating 필드 하나만 보내 주세요.", "rating")
    return _ok(ratings.set_rating(_svc().store, _p(request, "id"), body["rating"]))


@router.get("/ratings/summary", include_in_schema=False)
async def get_rating_summary(request: Request) -> Response:
    svc = _svc()
    return _ok(ratings.summary(svc.store, svc.head))


@router.get("/ratings/feedback", include_in_schema=False)
async def get_rating_feedback(request: Request) -> Response:
    return _ok({"enabled": ratings.feedback(_svc().store)})


@router.put("/ratings/feedback", include_in_schema=False)
async def put_rating_feedback(request: Request) -> Response:
    svc = _svc()
    enabled = svc._parse_enabled(await _body(request))
    ratings.set_feedback(svc.store, enabled)
    return _ok({"enabled": enabled})


@router.post("/topics/{topic_id}/messages", include_in_schema=False)
async def send_message(request: Request) -> Response:
    from .device import valid_channel
    body = await _body(request)
    channel = None
    workspace = None
    if isinstance(body, dict) and ("device_version" in body or "device_workspace" in body):
        version = body.pop("device_version", None)
        workspace = body.pop("device_workspace", None)
        if (type(version) is not int or version != 2 or "device_channel" not in body
                or workspace not in ("auto", "isolated", "desktop")):
            raise errors.invalid_request("기기 요청을 확인하세요.", "device_workspace")
    if isinstance(body, dict) and "device_channel" in body:
        channel = body.pop("device_channel")
        if not valid_channel(channel):
            raise errors.invalid_request("기기 요청을 확인하세요.", "device_channel")
    return _ok(_svc().send_message(_p(request, "topic_id"), body, device_channel=channel,
                                   device_workspace=workspace), 201)


@router.post("/device", include_in_schema=False)
async def device_exchange(request: Request) -> Response:
    if request.query_params or request.headers.get("content-type", "").split(";")[0].strip() != "application/json":
        raise errors.invalid_request("기기 요청을 확인하세요.", "request")
    body = await _body(request)
    try:
        return _ok(await asyncio.to_thread(runtime.get_runtime().engine.devices.exchange, body))
    except ValueError as exc:
        raise errors.invalid_request("기기 요청을 확인하세요.", str(exc)) from None


@router.post("/deliveries/{delivery_id}/retry", include_in_schema=False)
async def retry_delivery(request: Request) -> Response:
    return _ok(_svc().retry_delivery(_p(request, "delivery_id"), await _optional_body(request)), 201)


@router.get("/topics/{topic_id}/deliveries/{delivery_id}/browser-preview", include_in_schema=False)
async def browser_preview(request: Request) -> Response:
    if request.query_params:
        raise errors.invalid_request("미리보기는 쿼리를 받지 않습니다.", "query")
    head = _svc().head
    if head is None:
        return _ok({"frame": None})
    return _ok(await head.browser_preview.read(head, _p(request, "topic_id"), _p(request, "delivery_id")))


@router.post("/topics/{topic_id}/attachments", include_in_schema=False)
async def upload_attachment(request: Request) -> Response:
    return _ok(_svc().upload_attachment(_p(request, "topic_id"), await _body(request)), 201)


@router.post("/topics/{topic_id}/interrupt", include_in_schema=False)
async def interrupt(request: Request) -> Response:
    return _ok(await _svc().interrupt(_p(request, "topic_id"), await _optional_body(request)))


# -- 대기(허락·질문) ----------------------------------------------------------------------------------------------
@router.get("/pending", include_in_schema=False)
async def list_pending(request: Request) -> Response:
    return _ok(_svc().list_pending(_query(request)))


@router.post("/pending/{pending_id}/respond", include_in_schema=False)
async def respond_pending(request: Request) -> Response:
    return _ok(await _svc().respond_pending(_p(request, "pending_id"), await _body(request)))


# -- 설정·모델·컨텍스트 ---------------------------------------------------------------------------------------------
@router.get("/topics/{topic_id}/agents/{agent_profile}/settings", include_in_schema=False)
async def get_settings(request: Request) -> Response:
    return _ok(_svc().get_settings(_p(request, "topic_id"), _p(request, "agent_profile")))


@router.put("/topics/{topic_id}/agents/{agent_profile}/settings", include_in_schema=False)
async def put_settings(request: Request) -> Response:
    return _ok(await _svc().put_settings(_p(request, "topic_id"), _p(request, "agent_profile"), await _body(request)))


@router.get("/models", include_in_schema=False)
async def models(request: Request) -> Response:
    return _ok(await _svc().models(_query(request)))


@router.post("/topics/{topic_id}/agents/{agent_profile}/compress", include_in_schema=False)
async def compress(request: Request) -> Response:
    return _ok(await _svc().compress(_p(request, "topic_id"), _p(request, "agent_profile"), await _optional_body(request)))


@router.get("/agents", include_in_schema=False)
async def agents(request: Request) -> Response:
    return _ok(await _svc().list_agents())


@router.post("/agents/{agent_profile}/photo/read", include_in_schema=False)
@router.put("/agents/{agent_profile}/photo", include_in_schema=False)
@router.delete("/agents/{agent_profile}/photo", include_in_schema=False)
async def agent_photo_request(request: Request) -> Response:
    raw = bytearray()
    async for chunk in request.stream():
        if len(raw) + len(chunk) > agent_photo.MAX_BODY_BYTES:
            raise agent_photo.invalid("body")
        raw.extend(chunk)
    return _ok(await _svc().agent_photo(_p(request, "agent_profile"), request.method, raw))


@router.get("/agents/{agent_profile}/config", include_in_schema=False)
async def agent_config(request: Request) -> Response:
    return _ok(await _svc().agent_config(_p(request, "agent_profile")))


@router.put("/agents/{agent_profile}/config", include_in_schema=False)
async def put_agent_config(request: Request) -> Response:
    return _ok(await _svc().put_agent_config(_p(request, "agent_profile"), await _optional_body(request)))


@router.put("/agents/{agent_profile}/toolsets/{name}", include_in_schema=False)
async def put_agent_toolset(request: Request) -> Response:
    return _ok(await _svc().put_agent_toolset(_p(request, "agent_profile"), _p(request, "name"), await _body(request)))


@router.put("/agents/{agent_profile}/skills/{name}", include_in_schema=False)
async def put_agent_skill(request: Request) -> Response:
    return _ok(await _svc().put_agent_skill(_p(request, "agent_profile"), _p(request, "name"), await _body(request)))


@router.get("/agents/{agent_profile}/avatar", include_in_schema=False)
async def agent_avatar(request: Request) -> Response:
    data = await _svc().agent_avatar(_p(request, "agent_profile"))
    return Response(content=data, media_type="image/png", headers={"Cache-Control": "private, no-store"})


@router.get("/agents/{agent_profile}", include_in_schema=False)
async def agent_info(request: Request) -> Response:
    return _ok(await _svc().agent_info(_p(request, "agent_profile")))


@router.get("/topics/{topic_id}/agents/{agent_profile}/context", include_in_schema=False)
async def context(request: Request) -> Response:
    return _ok(await _svc().context(_p(request, "topic_id"), _p(request, "agent_profile")))


# -- 고용·요약 --------------------------------------------------------------------------------------------------
@router.get("/hire/templates", include_in_schema=False)
async def hire_templates(request: Request) -> Response:
    return _ok(await _svc().hire_templates())


@router.post("/hire", include_in_schema=False)
async def hire(request: Request) -> Response:
    return _ok(await _svc().hire(await _body(request)), 201)


@router.get("/fs/complete", include_in_schema=False)
async def fs_complete(request: Request) -> Response:
    return _ok(_svc().fs_complete(_query(request)))


@router.get("/settings", include_in_schema=False)
async def workspace_settings(request: Request) -> Response:
    return _ok(_svc().workspace_settings())


@router.put("/settings", include_in_schema=False)
async def put_workspace_settings(request: Request) -> Response:
    return _ok(_svc().put_workspace_settings(await _body(request)))


# -- 헤드 에이전트·헤드 기억·고용 템플릿(계약 6절) ---------------------------------------------------------------------------
def _desk():
    return _svc().head_desk


@router.get("/head", include_in_schema=False)
async def get_head(request: Request) -> Response:
    return _ok(await _desk().get())


@router.put("/head", include_in_schema=False)
async def put_head(request: Request) -> Response:
    return _ok(await _desk().put(await _body(request)))


@router.get("/head/scope", include_in_schema=False)
async def get_head_scope(request: Request) -> Response:
    return _ok(await _desk().get_scope())


@router.put("/head/scope/{agent_profile}", include_in_schema=False)
async def put_head_scope(request: Request) -> Response:
    return _ok(await _desk().put_scope(_p(request, "agent_profile"), await _body(request)))


@router.get("/head/usage", include_in_schema=False)
async def get_head_usage(request: Request) -> Response:
    return _ok(_desk().head.api.usage())


@router.get("/head/skills", include_in_schema=False)
async def get_head_skills(request: Request) -> Response:
    svc = _svc()
    profile = svc.head.api.require_head()
    # 목록 오류에는 스킬 경로나 본문이 섞일 수 있어 원문을 전달하지 않는다.
    try:
        result = await asyncio.to_thread(svc.head.learning.skills, svc.admin, profile)
        if svc.head.scope.head() != profile:
            raise errors.head_not_assigned()
        return _ok(result)
    except HermesUnavailable:
        raise errors.hermes_unavailable() from None
    except HermesError:
        raise errors.hermes_error() from None


@router.get("/head/claude-memory", include_in_schema=False)
async def get_claude_memory(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_desk().head.claude_api.get))


@router.put("/head/claude-memory", include_in_schema=False)
async def put_claude_memory(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_desk().head.claude_api.put, await _body(request)))


@router.post("/head/claude-memory/discover", include_in_schema=False)
async def discover_claude_memory(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_desk().head.claude_api.discover, await _body(request)))


@router.get("/head/claude-memory/items", include_in_schema=False)
async def list_claude_items(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_desk().head.claude_api.items, _query(request)))


@router.get("/head/claude-memory/items/{id}", include_in_schema=False)
async def get_claude_item(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_desk().head.claude_api.item, _p(request, "id")))


def _proactive():
    """먼저 말 걸기 설정 창구(V7.8). 보류 까닭은 깨우기 담당(`Head.reminders.hold_reason`)이 있을 때만 읽는다."""
    from .head.proactive_api import ProactiveApi

    svc = _svc()
    head = svc.head_desk.head
    return ProactiveApi(head.mem, svc.clock, getattr(getattr(head, "reminders", None), "hold_reason", None))


@router.get("/head/proactive", include_in_schema=False)
async def get_head_proactive(request: Request) -> Response:
    return _ok(_proactive().get())


@router.put("/head/proactive", include_in_schema=False)
async def put_head_proactive(request: Request) -> Response:
    return _ok(_proactive().put(await _body(request)))


@router.get("/head/memory", include_in_schema=False)
async def list_head_memory(request: Request) -> Response:
    return _ok(_desk().head.api.list_memory(_query(request)))


@router.post("/head/memory/rebuild", include_in_schema=False)
async def rebuild_head_memory(request: Request) -> Response:
    return _ok(_desk().head.api.rebuild(await _body(request)), 202)


@router.post("/head/memory/consolidations", include_in_schema=False)
async def consolidate_head_memory(request: Request) -> Response:
    return _ok(await _desk().head.api.consolidate(await _optional_body(request)))


@router.post("/head/memory/consolidations/{run_id}/revert", include_in_schema=False)
async def revert_head_consolidation(request: Request) -> Response:
    return _ok(_desk().head.api.revert(_p(request, "run_id")))


@router.get("/head/memory/{memory_id}", include_in_schema=False)
async def get_head_memory(request: Request) -> Response:
    return _ok(_desk().head.api.get_memory(_p(request, "memory_id")))


@router.patch("/head/memory/{memory_id}", include_in_schema=False)
async def patch_head_memory(request: Request) -> Response:
    return _ok(_desk().head.api.patch_memory(_p(request, "memory_id"), await _body(request)))


@router.delete("/head/memory/{memory_id}", include_in_schema=False)
async def delete_head_memory(request: Request) -> Response:
    return _ok(_desk().head.api.delete_memory(_p(request, "memory_id")))


@router.get("/hire-template", include_in_schema=False)
async def get_hire_template(request: Request) -> Response:
    return _ok(_desk().get_hire_template())


@router.put("/hire-template", include_in_schema=False)
async def put_hire_template(request: Request) -> Response:
    return _ok(await _desk().put_hire_template(await _body(request)))


@router.get("/summary", include_in_schema=False)
async def summary(request: Request) -> Response:
    return _ok(_svc().summary(_query(request)))


# -- 앱 자체 갱신(계약 6절) ------------------------------------------------------------------------------------------
class ExactLengthResponse(StreamingResponse):
    """`Content-Length`가 정해진 조각 응답. 조각이 그보다 짧게 끝나면 마지막 본문 메시지를 보내지 않고 돌아간다. ASGI 서버는 끝맺지
    않은 응답의 연결을 끊고(uvicorn은 트레이스백 없이 한 줄만 남긴다), 클라이언트는 짧은 본문을 크기·해시로 버린다. 끝맺음 메시지를 보내면 서버가
    `Content-Length` 불일치를 예외로 만든다."""

    def __init__(self, content: Any, length: int, **kwargs: Any) -> None:
        super().__init__(content, **kwargs)
        self.length = length

    async def stream_response(self, send: Any) -> None:
        await send({"type": "http.response.start", "status": self.status_code, "headers": self.raw_headers})
        sent = 0
        async for chunk in self.body_iterator:
            sent += len(chunk)
            await send({"type": "http.response.body", "body": chunk, "more_body": True})
        if sent == self.length:
            await send({"type": "http.response.body", "body": b"", "more_body": False})


@router.get("/app/release", include_in_schema=False)
async def app_release(request: Request) -> Response:
    return _ok(await _svc().app_release())


@router.get("/app/release/archive", include_in_schema=False)
async def app_release_archive(request: Request) -> Response:
    release, chunks, close = await _svc().app_release_archive(_query(request))
    return ExactLengthResponse(
        chunks,
        release.size,
        media_type="application/zip",
        headers={"Content-Length": str(release.size), "Cache-Control": "private, no-store"},
        background=BackgroundTask(close),  # 본문을 끝까지 읽지 않고 끝난 응답에서도 핸들을 닫는다
    )


# -- 이벤트(SSE) -------------------------------------------------------------------------------------------------
@router.get("/events", include_in_schema=False)
async def events(request: Request) -> Response:
    rt = runtime.get_runtime()
    since = request.query_params.get("since")
    if since is None:
        since = request.headers.get("last-event-id")  # since가 있으면 그것이 우선
    since_seq = rt.bus.parse_since(since) if since is not None else None
    return StreamingResponse(
        rt.bus.stream(since_seq, keepalive_seconds=rt.keepalive_seconds, retry_ms=rt.retry_ms),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@router.get("/studio/packages", include_in_schema=False)
async def get_studio_packages(request: Request) -> Response:
    svc = _svc()
    return JSONResponse(svc.studio.packages(), headers={"Cache-Control": "no-store"})


@router.post("/studio/packages", include_in_schema=False)
async def post_studio_packages(request: Request) -> Response:
    svc = _svc()
    return JSONResponse(await asyncio.to_thread(svc.studio.register, await _body(request)), headers={"Cache-Control": "no-store"})


@router.get("/agents/{agent_profile}/studio/grants", include_in_schema=False)
async def get_studio_grants(request: Request) -> Response:
    svc = _svc()
    profile = _p(request, "agent_profile")
    await svc._known_profile(profile)
    return JSONResponse(svc.studio.grants(profile), headers={"Cache-Control": "no-store"})


@router.put("/agents/{agent_profile}/studio/grants", include_in_schema=False)
async def put_studio_grants(request: Request) -> Response:
    svc = _svc()
    profile = _p(request, "agent_profile")
    await svc._known_profile(profile)
    return JSONResponse(await asyncio.to_thread(svc.studio.change_grant, profile, await _body(request)), headers={"Cache-Control": "no-store"})


@router.get("/agents/{agent_profile}/studio/connections", include_in_schema=False)
async def get_studio_connections(request: Request) -> Response:
    svc = _svc()
    profile = _p(request, "agent_profile")
    await svc._known_profile(profile)
    return JSONResponse(svc.studio.connections(profile), headers={"Cache-Control": "no-store"})


@router.put("/agents/{agent_profile}/studio/connections", include_in_schema=False)
async def put_studio_connections(request: Request) -> Response:
    svc = _svc()
    profile = _p(request, "agent_profile")
    await svc._known_profile(profile)
    return JSONResponse(await asyncio.to_thread(svc.studio.change_connection, profile, await _body(request)), headers={"Cache-Control": "no-store"})


@router.delete("/agents/{agent_profile}/studio/connections", include_in_schema=False)
async def delete_studio_connections(request: Request) -> Response:
    svc = _svc()
    profile = _p(request, "agent_profile")
    await svc._known_profile(profile)
    return JSONResponse(await asyncio.to_thread(svc.studio.change_connection, profile, await _body(request), revoke=True), headers={"Cache-Control": "no-store"})


async def _studio_caller(svc):
    from .studio.development import Caller

    return Caller(server_id="local", profiles=frozenset(await svc._profiles()))


def _studio_jobs(svc):
    from .studio.guard import require

    require(getattr(svc, "studio_jobs", None) is not None, 503)
    chat = getattr(svc, "studio_chat", None)
    if chat is not None:  # 대화 모드는 일반 채팅 서비스를 이 이벤트 루프에서 부른다.
        chat.loop = asyncio.get_running_loop()
    return svc.studio_jobs


@router.post("/studio/jobs", include_in_schema=False)
async def post_studio_jobs(request: Request) -> Response:
    svc = _svc()
    jobs, caller = _studio_jobs(svc), await _studio_caller(svc)
    return JSONResponse(await asyncio.to_thread(jobs.command, caller, await _body(request)), headers={"Cache-Control": "no-store"})


@router.post("/studio/jobs/push", include_in_schema=False)
async def post_studio_jobs_push(request: Request) -> Response:
    svc = _svc()
    jobs, caller = _studio_jobs(svc), await _studio_caller(svc)
    return JSONResponse(await asyncio.to_thread(jobs.push, caller, await _body(request)), headers={"Cache-Control": "no-store"})
