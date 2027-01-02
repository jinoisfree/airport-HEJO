"""직할 갈래의 공개 값과 상태 우선순위. 실제 Paseo와 DB에는 연결하지 않는다."""

import json
from pathlib import Path

import pytest

from hejo_app.studio.development.subtasks import Observation, latest_batch, payload, public_item

FIRST = "2026-12-31T01:00:00Z"
LAST = "2026-12-31T02:00:00Z"
BUILD = Observation("running", has_active_turn=True, model="claude-opus-5-6", reasoning="medium", started_at=FIRST)
REVIEW = Observation("running", has_active_turn=True, model="gpt-6.3-astra", reasoning="high", started_at=LAST)
IDLE = Observation("idle")


def branch(**changes):
    return dict(dict(title="목록", state="open", implementation="worker-one", verification="worker-two",
                     checkout=dict(root="/example/project", branch="topic/private"),
                     instructions=["내용"], report="보고", code="코드"), **changes)


def subtasks(rows, values):
    return payload([value for key, row in latest_batch(rows).items() if (value := public_item(key, row, values))])


def item(build=None, review=None, **changes):
    return subtasks({"br_1": branch(**changes)}, {"worker-one": build, "worker-two": review})["items"][0]


def test_public_fields_and_optional_reviewer():
    assert item(BUILD, verification=None) == dict(id="br_1", title="목록", state="working",
        phase="building", model="Opus 5.6", reasoning="medium", started_at=FIRST)
    assert item(BUILD, REVIEW) == dict(id="br_1", title="목록", state="working",
        phase="reviewing", model="Astra 6.3", reasoning="high", started_at=LAST)


def test_idle_does_not_prove_review_or_completion():
    assert "phase" not in item(BUILD, IDLE)
    assert "phase" not in item(BUILD)
    assert item(IDLE, IDLE) == dict(id="br_1", title="목록", state="waiting")
    assert subtasks({"br_1": branch()}, {}) is None


@pytest.mark.parametrize("blocked", [Observation("error"), Observation("running", pending=True),
                                     Observation("idle", pending=True)])
def test_blocked_and_explicit_finish(blocked):
    assert item(blocked, REVIEW)["state"] == item(BUILD, blocked)["state"] == "blocked"
    assert item(blocked, REVIEW, state="closed")["state"] == "done"
    assert "phase" not in item(BUILD, blocked)
    assert "started_at" not in item(BUILD, blocked)


def test_unknown_work_history():
    assert subtasks({"br_1": branch()}, {"worker-one": Observation("running"), "worker-two": IDLE}) is None
    assert "model" not in item(Observation("running", next_turn_pending=True), IDLE)
    assert item(Observation("idle", model="unused"), IDLE) == item(IDLE, IDLE)


def test_no_private_values():
    title = "목록 worker-one WORKER-TWO /example/project topic/private"
    result = item(Observation("running", has_active_turn=True, model="/example/project", reasoning="worker-one"), title=title)
    assert result["title"].startswith("목록")
    for secret in ("worker-one", "worker-two", "/example/project", "topic/private"):
        assert secret not in str(result).lower()
    assert "model" not in result and "reasoning" not in result


def test_batch_revision_and_absence():
    assert subtasks({}, {}) is None
    rows = {"br_1": branch(state="closed"), "br_2": branch()}
    first = subtasks(rows, {"worker-one": IDLE, "worker-two": IDLE})
    assert [r["state"] for r in first["items"]] == ["done", "waiting"]
    rows["br_2"]["instructions"].append("추가")
    assert subtasks(rows, {"worker-one": IDLE, "worker-two": IDLE}) == first
    rows["br_2"]["state"] = "closed"
    finished = subtasks(rows, {"worker-one": IDLE, "worker-two": IDLE})
    assert len(finished["items"]) == 2 and finished["revision"] != first["revision"]
    rows["br_3"] = branch(batch="br_3")
    assert subtasks(rows, {"worker-one": IDLE, "worker-two": IDLE})["items"] == [dict(id="br_3", title="목록", state="waiting")]


def test_mask_and_unknown_metadata():
    result = item(Observation("running", has_active_turn=True, model="Other 2.4", started_at="unknown"),
                  title="목록 password=example")
    assert "example" not in result["title"]
    assert result["model"] == "Other 2.4"
    assert "started_at" not in result


def test_expired_observation_removes_motion_and_changes_revision():
    rows = {"br_1": branch()}
    active = subtasks(rows, {"worker-one": BUILD})
    assert active["items"][0]["state"] == "working"
    assert subtasks(rows, {}) is None


def test_owner_example():
    path = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin/event-topic-updated-dev.json"
    example = json.loads(path.read_text())["owner_topic_fields"]["subtasks"]
    build = Observation("running", has_active_turn=True, model="claude-opus-5-6", reasoning="high",
                        started_at="2026-01-01T00:08:00Z", instructed_at="2026-01-01T00:09:00Z",
                        instruction_source="source_example_7")
    rows = {"br_" + "1"*32: branch(title="글자 크기 설정", verification=None),
            "br_" + "2"*32: branch(title="설정 저장", implementation="worker-two", verification=None)}
    result = subtasks(rows, {"worker-one": build, "worker-two": IDLE})
    assert example["items"][0].pop("instruction_id") == "instruction_example_7"
    assert result["items"][0].pop("instruction_id").startswith("ins_")
    assert result["items"] == example["items"]
