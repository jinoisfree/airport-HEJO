"""직할 갈래 독립 검증 반례. 임시 저장소의 파일·인덱스·가짜 필터만 쓴다."""

import os
import plistlib
import threading
from uuid import uuid4

import pytest

from test_branch_files import pair
from test_lead_material import commit, git, write
from hejo_app.studio.development import branch_files as files, branches
from hejo_app.studio.development.material import Denied


def linked(main, base):
    return branches.link(main, "작업", "feature", str(uuid4()), str(uuid4()), "지시", base)


@pytest.mark.parametrize("setting", ["clean", "process"])
@pytest.mark.parametrize("source", ["info", "work"])
def test_no_filter(pair, tmp_path, setting, source):
    main, work, base = pair
    mark = tmp_path / "ran"
    git(main, "config", "filter.example." + setting, f"touch '{mark}'; cat")
    attributes = work.parent / "main/.git/info/attributes" if source == "info" else work / ".gitattributes"
    attributes.write_text("*.py filter=example\n")
    write(work, {"plugin/a.py": "working\n"})
    result = files.read(main, files.bind(main, "feature", base))
    assert not mark.exists()
    assert "+working" in result.text


def test_missing_object_never_fetches(pair, tmp_path):
    main, work, base = pair
    mark = tmp_path / "ran"
    obj = git(main, "rev-parse", "HEAD:plugin/a.py")
    write(work, {"plugin/a.py": "working\n"})
    (tmp_path / "main/.git/objects" / obj[:2] / obj[2:]).rename(tmp_path / "gone")
    for key, value in (("core.repositoryformatversion", "1"), ("extensions.partialClone", "o"),
                       ("remote.o.url", main), ("remote.o.promisor", "true"),
                       ("remote.o.uploadpack", f"touch '{mark}'; exit 1")):
        git(main, "config", key, value)
    try:
        files.read(main, files.bind(main, "feature", base))
    except Denied:
        pass
    assert not mark.exists()


def test_exact_index_and_hidden_changes(pair):
    main, work, base = pair
    idx = work.parent / "main/.git/worktrees/work/index"
    os.utime(work / "plugin/a.py", (1, 1))
    before = idx.read_bytes(), idx.stat().st_mtime_ns
    ref = files.bind(main, "feature", base)
    files.read(main, ref)
    assert before == (idx.read_bytes(), idx.stat().st_mtime_ns)
    git(work, "update-index", "--assume-unchanged", "plugin/a.py")
    write(work, {"plugin/a.py": "hidden edit\n"})
    assert "hidden edit" in files.read(main, ref).text


def test_concurrent_add(pair):
    main, work, base = pair
    write(work, {f"plugin/f{i}.py": f"x = {i}\n" for i in range(300)})
    git(work, "add", "-A")
    ref = files.bind(main, "feature", base)
    from concurrent.futures import ThreadPoolExecutor
    start = threading.Barrier(3)

    def read():
        start.wait()
        for _ in range(4):
            try:
                files.read(main, ref)
            except Denied as exc:
                assert exc.code == "restart"

    with ThreadPoolExecutor(2) as pool:
        tasks = [pool.submit(read) for _ in range(2)]
        start.wait()
        for _ in range(40):
            for i in range(0, 300, 10):
                os.utime(work / f"plugin/f{i}.py")
            git(work, "add", "-A")
        for task in tasks:
            task.result()


def test_mixed_snapshot(pair, monkeypatch):
    main, work, base = pair
    paths = ["plugin/a.py", "plugin/b.py"]
    write(work, dict.fromkeys(paths, "판 A"))
    original = files.material.working_text_file

    def read(root, name, **kwargs):
        data = original(root, name, **kwargs)
        if name == paths[0]:
            write(work, dict.fromkeys(paths, "판 B"))
        return data

    monkeypatch.setattr(files.material, "working_text_file", read)
    with pytest.raises(Denied, match="restart"):
        files.read(main, files.bind(main, "feature", base))


def test_single_file_continuation(pair):
    main, work, base = pair
    item = linked(main, base)
    write(work, {"plugin/a.py": "한" * 42000 + "끝", "plugin/b.py": "다른 파일"})
    index = branches.inspect(main, item, "files", None)
    doc = index["text"].split(" | ")[0]
    first = branches.inspect(main, item, "changes", None, document=doc)
    write(work, {"plugin/b.py": "변경"})
    second = branches.inspect(main, item, "changes", None, first["next"], document=doc)
    assert second["start"] == len(first["text"]) and second["version"] == first["version"]
    write(work, {"plugin/a.py": "다시"})
    with pytest.raises(Denied, match="restart"):
        branches.inspect(main, item, "changes", None, first["next"], document=doc)
    with pytest.raises(Denied):
        branches.inspect(main, item, "changes", None, document="../other")


