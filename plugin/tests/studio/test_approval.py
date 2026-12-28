"""푸시 승인 기록의 규칙(계약 6절 **푸시 승인**): 모양, 24시간, 같은 내용의 재사용, 한 번만 쓰기."""

import json
import sqlite3
from pathlib import Path

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.development import approval
from hejo_app.studio.development.jobs import _SCHEMA
from test_development_lead import built, env, pushing, review  # noqa: F401 (env는 fixture)

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
RECORD = json.loads((EXAMPLES / "studio-jobs-post-prepare-push.json").read_text())["response"]["push"]["approval"]
FIELDS = {k: v for k, v in RECORD.items() if k not in ("approval_id", "kind")}
SHOWN = RECORD["shown_at"]
DAY = 24 * 3600
SERVER = "server-a"


def refused(status, fn, *args):
    with pytest.raises(ApiError) as exc:
        fn(*args)
    assert exc.value.status == status


# ---- 모양 ----

def test_make_gives_the_contract_record_with_a_new_number_each_time():
    first, second = approval.make(FIELDS), approval.make(FIELDS)
    assert first == dict(RECORD, approval_id=first["approval_id"]) and first["approval_id"] != second["approval_id"]
    assert approval.signed(first) == {"approval": first, "message_id": None}
    empty = approval.make(dict(FIELDS, flight=None, topic_id=None, base=None))
    assert set(empty) == set(RECORD) and (empty["flight"], empty["topic_id"], empty["base"]) == (None, None, None)


@pytest.mark.parametrize("change", [
    dict(shown_at=float(SHOWN)), dict(shown_at=True), dict(shown_at=None), dict(files=["src/report.py"]), dict(commit=None),
    dict(commit="b" * 39), dict(target="other"), dict(checks_sha256=None), dict(title=None), dict(developer=None),
], ids=lambda c: "{}={!r:.12}".format(*next(iter(c.items()))))
def test_make_refuses_values_outside_the_contract(change):
    refused(422, approval.make, dict(FIELDS, **change))


@pytest.mark.parametrize("key", sorted(FIELDS))
def test_make_needs_every_key(key):
    refused(422, approval.make, {k: v for k, v in FIELDS.items() if k != key})


# ---- 유효 ----

def test_a_record_is_valid_for_a_day():
    assert approval.expires(RECORD) == SHOWN + DAY
    assert approval.valid(RECORD, SHOWN) and approval.valid(RECORD, SHOWN + DAY - 1)
    assert not approval.valid(RECORD, SHOWN + DAY)


@pytest.mark.parametrize("stored", [
    None, {}, [], "apr_1",
    {"id": "apr_1", "expires": SHOWN + DAY, "digest": "a" * 64},                 # 이전 판이 남긴 모양
    {"approval_id": "apr_1", "commit": "b" * 40, "expires": SHOWN + DAY},
    RECORD,                                                                      # revision 없이 기록만
    {"record": None, "revision": 3}, {"record": {"approval_id": "apr_1"}, "revision": 3},
    {"record": {k: v for k, v in RECORD.items() if k != "topic_id"}, "revision": 3},
    {"record": dict(RECORD, kind="grant"), "revision": 3},
])
def test_other_shapes_are_never_usable(stored):
    assert approval.usable(stored, 3, SHOWN) is None
    fresh = approval.show(stored, 3, FIELDS)                                     # 새로 보여 주면 새 번호의 기록이 된다
    assert fresh["revision"] == 3 and fresh["record"]["approval_id"] not in ("apr_1", RECORD["approval_id"])


def test_usable_needs_the_revision_it_was_shown_at():
    stored = {"record": RECORD, "revision": 3}
    assert approval.usable(stored, 3, SHOWN + 1) == RECORD
    assert approval.usable(stored, 4, SHOWN + 1) is None and approval.usable(stored, 2, SHOWN + 1) is None
    assert approval.usable(stored, 3, SHOWN + DAY) is None


# ---- 보여 주기 ----

def test_showing_the_same_content_keeps_the_record():
    stored = {"record": RECORD, "revision": 3}
    assert approval.show(stored, 3, dict(FIELDS, shown_at=SHOWN + DAY - 1)) == stored


