#!/usr/bin/env python3
"""삭제한 옛 `hejo` 플러그인이 Hermes에 남긴 대화 연결 기록만 지운다(표준 라이브러리만, 일회용).

  clean_legacy_routes.py [--home DIR]                                     조회만(기본)
  clean_legacy_routes.py --home DIR --apply --expect N --backup-dir DIR   정리
  clean_legacy_routes.py --home DIR --restore DIR                         연결 기록 되돌리기

대상은 `state.db`의 `gateway_routing` 행과 그 사본인 `sessions/sessions.json`의 항목이다. 대화 내용은 건드리지 않는다.
쓰기 명령은 `--home`을 명시해야 하고 게이트웨이가 멈춰 있어야 한다(`gateway.lock`을 끝까지 잡는다).
키·세션 id·scope·이름은 출력하지 않는다. 예외 글에는 값이 섞일 수 있어 종류만 적는다.
종료 코드: 0 성공, 1 실행 실패(DB의 기록은 그대로), 2 사용법 오류 또는 거부(아무것도 쓰지 않음).
DB에 반영한 뒤 결과 출력만 실패하면 0으로 끝내고 표준 오류에 알린다.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import math
import os
import re
import signal
import sqlite3
import stat
import sys
import tempfile
import time
from pathlib import Path
from typing import Callable, Iterator, NamedTuple, NoReturn, Optional

PLATFORM = "hejo"
KEY_RE = re.compile(rf"^agent:[^:]+:{PLATFORM}:")
FIELDS = ("scope", "session_key", "entry_json", "updated_at")
DB_WAIT_SECONDS = 10.0
LOCK_WAIT_SECONDS = 5.0
LOCK_RETRY_SECONDS = 0.1

EXIT_OK, EXIT_FAIL, EXIT_REFUSED = 0, 1, 2
TARGET, OTHER, AMBIGUOUS = "target", "other", "ambiguous"


class Refused(Exception):
    """사용법 오류나 거부(종료 코드 2). 아무것도 쓰기 전에만 낸다."""


class Failed(Exception):
    """실행 실패(종료 코드 1)."""


class Mirror(NamedTuple):
    raw: Optional[bytes]  # 파일이 없으면 None
    entries: dict


class Scan(NamedTuple):
    total: int
    rows: list  # 지울 행(FIELDS 순서의 튜플)
    db_ambiguous: int
    mirror_keys: set
    ambiguous: int


# -- 대상 판정 ----------------------------------------------------------------------------------------------------
def classify(key: object, entry: object) -> str:
    """키·`origin.platform`·`platform`이 모두 맞아야 대상이고, 일부만 맞으면 애매함이다."""
    key_hit = isinstance(key, str) and KEY_RE.match(key) is not None
    if not isinstance(entry, dict):
        return AMBIGUOUS if key_hit else OTHER
    origin = entry.get("origin")
    origin_hit = isinstance(origin, dict) and origin.get("platform") == PLATFORM
    hits = (key_hit, origin_hit, entry.get("platform") == PLATFORM)
    if all(hits):
        return TARGET
    return AMBIGUOUS if any(hits) else OTHER


def parse_entry(text: object) -> object:
    """`entry_json`을 읽은 값. 읽지 못하면 None."""
    if not isinstance(text, str):
        return None
    try:
        return json.loads(text)
    except (ValueError, RecursionError):
        return None


def restorable(row: tuple) -> bool:
    """백업했다가 같은 값으로 되돌릴 수 있는 자료형인가."""
    *texts, updated_at = row
    if not all(isinstance(text, str) for text in texts):
        return False
    return isinstance(updated_at, float) and math.isfinite(updated_at)


def read_rows(conn: sqlite3.Connection) -> tuple:
    """(전체 행 수, 대상 행, 애매한 행 수)."""
    total, targets, ambiguous = 0, [], 0
    query = f"SELECT {', '.join(FIELDS)} FROM gateway_routing ORDER BY scope, session_key"
    for row in conn.execute(query):
        total += 1
        kind = classify(row[1], parse_entry(row[2]))
        if kind == TARGET and restorable(row):
            targets.append(row)
        elif kind != OTHER:
            ambiguous += 1
    return total, targets, ambiguous


def scan(conn: sqlite3.Connection, mirror: Mirror) -> Scan:
    total, rows, db_ambiguous = read_rows(conn)
    db_keys = {row[1] for row in rows}
    mirror_keys, ambiguous = set(), db_ambiguous
    for key, entry in mirror.entries.items():
        if key.startswith("_"):
            continue
        kind = classify(key, entry)
        if kind == TARGET and key in db_keys:
            mirror_keys.add(key)
        elif kind != OTHER:  # 사본에만 있는 대상은 되돌릴 수 없으므로 애매함으로 센다
            ambiguous += 1
    return Scan(total, rows, db_ambiguous, mirror_keys, ambiguous)


def print_counts(found: Scan) -> None:
    print(f"db_total={found.total}")
    print(f"db_target={len(found.rows)}")
    print(f"mirror_target={len(found.mirror_keys)}")
    print(f"ambiguous={found.ambiguous}", flush=True)


def warn(text: str) -> None:
    with contextlib.suppress(Exception):
        print(text, file=sys.stderr, flush=True)


def print_result(**counts: int) -> None:
    """DB에 반영한 뒤의 결과. 출력하지 못해도 이미 끝난 일이므로 실패로 끝내지 않는다."""
    try:
        print("\n".join(f"{name}={count}" for name, count in counts.items()), flush=True)
    except Exception:  # noqa: BLE001 - 커밋한 뒤에는 어떤 오류도 실패 코드로 나가면 안 된다
        warn("DB 반영은 끝났지만 결과를 출력하지 못했다(조회로 확인한다)")


# -- 파일과 DB ----------------------------------------------------------------------------------------------------
def open_db(path: Path, params: str) -> sqlite3.Connection:
    """URI로 연다. `mode=ro`·`mode=rw`는 없는 파일을 만들지 않는다. 트랜잭션은 직접 연다."""
    if not path.is_file():
        raise Failed("state.db가 없다")
    return sqlite3.connect(f"{path.as_uri()}?{params}", uri=True, timeout=DB_WAIT_SECONDS, isolation_level=None)


def begin_immediate(conn: sqlite3.Connection) -> None:
    """쓰기 잠금을 실제 시계로 잰다. SQLite의 대기는 잠든 시간을 덜 세어 macOS에서 두 배까지 길어진다."""
    conn.execute("PRAGMA busy_timeout = 0")
    deadline = time.monotonic() + DB_WAIT_SECONDS
    while True:
        try:
            conn.execute("BEGIN IMMEDIATE")
            break
        except sqlite3.OperationalError as exc:
            if "locked" not in str(exc):
                raise
            if time.monotonic() >= deadline:
                raise Failed("다른 연결이 state.db의 쓰기 잠금을 놓지 않는다") from None
        time.sleep(LOCK_RETRY_SECONDS)
    conn.execute(f"PRAGMA busy_timeout = {int(DB_WAIT_SECONDS * 1000)}")


def write_transaction(path: Path, work: Callable[[sqlite3.Connection], int]) -> int:
    """`work`를 한 트랜잭션에서 돌리고 그 값을 돌려준다. 커밋한 뒤에는 예외를 내지 않는다."""
    conn = open_db(path, "mode=rw")
    try:
        begin_immediate(conn)
        try:
            result = work(conn)
            signal.signal(signal.SIGINT, signal.SIG_IGN)  # 커밋한 뒤 Ctrl-C로 실패 코드가 나가지 않게 한다
            conn.execute("COMMIT")
        except BaseException:
            if conn.in_transaction:
                conn.execute("ROLLBACK")
            raise
        return result
    finally:
        with contextlib.suppress(sqlite3.Error):
            conn.close()


@contextlib.contextmanager
def gateway_lock(home: Path) -> Iterator[None]:
    """게이트웨이가 멈춰 있을 때만 잡히는 잠금. 파일을 만들거나 고치지 않는다."""
    try:
        fd = os.open(home / "gateway.lock", os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        raise Refused("gateway.lock을 열 수 없다(홈 경로를 확인한다)") from None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise Refused("gateway.lock이 일반 파일이 아니다")
        deadline = time.monotonic() + LOCK_WAIT_SECONDS
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:  # Hermes의 상태 조회도 순간적으로 잡으므로 잠시 다시 시도한다
                if time.monotonic() >= deadline:
                    raise Refused("gateway.lock을 잡지 못했다(게이트웨이가 실행 중인지 확인한다)") from None
            time.sleep(LOCK_RETRY_SECONDS)
        yield
    finally:
        with contextlib.suppress(OSError):  # 커밋한 뒤일 수 있다. 잠금은 프로세스가 끝나면 풀린다
            os.close(fd)


def mirror_path(home: Path) -> Path:
    return Path(os.path.realpath(home / "sessions" / "sessions.json"))


def read_bytes(path: Path) -> Optional[bytes]:
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def read_mirror(home: Path) -> Mirror:
    try:
        raw = read_bytes(mirror_path(home))
        entries = {} if raw is None else json.loads(raw.decode("utf-8"))
    except (OSError, ValueError, RecursionError):
        raise Refused("sessions.json을 읽을 수 없다") from None
    if not isinstance(entries, dict):
        raise Refused("sessions.json의 최상위가 객체가 아니다")
    return Mirror(raw, entries)


def fsync_path(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_private(path: Path, data: bytes) -> None:
    """만들 때부터 0600인 새 파일."""
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())


def dump_json(value: object) -> bytes:
    try:
        return json.dumps(value, ensure_ascii=False, indent=2).encode("utf-8")
    except UnicodeEncodeError:  # 짝 없는 서로게이트는 이스케이프로만 쓸 수 있다
        return json.dumps(value, indent=2).encode("ascii")


# -- 정리와 되돌리기 ----------------------------------------------------------------------------------------------
def write_backup(folder: Path, conn: sqlite3.Connection, rows: list, mirror: Mirror) -> None:
    try:
        folder.mkdir(mode=0o700)
    except FileExistsError:
        raise Refused("백업 폴더가 이미 있다") from None
    write_private(folder / "rows.json", dump_json([dict(zip(FIELDS, row)) for row in rows]))
    if mirror.raw is not None:
        write_private(folder / "sessions.json", mirror.raw)
    copy = folder / "state.db"
    write_private(copy, b"")  # SQLite가 만들기 전에 0600으로 만들어 둔다
    with contextlib.closing(open_db(copy, "mode=rw")) as target:
        conn.backup(target)
    # immutable로 열어야 검사하면서 -wal·-shm을 만들지 않는다
    with contextlib.closing(open_db(copy, "mode=ro&immutable=1")) as target:
        if target.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise Failed("state.db 사본이 무결성 검사를 통과하지 못했다")
    for path in (copy, folder, folder.parent):
        fsync_path(path)


def replace_mirror(path: Path, mirror: Mirror, keys: set) -> None:
    """대상만 뺀 새 파일로 바꿔치기한다. 백업한 뒤 내용이 바뀌었으면 실패한다."""
    changed = "sessions.json이 백업한 뒤 바뀌었다"
    if not keys:
        if read_bytes(path) != mirror.raw:
            raise Failed(changed)
        return
    data = dump_json({key: entry for key, entry in mirror.entries.items() if key not in keys})
    fd, name = tempfile.mkstemp(prefix=".sessions.", suffix=".tmp", dir=path.parent)  # mkstemp는 0600으로 만든다
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        if read_bytes(path) != mirror.raw:
            raise Failed(changed)
        os.replace(name, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(name)
        raise
    fsync_path(path.parent)


def cmd_show(home: Path) -> None:
    with contextlib.closing(open_db(home / "state.db", "mode=ro")) as conn:
        print_counts(scan(conn, read_mirror(home)))


def cmd_apply(home: Path, expect: int, backup: str) -> None:
    db = home / "state.db"
    with gateway_lock(home):
        # 읽기 전용 연결로 읽고 백업한다. 읽기 트랜잭션 하나로 묶어 rows.json과 DB 사본의 시점을 맞춘다.
        with contextlib.closing(open_db(db, "mode=ro")) as conn:
            conn.execute("BEGIN")
            mirror = read_mirror(home)
            found = scan(conn, mirror)
            print_counts(found)
            if found.ambiguous:
                raise Refused("애매한 기록이 있다")
            if len(found.rows) != expect:
                raise Refused("대상 수가 --expect와 다르다")
            if os.path.lexists(backup):
                raise Refused("백업 폴더가 이미 있다")
            parent, name = os.path.split(backup.rstrip("/"))
            folder = resolve(parent or ".") / name
            write_backup(folder, conn, found.rows, mirror)

        def remove(conn: sqlite3.Connection) -> int:
            _, rows, ambiguous = read_rows(conn)
            if rows != found.rows or ambiguous != found.db_ambiguous:
                raise Failed("연결 기록이 백업한 뒤 바뀌었다")
            deleted = 0
            for row in rows:
                deleted += conn.execute(
                    "DELETE FROM gateway_routing WHERE scope = ? AND session_key = ? AND entry_json = ?", row[:3]
                ).rowcount
            if deleted != len(rows):
                raise Failed("지운 수가 대상 수와 다르다")
            replace_mirror(mirror_path(home), mirror, found.mirror_keys)
            return deleted

        deleted = write_transaction(db, remove)
    print_result(deleted_db=deleted, deleted_mirror=len(found.mirror_keys))


def read_backup_rows(folder: Path) -> list:
    """`rows.json`의 모양을 모두 확인한 행. 하나라도 어긋나거나 대상이 아니면 거부한다."""
    try:
        data = json.loads((folder / "rows.json").read_bytes().decode("utf-8"))
        if not isinstance(data, list):
            raise ValueError
        rows = []
        for item in data:
            if not isinstance(item, dict) or set(item) != set(FIELDS) or isinstance(item["updated_at"], bool):
                raise ValueError
            if isinstance(item["updated_at"], int):
                item["updated_at"] = float(item["updated_at"])
            row = tuple(item[field] for field in FIELDS)
            if not restorable(row) or classify(row[1], parse_entry(row[2])) != TARGET:
                raise ValueError
            for text in row[:3]:
                text.encode("utf-8")  # DB에 넣을 수 없는 글자를 미리 거른다
            rows.append(row)
    except (OSError, ValueError, OverflowError, RecursionError):
        raise Refused("rows.json을 읽을 수 없거나 모양이 다르다") from None
    return rows


def cmd_restore(home: Path, folder: Path) -> None:
    db = home / "state.db"
    with gateway_lock(home):
        rows = read_backup_rows(folder)
        with contextlib.closing(open_db(db, "mode=ro")) as conn:
            print_counts(scan(conn, read_mirror(home)))

        def insert(conn: sqlite3.Connection) -> int:
            query = f"INSERT OR IGNORE INTO gateway_routing ({', '.join(FIELDS)}) VALUES (?, ?, ?, ?)"
            return sum(conn.execute(query, row).rowcount for row in rows)

        restored = write_transaction(db, insert)
    print_result(restored_db=restored)


# -- 명령줄 -------------------------------------------------------------------------------------------------------
class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:  # argparse의 글에는 잘못 준 인자 값이 그대로 들어간다
        raise Refused("명령줄 인자가 잘못됐다(--help로 확인한다)")


def parse_args(argv: list) -> argparse.Namespace:
    parser = Parser(
        prog="clean_legacy_routes.py", allow_abbrev=False, description="옛 hejo 플러그인의 연결 기록을 조회하고 정리한다."
    )
    parser.add_argument("--home", metavar="DIR", help="Hermes 홈(조회의 기본값은 $HERMES_HOME, 없으면 ~/.hermes)")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--apply", action="store_true", help="대상을 백업하고 지운다")
    action.add_argument("--restore", metavar="DIR", help="백업 폴더의 rows.json을 되돌린다")
    parser.add_argument("--expect", metavar="N", type=int, help="지울 DB 행 수")
    parser.add_argument("--backup-dir", metavar="DIR", help="새로 만들 백업 폴더")
    args = parser.parse_args(argv)
    if "" in (args.home, args.restore, args.backup_dir):
        raise Refused("빈 경로는 쓸 수 없다")
    if (args.apply or args.restore is not None) and args.home is None:
        raise Refused("쓰기 명령에는 --home이 필요하다")
    if args.apply and (args.expect is None or args.backup_dir is None):
        raise Refused("--apply에는 --expect와 --backup-dir이 필요하다")
    if not args.apply and (args.expect is not None or args.backup_dir is not None):
        raise Refused("--expect와 --backup-dir은 --apply와 함께만 쓴다")
    return args


def resolve(path: str) -> Path:
    """운영체제가 실제로 여는 폴더의 정식 경로. 글자로 풀었을 때만 있는 경로는 거부한다."""
    try:
        real = os.path.realpath(path)
        if stat.S_ISDIR(os.stat(path).st_mode) and os.path.samefile(path, real):
            return Path(real)
    except (OSError, ValueError):
        pass
    raise Refused("지정한 폴더를 열 수 없다")


def main(argv: list) -> int:
    os.umask(0o077)
    try:
        args = parse_args(argv)
        home = resolve(args.home or os.environ.get("HERMES_HOME") or os.path.expanduser("~/.hermes"))
        if args.apply:
            cmd_apply(home, args.expect, args.backup_dir)
        elif args.restore is not None:
            cmd_restore(home, resolve(args.restore))
        else:
            cmd_show(home)
        return EXIT_OK
    except Refused as exc:
        code, reason = EXIT_REFUSED, f"거부: {exc}"
    except Failed as exc:
        code, reason = EXIT_FAIL, f"실패: {exc}"
    except (Exception, KeyboardInterrupt) as exc:  # noqa: BLE001 - 예외 글에는 기록의 값이 섞일 수 있다
        kind = os.strerror(exc.errno) if isinstance(exc, OSError) and exc.errno else type(exc).__name__
        code, reason = EXIT_FAIL, f"실패: 실행 도중 오류({kind})"
    warn(reason)
    return code


if __name__ == "__main__":
    exit_code = main(sys.argv[1:])
    for stream in (sys.stdout, sys.stderr):
        with contextlib.suppress(Exception):
            stream.flush()
    os._exit(exit_code)  # 파이썬의 마무리 단계가 끊긴 출력을 다시 쓰다가 종료 코드를 바꾸지 못하게 한다
