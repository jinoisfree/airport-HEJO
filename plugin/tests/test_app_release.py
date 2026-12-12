"""앱 자체 갱신 경로(계약 6절 **앱 자체 갱신**): `GET /app/release`, `GET /app/release/archive?build=`.

보호하는 계약: 올바른 릴리스의 다섯 조건(어기면 두 경로 모두 404, 500 금지, 로그에는 사유 코드만 한 번), 검사 순서 400 → 404 → 409,
이진 응답의 바이트·헤더, 조각 스트리밍, 재시작 없는 새 게시 반영, 인증은 다른 경로와 같음, 플러그인은 릴리스 폴더에 쓰지 않음.
"""

from __future__ import annotations

import hashlib
import logging
import os
from pathlib import Path
from typing import Any, Callable

import httpx
import pytest
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse

from app_release_util import archive_name, public, publish, releases_dir, write_manifest
from harness import MOUNT_PREFIX, async_test, load_dashboard_plugin, make_env, PLUGIN_ROOT
from hejo_app.constants import APP_RELEASE_CHUNK_BYTES, APP_RELEASE_MAX_BYTES

BUILD = "202601010000"
RELEASE = "/app/release"
ARCHIVE = "/app/release/archive"


def _home(env) -> Path:
    return env.home


async def _both_not_found(env, build: str = BUILD) -> None:
    r1 = await env.get(RELEASE)
    r2 = await env.get(ARCHIVE, build=build)
    for r in (r1, r2):
        assert r.status_code == 404, r.text
        assert r.json()["error"]["code"] == "app_release_not_found"


# -- 올바른 릴리스 --------------------------------------------------------------------------------------------------
@async_test
async def test_valid_release_is_returned_without_file_name_or_path(tmp_path):
    async with make_env(tmp_path / "h") as env:
        manifest = publish(env.home, b"zip-bytes-1")
        r = await env.get(RELEASE)
        assert r.status_code == 200
        body = r.json()
        assert body == public(manifest)
        assert set(body) == {"version", "build", "commit", "size", "sha256"}
        assert archive_name("0.1.0", BUILD) not in r.text and str(env.home) not in r.text


# -- 다섯 조건(표) ------------------------------------------------------------------------------------------------
def _sym_escape(home: Path) -> None:
    m = publish(home, b"abc")
    outside = home / "outside.zip"
    outside.write_bytes(b"abc")
    target = releases_dir(home) / m["file"]
    target.unlink()
    target.symlink_to(outside)


def _sym_subdir(home: Path) -> None:
    m = publish(home, b"abc")
    sub = releases_dir(home) / "sub"
    sub.mkdir()
    (sub / "real.zip").write_bytes(b"abc")
    target = releases_dir(home) / m["file"]
    target.unlink()
    target.symlink_to(sub / "real.zip")


def _file_in_subdir(home: Path) -> None:
    sub = releases_dir(home) / "sub"
    sub.mkdir(parents=True)
    (sub / "x.zip").write_bytes(b"abc")
    publish(home, b"abc", file="sub/x.zip")


def _dir_named_zip(home: Path) -> None:
    m = publish(home, b"abc")
    target = releases_dir(home) / m["file"]
    target.unlink()
    target.mkdir()


def _too_big(home: Path) -> None:
    m = publish(home, b"abc")
    with open(releases_dir(home) / m["file"], "wb") as fh:
        fh.truncate(APP_RELEASE_MAX_BYTES + 1)  # 성긴 파일(디스크를 쓰지 않음)
    publish_manifest = dict(m, size=APP_RELEASE_MAX_BYTES + 1)
    write_manifest(home, publish_manifest)


def _empty_file(home: Path) -> None:
    publish(home, b"")


def _manifest_dir(home: Path) -> None:
    releases_dir(home).mkdir(parents=True)
    (releases_dir(home) / "latest.json").mkdir()


