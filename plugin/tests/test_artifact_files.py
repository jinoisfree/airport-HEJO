"""작업 폴더 파일의 사본과 미리보기(계약 6절 **아티팩트**의 파일 사본, 수락 시험 T-04)."""

from __future__ import annotations

import hashlib
import io
import os
import socket
import tempfile
import time
import tracemalloc
import unicodedata
import zipfile

import pytest

from hejo_app.artifacts import files
from hejo_app.artifacts.fence import Fence
from hejo_app.artifacts.files import FileBlob, FileRejected, collect, preview

STARTED = "2026-01-01T00:00:00Z"
STARTED_EPOCH = 1767225600
XLSX = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 16


def fence(path, slug="report", kind="file"):
    return Fence(slug=slug, kind=kind, title="자료", note="", content="", path=path, start=0, end=1)


@pytest.fixture
def work(tmp_path):
    folder = tmp_path / "work"
    folder.mkdir()
    return folder


def put(folder, name, data=b"a,b\n1,2\n", mtime=STARTED_EPOCH + 60):
    path = folder / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    os.utime(path, (mtime, mtime))
    return path


def one(work, path, started_at=STARTED, cwd=None):
    result = collect(str(cwd or work), str(work), [fence(path)], started_at)
    assert list(result) == ["report"]
    return result["report"]


def reason(*args, **kwargs):
    result = one(*args, **kwargs)
    assert isinstance(result, FileRejected), "거절해야 하는 파일의 사본을 만들었다"
    return result.reason


# -- 사본 --


@pytest.mark.parametrize("name, data, mime", [
    ("a.pdf", b"%PDF-1.7\n", "application/pdf"),
    ("a.xlsx", b"PK\x03\x04rest", XLSX),
    ("a.docx", b"PK\x03\x04rest", DOCX),
    ("a.csv", b"a,b\n", "text/csv"),
    ("a.txt", b"hello", "text/plain"),
    ("a.md", b"# hello", "text/markdown"),
    ("a.png", PNG, "image/png"),
    ("a.jpg", b"\xff\xd8\xff\xe0rest", "image/jpeg"),
    ("A 보고서.JPEG", b"\xff\xd8\xff\xe0rest", "image/jpeg"),
])
def test_allowed_files_are_copied(work, name, data, mime):
    put(work, name, data)
    assert one(work, name) == FileBlob(name, mime, data)


def test_nested_file_keeps_only_its_name_and_original_is_untouched(work):
    path = put(work, "out/2026/report.csv")
    before = (hashlib.sha256(path.read_bytes()).hexdigest(), path.stat().st_mtime_ns, path.stat().st_mode, path.stat().st_ino)
    result = one(work, "out/2026/report.csv")
    assert result == FileBlob("report.csv", "text/csv", b"a,b\n1,2\n")
    after = (hashlib.sha256(path.read_bytes()).hexdigest(), path.stat().st_mtime_ns, path.stat().st_mode, path.stat().st_ino)
    assert after == before
    assert [p.name for p in path.parent.iterdir()] == ["report.csv"]
    path.unlink()
    assert result.data == b"a,b\n1,2\n"


def test_only_file_fences_are_read(work):
    put(work, "a.csv")
    fences = [fence(None, "page", "web"), fence("a.csv", "ok"), fence("none.csv", "gone")]
    result = collect(str(work), str(work), fences, STARTED)
    assert list(result) == ["ok", "gone"]
    assert isinstance(result["ok"], FileBlob)
    assert result["gone"] == FileRejected("missing")
    assert collect(None, None, [fence(None, "page", "web")], None) == {}


def test_three_copies_per_reply_and_rejected_files_do_not_count(work):
    for index in range(4):
        put(work, f"{index}.csv")
    fences = [fence("none.csv", "gone")] + [fence(f"{index}.csv", f"f{index}") for index in range(4)]
    result = collect(str(work), str(work), fences, STARTED)
    assert result["gone"] == FileRejected("missing")
    assert [isinstance(result[f"f{index}"], FileBlob) for index in range(4)] == [True, True, True, False]
    assert result["f3"] == FileRejected("too_many")


# -- 경로 --


