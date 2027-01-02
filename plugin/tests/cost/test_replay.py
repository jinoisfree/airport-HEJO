"""U3 replay checks that exercise the actual worker and FakeHermes observation."""

from drive import _HEADERS
from harness import async_test
from load import OPERATIONS, read_workload
from replay import replay


@async_test
async def test_replay_observes_first_save_before_later_replacement(hermes_home):
    report = await replay(*read_workload(), "observed", hermes_home)
    delays = {row["fact"]: row["seconds"] for row in report["freshness"]}
    assert report["operations"]["unclassified"]["calls"] == 0
    first_decision = delays["전시시작은수요일"]
    assert first_decision is not None, "대체되기 전 최초 저장을 관측해야 합니다"
    assert 0 <= first_decision < 5400 - 120
    assert delays["전시시작은금요일"] is not None
    assert report["quality"]["stale_decisions"] == []
    assert "전시시작은수요일" not in report["quality"]["missing"]


@async_test
async def test_replay_disables_breakdown_when_source_check_cannot_be_classified(hermes_home, monkeypatch):
    monkeypatch.delitem(_HEADERS, "너는 HEJO 기억의 검토 담당이다.")
    report = await replay(*read_workload(), "unclassified control", hermes_home)
    operations = report["operations"]
    assert 0 < operations["unclassified"]["calls"] < operations["total"]["calls"]
    assert operations["unclassified"]["input_chars"] < operations["total"]["input_chars"]
    assert operations["unclassified"]["estimated_input_with_history_chars"] < operations["total"]["estimated_input_with_history_chars"]
    assert all(operations[name] is None for name in OPERATIONS)
