"""직원이 가리킨 작업 폴더의 파일을 읽어 사본을 만든다(계약 6절 **아티팩트**의 파일 사본). 작업 폴더의 파일 내용을 읽는 유일한 모듈이다.
헤드 저장소의 파일은 받은 함수(`saved`)로 읽고 저장소의 폴더를 알지 못한다."""

from __future__ import annotations

import csv
import errno
import io
import os
import posixpath
import re
import stat
import unicodedata
import zipfile
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any
from xml.parsers import expat

from ..clock import parse_ts
from ..constants import ARTIFACT_FILE_MAX_BYTES, ARTIFACT_FILES_PER_REPLY_MAX
from ..ids import PREFIXES
from .fence import Fence

_XLSX = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
_DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
# 허용 확장자 → (mime, 내용의 앞머리). 앞머리가 비어 있으면 글이라 확인할 것이 없다.
_TYPES = {
    "pdf": ("application/pdf", b"%PDF-"),
    "xlsx": (_XLSX, b"PK\x03\x04"),
    "docx": (_DOCX, b"PK\x03\x04"),
    "csv": ("text/csv", b""),
    "txt": ("text/plain", b""),
    "md": ("text/markdown", b""),
    "png": ("image/png", b"\x89PNG\r\n\x1a\n"),
    "jpg": ("image/jpeg", b"\xff\xd8\xff"),
    "jpeg": ("image/jpeg", b"\xff\xd8\xff"),
}
_CLOCK_SLACK = timedelta(seconds=2)
_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
_FILE_FLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_NOCTTY  # FIFO·장치에서 멈추지 않는다
_CHUNK = 64 * 1024

# 미리보기 상한. 계약에는 값이 없다. 넘으면 앞부분만 보인다.
_PREVIEW_ROWS = 200
_PREVIEW_COLUMNS = 50
_FORMAT_CODE_MAX = 255  # Excel의 한도. 더 긴 서식은 만든 이가 Excel이 아니다
_PREVIEW_CELL_CHARS = 500
_PREVIEW_PARAGRAPHS = 1000
_PREVIEW_CHARS = 100_000
_UNPACKED_MAX = 16 * 1024 * 1024  # xlsx·docx 하나에서 푸는 XML의 합
_ELEMENTS_MAX = 500_000           # 그 안의 요소 수. 빈 요소만 가득한 파일이 스레드를 오래 잡지 못하게 한다


@dataclass(frozen=True)
class FileBlob:
    name: str                       # 파일 이름(폴더 없음)
    mime: str
    data: bytes = field(repr=False)


@dataclass(frozen=True)
class FileRejected:
    reason: str                     # 로그·시험용 짧은 코드. 경로나 이름을 담지 않는다


class _Reject(Exception):
    def __init__(self, reason: str):
        super().__init__(reason)
        self.reason = reason


def collect(cwd: str | None, workspace: str | None, fences: list[Fence], started_at: str | None,
            saved: Callable[[str], tuple[str, bytes]] | None = None) -> dict[str, FileBlob | FileRejected]:
    """`kind == "file"`인 펜스마다 결과 하나(키는 slug). 작업 스레드에서 부른다. 예외를 올리지 않는다.

    `cwd`는 그 전달이 쓴 세션 작업 폴더(`topic_sessions.cwd`), `workspace`는 `projects.workspace_path`,
    `started_at`은 지금 전달의 `deliveries.started_at`(없거나 읽을 수 없으면 모두 거절). `saved`를 주면 `path`가 헤드 저장소의
    번호인 펜스는 작업 폴더와 시각을 보지 않고 이 함수로 (이름, 내용)을 읽는다."""
    wanted = [fence for fence in fences if fence.kind == "file"]
    stored = {fence.slug for fence in wanted if saved is not None and (fence.path or "").startswith(PREFIXES["head_file"])}
    results: dict[str, FileBlob | FileRejected] = {}
    copied, since, root, no_root = 0, 0, None, ""
    if any(fence.slug not in stored for fence in wanted):
        try:
            since = _since(started_at)
            root = _open_root(cwd, workspace)
        except _Reject as exc:
            no_root = exc.reason
    try:
        for fence in wanted:
            if copied >= ARTIFACT_FILES_PER_REPLY_MAX:
                results[fence.slug] = FileRejected("too_many")
                continue
            try:
                if fence.slug in stored:
                    results[fence.slug] = _blob(*saved(fence.path))
                elif root is None:
                    raise _Reject(no_root)
                else:
                    results[fence.slug] = _copy(root, fence.path, since)
                copied += 1
            except _Reject as exc:
                results[fence.slug] = FileRejected(exc.reason)
            except Exception:  # noqa: BLE001 - 파일 하나의 문제가 답의 저장을 막지 않는다
                results[fence.slug] = FileRejected("unreadable")
    finally:
        if root is not None:
            os.close(root)
    return results


