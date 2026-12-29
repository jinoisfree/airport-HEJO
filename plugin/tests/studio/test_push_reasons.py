"""막힌 이유 문장이 계약의 코드를 모두 덮고 계획의 푸는 방법과 맞는지 본다."""
import json
import re
from pathlib import Path

import pytest

from hejo_app.studio.development.push_reasons import reasons, relay

EXAMPLE = Path(__file__).parents[3] / "docs/api-examples/plugin/studio-jobs-post-prepare-push-blocked.json"
# 사용자가 그 Paseo 대화에 직접 지시해서 푸는 이유
TELL = ["remote_moved", "base_moved", "head_moved", "uncommitted_changes", "outside_paths", "multiple_targets",
        "outside_target", "no_changes"]
# 붙여 넣을 말이 없는 이유와 할 일에 있어야 하는 말
DO = {
    "shared_checkout": ["끝날 때까지 기다"],
    "remote_unknown": ["서버", "네트워크", "git 로그인"],
    "remote_mismatch": ["서버", "작업 폴더", "푸시 주소", "HTTPS", "SSH"],
    "remote_changed": ["서버", "작업 폴더", "원격 주소", "새로 승인"],
    "remote_unreported": ["서버", "Paseo", "업데이트"],
    "not_a_repository": ["서버", "폴더"],
    "wrong_branch": ["서버", "main 브랜치"],
    "no_device": ["설정", "AI 개발실", "등록"],
    "too_many_devices": ["설정", "AI 개발실", "해제"],
}
CONTRACT = ["head_moved", "wrong_branch", "uncommitted_changes", "outside_paths", "no_changes", "shared_checkout",
            "base_moved", "remote_moved", "remote_unknown", "remote_mismatch", "remote_changed", "remote_unreported",
            "not_a_repository", "multiple_targets", "outside_target", "no_device", "too_many_devices"]


def one(code, branch="main"):
    (item,) = reasons([code], branch)
    assert list(item) == ["code", "title", "action", "say"] and item["code"] == code
    return item


def plain(text):
    """코드 글자, 경로, 주소, 커밋 해시, 채우지 않은 자리가 없다."""
    assert not re.search(r"[A-Za-z]_[A-Za-z]|/|\\|[0-9a-f]{7,}|[{}]", text), text


def test_every_contract_code_has_its_own_sentence():
    assert sorted(TELL + list(DO)) == sorted(CONTRACT)
    unknown = one("something_new")["title"]
    titles = [one(code)["title"] for code in CONTRACT]
    assert len(set(titles)) == len(CONTRACT) and unknown not in titles


@pytest.mark.parametrize("code", CONTRACT + ["something_new"])
def test_sentences_are_plain_and_polite(code):
    item = one(code)
    for text in filter(None, (item["title"], item["action"], item["say"])):
        plain(text)
    assert item["title"].endswith("요.") and item["action"].endswith("세요.")


def test_sentences_match_the_contract_example():
    push = json.loads(EXAMPLE.read_text())["response"]["push"]
    assert reasons([item["code"] for item in push["reasons"]], push["branch"]) == push["reasons"]


@pytest.mark.parametrize("code", TELL)
def test_reasons_solved_by_telling_the_developer(code):
    item = one(code)
    assert "아래 문장을 이 개발의 Paseo 대화에 보내" in item["action"]
    assert item["say"].endswith("푸시 대상을 다시 보고해 줘.") and "\n" not in item["say"]


@pytest.mark.parametrize("code", ["remote_moved", "base_moved"])
def test_falling_behind_is_solved_by_catching_up_and_testing(code):
    assert "최신 main에 맞추고 시험한 뒤" in one(code)["say"]


@pytest.mark.parametrize("code", DO)
def test_reasons_with_nothing_to_paste(code):
    item = one(code)
    assert item["say"] is None
    assert all(word in item["action"] for word in DO[code])


def test_branch_name_comes_from_the_argument():
    text = json.dumps(reasons(CONTRACT, "release"), ensure_ascii=False)
    assert "최신 release에 맞추고" in text and "main" not in text


def test_only_the_chat_text_marks_the_branch_name():
    """검토 창은 문장을 서식 없이 그리므로 이름을 그대로 받고, 서식을 푸는 대화 글에서만 기호 앞에 `\\`가 붙는다."""
    items = reasons(["remote_moved"], "feature/_draft_")
    assert "원격 feature/_draft_이" in items[0]["title"] and "\\" not in json.dumps(items, ensure_ascii=False)
    text = relay(items)
    assert "원격 feature/\\_draft\\_이" in text and "/_" not in text


def test_order_does_not_depend_on_the_input():
    items = reasons(CONTRACT, "main")
    assert reasons(reversed(CONTRACT + CONTRACT), "main") == items
    assert sorted(item["code"] for item in items) == sorted(CONTRACT)
    assert reasons([], "main") == []


def test_unknown_code_is_kept_but_never_shown():
    items = reasons(["something_new", "remote_moved"], "main")
    assert [item["code"] for item in items] == ["remote_moved", "something_new"]
    assert items[1]["say"] is None
    assert "something" not in items[1]["title"] + items[1]["action"]


def test_relay_lists_reasons_and_what_to_do_on_separate_lines():
    items = reasons(["remote_moved", "no_device"], "main")
    text = relay(items)
    lines = [line.strip("- ") for line in text.splitlines()]
    for item in items:
        assert item["title"] in lines and f"할 일: {item['action']}" in lines
    # "아래 문장"이 가리키는 글은 이유들보다 뒤에 있다.
    assert lines[-1] == items[0]["say"]


def test_relay_of_everything_is_plain():
    text = relay(reasons(CONTRACT + ["something_new"], "main"))
    for line in text.splitlines():
        plain(line)


def test_relay_shows_the_same_sentence_once():
    items = reasons(["multiple_targets", "outside_target", "new_one", "new_two"], "main")
    assert items[0]["say"] == items[1]["say"]
    text = relay(items)
    assert text.count(items[0]["say"]) == 1
    assert text.count(items[2]["title"]) == 1
    assert items[0]["title"] in text and items[1]["title"] in text


def test_relay_without_anything_to_paste_has_no_paste_section():
    assert "보낼 문장" not in relay(reasons(["shared_checkout", "no_device"], "main"))
