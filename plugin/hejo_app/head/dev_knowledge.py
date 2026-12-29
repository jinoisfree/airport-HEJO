"""개발팀장이 읽는 공동 개발 기억(계약 1.9.1절 **팀장의 읽기 op**의 knowledge). 「HEJO 개발」 구역 안의 기억만 준다.

- 구역은 부를 때마다 `Scope.dev_zone`으로 새로 판정하고, 그 뒤에 순위·건수·이어 읽기를 셈한다. 결과를 저장해 두지 않는다.
- 읽기만 한다. 사용 횟수를 올리지 않고 기록(로그)도 남기지 않는다.
- 거절은 둘뿐이고 까닭을 가리지 않는다(`Refused`). 있다는 사실이 새지 않게 하려는 것이다.
- 내용에서 온 글(`text`·`line`·`dev`)은 조립이 넣어 준 `mask`로 가린다. 긴 글은 통째로 가린 뒤에 나눈다. 나눈 뒤에 가리면 경계에
  걸친 값이 어느 조각에서도 가려지지 않는다.
"""

from __future__ import annotations

import hashlib
import json
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any

from .screen import MASK
from .search import find, rank, recount
from .types import (
    CURRENT_STATUSES,
    KIND_CONFLICT,
    KIND_DECISION,
    KIND_OPEN_ITEM,
    KIND_RECORD,
    KIND_TOPIC_SUMMARY,
    OLD_STATUSES,
    STATUS_ARCHIVED,
    STATUS_SUPERSEDED,
    ConvMessage,
    DevLinks,
    MemoryItem,
    MemorySource,
    MemoryStoreP,
    ScopeP,
    zone_tag,
)

PAGE = 20      # `index`·`search`가 한 번에 주는 항목 수
CHUNK = 20000  # `read`·`source`가 한 번에 주는 글자 수

NOT_FOUND, RESTART = "not_found", "restart"
NOT_FOUND_TEXT = "찾을 수 없습니다."
RESTART_TEXT = "목록이 바뀌었습니다. 처음부터 다시 읽으세요."
WITHHELD_NOTE = "관제실 글, 원문은 주지 않음"

_KIND_ORDER = (KIND_DECISION, KIND_TOPIC_SUMMARY, KIND_OPEN_ITEM, KIND_RECORD)  # 그 밖의 종류는 뒤에 온다
_LEAD, _CONTROL = "lead", "control"  # 출처의 자리: 팀장 대화, 관제실
# 글을 쓴 이(`by`)와 원문 머리줄의 이름. `by`는 이 차례로 준다
_WRITERS = {"user": "사용자", "head": "헤드", "lead": "팀장", "staff": "직원", "system": "서버", "unknown": "쓴 이 모름"}


class Refused(Exception):
    """거절. `code`는 `not_found`(번호·출처 참조·그 `start`)나 `restart`(`cursor`)이고, 글은 팀장에게 그대로 줄 문장이다."""

    def __init__(self, code: str):
        super().__init__({NOT_FOUND: NOT_FOUND_TEXT, RESTART: RESTART_TEXT}[code])
        self.code = code


@dataclass(frozen=True)
class Answer:
    """답 하나. `refs`와 `ranges`는 팀장에게 건넨 것이고 부르는 쪽이 `decisions.given`에 쌓는다(`revoked`가 다시 본다)."""

    result: dict[str, Any]
    refs: tuple[str, ...] = ()                       # 건넨 기억
    ranges: tuple[tuple[str, int, int], ...] = ()    # 원문을 건넨 출처 범위 (주제, 처음 글, 끝 글)


@dataclass(frozen=True)
class _Entry:
    """구역 안의 기억 하나."""

    item: MemoryItem
    sources: tuple[MemorySource, ...]
    tag: str
    ref: str


@dataclass(frozen=True)
class _Zone:
    entries: tuple[_Entry, ...]                      # 지난 것도 든다. 차례는 `index`의 차례다
    links: DevLinks | None

    def ref_of(self, memory_id: str | None) -> str | None:
        return next((e.ref for e in self.entries if e.item.id == memory_id), None)


