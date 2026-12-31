"""개발팀장의 전문 읽기(계약 1.9.1절 **팀장의 읽기 op**의 material). 문서·코드·바뀐 부분·계획·팀장 대화·세션 기록을 읽기만 한다.

- 받는 것은 서버가 준 번호, `from`, `next`, 낱말, 종류뿐이다. 경로는 받지 않고, 목록에 없는 것은 모두 같은 거절(not_found)이다.
- 무엇을 읽을 수 있는지는 부른 쪽이 `Sources`로 준다. 저장·연결·신원 확인은 하지 않고 기록(로그)도 남기지 않는다.
- 글은 통째로 가린 뒤에 나누고 찾는다. 그래서 조각의 경계에서 비밀 값이 새지 않고, 가린 값은 찾기에도 걸리지 않는다.
- 이어 읽기 `from`과 이어 찾기 `next`는 판과 가린 뒤의 글의 지문을 담는다. 어느 쪽이든 바뀌었으면 restart로 거절한다.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
from bisect import bisect_right
from contextlib import contextmanager
from dataclasses import dataclass, field
from functools import cached_property
from typing import Any, Callable, Iterable, Mapping

from ...head import screen
from . import flow as flows
from . import git
from .lead import HEAD_MARK, RELAY_PREFIX

KINDS = ("docs", "plan", "report", "diff", "code", "talk")   # 찾기의 차례. 뒤에 글이 붙는 talk이 끝이다
CHUNK = 20000            # 한 번에 주는 글자 수
HITS = 50                # 한 번에 주는 찾은 곳 수
ITEMS = 1000             # 세션 기록에서 받는 항목 수(연결부의 한도)
WORD_MAX = 200
CODE_TYPES = ("swift", "py", "js", "mjs", "sh", "css", "html", "sql", "yaml", "toml", "plist")

_FIXED = ("docs/ARCHITECTURE.md", "docs/api-contract.md")
_PAST = re.compile(r"docs/changes/[^/]+/(?:result|handoff|plan-review|verdict)\.md")
_PLAN = re.compile(r"docs/changes/(?P<folder>[^/\\\x00-\x1f]+)/(?:handoff|design)\.md")
# 내용을 주지 않는 파일: 가짜 비밀 값 모음, 열쇠·DB·환경 파일, 그림
_BARRED_FILES = frozenset({"scripts/fixtures/private-samples.txt"})
_BARRED_TYPES = frozenset({"pem", "p12", "p8", "pfx", "key", "db", "sqlite", "sqlite3",
                           "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico", "icns", "svg",
                           "pdf"})
_FILE_MODES = ("100644", "100755")
_FILE_BYTES = 8 * 1024 * 1024                         # 작업 사본에서 여는 계획 문서의 한도
_LETTER = {"docs": "d", "plan": "p", "report": "r", "diff": "x", "code": "c", "talk": "t"}
_NUMBER = re.compile(r"[dprxct][0-9a-f]{10}")
_FROM = re.compile(r"(\d{1,12})\.([0-9a-f]{10})")
_NEXT = re.compile(r"(\d{1,9})\.(\d{1,15})\.([0-9a-f]{10})")

_MESSAGES = {
    "invalid": "입력을 확인하세요.",
    "not_found": "찾을 수 없습니다.",
    "restart": "바뀌었으니 목록부터 다시 읽으세요.",
    "unavailable": "지금은 읽지 못했습니다. 잠시 뒤 다시 하세요.",
}


class Denied(Exception):
    """거절. code는 _MESSAGES의 이름이고 message는 팀장에게 그대로 줄 문장이다(경로·까닭 없음)."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code
        self.message = _MESSAGES[code]


class _Broken(Exception):
    """원본(git·대화·Paseo)을 읽지 못했다. "없음"으로 답하지 않으려고 따로 둔다."""


# ---- 부르는 쪽이 주는 것 ----

@dataclass(frozen=True)
class OtherPlan:
    """계획을 함께 볼 다른 진행 개발 하나. 대상이 HEJO이고 끝나거나 보관되지 않은 것만 읽는다(아니면 여기서 버린다)."""
    ref: str                                           # 그 개발의 번호(작업 id). 문서 번호를 만드는 데만 쓰고 답에 싣지 않는다
    title: str
    checkout: str
    commit: str | None                                 # 그 작업 사본의 HEAD
    names: tuple[str, ...]                             # 그 세션의 마지막 계획 블록이 적은 문서(plan_names)
    public: bool = False                               # 대상이 HEJO 저장소인지
    live: bool = False                                 # 끝나거나 취소되거나 보관되지 않았는지


@dataclass(frozen=True)
class Sources:
    """이 개발에서 읽을 수 있는 것. 부를 때마다 새로 만든다. 함수는 그 종류를 볼 때만 부르고, 실패하면 예외를 올린다."""
    public: bool                                       # 대상이 HEJO 저장소인지. 아니면 계획과 보고만 읽는다
    checkout: str | None
    commit: str | None                                 # 읽을 커밋(시작·계획은 HEAD, 푸시 전은 올릴 커밋)
    base: str | None = None                            # 바뀐 부분의 기준 커밋
    plans: tuple[str, ...] = ()                        # 자기 세션의 마지막 계획 블록이 적은 문서(plan_names)
    others: tuple[OtherPlan, ...] = ()
    topic: str | None = None                           # 팀장 대화의 주제
    talk: Callable[[], list] | None = None             # 팀장 대화의 글 [{topic, seq, author, text, id?, at?, staff?(팀장이 아닌 직원의 이름)}]
    talk_whole: bool = False                           # talk이 대화 전체에서 고른 것인지. 그러면 앞 번호가 비어도 잘린 것이 아니다
    record: Callable[[], list] | None = None           # 세션 기록: 연결부의 timeline(session, ITEMS, full=True) 그대로
    checks: Callable[[], Any] | None = None            # 시험 기록: workflow.status의 verification 원본
    read: Mapping[str, dict] = field(default_factory=dict)   # 지금까지 읽은 곳(note가 만든 값)


@dataclass(frozen=True)
class Reply:
    """답 하나. body는 팀장에게 줄 값이고, given은 읽은 곳에 더할 것(read만. note에 넣는다)이다."""
    body: dict
    given: dict | None = None


def note(read: Mapping[str, dict] | None, given: dict | None) -> dict:
    """읽은 곳에 이번에 건넨 것을 더한 새 값 {번호: {name, basis, mark, size, cut, spans}}. 글은 담지 않는다.
    내용이 바뀐 문서는 처음부터 다시 센다."""
    out = dict(read or {})
    if not given:
        return out
    entry = {k: given[k] for k in ("name", "basis", "mark", "size", "cut")}
    before = out.get(given["document"])
    spans = before["spans"] if isinstance(before, dict) and before.get("mark") == given["mark"] else []
    joined: list[list[int]] = []
    for start, end in sorted([*(tuple(s) for s in spans), tuple(given["span"])]):
        if joined and start <= joined[-1][1]:
            joined[-1][1] = max(joined[-1][1], end)
        else:
            joined.append([start, end])
    out[given["document"]] = dict(entry, spans=joined)
    return out


def reached(entry: Mapping[str, Any]) -> tuple[int, bool]:
    """읽은 곳 하나의 (건넨 글자 수, 끝까지인지). 앞부분이 잘린 자료(cut)는 다 받아도 끝까지가 아니다."""
    chars = sum(end - start for start, end in entry["spans"])
    return chars, chars >= entry["size"] and entry["cut"] is None


def plan_names(items: Any, workflow: str | None = None) -> tuple[str, ...]:
    """세션 기록(연결부 항목)의 마지막 계획 블록(status plan)이 적은 계획 문서 이름. 계획 블록이 없으면 빈 값이다.

    블록에 문서 이름이 없으면 적힌 폴더의, 폴더도 없으면 개발 흐름 번호 폴더의 두 문서로 본다. 있는지는 읽을 때 확인한다."""
    for item in reversed(items if isinstance(items, list) else []):
        if not isinstance(item, dict) or item.get("kind") != "assistant_message" or item.get("actor") != "parent":
            continue
        blocks = re.findall(r"<paseo-workflow>(.*?)</paseo-workflow>", item.get("text") or "", re.S)
        try:
            data = json.loads(blocks[-1]) if blocks else None
        except ValueError:
            continue
        if not isinstance(data, dict) or data.get("status") != "plan":
            continue
        said = json.dumps(data, ensure_ascii=False)
        found = re.findall(r"(?<![\w.-])docs/changes/\w[\w.-]*/(?:handoff|design)\.md(?![\w-])", said)
        if not found:
            folders = re.findall(r"(?<![\w.-])docs/changes/(\w[\w.-]*)", said)
            folders = folders or ([workflow] if isinstance(workflow, str) and re.fullmatch(r"\w[\w.-]*", workflow) else [])
            found = [f"docs/changes/{f.rstrip('.')}/{leaf}.md" for f in folders for leaf in ("handoff", "design")]
        return tuple(dict.fromkeys(found))
    return ()


