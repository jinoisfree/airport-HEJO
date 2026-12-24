"""T2(스킬 전체 목록 P2): 말하듯 쓴 한글 검색어 풀이.

기대값은 구현이 아니라 handoff(docs/changes/skill-catalog/handoff.md 3.2·4.2·9절)와 계약 6절 **스킬 전체 목록과 한글 검색**,
10절 **스킬 검색어 풀이**에서 가져왔다. 낱말표는 여기 적은 작은 표를 끼우고 AI는 가짜 객체다.
"""

from __future__ import annotations

import asyncio
import gc
import json
import logging
import re
import unicodedata
from contextlib import asynccontextmanager
from pathlib import Path
from types import SimpleNamespace
from typing import Any, AsyncIterator

import pytest

from harness import MOUNT_PREFIX, Env, async_test, make_env
from hejo_app import skill_notes, skill_words

MARK = "비밀표식낱말"                  # 검색어에 심는 표식
ANSWER_MARK = "tok_example_answer_5d1e"  # 모델의 답에 심는 표식

TABLE = {
    "유튜브": ["youtube"],
    "분석": ["analysis", "analytics"],
    "가계부": ["budget", "expense"],
    "일정관리": ["calendar", "schedule"],
    "일정": ["schedule"],
    "책": ["book"],
    "교": ["wrong"],   # `교수`에서 `수`를 떼면 걸리는 덫
    "점": ["wrong"],
}
BLENDER = {"concepts": [{"ko": "블렌더", "en": ["blender"]}, {"ko": "강좌", "en": ["tutorial", "course"]}]}
BLENDER_GROUPS = [["블렌더", "blender"], ["강좌", "tutorial", "course"]]
FAILED = {"error": {"code": "hermes_error", "message": "검색어를 풀지 못했습니다."}}
BAD_QUERY = {"error": {"code": "invalid_request", "message": "검색어는 1~200자여야 합니다.", "details": {"field": "query"}}}


