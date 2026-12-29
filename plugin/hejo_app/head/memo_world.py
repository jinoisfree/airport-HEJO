"""소유자 앱의 메모 지도. 한 번의 읽기에서 허용한 점으로만 묶음·연결·차이를 만든다."""

from __future__ import annotations

import asyncio
import hashlib
import json
import re
from collections import Counter, defaultdict
from dataclasses import dataclass

from .. import errors
from ..clock import parse_ts
from ..constants import HEAD_MEMORY_GEN
from ..schedules.api import check_topic, read_notes
from . import screen, search
from .memory_store import MEMORY_ID_PREFIX
from .recall_api import invalid, owner_body
from .types import KIND_RECORD, STATUS_REMOVED, STATUS_SUPERSEDED

_UNDO_SECONDS = 300
_FIELDS = {
    "graph": {"op", "groups", "known", "q", "schedule"},
    "read": {"op", "id", "schedule"},
    "create": {"op", "request_id", "title", "body", "group", "link_to"},
    "edit": {"op", "id", "version", "title", "body"},
    "undo": {"op", "id", "request_id"},
}
_REF = re.compile(r"(@?)\[\[([^\[\]\n]{1,200})\]\]|\]\(hejo://memory/([a-z0-9_]+)\)|(?<!\w)@(mem_[a-f0-9]{12,24})(?![a-zA-Z0-9_])")


def _text(value):
    return isinstance(value, str) and bool(value.strip()) and "\0" not in value and not re.search(r"[\ud800-\udfff]", value)


def _validate(data):
    if not isinstance(data, dict) or not isinstance(op := data.get("op"), str) or op not in _FIELDS or data.keys() - _FIELDS[op]:
        raise invalid()
    if op in ("read", "edit", "undo") and not _text(data.get("id")):
        raise invalid()
    if op in ("create", "undo") and (not isinstance(data.get("request_id"), str)
                                    or not re.fullmatch("[0-9a-f]{32}", data["request_id"])):
        raise invalid()
    if any(not _text(data[k]) for k in ("group", "link_to") if k in data):
        raise invalid()
    if any(isinstance(data.get(k), str) and re.search(r"[\0\ud800-\udfff]", data[k]) for k in ("title", "body")):
        raise invalid()
    if op == "edit" and (type(data.get("version")) is not int or not {"title", "body"}.intersection(data)):
        raise invalid()
    if op == "graph":
        groups, known = data.get("groups", []), data.get("known", {})
        if not isinstance(groups, list) or not all(map(_text, groups)):
            raise invalid()
        if not isinstance(known, dict) or not all(_text(k) and _text(v) for k, v in known.items()):
            raise invalid()
        if "q" in data and (not _text(data["q"]) or len(data["q"]) > 200):
            raise invalid()
    if "schedule" in data:
        target = data["schedule"]
        if not isinstance(target, dict) or target.keys() != {"profile", "job_id"} or not all(map(_text, target.values())):
            raise invalid()


def _missing():
    return errors.not_found("메모를 찾을 수 없습니다.")


def _binding(service, target, topics):
    profile = target["profile"]
    row = service.schedules.book.get(profile, target["job_id"])
    if not row or row.topic_id not in topics or not service.head.scope.is_managed(profile):
        raise _missing()
    try:
        check_topic(service, row.topic_id, profile)
    except errors.ApiError:
        raise _missing() from None
    return row.topic_id


async def dispatch(request, service):
    data = await owner_body(request, 1024 * 1024)
    _validate(data)
    head = service.head
    epoch = head.scope.approval_epoch
    binding, notes = None, ()
    if target := data.get("schedule"):
        # 외부 호출 중에는 트랜잭션을 잡지 않는다. 요청 전과 결과를 합칠 때 모두 범위를 본다.
        with head.mem.txn():
            head.api.require_head()
            binding = _binding(service, target, head.mem.memo_places()[1])
        notes = await read_notes(service, **target)
    result = await asyncio.to_thread(_request, service, data, binding, notes)
    # 목차를 읽은 뒤 연결을 계산하는 동안 직원 관리나 헤드 지정이 바뀌면 이전 자료를 보내지 않는다.
    if epoch != head.scope.approval_epoch:
        raise _missing()
    return result


def _detail(item):
    return {"id": item.id, "title": screen.mask(item.line), "body": screen.mask(item.body), "version": item.version}


def _create(head, data, projects, topics):
    """같은 전송의 재시도는 같은 기본 키를 쓴다. 내용이 같은 별개 메모는 허용한다."""
    mem = head.mem
    group, target = data.get("group", "inbox"), data.get("link_to")
    project = None if group == "inbox" else group
    if project is not None and project not in projects:
        raise _missing()
    if target and not head.scope.memo_items(mem.memo_headers(target), projects, topics):
        raise _missing()
    line, body, _ = head.api.content_edit(None, {"line": data.get("title"), "body": data.get("body", "")})
    mid = MEMORY_ID_PREFIX + _rev(data["request_id"])
    old = mem.get(mid)
    if old is not None:
        if not head.scope.memo_items([old], projects, topics):
            raise _missing()
        if (old.version != 1 or (old.line, old.body, old.project_id) != (line, body, project)
                or mem.memo_links().get(mid) != target):
            raise errors.request_conflict(data["request_id"])
        return _detail(old)
    item = mem.add(memory_id=mid, kind=KIND_RECORD, line=line, body=body, project_id=project, gen=HEAD_MEMORY_GEN,
                   valid_from=mem.now(), user_confirmed=True, reason="user_note")
    if target:
        mem.link(mid, target, "derived_from", "user_note")
    return _detail(item)


