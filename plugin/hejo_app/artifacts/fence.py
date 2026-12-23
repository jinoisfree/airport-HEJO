"""답 글에서 아티팩트 펜스와 표시 없는 결과물을 찾는다(계약 6절 **아티팩트**의 펜스). 공통 사례: `docs/artifact-fence-cases.json`."""

from __future__ import annotations

import hashlib
import re
from collections.abc import Iterator
from dataclasses import dataclass

from ..constants import (ARTIFACT_KINDS, ARTIFACT_MAX_CHARS, ARTIFACT_NOTE_MAX_CHARS, ARTIFACT_PER_REPLY_MAX,
                         ARTIFACT_TITLE_MAX_CHARS)

# 정규식은 모두 실패해도 되짚는 범위가 겹치지 않는 모양이다(긴 글에서 시간이 제곱으로 늘지 않게).
_TICKS = re.compile(r"( {0,3})(`{3,})")
_MARK = re.compile(r"hejo-artifact(?=[ \t]|\Z)")
_ATTR = re.compile(r'[ \t]+([A-Za-z0-9_-]+)="([^"]*)"')
_SLUG = re.compile(r"[a-z0-9-]{1,64}")
_TITLE_OPEN = re.compile(r"<title(?:\s[^<>]*)?>", re.IGNORECASE | re.ASCII)
_TITLE_CLOSE = re.compile(r"</title\s*>", re.IGNORECASE | re.ASCII)

# 언어 → (종류, 내용의 시작, 제목이 없을 때의 제목)
_DETECTED = {
    "html": ("web", ("<!doctype html", "<html"), "웹페이지"),
    "svg": ("image", ("<svg",), "그림"),
}


@dataclass(frozen=True)
class Fence:
    slug: str
    kind: str               # ARTIFACT_KINDS
    title: str
    note: str
    content: str            # LF, 끝 줄바꿈 없음. file이면 ""
    path: str | None        # file만
    start: int              # 원문에서 여는 줄의 시작 위치(코드포인트)
    end: int                # 닫는 줄의 끝 위치(그 줄의 줄바꿈 제외)
    detected: bool = False  # 표시 없는 html·svg에서 찾은 것


@dataclass(frozen=True)
class _Block:
    """닫힌 코드 블록 하나. 아티팩트 펜스도 같은 방법으로 닫힌다."""

    marked: bool            # 여는 줄이 아티팩트 펜스 모양(속성이 맞는지는 아직 모른다)
    info: str               # 여는 백틱 뒤의 글
    content: str
    start: int
    end: int


def parse(text: str) -> list[Fence]:
    """표시한 펜스만. 나온 순서, 최대 `ARTIFACT_PER_REPLY_MAX`개."""
    found: dict[str, Fence] = {}
    for block in _blocks(text):
        if len(found) >= ARTIFACT_PER_REPLY_MAX:
            break
        fence = _marked(block) if block.marked else None
        if fence is not None:
            found.setdefault(fence.slug, fence)     # 같은 id가 다시 나오면 뒤의 것이 잘못된 펜스다
    return list(found.values())


def detect(text: str, taken: list[Fence]) -> list[Fence]:
    """표시 없는 html·svg. `taken`(parse 결과)의 안쪽은 보지 않고, 그 slug와 겹치지 않게 하며, 남은 수만큼만 찾는다."""
    room = ARTIFACT_PER_REPLY_MAX - len(taken)
    used = {fence.slug for fence in taken}
    found: list[Fence] = []
    for block in _blocks(text):     # 블록은 겹치지 않으므로 아티팩트 펜스의 안쪽은 나오지 않는다
        if len(found) >= room:
            break
        fence = None if block.marked else _unmarked(block, used)
        if fence is not None:
            used.add(fence.slug)
            found.append(fence)
    return found


def scan(text: str) -> list[Fence]:
    """parse + detect를 나온 순서로 합친 것. 저장과 화면이 보는 최종 목록."""
    marked = parse(text)
    return sorted(marked + detect(text, marked), key=lambda fence: fence.start)