# ---- 가림 ----

_CODE, _DOC, _OPEN = "code", "doc", "open"             # 코드 / 커밋된 문서 / 올리지 않은 글(커밋 전 계획·대화·보고)
_STOP = r"\s'\"`<>()\[\]{},;"
_TAIL = rf"[^{_STOP}]*"
_KEY_BLOCK = re.compile(
    r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"
    r"(?:[A-Za-z0-9+/=\s\\\"',:.-]{0,20000}?-----END [A-Z0-9 ]*PRIVATE KEY-----"
    r"|(?:\s*[ +-]?[A-Za-z0-9+/=]{20,}(?=\s|$))+)")
_MORE_TOKEN = re.compile(r"(?<![A-Za-z0-9_])npm_[A-Za-z0-9]{36}")
_CODE_BEARER = re.compile(r"(\bBearer[ \t]+)[A-Za-z0-9._~+/=-]{16,}", re.I)
# 집·임시 폴더와 파일·저장소 주소. 이 컴퓨터의 주소(API 예)는 남긴다. 앞 글자는 ASCII만 본다(한글에 붙은 경로도 가린다).
_PLACES = (
    r"https?://(?!(?:127\.0\.0\.1|localhost)(?::\d+)?(?:[/?#]|(?![\w.:@-])))" + rf"[^{_STOP}]+",
    rf"(?<![A-Za-z0-9])(?:file|ssh|git|ftp|wss?):/+[^{_STOP}]+",
    rf"(?<![A-Za-z0-9_.-])[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+:[^{_STOP}]+",
    rf"(?<![A-Za-z0-9.-])(?:github\.com|gitlab\.com|bitbucket\.org)[/:][^{_STOP}]+",
    rf"%2[Ff](?:Users|home|tmp|private)%2[Ff]{_TAIL}",
    rf"/Users/[^{_STOP}/]+(?:(?: [A-Za-z0-9._-]+){{0,3}}/{_TAIL})?",
    rf"(?<![A-Za-z0-9_.~-])/(?:home|Volumes)/[^{_STOP}/]+(?:(?: [A-Za-z0-9._-]+){{0,3}}/{_TAIL})?",
    rf"(?<![A-Za-z0-9_.~/-])~[A-Za-z0-9_-]*/{_TAIL}",
    rf"(?<![A-Za-z0-9_.~-])(?:/private)?/(?:tmp|var/tmp|var/folders)/{_TAIL}",
)
# 가리지 않을 것: 커밋 해시(확인하지 못한 것은 먼저 가려져 남지 않는다)와 API 경로. 앞에서 가린 자리(표시 글자)는 경로를 끊지 않고,
# `이름=값`으로 이어지는 칸은 경로로 보지 않는다. base64 값이 도중에 끊기지 않게, 빈 칸(`//`)과 `.` 앞의 `=`도 경로에 넣는다.
_KEEP = re.compile(
    r"(?P<commit>(?<![0-9A-Za-z])[0-9a-f]{40}(?:[0-9a-f]{24})?(?![0-9A-Za-z]))"
    r"|(?<![A-Za-z0-9_.~/@%+-])/(?:api|studio)(?![\w-])"
    r"(?:/+(?:[A-Za-z0-9_.+\U000F0000-\U0010FFFD-]+={0,2}(?![A-Za-z0-9_+=-])|\{[^{}\s/:=]{1,40}\}|<[^<>\s/:=]{1,40}>|…|\*{1,2}))*"
    r"/*")
# 값의 일부가 아니라 경로로 보는 칸: 낱말과 판 번호. 더 짧은 소문자 칸은 무작위 값을 `/`로 나눠도 흔히 나온다.
_STEP = re.compile(r"[a-z]{3,}|v\d{1,2}")
_HASH = re.compile(r"(?<![0-9A-Za-z])[0-9a-f]{40}(?:[0-9a-f]{24})?(?![0-9A-Za-z])")
_UUID = re.compile(r"(?<![0-9A-Za-z-])[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![0-9A-Za-z-])")
_WORDS = re.compile(r"[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+")


def _wordy(value: str) -> bool:
    """경로·칸 이름처럼 낱말로 이어진 글자인지. 무작위 값은 대소문자와 숫자가 섞여 낱말이 짧게 끊긴다. `+`와 `=`은 base64의 글자다."""
    def even(part: str) -> bool:
        words = _WORDS.findall(part)
        return bool(words) and sum(map(len, words)) >= 3 * len(words)
    return not {"+", "="} & set(value) and even(value) and all(even(p) for p in re.split(r"[/_-]", value) if len(p) >= 8)


def _is_card(m: re.Match) -> bool:
    """코드의 카드번호 모양인지. 이어 쓴 숫자는 시각·자리 채움과 섞이므로 카드의 첫 자리와 검사 숫자가 맞는 홀로 선 것만 본다."""
    digits = m.group(0)
    if not digits.isdigit():
        return True
    around = m.string[max(m.start() - 1, 0):m.start()] + m.string[m.end():m.end() + 1]
    total = sum(d if i % 2 == 0 else (d * 2 - 9 if d > 4 else d * 2) for i, d in enumerate(map(int, reversed(digits))))
    return digits[0] in "23456" and total % 10 == 0 and re.search(r"[A-Za-z0-9_]", around) is None


_PERMISSION = "permission"


def mask_permission(text: str) -> str:
    """허락 내용은 경로만 구별한다. 문서의 칸 이름·커밋 예외는 적용하지 않는다."""
    return _shield(text, _PERMISSION)[0] if "/" in text else screen.mask(text)


_DATA_TYPES = {"plist", "xml", "yaml", "yml", "toml", "ini", "json", "jsonc", "cfg", "conf", "properties", "sql"}
_SENSITIVE = re.compile(
    r"password|passwd|pwd|passphrase|secret|token|비밀번호|암호|비밀|토큰"
    r"|(?:api|private|access|client|signing|encryption|auth|개인|접근|서명|암호화)[ _-]*(?:key|키)"
    r"(?=$|[^a-z0-9]|(?-i:[A-Z][a-z]))", re.I)
_TOP_FIELD = re.compile(r"^[\w.-]+[ \t]*[:=]", re.M)
_SQL_SECRET = re.compile(r"\bidentified\b|" + _SENSITIVE.pattern, re.I)
# 따옴표와 주석 속 세미콜론은 문장의 끝이 아니다. 닫히지 않은 경우 끝까지 한 덩어리로 본다.
_SQL_PART = re.compile(
    r"""--[^\n]*|#[^\n]*|/\*.*?(?:\*/|\Z)|(?P<tag>\$\w*\$).*?(?:(?P=tag)|\Z)"""
    r"""|'(?:\\.|''|[^'\\])*+'?|"(?:\\.|""|[^"\\])*+"?|\x60[^\x60]*\x60?|;""", re.S)


def data_type(name: str) -> str:
    ext = name.rsplit(".", 1)[-1].lower()
    return ext if ext in _DATA_TYPES else ""


def _hidden_ranges(text: str, fmt: str):
    if fmt == "sql":
        start = 0
        for part in _SQL_PART.finditer(text):
            if part[0] == ";":
                if match := _SQL_SECRET.search(text, start, part.start()):
                    yield match.start(), part.start()
                start = part.end()
        if match := _SQL_SECRET.search(text, start):
            yield match.start(), len(text)
        return

    # 값의 문법을 추측하지 않는다. 다음 독립 항목을 구분하기 어려우면 남은 글도 가린다.
    at = 0
    while match := _SENSITIVE.search(text, at):
        start = text.rfind("\n", 0, match.start()) + 1
        end = len(text)
        if fmt in {"yaml", "yml", "ini", "properties", "cfg", "conf", "toml"}:
            following = _TOP_FIELD.search(text, match.end())
            if following and (fmt != "toml" or not any(q in text[start:following.start()] for q in ('"""', "'''", "["))):
                end = following.start()
        yield start, end
        at = end


