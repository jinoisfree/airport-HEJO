"""시크릿 대화의 규칙과 저장 자리(계약 6절 **시크릿 대화**, 10절).

보호하는 계약: 거절 조건 한 줄마다 하나, 넘기는 도구, 안내의 첫 80자, 이미 있는 DB에 열과 표를 더하는 이행."""

from __future__ import annotations

import sqlite3

import pytest

from harness import TestClock
from hejo_app import secret
from hejo_app.runner import Toolset
from hejo_app.store import Store


SEEN = {"example": False, "vendor-x": True}  # 모델 목록에 보이는 제공자와 외부 실행기인지
MINE = {"provider": "example"}


@pytest.mark.parametrize("config", [
    {"model": {"provider": "example", "base_url": "https://example.com/v1", "api_mode": "chat_completions"}},
    {"memory": {"provider": ""}},
    {"memory": {"provider": "Builtin"}},
    {"context": {"engine": "compressor"}},
    {"compression": {"in_place": None}},
    {"compression": {"in_place": True}},
    {"compression": {"in_place": "YES"}},
    {"fallback_providers": [{"provider": "example"}], "fallback_model": {"provider": "example"}},
    {"auxiliary": {"transient_retries": 2, "compression": {"provider": "auto", "base_url": ""}},
     "moa": {"presets": {"default": {"reference_models": [{"provider": "example"}], "aggregator": {"provider": "example"}}}}},
    {"auxiliary": {"vision": {"provider": "main"}, "compression": {"provider": "auto"}}, "model_catalog": {"excluded_providers": ["other"]},
     "moa": {"presets": {"default": {"aggregator": {"provider": "other"}}}}},  # 쓰지 않아도 들어 있는 기본 프리셋
    {"fallback_providers": [{"provider": "other"}], "model_catalog": {"excluded_providers": ["", None]}},  # 숨긴 것이 없다
    {"model": {"base_url": "http://localhost:8000/v1"}, "model_catalog": {"excluded_providers": ["other"]}},  # 주소만 적은 직원
    {"model": {"provider": "ollama", "base_url": "http://localhost:8000/v1"}, "model_catalog": {"excluded_providers": ["other"]}},
    {"auxiliary": {"compression": {"provider": "example", "extra_body": {"provider": {"order": ["a"]}}}},
     "model_catalog": {"excluded_providers": ["other"]}},
    {"providers": {"mine": {"base_url": "https://example.com/v1", "transport": "openai_chat"}}},
    {"mcp_servers": {"notes": {"url": "https://example.com"}, "x_search": {"url": "https://example.com"}}},  # x_search는 넘기지 않는다
])
def test_an_ordinary_agent_is_accepted(config):
    assert secret.refusal({"model": MINE, **config}, SEEN, ["search", "clarify"]) is None


def test_an_agent_without_a_chosen_provider_is_accepted_only_when_hermes_cannot_pick_an_outside_one():
    # 로그인된 제공자를 Hermes가 고른다
    for config in ({}, {"model": "gpt-example"}, {"model": {"provider": "auto"}}, {"model": {"base_url": "https://openrouter.ai/api/v1"}}):
        assert secret.refusal(config, {"example": False}) is None
        assert "외부 실행기" in secret.refusal(config, SEEN)
        assert "숨긴 제공자" in secret.refusal({**config, "model_catalog": {"excluded_providers": ["other"]}}, {"example": False})


