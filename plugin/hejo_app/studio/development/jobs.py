"""개발 작업의 유일한 진입점. 저장은 studio_jobs 표 하나이고 판정은 policy.authorize만 한다.

대화 원문, 실제 저장소 이름·주소, 인증 정보는 저장하지 않는다. 연결부 결과를 확인하지 못하면
자동으로 다시 보내지 않고, 소비된 승인은 어떤 경우에도 다시 실행하지 않는다.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import sqlite3
import threading
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable

from ...errors import ApiError
from ..consent import OBJECT, PUSH_FIELDS
from ..guard import require
from ..paseo import PaseoUnavailable
from ..paseo.discovery import STATES as READINESS_STATES
from ..paseo.discovery import status as readiness_status
from . import flow as flows
from . import git, gitwrite
from . import scope as scopes
from .chat import notice as chat_notice
from .policy import COMMANDS, FLOW_ACTIONS, TEXT_LIMIT, Caller, authorize, capabilities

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
START_CONTRACT = 12
# 플러그인이 흐름 요청을 거절했을 때(PaseoUnavailable code rejected) flow 결과로 돌려주는 안내.
# 거절은 플러그인의 확정 답이므로 503이 아니라 result.ok false로 기록하고 같은 request_id는 같은 결과를 받는다.
FLOW_REJECTED = "개발 흐름이 이 요청을 받지 않았어요. 화면을 새로 고친 뒤 다시 골라 주세요."
FLOW_DONE = "개발 흐름에 전달했어요."
# 플러그인 푸시 상태 → 재확인 결과. prepared는 실행 요청이 플러그인에 닿지 않은 경우다.
_RECHECK = {"pushed": "pushed", "failed": "not_pushed", "prepared": "not_pushed"}
_REJECTED = object()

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
    runtime TEXT,
    PRIMARY KEY (server_id, job_id),
    UNIQUE (server_id, request_id))"""
# 이전 표에 없던 열. 기존 DB는 열을 더하기만 하고 행은 그대로 둔다(기존 작업은 develop, 사용자 승인, 범위 없음).
# notice는 대화 모드 첫 요청 앞 안내 한 줄이다. 재전송 때 같은 본문을 보내려고 생성 때 정한 값을 남긴다.
# scope는 파일 범위 저장 모양(scope.py), applies는 반영 요청 ID → 지문·커밋 기록이다.
# runtime은 develop 작업의 실행 방식(paseo, isolated)이고 chat은 NULL이다. 값이 없는 이전 develop 행은 isolated다.
_COLUMNS = (("mode", "TEXT NOT NULL DEFAULT 'develop'"), ("topic_id", "TEXT"), ("notice", "TEXT"),
            ("access", "TEXT NOT NULL DEFAULT 'approve'"), ("scope", "TEXT"),
            ("applies", "TEXT NOT NULL DEFAULT '{}'"), ("runtime", "TEXT"))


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


