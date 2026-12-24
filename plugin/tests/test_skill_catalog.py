"""T1(스킬 전체 목록 P3): 새로 받는 계기, 조회와 검색, 이어 읽기, 깨진 파일, 속도.

기대값은 구현이 아니라 handoff(docs/changes/skill-catalog/handoff.md 3.2·4.1·9·9.2절)와 계약 6절 **스킬 전체 목록과 한글 검색**에서
가져왔다. 목록 파일은 만들기 갈래와 정한 구조로 이 시험이 직접 만든다. 네트워크는 쓰지 않는다.
"""

from __future__ import annotations

import asyncio
import base64
import itertools
import json
import logging
import os
import random
import re
import signal
import sqlite3
import subprocess
import sys
import threading
import time
from collections import Counter
from pathlib import Path
from typing import Any, Callable, Iterator

import pytest

from harness import async_test
from hejo_app import skill_catalog as module
from hejo_app.errors import ApiError
from hejo_app.skill_catalog import SkillCatalog

PLUGIN = Path(__file__).resolve().parents[1]
SAMPLE = Path(__file__).parent / "fixtures" / "skill_catalog_sample.json"
EXAMPLES = PLUGIN.parent / "docs" / "api-examples" / "plugin"
NOW = 1_790_000_000.0
DAY, MINUTE = 24 * 3600, 60
MARK = "qzsecretmark"  # 로그·오류·커서에 나오면 안 되는 검색어

Row = tuple[str, str, str, str, str, str | None, str]  # 식별자, 이름, 설명, 출처, 등급, 저장소, 태그


# -- 목록 파일 만들기 ------------------------------------------------------------------------------------------------
def write_db(folder: Path, rows: list[Row], *, version: str = "v1", built_at: float = NOW, schema: int = 1) -> Path:
    """`rows`는 둘러보기 순서다. 실제 만들기처럼 임시 이름에 만들어 바꿔 넣는다."""
    folder.mkdir(parents=True, exist_ok=True)
    temp, path = folder / "building.db", folder / "skill_catalog.db"
    db = sqlite3.connect(temp, isolation_level=None)
    db.executescript(f"""
        PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF; PRAGMA user_version = {schema}; BEGIN;
        CREATE TABLE skills(id INTEGER PRIMARY KEY, identifier TEXT NOT NULL, name TEXT NOT NULL,
            description TEXT NOT NULL, source TEXT NOT NULL, trust TEXT NOT NULL, repo TEXT);
        CREATE INDEX skills_source ON skills(source, id);
        CREATE VIRTUAL TABLE stem USING fts5(name, description, identifier, tags, content='', tokenize='porter unicode61');
        CREATE VIRTUAL TABLE exact USING fts5(name, description, identifier, tags, content='', tokenize='unicode61');
        CREATE TABLE meta(version TEXT NOT NULL, generated_at TEXT, built_at REAL NOT NULL);""")
    db.executemany("INSERT INTO skills VALUES (?, ?, ?, ?, ?, ?, ?)", ((i, *row[:6]) for i, row in enumerate(rows, 1)))
    db.executemany("INSERT INTO stem(rowid, name, description, identifier, tags) VALUES (?, ?, ?, ?, ?)",
                   ((i, row[1], row[2], row[0], row[6]) for i, row in enumerate(rows, 1)))
    db.executemany("INSERT INTO exact(rowid, name, description, identifier, tags) VALUES (?, ?, ?, ?, ?)",
                   ((i, row[1], row[2], row[0], row[6]) for i, row in enumerate(rows, 1)))
    db.execute("INSERT INTO meta VALUES (?, '2026-12-24T03:00:00+00:00', ?)", (version, built_at))
    db.execute("COMMIT")
    db.close()
    os.replace(temp, path)
    return path


def sample_rows() -> list[Row]:
    """시험용 목록을 계약의 규칙대로 다듬어 둘러보기 순서로."""
    rows = []
    for raw in json.loads(SAMPLE.read_text(encoding="utf-8"))["skills"]:
        if raw["source"] == "official":
            continue
        text = "" if raw["description"].startswith("Indexed by skills.sh from") else raw["description"]
        trust = "trusted" if raw["trust_level"] == "trusted" else "community"
        rows.append((raw["identifier"], raw["name"], text, raw["source"], trust, raw["repo"], " ".join(raw["tags"])))
    return sorted(rows, key=lambda r: (r[4] != "trusted", not r[2], not re.match("[A-Za-z가-힣]", r[1]), r[1].lower(), r[0]))


def row(name: str, description: str = "", *, source: str = "clawhub", trust: str = "community", tags: str = "") -> Row:
    return (f"example-{name}", name, description, source, trust, None, tags)


class Catalog(SkillCatalog):
    """시계와 만들기를 손으로 움직이는 목록."""

    def __init__(self, folder: Path) -> None:
        super().__init__(folder)
        self.now = NOW
        self.clock = lambda: self.now
        self.started: list[Callable[[int | None], None]] = []
        self.start_build = self.started.append

    def ask(self, *groups: list[str], source: str | None = None, cursor: str | None = None, limit: int = 100) -> dict[str, Any]:
        return asyncio.run(self.page({"groups": list(groups), "source": source, "cursor": cursor, "limit": limit}))

    def names(self, *groups: list[str], **options: Any) -> list[str]:
        return [item["name"] for item in self.ask(*groups, **options)["items"]]

    def walk(self, *groups: list[str], source: str | None = None, limit: int = 100) -> tuple[list[str], int]:
        """끝까지 이어 읽은 식별자와 요청 수."""

        async def run() -> tuple[list[str], int]:
            seen: list[str] = []
            cursor = None
            for count in itertools.count(1):
                page = await self.page({"groups": list(groups), "source": source, "cursor": cursor, "limit": limit})
                seen += [item["identifier"] for item in page["items"]]
                cursor = page["next"]
                if cursor is None:
                    assert len(seen) == page["total"]
                    return seen, count
            raise AssertionError

        return asyncio.run(run())


