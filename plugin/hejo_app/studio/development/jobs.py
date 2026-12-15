"""개발 작업의 유일한 진입점. 저장은 studio_jobs 표 하나이고 판정은 policy.authorize만 한다.

대화 원문, 실제 저장소 이름·주소, 인증 정보는 저장하지 않는다. 연결부 결과를 확인하지 못하면
자동으로 다시 보내지 않고, 소비된 승인은 어떤 경우에도 다시 실행하지 않는다.
"""

from __future__ import annotations

import hashlib
import json
import os
import secrets
import sqlite3
import threading
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable

from ...errors import ApiError
from ..consent import PUSH_FIELDS
from ..guard import require
from ..paseo.discovery import STATES as READINESS_STATES
from ..paseo.discovery import status as readiness_status
from . import git, gitwrite
from . import scope as scopes
from .chat import notice as chat_notice
from .policy import COMMANDS, TEXT_LIMIT, Caller, authorize, capabilities

REMOTE = "origin"
APPROVAL_SECONDS = 30
PREVIEW = 120
SUMMARY = 200
FILE_BYTES = 512 * 1024
SEED_BYTES = 8 * 1024 * 1024
_COMMAND_HISTORY = 200
_RUNNING = {"running"}
_STATUS = {"initializing": "queued", "running": "running", "idle": "waiting", "error": "failed"}
_TERMINAL = ("completed", "cancelled")

_SCHEMA = """CREATE TABLE IF NOT EXISTS studio_jobs (
    server_id TEXT NOT NULL,
    job_id TEXT NOT NULL,
    request_id TEXT NOT NULL,
    digest TEXT NOT NULL,
    revision INTEGER NOT NULL,
    developer TEXT NOT NULL,
    beneficiary TEXT NOT NULL,
    target TEXT NOT NULL,
    title TEXT NOT NULL,
    preview TEXT NOT NULL,
    model TEXT,
    reasoning TEXT,
    state TEXT NOT NULL,
    completed INTEGER NOT NULL DEFAULT 0,
    session TEXT,
    started INTEGER NOT NULL DEFAULT 0,
    base TEXT,
    paths TEXT NOT NULL,
    conflict TEXT,
    approval TEXT,
    consumed TEXT NOT NULL DEFAULT '[]',
    last_push TEXT,
    push_state TEXT,
    commands TEXT NOT NULL DEFAULT '{}',
    updated_at TEXT NOT NULL,
    mode TEXT NOT NULL DEFAULT 'develop',
    topic_id TEXT,
    notice TEXT,
    access TEXT NOT NULL DEFAULT 'approve',
    scope TEXT,
    applies TEXT NOT NULL DEFAULT '{}',
    PRIMARY KEY (server_id, job_id),
    UNIQUE (server_id, request_id))"""
# 이전 표에 없던 열. 기존 DB는 열을 더하기만 하고 행은 그대로 둔다(기존 작업은 develop, 사용자 승인, 범위 없음).
# notice는 대화 모드 첫 요청 앞 안내 한 줄이다. 재전송 때 같은 본문을 보내려고 생성 때 정한 값을 남긴다.
# scope는 파일 범위 저장 모양(scope.py), applies는 반영 요청 ID → 지문·커밋 기록이다.
_COLUMNS = (("mode", "TEXT NOT NULL DEFAULT 'develop'"), ("topic_id", "TEXT"), ("notice", "TEXT"),
            ("access", "TEXT NOT NULL DEFAULT 'approve'"), ("scope", "TEXT"),
            ("applies", "TEXT NOT NULL DEFAULT '{}'"))


def _canonical(value) -> bytes:
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def _sha(value) -> str:
    return hashlib.sha256(_canonical(value)).hexdigest()


def _iso(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _unavailable() -> ApiError:
    return ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {})


class _ChatUnavailable(ApiError):
    """대화 모드 연결(일반 채팅) 실패. 개발 준비 상태와 무관하므로 details.reason을 붙이지 않는다."""

    def __init__(self):
        super().__init__(503, "studio_unavailable", "개발실 연결을 확인하세요.", {})


def _call(fn, *args, **kwargs):
    """연결부·주입 함수 호출. 판정 오류는 그대로, 그 밖의 실패는 503으로 닫는다."""
    require(fn is not None, 503)
    try:
        return fn(*args, **kwargs)
    except ApiError:
        raise
    except Exception:
        raise _unavailable() from None


def _readiness(value) -> dict:
    """주입된 준비 상태를 계약 모양(state, message, guide_url)으로만 남긴다. 틀리면 daemon_stopped다."""
    if not isinstance(value, dict) or value.get("state") not in READINESS_STATES:
        return readiness_status("daemon_stopped")
    message, guide = value.get("message"), value.get("guide_url")
    if not isinstance(message, str) or not message.strip():
        message = readiness_status(value["state"])["message"]
    if not (guide is None or (isinstance(guide, str) and guide.startswith("https://"))):
        guide = None
    return {"state": value["state"], "message": message, "guide_url": guide}


def _attr(target, name):
    return target.get(name) if isinstance(target, dict) else getattr(target, name, None)


def _usage(value):
    if not isinstance(value, dict):
        return None
    used, top = value.get("used"), value.get("max")
    if type(used) is int and type(top) is int and 0 < top and 0 <= used <= top:
        return {"used": used, "max": top}
    return None


def _models(catalog) -> list[dict]:
    """연결부가 준 실제 목록을 계약 모양으로만 바꾼다. 형식이 틀린 항목은 버리고 채워 넣지 않는다."""
    result = []
    for item in catalog if isinstance(catalog, list) else []:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not item["id"]:
            continue
        levels = [dict(id=r["id"], label=r["label"] if isinstance(r.get("label"), str) else r["id"])
                  for r in item.get("reasoning") or [] if isinstance(r, dict) and isinstance(r.get("id"), str)]
        default = item.get("default_reasoning")
        result.append(dict(id=item["id"], label=item["label"] if isinstance(item.get("label"), str) else item["id"],
                           reasoning=levels,
                           default_reasoning=default if default in {r["id"] for r in levels} else None))
    return result


