"""릴리스 후보 조회, 로컬 준비와 중단된 준비 재개. 외부에는 쓰지 않는다."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_candidate import candidate, prepare_candidate
from release_local import CheckError, source_version
from release_observation import observe
from release_remote import git, local_record, parse_json, require

FILES = ["VERSION", "CHANGELOG.md"]


def save(path, state):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode="w") as stream:
        json.dump(state, stream)
    os.replace(stream.name, path)


def signing_identity():
    require(os.getenv("HEJO_SIGNING_IDENTITY", "").strip() not in ("", "-"),
            "고정 서명 인증서 HEJO_SIGNING_IDENTITY를 설정하세요.")


def clean(root):
    require(not git(root, "status", "--porcelain", "--untracked-files=normal"),
            "작업 트리와 인덱스가 깨끗해야 합니다.")
    return git(root, "rev-parse", "HEAD")


def prepare(root, args, path):
    signing_identity()
    head = clean(root)
    require(not git(root, "log", "-1", "--format=%s").startswith("release: HEJO "),
            "이미 릴리스 커밋입니다. --resume으로 재개하세요.")
    version = candidate(root, args.version, args.server)
    require(clean(root) == head, "후보 조회 중 HEAD 변경")
    prepare_candidate(root, version, args.server)
    state = {"version": version, "base": head, "files": git(root, "hash-object", *FILES)}
    save(path, state)
    return state


def commit_prepared(root, state, path):
    signing_identity()
    version = state["version"]

    def unchanged():
        require(git(root, "rev-parse", "HEAD") == state["base"]
                and git(root, "hash-object", *FILES) == state["files"]
                and git(root, "status", "--porcelain", "--untracked-files=normal").splitlines()
                == [" M CHANGELOG.md", " M VERSION"],
                "준비 이후 HEAD, 인덱스 또는 작업 파일 변경")

    unchanged()
    for command in (["bash", "scripts/check-private.sh"],
                    ["bash", "scripts/check-private.sh", "--self-test"],
                    [sys.executable, "-I", "scripts/check-examples.py"]):
        subprocess.run(command, cwd=root, check=True)
    unchanged()
    subprocess.run(["git", "commit", "--only", "-m", f"release: HEJO {version}", "--", *FILES],
                   cwd=root, check=True)
    state = {"commit": git(root, "rev-parse", "HEAD"), "version": version}
    save(path, state)
    return state


def package(root):
    signing_identity()
    output = subprocess.check_output(["bash", "scripts/release.sh", "package"], cwd=root, text=True)
    paths = [line.removeprefix("완료: ") for line in output.splitlines()
             if line.startswith("완료: ") and line.endswith(".zip")]
    require(len(paths) == 1, "생성한 ZIP 경로를 확인할 수 없습니다.")
    return Path(paths[0])


def load(path):
    require(path.is_file(), "재개할 로컬 준비 기록이 없습니다.")
    state = parse_json(path.read_bytes())
    require(isinstance(state, dict) and set(state) in (
        {"version", "base", "files"}, {"version", "commit"}, {"version", "commit", "archive", "sha256"})
        and all(isinstance(value, str) for value in state.values()), "준비 기록 오류")
    return state


def progress(root, args, path):
    state = prepare(root, args, path) if args.prepare else load(path)
    version = state["version"]
    require(source_version(root) == version and args.version in (None, version),
            "버전이 준비 기록과 다릅니다.")
    if "base" in state:
        state = commit_prepared(root, state, path)
    commit = state["commit"]
    require(clean(root) == commit
            and git(root, "log", "-1", "--format=%s") == f"release: HEJO {version}",
            "현재 HEAD 또는 버전이 준비 기록과 다릅니다.")
    print(f"HEJO {version}\n커밋 {commit}", flush=True)
    archive = Path(state["archive"]) if "archive" in state else package(root)
    require(archive.resolve().parent.parent == root / "dist"
            and archive.parent.name.startswith(f"release-{version}.")
            and archive.is_file() and not archive.is_symlink(), "원본 ZIP 경로 오류")
    digest = local_record(root, archive)["sha256"]
    if "archive" not in state:
        state.update(archive=str(archive), sha256=digest)
        save(path, state)
    require(state["sha256"] == digest, "준비한 ZIP의 SHA256이 달라졌습니다.")
    print(f"ZIP {archive}\nSHA256 {digest}", flush=True)
    subprocess.run(["bash", "scripts/check-private.sh", "--history"], cwd=root, check=True)
    stage = observe(root, archive, args.server)
    require(clean(root) == commit, "대조 중 HEAD 변경")
    labels = {"await_push": "푸시 승인 대기", "await_release": "GitHub 태그·릴리스 승인 대기",
              "await_server": "서버 게시 승인 또는 최신 응답 대기", "verified": "게시 대조 완료"}
    print(stage, labels[stage])


def main(root, argv):
    root = root.resolve()
    parser = argparse.ArgumentParser(prog="release.sh auto", allow_abbrev=False)
    parser.add_argument("--version")
    parser.add_argument("--server", type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--prepare", action="store_true")
    modes.add_argument("--resume", action="store_true")
    args = parser.parse_args(argv)
    if args.server is None:
        print("서버 AppRelease 미확인")
    path = root / git(root, "rev-parse", "--git-path", "hejo-release-auto.json")
    if not (args.prepare or args.resume):
        if path.is_file():
            state = load(path)
            if git(root, "rev-parse", "HEAD") == state.get("commit", state.get("base")):
                print(f"HEJO {state['version']} 준비 기록이 있습니다. --resume으로 재개하세요.")
                return
        print("릴리스 후보", candidate(root, args.version, args.server))
        return
    with path.with_suffix(".lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise CheckError("다른 릴리스 준비가 진행 중입니다.") from None
        progress(root, args, path)


if __name__ == "__main__":
    try:
        main(Path(__file__).resolve().parents[2], sys.argv[1:])
    except CheckError as error:
        sys.exit(f"릴리스 자동화 중단: {error}")
    except (OSError, ValueError, subprocess.SubprocessError):
        sys.exit("릴리스 자동화 중단. 로컬 변경과 준비 기록, 검사 결과를 확인하세요.")
