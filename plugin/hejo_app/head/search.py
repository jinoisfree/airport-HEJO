"""헤드 기억 글자 검색. 낱말로 나눠 `mem.match`로 찾고, 상태·종류·범위로 거른 뒤 순위를 매긴다(SQL 없음).
찾기(`find`)와 순위(`rank`)는 팀장의 읽기(`dev_knowledge`)도 함께 쓴다. 팀장에게는 가린 글로 다시 센 것(`recount`)만 준다."""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import timedelta

from ..clock import format_ts, parse_ts
from ..constants import HEAD_SEARCH_LIMIT_DEFAULT, HEAD_SEARCH_LIMIT_MAX, HEAD_USAGE_DAYS
from .types import CURRENT_STATUSES, OLD_STATUSES, STATUS_ARCHIVED, MemoryItem, MemoryStoreP, ScopeP, TopicInfo

_MAX_TERMS = 12
_USAGE_WINDOW = timedelta(days=HEAD_USAGE_DAYS)
# 흔한 조사. 긴 것부터 맞춰 본다("에서"가 "서"보다 먼저)
_PARTICLES = tuple(sorted(("은", "는", "이", "가", "을", "를", "의", "에", "에서", "으로", "로", "와", "과", "도", "만",
                           "까지", "부터", "에게", "한테"), key=len, reverse=True))
_WORD = re.compile(r"[^\W_]+")  # 글자·숫자 덩어리(밑줄·공백·문장부호에서 나눈다)


def _strip_particle(word: str) -> str | None:
    """조사를 뗀 꼴(두 글자 이상 남을 때만). 없으면 None."""
    for p in _PARTICLES:
        if word.endswith(p) and len(word) - len(p) >= 2:
            return word[: -len(p)]
    return None


def _groups(query: str) -> list[tuple[str, ...]]:
    """원래 낱말마다 (원래 꼴, 조사 뗀 꼴?) 묶음. 모든 꼴을 합쳐 12개를 넘지 않는다."""
    groups: list[tuple[str, ...]] = []
    seen: set[str] = set()
    total = 0
    for word in _WORD.findall((query or "").lower()):
        if len(word) < 2 or word in seen:
            continue
        forms = [word]
        stripped = _strip_particle(word)
        if stripped and stripped not in seen and stripped not in forms:
            forms.append(stripped)
        if total + len(forms) > _MAX_TERMS:
            forms = forms[: _MAX_TERMS - total]
        if not forms:
            break
        seen.update(forms)
        groups.append(tuple(forms))
        total += len(forms)
        if total >= _MAX_TERMS:
            break
    return groups


def tokenize(query: str) -> list[str]:
    """공백·문장부호로 나눈 낱말(중복 없음, 순서 유지, 소문자). 조사를 뗀 꼴도 더한다. 한 글자 낱말은 버린다. 최대 12낱말."""
    return [t for g in _groups(query) for t in g]


@dataclass(frozen=True)
class Hits:
    """물음 하나에 맞은 기억(범위를 거르기 전)."""

    words: dict[str, int]     # {기억 id: 맞은 낱말 수}. 원래 낱말 단위로 센다(조사 뗀 꼴과 원래 꼴이 둘 다 맞아도 1)
    scores: dict[str, float]  # {기억 id: 낱말마다의 BM25 값의 합}
    mixed: bool               # BM25 값이 없는 두 글자 낱말이 섞였는가


def find(mem: MemoryStoreP, query: str) -> Hits:
    """물음의 낱말이 맞는 기억. 쓸 낱말이 없으면 빈 결과."""
    groups = _groups(query)
    words: dict[str, int] = {}
    scores: dict[str, float] = {}
    for forms in groups:
        group_scores: dict[str, float] = {}
        for mid in mem.match(list(forms), scores=group_scores):
            words[mid] = words.get(mid, 0) + 1
            scores[mid] = scores.get(mid, 0.0) + group_scores.get(mid, 0.0)
    return Hits(words, scores, any(len(term) < 3 for group in groups for term in group))


