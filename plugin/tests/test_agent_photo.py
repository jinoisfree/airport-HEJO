"""T5. 공개 라우터와 임시 SQLite에서 기기별 암호문 격리·보존을 검증한다."""

import base64
import hashlib
import json
import sqlite3

from harness import MOUNT_PREFIX, async_test, make_env

PHOTO = "/agents/atlas/photo"
OTHER = "/agents/mira/photo"


def encoded(data):
    return base64.b64encode(data).decode("ascii")


DEVICE = {"access": encoded(b"A" * 32)}
SECOND = {"access": encoded(b"C" * 32)}
FIRST_IMAGE = encoded(b"B" * 29)
NEXT_IMAGE = encoded(b"D" * 524288)


@async_test
async def test_photo_replace_delete_and_isolation(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        async def read(path, device):
            return (await env.ok(await env.post(path + "/read", device)))["sealed"]

        store = env.runtime.store
        events = store.scalar("SELECT COUNT(*) FROM events")
        shared = ["/agents", "/agents/atlas", "/agents/atlas/config"]
        before = [await env.ok(await env.get(path)) for path in shared]
        await env.ok(await env.put(PHOTO, {**DEVICE, "sealed": FIRST_IMAGE}))
        assert await read(PHOTO, DEVICE) == FIRST_IMAGE
        assert await read(PHOTO, SECOND) is None
        assert await read(OTHER, DEVICE) is None
        await env.ok(await env.request("DELETE", PHOTO, body=SECOND))
        assert await read(PHOTO, DEVICE) == FIRST_IMAGE
        for path, device in ((PHOTO, SECOND), (OTHER, DEVICE)):
            await env.ok(await env.put(path, {**device, "sealed": FIRST_IMAGE}))
        await env.ok(await env.put(PHOTO, {**DEVICE, "sealed": NEXT_IMAGE}))
        assert await read(PHOTO, DEVICE) == NEXT_IMAGE
        assert [await env.ok(await env.get(path)) for path in shared] == before
        for _ in range(2):
            await env.ok(await env.request("DELETE", PHOTO, body=DEVICE))
        assert await read(PHOTO, DEVICE) is None
        assert await read(PHOTO, SECOND) == FIRST_IMAGE
        assert await read(OTHER, DEVICE) == FIRST_IMAGE
        assert store.scalar("SELECT COUNT(*) FROM events") == events
        assert DEVICE["access"] not in caplog.text and FIRST_IMAGE not in caplog.text


@async_test
async def test_database_error_keeps_private_values_out_of_logs(hermes_home, caplog, monkeypatch):
    async with make_env(hermes_home) as env:
        def fail_write(sql, params):
            raise sqlite3.DatabaseError(DEVICE["access"] + FIRST_IMAGE)

        with monkeypatch.context() as patch:
            patch.setattr(env.runtime.store, "run", fail_write)
            response = await env.put(PHOTO, {**DEVICE, "sealed": FIRST_IMAGE})
        assert response.status_code == 503 and response.json()["error"]["code"] == "db_unavailable"
        assert response.headers["cache-control"] == "no-store"
        for value in (DEVICE["access"], FIRST_IMAGE):
            assert value not in response.text and value not in caplog.text


@async_test
async def test_invalid_requests_keep_photo(hermes_home):
    async with make_env(hermes_home) as env:
        valid = {**DEVICE, "sealed": FIRST_IMAGE}
        await env.ok(await env.put(PHOTO, valid))
        ghost = await env.put("/agents/ghost/photo", valid)
        assert ghost.status_code == 404 and ghost.json()["error"]["code"] == "profile_not_found"
        assert ghost.headers["cache-control"] == "no-store"
        for method, path, body, field in [
            ("POST", PHOTO + "/read", valid, "body"),
            ("DELETE", PHOTO, valid, "body"),
            ("DELETE", PHOTO, {}, "access"),
            ("PUT", PHOTO, [], "body"),
            ("PUT", PHOTO, {**valid, "extra": 1}, "body"),
            ("PUT", PHOTO, DEVICE, "sealed"),
            *(("PUT", PHOTO, {**valid, "access": value}, "access")
              for value in (None, 1, "!", encoded(bytes(31)), encoded(bytes(33)), DEVICE["access"][:-1])),
            *(("PUT", PHOTO, {**valid, "sealed": value}, "sealed")
              for value in (False, "!", "한글", encoded(bytes(28)), encoded(bytes(524289)), FIRST_IMAGE + "=")),
        ]:
            response = await env.request(method, path, body=body)
            assert response.headers["cache-control"] == "no-store"
            assert response.status_code == 400
            assert response.json()["error"]["code"] == "invalid_value"
            assert response.json()["error"]["details"] == {"field": field}
        assert (await env.ok(await env.post(PHOTO + "/read", DEVICE)))["sealed"] == FIRST_IMAGE
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM agent_photos") == 1


@async_test
async def test_body_limit_stops_reading_at_first_excess_chunk(hermes_home):
    async with make_env(hermes_home) as env:
        url = MOUNT_PREFIX + PHOTO
        raw = json.dumps({**DEVICE, "sealed": FIRST_IMAGE}).encode().ljust(720896)
        await env.ok(await env.client.put(url, content=raw))

        async def oversized():
            yield json.dumps({**DEVICE, "sealed": encoded(bytes(32))}).encode().ljust(720896)
            yield b" "
            raise AssertionError("본문 한도를 넘은 뒤에도 읽었다")

        for data in (oversized(), b"", b"{", b"\xff", b"[" * 2000, b'{"access":0,' + raw[1:].rstrip()):
            response = await env.client.put(url, content=data)
            assert response.status_code == 400
            assert response.json()["error"]["details"] == {"field": "body"}
            assert response.headers["cache-control"] == "no-store"
        assert (await env.ok(await env.post(PHOTO + "/read", DEVICE)))["sealed"] == FIRST_IMAGE


@async_test
async def test_existing_v3_reopens_with_only_hash_and_ciphertext(hermes_home):
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        store.run("DROP TABLE agent_photos")
        store.run("INSERT INTO meta(key, value) VALUES ('example', 'kept')")
        assert store.scalar("SELECT MAX(version) FROM schema_version") == 3
    async with make_env(hermes_home) as env:
        await env.ok(await env.put(PHOTO, {**DEVICE, "sealed": FIRST_IMAGE}))
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        assert store.scalar("SELECT MAX(version) FROM schema_version") == 3
        assert store.scalar("SELECT value FROM meta WHERE key = 'example'") == "kept"
        assert dict(store.one("SELECT * FROM agent_photos")) == {
            "profile": "atlas", "access_hash": hashlib.sha256(b"A" * 32).digest(), "sealed": b"B" * 29,
        }
        assert (await env.ok(await env.post(PHOTO + "/read", DEVICE)))["sealed"] == FIRST_IMAGE
