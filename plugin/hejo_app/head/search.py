"""헤드 기억 글자 검색. 낱말로 나눠 `mem.match`로 찾고, 상태·종류·범위로 거른 뒤 순위를 매긴다(SQL 없음)."""

from __future__ import annotations

import re
from datetime import timedelta

from ..clock import format_ts, parse_ts
from ..constants import HEAD_SEARCH_LIMIT_DEFAULT, HEAD_SEARCH_LIMIT_MAX, HEAD_USAGE_DAYS
from .types import CURRENT_STATUSES, OLD_STATUSES, STATUS_ARCHIVED, MemoryItem, MemoryStoreP, ScopeP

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
        groups = _groups(query)
        if not groups:
            return []
        n = HEAD_SEARCH_LIMIT_DEFAULT if limit is None else limit
        n = max(1, min(int(n), HEAD_SEARCH_LIMIT_MAX))

        # 원래 낱말 단위로 센다(조사 뗀 꼴과 원래 꼴이 둘 다 맞아도 1)
        hits: dict[str, int] = {}
        scores: dict[str, float] = {}
        for forms in groups:
            group_scores: dict[str, float] = {}
            for mid in self._mem.match(list(forms), scores=group_scores):
                hits[mid] = hits.get(mid, 0) + 1
                scores[mid] = scores.get(mid, 0.0) + group_scores.get(mid, 0.0)
        if not hits:
            return []

        statuses = set(CURRENT_STATUSES) | (set(OLD_STATUSES) if include_old else set())
        if recall_topic_id is not None:
            statuses.add(STATUS_ARCHIVED)
        items: list[MemoryItem] = []
        for mid in hits:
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
        # 두 글자 LIKE 일치는 BM25 값이 없다. 섞인 질의에서는 조사를 포함한
        # 세 글자만 과대평가하지 않도록 우선 서로 다른 낱말 수를 비교한다.
        mixed = any(len(term) < 3 for group in groups for term in group)
        items.sort(key=lambda i: i.id)
        items.sort(key=lambda i: (
            topic is not None and i.topic_id == recall_topic_id,
            topic is not None and i.project_id == topic.project_id,
            hits[i.id] if mixed else 0, scores[i.id], hits[i.id], i.updated_at, i.use_count,
        ), reverse=True)
        result = items[:n]
        if touch and result:
            self._mem.touch([i.id for i in result])
        return result