@pytest.fixture
def catalog(tmp_path: Path) -> Catalog:
    return Catalog(tmp_path / "hejo_app")


@pytest.fixture
def sample(catalog: Catalog) -> Catalog:
    write_db(catalog.folder, sample_rows())
    return catalog


def refused(call: Callable[[], Any]) -> ApiError:
    with pytest.raises(ApiError) as caught:
        call()
    return caught.value


def wait_for(done: Callable[[], Any], seconds: float = 15.0) -> None:
    end = time.monotonic() + seconds
    while not done():
        assert time.monotonic() < end, "기다리던 일이 일어나지 않았다"
        time.sleep(0.02)


# -- 본문 검사 ----------------------------------------------------------------------------------------------------
GOOD = {"groups": [], "source": None, "cursor": None, "limit": 100}


@pytest.mark.parametrize(("change", "field"), [
    ({"groups": None}, "groups"), ({"groups": "a"}, "groups"), ({"groups": ["a"]}, "groups"), ({"groups": [[1]]}, "groups"),
    ({"groups": [[]]}, "groups"), ({"groups": [["a"] * 9]}, "groups"), ({"groups": [[""]]}, "groups"),
    ({"groups": [["a" * 65]]}, "groups"), ({"groups": [["a"]] * 7}, "groups"), ({"source": 1}, "source"),
    ({"cursor": 1}, "cursor"), ({"limit": 0}, "limit"), ({"limit": 101}, "limit"), ({"limit": True}, "limit"),
    ({"limit": 10.0}, "limit"), ({"limit": "10"}, "limit"), ({"limit": None}, "limit"), ({"query": "a"}, "query"),
])
def test_bad_body(catalog: Catalog, change: dict[str, Any], field: str) -> None:
    error = refused(lambda: asyncio.run(catalog.page({**GOOD, **change})))
    assert (error.status, error.code, error.details) == (400, "invalid_request", {"field": field})
    assert not catalog.started  # 틀린 요청은 받기의 계기가 아니다


@pytest.mark.parametrize("field", list(GOOD))
def test_every_field_is_required(catalog: Catalog, field: str) -> None:
    body = {key: value for key, value in GOOD.items() if key != field}
    assert refused(lambda: asyncio.run(catalog.page(body))).details == {"field": field}


def test_body_must_be_an_object(catalog: Catalog) -> None:
    assert refused(lambda: asyncio.run(catalog.page([]))).code == "invalid_request"


def test_limits_themselves_are_allowed(sample: Catalog) -> None:
    page = sample.ask(*[["가" * 64, *"abcdefg"]] * 6, limit=1)
    assert page["state"] == "ready"


@pytest.mark.parametrize("name", ["invalid", "preparing"])
def test_contract_example_without_list(catalog: Catalog, name: str) -> None:
    example = json.loads((EXAMPLES / f"skills-catalog-{name}.json").read_text(encoding="utf-8"))
    body = example["request"]["body"]
    if example["status"] == 200:
        assert asyncio.run(catalog.page(body)) == example["response"]
    else:
        assert refused(lambda: asyncio.run(catalog.page(body))).body() == example["response"]


@pytest.mark.parametrize("name", ["browse", "search", "invalid-cursor"])
def test_contract_example_with_list(catalog: Catalog, name: str) -> None:
    write_db(catalog.folder, [
        ("example/skills/video-notes", "video-notes", "Turn a YouTube video into short meeting-style notes.", "github",
         "trusted", "example/skills", ""),
        ("example-weekly-report", "weekly-report", "Write a weekly report from your notes.", "clawhub", "community", None, ""),
        ("example-youtube-summary", "youtube-summary", "Summarize any YouTube transcript in plain words.", "clawhub",
         "community", None, ""),
        ("skills-sh/example/skills/code-review", "code-review", "", "skills.sh", "community", "example/skills", "")])
    example = json.loads((EXAMPLES / f"skills-catalog-{name}.json").read_text(encoding="utf-8"))
    body = example["request"]["body"]
    if example["status"] != 200:
        error = refused(lambda: asyncio.run(catalog.page(body)))
        assert (error.status, error.body()) == (example["status"], example["response"])
        return
    page, expected = asyncio.run(catalog.page(body)), example["response"]
    assert (page.pop("next") is None) == (expected.pop("next") is None)
    if name == "search":  # 예시의 두 줄은 점수가 아니라 구성만 약속한다
        for answer in (page, expected):
            answer["items"].sort(key=lambda item: item["identifier"])
    assert page == expected


# -- 둘러보기와 이어 읽기 --------------------------------------------------------------------------------------------
def test_browse_reaches_every_row_once(catalog: Catalog) -> None:
    rows = [row(f"skill-{n:03}", source=("clawhub", "github", "skills.sh")[n % 3]) for n in range(250)]
    write_db(catalog.folder, rows)
    seen, requests = catalog.walk()
    assert seen == [r[0] for r in rows]  # 순서까지 같으면 빠짐도 겹침도 없다
    assert requests == 3


def test_sources_split_the_whole_list(sample: Catalog) -> None:
    whole, _ = sample.walk(limit=7)
    counts = {entry["id"]: entry["count"] for entry in sample.ask()["sources"]}
    split = {source: sample.walk(source=source, limit=7)[0] for source in counts}
    assert {source: len(ids) for source, ids in split.items()} == counts
    assert sorted(itertools.chain(*split.values())) == sorted(whole)
    for source in counts:
        assert {item["source"] for item in sample.ask(source=source)["items"]} == {source}


def test_sources_are_ordered_and_ignore_the_search(sample: Catalog) -> None:
    sources = sample.ask()["sources"]
    assert sources == sorted(sources, key=lambda entry: (-entry["count"], entry["id"]))
    assert sample.ask(["youtube"], source="github")["sources"] == sources


