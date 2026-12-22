"""직원이 가리킨 작업 폴더의 파일을 읽어 사본을 만든다(계약 6절 **아티팩트**의 파일 사본). 작업 폴더의 파일 내용을 읽는 유일한 모듈이다."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from .fence import Fence


@dataclass(frozen=True)
class FileBlob:
    name: str                       # 파일 이름(폴더 없음)
    mime: str
    data: bytes = field(repr=False)


@dataclass(frozen=True)
class FileRejected:
    reason: str                     # 로그·시험용 짧은 코드. 경로나 이름을 담지 않는다


def collect(cwd: str | None, workspace: str | None, fences: list[Fence], started_at: str | None) -> dict[str, FileBlob | FileRejected]:
    """`kind == "file"`인 펜스마다 결과 하나(키는 slug). 작업 스레드에서 부른다. 예외를 올리지 않는다.

    `cwd`는 그 전달이 쓴 세션 작업 폴더(`topic_sessions.cwd`), `workspace`는 `projects.workspace_path`,
    `started_at`은 지금 전달의 `deliveries.started_at`(없거나 읽을 수 없으면 모두 거절)."""
    raise NotImplementedError


def preview(name: str, mime: str, data: bytes) -> dict[str, Any] | None:
    """`{"rows": [[str]]}`(xlsx·csv) 또는 `{"paragraphs": [str]}`(docx·txt·md). 그 밖과 읽을 수 없으면 None. 작업 스레드에서 부른다."""
    raise NotImplementedError