_SQL_LITERAL = re.compile(
    r"\bidentified\s+(?:with\s+\S+\s+)?by\b(?:\s+password\b)?+"
    r"(?:\s|/\*.*?\*/)++"
    r"""(?:'(?P<single>(?:\\.|''|[^'\\])*+)'"""
    r'''|"(?P<double>(?:\\.|""|[^"\\])*+)"'''
    r"""|(?P<quote>\\['"])(?P<escaped>.*?)(?P=quote)"""
    r"""|(?P<bare>(?!--|//|/\*|#)[^\s;,'"\\\x60()]+))""", re.I | re.S)
_PLIST_LITERAL = re.compile(
    r"<key\s*>(?P<name>[^<]*)</key\s*>\s*(?:<!--.*?-->\s*)*+"
    r"<(?P<tag>string|data)\s*>(?P<value>.*?)</(?P=tag)\s*>", re.I | re.S)


def _embedded(text: str, hole: str) -> str:
    """문자열 안의 값만 가린다. 따옴표 없는 SQL 값은 같은 줄에서만 읽는다."""
    def mask(match: re.Match) -> str:
        if match.re is _PLIST_LITERAL:
            if not _SENSITIVE.search(match["name"]):
                return match[0]
            field = "value"
        else:
            field = match.lastgroup
            # 값 없는 한 줄 주석과 그 다음 줄의 독립 문자열을 이어 붙이지 않는다.
            if "\n" in match.string[match.start():match.start(field)]:
                if field == "bare":
                    return match[0]
                line = match.string[match.string.rfind("\n", 0, match.start()) + 1:match.start()]
                if "#" in line or "//" in line or "--" in line:
                    return match[0]
        start, end = match.span(field)
        return (match.string[match.start():start] + hole + "\n" * match[field].count("\n")
                + match.string[end:match.end()])

    return _PLIST_LITERAL.sub(mask, _SQL_LITERAL.sub(mask, text))


def _shield(text: str, rule: str, known: Iterable[str] = (), places: re.Pattern | None = None,
            *, fmt: str = "") -> tuple[str, list[int]]:
    """가린 글과 가린 자리들(가린 글에서 `[가림]`이 시작하는 곳). 줄 수는 바뀌지 않는다.

    코드는 값의 모양이 분명한 것만, 문서는 `screen.mask`로, 올리지 않은 글은 집·임시 폴더와 주소까지 가린다. `mask`가 함께 지우는
    API 경로·낱말로 된 긴 이름·실제 커밋은 남기되, 비밀 값의 판정이 먼저다: 그 안에 든 값은 그 값만 가린다. 가린 자리는 글에 없는
    글자 하나로 표시해 두었다가 마지막에 바꾼다(원래 글에 있던 `[가림]`과 섞이지 않게)."""
    used = {ord(c) for c in set(text) if ord(c) >= 0xF0000}
    spare = (chr(n) for n in range(0xF0000, 0x10FFFE) if n not in used)
    hole, literal = next(spare), next(spare)

    def filled(m: re.Match) -> str:
        return hole + "\n" * m.group(0).count("\n")

    if fmt:
        pieces, at = [], 0
        for start, end in _hidden_ranges(text, fmt):
            pieces.extend((text[at:start], hole, "\n" * text.count("\n", start, end)))
            at = end
        pieces.append(text[at:])
        text = "".join(pieces)
    # 설정 파일의 평범한 항목 안에도 SQL과 plist 문자열이 들어갈 수 있다.
    if fmt != "sql":
        text = _embedded(text, hole)
    text = _MORE_TOKEN.sub(hole, _KEY_BLOCK.sub(filled, text))
    if rule == _CODE:
        text = screen._PREFIXED_TOKEN.sub(hole, text)
        text = _CODE_BEARER.sub(lambda m: m.group(1) + hole, text)
        text = screen._RRN.sub(hole, text)
        text = screen._CARD.sub(lambda m: hole if _is_card(m) else m.group(0), text)
    else:
        if rule == _OPEN and places is not None:
            text = places.sub(hole, text)
        text = text.replace(screen.MASK, literal)

        # 경로·칸 이름은 잠시 짧은 대역으로 바꿔 둔다. "토큰: 이름"이나 "Bearer 이름"처럼 값의 자리에 있으면 대역도 함께 가려진다.
        stand, names = "zq", []
        while stand in text:
            stand += "q"

        def keep(name: str) -> str:
            names.append(name)
            return f"{stand}{len(names) - 1:06d}{'x' * 12}"

        def restore(m: re.Match) -> str:
            return kept.sub(restore, names[int(m[1])])  # 긴 이름 안에 UUID의 대역이 들어 있을 수 있다

        def random(m: re.Match) -> str:
            return screen._b64_sub(m).replace(screen.MASK, hole)

        def segment(m: re.Match) -> str:
            found = m.group(0)
            return found if _wordy(found) and (len(found) < 32 or "_" in found) else random(m)

        def joined(m: re.Match) -> str:
            """`/`가 든 base64 값. 칸으로 나누면 조각이 짧아 알아볼 수 없으므로 먼저 이어진 채로 본다. 판정은 칸 하나의 것과 같고 길이만
            경로인 칸을 빼고 센다. 값의 앞뒤에 있는 경로인 칸은 남긴다."""
            steps = m.group(0).split("/")
            odd = [i for i, step in enumerate(steps) if step and not _STEP.fullmatch(step)]
            if len(odd) < 2:                                       # 한 칸에 든 값은 segment가 본다
                return m.group(0)
            first, last, value = odd[0], odd[-1] + 1, "".join(steps[i] for i in odd)
            if len(value) < 16 or _wordy("/".join(steps[first:last])) or re.sub(".+", random, value) != hole:
                return m.group(0)
            return "/".join((*steps[:first], hole, *steps[last:]))

        def path(name: str) -> str:
            """남길 경로나 긴 이름. 무작위 값을 이어진 채로 먼저, 그다음 칸마다 가리고, 계좌·주민·카드번호는 그 번호만 가린다. 실제 커밋은
            숫자가 이어져도 남긴다."""
            name = runs.sub(joined, _HASH.sub(lambda m: keep(m.group(0)), name))
            name = re.sub(r"[^/]{16,}", segment, name)
            name = screen._ACCOUNT_WORD.sub(lambda m: m.group(1) + hole, name)
            name = screen._CARD.sub(hole, screen._RRN.sub(hole, name))
            return screen._ACCOUNT.sub(screen._account_sub, name).replace(screen.MASK, hole)

        def named(found: str) -> bool:
            return ("/" in found or (rule != _PERMISSION and "_" in found)) and _wordy(found)

        def masked(piece: str) -> str:
            # 무작위 값은 먼저 통째로 가린다. `mask`는 그 안의 숫자 묶음을 먼저 지워 앞뒤 조각을 남길 수 있다.
            piece = screen._B64.sub(lambda m: m.group(0) if named(m.group(0)) else random(m), piece)
            # "비밀번호: 값"은 긴 이름을 대역으로 바꾸기 전에 본다. 이름이 대역이 되면 뒤의 값을 알아볼 수 없다.
            for labeled in (screen._PASSWORD_SEP, screen._KEY_VALUE):
                piece = labeled.sub(lambda m: m.group(1) + hole, piece)
            return screen.mask(screen._B64.sub(lambda m: keep(path(m.group(0))) if named(m.group(0)) else m.group(0), piece))

        known, kept = frozenset(known), re.compile(rf"{stand}(\d{{6,}})x{{12}}")
        runs = re.compile(rf"{kept.pattern}|(?:(?!{kept.pattern})[A-Za-z0-9+/=])+")    # 커밋과 UUID의 대역에서 끊는다
        if rule == _PERMISSION:
            # /api와 /studio도 값의 일부일 수 있어 앞의 토큰 이름과 떼지 않는다.
            text = screen._PREFIXED_TOKEN.sub(hole, text)
            text = screen._HEX.sub(hole, text)
            out = [masked(text)]
        else:
            text = _UUID.sub(lambda m: keep(m.group(0)), screen._PREFIXED_TOKEN.sub(hole, text))
            text = screen._HEX.sub(lambda m: m.group(0) if m.group(0) in known else hole, text)
            out, at = [], 0
            for m in _KEEP.finditer(text):
                out += [masked(text[at:m.start()]), m.group(0) if m.group("commit") else path(m.group(0))]
                at = m.end()
            out.append(masked(text[at:]))
        text = kept.sub(restore, "".join(out)).replace(screen.MASK, hole).replace(literal, screen.MASK)
    parts, holes, at = text.split(hole), [], 0
    for part in parts[:-1]:
        holes.append(at + len(part))
        at += len(part) + len(screen.MASK)
    return screen.MASK.join(parts), holes


