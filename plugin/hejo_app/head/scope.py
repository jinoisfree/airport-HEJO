"""헤드 지정 값과 헤드 관리 범위 판정(`ScopeP` 구현). 범위 판정은 이 모듈 한 곳에서만 한다.
팀장에게 보이는 「HEJO 개발」 구역의 판정(`dev_zone`)과 원문을 줄 수 있는지(`source_text_ok`·`lead_texts`)도 여기서 한다.

명시 지정 검증은 부르는 쪽에서 한다. 자동 정리 담당 확보는 hire_template과 공유한다.
저장은 생성자로 받은 `MemoryStoreP`로만 한다.
"""

from __future__ import annotations

from collections.abc import Callable, Iterable
from dataclasses import replace
from functools import cache
from itertools import groupby

from .. import hire_template
from ..constants import MEMORY_PROFILE
from ..runner import HermesAdmin
from .types import (
    KIND_USER_FACT,
    PAUSE_MEMORY_PROFILE_MISSING,
    STATUS_REMOVED,
    STATUSES,
    WHY_CHANGED,
    WHY_FINANCE,
    WHY_HEAD_ONLY,
    WHY_MIXED,
    WHY_NEAR_OUT,
    WHY_NO_SOURCE,
    WHY_NOT_LINKED,
    WHY_NOT_MARKED,
    WHY_OTHER_TARGET,
    WHY_PRIVATE,
    WHY_REMOVED,
    WHY_SOURCE_GONE,
    WHY_TAKEN_OUT,
    WHY_UNMANAGED,
    WHY_USER_FACT,
    ZONE_AUTO,
    ZONE_NOTE,
    ZONE_OUT,
    ZONE_PUT,
    ZONE_ROUTES,
    ConvMessage,
    DevLinks,
    HeadState,
    MemoryItem,
    MemorySource,
    MemoryStoreP,
    PurgePlan,
    zone_digest,
    zone_parse,
)

_NOT_REMOVED = tuple(s for s in STATUSES if s != STATUS_REMOVED)
_AT_LEAD, _AT_HEAD, _AT_OTHER = "lead", "head", "other"  # 출처 글이 이어진 곳(`_place`)


def unmanaged_profiles(mem: MemoryStoreP) -> set[str]:
    """헤드 자신은 직원 설정과 무관하게 늘 관리 중이다."""
    head = mem.state().profile
    return {p for p, managed in mem.scope_rows().items() if not managed and p != head}


