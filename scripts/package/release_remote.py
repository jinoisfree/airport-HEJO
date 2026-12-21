"""소스와 공개 릴리스, 제공받은 AppRelease를 읽기 전용으로 대조한다."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

from release_local import CheckError, changelog_sections, resolve_commit, source_version, valid_version
from release_rules import archive_name


def require(ok, reason):
    if not ok:
        raise CheckError(reason)


def run(command, reason):
    try:
        return subprocess.check_output(command, stderr=subprocess.DEVNULL,
                                       stdin=subprocess.DEVNULL, timeout=30).decode().rstrip("\n")
    except (OSError, subprocess.SubprocessError, UnicodeError):
        raise CheckError(reason) from None


def git(source, *args):
    return run(["git", "-C", source, *args], "소스 Git 이력 확인 실패")


def unique_keys(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs), "JSON 키 중복")
    return obj


def invalid_constant(_):
    # json.loads는 기본값으로 JSON에 없는 NaN·Infinity도 받는다.
    raise ValueError


def parse_json(data):
    try:
        return json.loads(data, object_pairs_hook=unique_keys, parse_constant=invalid_constant)
    except (ValueError, RecursionError):
        raise CheckError("JSON 응답 형식 오류") from None


def github_path(source):
    url = git(source, "remote", "get-url", "origin")
    match = re.fullmatch(
        r"(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)"
        r"([A-Za-z0-9-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?", url)
    require(match and match[2] not in (".", "..", ".git"), "GitHub origin 주소 오류")
    return f"repos/{match[1]}/{match[2]}"


def get(repo, path):
    return parse_json(run(["gh", "api", "--hostname", "github.com", "--method", "GET",
                           f"{repo}/{path}"], "GitHub 조회 실패. gh 인증과 연결을 확인하세요."))


def sha(obj):
    require(isinstance(obj, dict) and isinstance(obj.get("sha"), str)
            and re.fullmatch("[0-9a-f]{40}", obj["sha"]), "GitHub SHA 형식 오류")
    return obj["sha"]


def tags(repo):
    refs = get(repo, "git/matching-refs/tags/v")
    require(isinstance(refs, list), "GitHub 태그 목록 오류")
    result = {}
    for item in refs:
        require(isinstance(item, dict) and isinstance(item.get("ref"), str)
                and item["ref"].startswith("refs/tags/v"), "GitHub 태그 참조 오류")
        version = item["ref"][len("refs/tags/v"):]
        if valid_version(version):
            obj = item.get("object")
            sha(obj)
            require(version not in result and obj.get("type") in ("commit", "tag"),
                    "GitHub 태그 중복 또는 대상 오류")
            result[version] = obj
    return result


def tag_commit(repo, obj):
    seen = set()
    while True:
        oid = sha(obj)
        if obj.get("type") == "commit":
            return oid
        require(obj.get("type") == "tag" and oid not in seen, "태그 대상 오류 또는 순환")
        seen.add(oid)
        tag = get(repo, f"git/tags/{oid}")
        require(isinstance(tag, dict), "주석 태그 형식 오류")
        obj = tag.get("object")


def release(repo, path):
    data = get(repo, "releases/" + path)
    require(isinstance(data, dict) and data.get("draft") is False and data.get("prerelease") is False
            and isinstance(data.get("tag_name"), str) and data["tag_name"].startswith("v")
            and valid_version(data["tag_name"][1:]) and isinstance(data.get("assets"), list),
            "GitHub 정식 릴리스 확인 실패")
    return data


def check_github(source, archive):
    checker = Path(__file__).with_name("release_check.py")
    local = parse_json(run([sys.executable, "-I", checker, "check", "--source", source,
                            "--zip", archive, "--json"], "소스와 ZIP 검사 실패"))
    repo = github_path(source)
    version = local["version"]
    obj = tags(repo).get(version)
    require(obj and tag_commit(repo, obj) == local["commit"], "공개 태그 누락 또는 커밋 불일치")
    data = release(repo, "tags/v" + version)
    require(data["tag_name"] == "v" + version, "릴리스 태그 불일치")
    name = archive_name(version, local["build"])
    assets = data["assets"]
    require(all(isinstance(a, dict) and isinstance(a.get("name"), str) for a in assets),
            "릴리스 자산 형식 오류")
    matches = [a for a in assets if a["name"] == name]
    require(len(matches) == 1, "릴리스 ZIP 누락 또는 중복")
    asset = matches[0]
    require(asset.get("state") == "uploaded" and type(asset.get("size")) is int
            and asset["size"] == local["size"] and asset.get("digest") == "sha256:" + local["sha256"],
            "릴리스 ZIP 상태·크기·SHA256 확인 실패")
    return local


def server_record(path):
    require(path is not None, "서버 응답 미제공")
    data = parse_json(path.read_bytes())
    require(isinstance(data, dict) and set(data) == {"version", "commit", "build", "size", "sha256"}
            and isinstance(data["version"], str) and valid_version(data["version"])
            and isinstance(data["build"], str) and re.fullmatch("[0-9]{1,12}", data["build"])
            and isinstance(data["commit"], str) and re.fullmatch("[0-9a-f]{0,40}", data["commit"])
            and type(data["size"]) is int and 1 <= data["size"] <= 209715200
            and isinstance(data["sha256"], str) and re.fullmatch("[0-9a-f]{64}", data["sha256"]),
            "서버 AppRelease 형식 오류")
    return data


def number(version):
    return tuple(map(int, version.split(".")))


def title_versions(source, *refs):
    for subject in git(source, "log", *refs, "--format=%s").splitlines():
        match = re.match(r"release: HEJO (\S+)", subject)
        if match and valid_version(match[1]):
            yield match[1]


def floor(source):
    require(git(source, "rev-parse", "--is-shallow-repository") == "false", "얕은 저장소는 준비 불가")
    repo = github_path(source)
    main = sha(get(repo, "commits/main"))
    git(source, "merge-base", "--is-ancestor", main, "HEAD")
    sections = changelog_sections((source / "CHANGELOG.md").read_text(encoding="utf-8"))
    versions = {source_version(source), *tags(repo)}
    versions.update(v for v in sections if valid_version(v))
    versions.update(t[1:] for t in git(source, "tag", "--list", "v*").splitlines() if valid_version(t[1:]))
    versions.update(title_versions(source, "--all", "HEAD"))
    return max(versions, key=number)


def status(source, server):
    def show(label, read):
        try:
            value = read()
        except (OSError, ValueError):
            value = "미확인"
        print(f"{label}  {value}")

    def highest_tag():
        repo = github_path(source)
        refs = tags(repo)
        if not refs:
            return "없음"
        version = max(refs, key=number)
        return f"v{version} {tag_commit(repo, refs[version])}"

    def server_status():
        data = server_record(server)
        return f"{data['version']} build {data['build']} commit {data['commit'] or '미확인'}"

    show("소스 VERSION", lambda: source_version(source))
    show("HEAD", lambda: git(source, "rev-parse", "--verify", "HEAD"))
    show("HEAD 이력의 release 제목 최고 번호 (게시 여부 별도)",
         lambda: max(title_versions(source, "HEAD"), key=number, default="없음"))
    show("원격 main", lambda: sha(get(github_path(source), "commits/main")))
    show("GitHub 최고 버전 태그", highest_tag)
    show("GitHub 최신 정식 릴리스", lambda: release(github_path(source), "latest")["tag_name"])
    show("서버 AppRelease", server_status)


def main(argv):
    parser = argparse.ArgumentParser(allow_abbrev=False)
    commands = parser.add_subparsers(dest="action", required=True)
    for name in ("status", "floor", "github", "verify"):
        cmd = commands.add_parser(name, allow_abbrev=False)
        cmd.add_argument("--source", type=Path, required=True)
        if name in ("github", "verify"):
            cmd.add_argument("--zip", type=Path, required=True)
        if name in ("status", "verify"):
            cmd.add_argument("--server", type=Path, required=name == "verify")
    args = parser.parse_args(argv)
    try:
        if args.action == "status":
            status(args.source, args.server)
        elif args.action == "floor":
            print(floor(args.source))
        else:
            local = check_github(args.source, args.zip)
            if args.action == "verify":
                data = server_record(args.server)
                data["commit"] = resolve_commit(args.source, data["commit"])
                require(data == local, "서버 AppRelease 불일치")
            print(json.dumps(local))
        return 0
    except CheckError as error:
        print(error, file=sys.stderr)
        return 1
