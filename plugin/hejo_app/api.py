"""공개 라우터: 계약 4절 경로 표을 `/api/plugins/hejo_app` 접두 아래에 노출한다(접두는 마운트하는 쪽이 붙인다).

- 요청 본문·쿼리는 서비스가 직접 검사한다(FastAPI 422가 새어 나가지 않게 핸들러는 `Request`만 받는다).
- 모든 오류는 `{"error": {code, message, details?}}` 한 모양이다(`HejoRoute`가 예외를 이 모양으로 바꾼다).
- 인증은 Hermes 본체가 앞단에서 처리한다. 플러그인은 따로 만들지 않는다.
"""

from __future__ import annotations

import asyncio
import json
import logging
import math
import os
import re
import sqlite3
import threading
from contextlib import asynccontextmanager
from typing import Any, AsyncIterator, Awaitable, Callable

from fastapi import APIRouter, Request, Response
from fastapi.responses import JSONResponse, StreamingResponse
from fastapi.routing import APIRoute
from starlette.background import BackgroundTask

from . import agent_photo, errors, ratings, runtime
from . import machines
from .artifacts import api as artifacts_api
from .request_body import optional_body as _optional_body, required_body as _body
from .schedules import api as schedules_api
from .runner import HermesError, HermesUnavailable
from .store import StoreError

log = logging.getLogger("hejo_app")


class HejoRoute(APIRoute):
    """핸들러에서 난 예외를 계약 3절의 오류 본문으로 바꾼다."""

    def get_route_handler(self) -> Callable[[Request], Awaitable[Response]]:
        original = super().get_route_handler()

        async def handler(request: Request) -> Response:
            sensitive = self.endpoint in (device_exchange, send_message, respond_choice, mac_preview, browser_preview, browser_preview_click,
                                          browser_preview_keypad, browser_preview_input, browser_preview_control, list_secure_inputs, submit_secure_input,
                                          secure_input_picture, secure_input_screen, cancel_secure_input,
                                          agent_photo_request, finance, vault, recall_action, get_claude_memory, put_claude_memory,
                                          discover_claude_memory, list_claude_items, get_claude_item, read_attachment_image,
                                          get_machines,
                                          get_head_skills, get_head_usage, memo_world, list_messages, put_rating, get_rating_summary,
                                          get_rating_feedback, put_rating_feedback, skill_requirements, skill_explain,
                                          skill_catalog, skill_terms,
                                          get_head_voice, put_head_voice, delete_head_voice,
                                          list_artifacts, batch_artifacts, create_artifact_collection, rename_artifact_collection,
                                          delete_artifact_collection, get_artifact, patch_artifact,
                                          add_artifact_version, get_artifact_version, get_artifact_file,
                                          get_push, put_push_subscription, delete_push_subscription, push_presence, push_test,
                                          get_schedules, put_schedule, get_schedule_notepad, put_schedule_notepad,
                                          cancel_schedule_run, rearm_schedule, resume_schedule, get_schedule_incidents, ack_schedule_incident)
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
            if sensitive or getattr(request.state, "no_store", False):  # no_store: 오류 추적은 남기고 저장만 막는 명령
                response.headers["Cache-Control"] = "no-store"
            return response

        return handler


@asynccontextmanager
async def _start_with_web_service(_app: Any) -> AsyncIterator[None]:
    """HEJO 웹 서비스(launchd)가 켜질 때 본체를 켠다. 게이트웨이 같은 다른 프로세스에서는 첫 플러그인 요청이 켠다.
    웹 서비스가 띄운 명령도 같은 이름을 물려받을 수 있어, 파일을 읽을 때가 아니라 서버가 켜지는 여기서만 본다."""
    if os.environ.get("XPC_SERVICE_NAME") == "app.hejo.hermes-web":  # `scripts/hermes/lib.sh`의 HEJO_SERVICE_LABEL
        try:
            runtime.get_runtime()
        except Exception as exc:  # noqa: BLE001 - 예외가 새면 웹 서비스 전체가 뜨지 못한다. 첫 요청이 다시 켠다
            log.warning("웹 서비스와 함께 켜지 못했습니다: %s", type(exc).__name__)
    yield


# 경로 변수 이름에 `profile`을 쓰지 않는다: Hermes가 플러그인 라우트마다 붙이는 범위 의존성(`_plugin_route_secret_scope(profile=…)`)이
# 같은 이름의 경로 변수를 프로필 범위로 읽어, 직원 이름을 프로필 범위로 바꾸고 그 프로필에서 플러그인이 꺼져 있으면 404를 낸다(v1.0.2 실행 확인).
# URL 모양은 계약 그대로다(`/agents/<직원>/config`). 계약 표의 `{profile}`은 이 `{agent_profile}`이다.
router = APIRouter(route_class=HejoRoute, lifespan=_start_with_web_service)


def _svc():
    return runtime.get_runtime().service


@router.post("/head/mac-preview", include_in_schema=False)
async def mac_preview(request: Request):
    from .head.mac_preview import dispatch

    return _ok(await dispatch(request, _svc().mac_preview))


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
def _topic_response(request, data):
    from .subtask_watch import for_request

    render = for_request(runtime.get_runtime(), request)
    if render:
        data = dict(data, items=[render(row) for row in data["items"]]) if "items" in data else render(data)
    return _ok(data)


@router.get("/projects/{project_id}/topics", include_in_schema=False)
async def list_topics(request: Request) -> Response:
    return _topic_response(request, _svc().list_topics(_p(request, "project_id"), _query(request)))


@router.get("/projects/{project_id}/topic-groups", include_in_schema=False)
async def get_topic_groups(request: Request) -> Response:
    return _ok(_svc().groups.overview(_p(request, "project_id")))


@router.post("/projects/{project_id}/topic-groups", include_in_schema=False)
async def change_topic_groups(request: Request) -> Response:
    return _ok(_svc().groups.change(_p(request, "project_id"), await _body(request)))


@router.post("/projects/{project_id}/topic-groups/classify", include_in_schema=False)
async def classify_topics(request: Request) -> Response:
    return _ok(_svc().groups.classify(_p(request, "project_id"), await _body(request)), 202)


@router.get("/recent-topics", include_in_schema=False)
async def recent_topics(request: Request) -> Response:
    return _topic_response(request, _svc().recent_topics(_query(request)))


@router.get("/unread-topics", include_in_schema=False)
async def unread_topics(request: Request) -> Response:
    return _ok(_svc().unread_topics())