def _since(started_at: str | None) -> int:
    """받아들이는 가장 이른 수정 시각(ns)."""
    try:
        return int((parse_ts(started_at) - _CLOCK_SLACK).timestamp()) * 1_000_000_000
    except (TypeError, ValueError, OverflowError):
        raise _Reject("no_start") from None


def _open_root(cwd: str | None, workspace: str | None) -> int:
    """세션 작업 폴더의 디스크립터. 프로젝트 작업 폴더와 같은 폴더여야 한다."""
    if not cwd or not workspace or not os.path.isabs(cwd) or not os.path.isabs(workspace):
        raise _Reject("no_folder")
    try:
        real = Path(os.path.realpath(cwd, strict=True))
        # 실제 경로를 구한 뒤 조상 폴더가 링크로 바뀌어도 따라가지 않게 조각마다 연다.
        fd = os.open(real.anchor, _DIR_FLAGS)
        try:
            for part in real.parts[1:]:
                fd = _descend(fd, part)
            # 글자가 아니라 폴더 자체를 비교한다(한글 폴더 이름은 정규화만 다를 수 있다).
            if not os.path.samestat(os.fstat(fd), os.stat(workspace)):
                raise _Reject("other_folder")
        except BaseException:
            os.close(fd)
            raise
        return fd
    except _Reject:
        raise
    except Exception:  # noqa: BLE001 - 읽을 수 없는 폴더는 모두 같은 거절이다
        raise _Reject("no_folder") from None


def _descend(fd: int, name: str) -> int:
    """`fd` 안의 폴더를 열고 `fd`를 닫는다. 실패하면 `fd`는 열린 채다."""
    child = _open_at(fd, name, _DIR_FLAGS)
    os.close(fd)
    return child


def _open_at(fd: int, name: str, flags: int) -> int:
    try:
        return os.open(name, flags, dir_fd=fd)
    except FileNotFoundError:
        # 직원이 쓴 한글 이름과 디스크의 이름이 NFC·NFD만 다를 수 있다. 둘 이상이면 고르지 않는다.
        wanted = unicodedata.normalize("NFC", name)
        same = [n for n in os.listdir(fd) if unicodedata.normalize("NFC", n) == wanted]
        if len(same) != 1:
            raise
        return os.open(same[0], flags, dir_fd=fd)


def _parts(path: str | None) -> list[str]:
    if not path or "\0" in path or "\\" in path:
        raise _Reject("path")
    if path.startswith("/"):
        raise _Reject("absolute")
    parts = path.split("/")
    if not all(parts):
        raise _Reject("path")
    if any(part.startswith(".") for part in parts):  # `..`와 숨김
        raise _Reject("hidden")
    return parts


def _type(name: str) -> tuple[str, bytes]:
    stem, _, extension = name.rpartition(".")
    if not stem or extension.lower() not in _TYPES:
        raise _Reject("extension")
    return _TYPES[extension.lower()]


def _blob(name: str, data: bytes) -> FileBlob:
    mime, magic = _type(name)
    if not data.startswith(magic):
        raise _Reject("content")
    return FileBlob(name, mime, data)


