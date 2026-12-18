"""헤드의 상태 안내는 미확인 메일을 근거로 반영을 단정하지 않는다."""
import pytest

from hejo_app.head.recall_notice import notice


@pytest.mark.parametrize("state,query,expected", [
    ("started", "클로드 내보내기 어떻게 됐어?", "시작 메일로 보이는 미확인 후보"),
    ("awaiting_approval", "Claude 메일 왔어?", "준비 메일로 보이는 미확인 후보"),
    ("expired", "클로드 갱신 상태 알려줘", "확인 기한이 만료"),
    ("started", "CLAUDE export status?", "미확인 후보"),
])
def test_status_only(state, query, expected):
    message = notice(state, query)
    assert expected in message
    assert notice(state, query + " user@example.com https://example.com 123456") == message


def test_import_does_not_establish_identity():
    message = notice("imported", "Claude 내보내기 반영됐어?")
    assert "발신 시각 이후" in message
    assert "일치하는지는 확인되지 않았습니다" in message


@pytest.mark.parametrize("query", [
    "", "메일 왔어?", "다른 서비스 내보내기 상태", "클로드로 메일 작성해 줘",
    "Claude 내보내기 방법은?", "클로드 갱신해 줘", "Claude 서비스 상태는?",
])
def test_unrelated_query(query):
    assert notice("started", query) == ""


@pytest.mark.parametrize("state", ["disabled", "ready", "unknown", ""])
def test_no_notice_for_unavailable_or_raw_event(state):
    assert notice(state, "클로드 메일 왔어?") == ""
