"""재개와 게시 직전에 동일한 원격 증거를 읽어 다음 단계를 판정한다."""
from __future__ import annotations

from pathlib import Path

from release_local import CheckError, resolve_commit
from release_remote import (check_github, get, git, github_path, local_record, number, require,
                            server_record, sha, tag_commit, tags)


def listed(repo, tag):
    # 단일 릴리스 조회 실패는 부재의 증거가 아니다. 목록 끝까지 확인한다.
    seen = set()
    page = 1
    while True:
        rows = get(repo, f"releases?per_page=100&page={page}")
        require(isinstance(rows, list) and len(rows) <= 100, "GitHub 릴리스 목록 오류")
        for row in rows:
            name = row.get("tag_name") if isinstance(row, dict) else None
            require(isinstance(name, str) and name and name not in seen, "릴리스 태그 누락 또는 중복")
            seen.add(name)
        if len(rows) < 100:
            return tag in seen
        page += 1


def observe(root: Path, archive: Path, server: Path | None) -> str:
    local = local_record(root, archive)
    version = local["version"]
    verified = False
    if server is not None:
        try:
            data = server_record(server)
        except OSError:
            raise CheckError("서버 응답 파일 읽기 실패") from None
        require(number(data["version"]) <= number(version)
                and int(data["build"]) <= int(local["build"]), "더 최신 서버 게시물이 있습니다.")
        if int(data["build"]) == int(local["build"]):
            data["commit"] = resolve_commit(root, data["commit"])
            require(data == local, "같은 빌드의 서버 AppRelease 불일치")
            verified = True

    repo = github_path(root)
    main = sha(get(repo, "commits/main"))
    require(git(root, "rev-parse", "--is-shallow-repository") == "false", "전체 Git 이력이 필요합니다.")
    base = git(root, "merge-base", local["commit"], main)
    refs = tags(repo)
    require(all(number(v) <= number(version) for v in refs), "더 높은 공개 번호가 있습니다.")
    if version in refs:
        require(tag_commit(repo, refs[version]) == local["commit"], "태그 대상 불일치")
    if base != local["commit"]:
        return "await_push"
    if not listed(repo, "v" + version):
        return "await_release"
    require(version in refs, "릴리스의 공개 태그 누락")
    require(check_github(root, archive) == local, "대조 중 소스 또는 ZIP 변경")
    return "verified" if verified else "await_server"
