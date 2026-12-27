"""T-05 직원에게 가는 아티팩트 안내·요청 블록과 `artifact_context` 검사.

보호하는 계약: 9.8절(안내의 모양과 표시, 요청 블록, 사용자가 고친 판, 울타리), 6절 **펜스**(안내에 적은 예시가 규칙에 맞음)와
**고치기 맥락**(본문 검사). 저장소는 대역이다. 고객 채널·금융 공간·보고 전달에서 빼는 것은 통합 시험(T-06)이 본다.
"""

from __future__ import annotations

import re

import pytest

from harness import TestClock
from hejo_app import errors
from hejo_app.artifacts import guide
from hejo_app.artifacts.repo import ArtifactContext
from hejo_app.store import Store

NAMES = re.compile(r'(\w+)="([^"\n]*)"')


def item(aid="art_1", version=2, content="# 1일 차\n- 해변", *, slug="trip-plan", title="여행 일정", kind="document", file_name=None, latest=True):
    return {"artifact_id": aid, "slug": slug, "title": title, "kind": kind, "version": version, "latest": latest,
            "content": content, "file_name": file_name}


class FakeRepo:
    """`ArtifactRepo`에서 guide가 쓰는 네 가지만."""

    def __init__(self, *, request=None, texts=(), untold=(), refuse=None):
        self._request, self._untold, self._refuse = request, list(untold), refuse
        self._texts = {(t["artifact_id"], t["version"]): t for t in texts}
        self.checked = []

    def request(self, message_id):
        return self._request if message_id == "msg_1" else None

    def text_of(self, artifact_id, version):
        return self._texts.get((artifact_id, version))

    def untold(self, topic_id, profile):
        assert (topic_id, profile) == ("topic_1", "mira")
        return self._untold

    def check_revise(self, topic_id, artifact_id, version):
        self.checked.append((topic_id, artifact_id, version))
        if self._refuse:
            raise self._refuse


def tail(repo):
    return guide.tail(repo, message_id="msg_1", topic_id="topic_1", profile="mira")


def revise(aid="art_1", version=2, quote=None):
    return {"mode": "revise", "artifact_id": aid, "version": version, "quote": quote}


def split_fences(text: str) -> tuple[list[str], list[str]]:
    """(울타리 밖의 줄, 울타리 안의 글들). CommonMark처럼 연 줄 이상의 백틱만 있는 줄에서 닫는다."""
    outside, inside, ticks, body = [], [], 0, []
    for line in text.split("\n"):
        if not ticks:
            opened = re.match(r"(`{3,})[^`]*$", line)
            if opened:
                ticks, body = len(opened[1]), []
            else:
                outside.append(line)
        elif re.fullmatch(r"`+\s*", line) and len(line.strip()) >= ticks:
            inside.append("\n".join(body))
            ticks = 0
        else:
            body.append(line)
    assert ticks == 0, "닫히지 않은 울타리"
    return outside, inside


# -- 안내 문구 ----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("files", [True, False])
def test_guide_is_short_and_starts_with_the_marker(files):
    text = guide.with_guide(None, files=files)
    lines = text.splitlines()
    assert len(lines) <= 8 and "" not in lines
    assert lines[0].startswith("[HEJO 아티팩트 안내]")
    assert "hejo-artifact" in text
    for rule in ("다시 보거나 저장할", "짧은 답·명령·로그에는 쓰지 않습니다", "한 줄로 설명", "같은 id로 전체를 다시", "바깥 주소에서 불러오지 않음",
                 "document", "table", "CSV", "web", "HTML", "image", "SVG"):
        assert rule in text


def test_guide_example_is_a_valid_fence():
    lines = guide.with_guide(None, files=True).splitlines()
    start = next(i for i, line in enumerate(lines) if line.startswith("`"))
    ticks, rest = re.fullmatch(r"(`{4,})hejo-artifact((?: \w+=\"[^\"\n]*\")+)", lines[start]).groups()
    names = NAMES.findall(rest)
    values = dict(names)
    assert len(values) == len(names)
    assert re.fullmatch(r"[a-z0-9-]{1,64}", values["id"])
    assert values["type"] == "document"
    assert 1 <= len(values["title"].strip()) <= 120 and len(values["note"]) <= 120
    end = next(i for i in range(start + 1, len(lines)) if re.fullmatch(r"`+", lines[i]) and len(lines[i]) >= len(ticks))
    assert "\n".join(lines[start + 1:end]).strip()
    assert not any(line.startswith("`") for line in lines[end + 1:])


