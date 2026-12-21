"""C-1. pytest -s로 질문별 최초 다섯 건과 분자·분모를 기록한다.

기준 및 C-3·2·4는 original, C-5는 같은 코드에서 original과 synonyms를 비교한다.
두 조건은 합성 요약의 고정 출력만 다르며 실제 모델을 호출하지 않는다.
"""

import json
from pathlib import Path
from unittest.mock import Mock

import pytest

from hejo_app.adapter import GatewayRunner
from hejo_app.head.recall import Recall
from hejo_app.head.scope import Scope
from hejo_app.head.search import Search
from hejo_app.head.types import KIND_DECISION, STATUS_ARCHIVED, MemorySource


@pytest.mark.parametrize("output", ["original", "synonyms"])
def test_recall_benchmark(mem, seed, clock, output, monkeypatch):
    run_turn = Mock(side_effect=AssertionError("검색 중 모델 호출"))
    monkeypatch.setattr(GatewayRunner, "run_turn", run_turn)
    data = json.loads((Path(__file__).parent / "fixtures/recall_benchmark.json").read_text(encoding="utf-8"))
    scope = Scope(mem)
    scope.assign("mira", "")
    project = seed.project("천문 관측")
    topic = seed.topic(project, "여름 행사")
    other = seed.project("문화 행사")
    other_topic = seed.topic(other, "경연 준비")
    seed.agent(topic, "atlas", "별도 논의")
    labels = {}
    for row in data["memories"]:
        clock.advance(1)
        keywords = row.get("keywords", [])
        if output == "synonyms":
            keywords = keywords + row.get("synonyms", [])
        item = mem.add(
            kind=row.get("kind", KIND_DECISION), line=row["line"], body=row.get("body", ""),
            keywords=tuple(keywords), project_id=other if row.get("other") else project,
            topic_id=other_topic if row.get("other") else topic,
            sources=(MemorySource(topic, 1, 1, ("atlas",)),) if row.get("excluded") else (),
        )
        labels[item.id] = row["id"]
        if row.get("archived"):
            mem.update(item.id, status=STATUS_ARCHIVED)
    scope.set_managed("atlas", False)
    recall = Recall(mem, scope, Search(mem, scope))
    flags = mem.session_flags(seed.session(topic, "mira"))
    print(output, "fts", mem.fts)
    for group, questions in data["questions"].items():
        hits = 0
        for name, text, expected in questions:
            assert set(expected).issubset(labels.values())
            # 전달 확정 없이 각 질문을 같은 첫 턴에서 독립적으로 측정한다.
            selected = [labels[mid] for mid in recall.plan(flags, text).memory_ids]
            assert len(selected) <= 5 and "hidden" not in selected
            hit = bool(set(expected).intersection(selected[:5]))
            hits += hit
            print(output, group, name, int(hit), selected)
        print(output, group, f"{hits}/{len(questions)}")
        assert hits >= 1
    run_turn.assert_not_called()
