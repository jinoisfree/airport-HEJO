"""직원 고르기 카드의 단일 원본. 예약과 일반 답 모두 원 글과 같은 트랜잭션에서 공개한다."""

from datetime import timedelta
import json
import re
import unicodedata

from . import errors
from .clock import format_ts, parse_ts
from .ids import new_id
from .store import Store

CARD_TEXT = "선택할 항목이 있어요. 버튼이 보이지 않으면 최신 앱이나 웹앱에서 확인하세요."
DENIED = {"error": "denied"}
_LIFETIME = timedelta(hours=24)
_MAIL_OPTIONS = {
    "new_both": "노션+메모에 새로 만들기",
    "new_memo": "메모에 새로 만들기",
    "update_both": "노션+메모 업데이트",
    "update_memo": "메모만 업데이트",
    "close": "이번 메일 종결",
}


def _line(text, limit):
    return (isinstance(text, str) and 0 < len(text) <= limit and text == text.strip()
            and all(unicodedata.category(ch)[0] != "C" and ch not in "\u2028\u2029" for ch in text))


def _positive(value):
    return type(value) is int and 0 < value < 2**63


def payload(args, *, mail):
    common = {"action", "ref", "revision"}
    if not isinstance(args, dict) or not isinstance(args.get("ref"), str) or not re.fullmatch(
            r"[A-Za-z0-9_-]{1,64}", args["ref"]) or not _positive(args.get("revision")):
        return None
    if mail:
        fields = common | {"number", "alias", "targets", "ambiguous"}
        if set(args) not in (fields, fields | {"creates"}) or args["action"] != "offer_mail":
            return None
        alias, targets, ambiguous = args["alias"], args["targets"], args["ambiguous"]
        creates = args.get("creates", [] if ambiguous else ["both", "memo"])
        if (not _positive(args["number"]) or not _line(alias, 32) or not re.fullmatch(r"[가-힣A-Za-z0-9 _-]+", alias)
                or type(ambiguous) is not bool or (ambiguous and (targets or creates))):
            return None
        ids = {"close"}
        for prefix, group in (("new_", creates), ("update_", targets)):
            if (not isinstance(group, list) or not all(t in ("both", "memo") for t in group)
                    or len(set(group)) != len(group)):
                return None
            ids.update(prefix + t for t in group)
        return {"question": ("업데이트할 대상이 여럿이에요. 대화에서 별칭을 알려 주세요." if ambiguous
                             else "이번 메일을 어떻게 정리할까요?"),
                "summary": f"메일 {args['number']} · {alias}",
                "options": [{"id": k, "label": v} for k, v in _MAIL_OPTIONS.items() if k in ids]}
    fields = common | {"question", "options"}
    if (set(args) not in (fields, fields | {"summary"}) or args["action"] != "offer"
            or not _line(args["question"], 120) or ("summary" in args and not _line(args["summary"], 160))):
        return None
    options = args["options"]
    if not isinstance(options, list) or not 2 <= len(options) <= 5:
        return None
    for item in options:
        if (not isinstance(item, dict) or set(item) != {"id", "label"} or not _line(item["label"], 40)
                or not isinstance(item["id"], str) or not re.fullmatch(r"[a-z][a-z0-9_]{0,31}", item["id"])):
            return None
    if any(len({o[key] for o in options}) != len(options) for key in ("id", "label")):
        return None
    return {k: v for k, v in args.items() if k not in common}


def eligible(store, topic_id, profile):
    return store.scalar(
        "SELECT p.id FROM topics t JOIN projects p ON p.id=t.project_id "
        "JOIN project_members m ON m.project_id=p.id WHERE t.id=? AND m.profile=? AND t.archived=0 "
        "AND t.secret=0 AND t.origin IS NULL AND t.origin_session_id IS NULL AND p.kind='general'",
        (topic_id, profile))


