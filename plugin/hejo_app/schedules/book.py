"""HEJO가 아는 예약과 처리한 실행(계약 10절 **예약**). `schedule_jobs`·`schedule_results`에 닿는 유일한 모듈이다.

DB만 다룬다. Hermes를 부르지 않고 이벤트도 내지 않는다. 여러 줄을 함께 바꾸는 쪽은 부르는 쪽의 `store.txn()`에 합쳐진다."""

from __future__ import annotations

import json
import sqlite3
from dataclasses import dataclass
from typing import Any

from ..store import Store

_COLUMNS = ("key, profile, job_id, owner, state, name, draft, wants_topic, topic_id, since, pause_note, paused_at, seen_execution_id")


@dataclass(frozen=True)
class Row:
    key: str                     # `daily:<옛 id>` | `msg:<메시지 id>[:<내용 해시>]` | `job:<직원>:<예약 번호>`
    profile: str
    job_id: str | None           # 만드는 중이면 없다
    owner: str                   # chat | head | app
    state: str                   # making | created | ready
    name: str
    draft: dict[str, Any] | None  # 만들 내용. 옮긴 예약은 `moved`에 옛 행의 원문이, 대화에 알릴 말이 남았으면 `tell`이 있다.
    #                               예약 화면에서만 다룬 예약은 없거나 `topic_chosen`뿐이다
    wants_topic: bool
    topic_id: str | None
    since: str                   # 이 시각 뒤에 시작한 실행만 대화에 넣는다
    pause_note: str | None
    paused_at: str | None
    seen_execution_id: str | None

    def link(self) -> dict[str, Any]:
        """계약 5절 **ScheduleLink**."""
        destination = "topic" if self.topic_id else "lost" if self.wants_topic else "none"
        return {"profile": self.profile, "job_id": self.job_id, "name": self.name, "destination": destination,
                "topic_id": self.topic_id, "pause_note": self.pause_note, "paused_at": self.paused_at,
                "seen_execution_id": self.seen_execution_id}


def _row(row: sqlite3.Row) -> Row:
    return Row(row["key"], row["profile"], row["job_id"], row["owner"], row["state"], row["name"],
               json.loads(row["draft"]) if row["draft"] else None, bool(row["wants_topic"]), row["topic_id"], row["since"],
               row["pause_note"], row["paused_at"], row["seen_execution_id"])


def _json(draft: dict[str, Any] | None) -> str | None:
    return None if draft is None else json.dumps(draft, ensure_ascii=False)


def result_messages(store: Store, topic_id: str) -> set[str]:
    """그 대화에 넣은 예약 결과 글의 id(계약 9.3절의 예외 판정)."""
    return {r["message_id"] for r in store.all(
        "SELECT message_id FROM schedule_results WHERE topic_id = ? AND message_id IS NOT NULL", (topic_id,))}