@pytest.mark.parametrize("source", ["nowhere", "", "\ud800", "a\x00b", "' OR 1=1 --"])
def test_unknown_source_is_empty(sample: Catalog, source: str) -> None:
    for groups in ([], [["youtube"]]):
        page = sample.ask(*groups, source=source)
        assert (page["state"], page["total"], page["items"], page["next"]) == ("ready", 0, [], None)


def test_search_in_one_source(sample: Catalog) -> None:
    everywhere = sample.ask(["유튜브", "youtube"])["items"]
    here = sample.ask(["유튜브", "youtube"], source="clawhub")
    assert {i["identifier"] for i in here["items"]} == {i["identifier"] for i in everywhere if i["source"] == "clawhub"}
    assert here["total"] == len(here["items"]) == 2


@pytest.mark.parametrize("groups", [[["글", "note"]], [["note"]], [["글", "note"], ["말", "write"]], [["note"], ["zzzz"]]])
def test_search_pages_have_no_gap_or_overlap(catalog: Catalog, groups: list[list[str]]) -> None:
    # 같은 글이 많아 점수가 같은 줄이 쪽의 경계에 걸린다
    write_db(catalog.folder, [row(f"n{n}", ("write a note", "notes to write", "note write note")[n % 3],
                                  trust="trusted" if n < 5 else "community") for n in range(250)])
    whole, requests = catalog.walk(*groups)
    assert requests == 3 and len(set(whole)) == 250
    assert catalog.walk(*groups, limit=7)[0] == whole


# -- 검색 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize(("groups", "wanted", "unwanted"), [
    ([["유튜브", "youtube"]], {"video-notes", "youtube-summary", "channel-stats", "youtube-downloader"}, {"video-trimmer"}),
    ([["엑셀", "excel", "spreadsheet"]], {"excel-report", "spreadsheet-cleaner", "csv-to-excel"}, set()),
    ([["부동산", "real estate"]], {"real-estate-finder", "house-listing", "mortgage-helper"}, {"real-time-chat", "estate-letter"}),
    # stocks와 stockings는 어간이 stock으로 같다. 쓴 그대로 맞은 둘만 앞자리를 약속한다
    ([["주식", "stock"]], {"stock-analysis", "stock-alerts"}, {"channel-stats"}),
    ([["여행", "travel"]], {"travel-planner", "travel-budget", "flight-watch"}, {"graph-traversal"}),
    ([["요리", "recipe", "cooking"]], {"recipe-box", "dinner-ideas", "cooking-timer"}, {"cookie-banner"}),
    ([["카카오톡", "kakaotalk"]], {"kakaotalk-export", "kakaotalk-notify"}, {"chat-export"}),
    ([["세금", "tax"]], {"tax-helper", "freelance-tax"}, {"taxonomy-builder"}),
    ([["이메일", "email"]], {"email-triage", "email-digest", "cold-email"}, {"ai-tutor"}),
    ([["뉴스", "news"]], {"daily-news", "news-brief"}, set()),
    ([["피디에프", "pdf"]], {"pdf-merge", "pdf-to-text", "pdf-forms"}, {"branch-merge"}),
    ([["회의록", "meeting notes"]], {"meeting-notes", "minutes-maker"}, {"meeting-scheduler", "release-notes"}),
    ([["이미지 만들기", "image generation"]], {"image-generation", "poster-maker"}, {"image-resizer", "password-generation"}),
])
def test_sample_topics(sample: Catalog, groups: list[list[str]], wanted: set[str], unwanted: set[str]) -> None:
    names = sample.names(*groups)
    assert set(names[:len(wanted)]) == wanted  # 맞는 줄이 모두 맨 앞이다
    assert not unwanted & set(names)


def test_sample_is_what_other_tests_expect() -> None:
    raw = json.loads(SAMPLE.read_text(encoding="utf-8"))
    assert raw["skill_count"] == len(raw["skills"]) == len({skill["identifier"] for skill in raw["skills"]})
    assert all(set(skill) == {"identifier", "name", "description", "source", "trust_level", "repo", "tags"}
               for skill in raw["skills"])


def test_spelled_as_typed_comes_before_same_stem(sample: Catalog) -> None:
    names = sample.names(["뉴스", "news"])  # news의 어간은 new다
    assert {"new-project", "new-skill", "new-branch"} <= set(names)
    assert max(map(names.index, ("daily-news", "news-brief"))) < min(map(names.index, ("new-project", "new-skill", "new-branch")))


def test_half_typed_word(sample: Catalog) -> None:
    assert sample.names(["translatio"]) == ["translation-desk"]
    assert sample.names(["tra"]) == []                       # 4자가 안 되면 앞부분으로 찾지 않는다
    assert sample.names(["translatio", "zzzz"]) == []        # 묶음에 다른 낱말이 있으면 치는 도중이 아니다
    assert sample.names(["translatio", "!!"]) == ["translation-desk"]  # 무시하는 낱말은 세지 않는다


def test_half_typed_word_in_the_identifier(catalog: Catalog) -> None:
    """치는 중에도 식별자에만 있는 낱말이 보인다. 다 친 뒤에만 나오면 목록이 사라졌다 나타난다."""
    write_db(catalog.folder, [("skills-sh/acme/kubernetes-kit/deploy", "deploy", "", "skills.sh", "community", None, "")])
    for typed in ("kube", "kubernet", "kubernetes"):
        assert catalog.names([typed]) == ["deploy"], typed


def test_korean_word_matches_with_particles(catalog: Catalog) -> None:
    write_db(catalog.folder, [row("a", "부동산을 찾아요"), row("b", "큰 부동산"), row("c", "부동 자세"), row("d", "맞춤법을 고쳐요")])
    assert set(catalog.names(["부동산"])) == {"a", "b"}
    assert set(catalog.names(["부동산", "house"])) == {"a", "b"}
    assert catalog.names(["\u1107\u116e\u1103\u1169\u11bc\u1109\u1161\u11ab"]) != []  # 자모로 풀린 글도 같은 낱말이다