class DevKnowledge:
    """구역 안의 기억을 읽는 서비스. 네 읽기와 `revoked`가 같은 판정을 쓴다.

    `mask`는 글을 받아 (가린 글, 가린 곳의 수)를 준다. 같은 글에는 같은 결과를 준다고 본다(이어 읽는 자리가 가린 글의 자리다).
    없으면 글은 그대로다."""

    def __init__(self, mem: MemoryStoreP, scope: ScopeP, mask: Callable[[str], tuple[str, int]] | None = None):
        self._mem, self._scope, self._mask = mem, scope, mask

    # -- 네 읽기 -------------------------------------------------------------------------------------------------------
    # 가림은 `_open` 밖에서 한다. 긴 글을 가리는 동안 다른 쓰기를 막지 않게 하려는 것이다.
    def index(self, *, cursor: str | None = None) -> Answer:
        """현재 항목의 목차."""
        with self._open() as zone:
            page = self._page(zone, [e for e in zone.entries if e.item.status in CURRENT_STATUSES], ["index"], cursor)
            page["rows"] = [self._row(e, zone) for e in page["rows"]]
        return self._listed(page)

    def search(self, query: str, *, old: bool = False, cursor: str | None = None) -> Answer:
        """팀장이 받는 글(가린 줄과 본문)에 낱말이 남은 항목을 순위대로. `old`면 지난 항목도. DB의 찾기는 후보만 좁힌다: 가리기 전
        글과 키워드로 센 건수와 순위는 가려진 값이 있는지를 알려 준다."""
        with self._open() as zone:
            near = find(self._mem, query).words
            wanted = CURRENT_STATUSES + (OLD_STATUSES if old else ())
            found = {e.item.id: (e.item, self._row(e, zone)) for e in zone.entries if e.item.status in wanted and e.item.id in near}
        hits = recount(query, {i: self._shown(item) for i, (item, _) in found.items()})
        ranked = rank([item for i, (item, _) in found.items() if i in hits.words], hits, steady=True)
        return self._listed(self._page(zone, [found[i.id][1] for i in ranked], ["search", query, bool(old)], cursor))

    def read(self, ref: str, *, start: int = 0) -> Answer:
        """항목 하나의 본문과 대체 관계, 어긋난 상대. `masked`는 본문 전체에서 가린 수다."""
        with self._open() as zone:
            entry = next((e for e in zone.entries if e.ref == ref), None)
            if entry is None:
                raise Refused(NOT_FOUND)
            item, against = entry.item, self._against(entry.item)
            result = {
                **self._row(entry, zone), "valid_from": item.valid_from, "valid_to": item.valid_to,
                "replaces": [e.ref for e in zone.entries if e.item.superseded_by == item.id],
                "replaced_by": zone.ref_of(item.superseded_by),
                "conflicts": [e.ref for e in zone.entries if e.item.id in against],
            }
        self._hide(result)
        return Answer({**result, **self._piece(item.body, start)}, refs=(entry.ref,))

    def source(self, source: str, *, start: int = 0) -> Answer:
        """출처 범위 하나의 원문. 관제실 글이 있으면 그렇다는 말과 날짜만 준다."""
        with self._open() as zone:
            found = next((s for e in zone.entries for s in e.sources if _source_ref(e.ref, s) == source), None)
            if found is None:
                raise Refused(NOT_FOUND)
            if not self._scope.source_text_ok(found, zone.links):
                _cut("", start)  # 줄 글이 없으므로 처음 말고는 없는 자리다
                at = self._mem.source_messages(found, text=False)[0].created_at
                return Answer({"withheld": True, "note": WITHHELD_NOTE, "at": at})
            text = "\n\n".join(f"[{_WRITERS[_writer(m, _LEAD, zone.links)]} · {m.created_at}]\n{m.text}"
                               for m in self._mem.source_messages(found))
        return Answer(self._piece(text, start), ranges=(_range(found),))

    # -- 팀장 대화 -----------------------------------------------------------------------------------------------------
    def talk(self, messages: list[ConvMessage], links: DevLinks) -> list[ConvMessage]:
        """팀장이 자기 대화를 읽을 때(`material`) 줄 수 있는 글. 다른 직원의 글은 위 읽기들의 출처와 같은 판정으로 뺀다."""
        return self._scope.lead_texts(messages, links)

    def private(self, topic_id: str, profile: str) -> bool:
        """그 주제에서 그 직원이 한 답이 개인 자료 보호 상태인가. 그 세션이 없어 확인할 수 없어도 참이다. 개발실이 시험 과제의 답을
        팀장에게 보내기 전에, 답을 읽는 것과 같은 트랜잭션에서 묻는다."""
        return self._scope.private_answers(topic_id, profile)

    # -- 거둔 것 -------------------------------------------------------------------------------------------------------
    def revoked(self, given: Any) -> int:
        """건넨 것(`{"refs": [ref], "ranges": [[주제, 처음, 끝]]}`) 가운데 거둔 것의 수: 지금 같은 표로 구역 안이 아닌 기억과 글이
        지워진 출처 범위. 건넨 적이 없으면(None이나 빈 값) 0이고, 모양이 틀린 값은 확인할 수 없으므로 거둔 것으로 센다."""
        if given is None or given == {}:
            return 0
        if not isinstance(given, dict):
            return 1
        refs, ranges = given.get("refs", []), given.get("ranges", [])
        lost = len(given.keys() - {"refs", "ranges"}) + sum(not isinstance(v, (list, tuple)) for v in (refs, ranges))
        with self._open() as zone:
            here = {e.ref for e in zone.entries}
            if isinstance(refs, (list, tuple)):
                lost += len({r if isinstance(r, str) else repr(r) for r in refs} - here)
            if isinstance(ranges, (list, tuple)):
                lost += sum(not self._range_left(r) for r in {repr(r): r for r in ranges}.values())
        return lost

    def _range_left(self, value: Any) -> bool:
        """건넨 출처 범위의 글이 그대로 있는가."""
        if not isinstance(value, (list, tuple)) or [type(v) for v in value] != [str, int, int]:
            return False
        topic_id, first, last = value
        return 0 < first <= last < 2 ** 63 and self._mem.source_messages(MemorySource(topic_id, first, last), text=False) is not None

    # -- 안쪽 ----------------------------------------------------------------------------------------------------------
    @contextmanager
    def _open(self) -> Iterator[_Zone]:
        """지금 구역 안의 기억. 판정부터 답까지 같은 때의 값을 본다(그 사이 고쳐 써진 기억을 거둔 것으로 잘못 보지 않게)."""
        links = self._scope.links()  # 개발실을 부르므로 트랜잭션 밖에서 읽는다
        with self._mem.txn():
            tagged = [(i, tag) for i in self._mem.items(statuses=CURRENT_STATUSES + OLD_STATUSES) if (tag := zone_tag(i.zone))]
            sources = self._mem.sources_of([i.id for i, _ in tagged])
            entries = [_Entry(i, sources[i.id], tag, f"k_{_digest('ref', i.id, tag)}") for i, tag in tagged
                       if self._scope.dev_zone(i, sources[i.id], links) is None]
            entries.sort(key=lambda e: e.item.id)
            entries.sort(key=lambda e: e.item.created_at, reverse=True)
            entries.sort(key=lambda e: _KIND_ORDER.index(e.item.kind) if e.item.kind in _KIND_ORDER else len(_KIND_ORDER))
            yield _Zone(tuple(entries), links)

    def _page(self, zone: _Zone, rows: list[Any], question: list[Any], cursor: str | None) -> dict[str, Any]:
        """목록의 한 쪽(가리기 전). `rows`에서 그 쪽의 것만 남긴다. 이어 읽기 값은 풀지 않고, 지금 목록에서 나올 수 있는 값과 맞는지만
        본다."""
        basis = _digest(question, sorted([e.item.id, e.tag, e.item.version] for e in zone.entries))
        cursors = {at: f"{at}.{_digest('next', basis, at)}" for at in range(PAGE, len(rows), PAGE)}
        at = 0 if cursor is None else next((n for n, value in cursors.items() if value == cursor), None)
        if at is None:
            raise Refused(RESTART)
        page: dict[str, Any] = {"total": len(rows), "rows": rows[at:at + PAGE]}
        if at + PAGE in cursors:
            page["next"] = cursors[at + PAGE]
        return page

    def _listed(self, page: dict[str, Any]) -> Answer:
        """목록의 답. `masked`는 그 쪽 항목들에서 가린 수의 합이다."""
        masked = sum(self._hide(row) for row in page["rows"])
        return Answer({**page, "masked": masked}, refs=tuple(row["ref"] for row in page["rows"]))

    def _row(self, entry: _Entry, zone: _Zone) -> dict[str, Any]:
        """항목 하나(계약의 **항목**)."""
        item, links = entry.item, zone.links
        devs: list[str] = []  # 출처가 닿는 개발의 팀장 대화 주제
        writers: set[str] = set()
        places: dict[str, dict[str, Any]] = {}
        for source in entry.sources:
            place = _LEAD if self._scope.source_text_ok(source, links) else _CONTROL
            messages = self._mem.source_messages(source, text=False)
            writers.update(_writer(m, place, links) for m in messages)
            devs += [m.topic_id if place == _LEAD else links.head_messages.get(m.id) for m in messages]
            mark = _source_ref(entry.ref, source)
            places[mark] = {"source": mark, "place": place, "at": messages[0].created_at}
        topics = [self._mem.topic(t) for t in dict.fromkeys(devs) if t in links.lead_topics]
        return {
            "ref": entry.ref, "kind": item.kind, "line": item.line, "state": self._state(item), "version": item.version,
            "dev": list(dict.fromkeys(t.title for t in topics if t is not None)),
            "by": [w for w in _WRITERS if w in writers], "sources": list(places.values()),
        }

    def _state(self, item: MemoryItem) -> str:
        """대체됨·보관됨·어긋남·현재. 어긋난 상대가 구역 밖이어도 상태는 알린다."""
        if item.status in (STATUS_SUPERSEDED, STATUS_ARCHIVED):
            return item.status
        return "conflict" if self._against(item) else "current"

    def _against(self, item: MemoryItem) -> set[str]:
        """지금 어긋나 있는 상대의 기억 id(구역 밖의 것도 든다). 정리 시간은 어긋난 항목끼리 바로 잇지 않고 모순 표시 하나가 그 항목들을
        가리키게 하므로, 표시와 그것이 가리키는 나머지까지가 상대다. 대체·보관되거나 지워진 것은 상대가 아니고, 그래서 나머지가 없는
        표시도 상대가 아니다."""
        def linked(of: MemoryItem) -> list[MemoryItem]:
            found = [self._mem.get(link.to_id if link.from_id == of.id else link.from_id)
                     for link in self._mem.links(of.id) if link.relation == "conflicts"]
            return [o for o in found if o is not None and o.status in CURRENT_STATUSES and o.id != item.id]

        others = linked(item) if item.status in CURRENT_STATUSES else []
        if item.kind == KIND_CONFLICT:
            return {o.id for o in others} if len(others) > 1 else set()
        out: set[str] = set()
        for other in others:
            rest = linked(other) if other.kind == KIND_CONFLICT else [other]
            if rest:
                out |= {other.id, *(o.id for o in rest)}
        return out

    # 가림 -------------------------------------------------------------------------------------------------------------
    def _cover(self, text: str) -> tuple[str, int]:
        """가린 글과 가린 수. 가리지 못하면 글을 주지 않는다. 그 까닭에는 글이 들어 있을 수 있어 옮기지 않는다."""
        if self._mask is None:
            return text, 0
        try:
            covered, count = self._mask(text)
            done = isinstance(covered, str) and type(count) is int
        except Exception:  # noqa: BLE001 - 아래에서 까닭 없이 올린다
            done = False
        if not done:
            raise RuntimeError("글을 가리지 못했습니다.")
        return covered, count

    def _shown(self, item: MemoryItem) -> str:
        """찾기에 쓸 글: 팀장이 받는 줄과 본문에서 가린 표시를 뺀 것."""
        return "\n".join(self._cover(text)[0].replace(MASK, "\n") for text in (item.line, item.body))

    def _hide(self, row: dict[str, Any]) -> int:
        """항목의 줄과 개발 제목을 가리고 가린 수를 돌려준다."""
        covered = [self._cover(text) for text in (row["line"], *row["dev"])]
        row["line"], *row["dev"] = (text for text, _ in covered)
        return sum(count for _, count in covered)

    def _piece(self, text: str, start: Any) -> dict[str, Any]:
        """글을 통째로 가린 뒤 `start`부터 한 조각. `masked`는 글 전체에서 가린 수라 어느 조각에서나 같다."""
        covered, masked = self._cover(text)
        return {**_cut(covered, start), "masked": masked}


