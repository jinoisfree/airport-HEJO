"""헤드 기억 글자 검색(REQ-HEAD-05) 단위 시험. 실제 MemoryStore와 범위 대역을 쓴다."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from hejo_app.head.search import Search, _groups, tokenize
from hejo_app.head.types import MemoryItem, MemorySource

FIXTURE = Path(__file__).parent / "fixtures" / "routing_cases.json"


class StubScope:
    """범위 대역: `hidden`에 든 항목과 removed만 거짓."""

    def __init__(self) -> None:
        self.hidden: set[str] = set()
        self.calls: list[tuple[str, tuple[MemorySource, ...]]] = []

    def visible(self, item: MemoryItem, sources: tuple[MemorySource, ...]) -> bool:
        self.calls.append((item.id, sources))
        return item.status != "removed" and item.id not in self.hidden


@pytest.fixture
def scope() -> StubScope:
    return StubScope()


@pytest.fixture
def where(seed):
    """(project_id, topic_a, topic_b)."""
    pid = seed.project("가상 프로젝트")
    return pid, seed.topic(pid, "주제 가"), seed.topic(pid, "주제 나")


def _ids(items: list[MemoryItem]) -> list[str]:
    return [i.id for i in items]


# -- tokenize ----------------------------------------------------------------------------------------------------------
def test_tokenize_basic_and_particles():
    assert tokenize("정산은 어디까지?") == ["정산은", "정산", "어디까지", "어디"]
    assert tokenize("A 앱이 PDP를, 배포에서!") == ["앱이", "pdp를", "pdp", "배포에서", "배포"]
    assert tokenize("정산 정산은 정산") == ["정산", "정산은"]
    assert tokenize("거래처에게 서버로 사과를") == ["거래처에게", "거래처", "서버로", "서버", "사과를", "사과"]
    assert tokenize("") == []
    assert tokenize("  ?! 가 나 ") == []


def test_tokenize_caps_at_12():
    words = " ".join(f"낱말{n:02d}" for n in range(20))
    out = tokenize(words)
    assert len(out) == 12
    assert out[0] == "낱말00" and out[-1] == "낱말11"


# -- 찾기 ------------------------------------------------------------------------------------------------------------
def test_two_char_korean_and_keyword_only(mem, scope, where):
    pid, ta, _ = where
    a = mem.add(kind="topic_summary", line="월말 정산 진행", body="거래처 세 곳 대금 확인", keywords=("결산", "미수금"),
                project_id=pid, topic_id=ta)
    mem.add(kind="decision", line="로고는 남색", project_id=pid, topic_id=ta)
    s = Search(mem, scope)
    assert _ids(s.search("정산", touch=False)) == [a.id]
    assert _ids(s.search("결산", touch=False)) == [a.id]      # 키워드에만 있는 말
    assert _ids(s.search("미수금", touch=False)) == [a.id]
    assert s.search("없는말", touch=False) == []
    assert s.search("", touch=False) == []
    assert s.search("? 가", touch=False) == []


def test_query_with_particles(mem, scope, where):
    pid, ta, _ = where
    a = mem.add(kind="topic_summary", line="월말 정산 진행", keywords=("결산",), project_id=pid, topic_id=ta)
    s = Search(mem, scope)
    assert _ids(s.search("정산은 어디까지 됐어?", touch=False)) == [a.id]
    assert _ids(s.search("결산을 언제까지", touch=False)) == [a.id]


def test_rank_hits_then_updated_then_use_count(mem, scope, where, clock):
    pid, ta, _ = where
    two = mem.add(kind="decision", line="사과나무 배나무 심기", project_id=pid, topic_id=ta)  # 가장 오래됐지만 두 낱말
    clock.advance(60)
    old_low = mem.add(kind="decision", line="사과나무 물 주기", project_id=pid, topic_id=ta)
    old_high = mem.add(kind="decision", line="배나무 가지치기", project_id=pid, topic_id=ta)  # 같은 시각
    mem.touch([old_high.id])
    mem.touch([old_high.id])
    clock.advance(60)
    newest = mem.add(kind="decision", line="사과나무 열매 따기", project_id=pid, topic_id=ta)
    s = Search(mem, scope)
    if mem.fts:
        # 같은 열에 한 번씩만 맞으면 BM25의 길이 보정으로 짧은 줄부터.
        assert _ids(s.search("사과나무 배나무", touch=False)) == [two.id, old_high.id, old_low.id, newest.id]
    mem.fts = False
    assert _ids(s.search("사과나무 배나무", touch=False)) == [two.id, newest.id, old_high.id, old_low.id]


def test_bm25_column_weights_and_recall_context(mem, seed, scope, where, clock):
    pid, ta, tb = where
    other = seed.project("다른 프로젝트")
    keyword = mem.add(kind="decision", line="준비물", keywords=("망원경",), project_id=pid, topic_id=ta)
    clock.advance(1)
    line = mem.add(kind="decision", line="망원경", body="준비물", project_id=pid, topic_id=ta)
    clock.advance(1)
    body = mem.add(kind="decision", line="준비물", body="망원경", project_id=pid, topic_id=ta)
    clock.advance(1)
    nearby = mem.add(kind="decision", line="준비물", keywords=("망원경",), project_id=pid, topic_id=tb)
    clock.advance(1)
    far = mem.add(kind="decision", line="준비물", keywords=("망원경",), project_id=other, topic_id=seed.topic(other))
    s = Search(mem, scope)
    if mem.fts:
        assert _ids(s.search("망원경", touch=False, topic_id=ta)) == [keyword.id, line.id, body.id]
        assert _ids(s.search("망원경", touch=False, recall_topic_id=ta)) == [
            keyword.id, line.id, body.id, nearby.id, far.id,
        ]
    mem.fts = False
    assert _ids(s.search("망원경", touch=False, recall_topic_id=ta)) == [
        far.id, nearby.id, body.id, line.id, keyword.id,
    ]


def test_recall_archived_only_after_visible_current_miss(mem, scope, where):
    pid, ta, tb = where
    current = mem.add(kind="decision", line="망원경", project_id=pid, topic_id=tb)
    mem.update(current.id, status="stale")
    old = {}
    for status in ("archived", "superseded", "removed"):
        item = mem.add(kind="decision", line="망원경", project_id=pid, topic_id=ta)
        mem.update(item.id, status=status)
        old[status] = item.id
    s = Search(mem, scope)
    assert _ids(s.search("망원경", recall_topic_id=ta)) == [current.id]
    assert mem.get(old["archived"]).use_count == 0
    scope.hidden.add(current.id)
    assert s.search("망원경", topic_id=ta) == []
    assert _ids(s.search("망원경", recall_topic_id=ta)) == [old["archived"]]
    scope.hidden.add(old["archived"])
    assert s.search("망원경", recall_topic_id=ta) == []


def test_particle_form_does_not_inflate_hits(mem, scope, where, clock):
    pid, ta, _ = where
    both_forms = mem.add(kind="decision", line="정산은 끝남", project_id=pid, topic_id=ta)  # "정산은"·"정산" 둘 다 맞음
    clock.advance(60)
    two_words = mem.add(kind="decision", line="정산 결산", project_id=pid, topic_id=ta)
    clock.advance(60)
    # 더 최근에 고쳐도 낱말 수가 1이므로 뒤에 온다
    mem.update(both_forms.id, body="본문 추가")
    s = Search(mem, scope)
    assert _ids(s.search("정산은 결산", touch=False)) == [two_words.id, both_forms.id]


def test_filters_status_scope_and_include_old(mem, scope, where):
    pid, ta, _ = where
    active = mem.add(kind="decision", line="배포 순서 현재", project_id=pid, topic_id=ta)
    stale = mem.add(kind="decision", line="배포 순서 오래됨", project_id=pid, topic_id=ta)
    mem.update(stale.id, status="stale")
    sup = mem.add(kind="decision", line="배포 순서 대체됨", project_id=pid, topic_id=ta)
    mem.update(sup.id, status="superseded", superseded_by=active.id)
    arch = mem.add(kind="decision", line="배포 순서 보관", project_id=pid, topic_id=ta)
    mem.update(arch.id, status="archived")
    gone = mem.add(kind="decision", line="배포 순서 지움", project_id=pid, topic_id=ta)
    mem.update(gone.id, status="removed")
    hidden = mem.add(kind="decision", line="배포 순서 범위 밖", project_id=pid, topic_id=ta,
                     sources=(MemorySource(topic_id=ta, seq_from=1, seq_to=2, profiles=("atlas",)),))
    scope.hidden.add(hidden.id)
    s = Search(mem, scope)
    assert set(_ids(s.search("배포", touch=False))) == {active.id, stale.id}
    assert set(_ids(s.search("배포", include_old=True, touch=False))) == {active.id, stale.id, sup.id, arch.id}
    # 범위 판정에 출처가 넘어간다
    seen = dict(scope.calls)
    assert seen[hidden.id] == (MemorySource(topic_id=ta, seq_from=1, seq_to=2, profiles=("atlas",)),)
    assert seen[active.id] == ()
    assert gone.id not in seen  # removed는 범위 판정 전에 빠진다


def test_kind_and_topic_filters(mem, scope, where):
    pid, ta, tb = where
    d_a = mem.add(kind="decision", line="재고 발주 결정", project_id=pid, topic_id=ta)
    o_a = mem.add(kind="open_item", line="재고 발주 남은 일", project_id=pid, topic_id=ta)
    d_b = mem.add(kind="decision", line="재고 발주 다른 주제", project_id=pid, topic_id=tb)
    s = Search(mem, scope)
    assert set(_ids(s.search("재고", kind="decision", touch=False))) == {d_a.id, d_b.id}
    assert set(_ids(s.search("재고", topic_id=ta, touch=False))) == {d_a.id, o_a.id}
    assert _ids(s.search("재고", kind="decision", topic_id=tb, touch=False)) == [d_b.id]
    assert s.search("재고", kind="user_fact", touch=False) == []


def test_touch_on_and_off(mem, scope, where, clock):
    pid, ta, _ = where
    a = mem.add(kind="decision", line="면접 두 번", project_id=pid, topic_id=ta)
    b = mem.add(kind="decision", line="채용 공고", project_id=pid, topic_id=ta)
    s = Search(mem, scope)
    s.search("면접", touch=False)
    assert mem.get(a.id).use_count == 0
    assert mem.get(a.id).last_used_at is None
    clock.advance(30)
    s.search("면접")
    s.search("면접은")
    got = mem.get(a.id)
    assert got.use_count == 2
    assert got.last_used_at == mem.now()
    assert got.updated_at == a.updated_at  # 갱신 시각은 그대로
    assert mem.get(b.id).use_count == 0     # 결과에 없던 항목은 그대로


def test_limit_default_and_max(mem, scope, where):
    pid, ta, _ = where
    for n in range(35):
        mem.add(kind="decision", line=f"출시 항목 {n}", project_id=pid, topic_id=ta)
    s = Search(mem, scope)
    assert len(s.search("출시", touch=False)) == 10
    assert len(s.search("출시", limit=3, touch=False)) == 3
    assert len(s.search("출시", limit=100, touch=False)) == 30


def test_like_path_gives_same_results(mem, scope, where, clock):
    pid, ta, tb = where
    mem.add(kind="topic_summary", line="스테이징 배포 절차", body="운영 서버 반영", keywords=("릴리스", "롤아웃"),
            project_id=pid, topic_id=ta)
    clock.advance(10)
    mem.add(kind="decision", line="금요일 배포 금지", keywords=("프리즈",), project_id=pid, topic_id=ta)
    clock.advance(10)
    mem.add(kind="open_item", line="롤백 스크립트 시험", body="스테이징에서 돌려 본다", project_id=pid, topic_id=tb)
    s = Search(mem, scope)
    queries = ["배포", "스테이징에서 롤백", "릴리스 프리즈", "운영 서버로", "롤아웃은 언제", "없는낱말"]
    with_index = [_ids(s.search(q, touch=False)) for q in queries]
    mem.fts = False
    without = [_ids(s.search(q, touch=False)) for q in queries]
    assert with_index == without
    assert [len(r) for r in without] == [2, 2, 2, 1, 1, 0]


# -- 찾기 예시 묶음 -----------------------------------------------------------------------------------------------------
def _load_cases() -> dict:
    return json.loads(FIXTURE.read_text(encoding="utf-8"))


def test_routing_fixture_shape():
    data = _load_cases()
    assert data["threshold"] == 0.8
    topics = {m["topic"] for m in data["memories"]}
    assert len(topics) >= 12
    assert len(data["memories"]) >= 30
    assert len(data["cases"]) >= 30
    assert {c["expect_topic"] for c in data["cases"]} <= topics
    # 절반 이상은 기대 주제의 line·body에 없는 말(keywords에만 있음)이나 조사 붙은 말로 묻는다
    indirect = 0
    for c in data["cases"]:
        mine = [m for m in data["memories"] if m["topic"] == c["expect_topic"]]
        text = " ".join(m["line"] + " " + m["body"] for m in mine).lower()
        kw = " ".join(" ".join(m["keywords"]) for m in mine).lower()
        groups = _groups(c["query"])
        keyword_only = any(any(f in kw for f in g) and not any(f in text for f in g) for g in groups)
        particle = any(len(g) > 1 and g[1] in text + kw and g[0] not in text + kw for g in groups)
        indirect += keyword_only or particle
    assert indirect * 2 >= len(data["cases"])


def _measure(mem, seed, scope) -> float:
    data = _load_cases()
    pid = seed.project("가상 묶음")
    tids: dict[str, str] = {}
    for m in data["memories"]:
        if m["topic"] not in tids:
            tids[m["topic"]] = seed.topic(pid, m["topic"])
        mem.add(kind=m["kind"], line=m["line"], body=m["body"], keywords=tuple(m["keywords"]), project_id=pid,
                topic_id=tids[m["topic"]])
    s = Search(mem, scope)
    hit = 0
    for c in data["cases"]:
        top = s.search(c["query"], limit=3, touch=False)
        if tids[c["expect_topic"]] in {i.topic_id for i in top}:
            hit += 1
    return hit / len(data["cases"])


@pytest.mark.parametrize("use_index", [True, False], ids=["index", "like"])
def test_routing_cases_top3_rate(mem, seed, scope, use_index):
    if use_index and not mem.fts:
        pytest.skip("이 SQLite에는 글자 조각 색인이 없다")
    mem.fts = use_index
    rate = _measure(mem, seed, scope)
    print(f"routing top3 rate ({'index' if use_index else 'like'}): {rate:.3f}")
    assert rate >= _load_cases()["threshold"]