def test_word_with_a_space_is_a_phrase(catalog: Catalog) -> None:
    write_db(catalog.folder, [row("a", "a video transcript tool"), row("b", "transcript of a video"), row("c", "video transcripts")])
    assert set(catalog.names(["video transcript"])) == {"a", "c"}


def test_groups_narrow_then_widen(sample: Catalog) -> None:
    both = sample.ask(["엑셀", "excel"], ["차트", "chart"])
    assert (both["match"], [i["name"] for i in both["items"]]) == ("all", ["excel-report"])
    either = sample.ask(["카카오톡", "kakaotalk"], ["블렌더", "blender"])
    assert (either["match"], either["total"]) == ("any", 2)
    assert (sample.ask(["blender"])["match"], sample.ask(["blender"])["total"]) == ("all", 0)
    assert (sample.ask(["blender"], ["없는말"])["match"], sample.ask()["match"]) == ("any", None)


@pytest.mark.parametrize("groups", [
    [["글", "write"], ["말", "note"]],            # 두 묶음이 저마다 두 표에 걸친다
    [["write"], ["note"]],                        # 둘 다 앞부분 일치
    [["write", "draft"], ["note", "memo"]],       # 둘 다 어간 일치
    [["write"], ["말", "note"], ["memo", "note"]],  # 섞임
])
def test_all_groups_agree_with_a_plain_check(catalog: Catalog, groups: list[list[str]]) -> None:
    words = ["글을", "말은", "write", "writes", "draft", "note", "notes", "memo", "other"]
    pick = random.Random(3)
    rows = [row(f"r{n}", " ".join(pick.sample(words, 3))) for n in range(200)]
    write_db(catalog.folder, rows)

    def hit(text: str, group: list[str]) -> bool:
        return any(token.startswith(word) for token in text.split() for word in group)

    wanted = {r[1] for r in rows if all(hit(r[2], group) for group in groups)}
    page = catalog.ask(*groups)
    assert page["match"] == "all" and 0 < page["total"] < 200
    assert set(catalog.walk(*groups)[0]) == {f"example-{name}" for name in wanted}


def test_name_and_trust_weigh_more(catalog: Catalog) -> None:
    filler = [row(f"filler-{n}", "other words here") for n in range(2000)]  # 낱말이 드물어야 점수가 갈린다
    write_db(catalog.folder, [row("plain-a", "tax words"), row("tax-a", "plain words"), row("plain-b", "tax words", trust="trusted"),
                              *filler])
    assert catalog.names(["세금", "tax"]) == ["tax-a", "plain-b", "plain-a"]


GRAMMAR = ['"', "*", 'youtube"', '"youtube" OR "excel"', "NEAR(", "NEAR(youtube excel)", "name:", "name:youtube", "') OR 1=1",
           "youtube*", "-youtube", "^youtube", "{name}: youtube", "youtube AND", "+", "(", "AND", "OR", "NOT", ";--", "%", "\\"]


@pytest.mark.parametrize("word", GRAMMAR)
def test_search_grammar_is_only_text(sample: Catalog, word: str) -> None:
    for groups in ([[word]], [["유튜브", word]], [[word], ["excel"]]):
        assert sample.ask(*groups)["state"] == "ready"
    page = sample.ask(["zzzz", word])
    alone = " ".join(re.findall(r"\w+", word))
    assert page["total"] == (sample.ask(["zzzz", alone])["total"] if alone else 0)
    assert not sample.started  # 문법 오류가 깨진 파일로 보이지 않았다


@pytest.mark.parametrize("word", ["🎬", "👨‍👩‍👧", "!!!", "...", " ", "\x00", "\ud800", "\u200b", "\u0301", "—"])
def test_words_without_letters_are_ignored(sample: Catalog, word: str) -> None:
    for groups in ([[word]], [[word], [word, "?"]]):
        page = sample.ask(*groups)
        assert (page["state"], page["total"], page["items"], page["next"], page["match"]) == ("ready", 0, [], None, "all")
    assert sample.names([word], ["youtube"]) == sample.names(["youtube"])
    assert sample.names([word, "pdf"]) == sample.names(["pdf"])


def test_control_letters_become_spaces(sample: Catalog) -> None:
    expected = sample.names(["zzzz", "real estate"])
    assert expected
    for word in ("real\x00estate", "real\ud800estate", "\x00real\n\testate\x7f"):
        assert sample.names(["zzzz", word]) == expected


def test_letters_the_index_does_not_know(sample: Catalog) -> None:
    page = sample.ask(["\U0001e900\U0001e901"], ["youtube"])
    assert page["state"] == "ready" and not sample.started


# -- 커서 --------------------------------------------------------------------------------------------------------
def test_cursor_belongs_to_one_question(sample: Catalog) -> None:
    browse = sample.ask(limit=2)["next"]
    search = sample.ask(["note"], limit=2)["next"]
    here = sample.ask(source="clawhub", limit=2)["next"]
    for groups, source, cursor in [
            ([], None, search), ([], None, here), ([], "github", here), ([], "clawhub", browse), ([["note"]], None, browse),
            ([["notes"]], None, search), ([["note"], ["note"]], None, search), ([["note"]], "clawhub", search)]:
        error = refused(lambda: sample.ask(*groups, source=source, cursor=cursor))
        assert (error.status, error.code, error.details) == (400, "invalid_cursor", None)
    assert sample.ask(["note"], cursor=search, limit=50)["items"]  # limit은 묶이지 않는다