def test_no_base_and_missing_worktree(pair):
    main, work, _ = pair
    item = linked(main, None)
    assert "등록" in branches.inspect(main, item, "changes", None)["text"]
    work.rename(work.parent / "gone")
    for part, word in [("instructions", "지시"), ("implementation", "보고"), ("verification", "보고")]:
        row = branches.inspect(main, item, part, lambda *a: {"status": "idle", "report": "보고"})
        assert word in row["text"] and "폴더" in row["text"]
    assert "폴더" in branches.inspect(main, item, "changes", None)["text"]


@pytest.mark.parametrize("name,template", [("conf.plist", "<key>Password</key>\n<string>{}</string>"),
                                           ("setup.sql", "IDENTIFIED BY '{}';"),
                                           ("setup.sql", "IDENTIFIED BY PASSWORD '{}';"),
                                           ("setup.sql", "IDENTIFIED WITH mysql_native_password BY '{}';"),
                                           ("conf.plist", "<key>DBPassword</key>\n<string>{}</string>"),
                                           ("conf.plist", "<key>Password</key>\n<!-- note -->\n<string>{}</string>")])
def test_structured_secret(pair, name, template):
    main, work, base = pair
    fake = "Zq8" + "Lm4Xv7Rt2Kp9"
    write(work, {name: template.format(fake)})
    text = branches.inspect(main, linked(main, base), "changes", None)["text"]
    assert fake not in text and "[가림]" in text


def test_other_session_and_eof(pair):
    main, work, base = pair
    item = linked(main, base)
    other = str(uuid4())
    report = branches.inspect(main, item, "implementation", lambda *a: {"status": "idle", "report": other})
    assert other not in report["text"]
    write(work, {"plugin/a.py": "before"})
    assert "줄바꿈" in branches.inspect(main, item, "changes", None)["text"]


def assert_unreadable(main, item, changed, unchanged):
    for part in ("files", "changes"):
        text = branches.inspect(main, item, part, None)["text"]
        for name in changed:
            assert any(name in line and "읽지 못함" in line for line in text.splitlines())
        assert all(name not in text for name in unchanged)
        assert "비공개표식" not in text


def test_changed_unreadable_and_deleted_files(pair):
    main, work, _ = pair
    base = commit(work, {"README.md": "원래", "docs/x.json": "{}", "CHANGELOG.md": "기록",
                         "docs/keep.json": "그대로"})
    write(work, {"README.md": "비공개표식", "docs/x.json": '{"x":"비공개표식"}'})
    (work / "CHANGELOG.md").unlink()
    assert_unreadable(main, linked(main, base), ["README.md", "docs/x.json", "CHANGELOG.md"], ["docs/keep.json"])


def test_link_and_file_conversions(pair):
    main, work, _ = pair
    for leaf in ("link.py", "same.py"):
        (work / leaf).symlink_to("plugin/a.py")
    base = commit(work)
    (work / "link.py").unlink()
    write(work, {"link.py": "비공개표식"})
    (work / "plugin/a.py").unlink()
    (work / "plugin/a.py").symlink_to("../link.py")
    assert_unreadable(main, linked(main, base), ["link.py", "plugin/a.py"], ["same.py"])


def test_oversized_base_files(pair):
    main, work, _ = pair
    data = b"a" * (8 * 1024 * 1024 + 1)
    base = commit(work, {"large.py": data, "same.py": data, "shrunk.py": data})
    write(work, {"large.py": data[:-1] + b"b", "shrunk.py": "비공개표식"})
    assert_unreadable(main, linked(main, base), ["large.py", "shrunk.py"], ["same.py"])


def test_large_branch_guide():
    from hejo_app.studio.development.lead import lead_guide
    assert any("files" in line and "document" in line and "먼저" in line for line in lead_guide().splitlines())


@pytest.mark.parametrize("suffix,body", [
    ("sql", "CREATE USER u IDENTIFIED WITH mysql_native_password BY /* note ; */ 'DemoLime47';"),
    ("sql", r"CREATE USER u IDENTIFIED WITH mysql_native_password BY 'ab\'DemoLime47';"),
    ("plist", "<key>DBPassword</key><!-- note --><string >DemoLime47</string>"),
    ("yaml", "DBPassword: DemoLime47"),
    ("toml", 'DBPassword = "DemoLime47"'),
    ("yaml", "serviceTokenValue: |\n  DemoLime47\n  DemoLime47"),
    ("toml", 'clientSecret = """x\nDemoLime47"""'),
    ("sql", "ALTER ROLE u PASSWORD 'xx;DemoLime47';"),
    ("sql", "UPDATE settings SET serviceTokenValue = 'DemoLime47';"),
])
def test_data_values(pair, suffix, body):
    main, work, base = pair
    item = linked(main, base)
    write(work, {"config." + suffix: body + ("\nSELECT 1;" if suffix == "sql" else "")})
    doc = branches.inspect(main, item, "files", None)["text"].split(" | ")[0]
    for number in (None, doc):
        text = branches.inspect(main, item, "changes", None, document=number)["text"]
        assert "DemoLime47" not in text and "[가림]" in text
        if suffix == "sql":
            assert "SELECT 1;" in text


