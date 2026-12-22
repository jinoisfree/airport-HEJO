"""T-01: 답 글에서 아티팩트 찾기(공통 사례 `docs/artifact-fence-cases.json`)와 끝난 답에서 저장."""

import json
import logging
import sqlite3
import time
from pathlib import Path

import pytest

from hejo_app.artifacts import fence, intake
from hejo_app.artifacts.files import FileBlob, FileRejected
from hejo_app.artifacts.repo import NewVersion

CASES = json.loads((Path(__file__).resolve().parents[2] / "docs/artifact-fence-cases.json").read_text("utf-8"))["cases"]


def expand(case, value):
    repeat = case.get("repeat")
    return value.replace(repeat["token"], repeat["char"] * repeat["count"]) if repeat else value


def outside(text, fences):
    """아티팩트로 본 펜스의 줄을 뺀 나머지. `start`·`end`가 맞는지 함께 본다."""
    kept, position = [], 0
    for line in text.split("\n"):
        if not any(f.start <= position <= f.end for f in fences):
            kept.append(line.removesuffix("\r"))
        position += len(line) + 1
    return "\n".join(kept)


def marked(slug, body="안", *, kind="document", title="t", extra="", ticks="````"):
    return f'{ticks}hejo-artifact id="{slug}" type="{kind}" title="{title}"{extra}\n{body}\n{ticks}'


# -- 공통 사례 ---------------------------------------------------------------------------------------------
@pytest.mark.parametrize("case", CASES, ids=[c["name"] for c in CASES])
def test_shared_cases(case):
    text = expand(case, case["text"])
    found = fence.scan(text)
    got = [{key: getattr(f, key) for key in ("slug", "kind", "title", "note", "content", "path", "detected")} for f in found]
    # 10만 자 사례가 실패해도 비교 글이 쏟아지지 않게 참·거짓만 본다.
    same = got == [{**e, "content": expand(case, e["content"])} for e in case["expected"]]
    assert same, [(g["slug"], g["title"], len(g["content"])) for g in got]
    assert (outside(text, found) == expand(case, case["outside"])) is True
    assert fence.parse(text) == [f for f in found if not f.detected]
    assert fence.detect(text, fence.parse(text)) == [f for f in found if f.detected]


# -- 사례 파일에 없는 계약 문장 ------------------------------------------------------------------------------
def test_positions_point_at_the_original_text():
    block = marked("a", "가\r\n나").replace('"t"\n', '"t"\r\n')
    text = f"😀 앞\r\n{block}\r\n뒤"
    [found] = fence.scan(text)
    assert text[found.start:found.end] == block
    assert found.content == "가\n나"


def test_limits_count_code_points():
    fits = marked("a", title="😀" * 120, extra=f' note="{"😀" * 120}"')
    assert [f.title for f in fence.scan(fits)] == ["😀" * 120]
    assert fence.scan(marked("a", title="😀" * 121)) == []
    assert fence.scan(marked("a", extra=f' note="{"😀" * 121}"')) == []
    assert [f.slug for f in fence.scan(marked("a" * 64))] == ["a" * 64]


def test_invalid_fence_is_skipped_as_a_code_block():
    broken = marked("Bad Id", "```html\n<html></html>\n```")
    assert [f.slug for f in fence.scan(f"{broken}\n{marked('ok')}")] == ["ok"]


def test_invalid_fences_do_not_use_up_the_limit():
    text = "\n".join([marked("Bad Id")] * 10 + [marked("ok")])
    assert [f.slug for f in fence.scan(text)] == ["ok"]


def test_inline_code_line_does_not_open_a_block():
    assert [f.slug for f in fence.scan(f"```ls``` 를 실행했어요.\n{marked('a', title='`ls` 설명')}")] == ["a"]


def test_detected_fills_only_the_remaining_room_from_the_front():
    svgs = "\n".join(f"```svg\n<svg><title>{n}</title></svg>\n```" for n in range(4))
    text = svgs + "\n" + "\n".join(marked(f"a{n}") for n in range(8))
    found = fence.scan(text)
    assert [f.title for f in found if f.detected] == ["0", "1"]
    assert len(found) == 10


def test_detected_id_avoids_marked_id():
    # 앞 8자리는 사례 파일의 '그림'과 같다.
    text = f"```svg\n<svg/>\n```\n{marked('image-c143fe9e')}"
    assert [f.slug for f in fence.scan(text)] == ["image-c143fe9e-2", "image-c143fe9e"]


def test_detected_title_is_cut_and_content_limit_applies():
    [found] = fence.scan(f"```html\n<html><TITLE lang='ko'>{'가' * 130}</TITLE></html>\n```")
    assert found.title == "가" * 120
    assert fence.scan(f"```html\n<html>{'가' * 100_000}</html>\n```") == []


