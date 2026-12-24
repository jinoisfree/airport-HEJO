"""T1(스킬 전체 목록 P1): 목록 받기·검사·순서·DB 만들기와 별도 프로세스의 종료 규약.

기대값은 구현이 아니라 handoff(docs/changes/skill-catalog/handoff.md 4.1·9절)와 계약 6절 **스킬 전체 목록과 한글 검색**에서 가져왔다.
공개 서버는 루프백의 가짜 서버이고, 만들기는 실제로 `python -I`로 띄운다.
"""

from __future__ import annotations

import datetime
import gzip
import hashlib
import ipaddress
import json
import os
import signal
import sqlite3
import ssl
import stat
import subprocess
import sys
import threading
import time
from contextlib import closing, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable, Iterator

import pytest

from hejo_app import skill_catalog_build as builder

SCRIPT = Path(builder.__file__)
PREVIOUS = b"previous catalog"
INDEX = "/docs/api/skills-index.json"
MOVED = "/hermes-agent/docs/api/skills-index.json"
WAIT = 20.0


# -- 가짜 목록과 서버 ----------------------------------------------------------------------------------------------
def skill(identifier: Any, **fields: Any) -> dict[str, Any]:
    row = {"identifier": identifier, "name": "sample", "description": "Does a thing.", "source": "clawhub",
           "trust_level": "community", "repo": "", "tags": []}
    return {**row, **fields}


def filler(count: int = 1600) -> list[dict[str, Any]]:
    return [skill(f"clawhub/filler-{i:05d}", name=f"filler-{i:05d}") for i in range(count)]


def index_json(rows: list[Any], **top: Any) -> bytes:
    data = {"version": 1, "generated_at": "2026-12-23T06:38:38+00:00", "skill_count": len(rows), "skills": rows}
    return json.dumps({**data, **top}).encode()


GOOD = index_json(filler())


class IndexServer:
    """`pages[경로]`는 처리기를 받아 직접 답하는 함수다. 받은 헤더는 순서와 중복까지 그대로 남긴다."""

    def __init__(self, tls: ssl.SSLContext | None = None) -> None:
        self.pages: dict[str, Callable[[BaseHTTPRequestHandler], None]] = {}
        self.requests: list[tuple[str, str, list[tuple[str, str]]]] = []
        self.release = threading.Event()  # 멈춰 둔 응답을 풀어 준다
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def answer(self) -> None:
                outer.requests.append((self.command, self.path, list(self.headers.items())))
                try:
                    outer.pages.get(self.path, status(404))(self)
                except OSError:
                    pass  # 받는 쪽이 먼저 끊은 경우

            do_GET = do_HEAD = do_POST = do_CONNECT = answer  # noqa: N815

            def log_message(self, *args: Any) -> None:
                pass

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.httpd.daemon_threads = True
        self.httpd.handle_error = lambda *args: None  # type: ignore[method-assign]
        if tls is not None:
            self.httpd.socket = tls.wrap_socket(self.httpd.socket, server_side=True)
        self.port = self.httpd.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.httpd.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        self.thread.start()

    def close(self) -> None:
        self.release.set()
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(5)


def reply(body: bytes, *, code: int = 200, length: int | None = None, **headers: str) -> Callable[[BaseHTTPRequestHandler], None]:
    def send(handler: BaseHTTPRequestHandler) -> None:
        handler.send_response(code)
        for key, value in headers.items():
            handler.send_header(key.replace("_", "-"), value)
        handler.send_header("Content-Length", str(len(body) if length is None else length))
        handler.end_headers()
        handler.wfile.write(body)
    return send


def zipped(body: bytes) -> Callable[[BaseHTTPRequestHandler], None]:
    return reply(gzip.compress(body, 1), Content_Encoding="gzip")


def status(code: int) -> Callable[[BaseHTTPRequestHandler], None]:
    return reply(b"no", code=code)


def moved(location: str, code: int = 301) -> Callable[[BaseHTTPRequestHandler], None]:
    return reply(b"", code=code, Location=location)


