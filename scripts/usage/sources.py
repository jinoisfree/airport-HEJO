"""Read usage and the minimum classification evidence from explicit sources."""

from contextlib import closing
from datetime import datetime
import re
import sqlite3

from usage import CHANNELS, CORE, OK, count, digest, name, timestamp, usage_rows


USER_SOURCES = ("cli", "tui", "desktop", "acp")
HANDOFF_STATES = ("sent", "reporting", "reported", "skipped")


def generation(path):
    info = path.stat()
    birth = getattr(info, "st_birthtime_ns", getattr(info, "st_birthtime", None))
    if birth is None:
        return digest(info.st_dev, info.st_ino, None), False
    return digest(info.st_dev, info.st_ino, birth), True


def collect_hermes(reader, labels):
    for _ in range(2):
        first = usage_rows(reader.insight_model_usage(started_since=0), "session")
        raw_sessions = list(reader.insight_sessions(started_since=0))
        inferred = {}
        # The scoped read matches local sessions with the requested creating surface.
        if any(row.get("source") == "local" for row in raw_sessions):
            for source in (*USER_SOURCES, "cron"):
                channel = "scheduled" if source == "cron" else "user"
                for row in reader.insight_sessions(started_since=0, source=source):
                    inferred[digest(row["id"])] = channel
        classified = {**inferred, **labels}
        initial_sessions = session_rows(raw_sessions, classified)
        tasks = (
            usage_rows(reader.call_usage_by_route(started_after=-1), "main")
            + usage_rows(reader.auxiliary_usage_by_model_task(started_after=-1), "aux")
        )
        sessions = session_rows(reader.insight_sessions(started_since=0), classified)
        last = usage_rows(reader.insight_model_usage(started_since=0), "session")
        if first == last and initial_sessions == sessions:
            return {"status": OK, "usage": last, "sessions": sessions, "tasks": tasks}
    return {"status": "읽는 중 사용량 변경", "usage": last, "sessions": sessions, "tasks": tasks}


def session_rows(rows, labels):
    result = []
    for row in rows:
        session = row.get("id")
        if not isinstance(session, str) or not session:
            raise ValueError("세션 식별자 누락")
        key = digest(session)
        source = row.get("source")
        if key in labels:
            channel = labels[key]
        elif source == "cron":
            channel = "scheduled"
        elif source in USER_SOURCES:
            channel = "user"
        else:
            channel = "unclassified"
        result.append({"session": key, "started_at": timestamp(row.get("started_at")),
                       "channel": channel, "counts": {
                           field: count(row.get("api_call_count" if field == "calls" else field)) for field in CORE
                       },
                       "direct_cron_root": bool(source == "cron" and
                                                re.fullmatch(r"cron_[0-9a-f]+_\d{8}_\d{6}", session))})
    return sorted(result, key=lambda row: row["session"])


def extra_labels(data):
    result = {}
    for row in data:
        session = row["session"]
        channel = row["channel"]
        if (not isinstance(session, str) or len(session) != 64
                or any(c not in "0123456789abcdef" for c in session) or channel not in CHANNELS
                or session in result):
            raise ValueError("분류 입력 형식 오류")
        result[session] = channel
    return result


def iso_time(value):
    if isinstance(value, str):
        try:
            instant = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return None
        if instant.utcoffset() is not None:
            return instant.timestamp()
    return None


def _query(db, sql):
    try:
        return db.execute(sql).fetchall()
    except sqlite3.OperationalError as exc:
        if str(exc).startswith(("no such column:", "no such table:")):
            return None
        raise


def collect_hejo(db):
    sessions = _query(db, "SELECT DISTINCT s.hermes_session_id FROM topic_sessions s "
                      "JOIN deliveries d ON s.id = d.topic_session JOIN messages m ON d.message_id = m.id "
                      "WHERE s.hermes_session_id IS NOT NULL GROUP BY s.hermes_session_id "
                      "HAVING SUM(CASE WHEN m.written_by IS NOT 'user' OR d.head_relay IS NOT NULL "
                      "OR d.head_wake IS NOT NULL OR d.follow_up_of IS NOT NULL THEN 1 ELSE 0 END) = 0")
    labels = {digest(row[0]): "user" for row in sessions or [] if row[0]}
    delivery_rows = _query(db, "SELECT d.id, d.state, d.finished_at, m.written_by IS NOT NULL FROM deliveries d "
                           "JOIN messages m ON d.message_id = m.id "
                           "WHERE d.state IN ('done', 'failed') AND (m.written_by = 'user' OR m.written_by IS NULL) "
                           "AND d.head_relay IS NULL AND d.head_wake IS NULL AND d.follow_up_of IS NULL")
    deliveries = (None if delivery_rows is None else
                  sorted(({"id": digest(id_), "state": state, "finished_at": iso_time(at), "writer_known": bool(known)}
                          for id_, state, at, known in delivery_rows), key=lambda row: row["id"]))
    return labels, {"deliveries": deliveries}


def handoff_observations(data):
    if data is None:
        return None
    if not isinstance(data, list):
        raise ValueError("위임 관측 입력 형식 오류")
    observed = {}
    for row in data:
        id_, state, stopped = row["id"], row["state"], row["stopped"]
        if (not isinstance(id_, str) or not id_ or state not in HANDOFF_STATES
                or type(stopped) is not bool or id_ in observed):
            raise ValueError("위임 관측 입력 형식 오류")
        times = {key: iso_time(row.get(key)) for key in ("reported_at", "finished_at")}
        if any(value is None and row.get(key) is not None for key, value in times.items()):
            raise ValueError("위임 관측 시각 형식 오류")
        observed[id_] = {"id": digest(id_), "state": state, "stopped": stopped, **times}
    return sorted(observed.values(), key=lambda row: row["id"])


def read_hejo(path):
    target = path.resolve(strict=True)
    old_generation, birth_known = generation(target)
    with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("PRAGMA query_only = ON")
        db.execute("BEGIN")
        labels, result = collect_hejo(db)
    if old_generation != generation(target)[0]:
        raise ValueError("읽는 중 HEJO 원본 교체")
    return labels, {"generation": old_generation, "birth_known": birth_known, **result}


GATE_FIELDS = ("emitted", "acknowledged", "confirmed_failed", "unknown", "duplicates")


def gate_counters(data):
    if data is None:
        return None
    if data.get("schema") != 1 or not isinstance(data.get("generation"), (str, int)):
        raise ValueError("GATE 상태 형식 오류")
    counters = data.get("counters")
    if not isinstance(counters, dict):
        return None
    return {"generation": digest(data["generation"]),
            "counters": {name(key): {field: count(row.get(field)) for field in GATE_FIELDS}
                         for key, row in counters.items()}}
