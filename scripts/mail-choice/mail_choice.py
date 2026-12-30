"""직원 쪽 메일 선택과 노션 변경의 실행 기록. 외부 연결은 실행기가 직접 넘기는 함수에서만 한다."""

from __future__ import annotations

import hashlib
import json
import re
import sqlite3
from contextlib import closing
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Callable


LABELS = {
    "new_both": "노션+메모에 새로 만들기",
    "new_memo": "메모에 새로 만들기",
    "update_both": "노션+메모 업데이트",
    "update_memo": "메모만 업데이트",
    "close": "이번 메일 종결",
}


def _valid_key(ref, revision) -> bool:
    return (isinstance(ref, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,64}", ref) is not None
            and type(revision) is int and 0 < revision < 2**63)


@dataclass(frozen=True)
class Mail:
    """수집기가 확정한 한 판. binding은 개인 작업의 고정 대상 식별값으로 HEJO에 보내지 않는다."""

    ref: str
    revision: int
    number: int
    alias: str
    binding: str
    targets: tuple[str, ...] = ()
    ambiguous: bool = False
    creates: tuple[str, ...] = ("both", "memo")

    def __post_init__(self):
        if not (_valid_key(self.ref, self.revision) and type(self.number) is int and 0 < self.number < 2**63
                and isinstance(self.binding, str) and self.binding.strip()
                and isinstance(self.alias, str) and self.alias == self.alias.strip()
                and re.fullmatch(r"[가-힣A-Za-z0-9 _-]{1,32}", self.alias)
                and type(self.ambiguous) is bool
                and all(isinstance(group, tuple) and all(t in ("both", "memo") for t in group)
                        and len(set(group)) == len(group) for group in (self.creates, self.targets))):
            raise ValueError("메일 번호·판·별칭과 연결 대상을 확인하세요.")

    def permits(self, option: str) -> bool:
        if option == "close":
            return True
        return not self.ambiguous and (option in {"new_" + t for t in self.creates}
                                       or option in {"update_" + t for t in self.targets})

    def fingerprint(self) -> bytes:
        return hashlib.sha256(json.dumps(asdict(self), sort_keys=True).encode()).digest()


@dataclass(frozen=True)
class NotionEdit:
    """ref는 노션과 메모의 연결 번호, revision은 그 연결의 변경 순번이다."""

    ref: str
    revision: int
    origin: str


@dataclass(frozen=True)
class Operation:
    item: Mail | NotionEdit
    destination: str
    operation: str

    @property
    def key(self) -> str:
        source = "mail" if isinstance(self.item, Mail) else "notion"
        return f"{source}:{self.item.ref}:{self.item.revision}:{self.destination}"


Tool = Callable[[dict], dict]
Write = Callable[[Operation], None]
Check = Callable[[Operation], bool | None]