@router.post("/topics/{topic_id}/read", include_in_schema=False)
async def mark_topic_read(request: Request) -> Response:
    return _ok(_svc().mark_topic_read(_p(request, "topic_id"), await _body(request)))


@router.post("/projects/{project_id}/topics", include_in_schema=False)
async def create_topic(request: Request) -> Response:
    return _ok(_svc().create_topic(_p(request, "project_id"), await _body(request)), 201)


@router.post("/projects/{project_id}/topics/start", include_in_schema=False)
async def start_topic(request: Request) -> Response:
    return _ok(await _svc().start_topic(_p(request, "project_id"), await _body(request), written_by="user"), 201)


@router.get("/topics/{topic_id}", include_in_schema=False)
async def get_topic(request: Request) -> Response:
    return _topic_response(request, _svc().get_topic(_p(request, "topic_id")))


@router.delete("/topics/{topic_id}", include_in_schema=False)
async def delete_topic(request: Request) -> Response:
    from .topic_delete import delete_topic as remove

    if (await request.body()).strip():
        raise errors.invalid_request("주제 삭제에는 본문을 받지 않습니다.")
    return _ok(await remove(_svc(), _p(request, "topic_id"), _studio_caller))


@router.patch("/topics/{topic_id}", include_in_schema=False)
async def rename_topic(request: Request) -> Response:
    return _topic_response(request, _svc().rename_topic(_p(request, "topic_id"), await _body(request)))


@router.put("/topics/{topic_id}/pin", include_in_schema=False)
async def pin_topic(request: Request) -> Response:
    return _topic_response(request, _svc().pin_topic(_p(request, "topic_id"), await _body(request)))


@router.post("/topics/{topic_id}/archive", include_in_schema=False)
async def archive_topic(request: Request) -> Response:
    return _ok(_svc().archive_topic(_p(request, "topic_id")))


@router.post("/topics/{topic_id}/unarchive", include_in_schema=False)
async def unarchive_topic(request: Request) -> Response:
    return _topic_response(request, _svc().unarchive_topic(_p(request, "topic_id")))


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
    # 별도 소유자를 지정한 서버에서는 로그인 신원까지 일치해야 이동 명령으로 인정한다.
    from .studio.development.policy import is_hub_owner
    pinned = os.environ.get("HEJO_DEV_HUB_PROVIDER") or os.environ.get("HEJO_DEV_HUB_USER_ID")
    return _ok(_svc().send_message(_p(request, "topic_id"), body, device_channel=channel,
                                   device_workspace=workspace, written_by="user",
                                   direct_input=not pinned or is_hub_owner(request)), 201)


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


def _wants_frames(request: Request) -> bool:
    """`Accept`에 화면 연속 전송 형식이 있는가. 그 밖(옛 `application/x-ndjson` 포함)은 JSON 단건이다."""
    from .head.browser_stream import MEDIA_TYPE

    return any(part.split(";", 1)[0].strip().lower() == MEDIA_TYPE
               for header in request.headers.getlist("accept") for part in header.split(","))


def _small_screen(request: Request) -> bool:
    """연속 전송의 선택 헤더 `X-Hejo-Screen-Size`. 없거나 `small` 하나만 받는다."""
    values = request.headers.getlist("x-hejo-screen-size")
    if not values:
        return False
    if values == ["small"]:
        return True
    raise errors.invalid_request("화면 크기 헤더를 확인하세요.", "x-hejo-screen-size")


@router.get("/topics/{topic_id}/deliveries/{delivery_id}/browser-preview", include_in_schema=False)
async def browser_preview(request: Request) -> Response:
    if request.query_params:
        raise errors.invalid_request("미리보기는 쿼리를 받지 않습니다.", "query")
    frames = _wants_frames(request)
    small = _small_screen(request) if frames else False
    head = _svc().head
    if head is None:
        return _ok({"frame": None})
    from .head.browser_preview import PreviewStale
    from .head.browser_stream import StreamBusy, stream_response

    topic, delivery = _p(request, "topic_id"), _p(request, "delivery_id")
    try:
        proof = _preview_control_header(request)
        if frames:
            from .head.browser_cdp import PreviewStream

            stream = PreviewStream(small=small)
            records = head.browser_preview.records(head, topic, delivery, control=proof, stream=stream)

            async def close():
                head.browser_preview.close_stream(stream)
                await stream.close()

            return await stream_response(request, ("preview", topic, delivery), records, close)
        return _ok(await head.browser_preview.read(head, topic, delivery, control=proof))
    except (PreviewStale, StreamBusy):
        raise _preview_stale() from None


def _preview_control_header(request: Request) -> str | None:
    control = _screen_control(request)
    if "x-hejo-control" in request.headers and not re.fullmatch("[0-9a-f]{64}", control or ""):
        raise _preview_stale()
    return control


@router.post("/topics/{topic_id}/deliveries/{delivery_id}/browser-preview/control", include_in_schema=False)
async def browser_preview_control(request: Request) -> Response:
    from .head.browser_preview import PreviewStale

    try:
        pairs = json.loads(await request.body(), object_pairs_hook=tuple)
        if request.query_params or not isinstance(pairs, tuple) or len(body := dict(pairs)) != len(pairs):
            raise ValueError
        if body != {"action": "release"}:
            if body.keys() != {"action", "frame_id"} or body["action"] != "take":
                raise ValueError
            frame = body["frame_id"]
            if not isinstance(frame, str) or not 0 < len(frame) <= _FRAME_ID_MAX or not frame.isprintable():
                raise ValueError
    except (TypeError, ValueError, RecursionError):
        raise errors.invalid_request("화면 권한 요청을 확인하세요.", "body") from None
    head = _svc().head
    control = _preview_control_header(request)
    if not head or not control:
        raise _preview_stale()
    try:
        result = await head.browser_preview.control_async(head, _p(request, "topic_id"), _p(request, "delivery_id"),
                                              body, control=control)
    except PreviewStale:
        raise _preview_stale() from None
    return _ok(result)


_FRAME_ID_MAX = 128
_DIGITS_RE = re.compile(r"[0-9]{1,12}")


def _preview_stale() -> errors.ApiError:
    return errors.ApiError(409, "preview_stale", "화면이 바뀌었습니다. 미리보기를 새로 읽은 뒤 다시 누르세요.", {})