INVALID: list[tuple[str, Callable[[Path], None]]] = [
    ("폴더 없음", lambda h: None),
    ("기록 없음", lambda h: releases_dir(h).mkdir(parents=True)),
    ("기록이 폴더", _manifest_dir),
    ("JSON 아님", lambda h: write_manifest(h, None, raw=b"{not json")),
    ("UTF-8 아님", lambda h: write_manifest(h, None, raw=b"\xff\xfe")),
    ("객체 아님", lambda h: write_manifest(h, [1, 2])),
    ("키 빠짐", lambda h: write_manifest(h, {k: v for k, v in publish(h).items() if k != "commit"})),
    ("키 더함", lambda h: publish(h, path="/x")),
    ("version 숫자", lambda h: publish(h, version=1)),
    ("commit null", lambda h: publish(h, commit=None)),
    ("file 숫자", lambda h: publish(h, file=1)),
    ("size 문자열", lambda h: publish(h, size="22")),
    ("size 불리언", lambda h: publish(h, b"a", size=True)),
    ("size 실수", lambda h: publish(h, size=22.0)),
    ("build 13자리", lambda h: publish(h, build="2026010100001")),
    ("build 빈 문자열", lambda h: publish(h, build="")),
    ("build 문자 섞임", lambda h: publish(h, build="20260101a000")),
    ("build 유니코드 숫자", lambda h: publish(h, build="١٢٣")),
    ("build 정수", lambda h: publish(h, build=202601010000)),
    ("build 음수", lambda h: publish(h, build="-1")),
    ("sha256 대문자", lambda h: publish(h, sha256="A" * 64)),
    ("sha256 63자", lambda h: publish(h, sha256="a" * 63)),
    ("sha256 16진 아님", lambda h: publish(h, sha256="g" * 64)),
    ("file 구분자", _file_in_subdir),
    ("file 역슬래시", lambda h: publish(h, file="a\\b.zip")),
    ("file 점점", lambda h: publish(h, file="..")),
    ("file zip 아님", lambda h: publish(h, file="HEJO.tar")),
    ("file 이름 없음", lambda h: publish(h, file=".zip")),
    ("file 없음", lambda h: publish(h, file="missing.zip")),
    ("file 폴더", _dir_named_zip),
    ("폴더 밖 심볼릭 링크", _sym_escape),
    ("하위 폴더 심볼릭 링크", _sym_subdir),
    ("크기 다름(+1)", lambda h: publish(h, b"abc", size=4)),
    ("크기 다름(-1)", lambda h: publish(h, b"abc", size=2)),
    ("빈 파일", _empty_file),
    ("상한 초과", _too_big),
]


@pytest.mark.parametrize("label,setup", INVALID, ids=[c[0] for c in INVALID])
@async_test
async def test_invalid_release_is_404_on_both_routes(tmp_path, label, setup):
    async with make_env(tmp_path / "h") as env:
        setup(env.home)
        await _both_not_found(env)


def _symlink_inside(home: Path) -> dict[str, Any]:
    m = publish(home, b"inside")
    real = releases_dir(home) / "real-name.zip"
    target = releases_dir(home) / m["file"]
    target.rename(real)
    target.symlink_to(real)
    return m


def _at_limit(home: Path) -> dict[str, Any]:
    m = publish(home, b"x")
    with open(releases_dir(home) / m["file"], "wb") as fh:
        fh.truncate(APP_RELEASE_MAX_BYTES)
    m = dict(m, size=APP_RELEASE_MAX_BYTES)
    write_manifest(home, m)
    return m


@pytest.mark.parametrize("setup", [_symlink_inside, _at_limit, lambda h: publish(h, b"x"), lambda h: publish(h, commit="")],
                         ids=["폴더 안 심볼릭 링크", "상한과 같은 크기", "1바이트", "commit 빈 문자열"])
@async_test
async def test_edge_valid_releases_are_accepted(tmp_path, setup):
    async with make_env(tmp_path / "h") as env:
        manifest = setup(env.home)
        r = await env.get(RELEASE)
        assert r.status_code == 200 and r.json() == public(manifest)


