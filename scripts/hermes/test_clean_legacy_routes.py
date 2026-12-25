"""clean_legacy_routes.py의 자동 시험(AC-1~AC-6). 임시 폴더의 가짜 자료로만 돈다.

    python3 scripts/hermes/test_clean_legacy_routes.py -v

도구는 하위 프로세스로 실행하고 HOME, HERMES_HOME, TMPDIR, 작업 폴더를 모두 임시 폴더로 바꾼다.
"""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
from typing import NamedTuple, Optional
import unittest

TOOL = Path(__file__).resolve().with_name("clean_legacy_routes.py")
RUN_TIMEOUT = 120

# 가짜 키·세션 id·scope·이름에는 모두 이 표식이 들어간다. 출력에 나오면 자료가 샌 것이다.
MARK = "zz7qmark"
AGENT = "agent" + MARK
SCOPE_A = "/fake-scope/" + MARK + "-a"
SCOPE_B = "/fake-scope/" + MARK + "-b"

QUERY_KEYS = {"db_total", "db_target", "mirror_target", "ambiguous"}
APPLY_KEYS = QUERY_KEYS | {"deleted_db", "deleted_mirror"}
RESTORE_KEYS = QUERY_KEYS | {"restored_db"}

ROUTING_DDL = """
CREATE TABLE gateway_routing (
    scope TEXT NOT NULL DEFAULT '',
    session_key TEXT NOT NULL,
    entry_json TEXT NOT NULL,
    updated_at REAL NOT NULL,
    PRIMARY KEY (scope, session_key)
)
"""
OMIT = object()

# 도구를 그대로 돌리되 COMMIT만 실패하게 한다.
COMMIT_FAILS = """
import runpy, sqlite3, sys
connect = sqlite3.connect
class Connection(sqlite3.Connection):
    def execute(self, sql, *values):
        if sql == "COMMIT":
            raise sqlite3.OperationalError("disk I/O error")
        return super().execute(sql, *values)
sqlite3.connect = lambda *args, **options: connect(*args, factory=Connection, **options)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""

# 도구를 그대로 돌리되 게이트웨이 잠금 파일을 닫은 직후 오류를 낸다.
LOCK_CLOSE_FAILS = """
import os, pathlib, runpy, sys  # Python 3.9의 pathlib은 불러올 때 os.open을 가져가므로 먼저 불러온다
real_open, real_close, locks = os.open, os.close, set()
def fake_open(path, *args, **options):
    fd = real_open(path, *args, **options)
    if str(path).endswith("gateway.lock"):
        locks.add(fd)
    return fd
def fake_close(fd):
    real_close(fd)
    if fd in locks:
        locks.discard(fd)
        raise OSError(5, "close")
os.open, os.close = fake_open, fake_close
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""


# 자료 -----------------------------------------------------------------------

def route_key(platform, tail):
    return f"agent:{AGENT}:{platform}:dm:{MARK}:{tail}"


def origin_of(platform):
    return {"platform": platform, "chat_id": f"room:{MARK}", "chat_name": f"예시 {MARK}",
            "chat_type": "dm", "user_id": f"u-{MARK}"}


def entry(key, platform="hejo", origin=OMIT, drop=()):
    """3.1의 예와 같은 모양. origin을 주지 않으면 platform과 같은 플랫폼으로 채운다."""
    value = {
        "session_key": key, "session_id": f"20260101_000000_{MARK}",
        "created_at": "2026-01-01T00:00:00", "updated_at": "2026-01-02T00:00:00",
        "platform": platform, "chat_type": "dm", "metadata": {}, "suspended": False,
        "origin": origin_of(platform) if origin is OMIT else origin,
    }
    return {name: item for name, item in value.items() if name not in drop}


def raw_json(value):
    return json.dumps(value, ensure_ascii=False)


def odd_entry_text(key):
    """다시 직렬화하면 달라지는 대상 원문: 한글, \\u 표기, 탭, 겹친 띄어쓰기, 끝의 줄바꿈."""
    return (
        '{\n\t"platform" :  "hejo",   "session_key":"' + key + '",\n'
        '  "session_id"  : "20260101_000000_' + MARK + '", "metadata" : { },\n'
        '\t\t"note": "\\uac00나다   라\\t마", "ratio": 1.50, "big": 12345678901234567890,\n'
        '  "origin":{"chat_name" : "가짜   이름 ' + MARK + '" ,"platform":"hejo"}  }\n \n'
    )


class Data:
    """정상 자료 한 벌. 시험은 여기서 하나만 어긋나게 바꾼다."""

    def __init__(self, targets=True):
        telegram, discord = route_key("telegram", "42"), route_key("discord", "한글 방")
        both, scoped, db_only = (route_key("hejo", tail) for tail in ("r1:t1", "r2:t2", "r3:t3"))
        self.other_rows = [
            ("", telegram, raw_json(entry(telegram, "telegram")), 1767225601.25),
            (SCOPE_A, telegram, raw_json(entry(telegram, "telegram")), 1767225602.5),
            (SCOPE_B, discord, '{"platform":"discord" ,  "origin" : {"platform":"discord"}, "글": "그대로"}', 3.0),
            ("", route_key("telegram", "broken"), "{broken", 4.0),
            ("", route_key("telegram", "list"), '["hejo"]', 5.0),
            ("", route_key("telegram", "empty"), "{}", 6.0),
        ]
        # 대상 키와 비슷하지만 ^agent:[^:]+:hejo: 에는 맞지 않는 키
        for number, key in enumerate(LOOKALIKE_KEYS):
            self.other_rows.append(("", key, raw_json(entry(key, "telegram")), 10.0 + number))
        self.target_rows = [
            ("", both, odd_entry_text(both), 1767225600.1234567),
            (SCOPE_A, both, raw_json(entry(both)), 1767225700.75),
            (SCOPE_A, scoped, raw_json(entry(scoped)), 1767225800.0),
            ("", db_only, raw_json(entry(db_only)), 0.1),
        ] if targets else []
        # (키, 값, 대상인가). 대상은 다른 항목 사이에 끼워 순서 보존을 볼 수 있게 한다.
        self.mirror = [
            ("_README", f"자동으로 만드는 파일 {MARK}", False),
            (telegram, entry(telegram, "telegram"), False),
            (both, json.loads(odd_entry_text(both)), True),
            (route_key("telegram", "number"), 7, False),
            ("_" + MARK, entry(both), False),
            (scoped, entry(scoped), True),
            (discord, {"platform": "discord", "origin": {"platform": "discord"}, "값": [1, 1.0, None, True]}, False),
        ]
        if not targets:
            self.mirror = [item for item in self.mirror if not item[2]]

    @property
    def rows(self):
        return self.other_rows + self.target_rows

    @property
    def mirror_targets(self):
        return sum(1 for item in self.mirror or () if item[2])

    @property
    def expect(self):
        return str(len(self.target_rows))

    def counts(self, **more):
        return dict(db_total=len(self.rows), db_target=len(self.target_rows),
                    mirror_target=self.mirror_targets, ambiguous=0, **more)

    def mirror_bytes(self):
        value = {key: item for key, item, _ in self.mirror}
        return json.dumps(value, ensure_ascii=False, indent=2).encode()

    def without_mirror(self):
        self.mirror = None
        return self