async def _preview_input(request: Request, keys: set[str]) -> dict:
    """미리보기 누르기 본문: 정확히 그 키만, `frame_id`는 비지 않은 문자열. 값은 오류 문구에 싣지 않는다."""
    if request.query_params:
        raise errors.invalid_request("미리보기 누르기는 쿼리를 받지 않습니다.", "query")
    body = await _body(request)
    if not isinstance(body, dict) or set(body) != keys:
        raise errors.invalid_request("요청 본문의 항목을 확인하세요.", "body")
    frame_id = body["frame_id"]
    if not isinstance(frame_id, str) or not 0 < len(frame_id) <= _FRAME_ID_MAX:
        raise errors.invalid_request("화면 식별자를 확인하세요.", "frame_id")
    return body


def _ratio(value: Any) -> bool:
    return (not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)
            and 0 <= value <= 1)


@router.post("/topics/{topic_id}/deliveries/{delivery_id}/browser-preview/click", include_in_schema=False)
async def browser_preview_click(request: Request) -> Response:
    from .head.browser_preview import PreviewStale

    body = await _preview_input(request, {"frame_id", "x", "y"})
    for field in ("x", "y"):
        if not _ratio(body[field]):
            raise errors.invalid_request("누른 위치는 0 이상 1 이하의 비율이어야 합니다.", field)
    head = _svc().head
    if head is None:
        raise _preview_stale()
    try:
        result = await head.browser_preview.click(head, _p(request, "topic_id"), _p(request, "delivery_id"),
                                                  body["frame_id"], float(body["x"]), float(body["y"]),
                                                  control=_preview_control_header(request))
    except PreviewStale:
        raise _preview_stale() from None
    return _ok(result)


@router.post("/topics/{topic_id}/deliveries/{delivery_id}/browser-preview/input", include_in_schema=False)
async def browser_preview_input(request: Request) -> Response:
    from .head.browser_preview import PreviewStale

    if request.query_params:
        raise errors.invalid_request("화면 입력은 쿼리를 받지 않습니다.", "query")
    body = await _screen_body(request)
    if "scroll_id" not in body and (
            body.keys() not in ({"frame_id", "text"}, {"frame_id", "key"}, {"frame_id", "scroll", "x", "y"})
            or len(body["frame_id"]) > _FRAME_ID_MAX):
        raise errors.invalid_request("화면 입력 형식을 확인하세요.", "body")
    head = _svc().head
    if head is None:
        raise _preview_stale()
    try:
        result = await head.browser_preview.input(head, _p(request, "topic_id"), _p(request, "delivery_id"),
                                                  body, control=_preview_control_header(request))
    except PreviewStale:
        raise _preview_stale() from None
    return _ok(result)


@router.post("/topics/{topic_id}/deliveries/{delivery_id}/browser-preview/keypad", include_in_schema=False)
async def browser_preview_keypad(request: Request) -> Response:
    from .head.browser_preview import KeypadNotFound, PreviewStale

    body = await _preview_input(request, {"frame_id", "digits"})
    digits = body.pop("digits")
    if not isinstance(digits, str) or _DIGITS_RE.fullmatch(digits) is None:
        raise errors.invalid_request("숫자는 0~9로 1자리 이상 12자리 이하여야 합니다.", "digits")
    head = _svc().head
    if head is None:
        raise _preview_stale()
    try:
        result = await head.browser_preview.keypad(head, _p(request, "topic_id"), _p(request, "delivery_id"),
                                                   body["frame_id"], digits, control=_preview_control_header(request))
    except PreviewStale:
        raise _preview_stale() from None
    except KeypadNotFound:
        raise errors.ApiError(409, "keypad_not_found", "숫자 버튼을 찾지 못했습니다. 화면을 직접 눌러 입력하세요.", {}) from None
    return _ok(result)


# -- 보안 입력 카드(75차, 계약 6절) ----------------------------------------------------------------------------------
_SECURE_TEXT_MAX = 64
_SCREEN_TEXT_MAX = 2000
_SECURE_IMAGE_MAX = 512 * 1024  # 대기 카드 표시 그림(PNG) 상한(계약 6절 **대기 카드**)


def _secure_not_found() -> errors.ApiError:
    return errors.ApiError(404, "secure_input_not_found", "보안 입력 요청이 없거나 이미 끝났습니다.", {})


def _screen_control(request: Request) -> str | None:
    values = request.headers.getlist("x-hejo-control")
    return values[0] if len(values) == 1 else None


def _screen_stale() -> errors.ApiError:
    return errors.ApiError(409, "secure_input_stale", "입력 대상이 바뀌어 보내지 않았습니다.", {})


def _secure_store():
    svc = _svc()
    return getattr(svc, "secure_inputs", None), svc.head


def _plain_text(value: str) -> bool:
    """제어 문자·대리 코드·U+2028·U+2029가 없는 글."""
    import unicodedata

    return not any(unicodedata.category(c) in ("Cc", "Cs", "Zl", "Zp") for c in value)


def _secure_text(value: str) -> bool:
    """제어 문자(줄바꿈·탭 포함) 없는 1~64자."""
    return 0 < len(value) <= _SECURE_TEXT_MAX and _plain_text(value)


def _screen_text(value: str) -> bool:
    """화면의 현재 초점에 보낼 1~2000자. 제어 문자는 줄바꿈과 탭만 받는다."""
    return 0 < len(value) <= _SCREEN_TEXT_MAX and _plain_text(value.replace("\n", "").replace("\t", ""))


@router.get("/topics/{topic_id}/secure-inputs", include_in_schema=False)
async def list_secure_inputs(request: Request) -> Response:
    if request.query_params:
        raise errors.invalid_request("보안 입력 목록은 쿼리를 받지 않습니다.", "query")
    store, head = _secure_store()
    profile = head.scope.head() if head is not None else None
    if store is None or not profile:
        return _ok({"items": []})
    return _ok({"items": await asyncio.to_thread(store.list, _p(request, "topic_id"), profile)})


def _secure_pending(store, head, request_id: str):
    """제출·그림 조회가 같은 근거로 쓰는 대기 요청: 대기 중이고(권한 `live()` 포함) 그 요청의 프로필이 지금의 헤드다."""
    pending = store.get(request_id) if store is not None else None
    if pending is None or head is None or pending.profile != head.scope.head():
        return None
    return pending


_SECURE_BODY_FIELDS = ({"value"}, {"keys"}, {"action"})
_SECURE_BODY_MODE = {"value": ("text", "keypad"), "keys": ("picture",), "action": ("wait", "screen")}


