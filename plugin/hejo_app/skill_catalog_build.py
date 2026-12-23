"""공개 스킬 목록을 받아 `skill_catalog.db`를 만드는 별도 프로세스(표준 라이브러리만).

부르는 규약: `python -I skill_catalog_build.py --url <주소> --allow <scheme://호스트[:포트]>… --out <파일>`
종료 코드 0 성공, 3 받기 실패, 4 자료가 맞지 않음, 5 다른 만들기가 도는 중, 6 시간 초과.
성공하면 표준 출력에 `{"version","count"}` 한 줄만 쓴다. 그 밖의 코드(1 디스크 오류·중단, 2 인자 오류)는 만들기 실패다.

- 부르는 쪽은 표준 입력 파이프를 끝까지 쥐고 있어야 한다. EOF를 보면 부모가 사라진 것으로 보고 바로 끝난다.
- 원본은 바깥에서 온 자료다. 실행하거나 권한 판단에 쓰지 않고, 모양이 다른 줄은 빼거나 다듬는다.
- 새 파일은 임시 이름에 만들고 확인한 뒤 바꾼다. 실패하면 이전 파일이 그대로 남는다.
- 주소와 원본 글은 오류에 넣지 않는다. 표준 오류에는 실패 종류만 남긴다.
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import http.client
import json
import os
import re
import sqlite3
import ssl
import sys
import threading
import time
import zlib
from contextlib import closing
from pathlib import Path
from typing import Any, NoReturn
from urllib.parse import SplitResult, urljoin, urlsplit

EXIT_FAILED = 1  # 규약에 없는 실패(디스크 오류, 부모가 사라짐)
EXIT_FETCH = 3
EXIT_DATA = 4
EXIT_BUSY = 5
EXIT_TIMEOUT = 6

MAX_SECONDS = 180.0
STALL_SECONDS = 20.0  # 연결하거나 다음 조각을 기다리는 한도. 전체 한도는 MAX_SECONDS가 따로 잰다
MAX_HOPS = 3
WIRE_MAX_BYTES = 80 * 1024 * 1024
BODY_MAX_BYTES = 400 * 1024 * 1024
MIN_ROWS = 1500  # Hermes가 자기 목록을 만들 때 거는 최솟값(scripts/build_skills_index.py)

IDENTIFIER_CHARS, NAME_CHARS, DESCRIPTION_CHARS = 512, 200, 500
SOURCE_CHARS, REPO_CHARS, GENERATED_CHARS = 64, 200, 64

LOCK_NAME = "skill_catalog.lock"
SCHEMA_VERSION = 1
_LOOPBACK = frozenset({"127.0.0.1", "localhost", "::1"})
_REDIRECTS = frozenset({301, 302, 303, 307, 308})
# 제어 문자, 유니코드 줄바꿈, 짝 없는 서로게이트(SQLite에 넣을 수 없다)
_UNSAFE_RE = re.compile("[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]")
_NO_DESCRIPTION_RE = re.compile(r"Indexed by skills\.sh from \S+")
_READABLE_START_RE = re.compile("[A-Za-z\u1100-\u11ff\u3131-\u318e\uac00-\ud7a3]")

# P3(`skill_catalog.py`)와 맞춘 구조. 바꾸면 SCHEMA_VERSION도 올린다.
_SCHEMA = f"""
PRAGMA journal_mode = OFF;
PRAGMA synchronous = OFF;
PRAGMA user_version = {SCHEMA_VERSION};
CREATE TABLE skills (
  id INTEGER PRIMARY KEY, identifier TEXT NOT NULL, name TEXT NOT NULL, description TEXT NOT NULL,
  source TEXT NOT NULL, trust TEXT NOT NULL, repo TEXT);