def test_cursor_belongs_to_one_edition(sample: Catalog) -> None:
    browse, search = sample.ask(limit=2)["next"], sample.ask(["note"], limit=2)["next"]
    write_db(sample.folder, sample_rows(), version="v1")  # 같은 자료로 다시 만들었다
    assert sample.ask(cursor=browse)["items"] and sample.ask(["note"], cursor=search)["items"]
    write_db(sample.folder, sample_rows()[1:], version="v2")
    for groups, cursor in (([], browse), ([["note"]], search)):
        assert refused(lambda: sample.ask(*groups, cursor=cursor)).code == "invalid_cursor"


def packed(value: Any) -> str:
    return base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")


def test_broken_cursors(sample: Catalog) -> None:
    seal, position = json.loads(base64.urlsafe_b64decode(sample.ask(limit=2)["next"] + "=="))
    assert position == 2
    for cursor in ["", "x", "한글", "\ud800", "!!!!", packed(None), packed({}), packed([]), packed([seal]), packed([seal, "2"]),
                   packed([seal, True]), packed([seal, -1]), packed([seal, 2**70]), packed([seal, 1, 2]), packed("[" * 9000)]:
        assert refused(lambda: sample.ask(cursor=cursor)).code == "invalid_cursor"
    seal, *_ = json.loads(base64.urlsafe_b64decode(sample.ask(["note"], limit=2)["next"] + "=="))
    for key in ([0, "a", 1], [0, None, 1], [0, 1.5, 2**70], [0, 1.5], [None, 1.5, 1]):
        assert refused(lambda: sample.ask(["note"], cursor=packed([seal, *key]))).code == "invalid_cursor"


def test_wide_and_ranked_cursors_do_not_mix(sample: Catalog, monkeypatch: pytest.MonkeyPatch) -> None:
    ranked = sample.ask(["note"], limit=2)["next"]
    monkeypatch.setattr(module, "WIDE_HITS", 2)
    wide = sample.ask(["note"], limit=2)
    assert wide["total"] > 2 and wide["next"]
    assert refused(lambda: sample.ask(["note"], cursor=ranked)).code == "invalid_cursor"
    monkeypatch.undo()
    assert refused(lambda: sample.ask(["note"], cursor=wide["next"])).code == "invalid_cursor"


def test_search_words_do_not_leak(catalog: Catalog, caplog: pytest.LogCaptureFixture) -> None:
    caplog.set_level(logging.DEBUG)
    write_db(catalog.folder, [row(f"r{n}", MARK) for n in range(5)])
    cursor = catalog.ask([MARK], limit=2)["next"]
    assert MARK not in base64.urlsafe_b64decode(cursor + "==").decode()
    errors = [refused(lambda: catalog.ask([MARK], ["other"], cursor=cursor)), refused(lambda: catalog.ask([MARK * 9]))]
    catalog.path.write_bytes(b"broken" * 1000)
    catalog.ask([MARK])
    catalog.started[0](4)
    assert caplog.records
    assert all(MARK not in text for text in [caplog.text, *(json.dumps(error.body()) + str(error) for error in errors)])


# -- 새로 받는 계기 ------------------------------------------------------------------------------------------------
def test_nothing_happens_before_the_first_request(tmp_path: Path) -> None:
    folder = tmp_path / "missing"
    assert SkillCatalog(folder).url == module.CATALOG_URL
    assert not folder.exists()


def test_first_build(catalog: Catalog) -> None:
    for cursor in (None, "whatever"):  # 목록이 없을 때는 커서를 보지 않는다
        page = catalog.ask(cursor=cursor)
        assert (page["state"], page["refreshing"], page["generated_at"], page["total"]) == ("preparing", True, None, 0)
    assert len(catalog.started) == 1  # 한 번에 하나만
    write_db(catalog.folder, sample_rows())
    assert catalog.ask()["refreshing"] is True
    catalog.started[0](0)
    page = catalog.ask()
    assert (page["state"], page["refreshing"], page["generated_at"]) == ("ready", False, "2026-12-24T03:00:00+00:00")
    assert len(catalog.started) == 1


def test_failure_without_a_list(catalog: Catalog) -> None:
    catalog.ask()
    catalog.started[0](3)
    assert (catalog.ask()["state"], catalog.ask()["refreshing"]) == ("unavailable", False)
    catalog.now += MINUTE - 1
    assert catalog.ask()["state"] == "unavailable"
    catalog.now += 1
    assert catalog.ask(cursor="x")["state"] == "unavailable"  # 이어 읽기는 사용자의 `다시 시도`가 아니다
    assert len(catalog.started) == 1
    assert catalog.ask()["state"] == "preparing"
    catalog.started[1](6)
    catalog.now += 10 * MINUTE
    assert catalog.ask(cursor="x")["state"] == "preparing"
    assert len(catalog.started) == 3


def test_stale_list_is_kept_while_refreshing(sample: Catalog) -> None:
    sample.now += DAY - 1
    assert sample.ask()["refreshing"] is False
    sample.now += 1
    page = sample.ask()
    assert (page["state"], page["refreshing"], bool(page["items"])) == ("ready", True, True)
    sample.started[0](3)
    sample.now += 10 * MINUTE - 1
    page = sample.ask()
    assert (page["state"], page["refreshing"], bool(page["items"])) == ("ready", False, True)
    sample.now += 1
    assert sample.ask()["refreshing"] is True
    write_db(sample.folder, sample_rows(), version="v2", built_at=sample.now)
    sample.started[1](0)
    assert sample.ask()["refreshing"] is False and len(sample.started) == 2


def test_wrong_cursor_still_starts_a_refresh(sample: Catalog) -> None:
    sample.now += DAY
    assert refused(lambda: sample.ask(cursor="x")).code == "invalid_cursor"
    assert len(sample.started) == 1


def test_clock_moved_back(sample: Catalog) -> None:
    sample.now -= 3 * DAY
    assert sample.ask()["refreshing"] is True


def test_another_process_is_building(catalog: Catalog) -> None:
    catalog.ask()
    catalog.started[0](5)  # 실패가 아니므로 기다리지 않는다
    assert catalog.ask()["state"] == "preparing" and len(catalog.started) == 2