def _blocks(text: str) -> Iterator[_Block]:
    """닫힌 코드 블록을 나온 순서로. 줄마다 한 번만 본다. 닫히지 않은 블록은 글 끝까지이므로 그 뒤에는 아무것도 없다."""
    opened: tuple[int, int, bool, str] | None = None    # 여는 줄의 시작, 백틱 수, 아티팩트 모양, 뒤의 글
    body = position = 0
    lines = text.split("\n")
    for index, line in enumerate(lines):
        start = position
        position += len(line) + 1
        ticks = _TICKS.match(line)
        if ticks is None:
            continue
        if index < len(lines) - 1:
            line = line.removesuffix("\r")
        count, info = len(ticks[2]), line[ticks.end():]
        if opened is None:
            marked = not ticks[1] and count >= 4 and _MARK.match(info) is not None
            # 뒤에 백틱이 또 있으면 한 줄짜리 인라인 코드다. 아티팩트 펜스의 값에는 백틱이 올 수 있다.
            if marked or "`" not in info:
                opened, body = (start, count, marked, info), position
        elif count >= opened[1] and not info.strip(" \t"):
            content = text[body:start].replace("\r\n", "\n").removesuffix("\n")
            yield _Block(opened[2], opened[3], content, opened[0], start + len(line))
            opened = None


def _marked(block: _Block) -> Fence | None:
    values = _attributes(block.info)
    if values is None:
        return None
    slug, kind = values.get("id", ""), values.get("type", "")
    title, note = values.get("title", "").strip(), values.get("note", "")
    if (_SLUG.fullmatch(slug) is None or kind not in ARTIFACT_KINDS
            or not 1 <= len(title) <= ARTIFACT_TITLE_MAX_CHARS or len(note) > ARTIFACT_NOTE_MAX_CHARS):
        return None
    if kind == "file":
        path = values.get("path", "")
        return Fence(slug, kind, title, note, "", path, block.start, block.end) if path.strip() else None
    if not _content_ok(block.content):
        return None
    return Fence(slug, kind, title, note, block.content, None, block.start, block.end)


def _attributes(info: str) -> dict[str, str] | None:
    """`hejo-artifact` 뒤의 `이름="값"`들. 모양이 어긋나거나 같은 이름이 두 번이면 None."""
    rest = info.rstrip(" \t")
    position = len("hejo-artifact")
    values: dict[str, str] = {}
    while position < len(rest):
        pair = _ATTR.match(rest, position)
        if pair is None or pair[1] in values:
            return None
        values[pair[1]] = pair[2]
        position = pair.end()
    return values


def _unmarked(block: _Block, used: set[str]) -> Fence | None:
    language = block.info.split(maxsplit=1)
    rule = _DETECTED.get(language[0].lower()) if language else None
    if rule is None or not _content_ok(block.content):
        return None
    kind, heads, fallback = rule
    if not block.content.lstrip()[:20].lower().startswith(heads):
        return None
    title = _title(block.content)
    # 제목이 없는 것끼리는 서로 다른 결과물일 수 있어 내용으로 가른다
    base = slug = f"{kind}-{hashlib.sha256((title or block.content).encode('utf-8', 'surrogatepass')).hexdigest()[:8]}"
    number = 2
    while slug in used:
        slug = f"{base}-{number}"
        number += 1
    return Fence(slug, kind, title or fallback, "", block.content, None, block.start, block.end, detected=True)


def _title(content: str) -> str:
    opened = _TITLE_OPEN.search(content)
    closed = _TITLE_CLOSE.search(content, opened.end()) if opened else None
    if opened is None or closed is None:
        return ""
    return " ".join(content[opened.end():closed.start()].split())[:ARTIFACT_TITLE_MAX_CHARS]


def _content_ok(content: str) -> bool:
    return len(content) <= ARTIFACT_MAX_CHARS and bool(content.strip())