# -- 내려받기 ------------------------------------------------------------------------------------------------------
async def _raw_get(app: FastAPI, path: str, query: str,
                   on_chunk: Callable[[int], None] | None = None) -> tuple[int, dict[str, str], list[bytes], bool]:
    """ASGI 앱을 직접 불러 본문 조각(`http.response.body` 메시지)을 하나씩 모은다. 돌려주는 마지막 값은 응답을 끝맺었는지
    (`more_body`가 거짓인 본문 메시지를 보냈는지)다. `on_chunk(n)`은 n번째 조각을 받은 직후 불린다."""
    scope = {
        "type": "http", "asgi": {"version": "3.0", "spec_version": "2.3"}, "http_version": "1.1", "method": "GET",
        "scheme": "http", "path": MOUNT_PREFIX + path, "raw_path": (MOUNT_PREFIX + path).encode(), "root_path": "",
        "query_string": query.encode(), "headers": [(b"host", b"127.0.0.1:9119")],
        "client": ("127.0.0.1", 50000), "server": ("127.0.0.1", 9119),
    }
    sent = False
    status, headers, chunks, completed = 0, {}, [], False

    async def receive() -> dict:
        nonlocal sent
        if not sent:
            sent = True
            return {"type": "http.request", "body": b"", "more_body": False}
        import asyncio
        await asyncio.sleep(3600)
        return {"type": "http.disconnect"}

    async def send(message: dict) -> None:
        nonlocal status, headers, completed
        if message["type"] == "http.response.start":
            status = message["status"]
            headers = {k.decode().lower(): v.decode() for k, v in message["headers"]}
        elif message["type"] == "http.response.body":
            if message.get("body"):
                chunks.append(message["body"])
                if on_chunk is not None:
                    on_chunk(len(chunks))
            if not message.get("more_body", False):
                completed = True

    await app(scope, receive, send)
    return status, headers, chunks, completed


@async_test
async def test_archive_streams_exact_bytes_in_chunks_with_headers(tmp_path):
    content = os.urandom(APP_RELEASE_CHUNK_BYTES * 2 + 12345)
    async with make_env(tmp_path / "h") as env:
        manifest = publish(env.home, content)
        status, headers, chunks, completed = await _raw_get(env.app, ARCHIVE, f"build={BUILD}")
        assert status == 200 and completed
        assert headers["content-type"] == "application/zip"
        assert headers["content-length"] == str(len(content))
        assert headers["cache-control"] == "private, no-store"
        assert "content-disposition" not in headers
        assert len(chunks) == 3 and max(len(c) for c in chunks) <= APP_RELEASE_CHUNK_BYTES  # 통째로 보내지 않는다
        body = b"".join(chunks)
        assert body == content and hashlib.sha256(body).hexdigest() == manifest["sha256"]
        r = await env.get(ARCHIVE, build=BUILD)  # 일반 클라이언트로도 같다
        assert r.status_code == 200 and r.content == content


@pytest.mark.parametrize("query", [{}, {"build": ""}, {"build": "latest"}, {"build": "2026010100001"}, {"build": "-1"},
                                   {"build": " 1"}, {"build": "١"}])
@async_test
async def test_archive_build_query_is_validated_first(tmp_path, query):
    async with make_env(tmp_path / "h") as env:
        for _ in range(2):  # 게시 전(400이 404보다 먼저)과 게시 뒤
            r = await env.request("GET", ARCHIVE, query=query or None)
            assert r.status_code == 400, r.text
            assert r.json()["error"] == {"code": "invalid_request", "message": r.json()["error"]["message"], "details": {"field": "build"}}
            publish(env.home)