def _copy(root: int, path: str | None, since: int) -> FileBlob:
    parts = _parts(path)
    name = parts[-1]
    _type(name)  # 받지 않는 형식은 열지 않는다
    fd = os.dup(root)
    try:
        for part in parts[:-1]:
            fd = _descend(fd, part)
        file = _open_at(fd, name, _FILE_FLAGS)
    except OSError as exc:
        if exc.errno == errno.ENOENT:
            raise _Reject("missing") from None
        # 링크는 ELOOP(폴더 자리의 링크는 ENOTDIR일 수도 있다), 소켓은 ENXIO·EOPNOTSUPP다.
        if exc.errno in (errno.ELOOP, errno.ENOTDIR, errno.ENXIO, errno.EOPNOTSUPP):
            raise _Reject("not_regular") from None
        raise _Reject("unreadable") from None
    finally:
        os.close(fd)
    try:
        data = _read(file, since)
    finally:
        os.close(file)
    return _blob(name, data)


def _read(fd: int, since: int) -> bytes:
    before = os.fstat(fd)
    if not stat.S_ISREG(before.st_mode):
        raise _Reject("not_regular")
    if before.st_size == 0:
        raise _Reject("empty")
    if before.st_size > ARTIFACT_FILE_MAX_BYTES:
        raise _Reject("too_large")
    if before.st_mtime_ns < since:
        raise _Reject("old")
    chunks = []
    left = ARTIFACT_FILE_MAX_BYTES + 1
    while left and (chunk := os.read(fd, min(left, 1024 * 1024))):
        chunks.append(chunk)
        left -= len(chunk)
    if not left:
        raise _Reject("too_large")
    data = b"".join(chunks)
    after = os.fstat(fd)
    # 읽는 사이에 바뀐 파일은 앞뒤가 섞인 사본이 될 수 있다.
    if len(data) != before.st_size or (after.st_size, after.st_mtime_ns) != (before.st_size, before.st_mtime_ns):
        raise _Reject("changed")
    return data


# -- 미리보기 --


def preview(name: str, mime: str, data: bytes) -> dict[str, Any] | None:
    """`{"rows": [[str]]}`(xlsx·csv) 또는 `{"paragraphs": [str]}`(docx·txt·md). 그 밖과 읽을 수 없으면 None. 작업 스레드에서 부른다."""
    try:
        if mime == _XLSX:
            return {"rows": _table(_xlsx(data))}
        if mime == "text/csv":
            return {"rows": _table(csv.reader(io.StringIO(_decode(data), newline="")))}
        if mime == _DOCX:
            return {"paragraphs": _limited(_docx(data))}
        if mime in ("text/plain", "text/markdown"):
            return {"paragraphs": _limited(_text(data))}
    except Exception:  # noqa: BLE001 - 직원이 만든 파일은 어떻게든 깨져 있을 수 있고, 미리보기가 없을 뿐이다
        return None
    return None


def _decode(data: bytes) -> str:
    try:
        text = data.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = data.decode("cp949")
    if "\0" in text:
        raise ValueError("not text")
    return text


def _cut(text: str, limit: int) -> str:
    return text if len(text) <= limit else text[:limit] + "…"


def _table(rows: Iterable[list[str]]) -> list[list[str]]:
    """빈 줄을 빼고 상한까지. 짧은 줄은 빈 칸으로 채워 폭을 맞춘다."""
    result: list[list[str]] = []
    left = _PREVIEW_CHARS
    for row in rows:
        if not any(value.strip() for value in row):
            continue
        cells = [_cut(value, _PREVIEW_CELL_CHARS) for value in row[:_PREVIEW_COLUMNS]]
        left -= sum(map(len, cells))
        if left < 0 or len(result) == _PREVIEW_ROWS:
            break
        result.append(cells)
    width = max(map(len, result), default=0)
    return [row + [""] * (width - len(row)) for row in result]


