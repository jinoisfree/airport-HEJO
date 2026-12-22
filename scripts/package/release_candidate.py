"""자동 준비에 쓸 버전을 결정하고 커밋된 미출시 기록을 승격한다."""
from __future__ import annotations

from collections import Counter
from pathlib import Path
import re
import subprocess
import sys

from prepare_release import clean_head, prepare, replace_pair
from release_local import CheckError, changelog_sections, has_notes, valid_version
from release_remote import floor, git, number, require, run, server_record


def _check_version(version: str, minimum: str) -> None:
    require(valid_version(version), "버전은 X.Y.Z 형식이어야 합니다.")
    require(number(version) > number(minimum), f"{minimum}보다 높은 버전을 지정하세요.")


def candidate(root: Path, requested: str | None, server: Path | None) -> str:
    try:
        minimum = floor(root)
        if server is not None:
            minimum = max(minimum, server_record(server)["version"], key=number)
    except (OSError, UnicodeError):
        raise CheckError("버전 하한 또는 서버 응답을 읽을 수 없습니다.") from None
    if requested is None:
        major, minor, patch = number(minimum)
        requested = f"{major}.{minor}.{patch + 1}"
    _check_version(requested, minimum)
    return requested


def _summary(root: Path, head: str) -> str:
    # 주 이력에서 경계를 정한 뒤 그 이후 병합된 갈래까지 센다.
    history = git(root, "log", "--first-parent", "--decorate=full", "--decorate-refs=refs/tags/v*",
                  "--format=%H%x00%D%x00%s", head)
    for row in history.split("\n"):
        commit, decorations, title = row.split("\0", 2)
        release = re.match(r"release: HEJO (\S+)", title)
        tags = re.findall(r"tag: refs/tags/v([^, ]+)", decorations)
        if (release and valid_version(release[1])) or any(map(valid_version, tags)):
            break
    else:
        raise CheckError("기록을 집계할 이전 릴리스 커밋이나 태그가 없습니다.")
    # 커밋 제목에는 공개할 수 없는 내용이 있을 수 있어 종류별 건수만 사용한다.
    titles = git(root, "log", "--no-merges", "--format=%s", f"{commit}..{head}")
    counts = Counter(re.findall(r"^(feat|fix)(?:\([^()\n]+\))?!?:[ \t]+\S", titles, re.MULTILINE))
    require(counts, "미출시 기록과 이전 릴리스 이후의 feat 또는 fix 제목이 없습니다.")
    return "\n".join(f"- {label} {counts[key]}건" for key, label in
                     (("feat", "기능 추가"), ("fix", "오류 수정")) if counts[key])


def prepare_candidate(root: Path, version: str, server: Path | None) -> None:
    try:
        head = clean_head(root)
        text = (root / "CHANGELOG.md").read_bytes().decode("utf-8")
        sections = changelog_sections(text)
        require("Unreleased" in sections, "미출시 제목이 없습니다.")
        if has_notes(sections["Unreleased"]):
            # prepare에서 소스·원격 하한을 다시 확인하므로 서버만 별도로 비교한다.
            if server is not None:
                _check_version(version, server_record(server)["version"])
            prepare(root, version)
            return
        require(version is not None, "준비할 버전이 없습니다.")
        candidate(root, version, server)
        checker = Path(__file__).with_name("release_check.py")
        run([sys.executable, "-I", checker, "check", "--source", root], "소스 버전 검사 실패")
        notes = _summary(root, head)
        updated = re.sub(r"^## \[Unreleased\]$", f"## [Unreleased]\n\n## [{version}]\n\n{notes}\n",
                         text, count=1, flags=re.MULTILINE)
        require(clean_head(root) == head, "준비 중 HEAD가 변경되었습니다.")
        replace_pair(root, version, updated)
    except (OSError, UnicodeError, subprocess.SubprocessError):
        raise CheckError("버전과 변경 기록, 두 파일의 커밋 상태를 확인하세요.") from None