@async_test
async def test_archive_409_when_release_changes_between_info_and_download(tmp_path):
    async with make_env(tmp_path / "h") as env:
        publish(env.home, b"old", build="202601010000")
        info = (await env.get(RELEASE)).json()
        publish(env.home, b"newer", build="202601020000")
        r = await env.get(ARCHIVE, build=info["build"])
        assert r.status_code == 409
        assert r.json()["error"]["code"] == "app_release_changed"
        assert r.json()["error"]["details"] == {"field": "build", "current_build": "202601020000"}
        again = (await env.get(RELEASE)).json()
        assert again["build"] == "202601020000"
        r = await env.get(ARCHIVE, build=again["build"])
        assert r.status_code == 200 and r.content == b"newer"
        r = await env.get(ARCHIVE, build="999999999999")  # 더 큰 빌드도 지금 것이 아니면 409(문자열 비교)
        assert r.status_code == 409
        r = await env.get(ARCHIVE, build="0202601020000"[:12])
        assert r.status_code == 409


@async_test
async def test_open_download_survives_republish_and_truncation_breaks_the_stream(tmp_path):
    content = os.urandom(APP_RELEASE_CHUNK_BYTES + 10)
    async with make_env(tmp_path / "h") as env:
        svc = env.runtime.service
        publish(env.home, content)
        release, chunks, close = await svc.app_release_archive({"build": BUILD})
        publish(env.home, b"next", build="202601020000")  # 이전 압축 파일이 지워진다
        assert not (releases_dir(env.home) / archive_name("0.1.0", BUILD)).exists()
        assert b"".join([c async for c in chunks]) == content  # 이미 연 파일은 끝까지 보낸다
        close()

        publish(env.home, content, build="202601030000")
        release, chunks, close = await svc.app_release_archive({"build": "202601030000"})
        with open(releases_dir(env.home) / archive_name("0.1.0", "202601030000"), "r+b") as fh:
            fh.truncate(10)
        body = b"".join([c async for c in chunks])  # 예외 없이 일찍 끝난다
        assert body == content[:10]
        close()


@async_test
async def test_archive_truncated_after_the_response_started_ends_short_without_exception_or_path(tmp_path, caplog):
    caplog.set_level(logging.DEBUG)
    content = os.urandom(APP_RELEASE_CHUNK_BYTES * 3)
    async with make_env(tmp_path / "h") as env:
        publish(env.home, content)
        archive = releases_dir(env.home) / archive_name("0.1.0", BUILD)

        def cut(n: int) -> None:
            if n == 1:  # 첫 조각을 보낸 뒤 파일이 짧아진다
                with open(archive, "r+b") as fh:
                    fh.truncate(APP_RELEASE_CHUNK_BYTES + 10)

        status, headers, chunks, completed = await _raw_get(env.app, ARCHIVE, f"build={BUILD}", on_chunk=cut)
        assert status == 200 and headers["content-length"] == str(len(content))
        assert b"".join(chunks) == content[:APP_RELEASE_CHUNK_BYTES + 10]
        assert not completed  # 끝맺지 않는다: 서버가 연결을 끊고 클라이언트는 짧은 본문을 크기로 알아챈다
        messages = [r.getMessage() for r in caplog.records]
        assert messages.count("앱 릴리스를 쓸 수 없음: 사유 archive_truncated") == 1
        assert not any(r.exc_info for r in caplog.records)
        text = "\n".join(messages)
        for leak in (str(env.home), str(tmp_path), "app-releases", ".zip", "Traceback"):
            assert leak not in text, leak


# -- 재시작 없는 반영·쓰지 않음·로그 ----------------------------------------------------------------------------------
@async_test
async def test_release_published_while_running_is_picked_up(tmp_path):
    async with make_env(tmp_path / "h") as env:
        await _both_not_found(env)
        publish(env.home, b"one")
        assert (await env.get(RELEASE)).json()["build"] == BUILD
        publish(env.home, b"two", build="202601020000", commit="e5f6a7b")
        body = (await env.get(RELEASE)).json()
        assert body["build"] == "202601020000" and body["commit"] == "e5f6a7b"
        os.remove(releases_dir(env.home) / "latest.json")
        await _both_not_found(env, "202601020000")