# 바뀐 부분의 덩이 머리. 제목은 git이 기준 파일의 앞줄에서 옮긴 것이다
_HUNK_HEAD = re.compile(r"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?: (?P<title>.*))?")


def _lines(raw: str, seen: str, holes: list[int]) -> list[tuple[str, str, list[int]]]:
    """전문의 줄마다 (원래 줄, 가린 줄, 그 줄 안의 가린 자리). 여러 줄에 걸친 값은 첫 줄에만 표시가 있으므로, 지워진 나머지 줄에도 붙인다."""
    out, at, i = [], 0, 0
    for before, after in zip(raw.split("\n"), seen.split("\n"), strict=True):
        inside, end = [], at + len(after)
        while i < len(holes) and holes[i] < end:
            inside.append(holes[i] - at)
            i += 1
        out.append((before, after, inside) if inside or before == after else (before, screen.MASK + after, [0]))
        at = end + 1
    return out


def _patched(text: str, rule: str, old: list, new: list) -> tuple[str, list[int]]:
    """바뀐 부분의 가린 글과 가린 자리. 줄은 양쪽 파일의 전문을 가린 것(`_lines`)에서 꺼낸다: 바뀐 부분만 보고는 여러 줄에 걸친 값의
    가운데 줄을 알아볼 수 없다. 앞뒤 문맥은 한쪽에서라도 가린 줄이면 가린 것을 준다. 전문과 맞지 않으면 주지 않는다."""
    head, cut, body = text.partition("\n@@ ")
    rows, sides, at, end = [_shield(head, rule)], (old, new), [0, 0], [0, 0]
    for row in f"@@ {body}".split("\n") if cut else ():
        if row.startswith("\\"):                       # "\ No newline at end of file"
            rows.append((row, []))
        elif at != end:
            which = {"-": (0,), "+": (1,)}.get(row[:1], (0, 1))
            if any(at[s] >= min(end[s], len(sides[s])) or sides[s][at[s]][0] != row[1:] for s in which):
                raise _Broken
            _, seen, inside = min((sides[s][at[s]] for s in which), key=lambda line: len(line[1]) - len(line[2]) * len(screen.MASK))
            rows.append((row[:1] + seen, [1 + h for h in inside]))
            for s in which:
                at[s] += 1
        elif (found := _HUNK_HEAD.fullmatch(row)) is not None:
            for s in (0, 1):
                first, count = int(found[1 + 2 * s]), int(found[2 + 2 * s] or 1)
                at[s] = first - 1 if count else first
                end[s] = at[s] + count
            title = (found["title"] or "").rstrip("\ufffd")            # git이 긴 제목을 글자 가운데에서 잘랐을 수 있다
            above = [line for line in old[:at[0]] if title in line[0]] if title else []
            if title and (not above or any(line[2] for line in above)):
                rows.append((row[:found.start("title")] + screen.MASK, [found.start("title")]))
            else:
                rows.append((row, []))
        elif row:
            raise _Broken
        else:
            rows.append((row, []))
    holes, start = [], 0
    for seen, inside in rows:
        holes += [start + h for h in inside]
        start += len(seen) + 1
    return "\n".join(seen for seen, _ in rows), holes


_OPEN_PLACES = re.compile("|".join(_PLACES))


def veil(text: str, *, fmt: str = "") -> tuple[str, int]:
    """올리지 않은 글의 규칙으로 가린 글과 가린 곳의 수. 헤드 기억과 대화 원문을 팀장에게 건넬 때(`knowledge`) 쓴다.
    같은 글에는 같은 결과가 나온다(이어 읽기의 자리가 흔들리지 않는다)."""
    out, holes = _shield(text, _OPEN, places=_OPEN_PLACES, fmt=fmt)
    return out, len(holes)


# ---- 자료 하나 ----

def _digest(*parts: Any) -> str:
    return hashlib.sha256("\0".join(map(str, parts)).encode("utf-8", "surrogatepass")).hexdigest()


def _number(kind: str, *parts: str) -> str:
    return _LETTER[kind] + _digest(kind, *parts)[:10]


@dataclass(frozen=True)
class _Doc:
    kind: str
    number: str
    name: str
    basis: str                                         # 판. 커밋된 것은 커밋, 커밋 전 문서는 내용 해시
    rule: str
    parts: tuple[tuple[str, str], ...] = ()            # (서버가 붙인 머리, 글). 세션 기록만 여럿이다
    obj: str | None = None                             # git 개체. 글은 볼 때 읽는다
    sides: tuple[str | None, str | None] | None = None  # 바뀐 부분의 양쪽 파일 개체. 가릴 자리를 그 전문에서 정한다
    formats: tuple[str, str] = ("", "")
    checkout: str | None = None
    cut: int | None = None                             # 앞부분을 받지 못했으면 받은 것의 가장 앞 순번
    seq: int = 0                                       # 팀장 대화의 글 번호


_HEADING = re.compile(r"^(?:[ \t]*(?P<fence>```|~~~).*|#{1,6}[ \t]+(?P<title>.*))$", re.M)
_DECLARED = re.compile(
    r"^[ \t]*(?P<title>(?:(?:public|private|internal|fileprivate|open|final|static|override|async|export|default|mutating|"
    r"nonisolated|@\w+(?:\([^)\n]*\))?)[ \t]+)*(?:def|class|func|struct|enum|extension|protocol|actor|function|init)\b.*)$", re.M)
_HUNK = re.compile(r"^(?P<title>@@ .*)$", re.M)


class _Page:
    """가린 글 하나와 그 안의 자리(줄, 절 제목)."""

    def __init__(self, kind: str, parts: list[tuple[str, str, list[int]]]):
        out, self.holes, self.labels, at = [], [], [], 0
        for label, text, holes in parts:
            if label:
                self.labels.append((at, label))
                out.append(f"[{label}]\n")
                at += len(out[-1])
            self.holes += [at + h for h in holes]
            out.append(text)
            at += len(text)
            if label:
                out.append("\n\n")
                at += 2
        self.kind, self.text = kind, "".join(out)

    @cached_property
    def mark(self) -> str:
        """가린 글의 지문. 이어 읽는 자리와 읽은 곳은 팀장이 실제로 받는 글의 것이다. 같은 자료라도 가린 결과가 다르면 다른 글이다."""
        return _digest(self.text)[:16]

    @cached_property
    def starts(self) -> list[int]:
        return [0, *(m.end() for m in re.finditer("\n", self.text))]

    @cached_property
    def titles(self) -> list[tuple[int, str]]:
        if self.kind in ("code", "diff"):
            return [(m.start(), m["title"]) for m in (_HUNK if self.kind == "diff" else _DECLARED).finditer(self.text)]
        found, fence, labels = [], None, [at for at, _ in self.labels]
        for m in _HEADING.finditer(self.text):
            item = bisect_right(labels, m.start())
            fence = fence if fence is not None and fence[1] == item else None      # 닫지 않은 묶음은 그 글에서 끝난다
            if m["fence"]:
                fence = (m["fence"], item) if fence is None else None if fence[0] == m["fence"] else fence
            elif fence is None:
                found.append((m.start(), m["title"]))
        return found

    def title(self, at: int) -> str:
        def last(rows):
            i = bisect_right(rows, at, key=lambda r: r[0]) - 1
            return rows[i] if i >= 0 else None
        label, title = last(self.labels), last(self.titles)
        if label is not None and title is not None and title[0] < label[0]:
            title = None
        return " · ".join(" ".join(t[1].split())[:120] for t in (label, title) if t is not None)

    def end(self, start: int) -> int:
        """start에서 읽을 조각의 끝: CHUNK 안의 마지막 줄 끝. 한 줄이 더 길면 그 자리에서 나누고 이어 준다."""
        limit = start + CHUNK
        if limit >= len(self.text):
            return len(self.text)
        line = self.text.rfind("\n", start, limit)
        if line >= 0:
            return line + 1
        i = bisect_right(self.holes, limit - 1) - 1    # 가린 표시의 가운데는 나누지 않는다
        if i >= 0 and start < self.holes[i] < limit < self.holes[i] + len(screen.MASK):
            return self.holes[i]
        return limit

    def masked(self, start: int, end: int) -> int:
        return sum(1 for h in self.holes if start <= h < end)