def test_source_comment(pair):
    main, work, base = pair
    write(work, {"plugin/a.py": "def check(row):\n    # rows identified by password\n    return row.valid\n"})
    assert "return row.valid" in branches.inspect(main, linked(main, base), "changes", None)["text"]


def test_binary_status(pair):
    main, work, _ = pair
    binary = plistlib.dumps({"flag": True}, fmt=plistlib.FMT_BINARY)
    base = commit(work, {"edited.plist": binary, "gone.plist": binary, "text.plist": binary})
    write(work, {"edited.plist": plistlib.dumps({"flag": False}, fmt=plistlib.FMT_BINARY),
                 "text.plist": "plain", "new.py": b"\xff"})
    (work / "gone.plist").unlink()
    assert_unreadable(main, linked(main, base), ["edited.plist", "gone.plist", "text.plist", "new.py"], [])


def test_material_data_search(pair):
    from test_lead_material import Material, find_all, sources
    _, work, base = pair
    commit(work, {"a.yaml": "clientKey: |\n  DemoLime47", "b.ini": "appSecret = DemoLime47",
                  "c.json": '{"apiToken": "DemoLime47"}', "d.xml": "<secret>DemoLime47</secret>"})
    material = Material(sources(work, base=base))
    for kind in ("code", "diff"):
        assert not find_all(material, "DemoLime47", kind=kind)[0]


@pytest.mark.parametrize("suffix,template", [
    ("py", 'cursor.execute("CREATE USER app IDENTIFIED BY VALUE")'),
    ("js", 'const sql = "ALTER USER app IDENTIFIED BY VALUE; SELECT 1;";'),
    ("swift", 'let sql = "CREATE USER app IDENTIFIED BY VALUE ACCOUNT LOCK"'),
    ("py", '''cursor.execute("CREATE USER app IDENTIFIED BY 'VALUE'")'''),
    ("js", '''const sql = "ALTER USER app IDENTIFIED BY 'VALUE'";'''),
    ("swift", 'let xml = "<key>DBPassword</key><string>VALUE</string>"'),
    ("py", '''sql = """CREATE USER app IDENTIFIED WITH native BY PASSWORD\n'VALUE'; SELECT 1;"""'''),
    ("js", "const sql = \x60ALTER USER app IDENTIFIED BY /* note */\n'VALUE';\x60;"),
    ("py", r"cursor.execute('CREATE USER app IDENTIFIED BY \'VALUE\'')"),
    ("swift", 'let xml = """\n<key>Password</key>\n<!-- note -->\n<string >VALUE</string>\n"""'),
])
def test_embedded_values(pair, suffix, template):
    from test_lead_material import Material, find_all, sources, number, read_all
    main, work, base = pair
    name = "sample." + suffix
    guard = ("def check(row):\n    # rows identified by password\n    return row.valid\n"
             "# rows identified by password\n'ordinary string'\n")
    commit(work, {name: template.replace("VALUE", "DemoLime47"), "guard.py": guard})
    item = linked(main, base)
    changes = branches.inspect(main, item, "changes", None)["text"]
    mat = Material(sources(work, base=base))
    expected = template.replace("VALUE", "[가림]")
    assert guard in changes and "DemoLime47" not in changes and expected in changes
    assert "".join(read_all(mat, number(mat, name))[0]) == expected
    assert "".join(read_all(mat, number(mat, "guard.py"))[0]) == guard
    for kind in ("code", "diff"):
        assert not find_all(mat, "DemoLime47", kind=kind)[0]
        assert find_all(mat, "row.valid", kind=kind)[0]


@pytest.mark.parametrize("fmt,text", [
    ("sql", "CREATE TABLE tasks (id INTEGER PRIMARY KEY, FOREIGN KEY (id) REFERENCES t(id));"),
    ("json", '{"keyboardShortcuts": [], "KeyboardLayout": "us", "keyPath": "x"}'),
    ("plist", "<key>KeyboardLayout</key><string>us</string>"),
    ("yaml", "keyPath: x\nkeyboardShortcuts: []\nkey: name"),
])
def test_ordinary_keys(fmt, text):
    assert files.material.veil(text, fmt=fmt) == (text, 0)


