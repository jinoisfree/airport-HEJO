"""HEJO가 아는 예약과 처리한 실행(계약 10절 **예약**). `schedule_jobs`·`schedule_results`에 닿는 유일한 모듈이다.

DB만 다룬다. Hermes를 부르지 않고 이벤트도 내지 않는다. 여러 줄을 함께 바꾸는 쪽은 부르는 쪽의 `store.txn()`에 합쳐진다."""

from __future__ import annotations

import json
import logging
import re
import secrets
import sqlite3
from dataclasses import dataclass
from datetime import timedelta
from typing import Any

from .. import choice_cards
from ..clock import format_ts, in_zone, next_daily, parse_ts
from ..constants import ARTIFACT_DAILY_TIME, FINANCE_PROJECT_KIND, HEAD_TIMEZONE
from ..store import Store, StoreError

log = logging.getLogger("hejo_app")

# 매일 새로 만드는 아티팩트. 옛 실행기가 돌리는 것과 신호로 넘어간 것을 합친다.
ARTIFACT_IDS = ("(SELECT artifact_id FROM daily_jobs WHERE artifact_id IS NOT NULL "
                "UNION SELECT artifact_id FROM schedule_jobs WHERE artifact_id IS NOT NULL)")
MOVE_KEY = "daily:"                       # 옛 매일 예약에서 온 행의 `key` 앞머리. 뒤는 `daily_jobs.id`
RECONCILE_NOTICE = "예약 하나를 확인하지 못해 그대로 두었어요. 예약 화면에서 상태를 확인해 주세요."
# 신호 예약이 넘겨받은 옛 행인가
_TAKEN = "EXISTS (SELECT 1 FROM schedule_jobs s WHERE s.signal IS NOT NULL AND json_extract(s.draft, '$.daily_id') = d.id)"
_DAILY = re.compile(r"\d{1,2} \d{1,2} \* \* \*")
_SIGNAL_NAMES = {"finance": "금융 예약", "artifact": "아티팩트 새로 만들기"}


def signal_name(signal: str) -> str:
    return _SIGNAL_NAMES[signal]


def _daily_signal(due: str) -> dict[str, str]:
    local = in_zone(parse_ts(due), HEAD_TIMEZONE)
    return {"first": due, "schedule": f"{local.minute} {local.hour} * * *", "timezone": HEAD_TIMEZONE}


def artifact_text(artifact_id: str, title: str) -> str:
    """매일 새로 만들 때 대화에 남는 글."""
    return f"아티팩트 새로 만들기 {artifact_id}: {title}"


_COLUMNS = ("key, profile, job_id, owner, state, name, draft, wants_topic, topic_id, since, pause_note, paused_at, "
            "seen_execution_id, signal, due, artifact_id, choice_only")
_NOT_MOVING = "json_extract(draft, '$.transfer') IS NULL AND json_extract(draft, '$.transferring_to') IS NULL"


@dataclass(frozen=True)
class Row:
    key: str                     # 요청 식별자. 옛 매일 예약은 `daily:<옛 id>`를 그대로 쓴다.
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
    signal: str | None = None
    due: str | None = None
    artifact_id: str | None = None
    choice_only: bool = False

    def link(self) -> dict[str, Any]:
        """계약 5절 **ScheduleLink**."""
        destination = "topic" if self.topic_id else "lost" if self.wants_topic else "none"
        data = {"profile": self.profile, "job_id": self.job_id, "name": self.name, "destination": destination,
                "topic_id": self.topic_id, "pause_note": self.pause_note, "paused_at": self.paused_at,
                "seen_execution_id": self.seen_execution_id}
        if self.choice_only:
            data["choice_only"] = True
        if self.signal:
            data.update(signal=self.signal, name=signal_name(self.signal))
            if self.signal == "finance":
                data.update(destination="none", topic_id=None, pause_note=None, paused_at=None, seen_execution_id=None)
            elif self.artifact_id:
                data["artifact_id"] = self.artifact_id
        return data


