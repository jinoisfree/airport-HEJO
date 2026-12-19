"""계약 7절 페이지: 불투명 커서, 정렬 키(유일·단조 증가 정수), 바이트 상한, `cursor_expired`.

커서에는 목록 종류, 부모 id, 필터, 기준 항목의 정렬 키, 발급 시각, DB epoch가 들어간다. 클라이언트는 해석하지 않는다.
페이지 경계에서 중복·누락이 없도록 항상 유일한 정수 키로만 이어 간다(기준 항목이 사라져도 키 비교로 이어진다).
"""

from __future__ import annotations

import base64
import binascii
import json
from dataclasses import dataclass
from typing import Any, Callable, Protocol

from . import errors
from .constants import CURSOR_TTL_SECONDS, PAGE_MAX_BYTES
from .store import Store


# -- 커서 ---------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class CursorScope:
    """커서가 묶이는 대상. `scope`가 다르면 `invalid_cursor`다."""

    kind: str          # projects | topics | messages
    parent: str        # 부모 id(프로젝트·주제). 없으면 ""
    variant: str = ""  # 주제 목록의 filter·include_archived


def encode_cursor(scope: CursorScope, key: int, issued_at: int, epoch: str) -> str:
    payload = {"k": scope.kind, "p": scope.parent, "v": scope.variant, "key": key, "iat": issued_at, "e": epoch}
    raw = json.dumps(payload, separators=(",", ":")).encode()
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def decode_cursor(text: str, scope: CursorScope, epoch: str, now: int) -> int:
    """기준 항목의 정렬 키. 해석 불가·다른 목록 → 400 `invalid_cursor`, epoch 불일치·TTL 초과 → 410 `cursor_expired`."""
    try:
        padded = text + "=" * (-len(text) % 4)
        payload = json.loads(base64.b64decode(padded, altchars=b"-_", validate=True))
        key, issued_at, cur_epoch = payload["key"], payload["iat"], payload["e"]
        ok = (
            type(key) is int and -(2**63) <= key < 2**63  # SQLite INTEGER
            and type(issued_at) is int and isinstance(cur_epoch, str)
            and payload["k"] == scope.kind and payload["p"] == scope.parent and payload["v"] == scope.variant
        )
    except (ValueError, KeyError, TypeError, binascii.Error, RecursionError):
        raise errors.invalid_cursor() from None
    if not ok:
        raise errors.invalid_cursor()
    if cur_epoch != epoch:
        raise errors.cursor_expired("epoch", "커서가 만료되었습니다(DB가 바뀌었습니다). 처음부터 다시 요청하세요.")
    if now - issued_at > CURSOR_TTL_SECONDS:
        raise errors.cursor_expired("ttl", "커서가 만료되었습니다. 처음부터 다시 요청하세요.")
    return key


# -- 항목 출처 ----------------------------------------------------------------------------------------------
class PageSource(Protocol):
    """표시 순서 기준으로 항목을 꺼내는 출처. 항목은 정수 키를 가진 행이다."""

    def key(self, row: Any) -> int: ...
    def first(self, n: int) -> list[Any]: ...
    def last(self, n: int) -> list[Any]: ...
    def after(self, key: int, n: int) -> list[Any]: ...
    def before(self, key: int, n: int) -> list[Any]: ...
    def has_after(self, key: int) -> bool: ...
    def has_before(self, key: int) -> bool: ...


class SqlSource:
    """한 표의 정수 키 열로 정렬하는 SQL 출처. `descending`이면 표시 순서가 키 내림차순."""

    def __init__(self, store: Store, table: str, key_col: str, where: str = "1=1", params: tuple = (), descending: bool = False):
        self.store, self.table, self.key_col = store, table, key_col
        self.where, self.params, self.descending = where, tuple(params), descending

    def key(self, row: Any) -> int:
        return int(row[self.key_col])

    def _select(self, cond: str, extra: tuple, order_asc: bool, n: int) -> list[Any]:
        order = "ASC" if order_asc else "DESC"
        sql = f"SELECT * FROM {self.table} WHERE ({self.where}){cond} ORDER BY {self.key_col} {order} LIMIT ?"
        return self.store.all(sql, (*self.params, *extra, n))

    def first(self, n: int) -> list[Any]:
        return self._select("", (), not self.descending, n)

    def last(self, n: int) -> list[Any]:
        rows = self._select("", (), self.descending, n)
        rows.reverse()
        return rows

    def after(self, key: int, n: int) -> list[Any]:
        op = "<" if self.descending else ">"
        return self._select(f" AND {self.key_col} {op} ?", (key,), not self.descending, n)

    def before(self, key: int, n: int) -> list[Any]:
        op = ">" if self.descending else "<"
        rows = self._select(f" AND {self.key_col} {op} ?", (key,), self.descending, n)
        rows.reverse()
        return rows

    def _exists(self, cond: str, key: int) -> bool:
        sql = f"SELECT 1 FROM {self.table} WHERE ({self.where}) AND {self.key_col} {cond} ? LIMIT 1"
        return self.store.one(sql, (*self.params, key)) is not None

    def has_after(self, key: int) -> bool:
        return self._exists("<" if self.descending else ">", key)

    def has_before(self, key: int) -> bool:
        return self._exists(">" if self.descending else "<", key)


