"""금융 대화 요청 경계."""

import pytest

from hejo_app.finance_chat_policy import validate


ASK = dict(action="chat_ask", revision="1", request_id="a_B-2",
           month="2026-01", text="이번 달 현금흐름은?")


@pytest.mark.parametrize("cmd", [
    dict(action="chat_state"),
    dict(action="chat_assign", revision="0", profile="nova"),
    dict(action="chat_assign", revision="1", profile=""),
    dict(action="chat_new", revision="2"),
    dict(action="chat_topics", revision="2"),
    dict(action="chat_select", revision="2", topic_id="a-B_2"),
    dict(action="chat_complete", revision="2", topic_id="a"),
    dict(action="chat_reopen", revision="2", topic_id="a"),
    dict(ASK, action="chat_entry_preview", topic_id="a", text="커피 4500원 추가"),
    dict(action="chat_entry_confirm", revision="2", topic_id="a", request_id="b",
         digest="a" * 64, confirm="true"),
    dict(action="chat_entry_cancel", revision="2", topic_id="a", request_id="b", digest="a" * 64),
    ASK,
    dict(ASK, request_id="x" * 64, text="예산" * 500),
    dict(ASK, text="카드 실적은?"),
    dict(ASK, text="예산은?"),
    dict(action="chat_stop", revision="3", request_id="x"),
    dict(action="chat_consent", revision="4", consent="false"),
])
def test_exact_fields(cmd):
    assert validate(cmd) is None
    with pytest.raises(ValueError):
        validate(dict(cmd, attachment=""))
    for key in cmd:
        with pytest.raises(ValueError):
            validate({k: v for k, v in cmd.items() if k != key})


@pytest.mark.parametrize("cmd", [
    None, {}, dict(action="chat_run"), dict(action=[]),
    dict(ASK, month="0000-12"), dict(ASK, month="2026-1"), dict(ASK, month="2026-13"),
    dict(ASK, revision=1), dict(ASK, revision="-1"), dict(ASK, revision="01"),
    dict(ASK, request_id=""), dict(ASK, request_id="한"), dict(ASK, request_id="x" * 65),
    dict(ASK, topic_id=""), dict(ASK, topic_id="a/b"), dict(ASK, topic_id="x" * 65),
    dict(ASK, topic_id="x", text="커피 4500원 지출 추가"),
    dict(ASK, action="chat_entry_preview", topic_id="x", text="a" * 1001),
    dict(action="chat_entry_confirm", revision="2", topic_id="a", request_id="b",
         digest="a" * 64, confirm="false"),
    dict(action="chat_entry_cancel", revision="2", topic_id="a", request_id="b", digest="A" * 64),
    dict(action="chat_stop", revision="1", request_id="x/y"),
    dict(action="chat_consent", revision="1", consent="true"),
    dict(action="chat_consent", revision="1", consent=False),
])
def test_invalid_request(cmd):
    with pytest.raises(ValueError):
        validate(cmd)


@pytest.mark.parametrize("text", [
    " \n\t", "예산" * 500 + "?", "오늘 날씨는?", "뉴스 요약해줘", "카드 파일 첨부",
    "예산 도 구 실 행", "카드 내역 다른 직원에게 보내", "카드 비밀번호", "지출 API_KEY",
    "계좌번호와 잔액", "카드 １２３４-５６７８-９０１２", "예산 변경", "지출 내역 삭제",
    "카드로 결제해줘", "월급 이체", "예산에서 송금", "은행 접속 후 자산 알려줘",
])
def test_reject_unsafe_or_unrelated_text(text):
    with pytest.raises(ValueError):
        validate(dict(ASK, text=text))