@pytest.mark.parametrize("path, expected", [
    (None, "path"),
    ("", "path"),
    ("sub//a.csv", "path"),
    ("sub/a.csv/", "path"),
    ("a.csv\0.png", "path"),
    ("sub\\a.csv", "path"),
    ("/etc/a.csv", "absolute"),
    ("../a.csv", "hidden"),
    ("sub/../a.csv", "hidden"),
    ("./a.csv", "hidden"),
    (".hidden.csv", "hidden"),
    (".git/a.csv", "hidden"),
    ("a.csv/b.csv", "not_regular"),
    ("none/a.csv", "missing"),
    ("\ud800.csv", "unreadable"),
])
def test_bad_paths(work, path, expected):
    for name in ("a.csv", ".hidden.csv", ".git/a.csv", "sub/a.csv", "../a.csv"):
        put(work, name)
    assert reason(work, path) == expected


def test_absolute_path_inside_the_folder_is_rejected(work):
    path = put(work, "a.csv")
    assert reason(work, str(path)) == "absolute"


@pytest.mark.parametrize("name", ["page.html", "page.htm", "draw.svg", "run.sh", "a.csv.exe", "book.xlsm", "noext", "csv", "a.csv "])
def test_other_extensions_are_rejected(work, name):
    put(work, name)
    assert reason(work, name) == "extension"


@pytest.mark.parametrize("disk, asked", [("NFD", "NFC"), ("NFC", "NFD")])
def test_korean_name_differs_only_in_normalization(work, monkeypatch, disk, asked):
    put(work, unicodedata.normalize(disk, "정산/보고서.csv"))
    real_open = os.open

    def strict_open(path, flags, mode=0o777, *, dir_fd=None):
        # APFS는 정규화를 가리지 않는다. 가리는 파일 시스템처럼 이름이 똑같을 때만 연다.
        if dir_fd is not None and path not in os.listdir(dir_fd):
            raise FileNotFoundError(2, "missing")
        return real_open(path, flags, mode, dir_fd=dir_fd)

    monkeypatch.setattr(os, "open", strict_open)
    path = unicodedata.normalize(asked, "정산/보고서.csv")
    result = one(work, path)
    assert isinstance(result, FileBlob)
    assert result.name == path.split("/")[1]
    assert reason(work, unicodedata.normalize(asked, "정산/보고.csv")) == "missing"


# -- 링크와 특수 파일 --


def test_links_are_not_followed(work, tmp_path):
    outside = tmp_path / "outside"
    put(outside, "secret.csv")
    put(work, "real/a.csv")
    (work / "file.csv").symlink_to(outside / "secret.csv")
    (work / "inside.csv").symlink_to(work / "real" / "a.csv")
    (work / "dir").symlink_to(outside)
    (work / "real" / "deep").symlink_to(outside)
    for path in ("file.csv", "inside.csv", "dir/secret.csv", "real/deep/secret.csv"):
        assert reason(work, path) == "not_regular"


def test_folder_swapped_for_a_link_while_opening_does_not_escape(work, tmp_path, monkeypatch):
    outside = tmp_path / "outside"
    put(outside, "a.csv", b"secret")
    put(work, "sub/a.csv", b"mine")
    real_open_at = files._open_at

    def swap(fd, name, flags):
        opened = real_open_at(fd, name, flags)
        if name == "sub":
            (work / "sub").rename(work / "moved")
            (work / "sub").symlink_to(outside)
        return opened

    monkeypatch.setattr(files, "_open_at", swap)
    assert one(work, "sub/a.csv").data == b"mine"
    assert (work / "sub" / "a.csv").read_bytes() == b"secret"


def test_special_files_do_not_block(work):
    os.mkfifo(work / "pipe.csv")
    (work / "folder.csv").mkdir()
    assert reason(work, "pipe.csv") == "not_regular"
    assert reason(work, "folder.csv") == "not_regular"
    with tempfile.TemporaryDirectory(dir="/tmp") as short, socket.socket(socket.AF_UNIX) as server:  # 소켓 경로는 길이 제한이 있다
        server.bind(os.path.join(short, "s.csv"))
        result = collect(short, short, [fence("s.csv")], STARTED)
    assert result["report"] == FileRejected("not_regular")


