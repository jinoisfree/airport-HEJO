"""직원 사진(계약 5절 `AgentSummary.avatar_version`, 6절 직원 사진, 12절 `avatar_not_found`).

사진은 사장의 개인 데이터라 시험은 임시 `HERMES_HOME` 아래에 작은 가짜 PNG를 만든다. 경로·판정은 실제 어댑터의 파일 읽기
(`HermesAdminAdapter.avatar_version`·`read_avatar`)를 그대로 거치고, 나머지 Hermes 호출은 `FakeHermes`가 맡는다.
"""

from __future__ import annotations

import logging
import os
import re
import sqlite3
from pathlib import Path

import pytest

from fake_hermes import FakeHermes
from harness import MOUNT_PREFIX, async_test, make_env
from hejo_app.constants import AVATAR_MAX_BYTES
from hejo_app.hermes_admin import HermesAdminAdapter
from hejo_app.hermes_gateway import GatewayPool

PNG = b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR" + bytes(17)
OTHER_PNG = b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR" + bytes(16) + b"\x01"  # 같은 크기, 다른 내용


class FileAvatarHermes(FakeHermes):
    """사진만 실제 어댑터의 파일 읽기로 답하는 가짜 Hermes(홈은 conftest가 정한 임시 `HERMES_HOME`)."""

    def __init__(self) -> None:
        super().__init__()
        self._real = HermesAdminAdapter(GatewayPool())

    def avatar_version(self, profile: str) -> str | None:
        return self._real.avatar_version(profile)

    def read_avatar(self, profile: str) -> bytes | None:
        self._record("read_avatar", profile=profile)
        return self._real.read_avatar(profile)


def team() -> FileAvatarHermes:
    fake = FileAvatarHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    return fake


def assets(hermes_home: Path, profile: str = "atlas") -> Path:
    folder = hermes_home if profile == "default" else hermes_home / "profiles" / profile
    path = folder / "assets"
    path.mkdir(parents=True, exist_ok=True)
    return path


def put_avatar(hermes_home: Path, data: bytes, profile: str = "atlas") -> Path:
    path = assets(hermes_home, profile) / "avatar.png"
    path.write_bytes(data)
    return path


async def versions(env) -> dict[str, str | None]:
    data = await env.ok(await env.get("/agents"))
    for item in data["items"]:
        assert set(item) == {"profile", "display_name", "role", "avatar_version"}
    return {i["profile"]: i["avatar_version"] for i in data["items"]}


def assert_no_avatar(response, profile: str = "atlas") -> None:
    assert response.status_code == 404, response.text
    assert response.json() == {"error": {"code": "avatar_not_found", "message": "이 직원의 사진이 없습니다.", "details": {"profile": profile}}}


# -- 직원 목록의 avatar_version ----------------------------------------------------------------------------------------
@async_test
async def test_agents_list_has_null_without_picture_and_an_opaque_string_with_one(hermes_home):
    put_avatar(hermes_home, PNG)
    async with make_env(hermes_home, fake=team()) as env:
        got = await versions(env)
        assert got["mira"] is None and got["nova"] is None
        assert isinstance(got["atlas"], str) and re.fullmatch(r"[0-9a-f]{16}", got["atlas"])
        assert "avatar" not in got["atlas"] and str(hermes_home) not in got["atlas"]


@async_test
async def test_avatar_version_is_stable_and_changes_when_the_file_changes(hermes_home):
    path = put_avatar(hermes_home, PNG)
    os.utime(path, ns=(1_700_000_000_000_000_000, 1_700_000_000_000_000_000))
    async with make_env(hermes_home, fake=team()) as env:
        first = (await versions(env))["atlas"]
        assert (await versions(env))["atlas"] == first  # 그대로면 같다
        await env.get("/agents/atlas/avatar")
        assert (await versions(env))["atlas"] == first  # 읽어도 바뀌지 않는다

        path.write_bytes(PNG + b"\x00")  # 크기가 바뀜
        os.utime(path, ns=(1_700_000_000_000_000_000, 1_700_000_000_000_000_000))
        grown = (await versions(env))["atlas"]
        assert grown != first

        path.write_bytes(OTHER_PNG)  # 크기는 처음과 같고 수정 시각이 바뀜
        os.utime(path, ns=(1_700_000_001_000_000_000, 1_700_000_001_000_000_000))
        touched = (await versions(env))["atlas"]
        assert touched not in (first, grown)

        path.write_bytes(PNG)  # 처음과 같은 크기·같은 수정 시각으로 되돌림
        os.utime(path, ns=(1_700_000_000_000_000_000, 1_700_000_000_000_000_000))
        assert (await versions(env))["atlas"] == first


