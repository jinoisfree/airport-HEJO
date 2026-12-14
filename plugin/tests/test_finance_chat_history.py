"""금융 대화의 담당자 경계, 보관 한도와 재시도."""

import json

import pytest

from hejo_app import finance_chat_history as history
from hejo_app import finance_chat_topics as topics


ASK = dict(request_id="ask_A-1", month="2026-01", text="이번 달 지출은?")


@pytest.fixture
def state():
    data = dict(settings=dict(profile="report"))
    assert history.status(data) == dict(type="chat_state", profile="", revision="0",
                                        consent="false", engine="local")
    topics.assign(data, "first")
    return data


def test_pair_and_retry_after_reload(state):
    history.append(state, ASK, "집계 답변")
    data = json.loads(json.dumps(state))
    history.stop(data, ASK["request_id"])
    assert not history.ready(data, ASK)
    history.append(data, ASK, "다른 답변")
    question, answer = history.rows(data)
    assert question["id"] != answer["id"]
    assert question == dict(type="chat_message", id=question["id"], role="user",
                            text=ASK["text"], month="2026-01")
    assert answer == dict(type="chat_message", id=answer["id"], role="assistant",
                          text="집계 답변", month="2026-01")
    for update in (dict(month="2026-02"), dict(text="이번 달 수입은?")):
        with pytest.raises(ValueError):
            history.append(data, ASK | update, "충돌")
    assert data == state


def test_stop_while_answering(state):
    assert history.ready(state, ASK)
    history.stop(state, ASK["request_id"])
    history.append(state, ASK, "늦은 답변")
    assert not history.ready(state, ASK)
    assert history.rows(state) == []
    assert history.ready(state, ASK | dict(request_id="next"))


def test_profile_change_and_new_thread(state):
    history.append(state, ASK, "집계 답변")
    topics.assign(state, "first")
    assert history.status(state)["revision"] == "1"
    history.revoke(state)
    assert history.status(state)["revision"] == "2"
    assert len(history.rows(state)) == 2
    topics.assign(state, "second")
    assert history.rows(state) == []
    assert history.ready(state, ASK)
    topics.assign(state, "")
    assert history.status(state)["profile"] == ""
    topics.assign(state, "first")
    assert history.rows(state)[-1]["text"] == "집계 답변"
    assert not history.ready(state, ASK)
    topics.change(state, "chat_new")
    assert history.rows(state) == []
    assert history.ready(state, ASK)
    assert history.status(state) == dict(type="chat_state", profile="first", revision="6",
                                         consent="false", engine="local")


def test_retention_does_not_reopen_evicted_request(state):
    history.append(state, ASK, "삭제할 답변")
    for i in range(50):
        history.append(state, dict(ASK, request_id=str(i), text=f"질문{i}"), f"답변{i}")
    assert ASK["text"] not in json.dumps(state, ensure_ascii=False)
    assert not history.ready(state, ASK)
    with pytest.raises(ValueError):
        history.ready(state, dict(ASK, text="다른 질문"))
    rows = history.rows(state)
    assert len(rows) == 100
    assert rows[0]["text"] == "질문0"
    assert rows[-1]["text"] == "답변49"


@pytest.mark.parametrize("update", [
    dict(request_id=""), dict(request_id="한글"), dict(request_id="x" * 65),
    dict(text=" \n"), dict(text="가" * 1001), dict(month="2026-1"), dict(month="2026-13"),
])
def test_invalid_question_never_stored(state, update):
    with pytest.raises(ValueError):
        history.append(state, ASK | update, "답변")
    assert not history.rows(state)
    assert history.ready(state, dict(ASK, request_id="X" * 64, text="가" * 1000))