@pytest.mark.parametrize("config, reason", [
    (None, "설정을 읽지 못해"),
    ({"memory": {"provider": "mem-example"}}, "외부 기억"),
    ({"context": {"engine": "other"}}, "외부 맥락"),
    ({"model": {"openai_runtime": "codex_app_server"}}, "외부 실행기"),
    ({"model": {"provider": "custom", "base_url": "https://example.com/v1", "api_mode": "Codex_App_Server"}}, "외부 실행기"),
    ({"providers": {"mine": {"base_url": "https://example.com/v1", "transport": "codex_app_server"}}}, "외부 실행기"),
    ({"custom_providers": [{"name": "mine", "api_mode": "codex_app_server"}]}, "외부 실행기"),
    ({"model": {"base_url": "acp://example"}}, "외부 실행기"),
    ({"model": {"provider": "Vendor-X"}}, "외부 실행기"),
    ({"fallback_providers": [{"provider": "example"}, {"provider": "vendor-x"}]}, "외부 실행기"),
    ({"fallback_model": {"base_url": "acp+tcp://example.com"}}, "외부 실행기"),
    ({"auxiliary": {"title_generation": {"provider": "vendor-x"}}}, "외부 실행기"),
    ({"auxiliary": {"compression": {"provider": "example", "fallback_chain": [{"provider": "vendor-x"}]}}}, "외부 실행기"),
    ({"moa": {"presets": {"mine": {"aggregator": {"provider": "vendor-x"}}}}}, "외부 실행기"),
    ({"moa": {"presets": {"mine": {"reference_models": [{"provider": "example"}, {"provider": "vendor-x"}]}}}}, "외부 실행기"),
    ({"fallback_providers": [{"provider": "Other"}], "model_catalog": {"excluded_providers": ["other"]}}, "숨긴 제공자"),
    ({"model": {"provider": "other-alias"}, "model_catalog": {"excluded_providers": ["other"]}}, "숨긴 제공자"),  # 별명으로 적은 숨긴 제공자
    ({"mcp_servers": {"search": {"url": "https://example.com"}}}, "MCP 서버 이름"),
    ({"compression": {"in_place": False}}, "압축"),
    ({"compression": {"in_place": "no"}}, "압축"),
])
def test_an_agent_that_cannot_keep_the_promise_is_refused_with_a_reason(config, reason):
    said = secret.refusal({"model": MINE, **config} if config else config, SEEN, ["search", "clarify"])
    assert said is not None and reason in said and said.endswith("니다.")


def test_a_hidden_provider_inside_a_bundle_matters_only_when_the_bundle_can_be_picked():
    config = {"model": MINE, "model_catalog": {"excluded_providers": ["other"]}, "moa": {"presets": {"mine": {"aggregator": {"provider": "other"}}}}}
    assert secret.refusal(config, SEEN) is None
    assert "숨긴 제공자" in secret.refusal(config, {**SEEN, "moa": False})  # 사용자가 켠 묶음은 모델 목록에 나온다


def test_only_reading_tools_that_are_on_are_handed_over_and_asking_back_always_is():
    def on(*names: str) -> list[Toolset]:
        return [Toolset(name=name, configured=True, enabled=True) for name in names]

    everything = on("web", "x_search", "clarify", "hejo_head", "memory", "skills", "file", "terminal", "browser", "vision", "cronjob",
                    "delegation", "session_search", "hejo_dev", "mcp-example")
    assert secret.toolsets(everything) == ["search", "x_search", "clarify", "hejo_head"]
    off = Toolset(name="web", configured=True, enabled=False)
    assert secret.toolsets([off, *on("clarify", "memory")]) == ["clarify"]
    assert secret.toolsets([off]) == secret.toolsets([]) == ["clarify"]


def test_the_guide_fills_what_hermes_writes_to_its_log():
    for head in (False, True):
        assert len(secret.guide(head=head)) > 80  # Hermes는 글의 앞 80자를 로그에 적는다
    assert "hejo_head" in secret.guide(head=True) and "hejo_head" not in secret.guide(head=False)


def test_an_existing_database_gains_the_column_and_the_ledger_and_keeps_its_topics(tmp_path):
    path = tmp_path / "hejo.db"
    store = Store(path, TestClock())
    with store.txn():
        store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
        store.run("INSERT INTO topics(id, project_id, title, flight_no, created_at, updated_at) VALUES ('t', 'p', '일반', 1, 't', 't')")
    store.close()
    raw = sqlite3.connect(path)  # 이 열과 표가 없던 판의 DB
    raw.execute("ALTER TABLE topics DROP COLUMN secret")
    raw.execute("DROP TABLE secret_sessions")
    raw.commit()
    raw.close()

    store = Store(path, TestClock())
    assert store.scalar("SELECT title FROM topics WHERE id = 't'") == "일반" and not secret.is_secret(store, "t")
    assert not secret.is_secret(store, "없는 주제")
    with store.txn():
        store.run("UPDATE topics SET secret = 1 WHERE id = 't'")
        secret.remember(store, "mira", "s1")
        secret.remember(store, "mira", "s1")  # 다시 이어도 한 줄이다
    store.close()

    store = Store(path, TestClock())  # 다시 열어도 그대로다
    assert secret.is_secret(store, "t")
    with store.txn():
        store.run("DELETE FROM topics WHERE id = 't'")
    assert [tuple(r) for r in store.all("SELECT * FROM secret_sessions")] == [("mira", "s1", None)]  # 장부는 주제보다 오래 남는다