def _token(doc: _Doc, page: _Page, at: int) -> str:
    """이어 읽을 자리. 판과 자리를 함께 묶어 지어낸 값과 옛 판의 값이 통하지 않는다. 대화의 글은 뒤에만 붙으므로 앞부분으로 묶는다."""
    seal = _digest(page.text[:at]) if doc.kind == "talk" else page.mark
    return f"{at}.{_digest(doc.number, doc.basis, seal, at)[:10]}"


def _more(start: int, pin: int, stamp: str, given: Iterable[tuple[_Doc, int]] = ()) -> str:
    """이어 찾기·이어 보기 `next`: 몇 번째부터, 팀장 대화에서 볼 마지막 글 번호, 둘과 물음·판·앞에서 준 곳을 묶은 지문. 찾은 곳은 가린
    글에서 세므로, 가린 결과가 달라져 앞에서 준 곳이 달라졌으면 옛 값이 통하지 않는다."""
    return f"{start}.{pin}.{_digest(start, pin, stamp, *(f'{doc.number}.{line}' for doc, line in given))[:10]}"


def _barred(name: str) -> bool:
    """내용을 주지 않는 파일 이름인지."""
    parts = name.lower().split("/")
    return (name in _BARRED_FILES or ".env" in parts or parts[-1].startswith(".env.") or parts[-1].endswith(".env")
            or parts[-1].rsplit(".", 1)[-1] in _BARRED_TYPES)


def _is_code(name: str) -> bool:
    return "." in name.rsplit("/", 1)[-1] and name.rsplit(".", 1)[-1] in CODE_TYPES and not _barred(name)


def _working_file(checkout: str, name: str) -> bytes | None:
    """작업 사본의 계획 문서. 폴더마다 링크를 따라가지 않고 열어 실제 경로가 사본 안인 보통 파일만 읽는다. 아니면 None."""
    if _PLAN.fullmatch(name) is None or _PLAN.fullmatch(name)["folder"] in (".", ".."):
        return None
    return working_text_file(os.path.realpath(checkout), name)


@contextmanager
def _working_parent(checkout: str, name: str):
    """검증된 작업 사본 안에서 링크와 중첩 저장소를 거치지 않고 부모 폴더를 연다."""
    *folders, leaf = name.split("/")
    if any(part in ("", ".", "..", ".git") for part in (*folders, leaf)):
        raise ValueError("invalid path")
    opened = []
    try:
        for folder in (checkout, *folders):
            parent = opened[-1] if opened else None
            opened.append(os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent))
            if parent is not None:
                try:
                    os.stat(".git", dir_fd=opened[-1], follow_symlinks=False)
                except FileNotFoundError:
                    continue
                raise ValueError("nested repository")
        yield opened[-1], leaf
    finally:
        for fd in reversed(opened):
            os.close(fd)


def _working_open(parent, leaf):
    return os.fdopen(os.open(leaf, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent), "rb")


def _mode(info):
    return "100755" if info.st_mode & stat.S_IXUSR else "100644"


def unchanged_unreadable(checkout: str, name: str, old: git.Entry) -> bool:
    """본문을 건네지 않는 파일. 같은 종류·권한·내용을 확인한 경우에만 목록에서 뺀다."""
    try:
        with _working_parent(checkout, name) as (parent, leaf):
            if old.mode == "120000":
                # 링크 자체의 문자열만 비교한다. 대상은 열지 않는다.
                return _blob_id(os.readlink(os.fsencode(leaf), dir_fd=parent), old.obj) == old.obj
            if old.mode not in _FILE_MODES:
                return False
            with _working_open(parent, leaf) as stream:
                info = os.fstat(stream.fileno())
                if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                        or info.st_size != old.size or _mode(info) != old.mode):
                    return False
                digest = _blob_digest(info.st_size, old.obj)
                remaining = info.st_size
                while remaining:
                    chunk = stream.read(min(remaining, 1 << 20))
                    if not chunk:
                        return False
                    digest.update(chunk)
                    remaining -= len(chunk)
                return not stream.read(1) and digest.hexdigest() == old.obj
    except (OSError, ValueError):
        return False


def working_text_file(checkout: str, name: str, *, modes: list[str] | None = None) -> bytes | None:
    """검증한 작업 사본 아래 한도 안의 일반 파일 하나."""
    try:
        with _working_parent(checkout, name) as (parent, leaf), _working_open(parent, leaf) as stream:
            found = os.fstat(stream.fileno())
            if not stat.S_ISREG(found.st_mode) or found.st_nlink != 1 or found.st_size > _FILE_BYTES:
                return None
            data = stream.read(_FILE_BYTES + 1)
            if len(data) > _FILE_BYTES:
                return None
            if modes is not None:
                modes.append(_mode(found))
            return data
    except FileNotFoundError:
        if modes is not None:
            modes.append("deleted")
            return b""
        return None
    except (OSError, ValueError):
        return None


def _blob_digest(size: int, like: str):
    return (hashlib.sha256 if len(like) == 64 else hashlib.sha1)(b"blob %d\0" % size)


def _blob_id(data: bytes, like: str) -> str:
    digest = _blob_digest(len(data), like)
    digest.update(data)
    return digest.hexdigest()


# ---- 읽기 ----