def test_success_without_a_readable_list_is_a_failure(catalog: Catalog) -> None:
    catalog.ask()
    write_db(catalog.folder, sample_rows(), schema=2)
    catalog.started[0](0)
    assert catalog.ask()["state"] == "unavailable" and len(catalog.started) == 1


def test_start_that_raises(catalog: Catalog) -> None:
    def broken(done: Callable[[int | None], None]) -> None:
        raise RuntimeError("can't start new thread")

    catalog.start_build = broken
    assert (catalog.ask()["state"], catalog.ask()["refreshing"]) == ("unavailable", False)


def test_list_finished_while_reading(catalog: Catalog, monkeypatch: pytest.MonkeyPatch) -> None:
    catalog.ask()
    real = catalog._read

    def slow(query: Any) -> Any:
        found = real(query)
        if found[0] is None and not catalog.path.exists():
            write_db(catalog.folder, sample_rows())
            catalog.started[0](0)
        return found

    monkeypatch.setattr(catalog, "_read", slow)
    assert catalog.ask()["state"] == "ready" and len(catalog.started) == 1


# -- 깨진 파일 ----------------------------------------------------------------------------------------------------
def test_unreadable_files_are_rebuilt_not_removed(catalog: Catalog) -> None:
    catalog.folder.mkdir(parents=True)
    whole = write_db(catalog.folder, sample_rows()).read_bytes()
    empty = sqlite3.connect(catalog.folder / "other.db")
    empty.execute("PRAGMA user_version = 1")
    empty.close()
    for content in (b"", b"not a database" * 500, whole[:5000], (catalog.folder / "other.db").read_bytes()):
        other = Catalog(catalog.folder)
        other.path.write_bytes(content)
        assert other.ask()["state"] == other.ask(["youtube"])["state"] == "preparing"
        assert len(other.started) == 1
        assert other.path.read_bytes() == content  # 지우거나 고치지 않는다


def test_other_schema_is_no_list(catalog: Catalog) -> None:
    write_db(catalog.folder, sample_rows(), schema=2)
    assert catalog.ask()["state"] == "preparing"


def test_file_broken_in_the_middle(catalog: Catalog) -> None:
    write_db(catalog.folder, [row(f"r{n}", f"note number {n} " + "words " * 60) for n in range(2000)])
    size = catalog.path.stat().st_size
    with open(catalog.path, "r+b") as file:
        file.seek(8192)
        file.write(b"\xff" * (size - 8192))
    states = {catalog.ask(*groups)["state"] for groups in ([], [["note"]], [["글", "note"], ["number"]])}
    assert "preparing" in states and states <= {"preparing", "ready"}  # 오류로 새지 않는다
    assert len(catalog.started) == 1
    write_db(catalog.folder, sample_rows(), version="v2")
    catalog.started[0](0)
    assert catalog.ask()["state"] == catalog.ask(["note"])["state"] == "ready"


def test_unreadable_fresh_list_is_not_fetched_forever(sample: Catalog, monkeypatch: pytest.MonkeyPatch) -> None:
    def broken(self: Any) -> tuple[str, int, str]:
        raise sqlite3.OperationalError("always")

    monkeypatch.setattr(module._Reader, "_search", broken)
    assert sample.ask(["note"])["state"] == "preparing"
    sample.started[0](0)
    assert sample.ask(["note"])["state"] == "unavailable" and len(sample.started) == 1
    assert sample.ask()["state"] == "ready"
    sample.path.unlink()  # 파일이 달라졌으면 기다리지 않는다
    assert sample.ask()["state"] == "preparing"


def test_replaced_while_scrolling(sample: Catalog) -> None:
    cursor = sample.ask(limit=5)["next"]
    write_db(sample.folder, sample_rows()[::-1], version="v2")
    assert refused(lambda: sample.ask(cursor=cursor)).code == "invalid_cursor"
    assert len(sample.walk()[0]) == len(sample_rows())


def test_folder_name_with_special_letters(tmp_path: Path) -> None:
    catalog = Catalog(tmp_path / "집 #1?mode=rw%20&x")
    write_db(catalog.folder, sample_rows())
    assert catalog.ask()["state"] == "ready"


# -- 자식 프로세스 --------------------------------------------------------------------------------------------------
CHILD = """
import json, os, sys, pathlib, time
out = pathlib.Path(sys.argv[sys.argv.index("--out") + 1])
def note(name, value):
    (out.parent / (name + ".tmp")).write_text(json.dumps(value)); os.replace(out.parent / (name + ".tmp"), out.parent / name)
note("started", {"pid": os.getpid(), "argv": sys.argv[1:], "env": dict(os.environ), "isolated": sys.flags.isolated})
"""


@pytest.fixture
def real(tmp_path: Path) -> Iterator[Callable[[str], SkillCatalog]]:
    """만들기 스크립트만 가짜이고 나머지는 진짜인 목록."""

    def make(body: str) -> SkillCatalog:
        script = tmp_path / "child.py"
        script.write_text(CHILD + body, encoding="utf-8")
        catalog = SkillCatalog(tmp_path / "hejo_app")
        catalog.builder, catalog.url, catalog.origins = script, "http://127.0.0.1:9/a", ("http://127.0.0.1:9", "http://localhost:9")
        return catalog

    yield make
    wait_for(lambda: not any(thread.name == "hejo-skill-catalog" for thread in threading.enumerate()))


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def test_child_gets_only_what_it_needs(real: Any, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture) -> None:
    for name in ("GITHUB_TOKEN", "HTTPS_PROXY", "HERMES_DASHBOARD_SESSION_TOKEN", "PYTHONPATH"):
        monkeypatch.setenv(name, "tok_example_secret")
    catalog = real("print('noise'); print('tok_example_stderr', file=sys.stderr); sys.exit(4)")
    asyncio.run(catalog.page(GOOD))
    wait_for(lambda: not catalog._building)
    started = json.loads((catalog.folder / "started").read_text())
    assert started["argv"] == ["--url", "http://127.0.0.1:9/a", "--allow", "http://127.0.0.1:9", "--allow", "http://localhost:9",
                               "--out", str(catalog.path)]
    assert started["isolated"] == 1 and started["pid"] != os.getpid()
    # 뒤의 둘은 macOS와 파이썬이 자식 안에서 스스로 넣는다
    assert set(started["env"]) - {"__CF_USER_TEXT_ENCODING", "LC_CTYPE"} <= {"PATH", "HOME", "TMPDIR"}
    assert asyncio.run(catalog.page(GOOD))["state"] == "unavailable"
    assert "invalid_data (exit 4)" in caplog.text and "tok_example" not in caplog.text


