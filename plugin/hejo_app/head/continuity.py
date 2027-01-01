"""관제실에서 사용자의 직접 이동 명령만 처리한다. 기존 작업·승인·원문은 복제하지 않는다."""
import logging
from contextlib import ExitStack
import re

from .. import dev_announce, head_space, routing, status
from ..ids import new_id

log = logging.getLogger("hejo_app")
_PENDING = "continuity.pending:"
_NEXT = "continuity.next:"
_CUTOFF = "continuity.cutoff:"
_SOURCE = "continuity.source:"
_LEAD = "continuity.lead:"
_NOTICE = "continuity.notice:"


# 대상이나 새 목적지를 명시한 한 줄짜리 명령만 받는다.
_TARGET = r"(?:이 *)?(?:관제실 *)?(?:대화|토픽|주제)(?:를|을)? *"
_DESTINATION = r"(?:새로운|새|다음) *(?:토픽|주제|대화)(?:으로|로) *"
_MOVE = re.compile(
    rf"(?:(?:지금|현재) *)?(?:{_TARGET}(?:{_DESTINATION})?|{_DESTINATION})"
    r"(?:(?:옮겨|이동해|이관해)(?: *(?:줘|주세요|주십시오|라))?|옮기세요|옮기십시오)[.!]?")


def command(text):
    return bool(_MOVE.fullmatch(text.strip()))


def forget(store, topic):
    # 후속 주제를 삭제해도 이전 주제에서 같은 명령으로 두 번 생성하지 않는다.
    store.run("DELETE FROM meta WHERE key IN (?,?,?,?,?,?) OR (key LIKE 'continuity.source:%' AND value=?)",
              (_PENDING + topic, _NEXT + topic, _SOURCE + topic, _CUTOFF + topic, _LEAD + topic, _NOTICE + topic, topic))


def _origins(store, topic):
    seen = {topic}
    while True:
        source = store.scalar("SELECT value FROM meta WHERE key=?", (_SOURCE + topic,))
        if not source or source in seen:
            return
        row = store.one("SELECT a.flight_no FROM topics a JOIN topics b ON a.project_id=b.project_id "
                        "WHERE a.id=? AND b.id=? AND a.secret=0 AND a.archived=0", (source, topic))
        last = store.scalar("SELECT value FROM meta WHERE key=?", (_CUTOFF + source,))
        if not row or not last or not last.isdecimal():
            return
        yield source, int(last), routing.flight_code(row["flight_no"])
        seen.add(source)
        topic = source


def handoff(mem, topic, *, scope, included=None):
    origins = _origins(mem.store, topic)
    first = next(origins, None)
    if not first:
        return ""
    source, last, flight = first
    refs = mem.continuity_refs(source, last, scope=scope, ancestors=origins, included=included)
    return (f"출처는 관제실 {flight} ({source})입니다. "
            f"{refs} 이전 기록은 참고용입니다. 승인과 비밀값은 이어받지 않으며 이전 작업을 다시 실행하지 마세요.")


def _blocked(service, topic, message):
    store = service.store
    if (store.scalar("SELECT 1 FROM deliveries WHERE topic_id=? AND message_id<>? AND state IN ('queued','running')",
                     (topic, message))
            or store.scalar("SELECT 1 FROM pending WHERE topic_id=? AND state='pending'", (topic,))
            or status.card_waits(store, topic_id=topic)):
        return True
    if any(topic in (d.origin_topic_id, d.target_topic_id) for d in service.head.mem.delegations_open()):
        return True
    # 화면용 조회는 읽기 실패를 무시한다. 이관은 실패하면 원래 주제를 유지한다.
    for read in (service.views.setting_waits, service.views.sms_waits, service.views.dev_waits):
        if read and topic in read():
            return True
    return False


