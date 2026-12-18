"""보낸 사진 읽기(사용자 결정 2026-12-18): `GET /topics/{topic_id}/attachments/{attachment_id}`.

보호하는 계약: 6절 **보낸 사진 읽기**(읽기 전용, 같은 주제의 `kind: image`만, 만료·파일 이상은 `404 attachment_not_found`,
`kind: file`은 `400 invalid_request`, 쿼리는 400), 12절 `attachment_not_found`. 모두 임시 HERMES_HOME과 공개 라우터로 확인한다.
"""

from __future__ import annotations

import base64
import logging
import os
import sqlite3
from pathlib import Path

import httpx

from harness import MOUNT_PREFIX, TestClock, async_test, make_env, new_topic
from hejo_app import attachments as attachments_mod
from hejo_app.attachments import attachments_dir
from hejo_app.constants import ATTACHMENT_RETENTION_DAYS
from stage6_util import upload

PNG = b"\x89PNG\r\n\x1a\n" + b"HEJO-SENT-PHOTO-MARKER" + bytes(range(256))


def _path(env, topic_id: str, attachment_id: str) -> str:
    return f"/topics/{topic_id}/attachments/{attachment_id}"


def _error(response: httpx.Response, status: int, code: str) -> dict:
    assert response.status_code == status, f"{response.status_code} {response.text}"
    error = response.json()["error"]
    assert error["code"] == code, error
    return error


def _not_found(response: httpx.Response, attachment_id: str) -> None:
    error = _error(response, 404, "attachment_not_found")
    assert error["details"] == {"attachment_id": attachment_id}
    assert "data_base64" not in response.text


# -- P1 정상 ------------------------------------------------------------------------------------------------------
@async_test
async def test_p1_reads_image_bytes_of_same_topic(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "screenshot.png", "image/png", PNG)
        body = await env.ok(await env.get(_path(env, tid, meta["id"])))
        assert set(body) == {"id", "name", "mime", "size", "data_base64"}
        assert (body["id"], body["name"], body["mime"], body["size"]) == (meta["id"], "screenshot.png", "image/png", len(PNG))
        assert base64.b64decode(body["data_base64"], validate=True) == PNG


# -- P2 다른 주제 ---------------------------------------------------------------------------------------------------
@async_test
async def test_p2_attachment_of_other_topic_is_not_found(hermes_home):
    async with make_env(hermes_home) as env:
        project, tid = await new_topic(env)
        other = await env.ok(await env.post(f"/projects/{project}/topics", {"title": "다른 주제"}), 201)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        _not_found(await env.get(_path(env, other["id"], meta["id"])), meta["id"])
        _not_found(await env.get(_path(env, tid, "att_missing")), "att_missing")  # 없는 id