class Material:
    """이 개발의 팀장이 읽을 자료. 답의 모양은 `{basis, text, masked}`에 필요할 때만 `next`·`cut`·`total` 등이 붙는다."""

    def __init__(self, sources: Sources):
        self._src = sources
        self._forget()

    def _forget(self) -> None:
        """부를 때마다 원본을 새로 읽는다. 한 답 안에서는 한 번 읽은 것을 쓰므로 판이 섞이지 않는다."""
        self._made: dict[str, list[_Doc] | _Broken] = {}
        self._pages: dict[str, _Page] = {}
        self._wholes: dict[tuple[str, str, str, str], tuple[str, str, list[int]]] = {}    # 전문을 가린 파일(_load의 whole)
        self._commits: dict[str, bool] = {}
        self._files: dict[str, git.Entry] | None = None
        self._changes: list[git.Change] | None = None
        self._cuts: dict[str, int] = {}                # 앞부분을 받지 못한 종류 → 받은 것의 가장 앞 순번
        self._lost: set[str] = set()                   # 일부를 읽지 못한 종류

    # -- 팀장이 부르는 셋 --

    def list(self, next: str | None = None) -> Reply:
        """지금 읽을 것: 번호, 이름, 글자 수, 지금까지 읽은 곳. 길면 next로 이어 준다."""
        self._forget()
        start, pin = self._continue(next)
        rows, pin, stamp = self._rows(pin)
        if start and next != _more(start, pin, stamp):
            raise Denied("restart")
        shown, size, at = [], 0, start
        while at < len(rows) and (not shown or size + len(rows[at]) + 1 <= CHUNK):
            shown.append(rows[at])
            size += len(rows[at]) + 1
            at += 1
        text = "\n".join(shown)
        body = {"basis": self._src.commit or stamp, "text": text, "masked": text.count(screen.MASK)}
        if at < len(rows):
            body["next"] = _more(at, pin, stamp)
        if self._cuts:
            body["cut"] = dict(self._cuts)
        return Reply(body)

    def read(self, document: Any, start: Any = None) -> Reply:
        """자료 하나를 start(답이 준 `from`)부터 CHUNK자 안에서 줄 끝까지. 끝이 아니면 `next`가 다음 `from`이다."""
        self._forget()
        doc = self._find_doc(document)
        page = self._page(doc)
        if self._binary(doc):
            raise Denied("not_found")
        at = 0
        if start not in (None, "", 0, "0"):
            found = _FROM.fullmatch(start) if isinstance(start, str) else None
            at = int(found[1]) if found else 0
            if found is None or at >= len(page.text) or _token(doc, page, at) != start:
                raise Denied("restart")
        end = page.end(at)
        name = self._name(doc)
        body = {"document": doc.number, "name": name, "basis": doc.basis, "size": len(page.text), "start": at,
                "text": page.text[at:end], "masked": page.masked(at, end)}
        if end < len(page.text):
            body["next"] = _token(doc, page, end)
        if doc.cut is not None:
            body["cut"] = {doc.kind: doc.cut}
        return Reply(body, {"document": doc.number, "name": name, "basis": doc.basis, "mark": page.mark,
                            "size": len(page.text), "cut": doc.cut, "span": [at, end]})

    def find(self, word: Any, kind: Any = None, document: Any = None, next: str | None = None) -> Reply:
        """낱말이 글자 그대로 든 줄: 번호, 이름, 줄 번호, 절 제목, `from`. HITS곳씩이고 next로 끝까지 이어 준다."""
        self._forget()
        if not isinstance(word, str) or not word.strip() or len(word) > WORD_MAX or re.search(r"[\x00\n\r]", word):
            raise Denied("invalid")
        if kind is not None and kind not in KINDS or kind is not None and document is not None:
            raise Denied("invalid")
        if kind is not None and kind not in self._kinds():
            raise Denied("not_found")
        start, pin = self._continue(next)
        only = self._find_doc(document) if document is not None else None
        scope = (only.kind,) if only else (kind,) if kind else self._kinds()
        versions, hits, cuts, broken = [word, kind, only.number if only else None], [], {}, []
        for each in scope:
            try:
                docs = [only] if only else self._docs(each)
                if each == "talk":
                    pin = pin if pin else max((d.seq for d in docs), default=0)
                    docs = [d for d in docs if d.seq <= pin]
                    versions += [each, self._src.topic, *(d.number for d in docs[:-1])]      # 끝 글은 쓰는 중일 수 있다
                elif each in ("docs", "code"):
                    versions += [each, self._src.commit]
                else:
                    versions += [each, *(f"{d.number}{d.basis}" for d in docs)]
                hits += self._hits(each, docs, word, whole=kind is None and only is None)
                if only is None and each in self._cuts or only is not None and only.cut is not None:
                    cuts[each] = self._cuts[each]
                if only is None and each in self._lost:
                    versions.append("-")
            except _Broken:
                broken.append(each)
                versions += [each, "-"]
        if broken and len(broken) == len(scope):
            raise Denied("unavailable")
        if only is None:
            broken += [k for k in scope if k in self._lost and k not in broken]
        stamp = _digest(*versions)[:10]
        if start and (next != _more(start, pin, stamp, hits[:start]) or start >= len(hits)):
            raise Denied("restart")
        page = hits[start:start + HITS]
        self._load([doc for doc, _ in page])
        lines = [self._hit_line(doc, number, word) for doc, number in page]
        if not hits:
            lines.append("받은 범위에서는 찾지 못했습니다." if cuts or broken else "찾은 곳이 없습니다.")
        for each, first in cuts.items():
            lines.append(f"잘린 범위 밖은 보지 못함: {each}는 최근 것만 받아 #{first}보다 앞은 찾지 않았습니다.")
        if broken:
            lines.append(f"전부 또는 일부를 읽지 못한 종류: {', '.join(broken)}")
        text = "\n".join(lines)
        body = {"basis": only.basis if only else self._src.commit or stamp, "text": text, "total": len(hits),
                "masked": text.count(screen.MASK)}
        if start + HITS < len(hits):
            body["next"] = _more(start + HITS, pin, stamp, hits[:start + HITS])
        if cuts:
            body["cut"] = cuts
        return Reply(body)

    # -- 이어 주기와 번호 --

    @staticmethod
    def _continue(value: Any) -> tuple[int, int]:
        """next → (몇 번째부터, 팀장 대화에서 볼 마지막 글 번호). 없으면 처음부터다. 지문은 판을 읽은 뒤 `_more`로 맞춰 본다."""
        if value is None or value == "":
            return 0, 0
        found = _NEXT.fullmatch(value) if isinstance(value, str) else None
        if found is None or int(found[1]) == 0:
            raise Denied("restart")
        return int(found[1]), int(found[2])

    def _kinds(self) -> tuple[str, ...]:
        return KINDS if self._src.public else ("plan", "report")

    def _find_doc(self, number: Any) -> _Doc:
        """번호 → 자료. 없는 번호, 경로, 주지 않는 자료가 모두 같은 거절이다."""
        if isinstance(number, str) and _NUMBER.fullmatch(number):
            for kind in self._kinds():
                if _LETTER[kind] == number[0]:
                    try:
                        found = next((d for d in self._docs(kind) if d.number == number), None)
                    except _Broken:
                        raise Denied("unavailable") from None
                    if found is not None:
                        return found
                    if kind in self._lost:
                        raise Denied("unavailable")
        raise Denied("not_found")

    # -- 종류마다의 자료 --

    def _docs(self, kind: str) -> list[_Doc]:
        if kind not in self._made:
            try:
                self._made[kind] = getattr(self, f"_make_{kind}")()
            except _Broken as exc:
                self._made[kind] = exc
        found = self._made[kind]
        if isinstance(found, _Broken):
            raise found
        return found

    def _tree(self) -> dict[str, git.Entry]:
        """읽을 커밋의 보통 파일(링크와 하위 저장소는 뺀다)."""
        if self._files is None:
            found = git.tree(self._src.checkout, self._src.commit) if self._src.checkout and self._src.commit else None
            if found is None:
                raise _Broken
            self._files = {name: e for name, e in found.items() if e.kind == "blob" and e.mode in _FILE_MODES}
        return self._files

    def _committed(self, kind: str, name: str, entry: git.Entry, rule: str) -> _Doc:
        return _Doc(kind, _number(kind, name), name, self._src.commit, rule, obj=entry.obj, checkout=self._src.checkout)

    def _make_docs(self) -> list[_Doc]:
        files = self._tree()
        names = [n for n in _FIXED if n in files] + sorted(n for n in files if _PAST.fullmatch(n))
        return [self._committed("docs", n, files[n], _DOC) for n in names]

    def _make_code(self) -> list[_Doc]:
        return [self._committed("code", n, e, _CODE) for n, e in self._tree().items() if _is_code(n)]

    def _changed(self) -> list[git.Change]:
        src = self._src
        if self._changes is None:
            if not src.base or not src.commit or not src.checkout:
                self._changes = []
            elif (found := git.diff(src.checkout, src.base, src.commit)) is None:
                raise _Broken
            else:
                self._changes = found
        return self._changes

    @staticmethod
    def _shown(change: git.Change) -> bool:
        """바뀐 내용을 주는 파일인지. 뺀 파일과 링크·하위 저장소는 이름만 준다."""
        return not (_barred(change.old) or _barred(change.path) or any(m not in (*_FILE_MODES, "000000") for m in change.modes))

    @staticmethod
    def _change_name(change: git.Change) -> str:
        return change.path if change.old == change.path else f"{change.old} → {change.path}"

    def _make_diff(self) -> list[_Doc]:
        basis = f"{self._src.base}..{self._src.commit}"
        return [_Doc("diff", _number("diff", c.path), self._change_name(c), basis,
                     _CODE if _is_code(c.old) and _is_code(c.path) else _DOC, parts=(("", c.text),),
                     sides=c.objs if "\n@@ " in c.text else (None, None), checkout=self._src.checkout,
                     formats=(data_type(c.old), data_type(c.path)))
                for c in self._changed() if self._shown(c)]

    def _plan(self, checkout: str, commit: str | None, name: str, title: str, *ref: str) -> _Doc | None:
        """계획 문서 하나. 읽을 커밋에 있으면 그 커밋의 글이고, 그 커밋 위에서 고치는 중이거나 아직 커밋하지 않았으면 작업 사본의 글이다.
        작업 사본의 파일은 HEAD가 읽을 커밋일 때만 연다. 아니면(어느 한쪽이라도 확인하지 못했을 때도) 다른 브랜치의 글일 수 있으므로,
        커밋에 없는 계획은 읽지 못한 것이다."""
        matched = _PLAN.fullmatch(name) if isinstance(name, str) else None
        if matched is None or matched["folder"] in (".", "..") or not isinstance(checkout, str):
            return None
        found = git.entries(checkout, commit, [name]) if commit else {}
        if found is None:
            raise _Broken
        entry = found.get(name)
        obj = entry[2] if entry is not None and entry[0] in _FILE_MODES else None
        if commit and git.head(checkout) == commit:
            data = _working_file(checkout, name)
            if data is not None and (obj is None or _blob_id(data, obj) != obj):
                return _Doc("plan", _number("plan", *ref, name), title, hashlib.sha256(data).hexdigest()[:16], _OPEN,
                            parts=(("", data.decode("utf-8", "replace")),), checkout=checkout)
        elif obj is None:
            self._lost.add("plan")
        if obj is None:
            return None
        return _Doc("plan", _number("plan", *ref, name), title, commit, _OPEN, obj=obj, checkout=checkout)

    def _make_plan(self) -> list[_Doc]:
        src = self._src
        found = [self._plan(src.checkout, src.commit, n, f"이 개발의 계획 {n}") for n in dict.fromkeys(src.plans)]
        if src.public:
            mine = {(src.checkout, n) for n in src.plans}
            for other in src.others:
                if other.public is not True or other.live is not True:
                    continue
                for name in dict.fromkeys(other.names):
                    if (other.checkout, name) in mine:
                        continue
                    try:
                        found.append(self._plan(other.checkout, other.commit, name, f"다른 개발의 계획 「{other.title}」 {name}",
                                                other.ref))
                    except _Broken:                    # 다른 개발의 사본을 읽지 못해도 자기 계획은 읽는다
                        self._lost.add("plan")
        return [d for d in found if d is not None]

    def _make_talk(self) -> list[_Doc]:
        """팀장 대화의 글마다 하나. 다른 주제(관제실)의 글이 섞여 오면 버린다."""
        src = self._src
        if src.talk is None or not src.topic:
            return []
        rows = [r for r in self._ask(src.talk, list) if isinstance(r, dict) and r.get("topic") == src.topic
                and type(r.get("seq")) is int and isinstance(r.get("text"), str)]
        rows.sort(key=lambda r: r["seq"])
        if rows and rows[0]["seq"] > 1 and not src.talk_whole:
            self._cuts["talk"] = rows[0]["seq"]
        found = []
        for row in rows:
            text = row["text"]
            if not text:
                continue
            who = "팀장" if row.get("author") != "user" else "진행 알림" if text.startswith(RELAY_PREFIX) else \
                "헤드의 지시" if text.startswith(HEAD_MARK) else "사용자"
            if row.get("staff"):                       # 표시 이름의 줄바꿈이 목록의 줄을 나누지 않게 한 줄로 적는다
                who = " ".join(("직원", *str(row["staff"]).split()))
            found.append(_Doc("talk", _number("talk", src.topic, str(row.get("id") or row["seq"])),
                              " ".join(("팀장 대화", f"#{row['seq']}", who, str(row.get("at") or ""))).rstrip(), f"#{row['seq']}",
                              _OPEN, parts=(("", text),), checkout=src.checkout, seq=row["seq"]))
        return found

    def _make_report(self) -> list[_Doc]:
        """세션의 글(하나로 이은 것), 시험 기록, 바뀐 파일 이름. 하나를 읽지 못해도 나머지는 준다."""
        found = []
        for make in (self._record_doc, self._checks_doc, self._files_doc):
            try:
                found.append(make())
            except _Broken:
                self._lost.add("report")
        found = [d for d in found if d is not None]
        if "report" in self._lost and not found:
            raise _Broken
        return found

    def _record_doc(self) -> _Doc | None:
        src = self._src
        if src.record is None:
            return None
        items = [i for i in self._ask(src.record, list) if isinstance(i, dict) and type(i.get("seq")) is int]
        own = [i["seq"] for i in items if i.get("actor") != "child"] or [0]
        if len(items) >= ITEMS:                        # 한도를 채웠으면 그 앞이 있을 수 있다
            self._cuts["report"] = min(own)
        parts = tuple((self._item_label(i), i["text"]) for i in items
                      if i.get("kind") in ("user_message", "assistant_message") and isinstance(i.get("text"), str))
        if not parts:
            return None
        basis = f"#{max(own)}-{_digest(max(own), *(x for part in parts for x in part))[:8]}"
        return _Doc("report", _number("report", "record"), "세션의 지시와 보고", basis, _OPEN, parts=parts, checkout=src.checkout,
                    cut=self._cuts.get("report"))

    def _checks_doc(self) -> _Doc | None:
        value = self._ask(self._src.checks, object) if self._src.checks is not None else None
        rows = value if isinstance(value, (list, tuple)) else [] if value is None else [value]
        text = "\n".join(r if isinstance(r, str) else json.dumps(r, ensure_ascii=False, sort_keys=True, default=str)
                         for r in rows)
        if not text:
            return None
        return _Doc("report", _number("report", "checks"), "세션의 시험 기록", _digest(text)[:16], _OPEN, parts=(("", text),),
                    checkout=self._src.checkout)

    def _files_doc(self) -> _Doc | None:
        changes = self._changed()
        if not changes:
            return None
        text = "\n".join(f"{c.status} {self._change_name(c)}{'' if self._shown(c) else ' (내용 없음)'}" for c in changes)
        return _Doc("report", _number("report", "files"), f"바뀐 파일 이름 {len(changes)}개",
                    f"{self._src.base}..{self._src.commit}", _CODE, parts=(("", text),), checkout=self._src.checkout)

    @staticmethod
    def _ask(fn: Callable[[], Any], shape: type) -> Any:
        """부른 쪽이 준 원본 읽기. 실패의 글에는 경로가 섞일 수 있어 옮기지 않는다."""
        try:
            value = fn()
        except Exception:
            raise _Broken from None
        if not isinstance(value, shape):
            raise _Broken
        return value

    @staticmethod
    def _item_label(item: dict) -> str:
        if item["kind"] == "user_message":
            who = {"hejo": "HEJO가 보낸 글", "lead": "팀장이 보낸 글", "workflow": "개발 흐름의 지시"}.get(item.get("origin"),
                                                                                         "사용자가 Paseo에서 쓴 글")
        else:
            who = "하위 에이전트의 글" if item.get("actor") == "child" else "세션의 글"
            _, card = flows.report(item["text"])
            if card is not None:
                who = f"세션의 보고({card['status'] if re.fullmatch(r'[a-z_-]{1,20}', card['status']) else '-'})"
        return " ".join((f"#{item['seq']}", who, flows.stamp(item.get("at")) or "")).rstrip()

    # -- 글 읽기와 가림 --

    def _load(self, docs: Iterable[_Doc]) -> None:
        """자료의 글을 한꺼번에 읽어 가린 쪽(_Page)을 만든다. 파일의 가릴 자리는 전문에서 한 번 정하고, 바뀐 부분도 그것을 쓴다."""
        todo = [d for d in dict.fromkeys(docs) if d.number not in self._pages]
        raw: dict[tuple[str, str], str] = {}
        for checkout in {d.checkout for d in todo}:
            objs = {o for d in todo if d.checkout == checkout for o in (d.obj, *(d.sides or ())) if o}
            found = git.blobs(checkout, objs)
            if found is None:
                raise _Broken
            raw.update({(checkout, obj): data.decode("utf-8", "replace") for obj, data in found.items()})

        def texts(d: _Doc) -> list[str]:
            return [raw[d.checkout, o] for o in (d.obj, *(d.sides or ())) if o] + [text for _, text in d.parts]

        for checkout in {d.checkout for d in todo if d.rule != _CODE and d.checkout}:
            asked = {h for d in todo if d.rule != _CODE and d.checkout == checkout
                     for text in texts(d) for h in _HASH.findall(text)} - self._commits.keys()
            there = git.commits(checkout, asked) or set()            # 확인하지 못한 해시는 가린다
            self._commits.update({h: h in there for h in asked})
        known = {h for h, ok in self._commits.items() if ok}

        def whole(d: _Doc, obj: str | None, fmt: str) -> tuple[str, str, list[int]]:
            """파일 하나의 전문: (원래 글, 가린 글, 가린 자리)."""
            key = (d.checkout, obj, d.rule, fmt)
            if obj is not None and key not in self._wholes:
                data = raw[d.checkout, obj]
                self._wholes[key] = (data, *_shield(data, d.rule, known, self._places, fmt=fmt))
            return self._wholes[key] if obj is not None else ("", "", [])

        for doc in todo:
            if doc.sides is not None:
                sides = [_lines(*whole(doc, o, fmt)) for o, fmt in zip(doc.sides, doc.formats)]
                parts = [("", *_patched(doc.parts[0][1], doc.rule, *sides))]
            elif doc.obj is not None:
                parts = [("", *whole(doc, doc.obj, data_type(doc.name))[1:])]
            else:
                parts = [(label, *_shield(text, doc.rule, known, self._places)) for label, text in doc.parts]
            self._pages[doc.number] = _Page(doc.kind, parts)

    def _page(self, doc: _Doc) -> _Page:
        try:
            self._load([doc])
        except _Broken:
            raise Denied("unavailable") from None
        return self._pages[doc.number]

    @cached_property
    def _places(self) -> re.Pattern:
        """올리지 않은 글에서 가릴 곳. 작업 사본의 실제 자리도 넣는다."""
        own = {p for c in (self._src.checkout, *(o.checkout for o in self._src.others)) if isinstance(c, str) and len(c) > 1
               for p in (c.rstrip("/"), os.path.realpath(c))}
        return re.compile("|".join([*(re.escape(p) + rf"(?![A-Za-z0-9_-]){_TAIL}" for p in sorted(own, key=len, reverse=True)
                                      if len(p) > 1), *_PLACES]))

    def _name(self, doc: _Doc) -> str:
        """목록과 답에 싣는 이름. 계획의 이름에는 다른 개발의 제목(사용자가 쓴 글)이 들어 있어 올리지 않은 글처럼 가린다."""
        return _shield(doc.name, _OPEN if doc.kind == "plan" else _CODE, places=self._places)[0]

    def _binary(self, doc: _Doc) -> bool:
        """글 파일이 아닌 코드 파일인지(git과 같은 판정). 찾기에도 나오지 않으므로 읽기에서도 주지 않는다."""
        return doc.kind == "code" and "\0" in self._pages[doc.number].text[:8000]

    # -- 찾기 --

    def _hits(self, kind: str, docs: list[_Doc], word: str, *, whole: bool) -> list[tuple[_Doc, int]]:
        """낱말이 든 (자료, 줄 번호). 커밋된 것은 git grep으로 먼저 좁히고, 가린 글에 남아 있는 것만 센다."""
        if kind == "code":
            return self._code_hits(docs, word)
        if kind == "docs":
            rows = git.grep(self._src.checkout, self._src.commit, word, ("docs",)) if docs else []
            if rows is None:
                raise _Broken
            names = {name for name, _, _ in rows}
            seen = self._planned() if whole else set()  # 같은 글을 계획으로도 보면 한 번만 센다
            docs = [d for d in docs if d.name in names and d.obj not in seen]
        else:
            docs = [d for d in docs if d.obj or any(word in text or word in label for label, text in d.parts)]
        self._load(docs)
        found = []
        for doc in docs:
            page, last, at = self._pages[doc.number], 0, -1
            while (at := page.text.find(word, at + 1)) >= 0:
                line = bisect_right(page.starts, at)
                if line != last:
                    found.append((doc, line))
                    last = line
                at = page.starts[line] - 1 if line < len(page.starts) else len(page.text)
        return found

    def _planned(self) -> set[str]:
        try:
            return {d.obj for d in self._docs("plan") if d.obj}
        except _Broken:
            return set()

    def _code_hits(self, docs: list[_Doc], word: str) -> list[tuple[_Doc, int]]:
        by_name = {d.name: d for d in docs}
        specs = [f"*.{t}" for t in CODE_TYPES]
        rows = git.grep(self._src.checkout, self._src.commit, word, specs) if docs else []
        if rows is None:
            raise _Broken
        rows = [r for r in rows if r[0] in by_name]
        # 여러 줄 문자열은 검색된 한 줄만으로 가릴 수 없다. 후보 파일의 읽기 결과를 재사용한다.
        self._load([by_name[n] for n in {name for name, _, _ in rows}])
        found = []
        for name, number, _ in rows:
            doc = by_name[name]
            page = self._pages[doc.number]
            start = page.starts[number - 1]
            end = page.starts[number] if number < len(page.starts) else len(page.text)
            if page.text.find(word, start, end) >= 0:
                found.append((doc, number))
        return found

    def _hit_line(self, doc: _Doc, number: int, word: str) -> str:
        page = self._pages[doc.number]
        start = page.starts[number - 1]
        at = max(page.text.find(word, start), start)
        if at + len(word) > page.end(start):           # 한 조각보다 긴 줄에서는 찾은 낱말부터 읽게 한다
            start = at
        return " | ".join((doc.number, self._name(doc), f"{number}줄", page.title(at) or "-",
                           f"from {_token(doc, page, start) if start else 0}"))

    # -- 목록 --

    def _rows(self, pin: int) -> tuple[list[str], int, str]:
        """목록의 줄들과 팀장 대화의 마지막 글 번호, 목록의 지문(읽은 곳은 넣지 않는다)."""
        rows, stamp = [], [self._src.commit]

        def add(title: str, docs: list[_Doc], after: Callable[[_Doc], list[str]] = lambda d: []) -> None:
            self._load(docs)
            if docs:
                rows.append(f"## {title}")
            for doc in docs:
                rows.append(self._row(doc))
                rows.extend(after(doc))
                stamp.append(f"{doc.number}{doc.basis}{'' if doc.kind == 'talk' else self._pages[doc.number].mark}")

        def section(title: str, make: Callable[[], None]) -> None:
            try:
                make()
            except _Broken:
                rows.append(f"## {title}: 지금 읽지 못함")
                stamp.append(title)

        def docs() -> None:
            found = self._docs("docs")
            add("구조 문서", [d for d in found if d.name in _FIXED])
            past = sum(d.name not in _FIXED for d in found)
            if past:
                rows.append(f"지난 개발의 기록 {past}개는 find(kind docs)로 찾아 읽습니다.")

        def diff() -> None:
            add("바뀐 부분", self._docs("diff"))
            rows.extend(f"- | {_shield(self._change_name(c), _CODE)[0]} | 내용 없음"
                        for c in self._changed() if not self._shown(c))

        def code() -> None:
            add("바뀌었거나 계획이 적은 코드", self._listed_code())
            rows.append("다른 코드는 find(kind code)로 찾아 읽습니다.")

        def talk() -> None:
            nonlocal pin
            found = self._docs("talk")
            pin = pin or max((d.seq for d in found), default=0)
            add("팀장 대화", [d for d in reversed(found) if d.seq <= pin])
            if "talk" in self._cuts:
                rows.append(f"팀장 대화는 최근 것만 받아 #{self._cuts['talk']}보다 앞은 보지 못함")

        def lost(kind: str) -> None:
            if kind in self._lost:
                rows.append("일부는 지금 읽지 못함")
                stamp.append(f"-{kind}")

        def plan() -> None:
            add("계획", self._docs("plan"))
            lost("plan")

        def report() -> None:
            add("세션의 보고", self._docs("report"), self._recent_reports)
            lost("report")

        section("계획", plan)
        section("세션의 보고", report)
        if self._src.public:
            for title, make in (("구조 문서", docs), ("바뀐 부분", diff), ("코드", code), ("팀장 대화", talk)):
                section(title, make)
        return rows or ["지금 읽을 것이 없습니다."], pin, _digest(*stamp)[:10]

    def _row(self, doc: _Doc) -> str:
        page, entry = self._pages[doc.number], self._src.read.get(doc.number)
        state = "읽지 않음"
        if isinstance(entry, Mapping) and entry.get("mark") == page.mark:
            chars, done = reached(dict(entry, cut=doc.cut))
            state = "끝까지" if done else "받은 범위 끝까지" if chars >= len(page.text) else \
                f"{chars:,}자({chars * 100 // max(len(page.text), 1)}%) 읽음"
            gap = 0
            for start, end in entry["spans"]:
                gap = end if start <= gap else gap
            if 0 < gap < len(page.text):
                state += f", 이어서 from {_token(doc, page, gap)}"
        cut = f" | 앞부분 없음(#{doc.cut}부터)" if doc.cut is not None else ""
        return f"{doc.number} | {self._name(doc)} | {len(page.text):,}자 | {state}{cut}"

    def _recent_reports(self, doc: _Doc) -> list[str]:
        """세션 기록에서 바로 열 수 있는 최근 보고의 자리."""
        page = self._pages[doc.number]
        found = [(at, label) for at, label in page.labels if "세션의 보고(" in label][-5:]
        return [f"  {label} | from {_token(doc, page, at) if at else 0}" for at, label in reversed(found)]

    def _listed_code(self) -> list[_Doc]:
        """번호를 바로 주는 코드: 이번에 바뀐 파일과 이 개발의 계획이 적은 파일. 두 개 이상에 맞는 짧은 이름은 고르지 않는다."""
        by_name = {d.name: d for d in self._docs("code")}
        names = {c.path for c in self._changed()}
        mine = [d for d in self._docs("plan") if d.number in {_number("plan", n) for n in self._src.plans}]
        self._load(mine)
        leaves: dict[str, list[str]] = {}
        for name in by_name:
            leaves.setdefault(name.rsplit("/", 1)[-1], []).append(name)
        said = re.compile(rf"[A-Za-z0-9_][A-Za-z0-9_./+-]*\.(?:{'|'.join(CODE_TYPES)})(?![A-Za-z0-9_])")
        for doc in mine:
            for word in set(said.findall(self._pages[doc.number].text)):
                fits = [n for n in leaves.get(word.rsplit("/", 1)[-1], ()) if n == word or n.endswith("/" + word)]
                names |= {word} if word in fits else set(fits) if len(fits) == 1 else set()
        found = [by_name[n] for n in sorted(names) if n in by_name]
        self._load(found)
        return [d for d in found if not self._binary(d)]