def _digest(*parts: Any) -> str:
    return hashlib.sha256(json.dumps(parts).encode("ascii")).hexdigest()[:16]


def _range(source: MemorySource) -> tuple[str, int, int]:
    return source.topic_id, source.seq_from, source.seq_to


def _source_ref(ref: str, source: MemorySource) -> str:
    """출처 참조. 순번이 아니라 범위 자체로 만들어 다른 범위의 글을 가리킬 수 없다."""
    return f"s_{_digest('source', ref, *_range(source))}"


def _writer(message: ConvMessage, place: str, links: DevLinks) -> str:
    """그 글을 쓴 이. 적히지 않은 옛 글을 사용자로, 팀장 대화에서 답한 다른 직원을 팀장으로 단정하지 않는다."""
    if message.author_kind == "agent":
        return "head" if place != _LEAD else "lead" if message.author_profile == links.leads.get(message.topic_id) else "staff"
    return message.written_by if message.written_by in ("user", "head", "system") else "unknown"


def _cut(text: str, start: Any) -> dict[str, Any]:
    """`start`부터 한 조각. 글 밖의 자리는 없는 번호와 같다."""
    if type(start) is not int or start < 0 or start >= max(len(text), 1):
        raise Refused(NOT_FOUND)
    end = start + CHUNK
    return {"text": text[start:end], **({"next": end} if end < len(text) else {})}