class Book:
    def __init__(self, store: Store) -> None:
        self.store = store

    def _all(self, where: str, params: tuple = ()) -> list[Row]:
        return [_row(r) for r in self.store.all(f"SELECT {_COLUMNS} FROM schedule_jobs WHERE {where} ORDER BY rowid", params)]

    def _one(self, where: str, params: tuple) -> Row | None:
        found = self._all(where, params)
        return found[0] if found else None

    # -- 읽기 --------------------------------------------------------------------------------------------------
    def by_key(self, key: str) -> Row | None:
        return self._one("key = ?", (key,))

    def get(self, profile: str, job_id: str) -> Row | None:
        return self._one("profile = ? AND job_id = ?", (profile, job_id))

    def links(self) -> list[Row]:
        """예약 번호를 아는 모든 행."""
        return self._all("job_id IS NOT NULL")

    def linked(self) -> list[Row]:
        """결과를 받을 대화가 있는 행."""
        return self._all("job_id IS NOT NULL AND topic_id IS NOT NULL")

    def in_topic(self, topic_id: str, profile: str) -> list[Row]:
        return self._all("topic_id = ? AND profile = ? AND job_id IS NOT NULL", (topic_id, profile))

    def unfinished(self) -> list[Row]:
        """만들기가 끝나지 않은 행(`making`, `created`)."""
        return self._all("state <> 'ready'")

    def orphans(self) -> list[Row]:
        """채팅에서 만들었는데 그 대화가 지워진 예약."""
        return self._all("owner = 'chat' AND wants_topic = 1 AND topic_id IS NULL")

    def untold(self) -> list[Row]:
        """대화에 알릴 말이 남은 예약."""
        return self._all("state = 'ready' AND json_extract(draft, '$.tell') IS NOT NULL")

    # -- 만들기 단계 ---------------------------------------------------------------------------------------------
    def begin(self, key: str, *, profile: str, owner: str, name: str, draft: dict[str, Any], topic_id: str | None) -> Row:
        """만들 내용을 적는다. 같은 `key`가 이미 있으면 그 행을 그대로 돌려준다."""
        self.store.run(
            "INSERT OR IGNORE INTO schedule_jobs(key, profile, owner, state, name, draft, wants_topic, topic_id, since) "
            "VALUES (?, ?, ?, 'making', ?, ?, ?, ?, ?)",
            (key, profile, owner, name, _json(draft), int(topic_id is not None), topic_id, self.store.now_ts()))
        row = self.by_key(key)
        assert row is not None
        return row

    def created(self, key: str, job_id: str) -> None:
        """Hermes에 생긴 예약의 번호를 적는다. 그사이 예약 화면이 같은 예약에 적어 둔 것이 있으면 그 값을 이어받는다.
        받을 대화는 화면에서 고르거나 끊었을 때만 바뀐다."""
        with self.store.txn():
            mine = self.by_key(key)
            if mine is None:
                return
            other = self.get(mine.profile, job_id)
            if other is not None and other.key != key:
                self.drop(other.key)
                linked = other if (other.draft or {}).get("topic_chosen") else mine
                self.store.run(
                    "UPDATE schedule_jobs SET owner = 'app', wants_topic = ?, topic_id = ?, since = ?, pause_note = ?, paused_at = ?, "
                    "seen_execution_id = ? WHERE key = ?",
                    (int(linked.wants_topic), linked.topic_id, linked.since, other.pause_note, other.paused_at, other.seen_execution_id, key))
            self.store.run("UPDATE schedule_jobs SET job_id = ?, state = 'created' WHERE key = ?", (job_id, key))

    def ready(self, key: str, tell: str | None = None) -> None:
        """만들기가 끝났다. 첫 실행일을 기다리는 동안 적어 둔 안내(`waiting`)는 지운다. `tell`은 대화에 알릴 말이다(`told`까지 남는다)."""
        with self.store.txn():
            row = self.by_key(key)
            if row is None:
                return
            draft = row.draft if tell is None else dict(row.draft or {}, tell=tell)
            self.store.run("UPDATE schedule_jobs SET state = 'ready', draft = ? WHERE key = ?", (_json(draft), key))
            if row.draft and row.draft.get("waiting") and row.pause_note == row.draft["waiting"]:
                self.store.run("UPDATE schedule_jobs SET pause_note = NULL, paused_at = NULL WHERE key = ?", (key,))

    def told(self, key: str) -> bool:
        """알릴 말을 대화에 넣었다. 남은 말이 없었으면(이미 넣었거나 예약을 지웠으면) 거짓."""
        return self.store.run("UPDATE schedule_jobs SET draft = json_remove(draft, '$.tell') "
                              "WHERE key = ? AND json_extract(draft, '$.tell') IS NOT NULL", (key,)).rowcount == 1

    def retime(self, key: str, schedule: str, first: str) -> None:
        """첫 실행일을 기다리는 동안 사용자가 고친 일정과 그에 맞춘 첫 실행 시각."""
        with self.store.txn():
            row = self.by_key(key)
            if row is not None:
                self.store.run("UPDATE schedule_jobs SET draft = ? WHERE key = ?",
                               (_json(dict(row.draft or {}, schedule=schedule, first=first)), key))

    def waiting(self, key: str, note: str) -> None:
        """첫 실행일까지 멈춰 두는 까닭을 예약 화면에 보인다."""
        with self.store.txn():
            row = self.by_key(key)
            if row is None or (row.draft or {}).get("waiting") == note:
                return
            draft = dict(row.draft or {}, waiting=note)
            self.store.run("UPDATE schedule_jobs SET draft = ?, pause_note = ?, paused_at = ? WHERE key = ?",
                           (_json(draft), note, self.store.now_ts(), key))

    # -- 고치기·지우기 -------------------------------------------------------------------------------------------
    def put(self, profile: str, job_id: str, changes: dict[str, Any]) -> Row:
        """예약 화면의 부분 저장(`name`, `topic_id`, `pause_note`, `paused_at`, `seen_execution_id`). 이때부터 `owner`는 `app`이다."""
        with self.store.txn():
            now = self.store.now_ts()
            self.store.run(
                "INSERT OR IGNORE INTO schedule_jobs(key, profile, job_id, owner, state, name, since) VALUES (?, ?, ?, 'app', 'ready', '', ?)",
                (f"job:{profile}:{job_id}", profile, job_id, now))
            row = self.get(profile, job_id)
            assert row is not None
            values: dict[str, Any] = {"owner": "app"}
            values.update({k: changes[k] for k in ("name", "pause_note", "paused_at", "seen_execution_id") if k in changes})
            if "topic_id" in changes:
                topic_id = changes["topic_id"]
                values.update(topic_id=topic_id, wants_topic=int(topic_id is not None))
                if topic_id != row.topic_id:
                    values["since"] = now  # 새 대화에는 이제부터 시작한 실행만 넣는다
                if row.draft is None:
                    values["draft"] = '{"topic_chosen": true}'  # 만드는 중인 예약과 합쳐질 때(`created`) 고른 것을 지킨다
            self.store.run(f"UPDATE schedule_jobs SET {', '.join(f'{k} = ?' for k in values)} WHERE key = ?", (*values.values(), row.key))
            saved = self.by_key(row.key)
            assert saved is not None
            return saved

    def rename(self, profile: str, job_id: str, name: str) -> None:
        self.store.run("UPDATE schedule_jobs SET name = ? WHERE profile = ? AND job_id = ?", (name, profile, job_id))

    def drop(self, key: str) -> None:
        self.store.run("DELETE FROM schedule_jobs WHERE key = ?", (key,))

    # -- 처리한 실행 ---------------------------------------------------------------------------------------------
    def seen_run(self, profile: str, run_key: str) -> bool:
        return self.store.one("SELECT 1 FROM schedule_results WHERE profile = ? AND run_key = ?", (profile, run_key)) is not None

    def record(self, *, profile: str, run_key: str, job_id: str, topic_id: str, message_id: str | None, name: str, ok: bool) -> bool:
        """처리한 실행을 적는다. 이미 적혀 있으면 거짓(부르는 쪽은 글을 넣지 않는다)."""
        return self.store.run(
            "INSERT OR IGNORE INTO schedule_results(profile, run_key, job_id, topic_id, message_id, name, ok, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (profile, run_key, job_id, topic_id, message_id, name, int(ok), self.store.now_ts())).rowcount == 1

    def mark(self, message_id: str) -> dict[str, Any] | None:
        """계약 5절 `Message.schedule`."""
        row = self.store.one("SELECT profile, job_id, name, ok FROM schedule_results WHERE message_id = ?", (message_id,))
        return None if row is None else {"profile": row["profile"], "job_id": row["job_id"], "name": row["name"], "ok": bool(row["ok"])}