# -- P3 없는 주제 ---------------------------------------------------------------------------------------------------
@async_test
async def test_p3_missing_topic_is_topic_not_found(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        _error(await env.get(_path(env, "topic_missing", meta["id"])), 404, "topic_not_found")


# -- P4 사진이 아님 -------------------------------------------------------------------------------------------------
@async_test
async def test_p4_file_kind_is_invalid_request_on_attachment_id(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "report.pdf", "application/pdf", b"%PDF-1.4 secret")
        error = _error(await env.get(_path(env, tid, meta["id"])), 400, "invalid_request")
        assert error["details"] == {"field": "attachment_id"}
        assert error["message"] == "사진이 아닌 첨부는 읽을 수 없습니다."


# -- P5 쿼리 -------------------------------------------------------------------------------------------------------
@async_test
async def test_p5_query_is_rejected(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        response = await env.get(_path(env, tid, meta["id"]), size="1")
        _error(response, 400, "invalid_request")
        assert "data_base64" not in response.text


# -- P6 보관된 주제 -------------------------------------------------------------------------------------------------
@async_test
async def test_p6_archived_topic_is_still_readable(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        body = await env.ok(await env.get(_path(env, tid, meta["id"])))
        assert base64.b64decode(body["data_base64"]) == PNG


# -- P7 만료 경계 ---------------------------------------------------------------------------------------------------
@async_test
async def test_p7_retention_boundary_matches_sweep(hermes_home):
    clock = TestClock()
    async with make_env(hermes_home, clock=clock) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        clock.advance(ATTACHMENT_RETENTION_DAYS * 86400)  # created_at == cutoff: 아직 보관(정리 조건은 created_at < cutoff)
        body = await env.ok(await env.get(_path(env, tid, meta["id"])))
        assert base64.b64decode(body["data_base64"]) == PNG
        clock.advance(1)  # created_at이 cutoff보다 1초 이르다: 만료
        _not_found(await env.get(_path(env, tid, meta["id"])), meta["id"])
        # 읽기는 정리하지 않는다: 행과 파일이 그대로 남는다
        assert env.runtime.store.one("SELECT id FROM attachments WHERE id = ?", (meta["id"],)) is not None
        assert (attachments_dir(env.runtime.store) / meta["id"]).read_bytes() == PNG


# -- P8~P10 파일 자리 이상 -------------------------------------------------------------------------------------------
@async_test
async def test_p8_row_without_file_is_not_found(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        (attachments_dir(env.runtime.store) / meta["id"]).unlink()
        _not_found(await env.get(_path(env, tid, meta["id"])), meta["id"])
        assert env.runtime.store.one("SELECT id FROM attachments WHERE id = ?", (meta["id"],)) is not None  # 지우지 않는다


@async_test
async def test_p9_symlink_in_file_place_is_not_found_even_inside_same_folder(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        real = await upload(env, tid, "real.png", "image/png", PNG)
        linked = await upload(env, tid, "linked.png", "image/png", PNG)  # 같은 크기라 크기 대조로는 걸리지 않는다
        directory = attachments_dir(env.runtime.store)
        (directory / linked["id"]).unlink()
        (directory / linked["id"]).symlink_to(directory / real["id"])
        _not_found(await env.get(_path(env, tid, linked["id"])), linked["id"])
        assert (directory / linked["id"]).is_symlink()  # 그대로 둔다
        await env.ok(await env.get(_path(env, tid, real["id"])))


@async_test
async def test_p10_directory_in_file_place_is_not_found(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        place = attachments_dir(env.runtime.store) / meta["id"]
        place.unlink()
        place.mkdir()
        _not_found(await env.get(_path(env, tid, meta["id"])), meta["id"])
        assert place.is_dir()


@async_test
async def test_size_mismatch_and_linked_folder_are_not_found(hermes_home, tmp_path):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)
        store = env.runtime.store
        place = attachments_dir(store) / meta["id"]
        place.write_bytes(PNG + b"extra")  # 행의 size와 실제 길이가 다르면 믿지 않는다
        _not_found(await env.get(_path(env, tid, meta["id"])), meta["id"])
        place.write_bytes(PNG)
        await env.ok(await env.get(_path(env, tid, meta["id"])))
        # 첨부 폴더 자체가 링크면 따라가지 않는다
        directory = attachments_dir(store)
        moved = tmp_path / "moved_attachments"
        directory.rename(moved)
        directory.symlink_to(moved, target_is_directory=True)
        _not_found(await env.get(_path(env, tid, meta["id"])), meta["id"])
        # DB의 path 열은 쓰지 않는다
        directory.unlink()
        moved.rename(directory)
        store.run("UPDATE attachments SET path = ? WHERE id = ?", (str(tmp_path / "nowhere"), meta["id"]))
        await env.ok(await env.get(_path(env, tid, meta["id"])))


def test_unsafe_ids_are_never_turned_into_paths(hermes_home):
    for bad in ("", "..", "../hejo.db", "a/b", "a\\b", ".hidden", "a\x00b", "x" * 65):
        assert attachments_mod.read_bytes(object(), bad, 0) is None  # 저장소를 건드리기 전에 거절한다
        assert attachments_mod.find_live(object(), "topic_x", bad) is None


# -- P11 읽기 전용 -------------------------------------------------------------------------------------------------
def _attachment_rows(db: Path) -> list[tuple]:
    conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        return conn.execute("SELECT * FROM attachments ORDER BY id").fetchall()
    finally:
        conn.close()


def _files(root: Path) -> dict[str, tuple[bytes, int]]:
    return {p.name: (p.read_bytes(), p.lstat().st_mtime_ns) for p in root.iterdir() if p.is_file()}


@async_test
async def test_p11_read_changes_no_file_no_row_no_event(hermes_home):
    clock = TestClock()
    async with make_env(hermes_home, clock=clock) as env:
        _, tid = await new_topic(env)
        expired = await upload(env, tid, "expired.png", "image/png", PNG)
        clock.advance(ATTACHMENT_RETENTION_DAYS * 86400)  # 이 시각의 업로드 정리는 expired를 아직 남긴다(경계)
        fresh = await upload(env, tid, "fresh.png", "image/png", PNG)
        pdf = await upload(env, tid, "a.pdf", "application/pdf", b"%PDF")
        clock.advance(1)  # 이제 expired는 만료. 읽기가 sweep을 부르면 행·파일이 지워진다
        store = env.runtime.store
        db = store.path
        directory = attachments_dir(store)
        files_before, rows_before = _files(directory), _attachment_rows(db)
        seq_before = store.scalar("SELECT COALESCE(MAX(seq), 0) FROM events")
        events_before = store.scalar("SELECT COUNT(*) FROM events")
        # 이 시각에서 expired는 만료(행·파일은 아직 있다), fresh는 보관 중
        assert expired["id"] in files_before
        await env.ok(await env.get(_path(env, tid, fresh["id"])))
        _not_found(await env.get(_path(env, tid, expired["id"])), expired["id"])
        _error(await env.get(_path(env, tid, pdf["id"])), 400, "invalid_request")
        _not_found(await env.get(_path(env, tid, "att_missing")), "att_missing")
        _error(await env.get(_path(env, "topic_missing", fresh["id"])), 404, "topic_not_found")
        _error(await env.get(_path(env, tid, fresh["id"]), q="1"), 400, "invalid_request")
        assert _files(directory) == files_before
        assert _attachment_rows(db) == rows_before
        assert store.scalar("SELECT COALESCE(MAX(seq), 0) FROM events") == seq_before
        assert store.scalar("SELECT COUNT(*) FROM events") == events_before


# -- P12 인증 경계와 로그 ------------------------------------------------------------------------------------------
@async_test
async def test_p12_route_has_no_own_auth_and_gate_blocks_without_session(hermes_home):
    from fastapi import Request
    from fastapi.responses import JSONResponse

    from hejo_app.api import router

    routes = [r for r in router.routes if getattr(r, "path", "") == "/topics/{topic_id}/attachments/{attachment_id}"]
    assert len(routes) == 1 and routes[0].methods == {"GET"} and not routes[0].dependencies and router.dependencies == []

    async with make_env(hermes_home) as env:
        @env.app.middleware("http")
        async def gate(request: Request, call_next):  # Hermes 루프백 모드처럼: /api/ 아래는 세션 쿠키가 있어야 한다
            if request.url.path.startswith("/api/") and request.cookies.get("hermes_session_at") != "tok_example_1":
                return JSONResponse({"detail": "Unauthorized"}, status_code=401)
            return await call_next(request)

        env.client.cookies.set("hermes_session_at", "tok_example_1")  # 준비 요청은 세션이 있는 클라이언트로
        _, tid = await new_topic(env)
        meta = await upload(env, tid, "a.png", "image/png", PNG)

        transport = httpx.ASGITransport(app=env.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:9119") as client:
            url = f"{MOUNT_PREFIX}/topics/{tid}/attachments/{meta['id']}"
            denied = await client.get(url)
            assert denied.status_code == 401 and "data_base64" not in denied.text
            allowed = await client.get(url, headers={"Cookie": "hermes_session_at=tok_example_1"})
            assert allowed.status_code == 200
            assert base64.b64decode(allowed.json()["data_base64"]) == PNG


@async_test
async def test_p12_logs_have_no_bytes_path_or_id(hermes_home, caplog):
    caplog.set_level(logging.DEBUG)
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        image = await upload(env, tid, "a.png", "image/png", PNG)
        pdf = await upload(env, tid, "a.pdf", "application/pdf", b"%PDF")
        gone = await upload(env, tid, "gone.png", "image/png", PNG)
        directory = attachments_dir(env.runtime.store)
        (directory / gone["id"]).unlink()
        caplog.clear()
        body = await env.ok(await env.get(_path(env, tid, image["id"])))
        await env.get(_path(env, tid, pdf["id"]))
        await env.get(_path(env, tid, gone["id"]))
        await env.get(_path(env, tid, "att_never_logged"))
        await env.get(_path(env, tid, image["id"]), q="1")
    # 시험 클라이언트(httpx)가 남기는 요청 줄은 플러그인 로그가 아니다. 그 밖의 모든 기록을 본다.
    records = [r for r in caplog.records if not r.name.startswith(("httpx", "httpcore"))]
    formatter = logging.Formatter()
    text = "\n".join(r.getMessage() + str(r.args) + (formatter.formatException(r.exc_info) if r.exc_info else "") for r in records)
    assert any(r.name.startswith("httpx") for r in caplog.records)  # 로그 캡처가 실제로 켜져 있었다
    secrets = [body["data_base64"], base64.b64encode(PNG[:12]).decode(), "HEJO-SENT-PHOTO-MARKER", str(directory),
               os.fspath(directory / image["id"]), image["id"], pdf["id"], gone["id"], "att_never_logged"]
    for secret in secrets:
        assert secret not in text