def offer_run(store: Store, profile, job_id, run_key, topic_id, since, args):
    """일반 대화에서는 job_id와 since를 비우고 원래 전달 번호를 run_key로 쓴다."""
    content = payload(args, mail=job_id is not None)
    if content is None:
        return DENIED
    raw = json.dumps(content, sort_keys=True)
    with store.txn():
        if not eligible(store, topic_id, profile):
            return DENIED
        key = profile, args["ref"], args["revision"]
        old = store.one("SELECT * FROM choice_cards WHERE profile=? AND ref=? AND revision=?", key)
        if old:
            handed = old["message_id"] is None and old["state"] != "prepared"  # 앞 직원이 이미 물은 판(`hand_over`)
            if (old["job_id"] != job_id if handed else old["topic_id"] != topic_id or old["payload"] != raw or old["job_id"] != job_id
                    or (not job_id and old["source"] != run_key)):
                return DENIED
            if job_id and old["source"] != run_key:
                store.run("INSERT OR IGNORE INTO choice_duplicates VALUES(?,?,?)", (profile, job_id, run_key))
            return {"card_id": old["id"], "state": old["state"]}
        if store.scalar("SELECT 1 FROM choice_cards WHERE profile=? AND ref=? AND "
                        "(topic_id<>? AND state IN ('prepared','waiting') OR job_id IS NOT ?)",
                        (profile, args["ref"], topic_id, job_id)):
            return DENIED
        card_id = new_id("choice_card")
        store.run("INSERT INTO choice_cards(id,profile,ref,revision,topic_id,source,job_id,since,payload,state,created_at,expires_at) "
                  "VALUES(?,?,?,?,?,?,?,?,?,'prepared',?,?)",
                  (card_id, *key, topic_id, run_key, job_id, since, raw, store.now_ts(), format_ts(store.clock.now() + _LIFETIME)))
        return {"card_id": card_id, "state": "prepared"}


def discard_run(store, profile, job_id, run_key):
    key = profile, job_id, run_key
    store.run("DELETE FROM choice_cards WHERE profile=? AND job_id IS ? AND source=? AND state='prepared'", key)
    if job_id:
        store.run("DELETE FROM choice_duplicates WHERE profile=? AND job_id=? AND source=?", key)


def publish_run(store, profile, job_id, run_key, topic_id, since, message_id, ended_at):
    """공개 수를 돌려준다. 예약에서 0은 준비 실패, -1은 중복·만료로 안내도 필요 없는 실행이다."""
    key = profile, job_id, run_key
    duplicate = job_id and store.scalar("SELECT 1 FROM choice_duplicates WHERE profile=? AND job_id=? AND source=?", key)
    rows = store.all("SELECT * FROM choice_cards WHERE profile=? AND job_id IS ? AND source=? AND state='prepared' "
                     "AND topic_id=? AND since IS ? ORDER BY revision DESC", (*key, topic_id, since))
    count = 0
    if not rows and job_id and store.clock.now() >= parse_ts(ended_at) + _LIFETIME:
        # 재시작 때 먼저 만료된 준비 행은 이미 지워졌다. 실패 안내로 다시 띄우지 않는다.
        duplicate = True
    if rows and eligible(store, topic_id, profile):
        expires = format_ts(parse_ts(ended_at) + _LIFETIME)
        now = store.now_ts()
        for row in rows:
            version = profile, row["ref"], row["revision"]
            if (min(expires, row["expires_at"]) <= now or store.scalar(
                    "SELECT 1 FROM choice_cards WHERE profile=? AND ref=? AND revision>? AND state<>'prepared'", version)):
                duplicate = True
                continue
            store.run("UPDATE choice_cards SET state='stale',resolved_at=? WHERE profile=? AND ref=? AND revision<? "
                      "AND state='waiting' AND expires_at>?", (now, *version, now))
            store.run("UPDATE choice_cards SET state='waiting', message_id=?, created_at=?, expires_at=? WHERE id=?",
                      (message_id, ended_at, expires, row["id"]))
            count += 1
    if job_id or rows:
        discard_run(store, *key)
    return count or (-1 if duplicate else 0)


def _close(store, where, values):
    with store.txn():
        pending = "state='waiting' AND " + where
        topics = store.all("SELECT DISTINCT topic_id FROM choice_cards WHERE " + pending, values)
        store.run("DELETE FROM choice_cards WHERE state='prepared' AND " + where, values)
        store.run("UPDATE choice_cards SET state='expired', resolved_at=min(expires_at,?) WHERE " + pending,
                  (store.now_ts(), *values))
        return [r["topic_id"] for r in topics]


def expire(store):
    return _close(store, "expires_at<=?", (store.now_ts(),))


def expire_link(store, profile, job_id):
    store.run("DELETE FROM choice_duplicates WHERE profile=? AND job_id=?", (profile, job_id))
    return _close(store, "profile=? AND job_id=?", (profile, job_id))


def hand_over(store, before, after):
    """(직원, 예약)이 바뀐다. 끝난 판은 새 직원이 다시 묻지 않게 표시만 남기고, 답을 기다리던 판은 닫아 새 직원이 묻게 한다."""
    with store.txn():
        # 전에 맡았던 직원에게 돌아가면 그때 묻고 끝난 판도 새 예약이 이어받는다.
        store.run("UPDATE choice_cards SET job_id=? WHERE profile=? AND job_id IS NOT NULL AND state NOT IN ('prepared','waiting') "
                  "AND ref IN (SELECT ref FROM choice_cards WHERE profile=? AND job_id=?)", (after[1], after[0], *before))
        for row in store.all("SELECT * FROM choice_cards WHERE profile=? AND job_id=? AND (state IN ('answered','stale','expired') "
                             "OR state='waiting' AND expires_at<=?)", (*before, store.now_ts())):
            store.run("INSERT OR IGNORE INTO choice_cards(id,profile,ref,revision,topic_id,source,job_id,payload,state,created_at,"
                      "expires_at,resolved_at) VALUES(?,?,?,?,?,?,?,?,'expired',?,?,?)",
                      (new_id("choice_card"), after[0], row["ref"], row["revision"], row["topic_id"], row["source"], after[1],
                       row["payload"], row["created_at"], row["expires_at"], row["resolved_at"] or row["expires_at"]))
        return expire_link(store, *before)