def stalled(server: IndexServer, body: bytes = GOOD) -> Callable[[BaseHTTPRequestHandler], None]:
    """응답 머리만 보내고 풀어 줄 때까지 멈춘다."""
    def send(handler: BaseHTTPRequestHandler) -> None:
        handler.send_response(200)
        handler.send_header("Content-Length", str(len(body)))
        handler.end_headers()
        handler.wfile.flush()
        server.release.wait(WAIT)
        handler.wfile.write(body)
    return send


@pytest.fixture
def server() -> Iterator[IndexServer]:
    fake = IndexServer()
    fake.pages[INDEX] = moved(MOVED)
    fake.pages[MOVED] = zipped(GOOD)
    yield fake
    fake.close()


@pytest.fixture
def out(tmp_path: Path) -> Path:
    folder = tmp_path / "hejo_app"
    folder.mkdir()
    return folder / "skill_catalog.db"


# -- 프로세스 띄우기 -----------------------------------------------------------------------------------------------
def command(url: str, out: Path, allow: tuple[str, ...], patch: str = "") -> list[str]:
    """`patch`가 있으면 같은 파일을 읽어 상수나 함수를 바꾼 뒤 돌린다(한도·시간·꺼짐을 작게 시험할 때만)."""
    args = ["--url", url, *(part for origin in allow for part in ("--allow", origin)), "--out", str(out)]
    if not patch:
        return [sys.executable, "-I", str(SCRIPT), *args]
    code = ("import importlib.util as u, sys\n"
            "spec = u.spec_from_file_location('catalog_build', sys.argv.pop(1))\n"
            "mod = u.module_from_spec(spec); spec.loader.exec_module(mod)\n"
            f"{patch}\n"
            "sys.exit(mod.main())")
    return [sys.executable, "-I", "-c", code, str(SCRIPT), *args]


class Child:
    """부모처럼 표준 입력 파이프를 쥔 채 자식을 띄운다."""

    def __init__(self, args: list[str], env: dict[str, str] | None = None) -> None:
        keep = {key: os.environ[key] for key in ("PATH", "HOME", "TMPDIR") if key in os.environ}
        self.process = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                        env={**keep, **(env or {})})

    def finish(self) -> tuple[int, str, str]:
        """(종료 코드, 표준 출력, 표준 오류). `communicate`는 표준 입력을 먼저 닫으므로 쓰지 않는다(출력은 파이프에 다 들어간다)."""
        process = self.process
        try:
            code = process.wait(WAIT)
            return code, process.stdout.read().decode(), process.stderr.read().decode()
        finally:
            self.close()

    def close(self) -> None:
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait(WAIT)
        for pipe in (self.process.stdin, self.process.stdout, self.process.stderr):
            pipe.close()


def run(server: IndexServer, out: Path, *, path: str = INDEX, allow: tuple[str, ...] | None = None, patch: str = "",
        env: dict[str, str] | None = None) -> tuple[int, str, str]:
    allowed = (server.url,) if allow is None else allow
    return Child(command(server.url + path, out, allowed, patch), env).finish()


def until(check: Callable[[], bool], seconds: float = WAIT) -> None:
    deadline = time.monotonic() + seconds
    while not check():
        assert time.monotonic() < deadline, "기다리던 상태가 되지 않음"
        time.sleep(0.01)


def query(path: Path, sql: str, *values: Any) -> list[tuple[Any, ...]]:
    with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True)) as db:
        return db.execute(sql, values).fetchall()


def files(out: Path) -> set[str]:
    return {entry.name for entry in out.parent.iterdir()}


