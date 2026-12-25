"""후속 답(계약 6절 **후속 답**)의 침묵 판정.

Hermes가 대화 채널에 쓰는 엄격한 규칙(`gateway/response_filters.py`, v1.0.6)과 같은 판정이다. Hermes 모듈은 import하지 않는다.
답 **전체**가 표식일 때만 침묵이고, `[SILENT] 새 소식 없음`처럼 설명이 붙은 글은 보인다.
"""

from __future__ import annotations

import re
import unicodedata

# 호환 검사(`--follow-up`)가 후보 Hermes의 `LIVE_GATEWAY_SILENT_MARKERS`와 비교한다.
SILENCE_MARKERS = frozenset({
    "[SILENT]", "SILENT", "NO_REPLY", "NO REPLY", "[静默]", "静默", "[沉默]", "沉默", "[审核]", "审核",
})
MARKER_MAX_CHARS = 64  # 이보다 긴 글은 표식으로 보지 않는다(Hermes와 같은 값)


def visible(text: str) -> str:
    """보이지 않는 서식 문자(폭 없는 공백, BOM 등)를 뺀다."""
    return "".join(ch for ch in text if unicodedata.category(ch) != "Cf")


def is_blank(text: str) -> bool:
    return not visible(text).strip()


def strip_edges(text: str) -> str:
    """바깥 문장부호를 뗀다. 대괄호는 표식의 일부라 남긴다."""
    def edge(ch: str) -> bool:
        return ch not in "[]" and unicodedata.category(ch).startswith("P")

    start, end = 0, len(text)
    while start < end and edge(text[start]):
        start += 1
    while end > start and edge(text[end - 1]):
        end -= 1
    return text[start:end].strip()


def canonical(text: str) -> str:
    """표식과 비교할 모양: 대문자, 한 칸 공백, 대괄호 안쪽 공백 없음."""
    joined = " ".join(visible(text).strip().upper().split())
    return re.sub(r"\s+\]", "]", re.sub(r"\[\s+", "[", joined))


def _forms(text: str) -> tuple[str, ...]:
    """표식과 비교할 모양(그대로, 바깥 문장부호를 뗀 것). 너무 길거나 비었으면 없다."""
    stripped = text.strip()
    if not 0 < len(stripped) <= MARKER_MAX_CHARS:
        return ()

    return canonical(stripped), canonical(strip_edges(stripped))


def is_silence(text: str) -> bool:
    """답 전체가 침묵 표식인가. 빈 글은 침묵이 아니다(`is_blank`로 따로 본다)."""
    return any(form in SILENCE_MARKERS for form in _forms(text))


def is_partial_marker(text: str) -> bool:
    """스트리밍 중인 글이 아직 침묵 표식이 될 수 있는가(완성된 표식 포함)."""
    return any(form and any(marker.startswith(form) for marker in SILENCE_MARKERS) for form in _forms(text))


def _split_last_line(text: str) -> tuple[str, str]:
    head, _, tail = text.rstrip().rpartition("\n")
    return head.rstrip(), tail


def strip_trailing_marker(text: str) -> str:
    """본문이 있고 마지막 줄만 표식이면 그 줄을 뗀다. 그 밖에는 받은 그대로다."""
    head, tail = _split_last_line(text)
    return head if head and is_silence(tail) else text


def final_text(text: str, shown: str, rest: str, *, complete: bool) -> str:
    """완료 이벤트의 글(`text`)에서 화면에 남길 글. 비었으면 보일 내용이 없다.

    `shown`은 이미 내보낸 조각, `rest`는 붙잡아 두었던 나머지다. 최종 글이 표식이어도 이미 보인 글은 지우지 않는다.
    중단·오류로 끊긴 차례에서는 덜 온 표식도 표식으로 본다."""
    if is_blank(text):
        return shown + rest if complete else shown
    if is_silence(text) or (not complete and is_partial_marker(text)):
        return shown
    return strip_trailing_marker(text)


class SilenceHold:
    """표식이 될 수 있는 글을 붙잡아 두고, 지금 보여도 되는 조각만 내준다."""

    def __init__(self) -> None:
        self._buf = ""
        self._sent = 0

    def feed(self, delta: str) -> str:
        self._buf += delta
        if self._undecided(self._buf):
            return ""
        head, tail = _split_last_line(self._buf)
        return self._release(len(head) if head and self._undecided(tail) else len(self._buf))

    def finish(self) -> str:
        """글 한 덩어리가 끝났다(도구 시작, 답의 끝). 표식이 아니었던 나머지를 내주고 새 덩어리를 받을 준비를 한다."""
        silent = is_blank(self._buf) or is_silence(self._buf)
        out = "" if silent else self._release(len(strip_trailing_marker(self._buf)))
        self._buf, self._sent = "", 0
        return out

    @staticmethod
    def _undecided(text: str) -> bool:
        """아직 보일 수 없는가. 문장부호만 온 글(`*NO_REPLY*`의 첫 글자)도 기다린다."""
        if is_blank(text) or is_partial_marker(text):
            return True
        stripped = visible(text).strip()
        return len(stripped) <= MARKER_MAX_CHARS and not strip_edges(stripped)

    def _release(self, upto: int) -> str:
        out = self._buf[self._sent:upto]
        self._sent = max(self._sent, upto)
        return out