def _secure_body(pending, body: dict) -> Any:
    """카드 모드에 맞는 본문 하나만 받는다. 맞지 않으면 선점 전 400이다(값·키를 오류에 싣지 않는다)."""
    from .head.secure_input import PICTURE_KEYS

    field = next(iter(body))
    if pending.mode not in _SECURE_BODY_MODE[field]:
        if pending.mode == "screen":
            raise errors.invalid_request("이 요청은 카드 입력을 받지 않습니다. 도움 화면(screen)에서 직접 입력하세요.", "body")
        raise errors.invalid_request("이 보안 입력 요청에 맞지 않는 본문입니다.", "body")
    data = body[field]
    if field == "action":
        if data != "done":
            raise errors.invalid_request("완료 동작은 done만 받습니다.", "action")
        return data
    if field == "keys":
        ids = pending.key_ids()
        # 대기 요청 조회 뒤 다른 제출이 끝나면 종료 처리에서 그림 키를 폐기한다.
        if not ids and pending.keys is None:
            raise _secure_not_found()
        if (not isinstance(data, list) or len(data) != PICTURE_KEYS
                or not all(isinstance(key, str) and key in ids for key in data)):
            raise errors.invalid_request("이 카드의 그림 키 여섯 개를 순서대로 보내야 합니다.", "keys")
        return list(data)
    if pending.mode == "keypad":
        if not isinstance(data, str) or _DIGITS_RE.fullmatch(data) is None:
            raise errors.invalid_request("숫자는 0~9로 1자리 이상 12자리 이하여야 합니다.", "value")
    elif not isinstance(data, str) or not _secure_text(data):
        raise errors.invalid_request("값은 줄바꿈 없이 1자 이상 64자 이하여야 합니다.", "value")
    return data


@router.post("/secure-inputs/{secure_input_id}", include_in_schema=False)
async def submit_secure_input(request: Request) -> Response:
    from .head import browser_cdp
    from .head.secure_input import DONE, ENTERED, FAILED, UNCONFIRMED
    from .head.secure_screen_protocol import ScreenStale

    if request.query_params:
        raise errors.invalid_request("보안 입력은 쿼리를 받지 않습니다.", "query")
    body = await _body(request)
    if not isinstance(body, dict) or set(body) not in _SECURE_BODY_FIELDS:
        raise errors.invalid_request("요청 본문의 항목을 확인하세요.", "body")
    store, head = _secure_store()
    request_id = _p(request, "secure_input_id")
    pending = await asyncio.to_thread(_secure_pending, store, head, request_id)
    if pending is None:
        raise _secure_not_found()
    value = _secure_body(pending, body)
    body = None
    try:
        if pending.mode == "screen":
            if pending.stream_lock.locked() and not pending.stream_reading:
                raise _secure_not_found()
            async with pending.stream_lock:
                claimed = store.claim(request_id, control=_screen_control(request))
        else:
            claimed = store.claim(request_id)
    except ScreenStale:
        raise _screen_stale() from None
    if claimed is None or claimed is not pending:
        if claimed is not None:  # 확인한 요청과 다른 요청을 선점했으면(있을 수 없는 경우) 아무것도 하지 않고 닫는다
            store.finish(claimed, FAILED)
        raise _secure_not_found()
    if claimed.mode in ("wait", "screen"):
        # 대기 카드의 완료는 브라우저에 아무것도 넣지 않는다.
        if await asyncio.to_thread(store.finish, claimed, DONE) == DONE:
            return _ok({"state": DONE})
        raise _secure_not_found()
    # 선점 이후에는 전송 전 거절을 확인한 경우에만 미입력이라고 알린다.
    # 태스크가 취소돼 HTTP 응답을 보낼 수 없어도 도구 대기는 반드시 닫는다.
    state, length = UNCONFIRMED, None
    refusal = None
    try:
        if claimed.mode == "picture":
            send = browser_cdp.press_picture
        else:
            send = browser_cdp.press_keypad if claimed.mode == "keypad" else browser_cdp.insert_text
        try:
            outcome = await send(claimed.focus, value, live=lambda: store.can_send(claimed))
        except Exception:  # 브라우저 예외에는 입력값이 들어 있을 수 있어 원문을 밖으로 내보내지 않는다.
            outcome = UNCONFIRMED
        if outcome == ENTERED:
            state, length = ENTERED, len(value)
        elif outcome == browser_cdp.STALE:
            refusal = ("secure_input_stale", "입력 대상이 바뀌어 보내지 않았습니다.")
        elif outcome == browser_cdp.REJECTED:  # 그림 숫자판도 아무것도 누르지 않은 거절이다
            refusal = ("secure_input_rejected", "입력칸의 제한 때문에 보내지 않았습니다.")
        elif outcome == browser_cdp.SECURE_KEYPAD_NOT_FOUND and claimed.mode == "keypad":
            refusal = ("keypad_not_found", "숫자 버튼을 확인할 수 없어 누르지 않았습니다.")
        if refusal:
            state = FAILED
    finally:
        value = None  # 값·키는 이 요청 안에서 한 번만 쓰고 버린다
        result = store.finish(claimed, state, length)
    if result == ENTERED:
        return _ok({"state": ENTERED})
    if result == FAILED and refusal:
        raise errors.ApiError(409, *refusal, {})
    raise errors.ApiError(409, "secure_input_unconfirmed", "입력됐는지 확인할 수 없습니다. 다시 보내지 마세요.", {})


