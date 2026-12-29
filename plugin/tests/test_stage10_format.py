"""10단계 추가 7(갈래 P): 공용 서식 스킬 등록, 첫 전달 서식 안내, `GET·PUT /settings`의 `format_guide`, 스키마 3 안 열 추가 이행.

보호하는 계약: 1.10절 공용 서식 스킬(`hejo_app:format`), 5절 `WorkspaceSettings`, 6절 앱 공통 설정, 9.4절 첫 전달 서식 안내, 10절 `topic_sessions.format_guide_sent_at`.
Hermes 실제 라이브러리로 스킬이 보이는지는 `HEJO_HERMES_AGENT_DIR`이 있을 때만 하위 프로세스(임시 `HERMES_HOME`)로 확인한다.
"""

from __future__ import annotations

import importlib.util
import logging
import os
import re
import sqlite3
import subprocess
import sys
import textwrap
from pathlib import Path

import pytest
import yaml

import home_guard
import hejo_app.store as store_mod
from fake_hermes import Complete, Delta, Raise
from harness import PLUGIN_ROOT, TestClock, async_test, attached, make_env, new_topic, send, without_artifact_guide
from hejo_app.document_guide import GUIDE_TEXT as COMMON
from hejo_app import constants, format_guide
from hejo_app.runner import HermesError
from hejo_app.store import Store
from fake_hermes import FakeHermes
from test_stage10_resume import _customer_topic

SKILL_MD = PLUGIN_ROOT / "hejo_app" / "skills" / "format" / "SKILL.md"
ROOT_INIT = PLUGIN_ROOT / "__init__.py"


