"""가상 은행 파일의 정규화와 신뢰 경계."""

import base64
import io
import zipfile

import pytest

from hejo_app.finance_import import parse


def command(data, fmt="csv"):
    return dict(format=fmt, content=base64.b64encode(data).decode())


@pytest.mark.parametrize("encoding", ["utf-8-sig", "cp949"])
def test_csv_uses_only_named_fields_and_normalizes_korean_time(encoding):
    data = ('설명,입출금 구분,거래일시,거래금액\r\n'
            '가상,입금,2026-03-31T15:10:00Z,"1,000원"\r\n\r\n'
            '무시,출금,2026-04-01 10:20,30').encode(encoding)
    assert parse(command(data)) == [
        dict(index="0", occurred_at="2026-04-01T00:10:00+09:00", kind="deposit", amount="1000"),
        dict(index="1", occurred_at="2026-04-01T10:20:00+09:00", kind="withdraw", amount="30"),
    ]


@pytest.mark.parametrize("bad", [
    '2026-01-01 12:00,입금,"12,34"', "2026-01-01 12:00,입금,-2", "2026-01-01 12:00,입금,0",
    "2026-02-29 12:00,출금,1", "2026-01-01 12:00,이체,1", "2026-01-01 12:00,출금",
    "2026-01-01 12:00,출금,=2", '2026-01-01 12:00,입금,"2',
])
def test_rejects_whole_table_on_bad_last_row(bad):
    with pytest.raises(ValueError):
        parse(command(("거래일시,구분,금액\n2026-01-01 12:00,입금,1\n" + bad).encode()))


def test_file_size_boundary_and_invalid_inputs():
    data = b"occurred_at,kind,amount\n2026-01-01 12:00,withdraw,1\n".ljust(1024 ** 2, b"\n")
    assert len(parse(command(data))) == 1
    for cmd in [command(data + b"\n"), command(b"abc", "xlsx"), dict(format="csv", content="!!"),
                command("거래일시,구분,금액,amount\n2026-01-01 12:00,입금,1,2".encode()),
                command(b"occurred_at,kind,amount\n" + b"2026-01-01 12:00,deposit,1\n" * 5001)]:
        with pytest.raises(ValueError):
            parse(cmd)


SHEET = """<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<sheetData><row><c r="A1" t="inlineStr"><is><t>거래일시</t></is></c>
<c r="C1" t="s"><v>0</v></c><c r="D1" t="str"><v>금액</v></c></row>
<row><c r="A2"><v>46023.5</v></c><c r="C2" t="s"><v>1</v></c>
<c r="D2"><v>32</v></c></row></sheetData></worksheet>"""


def workbook(sheet):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", zipfile.ZIP_DEFLATED) as book:
        book.writestr("xl/worksheets/sheet1.xml", sheet)
        book.writestr("xl/sharedStrings.xml", "<sst><si><t>입출금</t></si><si><t>출금</t></si></sst>")
    return command(data.getvalue(), "xlsx")


def test_excel_serial_date_shared_strings_and_sparse_columns():
    assert parse(workbook(SHEET)) == [
        dict(index="0", occurred_at="2026-01-01T12:00:00+09:00", kind="withdraw", amount="32")
    ]


def test_rejects_unsafe_or_ambiguous_workbooks():
    for sheet in ["<!DOCTYPE worksheet>" + SHEET, SHEET.replace("C2", "B2"),
                  SHEET.replace("<v>32", "<f>16+16</f><v>32"),
                  SHEET.replace("<v>1", "<v>9"), SHEET + " " * (8 * 1024 ** 2),
                  SHEET.replace("<sheetData>", "<a>" * 40 + "</a>" * 40 + "<sheetData>")]:
        with pytest.raises(ValueError):
            parse(workbook(sheet))
