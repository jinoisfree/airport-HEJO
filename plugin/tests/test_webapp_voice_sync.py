"""웹앱의 음성 코드 사본(`scripts/webapp/sync_voice.py`)이 맥 원본과 어긋나거나 빠지면 실패한다."""

from __future__ import annotations

import html
import importlib.util
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "webapp" / "sync_voice.py"
SOURCE = ROOT / "apps" / "macos" / "HejoApp" / "Sources" / "HejoApp" / "Resources" / "Voice"
TARGET = ROOT / "plugin" / "dashboard" / "webapp" / "js" / "voice"

spec = importlib.util.spec_from_file_location("sync_voice", SCRIPT)
sync_voice = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync_voice)


@pytest.fixture
def folders(tmp_path) -> tuple[Path, Path]:
    source, target = tmp_path / "source", tmp_path / "target"
    shutil.copytree(SOURCE, source)
    sync_voice.sync(source, target)
    assert sync_voice.problems(source, target) == []
    return source, target


def names(folder: Path, pattern: str = "**/*") -> set[str]:
    return {p.relative_to(folder).as_posix() for p in folder.glob(pattern) if p.is_file() and not p.name.startswith(".")}


def test_the_copies_match_the_mac_originals():
    done = subprocess.run([sys.executable, "-I", str(SCRIPT), "--check"], capture_output=True, text=True, timeout=30)
    assert done.returncode == 0, done.stdout + done.stderr


def test_no_original_is_left_out():
    """옮기지 않는 것은 맥의 숨은 웹 보기에만 맞는 두 파일뿐이다."""
    expected = (names(SOURCE) - {"bridge.js", "call.html", "hermes/NOTICE.txt"}) | {"hermes/NOTICE.html"}
    assert len(expected) > 20
    assert names(TARGET, "hermes/**/*") | names(TARGET, "shim/**/*") | {"controller.js", "korean.js"} == expected


def test_only_comment_lines_differ():
    seen = 0
    for name in names(SOURCE, "**/*.js") - {"bridge.js"}:
        original = (SOURCE / name).read_text(encoding="utf-8").split("\n")
        copy = (TARGET / name).read_text(encoding="utf-8").split("\n")
        assert len(original) == len(copy), name
        for number, (before, after) in enumerate(zip(original, copy), 1):
            if before != after:
                seen += 1
                assert before.strip().startswith(("//", "/*", "* ")), f"{name}:{number}"
    assert seen > 0


def test_the_notice_keeps_the_whole_text():
    original = (SOURCE / "hermes" / "NOTICE.txt").read_text(encoding="utf-8")
    copy = html.unescape((TARGET / "hermes" / "NOTICE.html").read_text(encoding="utf-8"))
    assert "Copyright (c) 2025 Nous Research" in copy and "MIT License" in copy
    assert original.replace("https:" + "//", "") in copy


def test_a_changed_missing_or_extra_copy_is_found(folders):
    source, target = folders
    controller = target / "controller.js"
    lines = controller.read_text(encoding="utf-8").split("\n")
    lines[99] += " "
    controller.write_text("\n".join(lines), encoding="utf-8")
    (target / "shim" / "client.js").unlink()
    (target / "hermes" / "extra.js").write_text("export {}\n", encoding="utf-8")
    (target / "engine.js").write_text("// 웹앱이 직접 쓴 모듈\n", encoding="utf-8")
    assert sync_voice.problems(source, target) == [
        "controller.js:100: 원본과 다르다", "shim/client.js: 사본이 없다", "hermes/extra.js: 원본에 없는 파일이다"]
    sync_voice.sync(source, target)
    assert sync_voice.problems(source, target) == []
    assert (target / "engine.js").is_file()


def test_a_changed_or_new_original_is_found(folders):
    source, target = folders
    with (source / "korean.js").open("a", encoding="utf-8") as file:
        file.write("export const added = 1\n")
    (source / "hermes" / "new.js").write_text("export {}\n", encoding="utf-8")
    found = sync_voice.problems(source, target)
    assert len(found) == 2 and found[0] == "hermes/new.js: 사본이 없다" and found[1].startswith("korean.js:")


@pytest.mark.parametrize("line", [
    'const address = "https:' + '//example.com"', "const socket = new WebSocket(address)", "/* 주석 */ open(WebSocket)",
    "run() // WebSocket",
])
def test_a_blocked_word_in_code_is_never_rewritten(folders, line):
    source, target = folders
    with (source / "korean.js").open("a", encoding="utf-8") as file:
        file.write(line + "\n")
    before = (target / "korean.js").read_bytes()
    with pytest.raises(sync_voice.CannotCopy, match=r"korean\.js:\d+"):
        sync_voice.sync(source, target)
    assert (target / "korean.js").read_bytes() == before


def test_an_unknown_kind_of_original_stops_the_copy(folders):
    source, target = folders
    (source / "sound.wav").write_bytes(b"\0")
    with pytest.raises(sync_voice.CannotCopy, match=r"sound\.wav"):
        sync_voice.problems(source, target)
