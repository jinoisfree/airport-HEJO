"""서명할 변경의 지문. 기대값은 공통 표본과 손으로 적은 정규 JSON이다."""
import hashlib
import json
from pathlib import Path

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.consent import fingerprint
from hejo_app.studio.device_consent import signed_text

SAMPLES = json.loads((Path(__file__).parent / "fixtures/approval_digest.json").read_text())
RECORD = SAMPLES[0]["record"]
GRANT = dict(action="grant", kind="skill", name="demo", version="1.0.0", revision=0)


def push(message_id=None, **change):
    return dict(approval=dict(RECORD, **change), message_id=message_id)


def rejected(profile, operation, body):
    with pytest.raises(ApiError) as error:
        fingerprint(profile, operation, body)
    assert error.value.status == 422


@pytest.mark.parametrize("sample", SAMPLES, ids=lambda sample: sample["name"])
def test_push_matches_the_shared_sample(sample):
    body = dict(approval=sample["record"], message_id=sample["message_id"])
    assert hashlib.sha256(sample["canonical"].encode()).hexdigest() == sample["digest"]
    assert fingerprint(sample["profile"], "push", body) == sample["digest"]
    assert signed_text(sample["device"], sample["digest"], sample["nonce"], sample["expires"]) == sample["text"]


def test_every_push_field_changes_the_digest():
    changes = [dict(approval_id="apr_other"), dict(job_id="job_other"), dict(flight="HJ005"), dict(flight=None),
               dict(topic_id="top_other"), dict(topic_id=None), dict(title="Report tool "), dict(target="tool"),
               dict(remote="mirror"), dict(branch="release"), dict(commit="4" * 40), dict(base="4" * 40), dict(base=None),
               dict(checks_sha256="4" * 64), dict(shown_at=RECORD["shown_at"] + 1)]
    assert {key for change in changes for key in change} == RECORD.keys() - {"kind", "developer"}
    digests = {fingerprint("dev", "push", push(**change)) for change in changes}
    digests |= {fingerprint("dev", "push", push()), fingerprint("dev", "push", push("msg_example_1")),
                fingerprint("helper", "push", push(developer="helper"))}
    assert len(digests) == len(changes) + 3


@pytest.mark.parametrize("change", [
    dict(kind="release"), dict(kind=None), dict(developer="helper"), dict(approval_id=""), dict(approval_id=None),
    dict(job_id=None), dict(flight=4), dict(flight=""), dict(topic_id=""), dict(title=None), dict(title=1), dict(title="\ud800"),
    dict(target="docs"), dict(target=None), dict(remote="https://example.com/x"), dict(remote=None),
    dict(branch="../main"), dict(branch="a..b"), dict(branch=None), dict(commit="B" * 40), dict(commit="b" * 39),
    dict(commit=None), dict(base=""), dict(base="main"), dict(checks_sha256="a" * 63), dict(checks_sha256=None),
    dict(shown_at=True), dict(shown_at=1767225600.0), dict(shown_at="1767225600"), dict(shown_at=None), dict(shown_at=-1),
    dict(approved=True),
])
def test_invalid_push_record_has_no_digest(change):
    rejected("dev", "push", push(**change))


def test_push_body_has_exactly_the_record_and_the_message():
    for field in RECORD:
        rejected("dev", "push", dict(approval={k: v for k, v in RECORD.items() if k != field}, message_id=None))
    for body in (dict(approval=RECORD), dict(push(), revision=0), dict(push(), message_id=""), dict(push(), message_id=1),
                 dict(approval=None, message_id=None), RECORD, {}):
        rejected("dev", "push", body)


def test_grant_and_connection_digests():
    connect = dict(service="calendar", scopes=["read"], revision=2)
    for operation, body, data in (
        ("grants", GRANT, '{"body":{"action":"grant","kind":"skill","name":"demo","revision":0,"version":"1.0.0"},'
                          '"operation":"grants","profile":"atlas"}'),
        ("connections", connect, '{"body":{"revision":2,"scopes":["read"],"service":"calendar"},'
                                 '"operation":"connections","profile":"atlas"}'),
        ("disconnect", dict(service="calendar", revision=1),
         '{"body":{"revision":1,"service":"calendar"},"operation":"disconnect","profile":"atlas"}'),
    ):
        assert fingerprint("atlas", operation, body) == hashlib.sha256(data.encode()).hexdigest()


@pytest.mark.parametrize("operation,body", [
    ("grant", GRANT),
    ("grants", dict(GRANT, approved=True)),
    ("grants", dict(GRANT, consent={})),
    ("grants", dict(GRANT, action="approve")),
    ("grants", dict(GRANT, version="latest")),
    ("grants", dict(GRANT, revision=True)),
    ("grants", dict(GRANT, revision=-1)),
    ("grants", push()),
    ("connections", dict(service="demo", revision=0)),
    ("connections", dict(service="demo", scopes=[])),
    ("connections", dict(service="demo", revision=0, scopes=["read", "read"])),
    ("disconnect", dict(service="demo", revision=0, scopes=[])),
    ("disconnect", None),
])
def test_invalid_change_has_no_digest(operation, body):
    rejected("atlas", operation, body)


def test_invalid_profile_has_no_digest():
    rejected("../atlas", "grants", GRANT)
