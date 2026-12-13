"""은행 거래 파일을 메모리에서만 읽는다. 첫 행의 필수 열은 _HEADERS에 정의한다."""

import base64
import csv
import io
import re
import struct
import zipfile
import zlib
from datetime import datetime, timedelta, timezone
from xml.etree.ElementTree import TreeBuilder
from xml.parsers import expat

from .finance_journal import _integer

_HEADERS = ({"거래일시", "occurred_at"}, {"입출금구분", "구분", "입출금", "kind"},
            {"금액", "거래금액", "amount"})
_KINDS = {"입금": "deposit", "출금": "withdraw", "deposit": "deposit", "withdraw": "withdraw"}
_KST = timezone(timedelta(hours=9))
_MAX_FILE = 1024 * 1024
_MAX_ROWS = 5000
_MAX_COLUMNS = 64
_SHEET = "xl/worksheets/sheet1.xml"


def _xml(book, name):
    # DTD와 과도한 중첩·노드 수를 트리 생성 중 차단한다. 외부 참조를 따라가지 않는다.
    tree = TreeBuilder()
    parser = expat.ParserCreate("UTF-8")
    depth = nodes = 0

    def start(tag, attrs):
        nonlocal depth, nodes
        depth += 1
        nodes += 1
        if depth > 32 or nodes > 100_000 or len(attrs) > 128:
            raise ValueError("oversize worksheet")
        tree.start(tag.split(":")[-1], attrs)

    def end(tag):
        nonlocal depth
        depth -= 1
        tree.end(tag.split(":")[-1])

    def reject_doctype(*args):
        raise ValueError("unexpected DTD")

    parser.StartDoctypeDeclHandler = reject_doctype
    parser.StartElementHandler = start
    parser.EndElementHandler = end
    parser.CharacterDataHandler = tree.data
    parser.Parse(book.read(name), True)
    return tree.close()


def _cell(cell, strings):
    if cell.find("f") is not None:
        raise ValueError("formula in worksheet")
    kind = cell.get("t", "n")
    value = cell.findtext("v", "")
    if kind == "inlineStr":
        return "".join(t.text or "" for t in cell.iter("t"))
    if kind == "s":
        index = _integer(value)
        if index >= len(strings):
            raise ValueError("invalid string reference")
        return strings[index]
    if kind not in ("n", "str", "d"):
        raise ValueError("unsupported cell")
    return value


def _xlsx(data):
    with zipfile.ZipFile(io.BytesIO(data)) as book:
        names = set(book.namelist())
        if (len(book.filelist) > 128 or len(names) != len(book.filelist)
                or sum(info.file_size for info in book.filelist) > 8 * _MAX_FILE
                or any(info.compress_type not in (zipfile.ZIP_DEFLATED, zipfile.ZIP_STORED)
                       or info.flag_bits & 1 for info in book.filelist)
                or {n for n in names if re.fullmatch(r"xl/worksheets/[^/]+\.xml", n)} != {_SHEET}):
            raise ValueError("unsupported workbook")
        epoch = datetime(1899, 12, 30)
        if "xl/workbook.xml" in names:
            props = _xml(book, "xl/workbook.xml").find("workbookPr")
            mode = props.get("date1904", "0") if props is not None else "0"
            if mode in ("true", "1"):
                epoch = datetime(1904, 1, 1)
            elif mode not in ("false", "0"):
                raise ValueError("invalid workbook epoch")
        strings = []
        if "xl/sharedStrings.xml" in names:
            strings = ["".join(t.text or "" for t in item.iter("t"))
                       for item in _xml(book, "xl/sharedStrings.xml").findall("si")]
        sheet = _xml(book, _SHEET)
    for row in sheet.findall("sheetData/row"):
        values = []
        for cell in row.findall("c"):
            column = len(values) + 1
            if "r" in cell.attrib:
                ref = re.fullmatch(r"([A-Z]{1,2})[1-9][0-9]*", cell.get("r"))
                if not ref:
                    raise ValueError("invalid cell reference")
                column = 0
                for letter in ref[1]:
                    column = column * 26 + ord(letter) - ord("A") + 1
            if not len(values) < column <= _MAX_COLUMNS:
                raise ValueError("invalid column")
            values.extend([""] * (column - len(values) - 1))
            value = _cell(cell, strings)
            if len(value) > 4096:
                raise ValueError("oversize cell")
            values.append(value)
        yield values, epoch


def _csv(data):
    try:
        text = data.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = data.decode("cp949")
    for row in csv.reader(io.StringIO(text, newline=""), strict=True):
        yield row, None


def _timestamp(value, epoch):
    if epoch and re.fullmatch(r"[0-9]{1,7}(?:\.[0-9]{1,16})?", value):
        serial = float(value)
        # Excel 1900년 달력의 가상 윤일 및 그 이전은 은행 파일로 해석하지 않는다.
        if epoch.year == 1899 and serial < 61:
            raise ValueError("ambiguous Excel date")
        instant = epoch + timedelta(seconds=round(serial * 86400))
    else:
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}"
                            r"(?::[0-9]{2}(?:\.[0-9]{1,6})?)?(?:Z|[+-][0-9]{2}:[0-5][0-9])?", value):
            raise ValueError("invalid date")
        instant = datetime.fromisoformat(value)
    if instant.tzinfo is None:
        instant = instant.replace(tzinfo=_KST)
    return instant.astimezone(_KST).isoformat()


def _normalize(rows):
    columns = []
    result = []
    for values, epoch in rows:
        if len(values) > _MAX_COLUMNS:
            raise ValueError("too many columns")
        if not any(v.strip() for v in values):
            continue
        if not columns:
            for aliases in _HEADERS:
                matches = [i for i, v in enumerate(values) if v.strip().replace(" ", "").lower() in aliases]
                if len(matches) != 1:
                    raise ValueError("ambiguous headers")
                columns.append(matches[0])
            width = len(values)
            continue
        if len(result) >= _MAX_ROWS or len(values) <= max(columns) or len(values) > width:
            raise ValueError("invalid table dimensions")
        date, kind, amount = (values[i].strip() for i in columns)
        if kind not in _KINDS or not re.fullmatch(r"(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)원?", amount):
            raise ValueError("invalid bank entry")
        won = _integer(amount.removesuffix("원").replace(",", ""))
        if not won:
            raise ValueError("expected positive amount")
        result.append(dict(index=str(len(result)), occurred_at=_timestamp(date, epoch),
                           kind=_KINDS[kind], amount=str(won)))
    if not result:
        raise ValueError("empty table")
    return result


def parse(cmd: dict) -> list[dict[str, str]]:
    """CSV(UTF-8·CP949) 또는 단일 XLSX 시트. 시간대가 없는 거래일시는 한국 시각이다."""
    content = cmd.get("content")
    if (not isinstance(content, str) or len(content) > 4 * ((_MAX_FILE + 2) // 3)
            or cmd.get("format") not in ("csv", "xlsx")):
        raise ValueError("invalid file")
    try:
        data = base64.b64decode(content, validate=True)
        if len(data) > _MAX_FILE:
            raise ValueError("oversize file")
        return _normalize(_csv(data) if cmd["format"] == "csv" else _xlsx(data))
    except (ValueError, csv.Error, expat.ExpatError, zipfile.BadZipFile, zlib.error,
            EOFError, OverflowError, NotImplementedError, struct.error):
        raise ValueError("invalid bank table") from None
