"""개발 작업의 유일한 진입점. 작업은 studio_jobs, 삭제한 작업의 생성 키는 studio_deleted_creates에,
묶음 개발실 전송의 지문과 결과는 studio_hub_messages에 둔다.
명령 권한은 policy.authorize가 판정한다.

대화 원문, 실제 저장소 이름·주소, 인증 정보는 저장하지 않는다. 연결부 결과를 확인하지 못하면
자동으로 다시 보내지 않고, 소비된 승인은 어떤 경우에도 다시 실행하지 않는다.
"""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import os
import re
import secrets
import sqlite3
import threading
import time
import uuid
from contextlib import closing, contextmanager, nullcontext
from datetime import datetime, timezone
from functools import partial, wraps
from pathlib import Path
from typing import Callable

from ...errors import ApiError
from ...head.memory_store import MemoryStore
from ...head.types import DevLinks
from ...routing import flight_code
from ..consent import OBJECT
from ..guard import require
from ..paseo import PaseoUnavailable
from ..paseo.connector import HEJO_MESSAGE_PREFIX, LEAD_MESSAGE_PREFIX
from ..paseo.discovery import STATES as READINESS_STATES
from ..paseo.discovery import status as readiness_status
from ..service import matches, trusted
from . import approval as approvals
from . import flow as flows
from . import git, gitwrite, headlink, push_reasons, remote
from . import lead as leads
from . import scope as scopes
from .chat import notice as chat_notice
from .lead_reads import LeadReads
from .policy import (COMMANDS, FLOW_ACTIONS, TAB_LIMIT, TAB_STATES, TARGETS, TEXT_LIMIT, TITLE_LIMIT, Caller,
                     authorize, capabilities, check_shape, images_of)
from .ship import Ship, offered

log = logging.getLogger("hejo_app")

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
# 끝났는데 올라가지 않은 플러그인 푸시의 상태. 실행을 부른 뒤에도 prepared면 플러그인이 받지 못했거나 거절해 시작하지 않은 것이다.
_UNSENT = ("failed", "prepared")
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
# conflict는 이전 판의 열이다. 읽지도 쓰지도 않는다. approval과 consumed의 모양은 approval.py가 정한다.
# notice는 대화 모드 첫 요청 앞 안내 한 줄이다. 재전송 때 같은 본문을 보내려고 생성 때 정한 값을 남긴다.
# scope는 파일 범위 저장 모양(scope.py), applies는 반영 요청 ID → 지문·커밋 기록이다.
# runtime은 develop 작업의 실행 방식(paseo, isolated)이고 chat은 NULL이다. 값이 없는 이전 develop 행은 isolated다.
# 개발팀장 작업(mode lead): lead는 그 작업의 팀장 프로필, proposals는 팀장 제안 목록(내부 값 포함), relays는 팀장 대화로 보낸
# 진행 알림 사건 키, order_digest는 발주 지문(한 번만), seqmap은 합친 타임라인의 원본 키 → 순번표다. 다른 작업은 비어 있다.
# recommendation은 이전 판의 열이다. 읽지도 쓰지도 않는다.
_COLUMNS = (("mode", "TEXT NOT NULL DEFAULT 'develop'"), ("topic_id", "TEXT"), ("notice", "TEXT"),
            ("access", "TEXT NOT NULL DEFAULT 'approve'"), ("scope", "TEXT"),
            ("applies", "TEXT NOT NULL DEFAULT '{}'"), ("runtime", "TEXT"), ("lead", "TEXT"),
            ("proposals", "TEXT NOT NULL DEFAULT '[]'"), ("relays", "TEXT NOT NULL DEFAULT '{}'"), ("order_digest", "TEXT"),
            ("seqmap", "TEXT NOT NULL DEFAULT '{}'"), ("decisions", "TEXT NOT NULL DEFAULT '{}'"),
            ("archived", "INTEGER NOT NULL DEFAULT 0"), ("workspace", "TEXT"),
            ("tabmaps", "TEXT NOT NULL DEFAULT '{}'"), ("head_topic_id", "TEXT"), ("head_origin", "TEXT"),
            ("head_view", "TEXT"), ("head_hold", "TEXT"), ("finished", "INTEGER"), ("endings", "TEXT"), ("landed", "TEXT"))
# last_push는 보내려 한 커밋의 기록이고, landed는 원격에서 확인한 푸시의 기록(_proof의 값)이다. 푸시 완료의 근거는 landed 하나다. 옛 판이
# 남긴 행에는 없고, 감시가 원격을 새로 읽은 뒤 적는다. 다시 열어도 남긴다. 둘의 address_sha256은 보낸 주소와 읽은 주소의 지문이다(주소는
# 적지 않는다). 옛 판의 last_push에는 없고, 이것이 없는 landed는 없는 것과 같다.
# finished는 주기 감시가 적어 둔 끝남(1 끝남, 0 아님, NULL 아직 보지 않음)이고 화면 값에만 쓴다. 다른 일을 막거나 푸는 결정은
# 그 자리에서 새로 읽는다(_quiet). endings는 아직 보내지 못한 끝남 알림 목록이다(_ending). 보내면 지운다.
# head_*는 헤드 주제와의 짝(계약 6절)이다. head_topic_id는 짝인 헤드 주제, head_origin은 헤드의 마지막 개발 쓰기가 답하던 사용자
# 글 id, head_view는 주기 감시가 적는 표시 값(headlink.progress), head_hold는 발주 멈춤 사유 코드(headlink.HOLD_TEXT)다.
# 짝의 규칙은 1:1이고 아래 색인이 저장소에서도 막는다(주제로 찾는 조회가 많아 주제를 앞에 둔다).
_HEAD_INDEX = """CREATE UNIQUE INDEX IF NOT EXISTS studio_jobs_head ON studio_jobs (head_topic_id, server_id)
    WHERE archived=0 AND state<>'cancelled'"""
HEAD_TARGET = "public"         # 헤드와 짝인 작업의 대상(HEJO 저장소). 헤드도 팀장도 바꾸지 못한다
HEAD_CANDIDATES = 30
HEAD_START_WAIT = 120          # 첫 전달의 결과를 모를 때, 뒤늦은 저장을 기다리는 시간(초)
HEAD_START_KEPT = 23 * 3600    # 보낸 쪽 id 기록은 24시간 뒤 지워진다. 이만큼 지난 첫 전달의 '없음'은 믿지 않는다(초)
HEAD_START_LOST = "개발 시작이 전달되지 않았습니다. 다시 시작하세요"
HEAD_IS_LEAD = "이 주제는 개발팀장과의 대화라 헤드의 개발 짝이 될 수 없습니다."
_UNPAIRED = dict(head_topic_id=None, head_view=None, head_hold=None)
# 바뀌면 그 헤드 주제로 notify를 부르는 열(주제 응답의 dev_link를 만드는 값). 보여 준 승인이 바뀌어도 부른다(_head_sees).
_HEAD_WATCHED = ("head_topic_id", "state", "push_state", "archived", "head_hold", "head_view", "topic_id", "title",
                 "finished", "landed")
_JOB_LIFECYCLE = ("revision", "state", "session", "workspace", "archived", "topic_id", "head_origin")
_JOB_OBSERVED = (*_JOB_LIFECYCLE, "head_topic_id")
# archived는 보관 여부(1이면 보관)다. 원본은 소유 작업 공간이 있으면 그 작업 공간, 이전 작업은 세션, 세션이 없으면 이
# 열이고, 조회·주기 처리가 손대기 전에 Paseo에서 읽어 맞춘다(_sync_archive). workspace는 이 작업을 위해 새로 만든 Paseo
# 작업 공간(소유 작업 공간) id이고 이전 작업은 NULL이다(응답에 싣지 않는다). tabmaps는 주 세션이 아닌 탭의 순번표
# {탭(세션) id: seqmap}이다.
# decisions(lead 작업, 사용자 지시 U13): {"ordered_at": 발주 시각(서버 시계 초), "keys": {결정 키: 시각}}. 결정 키는 HEJO가
# 직접 처리한 결정이다. start:{workflow_id}(begin_development), review:{mark}(검토 대기 중 보낸 flow 명령),
# question:{id}(question 명령, 또는 HEJO pause로 끊긴 대기 질문). 이 키가 없는데 풀린 결정은 HEJO 밖에서 풀린 것이다.
# 그것이 사용자의 답·선택이었는지 가리려고 대기 중에 본 것도 남긴다: "calls": {질문 id: {"call": 도구 호출 id, "at": 시각}},
# "reviews": {review:{mark}: {"snap": lead.review_snapshot, "at": 시각}}. "reopened"는 다시 연 횟수(모든 작업, 완료 알림 키). 근거가 확인되면 "Paseo 앱에서 …", 아니면 중립 알림이다.
# "ended"는 다시 연 작업이 그 전에 푸시로 끝냈던 커밋들과, 다시 연 뒤 보내려 했지만 그 대상에 없는 것을 확인한 푸시들 {"count": 적은 때의
# 다시 연 횟수, "commits": [커밋], "absent": [landed와 같은 모양]}(모든 작업, _ended·_absent).
# 끝남 판정과 보고가 쓰는 셋도 여기 있다. "resumed": 다시 움직이는 명령을 받은 시각. "told": 헤드의 마지막 지시 {"origin": 사용자
# 글 id, "id": 팀장에게 보낸 글의 보낸 쪽 id, "at": 시각}. "work": 지금 일을 Paseo에 보낸 때의 짝 {"topic", "origin"} 또는 null.
# "autostart": 헤드가 맡긴 개발을 저절로 시작할 허락(_autostart). head_start로 만든 작업에만 있다. {"change": 헤드가 받은 start,
# "values": 허락한 값}에서 시작해, 보내기 전에 "request": {"request_id", "input", "binding"}을, 끝나면 "end": started(시작함)·user(사용자가 먼저
# 고름)·stopped(시작하지 못함)·unpaired(요청을 적기 전에 짝이 풀림, _lapsed)를 더한다. "notice"는 헤드 주제에 아직 넣지 않은 안내
# 글이고 넣으면 지운다.
# 팀장의 읽기가 쓰는 셋(lead_reads.LeadReads, 계약 10절). "links": 관제실에서 이 개발의 지시로 나간 글의 번호들. 지시가 팀장에게 전달된
# 때 쌓고 덮어쓰지 않는다(_told). "read": 읽은 곳 {"turn": 팀장의 전달 id, "target", "commit": 그 차례에 읽을 커밋, "docs": {자료 번호:
# material.note의 값}, "knowledge": {ref·출처 참조: 같은 모양}, "reached": {자료 번호: {"mark", "end"}} 비우기 전에 닿았던 끝}. "given":
# 팀장의 Hermes 세션에 건넨 기억 {"refs": [ref], "ranges": [[주제, 처음 글, 끝 글]]}. 그 세션을 바꿀 때만 비운다.
# 서버마다 개발팀장 한 명과 요청 지문. 헤드의 닫기 요청은 외부 요청 번호에 없는 /로 구분한다.
_LEAD_SCHEMA = ("""CREATE TABLE IF NOT EXISTS studio_branches (
    branch_id TEXT PRIMARY KEY, server_id TEXT NOT NULL, topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
    head TEXT NOT NULL, lead TEXT NOT NULL, data TEXT NOT NULL)""",
                """CREATE TABLE IF NOT EXISTS studio_leads (
    server_id TEXT PRIMARY KEY, profile TEXT NOT NULL, display_name TEXT, updated_at TEXT NOT NULL)""",
                """CREATE TABLE IF NOT EXISTS studio_lead_requests (
    server_id TEXT NOT NULL, request_id TEXT NOT NULL, digest TEXT NOT NULL, PRIMARY KEY (server_id, request_id))""")
_JSON = (("paths", []), ("approval", None), ("consumed", []), ("last_push", None), ("commands", {}), ("applies", {}),
         ("proposals", []), ("relays", {}), ("seqmap", {}), ("decisions", {}), ("tabmaps", {}), ("head_view", None),
         ("endings", []), ("landed", None))
# 작업을 다시 움직이지 않는 변경 명령. 나머지는(팀장에게 보내는 message 빼고) 모두 끝남을 지운다.
_STILL = ("complete", "cancel", "archive")
ENDING_KEPT = 24 * 3600        # 이보다 오래된 끝남은 알리지 않는다(초)
SYNCING = "작업 사본을 최신으로 맞추는 중입니다. 잠시 뒤 다시 하세요."
# 끝낸 커밋이나 사용자의 직접 완료를 확인할 수 있는 알림 열쇠(_ended).
_ENDED = re.compile(rf"pushed:(?:{OBJECT})|completed:r\d+")
_RELAY_KEEP = 500
_DIRECT_RECENT = 3        # Paseo 앱 직접 지시 알림은 아직 보내지 않은 최근 몇 개만(한꺼번에 몰아 보내지 않는다)
_NOTE_KEEP = 100          # decisions의 질문 호출 짝·검토 대기 사본 보관 수(오래된 것부터 버린다)
# 푸시 감시(_watch_pushes): 한 주기에 흐름을 보는 작업 수, 작업마다 원격을 다시 읽기까지의 시간, 원격 읽기 한도, 읽지 못한 저장소가
# 쉬는 시간, 확인한 기록 없이 끝난 작업을 다시 확인하기까지의 시간(초).
_WATCH_JOBS = 3
_WATCH_EVERY = 60
_WATCH_TIMEOUT = 10.0
_WATCH_REST = 300
_WATCH_AGAIN = 3600


# 세션 생성이 일어나지 않았음이 확실한 연결부 실패 코드(paseo/connector.py PaseoUnavailable.code).
# not_configured·endpoint(설정·주소 없음), auth·unsupported(hello 단계 거절)는 생성 요청 전에 끝난다. rejected는 데몬이
# 요청을 rpc_error·error로 거절했거나(작업 공간 열기·생성 기록 조회·생성 응답의 error 중 outcome_unknown·key_conflict가
# 아닌 것) 그 앞 단계에서 끝난 경우다. timeout·unavailable(연결 끊김·보내기 실패)·outcome_unknown·pending·conflict·
# protocol·not_found는 생성이 일어났을 수 있으므로 불명으로 본다.
_CREATION_NOT_STARTED = frozenset({"not_configured", "endpoint", "auth", "unsupported", "rejected"})


def _creation_failed(exc) -> bool:
    # 연결·인사 단계 실패(phase connect)는 코드와 상관없이 요청을 보내지 않았으므로 생성되지 않은 것이 확실하다.
    return getattr(exc, "code", None) in _CREATION_NOT_STARTED or getattr(exc, "phase", None) == "connect"


def _created(result) -> bool:
    """ensure_workspace_session 결과가 작업 공간과 세션 id를 둘 다 담았는지."""
    return (isinstance(result, dict) and isinstance(result.get("session"), str) and result["session"] != ""
            and isinstance(result.get("workspace"), str) and result["workspace"] != "")


def _capped(found: dict, keep: set, limit: int) -> dict:
    """키 → 시각 표를 limit개 안팎으로 줄인다. keep(지금도 생기는 사건 키 등, 지우면 같은 사건이 다시 알려질 키)은
    지우지 않고, 나머지 중 오래된 것부터 지운다. keep만으로 limit을 넘으면 keep은 모두 남긴다."""
    if len(found) <= limit:
        return found
    kept = {k: v for k, v in found.items() if k in keep}
    others = sorted(((k, v) for k, v in found.items() if k not in keep), key=lambda kv: kv[1] or 0)
    room = max(0, limit - len(kept))
    return dict(kept, **dict(others[len(others) - room:] if room else []))


def _canonical(value) -> bytes:
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def _sha(value) -> str:
    return hashlib.sha256(_canonical(value)).hexdigest()


def _image_marks(body) -> list[list[str]]:
    """같은 request_id 판정용 사진 지문(순서대로 mime과 바이트 sha256). 사진 바이트는 기록에 남기지 않는다."""
    return [[mime, hashlib.sha256(data).hexdigest()] for mime, data in images_of(body)]


def _image_payload(body) -> dict:
    """연결부에 넘길 사진 인자. 사진이 없으면 빈 사전이라 이전 연결부 호출 모양 그대로다."""
    found = images_of(body)
    if not found:
        return {}
    return {"images": [{"mime": mime, "data_base64": base64.b64encode(data).decode("ascii")}
                       for mime, data in found]}


def _iso(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _unavailable() -> ApiError:
    return ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {})


def _held(code: str, **details) -> ApiError:
    """발주가 멈춤 사유로 끝난 503. 사유 코드(headlink.HOLD_TEXT)를 상세 hold에 싣는다."""
    return ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", dict(details, hold=code))


def _stale(reasons=()) -> ApiError:
    """승인을 쓴 뒤 보내지 않고 끝난 409. 검사에서 막혔으면 이유(push_reasons.reasons)를 싣는다."""
    return ApiError(409, "conflict", "승인한 뒤 상태가 바뀌어 푸시하지 않았습니다.", {"reasons": reasons} if reasons else {})


def _head_forbidden(mark: str) -> ApiError:
    """require(…, 403)과 같은 거절에 헤드 도구가 까닭을 가를 표시를 더한 것."""
    return ApiError(403, "forbidden", "개발실 권한이 없습니다.", {"head": mark})


def _head_marked(exc: ApiError, mark: str) -> ApiError:
    """헤드가 부르는 길에서만 쓴다: 기존 상세는 두고 까닭의 표시(head)를 더한다."""
    exc.details = {**(exc.details if isinstance(exc.details, dict) else {}), "head": mark}
    return exc