@async_test
async def test_other_requests_answer_during_a_build(real: Any, tmp_path: Path) -> None:
    write_db(tmp_path / "made", sample_rows(), built_at=time.time())
    catalog = real("while not (out.parent / 'go').exists(): time.sleep(0.01)\n"
                   f"os.replace({str(tmp_path / 'made' / 'skill_catalog.db')!r}, out)")
    assert (await catalog.page(GOOD))["state"] == "preparing"
    for _ in range(5):
        before = time.monotonic()
        assert (await catalog.page(GOOD))["state"] == "preparing"
        assert time.monotonic() - before < 1.0
    (catalog.folder / "go").touch()
    while (page := await catalog.page(GOOD))["state"] != "ready" or page["refreshing"]:
        await asyncio.sleep(0.02)
    assert page["total"] == len(sample_rows())


def test_build_outlives_the_request_loop(real: Any) -> None:
    """요청을 받은 이벤트 루프가 닫혀도 만들기는 끝까지 간다."""
    catalog = real("time.sleep(0.2); sys.exit(3)")
    asyncio.run(catalog.page(GOOD))
    wait_for(lambda: not catalog._building)
    assert asyncio.run(catalog.page(GOOD))["state"] == "unavailable"


def test_child_over_time_is_stopped(real: Any) -> None:
    catalog = real("time.sleep(60)")
    catalog.build_seconds = 1.5
    asyncio.run(catalog.page(GOOD))
    wait_for(lambda: not catalog._building)
    if (catalog.folder / "started").exists():  # 아주 바쁘면 시작을 적기도 전에 끝날 수 있다
        assert not alive(json.loads((catalog.folder / "started").read_text())["pid"])
    assert asyncio.run(catalog.page(GOOD))["state"] == "unavailable"


@pytest.mark.parametrize("python", ["", None, "/nowhere/python"])
def test_python_that_cannot_start(real: Any, monkeypatch: pytest.MonkeyPatch, python: str | None) -> None:
    catalog = real("")
    monkeypatch.setattr(sys, "executable", python)
    asyncio.run(catalog.page(GOOD))
    wait_for(lambda: not catalog._building)
    assert asyncio.run(catalog.page(GOOD))["state"] == "unavailable"
    assert not (catalog.folder / "started").exists()


def test_child_ends_when_the_parent_is_killed(real: Any, tmp_path: Path) -> None:
    folder = real("sys.stdin.buffer.read(); note('eof', True)").folder
    parent = subprocess.Popen([sys.executable, "-c", (
        "import asyncio, sys, time; from pathlib import Path\n"
        "from hejo_app.skill_catalog import SkillCatalog\n"
        f"c = SkillCatalog(Path({str(folder)!r})); c.builder = Path({str(tmp_path / 'child.py')!r})\n"
        "c.url, c.origins = 'http://127.0.0.1:9/a', ()\n"
        "asyncio.run(c.page({'groups': [], 'source': None, 'cursor': None, 'limit': 1})); time.sleep(60)")],
        env={**os.environ, "PYTHONPATH": str(PLUGIN)})
    try:
        wait_for((folder / "started").exists)
        time.sleep(0.2)
        assert not (folder / "eof").exists()  # 부모가 사는 동안은 파이프가 열려 있다
        parent.send_signal(signal.SIGKILL)
        wait_for((folder / "eof").exists)
    finally:
        parent.kill()
        parent.wait()


def test_address_constants_are_one_line_each() -> None:
    """격리 시험이 이 두 줄만 바꾼다. 한 줄이 아니면 실제 주소로 나갈 수 있다."""
    source = Path(module.__file__).read_text(encoding="utf-8")
    assert re.findall(r"(?m)^CATALOG_URL = (.+)$", source) == [f'"{module.CATALOG_URL}"']
    assert len(re.findall(r"(?m)^CATALOG_ORIGINS = \(.+\)$", source)) == 1
    assert len(re.findall(r"https://", source)) == 3


# -- 큰 목록(9.2절) ------------------------------------------------------------------------------------------------
BIG = 110_000
# 심는 낱말과 건수. 서로의 앞부분이 아니고 만들어 낸 말(모두 자음+모음)에는 q가 없다.
PLANTED = {"qone": 1, "qfew": 1_300, "qmany": 17_000, "qedge": 20_000, "qover": 20_001, "qflood": 85_000}
NAME_SIZES = [(0, 3), (.1, 8), (.5, 17), (.9, 30), (.99, 65), (1, 200)]
TEXT_SIZES = [(0, 10), (.1, 45), (.5, 156), (.9, 299), (.99, 500), (1, 500)]