# -- GET /agents/{agent_profile}/avatar ------------------------------------------------------------------------------------
@async_test
async def test_avatar_route_returns_the_exact_bytes_as_png_with_no_store(hermes_home):
    put_avatar(hermes_home, PNG)
    async with make_env(hermes_home, fake=team()) as env:
        response = await env.get("/agents/atlas/avatar")
        assert response.status_code == 200
        assert response.content == PNG
        assert response.headers["content-type"] == "image/png"
        assert response.headers["cache-control"] == "private, no-store"


@async_test
async def test_avatar_at_the_size_limit_is_served(hermes_home):
    data = PNG + bytes(AVATAR_MAX_BYTES - len(PNG))
    put_avatar(hermes_home, data)
    async with make_env(hermes_home, fake=team()) as env:
        response = await env.get("/agents/atlas/avatar")
        assert response.status_code == 200 and response.content == data
        assert (await versions(env))["atlas"] is not None


@async_test
async def test_unknown_profile_is_404_profile_not_found(hermes_home):
    async with make_env(hermes_home, fake=team()) as env:
        response = await env.get("/agents/ghost/avatar")
        assert response.status_code == 404
        assert response.json()["error"]["code"] == "profile_not_found"
        assert response.json()["error"]["details"] == {"profiles": ["ghost"]}
        assert env.fake.calls_of("read_avatar") == []  # 프로필 확인이 먼저다


@async_test
async def test_hermes_unavailable_is_503_before_reading(hermes_home):
    put_avatar(hermes_home, PNG)
    async with make_env(hermes_home, fake=team()) as env:
        env.fake.unavailable = True
        response = await env.get("/agents/atlas/avatar")
        assert response.status_code == 503 and response.json()["error"]["code"] == "hermes_unavailable"


def _no_file(home: Path) -> None:
    assets(home)


def _empty(home: Path) -> None:
    put_avatar(home, b"")


def _too_large(home: Path) -> None:
    put_avatar(home, PNG + bytes(AVATAR_MAX_BYTES + 1 - len(PNG)))


def _not_png(home: Path) -> None:
    put_avatar(home, b"GIF89a" + bytes(32))


def _short_signature(home: Path) -> None:
    put_avatar(home, PNG[:5])


def _symlink_outside_assets(home: Path) -> None:
    outside = home / "profiles" / "atlas" / "outside.png"  # 같은 프로필 안이지만 assets 밖
    assets(home)
    outside.write_bytes(PNG)
    (assets(home) / "avatar.png").symlink_to(outside)


def _symlink_to_other_profile(home: Path) -> None:
    other = put_avatar(home, PNG, profile="mira")
    (assets(home) / "avatar.png").symlink_to(other)


def _dangling_symlink(home: Path) -> None:
    (assets(home) / "avatar.png").symlink_to(assets(home) / "missing.png")


def _directory(home: Path) -> None:
    (assets(home) / "avatar.png").mkdir()


def _fifo(home: Path) -> None:
    os.mkfifo(assets(home) / "avatar.png")


def _unreadable(home: Path) -> None:
    put_avatar(home, PNG).chmod(0)


NO_PICTURE_CASES = {
    "no_file": _no_file,
    "empty": _empty,
    "over_limit": _too_large,
    "not_png": _not_png,
    "short_signature": _short_signature,
    "symlink_outside_assets": _symlink_outside_assets,
    "symlink_to_other_profile": _symlink_to_other_profile,
    "dangling_symlink": _dangling_symlink,
    "directory": _directory,
    "fifo": _fifo,
    "unreadable": _unreadable,
}


@pytest.mark.parametrize("case", sorted(NO_PICTURE_CASES))
@async_test
async def test_anything_but_a_readable_picture_is_no_picture_never_500(hermes_home, case):
    if case == "unreadable" and os.geteuid() == 0:
        pytest.skip("root는 권한 0 파일도 읽는다")
    NO_PICTURE_CASES[case](hermes_home)
    async with make_env(hermes_home, fake=team()) as env:
        assert (await versions(env))["atlas"] is None
        assert_no_avatar(await env.get("/agents/atlas/avatar"))


@async_test
async def test_symlink_inside_the_assets_folder_is_a_picture(hermes_home):
    real = assets(hermes_home) / "portrait.png"
    real.write_bytes(PNG)
    (assets(hermes_home) / "avatar.png").symlink_to(real)
    async with make_env(hermes_home, fake=team()) as env:
        assert (await versions(env))["atlas"] is not None
        assert (await env.get("/agents/atlas/avatar")).content == PNG


@async_test
async def test_default_profile_reads_the_hermes_home_assets_folder(hermes_home):
    put_avatar(hermes_home, PNG, profile="default")
    (hermes_home / "profiles" / "default" / "assets").mkdir(parents=True)
    (hermes_home / "profiles" / "default" / "assets" / "avatar.png").write_bytes(OTHER_PNG)  # 이 자리는 default의 홈이 아니다
    fake = team()
    fake.add_profile("default", "Default")
    async with make_env(hermes_home, fake=fake) as env:
        assert (await versions(env))["default"] is not None
        response = await env.get("/agents/default/avatar")
        assert response.status_code == 200 and response.content == PNG


