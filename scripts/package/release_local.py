"""소스 버전과 변경 기록, 앱 또는 게시용 ZIP의 출처를 대조한다."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import zipfile
import zlib

import release_rules


class CheckError(ValueError):
    """입력값을 노출하지 않고 사용자에게 알릴 수 있는 실패 사유."""


def valid_version(value: str) -> bool:
    return (isinstance(value, str) and len(value) <= 64
            and re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value) is not None)


def source_version(source: Path) -> str:
    try:
        version = (source / "VERSION").read_text(encoding="utf-8").removesuffix("\n")
    except (OSError, UnicodeError) as error:
        raise CheckError("소스 VERSION을 읽을 수 없다") from error
    if not valid_version(version):
        raise CheckError("VERSION에는 X.Y.Z 한 줄이 필요하다")
    return version


def changelog_sections(text: str) -> dict[str, str]:
    sections = {}
    headings = list(re.finditer(r"^##(?:[ \t].*)?$", text, re.MULTILINE))
    for i, heading in enumerate(headings):
        match = re.fullmatch(r"## \[(.+)\]", heading.group())
        if not match or (match[1] != "Unreleased" and not valid_version(match[1])):
            raise CheckError("CHANGELOG.md 버전 제목 형식이 올바르지 않다")
        key = match[1]
        if key in sections:
            raise CheckError("CHANGELOG.md 버전 제목이 중복됐다")
        end = headings[i + 1].start() if i + 1 < len(headings) else len(text)
        sections[key] = text[heading.end() + 1:end]
    return sections


def has_notes(body: str) -> bool:
    body = re.sub(r"<!--.*?-->", "", body, flags=re.DOTALL)
    return any(line.strip(" \t-*+") and not line.lstrip().startswith("#")
               for line in body.splitlines())


def _git(source: Path, *args: str) -> str:
    try:
        return subprocess.run(["git", "-C", source, *args], check=True, timeout=15,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              text=True).stdout.strip()
    except subprocess.SubprocessError as error:
        raise CheckError("소스 Git 기록을 확인할 수 없다") from error


def resolve_commit(source: Path, value: str) -> str:
    # 같은 이름의 태그나 브랜치가 짧은 해시 대신 선택되지 않게 객체만 조회한다.
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{4,40}", value):
        raise CheckError("커밋 해시가 올바르지 않다")
    matches = _git(source, "rev-parse", "--disambiguate=" + value).splitlines()
    if len(matches) != 1 or _git(source, "cat-file", "-t", matches[0]) != "commit":
        raise CheckError("소스에서 커밋을 하나로 확인할 수 없다")
    return matches[0]


def _metadata(raw: bytes, source: Path, version: str, *, app: bool) -> dict:
    try:
        info = plistlib.loads(raw)
    except Exception as error:
        # plistlib는 XML·바이너리 형식에 따라 서로 다른 파서 예외를 낸다.
        raise CheckError("Info.plist를 읽을 수 없다") from error
    if not isinstance(info, dict) or info.get("CFBundleShortVersionString") != version:
        raise CheckError("Info.plist 버전이 VERSION과 다르다")
    build = info.get("CFBundleVersion")
    if not (app and build == release_rules.DEV_BUILD):
        problem = release_rules.build_problem(build)
        if problem:
            raise CheckError(problem)
    commit = info.get("HejoBuildCommit")
    if app and commit == "" and not (source / ".git").exists():
        # build-app.sh는 Git 정보 없는 개발 사본에 빈 커밋을 기록한다.
        return {}
    if not (source / ".git").exists():
        raise CheckError("소스 루트에 Git 기록이 없다")
    full = resolve_commit(source, commit)
    if full != _git(source, "rev-parse", "--verify", "HEAD"):
        raise CheckError("앱 커밋이 소스 HEAD와 다르다")
    return {"version": version, "build": build, "commit": full}


def _zip_metadata(path: Path, source: Path, version: str) -> dict:
    with path.open("rb") as stream:
        try:
            with zipfile.ZipFile(stream) as archive:
                name = "HEJO.app/Contents/Info.plist"
                if archive.namelist().count(name) != 1:
                    raise CheckError("ZIP에 HEJO.app/Contents/Info.plist가 하나만 있어야 한다")
                raw = archive.read(name)
        except (zipfile.BadZipFile, RuntimeError, EOFError, zlib.error) as error:
            raise CheckError("ZIP을 읽을 수 없다") from error
        result = _metadata(raw, source, version, app=False)
        stream.seek(0)
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        return dict(result, size=stream.tell(), sha256=digest.hexdigest())


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="release_check.py check", allow_abbrev=False)
    parser.add_argument("--source", type=Path, required=True)
    artifact = parser.add_mutually_exclusive_group()
    artifact.add_argument("--app", type=Path)
    artifact.add_argument("--zip", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv[1:])
    if args.json and not args.zip:
        parser.error("--json에는 --zip이 필요하다")
    try:
        version = source_version(args.source)
        if os.environ.get("HEJO_VERSION", version) != version:
            raise CheckError("HEJO_VERSION이 VERSION과 다르다")
        try:
            text = (args.source / "CHANGELOG.md").read_text(encoding="utf-8")
        except (OSError, UnicodeError) as error:
            raise CheckError("소스 CHANGELOG.md를 읽을 수 없다") from error
        sections = changelog_sections(text)
        if not has_notes(sections.get(version, "")):
            raise CheckError("CHANGELOG.md에 현재 버전의 변경 기록이 없다")
        if args.app:
            raw = (args.app / "Contents/Info.plist").read_bytes()
            _metadata(raw, args.source, version, app=True)
        if args.zip:
            result = _zip_metadata(args.zip, args.source, version)
        print(json.dumps(result) if args.json else version)
        return 0
    except CheckError as error:
        print(f"릴리스 검사 실패: {error}", file=sys.stderr)
        return 1
