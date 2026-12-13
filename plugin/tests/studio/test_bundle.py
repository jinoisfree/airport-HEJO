"""해시로 고정된 임시 설치 사본을 게시 정책과 대조한다."""

import base64
import hashlib
import json

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio.bundle import read_bundle


SKILL = dict(kind="skill", name="demo", version="1.0.0", description="demo",
             features=[], dependencies=[], service="", scopes=[])
TOOL = dict(SKILL, kind="tool")


def _install(home, metadata, files, *, encoded=None):
    directory = home / "Artifacts"
    directory.mkdir(mode=0o700)
    entries = {key: base64.b64encode(value).decode() for key, value in files.items()}
    entries.update(encoded or {})
    data = json.dumps(entries, sort_keys=True, separators=(",", ":")).encode()
    digest = hashlib.sha256(data).hexdigest()
    path = directory / digest
    path.write_bytes(data)
    path.chmod(0o400)
    return directory, dict(metadata, sha256=digest, commit="a" * 40)


@pytest.mark.parametrize("metadata,content", [
    (SKILL, {"SKILL.md": "안내".encode(), "docs/intro.md": b"intro"}),
    (TOOL, {"src/demo/main.py": b"raise RuntimeError()", "tests/fake/example.js": b""}),
])
def test_bundle_returns_unchanged_bytes_without_running(hermes_home, metadata, content):
    files = {"manifest.json": json.dumps(metadata).encode(), **content}
    directory, manifest = _install(hermes_home, metadata, files)
    assert read_bundle(directory, manifest) == files
    (directory / manifest["sha256"]).unlink()
    with pytest.raises(ApiError) as error:
        read_bundle(directory, manifest)
    assert error.value.status == 503


@pytest.mark.parametrize("extra", [
    {".git/config": b""}, {"src/.git/config.py": b""}, {"../x.py": b""},
    {"src/main.py": b"", "src/Main.py": b""}, {"src/a.py": b"", "src/a.py/b.py": b""},
    {"src/data.json": b""}, {"tests/main.py": b""}, {"docs/x.md": b"\xff"},
    {"README.md": b"a\x00b"}, {"docs/x.md": b"password = withheld"},
    {"SKILL.md": " \n　".encode()}, {"manifest.json": b"{}"},
    {"manifest.json": json.dumps(dict(SKILL, scopes=["read"])).encode()},
    {"manifest.json": b'{"name":"other",' + json.dumps(SKILL).encode()[1:]},
])
def test_rejects_invalid_content_even_with_matching_hash(hermes_home, extra):
    files = {"manifest.json": json.dumps(SKILL).encode(), "SKILL.md": b"go", **extra}
    with pytest.raises(ApiError) as error:
        read_bundle(*_install(hermes_home, SKILL, files))
    assert error.value.status == 403
    assert "withheld" not in str(error.value.body())


@pytest.mark.parametrize("payload", ["Zh==", "!", ""])
def test_skill_requires_nonempty_canonical_data(hermes_home, payload):
    files = {"manifest.json": json.dumps(SKILL).encode()}
    with pytest.raises(ApiError) as error:
        read_bundle(*_install(hermes_home, SKILL, files, encoded={"SKILL.md": payload}))
    assert error.value.status == 403


def test_tool_requires_source_under_src(hermes_home):
    files = {"manifest.json": json.dumps(TOOL).encode(), "src/main.ts": b" ",
             "src/example.md": b"docs", "tests/fake/test.py": b"pass"}
    with pytest.raises(ApiError) as error:
        read_bundle(*_install(hermes_home, TOOL, files))
    assert error.value.status == 403