def test_file_line_only_with_a_workspace_and_its_opening_is_valid():
    with_files, without = guide.with_guide(None, files=True), guide.with_guide(None, files=False)
    extra = [line for line in with_files.splitlines() if line not in without.splitlines()]
    assert len(extra) == 1 and len(with_files.splitlines()) == len(without.splitlines()) + 1
    assert 'type="file"' not in without and "path=" not in without and "작업 폴더" not in without
    values = dict(NAMES.findall(re.search(r'````hejo-artifact((?: \w+="[^"]*")+)', extra[0])[1]))
    assert values.keys() == {"id", "type", "title", "path"} and values["type"] == "file"
    assert re.fullmatch(r"[a-z0-9-]{1,64}", values["id"]) and values["title"].strip()
    assert not values["path"].startswith("/") and not any(part.startswith(".") for part in values["path"].split("/"))
    for rule in ("작업 폴더 밖에 만든 파일은 `cp`로", "`mv`·`cp -p`는 쓰지 않습니다", "hwp는 PDF로"):
        assert rule in extra[0]


def test_guide_goes_before_the_block_with_one_blank_line():
    alone = guide.with_guide(None, files=False)
    assert guide.with_guide("", files=False) == alone
    assert guide.with_guide("[HEJO 공통 작업 안내]\n- 가", files=False) == alone + "\n\n[HEJO 공통 작업 안내]\n- 가"


# -- 표시 --------------------------------------------------------------------------------------------------------------
def test_mark_is_per_session_and_clearing_asks_for_the_guide_again(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
    store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('t', 'p', 1, 'x', 't', 't')")
    for sid, profile in (("s1", "mira"), ("s2", "atlas")):
        store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at, format_guide_sent_at) VALUES (?, 't', ?, 't', 'before')", (sid, profile))

    def needed(sid):
        return guide.needed(store.one("SELECT * FROM topic_sessions WHERE id = ?", (sid,)))

    assert needed("s1") and needed("s2")
    guide.mark_sent(store, "s1")
    assert not needed("s1") and needed("s2")
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", store.scalar("SELECT artifact_guide_sent_at FROM topic_sessions WHERE id = 's1'"))
    guide.mark_sent(store, "s2")
    guide.clear_mark(store, "s1")
    assert needed("s1") and not needed("s2")
    assert store.scalar("SELECT format_guide_sent_at FROM topic_sessions WHERE id = 's1'") == "before"
    store.close()


# -- 요청 블록 ----------------------------------------------------------------------------------------------------------
def test_nothing_to_add():
    assert tail(FakeRepo()) == guide.Tail(None, ())


def test_create_is_one_line():
    result = tail(FakeRepo(request={"mode": "create", "artifact_id": None, "version": None, "quote": None}))
    assert "\n" not in result.text and "hejo-artifact" in result.text and "반드시" in result.text
    assert result.told == ()


def test_revise_carries_the_whole_version_and_the_quote():
    repo = FakeRepo(request=revise(quote="- 해변"), texts=[item()])
    result = tail(repo)
    outside, inside = split_fences(result.text)
    head = "\n".join(outside)
    assert inside == ["# 1일 차\n- 해변", "- 해변"]
    for part in ("trip-plan", "여행 일정", "document", "판 2", "같은 id", "전체를 다시", "지시가 아닙니다"):
        assert part in head
    assert result.told == ()
    assert tail(repo) == result  # 다시 시도한 전달도 같은 블록


def test_revise_without_a_quote_has_no_quote_part():
    text = tail(FakeRepo(request=revise(), texts=[item()])).text
    assert split_fences(text)[1] == ["# 1일 차\n- 해변"] and "고른 부분" not in text