class JobService:
    def __init__(self, db_path: Path, *, connector, targets: Callable[[], dict], inspect: Callable[..., list[str]],
                 consent: Callable[[str, str, dict], bool], pusher: Callable[[dict], dict],
                 guest_tool: Callable[[dict], dict], clock: Callable[[], float] = time.time,
                 readiness: Callable[[], dict] | None = None, chat=None):
        self.db_path = Path(db_path)
        self.connector = connector
        self.targets = targets
        self.inspect = inspect
        self.consent = consent
        self.pusher = pusher
        self.guest_tool = guest_tool
        self.clock = clock
        # 개발 준비 상태(없으면 항상 ready)와 대화 모드 연결(ChatPort, 없으면 대화 모드 생성은 503).
        self._readiness = readiness
        self.chat = chat
        # 작업 사본 읽기(시험에서 바꿀 수 있다). 쓰기·네트워크는 하지 않는다.
        self.read_head = git.head
        self.read_changes = git.changes
        self.read_entries = git.entries
        self.read_blob = git.blob
        # 확정 범위 파일 쓰기와 커밋(apply에서만). 푸시는 하지 않는다.
        self.write_commit = gitwrite.commit_files
        self._guard = threading.Lock()
        self._locks: dict[tuple, threading.Lock] = {}
        self._pushing: set[tuple[str, str]] = set()
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._txn() as db:
            db.execute(_SCHEMA)
            present = {row["name"] for row in db.execute("PRAGMA table_info(studio_jobs)")}
            for name, kind in _COLUMNS:
                if name not in present:
                    db.execute(f"ALTER TABLE studio_jobs ADD COLUMN {name} {kind}")

    def readiness(self) -> dict:
        """현재 개발 준비 상태. 판정 함수가 실패하면 daemon_stopped로 닫는다."""
        if self._readiness is None:
            return readiness_status("ready")
        try:
            return _readiness(self._readiness())
        except Exception:
            return readiness_status("daemon_stopped")

    def _chat(self, name, *args, **kwargs):
        """대화 모드 연결 호출. 판정 오류는 그대로, 그 밖의 실패는 503(준비 사유 없음)으로 닫는다."""
        fn = getattr(self.chat, name, None) if self.chat is not None else None
        if fn is None:
            raise _ChatUnavailable()
        try:
            return fn(*args, **kwargs)
        except ApiError:
            raise
        except Exception:
            raise _ChatUnavailable() from None

    def _with_reason(self, run):
        """develop 작업이 연결 불가(503)로 실패했고 지금 준비가 안 됐으면 details.reason에 준비 상태를 싣는다."""
        try:
            return run()
        except _ChatUnavailable:
            raise
        except ApiError as exc:
            if exc.status == 503 and exc.code == "studio_unavailable" and not exc.details:
                state = self.readiness()["state"]
                if state != "ready":
                    raise ApiError(503, exc.code, exc.message, {"reason": state}) from None
            raise

    # ---- 저장 ----

    @contextmanager
    def _txn(self):
        db = sqlite3.connect(self.db_path, timeout=30, isolation_level=None, check_same_thread=False)
        db.row_factory = sqlite3.Row
        try:
            db.execute("BEGIN IMMEDIATE")
            try:
                yield db
            except BaseException:
                db.execute("ROLLBACK")
                raise
            db.execute("COMMIT")
        finally:
            db.close()

    @contextmanager
    def _lock(self, *key):
        with self._guard:
            lock = self._locks.setdefault(key, threading.Lock())
        with lock:
            yield

    @staticmethod
    def _row(db, server_id, *, job_id=None, request_id=None):
        column, value = ("job_id", job_id) if job_id is not None else ("request_id", request_id)
        row = db.execute(f"SELECT * FROM studio_jobs WHERE server_id=? AND {column}=?", (server_id, value)).fetchone()
        if row is None:
            return None
        job = dict(row)
        for key, empty in (("paths", []), ("approval", None), ("consumed", []), ("last_push", None),
                           ("commands", {}), ("applies", {})):
            job[key] = json.loads(job[key]) if job[key] else empty
        job["scope"] = dict(scopes.empty(), **json.loads(job["scope"])) if job["scope"] else scopes.empty()
        return job

    def _update(self, db, job, **values):
        values.setdefault("updated_at", _iso(self.clock()))
        for key in ("paths", "approval", "consumed", "last_push", "commands", "scope", "applies"):
            if key in values and values[key] is not None:
                values[key] = json.dumps(values[key], sort_keys=True)
        sets = ",".join(f"{k}=?" for k in values)
        db.execute(f"UPDATE studio_jobs SET {sets} WHERE server_id=? AND job_id=?",
                   (*values.values(), job["server_id"], job["job_id"]))

    def _load(self, caller, job_id):
        with self._txn() as db:
            job = self._row(db, caller.server_id, job_id=job_id)
        require(job is not None, 404)
        return job

    # ---- 표시 ----

    def _catalog(self) -> list[dict]:
        try:
            return _models(self.connector.catalog())
        except Exception:
            return []

    def _live(self, job: dict) -> dict:
        """저장 행에 연결부의 현재 상태를 더한다. 연결부를 읽지 못하면 unknown이다."""
        view = dict(job, pushing=(job["server_id"], job["job_id"]) in self._pushing, snapshot=None)
        if job["mode"] == "chat":
            return self._live_chat(view)
        if job["state"] in _TERMINAL or job["state"] == "paused":
            return view
        if job["session"] is None:
            view["state"] = "queued"
            return view
        try:
            snap = self.connector.snapshot(job["session"])
        except Exception:
            snap = None
        if not isinstance(snap, dict) or not snap.get("exists"):
            view["state"] = "unknown"
            return view
        view["snapshot"] = snap
        state = _STATUS.get(snap.get("status"), "unknown")
        view["state"] = "running" if snap.get("compacting") else state
        return view

    def _live_chat(self, view: dict) -> dict:
        """대화 모드 상태: 종료 상태는 그대로, 아니면 답하는 중이면 running, 아니면 waiting. 모르면 unknown."""
        if view["state"] in _TERMINAL:
            return view
        if view["topic_id"] is None:
            view["state"] = "unknown"
            return view
        try:
            busy = self.chat.busy(view["topic_id"])
        except Exception:
            busy = None
        view["state"] = "unknown" if not isinstance(busy, bool) else ("running" if busy else "waiting")
        return view

    def _render(self, view: dict, models: list[dict]) -> dict:
        if view["mode"] == "chat":
            # 대화 모드는 개발 세션 정보가 없다. 모델·추론은 직원의 기본 설정을 쓴다.
            return dict(
                job_id=view["job_id"], request_id=view["request_id"], revision=view["revision"],
                developer=view["developer"], beneficiary=view["beneficiary"], target=view["target"],
                title=view["title"], preview=view["preview"], state=view["state"],
                busy=view["state"] == "running", completed=view["state"] == "completed",
                capabilities=capabilities(view), model=None, reasoning=None, models=[], usage=None,
                session=None, workflow=None, conflict=None, mode="chat", topic_id=view["topic_id"],
                access="approve", scope=scopes.view(None), updated_at=view["updated_at"])
        snap = view.get("snapshot") or {}
        workflow = None
        if view["session"] and view["state"] not in _TERMINAL:
            try:
                flow = self.connector.workflow(view["session"])
            except Exception:
                flow = None
            if isinstance(flow, dict) and isinstance(flow.get("id"), str):
                workflow = flow["id"]
        model = snap.get("model") if isinstance(snap.get("model"), str) else view["model"]
        reasoning = snap.get("reasoning") if isinstance(snap.get("reasoning"), str) else view["reasoning"]
        return dict(
            job_id=view["job_id"], request_id=view["request_id"], revision=view["revision"],
            developer=view["developer"], beneficiary=view["beneficiary"], target=view["target"],
            title=view["title"], preview=view["preview"], state=view["state"],
            busy=view["state"] in ("queued", "running") and view["session"] is not None,
            completed=view["state"] == "completed",
            capabilities=[c for c in capabilities(view) if c != "compact" or self._compactable()],
            model=model, reasoning=reasoning, models=models, usage=_usage(snap.get("usage")),
            session=view["session"], workflow=workflow, conflict=view["conflict"], mode="develop", topic_id=None,
            access=view["access"] if view["access"] in ("approve", "auto") else "approve",
            scope=scopes.view(view["scope"]), updated_at=view["updated_at"])

    def _compactable(self) -> bool:
        """연결부가 실제로 확인된 압축 경로를 밝힌 경우에만 압축을 내놓는다."""
        try:
            return getattr(self.connector, "supports_compact", False) is True
        except Exception:
            return False

    def _job(self, job: dict) -> dict:
        return self._render(self._live(job), [] if job["mode"] == "chat" else self._catalog())

    # ---- 공용 진입점 ----

    def command(self, caller: Caller, body: dict) -> dict:
        require(isinstance(body, dict) and body.get("command") in COMMANDS)
        return self._with_reason(lambda: getattr(self, "_cmd_" + body["command"])(caller, body))

    def _targets(self) -> dict:
        try:
            value = self.targets()
        except Exception:
            return {}
        return value if isinstance(value, dict) else {}

    def _target(self, targets, key):
        target = targets.get(key)
        checkout, branch = _attr(target, "checkout"), _attr(target, "branch") or "main"
        paths = _attr(target, "paths") or ()
        require(isinstance(checkout, str) and os.path.isabs(checkout) and isinstance(branch, str), 403)
        return checkout, branch, tuple(paths)

    # ---- 생성·목록·상태 ----

    @staticmethod
    def _digest(body) -> str:
        value = dict(command="create", developer=body["developer"], beneficiary=body["beneficiary"],
                     target=body["target"], title=body["title"], prompt=body["prompt"],
                     model=body.get("model"), reasoning=body.get("reasoning"))
        if body.get("access") is not None:
            value["access"] = body["access"]           # 없으면 이전 지문과 같게 둔다(이전 요청 재전송 호환)
        return _sha(value)

    def _cmd_create(self, caller, body):
        """새 요청이면 준비 상태로 방식을 정한다(ready면 develop, 아니면 chat). 재전송은 저장된 방식을 따른다."""
        existing = None
        if isinstance(body.get("request_id"), str):
            with self._txn() as db:
                existing = self._row(db, caller.server_id, request_id=body["request_id"])
        if existing is not None:
            mode, readiness = existing["mode"], None
        else:
            readiness = self.readiness()
            mode = "develop" if readiness["state"] == "ready" else "chat"
        if mode == "chat":
            return self._create_chat(caller, body, existing, readiness)
        return self._create_develop(caller, body, existing)

    def _create_chat(self, caller, body, existing, readiness):
        """대화 모드 작업: 행 → 일반 주제 하나(open) → 안내를 붙인 첫 요청 한 번(send). 끊긴 단계부터만 다시 한다."""
        authorize(caller, None, "create", body, {}, mode="chat")
        digest = self._digest(body)
        if existing is not None:
            require(existing["digest"] == digest, 409)
            require(existing["developer"] in caller.profiles, 403)
        redirect = False
        with self._lock("create", caller.server_id, body["request_id"]):
            with self._txn() as db:
                job = self._row(db, caller.server_id, request_id=body["request_id"])
                if job is None:
                    readiness = readiness or self.readiness()
                    if self.chat is None:
                        raise ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.",
                                       {"reason": readiness["state"]})
                    job_id = "job_" + secrets.token_hex(16)
                    db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision,
                        developer, beneficiary, target, title, preview, model, reasoning, state, paths, base,
                        updated_at, mode, notice) VALUES (?,?,?,?,0,?,?,?,?,?,NULL,NULL,'active','[]',NULL,?,
                        'chat',?)""",
                               (caller.server_id, job_id, body["request_id"], digest, body["developer"],
                                body["beneficiary"], body["target"], body["title"].strip(),
                                body["prompt"].strip()[:PREVIEW], _iso(self.clock()), chat_notice(readiness)))
                    job = self._row(db, caller.server_id, job_id=job_id)
                require(job["digest"] == digest, 409)
            if job["mode"] != "chat":
                redirect = True                       # 동시에 들어온 같은 요청이 develop으로 먼저 만들었다
            elif job["state"] == "active" and not job["started"]:
                job = self._start_chat(job, body)
        if redirect:
            return self._create_develop(caller, body, job)
        return {"job": self._job(job)}

    def _start_chat(self, job, body):
        if job["topic_id"] is None:
            topic = self._chat("open", job["developer"], job["title"],
                               key=f"{job['server_id']}:{job['job_id']}")
            if not isinstance(topic, str) or not topic:
                raise _ChatUnavailable()
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current["topic_id"] not in (None, topic):
                    raise _ChatUnavailable()
                self._update(db, current, topic_id=topic)
                job = self._row(db, job["server_id"], job_id=job["job_id"])
        self._chat("send", job["topic_id"], job["developer"], f"{job['notice']}\n\n{body['prompt']}",
                   client_message_id=self._message_id(job["server_id"], "create", job["request_id"]))
        with self._txn() as db:
            self._update(db, job, started=1)
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _create_develop(self, caller, body, existing):
        targets = self._targets()
        authorize(caller, None, "create", body, targets)
        digest = self._digest(body)
        if existing is not None:
            require(existing["digest"] == digest, 409)
            require(existing["developer"] in caller.profiles, 403)
        checkout, branch, paths = self._target(targets, body["target"])
        redirect = False
        with self._lock("create", caller.server_id, body["request_id"]):
            with self._txn() as db:
                job = self._row(db, caller.server_id, request_id=body["request_id"])
                if job is None:
                    models = self._catalog()
                    require(models, 503)
                    self._check_model(models, body.get("model"), body.get("reasoning"))
                    require(os.path.isdir(checkout), 503)
                    now = _iso(self.clock())
                    job_id = "job_" + secrets.token_hex(16)
                    db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision,
                        developer, beneficiary, target, title, preview, model, reasoning, state, paths, base,
                        updated_at, access) VALUES (?,?,?,?,0,?,?,?,?,?,?,?,'active',?,?,?,?)""",
                               (caller.server_id, job_id, body["request_id"], digest, body["developer"],
                                body["beneficiary"], body["target"], body["title"].strip(),
                                body["prompt"].strip()[:PREVIEW], body.get("model"), body.get("reasoning"),
                                json.dumps(list(paths)), self.read_head(checkout, branch), now,
                                body.get("access") or "approve"))
                    job = self._row(db, caller.server_id, job_id=job_id)
                require(job["digest"] == digest, 409)
            if job["mode"] == "chat":
                redirect = True                       # 동시에 들어온 같은 요청이 chat으로 먼저 만들었다
            elif job["state"] == "active" and not job["started"]:
                job = self._start(job, body, checkout)
        if redirect:
            return self._create_chat(caller, body, job, None)
        return {"job": self._job(job)}

    def _check_model(self, models, model, reasoning):
        if model is None:
            require(reasoning is None or any(reasoning in {r["id"] for r in m["reasoning"]} for m in models))
            return
        chosen = next((m for m in models if m["id"] == model), None)
        require(chosen is not None)
        require(reasoning is None or reasoning in {r["id"] for r in chosen["reasoning"]})

    def _message_id(self, server_id, *parts):
        return "hejo-" + _sha([server_id, *parts])[:32]

    def _start(self, job, body, checkout):
        """세션 생성(첫 요청 없음) → 첫 요청 한 번. 같은 request_id로 다시 와도 연결부의 중복 방지 키로 닫힌다."""
        if job["session"] is None:
            tool = _call(self.guest_tool, dict(job_id=job["job_id"], target=job["target"], paths=list(job["paths"])))
            result = _call(self.connector.ensure_session, job["request_id"], cwd=checkout, title=job["title"],
                           model=job["model"], reasoning=job["reasoning"], guest_tool=tool)
            require(isinstance(result, dict) and isinstance(result.get("session"), str) and result["session"], 503)
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                require(current["session"] in (None, result["session"]), 503)
                self._update(db, current, session=result["session"])
                job = self._row(db, job["server_id"], job_id=job["job_id"])
        _call(self.connector.send, job["session"], body["prompt"],
              message_id=self._message_id(job["server_id"], "create", job["request_id"]),
              model=job["model"], reasoning=job["reasoning"])
        with self._txn() as db:
            self._update(db, job, started=1)
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _cmd_list(self, caller, body):
        authorize(caller, None, "list", body, self._targets())
        with self._txn() as db:
            rows = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND developer=?
                ORDER BY updated_at DESC, job_id""", (caller.server_id, body["developer"])).fetchall()
            jobs = [self._row(db, caller.server_id, job_id=r["job_id"]) for r in rows]
        readiness = self.readiness()
        # 준비가 안 됐으면 새 작업은 chat이고 모델을 고를 수 없으므로 목록도 비운다.
        models = self._catalog() if readiness["state"] == "ready" else []
        return {"items": [self._render(self._live(job), [] if job["mode"] == "chat" else models) for job in jobs],
                "models": models, "readiness": readiness}

    def _cmd_status(self, caller, body):
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        view = self._live(job) if job else None
        authorize(caller, view, "status", body, self._targets())
        if job["mode"] == "chat":
            return self._status_chat(view)
        with self._lock("job", caller.server_id, job["job_id"]):
            refreshed = self._refresh(self._load(caller, job["job_id"]))
        if refreshed is not None:
            job = refreshed
            view = self._live(job)
        timeline = []
        if job["session"]:
            items = _call(self.connector.timeline, job["session"])
            require(isinstance(items, list), 503)
            for item in items:
                if isinstance(item, dict) and type(item.get("seq")) is int:
                    timeline.append(dict(seq=item["seq"], kind=str(item.get("kind") or ""),
                                         actor=item.get("actor") if item.get("actor") in ("user", "parent", "child")
                                         else "parent", summary=str(item.get("summary") or "")[:SUMMARY]))
        changes = {"files": [], "commits": []}
        target = self._targets().get(job["target"])
        if target is not None:
            checkout, branch, _ = self._target(self._targets(), job["target"])
            commit = self.read_head(checkout, branch)
            if commit and commit != job["base"]:
                found = self.read_changes(checkout, job["base"], commit)
                changes = {"files": found["files"], "commits": found["commits"]}
        return {"job": self._render(view, self._catalog()), "timeline": timeline, "changes": changes}

    def _status_chat(self, view):
        """대화 모드 timeline은 그 주제의 메시지다. 개발 세션·작업 사본은 보지 않으므로 changes는 비어 있다."""
        timeline = []
        if view["topic_id"] is not None:
            items = self._chat("messages", view["topic_id"])
            if not isinstance(items, list):
                raise _ChatUnavailable()
            for item in items:
                if isinstance(item, dict) and type(item.get("seq")) is int:
                    timeline.append(dict(seq=item["seq"], kind="message",
                                         actor="user" if item.get("author") == "user" else "parent",
                                         summary=str(item.get("text") or "")[:TEXT_LIMIT]))
        return {"job": self._render(view, []), "timeline": timeline, "changes": {"files": [], "commits": []}}

    # ---- 상태를 바꾸는 명령 ----

    def _replay(self, caller, body, command, extra=None):
        """같은 request_id의 같은 명령은 한 번만 수행한다. 다른 본문은 409."""
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        digest = _sha(dict(command=command, job_id=body.get("job_id"), **(extra or {})))
        if job is not None:
            seen = job["commands"].get(body.get("request_id"))
            if seen is not None:
                require(seen["digest"] == digest, 409)
                view = self._live(job)
                if seen["status"] == "done":
                    # 이미 끝난 요청은 다시 수행하지 않고 현재 작업을 돌려준다. 호출자 배정만 다시 본다.
                    authorize(caller, view, "status", dict(command="status", job_id=job["job_id"]), self._targets())
                    return job, digest, seen
                # 끝나지 않은 요청은 당시 revision으로 다시 판정받는다(배정·대상·상태 재검사는 그대로).
                authorize(caller, dict(view, revision=seen["revision"]), command, body, self._targets())
                return job, digest, seen
        view = self._live(job) if job else None
        authorize(caller, view, command, body, self._targets())
        return job, digest, None

    def _record(self, db, job, request_id, digest, status, revision):
        commands = dict(job["commands"])
        commands[request_id] = dict(digest=digest, status=status, revision=revision, at=self.clock())
        if len(commands) > _COMMAND_HISTORY:
            for key in sorted(commands, key=lambda k: commands[k]["at"])[:len(commands) - _COMMAND_HISTORY]:
                del commands[key]
        return commands

    def _mutate(self, caller, body, command, act, *, extra=None, values=None):
        """판정 → 명령 기록(대기) → 연결부 호출 → 완료 기록과 revision+1. 실패하면 상태를 바꾸지 않는다."""
        with self._lock("job", caller.server_id, body.get("job_id")):
            job, digest, seen = self._replay(caller, body, command, extra)
            if seen is not None and seen["status"] == "done":
                return {"job": self._job(job)}
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                require(current["revision"] == job["revision"], 409)
                if seen is None:
                    self._update(db, current, commands=self._record(db, current, body["request_id"], digest,
                                                                    "pending", current["revision"]))
            if act is not None:
                act(job)
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                commands = self._record(db, current, body["request_id"], digest, "done",
                                        current["commands"][body["request_id"]]["revision"])
                # values가 함수면 잠금 안의 최신 행으로 계산한다(범위 확정·세대 교체).
                changes = values(current) if callable(values) else (values or {})
                self._update(db, current, revision=current["revision"] + 1, commands=commands, **changes)
                job = self._row(db, caller.server_id, job_id=job["job_id"])
        return {"job": self._job(job)}

    def _cmd_message(self, caller, body):
        extra = dict(text=body.get("text"), model=body.get("model"), reasoning=body.get("reasoning"))
        if body.get("access") is not None:
            extra["access"] = body["access"]           # 없으면 이전 지문과 같게 둔다

        def act(job):
            if job["mode"] == "chat":
                # 모델·추론 지정은 판정에서 이미 422로 막았다. 직원의 기본 설정으로 일반 채팅 경로에 보낸다.
                require(job["topic_id"] is not None, 503)
                self._chat("send", job["topic_id"], job["developer"], body["text"],
                           client_message_id=self._message_id(job["server_id"], "message", job["job_id"],
                                                              body["request_id"]))
                return
            models = self._catalog()
            require(models, 503)
            self._check_model(models, body.get("model"), body.get("reasoning"))
            _call(self.connector.send, job["session"], body["text"],
                  message_id=self._message_id(job["server_id"], "message", job["job_id"], body["request_id"]),
                  model=body.get("model"), reasoning=body.get("reasoning"))

        values = {k: body[k] for k in ("model", "reasoning") if body.get(k) is not None}

        def changes(current):
            # 대화 모드는 권한 모드가 없다(사용자 승인 고정). 같은 입력창에서 오므로 거절하지 않고 무시한다.
            if current["mode"] == "chat" or body.get("access") is None:
                return values
            return dict(values, **self._access_values(current, body["access"]))

        return self._mutate(caller, body, "message", act, extra=extra, values=changes)

    def _cmd_pause(self, caller, body):
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        if job is not None and job["mode"] == "chat":
            # 대화 모드의 일시정지는 진행 중인 답만 멈춘다. 작업은 멈춤 상태가 되지 않고 waiting으로 돌아간다.
            return self._mutate(caller, body, "pause",
                                lambda job: self._chat("interrupt", job["topic_id"], job["developer"]))
        return self._mutate(caller, body, "pause", lambda job: _call(self.connector.interrupt, job["session"]),
                            values=dict(state="paused"))

    def _cmd_resume(self, caller, body):
        # 확정 범위가 있으면 새 세대로 바꾼다. 앱은 멈출 때 끝낸 격리 환경을 새 내용으로 다시 시작한다.
        return self._mutate(caller, body, "resume", None,
                            values=lambda current: dict(state="active", scope=scopes.rotate(current["scope"])))

    def _cmd_cancel(self, caller, body):
        def act(job):
            if job["mode"] == "chat":
                if job["topic_id"] is not None and self._live(job)["state"] == "running":
                    self._chat("interrupt", job["topic_id"], job["developer"])
                return
            if job["session"] and self._live(job)["state"] in ("queued", "running"):
                _call(self.connector.interrupt, job["session"])

        return self._mutate(caller, body, "cancel", act, values=dict(state="cancelled", approval=None))

    def _cmd_compact(self, caller, body):
        def act(job):
            # 판정 직후 다시 유휴인지 확인하고 요청마다 한 번만 보낸다.
            require(self._compactable(), 409)
            require(self._live(job)["state"] == "waiting", 409)
            _call(self.connector.compact, job["session"],
                  message_id=self._message_id(job["server_id"], "compact", job["job_id"], body["request_id"]))

        return self._mutate(caller, body, "compact", act)

    def _cmd_complete(self, caller, body):
        return self._mutate(caller, body, "complete", None, values=dict(state="completed", completed=1, approval=None))

    def _cmd_reopen(self, caller, body):
        return self._mutate(caller, body, "reopen", None,
                            values=dict(state="active", completed=0, push_state=None, approval=None))

    # ---- 파일 범위와 격리 실행 ----
    # 제안은 개발 세션 기록(연결부)에서만 읽고, 확정·세대·반영은 모두 작업 잠금 안에서 바꾼다. 푸시는 하지 않는다.

    def _tree(self, checkout, commit):
        def read(paths):
            found = self.read_entries(checkout, commit, paths)
            require(isinstance(found, dict), 503)
            return found
        return read

    def _check(self, job, files):
        """제안 파일을 지금 대상 정책과 대상 브랜치 끝 커밋으로 검사한다. 대상이 없으면 403, 읽지 못하면 503."""
        checkout, branch, paths = self._target(self._targets(), job["target"])
        commit = self.read_head(checkout, branch)
        require(commit is not None, 503)
        return scopes.check(files, paths, self._tree(checkout, commit))

    def _refresh(self, job):
        """개발 세션의 마지막 범위 제안을 읽어 저장한다. 작업 잠금을 쥔 채 부른다. 바뀌면 새 행, 아니면 None.

        하위 에이전트의 제안은 연결부가 돌려주지 않는다. 연결부·대상 사본을 읽지 못하면 아무것도 바꾸지 않고
        다음 조회 때 다시 읽는다. auto면 문제없는 제안을 바로 확정한다(새 세대, revision+1).
        """
        if job["mode"] != "develop" or job["session"] is None or job["state"] in _TERMINAL:
            return None
        try:
            raw = self.connector.scope_proposal(job["session"])
        except Exception:
            return None
        if not (isinstance(raw, dict) and isinstance(raw.get("tool_use_id"), str) and raw["tool_use_id"]
                and type(raw.get("seq")) is int):
            return None
        stored = job["scope"]
        # 연결부는 마지막 제안만 준다. 이미 받은 호출(되돌아온 이전 제안 포함)은 다시 받지 않는다.
        # 순번은 기록 압축 등으로 줄 수 있어 판정에 쓰지 않는다.
        if scopes.seen(stored, raw["tool_use_id"]):
            return None
        try:
            files, problem = self._check(job, raw.get("files"))
        except ApiError:
            return None
        updated = scopes.receive(stored, files, scopes.reason(raw.get("reason")), problem, raw["tool_use_id"],
                                 raw["seq"])
        values = dict(scope=updated)
        if job["access"] == "auto" and updated["proposal"] is not None and updated["proposal"]["problem"] is None:
            values.update(scope=scopes.approve(updated), revision=job["revision"] + 1)
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            if current["revision"] != job["revision"] or current["scope"] != stored:
                return None
            self._update(db, current, **values)
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _access_values(self, current, access):
        """권한 모드를 바꾼다. auto로 바꾸면 기다리던 문제없는 제안을 지금 정책으로 다시 확인해 바로 확정한다."""
        stored = current["scope"]
        proposal = stored["proposal"]
        if access != "auto" or proposal is None or proposal["problem"] is not None:
            return dict(access=access)
        try:
            _, problem = self._check(current, proposal["files"])
        except ApiError:
            return dict(access=access)                 # 확인하지 못하면 제안으로 두고 다음 조회 때 다시 본다
        if problem is not None:
            return dict(access=access, scope=dict(stored, proposal=dict(proposal, problem=problem)))
        return dict(access=access, scope=scopes.approve(stored))

    def _cmd_access(self, caller, body):
        return self._mutate(caller, body, "access", None, extra=dict(access=body.get("access")),
                            values=lambda current: self._access_values(current, body["access"]))

    def _cmd_approve_scope(self, caller, body):
        def act(job):
            # 확정 직전에 제안을 다시 읽는다. 더 새 제안이 왔거나 지문이 다르면 확정하지 않는다.
            current = self._load(caller, job["job_id"])
            current = self._refresh(current) or current
            require(current["revision"] == job["revision"], 409)
            proposal = current["scope"]["proposal"]
            require(proposal is not None and proposal["problem"] is None
                    and proposal["sha256"] == body["proposal_sha256"], 409)
            _, problem = self._check(current, proposal["files"])
            if problem is not None:
                # 그사이 정책·대상 사본이 바뀌어 확정할 수 없게 됐다. 이유를 남기고 거절한다.
                with self._txn() as db:
                    row = self._row(db, caller.server_id, job_id=job["job_id"])
                    self._update(db, row, scope=dict(row["scope"], proposal=dict(proposal, problem=problem)))
                require(False, 409)

        return self._mutate(caller, body, "approve_scope", act,
                            extra=dict(proposal_sha256=body.get("proposal_sha256")),
                            values=lambda current: dict(scope=scopes.approve(current["scope"])))

    def _scoped(self, caller, body, command):
        """seed·caller·apply 공통 판정: 작업·배정·대상·대화 모드(409)·상태. 저장 행을 돌려준다."""
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        targets = self._targets()
        authorize(caller, job, command, body, targets)
        return job, targets

    def _cmd_seed(self, caller, body):
        """확정 범위 파일의 대상 브랜치 끝 커밋 내용(작업 트리 아님). 없는 파일은 빈 문자열이다."""
        job, targets = self._scoped(caller, body, "seed")
        approved = scopes.current(job["scope"], body["generation"])
        require(approved is not None, 409)
        checkout, branch, paths = self._target(targets, job["target"])
        files = approved["files"]
        require(all(scopes.inside(path, paths) for path in files), 403)
        commit = self.read_head(checkout, branch)
        require(commit is not None, 503)
        entries = self._tree(checkout, commit)(sorted({*files, *(p for f in files for p in scopes.prefixes(f))}))
        result, total = [], 0
        for path in files:
            # 확정 뒤 대상 브랜치에서 경로가 링크·폴더로 바뀌었으면 내용을 주지 않는다.
            require(all(entries[p][1] == "tree" for p in scopes.prefixes(path) if p in entries), 409)
            entry = entries.get(path)
            if entry is None:
                data = b""
            else:
                require(entry[1] == "blob" and entry[0] in scopes.FILE_MODES, 409)
                data = self.read_blob(checkout, entry[2])
                require(isinstance(data, bytes), 503)
            total += len(data)
            require(len(data) <= FILE_BYTES and total <= SEED_BYTES, 422)
            try:
                content = data.decode("utf-8")
            except UnicodeDecodeError:
                raise ApiError(422, "invalid_value", "개발실 입력을 확인하세요.", {}) from None
            result.append(dict(path=path, sha256=hashlib.sha256(data).hexdigest(), content=content))
        return {"generation": approved["generation"], "files": result}

    def _cmd_caller(self, caller, body):
        """격리 도구 호출자 확인. 지금 세대·이 작업의 개발 세션·진행 중이고 그 호출이 개발 세션 또는 하위
        에이전트 기록에 있을 때만 work다. 연결부 실패는 언제나 null(실행 0회)로 닫는다."""
        job, _ = self._scoped(caller, body, "caller")
        require(scopes.current(job["scope"], body["generation"]) is not None, 409)
        if job["state"] != "active" or job["session"] is None or body["session"] != job["session"]:
            return {"assignment": None}
        try:
            found = self.connector.caller_of(job["session"], body["tool_use_id"])
        except Exception:
            found = None
        allowed = isinstance(found, dict) and found.get("actor") in ("parent", "child")
        return {"assignment": "work" if allowed else None}

    def _cmd_apply(self, caller, body):
        """격리 실행 결과를 확정 범위 파일에만 써서 커밋 하나로 남긴다. 같은 request_id는 같은 커밋이다."""
        with self._lock("job", caller.server_id, body.get("job_id")):
            job, targets = self._scoped(caller, body, "apply")
            digest = _sha(dict(command="apply", job_id=job["job_id"], generation=body["generation"],
                               files=sorted([f["path"], f["sha256"]] for f in body["files"])))
            seen = job["applies"].get(body["request_id"])
            if seen is not None:
                # 이미 반영한 요청은 다시 쓰지 않는다(그 뒤 세대가 바뀌었어도 같은 커밋을 돌려준다).
                require(seen["digest"] == digest, 409)
                return {"job": self._job(job), "commit": seen["commit"]}
            approved = scopes.current(job["scope"], body["generation"])
            require(approved is not None, 409)
            checkout, branch, paths = self._target(targets, job["target"])
            allowed = set(approved["files"])
            require(all(f["path"] in allowed and scopes.inside(f["path"], paths) for f in body["files"]), 403)
            payload = {}
            for item in body["files"]:
                try:
                    data = item["content"].encode("utf-8")
                except UnicodeEncodeError:
                    raise ApiError(422, "invalid_value", "개발실 입력을 확인하세요.", {}) from None
                require(len(data) <= FILE_BYTES and hashlib.sha256(data).hexdigest() == item["sha256"], 422)
                payload[item["path"]] = data
            with self._lock("checkout", checkout):
                commit = _call(self.write_commit, checkout, branch, payload, job["title"])
            require(isinstance(commit, str) and len(commit) == 40, 503)
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                applies = dict(current["applies"])
                applies[body["request_id"]] = dict(digest=digest, commit=commit, at=self.clock())
                if len(applies) > _COMMAND_HISTORY:
                    for key in sorted(applies, key=lambda k: applies[k]["at"])[:len(applies) - _COMMAND_HISTORY]:
                        del applies[key]
                # 게스트는 한 번 반출한 배정을 닫으므로 같은 범위로 새 세대를 만든다(앱이 새 내용으로 다시 시작).
                self._update(db, current, applies=applies, scope=scopes.rotate(current["scope"]),
                             revision=current["revision"] + 1)
                job = self._row(db, caller.server_id, job_id=job["job_id"])
        return {"job": self._job(job), "commit": commit}

    # ---- 푸시 준비·재확인·실행 ----

    def _others(self, db, job, checkout, targets):
        rows = db.execute("""SELECT job_id, target FROM studio_jobs WHERE server_id=? AND job_id<>?
            AND state NOT IN ('completed','cancelled') AND mode<>'chat'""",
                          (job["server_id"], job["job_id"])).fetchall()
        # 대화 모드 작업은 작업 사본을 쓰지 않으므로 같은 사본을 쓰는 다른 작업으로 세지 않는다.
        result = []
        for row in rows:
            other = targets.get(row["target"])
            if _attr(other, "checkout") == checkout:
                result.append(checkout)
        return result

    def _review(self, job, targets, db):
        """정책·충돌·검증을 다시 계산한다. 아무것도 보내지 않는다."""
        checkout, branch, paths = self._target(targets, job["target"])
        commit = self.read_head(checkout, branch)
        require(commit is not None, 409)
        base = job["base"] or ""
        conflicts = _call(self.inspect, checkout, branch, job["base"], list(paths), remote=REMOTE,
                          others=self._others(db, job, checkout, targets))
        require(isinstance(conflicts, list) and all(isinstance(c, str) for c in conflicts), 503)
        found = self.read_changes(checkout, job["base"], commit)
        inside = all(not paths or any(f == p or f.startswith(p.rstrip("/") + "/") for p in paths)
                     for f in found["files"])
        checks = [dict(name="policy", passed=True), dict(name="conflicts", passed=not conflicts),
                  dict(name="paths", passed=found["ok"] and inside),
                  dict(name="changes", passed=found["ok"] and bool(found["commits"]))]
        review = dict(target=job["target"], remote=REMOTE, branch=branch, commit=commit, base=base,
                      files=found["files"], summary=f"커밋 {len(found['commits'])}개, 파일 {len(found['files'])}개",
                      checks=checks, conflicts=sorted(set(conflicts)))
        review["checks_sha256"] = _sha({k: review[k] for k in ("target", "remote", "branch", "commit", "base",
                                                               "files", "checks", "conflicts")})
        return review

    @staticmethod
    def _seal(values: dict) -> str:
        return _sha({k: values[k] for k in ("target", "remote", "branch", "commit", "base", "checks_sha256",
                                            "revision")})

    def _cmd_prepare_push(self, caller, body):
        with self._lock("job", caller.server_id, body.get("job_id")):
            job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
            targets = self._targets()
            authorize(caller, self._live(job) if job else None, "prepare_push", body, targets)
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                require(current["revision"] == job["revision"] and current["push_state"] is None, 409)
                review = self._review(current, targets, db)
                now = self.clock()
                approval = dict(review, approval_id="apr_" + secrets.token_hex(16), revision=current["revision"],
                                expires=now + APPROVAL_SECONDS, request_id=body["request_id"])
                approval["seal"] = self._seal(approval)
                self._update(db, current, approval=approval,
                             conflict=review["conflicts"][0] if review["conflicts"] else None)
                job = self._row(db, caller.server_id, job_id=job["job_id"])
        push = {k: review[k] for k in ("target", "remote", "branch", "commit", "base", "files", "summary", "checks",
                                       "checks_sha256", "conflicts")}
        push.update(approval_id=approval["approval_id"], expires_at=_iso(approval["expires"]))
        return {"job": self._job(job), "push": push}

    def _cmd_recheck(self, caller, body):
        with self._lock("job", caller.server_id, body.get("job_id")):
            job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
            targets = self._targets()
            authorize(caller, self._live(job) if job else None, "recheck", body, targets)
            last = job["last_push"] or {}
            state = "unknown"
            target = targets.get(job["target"])
            if target is not None and last.get("commit"):
                checkout, _, paths = self._target(targets, job["target"])
                try:
                    codes = self.inspect(checkout, last["branch"], last["commit"], list(paths), remote=last["remote"])
                except Exception:
                    codes = None
                if isinstance(codes, list):
                    if "not_a_repository" in codes or "remote_unknown" in codes or "wrong_branch" in codes:
                        state = "unknown"
                    elif "remote_moved" in codes:
                        state = "not_pushed"
                    elif last.get("base"):
                        state = "pushed"
                    # 기준이 없는 최초 커밋은 원격 반영과 실패를 구분할 수 없어 불명으로 둔다.
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                require(current["push_state"] == "unknown", 409)
                if state == "pushed":
                    self._update(db, current, push_state="pushed", state="completed", completed=1, approval=None,
                                 revision=current["revision"] + 1)
                elif state == "not_pushed":
                    # 기존 승인은 폐기한다. 다시 하려면 새 준비와 새 사용자 확인이 필요하다.
                    self._update(db, current, push_state=None, approval=None, revision=current["revision"] + 1)
                job = self._row(db, caller.server_id, job_id=job["job_id"])
        return {"job": self._job(job), "push": {"state": state, "commit": last.get("commit")}}

    def push(self, caller: Caller, body: dict) -> dict:
        """사용자 확인 일회 동의를 소비한 경우에만 pusher를 정확히 한 번 부른다. chat 작업은 판정에서 409다."""
        return self._with_reason(lambda: self._push(caller, body))

    def _push(self, caller: Caller, body: dict) -> dict:
        # 정확히 계약 필드만 받는다. 승인 여부 같은 필드가 하나라도 있으면 422다.
        require(isinstance(body, dict) and set(body) == PUSH_FIELDS and isinstance(body["job_id"], str))
        key = (caller.server_id, body["job_id"])
        with self._lock("job", *key):
            job = self._load(caller, body["job_id"])
            targets = self._targets()
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                view = self._live(current)
                if body["approval_id"] in current["consumed"]:
                    # 소비된 승인은 어떤 경우에도 다시 실행하지 않는다. 미배정이면 403이 먼저다.
                    authorize(caller, view, "status", dict(command="status", job_id=current["job_id"]), targets)
                    require(False, 409)
                authorize(caller, view, "push", body, targets)
                approval = current["approval"]
                require(approval is not None and approval["approval_id"] == body["approval_id"], 403)
                require(self.clock() < approval["expires"], 403)
                require(self._seal(body) == approval["seal"], 403)
                review = self._review(current, targets, db)
                require(review["commit"] == approval["commit"] and review["base"] == approval["base"], 409)
                require(not review["conflicts"] and all(c["passed"] for c in review["checks"]), 409)
                require(review["checks_sha256"] == approval["checks_sha256"], 409)
                change = {k: body[k] for k in ("job_id", "request_id", "approval_id", "target", "remote", "branch",
                                               "commit", "base", "checks_sha256", "revision")}
                require(_call(self.consent, current["developer"], "push", change) is True, 403)
                last = {k: approval[k] for k in ("approval_id", "remote", "branch", "commit", "base")}
                self._update(db, current, approval=None, consumed=current["consumed"] + [approval["approval_id"]],
                             push_state="unknown", last_push=last, conflict=None, revision=current["revision"] + 1)
                checkout, branch, _ = self._target(targets, job["target"])
            with self._guard:
                self._pushing.add(key)
            try:
                try:
                    result = self.pusher(dict(job_id=job["job_id"], approval_id=approval["approval_id"],
                                              target=job["target"], remote=approval["remote"], branch=branch,
                                              commit=approval["commit"], base=approval["base"], checkout=checkout))
                except Exception:
                    result = None
                pushed = (isinstance(result, dict) and result.get("state") == "pushed"
                          and result.get("commit") == approval["commit"])
                with self._txn() as db:
                    current = self._row(db, caller.server_id, job_id=job["job_id"])
                    if pushed:
                        self._update(db, current, push_state="pushed", state="completed", completed=1)
                    job = self._row(db, caller.server_id, job_id=job["job_id"])
            finally:
                with self._guard:
                    self._pushing.discard(key)
        return {"job": self._job(job), "push": {"state": "pushed" if pushed else "unknown",
                                                "commit": approval["commit"]}}
