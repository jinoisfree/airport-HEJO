"""첨부 저장(SPEC 2절): `$HERMES_HOME/hejo_app/attachments/<attachment_id>`(개인 칸, 파일 권한 600), 메타는 `attachments` 표.

- 바이트는 이 모듈 밖으로 나가지 않는다(이벤트·로그·메시지에 넣지 않는다). 로그에는 id조차 쓰지 않는다.
- 7일이 지난 첨부는 파일·행 모두 정리한다(플러그인 시작 때와 업로드 때). 행이 없는 파일(프로젝트 삭제로 행이 연쇄 삭제된 경우)도 지운다.
- 모든 호출은 이벤트 루프 스레드에서 `await` 없이 일어난다(업로드와 정리가 서로 끼어들지 않는다).
"""

from __future__ import annotations

import os
from datetime import timedelta
from pathlib import Path
from typing import Any

from .clock import format_ts
from .constants import ATTACHMENT_RETENTION_DAYS
from .ids import new_id
from .store import Store

DIR_NAME = "attachments"


def attachments_dir(store: Store) -> Path:
    return store.path.parent / DIR_NAME


def attachment_path(store: Store, attachment_id: str) -> Path:
    return attachments_dir(store) / attachment_id


def write_file(store: Store, data: bytes) -> str:
    """새 첨부 id로 파일(권한 600)만 쓰고 그 id를 돌려준다. 쓰다가 실패하면 그 파일을 지우고 예외를 다시 올린다.
    행은 `insert_row`가 만든다(주제와 첫 글을 한 번에 만드는 경로는 파일을 모두 쓴 뒤 한 트랜잭션에서 행을 만든다)."""
    directory = attachments_dir(store)
    directory.mkdir(parents=True, exist_ok=True)
    os.chmod(directory, 0o700)
    attachment_id = new_id("attachment")
    path = directory / attachment_id
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
        os.chmod(path, 0o600)
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    return attachment_id


def insert_row(store: Store, attachment_id: str, topic_id: str, name: str, mime: str, size: int, kind: str) -> dict[str, Any]:
    """`write_file`로 쓴 파일의 행을 만든다. 돌려주는 값은 공개 응답 모양이다."""
    store.run(
        "INSERT INTO attachments(id, topic_id, name, mime, size, kind, path, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        (attachment_id, topic_id, name, mime, size, kind, str(attachment_path(store, attachment_id)), store.now_ts()),
    )
    return {"id": attachment_id, "name": name, "mime": mime, "size": size, "kind": kind}


def save(store: Store, topic_id: str, name: str, mime: str, data: bytes, kind: str) -> dict[str, Any]:
    """파일(권한 600)과 행을 만든다. 행 저장이 실패하면 파일도 지운다. 돌려주는 값은 공개 응답 모양이다."""
    attachment_id = write_file(store, data)
    try:
        return insert_row(store, attachment_id, topic_id, name, mime, len(data), kind)
    except BaseException:
        attachment_path(store, attachment_id).unlink(missing_ok=True)
        raise


def remove_files(store: Store, attachment_ids: list[str]) -> None:
    for attachment_id in attachment_ids:
        attachment_path(store, attachment_id).unlink(missing_ok=True)


def sweep(store: Store) -> int:
    """보관 기간(7일)이 지난 첨부와 주인 없는 파일을 지운다. 지운 행 수를 돌려준다."""
    cutoff = format_ts(store.clock.now() - timedelta(days=ATTACHMENT_RETENTION_DAYS))
    old = [r["id"] for r in store.all("SELECT id FROM attachments WHERE created_at < ?", (cutoff,))]
    if old:
        with store.txn():
            for attachment_id in old:
                store.run("DELETE FROM attachments WHERE id = ?", (attachment_id,))
        remove_files(store, old)
    directory = attachments_dir(store)
    if directory.is_dir():
        known = {r["id"] for r in store.all("SELECT id FROM attachments")}
        for entry in directory.iterdir():
            if entry.is_file() and entry.name not in known:
                entry.unlink(missing_ok=True)
    return len(old)
