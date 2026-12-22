"""공개 상태 대조. 직접 실행한 publish 명령만 운영자 확인 후 게시한다."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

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


def local_record(source, archive):
    checker = Path(__file__).with_name("release_check.py")
    return parse_json(run([sys.executable, "-I", checker, "check", "--source", source,
                           "--zip", archive, "--json"], "소스와 ZIP 검사 실패"))


def check_github(source, archive):
    local = local_record(source, archive)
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


def confirm(target, repo, info):
    require(sys.stdin.isatty(), "운영자 터미널에서만 게시할 수 있습니다.")
    tag = "v" + info["version"]
    print(f"{target}  github.com/{repo}  {tag}  빌드 {info['build']}")
    print(f"커밋 {info['commit']}\nSHA256 {info['sha256']}")
    action = "태그와 GitHub 정식 릴리스 공개" if target == "github" else "서버의 현재 게시본 교체"
    answer = input(f"{action} 승인 시 {target} {tag} 입력 > ")
    require(answer == f"{target} {tag}", "게시 승인을 받지 못했습니다.")


def check_signature(archive):
    unpack = archive.parent / "unpacked"
    unpack.mkdir()
    app = unpack / "HEJO.app"
    run(["/usr/bin/ditto", "-x", "-k", archive, unpack], "서명 확인용 압축 해제 실패")
    require(app.is_dir() and not app.is_symlink(), "앱 디렉터리 오류")
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], "앱 서명 검증 실패")
    result = subprocess.run(["/usr/bin/codesign", "-d", "--verbose=2", app],
                            capture_output=True, timeout=30)
    require(result.returncode == 0 and b"Authority=" in result.stderr
            and b"Signature=adhoc" not in result.stderr, "고정 인증서 서명이 필요합니다.")


def publish(root, target, archive, server):
    from release_observation import observe

    expected = {"github": "await_release", "server": "await_server"}[target]
    repo = github_path(root).removeprefix("repos/")
    require(not git(root, "status", "--porcelain"), "깨끗한 릴리스 커밋에서 게시하세요.")
    with tempfile.TemporaryDirectory() as tmp:
        # 승인 대상과 전송 대상이 달라지지 않도록 같은 사본을 검사하고 보낸다.
        staged = Path(tmp) / "original.zip"
        shutil.copyfile(archive, staged)
        info = local_record(root, staged)
        version = info["version"]
        tag = "v" + version
        receipt = root / git(root, "rev-parse", "--git-path", "hejo-release-auto.json")
        if receipt.is_file():
            saved = parse_json(receipt.read_bytes())
            require(isinstance(saved, dict), "준비 기록 형식 오류")
            if saved.get("version") == version:
                require(saved.get("commit") == info["commit"] and saved.get("sha256") == info["sha256"],
                        "자동 준비한 커밋 또는 ZIP과 다릅니다.")
        require(git(root, "log", "-1", "--format=%s").split()[:3] == ["release:", "HEJO", version],
                "릴리스 커밋 제목을 확인하세요.")
        original = staged.rename(Path(tmp) / archive_name(version, info["build"]))
        require(observe(root, original, server) == expected, "게시 순서 또는 기존 게시물을 확인하세요.")
        if target == "github":
            check_signature(original)
        confirm(target, repo, info)
        require(not git(root, "status", "--porcelain") and github_path(root) == "repos/" + repo
                and observe(root, original, server) == expected,
                "승인 중 게시 상태가 바뀌었습니다.")
        with original.open("rb") as stream:
            digest = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        require(digest.hexdigest() == info["sha256"], "승인 대상 ZIP이 변경되었습니다.")
        if target == "github":
            notes = changelog_sections(git(root, "show", info["commit"] + ":CHANGELOG.md"))[version]
            command = ["gh", "release", "create", tag, original, "--repo", "github.com/" + repo,
                       "--target", info["commit"], "--title", "HEJO " + version, "--notes-file", "-"]
            refs = tags("repos/" + repo)
            require(not any(number(v) > number(version) for v in refs), "더 높은 공개 번호가 있습니다.")
            if version in refs:
                require(tag_commit("repos/" + repo, refs[version]) == info["commit"], "태그 대상 불일치")
                command.append("--verify-tag")
            subprocess.run(command, cwd=root, input=notes, text=True, check=True)
            check_github(root, original)
            print("GitHub 원본 대조 완료. 서버 게시는 별도 승인이 필요합니다.")
        else:
            subprocess.run(["bash", Path(__file__).with_name("publish-app.sh"), "--zip", original,
                            "--source", root], cwd=root, check=True)
            print("서버 게시 명령 성공. 최신 AppRelease 응답으로 대조하세요.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(prog="release.sh publish", allow_abbrev=False)
    parser.add_argument("target", choices=("github", "server"))
    parser.add_argument("--zip", type=Path, required=True)
    parser.add_argument("--server", type=Path)
    args = parser.parse_args()
    try:
        publish(Path(__file__).resolve().parents[2], args.target, args.zip, args.server)
    except CheckError as error:
        sys.exit(str(error))
    except (EOFError, OSError, ValueError, KeyError, subprocess.SubprocessError):
        sys.exit("게시 또는 검증 중단. 재시도 전에 auto --resume으로 실제 상태를 확인하세요.")