class Scope:
    """헤드 지정과 관리 켬/끔 판정."""

    def __init__(self, mem: MemoryStoreP, external=None):
        self._mem = mem
        self.external = external
        # 개발실이 확인한 연결을 주는 함수(`DevLinks`를 돌려준다). 조립이 넣어 주고, 없으면 어느 기억도 구역 안이 아니다
        self.dev_links = None
        # 그 주제가 그 직원의 개발팀장 대화인지 답하는 함수(주제 id, 프로필). 조립이 넣어 주고, 개발실이 없으면 그런 대화도 없다
        self.lead_talk: Callable[[str, str], bool] = lambda topic_id, profile: False
        self._approval_epoch = 0

    @property
    def approval_epoch(self) -> int:
        """범위를 껐다가 다시 켜도 이전 대기 요청은 살아나지 않는다."""
        return self._approval_epoch

    # -- 지정 ----------------------------------------------------------------------------------------------------------
    def head(self) -> str:
        return self._mem.state().profile

    def is_head(self, profile: str, topic_id: str) -> bool:
        """헤드와 개발팀장이 같은 직원으로 저장돼 있어도 팀장 대화는 헤드의 대화가 아니다. 팀장은 헤드 기억을 개발 구역 안의 것만,
        `dev_knowledge`로만 받는다."""
        return bool(profile) and profile == self.head() and not self.lead_talk(topic_id, profile)

    def memory_profile(self) -> str:
        return _maint_owner(self._mem.state())

    def resolve_maintenance(self, admin: HermesAdmin, known: set[str], conflicts: set[str]) -> tuple[str, str | None]:
        """실제 정리 담당과 대체 사유를 정한다. 빈 결과는 정리 일시 정지다."""
        state = self._mem.state()
        if not state.profile:
            return "", None
        if state.memory_profile:
            return (state.memory_profile if state.memory_profile in known else ""), None
        available, reason = hire_template.ensure_internal(admin, MEMORY_PROFILE, known, conflicts)
        if available:
            return MEMORY_PROFILE, None
        return (state.profile if state.profile in known else ""), reason

    def assign(self, profile: str, memory_profile: str) -> HeadState:
        with self._mem.txn():
            old = self._mem.state()
            new = replace(old, profile=profile, memory_profile=memory_profile, revision=old.revision + 1)
            if new.memory_profile != old.memory_profile or _maint_owner(new) != _maint_owner(old):
                # 정리 담당이 바뀌면 정리 세션을 새로 열고, 정리 담당 때문에 멈춘 것은 푼다
                new = replace(new, maint_profile="", maint_session_id="")
                if new.pause_reason == PAUSE_MEMORY_PROFILE_MISSING:
                    new = replace(new, paused_until=None, pause_reason=None)
            self._mem.save_state(new)
            if old.profile and not self.is_managed(old.profile):
                # 헤드라서 관리 중이던 직원이 관리 밖이 됐다. 다시 헤드가 돼도 거둔 구역 소속은 되살아나지 않는다
                self._mem.clear_zone(profile=old.profile)
            self._approval_epoch += 1
            return new

    # -- 관리 켬/끔 ----------------------------------------------------------------------------------------------------
    def is_managed(self, profile: str) -> bool:
        return self._managed_fn()(profile)

    def set_managed(self, profile: str, managed: bool) -> None:
        with self._mem.txn():
            self._mem.set_scope(profile, managed)
            if not managed:
                # 앞선 정리 턴의 문맥에 관리에서 빠진 직원의 글이 남을 수 있다.
                self._mem.save_state(replace(self._mem.state(), maint_session_id=""))
                # 정리 작업을 기다리지 않는다. 그 전에 다시 켜도 거둔 구역 소속은 되살아나지 않는다
                self._mem.clear_zone(profile=profile)
            self._approval_epoch += 1

    def _managed_fn(self):
        """한 번 읽은 값으로 여러 직원을 판정하는 함수."""
        outside = unmanaged_profiles(self._mem)

        def managed(profile: str | None) -> bool:
            return bool(profile) and profile not in outside

        return managed

    # -- 메시지 범위 ---------------------------------------------------------------------------------------------------
    def _in_scope(self, message: ConvMessage, managed) -> bool:
        if not _from_managed(message, managed):
            return False
        # 개인 자료를 읽은 세션의 답은 재검색과 정리 모델 입력 양쪽에서 제외한다.
        return message.author_kind != "agent" or not self._private_session(message.topic_id, message.author_profile)

    def _private_session(self, topic_id: str, profile: str, *, unknown: bool = False) -> bool:
        """그 (주제, 직원) 세션이 개인 자료를 읽었는가. 세션이 없거나 판정할 곳이 없어 모르면 `unknown`이다."""
        flags = None if self.external is None else self._mem.session_for(topic_id, profile)
        return unknown if flags is None else self.external.is_private(flags)

    def in_scope(self, message: ConvMessage) -> bool:
        return self._in_scope(message, self._managed_fn())

    def filter(self, messages: list[ConvMessage]) -> list[ConvMessage]:
        managed = self._managed_fn()
        return [m for m in messages if self._in_scope(m, managed)]

    def source_profiles(self, messages: list[ConvMessage]) -> tuple[str, ...]:
        managed = self._managed_fn()
        out: set[str] = set()
        for m in messages:
            if not self._in_scope(m, managed):
                continue
            for p in (m.author_profile, *m.recipients):
                if p and managed(p):
                    out.add(p)
        return tuple(sorted(out))

    def managed_parts(self, source: MemorySource) -> tuple[MemorySource, ...]:
        """그 출처 범위에서 관리 밖의 글을 뺀 이어진 조각들(관련 직원은 그대로). 범위의 글이 남아 있지 않으면 나누지 않는다."""
        managed, parts = self._managed_fn(), []
        for inside, run in groupby(self._mem.source_messages(source, text=False) or (), key=lambda m: _from_managed(m, managed)):
            if inside:
                seqs = [m.seq for m in run]
                parts.append(replace(source, seq_from=seqs[0], seq_to=seqs[-1]))
        return tuple(parts) or (source,)

    # -- 기억 범위 -----------------------------------------------------------------------------------------------------
    def visible(self, item: MemoryItem, sources: tuple[MemorySource, ...]) -> bool:
        if item.status == STATUS_REMOVED or not self._all_managed(sources):
            return False
        # 본문과 출처를 따로 읽는 사이 정리가 항목을 지우거나 같은 번호로 다시 쓸 수 있다.
        # 출처를 바꾸는 쓰기도 판을 올린다. 출처가 원래 없던 메모도 같은 판이 남아 있을 때만 보인다.
        return self._mem.has_version(item.id, item.version)

    def memo_items(self, items: list[MemoryItem], projects: dict[str, str], topics: dict[str, str]) -> list[MemoryItem]:
        """같은 트랜잭션에서 읽은 목차와 출처. 판이 바뀔 수 없으므로 항목마다 다시 조회하지 않는다."""
        sources = self._mem.sources_of([i.id for i in items])
        managed = self._managed_fn()
        result = []
        for item in items:
            if item.sensitive or item.status == STATUS_REMOVED:
                continue
            if item.project_id is not None and item.project_id not in projects:
                continue
            if item.topic_id is not None:
                project = topics.get(item.topic_id)
                if project is None or item.project_id not in (None, project):
                    continue
            refs = sources[item.id]
            if all(s.topic_id in topics for s in refs) and self._all_managed(refs, managed):
                result.append(item)
        return result

    def _all_managed(self, sources: tuple[MemorySource, ...], managed=None) -> bool:
        if not sources:
            return True
        managed = managed or self._managed_fn()
        return all(managed(p) for s in sources for p in s.profiles)

    def purge_plan(self, profile: str) -> PurgePlan:
        items = self._mem.items(statuses=_NOT_REMOVED)
        srcs = self._mem.sources_of([i.id for i in items])
        delete_ids: list[str] = []
        topics: list[str] = []
        for item in items:
            sources = srcs.get(item.id, ())
            related = {p for s in sources for p in s.profiles}
            # 가림을 위해 옮겨 적은 직원 때문에 다른 직원의 주제를 다시 정리하지 않는다.
            matching = [s.topic_id for s in sources if profile in s.profiles and profile in self._mem.source_participants(s)]
            if not matching:
                continue  # 출처가 없거나 그 직원이 없는 항목은 건드리지 않는다
            if related == {profile}:
                delete_ids.append(item.id)
                continue
            # 섞인 항목: 그 항목의 주제(없으면 그 직원이 든 출처의 주제)를 다시 정리
            tids = [item.topic_id] if item.topic_id else matching
            for tid in tids:
                if tid not in topics:
                    topics.append(tid)
        return PurgePlan(delete_ids=tuple(delete_ids), rebuild_topics=tuple(topics))

    # -- 「HEJO 개발」 구역 ----------------------------------------------------------------------------------------------
    def dev_zone(self, item: MemoryItem, sources: tuple[MemorySource, ...], links: DevLinks | None, *, by: str | None = None,
                 marked: bool | None = None) -> str | None:
        """검사하는 순서가 이유의 순서(`ZONE_REASONS`)다. 결과를 저장해 두지 않고 부를 때마다 새로 본다."""
        if by is not None and by not in ZONE_ROUTES:
            raise ValueError(f"알 수 없는 길: {by}")
        mark = zone_parse(item.zone)
        if item.status == STATUS_REMOVED:
            return WHY_REMOVED
        if item.zone == ZONE_OUT and by != ZONE_PUT:  # 뺀 것은 헤드만 다시 넣는다
            return WHY_TAKEN_OUT
        if item.sensitive:
            return WHY_FINANCE
        if item.kind == KIND_USER_FACT:
            return WHY_USER_FACT
        if not sources:
            return WHY_NO_SOURCE
        messages: list[ConvMessage] = []
        for source in sources:
            found = self._mem.source_messages(source, text=False)
            if found is None:
                return WHY_SOURCE_GONE
            messages.extend(found)
        # 관련 직원 목록에는 정리 담당이 읽은 글의 직원만 있다. 범위 사이에 낀 관리 밖의 글은 글마다 봐야 안다
        withheld = set(map(self._withheld_fn(links), messages))
        if not self._all_managed(sources) or WHY_UNMANAGED in withheld:
            return WHY_UNMANAGED
        if WHY_PRIVATE in withheld:
            return WHY_PRIVATE
        places = {_place(m, links) for m in messages}
        if _AT_OTHER in places:
            return WHY_OTHER_TARGET
        if places == {None}:
            return WHY_NOT_LINKED
        if None in places:
            return WHY_MIXED
        route = by or (mark.route if mark else None)
        if _AT_HEAD in places and route != ZONE_NOTE:
            return WHY_HEAD_ONLY
        if mark is None and by in (None, ZONE_AUTO) and self._mem.near_out(item, sources):
            return WHY_NEAR_OUT
        if by is None:
            if mark is None:
                return WHY_NOT_MARKED
            return None if mark.digest == zone_digest(item, sources) else WHY_CHANGED
        if by != ZONE_PUT and not marked:  # `put`은 헤드의 말이 표시다
            return WHY_NOT_MARKED
        if by == ZONE_AUTO and item.user_confirmed:  # 누가 적었는지 모르는 항목이다. 필요하면 헤드가 넣는다
            return WHY_NOT_MARKED
        return None

    def links(self) -> DevLinks | None:
        """지금의 연결. 넣어 준 함수가 없거나 읽지 못했으면 None이고 그때는 모두 구역 밖이다(빈 값으로 바꾸지 않는다)."""
        if self.dev_links is None:
            return None
        try:
            found = self.dev_links()
        except Exception:  # noqa: BLE001 - 읽지 못한 까닭은 구역 판정에 쓰지 않는다
            return None
        return found if isinstance(found, DevLinks) else None

    def source_text_ok(self, source: MemorySource, links: DevLinks | None) -> bool:
        messages = self._mem.source_messages(source, text=False)
        return messages is not None and all(_place(m, links) == _AT_LEAD for m in messages)

    def lead_texts(self, messages: list[ConvMessage], links: DevLinks | None) -> list[ConvMessage]:
        hidden = cache(self._mem.secret_topic)  # 여기 오는 글은 개발실이 읽은 것이라 `MemoryStore`의 글 조건을 거치지 않았다
        return lead_texts([m for m in messages if not hidden(m.topic_id)], links, self._withheld_fn(links))

    def private_answers(self, topic_id: str, profile: str) -> bool:
        return self._mem.secret_topic(topic_id) or self._private_session(topic_id, profile, unknown=True)

    def titles_ok(self, topic_ids: Iterable[str]) -> set[str]:
        """제목을 정리 담당에게 보여도 되는 주제. 제목은 어느 글에서 왔는지 모르므로 모든 글이 관리 범위 안이고 개인 자료와 무관해야 한다.
        글이 없거나 세션을 확인하지 못하면 뺀다."""
        managed, seen, out = self._managed_fn(), set(), set()
        for m in self._mem.title_sources(topic_ids):
            seen.add(m.topic_id)
            if not _from_managed(m, managed) or (
                    m.author_kind == "agent" and self._private_session(m.topic_id, m.author_profile, unknown=True)):
                out.add(m.topic_id)
        return {t for t in seen - out if not self._mem.protected("topic." + t)}

    def _withheld_fn(self, links: DevLinks | None) -> Callable[[ConvMessage], str | None]:
        """글 하나를 팀장에게 줄 수 없는 이유(없으면 None)를 답하는 함수. 기억의 출처(`dev_zone`)와 팀장 대화의 글(`lead_texts`)이 이것
        하나를 쓴다. 관리 여부는 한 번만, 보호 표시는 세션과 주제마다 한 번만 읽는다."""
        managed, private_session = self._managed_fn(), cache(self._private_session)
        private_topic = cache(lambda topic_id: self._mem.protected("topic." + topic_id))

        def withheld(message: ConvMessage) -> str | None:
            if not _from_managed(message, managed):
                return WHY_UNMANAGED
            if message.author_kind == "agent":
                return WHY_PRIVATE if private_session(message.topic_id, message.author_profile) else None
            # 개인 자료를 읽은 직원이 있는 팀장 대화에서는 그 직원에게 물은 글에도 개인 자료가 있을 수 있다. 관제실 글은 원문을 주지
            # 않고 헤드가 적은 것만 나가므로 여기서 보지 않는다
            others = _place(message, links) == _AT_LEAD and not _with_lead(message, links)
            return WHY_PRIVATE if others and private_topic(message.topic_id) else None

        return withheld