def _limited(paragraphs: Iterable[str]) -> list[str]:
    result: list[str] = []
    left = _PREVIEW_CHARS
    for paragraph in paragraphs:
        text = paragraph.rstrip()
        if not text:
            continue
        if left <= 0 or len(result) == _PREVIEW_PARAGRAPHS:
            break
        result.append(_cut(text, left))
        left -= len(text)
    return result


def _text(data: bytes) -> list[str]:
    text = _decode(data).replace("\r\n", "\n").replace("\r", "\n")
    return [part.lstrip("\n") for part in re.split(r"\n(?:[ \t]*\n)+", text)]


# -- xlsx·docx(zip 안의 XML) --

# 이 이름 공간의 요소만 본다. 그림·수식처럼 다른 이름 공간의 같은 이름(`a:t`, `m:r`)은 글이 아니다.
_NAMESPACES = frozenset((
    "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
    "http://purl.oclc.org/ooxml/spreadsheetml/main",
    "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
    "http://purl.oclc.org/ooxml/wordprocessingml/main",
    "http://schemas.openxmlformats.org/package/2006/relationships",
))


class _Sink:
    """XML 한 부분에서 필요한 것만 모은다. `done`이 되면 나머지는 풀지 않는다."""

    done = False

    def __init__(self) -> None:
        self.parts: list[str] = []
        self.reading = False

    def start(self, tag: str, attrs: dict[str, str]) -> None: ...

    def end(self, tag: str) -> None: ...

    def text(self, data: str) -> None:
        if self.reading:
            self.parts.append(data)

    def take(self) -> str:
        text = "".join(self.parts)
        self.parts = []
        return text


class _Package:
    def __init__(self, data: bytes) -> None:
        self._zip = zipfile.ZipFile(io.BytesIO(data))
        self._left = _UNPACKED_MAX
        self._elements = _ELEMENTS_MAX

    def parse(self, part: str, sink: Any) -> Any:
        info = self._zip.getinfo(part)
        # 다른 압축 방식은 한 번에 얼마나 풀릴지 막을 수 없다.
        if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
            raise ValueError("unsupported compression")

        def local(name: str) -> str:
            space, _, tag = name.rpartition(" ")
            return tag if space in _NAMESPACES else ""

        def start(name: str, attrs: dict[str, str]) -> None:
            self._elements -= 1
            if self._elements < 0:
                raise ValueError("oversize package")
            sink.start(local(name), attrs)

        def reject(*_: Any) -> None:  # 엔티티는 DOCTYPE 안에서만 정의된다
            raise ValueError("unexpected DTD")

        parser = expat.ParserCreate(namespace_separator=" ")
        parser.buffer_text = True
        parser.StartDoctypeDeclHandler = reject
        parser.StartElementHandler = start
        parser.EndElementHandler = lambda name: sink.end(local(name))
        parser.CharacterDataHandler = sink.text
        with self._zip.open(info) as stream:
            while not sink.done:
                chunk = stream.read(_CHUNK)
                self._left -= len(chunk)
                if self._left < 0:
                    raise ValueError("oversize package")
                parser.Parse(chunk, not chunk)
                if not chunk:
                    break
        return sink

    def related(self, source: str) -> list[tuple[str, str, str]]:
        """`source`가 가리키는 부분들의 (id, 종류의 마지막 조각, zip 안의 이름). `""`는 파일 전체다."""
        folder, base = posixpath.split(source)
        links = self.parse(posixpath.join(folder, "_rels", base + ".rels"), _Links()).links
        return [(key, kind.rpartition("/")[2], posixpath.normpath(posixpath.join("/", folder, target)).lstrip("/"))
                for key, kind, target in links]

    def main(self) -> str:
        return next(target for _, kind, target in self.related("") if kind == "officeDocument")


class _Links(_Sink):
    def __init__(self) -> None:
        super().__init__()
        self.links: list[tuple[str, str, str]] = []

    def start(self, tag: str, attrs: dict[str, str]) -> None:
        if tag == "Relationship":
            self.links.append((attrs["Id"], attrs["Type"], attrs["Target"]))