async def _screen_body(request: Request) -> dict:
    """값·좌표를 오류에 싣지 않고 중복 키도 거부한다."""
    try:
        pairs = json.loads(await request.body(), object_pairs_hook=tuple)
        if isinstance(pairs, tuple) and len(body := dict(pairs)) == len(pairs):
            fields = body.keys()
            if fields == {"scroll_id", "scroll_seq", "scroll", "x", "y"}:
                if (isinstance(body["scroll_id"], str) and re.fullmatch("[0-9a-f]{32}", body["scroll_id"])
                        and type(body["scroll_seq"]) is int and 1 <= body["scroll_seq"] <= 2147483647
                        and type(body["scroll"]) is int and 0 < abs(body["scroll"]) <= 800
                        and all(type(body[k]) in (int, float) and 0 <= body[k] < 1 for k in ("x", "y"))):
                    return body
            identifier = body.get("confirmation_id") if fields == {"confirmation_id"} else body.get("frame_id")
            if isinstance(identifier, str) and identifier and identifier.isprintable():
                if fields == {"confirmation_id"}:
                    return body
                if (fields == {"frame_id", "key"} and isinstance(body["key"], str)
                        and body["key"] in ("Enter", "Backspace", "Delete", "Tab", "Escape",
                                            "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown")):
                    return body
                if (fields in ({"frame_id", "scroll"}, {"frame_id", "scroll", "x", "y"})
                        and all(type(body[k]) in (int, float) and 0 <= body[k] < 1 for k in ("x", "y") if k in body)
                        and type(body["scroll"]) is int
                        and 0 < abs(body["scroll"]) <= 800):
                    return body
                if fields == {"frame_id", "text"} and isinstance(body["text"], str) and _screen_text(body["text"]):
                    return body
                if fields == {"frame_id", "x", "y"} and all(
                        type(v) in (int, float) and 0 <= v < 1 for v in (body["x"], body["y"])):
                    return body
    except (ValueError, RecursionError):
        pass
    raise errors.invalid_request("화면 입력 형식을 확인하세요.", "body")


@router.get("/secure-inputs/{secure_input_id}/screen", include_in_schema=False)
@router.post("/secure-inputs/{secure_input_id}/screen", include_in_schema=False)
async def secure_input_screen(request: Request) -> Response:
    from .head.secure_screen_protocol import ScreenStale, ScreenUnconfirmed

    if request.scope.get("query_string"):
        raise errors.invalid_request("화면 입력은 쿼리를 받지 않습니다.", "query")
    body = await _screen_body(request) if request.method == "POST" else None
    store, head = _secure_store()
    request_id = _p(request, "secure_input_id")
    pending = await asyncio.to_thread(_secure_pending, store, head, request_id)
    if pending is None or pending.mode != "screen":
        raise _secure_not_found()
    if body is None and _wants_frames(request):
        from .head.browser_stream import StreamBusy, stream_response

        proof = _screen_control(request)
        connection = threading.Event()
        records = _screen_records(store, head, request_id, pending, proof, connection)
        stop = getattr(pending.focus, "stop_stream", None)

        async def close():
            async with pending.stream_lock:
                if store.close_stream(pending, connection) and stop:
                    await asyncio.to_thread(stop)

        try:
            return await stream_response(request, ("screen", request_id), records, close)
        except (StreamBusy, ScreenStale):
            raise _screen_stale() from None
    if pending.stream_lock.locked() and not pending.stream_reading:
        raise _secure_not_found()
    try:
        async with pending.stream_lock:
            result = await asyncio.to_thread(store.screen_action, pending, body, control=_screen_control(request))
    except ScreenStale:
        raise _screen_stale() from None
    except ScreenUnconfirmed:
        raise errors.ApiError(409, "secure_input_unconfirmed", "입력됐는지 확인할 수 없습니다. 다시 보내지 마세요.", {}) from None
    if result is None:
        raise _secure_not_found()
    if body is None:
        if await asyncio.to_thread(_secure_pending, store, head, request_id) is not pending:
            raise _secure_not_found()
        return _ok(_screen_payload(result))
    return _ok(result)


def _screen_payload(result: dict, *, streaming=False) -> dict:
    fields = {
        "waiting": ("state",),
        "preview": ("state", "png", "width", "height", "origin"),
        "confirm": ("state", "origin", "confirmation_id"),
    }.get(result.get("state"), ("frame_id", "png", "width", "height", "origin"))
    if streaming and "frame_id" in fields and "scroll_id" in result:
        fields += ("scroll_id", "scroll_seq")
    return {key: result[key] for key in fields}


_SCREEN_STILL = 0.15      # 새 그림·휠이 이 시간 동안 없으면 입력 가능 화면을 다시 찍는다
_SCREEN_CHECK = 1.0       # 연속 전송 중 권한·연결 확인 간격
_SCREEN_REFRESH = 10.0    # 멈춘 화면의 입력 가능 화면도 입력 시한(15초) 전에 새로 확인한다
_SCREEN_POLL = 0.25       # 연결 대기·주소 확인 중 다시 조회하는 간격


def _screen_record(result: dict):
    """기존 GET 성공 객체 → 연속 전송 레코드. 그림 필드(`png`)는 본문 원본 바이트로 옮긴다."""
    import base64

    from .head.browser_stream import Record

    payload = _screen_payload(result, streaming=True)
    if payload.get("state") in ("waiting", "confirm"):
        return Record("state", payload)
    png = base64.b64decode(payload.pop("png"), validate=True)
    return Record("display" if payload.get("state") == "preview" else "verified", payload, png, "png")


