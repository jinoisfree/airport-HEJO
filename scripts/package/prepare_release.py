"""이미 커밋한 미출시 기록을 새 릴리스로 옮긴다. 인덱스는 건드리지 않는다."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

PACKAGE = Path(__file__).resolve().parent
sys.path.insert(0, str(PACKAGE))
from release_local import CheckError, changelog_sections, has_notes, valid_version


def clean_head(root):
    def git(*args):
        return subprocess.check_output(["git", "-C", root, *args], stderr=subprocess.DEVNULL)

    names = ["VERSION", "CHANGELOG.md"]
    head = git("rev-parse", "HEAD").strip().decode("ascii")
    git("ls-files", "--error-unmatch", "--", *names)
    git("diff", "--cached", "--quiet", head, "--", *names)
    git("diff", "--quiet", "--", *names)
    # assume-unchanged 등으로 diff에서 빠진 변경도 덮어쓰지 않는다.
    for name in names:
        path = root / name
        if path.is_symlink() or not path.is_file() or path.read_bytes() != git("show", f"{head}:{name}"):
            raise CheckError("두 파일 모두 HEAD와 같아야 합니다.")
    return head


def replace_pair(root, version, changelog):
    with tempfile.TemporaryDirectory(dir=root) as temp:
        stage = Path(temp)
        for name, contents in (("VERSION", version + "\n"), ("CHANGELOG.md", changelog)):
            (stage / name).write_bytes(contents.encode("utf-8"))
            shutil.copymode(root / name, stage / name)
        original = stage / "original"
        os.link(root / "VERSION", original)
        os.replace(stage / "VERSION", root / "VERSION")
        try:
            os.replace(stage / "CHANGELOG.md", root / "CHANGELOG.md")
        except BaseException:
            os.replace(original, root / "VERSION")
            raise


def prepare(root, version):
    if not valid_version(version):
        raise CheckError("버전은 X.Y.Z 형식이어야 합니다.")
    head = clean_head(root)
    checker = [sys.executable, "-I", PACKAGE / "release_check.py"]
    subprocess.run([*checker, "check", "--source", root], check=True, stdout=subprocess.DEVNULL)
    text = (root / "CHANGELOG.md").read_bytes().decode("utf-8")
    if not has_notes(changelog_sections(text).get("Unreleased", "")):
        raise CheckError("미출시 변경 기록을 먼저 작성하고 커밋하세요.")

    floor = subprocess.check_output([*checker, "floor", "--source", root], text=True).strip()
    if not valid_version(floor):
        raise CheckError("버전 하한을 확인하지 못했습니다.")
    if tuple(map(int, version.split("."))) <= tuple(map(int, floor.split("."))):
        raise CheckError(f"{floor}보다 높은 버전을 지정하세요.")

    # 원격을 조회하는 동안 변경된 커밋이나 작업 중인 파일을 보호한다.
    if clean_head(root) != head:
        raise CheckError("준비 중 HEAD가 변경되었습니다.")
    updated = re.sub(r"^## \[Unreleased\]$", f"## [Unreleased]\n\n## [{version}]", text,
                     count=1, flags=re.MULTILINE)
    replace_pair(root, version, updated)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("사용법: prepare_release.py X.Y.Z")
    try:
        prepare(PACKAGE.parents[1], sys.argv[1])
    except CheckError as error:
        sys.exit(f"준비 실패: {error}")
    except (OSError, ValueError, subprocess.CalledProcessError):
        sys.exit("준비 실패. 버전과 미출시 기록, 두 파일의 커밋 상태와 원격 이력을 확인하세요.")
    print(f"VERSION과 CHANGELOG.md를 확인한 뒤 release: HEJO {sys.argv[1]} 제목으로 커밋하세요.")