class _Workbook(_Sink):
    def __init__(self) -> None:
        super().__init__()
        self.epoch = datetime(1899, 12, 30)
        self.sheet = ""  # 보이는 첫 시트의 관계 id

    def start(self, tag: str, attrs: dict[str, str]) -> None:
        if tag == "workbookPr" and attrs.get("date1904") in ("1", "true"):
            self.epoch = datetime(1904, 1, 1)
        elif tag == "sheet" and not self.sheet and attrs.get("state", "visible") == "visible":
            self.sheet = next(value for key, value in attrs.items() if key.endswith("relationships id"))


class _Strings(_Sink):
    """공유 문자열 가운데 `wanted` 번호만."""

    def __init__(self, wanted: set[int]) -> None:
        super().__init__()
        self.wanted = wanted
        self.last = max(wanted)
        self.values: dict[int, str] = {}
        self.index = 0
        self.phonetic = False

    def start(self, tag: str, attrs: dict[str, str]) -> None:
        if tag == "rPh":  # 읽는 소리 표기
            self.phonetic = True
        elif tag == "t":
            self.reading = not self.phonetic

    def end(self, tag: str) -> None:
        if tag == "rPh":
            self.phonetic = False
        elif tag == "t":
            self.reading = False
        elif tag == "si":
            text = self.take()
            if self.index in self.wanted:
                self.values[self.index] = text
            self.index += 1
            self.done = self.index > self.last


class _Styles(_Sink):
    def __init__(self) -> None:
        super().__init__()
        self.section = ""
        self.kinds: dict[int, str | None] = {14: "date", 22: "datetime"}  # 숫자 서식 id → 날짜 종류
        self.formats: list[int] = []  # 칸의 서식 번호 → 숫자 서식 id

    def start(self, tag: str, attrs: dict[str, str]) -> None:
        if tag in ("numFmts", "cellXfs"):
            self.section = tag
        elif tag == "numFmt" and self.section == "numFmts":
            self.kinds[int(attrs["numFmtId"])] = _date_kind(attrs["formatCode"])
        elif tag == "xf" and self.section == "cellXfs":
            self.formats.append(int(attrs.get("numFmtId", "0")))

    def end(self, tag: str) -> None:
        if tag == self.section:
            self.section = ""

    def date_format(self, style: int) -> str | None:
        return self.kinds.get(self.formats[style]) if style < len(self.formats) else None


def _date_kind(code: str) -> str | None:
    """날짜가 확실한 서식만 `date`·`datetime`. 연·월·일이 다 있는 서식이 아니면 숫자로 둔다."""
    if len(code) > _FORMAT_CODE_MAX:
        return None
    # 따옴표 글·이스케이프·채움 글자·색과 조건을 빼고 양수 구역만 본다.
    code = re.sub(r'"[^"]*"|[\\_*].|\[[^\]]*\]', "", code).split(";")[0].lower()
    if not all(letter in code for letter in "ymd"):
        return None
    return "datetime" if "h" in code else "date"


class _Sheet(_Sink):
    def __init__(self) -> None:
        super().__init__()
        self.rows: list[list[tuple[int, str, str, int]]] = []  # (열, 종류, 값, 서식 번호). 값이 있는 칸만
        self.row: list[tuple[int, str, str, int]] = []
        self.column = -1
        self.kind = ""
        self.style = 0
        self.phonetic = False

    def start(self, tag: str, attrs: dict[str, str]) -> None:
        if tag == "row":
            self.row, self.column = [], -1
        elif tag == "c":
            self.column = _column(attrs["r"]) if "r" in attrs else self.column + 1
            self.kind = attrs.get("t", "n")
            self.style = int(attrs.get("s", "0"))
            self.parts = []
        elif tag == "rPh":
            self.phonetic = True
        elif tag in ("v", "t"):
            self.reading = not self.phonetic

    def end(self, tag: str) -> None:
        if tag in ("v", "t"):
            self.reading = False
        elif tag == "rPh":
            self.phonetic = False
        elif tag == "c":
            text = self.take()
            if text and self.column < _PREVIEW_COLUMNS:
                self.row.append((self.column, self.kind, text, self.style))
        elif tag == "row" and self.row:
            self.rows.append(self.row)
            self.done = len(self.rows) >= _PREVIEW_ROWS


