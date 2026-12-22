"""아티팩트 경로 처리(계약 6절 **아티팩트**). 등록과 오류 모양·no-store는 `hejo_app/api.py`가 맡는다.

`service.artifacts`가 `ArtifactRepo`다. 파일 미리보기와 base64는 작업 스레드에서 만든다."""

from __future__ import annotations

from typing import Any

from fastapi import Request, Response


async def list_artifacts(request: Request, service: Any) -> Response: raise NotImplementedError
async def get_artifact(request: Request, service: Any) -> Response: raise NotImplementedError
async def patch_artifact(request: Request, service: Any) -> Response: raise NotImplementedError
async def add_version(request: Request, service: Any) -> Response: raise NotImplementedError
async def get_version(request: Request, service: Any) -> Response: raise NotImplementedError
async def get_file(request: Request, service: Any) -> Response: raise NotImplementedError
async def batch(request: Request, service: Any) -> Response: raise NotImplementedError
async def create_collection(request: Request, service: Any) -> Response: raise NotImplementedError
async def rename_collection(request: Request, service: Any) -> Response: raise NotImplementedError
async def delete_collection(request: Request, service: Any) -> Response: raise NotImplementedError