def expire_topic(store, topic_id):
    return _close(store, "topic_id=?", (topic_id,))


def expire_member(store, project_id, profile):
    return _close(store, "profile=? AND topic_id IN (SELECT id FROM topics WHERE project_id=?)", (profile, project_id))


def waiting_for_message(store, message_id):
    return bool(store.scalar("SELECT 1 FROM choice_cards WHERE message_id=? AND state='waiting' AND expires_at>?",
                             (message_id, store.now_ts())))


def waiting(store, topic_id):
    return bool(store.scalar("SELECT 1 FROM choice_cards WHERE topic_id=? AND state='waiting' AND expires_at>?",
                             (topic_id, store.now_ts())))


def waiting_topics(store):
    return {r["topic_id"] for r in store.all("SELECT DISTINCT topic_id FROM choice_cards WHERE state='waiting' AND expires_at>?",
                                             (store.now_ts(),))}


def view(row, now):
    card = {k: row[k] for k in ("id", "state", "selected_id", "created_at", "expires_at", "resolved_at")}
    if row["state"] == "waiting" and row["expires_at"] <= now:
        card.update(state="expired", resolved_at=row["expires_at"])
    return {**card, **json.loads(row["payload"])}


def decorate(store, row, message):
    if row["author_kind"] == "agent" and row["state"] == "completed":
        rows = store.all("SELECT * FROM choice_cards WHERE message_id=? ORDER BY rowid", (row["id"],))
        if rows:
            message["choice_cards"] = [view(card, store.now_ts()) for card in rows]
    if row["delivery_id"]:
        reply = store.scalar("SELECT choice_card_id FROM deliveries WHERE id=?", (row["delivery_id"],))
    elif row["author_kind"] == "user":
        reply = store.scalar("SELECT 1 FROM deliveries WHERE message_id=? AND choice_card_id IS NOT NULL", (row["id"],))
    else:
        return
    if reply:
        message["choice_reply"] = True


def current(store, profile, turn):
    row = store.one("SELECT c.* FROM choice_cards c JOIN deliveries d ON d.choice_card_id=c.id "
                    "WHERE d.id=? AND c.profile=? AND c.topic_id=? AND c.state='answered' "
                    "AND NOT EXISTS (SELECT 1 FROM choice_cards n WHERE n.profile=c.profile AND n.ref=c.ref "
                    "AND n.revision>c.revision AND n.message_id IS NOT NULL)", (turn.id, profile, turn.topic_id))
    if not row:
        return DENIED
    option = next(o for o in json.loads(row["payload"])["options"] if o["id"] == row["selected_id"])
    return dict(card_id=row["id"], ref=row["ref"], revision=row["revision"], option_id=option["id"], label=option["label"])


def claim(store, topic_id, card_id, body):
    """호출자가 전달 생성까지 같은 쓰기 트랜잭션으로 묶는다. 같은 답 재요청은 전달 정보 없이 반환한다."""
    invalid = errors.invalid_request("이 카드의 선택지를 하나 골라 주세요.", "option_id")
    if not isinstance(body, dict) or set(body) != {"option_id"} or not isinstance(body["option_id"], str):
        raise invalid
    row = store.one("SELECT * FROM choice_cards WHERE topic_id=? AND id=? AND message_id IS NOT NULL", (topic_id, card_id))
    if not row:
        raise errors.not_found("고르기 카드를 찾을 수 없습니다.")
    now = store.now_ts()
    card = view(row, now)
    selected = body["option_id"]
    options = [o["id"] for o in card["options"]]
    if selected not in options:
        raise invalid
    if card["state"] == "answered" and card["selected_id"] == selected:
        return card, None
    project = eligible(store, topic_id, row["profile"])
    if not project or card["state"] != "waiting":
        raise errors.ApiError(409, "conflict", "이미 답했거나 기한이 지난 카드입니다.", {"card": card})
    store.run("UPDATE choice_cards SET state='answered', selected_id=?, resolved_at=? WHERE id=?", (selected, now, card_id))
    card.update(state="answered", selected_id=selected, resolved_at=now)
    return card, (project, row["profile"], options.index(selected) + 1)