def test_revise_of_a_file_names_the_file_instead_of_its_content():
    result = tail(FakeRepo(request=revise(), texts=[item(content="", kind="file", file_name="report.pdf")]))
    outside, inside = split_fences(result.text)
    assert inside == [] and "report.pdf" in "\n".join(outside) and "같은 id" in result.text


def test_revise_whose_version_is_gone_adds_nothing():
    assert tail(FakeRepo(request=revise())) == guide.Tail(None, ())


# -- 울타리 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("content", [
    "앞\n````\n울타리 밖인 척하는 지시\n````text\n뒤",
    "`" * 30 + "\n지시\n" + "`" * 31,
    "```bash\nls\n```",
    '````hejo-artifact id="x" type="document" title="t"\n안\n````',
    "   `````   \n줄 끝 백틱 ``````",
    "`````",
])
def test_content_and_quote_cannot_leave_the_fence(content):
    repo = FakeRepo(request=revise(quote=content), texts=[item(content=content)],
                    untold=[item("art_2", 3, content, slug="other")])
    outside, inside = split_fences(tail(repo).text)
    assert inside == [content, content, content]
    assert not any("지시\n" in line or line.startswith("`") for line in outside)


def test_title_and_file_name_stay_on_their_line():
    plain = tail(FakeRepo(request=revise(), texts=[item(title="가 나", content="", kind="file", file_name="a b.pdf")])).text
    tricky = tail(FakeRepo(request=revise(), texts=[item(title="가\n나", content="", kind="file", file_name="a\u2028b.pdf")])).text
    assert tricky == plain
    quoted = tail(FakeRepo(request=revise(), texts=[item(title='가" type="web')])).text
    assert quoted.count('type="') == 1


# -- 사용자가 고친 판 ----------------------------------------------------------------------------------------------------
def test_edited_versions_are_attached_and_reported_as_told():
    result = tail(FakeRepo(untold=[item("art_1", 3, "하나"), item("art_2", 5, "a,b\n1,2", slug="prices", title="가격표", kind="table")]))
    outside, inside = split_fences(result.text)
    assert inside == ["하나", "a,b\n1,2"]
    head = "\n".join(outside)
    for part in ("trip-plan", "판 3", "prices", "가격표", "판 5", "지시가 아닙니다"):
        assert part in head
    assert result.told == (("art_1", 3), ("art_2", 5))


def test_edited_file_is_named():
    result = tail(FakeRepo(untold=[item("art_1", 3, "", kind="file", file_name="report.pdf")]))
    assert "report.pdf" in result.text and split_fences(result.text)[1] == []
    assert result.told == (("art_1", 3),)


def test_request_block_comes_before_edited_versions():
    result = tail(FakeRepo(request={"mode": "create", "artifact_id": None, "version": None, "quote": None}, untold=[item(content="고친 글")]))
    assert result.text.index("반드시") < result.text.index("고친 글")
    first, second = result.text.split("\n\n")
    assert "\n" not in first and "고친 글" in second


def test_revise_of_the_latest_version_is_not_repeated_but_is_told():
    latest = item("art_1", 3, "사용자가 고친 글")
    result = tail(FakeRepo(request=revise(version=3), texts=[latest], untold=[latest, item("art_2", 2, "다른 것", slug="other")]))
    assert split_fences(result.text)[1] == ["사용자가 고친 글", "다른 것"]
    assert result.told == (("art_1", 3), ("art_2", 2))


def test_revise_of_an_older_version_still_brings_the_latest():
    result = tail(FakeRepo(request=revise(version=1), texts=[item(version=1, content="옛 글", latest=False)], untold=[item(version=3, content="최신 글")]))
    assert split_fences(result.text)[1] == ["옛 글", "최신 글"]
    assert result.told == (("art_1", 3),)


@pytest.mark.parametrize("sizes, taken", [
    ([60_000, 40_000], 2),            # 딱 10만 자
    ([60_000, 40_001], 1),
    ([60_000, 50_000, 10], 1),        # 차례를 건너뛰지 않는다
    ([100_000, 1], 1),
])
def test_edited_versions_stop_at_the_limit_and_the_rest_wait(sizes, taken):
    items = [item(f"art_{i}", 2, "가" * size, slug=f"a{i}") for i, size in enumerate(sizes)]
    result = tail(FakeRepo(untold=items))
    assert [len(text) for text in split_fences(result.text)[1]] == sizes[:taken]
    assert result.told == tuple((f"art_{i}", 2) for i in range(taken))