# -- 폴더 --


def test_session_folder_must_be_the_project_folder(work, tmp_path):
    other = tmp_path / "other"
    put(other, "a.csv")
    put(work, "a.csv")
    put(work, "sub/a.csv")
    assert reason(work, "a.csv", cwd=other) == "other_folder"
    assert reason(work, "a.csv", cwd=work / "sub") == "other_folder"
    alias = tmp_path / "alias"
    alias.symlink_to(work)
    assert isinstance(one(work, "a.csv", cwd=alias), FileBlob)  # 실제 경로가 같다


def test_missing_folders(work, tmp_path):
    path = put(work, "a.csv")
    good = str(work)
    for cwd, workspace in ((None, good), (good, None), ("", good), (good, ""), (None, None), ("", ""), ("work", good), (".", "."),
                           (str(tmp_path / "none"), good), (good, str(tmp_path / "none")), (str(path), str(path)), ("\0", good)):
        assert collect(cwd, workspace, [fence("a.csv")], STARTED) == {"report": FileRejected("no_folder")}


# -- 크기와 내용 --


def test_size_limits(work, monkeypatch):
    assert files.ARTIFACT_FILE_MAX_BYTES == 16 * 1024 * 1024
    monkeypatch.setattr(files, "ARTIFACT_FILE_MAX_BYTES", 10)
    put(work, "empty.csv", b"")
    put(work, "exact.csv", b"x" * 10)
    put(work, "over.csv", b"x" * 11)
    assert reason(work, "empty.csv") == "empty"
    assert one(work, "exact.csv").data == b"x" * 10
    assert reason(work, "over.csv") == "too_large"


@pytest.mark.parametrize("added, expected", [(b"yy", "changed"), (b"y" * 1000, "too_large")])
def test_file_growing_while_read(work, monkeypatch, added, expected):
    monkeypatch.setattr(files, "ARTIFACT_FILE_MAX_BYTES", 100)
    path = put(work, "a.csv", b"x" * 10)
    real_read = os.read
    asked = []

    def growing_read(fd, count):
        if not asked:
            with open(path, "ab") as stream:
                stream.write(added)
        asked.append(count)
        return real_read(fd, count)

    monkeypatch.setattr(os, "read", growing_read)
    assert reason(work, "a.csv") == expected
    assert max(asked) <= 101  # 상한 + 1바이트보다 더 읽지 않는다


@pytest.mark.parametrize("extension", ["pdf", "xlsx", "docx", "png", "jpg", "jpeg"])
def test_content_must_match_the_extension(work, extension):
    put(work, f"a.{extension}", b"<html><script>1</script></html>")
    assert reason(work, f"a.{extension}") == "content"


# -- 시각(R-3) --


@pytest.mark.parametrize("started_at", [None, "", "어제", "2026-01-01", "1767225600", 1767225600])
def test_unknown_start_time_rejects_everything(work, started_at):
    put(work, "a.csv")
    assert reason(work, "a.csv", started_at=started_at) == "no_start"


def test_file_of_an_earlier_attempt_is_rejected_until_saved_again(work):
    first, second = "2026-01-01T00:00:00Z", "2026-01-01T00:10:00Z"
    path = put(work, "a.csv", mtime=STARTED_EPOCH + 60)
    assert isinstance(one(work, "a.csv", started_at=first), FileBlob)
    assert reason(work, "a.csv", started_at=second) == "old"
    os.utime(path, (STARTED_EPOCH + 660, STARTED_EPOCH + 660))
    assert isinstance(one(work, "a.csv", started_at=second), FileBlob)


def test_two_seconds_of_clock_slack(work):
    put(work, "edge.csv", mtime=STARTED_EPOCH - 2)
    put(work, "old.csv", mtime=STARTED_EPOCH - 3)
    assert isinstance(one(work, "edge.csv"), FileBlob)
    assert reason(work, "old.csv") == "old"