class Guard:
    """직원 한 명의 수집·선택 처리·자동 동기화가 같은 개인 DB 파일을 사용한다."""

    def __init__(self, path: Path):
        self.path = Path(path)
        if not self.path.is_absolute():
            raise ValueError("직원의 개인 폴더 안에 고정된 절대 경로를 지정하세요.")
        with closing(self._connect()) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS offers (
                    ref TEXT NOT NULL, revision INTEGER NOT NULL, fingerprint BLOB NOT NULL,
                    card_id TEXT UNIQUE, choice TEXT, state TEXT NOT NULL, PRIMARY KEY (ref, revision)
                );
                CREATE TABLE IF NOT EXISTS writes (
                    operation_key TEXT PRIMARY KEY, confirmed INTEGER NOT NULL DEFAULT 0
                );
            """)

    def _connect(self):
        # 작업 선점 한 문장이 디스크에 확정된 뒤에만 외부 함수를 부른다.
        db = sqlite3.connect(self.path, isolation_level=None)
        db.execute("PRAGMA synchronous = FULL")
        return db

    @staticmethod
    def _superseded(db, mail: Mail) -> bool:
        return db.execute("SELECT 1 FROM offers WHERE ref=? AND revision>? LIMIT 1",
                          (mail.ref, mail.revision)).fetchone() is not None

    def offer(self, mail: Mail, tool: Tool) -> str:
        """공개된 판은 다시 내지 않고, 준비만 된 판은 서버에 다시 묻는다. 요청의 응답을 잃으면 사람의 대조가 필요하다.

        장부의 state는 asking(응답을 받지 못함), prepared(다시 물어도 됨), published(공개됨)다."""
        with closing(self._connect()) as db:
            if self._superseded(db, mail):
                return "ignored"
            key = mail.ref, mail.revision
            claimed = db.execute("INSERT OR IGNORE INTO offers(ref, revision, fingerprint, state) VALUES (?, ?, ?, 'asking')",
                                 (*key, mail.fingerprint()))
            known = None
            if not claimed.rowcount:
                known, fingerprint, state = db.execute(
                    "SELECT card_id, fingerprint, state FROM offers WHERE ref=? AND revision=?", key).fetchone()
                if fingerprint != mail.fingerprint():
                    return "check_required"
                if state == "published":
                    return "duplicate"
                # 준비한 실행이 침묵이나 실패로 끝나면 서버는 그 카드를 버린다. 공개 여부는 서버만 안다.
                if not db.execute("UPDATE offers SET state='asking' WHERE ref=? AND revision=? AND state='prepared'",
                                  key).rowcount:
                    return "check_required"
            try:
                args = dict(action="offer_mail", ref=mail.ref, revision=mail.revision,
                            number=mail.number, alias=mail.alias, targets=[] if mail.ambiguous else list(mail.targets),
                            ambiguous=mail.ambiguous)
                if not mail.ambiguous and mail.creates != ("both", "memo"):
                    args["creates"] = list(mail.creates)
                result = tool(args)
            except Exception:
                return "check_required"
            if result == {"error": "denied"}:
                # 서버는 카드를 쓰기 전에만 거절한다. 다음 실행에서 다시 묻되, 그 사이 답한 카드는 열지 않는다.
                db.execute("UPDATE offers SET state='prepared' WHERE ref=? AND revision=? AND state='asking'", key)
                return "check_required"
            card = result.get("card_id") if isinstance(result, dict) else None
            if not isinstance(card, str) or not card:
                return "check_required"
            if result.get("state") == "prepared":
                db.execute("UPDATE offers SET card_id=?, state='prepared' WHERE ref=? AND revision=?", (card, *key))
                return "prepared"
            if card != known or result.get("state") not in ("waiting", "answered", "expired", "stale"):
                return "check_required"
            db.execute("UPDATE offers SET state='published' WHERE ref=? AND revision=?", key)
            return "duplicate"

    def apply(self, tool: Tool, latest: Callable[[str], Mail | None], write: Write, check: Check) -> str:
        """활성 전달에 결합된 신뢰된 도구로만 답을 읽는다. 대화에서 받은 답 사본은 받지 않는다."""
        try:
            answer = tool({"action": "current"})
        except Exception:
            return "check_required"
        if not isinstance(answer, dict):
            return "denied"
        ref, revision, card, option = (answer.get(k) for k in ("ref", "revision", "card_id", "option_id"))
        if not (_valid_key(ref, revision) and isinstance(card, str) and card and isinstance(option, str)
                and option in LABELS and answer.get("label") == LABELS[option]):
            return "denied"
        with closing(self._connect()) as db:
            row = db.execute("SELECT fingerprint FROM offers WHERE ref=? AND revision=? AND card_id=?",
                             (ref, revision, card)).fetchone()
            if not row:
                return "denied"
            try:
                mail = latest(ref)
            except Exception:
                return "check_required"
            if (not isinstance(mail, Mail) or mail.fingerprint() != row[0] or self._superseded(db, mail)
                    or not mail.permits(option)):
                return "ask_again"
            picked = db.execute("UPDATE offers SET choice=?, state='published' WHERE card_id=? AND (choice IS NULL OR choice=?)",
                                (option, card, option))
            if not picked.rowcount:
                return "denied"
        if option == "close":
            return "closed"
        operation, where = option.split("_")
        for destination in (("notion", "memo") if where == "both" else ("memo",)):
            step = Operation(mail, destination, operation)
            status = self._once(step, latest, write, check)
            if status != "done":
                return status
        return "done"

    def sync(self, edit: NotionEdit, latest: Callable[[str], NotionEdit | None], write: Write, check: Check) -> str:
        """이미 연결된 메모만 갱신한다. 메일로 인한 노션 변경은 apply가 두 목적지를 맡는다."""
        if edit.origin != "human" or not _valid_key(edit.ref, edit.revision):
            return "ignored"
        try:
            if latest(edit.ref) != edit:
                return "ignored"
        except Exception:
            return "check_required"
        return self._once(Operation(edit, "memo", "update"), latest, write, check)

    def verify_pending(self, applied: Callable[[str], bool | None]) -> int:
        """차례 종료 뒤에는 쓰기 없이 작업 번호로 적용 여부만 확인한다. 미확인 건수를 돌려준다."""
        with closing(self._connect()) as db:
            for (key,) in db.execute("SELECT operation_key FROM writes WHERE confirmed=0").fetchall():
                try:
                    seen = applied(key)
                except Exception:
                    continue
                if seen is True:
                    db.execute("UPDATE writes SET confirmed=1 WHERE operation_key=?", (key,))
            return db.execute("SELECT COUNT(*) FROM writes WHERE confirmed=0").fetchone()[0]

    def _once(self, op: Operation, latest: Callable, write: Write, check: Check) -> str:
        with closing(self._connect()) as db:
            previous = db.execute("SELECT confirmed FROM writes WHERE operation_key=?", (op.key,)).fetchone()
            if previous and previous[0]:
                return "done"
            try:
                seen = check(op)
            except Exception:
                return "check_required"
            if seen is not True:
                if seen is not False or previous:
                    return "check_required"
                try:
                    if latest(op.item.ref) != op.item:
                        return "ask_again"
                except Exception:
                    return "check_required"
                # 변경된 판은 미확인 쓰기로 기록하지 않는다. 새 판 확인과 선점을 한 묶음으로 처리한다.
                db.execute("BEGIN IMMEDIATE")
                if isinstance(op.item, Mail) and self._superseded(db, op.item):
                    return "ask_again"
                claimed = db.execute("INSERT OR IGNORE INTO writes(operation_key) VALUES (?)", (op.key,))
                db.commit()
                if not claimed.rowcount:
                    return "check_required"
                try:
                    write(op)
                    if check(op) is not True:
                        return "check_required"
                except Exception:
                    # 결과를 잃었을 수 있다. 다음 호출도 읽기 증거가 생기기 전에는 진행하지 않는다.
                    return "check_required"
            db.execute("INSERT INTO writes VALUES (?, 1) ON CONFLICT(operation_key) DO UPDATE SET confirmed=1",
                       (op.key,))
            return "done"
