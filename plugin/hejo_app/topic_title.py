"""hejo-v1-2: 담당 직원이 주제 제목을 정한다(계약 6절 **주제와 첫 글 한 번에 만들기**, 9.5절, 10절 `meta` 키).

이 모듈 한 곳이 맡는 일(서식 안내 `format_guide.py`와 나란하다):

- 임시 제목(`derive_title`): 시작 경로가 입력 글 첫 줄의 앞 `TOPIC_DERIVED_TITLE_MAX_CHARS`자로 정한다.
- '제목 대기' 표시(`meta` 키 `topic_title_pending:<topic_id>`, 값 `"1"`)의 쓰기·확인·지우기.
- 제목 안내 문구(`GUIDE_TEXT`)와 붙이는 조건(`guide_needed`).
- 표식 줄 판정(`scan_mark`, 순수 함수)과 조각 보류(`MarkStream`): 스트리밍 중 표식 줄이 `message.delta`·저장 본문에 나타나지 않게
  표식인지 아닌지 정해질 때까지 답의 앞부분만 붙잡아 둔다.
- 제목 적용(`apply_title`): 표시 확인 → 제목 쓰기 → 표시 지우기를 `await` 없이 한 트랜잭션으로 한다(표시가 있을 때 한 번만).

두 기준은 서로 다르다(9.5절 5번). 표식 줄을 떼는 기준은 '그 전달을 시작할 때 안내를 붙였는가'(엔진이 실행 중에만 들고 있는 값)이고,
제목을 바꾸는 기준은 '표식 줄을 알아본 그 순간에 표시가 있고 주제가 보관되지 않았는가'(`apply_title`)다.
로그에는 글·제목을 쓰지 않는다.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from . import topic_groups
from .constants import TITLE_MARK_SCAN_MAX_CHARS, TOPIC_DERIVED_TITLE_MAX_CHARS, TOPIC_TITLE_MAX_CHARS
from .events import EventBus
from .store import Store
from .views import Views

PENDING_KEY_PREFIX = "topic_title_pending:"
GUIDE_MARKER = "[HEJO 주제 안내]"
MARK_OPEN = "[[주제:"
MARK_CLOSE = "]]"

GUIDE_TEXT = "\n".join([
    f"{GUIDE_MARKER} 이번 답에만 해당합니다.",
    f"답의 맨 첫 줄에 {MARK_OPEN} 제목{MARK_CLOSE} 한 줄을 쓰세요. 제목은 이 대화의 주제를 20자 안팎으로 줄인 말입니다.",
    "그 줄은 화면에 보이지 않습니다. 다음 줄부터 평소대로 답하세요. "
    "제목 표시는 답을 처음 쓸 때 한 번만 쓰고, 도구를 쓴 뒤 답을 이어 쓸 때는 반복하지 마세요.",
])
# 묶는 주제에는 제목 앞에 기본 분류표의 코드를 하나 더 부탁한다(계약 9.5절 10번)
GUIDE_TEXT_CODED = "\n".join([
    GUIDE_TEXT.split("\n")[0],
    f"답의 맨 첫 줄에 {MARK_OPEN} {{코드}} 제목{MARK_CLOSE} 한 줄을 쓰세요. 제목은 이 대화의 주제를 20자 안팎으로 줄인 말이고, 코드는 "
    f"{topic_groups.CODE_TABLE} 가운데 하나입니다. 맞는 것이 없거나 여러 가지면 {topic_groups.NO_CODE}입니다(예: {MARK_OPEN} {{G2}} 알림 지연 점검{MARK_CLOSE}).",
    GUIDE_TEXT.split("\n")[2],
])
assert len(GUIDE_TEXT_CODED.split("\n")) <= 3
assert len(GUIDE_TEXT.split("\n")) <= 3 and GUIDE_TEXT.startswith(GUIDE_MARKER) and MARK_OPEN in GUIDE_TEXT


# -- 임시 제목 ------------------------------------------------------------------------------------------------
def derive_title(text: str) -> str:
    """비어 있지 않은 첫 줄(공백뿐인 줄은 건너뛴다)의 앞뒤 공백을 뗀 뒤 앞 40자, 자른 끝의 공백은 뗀다. 말줄임표는 붙이지 않는다."""
    for line in text.split("\n"):
        stripped = line.strip()
        if stripped:
            return stripped[:TOPIC_DERIVED_TITLE_MAX_CHARS].rstrip()
    return ""  # 본문 검사(공백이 아닌 글자가 있음)를 거친 글에는 일어나지 않는다


# -- '제목 대기' 표시 ------------------------------------------------------------------------------------------
def pending_key(topic_id: str) -> str:
    return f"{PENDING_KEY_PREFIX}{topic_id}"


def mark_pending(store: Store, topic_id: str) -> None:
    store.run("INSERT INTO meta(key, value) VALUES (?, '1') ON CONFLICT(key) DO UPDATE SET value = excluded.value", (pending_key(topic_id),))


def is_pending(store: Store, topic_id: str) -> bool:
    return store.scalar("SELECT 1 FROM meta WHERE key = ?", (pending_key(topic_id),)) is not None


def clear_pending(store: Store, topic_id: str) -> None:
    store.run("DELETE FROM meta WHERE key = ?", (pending_key(topic_id),))


def clear_project(store: Store, project_id: str) -> None:
    """그 프로젝트 주제들의 표시를 지운다(프로젝트 삭제와 같은 트랜잭션에서 부른다)."""
    store.run("DELETE FROM meta WHERE key IN (SELECT ? || id FROM topics WHERE project_id = ?)", (PENDING_KEY_PREFIX, project_id))


# -- 안내 ----------------------------------------------------------------------------------------------------
def guide_needed(store: Store, topic_id: str, user_message: Any) -> bool:
    """전달을 시작할 때(재시도 포함): 표시가 있고, 그 전달의 사용자 메시지가 주제의 첫째나 둘째 사용자 글이며, 주제가 보관되지 않았다.
    첫 답에 제목이 없었으면 둘째에서 한 번 더 부탁한다. 서식 안내 설정과 무관하고 제목 글자를 비교하지 않는다."""
    if not is_pending(store, topic_id):
        return False
    topic = store.one("SELECT archived FROM topics WHERE id = ?", (topic_id,))
    if topic is None or topic["archived"]:
        return False
    return store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ? AND author_kind = 'user' AND seq < ?",
                        (topic_id, user_message["seq"])) < 2


def with_guide(context_block: str | None, *, coded: bool = False) -> str:
    """제목 안내 + [`\\n\\n` + 맥락 블록]. 서식 안내는 이 결과 앞에 붙는다(`format_guide.with_guide`). `coded`는 묶는 주제다."""
    guide = GUIDE_TEXT_CODED if coded else GUIDE_TEXT
    return guide if not context_block else f"{guide}\n\n{context_block}"


# -- 표식 줄 판정(순수 함수) -------------------------------------------------------------------------------------
@dataclass(frozen=True)
class MarkScan:
    """`state`: `none`(표식이 아니다, 확정), `pending`(글이 더 와야 정할 수 있다), `mark`(표식 줄이다).

    `mark`일 때 `title`은 표식의 제목(앞뒤 공백을 뗀 값, 120자까지, 비어 있을 수 있다)이고 `end`는 떼어 낼 범위의 끝(그 앞을 뗀다)이다.
    `settled`는 `end`가 확정됐는지다(표식 줄 뒤에 이어지는 공백·줄바꿈이 아직 끝나지 않았을 수 있다).
    """

    state: str
    title: str | None = None
    end: int = 0
    settled: bool = False


_NONE = MarkScan("none")
_PENDING = MarkScan("pending")


def _is_line_break(ch: str) -> bool:
    return ch in "\r\n"


def scan_mark(text: str, *, final: bool) -> MarkScan:
    """답의 앞부분 `text`가 표식 줄로 시작하는지 판정한다. `final`이면 답이 끝났다(더 올 글이 없다).

    표식 줄: 앞 공백·빈 줄을 건너뛴 첫 줄이 `[[주제:`로 시작하고 같은 줄에 `]]`가 있다. `]]`는 답의 앞
    `TITLE_MARK_SCAN_MAX_CHARS`자 안에 있어야 한다. 떼는 범위는 답의 처음부터 `]]` 뒤 같은 줄의 공백과 그 뒤에 이어지는 줄바꿈들까지다
    (같은 줄에 `]]` 뒤 공백이 아닌 글이 있으면 그 글부터는 답으로 남긴다).
    """
    n = len(text)
    limit = TITLE_MARK_SCAN_MAX_CHARS
    i = 0
    while i < n and text[i].isspace():
        i += 1
    if i >= n:
        return _NONE if final or n >= limit else _PENDING
    rest = text[i:]
    if not rest.startswith(MARK_OPEN):
        if not final and MARK_OPEN.startswith(rest):
            return _PENDING if n < limit else _NONE
        return _NONE
    start = i + len(MARK_OPEN)
    close = text[:limit].find(MARK_CLOSE, start)
    line_break = next((k for k in range(start, n) if _is_line_break(text[k])), -1)
    if close == -1 or (line_break != -1 and line_break < close):
        if line_break != -1 or final or n >= limit:
            return _NONE
        return _PENDING
    title = text[start:close].strip()
    code_chars = len(title) - len(topic_groups.split_code(title)[0])  # 코드는 제목이 아니므로 한도에서 뺀다(떼는 것은 `apply_title`)
    title = title[:code_chars + TOPIC_TITLE_MAX_CHARS].rstrip()
    p = close + len(MARK_CLOSE)
    while p < n and text[p].isspace() and not _is_line_break(text[p]):
        p += 1
    while p < n and _is_line_break(text[p]):
        p += 1
    return MarkScan("mark", title=title, end=p, settled=final or p < n)


def strip_mark(text: str) -> tuple[str, str | None]:
    """끝난 답 하나에서 표식 줄을 뗀다. (뗀 글, 표식 제목 또는 None). 표식이 아니면 글을 한 글자도 바꾸지 않는다."""
    scan = scan_mark(text, final=True)
    if scan.state != "mark":
        return text, None
    return text[scan.end:], scan.title


class MarkStream:
    """조각 보류: 안내를 붙인 전달의 답 조각을 받아, 표식인지 정해질 때까지 앞부분을 붙잡아 둔다.

    `feed`·`finish`는 (지금 내보낼 글, 이번에 처음 알아본 표식 제목 또는 None)을 돌려준다. 제목은 표식 줄의 `]]`를 받은 순간 한 번만
    알린다(답이 끝나기를 기다리지 않는다). 판정은 `scan_mark`가 한다.
    """

    def __init__(self, *, continuation: bool = False) -> None:
        self.continuation = continuation
        self.head = ""
        self.done = False
        self.title_seen = False

    def _step(self, final: bool) -> tuple[str, str | None]:
        scan = scan_mark(self.head, final=final)
        if scan.state == "pending":
            return "", None
        title: str | None = None
        if scan.state == "mark" and not self.title_seen:
            self.title_seen = True
            title = scan.title or ""
        if scan.state == "none":
            self.done = True
            return self.head, None
        if scan.settled:
            self.done = True
            # 끼워 넣기로 모델 답이 다시 시작하면 앞 답과의 구분용 줄바꿈은 남긴다.
            separator = self.head[:self.head.index(MARK_OPEN)] if self.continuation else ""
            return separator + self.head[scan.end:], title
        return "", title

    def feed(self, text: str) -> tuple[str, str | None]:
        if self.done:
            return text, None
        self.head += text
        return self._step(final=False)

    def finish(self) -> tuple[str, str | None]:
        """답이 끝났거나(완료·실패·중단) 더 받을 수 없다: 붙잡아 둔 글을 정리해 내보낸다. 표식이 덜 왔으면 그대로 남긴다."""
        if self.done:
            return "", None
        return self._step(final=True)


# -- 제목 적용 ------------------------------------------------------------------------------------------------
def apply_title(store: Store, topic_id: str, title: str) -> bool:
    """표시가 있고 보관되지 않은 주제에만 한 번 적용한다: 표시 확인 → 제목·묶음 쓰기 → 표시 지우기(한 트랜잭션, `await` 없음).
    제목이 실제로 바뀌었으면 True(그때만 `renamed`를 낸다). 빈 제목은 적용하지 않고 표시도 그대로 둔다."""
    return _apply(store, topic_id, title)[0]


def _apply(store: Store, topic_id: str, title: str) -> tuple[bool, str | None]:
    """(제목이 바뀌었는가, 묶음이 정해졌으면 그 프로젝트 id)."""
    code = None
    if topic_groups.groupable(store, topic_id):  # 묶지 않는 주제에는 코드를 부탁하지 않았으므로 제목의 글자를 떼지 않는다
        title, code = topic_groups.split_code(title)
    if not title:
        return False, None
    with store.txn():
        if not is_pending(store, topic_id):
            return False, None
        row = store.one("SELECT title, archived FROM topics WHERE id = ?", (topic_id,))
        if row is None or row["archived"]:
            return False, None
        changed = row["title"] != title
        if changed:
            store.run("UPDATE topics SET title = ?, updated_at = ? WHERE id = ?", (title, store.now_ts(), topic_id))
        grouped = topic_groups.assign_titled(store, topic_id, code)
        clear_pending(store, topic_id)
    return changed, grouped


def emit_renamed(bus: EventBus, views: Views, topic_id: str) -> dict[str, Any]:
    """`topic.updated`(`reason: "renamed"`, `previous_status`는 지금 상태, `takeoff: false`). 사용자 제목 바꾸기와 같은 모양."""
    view = views.topic_by_id(topic_id)
    bus.emit("topic.updated", {"topic": view, "previous_status": view["status"], "reason": "renamed", "takeoff": False})
    return view


def apply_and_announce(store: Store, bus: EventBus, views: Views, topic_id: str, title: str) -> bool:
    changed, grouped = _apply(store, topic_id, title)
    if changed:
        emit_renamed(bus, views, topic_id)
    if grouped:
        topic_groups.announce(store, bus, grouped)
    return changed
