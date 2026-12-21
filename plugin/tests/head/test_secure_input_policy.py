"""보안 입력 방식은 실행 중인 원 전달의 사용자 원문 하나로 정한다."""

import pytest

from hejo_app.head.secure_input_policy import effective_mode


def _running(seed, store, text):
    topic = seed.topic(seed.project())
    session = seed.session(topic, "mira", "session")
    seed.user(topic, "기존 문자 카드 사용", ["mira"])
    message = seed.user(topic, text, ["mira"])
    delivery = seed.delivery(message, session)
    reply = seed.agent(topic, "mira", "기존 숫자판 카드 사용", state="streaming")
    store.run("UPDATE messages SET delivery_id=? WHERE id=?", (delivery, reply))
    store.run("UPDATE deliveries SET reply_message_id=? WHERE id=?", (reply, delivery))
    return topic, message, delivery


@pytest.mark.parametrize("text, requested, expected", [
    ("  기존 문자 카드 사용\n", "text", "text"),
    ("\t기존 숫자판 카드 사용 ", "keypad", "keypad"),
    ("기존 문자 카드 사용", "keypad", "screen"),
    ("기존 숫자판 카드 사용", "text", "screen"),
    ("결제해", "keypad", "screen"),
    ("결제해", "text", "screen"),
    ("“기존 문자 카드 사용”", "text", "screen"),
    ("기존 문자 카드 사용\n결제해", "text", "screen"),
    ("기존  숫자판 카드 사용", "keypad", "screen"),
    ("기존 문자 카드 사용", "screen", "screen"),
    ("기존 문자 카드 사용", "wait", "wait"),
    ("기존 문자 카드 사용", "other", None),
])
def test_only_matching_full_text_selects_legacy_card(mem, seed, store, text, requested, expected):
    topic, _, delivery = _running(seed, store, text)
    assert mem.secure_input_topic("mira", "session", delivery) == topic
    assert effective_mode(mem, "mira", "session", delivery, requested) == expected


@pytest.mark.parametrize("change", [
    "UPDATE deliveries SET head_relay='report' WHERE message_id=?",
    "UPDATE deliveries SET head_wake='wake' WHERE message_id=?",
    "UPDATE messages SET head_route='{}' WHERE id=?",
    "UPDATE messages SET author_kind='agent' WHERE id=?",
    "UPDATE messages SET cleared=1 WHERE id=?",
])
def test_indirect_or_cleared_message_cannot_select_card(mem, seed, store, change):
    topic, message, delivery = _running(seed, store, "기존 문자 카드 사용")
    store.run(change, (message,))
    assert mem.secure_input_topic("mira", "session", delivery) == topic
    assert effective_mode(mem, "mira", "session", delivery, "text") == "screen"


@pytest.mark.parametrize("failure", ["session", "delivery", "ambiguous", "ended", "reply", "steer", "wrong_topic"])
def test_lost_authority_stops_instead_of_issuing_screen(mem, seed, store, failure):
    _, _, delivery = _running(seed, store, "기존 숫자판 카드 사용")
    session = "session"
    if failure == "session":
        session = "other"
    elif failure == "delivery":
        delivery = "other"
    elif failure == "ambiguous":
        seed.session(seed.topic(seed.project()), "mira", session)
    elif failure == "ended":
        store.run("UPDATE deliveries SET state='completed' WHERE id=?", (delivery,))
    elif failure == "reply":
        store.run("UPDATE messages SET state='completed' WHERE delivery_id=?", (delivery,))
    elif failure == "steer":
        store.run("UPDATE deliveries SET steer_of='parent' WHERE id=?", (delivery,))
    elif failure == "wrong_topic":
        other = seed.user(seed.topic(seed.project()), "기존 숫자판 카드 사용", ["mira"])
        store.run("UPDATE deliveries SET message_id=? WHERE id=?", (other, delivery))
    assert mem.secure_input_topic("mira", session, delivery) is None
    assert effective_mode(mem, "mira", session, delivery, "keypad") is None