def _column(reference: str) -> int:
    """`B2` → 1."""
    match = re.fullmatch(r"([A-Z]{1,3})[0-9]+", reference)
    if match is None:
        raise ValueError("invalid cell reference")
    column = 0
    for letter in match[1]:
        column = column * 26 + ord(letter) - ord("A") + 1
    return column - 1


def _date(text: str, epoch: datetime, kind: str) -> str:
    # 1900년 달력의 1900-03-01 앞은 없는 윤일 때문에 하루가 어긋난다. 그런 값은 숫자 그대로 둔다.
    if not re.fullmatch(r"[0-9]{1,7}(?:\.[0-9]+)?", text) or (epoch.year == 1899 and float(text) < 61):
        return text
    try:
        value = epoch + timedelta(seconds=round(float(text) * 86400))
    except OverflowError:
        return text
    if kind == "date":
        return value.strftime("%Y-%m-%d")
    return value.strftime("%Y-%m-%d %H:%M:%S" if value.second else "%Y-%m-%d %H:%M")


def _xlsx(data: bytes) -> list[list[str]]:
    package = _Package(data)
    main = package.main()
    book = package.parse(main, _Workbook())
    related = package.related(main)
    sheet = package.parse(next(target for key, _, target in related if key == book.sheet), _Sheet())
    parts = {kind: target for _, kind, target in related}
    wanted = {int(text) for row in sheet.rows for _, kind, text, _ in row if kind == "s"}
    strings = package.parse(parts["sharedStrings"], _Strings(wanted)).values if wanted else {}
    styles = package.parse(parts["styles"], _Styles()) if "styles" in parts else _Styles()
    rows = []
    for row in sheet.rows:
        cells = [""] * (max(column for column, *_ in row) + 1)
        for column, kind, text, style in row:
            if kind == "s":
                text = strings[int(text)]
            elif kind == "b":
                text = "TRUE" if text == "1" else "FALSE"
            elif kind == "n" and (date := styles.date_format(style)):
                text = _date(text, book.epoch, date)
            cells[column] = text
        rows.append(cells)
    return rows


class _Document(_Sink):
    """본문의 문단. 표는 칸의 문단이 차례로 나온다. 글상자(같은 글이 두 번 들어 있다)와 옮겨진 옛 글은 뺀다."""

    _SKIPPED = ("txbxContent", "moveFrom")

    def __init__(self) -> None:
        super().__init__()
        self.paragraphs: list[str] = []
        self.skipped = 0
        self.run = False
        self.chars = 0

    def start(self, tag: str, attrs: dict[str, str]) -> None:
        if tag in self._SKIPPED:
            self.skipped += 1
        elif self.skipped:
            return
        elif tag == "r":
            self.run = True
        elif tag == "t":
            self.reading = True
        elif self.run and tag == "tab":  # 문단 모양의 탭 자리(`w:tabs`)도 이름이 같다
            self.parts.append("\t")
        elif self.run and tag in ("br", "cr"):
            self.parts.append("\n")

    def end(self, tag: str) -> None:
        if tag in self._SKIPPED:
            self.skipped -= 1
        elif self.skipped:
            return
        elif tag == "r":
            self.run = False
        elif tag == "t":
            self.reading = False
        elif tag == "p":
            text = self.take()
            if text.strip():
                self.paragraphs.append(text)
                self.chars += len(text)
                self.done = self.chars > _PREVIEW_CHARS or len(self.paragraphs) >= _PREVIEW_PARAGRAPHS


def _docx(data: bytes) -> list[str]:
    package = _Package(data)
    return package.parse(package.main(), _Document()).paragraphs