def _redact(value, checkout, label: str):
    """작업 사본 경로(적힌 그대로와 실제 경로)를 논리 대상 표시로 바꾼다. 문자열·목록·사전 안의 문자열에만 적용한다."""
    paths = {str(checkout).rstrip("/")}
    try:
        paths.add(os.path.realpath(str(checkout)).rstrip("/"))
    except OSError:
        pass
    paths = sorted((p for p in paths if len(p) > 1), key=len, reverse=True)

    def walk(v):
        if isinstance(v, str):
            for p in paths:
                v = v.replace(p, label)
            return v
        if isinstance(v, list):
            return [walk(x) for x in v]
        if isinstance(v, dict):
            return {k: walk(x) for k, x in v.items()}
        return v
    return walk(value)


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
        # 새 develop 작업의 실행 방식. 계약(U10) 뒤에는 paseo다. 이전 격리 실행 경로 시험에서만 isolated로 바꾼다.
        self.new_runtime = "paseo"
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
            # 새 행은 언제나 runtime을 정해 넣으므로 비어 있는 develop 행은 이 열 이전의 격리 실행 작업이다.
            db.execute("UPDATE studio_jobs SET runtime='isolated' WHERE runtime IS NULL AND mode<>'chat'")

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

    # ---- Paseo 개발 흐름 연결 ----

    def _port(self, name, *args, **kwargs):
        """연결부 메서드 호출. 메서드가 없거나(이전 연결부) 실패하면 503이다."""
        try:
            fn = getattr(self.connector, name)
        except Exception:
            raise _unavailable() from None
        return _call(fn, *args, **kwargs)

    def _invoke(self, method: str, payload: dict):
        """플러그인 호출. 플러그인의 거절(code rejected)은 _REJECTED로, 그 밖의 실패는 503으로 돌려준다."""
        try:
            return self.connector.flow_invoke(method, payload)
        except ApiError:
            raise
        except PaseoUnavailable as exc:
            if getattr(exc, "code", None) == "rejected":
                return _REJECTED
            raise _unavailable() from None
        except Exception:
            raise _unavailable() from None

    @staticmethod
    def _flow_of(state) -> tuple[dict | None, str | None, dict | None]:
        """flow_state 결과 → (계약 flow, flow_note, 이 세션의 원본 흐름). 플러그인이 없으면 안내만 있다."""
        if not isinstance(state, dict):
            return None, None, None
        if state.get("plugin") == "missing":
            return None, flows.FLOW_NOTE, None
        if state.get("plugin") != "running":
            return None, None, None
        raw = state.get("workflow")
        shown = flows.view(raw, federation=flows.federation_available(state))
        return shown, None, raw if shown is not None else None

    def _flow_now(self, session) -> tuple[dict | None, dict | None]:
        """명령용 흐름 조회. 연결부를 읽지 못하면 503이다. (계약 flow, 원본 흐름)."""
        state = self._port("flow_state", session)
        require(isinstance(state, dict), 503)
        shown, _, raw = self._flow_of(state)
        return shown, raw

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
                access="approve", scope=scopes.view(None), runtime=None, flow=None, flow_note=None, questions=[],
                updated_at=view["updated_at"])
        snap = view.get("snapshot") or {}
        runtime = view.get("runtime") or "isolated"
        live = bool(view["session"]) and view["state"] not in _TERMINAL
        workflow, shown, note, questions = None, None, None, []
        if runtime == "paseo":
            # 흐름·대기 요청을 읽지 못하면 null·빈 목록으로 둔다(다음 조회 때 다시 읽는다).
            if live:
                try:
                    shown, note, _ = self._flow_of(self.connector.flow_state(view["session"]))
                except Exception:
                    shown, note = None, None
                try:
                    questions = flows.questions(self.connector.pending_questions(view["session"]))
                except Exception:
                    questions = []
            workflow = shown["workflow_id"] if shown is not None else None
        elif live:
            try:
                found = self.connector.workflow(view["session"])
            except Exception:
                found = None
            if isinstance(found, dict) and isinstance(found.get("id"), str):
                workflow = found["id"]
        model = snap.get("model") if isinstance(snap.get("model"), str) else view["model"]
        reasoning = snap.get("reasoning") if isinstance(snap.get("reasoning"), str) else view["reasoning"]
        offered = capabilities(dict(view, runtime=runtime, flow=shown, questions=questions))
        return dict(
            job_id=view["job_id"], request_id=view["request_id"], revision=view["revision"],
            developer=view["developer"], beneficiary=view["beneficiary"], target=view["target"],
            title=view["title"], preview=view["preview"], state=view["state"],
            busy=view["state"] in ("queued", "running") and view["session"] is not None,
            completed=view["state"] == "completed",
            capabilities=[c for c in offered if c != "compact" or self._compactable()],
            model=model, reasoning=reasoning, models=models, usage=_usage(snap.get("usage")),
            session=view["session"], workflow=workflow, conflict=view["conflict"], mode="develop", topic_id=None,
            access=view["access"] if view["access"] in ("approve", "auto") else "approve",
            scope=scopes.view(view["scope"]), runtime=runtime, flow=shown, flow_note=note, questions=questions,
            updated_at=view["updated_at"])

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
                        updated_at, access, runtime) VALUES (?,?,?,?,0,?,?,?,?,?,?,?,'active',?,?,?,?,?)""",
                               (caller.server_id, job_id, body["request_id"], digest, body["developer"],
                                body["beneficiary"], body["target"], body["title"].strip(),
                                body["prompt"].strip()[:PREVIEW], body.get("model"), body.get("reasoning"),
                                json.dumps(list(paths)), self.read_head(checkout, branch), now,
                                body.get("access") or "approve", self.new_runtime))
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
        if job["runtime"] == "paseo":
            return self._start_native(job, body, checkout)
        return self._start_isolated(job, body, checkout)

    def _start_native(self, job, body, checkout):
        """작업 사본 폴더의 Paseo 작업 공간에 일반 세션을 만들며 첫 요청을 함께 보낸다(도구 제한·추가 도구 없음).

        같은 request_id·같은 메시지 ID로만 다시 부르므로 연결부의 중복 방지 키로 세션 하나·첫 요청 한 번이다.
        """
        result = self._port("ensure_native_session", job["request_id"], cwd=checkout, title=job["title"],
                            model=job["model"], reasoning=job["reasoning"], prompt=body["prompt"],
                            message_id=self._message_id(job["server_id"], "create", job["request_id"]))
        require(isinstance(result, dict) and isinstance(result.get("session"), str) and result["session"], 503)
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current["session"] in (None, result["session"]), 503)
            self._update(db, current, session=result["session"], started=1)
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _start_isolated(self, job, body, checkout):
        """이전 격리 실행 작업: 세션 생성(첫 요청 없음) → 첫 요청 한 번. 같은 request_id로 다시 와도 연결부의 중복
        방지 키로 닫힌다. 새 작업은 만들지 않지만 시작이 끊긴 이전 행의 재전송을 위해 남긴다."""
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
            # 플러그인 항목은 card, 상태 블록은 뒤따르는 report card로 옮긴다(순번 규칙은 flow.timeline).
            timeline = flows.timeline(items, SUMMARY)
        changes = {"files": [], "commits": []}
        target = self._targets().get(job["target"])
        if target is not None:
            checkout, branch, _ = self._target(self._targets(), job["target"])
            # 대상의 실제 저장소 위치는 응답에 쓰지 않는다(계약). 세션 메시지에 나온 작업 사본 경로는 논리 대상으로 바꾼다.
            timeline = _redact(timeline, checkout, "[" + job["target"] + "]")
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
                                         summary=str(item.get("text") or "")[:TEXT_LIMIT], call_id=None,
                                         status=None, text=None, card=None))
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

    def _record(self, db, job, request_id, digest, status, revision, result=None):
        commands = dict(job["commands"])
        commands[request_id] = dict(digest=digest, status=status, revision=revision, at=self.clock())
        if result is not None:
            commands[request_id]["result"] = result    # flow 결과. 같은 요청 재전송은 이 값을 그대로 돌려준다
        if len(commands) > _COMMAND_HISTORY:
            for key in sorted(commands, key=lambda k: commands[k]["at"])[:len(commands) - _COMMAND_HISTORY]:
                del commands[key]
        return commands

    def _mutate(self, caller, body, command, act, *, extra=None, values=None, check=None, keep=False):
        """판정 → (check) → 명령 기록(대기) → 연결부 호출 → 완료 기록과 revision+1. 실패하면 상태를 바꾸지 않는다.

        check는 기록 전에 부르는 추가 판정(입력 오류를 같은 request_id로 고쳐 보낼 수 있게 한다)이고 그 반환값을
        act의 두 번째 인자로 넘긴다. keep이면 act의 반환값을 명령 기록에 남겨 응답 result로 돌려준다.
        """
        with self._lock("job", caller.server_id, body.get("job_id")):
            job, digest, seen = self._replay(caller, body, command, extra)
            if seen is not None and seen["status"] == "done":
                return dict({"job": self._job(job)}, **({"result": seen.get("result")} if keep else {}))
            context = check(job) if check is not None else None
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                require(current["revision"] == job["revision"], 409)
                if seen is None:
                    self._update(db, current, commands=self._record(db, current, body["request_id"], digest,
                                                                    "pending", current["revision"]))
            outcome = None
            if act is not None:
                outcome = act(job, context) if check is not None else act(job)
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                commands = self._record(db, current, body["request_id"], digest, "done",
                                        current["commands"][body["request_id"]]["revision"],
                                        result=outcome if keep else None)
                # values가 함수면 잠금 안의 최신 행으로 계산한다(범위 확정·세대 교체).
                changes = values(current) if callable(values) else (values or {})
                self._update(db, current, revision=current["revision"] + 1, commands=commands, **changes)
                job = self._row(db, caller.server_id, job_id=job["job_id"])
        return dict({"job": self._job(job)}, **({"result": outcome} if keep else {}))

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
            # 대화 모드와 Paseo 세션 작업은 권한 모드가 없다. 같은 입력창에서 오므로 거절하지 않고 무시한다.
            if current["mode"] == "chat" or current["runtime"] == "paseo" or body.get("access") is None:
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
        if (job["mode"] != "develop" or job["runtime"] != "isolated" or job["session"] is None
                or job["state"] in _TERMINAL):
            return None                               # Paseo 세션 작업은 파일 범위를 쓰지 않는다(state none)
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

    # ---- Paseo 개발 흐름·응답 요청 ----
    # 흐름 명령은 그 작업 세션이 등록된 흐름(workflow_id)에만 보낸다. 플러그인 거절은 result.ok false로 기록한다.

    def _cmd_flow(self, caller, body):
        def check(job):
            shown, _ = self._flow_now(job["session"])
            require(shown is not None, 409)
            return shown["workflow_id"]

        def act(job, workflow_id):
            payload = dict(body["input"])
            if body["action"] == "begin_development":
                # 시작 선택의 version·requestId는 서버가 채운다. 플러그인은 requestId로 같은 시작을 한 번만 받는다.
                payload = {"id": workflow_id,
                           "choice": dict(payload, version=START_CONTRACT, requestId=body["request_id"])}
            else:
                payload["id"] = workflow_id
            output = self._invoke(FLOW_ACTIONS[body["action"]], payload)
            if output is _REJECTED:
                return {"ok": False, "detail": FLOW_REJECTED}
            output = output if isinstance(output, dict) else {}
            ok = output.get("ok") is True
            return {"ok": ok, "detail": flows.line(output.get("detail")) or (FLOW_DONE if ok else FLOW_REJECTED)}

        return self._mutate(caller, body, "flow", act, extra=dict(action=body.get("action"), input=body.get("input")),
                            check=check, keep=True)

    def _cmd_flow_options(self, caller, body):
        """흐름 선택지(읽기 전용). 흐름이 없으면 409, 연결부·플러그인 실패는 503이다."""
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        authorize(caller, self._live(job) if job else None, "flow_options", body, self._targets())
        shown, _ = self._flow_now(job["session"])
        require(shown is not None, 409)
        if body["what"] == "models":
            output = self._invoke("workflow.models", {"provider": body["provider"]} if "provider" in body else {})
            require(output is not _REJECTED, 503)
            return {"options": flows.models(output)}
        output = self._invoke("workflow.review-options", {"id": shown["workflow_id"]})
        require(output is not _REJECTED, 503)
        return {"options": flows.review_options(output)}

    def _cmd_question(self, caller, body):
        def check(job):
            # 지금 대기 중인 요청인지, 답이 그 요청의 모양에 맞는지 기록 전에 본다.
            pending = flows.questions(self._port("pending_questions", job["session"]))
            found = next((q for q in pending if q["id"] == body["question_id"]), None)
            require(found is not None, 409)
            if "action_id" in body:
                require(body["action_id"] in {a["id"] for a in found["actions"]})
            else:
                require(found["kind"] == "question")
                require(set(body["answers"]) <= {q["question"] for q in found["questions"]})
            return None

        def act(job, _):
            self._port("answer_question", job["session"], body["question_id"], answers=body.get("answers"),
                       action_id=body.get("action_id"))

        return self._mutate(caller, body, "question", act, check=check,
                            extra=dict(question_id=body.get("question_id"), answers=body.get("answers"),
                                       action_id=body.get("action_id")))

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

    @staticmethod
    def _flow_target(managed: dict, checkout: str, branch: str) -> tuple[str | None, list[str]]:
        """플러그인 푸시 준비의 대상을 이 작업의 대상과 맞춘다. (대상 커밋 또는 None, 충돌 코드).

        대상은 정확히 하나(아니면 multiple_targets)이고 그 저장소의 실제 경로가 이 작업 target의 작업 사본이며
        원격·브랜치가 대상 정책과 같아야 한다(아니면 outside_target). 저장소 경로는 비교에만 쓰고 싣지 않는다.
        """
        found = managed["targets"]
        if len(found) != 1:
            return None, ["multiple_targets"]
        target = found[0]
        repository = target["repository"]
        inside = (isinstance(repository, str) and os.path.isabs(repository)
                  and os.path.realpath(repository) == os.path.realpath(checkout)
                  and target["remote"] == REMOTE and target["branch"] == branch
                  and isinstance(target["commit"], str) and re.fullmatch(OBJECT, target["commit"]) is not None)
        return (target["commit"], []) if inside else (None, ["outside_target"])

    def _review(self, job, targets, db, managed=None):
        """정책·충돌·검증을 다시 계산한다. 아무것도 보내지 않는다.

        managed(플러그인 푸시 준비)가 있으면 그 대상 커밋을 검사하고 대상 불일치 코드를 충돌에 더한다.
        """
        checkout, branch, paths = self._target(targets, job["target"])
        extra: list[str] = []
        commit = None
        if managed is not None:
            commit, extra = self._flow_target(managed, checkout, branch)
        if commit is None:
            commit = self.read_head(checkout, branch)
        require(commit is not None, 409)
        base = job["base"] or ""
        conflicts = _call(self.inspect, checkout, branch, job["base"], list(paths), remote=REMOTE,
                          others=self._others(db, job, checkout, targets))
        require(isinstance(conflicts, list) and all(isinstance(c, str) for c in conflicts), 503)
        conflicts = conflicts + extra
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

    def _managed_now(self, job, binding: dict) -> dict:
        """준비 때 묶은 플러그인 푸시가 지금도 그대로(같은 흐름·id·epoch, prepared)인지 본다. 아니면 409."""
        shown, raw = self._flow_now(job["session"])
        require(shown is not None and shown["workflow_id"] == binding["workflow_id"], 409)
        managed = flows.managed(raw.get("managedPush"))
        require(managed is not None and managed["id"] == binding["id"] and managed["epoch"] == binding["epoch"]
                and managed["state"] == "prepared", 409)
        return managed

    def _cmd_prepare_push(self, caller, body):
        with self._lock("job", caller.server_id, body.get("job_id")):
            job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
            targets = self._targets()
            authorize(caller, self._live(job) if job else None, "prepare_push", body, targets)
            managed, binding = None, None
            if job["runtime"] == "paseo":
                # 흐름이 있으면 플러그인의 푸시 준비를 만든다(실행하지 않는다). 없으면 작업 사본의 git 상태로 준비한다.
                shown, _ = self._flow_now(job["session"])
                if shown is not None:
                    output = self._invoke("workflow.push-prepare", {"id": shown["workflow_id"]})
                    require(output is not _REJECTED, 409)     # 푸시 대상이 아직 없는 등 플러그인이 준비를 거절했다
                    managed = flows.managed(output)
                    require(managed is not None, 503)
                    binding = dict(workflow_id=shown["workflow_id"], id=managed["id"], epoch=managed["epoch"])
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                require(current["revision"] == job["revision"] and current["push_state"] is None, 409)
                review = self._review(current, targets, db, managed=managed)
                now = self.clock()
                approval = dict(review, approval_id="apr_" + secrets.token_hex(16), revision=current["revision"],
                                expires=now + APPROVAL_SECONDS, request_id=body["request_id"], managed=binding)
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
            if last.get("managed") and job["push_state"] == "unknown":
                state = self._recheck_flow(last)
            elif target is not None and last.get("commit"):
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

    def _recheck_flow(self, last: dict) -> str:
        """플러그인 푸시 재확인. 같은 푸시(id)의 상태만 믿는다. 플러그인은 requestId로 푸시 기록 id를 받는다
        (managedPush.id와 다르면 거절, 2026-12-15 0.21.1 실측). 읽지 못하면 unknown이다."""
        binding = last["managed"]
        output = None
        try:
            output = self.connector.flow_invoke("workflow.push-recheck", {"id": binding["workflow_id"],
                                                                          "requestId": binding["id"]})
        except Exception:
            output = None
        managed = flows.managed(output)
        if managed is None or managed["id"] != binding["id"]:
            return "unknown"
        state = _RECHECK.get(managed["state"], "unknown")
        if state == "pushed" and [t["commit"] for t in managed["targets"]] != [last["commit"]]:
            return "unknown"
        return state

    def _execute_flow(self, caller, binding: dict, approval: dict) -> bool:
        """동의를 소비한 뒤 플러그인 푸시를 정확히 한 번 실행한다. requestId는 승인에 묶인 플러그인 푸시 기록 id다
        (플러그인은 managedPush.id와 같은 requestId만 받는다). 확인된 pushed(같은 푸시·같은 커밋)만 성공이다.
        실패·거절·응답 유실은 모두 결과 불명(unknown)으로 두고 재확인(workflow.push-recheck)만 받는다."""
        try:
            output = self.connector.flow_invoke("workflow.push-execute", {
                "id": binding["workflow_id"], "requestId": binding["id"],
                "approved": True})
        except Exception:
            return False
        managed = flows.managed(output)
        return (managed is not None and managed["id"] == binding["id"] and managed["state"] == "pushed"
                and [t["commit"] for t in managed["targets"]] == [approval["commit"]])

    def push(self, caller: Caller, body: dict) -> dict:
        """사용자 확인 일회 동의를 소비한 경우에만 pusher(흐름 준비로 만든 승인이면 workflow.push-execute)를
        정확히 한 번 부른다. chat 작업은 판정에서 409다."""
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
                binding = approval.get("managed")
                # 플러그인 푸시 준비로 만든 승인은 그 준비(id·epoch)가 지금도 prepared이고 대상이 같아야 한다.
                managed = self._managed_now(current, binding) if binding else None
                review = self._review(current, targets, db, managed=managed)
                require(review["commit"] == approval["commit"] and review["base"] == approval["base"], 409)
                require(not review["conflicts"] and all(c["passed"] for c in review["checks"]), 409)
                require(review["checks_sha256"] == approval["checks_sha256"], 409)
                change = {k: body[k] for k in ("job_id", "request_id", "approval_id", "target", "remote", "branch",
                                               "commit", "base", "checks_sha256", "revision")}
                require(_call(self.consent, current["developer"], "push", change) is True, 403)
                last = {k: approval[k] for k in ("approval_id", "remote", "branch", "commit", "base")}
                if binding:
                    last["managed"] = binding
                self._update(db, current, approval=None, consumed=current["consumed"] + [approval["approval_id"]],
                             push_state="unknown", last_push=last, conflict=None, revision=current["revision"] + 1)
                checkout, branch, _ = self._target(targets, job["target"])
            with self._guard:
                self._pushing.add(key)
            try:
                if binding:
                    pushed = self._execute_flow(caller, binding, approval)
                else:
                    try:
                        result = self.pusher(dict(job_id=job["job_id"], approval_id=approval["approval_id"],
                                                  target=job["target"], remote=approval["remote"], branch=branch,
                                                  commit=approval["commit"], base=approval["base"],
                                                  checkout=checkout))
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