@pytest.mark.parametrize("name", ["api key", "secret_key", "private-key", "accessKey", "clientKey", "DBPassword",
                                  "appToken", "serviceSecret", "apiKeyValue"])
def test_sensitive_names(name):
    assert "DemoLime47" not in files.material.veil(f"{name}: DemoLime47", fmt="yaml")[0]


_FAKE = "DemoLime" + "47Sample57"
_SEPARATORS = (" = ", ": ", " ")
_VALUES = ("{}", "'{}'", '"{}"', r'\"{}\"', '\n"{}"')
_KINDS = ("yaml", "toml", "json", "sql", "plist", "py", "js", "swift", "diff")
_FIELDS = ("password", "token", "secret", "api key", "secret key", "private key", "access key")
_STRUCTURED = {
    "sql": "CREATE USER app IDENTIFIED BY {};",
    "sql-with": "CREATE USER app IDENTIFIED WITH native BY PASSWORD {};",
    "plist": "<key>Password</key><string>{}</string>",
    "plist-db": "<key>DBPassword</key><!-- note --><string>{}</string>",
    "url": "https://user:{}@example.com/path",
    "header": "Bearer {}",
    "api-header": "{}",
}


def _sample(kind, family, sep, value):
    label = {"header": "Authorization", "api-header": "X-API-Key"}.get(family, "setting")
    body = (family + sep + value if family in _FIELDS
            else label + sep + _STRUCTURED[family].format(value))
    wrapper = {"py": 'sample = """{}"""', "js": "const sample = \x60{}\x60;",
               "swift": 'let sample = """\n{}\n"""'}
    return wrapper.get(kind, "{}").format(body)


# 2차 검증 사본에서 얻은 최소 가림 범위. 더 가리는 것은 허용한다.
# 각 묶음은 등호·콜론·공백 순, 묶음 안은 _VALUES 순이다.
# - 기존 보장 없음, B 갈래, A 갈래와 material 양쪽.
_LABELED = ("BBBBB", "BBBBB", "-----")
_BOTH = ("AAAAA",) * 3
_V2 = {
    "password": _LABELED, "token": _LABELED, "secret": _LABELED, "api key": _LABELED,
    "secret key": ("-----",) * 3, "private key": _LABELED, "access key": _LABELED,
    "sql": _BOTH, "plist": _BOTH, "url": ("B----",) * 3, "header": ("A----",) * 3,
    "api-header": _LABELED,
    # 2차 수정 뒤 추가로 보장된 두 형태도 유지한다.
    "sql-with": _BOTH, "plist-db": _BOTH,
}
# 의도적으로 보이는 예외는 비교를 생략하지 않고 아래에서 원문 보존을 확인한다.
_VISIBLE = {
    "sql": "PRIMARY KEY, FOREIGN KEY",  # 테이블 제약 조건
    "yaml": "keyboardShortcuts: true\nkeyPath: name",  # 일반 설정 이름
    "plist": "<key>KeyboardLayout</key><string>us</string>",  # 필드 이름을 감싼 태그
    "py": "# rows identified by password\nreturn row.valid",  # 값 없는 주석
    "js": "// rows identified by\nconst visible = true;",  # 다음 줄은 별개의 코드
}


def test_masking_matrix():
    from hejo_app.studio.development import material as m
    assert set(_V2) == set(_FIELDS) | set(_STRUCTURED)
    missing = []
    for family, expectations in _V2.items():
        for kind in _KINDS:
            fmt = m.data_type("sample." + kind)
            for sep, row in zip(_SEPARATORS, expectations, strict=True):
                for value, minimum in zip(_VALUES, row, strict=True):
                    raw = _sample(kind, family, sep, value.format(_FAKE))
                    branch = files._compare("", raw, fmt) if kind == "diff" else m.veil(raw, fmt=fmt)[0]
                    seen, holes = m._shield(raw, m._CODE, fmt=fmt)
                    if kind == "diff":
                        lines = m._lines(raw, seen, holes)
                        diff = f"@@ -0,0 +1,{len(lines)} @@\n+" + raw.replace("\n", "\n+")
                        seen = m._patched("diff\n" + diff, m._CODE, [], lines)[0]
                    if minimum != "-" and _FAKE in branch or minimum == "A" and _FAKE in seen:
                        missing.append((family, kind, sep, value))
    for kind, raw in _VISIBLE.items():
        assert m.veil(raw, fmt=m.data_type("sample." + kind))[0] == raw
    assert not missing, (len(missing), sorted({(f, k) for f, k, _, _ in missing}))
