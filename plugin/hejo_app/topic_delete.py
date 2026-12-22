"""일반 주제와 개발실 작업이 공유하는 영구 삭제 경계."""

from __future__ import annotations

import asyncio
import logging
from uuid import uuid4

from . import attachments, dev_announce, errors
from .studio.development import JobService
from .studio.guard import require

log = logging.getLogger("hejo_app")


async def delete_topic(service, topic_id: str, caller=None) -> dict:
    """일반 경로. 개발실에 연결된 경우에만 호출자와 작업 잠금이 필요하다."""
    store = service.store
    with store.txn():
        service._topic_row(topic_id)
        link = JobService.linked_job(store.conn, topic_id)
    if link is None:
        return commit_delete(service, topic_id=topic_id)

    jobs = service.studio_jobs
    chat = getattr(service, "studio_chat", None)
    require(jobs is not None and chat is not None and caller is not None, 503)
    chat.loop = asyncio.get_running_loop()
    identity = await caller(service)
    server_id, job_id = link
    require(identity.server_id == server_id, 403)

    def remove_linked():
        # revision이 없는 일반 DELETE는 잠금 안에서 현재 값을 고정한다.
        with jobs.delete_guard(identity, job_id=job_id, revision=None, request_id=str(uuid4())) as guard:
            require(guard["topic_id"] == topic_id, 409)
            chat.commit_delete(guard)

    try:
        await asyncio.to_thread(remove_linked)
    except errors.ApiError as exc:
        if exc.status == 404 and not store.scalar("SELECT 1 FROM topics WHERE id=?", (topic_id,)):
            raise errors.topic_not_found(topic_id) from None
        # 일반 입구에서는 작업 검사가 전달 대기를 먼저 감지해도 주제 오류로 응답한다.
        if exc.code == "conflict" and service._topic_busy(topic_id):
            raise errors.ApiError(409, "topic_busy", "진행 중인 작업이나 응답 대기가 있어 주제를 삭제할 수 없습니다.") from None
        raise
    return {"id": topic_id, "deleted": True}


def commit_delete(service, *, topic_id: str | None, job_guard=None) -> dict:
    """이벤트 루프에서 한 연결로 두 기록을 함께 지운다. 외부 호출과 파일 작업은 트랜잭션 밖이다."""
    store = service.store
    files: list[str] = []
    sessions: set[str] = set()
    with store.txn():
        if topic_id is not None:
            link = JobService.linked_job(store.conn, topic_id)
            expected = (job_guard["server_id"], job_guard["job_id"]) if job_guard is not None else None
            require(link == expected, 409)
            sessions = {row["id"] for row in store.all("SELECT id FROM topic_sessions WHERE topic_id=?", (topic_id,))}
            JobService.unlink_head(store.conn, topic_id)  # 이 주제가 헤드 주제면 짝인 개발 작업을 푼다(작업은 남는다)
            files = service.delete_topic_in_transaction(topic_id)
        if job_guard is not None:
            require(job_guard["topic_id"] == topic_id, 409)
            service.studio_jobs.delete_in_transaction(store.conn, job_guard)
        else:
            require(topic_id is not None, 409)
            JobService.unlink_trial(store.conn, topic_id)

    head_topic_id = job_guard.get("head_topic_id") if job_guard is not None else None
    if head_topic_id is not None:
        dev_announce.emit_dev(service.bus, service.views, head_topic_id)  # 짝이던 헤드 주제의 `dev_link`가 사라졌다
    vault = getattr(service, "vault_requests", None)
    if vault is not None and sessions:
        vault.invalidate_sessions(sessions)
    if topic_id is not None:
        service.clear_topic_offers(topic_id)
    for file_id in files:
        try:
            attachments.remove_files(store, [file_id])
        except OSError:
            # 이미 커밋된 삭제를 실패로 알리지 않는다. 다음 sweep에서 고아 파일을 다시 정리한다.
            log.warning("주제 첨부 파일을 다음 정리 때 다시 삭제합니다.")
    return {"id": job_guard["job_id"] if job_guard is not None else topic_id, "deleted": True}