def lead_texts(messages: list[ConvMessage], links: DevLinks | None,
               withheld: Callable[[ConvMessage], str | None] = lambda message: WHY_UNMANAGED) -> list[ConvMessage]:
    """팀장 대화의 글 가운데 그 팀장이 읽어도 되는 것(`ScopeP.lead_texts`). 팀장이 쓴 글과 직접 받은 글은 이미 그 팀장의 것이라
    `withheld`를 묻지 않는다. 판정을 주지 않으면 다른 직원의 글은 모르는 것이므로 모두 뺀다."""
    return [m for m in messages if _place(m, links) == _AT_LEAD and (_with_lead(m, links) or withheld(m) is None)]


def _with_lead(message: ConvMessage, links: DevLinks) -> bool:
    """그 대화의 팀장이 쓴 글이거나 직접 받은 사용자 글인가. 누가 팀장인지 모르면 거짓이다."""
    lead = links.leads.get(message.topic_id)
    return lead is not None and lead in ((message.author_profile,) if message.author_kind == "agent" else message.recipients)


def _from_managed(message: ConvMessage, managed) -> bool:
    """관리 켬인 직원의 답이거나, 관리 켬인 직원이 하나라도 받은 사용자 글인가(계약 6절 **헤드 관리 범위**의 범위 규칙)."""
    if message.author_kind == "agent":
        return managed(message.author_profile)
    return message.author_kind == "user" and any(managed(p) for p in message.recipients)


def _place(message: ConvMessage, links: DevLinks | None) -> str | None:
    """그 글이 이어진 곳. 이어지지 않았거나 연결을 읽지 못했으면 None. 여러 곳에 걸리면 더 좁게 주는 쪽을 고른다."""
    if links is None:
        return None
    if message.topic_id in links.other_topics:
        return _AT_OTHER
    if message.id in links.head_messages:
        return _AT_HEAD
    return _AT_LEAD if message.topic_id in links.lead_topics else None


def _maint_owner(state: HeadState) -> str:
    """명시 담당 또는 자동 확보 실패 시 정리할 헤드."""
    return state.memory_profile or state.profile