async def _screen_records(store, head, request_id: str, pending, proof: str | None, connection: threading.Event):
    """도움 화면 연속 전송 공급자. 첫 레코드는 기존 GET과 같은 조회이고, 연속 전송 중인 탭이면 움직이는 동안 표시 전용 JPEG를
    보내고 멈추면 기존 PNG 단건 캡처로 입력 가능 화면을 발급한다. 포인터는 싣지 않는다."""
    import time

    from .head.browser_cdp import _STILL
    from .head.browser_stream import Record
    from .head.secure_screen_protocol import ScreenStale

    async def full() -> dict:
        async with pending.stream_lock:
            pending.stream_reading = True
            try:
                if await asyncio.to_thread(_secure_pending, store, head, request_id) is not pending:
                    raise _secure_not_found()
                result = await asyncio.to_thread(store.screen_action, pending, None, control=proof,
                                                 stream=True, connection=connection)
                if not result or await asyncio.to_thread(_secure_pending, store, head, request_id) is not pending:
                    raise _secure_not_found()
                return result
            finally:
                pending.stream_reading = False

    result = await full()
    yield _screen_record(result)
    now = time.monotonic()
    checked = verified_at = now
    moved, dirty, after, shown, wheels = 0.0, False, 0, None, 0
    size = (result.get("width", 0), result.get("height", 0))
    while True:
        screen = pending.focus
        tab = getattr(screen, "live", None) if screen is not None else None
        if tab is None or result.get("state") in ("waiting", "confirm"):
            # 연결 대기·주소 확인 중이거나 연속 전송을 지원하지 않는 화면은 기존처럼 다시 조회한다.
            await asyncio.sleep(_SCREEN_POLL)
            result = await full()
            yield _screen_record(result)
            checked = verified_at = time.monotonic()
            dirty, size = False, (result.get("width", size[0]), result.get("height", size[1]))
            continue
        if tab.on_wheel_break is None:
            tab.on_wheel_break = lambda: store.drop_scroll(pending, connection)
        now = time.monotonic()
        if now - checked >= _SCREEN_CHECK:
            if (not await asyncio.to_thread(store.stream_check, pending, connection, control=proof)
                    or await asyncio.to_thread(_secure_pending, store, head, request_id) is not pending):
                raise _secure_not_found()
            checked = now
        if tab.wheel_count != wheels:
            wheels, dirty = tab.wheel_count, True
        quiet = now - max(moved, tab.wheel_last)
        alerted = tab.alerted
        if alerted or (tab.wheel_pending == 0 and quiet >= _STILL and (dirty or now - verified_at >= _SCREEN_REFRESH)):
            if alerted:
                # 탭·문서 변경 알림: 순번 증명을 폐기하고 기존 전체 확인을 다시 통과해야 표시를 재개한다.
                store.drop_scroll(pending, connection)
            refreshed = await asyncio.to_thread(store.stream_refresh, pending, connection, control=proof)
            if refreshed is None:
                moved = time.monotonic()
                if alerted:
                    await asyncio.sleep(0.05)
                continue
            result = refreshed
            yield _screen_record(result)
            checked = verified_at = time.monotonic()
            dirty, size = False, (result.get("width", size[0]), result.get("height", size[1]))
            continue
        if tab.wheel_pending:
            wait = 0.02
        elif dirty:
            wait = _STILL - quiet
        else:
            wait = _SCREEN_REFRESH - (now - verified_at)
        try:
            got = await tab.next_display(after, max(0.005, min(_SCREEN_CHECK - (now - checked), wait)))
        except ScreenStale:
            # 연속 전송 연결이 끝났다. 기존 조회로 다시 확인한다(그 결과를 보낸다).
            result = {"state": "waiting"}
            continue
        if got is None:
            continue
        frame, composed = got
        after = frame.seq
        if frame.image == shown:
            continue  # 같은 그림은 움직임이 아니다
        shown, moved, dirty = frame.image, time.monotonic(), True
        if pending.state != "waiting" or pending.focus is not screen:
            raise _secure_not_found()
        header = {"origin": tab.origin, "width": frame.width or size[0], "height": frame.height or size[1]}
        if (ident := store.stream_scroll(pending, connection)) is not None:
            header.update(scroll_id=ident, scroll_seq=composed)
        yield Record("display", header, frame.image, "jpeg")


@router.get("/secure-inputs/{secure_input_id}/picture", include_in_schema=False)
async def secure_input_picture(request: Request) -> Response:
    """그림 숫자판의 키 그림 `{keys}`(발급 때 고정, 재조회로 갱신하지 않음) 또는 `image: true` 대기 카드의 표시 그림 `{image}`
    (조회 때마다 고정한 요소를 다시 잡음). 제출과 같은 근거(대기 중·현재 헤드·발급 때의 권한)를 모두 통과할 때만 준다."""
    import base64

    if request.query_params:
        raise errors.invalid_request("그림 조회는 쿼리를 받지 않습니다.", "query")
    store, head = _secure_store()
    request_id = _p(request, "secure_input_id")
    pending = await asyncio.to_thread(_secure_pending, store, head, request_id)
    if pending is None:
        raise _secure_not_found()
    if pending.mode == "picture":
        keys = store.picture_keys(pending)
        if not keys:
            raise _secure_not_found()
        return _ok({"keys": keys})
    watch = pending.watch
    if pending.mode != "wait" or not pending.image or watch is None:
        raise _secure_not_found()
    from .head import auth_watch

    try:
        image = await auth_watch.capture(watch)
    except Exception:  # 캡처 오류는 그림 없음과 같다. 원문은 남기지 않는다.
        image = None
    # 캡처하는 동안 카드가 닫혔거나 헤드·권한이 바뀌었으면 그림을 주지 않는다.
    if (not isinstance(image, (bytes, bytearray)) or not image or len(image) > _SECURE_IMAGE_MAX
            or _secure_pending(store, head, request_id) is not pending or pending.watch is not watch):
        raise _secure_not_found()
    return _ok({"image": base64.b64encode(bytes(image)).decode("ascii")})


@router.post("/secure-inputs/{secure_input_id}/cancel", include_in_schema=False)
async def cancel_secure_input(request: Request) -> Response:
    if request.query_params:
        raise errors.invalid_request("보안 입력 취소는 쿼리를 받지 않습니다.", "query")
    if await _optional_body(request) not in (None, {}):
        raise errors.invalid_request("보안 입력 취소는 본문 항목을 받지 않습니다.", "body")
    store, _head = _secure_store()
    if store is None or not await asyncio.to_thread(store.cancel, _p(request, "secure_input_id")):
        raise _secure_not_found()
    return _ok({"state": "cancelled"})


@router.post("/topics/{topic_id}/attachments", include_in_schema=False)
async def upload_attachment(request: Request) -> Response:
    return _ok(_svc().upload_attachment(_p(request, "topic_id"), await _body(request)), 201)


@router.get("/topics/{topic_id}/attachments/{attachment_id}", include_in_schema=False)
async def read_attachment_image(request: Request) -> Response:
    if request.query_params:
        raise errors.invalid_request("보낸 사진 읽기는 쿼리를 받지 않습니다.", "query")
    return _ok(await _svc().read_attachment_image(_p(request, "topic_id"), _p(request, "attachment_id")))


@router.post("/topics/{topic_id}/interrupt", include_in_schema=False)
async def interrupt(request: Request) -> Response:
    return _ok(await _svc().interrupt(_p(request, "topic_id"), await _optional_body(request)))


# -- 대기(허락·질문) ----------------------------------------------------------------------------------------------
@router.get("/pending", include_in_schema=False)
async def list_pending(request: Request) -> Response:
    return _ok(_svc().list_pending(_query(request)))


@router.post("/topics/{topic_id}/choice-cards/{card_id}/respond", include_in_schema=False)
async def respond_choice(request: Request) -> Response:
    return _ok(_svc().respond_choice(_p(request, "topic_id"), _p(request, "card_id"), await _body(request)))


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


@router.get("/agents/{agent_profile}/grants", include_in_schema=False)
async def agent_grants(request: Request) -> Response:
    return _ok(await _svc().agent_grants(_p(request, "agent_profile")))