def test_descriptors_are_closed(work, tmp_path):
    put(work, "sub/a.csv")
    put(work, "old.csv", mtime=1)
    put(work, "a.pdf", b"no")
    (work / "link").symlink_to(tmp_path)
    paths = ("sub/a.csv", "old.csv", "a.pdf", "link/a.csv", "sub/none.csv", "sub", "../a.csv", "\ud800/a.csv")

    def run():
        for path in paths:
            one(work, path)
            one(work, path, cwd=tmp_path)
            one(work, path, cwd=tmp_path / "none")

    run()
    before = len(os.listdir("/dev/fd"))
    run()
    assert len(os.listdir("/dev/fd")) == before


# -- 미리보기: 글과 csv --


def test_text_paragraphs():
    text = "첫 줄\r\n둘째 줄\r\n\r\n \t\r\n- 목록\r\n  - 안쪽\r\n\r\n\r\n끝\r\n"
    expected = {"paragraphs": ["첫 줄\n둘째 줄", "- 목록\n  - 안쪽", "끝"]}
    for name, mime in (("a.txt", "text/plain"), ("a.md", "text/markdown")):
        for encoding in ("utf-8", "utf-8-sig", "cp949"):
            assert preview(name, mime, text.encode(encoding)) == expected


def test_csv_rows():
    text = '이름,메모\r\n"김, 하나","줄\r\n바꿈"\r\n\r\n둘\r\n'
    expected = {"rows": [["이름", "메모"], ["김, 하나", "줄\r\n바꿈"], ["둘", ""]]}
    for encoding in ("utf-8", "utf-8-sig", "cp949"):
        assert preview("a.csv", "text/csv", text.encode(encoding)) == expected


def test_preview_limits():
    rows = preview("a.csv", "text/csv", b"\n".join([b",".join([b"1"] * 60)] * 300))["rows"]
    assert (len(rows), len(rows[0])) == (200, 50)
    assert preview("a.csv", "text/csv", b"x" * 501)["rows"] == [["x" * 500 + "…"]]
    wide = preview("a.csv", "text/csv", b"\n".join([b",".join([b"y" * 500] * 50)] * 10))["rows"]
    assert len(wide) == 4  # 한 줄 25,000자, 전체 100,000자
    assert preview("a.txt", "text/plain", b"z" * 100_001)["paragraphs"] == ["z" * 100_000 + "…"]
    assert len(preview("a.txt", "text/plain", b"z\n\n" * 1100)["paragraphs"]) == 1000


@pytest.mark.parametrize("mime", ["text/csv", "text/plain", "text/markdown"])
def test_binary_text_has_no_preview(mime):
    assert preview("a", mime, b"\xff\xff\xff") is None
    assert preview("a", mime, b"a\0b") is None


@pytest.mark.parametrize("name, mime", [("a.pdf", "application/pdf"), ("a.png", "image/png"), ("a.html", "text/html"), ("a", "")])
def test_other_types_have_no_preview(name, mime):
    assert preview(name, mime, b"hello") is None


# -- 미리보기: xlsx --

RELS = "http://schemas.openxmlformats.org/package/2006/relationships"
OFFICE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
SHEET = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
WORD = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"


def rels(*links):
    items = "".join(f'<Relationship Id="{key}" Type="{OFFICE}/{kind}" Target="{target}"/>' for key, kind, target in links)
    return f'<Relationships xmlns="{RELS}">{items}</Relationships>'


def pack(parts, compression=zipfile.ZIP_DEFLATED):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression) as book:
        for name, content in parts.items():
            with book.open(name, "w") as stream:
                for chunk in ([content] if isinstance(content, str) else content):
                    stream.write(chunk.encode())
    return buffer.getvalue()


def sheet_xml(rows):
    return f'<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="{SHEET}"><sheetData>{rows}</sheetData></worksheet>'