class ListSource:
    """이미 표시 순서로 정렬된 메모리 목록(상태로 거른 주제 목록처럼 SQL로 못 거르는 경우)."""

    def __init__(self, rows: list[Any], key_fn: Callable[[Any], int], descending: bool):
        self.rows, self.key_fn, self.descending = rows, key_fn, descending

    def key(self, row: Any) -> int:
        return int(self.key_fn(row))

    def _index_after(self, key: int) -> int:
        # 표시 순서에서 key보다 뒤에 있는 첫 위치
        for i, row in enumerate(self.rows):
            k = self.key(row)
            if (k < key) if self.descending else (k > key):
                return i
        return len(self.rows)

    def first(self, n: int) -> list[Any]:
        return self.rows[:n]

    def last(self, n: int) -> list[Any]:
        return self.rows[-n:] if n > 0 else []

    def after(self, key: int, n: int) -> list[Any]:
        i = self._index_after(key)
        return self.rows[i : i + n]

    def before(self, key: int, n: int) -> list[Any]:
        i = self._index_after(key)  # key와 같거나 앞에 있는 것은 [0, i)
        # key 자신(있다면)은 제외해야 하므로 key보다 엄격히 앞선 것만
        head = [r for r in self.rows[:i] if self.key(r) != key]
        return head[-n:] if n > 0 else []

    def has_after(self, key: int) -> bool:
        return self._index_after(key) < len(self.rows)

    def has_before(self, key: int) -> bool:
        i = self._index_after(key)
        return any(self.key(r) != key for r in self.rows[:i])


# -- 쿼리 해석과 페이지 조립 ----------------------------------------------------------------------------------
def parse_limit(raw: str | None, default: int, maximum: int) -> int:
    if raw is None:
        return default
    try:
        value = int(raw)
    except ValueError:
        raise errors.invalid_request("limit는 1 이상의 정수여야 합니다.", "limit") from None
    if value < 1:
        raise errors.invalid_request("limit는 1 이상의 정수여야 합니다.", "limit")
    return min(value, maximum)


def _items_bytes(items: list[dict[str, Any]]) -> int:
    return len(json.dumps(items, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))


def build_page(
    store: Store,
    source: PageSource,
    scope: CursorScope,
    *,
    limit: int,
    before: str | None,
    after: str | None,
    default_to_end: bool,
    render: Callable[[Any], dict[str, Any]],
    now: int,
) -> dict[str, Any]:
    """목록 한 페이지(`{items, page}`). 항목은 항상 표시 순서이고 `page.before/after`는 더 있으면 커서, 없으면 null."""
    if before is not None and after is not None:
        raise errors.invalid_request("before와 after는 함께 쓸 수 없습니다.", "before")
    epoch = store.epoch
    fetched_before = False  # 앵커 앞쪽(과거 쪽)에서 가져왔는지 = 바이트 상한을 앵커 쪽 끝에서 자른다
    if before is not None:
        anchor = decode_cursor(before, scope, epoch, now)
        rows = source.before(anchor, limit)
        fetched_before = True
    elif after is not None:
        anchor = decode_cursor(after, scope, epoch, now)
        rows = source.after(anchor, limit)
    elif default_to_end:
        rows = source.last(limit)
        fetched_before = True
    else:
        rows = source.first(limit)

    items = [render(r) for r in rows]
    bytes_capped = False
    # 항목 하나가 단독으로 상한을 넘으면 그 하나만 담는다. 아니면 앵커에 이어지는 쪽부터 상한까지 담는다.
    if len(items) > 1 and _items_bytes(items) > PAGE_MAX_BYTES:
        bytes_capped = True
        if fetched_before:
            kept = len(items) - 1
            while kept > 1 and _items_bytes(items[len(items) - kept:]) > PAGE_MAX_BYTES:
                kept -= 1
            rows, items = rows[len(rows) - kept:], items[len(items) - kept:]
        else:
            kept = len(items) - 1
            while kept > 1 and _items_bytes(items[:kept]) > PAGE_MAX_BYTES:
                kept -= 1
            rows, items = rows[:kept], items[:kept]

    if not rows:
        before_cursor = after_cursor = None
    else:
        first_key, last_key = source.key(rows[0]), source.key(rows[-1])
        issued = now
        before_cursor = (
            encode_cursor(scope, first_key, issued, epoch) if source.has_before(first_key) else None
        )
        after_cursor = (
            encode_cursor(scope, last_key, issued, epoch) if source.has_after(last_key) else None
        )
    return {
        "items": items,
        "page": {"limit": limit, "before": before_cursor, "after": after_cursor, "bytes_capped": bytes_capped},
    }