@router.delete("/agents/{agent_profile}/grants/{grant_id}", include_in_schema=False)
async def delete_agent_grant(request: Request) -> Response:
    return _ok(await _svc().delete_agent_grant(_p(request, "agent_profile"), _p(request, "grant_id")))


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


# -- 작업을 맡길 컴퓨터(계약 6절) -------------------------------------------------------------------------------------
@router.get("/machines", include_in_schema=False)
async def get_machines() -> Response:
    home = _svc().store.path.parent.parent  # DB는 <홈>/hejo_app/hejo.db
    return _ok(await asyncio.to_thread(machines.read, home))


# -- 헤드 에이전트·헤드 기억·고용 템플릿(계약 6절) ---------------------------------------------------------------------------
def _desk():
    return _svc().head_desk


@router.get("/head", include_in_schema=False)
async def get_head(request: Request) -> Response:
    return _ok(await _desk().read())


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


@router.post("/head/memo-world", include_in_schema=False)
async def memo_world(request: Request) -> Response:
    from .head.memo_world import dispatch

    return _ok(await dispatch(request, _svc()))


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


# -- 스킬 장터 보조(계약 6절 **스킬 준비물과 쉬운 설명**) ------------------------------------------------------------------
# 둘 다 민감 경로다: 요청에 개인 스킬의 본문이 올 수 있고, 예외 원문에 공개 원문이나 모델의 답이 섞일 수 있다.
@router.post("/skills/requirements", include_in_schema=False)
async def skill_requirements(request: Request) -> Response:
    return _ok(await _svc().skill_notes.requirements(await _body(request)))


@router.post("/skills/explain", include_in_schema=False)
async def skill_explain(request: Request) -> Response:
    return _ok(await _svc().skill_notes.explain(await _body(request)))


# 검색어는 개인 자료라 이 둘도 민감 경로다(계약 6절 **스킬 전체 목록과 한글 검색**).
@router.post("/skills/catalog", include_in_schema=False)
async def skill_catalog(request: Request) -> Response:
    return _ok(await _svc().skill_catalog.page(await _body(request)))


@router.post("/skills/terms", include_in_schema=False)
async def skill_terms(request: Request) -> Response:
    return _ok(await _svc().skill_words.terms(await _body(request)))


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


def _settings():
    """헤드가 바꾸는 설정의 창구(계약 6절 **헤드가 바꾸는 설정**)."""
    return _svc().head_settings


@router.post("/head/setting-changes/{change_id}", include_in_schema=False)
async def post_setting_change(request: Request) -> Response:
    return _ok(await _settings().act_change(_p(request, "change_id"), await _body(request)))


@router.post("/head/setting-cards/{card_id}", include_in_schema=False)
async def post_setting_card(request: Request) -> Response:
    return _ok(await _settings().act_card(_p(request, "card_id"), await _body(request)))


@router.post("/head/sms-cards/{card_id}", include_in_schema=False)
async def post_sms_card(request: Request) -> Response:
    """헤드가 보낼 문자의 확인 카드(계약 6절 **헤드 문자**)."""
    return _ok(await _svc().head_sms.act_card(_p(request, "card_id"), await _body(request)))


@router.get("/app-settings", include_in_schema=False)
async def get_app_settings(request: Request) -> Response:
    return _ok(_settings().get_app(_query(request)))


@router.put("/app-settings", include_in_schema=False)
async def put_app_settings(request: Request) -> Response:
    return _ok(await _settings().put_app(await _body(request)))


def _voice():
    """헤드 음성대화 설정 창구(계약 6절 **헤드 음성대화**)."""
    from .head.voice_settings import VoiceSettings

    svc = _svc()
    return VoiceSettings(svc.head, svc.admin, svc.runner)


@router.get("/head/voice", include_in_schema=False)
async def get_head_voice(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_voice().get))


@router.put("/head/voice", include_in_schema=False)
async def put_head_voice(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_voice().put, await _body(request)))


