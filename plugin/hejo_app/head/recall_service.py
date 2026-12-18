"""HEJO가 소유하는 외부 기억. 앱 관리 요청과 모델에 제공할 범위를 분리한다."""
import os
import plistlib
import subprocess
from threading import RLock
from uuid import UUID

from .. import errors
from ..clock import format_ts
from .memory_store import RecallStore
from .recall_export_flow import export_state
from .recall_notice import notice
from .recall_import import export_items, parse_import
from .recall_models import validate
from .search import tokenize


def volume_guard(parent, identity):
    """서버 관리자가 고정한 외장 SSD만 허용한다. 재마운트 때 새로 확인한다."""
    checked = None

    def guard():
        nonlocal checked
        try:
            info = parent.stat()
            pinned = (info.st_dev, info.st_ino, parent.resolve(strict=True))
            if checked == pinned:
                return True
            device = subprocess.run(
                ["/usr/sbin/diskutil", "info", "-plist", str(_mount(parent))],
                capture_output=True, timeout=3, check=True)
            meta = plistlib.loads(device.stdout)
            if (UUID(meta["VolumeUUID"]) != UUID(identity) or meta.get("Internal") is not False
                    or meta.get("SolidState") is not True or not meta.get("FileVault")
                    or info.st_dev != os.stat(meta["MountPoint"]).st_dev):
                return False
            checked = pinned
            return True
        except (OSError, ValueError, KeyError, subprocess.SubprocessError, plistlib.InvalidFileException):
            return False
    return guard


def _mount(path):
    path = path.resolve(strict=True)
    while not path.is_mount():
        path = path.parent
    return path


class RecallService:
    def __init__(self, parent, mem, clock, guard=None):
        self.mem, self.clock = mem, clock
        identity = os.environ.get("HEJO_RECALL_VOLUME_UUID")
        self.enabled = guard is not None or bool(identity)
        self.lock = RLock()
        self.guard = guard or volume_guard(parent, identity)
        self.store = RecallStore(parent / "recall", self.guard)
        self.backups = None
        self.sync = None
        if self.enabled:
            from .recall_backup import RecallBackup
            from .recall_sync import RecallSync
            self.backups = RecallBackup(self.store.root, self.store, self.guard)
            self.sync = RecallSync(self)

    def _owner(self, flags=None):
        state = self.mem.state()
        if not state.profile or flags and flags.profile != state.profile:
            return ""
        return f"{state.revision}:{state.profile}"

    def status(self):
        if not self.enabled:
            return dict(storage="unconfigured", revision=0, items=[], sources=[], backups=[])
        result = self.store.status()
        if result["storage"] == "ready" and result["revision"]:
            result["backups"] = self.backups.names()
            allowed = self.store.authorized(self._owner())
            for row in result["sources"]:
                row["model"] = row["id"] in allowed
        return result

    def handle(self, body):
        op = validate(body)
        with self.lock:
            state = self.status()
            if op == "status":
                return state
            if state["storage"] != "ready":
                raise errors.db_unavailable()
            rev = state["revision"]
            if body.get("revision", rev) != rev:
                raise errors.revision_conflict(rev)
            source = body.get("source")
            if op == "configure":
                owner = self._owner() if body["model"] else ""
                if body["model"] and not owner:
                    raise ValueError
                if rev:
                    self._invalidate()
                self.store.configure(rev, source, body["kind"], body["device"], body["model"], body["backup"], owner)
                return self.status()
            registered = {s["id"]: s for s in state["sources"]}
            if source and source not in registered:
                raise ValueError
            if not registered:
                if op in ("refresh", "search"):
                    return state
                raise ValueError
            if op == "ingest":
                row = registered[source]
                if row["device"] != body["device"]:
                    raise ValueError
                items = parse_import(row["kind"], body["format"], body["data"])
                self._invalidate()
                self.store.ingest(rev, source, row["device"], items, format_ts(self.clock.now()))
            elif op == "refresh":
                self.store.refresh(rev, source)
            elif op == "search":
                state["items"] = self.store.search(body["query"], source, body.get("limit", 30))
                return state
            elif op == "read":
                state["items"] = [self.store.read(body["id"])]
                return state
            elif op == "export":
                state["items"] = export_items(self.store.export(source, body.get("offset", 0), body.get("limit", 100)))
                return state
            elif op == "disconnect":
                self._invalidate()
                self.store.disconnect(rev, source)
            elif op == "forget":
                self._invalidate()
                self.store.forget(rev, body["id"])
            elif op == "backup":
                if not any(s["backup"] for s in registered.values()):
                    raise ValueError
                self.backups.create(rev, manual=True)
            elif op == "restore":
                if body["name"] not in state["backups"]:
                    raise ValueError
                self._invalidate()
                self.backups.restore(rev, body["name"])
            return self.status()

    def _invalidate(self):
        self.backups.invalidate()
        self.sync.invalidate_backup()

    def is_private(self, flags):
        return self.mem.protected("session." + flags.topic_session_id)

    def _allowed(self, flags):
        if not self.enabled or not self.store.status()["sources"]:
            return []
        owner = self._owner(flags)
        return self.store.authorized(owner) if owner else []

    def export_notice(self, flags, query):
        """메일 후보는 상태 질문에만 쓴다. 예약 파일로 도구나 다운로드를 실행하지 않는다."""
        if not self.enabled or not notice("started", query):
            return ""
        with self.lock:
            owner = self._owner(flags)
            if not owner:
                return ""
            signal = self.store.mail_signal()
            if signal is None:
                return ""
            state = export_state(*signal, self.status(), int(self.clock.now().timestamp()))
            message = notice(state, query)
            if message and self._owner(flags) == owner:
                self.mem.protect_session(flags)
                return message
            return ""

    def head_search(self, flags, query, limit):
        if not self.enabled or not query.strip() or not 1 <= limit <= 100:
            return []
        with self.lock:
            allowed = self._allowed(flags)
            found = {}
            if not allowed:
                return []
            ignored = {"지난번", "클로드", "클로드랑", "클로드에서", "대화", "무슨", "얘기", "대해",
                       "최근", "최신", "오늘", "지난", "내용", "기억", "정리해줘", "알려줘", "했었지"}
            terms = [t for t in tokenize(query) if t not in ignored and not t.startswith("지난번")]
            if any(w in query for w in ("최신", "오늘", "지금 갱신")):
                self.head_refresh(flags)
            for source in allowed:
                for term in dict.fromkeys([query[:512], *terms[:6]]):
                    for row in self.store.search(term, source, limit):
                        found[row["id"]] = row
            if not found:
                return []
            self.mem.protect_session(flags)
            allowed = self._allowed(flags)
            return sorted((r for r in found.values() if r["source"] in allowed),
                          key=lambda r: (sum(t in r["text"].lower() for t in terms),
                                         r["at"].removesuffix("Z"), r["role"] == "user"), reverse=True)[:limit]

    def head_read(self, flags, id):
        with self.lock:
            allowed = self._allowed(flags)
            if not allowed:
                raise ValueError
            item = self.store.read(id)
            if item["source"] not in allowed:
                raise ValueError
            self.mem.protect_session(flags)
            return item

    def head_refresh(self, flags):
        with self.lock:
            allowed = self._allowed(flags)
            if not allowed:
                return "헤드에 허용한 대화가 없습니다."
            rev = self.store.status()["revision"]
            for source in allowed:
                self.store.refresh(rev, source)
            return "갱신을 요청했습니다. 연결 기기나 새 내보내기 자료를 기다립니다."