LOOKALIKE_KEYS = (
    f"agent:{AGENT}:telegram:hejo:{MARK}",
    f"agent:{AGENT}:hejo2:dm:{MARK}",
    f"agent:{AGENT}:hejo",
    f"agent::hejo:dm:{MARK}",
    f"x-agent:{AGENT}:hejo:dm:{MARK}",
)


# 임시 환경 --------------------------------------------------------------------

class Result(NamedTuple):
    code: int
    out: str
    err: str
    elapsed: float
    finished: float


class Snapshot(NamedTuple):
    tree: dict
    db: Optional[dict]


def is_sqlite_side_file(name):
    return name.endswith(("-wal", "-shm"))


def read_tree(root):
    """폴더 아래 모든 것의 종류·권한·내용. DB는 행으로 따로 비교하므로 내용은 뺀다."""
    found = {}
    for folder, folders, files in os.walk(root):
        for name in folders + files:
            path = Path(folder, name)
            if is_sqlite_side_file(name):
                continue
            info = path.lstat()
            mode = stat.S_IMODE(info.st_mode)
            content = None
            if stat.S_ISREG(info.st_mode) and name != "state.db":
                if not mode & 0o400:
                    path.chmod(0o600)
                content = path.read_bytes()
                if not mode & 0o400:
                    path.chmod(mode)
            found[path.relative_to(root).as_posix()] = (stat.S_IFMT(info.st_mode), mode, content)
    return found


def dump_db(connection):
    schema = connection.execute("SELECT type, name, sql FROM sqlite_master ORDER BY type, name").fetchall()
    found = {"(schema)": schema}
    for kind, name, _ in schema:
        if kind == "table":
            found[name] = sorted(connection.execute(f'SELECT * FROM "{name}"').fetchall(), key=repr)
    return found


def dump_db_file(path):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=30)) as connection:
        return dump_db(connection)


def table_rows(rows):
    return sorted(rows, key=repr)


def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True)


def skip_if_root():
    if os.geteuid() == 0:
        raise unittest.SkipTest("관리자 권한에서는 권한 거부를 만들 수 없다")


class Sandbox:
    """임시 홈 하나. 실패해도 하위 프로세스·연결·폴더를 모두 정리한다."""

    def __enter__(self):
        self._temporary = tempfile.TemporaryDirectory(prefix="hejo-clean-routes-")
        self.root = Path(self._temporary.name).resolve()
        self._processes, self._connections = [], []
        self.user, self.decoy, self.work, self.tmp = (
            self.root / name for name in ("user", "decoy", "work", "tmp"))
        for folder in (self.user, self.decoy, self.work, self.tmp):
            folder.mkdir()
        self.home = self.root / "hermes"
        return self

    def __exit__(self, *_):
        for process in self._processes:
            if process.poll() is None:
                process.kill()
            process.communicate()
        for connection in self._connections:
            connection.close()
        self._temporary.cleanup()

    @property
    def db(self):
        return self.home / "state.db"

    @property
    def mirror(self):
        return self.home / "sessions" / "sessions.json"

    @property
    def lock(self):
        return self.home / "gateway.lock"

    @property
    def backup(self):
        return self.home / "backups" / "legacy-test"

    def relative(self, path):
        return path.relative_to(self.root).as_posix()

    # 자료 준비

    def build(self, data):
        (self.home / "sessions").mkdir(parents=True)
        (self.home / "backups").mkdir(mode=0o700)
        with closing(sqlite3.connect(self.db)) as connection, connection:
            if connection.execute("PRAGMA journal_mode=WAL").fetchone() != ("wal",):
                raise AssertionError("WAL 방식의 시험 DB를 만들지 못했다")
            connection.execute(ROUTING_DDL)
            connection.execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT, title TEXT)")
            connection.execute("CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, body BLOB)")
            connection.executemany("INSERT INTO gateway_routing VALUES (?, ?, ?, ?)", data.rows)
            connection.executemany("INSERT INTO sessions VALUES (?, ?, ?)", [
                (f"20260101_000000_{MARK}", "hejo", f"옛 대화 {MARK}"),
                (f"20260102_000000_{MARK}", "telegram", None)])
            connection.executemany("INSERT INTO messages VALUES (?, ?, ?)", [
                (1, f"20260101_000000_{MARK}", "안녕"), (2, f"20260102_000000_{MARK}", b"\x00\xff")])
        self.db.chmod(0o600)
        if data.mirror is not None:
            self.write(self.mirror, data.mirror_bytes())
        self.write(self.lock, b'{"pid": 1, "note": "fake"}\n')

    @staticmethod
    def write(path, content):
        path.write_bytes(content)
        path.chmod(0o600)

    def write_backup(self, rows, name="saved"):
        """정리 도구를 거치지 않고 3.4의 rows.json을 만든다."""
        folder = self.home / "backups" / name
        folder.mkdir(mode=0o700)
        fields = ("scope", "session_key", "entry_json", "updated_at")
        self.write(folder / "rows.json", raw_json([dict(zip(fields, row)) for row in rows]).encode())
        return folder

    def connect(self):
        connection = sqlite3.connect(self.db, isolation_level=None, timeout=30)
        self._connections.append(connection)
        return connection

    def snapshot(self, db=True):
        return Snapshot(read_tree(self.root), dump_db_file(self.db) if db else None)

    # 잠금

    @contextmanager
    def gateway_lock(self):
        """실행 중인 게이트웨이처럼 잠근다. 넘겨받은 함수를 부르면 바로 푼다."""
        with self.lock.open("rb") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)

            def release():
                # 닫기만 하면 동시에 fork된 다른 자식이 잠금을 잠시 물고 있을 수 있어 직접 푼다.
                fcntl.flock(handle, fcntl.LOCK_UN)
            try:
                yield release
            finally:
                release()

    def gateway_lock_is_held(self):
        with self.lock.open("rb") as handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
            fcntl.flock(handle, fcntl.LOCK_UN)
            return False

    @contextmanager
    def db_write_lock(self):
        connection = self.connect()
        connection.execute("BEGIN IMMEDIATE")
        try:
            yield connection
        finally:
            if connection.in_transaction:
                connection.execute("ROLLBACK")

    # 실행

    def query_args(self):
        return ["--home", self.home]

    def apply_args(self, expect):
        return ["--home", self.home, "--apply", "--expect", expect, "--backup-dir", self.backup]

    def restore_args(self, folder):
        return ["--home", self.home, "--restore", folder]

    def start(self, args, hermes_home=OMIT, umask=0o022, wrapper=(), stderr=subprocess.PIPE):
        env = {name: value for name, value in os.environ.items() if not name.startswith("HERMES")}
        env.update(HOME=str(self.user), TMPDIR=str(self.tmp))
        # 기본값은 빈 폴더다. --home 대신 환경 변수를 쓰면 바로 드러난다.
        if hermes_home is not None:
            env["HERMES_HOME"] = str(self.decoy if hermes_home is OMIT else hermes_home)
        process = subprocess.Popen(
            [sys.executable, "-I", *wrapper, str(TOOL), *map(str, args)], cwd=self.work, env=env, umask=umask,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=stderr,
            encoding="utf-8", errors="replace")
        process.started = time.monotonic()
        self._processes.append(process)
        return process

    @staticmethod
    def finish(process):
        out, err = process.communicate(timeout=RUN_TIMEOUT)
        finished = time.monotonic()
        return Result(process.returncode, out, err, finished - process.started, finished)

    def run(self, args, **options):
        return self.finish(self.start(args, **options))

    @staticmethod
    def finish_without_stdout(process, lines):
        """몇 줄만 읽고 표준 출력을 끊는다. 돌려준 함수를 부르면 끝날 때까지 기다린다."""
        out = "".join(process.stdout.readline() for _ in range(lines))
        process.stdout.close()
        process.stdout = None

        def finish():
            _, err = process.communicate(timeout=RUN_TIMEOUT)
            finished = time.monotonic()
            return Result(process.returncode, out, err or "", finished - process.started, finished)
        return finish

    def wait_for_backup(self, process):
        """백업 세 파일이 생길 때까지 기다린다. DB 쓰기 잠금을 쥔 채 부르면 도구는 4단계에서 멈춰 있다."""
        deadline = time.monotonic() + RUN_TIMEOUT
        names = ("rows.json", "sessions.json", "state.db")
        while not all((self.backup / name).is_file() for name in names):
            if process.poll() is not None:
                result = self.finish(process)
                raise AssertionError(f"백업을 남기지 않고 끝났다: 코드 {result.code}, {result.err}")
            if time.monotonic() > deadline:
                raise AssertionError("백업 파일이 생기지 않았다")
            time.sleep(0.02)