class FakeLlm:
    """`PluginLlm` 대역. 받은 인자를 그대로 기록한다."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []
        self.answer: Any = BLENDER
        self.gate: asyncio.Event | None = None
        self.started = asyncio.Event()
        self.error: BaseException | None = None

    async def acomplete_structured(self, **kwargs: Any) -> Any:
        self.calls.append(kwargs)
        self.started.set()
        if self.gate is not None:
            await self.gate.wait()
        if self.error is not None:
            raise self.error
        return SimpleNamespace(parsed=self.answer, text=json.dumps(self.answer, ensure_ascii=False))


@asynccontextmanager
async def world(tmp_path: Path) -> AsyncIterator[tuple[Env, FakeLlm, skill_words.SkillWords]]:
    async with make_env(tmp_path / "env") as env:
        words = env.runtime.service.skill_words
        llm = FakeLlm()
        words.table = dict(TABLE)
        words.llm_factory = lambda: llm
        yield env, llm, words


async def ask(env: Env, query: Any, generate: bool = False, **more: Any):
    # 짝 없는 서로게이트는 `\ud800` 글자로 적은 JSON으로만 올 수 있다(httpx의 `json=`은 보내지 못한다).
    content = json.dumps({"query": query, "generate": generate, **more})
    return await env.client.post(f"{MOUNT_PREFIX}/skills/terms", content=content, headers={"Content-Type": "application/json"})


async def terms(env: Env, query: str, generate: bool = False) -> dict[str, Any]:
    answer = await env.ok(await ask(env, query, generate))
    assert set(answer) == {"groups", "origin", "complete"}
    assert_in_catalog_limits(answer["groups"])
    return answer


def assert_in_catalog_limits(groups: Any) -> None:
    assert isinstance(groups, list) and len(groups) <= 6
    for group in groups:
        assert 1 <= len(group) <= 8 and len(set(group)) == len(group)
        assert all(isinstance(w, str) and 1 <= len(w) <= 64 for w in group)


def words_answer(groups: list[list[str]], complete: bool = True) -> dict[str, Any]:
    return {"groups": groups, "origin": "words", "complete": complete}


def concepts(*pairs: tuple[Any, Any]) -> dict[str, Any]:
    return {"concepts": [{"ko": ko, "en": en} for ko, en in pairs]}


def rows(env: Env) -> list[dict[str, Any]]:
    store = env.runtime.store
    if not store.all("SELECT name FROM sqlite_master WHERE name = 'skill_words'"):
        return []
    return [dict(r) for r in store.all("SELECT query, words, created_at FROM skill_words ORDER BY rowid")]


def assert_not_logged(caplog, *marks: str) -> None:
    for mark in marks:
        assert mark not in caplog.text
        for record in caplog.records:
            assert mark not in str(record.args) and mark not in str(record.exc_info)


# -- 정리·뺄 말·조사·낱말표(03-01) ---------------------------------------------------------------------------------
@async_test
async def test_spoken_sentences_give_the_same_groups_without_ai(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        for query in ("유튜브 관련된 스킬", "유튜브", "유튜브 스킬 찾아줘", "유튜브관련스킬", "유튜브 관련된 스킬을 찾아줘!",
                      "  유튜브를   위한 스킬?? ", "유튜브용 스킬", "유튜브용스킬 추천", "\"유튜브\"", "유튜브 유튜브",
                      unicodedata.normalize("NFD", "유튜브 관련된 스킬")):
            for generate in (False, True):
                assert await terms(env, query, generate) == words_answer([["유튜브", "youtube"]]), query
        assert llm.calls == [] and rows(env) == []


@async_test
async def test_endings_and_particles_are_cut_only_when_the_rest_is_in_the_table(tmp_path):
    async with world(tmp_path) as (env, _llm, words):
        for query in ("교수", "점수", "가로", "블렌더관련스킬", "블렌더를"):
            assert await terms(env, query) == words_answer([[query]], complete=False)
        for query in ("분석해주는", "분석 해주는", "분석하는 스킬"):
            assert await terms(env, query) == words_answer([["분석", "analysis", "analytics"]])
        assert await terms(env, "책을") == words_answer([["책", "book"]])
        # 낱말 전체가 표에 있으면 뺄 말이어도, 조사처럼 끝나도 그대로 쓴다
        words.table = {**TABLE, "추천": ["recommendation"], "책도": ["whole"]}
        assert await terms(env, "추천") == words_answer([["추천", "recommendation"]])
        assert await terms(env, "책도") == words_answer([["책도", "whole"]])


@async_test
async def test_two_written_words_are_the_same_as_the_joined_key(tmp_path):
    async with world(tmp_path) as (env, _llm, _words):
        for query in ("가계부", "가계 부", "가계 부를 위한 스킬"):
            assert await terms(env, query) == words_answer([["가계부", "budget", "expense"]])
        for query in ("일정관리", "일정 관리", "일정 관리스킬"):
            assert await terms(env, query) == words_answer([["일정관리", "calendar", "schedule"]])
        # 둘째 낱말이 뺄 말일 뿐이면 앞 낱말만 푼다
        assert await terms(env, "일정 관련 유튜브") == words_answer([["일정", "schedule"], ["유튜브", "youtube"]])


@async_test
async def test_nothing_left_symbols_and_unprintable_characters(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        for query in ("스킬", "관련된 스킬 찾아줘", "쓸 수 있는 스킬 좀 추천해줘", "추천 스킬 👍", "관련스킬"):
            assert await terms(env, query, True) == words_answer([]), query
        # 이모지뿐이면 빈 묶음(= 전체 목록)이 아니라 0건이 되는 묶음을 준다
        assert await terms(env, "😀", True) == words_answer([["😀"]])
        assert await terms(env, "유튜브 😀 !!") == words_answer([["유튜브", "youtube"]])
        assert await terms(env, "유튜브\x00\ud800스킬\x07") == words_answer([["유튜브", "youtube"]])
        assert await terms(env, "c++ c# node.js", True) == words_answer([["c++"], ["c#"], ["node.js"]])
        for query in ("\x00", "\ud800", "\ud800 \x1f"):
            response = await ask(env, query)
            assert response.status_code == 400 and response.json() == BAD_QUERY
        llm.answer = concepts(("블렌더", ["blender"]))
        assert (await terms(env, "블렌더\ud800\x00😀", True))["groups"] == [["블렌더", "blender"]]
        assert llm.calls[-1]["input"][0]["text"] == "블렌더"


@async_test
async def test_groups_stay_inside_the_catalog_limits(tmp_path):
    async with world(tmp_path) as (env, llm, words):
        assert await terms(env, "a1 b2 c3 d4 e5 f6 g7 h8") == words_answer([["a1"], ["b2"], ["c3"], ["d4"], ["e5"], ["f6"]])
        # 풀린 묶음은 뒤에 있어도 남고, 나머지 자리는 쓴 순서로 채운다
        assert await terms(env, "a1 b2 c3 d4 e5 f6 유튜브 분석") == words_answer(
            [["a1"], ["b2"], ["c3"], ["d4"], ["유튜브", "youtube"], ["분석", "analysis", "analytics"]])
        assert await terms(env, "x" * 200) == words_answer([["x" * 64]])
        assert await terms(env, "가" * 200) == words_answer([["가" * 64]], complete=False)
        llm.answer = concepts(("가" * 200, ["long"]))
        assert (await terms(env, "가" * 200, True))["groups"] == [["가" * 64, "long"]]
        words.table = {"많다": [f"word{i}" for i in range(12)], "길다": ["y" * 90]}
        assert await terms(env, "많다 길다") == words_answer([["많다", *(f"word{i}" for i in range(7))], ["길다", "y" * 64]])


# -- 요청 형식 -----------------------------------------------------------------------------------------------------
@async_test
async def test_request_checks(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        for query in ("", "  ", "a" * 201, "가" * 201, None, 3, ["유튜브"]):
            response = await ask(env, query, True)
            assert response.status_code == 400 and response.json() == BAD_QUERY
            assert response.headers["cache-control"] == "no-store"
        assert (await ask(env, unicodedata.normalize("NFD", "각" * 200))).status_code == 200  # 길이는 합성형으로 센다
        for body in ({"query": "유튜브"}, {"query": "유튜브", "generate": 1}, {"query": "유튜브", "generate": None}):
            response = await env.post("/skills/terms", body)
            assert response.status_code == 400 and response.json()["error"]["details"] == {"field": "generate"}
        response = await ask(env, "유튜브", agent="mina")
        assert response.status_code == 400 and response.json()["error"]["details"] == {"field": "agent"}
        assert (await env.post("/skills/terms", ["유튜브"])).json()["error"]["code"] == "invalid_request"
        assert llm.calls == [] and rows(env) == []


@async_test
async def test_joined_korean_words_are_split_and_english_ones_are_not(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        for query in ("유튜브,분석", "유튜브/분석", "유튜브·분석 스킬", "유튜브+분석", "유튜브、분석,"):
            assert await terms(env, query) == words_answer([["유튜브", "youtube"], ["분석", "analysis", "analytics"]]), query
        assert await terms(env, "seo/분석") == words_answer([["seo"], ["분석", "analysis", "analytics"]])
        for word in ("ci/cd", "c/c++", "r&d", "a|b", "1,000"):
            assert await terms(env, word) == words_answer([[word]]), word
        assert (await terms(env, "c++강좌"))["groups"] == [["c++강좌"]]
        # 모델의 `ko`도 같은 규칙으로 정리해 견준다
        llm.answer = concepts(("블렌더/강좌", ["blender course"]))
        assert (await terms(env, "블렌더/강좌", True))["groups"] == [["블렌더 강좌", "blender course"]]


@async_test
async def test_too_long_text_is_refused_before_it_is_cleaned(tmp_path, monkeypatch):
    async with world(tmp_path) as (env, _llm, _words):
        seen: list[int] = []
        real = skill_words.split_query
        monkeypatch.setattr(skill_words, "split_query", lambda text: seen.append(len(text)) or real(text))
        response = await ask(env, "가" * 200_000)
        assert response.status_code == 400 and response.json() == BAD_QUERY and seen == [0]


@async_test
async def test_unknown_field_with_a_lone_surrogate_is_400(tmp_path):
    async with world(tmp_path) as (env, _llm, _words):
        response = await ask(env, "유튜브", **{"a\ud800": 1})
        assert response.status_code == 400 and response.json()["error"]["details"] == {"field": "a?"}


# -- AI 호출 수와 받은 글(03-03·04, 07) -----------------------------------------------------------------------------
@async_test
async def test_unknown_words_call_the_ai_once_and_are_saved(tmp_path):
    async with world(tmp_path) as (env, llm, words):
        assert await terms(env, "블렌더 강좌") == words_answer([["블렌더"], ["강좌"]], complete=False)
        assert llm.calls == [] and rows(env) == []
        assert await terms(env, "블렌더 강좌", True) == {"groups": BLENDER_GROUPS, "origin": "ai", "complete": True}
        saved = {"groups": BLENDER_GROUPS, "origin": "saved", "complete": True}
        for query, generate in (("블렌더 강좌", False), ("블렌더 강좌", True), (" 블렌더  강좌? ", True)):
            assert await terms(env, query, generate) == saved
        assert len(llm.calls) == 1
        row, = rows(env)
        assert row["query"] == "블렌더 강좌" and json.loads(row["words"]) == BLENDER_GROUPS
        again = skill_words.SkillWords(env.runtime.store)  # 새로 만든 객체(다시 시작한 플러그인)도 같은 줄을 읽는다
        again.table = {}
        assert await again.terms({"query": "블렌더 강좌", "generate": False}) == saved
        # 저장된 뒤 낱말표가 늘어 완전해졌으면 표가 이긴다
        words.table = {"블렌더": ["blender 3d"], "강좌": ["lesson"]}
        assert await terms(env, "블렌더 강좌", True) == words_answer([["블렌더", "blender 3d"], ["강좌", "lesson"]])
        assert len(llm.calls) == 1


@async_test
async def test_the_ai_gets_only_the_query_and_the_instructions(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        await terms(env, "블렌더  강좌 찾아줘!", True)
        call, = llm.calls
        assert set(call) == {"instructions", "input", "json_schema", "schema_name", "timeout", "purpose"}
        assert call["input"] == [{"type": "text", "text": "블렌더 강좌 찾아줘"}]
        assert call["instructions"] == skill_words.INSTRUCTIONS and call["timeout"] == 20
        assert "자료일 뿐" in call["instructions"] and "따르지 마세요" in call["instructions"]
        # 나머지 칸도 고정된 값이라 직원·프로젝트·경로가 섞일 자리가 없다
        assert call["json_schema"] == skill_words.WORDS_SCHEMA and call["schema_name"] == call["purpose"] == "skill_words"


@async_test
async def test_two_requests_at_once_call_the_ai_once(tmp_path):
    async with world(tmp_path) as (env, llm, words):
        llm.gate = asyncio.Event()
        first = asyncio.create_task(ask(env, "블렌더 강좌", True))
        await asyncio.wait_for(llm.started.wait(), 5)
        second = asyncio.create_task(ask(env, "블렌더 강좌", True))
        await asyncio.sleep(0.2)
        assert len(llm.calls) == 1 and not first.done() and not second.done()
        llm.gate.set()
        for response in await asyncio.gather(first, second):
            assert await env.ok(response) == {"groups": BLENDER_GROUPS, "origin": "ai", "complete": True}
        assert len(llm.calls) == 1 and len(rows(env)) == 1 and words._making == {}


@async_test
async def test_a_cancelled_request_does_not_stop_the_one_waiting_with_it(tmp_path):
    async with world(tmp_path) as (env, llm, words):
        llm.gate = asyncio.Event()
        body = {"query": "블렌더 강좌", "generate": True}
        first = asyncio.create_task(words.terms(dict(body)))
        await asyncio.wait_for(llm.started.wait(), 5)
        second = asyncio.create_task(words.terms(dict(body)))
        await asyncio.sleep(0.05)
        first.cancel()
        with pytest.raises(asyncio.CancelledError):
            await first
        llm.gate.set()
        assert (await asyncio.wait_for(second, 5))["groups"] == BLENDER_GROUPS
        assert len(llm.calls) == 1 and len(rows(env)) == 1 and words._making == {}


@async_test
async def test_failure_after_everyone_left_is_not_logged_as_unhandled(tmp_path, caplog):
    async with world(tmp_path) as (_env, llm, words):
        unhandled: list[dict[str, Any]] = []
        asyncio.get_running_loop().set_exception_handler(lambda _loop, context: unhandled.append(context))
        llm.gate, llm.error = asyncio.Event(), RuntimeError(MARK)
        only = asyncio.create_task(words.terms({"query": f"{MARK} 강좌", "generate": True}))
        await asyncio.wait_for(llm.started.wait(), 5)
        only.cancel()
        with pytest.raises(asyncio.CancelledError):
            await only
        llm.gate.set()
        for _ in range(200):
            if not words._making:
                break
            await asyncio.sleep(0.01)
        gc.collect()
        await asyncio.sleep(0)
        assert words._making == {} and unhandled == []
        assert_not_logged(caplog, MARK)


# -- 모델의 답을 묶음으로 ------------------------------------------------------------------------------------------
@async_test
async def test_answers_are_placed_in_the_written_order(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        cases = [
            # 영어 낱말은 자기 자신만, 모델이 차례를 바꿔도 쓴 순서대로
            ("notion 블렌더 강좌", concepts(("강좌", ["course"]), ("블렌더", ["blender"]), ("notion", ["notion"])),
             [["notion"], ["블렌더", "blender"], ["강좌", "course"]]),
            # 표에 있는 말은 표의 낱말
            ("유튜브 자막", concepts(("유튜브", ["wrong"]), ("자막", ["subtitle"])), [["유튜브", "youtube"], ["자막", "subtitle"]]),
            # 검색어에 없는 `ko`는 버리고, 빠뜨린 낱말은 자기 자신만
            ("블렌더 조명", concepts(("블렌더", ["blender"]), ("렌더링", ["rendering"])), [["블렌더", "blender"], ["조명"]]),
            # 한 `ko`가 표에 없는 두 낱말을 덮으면 한 묶음(`ko`의 빈칸은 무시한다)
            ("화면 녹화 유튜브", concepts(("화면녹화", ["screen recording"])), [["화면 녹화", "screen recording"], ["유튜브", "youtube"]]),
            # 조사나 끝말까지 든 낱말에서 앞말만 짚은 답
            ("블렌더로 강좌관련스킬", BLENDER, [["블렌더로", "blender"], ["강좌관련스킬", "tutorial", "course"]]),
            # 같은 낱말을 두 번 써도 묶음은 하나
            ("블렌더 강좌 블렌더", BLENDER, BLENDER_GROUPS),
            (unicodedata.normalize("NFD", "조명 강좌"), concepts((unicodedata.normalize("NFD", "조명"), ["lighting"])),
             [["조명", "lighting"], ["강좌"]]),
        ]
        for query, answer, groups in cases:
            llm.answer = answer
            assert await terms(env, query, True) == {"groups": groups, "origin": "ai", "complete": True}, query


@async_test
async def test_english_words_that_break_the_rules_are_dropped(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        llm.answer = concepts(("블렌더", ["Blender", "blender", "블렌더", "a" * 41, "x;y", "one\ntwo", "", "  ", "--", 5, None,
                                          "3D  Modeling", "c++", "c#", "r&d", "node.js", "extra"]),
                              ("강좌", ["강의", "<b>"]))
        assert (await terms(env, "블렌더 강좌", True))["groups"] == [
            ["블렌더", "blender", "3d modeling", "c++", "c#", "r&d", "node.js"], ["강좌"]]


@async_test
async def test_failures_give_502_or_503_and_save_nothing(tmp_path, caplog, monkeypatch):
    caplog.set_level(logging.DEBUG)
    query = f"{MARK} 강좌"
    async with world(tmp_path) as (env, llm, words):
        async def fails(status: int, code: str) -> None:
            response = await ask(env, query, True)
            assert response.status_code == status and response.json()["error"]["code"] == code
            assert response.headers["cache-control"] == "no-store"
            assert MARK not in response.text and ANSWER_MARK not in response.text
            assert rows(env) == [] and words._making == {}
            if status == 502:
                assert response.json() == FAILED

        for error in (RuntimeError(f"{MARK} {ANSWER_MARK}"), ValueError(ANSWER_MARK), asyncio.TimeoutError(), OSError(MARK)):
            llm.error = error
            await fails(502, "hermes_error")
        llm.error = None
        for answer in (None, [], ANSWER_MARK, {}, {"concepts": None}, {"concepts": []}, {"concepts": [ANSWER_MARK, None]},
                       {"concepts": {"ko": MARK, "en": ["x"]}}, concepts((MARK, "secret")), concepts((MARK, [])),
                       concepts((MARK, ["한글", "x_y", "é"])), concepts((None, ["x"])), concepts(("없는말", [ANSWER_MARK])),
                       concepts(("", ["x"])), concepts((" ", ["x"]))):
            llm.answer = answer
            await fails(502, "hermes_error")

        query = f"유튜브 {MARK}"  # 표에 있는 말만 짚은 답은 모르는 낱말을 풀지 못한 것이다
        llm.answer = concepts(("유튜브", ["video"]))
        await fails(502, "hermes_error")
        query = f"{MARK} 강좌"

        llm.answer, llm.gate = BLENDER, asyncio.Event()  # 끝나지 않는 호출은 스스로 끊는다
        assert skill_words.AI_SECONDS == 20
        monkeypatch.setattr(skill_words, "AI_SECONDS", 0.05)
        await fails(502, "hermes_error")
        monkeypatch.undo()
        llm.gate = None

        def broken() -> Any:
            raise RuntimeError(MARK)

        def missing() -> Any:
            raise ImportError(f"No module named 'agent.plugin_llm' {MARK}")

        words.llm_factory = broken
        await fails(502, "hermes_error")
        words.llm_factory = missing
        await fails(503, "hermes_unavailable")
        words.llm_factory = skill_notes._plugin_llm  # 기본값: 시험 환경에는 Hermes가 없다
        await fails(503, "hermes_unavailable")

        words.llm_factory = lambda: llm  # 실패 뒤에도 다시 풀 수 있다
        assert (await terms(env, query, True))["groups"] == [[MARK], ["강좌", "tutorial", "course"]]
        assert_not_logged(caplog, MARK, ANSWER_MARK, "강좌")


# -- 저장 표 -------------------------------------------------------------------------------------------------------
@async_test
async def test_only_the_latest_500_are_kept(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        version = env.runtime.store.schema_version
        llm.answer = concepts(("블렌더", ["blender"]))
        assert (await terms(env, "블렌더 0", True))["origin"] == "ai"
        columns = [(r["name"], r["pk"]) for r in env.runtime.store.all("PRAGMA table_info(skill_words)")]
        assert columns == [("query", 1), ("words", 0), ("created_at", 0)] and env.runtime.store.schema_version == version
        # 같은 초에 들어온 줄도 넣은 순서로 가린다(시험 시계는 멈춰 있다)
        for i in range(1, 500):
            await terms(env, f"블렌더 {i}", True)
        assert len(rows(env)) == 500
        await terms(env, "블렌더 500", True)
        kept = [r["query"] for r in rows(env)]
        assert len(kept) == 500 and kept[0] == "블렌더 1" and kept[-1] == "블렌더 500"
        assert (await terms(env, "블렌더 0"))["complete"] is False


@async_test
async def test_broken_or_oversized_rows_count_as_missing_and_are_replaced(tmp_path):
    async with world(tmp_path) as (env, llm, _words):
        await terms(env, "블렌더 강좌", True)
        for stored in ("{", "null", "[]", "[[]]", "[\"블렌더\"]", "[[1]]", "[[\"\"]]", "[[\"\\ud800\"]]", b"\xff\xfe\x00",
                       json.dumps([["a"]] * 7), json.dumps([["a"] * 9]), json.dumps([["a" * 65]]), "[" * 100_000):
            env.runtime.store.run("UPDATE skill_words SET words=?", (stored,))
            assert await terms(env, "블렌더 강좌") == words_answer([["블렌더"], ["강좌"]], complete=False)
        assert len(llm.calls) == 1
        assert (await terms(env, "블렌더 강좌", True))["origin"] == "ai"
        assert (await terms(env, "블렌더 강좌"))["origin"] == "saved" and len(rows(env)) == 1


def test_only_skill_words_module_touches_the_table():
    package = Path(skill_words.__file__).resolve().parent
    users = sorted(p.name for p in package.rglob("*.py")
                   if re.search(r"(FROM|INTO|UPDATE|TABLE(?: IF NOT EXISTS)?)\s+skill_words\b", p.read_text(encoding="utf-8")))
    assert users == ["skill_words.py"]


# -- 낱말표 파일 ---------------------------------------------------------------------------------------------------
@async_test
async def test_the_table_file_is_read_once_and_a_bad_file_means_an_empty_table(tmp_path, monkeypatch):
    path = tmp_path / "words.json"
    monkeypatch.setattr(skill_words, "TABLE_FILE", path)
    async with make_env(tmp_path / "env") as env:
        body = {"query": "유튜브", "generate": False}
        for content in (None, b"{", b"\xff\xfe", b"[]", '{"유튜브": "youtube"}'.encode(), '{"유튜브": [1]}'.encode()):
            if content is not None:
                path.write_bytes(content)
            assert await skill_words.SkillWords(env.runtime.store).terms(body) == words_answer([["유튜브"]], complete=False)
        path.write_text('{"유튜브": ["youtube"]}', encoding="utf-8")
        words = skill_words.SkillWords(env.runtime.store)
        assert await words.terms(body) == words_answer([["유튜브", "youtube"]])
        path.unlink()
        assert await words.terms(body) == words_answer([["유튜브", "youtube"]])
