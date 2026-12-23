"""스킬 전체 목록의 계기·조회(계약 6절 **스킬 전체 목록과 한글 검색**).

- 목록은 공개 자료의 사본인 별도 파일 `skill_catalog.db`다. 받기와 만들기는 자식 프로세스 `skill_catalog_build.py`가 하고
  이 모듈은 시작만 시킨다. 파일을 고치거나 지우지 않는다(교체는 만들기가 한다).
- 만들기의 계기는 `page` 요청 하나뿐이다. 새로 받는 동안과 실패했을 때는 이전 목록을 그대로 준다.
- 이 파일의 SQLite 오류는 밖으로 내보내지 않는다. `HejoRoute`가 대화 DB의 `503`으로 바꾸기 때문이다.
- 검색어는 오류·로그·커서에 넣지 않는다.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import heapq
import json
import logging
import os
import sqlite3
import subprocess
import sys
import threading
import time
import unicodedata
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable
from urllib.parse import quote

from . import errors
from .skill_notes import _fields

log = logging.getLogger("hejo_app")

# 목록 주소와 넘김을 허용할 곳. 격리 시험은 플러그인 임시 사본에서 이 두 줄만 루프백 주소로 바꾼다(각각 한 줄로 둔다).
CATALOG_URL = "https://hermes-agent.nousresearch.com/docs/api/skills-index.json"
CATALOG_ORIGINS = ("https://hermes-agent.nousresearch.com", "https://nousresearch.github.io")

# 맞은 줄이 이보다 많으면 점수를 매기지 않고 정해진 순서로 준다(점수 계산은 건수에 비례해 느려진다).
WIDE_HITS = 20_000
SCHEMA_VERSION = 1
FRESH_SECONDS = 24 * 3600
RETRY_SECONDS = 600       # 실패한 뒤 저절로 다시 받기까지
USER_RETRY_SECONDS = 60   # 목록이 없을 때 사용자의 `다시 시도`를 받기까지
BUILD_SECONDS = 200       # 자식은 180초에 스스로 끝난다. 그래도 남아 있을 때의 한도
BUILD_ENV = ("PATH", "HOME", "TMPDIR")  # 토큰·프록시 계정이 자식에게 넘어가지 않게 이것만 준다
EXIT_BUSY = 5             # 다른 만들기가 도는 중(실패가 아니다)
EXIT_KINDS = {3: "fetch", 4: "invalid_data", 6: "timeout"}

GROUPS_MAX, WORDS_MAX, WORD_CHARS, LIMIT_MAX = 6, 8, 64, 100
# 칸마다의 무게. stem은 이름·설명·식별자·태그, exact는 이름·설명·태그 순서다.
_WEIGHTS = {"stem": "8.0, 3.0, 2.0, 3.0", "exact": "8.0, 3.0, 3.0"}
_TRUST_BONUS = 1.0  # bm25는 작을수록 잘 맞은 것이라 신뢰하는 줄에서 뺀다. 드문 낱말이 이름에 맞은 것보다는 작게 둔다
_ROW = "id, identifier, name, description, source, trust, repo"
_FIELDS = ("groups", "source", "cursor", "limit")


# -- 요청 --------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Query:
    groups: list[list[str]]
    source: str | None
    cursor: str | None
    limit: int


def _query(body: Any) -> Query:
    body = _fields(body, _FIELDS)
    for field in _FIELDS:
        if field not in body:
            raise errors.invalid_request(f"필수 필드가 없습니다: {field}", field)
    groups, source, cursor, limit = (body[field] for field in _FIELDS)
    if not isinstance(groups, list):
        raise errors.invalid_request("groups는 낱말 묶음의 배열이어야 합니다.", "groups")
    if len(groups) > GROUPS_MAX:
        raise errors.invalid_request(f"낱말 묶음은 {GROUPS_MAX}개까지입니다.", "groups")
    for group in groups:
        if not isinstance(group, list) or not all(isinstance(word, str) for word in group):
            raise errors.invalid_request("낱말 묶음은 문자열 배열이어야 합니다.", "groups")
        if not 1 <= len(group) <= WORDS_MAX:
            raise errors.invalid_request(f"묶음마다 낱말은 1~{WORDS_MAX}개입니다.", "groups")
        if not all(1 <= len(word) <= WORD_CHARS for word in group):
            raise errors.invalid_request(f"낱말은 1~{WORD_CHARS}자입니다.", "groups")
    if source is not None and not isinstance(source, str):
        raise errors.invalid_request("source는 문자열이거나 null이어야 합니다.", "source")
    if cursor is not None and not isinstance(cursor, str):
        raise errors.invalid_request("cursor는 문자열이거나 null이어야 합니다.", "cursor")
    if type(limit) is not int or not 1 <= limit <= LIMIT_MAX:  # bool은 int의 하위 형식이라 따로 막는다
        raise errors.invalid_request(f"limit은 1~{LIMIT_MAX} 정수여야 합니다.", "limit")
    return Query(groups, source, cursor, limit)


# -- 낱말 → 검색식 -------------------------------------------------------------------------------------------------
def _plain_text(text: str) -> str:
    """제어 문자(NUL은 검색식을 자른다)와 짝 없는 서로게이트(UTF-8로 못 바꾼다)를 빈칸으로."""
    return "".join(" " if unicodedata.category(ch) in ("Cc", "Cs") else ch for ch in text)


def _has_hangul(text: str) -> bool:
    return any("가" <= ch <= "힣" or "\u1100" <= ch <= "\u11ff" or "\u3130" <= ch <= "\u318f" for ch in text)


@dataclass(frozen=True)
class Word:
    text: str
    prefix: bool  # 앞부분 일치는 exact에서, 나머지는 stem에서 찾는다

    def match(self) -> str:
        """FTS5 문자열 하나로 감싼다. 안의 문법 글자는 글자일 뿐이고, 빈칸이 있으면 붙어 나오는 구가 된다."""
        return '"' + self.text.replace('"', '""') + '"' + (" *" if self.prefix else "")


def _words(groups: list[list[str]]) -> list[list[Word]]:
    """찾을 수 있는 낱말만 남긴 묶음들. 글자나 숫자가 없는 낱말은 무시하고, 그래서 빈 묶음은 뺀다."""
    found = []
    for group in groups:
        texts = [unicodedata.normalize("NFC", " ".join(_plain_text(word).split())) for word in group]
        texts = [text for text in dict.fromkeys(texts) if any(ch.isalnum() for ch in text)]
        # 하나뿐인 영어 낱말은 치는 도중일 수 있다. 빈칸이 든 것은 낱말이 아니라 구다.
        typing = len(texts) == 1 and len(texts[0]) >= 4 and texts[0].isascii() and " " not in texts[0] \
            and any(ch.isalpha() for ch in texts[0])
        if texts:
            found.append([Word(text, typing or _has_hangul(text)) for text in texts])
    return found


def _any_of(words: list[Word]) -> str:
    return "(" + " OR ".join(word.match() for word in words) + ")"


Part = tuple[str, str]  # (표, 검색식)


def _parts(words: list[Word]) -> list[Part]:
    split = (("stem", [w for w in words if not w.prefix]), ("exact", [w for w in words if w.prefix]))
    return [(table, _any_of(chosen)) for table, chosen in split if chosen]


def _all_legs(groups: list[list[Word]]) -> list[list[Part]]:
    """모두 맞아야 하는 조각들. 조각 안은 하나라도 맞으면 된다. 표 하나로 끝나는 묶음끼리는 검색식 하나로 합친다
    (따로 찾아 겹치는 줄을 고르면 흔한 낱말 하나 때문에 느려진다)."""
    legs, single = [], {"stem": [], "exact": []}  # type: ignore[var-annotated]
    for parts in map(_parts, groups):
        if len(parts) == 1:
            single[parts[0][0]].append(parts[0][1])
        else:
            legs.append(parts)
    return [[(table, " AND ".join(found))] for table, found in single.items() if found] + legs


# -- 조회 --------------------------------------------------------------------------------------------------------
class _Reader:
    """연결 하나로 요청 하나에 답한다. 연결은 연 파일을 끝까지 쥐므로 도중에 교체돼도 한 판만 읽는다."""

    def __init__(self, conn: sqlite3.Connection, query: Query) -> None:
        self.conn = conn
        self.query = query
        if conn.execute("PRAGMA user_version").fetchone()[0] != SCHEMA_VERSION:
            raise sqlite3.DatabaseError("unknown catalog version")
        meta = conn.execute("SELECT version, generated_at, built_at FROM meta").fetchone()
        if meta is None or not isinstance(meta[2], (int, float)):
            raise sqlite3.DatabaseError("catalog meta missing")
        self.version, self.generated_at, self.built_at = meta

    def page(self) -> dict[str, Any] | None:
        """한 쪽. 커서가 이 목록·조건의 것이 아니면 `None`."""
        counts = dict(self.conn.execute("SELECT source, count(*) FROM skills GROUP BY source"))
        if self.query.groups:
            match, total, mode = self._search()
        else:
            match, mode = None, "browse"
            total = sum(counts.values()) if self.query.source is None else counts.get(self.query.source, 0)
        seal = hashlib.sha256(json.dumps(
            [self.version, self.query.groups, self.query.source, match, mode]).encode()).hexdigest()[:32]
        after: list[Any] | None = None
        if self.query.cursor is not None:
            after = _open_cursor(self.query.cursor, seal, 3 if mode == "rank" else 1)
            if after is None:
                return None
        keys = self._ranked(after) if mode == "rank" else self._in_order(mode, after)
        more, keys = len(keys) > self.query.limit, keys[:self.query.limit]
        return {
            "state": "ready", "refreshing": False, "generated_at": self.generated_at,
            "items": self._items([key[-1] for key in keys]), "total": total,
            "next": _seal_cursor(seal, keys[-1]) if more else None, "match": match,
            "sources": [{"id": source, "count": count}
                        for source, count in sorted(counts.items(), key=lambda item: (-item[1], item[0]))],
        }

    def _search(self) -> tuple[str, int, str]:
        """맞은 줄의 id를 임시 표 `hits`에 모은다 → (match, 건수, 읽는 방식)."""
        self.conn.execute("PRAGMA temp_store = MEMORY")  # 검색 결과를 디스크에 남기지 않는다
        self.conn.execute("CREATE TEMP TABLE hits(id INTEGER PRIMARY KEY)")
        groups = _words(self.query.groups)
        if not groups:
            self.legs: list[list[Part]] = []
            return "all", 0, "wide"
        everything = [word for group in groups for word in group]
        match, total = "all", self._collect(_all_legs(groups), " AND ".join(map(_any_of, groups)))
        if not total and len(groups) > 1:
            match, total = "any", self._collect([_parts(everything)], _any_of(everything))
        return match, total, "wide" if total > WIDE_HITS else "rank"

    def _collect(self, legs: list[list[Part]], spelled: str) -> int:
        self.legs, self.spelled = legs, spelled  # spelled: 어간이 아니라 쓴 그대로 맞는지 exact에서 보는 식
        found = " INTERSECT ".join(
            "SELECT id FROM (" + " UNION ".join(f"SELECT rowid AS id FROM {t} WHERE {t} MATCH ?" for t, _ in leg) + ")"
            for leg in legs)
        values: list[Any] = [expression for leg in legs for _, expression in leg]
        if self.query.source is not None:
            found = (f"SELECT id FROM ({found}) AS f WHERE EXISTS "
                     "(SELECT 1 FROM skills AS s INDEXED BY skills_source WHERE s.source = ? AND s.id = f.id)")
            values.append(self.query.source)
        self.conn.execute(f"INSERT INTO hits {found}", values)
        return self.conn.execute("SELECT count(*) FROM hits").fetchone()[0]

    def _in_order(self, mode: str, after: list[Any] | None) -> list[tuple[int]]:
        """정해진 순서(id)로 한 쪽과 한 줄 더. 앞쪽을 건너뛰며 세지 않게 마지막 id 뒤부터 읽는다."""
        table, where, values = "hits" if mode == "wide" else "skills", "id > ?", [after[0] if after else 0]
        if mode == "browse" and self.query.source is not None:
            where, values = "source = ? AND id > ?", [self.query.source, *values]
        return self.conn.execute(
            f"SELECT id FROM {table} WHERE {where} ORDER BY id LIMIT ?", (*values, self.query.limit + 1)).fetchall()

    def _ranked(self, after: list[Any] | None) -> list[tuple[int, float, int]]:
        """(어간만 맞았는가, 점수, id) 순서로 한 쪽과 한 줄 더. bm25는 낱말마다의 합이라 조각별로 더해도 같다."""
        scores: dict[int, float] = {}
        for table, expression in (part for leg in self.legs for part in leg):
            for row, score in self.conn.execute(
                    # CROSS JOIN은 순서를 고정한다. 뒤집히면 줄마다 검색을 새로 연다.
                    f"SELECT hits.id, bm25({table}, {_WEIGHTS[table]}) FROM {table} CROSS JOIN hits "
                    f"ON hits.id = {table}.rowid WHERE {table} MATCH ?", (expression,)):
                scores[row] = scores.get(row, 0.0) + score
        spelled = {row for row, in self.conn.execute(
            "SELECT hits.id FROM exact CROSS JOIN hits ON hits.id = exact.rowid WHERE exact MATCH ?", (self.spelled,))}
        trusted = {row for row, in self.conn.execute(
            "SELECT hits.id FROM hits CROSS JOIN skills ON skills.id = hits.id WHERE skills.trust = 'trusted'")}
        keys = ((0 if row in spelled else 1, round(score - (_TRUST_BONUS if row in trusted else 0.0), 6), row)
                for row, score in scores.items())
        if after is not None:
            last = tuple(after)
            keys = (key for key in keys if key > last)  # type: ignore[assignment]
        return heapq.nsmallest(self.query.limit + 1, keys)

    def _items(self, ids: list[int]) -> list[dict[str, Any]]:
        rows = {row[0]: row for row in self.conn.execute(
            f"SELECT {_ROW} FROM skills WHERE id IN ({', '.join('?' * len(ids))})", ids)}
        if len(rows) != len(ids) or not all(isinstance(value, str) for row in rows.values() for value in row[1:6]):
            raise sqlite3.DatabaseError("catalog rows broken")  # 가운데가 깨진 파일은 오류 없이 엉뚱한 값을 주기도 한다
        return [{"identifier": identifier, "name": name, "description": description, "source": source,
                 "trust_level": trust, "repo": repo}
                for _, identifier, name, description, source, trust, repo in (rows[row] for row in ids)]


def _seal_cursor(seal: str, key: tuple[Any, ...]) -> str:
    return base64.urlsafe_b64encode(json.dumps([seal, *key]).encode()).decode().rstrip("=")


def _open_cursor(text: str, seal: str, size: int) -> list[Any] | None:
    """위치. 풀 수 없거나 다른 판·조건·방식의 커서면 `None`."""
    try:
        found = json.loads(base64.b64decode(text + "=" * (-len(text) % 4), altchars=b"-_", validate=True))
    except (ValueError, RecursionError):
        return None
    if not isinstance(found, list) or len(found) != size + 1 or found[0] != seal:
        return None
    position = found[1:]
    if type(position[-1]) is not int or not 0 < position[-1] < 2**63:
        return None
    if size == 3 and (position[0] not in (0, 1) or type(position[1]) is not float):
        return None
    return position


# -- 계기 --------------------------------------------------------------------------------------------------------
class SkillCatalog:
    """`folder`는 `$HERMES_HOME/hejo_app`. 만들 때는 디스크·네트워크를 쓰지 않는다(첫 요청이 계기다).

    바꿔 끼울 수 있는 것(시험·격리 실행): `url`, `origins`, `clock`, `builder`(자식 스크립트), `build_seconds`,
    `start_build(done)`(만들기를 시작하고 바로 돌아온다. 끝나면 `done(종료 코드)`를 부르며 띄우지 못했으면 `None`이다)."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.path = folder / "skill_catalog.db"
        self.url = CATALOG_URL
        self.origins = CATALOG_ORIGINS
        self.clock: Callable[[], float] = time.time
        self.builder = Path(__file__).with_name("skill_catalog_build.py")
        self.build_seconds: float = BUILD_SECONDS
        self.start_build: Callable[[Callable[[int | None], None]], None] = self._start_child
        self._lock = threading.Lock()
        self._building = False
        self._builds = 0  # 끝난 만들기 수. 읽는 사이에 새 목록이 들어왔는지 본다
        self._ended: tuple[float, tuple[int, ...] | None] | None = None  # (끝난 때, 성공했으면 그 파일의 표지)

    async def page(self, body: Any) -> dict[str, Any]:
        query = _query(body)
        builds = self._builds
        built_at, page = await asyncio.to_thread(self._read, query)
        if built_at is None and builds != self._builds:  # 읽는 사이에 만들기가 끝났다
            built_at, page = await asyncio.to_thread(self._read, query)
        if built_at is None:
            refreshing = self._refresh(USER_RETRY_SECONDS if query.cursor is None else RETRY_SECONDS)
            return {"state": "preparing" if refreshing else "unavailable", "refreshing": refreshing, "generated_at": None,
                    "items": [], "total": 0, "next": None, "match": None, "sources": []}
        refreshing = self._building if self._is_fresh(built_at) else self._refresh(RETRY_SECONDS)
        if page is None:
            raise errors.invalid_cursor()
        return {**page, "refreshing": refreshing}

    # -- 읽기(스레드에서) --
    def _open(self) -> closing[sqlite3.Connection]:
        address = f"file:{quote(os.fsencode(self.path.absolute()))}?mode=ro"
        return closing(sqlite3.connect(address, uri=True, isolation_level=None))

    def _read(self, query: Query) -> tuple[float | None, dict[str, Any] | None]:
        """(만든 때, 한 쪽). 파일이 없거나 깨졌으면 만든 때가 `None`, 커서가 틀리면 쪽만 `None`이다."""
        query = Query(query.groups, None if query.source is None else _plain_text(query.source), query.cursor, query.limit)
        try:
            with self._open() as conn:
                reader = _Reader(conn, query)
                return reader.built_at, reader.page()
        except (sqlite3.Error, TypeError) as exc:  # TypeError: 깨진 파일이 준 값의 형식이 다르다
            if self.path.exists():  # 없는 것은 처음 여는 보통의 경우다
                log.warning("skill catalog unreadable: %s", type(exc).__name__)
            return None, None

    def _is_fresh(self, built_at: float) -> bool:
        return abs(self.clock() - built_at) < FRESH_SECONDS  # 시계가 뒤로 가 앞날에 만든 것이 돼도 언젠가 새로 받는다

    def _stamp(self) -> tuple[int, ...] | None:
        try:
            stat = self.path.stat()
        except OSError:
            return None
        return stat.st_ino, stat.st_size, stat.st_mtime_ns

    # -- 만들기 --
    def _refresh(self, wait: float) -> bool:
        """만들기가 돌고 있게 한다 → 지금 도는 중인가. 끝난 지 `wait`초가 안 됐으면 시작하지 않는다. 성공한 뒤에도
        그 파일이 그대로면 기다린다(읽지 못하는 목록을 요청마다 다시 받지 않게)."""
        with self._lock:
            if self._building:
                return True
            if self._ended is not None and 0 <= self.clock() - self._ended[0] < wait \
                    and self._ended[1] in (None, self._stamp()):
                return False
            self._building = True
        try:
            self.start_build(self._finish)
        except Exception as exc:  # noqa: BLE001 - 스레드를 못 띄운 것도 받기 실패로 본다
            log.warning("skill catalog build not started: %s", type(exc).__name__)
            self._finish(None)
        return self._building

    def _finish(self, code: int | None) -> None:
        """종료 코드 0이라도 새 목록이 읽혀야 성공이다(다른 곳이 자식을 거두면 코드가 0으로 보인다)."""
        ended: tuple[float, tuple[int, ...] | None] | None = None
        if code != EXIT_BUSY:
            stamp = self._stamp() if code == 0 and self._has_new() else None
            ended = (self.clock(), stamp)
            if stamp is None:
                kind = "not_started" if code is None else "unusable" if code == 0 else EXIT_KINDS.get(code, "crashed")
                log.warning("skill catalog build failed: %s (exit %s)", kind, code)
        with self._lock:
            self._ended = ended
            self._builds += 1
            self._building = False

    def _has_new(self) -> bool:
        built_at, _ = self._read(Query([], None, None, 1))
        return built_at is not None and self._is_fresh(built_at)

    def _start_child(self, done: Callable[[int | None], None]) -> None:
        # asyncio의 하위 프로세스는 루프와 그 감시자에 기대므로 쓰지 않는다. 데몬 스레드라 웹앱의 종료를 붙잡지 않는다.
        def work() -> None:
            code = None
            try:
                code = self._run_child()
            finally:  # 뜻밖의 예외에도 끝났다고 알린다. 아니면 영영 받는 중으로 남는다
                done(code)

        threading.Thread(target=work, name="hejo-skill-catalog", daemon=True).start()

    def _run_child(self) -> int | None:
        if not sys.executable:
            return None
        command = [sys.executable, "-I", str(self.builder), "--url", self.url]
        for origin in self.origins:
            command += ["--allow", origin]
        try:
            self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            child = subprocess.Popen(
                [*command, "--out", str(self.path)], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, env={name: os.environ[name] for name in BUILD_ENV if name in os.environ})
        except (OSError, ValueError):
            return None
        # 표준 입력을 쥐고만 있는다. 웹앱이 죽으면 닫히고, 자식은 EOF를 보고 끝난다.
        with child:
            try:
                return child.wait(self.build_seconds)
            except subprocess.TimeoutExpired:
                child.kill()
                return 6