def workbook(rows, *, strings="", styles="", props="", compression=zipfile.ZIP_DEFLATED, **replaced):
    parts = {
        "_rels/.rels": rels(("rId1", "officeDocument", "xl/workbook.xml")),
        "xl/workbook.xml": f'<workbook xmlns="{SHEET}" xmlns:r="{OFFICE}">{props}<sheets>'
                           '<sheet name="감춤" sheetId="1" state="hidden" r:id="rId9"/>'
                           '<sheet name="매출" sheetId="2" r:id="rId2"/><sheet name="둘째" sheetId="3" r:id="rId1"/></sheets></workbook>',
        "xl/_rels/workbook.xml.rels": rels(("rId1", "worksheet", "worksheets/sheet1.xml"), ("rId2", "worksheet", "/xl/worksheets/sheet2.xml"),
                                           ("rId3", "sharedStrings", "sharedStrings.xml"), ("rId4", "styles", "styles.xml"),
                                           ("rId9", "worksheet", "worksheets/sheet9.xml")),
        "xl/worksheets/sheet1.xml": sheet_xml("<row><c><v>999</v></c></row>"),
        "xl/worksheets/sheet2.xml": sheet_xml(rows),
        "xl/worksheets/sheet9.xml": sheet_xml("<row><c><v>888</v></c></row>"),
        "xl/sharedStrings.xml": f'<sst xmlns="{SHEET}">{strings}</sst>',
        "xl/styles.xml": f'<styleSheet xmlns="{SHEET}">{styles}</styleSheet>',
    }
    parts.update(replaced.pop("parts", {}))
    return pack(parts, compression)


def rows_of(data):
    result = preview("a.xlsx", XLSX, data)
    return result and result["rows"]


def test_xlsx_values():
    data = workbook(
        '<row r="1"><c r="A1" t="s"><v>1</v></c><c r="B1" t="s"><v>0</v></c><c r="D1" t="inlineStr"><is><r><t>안</t></r><r><t>쪽</t></r></is></c></row>'
        '<row r="2"><c r="A2" s="1"/></row>'
        '<row r="4"><c r="A4"><v>1234.5</v></c><c r="B4" t="b"><v>1</v></c><c r="C4" t="b"><v>0</v></c>'
        '<c r="D4" t="str"><f>A4&amp;"원"</f><v>1234.5원</v></c><c r="E4" t="e"><v>#N/A</v></c></row>'
        '<row><c><v>7</v></c><c><v>8</v></c></row>',
        strings='<si><t>금액 &lt;원&gt;</t></si><si><r><t>이</t></r><r><t>름</t></r><rPh sb="0" eb="1"><t>소리</t></rPh></si>')
    assert rows_of(data) == [
        ["이름", "금액 <원>", "", "안쪽", ""],
        ["1234.5", "TRUE", "FALSE", "1234.5원", "#N/A"],
        ["7", "8", "", "", ""],
    ]


def test_xlsx_dates_only_when_the_format_is_certain():
    styles = ('<numFmts count="3"><numFmt numFmtId="164" formatCode="yyyy&quot;년&quot; mm&quot;월&quot; dd&quot;일&quot; hh:mm"/>'
              '<numFmt numFmtId="165" formatCode="0.0&quot; ymd&quot;"/><numFmt numFmtId="166" formatCode="mm/dd"/></numFmts>'
              '<cellStyleXfs count="1"><xf numFmtId="14"/></cellStyleXfs>'
              '<cellXfs count="6"><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="22"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="166"/></cellXfs>')
    # 2024-01-01은 1900년 달력으로 45292번째 날이다.
    rows = "<row>" + "".join(f'<c s="{style}"><v>45292.75</v></c>' for style in (0, 1, 2, 3, 4, 5, 99)) + '<c s="1"><v>1</v></c></row>'
    number = "45292.75"
    assert rows_of(workbook(rows, styles=styles)) == [
        [number, "2024-01-01", "2024-01-01 18:00", "2024-01-01 18:00", number, number, number, "1"]]
    # 1904년 달력은 같은 날이 1462만큼 작다.
    assert rows_of(workbook('<row><c s="1"><v>43830</v></c></row>', styles=styles, props='<workbookPr date1904="1"/>')) == [["2024-01-01"]]


def test_xlsx_long_format_code_does_not_stall_the_preview():
    """Excel의 서식 한도(255자)를 넘는 서식은 읽지 않는다. 읽으면 칸마다 다시 풀어 서버가 멈춘다."""
    def styles(code):
        return (f'<numFmts count="1"><numFmt numFmtId="164" formatCode="{code}"/></numFmts>'
                '<cellXfs count="2"><xf numFmtId="0"/><xf numFmtId="164"/></cellXfs>')
    row = "<row>" + '<c s="1"><v>45292</v></c>' * 50 + "</row>"
    started = time.perf_counter()
    assert rows_of(workbook(row * 20, styles=styles("[" * 40_000 + "yyyy-mm-dd"))) == [["45292"] * 50] * 20
    assert time.perf_counter() - started < 2
    assert rows_of(workbook(row, styles=styles("yyyy-mm-dd" + " " * 245))) == [["2024-01-01"] * 50]
    assert rows_of(workbook(row, styles=styles("yyyy-mm-dd" + " " * 246))) == [["45292"] * 50]