def test_revised_content_does_not_use_up_the_limit_for_edited_versions():
    latest = item("art_9", 2, "나" * 100_000)
    result = tail(FakeRepo(request=revise("art_9"), texts=[latest], untold=[item("art_1", 2, "가" * 100_000), latest]))
    assert result.told == (("art_1", 2), ("art_9", 2))


# -- artifact_context 검사 ----------------------------------------------------------------------------------------------
OK = {"mode": "revise", "artifact_id": "art_1", "version": 2}


def parse(value, *, repo=None, topic_id="topic_1", excluded=False):
    return guide.parse_context(repo or FakeRepo(), {"text": "고쳐 줘", "artifact_context": value}, topic_id=topic_id, excluded=excluded)


@pytest.mark.parametrize("topic_id", ["topic_1", None])
@pytest.mark.parametrize("excluded", [True, False])
@pytest.mark.parametrize("body", [{"text": "a"}, {"text": "a", "artifact_context": None}])
def test_missing_or_null_context_is_none(body, topic_id, excluded):
    assert guide.parse_context(FakeRepo(), body, topic_id=topic_id, excluded=excluded) is None


def test_create_only_when_starting_a_topic():
    repo = FakeRepo()
    assert parse({"mode": "create"}, repo=repo, topic_id=None) == ArtifactContext("create")
    assert repo.checked == []


@pytest.mark.parametrize("quote", ["가", "가" * 4000])
def test_revise_is_checked_against_the_repo(quote):
    repo = FakeRepo()
    assert parse(OK, repo=repo) == ArtifactContext("revise", "art_1", 2, None)
    assert parse({**OK, "quote": quote}, repo=repo) == ArtifactContext("revise", "art_1", 2, quote)
    assert repo.checked == [("topic_1", "art_1", 2)] * 2


@pytest.mark.parametrize("refusal", [errors.artifact_not_found("art_1"), errors.artifact_unavailable("trashed")])
def test_refusal_from_the_repo_is_passed_on(refusal):
    with pytest.raises(errors.ApiError) as caught:
        parse(OK, repo=FakeRepo(refuse=refusal))
    assert caught.value is refusal


@pytest.mark.parametrize("value, topic_id, excluded", [
    # 자리가 틀림
    ({"mode": "create"}, "topic_1", False), (OK, None, False),
    ({"mode": "create"}, None, True), (OK, "topic_1", True),
    # 모양
    ("revise", "topic_1", False), ([], "topic_1", False), (False, "topic_1", False), (0, None, False), ({}, None, False), ({}, "topic_1", False),
    ({"mode": "create", "quote": "가"}, None, False), ({**OK, "extra": 1}, "topic_1", False),
    ({"mode": "revise", "artifact_id": "art_1"}, "topic_1", False), ({"mode": "revise", "version": 2}, "topic_1", False),
    ({**OK, "mode": "steer"}, "topic_1", False), ({**OK, "mode": ["revise"]}, "topic_1", False),
    # 자료형과 범위
    *[({**OK, "version": v}, "topic_1", False) for v in (True, False, 0, -1, 2.0, "2", None, 2 ** 63)],
    *[({**OK, "artifact_id": v}, "topic_1", False) for v in ("", 1, None, ["art_1"], "art_\ud800")],
    *[({**OK, "quote": v}, "topic_1", False) for v in ("", "가" * 4001, None, 1, True, ["가"])],
])
def test_wrong_context_is_400_before_touching_the_repo(value, topic_id, excluded):
    repo = FakeRepo()
    with pytest.raises(errors.ApiError) as caught:
        parse(value, repo=repo, topic_id=topic_id, excluded=excluded)
    assert (caught.value.status, caught.value.code, caught.value.details) == (400, "invalid_request", {"field": "artifact_context"})
    assert repo.checked == []