def _snapshot(root: Path) -> dict[str, tuple]:
    out = {}
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames + filenames:
            p = Path(dirpath) / name
            st = os.lstat(p)
            out[str(p.relative_to(root))] = (st.st_mode, st.st_size, st.st_mtime_ns)
    return out


@async_test
async def test_plugin_never_writes_the_release_folder(tmp_path):
    async with make_env(tmp_path / "h") as env:
        await _both_not_found(env)
        assert not releases_dir(env.home).exists()  # 없는 폴더를 만들지 않는다
        publish(env.home, b"payload")
        (releases_dir(env.home) / "stray.txt").write_text("x")
        before = _snapshot(releases_dir(env.home))
        await env.get(RELEASE)
        await env.get(ARCHIVE, build=BUILD)
        await env.get(ARCHIVE, build="202601020000")
        await env.get(ARCHIVE, build="bad")
        assert _snapshot(releases_dir(env.home)) == before
        write_manifest(env.home, None, raw=b"broken")
        before = _snapshot(releases_dir(env.home))
        await _both_not_found(env)
        assert _snapshot(releases_dir(env.home)) == before


@async_test
async def test_logs_hold_reason_codes_once_and_no_paths(tmp_path, caplog):
    caplog.set_level(logging.DEBUG, logger="hejo_app")
    async with make_env(tmp_path / "h") as env:
        _sym_escape(env.home)
        for _ in range(3):
            await _both_not_found(env)
        os.remove(releases_dir(env.home) / archive_name("0.1.0", BUILD))  # 폴더 밖을 가리키던 심볼릭 링크를 걷어 낸다
        publish(env.home, b"abc", size=9)
        for _ in range(2):
            await _both_not_found(env)
        messages = [r.getMessage() for r in caplog.records if r.name == "hejo_app"]
        assert messages.count("앱 릴리스를 쓸 수 없음: 사유 archive_outside_folder") == 1
        assert messages.count("앱 릴리스를 쓸 수 없음: 사유 size_mismatch") == 1
        publish(env.home, b"abc")
        assert (await env.get(RELEASE)).status_code == 200
        publish(env.home, b"abc", size=9)  # 고친 뒤 다시 생긴 문제는 다시 남긴다
        await _both_not_found(env)
        messages = [r.getMessage() for r in caplog.records if r.name == "hejo_app"]
        assert messages.count("앱 릴리스를 쓸 수 없음: 사유 size_mismatch") == 2
        text = "\n".join(messages) + "\n".join(str(r.exc_info) for r in caplog.records)
        for leak in (str(env.home), str(tmp_path), "app-releases", "latest.json", ".zip"):
            assert leak not in text, leak
        assert not any(r.exc_info for r in caplog.records)


# -- 인증 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_routes_sit_behind_the_same_auth_as_other_routes(tmp_path):
    """Hermes 본체의 인증 미들웨어(루프백 토큰)를 흉내 낸 앱에 플러그인을 마운트한다. 플러그인은 따로 인증을 열지 않는다."""
    async with make_env(tmp_path / "h", install=True) as env:
        publish(env.home, b"secret-bytes")
        app = FastAPI()

        @app.middleware("http")
        async def gate(request: Request, call_next):
            if request.headers.get("x-hermes-session-token") != "tok_example_1":
                return JSONResponse({"detail": "Unauthorized"}, status_code=401)
            return await call_next(request)

        load_dashboard_plugin(PLUGIN_ROOT, app)
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://127.0.0.1:9119") as client:
            for path, params in (("/health", None), (RELEASE, None), (ARCHIVE, {"build": BUILD})):
                r = await client.get(MOUNT_PREFIX + path, params=params)
                assert r.status_code == 401 and b"secret-bytes" not in r.content
                r = await client.get(MOUNT_PREFIX + path, params=params, headers={"X-Hermes-Session-Token": "tok_example_1"})
                assert r.status_code == 200
            assert r.content == b"secret-bytes"