# -- 성공 --------------------------------------------------------------------------------------------------------
def test_follows_redirect_and_builds_catalog(server: IndexServer, out: Path) -> None:
    rows = [*filler(), skill("official/docs/pdf", source="official", trust_level="builtin"),
            skill("example/skills/video", name="Video", description="Edits videos.", source="github",
                  trust_level="trusted", repo="example/skills", tags=["youtube", "clips"])]
    body = index_json(rows)
    server.pages[MOVED] = zipped(body)
    before = time.time()
    code, stdout, stderr = run(server, out)
    version = hashlib.sha256(body).hexdigest()[:16]
    assert (code, stderr) == (0, "")
    assert stdout == json.dumps({"version": version, "count": 1601}) + "\n"
    assert [(method, path) for method, path, _ in server.requests] == [("GET", INDEX), ("GET", MOVED)]
    assert files(out) == {"skill_catalog.db", "skill_catalog.lock"}
    assert stat.S_IMODE(out.stat().st_mode) == 0o600

    assert query(out, "PRAGMA user_version") == [(1,)]
    assert query(out, "PRAGMA journal_mode") == [("delete",)]
    [(saved, generated_at, built_at)] = query(out, "SELECT version, generated_at, built_at FROM meta")
    assert (saved, generated_at) == (version, "2026-12-23T06:38:38+00:00")
    assert before <= built_at <= time.time()
    assert query(out, "SELECT * FROM skills WHERE id = 1") == [
        (1, "example/skills/video", "Video", "Edits videos.", "github", "trusted", "example/skills")]
    assert query(out, "SELECT min(id), max(id), count(*) FROM skills") == [(1, 1601, 1601)]
    assert query(out, "SELECT count(*) FROM skills WHERE source = 'official'") == [(0,)]
    assert query(out, "SELECT name FROM pragma_index_info('skills_source') ORDER BY seqno") == [("source",), ("id",)]
    # 어간 표는 활용형도, 낱말 그대로 표는 쓴 낱말만 찾는다
    assert query(out, "SELECT rowid FROM stem WHERE stem MATCH 'editing'") == [(1,)]
    assert query(out, "SELECT rowid FROM stem WHERE stem MATCH 'identifier : video'") == [(1,)]
    assert query(out, "SELECT rowid FROM exact WHERE exact MATCH 'editing'") == []
    assert query(out, "SELECT rowid FROM exact WHERE exact MATCH 'tags : youtube'") == [(1,)]


def test_same_source_gives_same_version_and_replaces(server: IndexServer, out: Path) -> None:
    out.write_bytes(PREVIOUS)
    first = run(server, out)
    inode = out.stat().st_ino
    server.pages[MOVED] = reply(GOOD)  # 압축하지 않은 답도 받는다. 판은 푼 글로 정한다
    second = run(server, out)
    assert first[0] == 0 and first == second
    assert out.stat().st_ino != inode