@router.delete("/head/voice", include_in_schema=False)
async def delete_head_voice(request: Request) -> Response:
    return _ok(await asyncio.to_thread(_voice().delete))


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
    from .subtask_watch import for_request

    rt = runtime.get_runtime()
    since = request.query_params.get("since")
    if since is None:
        since = request.headers.get("last-event-id")  # since가 있으면 그것이 우선
    since_seq = rt.bus.parse_since(since) if since is not None else None
    from .studio.development.policy import is_hub_owner

    render = for_request(rt, request)
    # 개발실을 붙이지 않은 서버에도 관제실은 있다. 소유자 실시간 표시와 하위 작업 감시는 별개다.
    owner_filter = render
    if owner_filter is None and is_hub_owner(request):
        owner_filter = lambda topic: topic
        request.state.no_store = True
    stream = rt.bus.stream(since_seq, keepalive_seconds=rt.keepalive_seconds, retry_ms=rt.retry_ms, topic_filter=owner_filter)
    if render:
        stream = rt.service.subtask_watch.subscribed(stream)
    return StreamingResponse(
        stream,
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


# -- 아이폰 알림(계약 6절 **아이폰 알림**) --------------------------------------------------------------------------------
def _push():
    return runtime.get_runtime().push


@router.get("/push", include_in_schema=False)
async def get_push(request: Request) -> Response:
    return _ok(_push().info())


@router.put("/push/subscription", include_in_schema=False)
async def put_push_subscription(request: Request) -> Response:
    return _ok(_push().put(await _body(request)))


@router.delete("/push/subscription", include_in_schema=False)
async def delete_push_subscription(request: Request) -> Response:
    return _ok(_push().delete(await _body(request)))


@router.post("/push/presence", include_in_schema=False)
async def push_presence(request: Request) -> Response:
    return _ok(_push().presence(await _body(request)))


@router.post("/push/test", include_in_schema=False)
async def push_test(request: Request) -> Response:
    return _ok(await _push().test(await _body(request)))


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

    return Caller(server_id="local", profiles=frozenset(await svc._profiles()), written_by="user")


def _studio_jobs(svc):
    from .studio.guard import require

    require(getattr(svc, "studio_jobs", None) is not None, 503)
    chat = getattr(svc, "studio_chat", None)
    if chat is not None:  # 대화 모드는 일반 채팅 서비스를 이 이벤트 루프에서 부른다.
        chat.loop = asyncio.get_running_loop()
    return svc.studio_jobs


@router.post("/studio/jobs", include_in_schema=False)
async def post_studio_jobs(request: Request) -> Response:
    from .studio.development.policy import HUB_COMMANDS, Caller, require_hub_owner

    body = await _body(request)
    svc = _svc()
    if isinstance(body, dict) and body.get("command") in HUB_COMMANDS:
        request.state.no_store = True
        require_hub_owner(request)
        body = await _body(request, unique=True)
        caller = Caller("local", frozenset(), written_by="user", hub_owner=True)
    else:
        caller = await _studio_caller(svc)
    return JSONResponse(await asyncio.to_thread(_studio_jobs(svc).command, caller, body), headers={"Cache-Control": "no-store"})


@router.post("/studio/consent", include_in_schema=False)
async def post_studio_consent(request: Request) -> Response:
    from .studio.guard import require

    consent = getattr(_svc(), "studio_consent", None)
    require(consent is not None, 503)
    require(await _body(request) == {})
    return JSONResponse(await asyncio.to_thread(consent.issue), headers={"Cache-Control": "no-store"})


@router.post("/studio/approvals", include_in_schema=False)
async def post_studio_approvals(request: Request) -> Response:
    svc = _svc()
    jobs, caller = _studio_jobs(svc), await _studio_caller(svc)
    return JSONResponse(await asyncio.to_thread(jobs.approve, caller, await _body(request)), headers={"Cache-Control": "no-store"})


def _dev_defaults(svc):
    _studio_jobs(svc)  # 모델 목록을 개발실에서 읽는다. 개발실이 없으면 503이다.
    return svc.dev_defaults


@router.get("/studio/defaults", include_in_schema=False)
async def get_studio_defaults(request: Request) -> Response:
    defaults = _dev_defaults(_svc())
    found = defaults.get()
    if request.query_params.get("choices") == "true":
        found["choices"] = await asyncio.to_thread(defaults.choices)
    return JSONResponse(found, headers={"Cache-Control": "no-store"})


@router.put("/studio/defaults", include_in_schema=False)
async def put_studio_defaults(request: Request) -> Response:
    defaults, body = _dev_defaults(_svc()), await _body(request)
    if not isinstance(body, dict) or body.keys() != {"revision", "values"} or type(body["revision"]) is not int:
        raise errors.invalid_request("revision(정수)과 values(바꿀 항목)를 함께 보내야 합니다.")
    saved = await asyncio.to_thread(defaults.put, body["values"], body["revision"])
    return JSONResponse({"values": saved["after"], "revision": saved["revision"]}, headers={"Cache-Control": "no-store"})


# -- 아티팩트(계약 6절 **아티팩트**). 처리는 `artifacts/api.py`가 한다 --------------------------------------------------
@router.get("/artifacts", include_in_schema=False)
async def list_artifacts(request: Request) -> Response:
    return await artifacts_api.list_artifacts(request, _svc())


@router.post("/artifacts/batch", include_in_schema=False)
async def batch_artifacts(request: Request) -> Response:
    return await artifacts_api.batch(request, _svc())


@router.post("/artifacts/collections", include_in_schema=False)
async def create_artifact_collection(request: Request) -> Response:
    return await artifacts_api.create_collection(request, _svc())


@router.patch("/artifacts/collections/{collection_id}", include_in_schema=False)
async def rename_artifact_collection(request: Request) -> Response:
    return await artifacts_api.rename_collection(request, _svc())


@router.delete("/artifacts/collections/{collection_id}", include_in_schema=False)
async def delete_artifact_collection(request: Request) -> Response:
    return await artifacts_api.delete_collection(request, _svc())


@router.get("/artifacts/{artifact_id}", include_in_schema=False)
async def get_artifact(request: Request) -> Response:
    return await artifacts_api.get_artifact(request, _svc())


@router.patch("/artifacts/{artifact_id}", include_in_schema=False)
async def patch_artifact(request: Request) -> Response:
    return await artifacts_api.patch_artifact(request, _svc())


@router.post("/artifacts/{artifact_id}/versions", include_in_schema=False)
async def add_artifact_version(request: Request) -> Response:
    return await artifacts_api.add_version(request, _svc())


@router.get("/artifacts/{artifact_id}/versions/{version}", include_in_schema=False)
async def get_artifact_version(request: Request) -> Response:
    return await artifacts_api.get_version(request, _svc())


@router.get("/artifacts/{artifact_id}/versions/{version}/file", include_in_schema=False)
async def get_artifact_file(request: Request) -> Response:
    return await artifacts_api.get_file(request, _svc())


# -- 예약(계약 6절 **예약**). 처리는 `schedules/api.py`가 한다 ------------------------------------------------------------
@router.get("/schedules", include_in_schema=False)
async def get_schedules(request: Request) -> Response:
    return await schedules_api.get_schedules(request, _svc())


@router.get("/schedules/{agent_profile}/incidents", include_in_schema=False)
async def get_schedule_incidents(request: Request) -> Response:
    return await schedules_api.get_incidents(request, _svc())


@router.post("/schedules/{agent_profile}/incidents/{incident_id}/ack", include_in_schema=False)
async def ack_schedule_incident(request: Request) -> Response:
    return await schedules_api.ack_incident(request, _svc())


@router.put("/schedules/{agent_profile}/{job_id}", include_in_schema=False)
async def put_schedule(request: Request) -> Response:
    return await schedules_api.put_schedule(request, _svc())


@router.get("/schedules/{agent_profile}/{job_id}/notepad", include_in_schema=False)
async def get_schedule_notepad(request: Request) -> Response:
    return await schedules_api.get_notepad(request, _svc())


@router.put("/schedules/{agent_profile}/{job_id}/notepad", include_in_schema=False)
async def put_schedule_notepad(request: Request) -> Response:
    return await schedules_api.put_notepad(request, _svc())


@router.post("/schedules/{agent_profile}/{job_id}/cancel", include_in_schema=False)
async def cancel_schedule_run(request: Request) -> Response:
    return await schedules_api.cancel(request, _svc())


@router.post("/schedules/{agent_profile}/{job_id}/rearm", include_in_schema=False)
async def rearm_schedule(request: Request) -> Response:
    return await schedules_api.rearm(request, _svc())


@router.post("/schedules/{agent_profile}/{job_id}/resume", include_in_schema=False)
async def resume_schedule(request: Request) -> Response:
    return await schedules_api.resume(request, _svc())