@pytest.mark.parametrize("text", [
    "`" * 400_000,
    "```\n" * 100_000,
    "````\n```\n" * 50_000,
    "".join("`" * n + "\n" for n in range(3, 900)),
    "````hejo-artifact " + 'a="' * 130_000,
    "````hejo-artifact" + " " * 400_000 + "x\n````",
    "````hejo-artifact " + "a" * 400_000 + "\n````",
    '````hejo-artifact id="a" type="document" title="t"\n' * 8_000,
    "```html\n<html>" + "<title " * 14_000 + "\n```",
    "```html\n<html>" + "<title>" * 14_000 + "\n```",
    "```html\n<html><title>" + "</title " * 12_000 + "\n```",
    "```html\n<html><title>" + " " * 99_000 + "\n```",
], ids=range(12))
def test_hostile_text_finishes_quickly(text):
    began = time.process_time()      # 다른 일로 바쁜 기기에서도 흔들리지 않게 CPU 시간으로 잰다
    fence.scan(text)
    assert time.process_time() - began < 1.0


# -- 저장 -------------------------------------------------------------------------------------------------
class FakeRepo:
    def __init__(self, result=0, error=None):
        self.result, self.error, self.calls = result, error, []

    def record(self, **kwargs):
        self.calls.append(kwargs)
        if self.error:
            raise self.error
        return self.result


def file_fence(slug, path="out/a.pdf"):
    return marked(slug, kind="file", extra=f' path="{path}"')


def save(repo, text, blobs=None):
    return intake.record_reply(repo, topic_id="top_1", profile="mira", message_id="msg_1", text=text, blobs=blobs or {})


def test_file_fences_takes_the_first_three_files_only():
    text = "\n".join([marked("doc"), *(file_fence(f"f{n}", f"out/{n}.pdf") for n in range(4))])
    assert [(f.slug, f.path) for f in intake.file_fences(text)] == [("f0", "out/0.pdf"), ("f1", "out/1.pdf"), ("f2", "out/2.pdf")]
    assert intake.file_fences(marked("doc")) == []


def test_record_passes_everything_in_reply_order():
    blob = FileBlob("a.pdf", "application/pdf", b"%PDF")
    repo = FakeRepo(result=3)
    text = "\n".join(["```svg\n<svg/>\n```", file_fence("f"), marked("doc", "본문", title="제목", extra=' note="설명"')])
    assert save(repo, text, {"f": blob}) == 3
    assert repo.calls == [{"topic_id": "top_1", "profile": "mira", "message_id": "msg_1", "items": [
        NewVersion("image-c143fe9e", "image", "그림", "", "<svg/>"),
        NewVersion("f", "file", "t", "", "", blob),
        NewVersion("doc", "document", "제목", "설명", "본문"),
    ]}]


def test_missing_and_rejected_files_are_left_out():
    repo = FakeRepo(result=1)
    text = "\n".join([file_fence("gone"), file_fence("no"), marked("doc")])
    assert save(repo, text, {"no": FileRejected("too_large")}) == 1
    assert [item.slug for item in repo.calls[0]["items"]] == ["doc"]


def test_same_id_twice_saves_the_first():
    repo = FakeRepo(result=1)
    save(repo, f"{marked('a', '1')}\n{marked('a', '2')}")
    assert [(item.slug, item.content) for item in repo.calls[0]["items"]] == [("a", "1")]


@pytest.mark.parametrize("text", ["그냥 답입니다.", file_fence("f"), marked("a").removesuffix("````")])
def test_nothing_to_save_does_not_touch_the_store(text):
    repo = FakeRepo()
    assert save(repo, text) == 0
    assert repo.calls == []


@pytest.mark.parametrize("error", [sqlite3.OperationalError("비밀 제목 비밀 본문"), ValueError("비밀 제목 비밀 본문")])
def test_failure_is_swallowed_and_logs_only_the_kind(caplog, error):
    caplog.set_level(logging.DEBUG)
    assert save(FakeRepo(error=error), marked("secret-id", "비밀 본문", title="비밀 제목")) == 0
    assert type(error).__name__ in caplog.text
    logged = caplog.text + "".join(str(r.args) + str(r.exc_info) for r in caplog.records)
    for private in ("비밀", "secret-id"):
        assert private not in logged


def test_broken_blobs_do_not_escape(caplog):
    assert intake.record_reply(FakeRepo(), topic_id="t", profile="p", message_id="m", text=file_fence("f"), blobs=None) == 0
    assert "AttributeError" in caplog.text