def test_xlsx_with_prefixed_strict_namespace():
    strict = "http://purl.oclc.org/ooxml/spreadsheetml/main"
    data = workbook("", parts={"xl/worksheets/sheet2.xml": f'<x:worksheet xmlns:x="{strict}" xmlns:o="http://example.com/other"><x:sheetData><x:row>'
                               "<x:c><x:v>1</x:v><o:v>2</o:v></x:c></x:row></x:sheetData></x:worksheet>"})
    assert rows_of(data) == [["1"]]


def test_xlsx_far_cells_are_cut():
    data = workbook('<row r="1"><c r="AX1"><v>50</v></c><c r="AY1"><v>51</v></c><c r="XFD1"><v>9</v></c></row><row r="1048576"><c r="A1048576"><v>1</v></c></row>')
    assert rows_of(data) == [[""] * 49 + ["50"], ["1"] + [""] * 49]


def test_empty_sheet_is_readable():
    assert rows_of(workbook("")) == []


# -- 미리보기: docx --


def document(body, **parts):
    return pack({"_rels/.rels": rels(("rId1", "officeDocument", "word/document.xml")),
                 "word/document.xml": f'<w:document xmlns:w="{WORD}" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
                                      f"<w:body>{body}</w:body></w:document>", **parts})


def test_docx_paragraphs_and_table_cells():
    data = document(
        '<w:p><w:pPr><w:tabs><w:tab w:val="left"/></w:tabs></w:pPr><w:r><w:t xml:space="preserve">첫 </w:t></w:r><w:r><w:t>문단</w:t><w:tab/><w:t>탭</w:t><w:br/><w:t>줄</w:t></w:r></w:p>'
        "<w:p/><w:tbl><w:tr><w:tc><w:p><w:r><w:t>칸1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>칸2</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"
        "<w:p><w:r><w:delText>지운 글</w:delText><w:instrText>PAGE</w:instrText><a:t>그림</a:t></w:r>"
        "<w:r><w:txbxContent><w:p><w:r><w:t>글상자</w:t></w:r></w:p></w:txbxContent></w:r><w:r><w:t>끝 &amp; 마침</w:t></w:r></w:p>")
    assert preview("a.docx", DOCX, data) == {"paragraphs": ["첫 문단\t탭\n줄", "칸1", "칸2", "끝 & 마침"]}


# -- 미리보기: 위험하거나 깨진 파일 --


def bomb(head):
    """풀면 64 MiB가 되는 XML."""
    yield head
    for _ in range(64):
        yield " " * (1024 * 1024)


def test_zip_bombs_are_not_unpacked():
    word = document("", **{"word/document.xml": bomb(f'<w:document xmlns:w="{WORD}">')})
    sheet = workbook("", parts={"xl/worksheets/sheet2.xml": bomb(f'<worksheet xmlns="{SHEET}"><sheetData>')})
    assert max(len(word), len(sheet)) < 1024 * 1024
    tracemalloc.start()
    try:
        assert preview("a.docx", DOCX, word) is None
        assert preview("a.xlsx", XLSX, sheet) is None
        assert tracemalloc.get_traced_memory()[1] < 16 * 1024 * 1024
    finally:
        tracemalloc.stop()


def test_too_many_elements_have_no_preview(monkeypatch):
    monkeypatch.setattr(files, "_ELEMENTS_MAX", 1000)
    text = "<w:p><w:r><w:t>글</w:t></w:r></w:p>"
    assert preview("a.docx", DOCX, document(text + "<w:p/>" * 900)) == {"paragraphs": ["글"]}
    assert preview("a.docx", DOCX, document(text + "<w:p/>" * 1000)) is None
    assert rows_of(workbook("<row><c><v>1</v></c><c/></row>" + "<row/>" * 1000)) is None