# 시험 -----------------------------------------------------------------------

def setUpModule():
    # 파일이 없으면 파이썬도 코드 2로 끝나 거부 시험이 거짓으로 통과한다.
    if not TOOL.is_file():
        raise RuntimeError(f"시험할 도구가 없다: {TOOL.name}")


class CleanLegacyRoutesTest(unittest.TestCase):
    maxDiff = 4000

    # 공통 단정

    def run_cases(self, cases, workers=8):
        """경우마다 새 임시 환경에서 동시에 돌리고, 실패를 경우 이름으로 보고한다."""
        def job(check):
            with Sandbox() as box:
                check(box)

        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = {name: pool.submit(job, check) for name, check in cases.items()}
            for name, future in futures.items():
                with self.subTest(case=name):
                    future.result()

    def assert_private(self, result):
        text = result.out + result.err
        self.assertNotIn(MARK, text, "키·세션 id·scope·이름이 출력됐다")
        self.assertNotIn("agent:", text, "키의 일부가 출력됐다")

    def assert_ok(self, result, expected):
        self.assertEqual(result.code, 0, result.err)
        self.assert_private(result)
        self.assertEqual(self.parse(result), expected)

    def assert_failed(self, result, *codes):
        self.assertIn(result.code, codes, result.out + result.err)
        self.assert_private(result)
        self.assertTrue(result.err.strip(), "표준 오류에 이유가 없다")
        self.assertNotIn("Traceback", result.err)
        for name in ("deleted_db", "deleted_mirror", "restored_db"):
            self.assertNotIn(name, result.out)

    def parse(self, result):
        """표준 출력은 이름=수 줄만 있어야 한다."""
        lines = result.out.splitlines()
        found = {}
        for line in lines:
            self.assertRegex(line, r"\A[a-z_]+=\d+\Z")
            name, value = line.split("=")
            found[name] = int(value)
        self.assertEqual(len(found), len(lines), "같은 이름이 두 번 나왔다")
        return found

    def assert_unchanged(self, box, before):
        self.assertEqual(box.snapshot(db=before.db is not None), before)

    def assert_refused(self, box, args, **options):
        """코드 2이고 백업 폴더를 포함해 아무것도 바뀌지 않는다."""
        before = box.snapshot()
        result = box.run(args, **options)
        self.assert_failed(result, 2)
        self.assert_unchanged(box, before)
        return result

    def other_files(self, box, tree):
        """백업 폴더와 sessions.json을 뺀 나머지."""
        backup, mirror = box.relative(box.backup), box.relative(box.mirror)
        return {name: value for name, value in tree.items()
                if name != mirror and name != backup and not name.startswith(backup + "/")}

    def assert_applied(self, box, data, before, result, added_rows=()):
        self.assert_ok(result, data.counts(
            deleted_db=len(data.target_rows), deleted_mirror=data.mirror_targets))
        after = box.snapshot()
        expected = dict(before.db, gateway_routing=table_rows(data.other_rows + list(added_rows)))
        self.assertEqual(after.db, expected)
        self.assertEqual(self.other_files(box, after.tree), self.other_files(box, before.tree))
        if data.mirror is None:
            self.assertFalse(box.mirror.exists())
            return
        self.assertEqual(stat.S_IMODE(box.mirror.stat().st_mode), 0o600)
        kept = json.loads(box.mirror.read_bytes().decode("utf-8"))
        self.assertEqual([(key, canonical(value)) for key, value in kept.items()],
                         [(key, canonical(value)) for key, value, target in data.mirror if not target])

    def assert_restored(self, box, before, result, start, restored, rows):
        self.assert_ok(result, dict(start, restored_db=restored))
        after = box.snapshot()
        self.assertEqual(after.db, dict(before.db, gateway_routing=table_rows(rows)))
        self.assertEqual(after.tree, before.tree)

    # AC-1

    def test_ac1_query_only_reports_counts(self):
        def query(prepare=None, data=Data, hermes_home=OMIT, default_home=False, explicit=True):
            def check(box):
                if default_home:
                    box.home = box.user / ".hermes"
                current = data()
                box.build(current)
                if prepare:
                    prepare(box)
                before = box.snapshot()
                db_bytes = box.db.read_bytes()
                home = box.home if hermes_home == "home" else hermes_home
                result = box.run(box.query_args() if explicit else [], hermes_home=home)
                self.assertEqual(box.db.read_bytes(), db_bytes)
                self.assert_ok(result, current.counts())
                self.assert_unchanged(box, before)
            return check

        def locked(box):
            current = Data()
            box.build(current)
            before = box.snapshot()
            with box.gateway_lock():
                result = box.run(box.query_args())
            self.assert_ok(result, current.counts())
            self.assert_unchanged(box, before)

        def rows_only_in_wal(box):
            current = Data()
            box.build(current)
            self.add_wal_row(box, current)
            before = box.snapshot()
            self.assert_ok(box.run(box.query_args()), current.counts())
            self.assert_unchanged(box, before)

        self.run_cases({
            "--home 지정(HERMES_HOME보다 우선)": query(),
            "--home 생략, HERMES_HOME 사용": query(hermes_home="home", explicit=False),
            "--home 생략, HOME 아래 .hermes 사용": query(hermes_home=None, default_home=True, explicit=False),
            "대상 0건": query(data=lambda: Data(targets=False)),
            "sessions.json 없음": query(data=lambda: Data().without_mirror()),
            "gateway.lock 없음": query(prepare=lambda box: box.lock.unlink()),
            "gateway.lock이 잡혀 있음": locked,
            "아직 WAL에만 있는 행": rows_only_in_wal,
        })

    def add_wal_row(self, box, data):
        """연결을 열어 둔 채 대상 한 행을 더한다. 본 파일만 복사하거나 읽으면 이 행을 놓친다."""
        key = route_key("hejo", "wal")
        row = (SCOPE_B, key, raw_json(entry(key)), 1767225900.5)
        connection = box.connect()
        connection.execute("PRAGMA wal_autocheckpoint=0")
        connection.execute("INSERT INTO gateway_routing VALUES (?, ?, ?, ?)", row)
        self.assertGreater(box.db.with_name("state.db-wal").stat().st_size, 0)
        data.target_rows.append(row)

    # AC-2

    def test_ac2_apply_removes_only_targets(self):
        def apply(make):
            def check(box):
                data = make()
                box.build(data)
                before = box.snapshot()
                original = box.mirror.read_bytes()
                with box.mirror.open("rb") as opened:
                    result = box.run(box.apply_args(data.expect), umask=0)
                    # 제자리에서 고치지 않고 새 파일로 바꿨다면 먼저 연 쪽은 옛 내용을 그대로 읽는다.
                    self.assertEqual(opened.read(), original)
                self.assert_applied(box, data, before, result)
                self.assert_ok(box.run(box.query_args()), dict(
                    db_total=len(data.other_rows), db_target=0, mirror_target=0, ambiguous=0))
            return check

        self.run_cases({
            "여러 scope의 대상과 다른 기록": apply(Data),
            "대상 0건에 --expect 0": apply(lambda: Data(targets=False)),
        })

    def test_ac2_home_with_symlink_and_parent(self):
        """`링크/..`는 링크가 가리키는 폴더의 위다. 글자만 줄이면 엉뚱한 홈을 정리한다."""
        with Sandbox() as box:
            (box.root / "links").mkdir()
            (box.root / "real" / "inner").mkdir(parents=True)
            (box.root / "links" / "to").symlink_to(box.root / "real" / "inner")
            box.home = box.root / "links" / "hermes"
            box.build(Data())
            wrong = box.home / "state.db"
            wrong_rows = dump_db_file(wrong)
            box.home = box.root / "real" / "hermes"
            data = Data()
            box.build(data)
            before = box.snapshot()
            path = f"{box.root}/links/to/../hermes"
            result = box.run(["--home", path, "--apply", "--expect", data.expect,
                              "--backup-dir", f"{path}/backups/legacy-test"])
            self.assert_applied(box, data, before, result)
            self.assertEqual(dump_db_file(wrong), wrong_rows)
            self.assertTrue((box.backup / "state.db").is_file())

    # AC-3

    def test_ac3_unusable_paths(self):
        """글자로 풀면 진짜 홈이 되지만 운영체제는 열 수 없는 경로."""
        def refuse(prefix, option):
            def check(box):
                data = Data(targets=option != "--restore")
                box.build(data)
                saved = box.write_backup(Data().target_rows)
                (box.home / "file").write_bytes(b"")
                (box.home / "loop").symlink_to("loop")
                (box.home / "dangling").symlink_to("nowhere")
                bad = f"{box.home}/{prefix}/.."
                args = box.restore_args(saved) if option == "--restore" else box.apply_args(data.expect)
                for name in ("--home", option) if option == "--restore" else ("--home", "--backup-dir"):
                    changed = list(args)
                    index = changed.index(name) + 1
                    changed[index] = bad + str(changed[index])[len(str(box.home)):]
                    self.assert_refused(box, changed)
            return check

        self.run_cases({f"{option}: {name}": refuse(prefix, option)
                        for option in ("--apply", "--restore")
                        for name, prefix in (("없는 폴더", "missing"), ("일반 파일", "file"),
                                             ("순환 링크", "loop"), ("끊긴 링크", "dangling"))})

    def test_ac3_usage_errors(self):
        def refuse(make_args, hermes_home=OMIT, default_home=False):
            def check(box):
                if default_home:
                    box.home = box.user / ".hermes"
                data = Data()
                box.build(data)
                saved = box.write_backup(data.target_rows)
                home = box.home if hermes_home == "home" else hermes_home
                self.assert_refused(box, make_args(box, data, saved), hermes_home=home)
            return check

        def apply_without_home(box, data, _):
            return box.apply_args(data.expect)[2:]

        def restore_without_home(box, _, saved):
            return box.restore_args(saved)[2:]

        self.run_cases({
            "--home 없는 --apply(HERMES_HOME 있음)": refuse(apply_without_home, "home"),
            "--home 없는 --apply(HOME 아래 .hermes)": refuse(apply_without_home, None, True),
            "--home 없는 --restore(HERMES_HOME 있음)": refuse(restore_without_home, "home"),
            "--home 없는 --restore(HOME 아래 .hermes)": refuse(restore_without_home, None, True),
            "--expect 없는 --apply": refuse(
                lambda box, data, _: ["--home", box.home, "--apply", "--backup-dir", box.backup]),
            "--backup-dir 없는 --apply": refuse(
                lambda box, data, _: ["--home", box.home, "--apply", "--expect", data.expect]),
            "수가 아닌 --expect": refuse(lambda box, data, _: box.apply_args(MARK)),
            "모르는 인자": refuse(lambda box, data, _: box.apply_args(data.expect) + ["--" + MARK, MARK]),
            "--apply와 --restore 동시 사용": refuse(
                lambda box, data, saved: box.apply_args(data.expect) + ["--restore", saved]),
        })

    def test_ac3_missing_lock_file(self):
        def apply(box):
            data = Data()
            box.build(data)
            box.lock.unlink()
            self.assert_refused(box, box.apply_args(data.expect))

        def restore(box):
            box.build(Data(targets=False))
            saved = box.write_backup(Data().target_rows)
            box.lock.unlink()
            self.assert_refused(box, box.restore_args(saved))

        self.run_cases({"정리": apply, "되돌리기": restore})

    def test_ac3_count_mismatch(self):
        def refuse(expect, targets=True):
            def check(box):
                box.build(Data(targets))
                self.assert_refused(box, box.apply_args(str(expect)))
            return check

        data = Data()
        right = len(data.target_rows)
        self.run_cases({
            "하나 적음": refuse(right - 1),
            "하나 많음": refuse(right + 1),
            "대상이 있는데 0": refuse(0),
            "DB가 아니라 sessions.json의 수": refuse(data.mirror_targets),
            "대상이 없는데 1": refuse(1, targets=False),
        })

    @staticmethod
    def ambiguous_records():
        """이름: (키, 객체 또는 원문). 두 저장소에서 함께 쓴다."""
        hejo, telegram = route_key("hejo", "odd"), route_key("telegram", "odd")
        records = {
            "키만 맞음": (hejo, entry(hejo, "telegram")),
            "platform 불일치": (hejo, entry(hejo, "telegram", origin_of("hejo"))),
            "platform 없음": (hejo, entry(hejo, drop=("platform",))),
            "platform 대문자": (hejo, entry(hejo, "HEJO", origin_of("hejo"))),
            "origin.platform 불일치": (hejo, entry(hejo, "hejo", origin_of("telegram"))),
            "origin 없음": (hejo, entry(hejo, drop=("origin",))),
            "origin이 null": (hejo, entry(hejo, origin=None)),
            "origin이 문자열": (hejo, entry(hejo, origin="hejo")),
            "origin.platform 없음": (hejo, entry(hejo, origin={"chat_id": MARK})),
            "두 필드 모두 없음": (hejo, {}),
            "키 불일치, 두 필드는 hejo": (telegram, entry(telegram)),
            "키 불일치, platform만 hejo": (telegram, entry(telegram, "hejo", origin_of("telegram"))),
            "키 불일치, origin만 hejo": (telegram, entry(telegram, "telegram", origin_of("hejo"))),
            "대상 키의 값이 배열": (hejo, ["hejo"]),
            "대상 키의 값이 문자열": (hejo, "hejo"),
            "대상 키의 값이 null": (hejo, None),
            "대상 키의 값이 수": (hejo, 7),
        }
        for key in LOOKALIKE_KEYS:
            shape = key.replace(AGENT, "이름").replace(MARK, "방")
            records[f"비슷한 키 {shape}, 두 필드는 hejo"] = (key, entry(key))
        return records

    def check_ambiguous(self, box, data, ambiguous=1, mirror_target=OMIT):
        """조회가 애매한 수를 정확히 세고, 수가 맞는 정리도 거부한다."""
        box.build(data)
        before = box.snapshot()
        query = box.run(box.query_args())
        self.assert_private(query)
        expected = dict(data.counts(), ambiguous=ambiguous)
        found = self.parse(query)
        if mirror_target is None:  # 계약이 정하지 않은 값
            expected.pop("mirror_target")
            found.pop("mirror_target", None)
        self.assertEqual(found, expected, query.err)
        self.assert_unchanged(box, before)
        self.assert_refused(box, box.apply_args(data.expect))

    def test_ac3_ambiguous_database_rows(self):
        def refuse(key, raw):
            def check(box):
                data = Data()
                data.other_rows = [row for row in data.other_rows if row[1] != key]
                data.other_rows.append((SCOPE_B, key, raw, 20.0))
                self.check_ambiguous(box, data)
            return check

        def control(box):
            data = Data()
            key = route_key("hejo", "odd")
            data.target_rows.append((SCOPE_B, key, raw_json(entry(key)), 20.0))
            box.build(data)
            before = box.snapshot()
            self.assert_applied(box, data, before, box.run(box.apply_args(data.expect)))

        cases = {name: refuse(key, raw_json(value)) for name, (key, value) in self.ambiguous_records().items()}
        broken = route_key("hejo", "odd")
        cases["대상 키의 깨진 JSON"] = refuse(broken, "{broken")
        cases["대상 키의 빈 문자열"] = refuse(broken, "")
        cases["대조: 같은 키가 온전한 대상이면 성공"] = control
        self.run_cases(cases)

    def test_ac3_ambiguous_mirror_entries(self):
        hejo = route_key("hejo", "odd")

        def with_database_target():
            # 같은 키의 온전한 대상을 DB에 두어 "사본에만 있음"이 이유가 되지 않게 한다.
            data = Data()
            data.target_rows.append((SCOPE_B, hejo, raw_json(entry(hejo)), 20.0))
            return data

        def refuse(key, value):
            def check(box):
                data = with_database_target() if key == hejo else Data()
                data.mirror.insert(2, (key, value, False))
                self.check_ambiguous(box, data)
            return check

        def mirror_only(box):
            data = Data()
            data.mirror.insert(2, (hejo, entry(hejo), False))
            self.check_ambiguous(box, data, mirror_target=None)

        def not_target_in_database(box):
            data = Data()
            data.other_rows.append(("", hejo, raw_json(entry(hejo, "telegram")), 20.0))
            data.mirror.insert(2, (hejo, entry(hejo), False))
            self.check_ambiguous(box, data, ambiguous=2, mirror_target=None)

        def both_places(box):
            data = Data()
            value = entry(hejo, drop=("origin",))
            data.other_rows.append(("", hejo, raw_json(value), 20.0))
            data.mirror.insert(2, (hejo, value, False))
            self.check_ambiguous(box, data, ambiguous=2)

        def control(box):
            data = with_database_target()
            data.mirror.insert(2, (hejo, entry(hejo), True))
            box.build(data)
            before = box.snapshot()
            self.assert_applied(box, data, before, box.run(box.apply_args(data.expect)))

        cases = {name: refuse(key, value) for name, (key, value) in self.ambiguous_records().items()}
        cases["사본에만 있는 대상"] = mirror_only
        cases["사본은 대상, DB의 같은 키는 애매함"] = not_target_in_database
        cases["DB와 사본 양쪽이 애매함"] = both_places
        cases["대조: DB와 사본이 모두 온전하면 성공"] = control
        self.run_cases(cases)

    def test_ac3_unusable_mirror_file(self):
        def refuse(change, mode=0o600):
            def check(box):
                data = Data()
                box.build(data)
                box.write(box.mirror, change(data.mirror_bytes()))
                box.mirror.chmod(mode)
                self.assert_refused(box, box.apply_args(data.expect))
            return check

        def unreadable(box):
            skip_if_root()
            refuse(lambda content: content, mode=0)(box)

        self.run_cases({
            "중간에 끊긴 JSON": refuse(lambda content: content[:-20]),
            "빈 파일": refuse(lambda content: b""),
            "UTF-8이 아닌 바이트": refuse(lambda content: content.replace(b'"_README": "', b'"_README": "\xff', 1)),
            "읽기 권한 없음": unreadable,
            "최상위가 배열": refuse(lambda content: b"[" + content + b"]"),
            "최상위가 문자열": refuse(lambda content: b'"text"'),
            "최상위가 수": refuse(lambda content: b"7"),
            "최상위가 null": refuse(lambda content: b"null"),
        })

    def test_ac3_existing_backup_folder(self):
        def refuse(filled):
            def check(box):
                data = Data()
                box.build(data)
                box.backup.mkdir(mode=0o700)
                if filled:
                    box.write(box.backup / "rows.json", b"[]")
                self.assert_refused(box, box.apply_args(data.expect))
            return check

        self.run_cases({"빈 폴더": refuse(False), "내용이 있는 폴더": refuse(True)})

    def test_ac3_unreadable_rows_file(self):
        def refuse(damage):
            def check(box):
                box.build(Data(targets=False))
                saved = box.write_backup(Data().target_rows)
                damage(box, saved / "rows.json")
                self.assert_refused(box, box.restore_args(saved))
            return check

        def remove_folder(_, path):
            path.unlink()
            path.parent.rmdir()

        def forbid(_, path):
            skip_if_root()
            path.chmod(0)

        self.run_cases({
            "백업 폴더 없음": refuse(remove_folder),
            "rows.json 없음": refuse(lambda box, path: path.unlink()),
            "깨진 JSON": refuse(lambda box, path: box.write(path, path.read_bytes()[:-5])),
            "빈 파일": refuse(lambda box, path: box.write(path, b"")),
            "UTF-8이 아닌 바이트": refuse(
                lambda box, path: box.write(path, path.read_bytes().replace(b'"scope": "', b'"scope": "\xff', 1))),
            "읽기 권한 없음": refuse(forbid),
        })

    def test_ac3_malformed_rows_restore_nothing(self):
        """JSON이지만 모양이 다른 rows.json. 계약은 코드 1과 2 중 무엇인지 정하지 않으므로 둘 다 받는다."""
        def refuse(change):
            def check(box):
                box.build(Data(targets=False))
                path = box.write_backup(Data().target_rows) / "rows.json"
                box.write(path, raw_json(change(json.loads(path.read_bytes()))).encode())
                before = box.snapshot()
                self.assert_failed(box.run(box.restore_args(path.parent)), 1, 2)
                self.assert_unchanged(box, before)
            return check

        def drop_last_field(rows):
            del rows[-1]["entry_json"]
            return rows

        def change_last(**values):
            return refuse(lambda rows: rows[:-1] + [dict(rows[-1], **values)])

        telegram = route_key("telegram", "42")
        self.run_cases({
            "마지막 행의 entry_json이 깨짐": change_last(entry_json="{broken"),
            "마지막 행의 entry_json이 객체가 아님": change_last(entry_json="[]"),
            "마지막 행의 platform이 다름": change_last(entry_json=raw_json(entry(route_key("hejo", "r3:t3"), "telegram"))),
            "마지막 행이 다른 플랫폼": change_last(session_key=telegram, entry_json=raw_json(entry(telegram, "telegram"))),
            "최상위가 객체": refuse(lambda rows: {"rows": rows}),
            "마지막 행에 필드 없음": refuse(drop_last_field),
            "마지막 행이 객체가 아님": refuse(lambda rows: rows[:-1] + [7]),
        })

    # AC-4

    def test_ac4_backup_then_restore_twice(self):
        with Sandbox() as box:
            data = Data()
            box.build(data)
            self.add_wal_row(box, data)
            original = box.snapshot()
            mirror_bytes = box.mirror.read_bytes()
            result = box.run(box.apply_args(data.expect), umask=0)
            self.assert_applied(box, data, original, result)

            self.assertEqual(stat.S_IMODE(box.backup.stat().st_mode), 0o700)
            files = {path.name: path for path in box.backup.iterdir()}
            self.assertEqual({name for name in files if not is_sqlite_side_file(name)},
                             {"rows.json", "sessions.json", "state.db"})
            for name, path in files.items():
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600, name)
            self.assertEqual(files["sessions.json"].read_bytes(), mirror_bytes)

            saved = json.loads(files["rows.json"].read_bytes().decode("utf-8"))
            self.assertIsInstance(saved, list)
            fields = ("scope", "session_key", "entry_json", "updated_at")
            self.assertEqual(table_rows(tuple(row[name] for name in fields) for row in saved),
                             table_rows(data.target_rows))

            # 사본 파일 하나만 옮겨도 온전해야 한다.
            alone = box.tmp / "copy.db"
            alone.write_bytes(files["state.db"].read_bytes())
            # macOS 내장 SQLite는 -shm이 없는 WAL 파일을 mode=ro로 열지 못한다. 옮긴 사본이므로 쓰기 가능하게 연다.
            with closing(sqlite3.connect(alone)) as connection:
                self.assertEqual(dump_db(connection), original.db)
                self.assertEqual(connection.execute("PRAGMA quick_check").fetchall(), [("ok",)])
            for path in box.tmp.iterdir():
                path.unlink()

            start = dict(db_total=len(data.other_rows), db_target=0, mirror_target=0, ambiguous=0)
            before = box.snapshot()
            result = box.run(box.restore_args(box.backup))
            self.assert_restored(box, before, result, start, len(data.target_rows), data.rows)
            self.assertEqual(box.snapshot().db, original.db)

            start.update(db_total=len(data.rows), db_target=len(data.target_rows))
            result = box.run(box.restore_args(box.backup))
            self.assert_restored(box, before, result, start, 0, data.rows)

    def test_ac4_restore_keeps_existing_rows(self):
        def restore(existing):
            def check(box):
                data = Data(targets=False)
                rows = Data().target_rows
                if existing:
                    scope, key, _, _ = rows[0]
                    data.target_rows = [(scope, key, raw_json(dict(entry(key), note="새 기록")), 99.0)]
                box.build(data)
                saved = box.write_backup(rows)
                before = box.snapshot()
                result = box.run(box.restore_args(saved))
                missing = rows[1:] if existing else rows
                self.assert_restored(box, before, result, data.counts(), len(missing), data.rows + missing)
            return check

        self.run_cases({"모두 없던 행": restore(False), "같은 키의 새 행이 이미 있음": restore(True)})

    # AC-5

    def test_ac5_apply_without_mirror_file(self):
        def apply(folder_too):
            def check(box):
                data = Data().without_mirror()
                box.build(data)
                if folder_too:
                    box.mirror.parent.rmdir()
                before = box.snapshot()
                self.assert_applied(box, data, before, box.run(box.apply_args(data.expect)))
                self.assertEqual({path.name for path in box.backup.iterdir() if not is_sqlite_side_file(path.name)},
                                 {"rows.json", "state.db"})
                self.assert_ok(box.run(box.query_args()), dict(
                    db_total=len(data.other_rows), db_target=0, mirror_target=0, ambiguous=0))
            return check

        self.run_cases({"파일 없음": apply(False), "sessions 폴더도 없음": apply(True)})

    def test_ac5_output_has_no_private_values(self):
        """출력 검사는 모든 실행에 걸려 있다. 여기서는 그 검사가 헛돌지 않는지와 대표 흐름을 본다."""
        data = Data()
        for scope, key, _, _ in data.rows:
            self.assertIn(MARK, key)
            self.assertTrue(not scope or MARK in scope)
        for _, _, raw, _ in data.target_rows:
            self.assertIn(MARK, json.loads(raw)["session_id"])
        with Sandbox() as box:
            box.build(data)
            results = [box.run(box.query_args()), box.run(box.apply_args("999")),
                       box.run(box.apply_args(data.expect)), box.run(box.restore_args(box.backup))]
            box.write(box.backup / "rows.json", (box.backup / "rows.json").read_bytes()[:-5])
            results.append(box.run(box.restore_args(box.backup)))
            self.assertEqual([result.code for result in results], [0, 2, 0, 0, 2])
            for result in results:
                self.assert_private(result)

    # AC-6

    def test_ac6_unusable_database(self):
        garbage = b"this is not a database\n" * 400

        def fail(make_args, content):
            def check(box):
                # 대상이 없는 자료와 --expect 0을 써서 수 불일치나 "사본에만 있음"이 이유가 되지 않게 한다.
                box.build(Data(targets=False))
                saved = box.write_backup(Data().target_rows)
                for path in box.home.glob("state.db*"):
                    path.unlink()
                if content is not None:
                    box.write(box.db, content)
                before = box.snapshot(db=False)
                result = box.run(make_args(box, saved))
                self.assert_failed(result, 1)
                if content is not None:
                    self.assertEqual(box.db.read_bytes(), content)
                if make_args is query:
                    self.assert_unchanged(box, before)
                mirror = box.relative(box.mirror)
                self.assertEqual(box.snapshot(db=False).tree[mirror], before.tree[mirror])
            return check

        def query(box, _):
            return box.query_args()

        def apply(box, _):
            return box.apply_args("0")

        def restore(box, saved):
            return box.restore_args(saved)

        commands = {"조회": query, "정리": apply, "되돌리기": restore}
        self.run_cases({f"{state}: {name}": fail(command, content)
                        for state, content in (("state.db 없음", None), ("SQLite가 아님", garbage))
                        for name, command in commands.items()})

    def test_ac6_write_errors_keep_everything(self):
        def fail(folder_of):
            def check(box):
                skip_if_root()
                data = Data()
                box.build(data)
                folder = folder_of(box)
                folder.chmod(0o500)
                try:
                    before = box.snapshot()
                    result = box.run(box.apply_args(data.expect))
                    after = box.snapshot()
                finally:
                    folder.chmod(0o700)
                self.assert_failed(result, 1)
                self.assertEqual(after.db, before.db)
                self.assertEqual(self.other_files(box, after.tree), self.other_files(box, before.tree))
                self.assertEqual(box.mirror.read_bytes(), data.mirror_bytes())
            return check

        self.run_cases({
            "백업 폴더를 만들 수 없음": fail(lambda box: box.backup.parent),
            "sessions.json을 바꿀 수 없음": fail(lambda box: box.mirror.parent),
        })

    def test_ac6_commit_failure_keeps_rows_and_can_run_again(self):
        with Sandbox() as box:
            data = Data()
            box.build(data)
            before = box.snapshot()
            result = box.run(box.apply_args(data.expect), wrapper=("-c", COMMIT_FAILS))
            self.assert_failed(result, 1)
            self.assertEqual(box.snapshot().db, before.db)
            self.assertEqual((box.backup / "sessions.json").read_bytes(), data.mirror_bytes())
            # 사본은 이미 바뀌었지만 DB가 원본이다. 새 백업 폴더로 다시 정리할 수 있다.
            self.assert_ok(box.run(box.query_args()), dict(data.counts(), mirror_target=0))
            args = box.apply_args(data.expect)[:-1] + [box.home / "backups" / "again"]
            self.assert_ok(box.run(args), dict(
                data.counts(deleted_db=len(data.target_rows), deleted_mirror=0), mirror_target=0))

    def test_ac6_broken_stdout(self):
        """출력이 끊기면, 커밋 전에는 아무것도 바꾸지 않고 1로, 커밋 뒤에는 정리를 마치고 0으로 끝난다."""
        def before_commit(box):
            data = Data()
            box.build(data)
            before = box.snapshot()
            with box.gateway_lock() as release:
                finish = box.finish_without_stdout(box.start(box.apply_args(data.expect)), 0)
                release()
                result = finish()
            self.assert_failed(result, 1)
            self.assert_unchanged(box, before)

        def after_commit(restore, stderr=subprocess.PIPE, wrapper=()):
            def check(box):
                data = Data(targets=not restore)
                box.build(data)
                rows = Data().target_rows
                args = box.restore_args(box.write_backup(rows)) if restore else box.apply_args(data.expect)
                with box.db_write_lock() as connection:
                    finish = box.finish_without_stdout(box.start(args, stderr=stderr, wrapper=wrapper), 4)
                    connection.execute("ROLLBACK")
                    result = finish()
                self.assertEqual(result.code, 0, result.err)
                self.assert_private(result)
                if stderr == subprocess.PIPE:
                    self.assertTrue(result.err.strip(), "출력하지 못했다는 안내가 없다")
                self.assertNotIn("Traceback", result.err)
                self.assertEqual(box.snapshot().db["gateway_routing"],
                                 table_rows(data.rows + rows if restore else data.other_rows))
            return check

        self.run_cases({"커밋 전": before_commit, "커밋 뒤: 정리": after_commit(False),
                        "커밋 뒤: 되돌리기": after_commit(True),
                        "커밋 뒤, 표준 오류도 끊김: 정리": after_commit(False, subprocess.STDOUT),
                        "커밋 뒤, 표준 오류도 끊김: 되돌리기": after_commit(True, subprocess.STDOUT)})

    def test_ac6_lock_close_error_after_commit(self):
        def apply(box):
            data = Data()
            box.build(data)
            before = box.snapshot()
            self.assert_applied(box, data, before, box.run(
                box.apply_args(data.expect), wrapper=("-c", LOCK_CLOSE_FAILS)))

        def restore(box):
            data, rows = Data(targets=False), Data().target_rows
            box.build(data)
            args = box.restore_args(box.write_backup(rows))
            before = box.snapshot()
            result = box.run(args, wrapper=("-c", LOCK_CLOSE_FAILS))
            self.assert_restored(box, before, result, data.counts(), len(rows), data.rows + rows)

        self.run_cases({"정리": apply, "되돌리기": restore})

    # 기다리는 시험(AC-3의 잠금 거부, AC-6). 한꺼번에 돌려 전체가 10초 남짓에 끝난다.

    def test_ac3_ac6_locks_and_changes_while_waiting(self):
        def prepare_apply(box):
            data = Data()
            box.build(data)
            return data, box.apply_args(data.expect)

        def prepare_restore(box):
            data = Data(targets=False)
            box.build(data)
            return data, box.restore_args(box.write_backup(Data().target_rows))

        def assert_success(box, data, before, result):
            if data.target_rows:
                self.assert_applied(box, data, before, result)
            else:
                rows = Data().target_rows
                self.assert_restored(box, before, result, data.counts(), len(rows), data.rows + rows)

        def gateway_running(prepare):
            def check(box):
                _, args = prepare(box)
                with box.gateway_lock():
                    result = self.assert_refused(box, args)
                self.assertGreaterEqual(result.elapsed, 4, "5초 동안 다시 시도하지 않았다")
            return check

        def gateway_lock_released(prepare):
            def check(box):
                data, args = prepare(box)
                before = box.snapshot()
                with box.gateway_lock() as release:
                    process = box.start(args)
                    time.sleep(1)
                    self.assertIsNone(process.poll(), "잠금이 풀리기 전에 끝났다")
                    release()
                    result = box.finish(process)
                assert_success(box, data, before, result)
            return check

        def database_locked_apply(box):
            data, args = prepare_apply(box)
            before = box.snapshot()
            with box.db_write_lock():
                process = box.start(args)
                box.wait_for_backup(process)
                self.assertTrue(box.gateway_lock_is_held(), "정리 도중 게이트웨이 잠금을 놓았다")
                result = box.finish(process)
            self.assert_failed(result, 1)
            self.assertGreaterEqual(result.elapsed, 8, "10초 동안 기다리지 않았다")
            after = box.snapshot()
            self.assertEqual(after.db, before.db)
            self.assertEqual(self.other_files(box, after.tree), self.other_files(box, before.tree))
            self.assertEqual(box.mirror.read_bytes(), data.mirror_bytes())

        def database_locked_restore(box):
            _, args = prepare_restore(box)
            before = box.snapshot()
            with box.db_write_lock():
                result = box.run(args)
            self.assert_failed(result, 1)
            self.assertGreaterEqual(result.elapsed, 8, "10초 동안 기다리지 않았다")
            self.assert_unchanged(box, before)

        def target_changed(sql, make_values):
            """도구가 대상을 읽고 백업까지 마친 뒤, 쓰기 잠금을 얻기 전에 대상을 바꾼다."""
            def check(box):
                data, args = prepare_apply(box)
                before = box.snapshot()
                with box.db_write_lock() as connection:
                    process = box.start(args)
                    box.wait_for_backup(process)
                    changed = connection.execute(sql, make_values(data)).rowcount
                    self.assertEqual(changed, 1)
                    expected = dump_db(connection)
                    connection.execute("COMMIT")
                    result = box.finish(process)
                self.assert_failed(result, 1)
                after = box.snapshot()
                self.assertEqual(after.db, expected)
                self.assertEqual(self.other_files(box, after.tree), self.other_files(box, before.tree))
                self.assertEqual(box.mirror.read_bytes(), data.mirror_bytes())
            return check

        def other_platform_added(box):
            data, args = prepare_apply(box)
            before = box.snapshot()
            key = route_key("telegram", "new")
            row = (SCOPE_B, key, raw_json(entry(key, "telegram")), 30.0)
            with box.db_write_lock() as connection:
                process = box.start(args)
                box.wait_for_backup(process)
                connection.execute(insert, row)
                connection.execute("COMMIT")
                result = box.finish(process)
            self.assert_applied(box, data, before, result, added_rows=[row])

        insert = "INSERT INTO gateway_routing VALUES (?, ?, ?, ?)"
        new_key = route_key("hejo", "new")
        cases = {
            "AC-3 게이트웨이 잠금 유지: 정리": gateway_running(prepare_apply),
            "AC-3 게이트웨이 잠금 유지: 되돌리기": gateway_running(prepare_restore),
            "AC-6 게이트웨이 잠금 1초 뒤 해제: 정리": gateway_lock_released(prepare_apply),
            "AC-6 게이트웨이 잠금 1초 뒤 해제: 되돌리기": gateway_lock_released(prepare_restore),
            "AC-6 DB 쓰기 잠금 유지: 정리": database_locked_apply,
            "AC-6 DB 쓰기 잠금 유지: 되돌리기": database_locked_restore,
            "AC-6 백업 뒤 대상 내용 변경": target_changed(
                "UPDATE gateway_routing SET entry_json = ?, updated_at = 40.0 WHERE scope = ? AND session_key = ?",
                lambda data: (raw_json(dict(entry(data.target_rows[0][1]), note="바뀜")), *data.target_rows[0][:2])),
            "AC-6 백업 뒤 대상 추가": target_changed(
                insert, lambda data: (SCOPE_B, new_key, raw_json(entry(new_key)), 40.0)),
            "AC-6 백업 뒤 대상 삭제": target_changed(
                "DELETE FROM gateway_routing WHERE scope = ? AND session_key = ?",
                lambda data: data.target_rows[0][:2]),
            "AC-2 백업 뒤 다른 플랫폼 기록 추가: 정리 성공": other_platform_added,
        }
        self.run_cases(cases, workers=len(cases))


if __name__ == "__main__":
    unittest.main()