class _Db(sqlite3.Connection):
    """_txn의 연결. 커밋 뒤 알릴 헤드 주제를 모은다(_update)."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.heads: dict[str, None] = {}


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


def _reading(fn):
    """조회 한 번의 연결부 읽기가 접속 하나를 함께 쓰게 한다(JobService._shared)."""
    @wraps(fn)
    def run(self, *args, **kwargs):
        with self._shared():
            return fn(self, *args, **kwargs)
    return run


class JobService:
    def __init__(self, db_path: Path, *, connector, targets: Callable[[], dict], inspect: Callable[..., list[str]],
                 consent, pusher: Callable[[dict], dict],
                 guest_tool: Callable[[dict], dict], clock: Callable[[], float] = time.time,
                 readiness: Callable[[], dict] | None = None, chat=None, admin=None,
                 library: Callable[[], dict] | None = None, base_sync: Callable[..., str] | None = None,
                 notify: Callable[[str], None] | None = None):
        self.db_path = Path(db_path)
        self.connector = connector
        self._last_models: list[dict] = []
        self._last_readiness = None
        self._catalog_lock = threading.Lock()
        self._catalog_refreshing = False
        self._catalog_next = 0.0
        self._catalog_version = 0
        self.targets = targets
        self.inspect = inspect
        self.consent = consent                        # 기기 서명(DeviceConsent): verify, problem
        self.pusher = pusher
        self.guest_tool = guest_tool
        self.clock = clock
        # 개발 준비 상태(없으면 항상 ready)와 대화 모드 연결(ChatPort, 없으면 대화 모드 생성은 503).
        self._readiness = readiness
        self.chat = chat
        # 직원 관리 연결(개발팀장 지정): display_name(profile) -> str | None(없는 직원), check_lead(profile)(헤드이면 409),
        # set_toolset(profile, name, enabled).
        # library()는 팀장 도구 library op에 싣는 라이브러리·부여 현황(dict)이다. 둘 다 없으면 그 기능만 빠진다.
        self.admin = admin
        self.library = library
        # base_sync(target, busy)는 대상 public 발주 전에 작업 사본을 원격과 맞춘다(basesync.sync). notify(head_topic_id)는
        # 짝인 작업의 표시 값이 바뀐 커밋 뒤에 잠금 밖에서 부른다. 둘 다 없으면 그 일만 빠진다.
        self._base_sync = base_sync
        self._notify = notify
        # 개발 기본값(dev_defaults.DevDefaults). 모델 목록을 이 서비스의 flow_models로 읽으므로 조립부가 만든 뒤에 붙인다. 같은 DB를
        # 다른 연결로 읽으니 _txn 안에서 부르지 않는다. 없으면 팀장이 적은 모델만 쓰고 헤드의 저절로 시작은 503이다.
        self.defaults = None
        self._thread = threading.local()              # 이 스레드가 쥔 잠금 수(depth)와 알릴 헤드 주제(heads)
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
        self._locks: dict[tuple, list] = {}              # 잠금 키 → [Lock, 쓰는 쪽 수](_lock)
        self._pushing: set[tuple[str, str]] = set()      # 승인을 쓴 때부터 판정까지, 푸시를 보내는 중인 작업
        # 발주가 확인하고 맞추는 중인 (서버, 작업 사본). 그동안 같은 사본의 작업은 다시 움직이지 못한다(_moving). 이 잠금은 작업·사본
        # 잠금 뒤에 잡고, 쥔 채로 연결부·대화·다른 잠금을 부르지 않는다.
        self._sync_guard = threading.Lock()
        self._syncing: set[tuple[str, str]] = set()
        self._ticking = threading.Lock()              # 진행 알림 감시(tick)는 한 번에 하나만 돈다
        # 푸시 감시의 기억(메모리에만 둔다). 작업 키 → {read_at: 원격을 읽은 시각, note: 알릴 것(_push_note)}이고 오래 안 본 작업이
        # 앞이다. _resting은 원격을 읽지 못한 작업 사본 → 다시 읽을 시각이고, _unconfirmed는 확인한 기록 없이 끝난 작업 → 다시 볼 시각이다.
        self._watched: dict[tuple[str, str], dict] = {}
        self._resting: dict[str, float] = {}
        self._unconfirmed: dict[tuple[str, str], float] = {}
        self._hub_noted: str | None = None            # 묶음 개발실 목록에서 마지막으로 로그에 적은 까닭
        self.ship = Ship(self)                        # 말로 한 푸시(계약 6절): 헤드 대화에 보여 주기, 요청, 서명
        self.reads = LeadReads(self)                  # 팀장의 읽기(계약 1.9.1절): knowledge, material, 건넨 것의 기록
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._txn() as db:
            db.execute(_SCHEMA)
            db.execute("""CREATE TABLE IF NOT EXISTS studio_deleted_creates (
                server_id TEXT NOT NULL, request_id TEXT NOT NULL, PRIMARY KEY (server_id, request_id))""")
            present = {row["name"] for row in db.execute("PRAGMA table_info(studio_jobs)")}
            for name, kind in _COLUMNS:
                if name not in present:
                    db.execute(f"ALTER TABLE studio_jobs ADD COLUMN {name} {kind}")
            db.execute(_HEAD_INDEX)
            # 새 행은 언제나 runtime을 정해 넣으므로 비어 있는 develop 행은 이 열 이전의 격리 실행 작업이다.
            db.execute("UPDATE studio_jobs SET runtime='isolated' WHERE runtime IS NULL AND mode<>'chat'")
            for statement in _LEAD_SCHEMA:
                db.execute(statement)

    def readiness(self) -> dict:
        """현재 개발 준비 상태. 판정 함수가 실패하면 daemon_stopped로 닫는다."""
        if self._readiness is None:
            return readiness_status("ready")
        try:
            result = _readiness(self._readiness())
        except Exception:
            result = readiness_status("daemon_stopped")
        self._last_readiness = result
        return result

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

    def _with_reason(self, run, *, reading=False):
        """develop 작업이 연결 불가(503)로 실패했고 지금 준비가 안 됐으면 details.reason에 준비 상태를 싣는다."""
        try:
            return run()
        except _ChatUnavailable:
            raise
        except ApiError as exc:
            if exc.status == 503 and exc.code == "studio_unavailable" and not exc.details:
                known = self._last_readiness if reading else self.readiness()
                if known and known["state"] != "ready":
                    state = known["state"]
                    raise ApiError(503, exc.code, exc.message, {"reason": state}) from None
            raise

    # ---- Paseo 개발 흐름 연결 ----

    def _shared(self):
        """이 안의 연결부 읽기가 접속 하나를 함께 쓴다. 겹쳐 열면 바깥 것을 쓰고, 연결부가 지원하지 않으면 그대로다."""
        shared = getattr(self.connector, "shared", None)
        return nullcontext() if shared is None else shared()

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
    def _flow_of(state, session: str | None = None) -> tuple[dict | None, str | None, dict | None]:
        """flow_state 결과 → (계약 flow, flow_note, 이 세션의 원본 흐름). 플러그인이 없으면 안내만 있다."""
        if not isinstance(state, dict):
            return None, None, None
        if state.get("plugin") == "missing":
            return None, flows.FLOW_NOTE, None
        if state.get("plugin") != "running":
            return None, None, None
        raw = state.get("workflow")
        if session is not None and isinstance(raw, dict) and raw.get("planAgentId", session) != session:
            return None, None, None
        shown = flows.view(raw, federation=flows.federation_available(state))
        return shown, None, raw if shown is not None else None

    @staticmethod
    def _flow_read(state, raw: dict | None) -> bool:
        return raw is not None or (isinstance(state, dict) and state.get("plugin") in ("running", "missing")
                                   and "workflow" in state and state["workflow"] is None)

    def _flow_now(self, session) -> tuple[dict | None, dict | None]:
        """명령용 흐름 조회. 연결부를 읽지 못하면 503이다. (계약 flow, 원본 흐름)."""
        state = self._port("flow_state", session)
        require(isinstance(state, dict), 503)
        shown, _, raw = self._flow_of(state, session)
        return shown, raw

    # ---- 저장 ----

    @contextmanager
    def _txn(self):
        db = sqlite3.connect(self.db_path, timeout=30, isolation_level=None, check_same_thread=False, factory=_Db)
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
        self._announce(db.heads)

    @contextmanager
    def _reader(self):
        """읽기 연결. 같은 DB의 쓰기 트랜잭션 안에서 불려도 두 번째 쓰기 잠금을 기다리지 않는다."""
        uri = self.db_path.absolute().as_uri() + "?mode=ro"
        with closing(sqlite3.connect(uri, uri=True, timeout=30)) as db:
            db.row_factory = sqlite3.Row
            yield db

    def _announce(self, heads=()) -> None:
        """커밋된 변화를 그 헤드 주제로 알린다. 이 스레드가 작업 잠금을 쥐고 있으면 모아 두었다가 모두 놓은 뒤 주제마다 한 번
        부른다. 알림 실패는 작업 처리를 막지 않는다."""
        held = self._thread
        held.heads = {**getattr(held, "heads", {}), **dict.fromkeys(heads)}
        if getattr(held, "depth", 0) or not held.heads:
            return
        waiting, held.heads = held.heads, {}
        for head_topic_id in waiting if self._notify is not None else ():
            try:
                self._notify(head_topic_id)
            except Exception:
                pass

    @contextmanager
    def _holding(self):
        self._thread.depth = getattr(self._thread, "depth", 0) + 1
        try:
            yield
        finally:
            self._thread.depth -= 1

    @contextmanager
    def _lock(self, *key):
        """프로세스 안 잠금(작업·생성 요청·팀장 지정별). 키는 모두 문자열이어야 한다(아니면 잠그기 전에 422).
        쓰는 쪽이 없어지면 표에서 지운다(없는 job_id 요청이 표에 영구히 남지 않게)."""
        entry = self._enter(key)
        try:
            with entry[0], self._holding():
                yield
        finally:
            self._leave(key, entry)
            self._announce()

    @contextmanager
    def _try_lock(self, *key):
        """_lock과 같은 잠금을 기다리지 않고 잡아 본다. 잡았으면 True(블록이 끝나면 푼다), 아니면 False."""
        entry = self._enter(key)
        got = entry[0].acquire(blocking=False)
        try:
            with self._holding() if got else nullcontext():
                yield got
        finally:
            if got:
                entry[0].release()
            self._leave(key, entry)
            self._announce()

    def _enter(self, key: tuple) -> list:
        require(all(isinstance(part, str) for part in key))
        with self._guard:
            entry = self._locks.get(key)
            if entry is None:
                entry = self._locks[key] = [threading.Lock(), 0]
            entry[1] += 1
            return entry

    def _leave(self, key: tuple, entry: list) -> None:
        with self._guard:
            entry[1] -= 1
            if entry[1] <= 0 and self._locks.get(key) is entry:
                del self._locks[key]

    @staticmethod
    def _row(db, server_id, *, job_id=None, request_id=None):
        column, value = ("job_id", job_id) if job_id is not None else ("request_id", request_id)
        row = db.execute(f"SELECT * FROM studio_jobs WHERE server_id=? AND {column}=?", (server_id, value)).fetchone()
        if row is None:
            if request_id is not None:
                # 최초 조회와 생성 잠금 안의 재조회 모두에서 삭제된 요청을 차단한다.
                require(db.execute("SELECT 1 FROM studio_deleted_creates WHERE server_id=? AND request_id=?",
                                   (server_id, request_id)).fetchone() is None, 409)
            return None
        job = dict(row)
        for key, empty in _JSON:
            job[key] = json.loads(job[key]) if job[key] else empty
        job["scope"] = dict(scopes.empty(), **json.loads(job["scope"])) if job["scope"] else scopes.empty()
        return job

    def _update(self, db, job, **values):
        if "archived" in values or values.get("state") == "cancelled":
            # 보관·취소하면 헤드 주제와의 짝이 풀리고(보관을 풀어도 돌아오지 않는다) 보내지 못한 알림과 보여 준 푸시 승인을 버린다.
            values = dict(values, endings=None, approval=None, **_UNPAIRED)
        if "head_topic_id" in values and values["head_topic_id"] is None:
            values["decisions"] = self._lapsed(values.get("decisions", job["decisions"]))
        values.setdefault("updated_at", _iso(self.clock()))
        for key in ("paths", "approval", "consumed", "last_push", "commands", "scope", "applies", "proposals", "relays",
                    "seqmap", "decisions", "tabmaps", "head_view", "endings", "landed"):
            if key in values and values[key] is not None:
                values[key] = json.dumps(values[key], sort_keys=True)
        watched = not values.keys().isdisjoint((*_HEAD_WATCHED, "approval", "revision"))
        before = self._head_sees(db, job) if watched else None
        sets = ",".join(f"{k}=?" for k in values)
        db.execute(f"UPDATE studio_jobs SET {sets} WHERE server_id=? AND job_id=?",
                   (*values.values(), job["server_id"], job["job_id"]))
        if before is not None and (after := self._head_sees(db, job)) != before:
            # 짝이 풀리면 풀리기 전의 헤드 주제로 알린다.
            heads = (before["head_topic_id"], after["head_topic_id"])
            db.heads.update(dict.fromkeys(h for h in heads if h is not None))

    def _head_sees(self, db, job) -> dict | None:
        """헤드 주제의 응답을 만드는 값(_HEAD_WATCHED와 보여 준 승인의 번호 offer). 행이 없으면 None이다."""
        row = db.execute(f"SELECT {','.join(_HEAD_WATCHED)},approval,revision FROM studio_jobs WHERE server_id=? AND job_id=?",
                         (job["server_id"], job["job_id"])).fetchone()
        if row is None:
            return None
        record = offered(dict(row, approval=json.loads(row["approval"]) if row["approval"] else None), self.clock())
        return dict({k: row[k] for k in _HEAD_WATCHED}, finished=row["finished"] == 1,      # NULL과 0은 화면이 같다
                    offer=record and record["approval_id"])

    def _by_request(self, server_id, request_id):
        with self._txn() as db:
            return self._row(db, server_id, request_id=request_id)

    def _load(self, caller, job_id):
        with self._txn() as db:
            job = self._row(db, caller.server_id, job_id=job_id)
        require(job is not None, 404)
        return job

    @staticmethod
    def _topic_keys(db, topic_id):
        if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='studio_chat_topics'").fetchone():
            return []
        return [r[0] for r in db.execute("SELECT key FROM studio_chat_topics WHERE topic_id=?", (topic_id,))]

    @staticmethod
    def linked_job(db, topic_id: str) -> tuple[str, str] | None:
        """주제만 먼저 열린 생성 도중이거나 연결 소유자가 불명확하면 일반 삭제로 빠지지 않는다."""
        keys = JobService._topic_keys(db, topic_id)
        if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='studio_jobs'").fetchone():
            rows = db.execute("SELECT server_id, job_id FROM studio_jobs WHERE topic_id=?", (topic_id,)).fetchall()
            if rows:
                require(len(rows) == 1, 409)
                server_id, job_id = rows[0]
                require(keys == [f"{server_id}:{job_id}"], 409)
                return server_id, job_id
        # 시험 과제는 팀장 작업과 별개인 일반 주제다.
        require(not keys or (len(keys) == 1 and re.fullmatch(r".+:job_[^:]+:trial:prop_[^:]+", keys[0])), 409)
        return None

    @staticmethod
    def unlink_trial(db, topic_id: str) -> None:
        keys = JobService._topic_keys(db, topic_id)
        if keys:
            require(JobService.linked_job(db, topic_id) is None, 409)
            db.execute("DELETE FROM studio_chat_topics WHERE topic_id=?", (topic_id,))

    # 아래 다섯은 linked_job처럼 채팅 저장소의 연결로 이벤트 루프 스레드에서 돈다. 작업 행만 읽고 쓰며 _txn·연결부를 쓰지 않는다.

    @staticmethod
    def _columns(db) -> set[str]:
        return {row[1] for row in db.execute("PRAGMA table_info(studio_jobs)")}

    @staticmethod
    def _heads_ready(db) -> bool:
        """표와 head_topic_id 열이 있는지. 개발 작업 서비스를 붙인 적이 없는 DB에는 없다."""
        return "head_topic_id" in JobService._columns(db)

    @staticmethod
    def _head_views(db, where: str, params=(), more=()) -> list[dict]:
        present = JobService._columns(db)
        if "head_topic_id" not in present:
            return []
        columns = ("job_id", "topic_id", "title", "lead", "state", "push_state", "archived", "head_view", "head_hold",
                   "head_topic_id", "finished", "last_push", "landed", *more)
        # 업데이트 직후 개발 작업 서비스가 붙기 전에는 finished·landed 열이 아직 없다.
        picked = ",".join(c if c in present else "NULL" for c in columns)
        # 조건은 짝 색인(_HEAD_INDEX)과 같아야 색인으로 찾는다.
        rows = [dict(zip(columns, row)) for row in db.execute(
            f"SELECT {picked} FROM studio_jobs WHERE {where} AND archived=0 AND state<>'cancelled'", params)]
        return [dict(row, **shown) for row in rows if (shown := headlink.view(row)) is not None]

    @staticmethod
    def head_view(db, head_topic_id: str, *more: str) -> dict | None:
        """이 헤드 주제와 짝인 작업의 화면 값. 짝이 없거나 화면에 보이지 않는 작업(headlink.view)이면 None. more는 함께 읽을 열이다."""
        found = JobService._head_views(db, "head_topic_id=?", (head_topic_id,), more)
        return {k: found[0][k] for k in ("job_id", "topic_id", "title", "lead", "attention", "stage", "status",
                                         "hold", *more)} if found else None

    @staticmethod
    def _has_topics(db) -> bool:
        return db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='topics'").fetchone() is not None

    @staticmethod
    def _head_pairs(db) -> list[dict]:
        """화면에 보이는 짝 전부. 팀장 대화 주제가 지워진 짝은 주제 응답에 보이지 않으므로(dev_link가 null) 뺀다."""
        where = "head_topic_id IS NOT NULL"
        if JobService._has_topics(db):
            where += " AND EXISTS (SELECT 1 FROM topics WHERE topics.id=studio_jobs.topic_id)"
        return JobService._head_views(db, where)

    @staticmethod
    def head_waits(db) -> list[str]:
        """짝인 작업이 사용자 결정을 기다리는 헤드 주제들."""
        return [row["head_topic_id"] for row in JobService._head_pairs(db) if row["attention"] is not None]

    @staticmethod
    def head_live(db) -> set[str]:
        """반영 전인 짝이 보이는 헤드 주제들(주제 목록의 ACTIVE 판정)."""
        return {row["head_topic_id"] for row in JobService._head_pairs(db) if row["status"] != "departed"}

    @staticmethod
    def _lapsed(decisions: dict) -> dict:
        """짝이 풀린 작업의 decisions. 아직 요청을 적지 않은 자동 시작 허락은 끝난다(사용자가 카드로 시작한다). 적은 요청은 결과를
        끝까지 확인하므로 둔다. 짝을 푸는 두 자리(_update, 채팅 저장소의 연결로 도는 _unpair_topics)가 부르고, _pair는 이전 판이 짝만
        푼 행에 부른다."""
        found = decisions.get("autostart")
        if found is None or "request" in found or "end" in found:
            return decisions
        return dict(decisions, autostart=dict(found, end="unpaired"))

    @staticmethod
    def _unpair_topics(db, where: str, params) -> None:
        if not JobService._heads_ready(db):
            return
        sets = ",".join(f"{k}=NULL" for k in _UNPAIRED)
        for server_id, job_id, stored in db.execute(
                f"SELECT server_id, job_id, decisions FROM studio_jobs WHERE {where}", params).fetchall():
            decisions = JobService._lapsed(json.loads(stored) if stored else {})
            db.execute(f"UPDATE studio_jobs SET {sets},decisions=? WHERE server_id=? AND job_id=?",
                       (json.dumps(decisions, sort_keys=True), server_id, job_id))

    @staticmethod
    def unlink_head(db, head_topic_id: str) -> None:
        """헤드 주제를 지우는 트랜잭션 안에서 짝을 푼다. 작업과 팀장 대화는 남는다."""
        JobService._unpair_topics(db, "head_topic_id=?", (head_topic_id,))

    @staticmethod
    def unlink_head_project(db, project_id: str) -> list[str]:
        """프로젝트를 지우는 트랜잭션 안에서, 주제가 지워지기 전에 헤드 주제나 팀장 대화 주제가 그 프로젝트에 있는 짝을 모두 푼다.
        남는(그 프로젝트 밖의) 헤드 주제들을 돌려준다. 부르는 쪽이 커밋 뒤 그 주제들의 갱신을 알린다."""
        if not (JobService._has_topics(db) and JobService._heads_ready(db)):
            return []
        inside = "IN (SELECT id FROM topics WHERE project_id=?)"
        left = [row[0] for row in db.execute(
            f"SELECT DISTINCT head_topic_id FROM studio_jobs WHERE topic_id {inside} AND head_topic_id NOT {inside}",
            (project_id, project_id))]
        JobService._unpair_topics(db, f"head_topic_id {inside} OR (head_topic_id IS NOT NULL AND topic_id {inside})",
                                  (project_id, project_id))
        return left

    def _check_delete_snapshot(self, session, snapshot=None):
        snap = snapshot if snapshot is not None else self._port("snapshot", session)
        require(isinstance(snap, dict) and snap.get("exists") is True
                and snap.get("status") in ("idle", "error", "closed") and snap.get("compacting") is False, 409)

    def _check_delete(self, job, *, display=False):
        """삭제 명령은 표시용 대체값이나 보관 여부에 기대지 않고 원본 상태를 다시 읽는다."""
        require(job["started"] and job["push_state"] in (None, "pushed")
                and (job["server_id"], job["job_id"]) not in self._pushing, 409)
        require(job["state"] in ("waiting", "paused", "completed", "cancelled", "failed") if display
                else job["state"] in ("active", "paused", "completed", "cancelled"), 409)
        require(all(item["status"] == "done" for item in job["commands"].values()), 409)
        mode, session = job["mode"], job["session"]
        require(mode in ("chat", "develop", "lead") and bool(job["topic_id"]) == (mode != "develop"), 409)
        if job["topic_id"] and (not display or job["archived"] or session or job["state"] in _TERMINAL):
            require(self._chat("busy", job["topic_id"]) is False, 409)
        if not session:
            require(mode in ("chat", "lead") and not job["order_digest"] and not job["workspace"], 409)
            return
        require(mode != "chat" and job["runtime"] in ("paseo", "isolated"), 409)
        self._check_delete_snapshot(session, job.get("snapshot") if display else None)
        if job["workspace"]:
            # 탭 표시 한도 밖과 보관한 탭도 실행·응답 대기 상태를 확인한다.
            tabs = self._all_tabs(job) if display else self._port("tabs", job["workspace"], include_archived=True)
            require(isinstance(tabs, list), 503)
            require(all(isinstance(t, dict) and t.get("id") and t.get("state") in ("waiting", "failed", "closed")
                        and type(t.get("pending")) is int and t["pending"] == 0 for t in tabs), 409)
            require(any(t["id"] == session for t in tabs), 409)
            if not display:
                # 탭 목록에는 압축 진행 여부가 없다. 삭제할 때만 개별 상태를 확인한다.
                for tab in tabs:
                    if tab["id"] != session:
                        self._check_delete_snapshot(tab["id"])
        if not display:
            require(self._port("pending_questions", session) == [], 409)
            if job["runtime"] == "paseo":
                state = self._port("flow_state", session)
                require(isinstance(state, dict) and state.get("plugin") in ("running", "missing"), 503)
                raw = state.get("workflow")
                require(raw is None or flows.view(raw) is not None, 409)
                self._check_flow_delete(raw)
        elif job["runtime"] == "paseo" and not job["archived"] and job["state"] not in _TERMINAL:
            require(all(job["read_ok"].values()), 409)
            self._check_flow_delete(job["flow_raw"])

    @staticmethod
    def _check_flow_delete(raw):
        if raw:
            # 계획 세션이 멈춰 있어도 구현·검토 담당은 따로 실행 중일 수 있다.
            require(not raw.get("heldApproval") and raw.get("status") in ("active", "paused", "completed", "error"), 409)
            require(not leads.review_pending(flows.view(raw)), 409)
            if raw["status"] == "active":
                require(raw.get("phase") == "plan", 409)
                review = raw.get("planReview")
                require(review is None or isinstance(review, dict) and review.get("stage") != "reviewing", 409)
            require(raw.get("managedPush") is None or flows.push_state(raw) in (*_UNSENT, "pushed"), 409)

    def _offer_delete(self, view, questions=()):
        if questions:
            return False
        try:
            self._check_delete(view, display=True)
        except ApiError:
            return False
        return True

    @contextmanager
    def delete_guard(self, caller, *, job_id, revision, request_id):
        """일반 삭제도 생성 요청 → 작업 순으로 잠근다. 루프에 넘기기 전에 별도 DB 연결은 닫는다."""
        require(isinstance(caller, Caller), 403)
        job = self._load(caller, job_id)
        with self._lock("create", caller.server_id, job["request_id"]), \
                self._try_lock("job", caller.server_id, job_id) as acquired:
            require(acquired, 409)
            current = self._load(caller, job_id)
            require(current["request_id"] == job["request_id"], 409)
            body = dict(command="delete", job_id=job_id, request_id=request_id,
                        revision=current["revision"] if revision is None else revision)
            authorize(caller, current, "delete", body, self._targets(), check_delete=self._check_delete)
            yield current
            self._watched.pop((caller.server_id, job_id), None)

    def delete_in_transaction(self, db, guard):
        """일반 주제와 같은 쓰기 트랜잭션. 외부 호출 없이 잠금 아래 확인했던 실제 행과 다시 대조한다."""
        server_id, job_id = guard["server_id"], guard["job_id"]
        current = self._row(db, server_id, job_id=job_id)
        require(current == guard and (server_id, job_id) not in self._pushing, 409)
        if current["topic_id"] is not None:
            require(self.linked_job(db, current["topic_id"]) == (server_id, job_id), 409)
            db.execute("DELETE FROM studio_chat_topics WHERE key=? AND topic_id=?",
                       (f"{server_id}:{job_id}", current["topic_id"]))
        elif db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='studio_chat_topics'").fetchone():
            # 개발 세션 단독 작업에 중간에 연결이 생겨도 한쪽만 지우지 않는다.
            require(not db.execute("SELECT 1 FROM studio_chat_topics WHERE key=?",
                                   (f"{server_id}:{job_id}",)).fetchone(), 409)
        db.execute("INSERT INTO studio_deleted_creates(server_id, request_id) VALUES (?, ?)",
                   (server_id, current["request_id"]))
        db.execute("DELETE FROM studio_jobs WHERE server_id=? AND job_id=?", (server_id, job_id))

    def _cmd_delete(self, caller, body):
        # 일반 주제 입구 전용인 revision=None을 명령 본문으로 허용하지 않는다.
        check_shape("delete", body)
        with self.delete_guard(caller, job_id=body["job_id"], revision=body["revision"],
                               request_id=body["request_id"]) as guard:
            return self._chat("commit_delete", guard)

    # ---- 표시 ----

    def _catalog(self) -> list[dict]:
        """명령 검사용. 표시용 값이 있어도 직접 확인하고, 실패하면 명령을 막는다."""
        try:
            models = _models(self.connector.catalog())
        except Exception:
            return []
        with self._catalog_lock:
            self._catalog_version += 1
            self._last_models = models
            self._catalog_next = time.monotonic() + 10
        return models

    def _display_catalog(self):
        """표시는 최근 확인값만 쓴다. 준비 확인도 모델 요청을 하므로 조회 스레드에서는 부르지 않는다."""
        readiness = self._last_readiness
        if self._readiness is None:
            readiness = readiness_status("ready")
        elif readiness is None:
            known = getattr(self.connector, "known_catalog", None)
            if known:
                readiness, _ = known()
        with self._catalog_lock:
            if not self._catalog_refreshing and time.monotonic() >= self._catalog_next:
                self._catalog_refreshing = True
                try:
                    threading.Thread(target=self._refresh_catalog, args=(self._catalog_version,),
                                     name="studio-models", daemon=True).start()
                except RuntimeError:
                    self._catalog_refreshing = False
            return readiness, self._last_models

    def _refresh_catalog(self, version):
        try:
            ready = self.readiness()
            if ready["state"] != "ready":
                return
            # 실제 연결부는 준비 검사 때 이미 읽은 모델을 재사용한다.
            known = getattr(self.connector, "known_catalog", None)
            state, saved = known() if known else (None, [])
            models = _models(saved if state is not None else self.connector.catalog())
            with self._catalog_lock:
                # 갱신 중 명령이 더 최근에 확인한 값을 옛 응답으로 덮지 않는다.
                if version == self._catalog_version:
                    self._last_models = models
        except Exception:
            pass  # 일시적인 조회 실패는 직전 표시값을 지우지 않는다.
        finally:
            with self._catalog_lock:
                self._catalog_next = time.monotonic() + 10
                self._catalog_refreshing = False

    def _live(self, job: dict) -> dict:
        """저장 행에 연결부의 현재 상태를 더한다. 연결부를 읽지 못하면 unknown이다. 연결부가 세션이 없다고 답했으면 unknown이면서
        gone이 참이다."""
        view = dict(job, pushing=(job["server_id"], job["job_id"]) in self._pushing, snapshot=None, gone=False)
        if job.get("archived"):
            # 보관된 작업은 표시 상태만 정한다. 삭제 가능 여부는 _check_delete가 별도로 확인한다.
            view["state"] = job["state"] if job["state"] in (*_TERMINAL, "paused") else "waiting"
            return view
        if job["mode"] == "chat":
            return self._live_chat(view)
        if job["state"] in _TERMINAL or job["state"] == "paused":
            return view
        if job["session"] is None:
            if job["mode"] == "lead":
                return self._live_chat(view)          # 발주 전 팀장 작업은 팀장 대화 상태다
            view["state"] = "queued"
            return view
        try:
            snap = self.connector.snapshot(job["session"])
        except Exception:
            snap = None
        if not isinstance(snap, dict) or not snap.get("exists"):
            view["state"] = "unknown"
            view["gone"] = isinstance(snap, dict) and snap.get("exists") is False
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
        """view → 계약 job. 읽은 사정과 끝남 판정은 view에 남는다(_observe). finished는 작업이 끝났을 때만, pushed는 푸시 완료를
        확인했을 때만 싣는다."""
        shown, note, raw, questions = self._observe(view)
        archived = bool(view.get("archived"))
        if view["mode"] == "chat":
            # 대화 모드는 개발 세션 정보가 없다. 모델·추론은 직원의 기본 설정을 쓴다.
            return dict(
                job_id=view["job_id"], request_id=view["request_id"], revision=view["revision"],
                developer=view["developer"], beneficiary=view["beneficiary"], target=view["target"],
                title=view["title"], preview=view["preview"], state=view["state"],
                busy=view["state"] == "running" and not archived, completed=view["state"] == "completed",
                capabilities=capabilities(dict(view, deletable=self._offer_delete(view))),
                model=None, reasoning=None, models=[], usage=None,
                session=None, workflow=None, mode="chat", topic_id=view["topic_id"],
                access="approve", scope=scopes.view(None), runtime=None, flow=None, flow_note=None, questions=[],
                lead=None, attention=None, proposals=[], archived=archived, tabs=[],
                updated_at=view["updated_at"])
        snap = view.get("snapshot") or {}
        runtime = view.get("runtime") or "isolated"
        # 보관된 작업은 화면에 흐름·대기 요청·탭을 싣지 않는다. 삭제 검사는 별도다.
        workflow = shown["workflow_id"] if shown is not None else None
        if runtime != "paseo" and self._watchable(view):
            try:
                found = self.connector.workflow(view["session"])
            except Exception:
                found = None
            if isinstance(found, dict) and isinstance(found.get("id"), str):
                workflow = found["id"]
        model = snap.get("model") if isinstance(snap.get("model"), str) else view["model"]
        reasoning = snap.get("reasoning") if isinstance(snap.get("reasoning"), str) else view["reasoning"]
        tabs = [] if archived else self._tabs(view, len(questions))
        offered = capabilities(dict(view, runtime=runtime, flow=shown, questions=questions, tabs=tabs,
                                    deletable=self._offer_delete(view, questions)))
        offered = [c for c in offered if c != "compact" or self._compactable()]
        lead = view["mode"] == "lead"
        if archived:
            busy = False
        elif lead:
            busy = view["state"] in ("queued", "running")   # 발주 전에는 팀장이 답하는 중인지다
        else:
            busy = view["state"] in ("queued", "running") and view["session"] is not None
        # 어느 탭이든 대기 요청이 있으면 attention은 question이다(우선순위는 기존 그대로). questions는 주 세션 것이다.
        asking = questions or [t for t in tabs if t["pending"] > 0]
        attention = None
        if runtime == "paseo" and not archived:
            attention = leads.attention(shown, raw, asking, view["state"], offered)
        result = dict(
            job_id=view["job_id"], request_id=view["request_id"], revision=view["revision"],
            developer=view["developer"], beneficiary=view["beneficiary"], target=view["target"],
            title=view["title"], preview=view["preview"], state=view["state"],
            busy=busy, completed=view["state"] == "completed", capabilities=offered,
            model=model, reasoning=reasoning, models=models, usage=_usage(snap.get("usage")),
            session=view["session"], workflow=workflow,
            mode="lead" if lead else "develop", topic_id=view["topic_id"] if lead else None,
            access=view["access"] if view["access"] in ("approve", "auto") else "approve",
            scope=scopes.view(view["scope"]), runtime=runtime, flow=shown, flow_note=note, questions=questions,
            lead=self._job_lead(view) if lead else None,
            attention=attention, proposals=[leads.proposal_view(p) for p in view.get("proposals") or []],
            archived=archived, tabs=[{k: t[k] for k in ("id", "title", "main", "state", "pending")} for t in tabs],
            updated_at=view["updated_at"])
        if view["over"] == "yes":
            result["finished"] = True
        if self._confirmed(view, raw):
            result["pushed"] = True
        return result

    def _confirmed(self, view: dict, raw: dict | None) -> bool:
        """작업의 최종 커밋이 원격에 있는 것을 확인했는지(계약 6절 **푸시 완료**). 화면이 푸시 완료를 말하는 근거는 이것 하나다.
        보내려 한 기록(last_push)과 흐름이 올렸다고 보고한 것(progress, managedPush)은 보지 않는다. 다시 연 작업은 흐름이 보고하는 대상이
        이 작업의 대상이고 확인한 기록(landed)과 저장소·원격과 그 지금 주소·브랜치·커밋까지 같은 동안만 참이다."""
        if headlink.landed(view):
            return True
        found, kept = leads.push_targets(raw), view["landed"] or {}
        if (kept.get("address_sha256") is None or view["push_state"] is not None or not found
                or kept in self._absent(view)):       # 다시 보내려다 같은 대상에 없음을 확인했다
            return False
        try:
            checkout, branch, _ = self._target(self._targets(), view["target"])
        except ApiError:
            return False                               # 대상 정책이 없으면 어느 저장소인지 알 수 없다
        commit, _ = self._flow_target(found, checkout, branch)
        at = dict(checkout=checkout, branch=branch, commit=commit, address=None)
        # 주소는 git을 돌려야 알고 목록은 자주 불리므로 나머지가 모두 같을 때만 읽는다.
        return (self._proof(view, at) == dict(kept, address_sha256=None)
                and remote.fingerprint(self._address(view, checkout)) == kept["address_sha256"])

    @staticmethod
    def _proof(job: dict, at: dict) -> dict:
        """원격에서 확인한 푸시의 기록(landed 열). 저장소는 _flow_target이 견주는 작업 사본의 실제 경로이고, 경로 대신 지문을 남긴다.
        원격은 이름과 실제로 읽은 주소(at["address"])의 지문을 남긴다. 이름은 그대로인데 다른 저장소를 가리킬 수 있기 때문이다."""
        return dict(target=job["target"], repository=_sha(os.path.realpath(at["checkout"])), remote=remote.REMOTE,
                    address_sha256=remote.fingerprint(at["address"]), branch=at["branch"], commit=at["commit"])

    @staticmethod
    def _address(job: dict, checkout: str) -> str | None:
        """이 작업의 푸시를 확인할 원격 주소(메모리에만 둔다): origin이 지금 가리키는 곳. HEJO가 보낸 푸시의 결과는 보낸 그 주소에서만
        알 수 있으므로, 보낸 주소의 지문(last_push)과 다르면 None이다. 지문을 적지 않던 옛 판의 푸시는 지금 주소에서 새로 확인한다."""
        address = remote.source(checkout)
        sent = (job["last_push"] or {}).get("address_sha256") if job["push_state"] is not None else None
        return address if sent in (None, remote.fingerprint(address)) else None

    @staticmethod
    def _there(at: dict, **limits) -> bool | None:
        """그 커밋이 원격 대상 브랜치에 있는지. 푸시를 확인하려고 원격을 읽는 길은 이것 하나다. 이름이 아니라 at["address"]를 읽으므로
        _proof가 남기는 주소가 곧 읽은 주소다. 확인할 주소를 모르면 읽지 않고 None이다."""
        if at["address"] is None:
            return None
        return remote.contains(at["checkout"], at["branch"], at["commit"], address=at["address"], **limits)

    # ---- 끝남(계약 6절 **끝남**) ----
    # 두 가지를 가른다. view["ending"]은 Paseo의 일이 끝났는지이고 알림·발주·푸시 준비가 쓴다. view["over"]는 작업이 끝났는지이고
    # (헤드의 마지막 지시에 대한 팀장의 답까지 끝나야 한다) 화면·dev_list·짝 교체가 쓴다. 값은 yes, no, unknown이다.

    @staticmethod
    def _watchable(view: dict) -> bool:
        """개발 세션이 있고 흐름·대기 요청을 읽을 작업인지. 보관됐거나 완료·취소된 작업은 읽지 않는다."""
        return bool(view["session"]) and view["state"] not in _TERMINAL and not view.get("archived")

    def _observe(self, view: dict) -> tuple[dict | None, str | None, dict | None, list]:
        """이 세션의 흐름과 대기 요청을 읽는다: (계약 flow, 안내, 원본 흐름, 대기 질문). 읽지 못하면 null·빈 목록이다(다음 조회 때
        다시 읽는다).

        view["read_ok"]에 흐름·대기 요청을 실제로 읽었는지({"flow": bool, "questions": bool})를, view["flow_raw"]에 이 세션의
        원본 흐름(경로 값 포함, 바깥에 내보내지 않는다)을 남긴다(진행 알림 판정용). lead 작업이면 끝남도 판정한다."""
        view.update(read_ok={"flow": False, "questions": False}, flow_raw=None, question_calls={}, ending="no",
                    over="no", answer=None)
        shown, note, raw, questions = None, None, None, []
        if view["mode"] == "chat" or view["runtime"] != "paseo" or not self._watchable(view):
            return shown, note, raw, questions
        try:
            state = self.connector.flow_state(view["session"])
            shown, note, raw = self._flow_of(state, view["session"])
            view["read_ok"]["flow"] = self._flow_read(state, raw)
            view["flow_raw"] = raw
        except Exception:
            shown, note = None, None
        try:
            pending = self.connector.pending_questions(view["session"])
            # 내부용 도구 호출 id(연결부의 tool_use_id)는 판별에만 쓰고 계약 questions에는 싣지 않는다.
            view["question_calls"] = {
                q["id"]: q["tool_use_id"] for q in pending if isinstance(q, dict) and isinstance(q.get("id"), str)
                and isinstance(q.get("tool_use_id"), str) and q["tool_use_id"]} if isinstance(pending, list) else {}
            questions = flows.questions(pending)
            view["read_ok"]["questions"] = isinstance(pending, list) and len(questions) == len(pending)
        except Exception:
            questions = []
        if view["mode"] == "lead":
            self._judge(view, shown, raw, questions)
        return shown, note, raw, questions

    def _judge(self, view: dict, flow, raw, questions: list) -> None:
        read_ok = view["read_ok"]
        facts = dict(flow=(flow or {}) if read_ok["flow"] else None, questions=questions if read_ok["questions"] else None,
                     state=view["state"], targets=leads.push_targets(raw), push_state=view["push_state"],
                     session=view["session"], tabs=None, answer=None, resumed=view["decisions"].get("resumed"),
                     now=self.clock())
        if leads.at_rest(facts):
            # 기록을 먼저 읽는다: 그 사이 다시 돌기 시작했으면 뒤에 읽는 탭 상태에 드러난다.
            facts["answer"] = view["answer"] = self._answer(view)
            facts["tabs"] = self._all_tabs(view)
        view["ending"] = leads.ending(facts)
        view["over"] = self._over(view)

    def _over(self, view: dict) -> str:
        """일이 끝났고 헤드의 마지막 지시(told)에 대한 팀장의 답도 끝났는지. 팀장이 다른 글에 답하는 것은 상관없다."""
        told = view["decisions"].get("told") or {}
        if view["ending"] == "no" or told.get("id") is None:
            return view["ending"]
        try:
            waiting = self.chat.delivery_open(view["topic_id"], told["id"])
        except Exception:
            return "unknown"
        if waiting is None:                            # 글이 아직 저장되지 않았을 수 있다
            waiting = self.clock() - told["at"] < leads.SETTLE_SECONDS
        return "no" if waiting else view["ending"]

    def _items(self, view: dict) -> list:
        """주 세션 기록. 한 조회에서 한 번만 읽는다. 읽지 못했으면 503이다."""
        if "items" not in view:
            try:
                found = self.connector.timeline(view["session"])
            except Exception:
                found = None
            view["items"] = found if isinstance(found, list) else None
        require(view["items"] is not None, 503)
        return view["items"]

    def _answer(self, view: dict) -> dict | None:
        """주 세션의 마지막 답(lead.last_answer). 기록을 읽지 못하면 None이다."""
        try:
            return leads.last_answer(flows.timeline_keyed(self._items(view), SUMMARY, preserve_time=True))
        except Exception:
            return None

    def _last_report(self, view: dict) -> dict | None:
        """주 세션의 마지막 보고(flow.report의 카드 값). 보고가 없으면 None이고, 기록을 읽지 못하면 503이다."""
        cards = [item["card"]["data"] for item in flows.timeline(self._items(view), SUMMARY)
                 if item["kind"] == "card" and item["card"]["kind"] == "report"]
        return cards[-1] if cards else None

    def _all_tabs(self, view: dict) -> list | None:
        """작업 공간의 탭 전체(표시 한도 밖과 보관한 탭 포함). 한 조회에서 한 번만 읽는다. 읽지 못하거나 불완전하면 None이다.
        작업 공간이 없는 이전 작업은 주 세션만 본다."""
        if not view["workspace"]:
            return [dict(id=view["session"], state=view["state"], pending=0)]
        if "all_tabs" not in view:
            try:
                found = self.connector.tabs(view["workspace"], include_archived=True)
            except Exception:
                found = None
            complete = isinstance(found, list) and all(
                isinstance(tab, dict) and isinstance(tab.get("id"), str) and tab["id"]
                and tab.get("state") in ("waiting", "queued", "running", "failed", "closed")
                and type(tab.get("pending")) is int and tab["pending"] >= 0 for tab in found)
            ids = {tab["id"] for tab in found} if complete else set()
            view["all_tabs"] = found if view["session"] in ids and len(ids) == len(found) else None
        return view["all_tabs"]

    @_reading
    def _look(self, job: dict) -> dict:
        """끝났는지를 저장값과 상관없이 지금 새로 읽은 화면 사전."""
        view = self._live(job)
        self._observe(view)
        return view

    def _quiet(self, job: dict) -> bool:
        """지금 새로 읽어 그 작업의 일이 끝났는지. 아니거나 모르면 거짓이다."""
        return job["mode"] == "lead" and job["session"] is not None and self._look(job)["ending"] == "yes"

    @staticmethod
    def _unmoved(row: dict, seen: dict, *keys, told: bool = False) -> bool:
        """읽을 때 본 행(seen) 뒤로 작업이 다시 움직이지 않았는지: 재개 표시와 keys 열, told면 헤드의 마지막 지시까지 같다."""
        marks = ("resumed", "told") if told else ("resumed",)
        return (all(row[k] == seen[k] for k in keys)
                and all(row["decisions"].get(k) == seen["decisions"].get(k) for k in marks))

    @staticmethod
    def _work(job: dict) -> dict | None:
        """지금 일을 맡긴 짝. 헤드와 짝이 아니면 None."""
        return None if job["head_topic_id"] is None else {"topic": job["head_topic_id"], "origin": job["head_origin"]}

    def _adopted(self, job: dict) -> dict:
        """decisions. 끝남을 적기 전부터 있던 행(finished NULL)은 지금 짝을 일의 출처로 삼는다."""
        decisions = dict(job["decisions"])
        if job["finished"] is None and "told" not in decisions:
            decisions["told"] = {"origin": job["head_origin"], "id": None, "at": None}
            decisions.setdefault("work", self._work(job))
        return decisions

    def _resumed(self, job: dict, **marks) -> dict:
        """다시 움직이는 명령이 바깥 호출 전에 적을 값. 명령이 실패해도 되돌리지 않는다."""
        return dict(finished=0, decisions=dict(self._adopted(job), resumed=self.clock(), **marks))

    @staticmethod
    def _restored(decisions: dict, before: dict, *keys) -> dict:
        """decisions의 keys만 before의 값으로 되돌린 것."""
        return dict({k: v for k, v in decisions.items() if k not in keys}, **{k: before[k] for k in keys if k in before})

    @contextmanager
    def _moving(self, job: dict):
        """작업을 다시 움직이는 기록은 이 안에서 커밋한다. 발주가 같은 사본을 확인하고 맞추는 중이면 409다. 여기서 먼저 커밋했으면
        뒤에 온 발주가 그 기록을 보고 사본을 바꾸지 않는다."""
        checkout = _attr(self._targets().get(job["target"]), "checkout")
        with self._sync_guard:
            if (job["server_id"], checkout) in self._syncing:
                raise ApiError(409, "conflict", SYNCING, {})
            yield

    # ---- 끝남 알림(계약 6절 **끝남 알림**) ----

    def _ending(self, job: dict, kind: str, key: str, detail: str | None = None) -> dict:
        """보낼 끝남 하나. 보고가 붙을 곳은 그 일을 Paseo에 보낸 때의 짝이다. 그 짝이 풀렸거나, 헤드의 마지막 지시가 기록과 다르면
        (이전 판 코드가 도는 사이의 지시) 출처를 믿을 수 없으므로 팀장에게만 알린다."""
        decisions = self._adopted(job)
        work, told = decisions.get("work") or {}, decisions.get("told") or {}
        if work.get("topic") != job["head_topic_id"] or told.get("origin") != job["head_origin"]:
            work = {}
        return dict(key=key, kind=kind, session=job["session"], head_topic_id=work.get("topic"),
                    head_message_id=work.get("origin"), detail=detail, at=self.clock(), tried_at=None)

    @staticmethod
    def _known(job: dict, key: str) -> bool:
        """이미 보냈거나 보내려고 적어 둔 사건인지."""
        return key in job["relays"] or any(e["key"] == key for e in job["endings"])

    @staticmethod
    def _finish_key(view: dict) -> str | None:
        """방금 읽은 끝남의 사건 키. 끝나지 않았거나 모르면 None."""
        return f"finished:{view['session']}:{view['answer']['key']}" if view["ending"] == "yes" else None

    def _finish(self, job: dict, view: dict) -> dict | None:
        """방금 읽은 끝남 가운데 아직 적지 않은 것 {key, at, detail}. 없으면 None."""
        key = self._finish_key(view)
        if key is None or self._known(job, key):
            return None
        return dict(key=key, at=view["answer"]["at"],
                    detail=flows.safe(self._clean(job, view["answer"]["text"]), leads.RELAY_DETAIL))

    def _finish_values(self, job: dict, finish: dict | None) -> dict:
        """끝남을 적을 값(부르는 쪽의 트랜잭션 안의 행으로 부른다). 처음 보는 행과 하루가 지난 답은 알리지 않고 보낸 것으로만 남긴다."""
        if finish is None or self._known(job, finish["key"]):
            return {}
        if job["finished"] is None or (finish["at"] is not None and self.clock() - finish["at"] > ENDING_KEPT):
            return dict(relays=dict(job["relays"], **{finish["key"]: self.clock()}))
        return dict(endings=job["endings"] + [self._ending(job, "finished", finish["key"], finish["detail"])])

    def _landed(self, db, job: dict, commit: str, at: dict) -> dict:
        """_arrived와 _still_calm을 통과하면 푸시 완료와 알림을 한 트랜잭션에 적는다. 원격을 읽을 때 쓴 at(_outlook)의
        작업 사본과 주소와 브랜치를 기록에 적고 새 행을 돌려준다."""
        own = (job["last_push"] or {}).get("commit") == commit
        key, values = f"pushed:{commit}", {}
        if job["mode"] == "lead" and not self._known(job, key):
            values["endings"] = job["endings"] + [self._ending(job, "pushed" if own else "pushed_external", key)]
        self._update(db, job, push_state="pushed", state="completed", completed=1, approval=None,
                     last_push=job["last_push"] if own else {"commit": commit}, revision=job["revision"] + 1,
                     landed=self._proof(job, at), **values)
        return self._row(db, job["server_id"], job_id=job["job_id"])

    def _released(self, db, job: dict, at: dict) -> None:
        """결과를 모르던 푸시가 올라가지 않은 채 끝났다. 새로 승인받을 수 있게 풀고 팀장에게만 한 번 알린다. at은 없는 것을 확인한 _outlook이다.
        last_push를 비우고 그 대상에 없었다고 적어, 그 커밋이 나중에 다른 길로 올라가면 완료로 볼 수 있게 한다(_arrived)."""
        key, values = f"unpushed:{job['last_push'].get('approval_id')}", {}
        if job["mode"] == "lead" and not self._known(job, key):
            values["endings"] = job["endings"] + [dict(self._ending(job, "unpushed", key), head_topic_id=None,
                                                       head_message_id=None)]
        self._update(db, job, push_state=None, approval=None, last_push=None, decisions=self._missing(job, at),
                     revision=job["revision"] + 1, **values)

    def _send_endings(self, server_id, job_id) -> tuple[int, dict | None]:
        """적어 둔 끝남을 오래된 것부터 보낸다: (보낸 수, 지금 행). 작업의 지금 상태와 짝은 보지 않는다. 팀장이 답하는 중이면 다음
        주기로 미룬다. 보내지 못한 것은 그대로 두어 다음 주기에 같은 글 id로 다시 보내고, 이번 주기의 다른 일은 이어 간다."""
        def read():
            with self._txn() as db:
                return self._row(db, server_id, job_id=job_id)

        def write(key, change):
            """그 기록이 남아 있으면 고친다. 보관·삭제로 사라졌으면 거짓이다."""
            with self._txn() as db:
                row = self._row(db, server_id, job_id=job_id)
                if row is None or not any(e["key"] == key for e in row["endings"]):
                    return False
                self._update(db, row, updated_at=row["updated_at"], **change(row))
                return True

        job, sent = read(), 0
        for ending in job["endings"] if job is not None else ():
            key, now = ending["key"], self.clock()
            tried = now if ending["tried_at"] is None else ending["tried_at"]
            # 보낸 쪽 id 기록이 지워질 무렵이면 이미 간 글인지 알 수 없다.
            late = now - ending["at"] > ENDING_KEPT or now - tried > HEAD_START_KEPT or key in job["relays"]
            # 커밋 열쇠는 원격 확인과 함께 적었다. 옛 열쇠는 _confirm이 알림의 종류를 바꿀 때까지 기다린다.
            if (not late and ending["kind"] in ("pushed", "pushed_external")
                    and not matches(key.removeprefix("pushed:"), OBJECT)):
                continue                              # 열쇠와 출처는 그대로 두고 다른 끝남은 보낸다
            try:
                if not late and self.chat.busy(job["topic_id"]) is not False:
                    break
                with self._try_lock("job", server_id, job_id) as got:
                    if not got or not write(key, lambda row: dict(endings=[
                            dict(e, tried_at=tried) if e["key"] == key else e for e in row["endings"]])):
                        break
                    if not late:
                        self.chat.send_ended(job["topic_id"], job["lead"], leads.ended_relay(ending["kind"], ending["detail"]),
                                             self._message_id(server_id, "relay", job_id, key),
                                             head_topic_id=ending["head_topic_id"],
                                             head_message_id=ending["head_message_id"])
                        sent += 1
                    write(key, lambda row: dict(
                        endings=[e for e in row["endings"] if e["key"] != key] or None,
                        relays=dict(row["relays"], **{key: self.clock()})))
            except Exception:
                continue
        return sent, read()

    def _tabs(self, view: dict, main_pending: int = 0) -> list[dict]:
        """작업의 탭(세션) 목록 [{id, title, main, state, pending}]. 소유 작업 공간이 있으면 연결부의 탭 목록(만든 순서,
        TAB_LIMIT개까지, 주 세션 항상 포함), 읽지 못하면 주 세션 하나. 이전 작업은 자기 세션 하나, 세션이 없거나 대화
        모드·보관이면 빈 목록이다. 이전 작업의 주 탭 상태는 화면 state, 대기 수는 주 세션 대기 요청 수다."""
        main = view.get("session")
        if view["mode"] == "chat" or not main or view.get("archived"):
            return []
        own = dict(id=main, title=view["title"][:TITLE_LIMIT], main=True,
                   state=view["state"] if view["state"] in TAB_STATES else "unknown", pending=main_pending)
        found = None
        if view.get("workspace"):
            try:
                found = self.connector.tabs(view["workspace"])
            except Exception:
                found = None
        if not isinstance(found, list):
            return [own]
        tabs, seen = [], set()
        for item in found:
            if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not item["id"] \
                    or item["id"] in seen:
                continue
            seen.add(item["id"])
            title = item.get("title") if isinstance(item.get("title"), str) else ""
            pending = item.get("pending") if type(item.get("pending")) is int and item["pending"] >= 0 else 0
            tabs.append(dict(id=item["id"], title=" ".join(title.split())[:TITLE_LIMIT] or
                             (own["title"] if item["id"] == main else ""),
                             main=item["id"] == main,
                             state=item.get("state") if item.get("state") in TAB_STATES else "unknown",
                             pending=pending, created_at=item.get("created_at")))
        tabs.sort(key=lambda t: str(t["created_at"] or ""))   # 만든 순서(안정 정렬: 같은 시각은 받은 순서)
        if main not in seen:
            tabs.insert(0, own)                           # 읽은 목록에 없어도 주 세션은 늘 싣는다
        if len(tabs) > TAB_LIMIT:
            head = tabs[:TAB_LIMIT]
            if not any(t["main"] for t in head):
                head = tabs[:TAB_LIMIT - 1] + [next(t for t in tabs if t["main"])]
            tabs = head
        return tabs

    def _tab_ids(self, job: dict) -> list[str]:
        """명령 판정용 지금 탭 id 목록(저장한 목록을 믿지 않고 매번 다시 읽는다)."""
        return [t["id"] for t in self._tabs(self._live(job))]

    def _require_tab(self, job: dict, tab) -> None:
        """tab이 그 작업의 지금 탭 중 하나가 아니면 404(다른 작업·다른 작업 공간의 세션 id 포함)."""
        require(isinstance(tab, str) and tab in self._tab_ids(job), 404)

    def _job_lead(self, view) -> dict:
        """lead 작업의 팀장 표시. 지금 지정된 팀장이 같은 직원이면 저장된 표시 이름을 쓴다."""
        found = self._lead_row(view["server_id"])
        name = found["display_name"] if found is not None and found["profile"] == view["lead"] else None
        return {"profile": view["lead"], "display_name": name or view["lead"]}

    def _compactable(self) -> bool:
        """연결부가 실제로 확인된 압축 경로를 밝힌 경우에만 압축을 내놓는다."""
        try:
            return getattr(self.connector, "supports_compact", False) is True
        except Exception:
            return False

    def _job(self, job: dict) -> dict:
        return self._render(self._live(job), [] if job["mode"] == "chat" else self._display_catalog()[1])

    # ---- 공용 진입점 ----

    def command(self, caller: Caller, body: dict) -> dict:
        require(isinstance(body, dict) and body.get("command") in COMMANDS)
        return self._with_reason(lambda: getattr(self, "_cmd_" + body["command"])(caller, body),
                                 reading=body["command"] in ("list", "status"))

    # ---- 묶음 개발실. HEJO 작업의 주 세션과 그 작업 공간의 모든 탭은 기존 명령만 쓴다. ----

    @staticmethod
    def _hub_exclusions(db):
        sessions, workspaces = set(), set()
        for session, workspace in db.execute("SELECT session,workspace FROM studio_jobs"):
            if session:
                sessions.add(session)
            if workspace:
                workspaces.add(workspace)
        return sessions, workspaces

    @staticmethod
    def _hub_reason(exc: PaseoUnavailable) -> str:
        """로그에 적을 까닭. protocol의 문구는 HEJO가 정한 말뿐이다. 그 밖의 문구에는 데몬의 원문이 있을 수 있어 뺀다."""
        return f"protocol: {exc}" if exc.code == "protocol" else exc.code

    def _hub_list_note(self, note: str | None) -> None:
        """목록은 되풀이해 읽으므로 까닭이 바뀔 때만 적는다."""
        if note is not None and note != self._hub_noted:
            log.warning("묶음 개발실 목록: %s", note)
        self._hub_noted = note

    def _cmd_hub_list(self, caller, body):
        authorize(caller, None, "hub_list", body, {})
        try:
            rows, broken, total = self.connector.hub_list()
        except PaseoUnavailable as exc:
            self._hub_list_note(f"연결 끊김 ({self._hub_reason(exc)})")
            return {"state": "disconnected", "items": []}
        self._hub_list_note(f"{len(broken)}건을 읽지 못해 뺐다 ({', '.join(sorted(set(broken)))})" if broken else None)
        with self._reader() as db:
            sessions, workspaces = self._hub_exclusions(db)
        # 하나도 읽지 못했으면 Paseo의 응답 모양이 바뀐 것으로 본다.
        return {"state": "disconnected" if broken and len(broken) == total else "connected", "items": [
            dict(item, name=flows.safe(item["name"], TITLE_LIMIT))
            for workspace, item in rows if workspace not in workspaces and item["agent_id"] not in sessions],
            **({"skipped": len(broken)} if broken else {})}

    @staticmethod
    def _hub_table(db):
        db.execute("""CREATE TABLE IF NOT EXISTS studio_hub_messages (
            message_id TEXT PRIMARY KEY, digest TEXT NOT NULL, state TEXT NOT NULL)""")

    def _hub_check(self, agent, workspace):
        with self._reader() as db:
            sessions, workspaces = self._hub_exclusions(db)
            require(agent not in sessions and workspace not in workspaces, 404)

    def _cmd_hub_detail(self, caller, body):
        authorize(caller, None, "hub_detail", body, {})
        agent = body["agent_id"]
        try:
            return self.connector.hub_detail(body["server_id"], agent, partial(self._hub_check, agent))
        except PaseoUnavailable as exc:
            require(exc.code != "not_found", 404)
            return dict(state="disconnected", questions=[], timeline=[])

    def _cmd_hub_answer(self, caller, body):
        authorize(caller, None, "hub_answer", body, {})
        server, agent = body["server_id"], body["agent_id"]
        key = self._message_id(caller.server_id, "hub_answer", server, agent, body["question_id"])
        digest = _sha(body)
        reserved = False

        def recorded(db):
            row = db.execute("SELECT digest,state FROM studio_hub_messages WHERE message_id=?", (key,)).fetchone()
            if row is None:
                return None
            if row["digest"] == digest or row["state"] == "unknown":
                return row["state"]
            return "resolved" if row["state"] == "accepted" else row["state"]

        def reserve(workspace):
            nonlocal reserved
            with self._txn() as db:
                sessions, workspaces = self._hub_exclusions(db)
                require(agent not in sessions and workspace not in workspaces, 404)
                prior = recorded(db)
                if prior:
                    return prior
                db.execute("INSERT INTO studio_hub_messages VALUES (?,?,'unknown')", (key, digest))
            reserved = True
            return None

        with self._txn() as db:
            self._hub_table(db)
            prior = recorded(db)
        try:
            state = self.connector.hub_answer(server, agent, body, partial(self._hub_check, agent), reserve)
        except PaseoUnavailable as exc:
            require(reserved or exc.code != "not_found", 404)
            state = "unknown" if reserved else "disconnected"
        if prior:
            return dict(state=prior)
        require(state != "invalid")
        if reserved and state != "unknown":
            with self._txn() as db:
                db.execute("UPDATE studio_hub_messages SET state=? WHERE message_id=?", (state, key))
        return dict(state=state)

    def _cmd_hub_message(self, caller, body):
        authorize(caller, None, "hub_message", body, {})
        server, agent, text = body["server_id"], body["agent_id"], body["text"]
        message_id = self._message_id(caller.server_id, "hub", body["request_id"])
        digest = _sha([server, agent, text])

        def recorded(db):
            """(이 번호의 기록된 결과, 같은 대상에 같은 글을 바로 앞서 보낸 결과를 모르는지). 거절된 전송은 건너뛴다."""
            row = db.execute("SELECT rowid,digest,state FROM studio_hub_messages WHERE message_id=?", (message_id,)).fetchone()
            require(row is None or row["digest"] == digest, 409)
            before = db.execute("""SELECT state FROM studio_hub_messages WHERE digest=? AND state<>'rejected'
                                   AND (? IS NULL OR rowid<?) ORDER BY rowid DESC LIMIT 1""",
                                (digest, *[row and row["rowid"]] * 2)).fetchone()
            return row and row["state"], before is not None and before["state"] == "unknown"

        with self._txn() as db:                    # 표는 처음 보낼 때 만든다. 쓰지 않는 설치의 DB는 그대로다
            self._hub_table(db)
            state, prior_unknown = recorded(db)
        reserved = False

        def reserve(workspace):
            # 바로 앞에서 같은 접속으로 받는 세션을 확인했다. 송신 전에 결과 불명을 커밋하고 DB 잠금을 놓는다.
            nonlocal state, prior_unknown, reserved
            with self._txn() as db:
                state, prior_unknown = recorded(db)
                if state is not None:              # 같은 번호의 다른 요청이 먼저 보냈다
                    return False
                sessions, workspaces = self._hub_exclusions(db)
                require(agent not in sessions and workspace not in workspaces, 404)
                db.execute("INSERT INTO studio_hub_messages VALUES (?,?,'unknown')", (message_id, digest))
            reserved = True
            return True

        if state is None:
            try:
                self.connector.hub_send(server, agent, text, message_id=message_id, reserve=reserve)
                outcome = "accepted"
            except PaseoUnavailable as exc:
                require(reserved or exc.code != "not_found", 404)
                refused = exc.code in ("rejected", "conflict")
                outcome = "disconnected" if not reserved else "rejected" if refused else "unknown"
                log.warning("묶음 개발실 전송: %s (%s)", outcome, self._hub_reason(exc))
            if reserved and outcome != "unknown":
                with self._txn() as db:
                    db.execute("UPDATE studio_hub_messages SET state=? WHERE message_id=?", (outcome, message_id))
            state = state or outcome
        return {"state": state, **({"prior_unknown": True} if prior_unknown else {})}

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
        if body.get("images"):
            value["images"] = _image_marks(body)       # 사진이 없으면 이전 지문과 같다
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
            if mode == "develop" and body.get("developer") is not None \
                    and body.get("developer") == self._designated(caller.server_id):
                mode = "lead"                         # 지정된 개발팀장에게 맡기는 요청은 팀장 대화 작업이다
        return self._create_as(mode, caller, body, existing, readiness)

    def _create_as(self, mode, caller, body, existing, readiness=None):
        if mode == "chat":
            return self._create_chat(caller, body, existing, readiness)
        if mode == "lead":
            return self._create_lead(caller, body, existing)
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
            if self._by_request(caller.server_id, body["request_id"]) is None:
                readiness = readiness or self.readiness()     # 준비 상태 확인은 쓰기 트랜잭션 밖에서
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
                redirect = True                       # 동시에 들어온 같은 요청이 다른 방식으로 먼저 만들었다
            elif job["state"] == "active" and not job["started"]:
                job = self._start_chat(caller, job, body)
        if redirect:
            return self._create_as(job["mode"], caller, body, job)
        return {"job": self._job(job)}

    def _start_chat(self, caller, job, body):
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
                   client_message_id=self._message_id(job["server_id"], "create", job["request_id"]),
                   written_by=caller.written_by)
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
        # 사진은 Paseo 세션으로 가는 첫 요청에만 싣는다(이전 격리 실행 작업은 422).
        require(not body.get("images") or (existing["runtime"] if existing is not None else self.new_runtime) == "paseo")
        checkout, branch, paths = self._target(targets, body["target"])
        redirect = False
        with self._lock("create", caller.server_id, body["request_id"]):
            job = self._by_request(caller.server_id, body["request_id"])
            if job is None:
                # 모델 목록(연결부)·작업 사본 확인·git 읽기는 쓰기 트랜잭션 밖에서 한다(같은 DB를 쓰는 다른 저장소가
                # 그동안 잠기지 않게). 넣을 때 같은 요청이 이미 있으면 그 행을 쓴다.
                models = self._catalog()
                require(models, 503)
                self._check_model(models, body.get("model"), body.get("reasoning"))
                require(os.path.isdir(checkout), 503)
                base = self.read_head(checkout, branch)
                with self._txn() as db:
                    job = self._row(db, caller.server_id, request_id=body["request_id"])
                    if job is None:
                        now = _iso(self.clock())
                        job_id = "job_" + secrets.token_hex(16)
                        db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision,
                            developer, beneficiary, target, title, preview, model, reasoning, state, paths, base,
                            updated_at, access, runtime) VALUES (?,?,?,?,0,?,?,?,?,?,?,?,'active',?,?,?,?,?)""",
                                   (caller.server_id, job_id, body["request_id"], digest, body["developer"],
                                    body["beneficiary"], body["target"], body["title"].strip(),
                                    body["prompt"].strip()[:PREVIEW], body.get("model"), body.get("reasoning"),
                                    json.dumps(list(paths)), base, now, body.get("access") or "approve",
                                    self.new_runtime))
                        job = self._row(db, caller.server_id, job_id=job_id)
            require(job["digest"] == digest, 409)
            if job["mode"] != "develop":
                redirect = True                       # 동시에 들어온 같은 요청이 다른 방식으로 먼저 만들었다
            elif job["state"] == "active" and not job["started"]:
                job = self._start(job, body, checkout)
        if redirect:
            return self._create_as(job["mode"], caller, body, job)
        return {"job": self._job(job)}

    def _create_lead(self, caller, body, existing, head=None, replaces=None, autostart=None):
        """개발팀장 작업: 행 → 팀장과의 주제 하나(open) → 역할 안내를 붙인 첫 요청 한 번(send).

        Paseo 세션은 팀장이 hejo_devroom order로 발주할 때 만든다. 끊긴 단계부터만 다시 한다.
        head(헤드 주제 id, 사용자 글 id)가 있으면 행을 만드는 트랜잭션에서 그 주제와 짝짓는다(head_start). replaces는 그때 풀 끝난
        짝이고(_pair) autostart는 저절로 시작할 허락이다(_allowance).
        """
        targets = self._targets()
        if head is not None and body["target"] not in targets:
            raise _head_forbidden("no_target")
        authorize(caller, None, "create", body, targets, mode="lead")
        digest = self._digest(body)
        if existing is not None:
            require(existing["digest"] == digest, 409)
            require(existing["developer"] in caller.profiles, 403)
        checkout, branch, paths = self._target(targets, body["target"])
        redirect = False
        with self._lock("create", caller.server_id, body["request_id"]):
            job = self._by_request(caller.server_id, body["request_id"])
            if job is None:
                # 외부 읽기(모델 목록·git)는 쓰기 트랜잭션 밖에서 한다.
                if body.get("model") is not None or body.get("reasoning") is not None:
                    models = self._catalog()
                    require(models, 503)
                    self._check_model(models, body.get("model"), body.get("reasoning"))
                if self.chat is None:
                    raise _ChatUnavailable() if head is None else _head_marked(_ChatUnavailable(), "lead_chat")
                base = self.read_head(checkout, branch) if os.path.isdir(checkout) else None
                with self._txn() as db:
                    job = self._row(db, caller.server_id, request_id=body["request_id"])
                    if job is None:
                        job_id = "job_" + secrets.token_hex(16)
                        db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision,
                            developer, beneficiary, target, title, preview, model, reasoning, state, paths, base,
                            updated_at, access, runtime, mode, lead, decisions) VALUES (?,?,?,?,0,?,?,?,?,?,?,?,'active',
                            ?,?,?,'approve','paseo','lead',?,?)""",
                                   (caller.server_id, job_id, body["request_id"], digest, body["developer"],
                                    body["beneficiary"], body["target"], body["title"].strip(),
                                    body["prompt"].strip()[:PREVIEW], body.get("model"), body.get("reasoning"),
                                    json.dumps(list(paths)), base, _iso(self.clock()), body["developer"],
                                    json.dumps({} if autostart is None else {"autostart": autostart})))
                        job = self._row(db, caller.server_id, job_id=job_id)
                        if head is not None:
                            job = self._pair(db, job, *head, self._create_message(job), replaces, starts=True)
            require(job["digest"] == digest, 409)
            if job["mode"] != "lead":
                redirect = True
            elif job["state"] == "active" and not job["started"]:
                job = self._start_lead(caller, job, body) if head is None else self._start_head(caller, job, body, *head)
        if redirect:
            return self._create_as(job["mode"], caller, body, job)
        return {"job": self._job(job)}

    def _start_lead(self, caller, job, body):
        if job["topic_id"] is None:
            topic = self._chat("open", job["lead"], job["title"], key=f"{job['server_id']}:{job['job_id']}")
            if not isinstance(topic, str) or not topic:
                raise _ChatUnavailable()
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current["topic_id"] not in (None, topic):
                    raise _ChatUnavailable()
                self._update(db, current, topic_id=topic)
                job = self._row(db, job["server_id"], job_id=job["job_id"])
        self._chat("send", job["topic_id"], job["lead"], leads.first_delivery(body["prompt"]),
                   client_message_id=self._create_message(job), written_by=caller.written_by)
        return self._mark_started(job)

    # ---- 헤드 주제와의 짝(계약 6절 **헤드 주제와의 짝**) ----
    # 헤드 도구의 dev_list·dev_start·dev_tell이 조립부를 거쳐 부른다. 생성·전달·다시 열기는 개발실 명령과 같은 경로이고,
    # 시작 선택·질문 답·검토 선택·푸시·부여는 여기에 없다(사용자가 카드로만 한다).

    @staticmethod
    def _head_key(server_id, head_topic_id, origin_key, *more) -> str:
        """헤드가 답하는 사용자 글 하나의 요청 id. 같은 글의 재시도는 같은 값이다."""
        require(all(isinstance(v, str) and v for v in (server_id, head_topic_id, origin_key)))
        return "head_" + _sha([server_id, head_topic_id, origin_key, *more])[:40]

    def _move_head_pair(self, db, locks, old, new, profile):
        """채팅 저장소의 쓰기 트랜잭션에서 작업 잠금을 기다리지 않고 현재 짝만 옮긴다."""
        rows = db.execute("""SELECT server_id,job_id FROM studio_jobs WHERE head_topic_id=?
                             AND archived=0 AND state<>'cancelled'""", (old,)).fetchall()
        if not rows:
            return None
        require(len(rows) == 1, 409)
        server, key = rows[0]
        require(locks.enter_context(self._try_lock("job", server, key)), 409)
        job = self._row(db, server, job_id=key)
        require(job["mode"] == "lead" and job["beneficiary"] == profile and job["topic_id"]
                and job["state"] == "active" and not headlink.values(job)["attention"]
                and not approvals.usable(job["approval"], job["revision"], self.clock()), 409)
        decisions = self._lapsed(self._adopted(job))
        work = decisions.get("work")
        if work and work.get("topic") == old:
            decisions["work"] = dict(work, topic=new)
        # 발주의 origin과 대기 중인 endings는 그대로 둔다. 커밋 뒤 양쪽의 이벤트는 호출자가 낸다.
        updated = db.execute("""UPDATE studio_jobs SET head_topic_id=?, decisions=?, approval=NULL
                WHERE server_id=? AND job_id=? AND head_topic_id=?""",
                (new, json.dumps(decisions, sort_keys=True), server, key, old))
        require(updated.rowcount == 1, 409)
        return job["topic_id"]

    def _paired(self, db, server_id, head_topic_id) -> dict | None:
        row = db.execute("""SELECT job_id FROM studio_jobs WHERE head_topic_id=? AND server_id=? AND archived=0
            AND state<>'cancelled'""", (head_topic_id, server_id)).fetchone()
        return self._row(db, server_id, job_id=row["job_id"]) if row is not None else None

    def _pair(self, db, job, head_topic_id, origin_key, message_id, replaces=None, *, starts=False) -> dict:
        """1:1 확인과 기록(부르는 쪽의 트랜잭션 안). 어느 한쪽이라도 다른 짝이 있으면 409다. 이미 이 짝이면 이번 글만 적는다.
        message_id는 이번 지시를 팀장에게 보낼 글의 보낸 쪽 id다.

        replaces(_replaceable의 결과)가 있으면 그 끝난 짝을 여기서 푼다. 확인한 뒤 다시 움직였거나 새 지시를 받았으면 409다.
        starts는 이 작업을 만든 dev_start인지다. 짝이 없던 작업의 자동 시작 허락은 그 요청일 때만 살아 있다."""
        # 최초 등록도 외부 조회 중에 주제가 지워질 수 있다. 짝을 쓰는 트랜잭션에서 확인한다.
        require(not self._has_topics(db)
                or db.execute("SELECT 1 FROM topics WHERE id=?", (head_topic_id,)).fetchone() is not None, 409)
        other = self._paired(db, job["server_id"], head_topic_id)
        if other is not None and other["job_id"] != job["job_id"]:
            seen, finish = replaces or (None, None)
            require(seen is not None and other["job_id"] == seen["job_id"]
                    and self._unmoved(other, seen, "state", "session", told=True), 409)
            # 감시가 아직 못 본 끝남은 짝을 풀기 전의 출처로 적어 둔다.
            self._update(db, other, updated_at=other["updated_at"], **self._finish_values(other, finish), **_UNPAIRED)
        require(job["head_topic_id"] in (None, head_topic_id), 409)
        decisions = dict(job["decisions"], told={"origin": origin_key, "id": message_id, "at": self.clock()})
        if job["head_topic_id"] is None:
            decisions.pop("work", None)                # 짝짓기 전의 일은 이 헤드가 맡긴 것이 아니다
            if not starts:
                decisions = self._lapsed(decisions)    # 이전 판이 짝만 푼 행에는 허락이 남아 있다
            elif (found := decisions.get("autostart") or {}).get("end") == "unpaired":
                # 첫 전달이 실패해 풀린 뒤 같은 dev_start가 다시 왔다: 허락도 그 요청의 것이다.
                decisions["autostart"] = {k: v for k, v in found.items() if k != "end"}
        # 아직 보지 않은 행(NULL)은 그대로 둔다: 화면은 0과 같고, 이미 끝나 있던 일을 새 끝남으로 알리지 않는다.
        self._update(db, job, head_topic_id=head_topic_id, head_origin=origin_key, decisions=decisions,
                     finished=None if job["finished"] is None else 0)
        return self._row(db, job["server_id"], job_id=job["job_id"])

    def _start_head(self, caller, job, body, head_topic_id, origin_key):
        """헤드가 맡긴 작업의 첫 전달. 확실히 실패했으면 짝을 풀고, 결과를 모르면 짝을 남겨 다음 요청이 바로잡게 한다."""
        with self._lock("job", job["server_id"], job["job_id"]):
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                require(current is not None and current["state"] == "active" and not current["archived"], 409)
                job = self._pair(db, current, head_topic_id, origin_key, self._create_message(current), starts=True)
        try:
            return self._start_lead(caller, job, body)
        except Exception as exc:
            with self._txn() as db:
                job = self._row(db, job["server_id"], job_id=job["job_id"])
            require(job is not None, 409)
            if job["topic_id"] is not None:
                if self._delivered(job):               # 확인하지 못하면 503이고 짝은 남는다
                    return self._mark_started(job)
                if not isinstance(exc, ApiError) or isinstance(exc, _ChatUnavailable):
                    raise _ChatUnavailable() from None  # 시간 초과 등: 글이 뒤늦게 저장될 수 있다
            self._unpair_unstarted(job)
            refusal = exc if isinstance(exc, ApiError) else _ChatUnavailable()
            if job["topic_id"] is None:                # 팀장 대화 주제를 열지 못했다
                _head_marked(refusal, "lead_chat")
            raise refusal from None

    def _delivered(self, job) -> bool:
        found = self._chat("delivered", job["topic_id"], self._create_message(job))
        if not isinstance(found, bool):
            raise _ChatUnavailable()
        return found

    def _mark_started(self, job, *, sent: bool = True) -> dict:
        """첫 전달이 끝났다. sent는 그 글이 팀장에게 전달된 것을 확인했는지다."""
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current is not None, 409)
            told = dict(decisions=self._told(current, self._create_message(job))) if sent else {}
            self._update(db, current, started=1, **told)
            return self._row(db, job["server_id"], job_id=job["job_id"])

    @staticmethod
    def _told(job, message_id) -> dict:
        """decisions. message_id가 방금 팀장에게 전달된 헤드의 지시면 그 바탕이 된 관제실 글을 links에 쌓는다(같은 글은 한 번)."""
        decisions = job["decisions"]
        told, links = decisions.get("told") or {}, decisions.get("links") or []
        if told.get("id") != message_id or told["origin"] in links:
            return decisions
        return dict(decisions, links=[*links, told["origin"]])

    def _unpair_unstarted(self, job) -> dict | None:
        """첫 전달이 실패한 작업의 짝을 푼다. 읽은 뒤 바뀌었으면(다시 보내는 중 등) 풀지 않고 지금 행을 돌려준다."""
        with self._lock("job", job["server_id"], job["job_id"]):
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current is None:
                    return None
                if current["started"] or current["updated_at"] != job["updated_at"]:
                    return current
                self._update(db, current, **_UNPAIRED)
        return None

    def _settle_start(self, job) -> dict | None:
        """첫 전달의 결과를 모르는 짝을 확인한다. 갔으면 시작된 새 행, 기다릴 시간이 지나도록 안 갔으면 짝을 풀고 None,
        아직 모르면 그대로 돌려준다. 확인하지 못하면 503이다."""
        if job["started"]:
            return job
        if job["topic_id"] is not None and self._delivered(job):
            return self._mark_started(job)
        # 짝을 적거나 다시 보낼 때마다 updated_at이 새로워지므로 마지막 시도부터 기다린다.
        waited = self.clock() - (flows.instant(job["updated_at"]) or 0)
        if waited < HEAD_START_WAIT:
            return job
        if job["topic_id"] is not None and waited >= HEAD_START_KEPT:
            return self._mark_started(job, sent=False)  # 기록이 지워졌을 수 있다: 전달된 짝을 푸는 것보다 두는 쪽이 안전하다
        return self._unpair_unstarted(job)

    @staticmethod
    def _refuse_lead_topic(db, head_topic_id) -> None:
        """헤드 주제가 어느 작업의 팀장 대화 주제이면 409다(작업이 자기 자신이나 다른 작업의 대화와 짝이 되지 않게)."""
        if db.execute("SELECT 1 FROM studio_jobs WHERE mode='lead' AND topic_id=?", (head_topic_id,)).fetchone():
            raise ApiError(409, "conflict", HEAD_IS_LEAD, {"head": "lead_topic"})

    def _close_proven(self, db, job, head_topic_id, origin_key) -> bool:
        """접수 기록이 없는 옛 재전달과 새 글을 구분한다. 주제 간 순서는 전역 전달 번호로만 비교한다."""
        if self._topic_keys(db, job["topic_id"]) != [f"{job['server_id']}:{job['job_id']}"]:
            return False
        profile = MemoryStore.state_in(db).profile

        def original(message_id):
            # 원문과 함께 적은 전달 중 가장 이른 것만 쓴다. 나중에 다시 보낸 전달로 순서를 바꾸지 않는다.
            return db.execute("""SELECT m.topic_id, m.seq, d.seq AS sent FROM messages m
                JOIN deliveries d ON d.message_id=m.id AND d.topic_id=m.topic_id AND d.created_at=m.created_at
                JOIN topic_sessions s ON s.id=d.topic_session AND s.profile=d.recipient_profile AND s.topic_id=m.topic_id
                JOIN topics t ON t.id=m.topic_id AND t.secret=0
                WHERE m.id=? AND d.recipient_profile=? AND m.author_kind='user' AND m.written_by='user' AND m.state='completed'
                AND m.cleared=0 AND length(trim(m.text))>0 AND d.steer_of IS NULL AND d.follow_up_of IS NULL
                AND d.head_relay IS NULL AND d.head_wake IS NULL ORDER BY d.seq LIMIT 1""", (message_id, profile)).fetchone()

        request = original(origin_key)
        if not request or request["topic_id"] != head_topic_id:
            return False
        # 실제 팀장 대화의 첫 발송보다 앞선 글은 그 개발을 닫을 수 없다. 생성 지시와 발송 사이도 포함한다.
        first = db.execute("""SELECT m.written_by, d.seq FROM messages m JOIN deliveries d
            ON d.message_id=m.id AND d.topic_id=m.topic_id AND d.created_at=m.created_at
            WHERE m.topic_id=? AND m.seq=1 AND m.author_kind='user' AND m.state='completed'
            AND m.cleared=0 AND d.recipient_profile=? ORDER BY d.seq LIMIT 1""",
            (job["topic_id"], job["lead"])).fetchone()
        if not first or first["written_by"] not in ("user", "head") or first["seq"] >= request["sent"]:
            return False
        links = job["decisions"].get("links")
        if not links:
            # 헤드와 짝을 맺은 적 없는 개발실 작업은 명시한 주제로만 온다.
            return not job["head_topic_id"] and not job["head_origin"] and first["written_by"] == "user"
        if not isinstance(links, list) or not all(isinstance(v, str) and v for v in (links[0], links[-1])):
            return False
        # head_origin은 추가 지시 때 바뀐다. 최초 연결은 시작 요청 번호와 대조하고 현재 연결도 확인한다.
        if first["written_by"] == "head":
            start = original(links[0])
            if not start or start["sent"] >= first["seq"] or job["request_id"] != self._head_key(
                    job["server_id"], start["topic_id"], links[0]):
                return False
        last = original(links[-1])
        if not last or job["head_origin"] != links[-1] or (
                last["topic_id"] == head_topic_id and last["seq"] >= request["seq"]):
            return False
        # 이관은 head_origin을 바꾸지 않는다. 마지막 지시와 지금 짝 사이에 같은 개발의 이관 기록이 이어져야 한다.
        if job["head_topic_id"] and not self._continued_pair(db, last["topic_id"], job["head_topic_id"], job["topic_id"]):
            return False
        # dev_tell로 다시 맺은 짝은 생성 시점만으로 판정할 수 없다. 마지막 지시도 실제 전달된 뒤여야 한다.
        sent = db.execute("""SELECT d.seq FROM messages m JOIN deliveries d
            ON d.message_id=m.id AND d.topic_id=m.topic_id AND d.created_at=m.created_at
            WHERE m.topic_id=? AND m.author_kind='user' AND m.written_by='head' AND m.state='completed'
            AND m.cleared=0 AND d.recipient_profile=? ORDER BY m.seq DESC, d.seq LIMIT 1""",
            (job["topic_id"], job["lead"])).fetchone()
        return sent is not None and last["sent"] < sent["seq"] < request["sent"]

    @staticmethod
    def _continued_pair(db, source, destination, lead_topic) -> bool:
        """두 헤드 주제 사이에 같은 팀장 대화의 관제실 이관 기록이 이어지는지 확인한다."""
        if source is None or destination is None:
            return False
        visited = set()
        while source != destination:
            if source in visited:
                return False
            visited.add(source)
            move = db.execute("""SELECT n.value FROM meta n JOIN topics t ON t.id=n.value AND t.secret=0
                JOIN meta s ON s.key='continuity.source:' || n.value AND s.value=?
                WHERE n.key=? AND (SELECT value FROM meta WHERE key=?)=?""",
                (source, "continuity.next:" + source, "continuity.lead:" + source, lead_topic)).fetchone()
            if not move:
                return False
            source = move["value"]
        return True

    @_reading
    def head_close(self, server_id, head_topic_id, origin_key, topic_id, force, allowed) -> dict:
        key = self._head_key(server_id, head_topic_id, origin_key, "close")
        picked = self._head_key(server_id, head_topic_id, origin_key, "close_target")
        receipt = "close/" + key
        with self._lock("head_close", server_id, key):
            # 최초 선택과 접수를 한 트랜잭션에 둔다. 거절·대상 없음도 접수한 뒤에만 오류를 낸다.
            with self._txn() as db:
                seen = db.execute("SELECT digest FROM studio_lead_requests WHERE server_id=? AND request_id=?",
                                  (server_id, receipt)).fetchone()
                rows = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND mode='lead' AND target=?
                    AND (json_type(commands, ?) IS NOT NULL OR json_type(commands, ?) IS NOT NULL) LIMIT 2""",
                    (server_id, HEAD_TARGET, "$." + key, "$." + picked)).fetchall()
                # 작업 삭제나 명령 기록 만료 뒤에는 지금 짝이나 다시 지정한 주제로 바꾸지 않는다.
                if not rows and seen is None:
                    rows = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND mode='lead' AND target=?
                        AND (topic_id=? OR (? IS NULL AND head_topic_id=? AND archived=0)) LIMIT 2""",
                        (server_id, HEAD_TARGET, topic_id, topic_id, head_topic_id)).fetchall()
                job = self._row(db, server_id, job_id=rows[0]["job_id"]) if len(rows) == 1 else None
                if job is not None and not self._close_proven(db, job, head_topic_id, origin_key):
                    job = None
                digest = _sha([key, job["job_id"] if job else None])
                if seen is None:
                    db.execute("INSERT INTO studio_lead_requests (server_id, request_id, digest) VALUES (?,?,?)",
                               (server_id, receipt, digest))
            require(job is not None and (seen is None or seen["digest"] == digest), 404)
            require(job["started"] and job["state"] != "cancelled" and topic_id in (None, job["topic_id"])
                    and allowed(job), 403)
            result = dict(topic_id=job["topic_id"], title=job["title"], closed=False, reason=None)

            def refused(reason):
                # 대상 선택만 끝났다. 보관 명령은 기록하지 않아 같은 글의 재시도도 안전 조건을 다시 본다.
                if key not in job["commands"] and picked not in job["commands"]:
                    with self._txn() as db:
                        current = self._row(db, server_id, job_id=job["job_id"])
                        if current and key not in current["commands"]:
                            commands = self._record(db, current, picked, _sha(job["job_id"]), "done", job["revision"])
                            self._update(db, current, commands=commands, updated_at=current["updated_at"])
                return dict(result, reason=reason)

            if job["push_state"] == "unknown" or (server_id, job["job_id"]) in self._pushing:
                return refused("푸시 전송 또는 결과 확인 중")

            def check(current, *, archived=False):
                require(allowed(current), 403)
                require(current["head_origin"] == job["head_origin"] and current["topic_id"] == job["topic_id"], 409)
                facts = []
                if not archived:
                    require(current["head_topic_id"] == job["head_topic_id"], 403)
                    require(topic_id is not None or current["head_topic_id"] == head_topic_id, 409)
                    facts = self._close_facts(current)
                    require(allowed(current), 403)
                with self._reader() as db:
                    require(self._close_proven(db, current, head_topic_id, origin_key), 409)
                if facts and not force:
                    raise ApiError(409, "close_pending", ", ".join(facts))

            caller = Caller(server_id, frozenset({job["developer"]}), written_by="head")
            body = dict(command="archive", request_id=key, job_id=job["job_id"], revision=job["revision"])
            try:
                outcome = self._cmd_archive(caller, body, check=check)
            except ApiError as exc:
                if exc.code == "close_pending":
                    return refused(exc.message)
                return refused("개발 상태 또는 보관 결과를 확인할 수 없음")
            if outcome.get("already"):
                return dict(result, closed=True, reason="이미 닫힘")
            archived = outcome["job"]["archived"]
            return dict(result, closed=archived, reason=None if archived else "이 요청 뒤 보관이 해제됨")

    def _close_facts(self, job) -> list[str]:
        """보관 명령의 작업 잠금 안에서 확인한다. 읽기 실패와 푸시 중에는 강제 종료도 받지 않는다."""
        facts = []
        require(job["push_state"] in (None, "pushed") and (job["server_id"], job["job_id"]) not in self._pushing, 409)
        if (approvals.usable(job["approval"], job["revision"], self.clock()) or job["scope"]["proposal"]
                or any(p["state"] == "open" for p in job["proposals"])):
            facts.append("승인 대기")
        if not job["session"]:
            require(not job["workspace"] and not job["order_digest"], 503)
            return facts
        raw = self._push_flow(job)
        require(not raw or raw.get("managedPush") is None or flows.push_state(raw) in (*_UNSENT, "pushed"), 409)
        checkout, branch, _ = self._target(self._targets(), job["target"])
        head = self._work_commit(job, checkout, branch)
        commits = {head}
        if targets := leads.push_targets(raw):
            commits.add(self._flow_target(targets, checkout, branch)[0])
        require(None not in commits, 503)
        address = self._address(job, checkout)
        for commit in commits:
            there = self._there(dict(checkout=checkout, branch=branch, commit=commit, address=address))
            require(there is not None, 503)
            if not there and "미푸시 커밋" not in facts:
                facts.append("미푸시 커밋")
        dirty = git.dirty(checkout)
        require(dirty is not None and self._work_commit(job, checkout, branch) == head, 503)
        if dirty:
            facts.append("커밋하지 않은 변경")
        # 원격 조회 사이에 흐름이나 푸시 상태가 바뀌었으면 이전 판정으로 보관하지 않는다.
        require(self._push_flow(job) == raw, 409)
        pending = self._port("pending_questions", job["session"])
        require(isinstance(pending, list), 503)
        view = self._live(dict(job, state="active"))
        tabs = self._all_tabs(view)
        require(view["state"] != "unknown" and tabs is not None, 503)
        if view["state"] in ("running", "queued") or any(t["state"] in ("running", "queued") for t in tabs):
            facts.append("세션 실행 중")
        if pending or any(t["pending"] for t in tabs):
            facts.append("질문 대기")
        if raw:
            require(raw.get("status") in ("active", "paused", "completed", "error"), 503)
            if raw.get("heldApproval") or leads.attention(flows.view(raw), raw, [], view["state"], ["prepare_push"]):
                facts.append("사용자 결정 대기")
            if raw["status"] == "active" and (raw.get("phase") != "plan"
                    or (raw.get("planReview") or {}).get("stage") == "reviewing"):
                facts.append("개발 흐름 진행 중")
        return facts

    @_reading
    def head_jobs(self, server_id: str, head_topic_id: str) -> list[dict]:
        """이 헤드 주제의 짝 하나, 없으면 짝으로 삼을 수 있는 작업들(최근 것부터). 이 주제가 팀장 대화인 작업은 뺀다."""
        with self._txn() as db:
            job = self._paired(db, server_id, head_topic_id)
        job = self._settle_start(job) if job is not None else None
        if job is not None:
            return [self._head_row(job, True)]
        with self._txn() as db:
            rows = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND mode='lead' AND target=?
                AND head_topic_id IS NULL AND archived=0 AND state<>'cancelled' AND started=1 AND topic_id<>?
                ORDER BY updated_at DESC, job_id LIMIT ?""",
                              (server_id, HEAD_TARGET, head_topic_id, HEAD_CANDIDATES)).fetchall()
            jobs = [self._row(db, server_id, job_id=r["job_id"]) for r in rows]
        return [self._head_row(job, False) for job in jobs]

    def _head_row(self, job, linked: bool) -> dict:
        view = self._live(job)
        if not linked:
            # 주기 감시는 짝인 작업에만 값을 적는다. 후보는 지금 읽은 화면으로 계산하고, 읽지 못하면 저장 값을 쓴다.
            found = self._head_progress(job, view, self._render(view, []))
            if view["over"] != "unknown":
                job = dict(job, finished=int(view["over"] == "yes"))
            if found is not None:
                job = dict(job, head_view=found)
        shown = headlink.values(job)
        row = dict(topic_id=job["topic_id"], title=job["title"], state=view["state"],
                   attention=shown["attention"], stage=shown["stage"], status=shown["status"],
                   hold=headlink.HOLD_TEXT.get(shown["hold"]), updated_at=job["updated_at"], linked=linked,
                   ended=job["finished"] == 1 or job["state"] == "completed")
        if linked and (offer := offered(job, self.clock())) is not None and offer["job_id"] == job["job_id"]:
            with self._reader() as db:
                current = self._paired(db, job["server_id"], job["head_topic_id"])
                if current is None or current["job_id"] != job["job_id"] or current["approval"] != job["approval"]:
                    return row
                try:
                    self._check_push_pair(db, current)
                except ApiError:
                    return row
            row["offer"] = offer
        return row

    def _replaceable(self, job: dict) -> tuple[dict, dict | None]:
        """헤드의 새 개발로 바꿔도 되는 짝인지 지금 새로 읽어 본다: (확인한 행, 아직 적지 않은 끝남). 끝나지 않았거나 모르면 409다."""
        if job["state"] == "completed":
            return job, None
        view = self._look(job)
        require(view["over"] == "yes", 409)
        return job, self._finish(job, view)

    def _allowance(self, change: bool | dict) -> dict | None:
        """헤드가 맡긴 개발을 저절로 시작할 허락(decisions.autostart의 처음 모양). change는 개발 기본값에서 이 개발만 바꿀 항목이고,
        False면 사용자가 카드로 시작하므로 None이다. 쓸 수 없는 값이면 까닭과 함께 거절한다."""
        if change is False:
            return None
        try:
            require(self.defaults is not None, 503)
            return {"change": change, "values": self.defaults.resolve(change)}
        except ApiError as exc:
            raise _head_marked(exc, "start")

    def head_start(self, server_id: str, *, head_profile: str, head_topic_id: str, origin_key: str, title: str,
                   instruction: str, start: bool | dict = True) -> dict:
        """짝이 없거나 짝인 작업이 끝난 헤드 주제에서 지정된 팀장의 작업 하나를 만들어 짝짓는다. 끝난 옛 짝은 풀려 후보가 된다.
        같은 글의 같은 요청은 처음 결과를 돌려준다.

        start는 그 개발의 시작 방법이다: True면 개발 기본값으로, 객체면 그 항목만 바꿔 저절로 시작하고, False면 사용자가 카드로
        시작한다. 시작할 값은 작업을 만들기 전에 정해 결과의 start로 돌려준다(카드면 null)."""
        change = {} if start is True else start
        key = self._head_key(server_id, head_topic_id, origin_key)
        prompt = leads.from_head(instruction)
        require(prompt is not None)
        with self._txn() as db:
            self._refuse_lead_topic(db, head_topic_id)
            paired = self._paired(db, server_id, head_topic_id)
        if paired is not None and paired["request_id"] != key:
            paired = self._settle_start(paired)        # 첫 전달이 유실된 짝이면 여기서 풀린다. 같은 요청은 아래에서 다시 보낸다
        with self._txn() as db:
            existing = self._row(db, server_id, request_id=key)
            if existing is None:
                other = self._paired(db, server_id, head_topic_id)
                require(other is None or (paired is not None and other["job_id"] == paired["job_id"]), 409)
                # 같은 글로 이미 다른 작업에 지시했다.
                require(db.execute("SELECT 1 FROM studio_jobs WHERE server_id=? AND (head_origin=? OR instr(commands, ?))",
                                   (server_id, origin_key, key)).fetchone() is None, 409)
        replaces = None
        if existing is None:
            if other is not None:
                replaces = self._replaceable(other)
            found = self._lead_info(server_id, refresh=True)
            if found is None:
                raise _head_forbidden("no_lead")
            developer, state = found["profile"], self.readiness()["state"]
            if state != "ready":
                raise ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {"reason": state})
        else:
            developer = existing["lead"]
        body = dict(command="create", request_id=key, developer=developer, beneficiary=head_profile, target=HEAD_TARGET,
                    title=title, prompt=prompt)
        check_shape("create", body)
        if existing is not None:
            asked = existing["decisions"].get("autostart") or {"change": False}
            require(existing["digest"] == self._digest(body) and asked["change"] == change, 409)
        if existing is None or not existing["started"]:
            self._create_lead(Caller(server_id, frozenset({developer}), written_by="head"), body, existing,
                              (head_topic_id, origin_key), replaces, self._allowance(change) if existing is None else None)
            existing = self._by_request(server_id, key)
            require(existing is not None and existing["started"], 409)
        allowed = existing["decisions"].get("autostart")
        return {"topic_id": existing["topic_id"], "title": title.strip(), "created": True,
                "start": None if allowed is None else allowed["values"]}

    def head_tell(self, server_id: str, *, head_profile: str, head_topic_id: str, origin_key: str, instruction: str,
                  topic_id: str | None = None) -> dict:
        """짝인 작업(짝이 없으면 topic_id로 고른 작업을 짝으로 삼아)의 팀장에게 지시를 보낸다. 완료된 작업은 다시 연다.
        여기서 새로 맺은 짝은 지시가 확실히 거절되면 풀고, 결과를 모르면 둔다."""
        key = self._head_key(server_id, head_topic_id, origin_key)
        reopen = self._head_key(server_id, head_topic_id, origin_key, "reopen")
        text = leads.from_head(instruction)
        require(text is not None and (topic_id is None or isinstance(topic_id, str)))
        with self._txn() as db:
            self._refuse_lead_topic(db, head_topic_id)
            require(self._row(db, server_id, request_id=key) is None, 409)      # 같은 글로 이미 새 작업을 맡겼다
            row = db.execute("SELECT job_id FROM studio_jobs WHERE server_id=? AND instr(commands, ?)",
                             (server_id, key)).fetchone()
            job = self._row(db, server_id, job_id=row["job_id"]) if row is not None else None
        sent = False
        if job is not None:
            # 같은 글의 재시도다. 내용이 다르면 다시 열기 전에 거절한다(지문은 _cmd_message가 남긴 것과 같다).
            digest = _sha(dict(command="message", job_id=job["job_id"], text=text, model=None, reasoning=None))
            require(topic_id in (None, job["topic_id"]) and job["commands"][key]["digest"] == digest, 409)
            sent = job["commands"][key]["status"] == "done"
        if not sent:
            job, before = self._head_target(server_id, head_topic_id, origin_key, topic_id)
            caller = Caller(server_id, frozenset({job["developer"]}), written_by="head")
            try:
                if job["state"] == "completed":
                    self.command(caller, dict(command="reopen", request_id=reopen, job_id=job["job_id"],
                                              revision=job["revision"]))
                    job = self._load(caller, job["job_id"])
                # 끝나지 않은 같은 요청은 그때의 revision으로만 다시 받는다(_replay).
                revision = job["commands"].get(key, job)["revision"]
                self.command(caller, dict(command="message", request_id=key, job_id=job["job_id"], revision=revision,
                                          text=text))
            except _ChatUnavailable:
                raise                                  # 시간 초과 등: 이미 전달됐을 수 있어 짝을 둔다
            except ApiError as exc:
                if before is not None:
                    self._unpair_refused(before, head_topic_id, origin_key, key)
                # 지시 자체의 거절임을 밝힌다. 헤드 도구가 위의 409(같은 글의 두 번째 지시)와 가른다.
                _head_marked(exc, "refused")
                raise
        return {"topic_id": job["topic_id"], "title": job["title"], "reopened": reopen in job["commands"]}

    def _unpair_refused(self, before, head_topic_id, origin_key, key) -> None:
        """새로 맺은 짝의 지시가 확실히 거절됐다: 짝과 이번 글의 기록을 맺기 전(before)으로 되돌려 같은 글로 다른 개발에 지시할
        수 있게 한다. 그사이 지시가 전달됐거나 다른 글이 이 짝으로 지시했으면 둔다. 되돌리지 못해도 원래 오류를 막지 않는다."""
        try:
            with self._lock("job", before["server_id"], before["job_id"]):
                with self._txn() as db:
                    current = self._row(db, before["server_id"], job_id=before["job_id"])
                    if current is None or (current["head_topic_id"], current["head_origin"]) != (head_topic_id, origin_key) \
                            or current["commands"].get(key, {}).get("status") == "done":
                        return
                    commands = {k: v for k, v in current["commands"].items() if k != key or k in before["commands"]}
                    self._update(db, current, commands=commands, head_origin=before["head_origin"],
                                 decisions=self._restored(current["decisions"], before["decisions"], "told", "work"),
                                 **_UNPAIRED)
        except Exception:
            pass

    def _head_target(self, server_id, head_topic_id, origin_key, topic_id) -> tuple[dict, dict | None]:
        """지시를 보낼 작업을 정하고 짝을 확인·기록한다. (작업, 짝을 새로 맺었으면 맺기 전의 행)을 돌려준다."""
        with self._txn() as db:
            job = self._paired(db, server_id, head_topic_id)
            paired = job is not None
            if not paired:
                require(topic_id is not None, 409)
                row = db.execute("SELECT job_id FROM studio_jobs WHERE server_id=? AND mode='lead' AND topic_id=?",
                                 (server_id, topic_id)).fetchone()
                job = self._row(db, server_id, job_id=row["job_id"]) if row is not None else None
        if paired:
            require(topic_id in (None, job["topic_id"]), 409)
            job = self._settle_start(job)
            if job is None:
                raise ApiError(409, "conflict", HEAD_START_LOST, {})
            if not job["started"]:
                raise _ChatUnavailable()
        # 다른 헤드 주제의 짝은 시작 여부와 상관없이 409, 첫 전달이 실패한 작업은 없는 것과 같다.
        require(job is not None and (job["started"] or job["head_topic_id"] is not None), 404)
        with self._lock("job", server_id, job["job_id"]):
            with self._txn() as db:
                current = self._row(db, server_id, job_id=job["job_id"])
                require(current is not None, 404)
                require(not current["archived"] and current["state"] != "cancelled" and current["target"] == HEAD_TARGET,
                        409)
                message_id = self._message_id(server_id, "message", job["job_id"],
                                              self._head_key(server_id, head_topic_id, origin_key))
                return (self._pair(db, current, head_topic_id, origin_key, message_id),
                        current if current["head_topic_id"] is None else None)

    def _check_model(self, models, model, reasoning):
        if model is None:
            require(reasoning is None or any(reasoning in {r["id"] for r in m["reasoning"]} for m in models))
            return
        chosen = next((m for m in models if m["id"] == model), None)
        require(chosen is not None)
        require(reasoning is None or reasoning in {r["id"] for r in chosen["reasoning"]})

    def _message_id(self, server_id, *parts):
        return HEJO_MESSAGE_PREFIX + _sha([server_id, *parts])[:32]

    def _create_message(self, job):
        """작업을 만든 첫 글의 보낸 쪽 id."""
        return self._message_id(job["server_id"], "create", job["request_id"])

    def _lead_message_id(self, server_id, *parts):
        """개발팀장이 hejo_devroom(order·tell)으로 Paseo 세션에 보내는 메시지 id. `hejo-lead-` 접두라 timeline origin이
        lead다(hejo- 이름공간 안). 같은 부분이면 같은 id라 재전송은 한 번만 간다."""
        return LEAD_MESSAGE_PREFIX + _sha([server_id, *parts])[:32]

    def _start(self, job, body, checkout):
        if job["runtime"] == "paseo":
            return self._start_native(job, body, checkout)
        return self._start_isolated(job, body, checkout)

    def _start_native(self, job, body, checkout):
        """작업 사본 폴더를 가리키는 **새** Paseo 작업 공간(소유 작업 공간, 제목은 작업 제목)과 그 안의 주 세션을 만들며
        첫 요청을 함께 보낸다(도구 제한·추가 도구 없음). 작업마다 작업 공간이 따로다.

        같은 request_id·같은 메시지 ID로만 다시 부르므로 연결부의 중복 방지 키로 작업 공간 하나·세션 하나·첫 요청 한
        번이다. 만든 뒤 기록 전에 실패해도 재전송이 같은 키의 생성 기록으로 둘을 찾아 기록한다.
        """
        result = self._port("ensure_workspace_session", job["request_id"], cwd=checkout, title=job["title"],
                            model=job["model"], reasoning=job["reasoning"], prompt=body["prompt"],
                            message_id=self._message_id(job["server_id"], "create", job["request_id"]),
                            **_image_payload(body))
        require(_created(result), 503)
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current["session"] in (None, result["session"])
                    and current["workspace"] in (None, result["workspace"]), 503)
            self._update(db, current, session=result["session"], workspace=result["workspace"], started=1)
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
        if all(job["mode"] == "chat" for job in jobs):
            return self._list(caller, jobs)            # 대화 모드 작업은 연결부를 쓰지 않는다
        with self._shared():
            return self._list(caller, jobs)

    def _list(self, caller, jobs):
        jobs = self._sync_archive(jobs)               # 보관 확인이 맨 먼저(한 번에 읽는다)
        readiness, models = self._display_catalog()
        if readiness and readiness["state"] != "ready":
            models = []
        items = [self._render(self._live(job), [] if job["mode"] == "chat" else models) for job in jobs]
        result = {"items": items, "models": models, "lead": self._lead_info(caller.server_id, refresh=True)}
        if readiness is not None:
            result["readiness"] = readiness
        return result

    def _cmd_status(self, caller, body):
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        if job is None or job["mode"] == "chat":
            return self._status(caller, body, job)
        with self._shared():
            return self._status(caller, body, job)

    def _status(self, caller, body, job):
        view = self._live(job) if job else None
        authorize(caller, view, "status", body, self._targets())
        synced = self._sync_archive([job])[0]         # 이 작업에 손대기 전에 보관 확인
        if synced is not job:
            job, view = synced, self._live(synced)
        tab = body.get("tab")
        if job["mode"] == "chat":
            require(tab is None, 404)                 # 대화 모드에는 탭이 없다
            return self._status_chat(view)
        if tab is not None:
            return self._status_tab(job, view, tab)
        if job["mode"] == "lead":
            return self._status_lead(job, view)
        return self._status_develop(job, view)

    def _status_tab(self, job, view, tab):
        """status + tab. 주 세션이면 기존 응답에 tab·tab_questions만 더한다. 다른 탭이면 그 세션의 기록(순번표
        tabmaps[탭])과 대기 요청이고 changes는 비며 card 항목은 만들지 않는다. job은 평소와 같다."""
        shown = self._render(view, self._display_catalog()[1])
        require(tab in [t["id"] for t in shown["tabs"]], 404)
        if tab == job["session"] and job["mode"] != "lead":
            result = self._status_develop(job, view, shown=shown)
            return dict(result, tab=tab, tab_questions=result["job"]["questions"])
        # 팀장 작업은 주 세션 탭도 그 세션의 기록만이다(합친 팀장 기록은 tab 없는 조회).
        items = self._items(view) if tab == job["session"] else _call(self.connector.timeline, tab)
        require(isinstance(items, list), 503)
        entries = [(f"p:{k}", i) for k, i in flows.timeline_keyed(items, SUMMARY) if i["kind"] != "card"]
        timeline = self._sequenced(job, entries, seed=True, tab=tab, tabs=[t["id"] for t in shown["tabs"]])
        timeline, _ = self._redacted(job, timeline, changes=False)
        asked = flows.questions(self._port("pending_questions", tab))
        return {"job": shown, "timeline": timeline, "changes": {"files": [], "commits": []}, "tab": tab,
                "tab_questions": asked}

    def _status_develop(self, job, view, *, shown=None):
        """develop 작업의 status(주 세션). shown은 이미 만든 계약 job(탭 조회), 없으면 여기서 만든다."""
        # 파일 범위 제안은 이전 격리 작업만 쓴다. 다른 명령이 진행 중이면 다음 조회에서 확인한다.
        if job["runtime"] == "isolated" and not job.get("archived"):
            with self._try_lock("job", job["server_id"], job["job_id"]) as got:
                if got:
                    with self._txn() as db:
                        current = self._row(db, job["server_id"], job_id=job["job_id"])
                    require(current is not None, 404)
                    refreshed = self._refresh(current)
                    if refreshed is not None:
                        job, view, shown = refreshed, self._live(refreshed), None
        timeline = []
        if job["session"]:
            items = _call(self.connector.timeline, job["session"])
            require(isinstance(items, list), 503)
            # 플러그인 항목은 card, 상태 블록은 뒤따르는 report card로 옮긴다. runtime paseo 작업의 순번은 원본 키의
            # 저장 순번표로 정한다(조회 창이 바뀌어도 같은 항목은 같은 순번). 이전 격리 실행 작업은 flow.timeline 그대로다.
            keyed = flows.timeline_keyed(items, SUMMARY)
            if job["runtime"] == "paseo":
                timeline = self._sequenced(job, [(f"p:{k}", i) for k, i in keyed], seed=True)
            else:
                timeline = [i for _, i in keyed]
        timeline, changes = self._redacted(job, timeline)
        status_job = shown or self._render(view, self._display_catalog()[1])
        return {"job": self._status_evidence(view, status_job), "timeline": timeline, "changes": changes}

    def _status_evidence(self, view, shown):
        """권한과 탭을 확인한 주 작업 상세에서만 읽는다. 선택 모델은 실행 근거가 아니다."""
        session = view.get("session")
        snapshot = view.get("snapshot")
        if not session or not isinstance(snapshot, dict) or snapshot.get("exists") is not True:
            return shown
        result = dict(shown)
        execution = flows.primary_execution(snapshot, session=session)
        if execution is not None:
            result["execution"] = execution
        read = getattr(self.connector, "usage_gauge", None)
        if callable(read):
            try:
                gauge = read(session, clock=self.clock)
            except Exception:
                gauge = None
            if isinstance(gauge, dict):
                result["usage_gauge"] = gauge
        return result

    def _work_commit(self, job, checkout, branch) -> str | None:
        """작업이 만든 커밋: paseo 작업은 작업 사본의 HEAD(브랜치 이름을 보지 않는다), 이전 격리 실행 작업은 대상 브랜치."""
        return self.read_head(checkout) if job["runtime"] == "paseo" else self.read_head(checkout, branch)

    def _redacted(self, job, timeline, *, changes=True):
        """작업 사본 경로를 논리 대상으로 바꾼 timeline과 기준 커밋 이후 변경(files, commits). changes가 거짓이면
        변경은 읽지 않고 비운다(주 세션이 아닌 탭)."""
        found_changes = changes
        changes = {"files": [], "commits": []}
        target = self._targets().get(job["target"])
        if target is not None:
            checkout, branch, _ = self._target(self._targets(), job["target"])
            # 대상의 실제 저장소 위치는 응답에 쓰지 않는다(계약). 세션 메시지에 나온 작업 사본 경로는 논리 대상으로 바꾼다.
            timeline = _redact(timeline, checkout, "[" + job["target"] + "]")
            commit = self._work_commit(job, checkout, branch) if found_changes else None
            if commit and commit != job["base"]:
                found = self.read_changes(checkout, job["base"], commit)
                changes = {"files": found["files"], "commits": found["commits"]}
        else:
            # 대상이 정책에서 빠졌으면 작업 사본 경로를 모른다. 글(text·summary)의 절대·홈 경로를 모두 "…"로 가린다.
            timeline = [dict(i, **{k: flows.mask_paths(i[k]) for k in ("text", "summary") if isinstance(i.get(k), str)})
                        for i in timeline]
        return timeline, changes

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
                                         status=None, text=None, card=None, at=flows.stamp(item.get("at")),
                                         origin=None))
        return {"job": self._render(view, []), "timeline": timeline, "changes": {"files": [], "commits": []}}

    def _history(self, topic_id) -> list:
        """팀장 대화 기록. 연결에 history(시각·작성자 포함)가 없으면 messages로 대신한다(시각은 null)."""
        fn = getattr(self.chat, "history", None) if self.chat is not None else None
        name = "history" if callable(fn) else "messages"
        items = self._chat(name, topic_id)
        if not isinstance(items, list):
            raise _ChatUnavailable()
        return items

    def _status_lead(self, job, view):
        """팀장 작업 timeline: 팀장 대화(lead_message·relay) + Paseo 항목(v8 그대로) + 제안 카드를 합친다(lead.merge)."""
        entries = []
        if job["topic_id"] is not None:
            entries += leads.lead_items(self._history(job["topic_id"]), SUMMARY)
        if job["session"]:
            entries += [(f"p:{key}", item) for key, item in flows.timeline_keyed(self._items(view), SUMMARY)]
        entries += leads.proposal_items(job["proposals"])
        timeline = self._sequenced(job, entries)
        timeline, changes = self._redacted(job, timeline)
        shown = self._render(view, self._display_catalog()[1])
        return {"job": self._status_evidence(view, shown), "timeline": timeline, "changes": changes}

    def _sequenced(self, job, entries, *, seed: bool = False, tab: str | None = None, tabs=()) -> list[dict]:
        """(원본 키, 항목) → 작업별 순번표(seqmap, lead.merge)로 seq를 정한 항목들. 순번표만 바꾼다(updated_at·revision은
        그대로: 목록 순서와 앱 명령에 영향 없음). report 카드 id는 정해진 seq로 다시 쓴다(조회마다 같다).

        이전 순번표의 Paseo 키(p:{표시 seq})와 팀장 대화 키(m:{대화 순번})는 같은 항목의 원본 키로 옮긴다(업데이트 직후 새 항목으로 보이지 않게).
        seed면(develop 작업) 처음 보는 항목은 그 표시 seq(flow.timeline 규칙)가 지금까지의 최댓값보다 크면 그 값을
        쓴다(이전 응답의 순번과 이어지고, 창이 바뀌지 않는 한 예전과 같은 값이다).

        tab이 있으면(주 세션이 아닌 탭) 그 탭의 순번표 tabmaps[tab]을 쓴다. tabs(지금 탭 id들)에 없는 탭의 순번표는
        탭 수 한도를 넘을 때 버린다."""
        if tab is not None:
            return self._tab_sequenced(job, entries, tab, tabs)
        # BEGIN IMMEDIATE 뒤 최신 행을 읽고 순번 열만 갱신한다. 발주·전송의 외부 호출은 기다리지 않는다.
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current is not None, 404)
            stored = current["seqmap"] if isinstance(current["seqmap"], dict) else {}
            table = dict(stored)
            for key, item in entries:
                old = f"{key[:2]}{item.get('seq')}"
                if key.startswith(("p:", "m:")) and key not in table and type(table.get(old)) is int:
                    table[key] = table.pop(old)
            timeline, seqmap, changed = leads.merge(entries, table, prefer=seed)
            if changed or seqmap != stored:
                db.execute("UPDATE studio_jobs SET seqmap=? WHERE server_id=? AND job_id=?",
                           (json.dumps(seqmap, sort_keys=True), job["server_id"], job["job_id"]))
        return [dict(i, card=dict(i["card"], id=f"report_{i['seq']}"))
                if isinstance(i.get("card"), dict) and i["card"].get("kind") == "report" else i for i in timeline]

    def _tab_sequenced(self, job, entries, tab, tabs) -> list[dict]:
        # BEGIN IMMEDIATE 뒤 최신 행을 읽고 순번 열만 갱신한다. 발주·전송의 외부 호출은 기다리지 않는다.
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current is not None, 404)
            maps = current["tabmaps"] if isinstance(current["tabmaps"], dict) else {}
            stored = maps.get(tab) if isinstance(maps.get(tab), dict) else {}
            timeline, seqmap, changed = leads.merge(entries, stored, prefer=True)
            if changed or seqmap != stored:
                maps = dict(maps, **{tab: seqmap})
                if len(maps) > TAB_LIMIT:
                    maps = {k: v for k, v in maps.items() if k == tab or k in set(tabs)}
                db.execute("UPDATE studio_jobs SET tabmaps=? WHERE server_id=? AND job_id=?",
                           (json.dumps(maps, sort_keys=True), job["server_id"], job["job_id"]))
        return timeline

    # ---- 보관 확인(Paseo ↔ archived 열, 계약 6절 "개발 작업" 양방향) ----

    @staticmethod
    def _archive_target(job) -> tuple[str, str] | None:
        """보관 대상: 소유 작업 공간이 있으면 ("workspace", id), 이전 작업은 ("session", 주 세션), 세션이 없으면 None."""
        if job is None or job["mode"] == "chat":
            return None
        if job.get("workspace"):
            return ("workspace", job["workspace"])
        if job.get("session"):
            return ("session", job["session"])
        return None

    def _sync_archive(self, jobs: list, *, strict=False) -> list:
        """주제에 손대기 전에 Paseo의 보관 여부를 한 번에 읽어 저장값을 맞춘다(revision은 올리지 않는다).

        읽은 값이 None(읽지 못함·대상 없음)이면 저장값을 유지한다. 다를 때만 쓰고, 쓰기는 작업 잠금을 기다리지 않고
        잡았을 때만, 행의 revision·session·workspace가 읽기 전에 본 값과 같을 때만 한다(명령의 결과를 덮어쓰지 않는다).
        같은 순서의 작업 목록(바뀐 작업은 새 행)을 돌려준다."""
        wanted = list(dict.fromkeys(t for t in map(self._archive_target, jobs) if t is not None))
        found = {}
        if wanted:
            try:
                found = self.connector.archived_of(wanted)
            except Exception:
                found = {}
            found = found if isinstance(found, dict) else {}
        result = []
        for job in jobs:
            target = self._archive_target(job)
            value = found.get(target) if target is not None else None
            if strict and target is not None:
                require(isinstance(value, bool), 503)
            if not isinstance(value, bool) or bool(job["archived"]) == value:
                result.append(job)
                continue
            result.append(self._store_archived(job, value))
        return result

    def _store_archived(self, job, value: bool):
        with self._try_lock("job", job["server_id"], job["job_id"]) as got:
            if not got:
                # 명령이 작업을 쥐고 있다: 저장은 다음 조회가 맞춘다. 이번 처리에서는 Paseo에서 읽은 값으로 다뤄
                # 보관된 작업에 푸시 완료·진행 알림이 먼저 가지 않게 한다.
                return dict(job, archived=int(value))
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current is None:
                    return job
                if any(current[key] != job[key] for key in ("revision", "session", "workspace")):
                    return current                    # 읽은 뒤 바뀐 행: 오래된 읽기 값은 버린다
                if bool(current["archived"]) != value:
                    # updated_at은 그대로 둔다(목록 순서는 사용자의 명령으로만 바뀐다).
                    self._update(db, current, archived=int(value), updated_at=current["updated_at"])
                return self._row(db, job["server_id"], job_id=job["job_id"])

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
                if command in ("archive", "unarchive"):
                    # 끝나지 않은 보관·해제: 그 뒤 다른 명령이 끝났으면 409. 상태 판정만 그 명령 전 보관 값으로 본다
                    # (외부 보관은 됐는데 기록 전에 실패했거나 보관 확인이 먼저 맞춘 경우도 재전송이 성공한다).
                    require(seen["revision"] == job["revision"], 409)
                    view = self._live(dict(job, archived=0 if command == "archive" else 1))
                # 끝나지 않은 요청은 당시 revision으로 다시 판정받는다(배정·대상·상태 재검사는 그대로).
                authorize(caller, self._judged(dict(view, revision=seen["revision"]), command), command, body,
                          self._targets())
                return job, digest, seen
        view = self._live(job) if job else None
        authorize(caller, self._judged(view, command), command, body, self._targets())
        return job, digest, None

    @contextmanager
    def _alone(self, server_id, job_id):
        """작업을 쥐고 명령 하나를 돌린다. 푸시를 보내는 중이면 기다리지 않고 409다."""
        require(isinstance(job_id, str))
        require((server_id, job_id) not in self._pushing, 409)
        with self._lock("job", server_id, job_id):
            yield

    def _judged(self, view, command):
        """판정용 화면 사전. tab_stop은 지금 탭 목록이 있어야 capabilities를 판정한다."""
        if view is not None and command == "tab_stop" and not view.get("archived"):
            return dict(view, tabs=self._tabs(view))
        return view

    def _record(self, db, job, request_id, digest, status, revision, result=None, *, binding=None):
        commands = dict(job["commands"])
        commands[request_id] = dict(digest=digest, status=status, revision=revision, at=self.clock())
        if binding is not None:
            commands[request_id]["binding"] = binding
        if result is not None:
            commands[request_id]["result"] = result    # flow 결과. 같은 요청 재전송은 이 값을 그대로 돌려준다
        if len(commands) > _COMMAND_HISTORY:
            # 미확정 요청을 잊으면 나중에 같은 번호를 새 대상으로 보낼 수 있다.
            finished = [key for key, entry in commands.items() if key != request_id and entry["status"] == "done"]
            for key in sorted(finished, key=lambda k: commands[k]["at"])[:len(commands) - _COMMAND_HISTORY]:
                del commands[key]
        return commands

    def _mutate(self, caller, body, command, act, *, extra=None, values=None, check=None, keep=False, resumes=True):
        """판정 → (check) → 명령 기록(대기) → 연결부 호출 → 완료 기록과 revision+1. 실패하면 상태를 바꾸지 않는다.

        check는 기록 전에 부르는 추가 판정(입력 오류를 같은 request_id로 고쳐 보낼 수 있게 한다)이고 그 반환값을
        act의 두 번째 인자로 넘긴다. keep이면 act의 반환값을 명령 기록에 남겨 응답 result로 돌려준다.
        팀장 작업을 다시 움직이는 명령(_STILL과 resumes=False가 아닌 것)은 연결부를 부르기 전에 끝남을 지운다(_moving).
        """
        with self._alone(caller.server_id, body.get("job_id")):
            job, digest, seen = self._replay(caller, body, command, extra)
            if seen is not None and seen["status"] == "done":
                return dict({"job": self._job(job)}, **({"result": seen.get("result")} if keep else {}))
            context = check(job) if check is not None else None
            moves = job["mode"] == "lead" and resumes and command not in _STILL
            with self._moving(job) if moves else nullcontext(), self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                require(current["revision"] == job["revision"], 409)
                noted = self._resumed(current) if moves else {}
                if seen is None:
                    noted["commands"] = self._record(db, current, body["request_id"], digest, "pending",
                                                     current["revision"], binding=context[1] if command == "flow" else None)
                if noted:
                    self._update(db, current, **noted)
            outcome = None
            if act is not None:
                outcome = act(job, context) if check is not None else act(job)
            with self._txn() as db:
                current = self._row(db, caller.server_id, job_id=job["job_id"])
                receipt = current["commands"][body["request_id"]]
                commands = self._record(db, current, body["request_id"], digest, "done",
                                        receipt["revision"], result=outcome if keep else None, binding=receipt.get("binding"))
                # values가 함수면 잠금 안의 최신 행으로 계산한다(범위 확정·세대 교체).
                changes = values(current) if callable(values) else (values or {})
                self._update(db, current, revision=current["revision"] + 1, commands=commands, **changes)
                job = self._row(db, caller.server_id, job_id=job["job_id"])
        return dict({"job": self._job(job)}, **({"result": outcome} if keep else {}))

    def _cmd_message(self, caller, body):
        extra = dict(text=body.get("text"), model=body.get("model"), reasoning=body.get("reasoning"))
        if body.get("images"):
            extra["images"] = _image_marks(body)       # 사진이 없으면 이전 지문과 같다
        if body.get("access") is not None:
            extra["access"] = body["access"]           # 없으면 이전 지문과 같게 둔다
        if body.get("to") is not None:
            extra["to"] = body["to"]
        stored = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        tab = body.get("tab")
        if tab is not None:
            extra["tab"] = tab                         # 없으면 이전 지문과 같게 둔다
        # 팀장 작업의 탭은 모두 Paseo 세션이다(팀장 대화는 탭이 아니다). 주 세션 탭에서 보낸 글도 그 세션으로 간다.
        if stored is not None and tab is not None and (tab != stored["session"] or stored["mode"] == "lead"):
            return self._message_tab(caller, body, extra, tab)
        # 팀장 작업의 기본 받는 쪽은 팀장이다. 팀장에게 가는 글은 직원의 기본 모델을 쓰므로 모델·추론을 저장하지 않는다.
        to_lead = stored is not None and stored["mode"] == "lead" and body.get("to", "lead") == "lead"

        def check(job):
            if tab is not None:
                self._require_tab(job, tab)            # 주 세션 id여도 지금 탭 목록에 있어야 한다(보관 등)

        def act(job, _=None):
            if to_lead:
                require(job["topic_id"] is not None, 503)
                self._chat("send", job["topic_id"], job["lead"], body["text"],
                           client_message_id=self._message_id(job["server_id"], "message", job["job_id"],
                                                              body["request_id"]), written_by=caller.written_by)
                return
            if job["mode"] == "chat":
                # 모델·추론 지정은 판정에서 이미 422로 막았다. 직원의 기본 설정으로 일반 채팅 경로에 보낸다.
                require(job["topic_id"] is not None, 503)
                self._chat("send", job["topic_id"], job["developer"], body["text"],
                           client_message_id=self._message_id(job["server_id"], "message", job["job_id"],
                                                              body["request_id"]), written_by=caller.written_by)
                return
            models = self._catalog()
            require(models, 503)
            self._check_model(models, body.get("model"), body.get("reasoning"))
            _call(self.connector.send, job["session"], body["text"],
                  message_id=self._message_id(job["server_id"], "message", job["job_id"], body["request_id"]),
                  model=body.get("model"), reasoning=body.get("reasoning"), **_image_payload(body))

        values = {} if to_lead else {k: body[k] for k in ("model", "reasoning") if body.get(k) is not None}

        def changes(current):
            if to_lead:                                # 헤드의 지시였으면 전달이 끝난 이때 그 바탕 글을 쌓는다
                sent = self._message_id(current["server_id"], "message", current["job_id"], body["request_id"])
                return dict(decisions=self._told(current, sent))
            # 대화 모드와 Paseo 세션 작업은 권한 모드가 없다. 같은 입력창에서 오므로 거절하지 않고 무시한다.
            if current["mode"] == "chat" or current["runtime"] == "paseo" or body.get("access") is None:
                return values
            return dict(values, **self._access_values(current, body["access"]))

        return self._mutate(caller, body, "message", act, extra=extra, values=changes,
                            check=check if tab is not None else None, resumes=not to_lead)

    def _message_tab(self, caller, body, extra, tab):
        """탭의 세션에 글만 보낸다(주 세션이 아닌 탭, 팀장 작업은 주 세션 탭도). 모델·추론·권한은 판정에서 422다.
        그 세션에만 send 한 번."""
        def check(job):
            self._require_tab(job, tab)

        def act(job, _):
            _call(self.connector.send, tab, body["text"],
                  message_id=self._message_id(job["server_id"], "message", job["job_id"], body["request_id"]),
                  model=None, reasoning=None, **_image_payload(body))

        return self._mutate(caller, body, "message", act, extra=extra, check=check)

    def _cmd_pause(self, caller, body):
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        if job is not None and job["mode"] == "chat":
            # 대화 모드의 일시정지는 진행 중인 답만 멈춘다. 작업은 멈춤 상태가 되지 않고 waiting으로 돌아간다.
            return self._mutate(caller, body, "pause",
                                lambda job: self._chat("interrupt", job["topic_id"], job["developer"]))
        if job is not None and job["mode"] == "lead" and job["session"] is None:
            # 발주 전 팀장 작업도 팀장의 진행 중인 답만 멈춘다.
            return self._mutate(caller, body, "pause",
                                lambda job: self._chat("interrupt", job["topic_id"], job["lead"]))
        def act(job):
            # 멈추면 세션의 대기 질문도 끊긴다. 팀장에게 알린 질문이 사라져도 Paseo 앱의 답으로 알리지 않는다.
            added = self._note(job, relayed="question:")
            try:
                _call(self.connector.interrupt, job["session"])
            except BaseException:
                self._unnote(job, added)
                raise

        return self._mutate(caller, body, "pause", act, values=dict(state="paused"))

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
            if job["mode"] == "lead" and job["topic_id"] is not None:
                # 팀장이 답하는 중이면 그것도 멈춘다(실패해도 취소는 진행한다).
                try:
                    if self.chat.busy(job["topic_id"]) is True:
                        self.chat.interrupt(job["topic_id"], job["lead"])
                except Exception:
                    pass

        return self._mutate(caller, body, "cancel", act, values=dict(state="cancelled"))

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
        def values(current):
            # 다시 연 횟수(decisions.reopened)는 완료 알림 사건 키의 세대다(revision과 달리 제안·메시지로 오르지 않는다).
            count = current["decisions"].get("reopened")
            count = count if type(count) is int else 0
            commits, unsure = self._ended(current)
            absent = self._absent(current)
            if current["push_state"] == "pushed":
                # 올라간 커밋의 조상도 그 대상에 함께 올라갔으므로 없던 것의 기록은 버린다. 손으로 끝낸 것은 이어받는다.
                commits, unsure, absent = commits | {(current["last_push"] or {}).get("commit")}, None, []
            # 옛 행이라 끝냈던 커밋인지 모르는 것이 남았으면 적지 않는다. 다음에도 남은 것으로 가린다(_ended).
            decisions = (self._opened(current, count + 1, commits, absent) if unsure is None
                         else dict(current["decisions"], reopened=count + 1))
            return dict(state="active", completed=0, push_state=None, approval=None,
                        head_view=headlink.reopened(current), decisions=decisions)

        return self._mutate(caller, body, "reopen", None, values=values)

    # ---- 보관·보관 해제(사용자 결정 ②③⑤) ----

    def _cmd_archive(self, caller, body, *, check=None):
        return self._set_archived(caller, body, True, check=check)

    def _cmd_unarchive(self, caller, body):
        return self._set_archived(caller, body, False)

    def _set_archived(self, caller, body, value: bool, *, check=None):
        """보관 대상(소유 작업 공간 또는 이전 작업의 세션)에 연결부 archive/unarchive를 한 번 부른다. Paseo 보관 요청
        하나가 실행 중단과 보관을 함께 하므로 따로 interrupt를 보내지 않는다. 세션이 없는 작업은 진행 중인 답만 멈추고
        표시만 바꾼다. 저장된 state는 바꾸지 않는다. 판정 전에 보관 확인을 한 번 한다."""
        command = "archive" if value else "unarchive"
        if isinstance(body.get("job_id"), str):
            original = self._load(caller, body["job_id"])
            synced = self._sync_archive([original], strict=check is not None)[0]
            if check is not None:
                # 보관 확인 중 다른 명령이 잠금을 쥐면 _sync_archive는 저장하지 않은 관측값을 돌려줄 수 있다.
                with self._txn() as db:
                    current = self._row(db, caller.server_id, job_id=body["job_id"])
                    require(current is not None and current["revision"] == body["revision"]
                            and current["archived"] == synced["archived"]
                            and self._archive_target(current) == self._archive_target(original), 409)
                    if current["archived"]:
                        check(current, archived=True)
                        require((current["session"] or not current["order_digest"])
                                and current["push_state"] in (None, "pushed")
                                and (caller.server_id, current["job_id"]) not in self._pushing, 409)
                        # 이미 보관된 것을 확인한 요청도 이후 보관 해제 뒤 재전달되면 다시 닫지 않는다.
                        key = body["request_id"]
                        seen = current["commands"].get(key)
                        digest = _sha(dict(command=command, job_id=current["job_id"]))
                        require(seen is None or seen["digest"] == digest, 409)
                        if seen is None or seen["status"] == "pending":
                            commands = self._record(db, current, key, digest, "done", current["revision"])
                            self._update(db, current, commands=commands, updated_at=current["updated_at"])
                        return dict(already=True)

        def act(job, context=None):
            target = self._archive_target(job)
            if target is None:
                if value:
                    self._stop_answer(job)
                return
            fn = getattr(self.connector, command, None)
            require(fn is not None, 503)
            try:
                fn(target)                             # 연결부가 먼저 조회해 이미 목표 상태면 요청을 보내지 않는다
            except ApiError:
                raise
            except PaseoUnavailable as exc:
                # refused: 보관할 수 없는 작업 공간(Paseo 소유 임시 폴더 worktree). 보내지 않았다.
                require(getattr(exc, "code", None) != "refused", 409)
                if check is None and getattr(exc, "code", None) == "not_found":
                    return                             # Paseo에서 대상이 없어졌다: 보관할 것이 없으므로 표시만 바꾼다
                raise _unavailable() from None
            except Exception:
                raise _unavailable() from None
            if value and job["mode"] == "lead" and job["topic_id"] is not None:
                # 팀장 작업은 Paseo 보관 뒤 팀장의 진행 중인 답을 최선 시도로 멈춘다(실패해도 보관은 성공).
                try:
                    if self.chat.busy(job["topic_id"]) is True:
                        self.chat.interrupt(job["topic_id"], job["lead"])
                except Exception:
                    pass

        return self._mutate(caller, body, command, act, check=check, values=dict(archived=int(value)))

    def _stop_answer(self, job):
        """세션이 없는 작업(대화 모드, 발주 전 팀장 작업)의 진행 중인 답을 멈춘다. 확인·중단 실패는 503이다."""
        if job["topic_id"] is None:
            return
        busy = self._chat("busy", job["topic_id"])
        if not isinstance(busy, bool):
            raise _ChatUnavailable()
        if busy:
            self._chat("interrupt", job["topic_id"], job["developer"] if job["mode"] == "chat" else job["lead"])

    # ---- 세션 탭(사용자 결정 ⑤) ----

    def _cmd_tab_create(self, caller, body):
        """소유 작업 공간에 새 세션(탭)을 만들며 prompt를 첫 요청으로 보낸다. 같은 request_id는 세션 하나다."""
        extra = dict(prompt=body.get("prompt"), title=body.get("title"), model=body.get("model"),
                     reasoning=body.get("reasoning"))
        if body.get("images"):
            extra["images"] = _image_marks(body)       # 사진이 없으면 이전 지문과 같다

        def check(job):
            require(job.get("workspace") is not None, 409)
            # 끝나지 않은 같은 요청의 재전송은 한도를 다시 보지 않는다(이미 만든 세션이 탭 수에 들어 있을 수 있다).
            if body.get("request_id") not in job["commands"]:
                require(len(self._tab_ids(job)) < TAB_LIMIT, 409)
            checkout, _, _ = self._target(self._targets(), job["target"])
            if body.get("model") is not None or body.get("reasoning") is not None:
                models = self._catalog()
                require(models, 503)
                self._check_model(models, body.get("model"), body.get("reasoning"))
            return checkout

        def act(job, checkout):
            chosen = body.get("model") is not None
            model = body["model"] if chosen else job["model"]
            reasoning = body.get("reasoning") if chosen or body.get("reasoning") is not None else job["reasoning"]
            title = body["title"].strip() if isinstance(body.get("title"), str) else flows.summary(body["prompt"], 80)
            # 생성 키는 작업과 요청으로 정한다(명령 request_id는 작업마다 따로라 다른 작업의 같은 값과 겹치지 않게).
            result = self._port("ensure_tab", f"{job['job_id']}:{body['request_id']}", workspace=job["workspace"],
                                cwd=checkout, title=title, model=model, reasoning=reasoning, prompt=body["prompt"],
                                message_id=self._message_id(job["server_id"], "tab_create", job["job_id"],
                                                            body["request_id"]),
                                **_image_payload(body))
            require(isinstance(result, dict) and isinstance(result.get("session"), str) and result["session"], 503)
            return result["session"]

        out = self._mutate(caller, body, "tab_create", act, extra=extra, check=check, keep=True)
        return {"job": out["job"], "tab": out["result"]}

    def _cmd_image(self, caller, body):
        """세션 기록의 사진 하나를 읽는다(읽기 전용, revision 불변). tab 규칙은 status + tab과 같다.
        기록에 없는 id·업로드 폴더 밖·읽을 수 없는 파일은 연결부가 None을 돌려주고 404다."""
        job = self._load(caller, body["job_id"]) if isinstance(body.get("job_id"), str) else None
        authorize(caller, self._live(job) if job else None, "image", body, self._targets())
        session = job["session"]
        if body.get("tab") is not None:
            self._require_tab(job, body["tab"])
            session = body["tab"]
        found = self._port("image", session, body["image_id"])
        require(isinstance(found, dict) and isinstance(found.get("data"), bytes), 404)
        return {"image": {"id": found["id"], "name": found["name"], "mime": found["mime"], "size": len(found["data"]),
                          "data_base64": base64.b64encode(found["data"]).decode("ascii")}}

    def _cmd_tab_stop(self, caller, body):
        """주 세션이 아닌 탭의 실행을 멈춘다. 작업 state는 바꾸지 않는다(주 세션은 판정에서 422, pause를 쓴다)."""
        tab = body.get("tab")

        def check(job):
            self._require_tab(job, tab)

        def act(job, _):
            self._port("interrupt", tab)

        return self._mutate(caller, body, "tab_stop", act, extra=dict(tab=tab), check=check)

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

    def _note(self, job, keys=(), *, relayed: str | None = None):
        """HEJO가 직접 처리한 결정을 lead 작업 행(decisions.keys)에 남긴다. 플러그인·연결부 호출 전에 부른다
        (그 사이 진행 알림 주기가 같은 결정을 Paseo 앱의 결정으로 오인하지 않게). relayed가 접두("review:" 등)면
        이미 팀장에게 알린 그 종류의 대기 사건도 HEJO가 처리한 것으로 남긴다. updated_at·revision은 그대로다.
        이번에 새로 남긴 키 목록을 돌려준다(호출이 거절·실패하면 _unnote로 되돌린다)."""
        if job["mode"] != "lead":
            return []
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            if current is None:
                return []
            decisions = dict(current["decisions"])
            found = dict(decisions.get("keys") or {})
            wanted = list(keys)
            if relayed:
                wanted += [k for k in current["relays"] if k.startswith(relayed)]
            added = [k for k in dict.fromkeys(wanted) if k not in found]
            for key in added:
                found[key] = self.clock()
            # 넘치면 오래된 것부터 지우되, 팀장에게 알린 사건(relays)의 결정은 남긴다(지우면 Paseo 앱 결정으로 오인).
            found = _capped(found, set(current["relays"]) | set(added), _RELAY_KEEP)
            decisions["keys"] = found
            db.execute("UPDATE studio_jobs SET decisions=? WHERE server_id=? AND job_id=?",
                       (json.dumps(decisions, sort_keys=True), job["server_id"], job["job_id"]))
        return added

    def _unnote(self, job, keys) -> None:
        """_note가 남긴 결정 키를 지운다(HEJO 호출이 거절·실패해 실제로는 결정하지 않았을 때). 실패는 삼킨다."""
        if job["mode"] != "lead" or not keys:
            return
        try:
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current is None:
                    return
                decisions = dict(current["decisions"])
                found = {k: v for k, v in (decisions.get("keys") or {}).items() if k not in set(keys)}
                decisions["keys"] = found
                db.execute("UPDATE studio_jobs SET decisions=? WHERE server_id=? AND job_id=?",
                           (json.dumps(decisions, sort_keys=True), job["server_id"], job["job_id"]))
        except Exception:
            pass

    @staticmethod
    def _flow_binding(job, raw) -> dict:
        """최초 흐름, 작업 행, 계획·실행 세션 및 실행 세션 생성 전 모델 선택을 결속한다."""
        require(raw is not None and raw.get("planAgentId") == job["session"], 409)
        executor = raw.get("executeAgentId")
        require(executor is None or isinstance(executor, str) and executor, 409)
        selection = raw.get("selection")
        require(selection is None or isinstance(selection, dict), 409)
        # 표시 단계나 임시 조회 오류는 모델 배정에 영향을 주지 않는다.
        selected = None if selection is None else [selection.get(key) for key in ("provider", "model", "thinking")]
        require(selected is None or all(value is None or isinstance(value, str) for value in selected), 409)
        return dict(workflow_id=raw["id"], session=job["session"], generation=_sha([
            job["workspace"], job["revision"], job["model"], job["reasoning"], executor, selected,
        ]))

    def _cmd_flow(self, caller, body):
        def check(job):
            seen = job["commands"].get(body["request_id"])
            require(seen is None or seen.get("binding") is not None, 409)
            # 모델 조회나 서버 재시작 뒤에는 저장해 둔 자동 시작 요청도 보내기 직전에 다시 확인한다.
            request = (job["decisions"].get("autostart") or {}).get("request")
            automatic = body["action"] == "begin_development" and request and request["request_id"] == body["request_id"]
            if automatic:
                require(self._startable(job) is not None and request.get("binding") is not None, 409)
                flow = self._start_flow(job)
                require(flow is not None, 503)
                shown, raw = flow
                require(self._start_choice(shown, raw, request["request_id"]) != "user", 409)
            else:
                shown, raw = self._flow_now(job["session"])
                require(shown is not None, 409)
            binding = self._flow_binding(job, raw)
            require(seen is None or seen["binding"] == binding, 409)
            require(not automatic or request["binding"] == binding, 409)
            return shown, binding

        def act(job, context):
            with self._reader() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current is not None and not current["archived"] and current["state"] == job["state"], 409)
            shown, binding = check(current)
            require(binding == context[1], 409)
            workflow_id = binding["workflow_id"]
            # 흐름 명령은 지금 기다리는 검토 선택을 HEJO에서 처리한 것이다. 시작 선택은 begin_development만이다.
            keys = [f"review:{leads.review_mark(shown)}"]
            if body["action"] == "begin_development":
                keys.append(f"start:{workflow_id}")
            added = self._note(job, keys, relayed="review:")
            payload = dict(body["input"])
            if body["action"] == "begin_development":
                # 시작 선택의 version·requestId는 서버가 채운다. 플러그인은 requestId로 같은 시작을 한 번만 받는다.
                payload = {"id": workflow_id,
                           "choice": dict(payload, version=START_CONTRACT, requestId=body["request_id"])}
            else:
                payload["id"] = workflow_id
            try:
                output = self._invoke(FLOW_ACTIONS[body["action"]], payload)
            except BaseException:
                # 연결 실패(503)는 플러그인이 받았는지 모른다. 결정 기록은 되돌린다: 실제로 받았다면 그 결정이
                # Paseo 앱의 것으로 알려질 수 있지만, 남겨 두면 뒤의 Paseo 앱 결정 알림이 사라진다.
                self._unnote(job, added)
                raise
            if output is _REJECTED:
                self._unnote(job, added)                 # 플러그인이 거절했다: HEJO가 결정한 것이 아니다
                return {"ok": False, "detail": FLOW_REJECTED}
            output = output if isinstance(output, dict) else {}
            ok = output.get("ok") is True
            if not ok:
                self._unnote(job, added)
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
            return {"options": self._model_options({"provider": body["provider"]} if "provider" in body else {})}
        output = self._invoke("workflow.review-options", {"id": shown["workflow_id"]})
        require(output is not _REJECTED, 503)
        return {"options": flows.review_options(output)}

    def _model_options(self, payload: dict) -> dict:
        """플러그인의 실제 모델 목록 {models, error}. 읽지 못하면 503이다."""
        output = self._invoke("workflow.models", payload)
        require(output is not _REJECTED, 503)
        return flows.models(output)

    def flow_models(self, provider: str) -> list[dict]:
        """그 제공자의 실제 모델 목록 [{id, label, is_default, thinking}]. 작업이나 흐름이 없어도 읽는다. 막히는 호출이다."""
        return self._model_options({"provider": provider})["models"]

    def _cmd_question(self, caller, body):
        tab = body.get("tab")

        def target(job):
            return job["session"] if tab is None else tab

        def check(job):
            if tab is not None:
                self._require_tab(job, tab)            # 그 작업의 지금 탭이어야 한다(아니면 404, 답하지 않는다)
            # 지금 대기 중인 요청인지, 답이 그 요청의 모양에 맞는지 기록 전에 본다.
            pending = flows.questions(self._port("pending_questions", target(job)))
            found = next((q for q in pending if q["id"] == body["question_id"]), None)
            require(found is not None, 409)
            if "action_id" in body:
                require(body["action_id"] in {a["id"] for a in found["actions"]})
            else:
                require(found["kind"] == "question")
                require(set(body["answers"]) <= {q["question"] for q in found["questions"]})
            return None

        def act(job, _):
            # 진행 알림의 질문 판별은 주 세션 질문만 본다. 다른 탭의 답은 결정 기록에 남기지 않는다.
            main = target(job) == job["session"]
            added = self._note(job, [f"question:{body['question_id']}"]) if main else []
            try:
                self._port("answer_question", target(job), body["question_id"], answers=body.get("answers"),
                           action_id=body.get("action_id"))
            except BaseException:
                self._unnote(job, added)               # 답이 가지 않았다(또는 모름): HEJO의 답으로 남기지 않는다
                raise

        extra = dict(question_id=body.get("question_id"), answers=body.get("answers"), action_id=body.get("action_id"))
        if tab is not None:
            extra["tab"] = tab
        return self._mutate(caller, body, "question", act, check=check, extra=extra)

    # ---- 푸시(계약 6절 **푸시 검토**·**푸시 승인**·**푸시 완료**) ----
    # 길은 하나씩이다: 검사 _review, 승인 기록 _offer, 승인 _approve, 보내기 _send, 완료 판정 _arrived, 감시 _watch_pushes. 헤드 대화에
    # 보여 주기와 말로 한 지시는 ship.py가 맡고 이 길들을 그대로 쓴다.

    def _sharing(self, job, checkout, targets, live: bool) -> list[dict]:
        """같은 작업 사본을 쓰는 다른 작업의 행들."""
        with self._txn() as db:
            rows = db.execute(f"""SELECT job_id, target FROM studio_jobs WHERE server_id=? AND job_id<>?
                AND state NOT IN ('completed','cancelled') AND archived=0 AND mode<>'chat'
                AND {'(session IS NOT NULL OR order_digest IS NOT NULL)' if live else "NOT (mode='lead' AND session IS NULL)"}""",
                              (job["server_id"], job["job_id"])).fetchall()
            # 대화 모드 작업과 발주 전 팀장 작업은 작업 사본을 쓰지 않으므로 같은 사본을 쓰는 다른 작업으로 세지 않는다.
            # live면 세션이 있거나, 발주의 결과를 몰라(지문만 남음) 세션이 있을 수 있는 작업만 센다(발주 전 확인의 busy).
            return [self._row(db, job["server_id"], job_id=row["job_id"]) for row in rows
                    if _attr(targets.get(row["target"]), "checkout") == checkout]

    @_reading
    def _others(self, job, checkout, targets, *, live: bool = False) -> list[str]:
        """같은 작업 사본에서 진행 중인 다른 작업마다 그 사본 경로. 일이 끝났다고 지금 확인된 작업은 뺀다(_quiet, 연결부를 읽으므로
        쓰기 트랜잭션 밖에서 부른다)."""
        rows = self._sharing(job, checkout, targets, live)
        quiet = {row["job_id"]: row for row in rows if self._quiet(row)}
        if quiet:
            # 읽는 사이 다시 움직인 작업은 센다.
            rows = [row for row in self._sharing(job, checkout, targets, live) if row["job_id"] not in quiet
                    or not self._unmoved(row, quiet[row["job_id"]], "revision", "session")]
        return [checkout] * len(rows)

    @staticmethod
    def _flow_target(found: list, checkout: str, branch: str) -> tuple[str | None, list[str]]:
        """플러그인이 보고한 푸시 대상을 이 작업의 대상과 맞춘다. (대상 커밋 또는 None, 막힌 코드).

        대상은 정확히 하나(아니면 multiple_targets)이고 그 저장소의 실제 경로가 이 작업 target의 작업 사본이며
        원격·브랜치가 대상 정책과 같아야 한다(아니면 outside_target). 저장소 경로는 비교에만 쓰고 싣지 않는다.
        """
        if len(found) != 1:
            return None, ["multiple_targets"]
        target = found[0] if isinstance(found[0], dict) else {}
        repository, commit = target.get("repository"), target.get("commit")
        inside = (isinstance(repository, str) and os.path.isabs(repository)
                  and os.path.realpath(repository) == os.path.realpath(checkout)
                  and target.get("remote") == remote.REMOTE and target.get("branch") == branch and matches(commit, OBJECT))
        return (commit, []) if inside else (None, ["outside_target"])

    def _push_flow(self, job) -> dict | None:
        """푸시할 작업의 원본 흐름. 흐름이 없는 작업이면 None이고, 있는데 읽지 못했을 수 있으면 503이다."""
        if job["runtime"] != "paseo":
            return None
        state = self._port("flow_state", job["session"])
        raw = self._flow_of(state, job["session"])[2]
        require(self._flow_read(state, raw), 503)
        return raw

    def _push_source(self, raw, checkout, branch):
        """검사 중 흐름이 교체되거나 통합 대상이 달라졌는지 비교할 값."""
        return None if raw is None else (raw["id"], self._flow_target(leads.push_targets(raw), checkout, branch))

    def _check_push_source(self, job, raw, targets, review):
        """원격 및 파일 검사 뒤에 실제 작업 사본·흐름·HEAD를 다시 대조한다."""
        if review["conflicts"]:
            return
        checkout, branch, paths = self._target(targets, job["target"])
        if self._target(self._targets(), job["target"]) != (checkout, branch, paths):
            raise _stale()
        current = self._push_flow(job)
        if self._push_source(current, checkout, branch) != self._push_source(raw, checkout, branch):
            raise _stale()
        if self._work_commit(job, checkout, branch) != review["commit"]:
            raise _stale(push_reasons.reasons(["head_moved"], branch))

    def _check_push_pair(self, db, job):
        """헤드에게 내보내는 승인은 이 작업의 팀장 대화와 살아 있는 짝에만 묶인다."""
        head_topic, lead_topic = job["head_topic_id"], job["topic_id"]
        if head_topic is None or not self._has_topics(db):
            return
        require(head_topic != lead_topic and self.linked_job(db, lead_topic) == (job["server_id"], job["job_id"]), 409)
        found = db.execute("SELECT id FROM topics WHERE id IN (?,?) AND secret=0 AND archived=0",
                           (head_topic, lead_topic)).fetchall()
        require(len(found) == 2, 409)

    def _review(self, job, raw, targets, *, readable: bool | None = None, address: str | None = None) -> dict:
        """지금 다시 읽은 푸시 검사(계약 6절 **푸시 검토**의 push 객체에서 승인과 문장을 뺀 것). 저장하지도 보내지도 않는다.

        raw는 원본 흐름이다(없으면 작업이 만든 커밋을 본다). readable은 방금 원격을 새로 읽은 쪽이 주는 결과이고, 없으면 여기서
        새로 읽는다. address는 보낼 쪽이 방금 읽은 보내는 곳(remote.destination, 정해지지 않았으면 빈 문자열)이고, 없으면 여기서 읽는다.
        주소는 싣지 않고 지문만 checks_sha256에 넣는다. 그래서 다른 것이 모두 같아도 보내는 저장소가 바뀌면 보여 준 승인은 무효다.
        git과 연결부를 읽으므로 쓰기 트랜잭션 밖에서 부른다.
        """
        checkout, branch, paths = self._target(targets, job["target"])
        if raw is not None:
            commit, codes = self._flow_target(leads.push_targets(raw), checkout, branch)
        else:
            commit, codes = self._work_commit(job, checkout, branch), []
        codes = set(codes)
        if not codes:                                  # 대상이 하나로 정해져야 검사할 커밋이 있다
            if readable is None:
                readable = remote.read(checkout, branch) is not None
            # 이전 격리 실행 작업은 브랜치를, paseo 작업은 그 커밋을 본다. inspect는 원격을 읽지 않으므로 못 읽었으면 여기서 막는다.
            only = {"commit": commit or ""} if job["runtime"] == "paseo" else {}
            found = _call(self.inspect, checkout, branch, job["base"], list(paths), remote=remote.REMOTE,
                          others=self._others(job, checkout, targets), **only)
            require(isinstance(found, list) and all(isinstance(c, str) for c in found), 503)
            codes = set(found)
            if readable and address is None:
                address = remote.destination(checkout)
            if not readable:
                codes.add("remote_unknown")
            elif not address:                          # 읽어서 검사한 저장소가 아닌 곳으로 가거나 다른 곳에도 간다
                codes.add("remote_mismatch")
        changes = self.read_changes(checkout, job["base"], commit) if commit else dict(files=[], commits=[], ok=False)
        if changes["ok"] and not changes["commits"]:
            codes.add("no_changes")
        require(changes["ok"] or codes, 503)
        checks = [dict(name="policy", passed=True), dict(name="conflicts", passed=not codes),
                  dict(name="paths", passed=changes["ok"] and "outside_paths" not in codes),
                  dict(name="changes", passed=bool(changes["commits"]))]
        review = dict(target=job["target"], remote=remote.REMOTE, branch=branch, commit=commit, base=job["base"],
                      files=changes["files"], summary=f"커밋 {len(changes['commits'])}개, 파일 {len(changes['files'])}개",
                      checks=checks, conflicts=sorted(codes))
        return dict(review, checks_sha256=_sha(dict({k: review[k] for k in review if k != "summary"},
                                                    address_sha256=remote.fingerprint(address))))

    def _reasons(self, review, **device) -> list[dict]:
        """지금 푸시하지 못하는 이유의 문장들. 서명할 기기가 없는 것도 이유지만 검사(conflicts)는 아니다. device는 어느 기기를 셀지다
        (DeviceConsent.problem)."""
        problem = _call(self.consent.problem, **device)
        return push_reasons.reasons([*review["conflicts"], *([problem] if problem else [])], review["branch"])

    @staticmethod
    def _home(job) -> str | None:
        """승인을 보여 주는 대화: 짝인 헤드 주제, 짝이 없으면 팀장 대화."""
        return job["head_topic_id"] or job["topic_id"]

    def _flight(self, db, job) -> str | None:
        """개발의 번호(팀장 대화의 편명)."""
        topic = db.execute("SELECT flight_no FROM topics WHERE id=?",
                           (job["topic_id"],)).fetchone() if self._has_topics(db) else None
        return flight_code(topic["flight_no"]) if topic is not None else None

    def _offer(self, job, review, *, again: bool) -> dict:
        """검사한 결과로 승인 기록을 정해 적고 지금 행을 돌려준다. 검사가 깨끗할 때만 쓸 수 있는 기록이 있다. 검사하는 사이 작업이
        바뀌었으면 409다.

        보여 준 지 24시간이 지난 같은 내용은 again(검토 창을 열었거나 사용자가 다시 지시함)일 때만 새 기록이 된다."""
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current is not None and current["push_state"] is None
                    and self._unmoved(current, job, *_JOB_OBSERVED, told=True), 409)
            self._check_push_pair(db, current)
            stored = current["approval"]
            if review["conflicts"]:
                value = approvals.hidden(stored) if review["conflicts"] == ["remote_unknown"] else None
            else:
                fields = dict({k: review[k] for k in approvals.CHECKED}, job_id=current["job_id"],
                              developer=current["developer"], flight=self._flight(db, current),
                              topic_id=self._home(current), title=current["title"], shown_at=int(self.clock()))
                kept = not again and approvals.lapsed(stored, fields) and stored.get("message")
                value = stored if kept else approvals.show(stored, current["revision"], fields)
            if value != stored:
                self._update(db, current, approval=value, updated_at=current["updated_at"])
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _cmd_prepare_push(self, caller, body):
        with self._alone(caller.server_id, body.get("job_id")):
            job, targets = self._load(caller, body["job_id"]), self._targets()
            authorize(caller, self._live(job), "prepare_push", body, targets)
            # 연결부와 git은 쓰기 트랜잭션 밖에서 읽고, 안에서는 같은 revision인지 다시 보고 쓴다.
            raw = self._push_flow(job)
            review = self._review(job, raw, targets)
            reasons = self._reasons(review)
            self._check_push_source(job, raw, targets, review)
            job = self._offer(job, review, again=True)
            record = approvals.usable(job["approval"], job["revision"], self.clock())
            if record is not None and job["head_topic_id"] is not None:
                try:
                    self.ship.show(job, review)
                except ApiError:
                    pass                               # 검토 창에는 그대로 보인다. 헤드 대화에는 감시가 다시 넣는다
        return {"job": self._job(job), "push": dict(
            review, reasons=reasons, approval=record,
            expires_at=_iso(approvals.expires(record)) if record is not None else None)}

    def approve(self, caller: Caller, body: dict) -> dict:
        """보여 준 푸시 승인 하나를 등록된 기기의 서명으로 한 번 실행한다(계약 6절 **푸시 승인**). 말로 지시한 푸시(message_id)면 그
        글로 서명을 기다리는 요청이 있어야 한다."""
        check_shape("approve", body)
        if "message_id" not in body:
            return self._with_reason(lambda: self._approve(caller, body))
        return self._with_reason(lambda: self.ship.sign(body["approval_id"], body.get("consent"), body["message_id"],
                                                        caller=caller))

    def _approve(self, caller, body, sending: Callable[[], None] = lambda: None):
        """승인의 순서 하나. 버튼도 말도 이것을 돈다. sending은 모든 확인을 마치고 보내기 바로 앞에 부른다."""
        message_id = body.get("message_id")
        with self._txn() as db:
            job_id = approvals.owner(db, caller.server_id, body["approval_id"])
        require(job_id is not None, 409)
        key = (caller.server_id, job_id)
        with self._alone(*key):
            job, targets = self._load(caller, job_id), self._targets()
            authorize(caller, self._live(job), "approve", body, targets)
            record = approvals.usable(job["approval"], job["revision"], self.clock())
            require(record is not None and record["approval_id"] == body["approval_id"]
                    and record["topic_id"] == self._home(job), 409)
            # 버튼은 맥의 서명만 받는다.
            verify = self.consent.verify if message_id is None else partial(self.consent.verify, passkey=True)
            require(trusted(verify, job["developer"], "push", approvals.signed(record, message_id),
                            body.get("consent")) is True, 403)
            with self._guard:
                self._pushing.add(key)
            try:
                with self._txn() as db:
                    current = self._row(db, caller.server_id, job_id=job_id)
                    require(current is not None and self._unmoved(current, job, *_JOB_OBSERVED, "approval", told=True), 409)
                    self._check_push_pair(db, current)
                    approvals.spend(db, caller.server_id, current["approval"], message_id)
                    if job["head_topic_id"] is not None:
                        db.heads[job["head_topic_id"]] = None      # 보여 준 승인이 없어졌다
                job = self._send(job, record, targets, sending)
            finally:
                with self._guard:
                    self._pushing.discard(key)
        return {"job": self._job(job), "push": {"state": job["push_state"], "commit": record["commit"]}}

    def _send(self, job, record: dict, targets, sending) -> dict:
        """승인을 쓴 뒤의 순서: 다시 검사 → 플러그인의 푸시 준비 → 결과 불명 기록 → 한 번 보내기 → 완료 판정. 지금 행을 돌려준다.

        기록하기 전의 실패는 보내지 않은 것이라 오류이고, 그 뒤의 실패는 모두 결과 불명이다(감시가 이어서 확인한다).
        """
        raw = self._push_flow(job)
        checkout, _, _ = self._target(targets, job["target"])
        # 보낼 주소는 여기서 한 번만 읽는다. 승인과 맞춰 본 이 값으로만 보내고 메모리에만 둔다.
        address = remote.destination(checkout) or ""
        review = self._review(job, raw, targets, address=address)
        if review["conflicts"]:
            raise _stale(push_reasons.reasons(review["conflicts"], review["branch"]))
        changed = [k for k in approvals.CHECKED if review[k] != record[k]]
        if changed:
            # 커밋과 기준이 같고 막힌 것도 없으면 검사값에서 달라질 것은 보내는 주소뿐이다. 주소를 넣지 않던 이전 판의 승인도 여기서 걸린다.
            raise _stale(push_reasons.reasons(["remote_changed"], review["branch"]) if changed == ["checks_sha256"] else ())
        last = dict({k: record[k] for k in ("approval_id", "remote", "branch", "commit", "base")},
                    address_sha256=remote.fingerprint(address))
        if raw is not None:
            last["managed"] = self._managed(raw["id"], record, checkout, address)
        self._check_push_source(job, raw, targets, review)
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            if (current is None or current["push_state"] is not None
                    or not self._unmoved(current, job, *_JOB_OBSERVED, told=True)):
                raise _stale()
            self._check_push_pair(db, current)
            count, opened = current["decisions"].get("reopened"), {}
            if type(count) is int:
                # 옛 행이면 last_push를 덮어쓰기 전에 끝냈던 커밋을 적는다. 보내는 이 커밋이 그중 하나여도 끝냈던 사실은 그대로다.
                commits, unsure = self._ended(current)
                opened = dict(decisions=self._opened(current, count, commits | {unsure}, self._absent(current)))
            self._update(db, current, push_state="unknown", last_push=last, revision=current["revision"] + 1, **opened)
            job = self._row(db, job["server_id"], job_id=job["job_id"])
        sending()
        try:
            if raw is not None:
                self.connector.flow_invoke("workflow.push-execute", {
                    "id": last["managed"]["workflow_id"], "requestId": last["managed"]["id"], "approved": True})
            else:
                self.pusher(dict(job_id=job["job_id"], approval_id=record["approval_id"], target=record["target"],
                                 remote=record["remote"], branch=record["branch"], commit=record["commit"],
                                 base=record["base"], checkout=checkout, address=address))
        except Exception:
            pass                                       # 보냈는지는 답이 아니라 원격으로 정한다
        try:
            at = self._outlook(job, targets)
            if self._arrived(job, at, self._there(at)) and self._still_calm(job, at, self._targets()) is not None:
                with self._txn() as db:
                    job = self._landed(db, self._row(db, job["server_id"], job_id=job["job_id"]), at["commit"], at)
        except Exception:
            pass
        return job

    def _managed(self, workflow_id: str, record: dict, checkout: str, address: str) -> dict:
        """플러그인의 푸시 준비를 만들고 그 대상과 보낼 주소가 승인과 같은지 본다(address는 승인과 맞춰 본 주소다). 실행에 쓸 기록 id를
        돌려준다(플러그인은 이 id만 받는다)."""
        output = self._invoke("workflow.push-prepare", {"id": workflow_id})
        if output is _REJECTED:
            raise _stale()
        managed = flows.managed(output)
        require(managed is not None, 503)
        commit, _ = self._flow_target(managed["targets"], checkout, record["branch"])
        if managed["state"] != "prepared" or commit != record["commit"]:
            raise _stale()
        told = managed["targets"][0]["address_sha256"]     # 플러그인은 주소를 스스로 읽고, 준비한 그 주소로 보낸다
        if told != remote.fingerprint(address):
            raise _stale(push_reasons.reasons(["remote_changed" if told else "remote_unreported"], record["branch"]))
        return dict(workflow_id=workflow_id, id=managed["id"], epoch=managed["epoch"])

    @_reading
    def _outlook(self, job: dict, targets) -> dict:
        """푸시를 판정할 지금의 작업: 최종 커밋(정해지지 않았으면 None)과 그 브랜치, 확인할 주소(_address), 원본 흐름(raw), 사용자 결정
        대기(asks), 작업 공간의 모든 탭이 쉬고 있는지(calm. 읽지 못했으면 거짓). 주 세션은 실패했거나 사용자가 멈춘 것도 쉬는 것이다."""
        view = self._live(job)
        flow, _, raw, questions = self._observe(view)
        asking = questions or [t for t in self._tabs(view, len(questions)) if t["pending"] > 0]
        asks = leads.attention(flow, raw, asking, view["state"], ("prepare_push",) if view["state"] == "waiting" else ())
        checkout, branch, _ = self._target(targets, job["target"])
        if job["push_state"] == "unknown":
            commit, branch = job["last_push"]["commit"], job["last_push"]["branch"]
        else:
            commit, _ = self._flow_target(leads.push_targets(raw), checkout, branch)
        calm = self._push_calm(view, asks)
        address = None if commit is None else self._address(job, checkout)
        return dict(commit=commit, branch=branch, checkout=checkout, address=address, raw=raw, asks=asks, calm=calm)

    def _push_calm(self, view: dict, asks: str | None) -> bool:
        """푸시 감시와 안내 전달 때 모두 주 세션과 전체 탭이 쉬는지 확인한다."""
        read = view["runtime"] != "paseo" or all(view["read_ok"].values())
        resting = ("waiting", "failed", "paused")
        return (read and view["state"] in resting and asks in (None, "push")
                and leads.tabs_at_rest(self._all_tabs(view) or [], view["session"], main=resting))

    def _arrived(self, job: dict, at: dict, there: bool | None) -> bool:
        """원격에서 확인한 커밋으로 이 작업을 끝낼 수 있는지. 세션과 탭이 계속 쉬고 있는지는 _still_calm에서 따로 본다."""
        if there is not True or not at["calm"]:
            return False
        sent = job["push_state"] == "unknown"
        return (sent or not self._ended_with(job, at)) and self._made(job, at["checkout"], at["commit"], sent)

    def _still_calm(self, job: dict, at: dict, targets) -> dict | None:
        """원격을 읽은 뒤에도 같은 대상에서 쉬고 있으면 새 상태를 돌려준다. 승인해 보낸 것은 읽기로 정한 주소에서 판정한다."""
        now = self._outlook(job, targets)
        if (not now["calm"] or any(now[k] != at[k] for k in ("checkout", "branch", "commit"))
                or self._push_source(now["raw"], now["checkout"], now["branch"])
                != self._push_source(at["raw"], at["checkout"], at["branch"])
                or job["push_state"] != "unknown" and now["address"] != at["address"]):
            return None
        return now

    def _ended_with(self, job: dict, at: dict) -> bool:
        """이미 이 푸시로 끝낸 작업을 다시 열었는지. 다시 연 작업을 같은 커밋으로 도로 끝내지 않는다. 끝냈던 커밋이어도 다시 보내려 한 그
        대상에 없는 것을 확인했으면(_missing) 지금 거기 있는 것은 새로 올라온 푸시다. 다른 대상에 있는 것은 여전히 끝냈던 푸시다."""
        proof = self._proof(job, at)
        return proof not in self._absent(job) and (at["commit"] in self._ended(job)[0] or proof == job["landed"])

    @staticmethod
    def _opened(job: dict, count: int, commits: set, absent: list) -> dict:
        """count번째로 다시 연 작업의 decisions. commits는 그 전에 푸시로 끝냈던 커밋들이고 보내기로는 줄지 않는다. absent는 다시 연 뒤 보내려
        했지만 그 대상에 없는 것을 확인한 푸시들(_proof의 모양)이다."""
        return dict(job["decisions"], reopened=count, ended=dict(count=count, commits=sorted(commits - {None}), absent=absent))

    @staticmethod
    def _absent(job: dict) -> list:
        """적어 둔 absent. 횟수가 맞지 않으면(그 뒤 옛 서버가 끝내고 다시 열었다) 이번에 다시 연 뒤의 것이 아니므로 없는 것과 같다."""
        kept = job["decisions"].get("ended") or {}
        return kept.get("absent") or [] if kept.get("count") == job["decisions"].get("reopened") else []

    def _missing(self, job: dict, at: dict) -> dict:
        """보내려 한 그 대상에 그 커밋이 없는 것을 확인했다고 더한 decisions. 나중에 그 대상에 올라오면 끝난다. 다시 연 적이 없으면 그대로다.
        옛 행에서 전에 끝냈던 것인지 모르는 커밋은 끝냈던 것으로도 적어, 다른 대상에 있는 것으로는 끝나지 않게 한다."""
        count, absent, proof = job["decisions"].get("reopened"), self._absent(job), self._proof(job, at)
        if type(count) is not int:
            return job["decisions"]
        commits, unsure = self._ended(job)
        return self._opened(job, count, commits | {unsure}, absent if proof in absent else [*absent, proof])

    @staticmethod
    def _aimed(job: dict, at: dict) -> bool:
        """at이 마지막으로 보낸 푸시(last_push)의 그 대상인지. 보낸 주소를 적지 않던 옛 판의 푸시는 브랜치만 견준다."""
        last = job["last_push"]
        return last.get("branch") == at["branch"] and last.get("address_sha256") in (None, remote.fingerprint(at["address"]))

    @staticmethod
    def _ended(job: dict) -> tuple[set, str | None]:
        """다시 열기 전에 푸시로 끝냈던 커밋들과, 끝냈던 것인지 다 알지는 못하는 옛 행의 마지막 커밋(없으면 None). 답은 다시 열 때 적은
        decisions.ended다. 옛 서버가 연 행에는 그 기록이 없거나 횟수가 맞지 않고, last_push가 끝낸 푸시인지 다시 연 뒤의 시도인지 적혀 있지
        않으므로 남은 것으로 가린다. 시도였음을 알면 커밋들에 넣지 않고, 그것도 모르면 넣는다."""
        decisions, last = job["decisions"], job["last_push"] or {}
        count, kept = decisions.get("reopened"), decisions.get("ended") or {}
        if type(count) is not int:
            return set(), None                         # 다시 연 적이 없다
        commits = set(kept.get("commits") or ())
        if kept.get("count") == count:
            return commits, None
        commits |= {(job["landed"] or {}).get("commit")} - {None}
        commit, approval = last.get("commit"), last.get("approval_id")
        if commit is None or commit in commits:
            return commits, None
        told = set(job["relays"]).union(e["key"] for e in job["endings"])
        if approval is None or not told.isdisjoint((f"pushed:{approval}", f"pushed:{commit}")):
            return commits | {commit}, None            # 승인 없이 적힌 last_push는 바깥의 푸시로 끝낸 기록뿐이다
        # 승인·외부 전송 번호가 달라도 같은 커밋일 수 있다. 모든 끝남이 직접 완료나 다른 커밋으로 확인돼야 새 시도다.
        if sum(1 for k in told if _ENDED.fullmatch(k)) == count + (job["state"] == "completed"):
            return commits, commit
        return commits | {commit}, commit

    @staticmethod
    def _made(job: dict, checkout: str, commit: str, sent: bool) -> bool:
        """원격에 있는 그 커밋이 이 작업이 만든 것인지. sent는 HEJO가 승인받아 보낸 커밋인지다."""
        if job["base"] is None:
            return sent                                # 새 커밋인지 알 수 없으니 HEJO가 승인받아 보낸 것만 믿는다
        try:
            # 푸시 검사의 no_changes·base_moved와 같은 조건이다. 기준에서 갈라진 커밋은 이 작업이 만든 것이 아니다.
            return commit != job["base"] and remote.ancestor(checkout, job["base"], commit)
        except Exception:
            return False                               # 이어진 커밋인지 확인하지 못했다

    def _unsent(self, job: dict) -> bool:
        """결과를 모르는 푸시가 올라가지 않은 채 끝났는지. 원격에 없는 것을 확인한 뒤에 부른다. 플러그인이 아직 실행·확인 중이거나
        답하지 않으면 거짓이다. 서버가 직접 보낸 것은 보내는 중(_pushing)이 아니면 이미 끝났다."""
        managed = job["last_push"].get("managed")
        if managed is None:
            return True
        found = flows.managed(self._invoke("workflow.push-recheck", {"id": managed["workflow_id"],
                                                                     "requestId": managed["id"]}))
        return found is not None and found["id"] == managed["id"] and found["state"] in _UNSENT

    # ---- 푸시 감시 ----

    def _watch_pushes(self) -> None:
        """푸시를 기다리거나 결과를 모르는 작업을 오래 안 본 것부터 보고, 원격은 한 주기에 하나만 읽는다. 조회는 원격을 읽지 않는다."""
        with self._txn() as db:
            rows = db.execute("""SELECT server_id, job_id, target FROM studio_jobs WHERE session IS NOT NULL
                AND (runtime='paseo' OR push_state='unknown') AND state NOT IN ('completed', 'cancelled') AND archived=0
                ORDER BY updated_at, job_id""").fetchall()
        targets, now = self._targets(), self.clock()
        waiting = {(r["server_id"], r["job_id"]): _attr(targets.get(r["target"]), "checkout") for r in rows}
        for key in [k for k in list(self._watched) if k not in waiting]:
            self._watched.pop(key, None)               # 이제 볼 일이 없는 작업의 기억
        fresh = [k for k in waiting if k not in self._watched]
        looked = 0
        for key in fresh + list(self._watched):
            seen = self._watched.get(key) or {"read_at": None, "note": None}
            if (seen["read_at"] is not None and now - seen["read_at"] < _WATCH_EVERY
                    or now < self._resting.get(waiting[key], 0)):
                continue
            self._watched.pop(key, None)
            self._watched[key] = seen                  # 방금 본 작업이 맨 뒤다
            looked += 1
            try:
                self._watch_push(key, seen, targets, now)
            except Exception:
                pass                                   # 다음 차례에 다시 본다
            if seen["read_at"] == now:
                return
            if looked == _WATCH_JOBS:
                break
        self._watch_unconfirmed(targets, now)          # 이번 주기에 원격을 읽지 않았을 때만

    def _watch_unconfirmed(self, targets, now: float) -> None:
        """푸시 완료로 끝났지만 원격에서 확인한 기록이 없는 작업(옛 판이 끝냈다)을 최근 것부터 하나 확인한다. 원격에 있으면 기록만 더한다.
        다시 알리거나 revision을 올리지 않는다. 없거나 확인하지 못하면 완료로만 두고 한참 뒤에 다시 본다."""
        with self._txn() as db:
            found = [dict(r) for r in db.execute("""SELECT server_id, job_id, state, push_state, last_push, landed
                FROM studio_jobs WHERE state='completed' AND push_state='pushed' ORDER BY updated_at DESC, job_id""")]
            rows = [self._row(db, r["server_id"], job_id=r["job_id"]) for r in found if not headlink.landed(r)]
        jobs = {(job["server_id"], job["job_id"]): job for job in rows}
        self._unconfirmed = {k: until for k, until in self._unconfirmed.items() if k in jobs}
        for key, job in jobs.items():
            last = job["last_push"] or {}
            checkout, branch = (_attr(targets.get(job["target"]), k) for k in ("checkout", "branch"))
            branch = last.get("branch") or branch or "main"            # 흐름의 보고로 끝난 옛 행에는 브랜치가 없다
            if (checkout is None or not matches(last.get("commit"), OBJECT) or last.get("remote", remote.REMOTE) != remote.REMOTE
                    or now < self._unconfirmed.get(key, 0) or now < self._resting.get(checkout, 0)):
                continue
            self._unconfirmed[key] = now + _WATCH_AGAIN
            at = dict(checkout=checkout, branch=branch, commit=last["commit"], address=self._address(job, checkout))
            there = self._watch_there(at, now)
            if there and self._made(job, checkout, last["commit"], "approval_id" in last):
                self._confirm(job, self._proof(job, at))
            return

    def _watch_there(self, at: dict, now: float) -> bool | None:
        """감시의 _there. 읽지 못한 저장소는 쉬게 한다. 보낸 주소가 아니어서 읽지 않은 것은 저장소의 문제가 아니므로 쉬게 하지 않는다."""
        there = self._there(at, timeout=_WATCH_TIMEOUT)
        if there is None and at["address"] is not None:
            self._resting[at["checkout"]] = now + _WATCH_REST
        return there

    def _confirm(self, job: dict, proof: dict) -> None:
        """이미 끝낸 커밋의 확인을 해당 구판 알림에도 함께 적는다. 이후 푸시가 마지막 기록을 덮어도 알릴 수 있다."""
        def write(db, row):
            values = dict(landed=proof, updated_at=row["updated_at"])
            if row["endings"]:
                values["endings"] = leads.confirm_push_notices(row["endings"], row["last_push"], proof)
            self._update(db, row, **values)

        self._settle(job, write)

    def _watch_push(self, key, seen: dict, targets, now: float) -> None:
        """작업 하나를 본다: 올라갔으면 완료, 올라가지 않은 채 끝났으면 결과 불명을 풀고, 푸시를 기다리면 알릴 것을 정한다. 다시 연 작업이
        끝낸 커밋 그대로인데 그 대상을 확인한 기록이 없으면(옛 판이 끝냈거나 대상이 바뀜) 일하는 중이어도 확인해 기록만 더한다. 읽는 동안
        트랜잭션과 잠금을 쥐지 않는다."""
        seen["note"] = None                            # 이번 확인을 통과한 안내만 다음 주기에 보낸다
        with self._txn() as db:
            job = self._row(db, key[0], job_id=key[1])
        job = self._sync_archive([job])[0]             # 손대기 전에 보관 확인
        if job is None or job["archived"] or key in self._pushing:
            return
        at, sent, there = self._outlook(job, targets), job["push_state"] == "unknown", None
        proof = None if at["commit"] is None else self._proof(job, at)
        owed = proof is not None and not sent and proof != job["landed"] and self._ended_with(job, at)
        if not (sent or at["calm"] or owed):
            return
        notify = not sent and at["calm"] and job["mode"] == "lead" and at["asks"] == "push"
        current = at
        if at["commit"] is not None:
            seen["read_at"] = now
            there = self._watch_there(at, now)
            arrived = self._arrived(job, at, there)
            if owed and there and self._made(job, at["checkout"], at["commit"], "approval_id" in (job["last_push"] or {})):
                self._confirm(job, proof)
            if there is False and not sent and self._ended(job)[1] == at["commit"] and self._aimed(job, at):
                # 옛 행이다. 끝냈던 커밋이면 보낸 곳에 있을 텐데 없다. 다른 저장소에서 끝냈을 수도 있으므로 여기 없다는 것만 적는다.
                self._settle(job, lambda db, row: self._update(db, row, updated_at=row["updated_at"],
                                                               decisions=self._missing(row, at)))
            if sent and there is False and self._unsent(job):
                self._settle(job, lambda db, row: self._released(db, row, at))
            if not (arrived or notify):
                return
            targets = self._targets()
            current = self._still_calm(job, at, targets)
            if current is None:
                return
            if arrived:
                self._settle(job, lambda db, row: self._landed(db, row, at["commit"], at))
                return
        if notify and current["asks"] == "push":
            review = self._review(job, current["raw"], targets, readable=there is not None)
            self._check_push_source(job, current["raw"], targets, review)
            if job["head_topic_id"] is None:
                seen["note"] = self._push_note(current["raw"], review)
                return
            with self._try_lock("job", *key) as got:   # 짝인 작업은 팀장 대신 그 헤드 대화에 보여 준다
                if got:
                    self.ship.show(self._offer(job, review, again=False), review)

    def _settle(self, job: dict, write) -> None:
        """감시가 본 결과를 적는다. 명령이 작업을 쥐고 있거나 본 뒤로 행이 바뀌었으면 버린다(다음 차례에 다시 본다)."""
        with self._try_lock("job", job["server_id"], job["job_id"]) as got:
            if not got:
                return
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current is not None and self._unmoved(current, job, *_JOB_OBSERVED, "push_state", told=True):
                    write(db, current)

    def _push_note(self, raw: dict, review: dict) -> dict:
        """푸시를 기다리는 짝 없는 팀장 작업에서 알릴 것: {targets: 그때 보고된 대상, event: (사건 키, 글)}. 같은 대상과 같은 이유는 같은 키다."""
        targets, reasons = leads.push_targets(raw), self._reasons(review)
        if reasons:
            mark = [raw["id"], targets, [r["code"] for r in reasons]]
            text = leads.relay_text("푸시가 막혀 있어요", push_reasons.relay(reasons))
        else:
            mark = [raw["id"], review["commit"]]
            text = leads.relay_text("푸시 준비가 됐어요", "사용자가 푸시 카드에서 확인해야 보내져요. 바뀐 내용을 짧게 정리해 주세요.")
        return {"targets": targets, "event": (f"push:{leads.key_hash(mark)}", text)}

    # ---- 개발팀장 지정(사용자 결정 U11·U12) ----
    # 서버마다 한 명이다. 지정은 lead_set(사용자)과 dev_lead 고용(adopt_hired_lead, 지정이 없을 때만)으로만 바뀐다.

    def _admin(self, name, *args):
        """직원 관리 연결 호출. 연결이 없거나 실패하면 503이다."""
        fn = getattr(self.admin, name, None) if self.admin is not None else None
        return _call(fn, *args)

    def _lead_row(self, server_id) -> dict | None:
        with self._reader() as db:                     # 금고 직원 동기화가 같은 DB의 쓰기 트랜잭션 안에서 호출한다
            row = db.execute("SELECT profile, display_name FROM studio_leads WHERE server_id=?",
                             (server_id,)).fetchone()
        return dict(row) if row is not None else None

    @staticmethod
    def lead_in(db, server_id: str) -> str:
        """그 연결의 트랜잭션이 보는 지정된 팀장, 없으면 빈 글. 헤드 지정이 저장하는 자리에서 다시 볼 때 쓴다."""
        row = db.execute("SELECT profile FROM studio_leads WHERE server_id=?", (server_id,)).fetchone()
        return row["profile"] if row is not None else ""

    def _designated(self, server_id) -> str | None:
        found = self._lead_row(server_id)
        return found["profile"] if found is not None else None

    def routes_lead(self, server_id: str, profile: str) -> bool:
        """헤드가 이 직원에게 일을 넘기지 않고 개발실로 보내야 하는지: 지정된 팀장이고 Paseo가 있는 서버다(잠깐 꺼진 때도 참).
        다른 직원이면 준비 상태를 읽지 않는다."""
        return self._designated(server_id) == profile and self.readiness()["state"] != "paseo_missing"

    def _lead_info(self, server_id, *, refresh: bool = False) -> dict | None:
        """{profile, display_name} 또는 None. refresh면 관리 연결로 표시 이름을 다시 읽고, 없어진 직원이면 None이다."""
        found = self._lead_row(server_id)
        if found is None:
            return None
        name = found["display_name"] or found["profile"]
        if refresh and self.admin is not None:
            try:
                current = self.admin.display_name(found["profile"])
            except Exception:
                current = name                         # 읽지 못하면 저장된 이름으로 둔다
            if current is None:
                return None
            if isinstance(current, str) and current.strip():
                name = current.strip()
        return {"profile": found["profile"], "display_name": name}

    def _store_lead(self, db, server_id, profile, name):
        """지정을 저장한다(부르는 쪽의 쓰기 트랜잭션 안). 앞선 확인 뒤에 그 직원이 헤드가 됐으면 409이고 아무것도 저장되지 않는다."""
        self._admin("check_lead", profile, db)
        db.execute("""INSERT INTO studio_leads (server_id, profile, display_name, updated_at) VALUES (?,?,?,?)
            ON CONFLICT(server_id) DO UPDATE SET profile=excluded.profile, display_name=excluded.display_name,
            updated_at=excluded.updated_at""", (server_id, profile, name, _iso(self.clock())))

    def _cmd_lead(self, caller, body):
        authorize(caller, None, "lead", body, {})
        return {"lead": self._lead_info(caller.server_id, refresh=True)}

    def _cmd_lead_set(self, caller, body):
        """기존 직원을 팀장으로 지정한다: 새 팀장에게 hejo_devroom 툴셋을 켜고 이전 팀장의 툴셋을 끈 뒤 지정을 바꾼다."""
        authorize(caller, None, "lead_set", body, {})
        profile = body["profile"]
        digest = _sha(dict(command="lead_set", profile=profile))
        with self._lock("lead", caller.server_id):
            with self._txn() as db:
                seen = db.execute("SELECT digest FROM studio_lead_requests WHERE server_id=? AND request_id=?",
                                  (caller.server_id, body["request_id"])).fetchone()
            if seen is not None:
                require(seen["digest"] == digest, 409)
                return {"lead": self._lead_info(caller.server_id, refresh=True)}
            name = self._admin("display_name", profile)
            require(name is not None, 404)
            name = name.strip() if isinstance(name, str) and name.strip() else profile
            self._admin("check_lead", profile)
            previous = self._designated(caller.server_id)
            self._admin("set_toolset", profile, leads.DEVROOM_TOOLSET, True)
            replaced = previous if previous != profile else None
            if replaced is not None:
                try:
                    self._admin("set_toolset", replaced, leads.DEVROOM_TOOLSET, False)
                except ApiError:
                    self._revert_lead_tools(profile, None)
                    raise
            try:
                with self._txn() as db:
                    self._store_lead(db, caller.server_id, profile, name)
                    db.execute("INSERT INTO studio_lead_requests (server_id, request_id, digest) VALUES (?,?,?)",
                               (caller.server_id, body["request_id"], digest))
            except BaseException:
                self._revert_lead_tools(profile if previous != profile else None, replaced)
                raise
        return {"lead": {"profile": profile, "display_name": name}}

    def _revert_lead_tools(self, off, on) -> None:
        """지정을 바꾸지 못했을 때 새로 켠 툴셋을 끄고 끈 툴셋을 다시 켠다(최선 노력)."""
        for target, enabled in ((off, False), (on, True)):
            if target is not None:
                try:
                    self.admin.set_toolset(target, leads.DEVROOM_TOOLSET, enabled)
                except Exception:
                    pass

    def adopt_hired_lead(self, server_id: str, profile: str) -> dict | None:
        """고용 템플릿 dev_lead로 새 직원을 만든 뒤 부른다. 지정된 팀장이 없을 때만 그 직원이 팀장이 된다.

        툴셋은 고용 템플릿이 이미 켰으므로 여기서는 지정만 한다. 지정했으면 lead, 아니면 None. 팀장이 될 수 없는 직원(헤드로 지정된
        이름으로 다시 고용한 직원)이면 lead_set과 같은 409이고, 부르는 쪽은 고용을 그대로 둔다.
        """
        if not (isinstance(server_id, str) and server_id and leads.profile_name(profile)):
            return None
        with self._lock("lead", server_id):
            if self._designated(server_id) is not None:
                return None
            self._admin("check_lead", profile)
            name = profile
            if self.admin is not None:
                try:
                    found = self.admin.display_name(profile)
                except Exception:
                    found = None
                if isinstance(found, str) and found.strip():
                    name = found.strip()
            with self._txn() as db:
                self._store_lead(db, server_id, profile, name)
        return {"profile": profile, "display_name": name}

    # ---- 팀장 제안(proposal 명령) ----

    def _cmd_proposal(self, caller, body):
        """열린 제안만 accept·dismiss한다. trial accept는 수혜 직원과의 주제로 과제를 보낸다(답은 tick이 relay)."""
        sent: dict = {}
        accept = body.get("action") == "accept"

        def check(job):
            found = next((p for p in job["proposals"] if p["id"] == body["proposal_id"]), None)
            require(found is not None, 404)
            require(found["state"] == "open", 409)
            return found

        def act(job, found):
            if accept and found["kind"] == "trial":
                sent.update(self._send_trial(job, found))

        def values(current):
            proposals = []
            for p in current["proposals"]:
                p = dict(p)
                if p["id"] == body["proposal_id"]:
                    p.update(sent, state="accepted" if accept else "dismissed")
                proposals.append(p)
            return dict(proposals=proposals)

        return self._mutate(caller, body, "proposal", act, check=check, values=values,
                            extra=dict(proposal_id=body.get("proposal_id"), action=body.get("action")))

    def _trial_message(self, job, proposal):
        """시험 과제로 보낸 글의 보낸 쪽 id."""
        return self._message_id(job["server_id"], "trial", job["job_id"], proposal["id"])

    def _send_trial(self, job, proposal) -> dict:
        """과제를 보내고 제안에 남길 값을 준다: 그 주제와 보낸 글의 id. 팀장에게는 이 글에 이어진 답만 간다(_trial_events)."""
        beneficiary, task = proposal["data"]["beneficiary"], proposal["data"]["task"]
        topic = self._chat("open", beneficiary, f"시험 과제: {proposal['title']}"[:200],
                           key=f"{job['server_id']}:{job['job_id']}:trial:{proposal['id']}")
        if not isinstance(topic, str) or not topic:
            raise _ChatUnavailable()
        message = self._chat("send", topic, beneficiary, task, client_message_id=self._trial_message(job, proposal))
        return dict(topic=topic, message=message)

    # ---- 팀장 도구(hejo_devroom) 경계 ----
    # 도구 핸들러가 신원(lead_job_for)을 확인한 뒤 부른다. 결과는 경로·저장소 주소·인증 정보 없는 사전이고,
    # 거절은 ApiError(403·404·409·422·503)다. 시작 선택·질문 답·검토 선택·푸시·부여는 여기에 없다.

    def lead_job_for(self, server_id: str, profile: str, hermes_session: str) -> str | None:
        """호출 프로필이 지정된 팀장이고 Hermes 세션이 취소·보관되지 않은 lead 작업의 팀장 대화 세션이면 그 job_id.
        완료된 작업도 돌려준다(푸시 뒤 등록·부여 제안·현황 확인). 발주·전달처럼 진행 중이어야 하는 op는 각자 409로 막는다."""
        if not all(isinstance(v, str) and v for v in (server_id, profile, hermes_session)):
            return None
        if self._designated(server_id) != profile:
            return None
        try:
            topic = self.chat.topic_of_session(profile, hermes_session)
        except Exception:
            return None
        if not isinstance(topic, str) or not topic:
            return None
        with self._txn() as db:
            row = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND mode='lead' AND topic_id=?
                AND lead=? AND state != 'cancelled' ORDER BY updated_at DESC LIMIT 1""",
                             (server_id, topic, profile)).fetchone()
            job = self._row(db, server_id, job_id=row["job_id"]) if row is not None else None
        if job is None:
            return None
        # 보관된 작업은 살아 있는 작업이 아니다(팀장 도구가 작용하지 않는다). Paseo에서 먼저 보관됐을 수 있어 확인한다.
        job = self._sync_archive([job])[0]
        return None if job["archived"] else job["job_id"]

    def _lead_job(self, job_id, *, live: bool = False) -> dict:
        require(isinstance(job_id, str) and job_id, 404)
        with self._txn() as db:
            row = db.execute("SELECT server_id FROM studio_jobs WHERE job_id=? AND mode='lead'", (job_id,)).fetchone()
            job = self._row(db, row["server_id"], job_id=job_id) if row is not None else None
        require(job is not None, 404)
        require(not job["archived"], 409)              # 보관된 작업에는 팀장 도구가 작용하지 않는다
        if live:
            require(job["state"] not in _TERMINAL, 409)
        return job

    def _clean(self, job, value):
        """팀장에게 돌려줄 값에서 작업 사본 경로를 논리 대상으로 바꾼다."""
        target = self._targets().get(job["target"])
        checkout = _attr(target, "checkout")
        return _redact(value, checkout, "[" + job["target"] + "]") if isinstance(checkout, str) else value

    def lead_order(self, job_id: str, *, title, target, beneficiary=None, brief, model=None, reasoning=None) -> dict:
        """이 작업의 새 Paseo 작업 공간과 주 세션을 한 번 만들며 요청서(brief)를 첫 요청으로 보낸다. 두 번째 발주는 409다.

        model은 Paseo 모델 id 문자열 또는 {provider, model, thinking}이다(thinking은 reasoning이 없을 때 쓴다). 실제로 쓰는 값은
        _planner가 정한다. 같은 값으로 다시 부르면(연결이 끊겨 세션이 아직 없을 때) 같은 키로만 다시 보낸다.
        헤드 주제와 짝인 작업의 대상은 public뿐이다(403). 요청이 아니라 사정 때문에 멈추면 오류 상세의 hold에 사유 코드를
        싣고 짝인 작업에는 적어 둔다.
        """
        job = self._lead_job(job_id, live=True)
        title = leads.title_of(title)
        require(title is not None and len(title) <= 200)
        require(target in TARGETS)
        beneficiary = job["beneficiary"] if beneficiary is None else beneficiary
        require(leads.profile_name(beneficiary) is not None)
        require(isinstance(brief, str) and brief.strip() and len(brief) <= TEXT_LIMIT and "\x00" not in brief)
        if isinstance(model, dict):
            reasoning = reasoning if reasoning is not None else model.get("thinking")
            model = model.get("model")
        require(model is None or (isinstance(model, str) and model.strip()))
        require(reasoning is None or (isinstance(reasoning, str) and reasoning.strip()))
        if self.admin is not None:
            require(self._admin("display_name", beneficiary) is not None, 404)
        digest = _sha(dict(title=title, target=target, beneficiary=beneficiary, brief=brief, model=model,
                           reasoning=reasoning))
        with self._lock("job", job["server_id"], job["job_id"]):
            job = self._lead_job(job_id, live=True)
            require(job["head_topic_id"] is None or target == HEAD_TARGET, 403)
            require(job["state"] != "paused", 409)
            require(job["session"] is None and job["order_digest"] in (None, digest), 409)
            try:
                result = self._order(job, digest, title=title, target=target, beneficiary=beneficiary, brief=brief,
                                     model=model, reasoning=reasoning)
            except ApiError as exc:
                self._hold(job, exc.details)
                raise
        out = dict(self.lead_status(job_id), ordered_now=True)
        if result.get("created") is False:
            # 같은 생성 키의 세션이 이미 있었다: 그 세션의 첫 요청은 처음 보낸 요청서다(이번 요청서는 보내지 않았다).
            out.update(ordered_now=False, already_ordered=True,
                       note="이 작업의 Paseo 세션이 이미 있어 처음 보낸 요청서로 발주된 상태예요. 이번 요청서는 보내지 "
                            "않았어요. 더 알릴 것은 tell로 보내세요.")
        return out

    def _order(self, job, digest, *, target, **values) -> dict:
        """발주 준비를 확인하고 작업 공간·세션을 연다(작업 잠금 안). 연결부의 생성 결과를 돌려준다."""
        readiness = self.readiness()
        if readiness["state"] != "ready":
            raise _held("not_ready", reason=readiness["state"])
        targets = self._targets()
        require(target in targets, 403)
        checkout, branch, paths = self._target(targets, target)
        if not os.path.isdir(checkout):
            raise _held("not_ready")
        models = self._catalog()
        if not models:
            raise _held("not_ready")
        model, reasoning, settled = self._planner(job, values["model"], values["reasoning"])
        try:
            self._check_model(models, model, reasoning)
        except ApiError:
            if not settled:
                raise
            # 사용자가 정한 모델을 쓸 수 없다. 다른 모델로 바꾸지 않고 멈춘다.
            if self._starting(job) is not None:
                notice = leads.unopened_notice(job["title"], job["decisions"]["autostart"]["values"]["plan"])
                self._mark_start(job, end="stopped", notice=notice)
            raise _held("order_failed") from None
        values.update(model=model, reasoning=reasoning)
        if target != HEAD_TARGET:
            return self._open_order(job, digest, checkout, branch, paths, target=target, **values)
        # 확인부터 작업 공간을 여는 데까지 대상 사본마다 하나만 돈다. 잠금 순서는 작업 → 대상 사본이고 여기서만 잡는다.
        with self._lock("checkout", job["server_id"], checkout):
            # 지문이 남은 작업은 결과를 모르는 발주의 재시도다. 이미 세션이 이 사본을 쓰고 있을 수 있으니 사본을 다시 맞추지 않는다.
            if self._base_sync is not None and job["order_digest"] is None:
                place = (job["server_id"], checkout)
                with self._sync_guard:
                    self._syncing.add(place)           # 확인하는 동안 끝난 작업이 다시 움직이지 못하게 한다(_moving)
                try:
                    _call(self._base_sync, targets[target], bool(self._others(job, checkout, targets, live=True)))
                finally:
                    with self._sync_guard:
                        self._syncing.discard(place)
            return self._open_order(job, digest, checkout, branch, paths, target=target, **values)

    def _planner(self, job, model, reasoning) -> tuple[str | None, str | None, bool]:
        """개발 세션의 (모델, 추론, 사용자가 정해 둔 값인지). 헤드가 맡긴 개발은 허락한 값이고, 그 밖은 팀장이 적은 값, 없으면 개발
        기본값이다. 결과를 모르는 발주를 다시 하면 처음 보낸 값 그대로다."""
        if job["order_digest"] is not None:
            return job["model"], job["reasoning"], False
        allowed = job["decisions"].get("autostart")
        if allowed is None and (model is not None or self.defaults is None):
            return model, reasoning, False
        plan = (allowed or self.defaults.get())["values"]["plan"]
        if allowed is None and reasoning is not None:
            return plan["model"], reasoning, False
        return plan["model"], plan["thinking"] or None, True   # 추론을 고를 수 없는 모델의 추론은 빈 글이다

    def _open_order(self, job, digest, checkout, branch, paths, *, title, target, beneficiary, brief, model,
                    reasoning) -> dict:
        base = self.read_head(checkout, branch)
        restore = None
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            marks = {}
            if "ordered_at" not in current["decisions"]:
                # 발주 시각. 이보다 이른 Paseo 기록은 팀장에게 Paseo 앱 직접 지시로 알리지 않는다.
                marks["ordered_at"] = self.clock()
            if current["order_digest"] is None:
                # 일의 출처. 결과를 모른 채 끊겨도 처음 보낸 요청서의 출처가 남는다.
                before, marks["work"] = current["decisions"], self._work(current)
            values = dict(order_digest=digest, **self._resumed(current, **marks))
            if current["order_digest"] is None:
                # 세션 생성이 실패하면 이 값으로 되돌려 고친 요청서로 다시 발주할 수 있게 한다.
                restore = {k: current[k] for k in ("title", "target", "beneficiary", "paths", "base", "model",
                                                   "reasoning")}
                values.update(title=title, target=target, beneficiary=beneficiary, paths=list(paths),
                              base=base, model=model, reasoning=reasoning)
            self._update(db, current, **values)
            job = self._row(db, job["server_id"], job_id=job["job_id"])
        # 작업 공간·세션 생성 키는 작업의 request_id라 몇 번을 다시 불러도 작업 공간·세션은 하나다(응답이 끊겨 이미
        # 만들어졌으면 같은 키로 그것을 찾는다. 그때 첫 요청은 처음 보낸 것 그대로다). 발주마다 새 작업 공간이다.
        definite = False
        try:
            fn = getattr(self.connector, "ensure_workspace_session", None)
            require(fn is not None, 503)
            result = fn(job["request_id"], cwd=checkout, title=job["title"], model=job["model"],
                        reasoning=job["reasoning"], prompt=brief,
                        message_id=self._lead_message_id(job["server_id"], "order", job["job_id"]))
        except ApiError:
            raise
        except PaseoUnavailable as exc:
            definite = _creation_failed(exc)
            raise (_held("order_failed") if definite else _unavailable()) from None
        except (ValueError, TypeError):
            definite = True                           # 연결 전 입력 검사에서 막혔다
            raise _held("order_failed") from None
        except Exception:
            raise _unavailable() from None
        finally:
            if definite and restore is not None:
                # 세션이 만들어지지 않았음이 확실할 때만 되돌린다: 고친 요청서·대상으로 다시 발주할 수 있다.
                # 결과 불명(응답 유실·시간 초과·연결 끊김)이면 지문을 남겨 같은 본문 재시도만 받는다(다른 본문 409).
                with self._txn() as db:
                    current = self._row(db, job["server_id"], job_id=job["job_id"])
                    if current is not None and current["session"] is None and current["order_digest"] == digest:
                        self._update(db, current, order_digest=None, **restore,
                                     decisions=self._restored(current["decisions"], before, "work"))
        require(_created(result), 503)
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current["session"] in (None, result["session"])
                    and current["workspace"] in (None, result["workspace"]), 503)
            decisions = current["decisions"]
            if result.get("created") is not False:     # 이미 있던 세션이면 그 일은 처음 보낸 요청서의 것이다
                decisions = dict(decisions, work=self._work(current))
            self._update(db, current, session=result["session"], workspace=result["workspace"], head_hold=None,
                         decisions=decisions)
        return result

    def _hold(self, job, details) -> None:
        """발주가 멈춘 사유를 짝인 작업에 적는다(revision·updated_at은 그대로). 적지 못해도 원래 오류를 막지 않는다."""
        code = details.get("hold") if isinstance(details, dict) else None
        if code not in headlink.HOLD_TEXT:
            return
        try:
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current is not None and current["head_topic_id"] is not None:
                    self._update(db, current, head_hold=code, updated_at=current["updated_at"])
        except Exception:
            pass

    @_reading
    def lead_status(self, job_id: str) -> dict:
        """상태·흐름 요약·주의 필요·대기 질문·마지막 보고·변경 파일·푸시 준비·제안. 경로 값은 싣지 않는다."""
        job = self._lead_job(job_id)
        view = self._live(job)
        shown = self._render(view, [])
        flow = {k: v for k, v in shown["flow"].items() if k != "workflow_id"} if shown["flow"] else None
        report = None
        if job["session"] and job["state"] not in _TERMINAL:
            try:
                report = self._last_report(view)
            except Exception:
                pass
        try:
            _, changes = self._redacted(job, [])
        except Exception:
            changes = {"files": [], "commits": []}
        questions = [{"id": q["id"], "kind": q["kind"], "title": q["title"],
                      "questions": [{"question": x["question"], "header": x["header"],
                                     "options": [o["label"] for o in x["options"]]} for x in q["questions"]],
                      "actions": [a["label"] for a in q["actions"]]} for q in shown["questions"]]
        # 푸시 완료는 서버가 원격에서 확인한 것만 말한다. 흐름만 올렸다고 하면 확인하는 중이다.
        said = job["push_state"] if job["push_state"] == "unknown" else (flow or {}).get("push_state")
        push = "pushed" if shown.get("pushed") else "checking" if said == "pushed" else said
        result = dict(
            state=shown["state"], busy=shown["busy"], ordered=job["session"] is not None, title=job["title"],
            target=job["target"], beneficiary=job["beneficiary"], attention=shown["attention"], flow=flow,
            flow_note=shown["flow_note"], questions=questions, last_report=report,
            changes={"files": list(changes["files"])[:100], "commits": len(changes["commits"])},
            push={"ready": shown["attention"] == "push", "can_prepare": "prepare_push" in shown["capabilities"],
                  "state": push},
            proposals=shown["proposals"], hold=headlink.HOLD_TEXT.get(job["head_hold"]))
        return self._clean(job, result)

    def lead_read(self, job_id: str, limit: int = 20) -> dict:
        """최근 Paseo 기록(kind, actor, summary, text 앞부분, card 종류·보고). 발주 전이면 빈 목록이다."""
        job = self._lead_job(job_id)
        require(type(limit) is int and 1 <= limit <= 100)
        if not job["session"]:
            return {"ordered": False, "items": []}
        items = flows.timeline(self._port("timeline", job["session"]), SUMMARY)[-limit:]
        shown = []
        for item in items:
            entry = dict(kind=item["kind"], actor=item["actor"], summary=item["summary"], at=item["at"])
            if item["origin"] is not None:
                entry["origin"] = item["origin"]          # 보낸 곳(hejo·workflow·paseo). paseo는 사용자의 Paseo 앱 직접 지시
            if item["text"] is not None:
                entry["text"] = item["text"][:2000]
            if item["card"] is not None:
                entry["card"] = item["card"]["kind"]
                if item["card"]["kind"] == "report":
                    entry["report"] = item["card"]["data"]
            shown.append(entry)
        return self._clean(job, {"ordered": True, "items": shown})

    def lead_tell(self, job_id: str, text: str, key: str) -> dict:
        """Paseo 세션에 메시지를 보낸다. 같은 key는 같은 메시지 ID(hejo-lead- 접두)라 한 번만 간다.
        세션이 없거나 작업이 멈춤(paused)이면 409다. 방금 읽은 끝남을 감시가 아직 못 봤으면 지금까지의 출처로 먼저 적는다."""
        job = self._lead_job(job_id, live=True)
        require(isinstance(text, str) and text.strip() and len(text) <= TEXT_LIMIT and "\x00" not in text)
        require(isinstance(key, str) and key and len(key) <= 512)
        require(job["session"] is not None and job["state"] != "paused", 409)
        # 사용자 결정 대기 중(attention start·question·review·push)에는 팀장이 세션에 보내지 않는다(사용자 결정
        # 2026-12-15). status와 같은 _render 결과로 판정하고, 흐름·대기 요청을 읽지 못하면 보내지 않는다(503).
        view = self._live(job)
        shown = self._render(view, [])
        read_ok = view.get("read_ok") or {}
        require(read_ok.get("flow") and read_ok.get("questions"), 503)
        require(shown["attention"] not in leads.DECISION_ATTENTIONS, 409)
        finish = self._finish(job, view)
        with self._lock("job", job["server_id"], job_id):
            current = self._lead_job(job_id, live=True)
            require(current["revision"] == job["revision"] and current["session"] == job["session"], 409)
            with self._moving(current), self._txn() as db:
                before = self._row(db, job["server_id"], job_id=job_id)
                ended = self._finish_values(before, finish) if self._unmoved(before, job, "state", "session") else {}
                self._update(db, before, updated_at=before["updated_at"], **ended,
                             **self._resumed(before, work=self._work(before)))
            try:
                self.connector.send(job["session"], text, model=None, reasoning=None,
                                    message_id=self._lead_message_id(job["server_id"], "tell", job["job_id"], key))
            except Exception as exc:
                if isinstance(exc, (ValueError, TypeError)) or _creation_failed(exc):
                    # 보내지 않았음이 확실하다. 결과를 모르면 갔을 수 있으므로 새 출처를 둔다.
                    with self._txn() as db:
                        current = self._row(db, job["server_id"], job_id=job_id)
                        self._update(db, current, updated_at=current["updated_at"],
                                     decisions=self._restored(current["decisions"], before["decisions"], "work"))
                if isinstance(exc, ApiError):
                    raise
                raise _unavailable() from None
        return {"sent": True}

    def lead_knowledge(self, job_id: str, do: str, **args) -> dict:
        """헤드 기억 가운데 「HEJO 개발」 구역 안의 것(계약 1.9.1절 knowledge). 읽기만 한다."""
        return self.reads.ask_knowledge(self._lead_job(job_id), do, **args)

    def lead_branch(self, job_id: str, **args) -> dict:
        return self.reads.ask_branch(self._lead_job(job_id), **args)

    @_reading
    def lead_material(self, job_id: str, **args) -> dict:
        """이 개발에서 읽을 문서·코드·계획·대화·보고(계약 1.9.1절 material). 읽기만 한다."""
        return self.reads.ask_material(self._lead_job(job_id), **args)

    def zone_links(self) -> DevLinks:
        """서버가 확인한 개발과 대화의 연결. 헤드의 구역 판정이 쓴다(조립부가 Scope.dev_links에 넣는다)."""
        return self.reads.zone_links()

    def lead_talk(self, topic_id: str, profile: str) -> bool:
        """그 주제가 그 직원의 개발팀장 대화인지. 취소·보관했거나 그 뒤 팀장이 바뀐 작업의 대화도 그렇다. 헤드로 답하는지의 판정이
        쓴다(조립부가 Scope.lead_talk에 넣는다)."""
        with self._reader() as db:
            return db.execute("SELECT 1 FROM studio_jobs WHERE mode='lead' AND topic_id=? AND lead=?",
                              (topic_id, profile)).fetchone() is not None

    def _job_summary(self, row) -> dict:
        if headlink.landed(dict(row)):
            outcome = "pushed"
        elif row["state"] in ("completed", "cancelled", "paused"):
            outcome = row["state"]
        elif row["finished"] == 1:
            outcome = "finished"
        else:
            outcome = "in_progress"
        return dict(title=row["title"], mode=row["mode"], target=row["target"], beneficiary=row["beneficiary"],
                    developer=row["developer"], outcome=outcome, updated_at=row["updated_at"])

    def lead_library(self, server_id: str) -> dict:
        """진행 중 작업 목록(중복 확인용)과 주입된 라이브러리·부여 현황(library, 없으면 null)."""
        with self._txn() as db:
            rows = db.execute("""SELECT title, mode, target, beneficiary, developer, state, push_state, last_push, landed,
                finished, updated_at FROM studio_jobs WHERE server_id=? AND state NOT IN ('completed','cancelled') AND archived=0
                ORDER BY updated_at DESC LIMIT 50""", (server_id,)).fetchall()
        library = None
        if self.library is not None:
            try:
                found = self.library()
            except Exception:
                found = None
            library = found if isinstance(found, dict) else None
        return {"jobs": [self._job_summary(r) for r in rows], "library": library}

    def lead_history(self, server_id: str, query=None) -> dict:
        """지난 작업 이력(제목·대상·결과). query가 있으면 제목·첫 요청에 그 말이 든 것만(대소문자 무시)."""
        require(query is None or (isinstance(query, str) and len(query) <= 200))
        needle = query.strip().casefold() if isinstance(query, str) else ""
        with self._txn() as db:
            rows = db.execute("""SELECT title, preview, mode, target, beneficiary, developer, state, push_state, last_push,
                landed, finished, updated_at FROM studio_jobs WHERE server_id=? ORDER BY updated_at DESC LIMIT 500""",
                              (server_id,)).fetchall()
        found = [self._job_summary(r) for r in rows
                 if not needle or needle in r["title"].casefold() or needle in r["preview"].casefold()]
        return {"items": found[:30], "total": len(found)}

    def lead_propose(self, job_id: str, *, kind, title, data) -> dict:
        """등록·부여(grant) 또는 시험 과제(trial) 제안을 연다. 사용자가 카드로 accept·dismiss한다.
        푸시가 끝나 완료된 작업에도 연다(등록·부여는 완료 뒤에 하는 일이다). 취소된 작업은 409."""
        job = self._lead_job(job_id)
        require(job["state"] != "cancelled", 409)
        title = leads.title_of(title)
        checked = leads.proposal_data(kind, data)
        require(title is not None and checked is not None)
        if self.admin is not None:
            require(self._admin("display_name", checked["beneficiary"]) is not None, 404)
        with self._lock("job", job["server_id"], job["job_id"]):
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                require(current is not None, 404)
                require(current["state"] != "cancelled", 409)
                require(len(current["proposals"]) < leads.PROPOSAL_LIMIT, 409)
                proposal = dict(id="prop_" + secrets.token_hex(12), kind=kind, state="open", title=title, data=checked,
                                at=_iso(self.clock()))
                self._update(db, current, proposals=current["proposals"] + [proposal])
        return {"proposal": leads.proposal_view(proposal)}

    # ---- 헤드가 맡긴 개발의 시작(계약 6절) ----
    # 허락(decisions.autostart)이 있는 작업이 시작 선택을 기다리면 주기 감시가 시작 카드와 같은 flow 명령을 한 번 보낸다. 보낼 요청을
    # 먼저 적으므로 결과를 모르거나 서버가 다시 시작돼도 같은 요청만 다시 간다(플러그인은 requestId로 한 번만 받는다).

    @staticmethod
    def _starting(job) -> dict | None:
        """서버가 아직 시작하지 않은 허락. 짝이 풀렸으면 사용자가 카드로 시작한다. 이미 적은 요청은 끝까지 확인한다."""
        found = job["decisions"].get("autostart")
        if found is None or "end" in found or job["head_topic_id"] is None and "request" not in found:
            return None
        return found

    @staticmethod
    def _startable(job) -> dict | None:
        """이 행에서 지금 저절로 시작하거나 그 결과를 확인할 허락(_starting). 멈췄거나 보관됐거나 세션이 없는 작업에는 없다."""
        moving = job["state"] == "active" and not job["archived"] and job["session"] is not None
        return JobService._starting(job) if moving else None

    def _mark_start(self, job, **values) -> dict:
        """허락에 값을 더하고 새 행을 돌려준다. updated_at·revision은 그대로다. 보낼 요청(request)은 지금 행에서도 시작할 수 있을
        때만 적는다. 판정한 뒤 짝이 풀렸거나 작업이 멈췄으면 적지 않고 지금 행을 돌려준다."""
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            require(current is not None, 404)
            if "request" in values:
                allowed = self._startable(current)
                if allowed is None or "request" in allowed or not self._unmoved(current, job, *_JOB_OBSERVED, told=True):
                    return current
            found = {k: v for k, v in dict(current["decisions"]["autostart"], **values).items() if v is not None}
            self._update(db, current, updated_at=current["updated_at"], decisions=dict(current["decisions"], autostart=found))
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _autostart(self, job) -> dict:
        """허락받은 개발을 시작하고 그 결과를 헤드 주제에 한 번 알린다. 지금 행을 돌려준다."""
        allowed = self._startable(job)
        if allowed is not None and "request" not in allowed:
            job = self._prepare_start(job, allowed["values"])
            allowed = self._startable(job)
        if allowed is not None and "request" in allowed:
            job = self._send_start(job, allowed)
        notice = (job["decisions"].get("autostart") or {}).get("notice")
        if notice is None:
            return job
        if job["head_topic_id"] is not None:
            try:
                self._chat("notice", job["head_topic_id"], f"autostart:{job['server_id']}:{job['job_id']}", notice)
            except ApiError:
                return job                             # 넣었는지 모른다: 다음 주기에 같은 키로 다시 넣는다
        return self._mark_start(job, notice=None)

    @staticmethod
    def _start_choice(flow: dict, raw: dict, request_id: str | None) -> str | None:
        """같은 요청으로 시작했다는 기록이 있을 때만 그 선택을 자동 시작의 결과로 본다."""
        if not leads.start_chosen(flow):
            return None
        if request_id is not None and flow["start"]["choice"] is not None and raw["startChoice"].get("requestId") == request_id:
            return "started"
        return "user"

    def _start_flow(self, job) -> tuple[dict, dict] | None:
        """시작 선택을 기다리거나 이미 고른 흐름. 화면용 대체 탭으로는 자동 시작을 판정하지 않는다."""
        view = self._live(job)
        flow, _, raw, questions = self._observe(view)
        if flow is None:
            return None
        request = job["decisions"]["autostart"].get("request") or {}
        choice = self._start_choice(flow, raw, request.get("request_id"))
        # 사용자의 선택을 읽었다면 다른 조회를 기다릴 이유가 없다.
        if choice == "user":
            return flow, raw
        if view["state"] == "unknown" or not view["read_ok"]["questions"]:
            return None
        tabs = self._all_tabs(view)
        if not tabs or not any(t.get("id") == job["session"] for t in tabs):
            return None
        if any(t.get("state") in (None, "unknown") or t.get("pending") is None for t in tabs):
            return None
        # 이미 접수된 요청의 답이 유실된 경우에는 실행 중에도 같은 번호로 결과를 확인한다.
        asking = questions or [t for t in tabs if not t.get("archived") and t["pending"]]
        if choice == "started" or leads.attention(flow, raw, asking, view["state"], []) == "start":
            return flow, raw
        return None

    def _prepare_start(self, job, values: dict) -> dict:
        """시작 선택을 기다리는지 새로 읽고 보낼 요청을 적는다. 사용자가 먼저 골랐거나 허락한 모델을 쓸 수 없으면 끝낸다."""
        found = self._start_flow(job)
        if found is None:
            return job
        flow, raw = found
        if leads.start_chosen(flow):
            return self._mark_start(job, end="user")
        binding = self._flow_binding(job, raw)
        used = ("method", "build", "plan") if values["method"] == "solo" else tuple(values)
        try:
            require(self.defaults is not None, 503)
            self.defaults.resolve({k: values[k] for k in used})
        except ApiError as exc:
            if exc.status == 503:
                return job                             # 목록을 읽지 못했다: 다음 주기에 다시 본다
            return self._mark_start(job, end="stopped", notice=leads.stopped_notice(job["title"], exc.message))
        return self._mark_start(job, request={"request_id": "autostart_" + _sha([job["server_id"], job["job_id"]])[:40],
                                              "input": leads.start_input(values, flow), "binding": binding})

    def _start_receipt(self, job, request) -> str | None:
        """원래 흐름의 시작 결과만 읽는다. 확인하지 못하면 저장된 요청을 그대로 둔다."""
        binding = request.get("binding")
        if not isinstance(binding, dict) or binding.get("session") != job["session"]:
            return None
        found = self._start_flow(job)
        if found is None:
            return None
        flow, raw = found
        if raw["id"] != binding.get("workflow_id") or raw.get("planAgentId") != binding["session"]:
            return None
        return self._start_choice(flow, raw, request["request_id"]) or "no"

    def _send_start(self, job, allowed: dict) -> dict:
        """적어 둔 요청을 시작 카드와 같은 명령으로 보낸다. 결과를 모르면 그대로 두어 다음 주기에 다시 보내고, 거절이면 흐름을 다시
        읽어 우리 요청으로 시작했는지, 사용자가 시작했는지, 시작하지 못했는지 가린다."""
        request = allowed["request"]
        caller = Caller(job["server_id"], frozenset({job["developer"]}))
        # 끝나지 않은 같은 요청은 그때의 revision으로만 다시 받는다(_replay).
        revision = job["commands"].get(request["request_id"], job)["revision"]
        reason = None
        receipt = None
        try:
            result = self.command(caller, dict(command="flow", action="begin_development", job_id=job["job_id"],
                                               revision=revision, request_id=request["request_id"], input=request["input"]))["result"]
            if not result["ok"]:
                receipt = self._start_receipt(job, request)
                if receipt is None:
                    return self._load(caller, job["job_id"])
                if receipt == "no":
                    reason = result["detail"]
        except ApiError as exc:
            if exc.status == 409:
                job = self._load(caller, job["job_id"])
                receipt = self._start_receipt(job, request)
                if receipt is None or receipt == "no":
                    return job
            elif exc.status == 503:
                return self._load(caller, job["job_id"])
            else:
                reason = exc.message
        if receipt == "user":
            return self._mark_start(job, end="user")
        if receipt == "started":
            self._note(job, [f"start:{request['binding']['workflow_id']}"])
        notice = leads.started_notice(job["title"], allowed["values"]) if reason is None \
            else leads.stopped_notice(job["title"], reason)
        return self._mark_start(job, end="started" if reason is None else "stopped", notice=notice)

    # ---- 진행 알림(relay) 감시 ----
    # 런타임이 약 5초마다 tick()을 부른다. 살아 있는 lead 작업의 사건을 사건마다 한 번 팀장 대화에 보낸다.
    # 팀장이 답하는 중(busy)이면 보내지 않고 다음 주기에 다시 본다. 보낸 사건 키는 작업 행(relays)에 남긴다.

    @_reading
    def tick(self) -> int:
        """한 주기. 보낸 알림 수를 돌려준다. 예외를 밖으로 내지 않고, 이전 주기가 돌고 있으면 바로 끝낸다.

        진행 알림(대화 연결이 있을 때)을 모두 보낸 뒤 시간이 지난 푸시 요청과 승인을 정리하고(Ship.tick), 맨 끝에서 푸시를 감시한다
        (_watch_pushes). 거기서 정한 진행 알림은 다음 주기에 간다.
        """
        guard = self._ticking
        if not guard.acquire(blocking=False):
            return 0
        sent = 0
        try:
            if self.chat is not None:
                try:
                    with self._txn() as db:
                        # 팀장 대화 주제가 없는 짝은 첫 전달 도중 끊긴 것이다(_settle_start가 푼다).
                        rows = db.execute("""SELECT server_id, job_id FROM studio_jobs WHERE mode='lead'
                            AND state<>'cancelled' AND archived=0
                            AND (topic_id IS NOT NULL OR head_topic_id IS NOT NULL)
                            ORDER BY updated_at""").fetchall()
                    for row in rows:
                        try:
                            sent += self._tick_job(row["server_id"], row["job_id"])
                        except Exception:
                            continue
                except Exception:
                    pass
            for work in (self.ship.tick, self._watch_pushes):
                try:
                    work()
                except Exception:
                    pass
        finally:
            guard.release()
        return sent

    def _tick_job(self, server_id, job_id) -> int:
        with self._txn() as db:
            job = self._row(db, server_id, job_id=job_id)
        if job is not None and job["head_topic_id"] is not None:
            job = self._settle_start(job)             # 첫 전달의 결과를 모르는 짝은 여기서 스스로 확정한다
        if job is None or not job["started"]:
            return 0
        job = self._sync_archive([job])[0]            # 손대기 전에 보관 확인. 보관된 작업은 진행 알림을 보내지 않는다
        if job["archived"]:
            return 0
        if job["session"] and "ordered_at" not in job["decisions"]:
            job = self._prime(job)
        job = self._autostart(job)                    # 사건을 보기 전에 시작해 시작 카드를 사용자의 결정으로 알리지 않는다
        notes = {"calls": {}, "reviews": {}, "failed": None, "silent": [], "ended": None}
        if job["state"] == "active" and job["session"] or job["head_topic_id"] is not None and job["state"] != "completed":
            self._watch(job, notes)
        sent, job = self._send_endings(server_id, job_id)
        if job is None or job["archived"] or job["state"] == "cancelled":
            return sent
        found = self._events(job, notes)
        self._remember(job, notes)
        events = [(k, t) for k, t in found if not self._known(job, k)]
        live = {k for k, _ in found} | {notes["ended"]}
        for key, text in events:
            if self.chat.busy(job["topic_id"]) is not False:
                break                                  # 팀장이 답하는 중이면 다음 주기에
            with self._try_lock("job", server_id, job_id) as acquired:
                if not acquired:
                    break
                with self._txn() as db:
                    latest = self._row(db, server_id, job_id=job_id)
                if latest is None or latest["archived"] or latest["state"] == "cancelled":
                    break                              # 삭제·보관·취소된 작업에는 알리지 않는다
                message_id = self._message_id(server_id, "relay", job_id, key)
                if not callable(text):
                    self.chat.send(job["topic_id"], job["lead"], text, client_message_id=message_id)
                elif text(job["topic_id"], job["lead"], message_id) is None:
                    continue                           # 읽은 뒤 지워지거나 보호된 답이다. 보낸 것으로 적지 않는다
                with self._txn() as db:
                    current = self._row(db, server_id, job_id=job_id)
                    relays = _capped(dict(current["relays"], **{key: self.clock()}), live, _RELAY_KEEP)
                    db.execute("UPDATE studio_jobs SET relays=? WHERE server_id=? AND job_id=?",
                               (json.dumps(relays, sort_keys=True), server_id, job_id))
            sent += 1
        return sent

    @staticmethod
    def _head_progress(job, view, shown) -> dict | None:
        """지금 읽은 화면(_live → _render)의 표시 값 {attention, stage, failed}. 연결부를 읽지 못했으면 None이다."""
        if view["gone"]:
            return headlink.gone(job)
        if shown["attention"] == "start" and JobService._starting(job) is not None:
            return None                                # 서버가 곧 시작한다. 사용자를 부르지 않는다
        # 끝난 작업의 화면은 연결부를 읽지 않고 만든다.
        if job["session"] and job["state"] not in _TERMINAL \
                and (view["state"] == "unknown" or not all(view["read_ok"].values())):
            return None
        return headlink.progress(shown, view["state"])

    def _watch(self, job, notes: dict) -> None:
        """끝남(finished·endings)과 짝인 작업의 표시 값(head_view)을 다시 계산해 바뀌었을 때만 행에 적는다(updated_at·revision은
        그대로, head_hold는 건드리지 않는다). 연결부를 읽지 못했으면 적어 둔 값을 둔다. 알릴 끝남은 팀장이 답하는 중이어도 바로
        적는다. 읽은 화면은 notes["seen"]에 남겨 이번 주기의 사건 판정이 함께 쓴다."""
        view = self._live(job)
        shown = self._render(view, [])
        finish = self._finish(job, view)
        found = self._head_progress(job, view, shown) if job["head_topic_id"] is not None else None
        finished = {"yes": 1, "no": 0}.get(view["over"]) if job["session"] else None
        with self._try_lock("job", job["server_id"], job["job_id"]) as got:
            if not got:
                return                                 # 명령이 작업을 쥐고 있다: 다음 주기에 다시 본다
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                # 읽은 뒤 바뀐 행에는 옛 값을 적지 않는다.
                if current is None or not self._unmoved(current, job, *_JOB_LIFECYCLE, told=True):
                    return
                same_head = current["head_topic_id"] == job["head_topic_id"]
                if not same_head and not self._continued_pair(db, job["head_topic_id"], current["head_topic_id"], current["topic_id"]):
                    return
                values = self._finish_values(current, finish)
                if same_head and found is not None and headlink.stored(current) != found:
                    values["head_view"] = found
                if finished is not None and current["finished"] != finished:
                    values["finished"] = finished
                    if current["finished"] is None:
                        values["decisions"] = self._adopted(current)
                if values:
                    self._update(db, current, updated_at=current["updated_at"], **values)
        if not same_head:
            return                                     # 이관 전 화면으로 지금 짝의 단계와 사건을 판단하지 않는다
        if job["session"]:
            notes["seen"] = (view, shown)
        notes["ended"] = self._finish_key(view)

    def _events(self, job, notes: dict | None = None) -> list[tuple[str, str | Callable[..., str | None]]]:
        """이 작업의 지금 사건들(사건 키, 알림 글). 키가 같으면 같은 사건이다. 시험 과제의 답은 글 대신 보내는 함수다(`_trial_events`).

        notes가 있으면 판별용 관측(대기 질문 → 도구 호출 id, 검토 대기 사본)을 담는다(_remember가 저장한다)."""
        if job["state"] == "completed":
            if job["push_state"] == "pushed":
                # 푸시 완료는 적는 때 endings에 남는다(_landed). 옛 미전달 건도 _send_endings에서만 보낸다.
                return []
            reopened = job["decisions"].get("reopened")
            reopened = reopened if type(reopened) is int else 0
            if reopened == 0 and any(re.fullmatch(r"completed:\d+", k) for k in job["relays"]):
                return []                              # 이전 키 형식(revision)으로 이미 보낸 완료(다시 연 적 없음)
            return [(f"completed:r{reopened}",
                     leads.relay_text("작업이 완료로 표시됐어요", "사용자에게 결과를 짧게 정리해 주세요."))]
        events = []
        if job["session"] and job["state"] != "paused":
            events += self._session_events(job, notes)
        events += self._trial_events(job)
        return events

    def _session_events(self, job, notes: dict | None = None) -> list[tuple[str, str]]:
        if notes is not None and "seen" in notes:
            view, shown = notes["seen"]
        else:
            view = self._live(job)
            shown = self._render(view, [])
        events = []
        flow = shown["flow"]
        try:
            keyed, items_ok = flows.timeline_keyed(self._items(view), SUMMARY, preserve_time=True), True
        except Exception:
            keyed, items_ok = [], False
        relays = job["relays"]
        decisions = job["decisions"]
        failures = decisions.get("failures") if type(decisions.get("failures")) is int else 0
        if view["state"] == "failed":
            # 실패 사건은 세션과 실패 진입 횟수(실패가 아닌 상태에서 failed로 넘어온 횟수, decisions.failures)로 가린다.
            # 실패 상태가 이어지는 동안에는 revision이 오르거나 기록이 붙어도 같은 사건이다.
            count = failures if decisions.get("failing") is True else failures + 1
            key = f"failed:{job['session']}:n{count}"
            legacy = "failures" not in decisions and any(k.startswith(f"failed:{job['session']}:") for k in relays)
            if notes is not None:
                notes["failed"] = True
                if legacy:
                    notes["silent"].append(key)           # 이전 키 형식으로 이미 알린 실패: 보낸 것으로만 남긴다
            if not legacy:
                events.append((key, leads.relay_text("개발 세션이 실패했어요",
                                                     "status·read로 원인을 확인해 사용자에게 쉽게 설명하세요.")))
        elif view["state"] in ("queued", "running", "waiting") and notes is not None:
            notes["failed"] = False
        for q in shown["questions"]:
            lines = [q["title"]] if q["title"] else []
            for x in q["questions"]:
                options = ", ".join(o["label"] for o in x["options"])
                lines.append(f"- {x['question']}" + (f" (선택지: {options})" if options else ""))
            lines.append("답은 사용자가 질문 카드에서 직접 해요. 선택지를 쉽게 설명해 주세요.")
            events.append((f"question:{q['id']}", leads.relay_text("Paseo가 질문했어요", "\n".join(lines))))
        if shown["attention"] == "start" and flow is not None and self._starting(job) is None:
            events.append((f"start:{flow['workflow_id']}",
                           leads.relay_text("시작 카드가 도착했어요",
                                            "사용자가 카드에서 진행 방식(단독·병렬·교차)을 골라야 시작돼요. 무엇을 고르는지 "
                                            "쉽게 설명해 주세요.")))
        if shown["attention"] == "review" and flow is not None:
            mark = leads.review_mark(flow)
            events.append((f"review:{mark}",
                           leads.relay_text("검토 선택을 기다려요", "사용자가 검토 카드에서 골라야 진행돼요. 무엇을 고르는지 "
                                            "쉽게 설명해 주세요.")))
        seen = self._watched.get((job["server_id"], job["job_id"]))
        if seen is not None and seen["note"] is not None:
            note = seen["note"]
            if (shown["attention"] == "push" and job["head_topic_id"] is None
                    and note["targets"] == leads.push_targets(view["flow_raw"])
                    and self._push_calm(view, shown["attention"])):
                events.append(note["event"])
            else:
                seen["note"] = None                     # 다시 쉬어도 다음 감시가 확인할 때까지 지난 안내는 버린다
        reports = [(k, i) for k, i in keyed if i["kind"] == "card" and i["card"]["kind"] == "report"]
        if reports:
            # 마지막 보고만 알린다(다시 켜졌을 때 지난 보고를 한꺼번에 보내지 않는다). 키는 원본 키라 조회 창과 무관하다.
            source, last = reports[-1]
            data = last["card"]["data"]
            detail = "\n".join(x for x in (f"상태: {data['status']}" if data["status"] else "", data["summary"],
                                            f"다음: {data['next']}" if data["next"] else "") if x)
            key = f"report:{source}:{leads.key_hash(data)}"
            if notes is not None and notes["ended"] is not None:
                if key not in relays:
                    notes["silent"].append(key)           # 끝남 알림 하나로 합친다
            elif f"report:{last['card']['id']}:{leads.key_hash(data)}" not in relays:   # 이전 키 형식으로 보낸 보고
                events.append((key, leads.relay_text("새 보고가 왔어요", self._clean(job, detail))))
        events += self._paseo_events(job, view, shown, keyed if items_ok else None, notes)
        return events

    def _paseo_events(self, job, view, shown, keyed, notes=None) -> list[tuple[str, str]]:
        """Paseo 앱에서 한 일(사용자 지시 U13): 직접 지시, HEJO 명령 없이 처리된 시작 선택·질문 답·검토 선택.

        HEJO가 한 결정은 decisions.keys(_note)에 있다. 질문·검토가 "있었다"는 근거는 이미 보낸 진행 알림 키
        (question:{id}, review:{mark})다. 흐름·대기 요청·기록을 실제로 읽지 못했으면 그 판정은 건너뛴다.

        풀린 질문·검토가 사용자의 답·선택이었는지는 대기 중에 남긴 관측(decisions.calls·reviews, notes)으로 가린다.
        질문: 짝지은 도구 호출이 completed면 답(lead.question_outcome), 아니면 중립 알림. 검토: 대기 때 사본과 지금
        흐름 상태가 사용자 선택을 드러내면(lead.review_by_user) "Paseo 앱에서 검토를 골랐어요", 아니면 중립 알림.
        시작 선택(startChoice)은 플러그인의 workflow.begin-development 호출로만 채워지므로(role-workflow
        server/engine.ts beginDevelopment, index.server.ts) HEJO가 하지 않았으면 Paseo 앱의 선택으로 본다.
        """
        events: list[tuple[str, str]] = []
        items = [i for _, i in keyed] if keyed is not None else None
        decided = job["decisions"].get("keys") or {}
        calls = {k: v.get("call") for k, v in (job["decisions"].get("calls") or {}).items() if isinstance(v, dict)}
        reviews = {k: v.get("snap") for k, v in (job["decisions"].get("reviews") or {}).items() if isinstance(v, dict)}
        read_ok = view.get("read_ok") or {}
        flow = shown["flow"]
        # 지금 대기 중인 질문·검토의 관측. 먼저 남긴 관측이 이긴다(_remember도 처음 것만 저장한다).
        # 질문의 도구 호출 id는 연결부가 대기 요청에 실어 준 값(tool_use_id)을 쓰고, 없을 때만 기록에서 추정한다.
        seen_calls = {}
        if read_ok.get("questions"):
            exact = view.get("question_calls") or {}
            seen_calls = {q["id"]: exact[q["id"]] for q in shown["questions"] if exact.get(q["id"])}
            if items is not None:
                guessed = leads.question_binds([q for q in shown["questions"] if q["id"] not in exact], items)
                seen_calls = dict(guessed, **seen_calls)
        seen_reviews = {}
        if read_ok.get("flow") and leads.review_pending(flow):
            seen_reviews[f"review:{leads.review_mark(flow)}"] = leads.review_snapshot(flow)
        calls = dict(seen_calls, **calls)
        reviews = dict(seen_reviews, **reviews)
        if notes is not None:
            notes["calls"].update(seen_calls)
            notes["reviews"].update(seen_reviews)
        if keyed is not None:
            since = job["decisions"].get("ordered_at")
            since = since if isinstance(since, (int, float)) and not isinstance(since, bool) else 0.0
            direct = []
            for source, item in keyed:
                text = item["text"]
                # origin paseo만(사용자가 Paseo 앱에서 보낸 글). hejo·lead(팀장의 order·tell)·workflow는 알리지 않는다.
                if (item["kind"] != "user_message" or item["actor"] != "user" or item["origin"] != "paseo"
                        or not isinstance(text, str) or not text.strip()):
                    continue
                moment = flows.instant(item["at"])
                if moment is not None and moment < since:
                    continue                           # 발주(팀장 작업의 세션) 전 기록은 알리지 않는다
                direct.append((source, item, text))
            # 최근 몇 개만 본다. 그보다 앞선 글은 뒤에 와도 알리지 않는다(한꺼번에 몰아 보내지 않는다).
            # 키는 원본 키라 조회 창(하위 에이전트 행 등)이 바뀌어도 같다. 이전 키 형식(표시 seq)으로 보낸 글은 건너뛴다.
            for source, item, text in direct[-_DIRECT_RECENT:]:
                key = f"direct:{source}:{leads.key_hash(text)}"
                if key not in job["relays"] and f"direct:{item['seq']}:{leads.key_hash(text)}" not in job["relays"]:
                    events.append((key, leads.direct_relay(self._clean(job, text))))
        if view["state"] not in ("waiting", "running"):
            return events                              # 실패·불명·멈춤에서는 결정이 풀렸는지 판단하지 않는다
        if read_ok.get("flow") and flow is not None:
            choice = flow["start"]["choice"]
            # 보낸 시작의 결과를 아직 모르면 누가 골랐는지도 모른다.
            sending = "request" in (self._starting(job) or {})
            if choice is not None and not sending and f"start:{flow['workflow_id']}" not in decided:
                events.append((f"paseo-start:{flow['workflow_id']}",
                               leads.relay_text("Paseo 앱에서 진행 방식을 골랐어요",
                                                f"고른 방식: {leads.method_name(choice['method'])}. 사용자가 Paseo 앱의 "
                                                "시작 카드에서 직접 골라 개발이 시작됐어요. status로 진행을 확인해 "
                                                "사용자에게 쉽게 설명하세요.")))
            if not leads.review_pending(flow):
                for key in sorted(job["relays"]):
                    if key.startswith("review:") and key not in decided:
                        chosen = leads.review_by_user(reviews.get(key), flow, view.get("flow_raw"))
                        events.append((f"paseo-{key}", leads.review_relay(chosen)))
        if read_ok.get("questions") and items is not None:
            # 기록을 읽지 못하면 답이었는지 가릴 수 없으므로 다음 주기에 다시 본다.
            pending = {q["id"] for q in shown["questions"]}
            for key in sorted(job["relays"]):
                qid = key[len("question:"):]
                if key.startswith("question:") and qid not in pending and key not in decided:
                    answered = leads.question_outcome(calls.get(qid), items)
                    if answered is None:
                        continue                       # 짝지은 도구 호출이 아직 끝나지 않았다(답 반영 중)
                    events.append((f"paseo-answer:{qid}", leads.answered_relay(answered)))
        return events

    def _remember(self, job, notes: dict) -> None:
        """대기 중에 본 판별용 관측을 lead 작업 행(decisions.calls·reviews)에 처음 것만 남긴다. updated_at·revision은
        그대로다. 저장 실패는 이번 주기의 알림을 막지 않는다(다음 주기에 다시 본다).

        실패 진입도 센다: failed를 봤는데 직전이 실패가 아니었으면 failures를 하나 올리고 failing을 켠다. 실패가 아닌
        상태(queued·running·waiting)를 보면 failing을 끈다. silent 키는 알리지 않은 채 보낸 것(relays)으로 남긴다."""
        failed = notes.get("failed")
        silent = notes.get("silent") or []
        if job["mode"] != "lead" or not (notes["calls"] or notes["reviews"] or failed is not None or silent):
            return
        try:
            with self._txn() as db:
                current = self._row(db, job["server_id"], job_id=job["job_id"])
                if current is None:
                    return
                decisions = dict(current["decisions"])
                changed = False
                failing = decisions.get("failing") is True
                if failed is True and not failing:
                    count = decisions.get("failures")
                    decisions.update(failures=(count if type(count) is int else 0) + 1, failing=True)
                    changed = True
                elif failed is False and failing:
                    decisions["failing"] = False
                    changed = True
                if silent:
                    relays = dict(current["relays"])
                    for key in silent:
                        relays.setdefault(key, self.clock())
                    db.execute("UPDATE studio_jobs SET relays=? WHERE server_id=? AND job_id=?",
                               (json.dumps(relays, sort_keys=True), job["server_id"], job["job_id"]))
                for field, values, name in (("calls", notes["calls"], "call"), ("reviews", notes["reviews"], "snap")):
                    stored = dict(decisions.get(field) or {})
                    for key, value in values.items():
                        if key not in stored and value is not None:
                            stored[key] = {name: value, "at": self.clock()}
                            changed = True
                    if len(stored) > _NOTE_KEEP:
                        stored = dict(sorted(stored.items(), key=lambda kv: kv[1].get("at") or 0)[-_NOTE_KEEP:])
                    decisions[field] = stored
                if changed:
                    db.execute("UPDATE studio_jobs SET decisions=? WHERE server_id=? AND job_id=?",
                               (json.dumps(decisions, sort_keys=True), job["server_id"], job["job_id"]))
        except Exception:
            pass

    _PRIMED = ("direct:", "paseo-")

    def _prime(self, job):
        """이 기능 이전에 발주한 lead 작업: 지금 이미 있는 Paseo 앱 사건(직접 지시·결정)은 알리지 않은 채 보낸 것으로
        남기고 발주 시각을 지금으로 둔다. 업데이트 직후 지난 기록·HEJO가 했던 결정을 한꺼번에 알리지 않는다."""
        try:
            found = [k for k, _ in self._events(job)]
        except Exception:
            return job                                 # 읽지 못하면 다음 주기에 다시 한다
        keys = [k for k in found if k.startswith(self._PRIMED)]
        with self._txn() as db:
            current = self._row(db, job["server_id"], job_id=job["job_id"])
            if current is None or "ordered_at" in current["decisions"]:
                return current or job
            relays = dict(current["relays"])
            for key in keys:
                relays.setdefault(key, self.clock())
            relays = _capped(relays, set(found), _RELAY_KEEP)
            decisions = dict(current["decisions"], ordered_at=self.clock())
            db.execute("UPDATE studio_jobs SET relays=?, decisions=? WHERE server_id=? AND job_id=?",
                       (json.dumps(relays, sort_keys=True), json.dumps(decisions, sort_keys=True),
                        job["server_id"], job["job_id"]))
            return self._row(db, job["server_id"], job_id=job["job_id"])

    def _trial_events(self, job) -> list[tuple[str, Callable[..., str | None]]]:
        """받아들인 시험 과제의 답(계약 6절 **시험 과제의 답**). 그 과제로 보낸 글에 이어진 수혜 직원의 답만이고, 그 주제의 다른 글은
        읽지 않는다. 어느 글의 답인지나 개인 자료 보호를 확인하지 못하면 보내지 않는다. 끼워 넣은 글과 합쳐진 답은 내용 대신 안내가 간다.

        값은 글이 아니라 보내는 함수다. 여기서 읽은 뒤 주제가 지워지거나 보호될 수 있어, 보내는 순간 다시 읽은 글만 나간다."""
        events, knowledge = [], self.reads.knowledge
        if knowledge is None:
            return events                              # 개인 자료 보호를 물을 곳이 없다
        for p in job["proposals"]:
            if p.get("kind") != "trial" or p.get("state") != "accepted" or not p.get("topic"):
                continue
            if self.chat.busy(p["topic"]) is not False:
                continue                               # 수혜 직원이 아직 답하는 중
            beneficiary = p["data"]["beneficiary"]
            # 보낸 글의 id는 이전 판이 보낸 과제에 없다. 그때는 보낸 쪽 id로 찾는다.
            asked = (p["topic"], beneficiary, p.get("message"), self._trial_message(job, p), knowledge.private)
            compose = partial(leads.trial_relay, beneficiary, p["title"])
            events += [(f"trial:{p['id']}:{seq}", partial(self.chat.forward, asked=asked, seq=seq, compose=compose))
                       for seq in self._chat("answers", *asked)]
        return events