def load_root():
    spec = importlib.util.spec_from_file_location("hejo_plugin_root_under_test", ROOT_INIT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class FakeCtx:
    """`hermes_cli.plugins.PluginContext.register_skill(name, path, description="", frontmatter=None)`의 시그니처만 흉내 낸다."""

    def __init__(self) -> None:
        self.skills: list[dict] = []

    def register_skill(self, name, path, description="", frontmatter=None):
        self.skills.append({"name": name, "path": path, "description": description, "frontmatter": frontmatter})


# -- 스킬 등록 ---------------------------------------------------------------------------------------------------
def test_register_gives_the_context_the_format_skill_name_path_and_description():
    ctx = FakeCtx()
    load_root().register(ctx)
    assert len(ctx.skills) == 1
    skill = ctx.skills[0]
    assert skill["name"] == "format"  # 접두 없이(Hermes가 `hejo_app:`을 붙인다). ':'가 들어가면 Hermes가 ValueError
    assert f"hejo_app:{skill['name']}" == constants.FORMAT_SKILL_NAME
    assert Path(skill["path"]).resolve() == SKILL_MD.resolve() and Path(skill["path"]).is_file()
    assert skill["description"].strip() and "HEJO" in skill["description"]


def test_skill_file_has_hermes_frontmatter_and_all_eleven_formats_with_the_prohibition():
    text = SKILL_MD.read_text(encoding="utf-8")
    head = re.match(r"---\n(.*?)\n---\n", text, re.S)
    assert head, "SKILL.md 머리(frontmatter)가 없다"
    meta = yaml.safe_load(head.group(1))
    assert meta["name"] == "format" and meta["description"].strip()
    # 11개 서식의 문법
    for needle in ("# ", "## ", "### ", "**굵게**", "*기울임*", "~~취소선~~", "<u>밑줄</u>", "`내용`", "- 항목", "1. 항목", "> 글", "- [ ]", "- [x]",
                   "| --- |", '<span color="빨강">', "> [!주의]", "[!참고]", "[!완료]", "@직원", "HJ001"):
        assert needle in text, needle
    for color in ("빨강", "주황", "초록", "파랑", "보라"):
        assert color in text
    assert "```" in text  # 코드 블록
    # 쓰는 때
    for rule in ("첫 줄은 `#` 제목 한 줄", "묶음", "인라인 코드", "고객이 한 말이나 원문", "기한", "위험", "3열 이상", "주의", "완료", "한 답에 3곳 이하"):
        assert rule in text, rule
    # 금지
    for banned in ("고객에게 보내는 글", "외부 전송 도구의 인자", "톡톡", "인스타그램", "메일", "슬랙", "파일에 쓰는 내용", "HEJO 채팅 답에만"):
        assert banned in text, banned
    assert text.count("```") % 2 == 0  # 열린 코드 블록이 없다
    for private in ("/Users/", "/home/", "@example", "sk-"):
        assert private not in text


def test_installed_copy_carries_the_skill_file_and_register_points_at_it(tmp_path):
    """3단계 설치(폴더 복사)를 흉내 낸 사본에서도 `register(ctx)`가 넘기는 경로에 SKILL.md가 있다(시험·가상환경만 빠진다)."""
    from test_plugin_layout import install_copy

    installed = install_copy(tmp_path)
    spec = importlib.util.spec_from_file_location("hejo_installed_root", installed / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    ctx = FakeCtx()
    module.register(ctx)
    path = Path(ctx.skills[0]["path"]).resolve()
    assert path.is_file() and installed.resolve() in path.parents
    assert path.read_text(encoding="utf-8") == SKILL_MD.read_text(encoding="utf-8")


@pytest.mark.parametrize("failure", [ValueError("Plugin skill 'hejo_app:format' is already registered"), FileNotFoundError("SKILL.md"),
                                     RuntimeError("boom"), AttributeError("register_skill")])
def test_registration_failure_only_warns_and_keeps_the_plugin_starting(failure, caplog):
    class Broken:
        def register_skill(self, *args, **kwargs):
            raise failure

    with caplog.at_level(logging.WARNING):
        assert load_root().register(Broken()) is None  # 예외가 새지 않는다
    assert any(r.levelno == logging.WARNING and "서식 스킬" in r.getMessage() for r in caplog.records)
    assert load_root().register(object()) is None  # `register_skill`이 아예 없는 구버전 ctx도 마찬가지


# -- 첫 전달 서식 안내 ---------------------------------------------------------------------------------------------
def test_guide_text_fits_the_contract_limits():
    lines = format_guide.GUIDE_TEXT.splitlines()
    assert lines[0].startswith(constants.FORMAT_GUIDE_MARKER) and len(lines) + 1 <= constants.FORMAT_GUIDE_MAX_LINES == 8  # 스킬 줄까지
    # 계약 9.4절 3항: (a) 서식 요약, (b) 스킬 이름과 '안 보이면 요약만'(그 스킬이 있는 직원에게만), (c) 같은 줄의 금지 문장
    for item in ("제목", "굵게", "인라인 코드", "목록", "인용", "표", "코드 블록", "글자 색", "안내 상자"):
        assert item in format_guide.GUIDE_TEXT, item
    assert "skill_view" not in format_guide.GUIDE_TEXT and "\n" not in format_guide.SKILL_LINE
    assert f"skill_view('{constants.FORMAT_SKILL_NAME}')" in format_guide.SKILL_LINE and "안 보이면 이 요약만 따릅니다" in format_guide.SKILL_LINE
    assert any("고객에게 보내는 글" in line and "쓰지 않" in line and "외부 전송" in line and "파일" in line for line in lines)


def runs(fake, profile):
    return [without_artifact_guide(c["context_block"]) for c in fake.calls_of("run_turn") if c["profile"] == profile]


def sent_at(env, tid, profile):
    return env.runtime.store.scalar("SELECT format_guide_sent_at FROM topic_sessions WHERE topic_id = ? AND profile = ?", (tid, profile))


@async_test
async def test_guide_is_attached_to_the_first_delivery_only_and_marked(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        assert sent_at(env, tid, "mira") is None
        await send(env, tid, "첫 번째", ["mira"])
        await env.idle()
        await send(env, tid, "두 번째", ["mira"])
        await env.idle()
        await send(env, tid, "세 번째", ["mira"])
        await env.idle()
        first, second, third = runs(fake, "mira")
        assert first == format_guide.GUIDE_TEXT + "\n\n" + COMMON  # 다른 발화가 없으면 안내만
        assert second == third == COMMON  # 같은 세션에는 한 번만
        assert sent_at(env, tid, "mira") == "2026-01-01T00:00:00Z"
        # 직원마다 (주제, 직원) 세션이 따로라 처음 불린 직원에게는 따로 한 번 붙는다
        await send(env, tid, "아틀라스도", ["atlas"])
        await env.idle()
        assert runs(fake, "atlas") == [format_guide.GUIDE_TEXT + "\n\n" + attached(runs(fake, "atlas")[0])]
        # 사용자 본문은 그대로
        assert [c["text"] for c in fake.calls_of("run_turn") if c["profile"] == "mira"] == ["첫 번째", "두 번째", "세 번째"]


@async_test
async def test_skill_line_goes_only_to_agents_that_have_the_full_plugin_copy(hermes_home, tmp_path, monkeypatch):
    """스킬을 등록하지 않는 얇은 사본(`.installed-commit` 없음)이나 플러그인이 없는 직원에게는 부를 수 없는 스킬을 안내하지 않는다."""
    monkeypatch.setattr(format_guide, "profile_home", lambda profile: tmp_path / profile)
    for profile in ("mira", "atlas"):
        (tmp_path / profile / "plugins" / "hejo_app").mkdir(parents=True)
    (tmp_path / "mira" / "plugins" / "hejo_app" / ".installed-commit").write_text("0" * 40)
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas", "nova"))
        await send(env, tid, "안녕", ["mira", "atlas", "nova"])
        await env.idle()
        assert runs(fake, "mira")[0].startswith(f"{format_guide.GUIDE_TEXT}\n{format_guide.SKILL_LINE}\n\n")
        for profile in ("atlas", "nova"):
            assert runs(fake, profile)[0].startswith(f"{format_guide.GUIDE_TEXT}\n\n") and "skill_view" not in runs(fake, profile)[0]


@async_test
async def test_guide_goes_before_the_attached_context_block(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        fake.script("atlas", Delta("아틀라스의 구현"), Complete())
        await send(env, tid, "먼저 해줘", ["atlas"])
        await env.idle()
        await send(env, tid, "미라가 정리해줘", ["mira"])
        await env.idle()
        (block,) = runs(fake, "mira")
        assert block.startswith(format_guide.GUIDE_TEXT + "\n\n")
        assert block.endswith("atlas: 아틀라스의 구현")
        assert attached(block) == COMMON + "\n\n사용자: 먼저 해줘\natlas: 아틀라스의 구현"  # 맥락 붙이기 규칙(9.3절)은 그대로


@async_test
async def test_guide_is_attached_again_after_compression_but_not_when_nothing_was_compressed(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await env.idle()
        await send(env, tid, "둘", ["mira"])
        await env.idle()
        assert runs(fake, "mira") == [format_guide.GUIDE_TEXT + "\n\n" + COMMON, COMMON]

        fake.compress_result = None  # Hermes가 압축하지 않았다 → 표시를 지우지 않는다
        assert (await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {})))["compressed"] is False
        assert sent_at(env, tid, "mira") is not None
        await send(env, tid, "셋", ["mira"])
        await env.idle()
        assert runs(fake, "mira")[-1] == COMMON

        fake.compress_result = {"used": 100, "limit": 200000}
        assert (await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {})))["compressed"] is True
        assert sent_at(env, tid, "mira") is None  # 압축했으니 표시가 지워진다
        await send(env, tid, "넷", ["mira"])
        await env.idle()
        await send(env, tid, "다섯", ["mira"])
        await env.idle()
        assert runs(fake, "mira")[-2:] == [format_guide.GUIDE_TEXT + "\n\n" + COMMON, COMMON]  # 압축 뒤 첫 전달에만 다시
        assert sent_at(env, tid, "mira") is not None


@async_test
async def test_guide_is_attached_again_when_the_agent_gets_a_new_hermes_session(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await env.idle()
        # 세션 연결이 사라진 경우(계약 9.4절 6항 b, [가정]): 새 Hermes 세션을 열면 그 기록에는 안내가 없으므로 표시를 지우고 다시 붙인다
        env.runtime.store.run("UPDATE topic_sessions SET hermes_session_id = NULL WHERE topic_id = ?", (tid,))
        await send(env, tid, "둘", ["mira"])
        await env.idle()
        assert runs(fake, "mira") == [format_guide.GUIDE_TEXT + "\n\n" + COMMON] * 2


@async_test
async def test_other_agents_compression_does_not_reset_this_agents_mark(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        await send(env, tid, "a", ["mira", "atlas"])
        await env.idle()
        await env.ok(await env.post(f"/topics/{tid}/agents/atlas/compress", {}))
        assert sent_at(env, tid, "atlas") is None and sent_at(env, tid, "mira") is not None


@async_test
async def test_guide_off_attaches_nothing_and_turning_it_on_applies_from_the_next_first_delivery(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        await env.ok(await env.put("/settings", {"format_guide": False}))
        _, tid = await new_topic(env, ("mira", "atlas"))
        await send(env, tid, "하나", ["mira"])
        await env.idle()
        assert runs(fake, "mira") == [COMMON] and sent_at(env, tid, "mira") is None  # 안 붙였으니 표시도 안 한다
        await env.ok(await env.put("/settings", {"format_guide": True}))
        await send(env, tid, "둘", ["mira"])
        await env.idle()
        await send(env, tid, "셋", ["mira"])
        await env.idle()
        assert runs(fake, "mira") == [COMMON, format_guide.GUIDE_TEXT + "\n\n" + COMMON, COMMON]
        # 이미 붙인 세션은 나중에 꺼도 되돌리지 않고, 새로 불리는 직원부터 안 붙는다
        await env.ok(await env.put("/settings", {"format_guide": False}))
        await send(env, tid, "아틀라스", ["atlas"])
        await env.idle()
        (first_atlas,) = runs(fake, "atlas")
        assert constants.FORMAT_GUIDE_MARKER not in (first_atlas or "")  # 맥락 붙이기만 있을 수 있고 서식 안내는 없다


@async_test
async def test_guide_is_marked_once_hermes_took_the_turn_even_if_the_turn_then_fails(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Raise(HermesError("중간에 실패")))
        await send(env, tid, "실패할 턴", ["mira"])
        await env.idle()
        assert runs(fake, "mira") == [format_guide.GUIDE_TEXT + "\n\n" + COMMON] and sent_at(env, tid, "mira") is not None  # 이미 Hermes 세션에 들어갔다


@async_test
async def test_guide_is_never_attached_to_customer_channel_topics(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        env.fake.script("mira", Delta("답장을 보냈어요."), Complete())
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "한 번 더"}), 201)
        await env.idle()
        first, second = [c["context_block"] for c in env.fake.calls_of("run_turn")]
        assert first is None and second is None  # 버튼 글자 앞에 아무것도 붙지 않는다
        assert sent_at(env, tid, "mira") is None  # 붙이지 않았으니 표시도 바꾸지 않는다
        assert [c["text"] for c in env.fake.calls_of("run_turn")] == ["승인", "한 번 더"]


@async_test
async def test_guide_is_not_stored_in_messages_or_shown_to_the_app(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "안녕", ["mira"])
        await env.idle()
        dump = await env.ok(await env.get(f"/topics/{tid}/messages"))
        assert format_guide.GUIDE_TEXT not in str(dump) and constants.FORMAT_GUIDE_MARKER not in str(dump)


# -- GET·PUT /settings ---------------------------------------------------------------------------------------------
@async_test
async def test_settings_format_guide_default_true_and_partial_put_both_ways(hermes_home):
    async with make_env(hermes_home) as env:
        default = await env.ok(await env.get("/settings"))
        assert list(default) == ["workspace_root", "format_guide"] and default["format_guide"] is True
        assert env.runtime.store.one("SELECT 1 FROM meta WHERE key = 'format_guide'") is None  # 읽기만으로는 저장하지 않는다
        off = await env.ok(await env.put("/settings", {"format_guide": False}))
        assert off == {"workspace_root": default["workspace_root"], "format_guide": False}  # 안 보낸 workspace_root는 그대로
        assert env.runtime.store.scalar("SELECT value FROM meta WHERE key = 'format_guide'") == "0"
        assert await env.ok(await env.get("/settings")) == off
        assert not Path(default["workspace_root"]).exists()  # 폴더 없이 켜고 끄기만으로는 만들지 않는다
        moved = await env.ok(await env.put("/settings", {"workspace_root": "~/Work2"}))
        assert moved["format_guide"] is False and moved["workspace_root"].endswith("Work2")  # workspace_root만 보내도 안내 설정은 그대로
        both = await env.ok(await env.put("/settings", {"workspace_root": "~/Work3", "format_guide": True}))
        assert both["format_guide"] is True and both["workspace_root"].endswith("Work3")
        assert env.runtime.store.scalar("SELECT value FROM meta WHERE key = 'format_guide'") == "1"


@async_test
async def test_settings_format_guide_persists_across_restart(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/settings", {"format_guide": False}))
    async with make_env(hermes_home) as env:
        assert (await env.ok(await env.get("/settings")))["format_guide"] is False


@async_test
async def test_settings_format_guide_validation_saves_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        for bad in ("no", "true", 0, 1, None, [], {}):
            response = await env.put("/settings", {"format_guide": bad})
            assert response.status_code == 400, bad
            error = response.json()["error"]
            assert error["code"] == "invalid_value" and error["details"] == {"field": "format_guide"}, bad
        # 한쪽이 실패하면 다른 쪽도 저장·생성하지 않는다
        mixed = await env.put("/settings", {"workspace_root": "~/Never", "format_guide": "no"})
        assert mixed.status_code == 400 and not (Path(os.path.expanduser("~")) / "Never").exists()
        outside = await env.put("/settings", {"workspace_root": "/", "format_guide": False})
        assert outside.status_code == 400 and outside.json()["error"]["code"] == "invalid_workspace"
        assert env.runtime.store.one("SELECT 1 FROM meta WHERE key = 'format_guide'") is None
        assert (await env.ok(await env.get("/settings")))["format_guide"] is True
        for body in ({}, {"extra": 1}, {"format_guide": True, "extra": 1}, [True]):
            response = await env.put("/settings", body)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", body


# -- 스키마 3 안 열 추가 이행 ---------------------------------------------------------------------------------------
def _make_v3_database_without_the_column(path: Path) -> None:
    """번호 3인데 `format_guide_sent_at` 열이 없는 DB(10단계 보완 직후의 모양)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = sqlite3.connect(path)
    for version, sql in store_mod.MIGRATIONS:
        for statement in [s.strip() for s in sql.split(";") if s.strip()]:
            raw.execute(statement)
        raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (?, 't')", (version,))
    raw.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', 'beef0003')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('ord', '0')")
    raw.execute("INSERT INTO projects(id, name, lead_profile, next_flight_no, workspace_path, created_at, updated_at) "
                "VALUES ('proj_v3', '3판', 'mira', 2, '/tmp/ws', 't', 't')")
    raw.execute("INSERT INTO project_members(project_id, profile, display_name, role, joined_at) VALUES ('proj_v3', 'mira', 'Mira', 'writer', 't')")
    raw.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('topic_v3', 'proj_v3', 1, '주제', 't', 't')")
    raw.execute("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) VALUES ('tsess_v3', 'topic_v3', 'mira', 'hs_v3', 't')")
    raw.commit()
    assert "format_guide_sent_at" not in {r[1] for r in raw.execute("PRAGMA table_info(topic_sessions)")}
    raw.close()


def test_schema_3_database_without_the_column_gets_it_without_a_new_version(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    _make_v3_database_without_the_column(path)
    store = Store(path, TestClock())
    assert store.schema_version == 4 == store_mod.SCHEMA_VERSION
    assert sorted(r["version"] for r in store.all("SELECT version FROM schema_version")) == [1, 2, 3, 4]  # 번호는 올리지 않는다
    assert "format_guide_sent_at" in {r["name"] for r in store.all("PRAGMA table_info(topic_sessions)")}
    row = store.one("SELECT * FROM topic_sessions WHERE id = 'tsess_v3'")
    assert row["format_guide_sent_at"] is None and row["hermes_session_id"] == "hs_v3"  # 기존 행은 보존, 표시는 NULL(미전송)
    assert store.epoch == "beef0003"
    store.conn.close()
    again = Store(path, TestClock())  # 두 번째 시작은 아무것도 바꾸지 않는다
    assert again.scalar("SELECT COUNT(*) FROM schema_version") == 4
    again.conn.close()


def test_fresh_database_has_the_column_and_it_defaults_to_null(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    assert "format_guide_sent_at" in {r["name"] for r in store.all("PRAGMA table_info(topic_sessions)")}
    assert store.scalar("SELECT COUNT(*) FROM schema_version") == 4
    store.conn.close()


@async_test
async def test_migrated_session_gets_the_guide_once_on_its_next_delivery(tmp_path):
    home = tmp_path / "h"
    from hejo_app.runtime import db_path_for

    _make_v3_database_without_the_column(db_path_for(home))
    fake = FakeHermes.with_team()
    async with make_env(home, fake=fake) as env:
        await send(env, "topic_v3", "이어서", ["mira"])
        await env.idle()
        await send(env, "topic_v3", "한 번 더", ["mira"])
        await env.idle()
        assert runs(fake, "mira") == [format_guide.GUIDE_TEXT + "\n\n" + COMMON, COMMON]


# -- 실제 Hermes 라이브러리: 임시 HERMES_HOME에 설치하고 skill_view가 찾는지 ---------------------------------------------
PROBE = textwrap.dedent(
    """
    import json, sys
    try:
        from hermes_cli.plugins import discover_plugins, get_plugin_manager
        from tools.skills_tool import skill_view, skills_list
    except ImportError as exc:
        print("IMPORT_FAILED", exc); sys.exit(3)
    discover_plugins()
    pm = get_plugin_manager()
    found = pm.find_plugin_skill("hejo_app:format")
    viewed = json.loads(skill_view("hejo_app:format"))
    listed = [s["name"] for s in json.loads(skills_list())["skills"]]
    print(json.dumps({"found": str(found) if found else None, "success": viewed.get("success"), "name": viewed.get("name"),
                      "content": viewed.get("content", ""), "listed": listed, "error": viewed.get("error")}))
    """
)


def _probe(agent_dir: str, hermes_home: Path, home: Path) -> dict | None:
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(home), "HERMES_HOME": str(hermes_home), "PYTHONDONTWRITEBYTECODE": "1",
           "PYTHONPATH": agent_dir, "PYTHONIOENCODING": "utf-8"}
    done = subprocess.run([sys.executable, "-c", PROBE], env=env, capture_output=True, text=True, timeout=120, cwd=str(home))
    if done.returncode == 3:
        return None
    assert done.returncode == 0, done.stderr[-2000:]
    return __import__("json").loads(done.stdout.strip().splitlines()[-1])


def _agent_dir() -> str:
    agent = os.environ.get("HEJO_HERMES_AGENT_DIR", "")
    if not agent:
        pytest.skip("HEJO_HERMES_AGENT_DIR가 없어 실제 Hermes 스킬 조회 시험을 건너뜁니다")
    home_guard.allow_read_only(agent)  # 읽기만 허용(쓰기는 그대로 막힌다). 존재 확인(stat)도 읽기라 먼저 등록한다
    if not Path(agent).is_dir():
        pytest.skip("Hermes 소스 폴더가 없어 건너뜁니다")
    return agent


def _install(hermes_home: Path, *, enabled: bool) -> None:
    target = hermes_home / "plugins" / "hejo_app"
    ignore = __import__("shutil").ignore_patterns(".venv", "__pycache__", ".pytest_cache", "tests", "uv.lock")
    __import__("shutil").copytree(PLUGIN_ROOT, target, ignore=ignore)
    if enabled:
        (hermes_home / "config.yaml").write_text("plugins:\n  enabled:\n    - hejo_app\n", encoding="utf-8")


def test_real_hermes_finds_and_serves_the_installed_format_skill(tmp_path, hermes_home):
    agent = _agent_dir()
    home = tmp_path / "home"
    _install(hermes_home, enabled=True)
    result = _probe(agent, hermes_home, home)
    if result is None:
        pytest.skip("Hermes 의존 패키지(ruamel.yaml 등)가 없어 건너뜁니다(`uv run --with ruamel.yaml --with pyyaml`)")
    assert result["found"] and result["found"].endswith("hejo_app/skills/format/SKILL.md")
    assert result["success"] is True and result["name"] == "hejo_app:format" and "11개 서식" in result["content"]
    assert "hejo_app:format" in result["listed"]
    skills_dir = hermes_home / "skills"  # Hermes가 빈 폴더를 만들 수는 있다. 우리 스킬이 복사돼 있으면 안 된다
    assert not (skills_dir.exists() and any("hejo" in p.name or p.name == "format" for p in skills_dir.rglob("*")))


def test_real_hermes_does_not_see_the_skill_when_the_plugin_is_not_enabled(tmp_path, hermes_home):
    """플러그인은 `plugins.enabled`에 올라 있어야 로드된다(표준 플러그인은 켜기 전까지 꺼짐) → 설치 단계에서 켜야 한다."""
    agent = _agent_dir()
    _install(hermes_home, enabled=False)
    result = _probe(agent, hermes_home, tmp_path / "home")
    if result is None:
        pytest.skip("Hermes 의존 패키지가 없어 건너뜁니다")
    assert result["found"] is None and result["success"] is False