def test_adapter_rejects_profile_names_that_could_leave_the_profiles_folder(hermes_home):
    put_avatar(hermes_home, PNG)
    (hermes_home / "assets").mkdir()
    (hermes_home / "assets" / "avatar.png").write_bytes(PNG)
    adapter = HermesAdminAdapter(GatewayPool())
    assert adapter.read_avatar("atlas") == PNG
    for name in ("..", "../atlas", "atlas/..", "", ".hidden", "Atlas"):
        assert adapter.read_avatar(name) is None and adapter.avatar_version(name) is None


def test_adapter_without_a_known_hermes_home_has_no_picture(hermes_home, monkeypatch):
    put_avatar(hermes_home, PNG)
    monkeypatch.delenv("HERMES_HOME")
    adapter = HermesAdminAdapter(GatewayPool())
    assert adapter.read_avatar("atlas") is None and adapter.avatar_version("atlas") is None


# -- 인증 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_avatar_route_sits_behind_the_same_hermes_authentication(hermes_home):
    """인증은 Hermes 본체가 앞단에서 한다(계약 1.2절). 플러그인 라우터에 따로 만든 인증은 없고, Hermes처럼 쿠키를 요구하는
    미들웨어를 앞에 두면 쿠키 없는 요청은 플러그인에 닿지 않는다."""
    import httpx
    from fastapi import Request
    from fastapi.responses import JSONResponse

    from hejo_app.api import router

    avatar_routes = [r for r in router.routes if getattr(r, "path", "") == "/agents/{agent_profile}/avatar"]
    assert len(avatar_routes) == 1 and not avatar_routes[0].dependencies and router.dependencies == []

    put_avatar(hermes_home, PNG)
    async with make_env(hermes_home, fake=team()) as env:
        @env.app.middleware("http")
        async def gate(request: Request, call_next):  # Hermes 루프백 모드처럼: /api/ 아래는 세션 쿠키가 있어야 한다
            if request.url.path.startswith("/api/") and request.cookies.get("hermes_session_at") != "tok_example_1":
                return JSONResponse({"detail": "Unauthorized"}, status_code=401)
            return await call_next(request)

        transport = httpx.ASGITransport(app=env.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:9119") as client:
            denied = await client.get(f"{MOUNT_PREFIX}/agents/atlas/avatar")
            assert denied.status_code == 401 and denied.content != PNG
            assert env.fake.calls_of("read_avatar") == []
            allowed = await client.get(f"{MOUNT_PREFIX}/agents/atlas/avatar", headers={"Cookie": "hermes_session_at=tok_example_1"})
            assert allowed.status_code == 200 and allowed.content == PNG


# -- 아무것도 쓰지 않고, 로그에 경로·바이트가 없다 -------------------------------------------------------------------------
def _files(root: Path) -> dict[str, tuple[int, int]]:
    return {str(p): (p.lstat().st_size, p.lstat().st_mtime_ns) for p in root.rglob("*")
            if not p.name.endswith(("-shm", "-wal"))}  # SQLite 읽기 표시는 읽기만으로도 바뀐다


def _row_counts(db: Path) -> dict[str, int]:
    conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        tables = [r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")]
        return {t: conn.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0] for t in tables}
    finally:
        conn.close()


@async_test
async def test_reading_pictures_writes_nothing_and_logs_neither_path_nor_bytes(hermes_home, caplog):
    secret = PNG + b"HEJO-AVATAR-MARKER"
    path = put_avatar(hermes_home, secret)
    put_avatar(hermes_home, b"GIF89a-not-a-png", profile="mira")
    _symlink_outside = hermes_home / "profiles" / "nova" / "outside.png"
    assets(hermes_home, "nova")
    _symlink_outside.write_bytes(secret)
    (assets(hermes_home, "nova") / "avatar.png").symlink_to(_symlink_outside)
    caplog.set_level(logging.DEBUG)
    async with make_env(hermes_home, fake=team()) as env:
        db = hermes_home / "hejo_app" / "hejo.db"
        files_before, rows_before = _files(hermes_home), _row_counts(db)
        await versions(env)
        assert (await env.get("/agents/atlas/avatar")).content == secret
        for profile in ("mira", "nova", "ghost"):
            assert (await env.get(f"/agents/{profile}/avatar")).status_code == 404
        assert _files(hermes_home) == files_before  # 새 파일도, 바뀐 파일도 없다
        assert _row_counts(db) == rows_before
        assert path.read_bytes() == secret
    text = caplog.text + "".join(str(r.args) for r in caplog.records)
    for needle in (str(hermes_home), os.path.realpath(hermes_home), "avatar.png", "assets", "HEJO-AVATAR-MARKER", "IHDR", "GIF89a"):
        assert needle not in text