def recount(query: str, texts: dict[str, str]) -> Hits:
    """`find`가 찾은 기억을 주어진 글({기억 id: 글})에 남은 낱말로 다시 센 것. 낱말이 하나도 남지 않은 기억은 빠지고 BM25 값은 없다."""
    groups, low = _groups(query), {mid: text.lower() for mid, text in texts.items()}
    words = {mid: sum(any(term in text for term in forms) for forms in groups) for mid, text in low.items()}
    return Hits({mid: n for mid, n in words.items() if n}, {}, False)


def rank(items: list[MemoryItem], hits: Hits, *, near: TopicInfo | None = None, steady: bool = False) -> list[MemoryItem]:
    """거른 항목을 순위대로. `near`를 주면 그 주제와 프로젝트의 기억이 앞선다.

    `steady`면 항목 자신의 것(맞은 낱말 수와 고친 시각)만 본다. BM25 값은 표 전체의 글로 셈하므로 `items`에 없는 기억이 바뀌어도
    순위가 달라지고, 사용 횟수는 헤드가 찾을 때마다 바뀐다."""

    def order(i: MemoryItem) -> tuple:
        count = hits.words[i.id]
        if steady:
            return count, i.updated_at
        # 두 글자 LIKE 일치는 BM25 값이 없다. 섞인 질의에서는 조사를 포함한
        # 세 글자만 과대평가하지 않도록 우선 서로 다른 낱말 수를 비교한다.
        return (near is not None and i.topic_id == near.id, near is not None and i.project_id == near.project_id,
                count if hits.mixed else 0, hits.scores[i.id], count, i.updated_at, i.use_count)

    return sorted(sorted(items, key=lambda i: i.id), key=order, reverse=True)


class Search:
    """`SearchP` 구현. 색인 지원 시 현재 대화의 범위와 BM25도 순위에 반영한다."""

    def __init__(self, mem: MemoryStoreP, scope: ScopeP):
        self._mem, self._scope = mem, scope

    def _visible(self, items: list[MemoryItem]) -> list[MemoryItem]:
        sources = self._mem.sources_of([i.id for i in items])
        return [i for i in items if self._scope.visible(i, sources.get(i.id, ()))]

    def usage(self) -> dict[str, int]:
        now = self._mem.now()
        since = format_ts(parse_ts(now) - _USAGE_WINDOW)
        items = self._visible(self._mem.items(statuses=CURRENT_STATUSES + OLD_STATUSES))
        return {
            "recent": sum(i.last_used_at is not None and since <= i.last_used_at <= now for i in items),
            "unused": sum(i.use_count == 0 for i in items),
            "archived": sum(i.status == STATUS_ARCHIVED for i in items),
        }

    def search(self, query: str, *, kind: str | None = None, include_old: bool = False, limit: int | None = None,
               touch: bool = True, topic_id: str | None = None, recall_topic_id: str | None = None) -> list[MemoryItem]:
        hits = find(self._mem, query)
        if not hits.words:
            return []
        n = HEAD_SEARCH_LIMIT_DEFAULT if limit is None else limit
        n = max(1, min(int(n), HEAD_SEARCH_LIMIT_MAX))

        statuses = set(CURRENT_STATUSES) | (set(OLD_STATUSES) if include_old else set())
        if recall_topic_id is not None:
            statuses.add(STATUS_ARCHIVED)
        items: list[MemoryItem] = []
        for mid in hits.words:
            item = self._mem.get(mid)
            if item is None or item.status not in statuses:
                continue
            if kind is not None and item.kind != kind:
                continue
            if topic_id is not None and item.topic_id != topic_id:
                continue
            items.append(item)
        items = self._visible(items)
        if recall_topic_id is not None and not include_old:
            items = [i for i in items if i.status in CURRENT_STATUSES] or items

        topic = self._mem.topic(recall_topic_id) if self._mem.fts and recall_topic_id is not None else None
        result = rank(items, hits, near=topic)[:n]
        if touch and result:
            self._mem.touch([i.id for i in result])
        return result
