"""첨부 저장(SPEC 2절): `$HERMES_HOME/hejo_app/attachments/<attachment_id>`(개인 칸, 파일 권한 600), 메타는 `attachments` 표.

- 바이트는 보낸 사진 읽기 응답(`read_bytes`) 말고는 이 모듈 밖으로 나가지 않는다(이벤트·로그·메시지에 넣지 않는다). 로그에는 id조차 쓰지 않는다.
- 7일이 지난 첨부는 파일·행 모두 정리한다(플러그인 시작 때와 업로드 때). 행이 없는 파일(프로젝트 삭제로 행이 연쇄 삭제된 경우)도 지운다.
- 쓰기·정리 호출은 이벤트 루프 스레드에서 `await` 없이 일어난다(업로드와 정리가 서로 끼어들지 않는다). 읽기(`read_bytes`)만 스레드에서
  돌고 아무것도 바꾸지 않는다. 그 사이 정리로 파일이 사라지면 찾을 수 없음이 된다.
"""

from __future__ import annotations

import json
import os
import re
import stat
from contextlib import contextmanager, suppress
from datetime import timedelta
from pathlib import Path
from typing import Any

from .clock import format_ts
from .constants import ATTACHMENT_MAX_BYTES, ATTACHMENT_RETENTION_DAYS
from .ids import new_id
from .store import Store

DIR_NAME = "attachments"
_SAFE_ID = re.compile(r"[A-Za-z0-9_-]{1,64}")  # 첨부 id는 파일 이름 하나다(경로 구분자·점·빈 이름 없음)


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


@contextmanager
def reply_transaction(store: Store, topic_id: str, reply_id: str, photo: bytes | None):
    """답 완료와 검색 사진 소유 관계를 같이 커밋한다. 사진만 실패하면 글은 계속 저장한다."""
    aid = None
    linked = False
    try:
        if photo and len(photo) <= ATTACHMENT_MAX_BYTES:
            try:
                aid = write_file(store, photo)
            except OSError:
                pass
        with store.txn():
            if aid is not None:
                store.run("SAVEPOINT search_photo")
                try:
                    insert_row(store, aid, topic_id, "검색 결과.jpg", "image/jpeg", len(photo), "image")
                    updated = store.run(
                        "UPDATE messages SET attachment_ids=? WHERE id=? AND topic_id=? AND author_kind='agent' "
                        "AND state='streaming' AND attachment_ids IS NULL", (json.dumps([aid]), reply_id, topic_id))
                    if updated.rowcount != 1:
                        raise ValueError("사진을 받을 답이 없습니다.")
                    linked = True
                except Exception:
                    store.run("ROLLBACK TO search_photo")
                finally:
                    store.run("RELEASE search_photo")
            yield
        if linked:
            aid = None
    finally:
        if aid is not None:
            with suppress(OSError):
                remove_files(store, [aid])


def belongs_to_reply(store: Store, topic_id: str, attachment_id: str) -> bool:
    """검색 사진은 서버가 만든 단일 원소 목록이다. 파일명이 같은 사용자 사진은 허용한다."""
    return bool(store.scalar(
        "SELECT 1 FROM messages WHERE topic_id=? AND author_kind='agent' AND attachment_ids=? LIMIT 1",
        (topic_id, json.dumps([attachment_id]))))


def _cutoff(store: Store) -> str:
    """이보다 이른 `created_at`은 보관 기간이 지났다(`sweep`과 같은 기준)."""
    return format_ts(store.clock.now() - timedelta(days=ATTACHMENT_RETENTION_DAYS))


def find_live(store: Store, topic_id: str, attachment_id: str) -> Any:
    """`GET /topics/{topic_id}/attachments/{attachment_id}`의 행 찾기(읽기 전용). 이름이 파일 이름으로 쓸 수 없는 모양이거나,
    그 주제의 행이 없거나, 보관 기간이 지났으면 None. 아무것도 지우지 않는다(정리는 `sweep`만 한다)."""
    if not _SAFE_ID.fullmatch(attachment_id):
        return None
    row = store.one("SELECT id, name, mime, size, kind, created_at FROM attachments WHERE id = ? AND topic_id = ?",
                    (attachment_id, topic_id))
    if row is None or row["created_at"] < _cutoff(store):
        return None
    return row


def read_bytes(store: Store, attachment_id: str, size: int) -> bytes | None:
    """첨부 파일 바이트를 읽는다(읽기 전용, 막히는 호출이라 스레드에서 부른다). 경로는 `attachments_dir(store)/<id>`로만 만들고
    DB의 `path` 열은 믿지 않는다. 폴더나 파일 자리가 링크이거나, 파일이 일반 파일이 아니거나, 없거나, 읽지 못했거나,
    실제 길이가 행의 `size`와 다르면 None. 바이트·경로는 로그에 남기지 않는다."""
    if not _SAFE_ID.fullmatch(attachment_id) or size < 0:
        return None
    directory = attachments_dir(store)
    try:
        if not stat.S_ISDIR(os.lstat(directory).st_mode):  # 폴더 자리가 링크(또는 폴더가 아님)면 따라가지 않는다
            return None
        # O_NOFOLLOW: 마지막 자리가 링크면 열지 않는다(ELOOP). O_NONBLOCK: 파이프 같은 특수 파일에서 멈추지 않는다.
        fd = os.open(directory / attachment_id, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0))
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size != size:
            return None
        chunks: list[bytes] = []
        remaining = size + 1  # 한 바이트 더 읽어 그 사이에 늘어난 파일도 걸러 낸다
        while remaining > 0:
            chunk = os.read(fd, min(remaining, 1024 * 1024))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
        data = b"".join(chunks)
    except OSError:
        return None
    finally:
        os.close(fd)
    return data if len(data) == size else None


def sweep(store: Store) -> int:
    """보관 기간(7일)이 지난 첨부와 주인 없는 파일을 지운다. 지운 행 수를 돌려준다."""
    cutoff = _cutoff(store)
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