def _undo(mem, item, request_id):
    if item.id != MEMORY_ID_PREFIX + _rev(request_id):
        raise _missing()
    age = (parse_ts(mem.now()) - parse_ts(item.created_at)).total_seconds()
    if item.version != 1 or not 0 <= age <= _UNDO_SECONDS:
        raise errors.conflict("저장 후 5분 안에 고치지 않은 메모만 되돌릴 수 있습니다.")
    mem.undo_memo(item.id)
    return {"id": item.id, "status": STATUS_REMOVED}


@dataclass(frozen=True)
class _Point:
    id: str
    title: str
    group: str
    topic: str | None
    version: int
    replacement: str | None = None


def _request(service, data, binding, notes):
    head = service.head
    mem, op = head.mem, data["op"]
    mid, query = data.get("id"), data.get("q")
    with mem.txn():
        head.api.require_head()
        projects, topics = mem.memo_places()
        if op == "create":
            return _create(head, data, projects, topics)
        if binding and _binding(service, data["schedule"], topics) != binding:
            raise _missing()
        items = head.scope.memo_items(mem.memo_headers(mid), projects, topics)
        if mid and items:
            if op == "undo":
                return _undo(mem, mem.get(mid), data["request_id"])
            if op == "edit":
                if items[0].version != data["version"]:
                    raise errors.revision_conflict(items[0].version)
                patch = {"body": data["body"]} if "body" in data else {}
                if "title" in data:
                    patch["line"] = data["title"]
                head.api.patch_memory(mid, patch)
            return _detail(mem.get(mid))
        if mid and not binding:
            raise _missing()
        manual = mem.memo_links()
        # 찾기는 기존 색인을 쓰되, 가려진 값만 맞은 후보는 아래에서 다시 거른다.
        hits = search.find(mem, query).words if query else None
        ids = [i.id for i in items if hits is None or i.id in hits]
        texts = mem.memo_texts(ids, search=bool(query)) if ids else {}

    points = [_Point(i.id, screen.mask(i.line), i.project_id or topics.get(i.topic_id, "inbox"), i.topic_id,
                     i.version, i.superseded_by if i.status == STATUS_SUPERSEDED else None) for i in items]
    if binding:
        for note in notes:
            title = screen.mask(note.key)
            if screen.MASK in title:
                continue
            key = "note_" + _rev(data["schedule"], title)
            body = screen.mask(note.value)
            if key == mid:
                return {"id": key, "title": title, "body": body, "version": 0, "editable": note.editable}
            points.append(_Point(key, title, topics[binding], binding, 0))
            texts[key] = (body, "")
    if mid:
        raise _missing()
    return _graph(points, projects, texts, manual, data)


def _rev(*values):
    raw = json.dumps(values, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.blake2s(raw, digest_size=12).hexdigest()


def _graph(points, projects, texts, manual, data):
    # 검색·묶음 끄기로 동명이 사라져도 원래 모호했던 제목을 연결하지 않는다.
    titles = {}
    for p in points:
        if screen.MASK not in p.title:
            titles[p.title] = None if p.title in titles else p.id
    if "groups" in data:
        enabled = set(data["groups"])
        points = [p for p in points if p.group in enabled]
    bodies = {p.id: screen.mask(texts[p.id][0]) for p in points if p.id in texts}
    if query := data.get("q"):
        candidates = {p.id: "\n".join((p.title, bodies[p.id], screen.mask(texts[p.id][1])))
                      for p in points if p.id in bodies}
        hits = search.recount(query, candidates).words
        points = [p for p in points if p.id in hits]
    visible = {p.id for p in points}
    counts = Counter(p.group for p in points)
    links = defaultdict(set)
    anchors = {}
    for p in points:
        # 공유 관계는 첫 점을 중심으로 N-1개만 잇는다. 본문과 대체는 방향을 유지한다.
        for kind, place in (("topic", p.topic), ("project", p.group)):
            if place and place != "inbox":
                first = anchors.setdefault((kind, place), p.id)
                if first != p.id:
                    links[p.id].add((kind, first))
        if p.replacement in visible and p.replacement != p.id:
            links[p.replacement].add(("supersedes", p.id))
        if manual.get(p.id) in visible:
            links[p.id].add(("manual", manual[p.id]))
        for match in _REF.finditer(p.title + "\n" + bodies.get(p.id, "")):
            at, wiki, uri, mention = match.groups()
            target = uri or mention or (wiki if wiki in visible else titles.get(wiki))
            if target in visible and target != p.id:
                links[p.id].add(("mention" if at or mention else "link", target))

    # 호출자가 가진 판과 비교한다. 삭제와 권한 회수는 똑같이 처리하며 DB 전체 순번은 보내지 않는다.
    known = data.get("known", {})
    nodes, edges, groups = [], [], []
    for p in points:
        outgoing = sorted(links[p.id])
        rev = _rev(p.title, p.group, p.version, outgoing, bodies.get(p.id) if p.version == 0 else None)
        if known.get(p.id) != rev:
            nodes.append(dict(id=p.id, title=p.title, group=p.group, version=p.version, rev=rev))
            edges.extend({"from": p.id, "to": target, "kind": kind} for kind, target in outgoing)
    for group, count in counts.items():
        title = "미분류" if group == "inbox" else screen.mask(projects[group])
        rev = _rev(title, count)
        if known.get(group) != rev:
            groups.append(dict(id=group, title=title, count=count, rev=rev))
    return dict(nodes=nodes, groups=groups, edges=edges, removed=sorted(known.keys() - visible - counts.keys()))