def test_long_sheet_shows_its_beginning_without_unpacking_the_rest():
    rows = "".join(f"<row><c><v>{index}</v></c></row>" for index in range(250))
    data = workbook("", parts={"xl/worksheets/sheet2.xml": bomb(f'<worksheet xmlns="{SHEET}"><sheetData>{rows}')})
    assert rows_of(data) == [[str(index)] for index in range(200)]


@pytest.mark.parametrize("doctype", [
    '<!DOCTYPE x [<!ENTITY a "글">]>',
    '<!DOCTYPE x [<!ENTITY a SYSTEM "file:///etc/hosts">]>',
    '<!DOCTYPE x SYSTEM "http://example.com/x.dtd">',
    "<!DOCTYPE x>",
])
def test_doctype_is_rejected(doctype):
    row = "<row><c><v>1</v></c></row>"
    assert rows_of(workbook(row)) == [["1"]]
    assert rows_of(workbook("", parts={"xl/worksheets/sheet2.xml": doctype + f'<worksheet xmlns="{SHEET}"><sheetData>{row}</sheetData></worksheet>'})) is None
    body = f'<w:document xmlns:w="{WORD}"><w:p><w:r><w:t>글</w:t></w:r></w:p></w:document>'
    assert preview("a.docx", DOCX, document("", **{"word/document.xml": body})) == {"paragraphs": ["글"]}
    assert preview("a.docx", DOCX, document("", **{"word/document.xml": doctype + body})) is None


def test_broken_packages_have_no_preview():
    row = '<row><c t="s"><v>0</v></c></row>'
    good = workbook(row, strings="<si><t>값</t></si>")
    assert rows_of(good) == [["값"]]
    assert rows_of(workbook(row)) is None                                                 # 없는 공유 문자열
    assert rows_of(workbook('<row><c r="1A"><v>1</v></c></row>')) is None                 # 잘못된 칸 이름
    assert rows_of(workbook("<row>")) is None                                             # 닫히지 않은 XML
    assert rows_of(workbook(row, strings="<si><t>값</t></si>", compression=zipfile.ZIP_LZMA)) is None
    for data in (b"", b"PK\x03\x04", good[:len(good) // 2], pack({"hello.txt": "hi"})):
        assert preview("a.xlsx", XLSX, data) is None
        assert preview("a.docx", DOCX, data) is None


# -- 헤드 저장소의 파일 --


def test_stored_file_needs_no_folder_and_no_time(tmp_path):
    fences = [fence("hfile_1", "report"), fence("a.csv", "local")]
    assert collect(None, None, fences, None, lambda _: ("보고서.pdf", b"%PDF-1.7\n")) == {
        "report": FileBlob("보고서.pdf", "application/pdf", b"%PDF-1.7\n"), "local": FileRejected("no_start")}


def test_stored_and_folder_files_are_read_together(work):
    put(work, "a.csv")
    got = collect(str(work), str(work), [fence("hfile_1", "report"), fence("a.csv", "local")], STARTED, lambda i: (i + ".txt", b"hi"))
    assert got == {"report": FileBlob("hfile_1.txt", "text/plain", b"hi"), "local": FileBlob("a.csv", "text/csv", b"a,b\n1,2\n")}


@pytest.mark.parametrize("name, data, expected", [("a.hwp", b"x", "extension"), ("a.pdf", b"x", "content")])
def test_stored_file_types_are_checked_the_same_way(name, data, expected):
    assert collect(None, None, [fence("hfile_1")], None, lambda _: (name, data)) == {"report": FileRejected(expected)}


def test_missing_stored_file_is_rejected():
    def gone(_):
        raise ValueError("없음")

    assert collect(None, None, [fence("hfile_1")], None, gone) == {"report": FileRejected("unreadable")}


def test_without_a_store_the_same_path_is_a_folder_path(work):
    put(work, "hfile_1.csv")
    assert one(work, "hfile_1.csv") == FileBlob("hfile_1.csv", "text/csv", b"a,b\n1,2\n")
    assert reason(work, "hfile_2.csv") == "missing"
