"""서울 기준 일일 요청 해석과 주제 밖 전달 거절."""

from datetime import datetime

import pytest

from hejo_app.natural_schedule import parse_daily


NOW = datetime.fromisoformat("2026-12-30T23:00:00+00:00")  # 서울 31일 오전 8시


def test_daily_request_uses_tomorrow_even_before_the_given_time():
    prompt = "국내스포츠관련기사 검색해서 정보 파악하고 요약해서 나한테 알려줘"
    daily = parse_daily("내일부터 오전9시에 매일 " + prompt, NOW)
    assert daily.first.isoformat() == "2027-01-01T09:00:00+09:00"
    assert daily.prompt == prompt


@pytest.mark.parametrize(("when", "expected"), [
    ("매일 오전 8시", "2027-01-01T08:00:00+09:00"),
    ("매일 08:01에", "2026-12-31T08:01:00+09:00"),
    ("오전 12시 반에 매일", "2027-01-01T00:30:00+09:00"),
    ("오늘부터 매일 오후 12시", "2026-12-31T12:00:00+09:00"),
    ("매일 오후 1시 05분에", "2026-12-31T13:05:00+09:00"),
    ("매일 23시", "2026-12-31T23:00:00+09:00"),
])
def test_daily_next_occurrence(when, expected):
    daily = parse_daily(when + " 경기 결과를 저에게 알려 줘", NOW)
    assert daily.first.isoformat() == expected
    assert daily.prompt == "경기 결과를 저에게 알려 줘"


@pytest.mark.parametrize("text", [
    "매일 9시에 기사 요약해", "매일 오전 13시에 기사 요약해",
    "매일 25:00 기사 요약해", "매일 09:60 기사 요약해", "매일 뉴스 알려줘",
    "매일 09:000 기사 요약해", "매일 09:00:30 기사 요약해",
    "매일 오전 9시", "오늘부터 매일 오전 7시 결과 알려줘",
    "매일 오전 9시와 오후 4시에 기사 요약해", "매일 오전 9시쯤 기사 알려줘",
    "매일 09:00 주말 제외하고 알려줘", "매일 오전 9시부터 3일 동안 기사 요약해",
])
def test_unclear_schedule_needs_clarification(text):
    with pytest.raises(ValueError):
        parse_daily(text, NOW)


@pytest.mark.parametrize("prompt", [
    "팀에게 결과 알려 줘", "나한테 알려 주고 고객한테도 알려 줘",
    "슬 랙으로 공지해", "메일로 보내 줘", "다른 주제에 알려 줘", "Slack에 올려",
])
def test_only_current_topic(prompt):
    with pytest.raises(ValueError, match="현재 주제"):
        parse_daily("매일 오전 9시 " + prompt, NOW)


@pytest.mark.parametrize("text", [
    "국내 스포츠 기사 요약해 줘", "내일 오전 9시 회의 정리해 줘",
    "매일경제 기사 알려 줘", "매일 운동하는 게 좋을까?",
])
def test_ordinary_text(text):
    assert parse_daily(text, NOW) is None


def test_naive_now_is_not_assumed_to_be_server_local():
    with pytest.raises(ValueError, match="시간대"):
        parse_daily("매일 오전9시 뉴스 알려줘", NOW.replace(tzinfo=None))
