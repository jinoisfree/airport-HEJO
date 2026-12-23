"""T2-1: 말하듯 쓴 검색어 → 풀이 → 찾기. 실제 낱말표와 실제 만들기 코드로 시험용 목록을 만들어 앱이 부르는 두 경로를 그대로 잇는다.

기대값은 구현이 아니라 handoff(docs/changes/skill-catalog/handoff.md 5.2절)와 시험용 목록에서 사람이 고른 스킬이다."""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any

import pytest

from harness import Env, async_test, make_env
from hejo_app import skill_catalog_build as build

SAMPLE = json.loads((Path(__file__).parent / "fixtures" / "skill_catalog_sample.json").read_text(encoding="utf-8"))
# 5.2절 검색어 → (앞 10줄 안에 있어야 하는 스킬, 글자나 낱말 일부만 비슷해서 나오면 안 되는 스킬).
# 낱말이 둘인 검색어는 둘 다 맞는 스킬만 나온다(0건일 때만 넓힌다). "7줄 이상이 그 주제" 기준은 실제 목록으로 재고 search-review.md에 적는다.
QUERIES: dict[str, tuple[set[str], set[str]]] = {
    "유튜브 관련된 스킬": ({"youtube-summary", "youtube-downloader", "channel-stats", "video-notes"}, {"video-trimmer"}),
    "엑셀": ({"excel-report", "csv-to-excel", "spreadsheet-cleaner"}, set()),  # 어간이 같은 `excellent`는 아래 순서 시험이 본다
    "부동산 매물": ({"real-estate-finder", "house-listing"}, {"real-time-chat", "estate-letter"}),
    "주식 분석해주는 스킬": ({"stock-analysis"}, {"stockings-shop"}),
    "여행 일정": ({"travel-planner", "travel-budget", "flight-watch"}, {"graph-traversal"}),
    "요리 추천": ({"recipe-box", "dinner-ideas", "cooking-timer"}, {"cookie-banner"}),
    "카카오톡": ({"kakaotalk-export", "kakaotalk-notify"}, {"chat-export"}),
    "세금": ({"tax-helper", "freelance-tax"}, {"taxonomy-builder"}),
    "이메일 정리": ({"email-triage"}, {"cold-email"}),
    "뉴스": ({"news-brief", "daily-news"}, set()),  # `new`만 있는 줄도 순서 시험이 본다
    "피디에프 합치기": ({"pdf-merge"}, {"branch-merge"}),
    "회의록 요약": ({"meeting-notes"}, {"release-notes"}),
    "이미지 만들기": ({"image-generation", "poster-maker"}, {"password-generation"}),
}


def install_sample(env: Env) -> None:
    rows = [row for raw in SAMPLE["skills"] if (row := build.read_row(raw)) and row[3] != "official"]
    path = env.runtime.service.skill_catalog.path
    path.parent.mkdir(parents=True, exist_ok=True)
    build.build(path, sorted(rows, key=build._order), "sample", SAMPLE["generated_at"])

    def no_ai() -> Any:
        raise AssertionError("낱말표에 있는 검색어로 AI를 불렀다")

    env.runtime.service.skill_words.llm_factory = no_ai


async def find(env: Env, query: str, limit: int = 10) -> dict[str, Any]:
    terms = await env.ok(await env.post("/skills/terms", {"query": query, "generate": True}))
    assert terms["origin"] == "words" and terms["complete"] is True, query
    return await env.ok(await env.post(
        "/skills/catalog", {"groups": terms["groups"], "source": None, "cursor": None, "limit": limit}))


@async_test
async def test_spoken_queries_reach_the_right_skills(tmp_path):
    """REQ-SC-03 AC-02·03. 5.2절 검색어마다 AI 없이 정한 스킬이 앞 10줄 안에 있다."""
    async with make_env(tmp_path) as env:
        install_sample(env)
        wrong = {}
        for query, (wanted, unwanted) in QUERIES.items():
            names = [item["name"] for item in (await find(env, query))["items"]]
            if wanted - set(names) or unwanted & set(names):
                wrong[query] = names
        assert not wrong, json.dumps(wrong, ensure_ascii=False, indent=1)


@async_test
async def test_three_ways_of_saying_it_give_the_same_page(tmp_path):
    """REQ-SC-03 AC-01."""
    async with make_env(tmp_path) as env:
        install_sample(env)
        pages = [await find(env, query, 100) for query in ("유튜브 관련된 스킬", "유튜브", "유튜브 스킬 찾아줘")]
        assert pages[0]["items"] and pages[0] == pages[1] == pages[2]


@async_test
async def test_a_cut_english_word_still_finds_something(tmp_path):
    """9절 03-02: 쓰다 만 `translatio`도 0건이 아니다."""
    async with make_env(tmp_path) as env:
        install_sample(env)
        terms = await env.ok(await env.post("/skills/terms", {"query": "translatio", "generate": False}))
        page = await env.ok(await env.post("/skills/catalog", {"groups": terms["groups"], "source": None, "cursor": None, "limit": 10}))
        assert "translation-desk" in [item["name"] for item in page["items"]]


@pytest.mark.parametrize("query,words", [("뉴스", {"news"}), ("엑셀", {"excel", "xlsx", "spreadsheet"})])
@async_test
async def test_exact_words_come_before_words_that_only_share_a_stem(tmp_path, query, words):
    """9절 03-02: 어간만 같은 줄(`new`·`excellent`)은 그 낱말이 그대로 있는 줄보다 뒤다."""
    async with make_env(tmp_path) as env:
        install_sample(env)
        page = await find(env, query, 100)
        exact = [bool(words & set(re.findall(r"[a-z]+", f"{i['name']} {i['description']}".lower()))) for i in page["items"]]
        assert exact[0] and not exact[-1] and exact == sorted(exact, reverse=True)


@pytest.mark.parametrize("query", ["\"youtube\"", "youtube*", "NEAR(youtube", "name:youtube", "') OR 1=1 --", "\x00youtube", "😀"])
@async_test
async def test_search_syntax_typed_by_the_user_stays_text(tmp_path, query):
    """3.2절: 사용자가 쓴 검색 문법이 풀이를 지나 찾기까지 가도 오류나 전체 목록이 되지 않는다."""
    async with make_env(tmp_path) as env:
        install_sample(env)
        page = await find(env, query, 100)
        everything = await env.ok(await env.post("/skills/catalog", {"groups": [], "source": None, "cursor": None, "limit": 100}))
        assert page["state"] == "ready" and page["total"] < everything["total"]
