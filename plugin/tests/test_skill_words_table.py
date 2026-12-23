"""한글 검색 낱말표 `skill_words_ko.json`의 모양과 내용 규칙.

보호하는 약속: 열쇠는 빈칸 없는 소문자 NFC 한글 낱말이고 값은 공개 목록에서 찾을 영어 낱말 1~6개다. 풀이(`skill_words.py`)는
이 모양을 그대로 믿고 읽는다. 겹친 열쇠는 JSON을 읽을 때 조용히 사라지므로 원문에서 확인한다.
"""

from __future__ import annotations

import json
import re
import unicodedata
from collections import Counter
from pathlib import Path

import pytest

TABLE = Path(__file__).resolve().parents[1] / "hejo_app" / "skill_words_ko.json"
MIN_WORDS = 280
ENGLISH = re.compile(r"[a-z0-9 .+#&'-]{1,40}")
HANGUL = re.compile(r"[가-힣]")

# 검색어에서 빼는 말. 열쇠에 있으면 빼지 않고 찾는 말이 되어 버린다.
STOP_WORDS = {
    "관련", "관련된", "관련한", "대한", "위한", "스킬", "스킬들", "기능", "추천", "추천해줘", "찾아줘", "보여줘", "알려줘",
    "있어", "있나", "없나", "좀", "해주는", "하는", "쓰는", "쓸", "수", "있는", "관련된스킬", "관련스킬",
}

# 검색 품질을 재는 검색어 13개에 나오는 낱말. AI 없이 이 표만으로 풀려야 한다.
QUALITY_WORDS = {
    "유튜브", "엑셀", "부동산", "매물", "주식", "분석", "여행", "일정", "요리", "카카오톡", "세금", "이메일", "정리", "뉴스",
    "피디에프", "합치기", "회의록", "요약", "이미지", "만들기",
}


def pairs() -> list[tuple[str, object]]:
    """겹친 열쇠까지 그대로 담은 원문의 줄들."""
    found = json.loads(TABLE.read_text(encoding="utf-8"), object_pairs_hook=lambda items: items)
    assert isinstance(found, list), "낱말표는 JSON 객체 하나여야 한다"
    return found


def test_table_is_one_object_of_word_lists():
    table = json.loads(TABLE.read_text(encoding="utf-8"))
    assert isinstance(table, dict)
    wrong = [key for key, words in table.items()
             if not isinstance(words, list) or not all(isinstance(word, str) for word in words)]
    assert wrong == []


def test_table_has_enough_words():
    assert len(pairs()) >= MIN_WORDS


def test_no_key_is_written_twice():
    counts = Counter(unicodedata.normalize("NFC", key) for key, _ in pairs())
    assert [key for key, count in counts.items() if count > 1] == []


def test_keys_are_lowercase_nfc_hangul_without_spaces():
    wrong = [key for key, _ in pairs()
             if not HANGUL.search(key) or re.search(r"\s", key)
             or key != unicodedata.normalize("NFC", key) or key != key.lower()]
    assert wrong == []


def test_each_key_has_one_to_six_words():
    assert [key for key, words in pairs() if not 1 <= len(words) <= 6] == []


def test_english_words_use_allowed_letters_and_length():
    wrong = [(key, word) for key, words in pairs() for word in words
             if not ENGLISH.fullmatch(word) or word != " ".join(word.split()) or not re.search(r"[a-z0-9]", word)]
    assert wrong == []


def test_english_words_do_not_repeat_within_a_key():
    assert [key for key, words in pairs() if len(set(words)) != len(words)] == []


def test_stop_words_are_not_keys():
    assert STOP_WORDS & {key for key, _ in pairs()} == set()


@pytest.mark.parametrize("word", sorted(QUALITY_WORDS))
def test_quality_search_words_are_in_the_table(word):
    assert word in dict(pairs())