def big_rows() -> list[Row]:
    """실제 목록의 길이 분포와 출처 비율을 따른 가짜 줄. 흔한 낱말은 흔하고 드문 낱말은 드물다."""
    pick = random.Random(7)
    syllables = [c + v for c in "bdfghjklmnprstvw" for v in "aeiou"]
    vocabulary = ["".join(pick.choices(syllables, k=pick.choice((1, 2, 2, 3, 3, 4)))) for _ in range(20_000)]
    pool = iter(pick.choices(vocabulary, cum_weights=list(itertools.accumulate(1 / (n + 3) for n in range(20_000))), k=4_500_000))
    planted: list[list[str]] = [[] for _ in range(BIG)]
    for word, count in PLANTED.items():
        for n in pick.sample(range(BIG), count):
            planted[n].append(word)

    def size(points: list[tuple[float, int]]) -> int:
        at = pick.random()
        return next(int(low + (high - low) * (at - a) / (b - a)) for (a, low), (b, high) in zip(points, points[1:]) if at <= b)

    def text(first: list[str], length: int) -> list[str]:
        words, total = list(first), sum(len(word) + 1 for word in first)
        while total < length:
            words.append(next(pool))
            total += len(words[-1]) + 1
        return words

    rows: list[Row] = []
    for n in range(BIG):
        bare = n >= BIG - 17_951  # skills.sh의 줄에는 설명이 없다
        source = "skills.sh" if bare else "github" if n < 1_260 else {0: "lobehub", 1: "browse-sh"}.get(n % 200, "clawhub")
        name = "-".join(text(planted[n] if bare else [], size(NAME_SIZES)))[:200]
        description = "" if bare else " ".join(text(planted[n], size(TEXT_SIZES)))[:500]
        rows.append((f"{source}/{name}-{n}", name, description, source, "trusted" if n < 765 else "community",
                     "example/skills" if n % 3 == 0 else None, " ".join(text([], 20))))
    return rows


@pytest.fixture(scope="module")
def big(tmp_path_factory: pytest.TempPathFactory) -> Iterator[Catalog]:
    catalog = Catalog(tmp_path_factory.mktemp("big") / "hejo_app")
    write_db(catalog.folder, big_rows())
    yield catalog
    catalog.path.unlink()


@pytest.fixture
def statements(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """조회가 실제로 돌린 SQL(값을 채운 모양)."""
    seen: list[str] = []
    connect = sqlite3.connect

    def traced(*args: Any, **kwargs: Any) -> sqlite3.Connection:
        conn = connect(*args, **kwargs)
        conn.set_trace_callback(seen.append)
        return conn

    monkeypatch.setattr(sqlite3, "connect", traced)
    return seen


QUESTIONS: list[tuple[str, list[list[str]], str | None, int]] = [
    ("둘러보기", [], None, BIG), ("출처 하나", [], "clawhub", 89_881),
    *((f"{word} 섞어서", [["유튜브", word]], None, count) for word, count in PLANTED.items()),
    *((f"{word} 하나만", [[word]], None, count) for word, count in PLANTED.items()),
    ("넓은 검색을 출처로 좁힘", [["유튜브", "qflood"]], "github", -1),
    ("흔한 말 둘", [["유튜브", "qflood"], ["요약", "qmany"]], None, -1),
    ("하나라도", [["유튜브", "qflood"], ["없는말"]], None, 85_000),
]


@pytest.mark.parametrize(("groups", "source", "total"), [q[1:] for q in QUESTIONS], ids=[q[0] for q in QUESTIONS])
def test_big_list_is_fast(big: Catalog, groups: list[list[str]], source: str | None, total: int,
                          record_property: Callable[[str, object], None]) -> None:
    page = big.ask(*groups, source=source)
    assert total in (-1, page["total"])
    for cursor in {None, page["next"]}:
        times = []
        for _ in range(5):
            before = time.perf_counter()
            big.ask(*groups, source=source, cursor=cursor)
            times.append((time.perf_counter() - before) * 1000)
        record_property("milliseconds", [round(value, 1) for value in times])
        print(f"{groups} {source} {'첫 쪽' if cursor is None else '다음 쪽'}: {min(times):.1f}~{max(times):.1f}ms")
        assert min(times) < 200


@pytest.mark.parametrize("word", ["qedge", "qover"])
def test_both_sides_of_the_wide_line_read_to_the_end(big: Catalog, word: str) -> None:
    seen, requests = big.walk(["유튜브", word])
    assert len(seen) == len(set(seen)) == PLANTED[word]
    assert requests == -(-PLANTED[word] // 100)
    if word == "qover":  # 정해진 순서(신뢰 먼저)다. 식별자 끝의 번호가 그 순서다
        numbers = [int(identifier.rsplit("-", 1)[1]) for identifier in seen]
        assert numbers == sorted(numbers)


def test_score_is_skipped_only_for_wide_searches(big: Catalog, statements: list[str]) -> None:
    for word, scored in (("qedge", True), ("qover", False), ("qflood", False)):
        for groups in ([[word]], [["유튜브", word]]):
            statements.clear()
            cursor = big.ask(*groups)["next"]
            big.ask(*groups, cursor=cursor)
            assert any("bm25" in sql for sql in statements) is scored


def test_reading_uses_indexes_and_never_skips_rows(big: Catalog, statements: list[str]) -> None:
    for groups, source in (([], None), ([], "clawhub"), ([["유튜브", "qmany"]], "clawhub"), ([["qflood"]], None)):
        cursor = big.ask(*groups, source=source)["next"]
        assert big.ask(*groups, source=source, cursor=cursor)["items"]
    assert statements and not any(re.search(r"\boffset\b", sql, re.IGNORECASE) for sql in statements)
    reads = [sql for sql in statements if re.search(r"^SELECT .* FROM skills\b", sql)]
    plans = Counter()
    with sqlite3.connect(big.path) as conn:
        for sql in reads:
            plan = " / ".join(step[3] for step in conn.execute(f"EXPLAIN QUERY PLAN {sql}"))
            assert "TEMP B-TREE" not in plan
            assert "SEARCH skills USING" in plan or "SCAN skills USING COVERING INDEX skills_source" in plan, plan
            plans["index" if "skills_source (source=? AND id>?)" in plan else "other"] += 1
    conn.close()
    assert plans["index"] == 2  # 출처를 고른 둘러보기 두 쪽