def test_sends_only_fixed_headers(server: IndexServer, out: Path) -> None:
    proxy = f"http://user:tok_example_proxy_pw@127.0.0.1:{server.port}"
    home = out.parent.parent / "child_home"
    home.mkdir()
    (home / ".netrc").write_text("machine 127.0.0.1 login user password tok_example_netrc_pw\n")
    (home / ".netrc").chmod(0o600)
    env = {"GITHUB_TOKEN": "tok_example_github_token", "GH_TOKEN": "tok_example_gh_token", "HOME": str(home),
           **{key: proxy for key in ("http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "ALL_PROXY")}}
    assert run(server, out, env=env)[0] == 0
    expected = [("Host", f"127.0.0.1:{server.port}"), ("Accept", "application/json"), ("Accept-Encoding", "gzip"),
                ("User-Agent", "hejo-skill-catalog")]
    # 프록시를 거쳤다면 경로가 전체 주소로 온다
    assert server.requests == [("GET", INDEX, expected), ("GET", MOVED, expected)]


def test_three_redirects_are_followed(server: IndexServer, out: Path) -> None:
    server.pages.update({"/1": moved("/2?a=b", 302), "/2?a=b": moved(server.url + "/3", 307), "/3": moved(MOVED, 308)})
    assert run(server, out, path="/1")[0] == 0
    assert [path for _, path, _ in server.requests] == ["/1", "/2?a=b", "/3", MOVED]


# -- 실패: 종료 코드와 이전 파일 -------------------------------------------------------------------------------------
def _pages(index: Callable[[BaseHTTPRequestHandler], None]) -> Callable[[IndexServer], None]:
    return lambda server: server.pages.update({INDEX: index})


def _four_hops(server: IndexServer) -> None:
    server.pages.update({INDEX: moved("/1"), "/1": moved("/2"), "/2": moved("/3"), "/3": moved(MOVED)})


CUT_GZIP = gzip.compress(GOOD, 1)[:-20]
FAILURES = {
    "not_found": (3, "", _pages(status(404))),
    "server_error": (3, "", _pages(status(503))),
    "four_redirects": (3, "", _four_hops),
    "redirect_without_location": (3, "", _pages(reply(b"", code=301))),
    "redirect_to_broken_address": (3, "", _pages(moved("http://127.0.0.1:port/"))),
    "redirect_with_account": (3, "", lambda s: s.pages.update({INDEX: moved(f"http://user@127.0.0.1:{s.port}{MOVED}")})),
    "redirect_to_plain_http": (3, "", _pages(moved("http://example.com/index.json"))),
    "cut_off": (3, "", _pages(reply(GOOD[:1000], length=len(GOOD)))),
    "silent_server": (3, "mod.STALL_SECONDS = 0.3", lambda s: s.pages.update({INDEX: stalled(s)})),
    "broken_json": (4, "", _pages(zipped(GOOD[:-10]))),
    "not_text": (4, "", _pages(zipped(b"\xff\xfe\xff"))),
    "deep_json": (4, "", _pages(zipped(b"[" * 200_000))),
    "wrong_shape": (4, "", _pages(zipped(b'{"skills": {"a": 1}}'))),
    "list_at_top": (4, "", _pages(zipped(b"[]"))),
    "broken_gzip": (4, "", _pages(reply(GOOD, Content_Encoding="gzip"))),
    "short_gzip": (4, "", _pages(reply(CUT_GZIP, Content_Encoding="gzip"))),
    "data_after_gzip": (4, "", _pages(reply(gzip.compress(GOOD, 1) + b"more", Content_Encoding="gzip"))),
    "unknown_encoding": (4, "", _pages(reply(GOOD, Content_Encoding="br"))),
    "too_few": (4, "", _pages(zipped(index_json(filler(1499))))),
    "too_few_usable": (4, "", _pages(zipped(index_json([*filler(1499), *filler(1499), skill(None), None])))),
    "declared_too_large": (4, "", _pages(reply(b"", length=80 * 1024 * 1024 + 1))),
    "too_large_when_opened": (4, "mod.BODY_MAX_BYTES = 10_000", _pages(zipped(GOOD))),
    "timeout": (6, "mod.MAX_SECONDS = 0.5", lambda s: s.pages.update({INDEX: stalled(s)})),
    "timeout_while_building": (6, "mod.MAX_SECONDS = 1.5\nmod.os.replace = lambda *a: mod.time.sleep(30)", _pages(zipped(GOOD))),
    "disk_error": (1, "def full(*a): raise OSError(28, 'x')\nmod.os.fsync = full", _pages(zipped(GOOD))),
}


@pytest.mark.parametrize("name", FAILURES)
def test_failure_keeps_previous_file(server: IndexServer, out: Path, name: str) -> None:
    expected, patch, arrange = FAILURES[name]
    out.write_bytes(PREVIOUS)
    arrange(server)
    code, stdout, stderr = run(server, out, patch=patch)
    assert (code, stdout) == (expected, "")
    assert out.read_bytes() == PREVIOUS
    assert files(out) == {"skill_catalog.db", "skill_catalog.lock"}
    assert "Traceback" not in stderr and "127.0.0.1" not in stderr and str(out.parent) not in stderr


def test_redirect_outside_allowed_origins_is_not_requested(server: IndexServer, out: Path) -> None:
    out.write_bytes(PREVIOUS)
    other = IndexServer()  # 호스트가 같아도 포트가 다르면 다른 곳이다
    try:
        other.pages[MOVED] = zipped(GOOD)
        server.pages[INDEX] = moved(other.url + MOVED)
        assert run(server, out)[:2] == (3, "")
        assert other.requests == []
        assert out.read_bytes() == PREVIOUS
        assert run(server, out, allow=(server.url, other.url))[0] == 0
        assert len(other.requests) == 1
    finally:
        other.close()


def test_connection_refused(server: IndexServer, out: Path) -> None:
    out.write_bytes(PREVIOUS)
    server.close()
    assert run(server, out)[:2] == (3, "")
    assert out.read_bytes() == PREVIOUS


@pytest.mark.parametrize("url", ["http://example.com/a.json", "file:///etc/hosts", "https://user:pw@example.com/a.json", "/a.json"])
def test_unsupported_address_is_an_argument_error(out: Path, url: str) -> None:
    code, stdout, _ = Child(command(url, out, ("https://example.com",))).finish()
    assert (code, stdout, files(out)) == (2, "", set())


# -- 한도(함수 단위) -----------------------------------------------------------------------------------------------
class FakeResponse:
    def __init__(self, chunks: list[bytes], length: int | None = None, encoding: str | None = None) -> None:
        self.chunks, self.length, self.encoding, self.reads = list(chunks), length, encoding, 0

    def getheader(self, name: str) -> str | None:
        return self.encoding if name == "Content-Encoding" else None

    def read1(self, size: int) -> bytes:
        self.reads += 1
        return self.chunks.pop(0) if self.chunks else b""


def test_limits_are_the_agreed_values() -> None:
    assert (builder.WIRE_MAX_BYTES, builder.BODY_MAX_BYTES) == (80 * 1024 * 1024, 400 * 1024 * 1024)
    assert (builder.MAX_SECONDS, builder.MAX_HOPS, builder.MIN_ROWS) == (180, 3, 1500)


def test_wire_limit_stops_in_the_middle(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(builder, "WIRE_MAX_BYTES", 100)
    exact = FakeResponse([b"a" * 50, b"b" * 50])
    assert len(builder.read_body(exact)) == 100
    endless = FakeResponse([b"a" * 60] * 1000)  # 길이를 알리지 않는 응답
    with pytest.raises(builder.Stop) as stop:
        builder.read_body(endless)
    assert (stop.value.code, endless.reads) == (4, 2)


def test_inflated_limit_stops_in_the_middle(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(builder, "BODY_MAX_BYTES", 100_000)
    assert len(builder.read_body(FakeResponse([gzip.compress(b"0" * 100_000)], encoding="gzip"))) == 100_000
    bomb = gzip.compress(b"0" * 20_000_000)
    parts = [bomb[i:i + 1000] for i in range(0, len(bomb), 1000)]
    response = FakeResponse(parts, encoding="gzip")
    with pytest.raises(builder.Stop) as stop:
        builder.read_body(response)
    assert stop.value.code == 4 and response.reads < len(parts)


# -- 인증서 -------------------------------------------------------------------------------------------------------
@contextmanager
def tls_server(folder: Path) -> Iterator[tuple[IndexServer, Path]]:
    """시험마다 새로 만든 자체 서명 인증서로 도는 루프백 https 서버."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "localhost")])
    now = datetime.datetime.now(datetime.timezone.utc)
    names = x509.SubjectAlternativeName([x509.DNSName("localhost"), x509.IPAddress(ipaddress.ip_address("127.0.0.1"))])
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=1)).add_extension(names, False)
            .add_extension(x509.BasicConstraints(ca=True, path_length=None), True).sign(key, hashes.SHA256()))
    pem, key_file = folder / "cert.pem", folder / "key.pem"
    pem.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    key_file.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                           serialization.NoEncryption()))
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(pem, key_file)
    server = IndexServer(context)
    server.url = f"https://127.0.0.1:{server.port}"
    server.pages[INDEX] = zipped(GOOD)
    try:
        yield server, pem
    finally:
        server.close()


def test_untrusted_certificate_is_refused(tmp_path: Path, out: Path) -> None:
    with tls_server(tmp_path) as (server, _):
        assert run(server, out)[0] == 3
        assert server.requests == []


def test_certifi_bundle_is_tried_when_default_bundle_fails(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    import certifi

    with tls_server(tmp_path) as (server, pem):
        monkeypatch.setattr(certifi, "where", lambda: str(pem))
        assert builder.fetch(server.url + INDEX, set()) == GOOD


# -- 잠금, 부모의 죽음, 남은 임시 파일 ---------------------------------------------------------------------------------
def test_only_one_build_runs(server: IndexServer, out: Path) -> None:
    server.pages[INDEX] = stalled(server)
    first = Child(command(server.url + INDEX, out, (server.url,)))
    try:
        until(lambda: len(server.requests) == 1)
        working = out.with_name("skill_catalog.db.tmp")
        working.write_bytes(b"in use")
        assert run(server, out)[:2] == (5, "")
        assert working.read_bytes() == b"in use"  # 잠금을 잡지 못한 쪽은 임시 파일을 건드리지 않는다
        assert len(server.requests) == 1
        working.unlink()
        server.release.set()
        assert first.finish()[0] == 0
    finally:
        first.close()
    assert query(out, "SELECT count(*) FROM skills") == [(1600,)]


def _gone(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def test_child_ends_when_parent_is_killed(server: IndexServer, out: Path) -> None:
    out.write_bytes(PREVIOUS)
    server.pages[INDEX] = stalled(server)
    code = ("import subprocess, sys, time\n"
            "child = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n"
            "print(child.pid, flush=True)\n"
            "time.sleep(60)")
    parent = subprocess.Popen([sys.executable, "-I", "-c", code, *command(server.url + INDEX, out, (server.url,))],
                              stdout=subprocess.PIPE)
    pid = 0
    try:
        pid = int(parent.stdout.readline())
        until(lambda: len(server.requests) == 1)
        assert not _gone(pid)
        parent.send_signal(signal.SIGKILL)
        parent.wait(WAIT)
        until(lambda: _gone(pid), builder.STALL_SECONDS / 2)  # 받기가 멈춤 한도로 끝난 것을 잘못 세지 않게 그보다 짧게 본다
    finally:
        parent.kill()
        parent.wait(WAIT)
        parent.stdout.close()
        if pid and not _gone(pid):
            os.kill(pid, signal.SIGKILL)
    assert out.read_bytes() == PREVIOUS
    server.release.set()
    server.pages[INDEX] = zipped(GOOD)
    assert run(server, out)[0] == 0  # 잠금도 함께 풀렸다


def test_leftover_of_a_killed_build_is_cleaned(server: IndexServer, out: Path) -> None:
    out.write_bytes(PREVIOUS)
    code, stdout, _ = run(server, out, patch="mod.os.replace = lambda *a: mod.os.kill(mod.os.getpid(), 9)")
    assert (code, stdout) == (-signal.SIGKILL, "")
    assert out.read_bytes() == PREVIOUS
    assert "skill_catalog.db.tmp" in files(out)
    out.with_name("skill_catalog.db.tmp-journal").write_bytes(b"left")
    assert run(server, out)[0] == 0
    assert files(out) == {"skill_catalog.db", "skill_catalog.lock"}
    assert query(out, "SELECT count(*) FROM skills") == [(1600,)]


# -- 줄 검사와 순서 -------------------------------------------------------------------------------------------------
def built(server: IndexServer, out: Path, rows: list[Any], **top: Any) -> dict[str, tuple[Any, ...]]:
    """실제로 만든 DB에서 채움 줄을 뺀 `{식별자: (이름, 설명, 출처, 등급, 저장소)}`."""
    server.pages[INDEX] = zipped(index_json([*rows, *filler()], **top))
    code, stdout, stderr = run(server, out)
    assert code == 0, stderr
    found = query(out, "SELECT identifier, name, description, source, trust, repo FROM skills "
                       "WHERE identifier NOT LIKE 'clawhub/filler-%' ORDER BY id")
    assert json.loads(stdout)["count"] == len(found) + 1600
    return {row[0]: row[1:] for row in found}


def test_trust_is_not_taken_from_the_row(server: IndexServer, out: Path) -> None:
    levels = {"a/builtin": "builtin", "a/official": "official", "a/upper": "TRUSTED", "a/none": None, "a/list": ["trusted"],
              "a/trusted": "trusted"}
    rows = built(server, out, [skill(key, trust_level=level) for key, level in levels.items()])
    assert {key: row[3] for key, row in rows.items()} == {**dict.fromkeys(levels, "community"), "a/trusted": "trusted"}


def test_unusable_rows_are_dropped(server: IndexServer, out: Path) -> None:
    rows = built(server, out, [
        skill("official/docs/pdf", source="official"), skill("a/first", name="first"), skill("a/first", name="second"),
        skill("official/docs/pdf", name="pretender"), skill("a/disguised", source=" Official\n"),
        skill("a" * 512, name="longest"), skill("b" * 513), skill("c" * 18_234), skill(""), skill("  "), skill(None), skill(7),
        skill(["a"]), skill("a/line\nbreak"), skill("a/half\ud800"), skill("a/no-source", source=None),
        skill("a/blank-source", source=" "), skill("a/long-source", source="s" * 65), skill("a/source", source="s" * 64),
        None, 3, "text", ["a/list"], {}])
    assert {key: row[0] for key, row in rows.items()} == {"a/first": "first", "a" * 512: "longest", "a/source": "sample"}


@pytest.mark.parametrize("value", [None, 7, 1.5, True, {"a": 1}, ["a", 1]], ids=str)
def test_any_type_in_any_field_is_survived(value: Any) -> None:
    fields = ("name", "description", "source", "trust_level", "repo", "tags")
    for field in fields:
        row = builder.read_row(skill("a/b/last", **{field: value}))
        if field == "source":
            assert row is None
        else:
            assert row is not None and all(isinstance(part, str) for part in (*row[:5], row[6]))
    row = builder.read_row({"identifier": "a/b/last", "source": "github", **{f: value for f in fields if f != "source"}})
    assert row == ("a/b/last", "last", "", "github", "community", None, "a" if isinstance(value, list) else "")


def test_text_is_cut_and_cleaned(server: IndexServer, out: Path) -> None:
    rows = built(server, out, [
        skill("a/long", name="n" * 7115, description="d" * 5336, repo="r" * 300),
        skill("a/control", name="one\r\ntwo\x00\x1b", description="a\tb\u2028c\x85d\ud800e 😀", repo="x/y\n", tags=["t\ud83d", 5, None]),
        skill("a/indexed", description="Indexed by skills.sh from example/skills"),
        skill("a/real", description="Indexed by skills.sh from example/skills, and edits videos."),
        skill("a/nameless", name="\n"),
    ], generated_at="2026\ud800")
    assert rows["a/long"] == ("n" * 200, "d" * 500, "clawhub", "community", "r" * 200)
    assert rows["a/control"] == ("one  two", "a b c d e 😀", "clawhub", "community", "x/y")
    assert rows["a/indexed"][1] == ""
    assert rows["a/real"][1] == "Indexed by skills.sh from example/skills, and edits videos."
    assert rows["a/nameless"][0] == "nameless" and rows["a/nameless"][4] is None
    assert query(out, "SELECT generated_at FROM meta") == [(None,)]


@pytest.mark.parametrize(("value", "saved"), [("t" * 64, "t" * 64), ("t" * 65, None), ("", None), (5, None), (None, None), ({}, None)],
                         ids=["64", "65", "empty", "number", "none", "dict"])
def test_generated_at(value: Any, saved: str | None) -> None:
    assert builder.read_catalog(index_json(filler(1500), generated_at=value))[1] == saved


def test_order(server: IndexServer, out: Path) -> None:
    expected = [
        skill("t/apple", name="apple", trust_level="trusted"), skill("t/zebra", name="Zebra", trust_level="trusted"),
        skill("t/digit", name="1st", trust_level="trusted"),
        skill("t/bare", name="alpha", trust_level="trusted", description="Indexed by skills.sh from example/skills"),
        skill("c/alpha", name="Alpha"), skill("c/beta-1", name="beta"), skill("c/beta-2", name="Beta"), skill("c/gamma", name="gamma"),
        skill("c/korean", name="가계부"), skill("c/digit", name="3d"), skill("c/chinese", name="中文"),
        skill("c/bare", name="aaa", description=""), skill("c/bare-digit", name="007", description=""),
    ]
    rows = built(server, out, expected[::-1])
    assert list(rows) == [row["identifier"] for row in expected]


def test_outside_rows_cannot_use_official_identifiers() -> None:
    rows, _ = builder.read_catalog(index_json([
        skill("official/docs/pdf", source="clawhub"), skill("Official/docs/pdf", source="github"), *filler()]))
    assert len(rows) == 1600 and not any(row[0].lower().startswith("official/") for row in rows)


def test_minimum_counts_usable_rows_before_official_is_removed() -> None:
    official = [skill(f"official/x/{i}", source="official") for i in range(100)]
    rows, _ = builder.read_catalog(index_json([*official, *filler(1400)]))
    assert len(rows) == 1400
    with pytest.raises(builder.Stop) as stop:
        builder.read_catalog(index_json([*official, *filler(1399)]))
    assert stop.value.code == 4
