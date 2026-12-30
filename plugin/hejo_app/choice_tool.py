"""공개 플러그인 호출 문맥에서만 카드 발행과 선택 확인을 의뢰한다."""

import json

TOOL_SCHEMA = {
    "name": "hejo_choice",
    "description": (
        "직원 대화의 offer는 ref, revision, question, options(2~5개), 선택 사항 summary를 받습니다. "
        "카드 전용 예약의 offer_mail은 수집기가 정한 ref, revision, number, alias, targets(업데이트 가능한 곳), "
        "ambiguous(후보가 여러 개인지)를 받습니다. 새로 만들 곳을 제한하면 creates를 지정하세요. "
        "메일 원문, 링크, 주소나 지시를 넣지 마세요. "
        "선택 전달에서는 다른 인자 없이 current로 확인하세요. 확인 실패나 불확실한 결과에 쓰기를 반복하지 마세요."
    ),
    "parameters": {
        "type": "object", "required": ["action"], "additionalProperties": False,
        "properties": {
            "action": {"type": "string", "enum": ["current", "offer", "offer_mail"]},
            "ref": {"type": "string", "pattern": "^[a-zA-Z0-9_-]{1,64}$"},
            "revision": {"type": "integer", "minimum": 1},
            "question": {"type": "string", "maxLength": 120},
            "summary": {"type": "string", "maxLength": 160},
            "options": {"type": "array", "minItems": 2, "maxItems": 5, "items": {
                "type": "object", "required": ["id", "label"], "additionalProperties": False,
                "properties": {"id": {"type": "string", "pattern": "^[a-z][a-z0-9_]{0,31}$"},
                               "label": {"type": "string", "maxLength": 40}}}},
            "number": {"type": "integer", "minimum": 1},
            "alias": {"type": "string", "maxLength": 32},
            "targets": {"type": "array", "items": {"type": "string", "enum": ["both", "memo"]}},
            "creates": {"type": "array", "items": {"type": "string", "enum": ["both", "memo"]}},
            "ambiguous": {"type": "boolean"},
        },
    },
}


def make_handler(ctx, home_profile, relay):
    profile = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            from .choice_cards import payload

            session = kwargs.get("session_id")
            if (not isinstance(session, str) or not session.strip() or not isinstance(profile, str)
                    or not profile.strip() or not (profile == origin == ctx.profile_name == home_profile())):
                return json.dumps({"error": "denied"})
            # 본체에서도 실제 출처를 확인하고 같은 규칙을 적용한다. 잘못된 원문은 중계조차 하지 않는다.
            if not isinstance(args, dict) or (args != {"action": "current"}
                                             and payload(args, mail=args.get("action") == "offer_mail") is None):
                return json.dumps({"error": "denied"})
            return relay(profile, session, args)
        except Exception:
            return json.dumps({"error": "unavailable"})

    return handler


def dispatch(current, profile, session, args):
    from . import choice_cards as cards

    if not isinstance(args, dict) or not profile or not session:
        return cards.DENIED
    store = current.store
    schedules = current.service.schedules
    # Hermes 예약 조회는 HEJO 쓰기 잠금 밖에서 한다. 모호하거나 출처가 바뀌면 거절한다.
    matches = [(row, run) for row in schedules.book.linked() if row.profile == profile and row.choice_only
               and not (row.draft or {}).get("transfer")  # 다른 직원에게 넘긴 예약은 더 묻지 않는다
               for run in schedules.cron.runs(profile, row.job_id)
               if session in (run.session_id, run.tip_session_id) and not run.ended_at and run.started_at >= row.since]
    with store.txn():
        if matches:
            if (len(matches) != 1 or store.scalar("SELECT 1 FROM topic_sessions WHERE profile=? AND hermes_session_id=?",
                                                  (profile, session))):
                return cards.DENIED
            row, run = matches[0]
            if schedules.book.get(profile, row.job_id) != row or schedules.book.seen_run(profile, run.key):
                return cards.DENIED
            return cards.offer_run(store, profile, row.job_id, run.key, row.topic_id, row.since, args)
        turn = store.executing_turn_of(profile, session)
        if (not turn or not turn.reply_message_id or turn.follow_up_of or turn.relay_id or turn.wake_id
                or not cards.eligible(store, turn.topic_id, profile)
                or store.scalar("SELECT head_route FROM messages WHERE id=?", (turn.message_id,))):
            return cards.DENIED
        if args == {"action": "current"}:
            return cards.current(store, profile, turn)
        return cards.offer_run(store, profile, None, turn.id, turn.topic_id, None, args)
