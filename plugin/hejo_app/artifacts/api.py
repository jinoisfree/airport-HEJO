"""아티팩트 경로 처리(계약 6절 **아티팩트**). 등록과 오류 모양·no-store는 `hejo_app/api.py`가 맡는다.

`service.artifacts`가 `ArtifactRepo`다. 파일 미리보기와 base64는 작업 스레드에서 만든다."""

from __future__ import annotations

import asyncio
import base64
import json
import re
from typing import Any

from fastapi import Request, Response
from fastapi.responses import JSONResponse

from .. import errors
from . import files
from .repo import ArtifactRepo


async def _body(request: Request) -> Any:
    raw = await request.body()
    if not raw.strip():
        raise errors.invalid_request("요청 본문이 필요합니다.")
    try:
        return json.loads(raw)
    except (ValueError, UnicodeDecodeError):
        raise errors.invalid_request("요청 본문이 올바른 JSON이 아닙니다.") from None


def _artifact_id(request: Request) -> str:
    return request.path_params["artifact_id"]


def _version(request: Request) -> int:
    raw = request.path_params["version"]
    if not re.fullmatch(r"[0-9]{1,9}", raw):
        raise errors.invalid_request("version은 1 이상의 정수여야 합니다.", "version")
    return int(raw)


async def _with_preview(repo: ArtifactRepo, content: dict[str, Any]) -> dict[str, Any]:
    """ArtifactContent의 `file_preview`를 채운다(파일 종류만)."""
    if content["file"] is not None:
        def build() -> dict[str, Any] | None:
            blob = repo.blob(content["artifact_id"], content["version"])
            return files.preview(blob.name, blob.mime, blob.data)

        content["file_preview"] = await asyncio.to_thread(build)
    return content


async def _detail(repo: ArtifactRepo, detail: dict[str, Any], status: int = 200) -> Response:
    await _with_preview(repo, detail["latest"])
    return JSONResponse(detail, status_code=status)


async def list_artifacts(request: Request, service: Any) -> Response:
    return JSONResponse(service.artifacts.list(dict(request.query_params)))


async def get_artifact(request: Request, service: Any) -> Response:
    return await _detail(service.artifacts, service.artifacts.detail(_artifact_id(request)))


async def patch_artifact(request: Request, service: Any) -> Response:
    return await _detail(service.artifacts, service.artifacts.patch(_artifact_id(request), await _body(request)))


async def add_version(request: Request, service: Any) -> Response:
    detail, created = service.artifacts.add_version(_artifact_id(request), await _body(request))
    return await _detail(service.artifacts, detail, 201 if created else 200)


async def get_version(request: Request, service: Any) -> Response:
    content = service.artifacts.content(_artifact_id(request), _version(request))
    return JSONResponse(await _with_preview(service.artifacts, content))


async def get_file(request: Request, service: Any) -> Response:
    artifact_id, version = _artifact_id(request), _version(request)

    def build() -> dict[str, Any]:
        blob = service.artifacts.blob(artifact_id, version)
        return {"name": blob.name, "mime": blob.mime, "size": len(blob.data), "data_base64": base64.b64encode(blob.data).decode("ascii")}

    return JSONResponse(await asyncio.to_thread(build))


async def batch(request: Request, service: Any) -> Response:
    return JSONResponse(service.artifacts.batch(await _body(request)))


async def create_collection(request: Request, service: Any) -> Response:
    return JSONResponse(service.artifacts.create_collection(await _body(request)), status_code=201)


async def rename_collection(request: Request, service: Any) -> Response:
    return JSONResponse(service.artifacts.rename_collection(request.path_params["collection_id"], await _body(request)))


async def delete_collection(request: Request, service: Any) -> Response:
    return JSONResponse(service.artifacts.delete_collection(request.path_params["collection_id"]))