def _row(row: sqlite3.Row) -> Row:
    return Row(row["key"], row["profile"], row["job_id"], row["owner"], row["state"], row["name"],
               json.loads(row["draft"]) if row["draft"] else None, bool(row["wants_topic"]), row["topic_id"], row["since"],
               row["pause_note"], row["paused_at"], row["seen_execution_id"], row["signal"], row["due"], row["artifact_id"],
               bool(row["choice_only"]))


def _json(draft: dict[str, Any] | None) -> str | None:
    return None if draft is None else json.dumps(draft, ensure_ascii=False)


def _signal_draft(signal: str, draft: dict[str, Any]) -> dict[str, Any]:
    """0.8.19는 CronDraft의 같은 이름 필드를 읽어 보낸다. 만들기 중 되돌려도 내용을 보낼 수 없게 한다."""
    saved = dict(draft, name=signal_name(signal), prompt="", workdir=None)
    saved.pop("signal", None)
    saved.pop("moved", None)
    if signal == "artifact":
        saved.pop("signal_name", None)
        saved.pop("signal_prompt", None)
    return saved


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
        return self._all("job_id IS NOT NULL AND topic_id IS NOT NULL AND signal IS NULL "
                         "AND (json_extract(draft, '$.transfer') IS NULL OR json_extract(draft, '$.transfer.stage')='drain')")

    def unfinished(self) -> list[Row]:
        """만들기나 재개를 이어 갈 행. 직원 변경은 별도로 복구한다."""
        return self._all("(state <> 'ready' OR json_extract(draft, '$.resume') IS NOT NULL) "
                         "AND json_extract(draft, '$.moving') IS NULL AND " + _NOT_MOVING)

    def transfers(self) -> list[Row]:
        return self._all("json_type(draft, '$.transfer') = 'object'")

    def all_signals(self) -> list[Row]:
        return self._all("signal IS NOT NULL")

    def signals(self) -> list[Row]:
        return self._all("signal IS NOT NULL AND job_id IS NOT NULL AND state='ready' AND topic_id IS NOT NULL "
                         "AND (signal <> 'artifact' OR artifact_id IS NOT NULL) "
                         "AND json_extract(draft, '$.resume') IS NULL AND json_extract(draft, '$.restored_at') IS NULL "
                         "AND NOT COALESCE(json_extract(draft, '$.missing'), 0) AND " + _NOT_MOVING)

    @staticmethod
    def orphan(row: Row) -> bool:
        if row.signal:
            return (row.topic_id is None or
                    (row.signal == "artifact" and row.artifact_id is None and not (row.draft or {}).get("missing")))
        return row.owner == "chat" and row.wants_topic and row.topic_id is None

    def orphans(self) -> list[Row]:
        """원래 대화가 사라진 채팅 예약과 실행 자격을 거둔 신호."""
        return [row for row in self._all("topic_id IS NULL OR (signal='artifact' AND artifact_id IS NULL)") if self.orphan(row)]

    def untold(self) -> list[Row]:
        """대화에 알릴 말이 남은 예약."""
        return self._all("json_extract(draft, '$.tell') IS NOT NULL AND "
                         "(state='ready' OR (signal IS NOT NULL AND json_extract(draft, '$.lead_stopped')=1))")

    # -- 만들기 단계 ---------------------------------------------------------------------------------------------
    def begin(self, key: str, *, profile: str, owner: str, name: str, draft: dict[str, Any], topic_id: str | None,
              signal: str | None = None, due: str | None = None, artifact_id: str | None = None, choice_only: bool = False) -> Row:
        """만들 내용을 적는다. 같은 `key`가 이미 있으면 그 행을 그대로 돌려준다."""
        draft = dict(draft)
        draft.pop("signal", None)
        if signal:
            if signal == "finance":
                draft.setdefault("signal_name", name)
                draft.setdefault("signal_prompt", draft.get("prompt", ""))
            draft.setdefault("approved_topic_id", topic_id)
            draft.setdefault("request_id", secrets.token_hex(12))
            draft.setdefault("attempted", False)
            name = signal_name(signal)
            draft = _signal_draft(signal, draft)
        self.store.run(
            "INSERT INTO schedule_jobs(key, profile, owner, state, name, draft, wants_topic, topic_id, since, signal, due, artifact_id, "
            "choice_only) VALUES (?, ?, ?, 'making', ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(key) DO NOTHING",
            (key, profile, owner, name, _json(draft), int(topic_id is not None), topic_id, self.store.now_ts(), signal, due, artifact_id,
             choice_only))
        row = self.by_key(key)
        assert row is not None
        return row

    def update(self, key: str, **values: Any) -> Row | None:
        """여러 열을 한 번에 바꾼다. draft는 통째로 교체한다."""
        if not values or set(values) - set(_COLUMNS.split(", ")) or "signal" in values:
            raise ValueError("예약 열을 확인하세요.")
        with self.store.txn():
            row = self.by_key(key)
            if row is None or (row.signal and self.orphan(row)):
                return None
            if row.signal and "name" in values:
                values["name"] = signal_name(row.signal)
            if "draft" in values:
                draft = values["draft"]
                if row.signal and draft:
                    draft = _signal_draft(row.signal, draft)
                values["draft"] = _json(draft)
            fields = ", ".join(f"{k} = ?" for k in values)
            self.store.run(f"UPDATE schedule_jobs SET {fields} WHERE key = ?", (*values.values(), key))
            self._keep_daily(key)
            return self.by_key(key)

    def patch(self, key: str, **changes: Any) -> Row | None:
        """단계 표시 등 draft의 일부만 바꾼다."""
        with self.store.txn():
            row = self.by_key(key)
            if row is None:
                return None
            return self.update(key, draft=dict(row.draft or {}, **changes))

    def created(self, key: str, job_id: str) -> None:
        """Hermes에 생긴 예약의 번호를 적는다. 그사이 예약 화면이 같은 예약에 적어 둔 것이 있으면 그 값을 이어받는다.
        받을 대화는 화면에서 고르거나 끊었을 때만 바뀐다."""
        with self.store.txn():
            mine = self.by_key(key)
            if mine is None:
                return
            other = self.get(mine.profile, job_id)
            if other is not None and other.key != key:
                if other.signal or other.owner != "app":
                    raise StoreError("다른 예약이 같은 번호로 등록돼 있습니다.")
                # 같은 예약의 연결을 이어받으므로 대기 카드를 닫지 않는다.
                self.store.run("DELETE FROM schedule_jobs WHERE key = ?", (other.key,))
                linked = other if not mine.signal and (other.draft or {}).get("topic_chosen") else mine
                self.store.run(
                    "UPDATE schedule_jobs SET owner = ?, wants_topic = ?, topic_id = ?, since = ?, pause_note = ?, paused_at = ?, "
                    "seen_execution_id = ?, choice_only = ? WHERE key = ?",
                    (mine.owner if mine.signal else "app", int(linked.wants_topic), linked.topic_id, linked.since,
                     other.pause_note, other.paused_at, other.seen_execution_id, linked.choice_only, key))
            self.store.run("UPDATE schedule_jobs SET job_id = ?, state = 'created' WHERE key = ?", (job_id, key))

    def ready(self, key: str, tell: str | None = None) -> None:
        """만들기가 끝났다. 첫 실행일을 기다리는 동안 적어 둔 안내(`waiting`)는 지운다. `tell`은 대화에 알릴 말이다(`told`까지 남는다)."""
        with self.store.txn():
            row = self.by_key(key)
            if row is None or (row.signal and self.orphan(row)):
                return
            draft = row.draft if tell is None or (row.draft or {}).get("tell") else dict(row.draft or {}, tell=tell)
            self.store.run("UPDATE schedule_jobs SET state = 'ready', draft = ? WHERE key = ?", (_json(draft), key))
            if row.draft and row.draft.get("waiting") and row.pause_note == row.draft["waiting"]:
                self.store.run("UPDATE schedule_jobs SET pause_note = NULL, paused_at = NULL WHERE key = ?", (key,))

    def told(self, key: str) -> bool:
        """알릴 말을 대화에 넣었다. 남은 말이 없었으면(이미 넣었거나 예약을 지웠으면) 거짓."""
        with self.store.txn():
            changed = self.store.run("UPDATE schedule_jobs SET draft = json_remove(draft, '$.tell') "
                                     "WHERE key = ? AND json_extract(draft, '$.tell') IS NOT NULL", (key,)).rowcount
            if changed:
                self.store.run("DELETE FROM schedule_jobs WHERE key = ? AND signal = 'artifact' AND artifact_id IS NULL "
                               "AND json_extract(draft, '$.missing')", (key,))
            return changed == 1

    def advance(self, row: Row, *, consumed_at: str, next_due: str | None, tell: str | None = None) -> bool:
        """목록을 본 뒤 상태가 바뀌거나 같은 실행을 처리했으면 받지 않는다. 전달과 한 트랜잭션에 둔다."""
        with self.store.txn():
            draft = dict(row.draft or {})
            if (not row.signal or row.state != "ready" or not row.job_id or not row.due or self.orphan(row)
                    or self.by_key(row.key) != row or consumed_at <= (draft.get("consumed_at") or "")
                    or any(draft.get(k) for k in ("tell", "missing", "resume", "restored_at", "transfer", "transferring_to"))):
                return False
            draft["consumed_at"] = consumed_at
            draft.pop("supplement", None)
            if tell is not None:
                draft["tell"] = tell
            self.update(row.key, draft=draft, due=next_due)
            return True

    def waiting(self, key: str, note: str) -> None:
        """첫 실행일까지 멈춰 두는 까닭을 예약 화면에 보인다."""
        with self.store.txn():
            row = self.by_key(key)
            if row is None or (row.signal and self.orphan(row)) or (row.draft or {}).get("waiting") == note:
                return
            draft = dict(row.draft or {}, waiting=note)
            self.store.run("UPDATE schedule_jobs SET draft = ?, pause_note = ?, paused_at = ? WHERE key = ?",
                           (_json(draft), note, self.store.now_ts(), key))

    # -- 고치기·지우기 -------------------------------------------------------------------------------------------
    def put(self, profile: str, job_id: str, changes: dict[str, Any]) -> Row:
        """예약 화면의 부분 저장. 일반 예약만 소유자가 app으로 바뀌며 신호는 표시용 값만 받는다.
        옛 앱이 보내지 않은 고르기 전용 설정은 유지한다."""
        with self.store.txn():
            now = self.store.now_ts()
            self.store.run(
                "INSERT OR IGNORE INTO schedule_jobs(key, profile, job_id, owner, state, name, since) VALUES (?, ?, ?, 'app', 'ready', '', ?)",
                (f"job:{profile}:{job_id}", profile, job_id, now))
            row = self.get(profile, job_id)
            assert row is not None
            if row.signal and changes.keys() & {"topic_id", "name", "choice_only"}:
                raise ValueError("신호 예약의 이름과 받을 대화, 고르기 전용 설정은 고칠 수 없습니다.")
            values: dict[str, Any] = {"owner": row.owner if row.signal else "app"}
            values.update({k: changes[k] for k in ("name", "pause_note", "paused_at", "seen_execution_id", "choice_only") if k in changes})
            if changes.get("topic_id", row.topic_id) != row.topic_id or changes.get("choice_only", row.choice_only) != row.choice_only:
                # 실행 시각은 초 단위다. 전용 연결을 바꾼 바로 그 초의 실행까지 넘겨야 이전 답이 일반 글로 공개되지 않는다.
                boundary = format_ts(self.store.clock.now() + timedelta(seconds=1)) if row.choice_only else now
                values["since"] = max(row.since, boundary)
            if "topic_id" in changes:
                topic_id = changes["topic_id"]
                values.update(topic_id=topic_id, wants_topic=int(topic_id is not None))
                if row.draft is None:
                    values["draft"] = '{"topic_chosen": true}'  # 만드는 중인 예약과 합쳐질 때(`created`) 고른 것을 지킨다
            self.store.run(f"UPDATE schedule_jobs SET {', '.join(f'{k} = ?' for k in values)} WHERE key = ?", (*values.values(), row.key))
            saved = self.by_key(row.key)
            assert saved is not None
            return saved

    def rename(self, profile: str, job_id: str, name: str) -> None:
        self.store.run("UPDATE schedule_jobs SET name = ? WHERE profile = ? AND job_id = ? AND signal IS NULL", (name, profile, job_id))

    def drop(self, key: str) -> list[str]:
        """연결 삭제와 남은 카드 닫기를 함께 확정하고 대기가 바뀐 주제만 돌려준다."""
        with self.store.txn():
            row = self.by_key(key)
            if row:
                self._drop_daily(row)
            self.store.run("DELETE FROM schedule_jobs WHERE key = ?", (key,))
            if row and row.job_id and row.choice_only:
                return choice_cards.expire_link(self.store, row.profile, row.job_id)
            return []

    def detach(self, row: Row) -> bool:
        """즉시 전달 자격과 내용을 지우고 번호를 모르더라도 Hermes에서 찾을 식별자는 남긴다."""
        with self.store.txn():
            if not row.signal or self.by_key(row.key) != row:
                return False
            self._drop_daily(row)
            if (row.draft or {}).get("moving"):  # 넘기는 중에 껐으면 아직 옛 실행기의 것이다
                self.store.run("DELETE FROM daily_jobs WHERE id = ?", (row.key.removeprefix(MOVE_KEY),))
            if (row.draft or {}).get("missing"):
                self.drop(row.key)  # 이미 없는 번호에 다시 삭제 명령을 보내지 않는다.
                return True
            saved = {k: v for k, v in (row.draft or {}).items() if k in ("request_id", "attempted", "attempted_at")}
            self.store.run("UPDATE schedule_jobs SET topic_id=NULL, artifact_id=NULL, due=NULL, draft=?, "
                           "pause_note=NULL, paused_at=NULL, seen_execution_id=NULL WHERE key=?", (_json(saved), row.key))
            return True

    def detach_topic(self, topic_id: str) -> None:
        self._detach_topics("id", topic_id)

    def detach_project(self, project_id: str) -> None:
        self._detach_topics("project_id", project_id)

    def _detach_topics(self, column: str, value: str) -> None:
        """옛 판에서 다른 대화에 연결했을 때도 승인받은 주제를 지우면 실제 내용까지 거둔다."""
        with self.store.txn():
            targets = f"(SELECT id FROM topics WHERE {column}=?)"
            for row in self._all(f"signal IS NOT NULL AND (topic_id IN {targets} OR "
                                 f"json_extract(draft, '$.approved_topic_id') IN {targets})", (value, value)):
                self.detach(row)

    def set_artifact(self, artifact: sqlite3.Row, enabled: bool) -> None:
        """아티팩트 자체의 변경과 함께 저장한다. 켜면 옛 실행기가 바로 맡고, 준비된 직원의 것은 점검이 신호로 넘긴다."""
        with self.store.txn():
            if not enabled:
                for row in self._all("artifact_id = ?", (artifact["id"],)):
                    self.detach(row)
                self.store.run("DELETE FROM daily_jobs WHERE artifact_id = ?", (artifact["id"],))
                return
            if self.store.one(f"SELECT 1 WHERE ? IN {ARTIFACT_IDS}", (artifact["id"],)):
                return
            due = format_ts(next_daily(self.store.clock.now(), ARTIFACT_DAILY_TIME, HEAD_TIMEZONE))
            self.store.run(
                "INSERT INTO daily_jobs(id, topic_id, profile, prompt, due, artifact_id) VALUES (?, ?, ?, ?, ?, ?)",
                (secrets.token_hex(5), artifact["topic_id"], artifact["profile"], artifact_text(artifact["id"], artifact["title"]),
                 due, artifact["id"]))

    def retitle_artifact(self, artifact_id: str, title: str) -> None:
        """매일 실행할 때 대화에 남는 글이 지금 제목과 맞게 한다."""
        self.store.run("UPDATE daily_jobs SET prompt = ? WHERE artifact_id = ?", (artifact_text(artifact_id, title), artifact_id))

    # -- 옛 매일 예약 --------------------------------------------------------------------------------------------
    # 옛 표의 행은 넘어간 것이 확인될 때까지 옛 실행기(`Service.tick_daily`)의 것이다. 넘어간 뒤에도 매일 모양이면 같은 내용의
    # 사본을 남긴다(`_keep_daily`). 0.8.19로 되돌리면 그 사본을 옛 실행기가 이어 돌리고, 이 판에서는 아무도 돌리지 않는다.
    def due_dailies(self, now: str) -> list[sqlite3.Row]:
        """옛 실행기가 지금 돌릴 행."""
        return self.store.all(f"SELECT d.* FROM daily_jobs d WHERE d.due <= ? AND NOT {_TAKEN} ORDER BY d.due, d.id", (now,))

    def signal_dailies(self, old_id: str | None = None) -> list[sqlite3.Row]:
        """신호로 넘길 행: 금융 공간과 아티팩트의 매일 예약."""
        return self.store.all(
            "SELECT d.*, p.kind FROM daily_jobs d JOIN topics t ON t.id = d.topic_id JOIN projects p ON p.id = t.project_id "
            f"WHERE (d.artifact_id IS NOT NULL OR p.kind = ?) AND d.id = COALESCE(?, d.id) AND NOT {_TAKEN} ORDER BY d.due, d.id",
            (FINANCE_PROJECT_KIND, old_id))

    def begin_move(self, old: sqlite3.Row) -> Row:
        """넘기는 중인 신호 행을 적는다. 옛 행은 그대로 두고, `hand_over` 전에는 신호로 전달하지 않는다."""
        artifact_id, prompt = old["artifact_id"], old["prompt"]
        draft = dict(_daily_signal(old["due"]), moving=True)
        if not artifact_id:
            draft.update(signal_name=" ".join(prompt.split())[:40], signal_prompt=prompt)
        signal = "artifact" if artifact_id else "finance"
        return self.begin(MOVE_KEY + old["id"], profile=old["profile"], topic_id=old["topic_id"], owner="chat", name=signal_name(signal),
                          draft=draft, signal=signal, due=old["due"], artifact_id=artifact_id)

    def hand_over(self, row: Row, *, next_run_at: str | None, last_run_at: str | None) -> bool:
        """켜진 예약의 다음 차례가 옛 행의 다음 차례를 맡을 때만 한 번에 넘긴다. 이미 지난 차례는 옛 실행기가 끝낸 뒤에 넘긴다."""
        with self.store.txn():
            old = next(iter(self.signal_dailies(row.key.removeprefix(MOVE_KEY))), None)
            if (old is None or self.by_key(row.key) != row or not next_run_at or next_run_at > old["due"]
                    or self.store.now_ts() >= old["due"]):
                return False
            draft = {k: v for k, v in (row.draft or {}).items() if k not in ("moving", "first")}
            draft.update(_daily_signal(old["due"]), daily_id=old["id"], daily_kept=True)
            draft.pop("first")
            if last_run_at:
                draft["consumed_at"] = last_run_at
            return self.update(row.key, draft=draft, due=old["due"], state="ready") is not None

    def _daily_copy(self, row: Row) -> tuple | None:
        """옛 실행기가 그대로 돌릴 수 있는 모양이면 (주제, 직원, 할 일, 차례, 아티팩트)."""
        draft = row.draft or {}
        if (not _DAILY.fullmatch(draft.get("schedule") or "") or (draft.get("timezone") or HEAD_TIMEZONE) != HEAD_TIMEZONE
                or not row.due or not row.topic_id or row.topic_id != draft.get("approved_topic_id")
                or any(draft.get(k) for k in ("paused", "missing", "hold", "transfer", "transferring_to", "lead_stopped"))):
            return None
        if row.signal == "finance":
            return row.topic_id, row.profile, draft["signal_prompt"], row.due, None
        title = self.store.scalar("SELECT title FROM artifacts WHERE id = ?", (row.artifact_id,))
        return None if title is None else (row.topic_id, row.profile, artifact_text(row.artifact_id, title), row.due, row.artifact_id)

    def _keep_daily(self, key: str) -> None:
        """넘어간 예약의 사본을 지금 상태에 맞춘다. 멈췄거나 매일이 아니면 옛 판이 잘못 돌리지 않게 지운다."""
        row = self.by_key(key)
        draft = (row.draft or {}) if row else {}
        old_id = draft.get("daily_id")
        if not row or not row.signal or not old_id:
            return
        copy = self._daily_copy(row)
        if copy:
            self.store.run("INSERT OR IGNORE INTO daily_jobs(id, topic_id, profile, prompt, due, artifact_id) VALUES (?, ?, ?, ?, ?, ?)",
                           (old_id, *copy))
            self.store.run("UPDATE OR IGNORE daily_jobs SET topic_id = ?, profile = ?, prompt = ?, due = ?, artifact_id = ? WHERE id = ?",
                           (*copy, old_id))
            found = self.store.one("SELECT topic_id, profile, prompt, due, artifact_id FROM daily_jobs WHERE id = ?", (old_id,))
            if found is None or tuple(found) != copy:
                copy = None  # 같은 주제에 내용과 시각까지 같은 옛 행이 있다
        if not copy:
            self._drop_daily(row)
        if bool(copy) != bool(draft.get("daily_kept")):
            draft = {k: v for k, v in draft.items() if k != "daily_kept"} | ({"daily_kept": True} if copy else {})
            self.store.run("UPDATE schedule_jobs SET draft = ? WHERE key = ?", (_json(draft), key))

    def _drop_daily(self, row: Row) -> None:
        if row.signal and (row.draft or {}).get("daily_kept"):
            self.store.run("DELETE FROM daily_jobs WHERE id = ?", (row.draft["daily_id"],))

    def reconcile(self) -> list[Row]:
        """기동할 때 한 번, Hermes를 부르지 않고 옛 판이 바꿔 둔 것을 받는다. 한 예약의 실패는 그 예약에만 남기고 돌려준다."""
        failed = []
        for found in self.store.all("SELECT key, job_id FROM schedule_jobs WHERE signal IS NOT NULL ORDER BY rowid"):
            key = found["key"]
            try:
                with self.store.txn():
                    self._reconcile(key)
            except Exception as exc:  # noqa: BLE001 - 예약 하나 때문에 플러그인이 뜨지 못하면 안 된다. 내용은 남기지 않는다
                log.warning("예약 맞추기 실패(예약 %s): %s", found["job_id"], type(exc).__name__)
                try:
                    failed.append(self.patch(key, tell=RECONCILE_NOTICE))
                except Exception as again:  # noqa: BLE001
                    log.warning("예약 맞추기 안내를 적지 못함(예약 %s): %s", found["job_id"], type(again).__name__)
        return [row for row in failed if row]

    def _reconcile(self, key: str) -> None:
        from .restore import recover

        row = self.by_key(key)
        draft = (row.draft or {}) if row else {}
        if row is None or draft.keys() <= {"request_id", "attempted", "attempted_at"}:
            return  # 이미 거둔 예약
        # 옛 판에서 주제나 아티팩트를 지웠으면 외래 키만 끊겨 있다.
        approved = draft.get("approved_topic_id")
        if self.orphan(row) or not self.store.scalar("SELECT 1 FROM topics WHERE id = ?", (approved,)):
            self.detach(row)
            return
        # 옛 화면은 이름과 연결을 덮어쓸 수 있다. 승인된 대상은 그 변경으로 바꾸지 않는다.
        if row.name != signal_name(row.signal) or row.topic_id != approved:
            self.store.run("UPDATE schedule_jobs SET name = ?, topic_id = ?, wants_topic = 1 WHERE key = ?",
                           (signal_name(row.signal), approved, key))
        recover(self, key)
        row = self.by_key(key)
        draft = row.draft or {}
        own = key.removeprefix(MOVE_KEY) if draft.get("moving") else draft.get("daily_id")
        old = self.store.one("SELECT due FROM daily_jobs WHERE id = ?", (own,))
        renewed = row.artifact_id and self.store.one("SELECT 1 FROM daily_jobs WHERE artifact_id = ? AND id IS NOT ?", (row.artifact_id, own))
        if renewed or (old is None and (draft.get("moving") or draft.get("daily_kept"))):
            self.detach(row)  # 옛 화면에서 껐거나, 껐다가 다시 켰다. 다시 켠 것은 옛 표의 새 행이 이어받는다
        elif old and draft.get("daily_kept") and old["due"] > (row.due or ""):
            self.update(key, due=old["due"])  # 옛 실행기가 그사이 돌린 차례까지는 끝났다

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