def result_destination(store, requested, origin, lead, head):
    """발주 글과 팀장 대화가 같은 이관 경로만 따라간다. 다른 개발로 바뀐 짝에는 보고하지 않는다."""
    source = store.scalar("SELECT topic_id FROM messages WHERE id=?", (origin,))
    if not source:
        return None
    topic, seen = source, set()
    while store.scalar("SELECT value FROM meta WHERE key=?", (_LEAD + topic,)) == lead:
        if topic in seen:
            return None
        seen.add(topic)
        topic = store.scalar("SELECT value FROM meta WHERE key=?", (_NEXT + topic,))
        if not topic:
            return None
    if not seen:
        return (source, source, origin, None) if source == requested else None
    if requested not in seen and requested != topic:
        return None
    row = store.one("""SELECT m.id, s.id FROM studio_jobs j JOIN topics t ON t.id=j.head_topic_id
        JOIN topic_sessions s ON s.topic_id=t.id AND s.profile=j.beneficiary
        JOIN messages m ON m.topic_id=t.id AND m.id=(SELECT value FROM meta WHERE key=?)
        WHERE t.id=? AND j.topic_id=? AND j.beneficiary=? AND j.archived=0 AND j.state<>'cancelled'
        AND t.archived=0 AND t.secret=0 AND m.cleared=0 AND m.author_profile=?""",
        (_NOTICE + topic, topic, lead, head, head))
    return (source, topic, row[0], row[1]) if row else None


def move(service, topic, profile, message):
    """접수 당시 직접 입력으로 확인한 한 건만 소비한다. 재시작·재시도는 새 요청이 아니다."""
    store = service.store
    old, mid = topic["id"], message["id"]
    if mid not in service.live_moves:
        return "이전 대화에 그대로 남았습니다. 이동하려면 새 주제로 옮겨 달라고 다시 말씀해 주세요."
    service.live_moves.remove(mid)
    try:
        with ExitStack() as locks, store.txn():
            row = store.one("SELECT * FROM topics WHERE id=? AND archived=0 AND secret=0", (old,))
            if (not row or row["project_id"] != head_space.project_id(store)
                    or not service.head.scope.is_head(profile, old) or service.head.mem.wake_topic_id() == old
                    or _blocked(service, old, mid)):
                return "진행 중인 작업과 확인 요청을 보호하기 위해 이전 대화에 남았습니다. 자동으로 다시 시도하지 않습니다."
            if store.scalar("SELECT value FROM meta WHERE key=?", (_NEXT + old,)):
                return "이미 이어진 주제가 있어 새로 만들지 않았습니다."
            new, notice = new_id("topic"), new_id("message")
            title = f"{routing.flight_code(row['flight_no'])} 이어가기"
            flight = service._insert_topic(new, row["project_id"], title, store.now_ts())
            store.run("INSERT INTO meta(key,value) VALUES (?,?),(?,?),(?,?)",
                      (_NEXT + old, new, _SOURCE + new, old, _CUTOFF + old, str(message["seq"] - 1)))
            jobs = service.studio_jobs
            lead = None
            if store.scalar("SELECT 1 FROM pragma_table_info('studio_jobs') WHERE name='head_topic_id'"):
                if jobs is None:
                    if store.scalar("SELECT 1 FROM studio_jobs WHERE head_topic_id=?", (old,)):
                        raise RuntimeError("개발 연결을 확인할 수 없습니다.")
                else:
                    lead = jobs._move_head_pair(store.conn, locks, old, new, profile)
            if lead:
                store.run("INSERT INTO meta(key,value) VALUES (?,?),(?,?)",
                          (_LEAD + old, lead, _NOTICE + new, notice))
                store.run("INSERT INTO topic_sessions(id,topic_id,profile,created_at) VALUES (?,?,?,?)",
                          (new_id("topic_session"), new, profile, store.now_ts()))
            service.head_desk._insert_notice(notice, new, profile,
                                            handoff(service.head.mem, new, scope=service.head.scope))
    except Exception as exc:
        log.warning("관제실 이동 실패 (%s)", type(exc).__name__)
        return "새 주제를 만들지 못했습니다. 이전 대화에 그대로 남았습니다."
    try:
        service.announcer.topic(new, continued_from=old)
        if lead:
            dev_announce.emit_dev(service.bus, service.views, old)
        service.bus.emit("message.created", dict(topic_id=new, message=service.views.message_by_id(notice), deliveries=[]))
    except Exception as exc:
        log.warning("관제실 이동 안내 실패 (%s)", type(exc).__name__)
    return f"관제실 {routing.flight_code(flight)}에서 이어갈 수 있습니다. 이전 기록은 여기에 남아 있습니다."