@pytest.mark.parametrize("change", [
    dict(commit="d" * 40), dict(base="d" * 40), dict(base=None), dict(target="skill"), dict(branch="next"), dict(remote="mirror"),
    dict(checks_sha256="d" * 64), dict(title="다른 제목"), dict(topic_id="top_other"), dict(flight=None),
    dict(shown_at=SHOWN + DAY),
], ids=lambda c: next(iter(c)))
def test_any_change_makes_a_new_record(change):
    fields = dict(FIELDS, **change)
    fresh = approval.show({"record": RECORD, "revision": 3}, 3, fields)
    assert fresh["record"] == dict(fields, kind="push", approval_id=fresh["record"]["approval_id"])
    assert fresh["record"]["approval_id"] != RECORD["approval_id"]


def test_a_new_revision_makes_a_new_record():
    fresh = approval.show({"record": RECORD, "revision": 3}, 4, FIELDS)
    assert fresh["revision"] == 4 and fresh["record"]["approval_id"] != RECORD["approval_id"]


# ---- 쓰기 ----

@pytest.fixture
def db():
    """작업 셋: 승인을 보여 준 것, 이전 판의 모양이 남은 것, 다른 서버의 같은 작업."""
    found = sqlite3.connect(":memory:")
    found.row_factory = sqlite3.Row
    found.execute(_SCHEMA)
    old = {"id": "apr_old", "expires": SHOWN + DAY}
    for server, job, shown in ((SERVER, RECORD["job_id"], {"record": RECORD, "revision": 3}), (SERVER, "job_old", old),
                               ("server-b", RECORD["job_id"], None)):
        found.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision, developer, beneficiary, target,
            title, preview, state, paths, updated_at, approval) VALUES (?, ?, ?, 'd', 3, 'dev', 'helper', 'tool', '제목', '',
            'active', '[]', 't', ?)""", (server, job, f"req_{job}", None if shown is None else json.dumps(shown)))
    yield found
    found.close()


def kept(db, server=SERVER):
    row = db.execute("SELECT approval, consumed FROM studio_jobs WHERE server_id=? AND job_id=?",
                     (server, RECORD["job_id"])).fetchone()
    return None if row["approval"] is None else json.loads(row["approval"]), json.loads(row["consumed"])


def test_a_record_is_spent_once(db):
    stored = {"record": RECORD, "revision": 3}
    approval.spend(db, SERVER, stored)
    assert kept(db) == (None, [RECORD["approval_id"]]) and kept(db, "server-b") == (None, [])
    refused(409, approval.spend, db, SERVER, stored)
    db.execute("UPDATE studio_jobs SET approval=?", (json.dumps(stored),))        # 되살아난 기록도 번호가 남아 있으면 못 쓴다
    refused(409, approval.spend, db, SERVER, stored)
    assert kept(db)[1] == [RECORD["approval_id"]]


@pytest.mark.parametrize("change", [
    "UPDATE studio_jobs SET revision=4", "UPDATE studio_jobs SET approval=NULL", "DELETE FROM studio_jobs",
    "UPDATE studio_jobs SET approval=json_set(approval, '$.record.commit', 'other')",
], ids=["revision", "gone", "deleted", "content"])
def test_a_record_changed_meanwhile_is_not_spent(db, change):
    db.execute(change)
    refused(409, approval.spend, db, SERVER, {"record": RECORD, "revision": 3})
    assert db.execute("SELECT count(*) FROM studio_jobs WHERE consumed != '[]'").fetchone()[0] == 0


def test_owner_finds_the_shown_and_the_spent_number(db):
    number = RECORD["approval_id"]
    assert approval.owner(db, SERVER, number) == RECORD["job_id"]
    assert approval.owner(db, "server-b", number) is None
    assert approval.owner(db, SERVER, "apr_old") is None and approval.owner(db, SERVER, "apr_none") is None
    approval.spend(db, SERVER, {"record": RECORD, "revision": 3})
    assert approval.owner(db, SERVER, number) == RECORD["job_id"]


# ---- 보여 준 대화 ----

def test_the_record_names_the_conversation_it_was_shown_in(env):  # noqa: F811
    """편명과 대화는 그 작업의 팀장 대화다."""
    job = pushing(env)
    head = built(env)
    db = sqlite3.connect(env.service.db_path)
    with db:
        db.execute("CREATE TABLE topics (id TEXT PRIMARY KEY, flight_no INTEGER)")
        db.execute("INSERT INTO topics VALUES (?, 12)", (job["topic_id"],))
    db.close()
    shown = review(env, job, "req_p1")["approval"]
    assert (shown["flight"], shown["topic_id"], shown["title"], shown["commit"]) == ("HJ012", job["topic_id"], job["title"], head)