CREATE VIRTUAL TABLE stem USING fts5(name, description, identifier, tags, content='', tokenize='porter unicode61');
CREATE VIRTUAL TABLE exact USING fts5(name, description, identifier, tags, content='', tokenize='unicode61');
CREATE TABLE meta (version TEXT NOT NULL, generated_at TEXT, built_at REAL NOT NULL);
"""

# (식별자, 이름, 설명, 출처, 등급, 저장소, 태그)
Row = tuple[str, str, str, str, str, "str | None", str]


class Stop(Exception):
    """정한 종료 코드로 끝낸다. 까닭은 종류만 적는다."""

    def __init__(self, code: int, kind: str) -> None:
        super().__init__(kind)
        self.code = code


# -- 받기 --------------------------------------------------------------------------------------------------------
def origin_of(url: str) -> tuple[str, str, int]:
    """(scheme, 호스트, 포트). https가 아니면 루프백만 받는다(시험·격리 실행용). 계정이 든 주소는 받지 않는다."""
    target = urlsplit(url)
    host = (target.hostname or "").lower()
    if not host or "@" in target.netloc:
        raise ValueError("unsupported address")
    if target.scheme != "https" and not (target.scheme == "http" and host in _LOOPBACK):
        raise ValueError("unsupported address")
    return target.scheme, host, target.port or (443 if target.scheme == "https" else 80)


def _connect(url: str) -> http.client.HTTPConnection:
    scheme, host, port = origin_of(url)
    if scheme == "http":
        conn = http.client.HTTPConnection(host, port, timeout=STALL_SECONDS)
        conn.connect()
        return conn
    try:
        return _connect_tls(host, port, ssl.create_default_context())
    except ssl.SSLCertVerificationError as error:
        # 일부 파이썬 배포판은 기본 인증서 묶음이 비어 있다. certifi 묶음으로 한 번 더 본다(skill_notes와 같다. 검증은 그대로 한다).
        try:
            import certifi  # type: ignore[import-not-found]
        except ImportError:
            raise error from None
        return _connect_tls(host, port, ssl.create_default_context(cafile=certifi.where()))


def _connect_tls(host: str, port: int, context: ssl.SSLContext) -> http.client.HTTPConnection:
    conn = http.client.HTTPSConnection(host, port, timeout=STALL_SECONDS, context=context)
    try:
        conn.connect()
    except BaseException:
        conn.close()
        raise
    return conn


def _request(conn: http.client.HTTPConnection, target: SplitResult) -> http.client.HTTPResponse:
    path = (target.path or "/") + (f"?{target.query}" if target.query else "")
    # 보내는 헤더는 여기 적힌 것이 전부다(Host는 연결이 붙인다).
    conn.putrequest("GET", path, skip_accept_encoding=True)
    conn.putheader("Accept", "application/json")
    conn.putheader("Accept-Encoding", "gzip")
    conn.putheader("User-Agent", "hejo-skill-catalog")
    conn.endheaders()
    return conn.getresponse()


def read_body(response: http.client.HTTPResponse) -> bytes:
    """본문을 받으면서 푼다. 받은 크기와 푼 크기를 조각마다 보고 한도를 넘으면 바로 멈춘다."""
    encoding = (response.getheader("Content-Encoding") or "identity").strip().lower()
    if encoding not in ("gzip", "identity"):
        raise Stop(EXIT_DATA, "encoding")
    expected = response.length  # chunked면 None
    if expected is not None and expected > WIRE_MAX_BYTES:
        raise Stop(EXIT_DATA, "too_large")
    inflater = zlib.decompressobj(wbits=31) if encoding == "gzip" else None
    parts: list[bytes] = []
    received = size = 0
    while chunk := response.read1(65536):
        received += len(chunk)
        if received > WIRE_MAX_BYTES:
            raise Stop(EXIT_DATA, "too_large")
        if inflater is not None:
            try:  # 한도보다 한 바이트만 더 풀어 본다. 작은 조각이 크게 부풀어도 그 이상 메모리를 쓰지 않는다
                chunk = inflater.decompress(chunk, BODY_MAX_BYTES - size + 1)
            except zlib.error:
                raise Stop(EXIT_DATA, "gzip") from None
            if inflater.unused_data:
                raise Stop(EXIT_DATA, "gzip")
        size += len(chunk)
        if size > BODY_MAX_BYTES:
            raise Stop(EXIT_DATA, "too_large")
        parts.append(chunk)
    if expected is not None and received < expected:
        raise Stop(EXIT_FETCH, "cut_off")  # read1은 도중에 끊겨도 오류를 내지 않는다
    if inflater is not None and not inflater.eof:
        raise Stop(EXIT_DATA, "gzip")
    return b"".join(parts)


def fetch(url: str, allowed: set[tuple[str, str, int]]) -> bytes:
    """로그인 정보·쿠키·프록시 없이 GET. 넘김은 허용한 곳으로만 MAX_HOPS번까지 따른다.

    `http.client`를 직접 쓴다: 환경의 프록시 설정, `.netrc`, 토큰 변수를 읽지 않는다."""
    try:
        for _ in range(MAX_HOPS + 1):
            with closing(_connect(url)) as conn:
                response = _request(conn, urlsplit(url))
                if response.status == 200:
                    return read_body(response)
                location = response.getheader("Location")
                if response.status not in _REDIRECTS or not location:
                    raise Stop(EXIT_FETCH, "status")
            url = urljoin(url, location)
            if origin_of(url) not in allowed:
                raise Stop(EXIT_FETCH, "redirect_not_allowed")
        raise Stop(EXIT_FETCH, "too_many_redirects")
    except (OSError, http.client.HTTPException, ValueError):  # ValueError: 주소로 쓸 수 없는 Location
        raise Stop(EXIT_FETCH, "unreachable") from None


# -- 검사와 순서 --------------------------------------------------------------------------------------------------
def clean(value: Any, limit: int | None = None) -> str:
    """글이 아니면 빈 글. 줄바꿈·제어 문자는 빈칸으로 바꾸고 한도에서 자른다."""
    if not isinstance(value, str):
        return ""
    return _UNSAFE_RE.sub(" ", value).strip()[:limit].rstrip()


def read_row(raw: Any) -> Row | None:
    """쓸 수 있는 줄이면 다듬은 값, 아니면 `None`.

    - 식별자는 설치할 때 그대로 쓰는 값이라 고치지 않는다. 글이 아니거나, 비었거나, 512자를 넘거나, 제어 문자가 있으면 줄을 뺀다.
    - 출처는 고르는 기준이라 자르지 않는다. 비었거나 64자를 넘으면 줄을 뺀다.
    - 저장소는 보여 주기만 하므로 200자에서 자르고, 없으면 `None`이다.
    - 이름이 없으면 식별자의 끝 이름을 쓴다(설치할 수 있는 줄을 숨기지 않는다).
    """
    if not isinstance(raw, dict):
        return None
    identifier = raw.get("identifier")
    if not isinstance(identifier, str) or not identifier.strip() or len(identifier) > IDENTIFIER_CHARS:
        return None
    source = clean(raw.get("source"))
    if _UNSAFE_RE.search(identifier) or not source or len(source) > SOURCE_CHARS:
        return None
    name = clean(raw.get("name"), NAME_CHARS) or clean(identifier.rsplit("/", 1)[-1], NAME_CHARS) or identifier[:NAME_CHARS]
    description = clean(raw.get("description"))
    if _NO_DESCRIPTION_RE.fullmatch(description):
        description = ""
    # 등급은 `trusted`만 그대로 믿는다. 공식 밖의 줄이 스스로 `builtin`이라고 해도 커뮤니티다.
    trust = "trusted" if raw.get("trust_level") == "trusted" else "community"
    tags = raw.get("tags")
    words = " ".join(filter(None, map(clean, tags))) if isinstance(tags, list) else ""
    return (identifier, name, description[:DESCRIPTION_CHARS].rstrip(), source, trust,
            clean(raw.get("repo"), REPO_CHARS) or None, words)


def _order(row: Row) -> tuple[bool, bool, bool, str, str]:
    identifier, name, description, _, trust, _, _ = row
    return trust != "trusted", not description, not _READABLE_START_RE.match(name), name.casefold(), identifier


def read_catalog(body: bytes) -> tuple[list[Row], str | None]:
    """(정해진 순서의 줄, 원본이 적은 만든 때). 공식 스킬은 뺀다(원본은 Hermes `hub/official`)."""
    try:
        data = json.loads(body)
    except (ValueError, RecursionError):
        raise Stop(EXIT_DATA, "json") from None
    skills = data.get("skills") if isinstance(data, dict) else None
    if not isinstance(skills, list):
        raise Stop(EXIT_DATA, "shape")
    seen: set[str] = set()  # 공식 줄의 식별자도 담는다. 바깥 줄이 같은 식별자로 끼어들지 못한다
    rows: list[Row] = []
    for raw in skills:
        row = read_row(raw)
        if row is None or row[0] in seen:
            continue
        outside = row[3].lower() != "official"
        if outside and row[0].lower().startswith("official/"):
            continue  # 바깥 줄이 공식 식별자를 쓰면 설치할 때 다른 스킬이 들어온다
        seen.add(row[0])
        if outside:
            rows.append(row)
    if len(seen) < MIN_ROWS:
        raise Stop(EXIT_DATA, "too_few")
    rows.sort(key=_order)
    raw_time = data.get("generated_at")
    generated_at = clean(raw_time)
    if not generated_at or generated_at != raw_time or len(generated_at) > GENERATED_CHARS:
        return rows, None
    return rows, generated_at


# -- 만들기 ------------------------------------------------------------------------------------------------------
def build(path: Path, rows: list[Row], version: str, generated_at: str | None) -> None:
    """빈 임시 파일에 표를 만들고 확인한다. 바꿔 넣기는 부르는 쪽이 한다."""
    os.close(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))  # SQLite가 만들면 600이 아니다
    with closing(sqlite3.connect(path)) as db:
        db.executescript(_SCHEMA)
        db.executemany("INSERT INTO skills VALUES (?, ?, ?, ?, ?, ?, ?)", ((i, *row[:6]) for i, row in enumerate(rows, 1)))
        db.executemany("INSERT INTO stem(rowid, name, description, identifier, tags) VALUES (?, ?, ?, ?, ?)",
                       ((i, row[1], row[2], row[0], row[6]) for i, row in enumerate(rows, 1)))
        db.executemany("INSERT INTO exact(rowid, name, description, identifier, tags) VALUES (?, ?, ?, ?, ?)",
                       ((i, row[1], row[2], row[0], row[6]) for i, row in enumerate(rows, 1)))
        db.execute("CREATE INDEX skills_source ON skills(source, id)")
        db.execute("INSERT INTO meta VALUES (?, ?, ?)", (version, generated_at, time.time()))
        db.commit()
    with closing(sqlite3.connect(path)) as db:
        if db.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise sqlite3.DatabaseError("quick_check")
        for table in ("skills", "stem", "exact"):
            if db.execute(f"SELECT count(*) FROM {table}").fetchone()[0] != len(rows):
                raise sqlite3.DatabaseError("count")
    with open(path, "rb") as done:
        os.fsync(done.fileno())  # 만드는 동안 synchronous를 껐으므로 바꿔 넣기 전에 한 번 내린다


def _hold_lock(folder: Path) -> int:
    """잠금은 프로세스가 끝날 때 풀린다(강제로 끝나도 남지 않는다)."""
    lock = os.open(folder / LOCK_NAME, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise Stop(EXIT_BUSY, "busy") from None
    return lock


def _remove(temp: Path) -> None:
    """임시 파일과, 만들다 죽으면 남을 수 있는 저널을 지운다. 잠금을 잡은 뒤에만 부른다."""
    for path in (temp, temp.with_name(temp.name + "-journal")):
        path.unlink(missing_ok=True)


def _watch(owned: list[Path]) -> None:
    """시간 한도와 부모의 죽음을 본다. 본 흐름이 연결·SQLite 안에 멈춰 있어도 끝낼 수 있게 스레드에서 프로세스를 바로 끝낸다."""

    def leave(code: int) -> NoReturn:
        try:
            for temp in owned:
                _remove(temp)
        finally:
            os._exit(code)

    def wait_for_parent() -> None:
        try:
            while os.read(0, 4096):
                pass
        except OSError:
            pass  # 표준 입력이 없다. 지켜보는 부모도 없는 것이다
        leave(EXIT_FAILED)

    timer = threading.Timer(MAX_SECONDS, leave, [EXIT_TIMEOUT])
    timer.daemon = True
    timer.start()
    threading.Thread(target=wait_for_parent, daemon=True).start()


def run(url: str, allowed: set[tuple[str, str, int]], out: Path) -> dict[str, Any]:
    owned: list[Path] = []
    _watch(owned)
    _hold_lock(out.parent)
    temp = out.with_name(out.name + ".tmp")  # 잠금 안에서 하나만 돌므로 이름도 하나면 된다
    owned.append(temp)
    _remove(temp)
    try:
        body = fetch(url, allowed)
        version = hashlib.sha256(body).hexdigest()[:16]
        rows, generated_at = read_catalog(body)
        del body
        build(temp, rows, version, generated_at)
        os.replace(temp, out)
    finally:
        _remove(temp)
    return {"version": version, "count": len(rows)}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--url", required=True)
    parser.add_argument("--allow", action="append", default=[])
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args(argv)
    try:
        origin_of(args.url)
        allowed = {origin_of(origin) for origin in args.allow}
    except ValueError:
        parser.error("unsupported address")
    try:
        result = run(args.url, allowed, args.out)
    except Stop as stop:
        print(stop, file=sys.stderr)
        return stop.code
    except Exception as error:  # noqa: BLE001 - 글과 경로가 섞인 추적을 남기지 않고 종류만 적는다
        print(type(error).__name__, file=sys.stderr)
        return EXIT_FAILED
    print(json.dumps(result), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
