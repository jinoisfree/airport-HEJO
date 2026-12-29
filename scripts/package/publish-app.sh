#!/usr/bin/env bash
# HEJO.app 압축 파일을 서버의 현재 릴리스로 게시한다(앱 자체 갱신, 계약 6절·10절). 사용법:
#   publish-app.sh --zip <공개한 원본 ZIP> [--home <HERMES_HOME>] [--source <저장소 사본 경로>] [--force] [--allow-adhoc]
#   publish-app.sh --self-test     임시 홈과 가짜 압축 파일로 이 스크립트 자체를 시험한다(swift 빌드 없음, 서명은 임시 키체인만)
# 하는 일:
#   0. 압축 파일 안의 HEJO.app이 고정 인증서로 서명되어 있지 않으면(ad-hoc·서명 없음·서명 깨짐) 거부한다. 고정 서명으로 설치된
#      앱은 자기와 같은 인증서로 서명된 업데이트만 받으므로 그런 빌드를 게시하면 그 앱들은 받지 않는다. 개발·시험용으로 일부러
#      게시할 때만 --allow-adhoc을 준다. 서명한 인증서에 대해서는 latest.json에 아무것도 적지 않는다.
#   1. --zip으로 받은 원본을 임시 폴더에 복사해 서명 검사부터 게시까지 같은 사본을 쓴다.
#   2. 버전·빌드·커밋은 압축 파일 안의 HEJO.app/Contents/Info.plist에서 읽는다(CFBundleShortVersionString·CFBundleVersion·
#      HejoBuildCommit). 그래서 게시 기록은 언제나 압축 파일의 내용과 맞는다.
#   3. 빌드 번호는 release_rules.py의 규칙(연도 2024~2099의 실제 있는 UTC 시각 12자리)에 맞아야 하고 지금 UTC 시각 + 10분보다
#      크면 안 된다. 개발용 0도 거부한다. 클라이언트는 더 작은 빌드를 받지 않으므로 이 두 거부는 넘기는 옵션이 없다.
#   4. 같은 커밋 확인: 릴리스 폴더에 잠금을 걸거나 무엇이든 쓰기 전에, 앱과 서버 플러그인이 같은 커밋인지 본다. 앱 쪽은
#      HejoBuildCommit(짧은 해시)을 저장소(--source가 있으면 그 사본, 없으면 이 스크립트의 저장소)에서
#      git rev-parse --verify --quiet "<값>^{commit}"으로 푼 전체 해시 하나, 서버 쪽은 <HERMES_HOME>/plugins/hejo_app/.installed-commit
#      (install.sh가 적는 설치 기록, 심볼릭 링크가 아닌 일반 파일)의 첫 줄인 40자리 16진수다. 다른 커밋(plugin/ 내용이 같아도), 빈
#      커밋, 저장소에 없거나 모호한 짧은 해시, 저장소를 읽지 못함, 설치 기록 없음·링크·형식 오류는 모두 거부한다(종료 6, 사유
#      commit-mismatch·app-commit-empty·app-commit-unknown·repo-unreadable·record-missing·record-link·record-invalid).
#      install.sh는 게이트웨이까지 다시 켠 뒤에만 설치 기록을 적으므로, 끝나지 않은 설치는 record-missing으로 거부된다.
#      설치 기록이 맞으면 이어서 실행 기록 <HERMES_HOME>/hejo_app/running.json(HEJO 본체가 켜질 때 적는 "지금 도는 커밋")을 본다.
#      정확히 {"commit": 40자리 소문자 16진수 | null, "pid": 정수, "started_at": 문자열}이고 commit이 앱의 전체 해시와 글자 그대로
#      같아야 통과한다(pid 생존 여부는 보지 않는다). 없으면 running-missing, 다른 커밋·null이면 running-mismatch, 링크·일반 파일
#      아님·JSON 아님·키 모양 오류·지나치게 큼이면 running-invalid로 거부한다(종료 6, 조치는 Hermes 웹 서비스 재시작
#      bash scripts/hermes/service.sh restart 뒤 다시 게시). 둘 다 읽기만 하고 링크를 따라가지 않으며 이 단계에서 hejo_app 폴더를
#      만들지 않는다. 통과하면 "설치 기록과 지금 도는 플러그인이 모두 같은 커밋" 한 줄을 알린다. 건너뛰는 옵션·환경 변수는 없다.
#      출력에는 앱의 짧은 해시와 사유 종류만 쓴다(기록의 값·경로·pid·시각은 쓰지 않는다).
#      남는 한계: 게시를 거치지 않은 직접 빌드 앱은 이 확인을 지나지 않는다.
#      이어서 소스 HEAD와 GitHub 태그, 정식 릴리스의 압축 파일을 대조한다. 확인하지 못하면 게시하지 않는다.
#   5. <HERMES_HOME>/hejo_app/app-releases/(폴더 700, 파일 600)의 잠금 파일 .publish.lock에 배타 잠금(flock)을 걸고(기본 60초,
#      HEJO_PUBLISH_LOCK_WAIT초까지 기다림) 게시가 끝날 때까지 쥔다. 홈·hejo_app·app-releases가 심볼릭 링크이거나 지금 사용자
#      소유의 폴더가 아니면 거부한다(홈 폴더 확인은 4보다 먼저 한다).
#   6. 압축 파일을 지금 기록이 가리키지 않는 이름(HEJO-<버전>-<빌드>.zip, 같은 이름이 쓰이고 있으면 -<sha256 앞 8자>를 붙임)으로
#      두고 latest.json {version, build, commit, size, sha256, file}을 원자적 이름 바꾸기로 갈아 끼운 뒤, 폴더 바로 안의 일반 파일 중
#      그 이름 규칙에 맞는 이전 압축 파일만 지운다. 관계없는 항목은 두고 그 개수를 알린다.
#   이미 게시된 빌드가 더 크면 거부한다(--force로 덮어씀). 같은 빌드를 같은 바이트로 다시 게시하면 바꾸지 않고(서버에 둔 파일이
#   없거나 내용이 깨졌으면 새로 둔다), 다른 바이트면 거부한다(--force로 덮어씀).
# --home 기본값은 $HERMES_HOME, 없으면 $HOME/.hermes. Hermes 홈 아래 경로는 출력하지 않는다(폴더 이름 app-releases만).
# 종료 코드: 0 게시함(또는 같은 것이 이미 게시됨), 1 오류·거부(고정 서명 없음, 빌드 번호 규칙, 미래 빌드, 링크·소유자), 2 사용법,
#   3 더 새 빌드가 이미 게시됨, 4 같은 빌드가 다른 내용으로 이미 게시됨, 5 다른 게시가 잠금을 쥐고 있음,
#   6 서버 플러그인이 이 앱과 같은 커밋이 아님(조치: 설치 기록 사유면 bash scripts/hermes/install.sh <앱 커밋> → Hermes 웹 서비스
#   재시작 → 다시 게시, 실행 기록 사유(running-*)면 bash scripts/hermes/service.sh restart → 다시 게시).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

die() { echo "publish-app.sh: 오류: $*" >&2; exit 1; }
usage() {
  echo "사용법: publish-app.sh --zip <공개한 원본 ZIP> [--home <HERMES_HOME>] [--source <저장소 사본 경로>] [--force] [--allow-adhoc] | --self-test" >&2
  echo "  gh로 GitHub 태그와 정식 릴리스의 원본 ZIP을 대조한다. --force와 --allow-adhoc도 이 확인을 거친다." >&2
  echo "  게시 전에 앱(HejoBuildCommit)이 서버 플러그인 설치 기록(plugins/hejo_app/.installed-commit), 그리고 지금 도는 플러그인의" >&2
  echo "  실행 기록(hejo_app/running.json)과 같은 커밋인지 확인한다(아니면 종료 6, 건너뛰는 옵션 없음)." >&2
  echo "  실행 기록이 다르거나 없으면 bash scripts/hermes/service.sh restart 뒤 다시 게시한다." >&2
  echo "  앱 커밋은 --source 저장소(없으면 이 스크립트의 저장소)에서 푼다." >&2
}

# signature_kind <압축 파일> : 압축 파일 안 HEJO.app의 서명 종류를 쓴다. identity(고정 인증서) 또는 adhoc(ad-hoc·서명 없음·깨짐).
# 임시 폴더에 풀어 codesign으로 확인하고 지운다. 인증서 이름·해시는 쓰지 않는다.
signature_kind() (
  local dir kind=adhoc details
  dir="$(mktemp -d "${TMPDIR:-/tmp}/hejo-publish-sig.XXXXXX")" || { echo adhoc; return 0; }
  trap 'rm -rf "$dir"' EXIT
  if /usr/bin/ditto -x -k "$1" "$dir" >/dev/null 2>&1 && [ -d "$dir/HEJO.app" ] && [ ! -L "$dir/HEJO.app" ] \
      && /usr/bin/codesign --verify --deep --strict "$dir/HEJO.app" >/dev/null 2>&1; then
    details="$(/usr/bin/codesign -d --verbose=2 "$dir/HEJO.app" 2>&1)" || details=""
    case "$details" in
      *"Signature=adhoc"*) kind=adhoc ;;
      *"Authority="*) kind=identity ;;
    esac
  fi
  echo "$kind"
)

# require_identity_signature <압축 파일> <allow 0|1>
require_identity_signature() {
  if [ "$(signature_kind "$1")" = identity ]; then return 0; fi
  if [ "$2" -eq 1 ]; then
    echo "주의: 고정 인증서 서명이 없는 압축 파일을 --allow-adhoc으로 게시한다. 고정 서명으로 설치된 앱은 이 빌드를 받지 않는다"
    return 0
  fi
  die "압축 파일의 HEJO.app이 고정 인증서로 서명되어 있지 않다(ad-hoc·서명 없음·서명 깨짐). 고정 서명으로 설치된 앱은 같은 인증서로 서명된 업데이트만 받으므로 이 빌드를 받지 않는다. HEJO_SIGNING_IDENTITY로 다시 빌드하거나(README의 서명 절), 개발·시험용이면 --allow-adhoc"
}

# publish_zip <HERMES_HOME> <압축 파일> <force 0|1> <앱 커밋을 풀 저장소> : 같은 커밋을 확인하고 게시한다. 출력에 경로를 쓰지 않는다.
publish_zip() {
  command -v python3 >/dev/null 2>&1 || die "필요한 도구가 없다: python3"
  python3 -I - "$SCRIPT_DIR/release_rules.py" "$1" "$2" "$3" "$4" <<'PY'
import errno, fcntl, hashlib, importlib.util, json, os, plistlib, re, secrets, stat, subprocess, sys, time, zipfile

MAX_BYTES = 209715200
FOLDER_NAME = "app-releases"
MANIFEST_NAME = "latest.json"
LOCK_NAME = ".publish.lock"
RECORD_DIR = ("plugins", "hejo_app")  # install.sh가 플러그인을 복사하는 곳(<HERMES_HOME>/plugins/hejo_app)
RECORD_NAME = ".installed-commit"
rules_path, home, source, force, repo = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1", sys.argv[5]


def fail(message, code=1):
    print("publish-app.sh: 오류: " + message, file=sys.stderr)
    sys.exit(code)


def load_rules():
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("release_rules", rules_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


rules = load_rules()


def lock_wait_seconds():
    raw = os.environ.get("HEJO_PUBLISH_LOCK_WAIT", "60")
    if not re.fullmatch(r"[0-9]{1,4}", raw):
        fail("HEJO_PUBLISH_LOCK_WAIT는 0~9999 초여야 한다")
    return int(raw)


def read_meta(path):
    try:
        with zipfile.ZipFile(path) as zf:
            info = plistlib.loads(zf.read("HEJO.app/Contents/Info.plist"))
    except (OSError, zipfile.BadZipFile, KeyError, plistlib.InvalidFileException, ValueError):
        fail("압축 파일에서 HEJO.app/Contents/Info.plist를 읽지 못했다")
    version = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    commit = info.get("HejoBuildCommit", "")
    if not isinstance(version, str) or not re.fullmatch(rules.VERSION_PATTERN, version):
        fail("버전(CFBundleShortVersionString)이 올바르지 않다")
    if build == rules.DEV_BUILD:
        fail("빌드 번호 0(개발용 빌드)은 게시하지 않는다(git 저장소에서 빌드하거나 HEJO_BUILD=YYYYMMDDHHMM)")
    problem = rules.build_problem(build)
    if problem:
        fail(problem)
    problem = rules.future_problem(build)
    if problem:
        fail(problem + ". 게시하면 그보다 작은 빌드로는 다시 갱신할 수 없어 거부한다(넘기는 옵션 없음)")
    if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{0,40}", commit):
        fail("커밋(HejoBuildCommit)이 올바르지 않다")
    return version, build, commit


def open_dir(parent_fd, name, label, create):
    """심볼릭 링크가 아니고 지금 사용자가 소유한 폴더를 연다(O_NOFOLLOW). 이후 모든 작업은 이 fd 기준이다."""
    if create:
        try:
            os.mkdir(name, 0o700, dir_fd=parent_fd)
        except FileExistsError:
            pass
    try:
        st = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    except FileNotFoundError:
        fail("%s가 없다" % label)
    if stat.S_ISLNK(st.st_mode):
        fail("%s가 심볼릭 링크라 거부한다(실제 폴더를 쓴다)" % label)
    if not stat.S_ISDIR(st.st_mode):
        fail("%s가 폴더가 아니다" % label)
    if st.st_uid != os.getuid():
        fail("%s의 소유자가 지금 사용자가 아니라 거부한다" % label)
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
    except OSError:
        fail("%s를 열지 못했다" % label)
    opened = os.fstat(fd)
    if (opened.st_dev, opened.st_ino) != (st.st_dev, st.st_ino):
        os.close(fd)
        fail("%s가 확인하는 사이에 바뀌었다" % label)
    return fd


# -- 같은 커밋 확인(하는 일 4). 쓰기 전에 한 번만 부른다. 출력에는 앱의 짧은 해시와 사유 종류만 쓴다. --
COMMIT_REASONS = {
    "commit-mismatch": "설치된 서버 플러그인이 다른 커밋이다",
    "app-commit-empty": "앱에 빌드 커밋(HejoBuildCommit)이 없다",
    "app-commit-unknown": "앱 커밋을 저장소에서 커밋 하나로 찾지 못했다(없거나 모호함)",
    "repo-unreadable": "앱 커밋을 풀 저장소를 읽지 못했다(git 저장소가 아님)",
    "record-missing": "서버 플러그인 설치 기록이 없거나 읽지 못했다",
    "record-link": "서버 플러그인 설치 기록이 심볼릭 링크다",
    "record-invalid": "서버 플러그인 설치 기록이 40자리 16진수 커밋이 아니다",
}
# 실행 기록: HEJO 본체가 켜질 때 <HERMES_HOME>/hejo_app/running.json에 적는다(본체가 올린 코드의 커밋).
RUNNING_DIR = "hejo_app"
RUNNING_NAME = "running.json"
RUNNING_MAX_BYTES = 4096
RUNNING_REASONS = {
    "running-missing": "지금 도는 플러그인의 실행 기록이 없다(서비스가 새 플러그인을 아직 올리지 않았다)",
    "running-mismatch": "지금 도는 플러그인이 다른 커밋이거나 커밋을 모르는 설치다(서비스가 옛 코드로 돌고 있다)",
    "running-invalid": "지금 도는 플러그인의 실행 기록을 확인할 수 없다(링크·일반 파일 아님·JSON 아님·모양 오류·지나치게 큼)",
}
# 저장소 선택을 바꾸는 git 환경 변수는 넘기지 않는다(저장소는 -C로만 정한다).
GIT_REPO_ENV = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                "GIT_COMMON_DIR", "GIT_NAMESPACE")


def reject_commit(reason, commit):
    message = "서버 플러그인이 이 앱(커밋 %s)과 같은 커밋이 아니다(사유 %s: %s). " % (commit or "모름", reason, COMMIT_REASONS[reason])
    if commit:
        message += "bash scripts/hermes/install.sh %s 로 같은 커밋을 설치하고 Hermes 웹 서비스를 다시 시작한 뒤 다시 게시한다" % commit
    else:
        message += ("git 저장소에서 앱을 다시 빌드하고, bash scripts/hermes/install.sh <앱 커밋> 로 같은 커밋을 설치하고 "
                    "Hermes 웹 서비스를 다시 시작한 뒤 다시 게시한다")
    fail(message + "(건너뛰는 옵션 없음)", 6)


def resolve_app_commit(commit):
    """짧은 해시를 저장소에서 전체 해시 하나로 푼다. 없거나 모호하면 거부한다."""
    if not commit:
        reject_commit("app-commit-empty", commit)
    env = {k: v for k, v in os.environ.items() if k not in GIT_REPO_ENV}

    def git(*args):
        return subprocess.run(["git", "--no-optional-locks", "-C", repo] + list(args), stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, timeout=60, check=False)

    try:
        if not os.path.isdir(repo) or git("rev-parse", "--git-dir").returncode != 0:
            reject_commit("repo-unreadable", commit)
        result = git("rev-parse", "--verify", "--quiet", commit + "^{commit}")
    except (OSError, subprocess.SubprocessError):
        reject_commit("repo-unreadable", commit)
    full = result.stdout.decode("ascii", "replace").strip()
    if result.returncode != 0 or not re.fullmatch(r"[0-9a-f]{40}", full) or not full.startswith(commit):
        reject_commit("app-commit-unknown", commit)
    return full


def read_installed_commit(home_fd, commit):
    """<홈>/plugins/hejo_app/.installed-commit의 첫 줄(40자리 16진수). hejo_app 폴더와 기록 파일은 링크를 따라가지 않는다."""
    fds = []
    try:
        fds.append(os.open(RECORD_DIR[0], os.O_RDONLY | os.O_DIRECTORY, dir_fd=home_fd))
        st = os.stat(RECORD_DIR[1], dir_fd=fds[-1], follow_symlinks=False)
        if stat.S_ISLNK(st.st_mode):
            reject_commit("record-link", commit)
        if not stat.S_ISDIR(st.st_mode):
            reject_commit("record-missing", commit)
        fds.append(os.open(RECORD_DIR[1], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fds[-1]))
        st = os.stat(RECORD_NAME, dir_fd=fds[-1], follow_symlinks=False)
        if stat.S_ISLNK(st.st_mode):
            reject_commit("record-link", commit)
        if not stat.S_ISREG(st.st_mode):
            reject_commit("record-invalid", commit)
        fds.append(os.open(RECORD_NAME, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fds[-1]))
        if not stat.S_ISREG(os.fstat(fds[-1]).st_mode):
            reject_commit("record-invalid", commit)
        data = os.read(fds[-1], 4096)
    except (FileNotFoundError, NotADirectoryError):
        reject_commit("record-missing", commit)
    except OSError as exc:
        reject_commit("record-link" if exc.errno == errno.ELOOP else "record-missing", commit)
    finally:
        for fd in fds:
            os.close(fd)
    first = data.split(b"\n", 1)[0]
    if not re.fullmatch(rb"[0-9a-f]{40}", first):
        reject_commit("record-invalid", commit)
    return first.decode("ascii")


def reject_running(reason, commit):
    """설치 기록은 맞지만 지금 도는 플러그인(실행 기록)이 그 커밋이 아니거나 확인할 수 없을 때. 기록의 값·경로·pid·시각은 쓰지 않는다."""
    fail("설치 기록은 이 앱(커밋 %s)과 같은 커밋이지만 지금 도는 서버 플러그인이 그 커밋이 아니다(또는 확인할 수 없다)"
         "(사유 %s: %s). Hermes 웹 서비스를 다시 시작한 뒤(bash scripts/hermes/service.sh restart) 다시 게시한다"
         "(건너뛰는 옵션 없음)" % (commit, reason, RUNNING_REASONS[reason]), 6)


def read_running_commit(home_fd, commit):
    """<홈>/hejo_app/running.json(HEJO 본체가 켜질 때 적는 실행 기록)의 commit. 읽기만 하고 링크를 따라가지 않으며
    hejo_app 폴더를 만들지 않는다. 모양은 정확히 {"commit": 40자리 소문자 16진수 | null, "pid": 정수, "started_at": 문자열}."""
    fds = []
    data = b""
    try:
        st = os.stat(RUNNING_DIR, dir_fd=home_fd, follow_symlinks=False)
        if not stat.S_ISDIR(st.st_mode):  # 심볼릭 링크 포함
            reject_running("running-invalid", commit)
        fds.append(os.open(RUNNING_DIR, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=home_fd))
        st = os.stat(RUNNING_NAME, dir_fd=fds[-1], follow_symlinks=False)
        if not stat.S_ISREG(st.st_mode):  # 심볼릭 링크·폴더·그 밖의 특수 파일
            reject_running("running-invalid", commit)
        fds.append(os.open(RUNNING_NAME, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fds[-1]))
        opened = os.fstat(fds[-1])
        if not stat.S_ISREG(opened.st_mode) or opened.st_size > RUNNING_MAX_BYTES:
            reject_running("running-invalid", commit)
        data = os.read(fds[-1], RUNNING_MAX_BYTES + 1)
    except FileNotFoundError:
        reject_running("running-missing", commit)
    except OSError:
        reject_running("running-invalid", commit)  # 링크(ELOOP)·폴더 아님 등
    finally:
        for fd in fds:
            os.close(fd)
    if len(data) > RUNNING_MAX_BYTES:
        reject_running("running-invalid", commit)

    def no_duplicates(pairs):
        keys = [k for k, _ in pairs]
        if len(keys) != len(set(keys)):
            raise ValueError("duplicate key")
        return dict(pairs)

    try:
        record = json.loads(data.decode("utf-8"), object_pairs_hook=no_duplicates)
    except (ValueError, UnicodeDecodeError, RecursionError):
        reject_running("running-invalid", commit)
    if not isinstance(record, dict) or set(record) != {"commit", "pid", "started_at"}:
        reject_running("running-invalid", commit)
    running = record["commit"]
    if running is not None and not (isinstance(running, str) and re.fullmatch(r"[0-9a-f]{40}", running)):
        reject_running("running-invalid", commit)
    if not isinstance(record["pid"], int) or isinstance(record["pid"], bool) or not isinstance(record["started_at"], str):
        reject_running("running-invalid", commit)
    return running  # pid 생존 여부는 보지 않는다


def require_same_commit(home_fd, commit):
    """앱과 서버 플러그인이 같은 커밋일 때만 돌아온다. 그 밖에는 종료 6. plugin/ 내용이 같아도 다른 커밋은 거부한다.
    설치 기록(.installed-commit)과 실행 기록(running.json)이 모두 앱의 전체 해시와 글자 그대로 같아야 한다."""
    app_full = resolve_app_commit(commit)
    installed = read_installed_commit(home_fd, commit)
    if app_full != installed:
        reject_commit("commit-mismatch", commit)
    if read_running_commit(home_fd, commit) != app_full:
        reject_running("running-mismatch", commit)
    print("확인: 서버 플러그인 설치 기록과 지금 도는 플러그인(실행 기록)이 모두 이 앱과 같은 커밋(%s)이다" % commit)
    return app_full


def require_public_release(version, build, full, size):
    checker = os.path.join(os.path.dirname(rules_path), "release_check.py")
    result = subprocess.run([sys.executable, "-I", checker, "github", "--source", repo, "--zip", source],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            env={k: v for k, v in os.environ.items() if k not in GIT_REPO_ENV})
    if result.returncode:
        fail("소스와 GitHub 정식 릴리스의 일치를 확인할 수 없다")
    checked = json.loads(result.stdout)
    if (checked["version"], checked["build"], checked["commit"], checked["size"]) != (version, build, full, size):
        fail("대조한 압축 파일의 정보가 게시 입력과 다르다")
    return checked["sha256"]


def take_lock(folder_fd):
    """폴더 안 잠금 파일에 배타 잠금(flock)을 건다. 기다리는 시간에 상한이 있다. 잠금은 프로세스가 끝나면 풀린다."""
    try:
        fd = os.open(LOCK_NAME, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600, dir_fd=folder_fd)
    except OSError:
        fail("잠금 파일(%s)을 열지 못했다" % LOCK_NAME)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        fail("잠금 파일(%s)이 일반 파일이 아니다" % LOCK_NAME)
    wait = lock_wait_seconds()
    deadline = time.monotonic() + wait
    told = False
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fd
        except OSError as exc:
            if exc.errno not in (errno.EWOULDBLOCK, errno.EAGAIN):
                raise
        if time.monotonic() >= deadline:
            fail("다른 게시가 진행 중이라 %d초 동안 잠금을 얻지 못했다. 그 게시가 끝난 뒤 다시 실행한다" % wait, 5)
        if not told:
            print("다른 게시가 끝나기를 기다린다(최대 %d초)" % wait)
            told = True
        time.sleep(0.2)


def previous(folder_fd):
    """지금 게시 기록 {build, sha256, file, size}. 없거나 읽지 못하면 None."""
    try:
        fd = os.open(MANIFEST_NAME, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder_fd)
        with os.fdopen(fd, "rb") as fh:
            data = json.loads(fh.read(65537).decode("utf-8"))
    except FileNotFoundError:
        return None
    except (OSError, ValueError, UnicodeDecodeError):
        print("주의: 이전 게시 기록을 읽지 못해 빌드 번호를 비교하지 않았다")
        return None
    build = data.get("build") if isinstance(data, dict) else None
    if not isinstance(build, str) or not re.fullmatch(r"[0-9]{1,12}", build):
        print("주의: 이전 게시 기록의 빌드 번호가 올바르지 않아 비교하지 않았다")
        return None
    return {k: data.get(k) for k in ("build", "sha256", "file", "size")}


def serves(folder_fd, prev):
    """이전 기록이 가리키는 일반 파일의 크기와 SHA-256이 모두 기록과 같은가."""
    name, size = prev.get("file"), prev.get("size")
    if not isinstance(name, str) or not rules.is_archive_name(name):
        return False
    if type(size) is not int or not 1 <= size <= MAX_BYTES:
        return False
    digest = hashlib.sha256()
    try:
        with os.fdopen(os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder_fd), "rb") as fh:
            info = os.fstat(fh.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size != size:
                return False
            for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError:
        return False
    return digest.hexdigest() == prev["sha256"]


def write_new(folder_fd, prefix, writer):
    """폴더 안 임시 파일(600)에 쓰고 fsync한 뒤 임시 이름을 돌려준다. 임시 이름은 압축 파일 이름 규칙에 맞지 않는다."""
    tmp = ".publish-%s-%s.tmp" % (prefix, secrets.token_hex(6))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder_fd)
    try:
        with os.fdopen(fd, "wb") as out:
            result = writer(out)
            out.flush()
            os.fsync(out.fileno())
    except BaseException:
        try:
            os.unlink(tmp, dir_fd=folder_fd)
        except OSError:
            pass
        raise
    return tmp, result


def sync_dir(fd):
    try:
        os.fsync(fd)
    except OSError:
        pass


def clean(folder_fd, keep):
    """폴더 바로 안의 일반 파일 중 압축 파일 이름 규칙에 맞는 것(keep 제외)과 끊긴 게시의 임시 파일만 지운다."""
    removed = unrelated = 0
    for entry in os.listdir(folder_fd):
        if entry in (keep, MANIFEST_NAME, LOCK_NAME):
            continue
        st = os.stat(entry, dir_fd=folder_fd, follow_symlinks=False)
        if stat.S_ISREG(st.st_mode) and rules.is_archive_name(entry):
            os.unlink(entry, dir_fd=folder_fd)
            removed += 1
        elif stat.S_ISREG(st.st_mode) and rules.TEMP_NAME_RE.fullmatch(entry):
            os.unlink(entry, dir_fd=folder_fd)  # 끊긴 이전 게시의 임시 파일(잠금 안이라 진행 중인 게시의 것이 아니다)
        else:
            unrelated += 1
    sync_dir(folder_fd)
    return removed, unrelated


def report(removed, unrelated):
    line = "보관 폴더 %s: 압축 파일 1개 남김, 이전 압축 파일 %d개 지움" % (FOLDER_NAME, removed)
    if unrelated:
        line += ", 관계없는 항목 %d개는 그대로 둠" % unrelated
    print(line)


def main():
    if not os.path.isfile(source):
        fail("압축 파일이 없다")
    version, build, commit = read_meta(source)
    size = os.path.getsize(source)
    if not 1 <= size <= MAX_BYTES:
        fail("압축 파일 크기가 1바이트 이상 %d바이트 이하가 아니다" % MAX_BYTES)

    os.umask(0o077)
    home_path = home.rstrip("/") or "/"
    home_fd = open_dir(None, home_path, "Hermes 홈 폴더(--home)", False)
    full = require_same_commit(home_fd, commit)
    expected_sha256 = require_public_release(version, build, full, size)
    app_fd = open_dir(home_fd, "hejo_app", "hejo_app 폴더", True)
    folder_fd = open_dir(app_fd, FOLDER_NAME, FOLDER_NAME + " 폴더", True)
    os.fchmod(folder_fd, 0o700)
    take_lock(folder_fd)

    prev = previous(folder_fd)
    if prev is not None and int(prev["build"]) > int(build) and not force:
        fail("이미 게시된 빌드 %s가 게시하려는 빌드 %s보다 새롭다(덮어쓰려면 --force)" % (prev["build"], build), 3)

    def copy(out):
        digest = hashlib.sha256()
        copied = 0
        with open(source, "rb") as src:
            while True:
                chunk = src.read(1024 * 1024)
                if not chunk:
                    break
                digest.update(chunk)
                out.write(chunk)
                copied += len(chunk)
        return digest.hexdigest(), copied

    tmp_zip, (sha256, copied) = write_new(folder_fd, "zip", copy)
    if copied != size or sha256 != expected_sha256:
        os.unlink(tmp_zip, dir_fd=folder_fd)
        fail("검사한 압축 파일과 복사한 내용이 다르다")

    same_build = prev is not None and prev["build"] == build
    if same_build and prev["sha256"] == sha256 and serves(folder_fd, prev):
        os.unlink(tmp_zip, dir_fd=folder_fd)
        removed, unrelated = clean(folder_fd, prev["file"])
        print("이미 게시된 것과 같은 압축 파일이다(빌드 %s). 바꾸지 않았다" % build)
        report(removed, unrelated)
        return
    if same_build and prev["sha256"] != sha256 and not force:
        os.unlink(tmp_zip, dir_fd=folder_fd)
        fail("빌드 %s가 다른 내용으로 이미 게시되어 있다. 같은 빌드 번호로 바꾸면 이미 그 빌드를 받는 앱이 해시 불일치를 겪는다"
             "(새 커밋으로 다시 빌드하거나 덮어쓰려면 --force)" % build, 4)

    # 새 압축 파일은 지금 기록이 가리키는 이름과 다른 이름으로 둔다. 그래서 기록을 갈아 끼우는 순간까지 이전 기록은 이전 파일을,
    # 그 뒤로는 새 기록이 새 파일을 가리키고, 어느 순간에도 기록이 가리키는 파일은 그 크기로 있다.
    name = rules.archive_name(version, build)
    if prev is not None and prev["file"] == name:
        name = rules.archive_name(version, build, sha256[:8])
    os.replace(tmp_zip, name, src_dir_fd=folder_fd, dst_dir_fd=folder_fd)
    sync_dir(folder_fd)

    manifest = {"version": version, "build": build, "commit": commit, "size": size, "sha256": sha256, "file": name}
    data = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
    tmp_json, _ = write_new(folder_fd, "json", lambda out: out.write(data))
    os.replace(tmp_json, MANIFEST_NAME, src_dir_fd=folder_fd, dst_dir_fd=folder_fd)
    sync_dir(folder_fd)

    removed, unrelated = clean(folder_fd, name)

    print("게시함: 버전 %s, 빌드 %s, 커밋 %s, 크기 %d바이트" % (version, build, commit or "모름", size))
    print("sha256 %s" % sha256)
    report(removed, unrelated)


try:
    main()
except SystemExit:
    raise
except BaseException as exc:  # 예외 문구에 경로가 있을 수 있어 종류만 알린다
    fail("게시 중 예외(%s)" % type(exc).__name__)
PY
}

# -- 자체 시험 ------------------------------------------------------------------------------------------------------
self_test() {
  command -v python3 >/dev/null 2>&1 || { echo "python3 가 필요하다" >&2; exit 2; }
  t=$(mktemp -d "${TMPDIR:-/tmp}/hejo-publish-app.XXXXXX")
  trap 'rm -rf "$t"' EXIT
  local home="$t/home" fails=0 out rc keep="" rel repo="$t/repo" ca ca_full cb cb_full
  export HOME="$t/user" HERMES_HOME="$home" GH_CONFIG_DIR="$t/gh-config" GH_FIXTURE_DIR="$t/fixture"
  unset GH_TOKEN GITHUB_TOKEN HEJO_VERSION HEJO_SIGNING_IDENTITY HEJO_SIGNING_KEYCHAIN
  mkdir -p "$home" "$HOME" "$t/bin" "$GH_CONFIG_DIR"
  cp "$SCRIPT_DIR/fake_github.py" "$t/bin/gh"
  chmod 700 "$t/bin/gh"
  export PATH="$t/bin:$PATH"
  seed() { python3 -I "$SCRIPT_DIR/fake_github.py" seed "${2:-$GH_FIXTURE_DIR}" "${3:-$repo}" "$1"; }
  version_files() {
    printf '%s\n' "$2" > "$1/VERSION"
    printf '# HEJO\n\n## [Unreleased]\n\n## [%s]\n\n- 시험용 변경\n' "$2" > "$1/CHANGELOG.md"
  }
  rel="$home/hejo_app/app-releases"

  # 임시 git 저장소: 실제 저장소·사용자 git 설정을 읽거나 쓰지 않는다(전역·시스템 설정 끔, 서명 끔, 훅 없음, 상위 폴더 탐색 막음).
  # 커밋 A와 B는 plugin/ 내용이 같고 다른 파일만 다르다(내용이 같아도 다른 커밋은 거부되는지 본다).
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$t"
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE
  g() { git -C "$repo" -c user.name=test -c user.email=user@example.com -c commit.gpgsign=false -c tag.gpgsign=false \
          -c core.hooksPath=/dev/null "$@"; }
  git init -q --template= "$repo" || { echo "임시 git 저장소를 만들지 못했다" >&2; exit 1; }
  g remote add origin https://github.com/example/fixture.git
  version_files "$repo" 0.1.0
  mkdir -p "$repo/plugin"
  printf 'name: hejo_app\n' > "$repo/plugin/plugin.yaml"
  printf 'one\n' > "$repo/notes.txt"
  g add -A && g commit -q -m one || { echo "임시 커밋 A를 만들지 못했다" >&2; exit 1; }
  release_commit() {
    version_files "$repo" "$1"
    g add VERSION CHANGELOG.md
    g commit -q -m "release: HEJO $1"
    ca_full=$(g rev-parse HEAD); ca=$(g rev-parse --short HEAD)
  }
  ca_full=$(g rev-parse HEAD); ca=$(g rev-parse --short HEAD)
  # record <홈> <내용> : install.sh가 남기는 설치 기록(<홈>/plugins/hejo_app/.installed-commit)을 둔다
  record() { mkdir -p "$1/plugins/hejo_app"; rm -rf "$1/plugins/hejo_app/.installed-commit"; printf '%s\n' "$2" > "$1/plugins/hejo_app/.installed-commit"; }
  # running_raw <홈> <내용> : HEJO 본체가 켜질 때 남기는 실행 기록(<홈>/hejo_app/running.json)을 그 내용 그대로 둔다
  # running <홈> <commit JSON 값> : 정상 모양의 실행 기록(pid·시각은 출력에 나오면 안 되는 표지 값)
  local run_pid=987654321 run_at="2026-01-02T03:04:05.678901+00:00"
  running_raw() { mkdir -p "$1/hejo_app"; rm -rf "$1/hejo_app/running.json"; printf '%s\n' "$2" > "$1/hejo_app/running.json"; }
  running() { running_raw "$1" "{\"commit\": $2, \"pid\": $run_pid, \"started_at\": \"$run_at\"}"; }
  record "$home" "$ca_full"; running "$home" "\"$ca_full\""

  # fake_zip <파일> <버전> <빌드> <커밋> [바이트 수] : HEJO.app/Contents/Info.plist가 든 가짜 압축 파일
  fake_zip() {
    python3 -I - "$@" <<'PY'
import plistlib, sys, zipfile
path, version, build, commit = sys.argv[1:5]
pad = int(sys.argv[5]) if len(sys.argv) > 5 else 64
info = {"CFBundleShortVersionString": version, "CFBundleVersion": build, "HejoBuildCommit": commit}
with zipfile.ZipFile(path, "w") as zf:
    zf.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps(info))
    zf.writestr("HEJO.app/Contents/MacOS/HejoApp", b"\0" * pad)
PY
  }
  # stamp <분> : 지금 UTC 시각 + 분을 YYYYMMDDHHMM으로
  stamp() { python3 -I -c 'import datetime as d, sys; print((d.datetime.now(d.timezone.utc) + d.timedelta(minutes=int(sys.argv[1]))).strftime("%Y%m%d%H%M"))' "$1"; }
  # run은 서명 없는 가짜 압축 파일을 쓰므로 --allow-adhoc을 붙인다. 서명 확인 자체는 run_strict로 시험한다.
  # 앱 커밋은 언제나 임시 저장소(--source)에서 푼다. 뒤에 오는 --source가 이긴다.
  run() { rc=0; out=$(bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" "$@" 2>&1) || rc=$?; }
  run_strict() { rc=0; out=$(bash "$SCRIPT_DIR/publish-app.sh" --source "$repo" "$@" 2>&1) || rc=$?; }
  pass() { echo "통과: $1"; }
  bad() { echo "실패: $1" >&2; fails=$((fails + 1)); }
  expect_rc() { if [ "$rc" -eq "$1" ]; then pass "$2 (종료 코드 $rc)"; else bad "$2: 종료 코드 $rc (기대 $1)"; printf '%s\n' "$out" >&2; fi; }
  expect_out() { case "$out" in *"$1"*) pass "$2" ;; *) bad "$2: 출력에 '$1'이 없다"; printf '%s\n' "$out" >&2 ;; esac; }
  no_path() { case "$out" in *"$t"*) bad "출력에 임시 경로가 있다 - $1" ;; *) pass "출력에 경로 없음 - $1" ;; esac; }
  # state <홈> <기대 빌드> <기대 커밋> : 폴더·파일 권한, 규칙에 맞는 압축 파일 하나, 기록의 키·값, 플러그인 검사기가 받아들이는지.
  # 그 밖에 남아도 되는 항목은 잠금 파일과 $keep(쉼표로 나눈 이름)뿐이다.
  state() {
    local msg
    if msg=$(python3 -I - "$1" "$2" "$3" "$REPO_ROOT/plugin" "$SCRIPT_DIR/release_rules.py" "$keep" <<'PY'
import hashlib, importlib.util, json, os, stat, sys
home, build, commit, plugin, rules_path, keep = sys.argv[1:7]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("release_rules", rules_path)
rules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rules)
folder = os.path.join(home, "hejo_app", "app-releases")
allowed = {"latest.json", ".publish.lock"} | {n for n in keep.split(",") if n}
problems = []
if stat.S_IMODE(os.stat(folder).st_mode) != 0o700:
    problems.append("폴더 권한이 700이 아니다")
names = os.listdir(folder)
zips = sorted(n for n in names if rules.is_archive_name(n) and n not in allowed)
others = sorted(n for n in names if n not in zips and n not in allowed)
if len(zips) != 1:
    problems.append("압축 파일이 %d개" % len(zips))
if others:
    problems.append("다른 파일이 남았다(%d개)" % len(others))
if any(n and not os.path.lexists(os.path.join(folder, n)) for n in keep.split(",")):
    problems.append("그대로 두어야 할 항목이 사라졌다")
data = json.load(open(os.path.join(folder, "latest.json")))
if set(data) != {"version", "build", "commit", "size", "sha256", "file"}:
    problems.append("기록의 키가 다르다")
if data.get("build") != build or data.get("commit") != commit:
    problems.append("기록의 빌드·커밋이 다르다")
if zips and data.get("file") != zips[0]:
    problems.append("기록의 file이 남은 압축 파일과 다르다")
match = rules.ARCHIVE_NAME_RE.fullmatch(data.get("file", ""))
if not match or match.group("version") != data.get("version") or match.group("build") != build:
    problems.append("압축 파일 이름이 HEJO-<버전>-<빌드>[-<sha8>].zip이 아니다")
elif match.group("sha8") and match.group("sha8") != data.get("sha256", "")[:8]:
    problems.append("압축 파일 이름의 해시가 sha256 앞 8자가 아니다")
if zips:
    raw = open(os.path.join(folder, zips[0]), "rb").read()
    if data.get("size") != len(raw) or data.get("sha256") != hashlib.sha256(raw).hexdigest():
        problems.append("기록의 크기·sha256이 파일과 다르다")
for n in zips + ["latest.json"]:
    if stat.S_IMODE(os.stat(os.path.join(folder, n)).st_mode) != 0o600:
        problems.append("파일 권한이 600이 아니다")
if os.path.isdir(os.path.join(plugin, "hejo_app")):
    sys.path.insert(0, plugin)
    from hejo_app.app_release import AppReleases
    got = AppReleases(folder).current().public()
    want = {k: data[k] for k in ("version", "build", "commit", "size", "sha256")}
    if got != want:
        problems.append("플러그인 검사기가 다른 값을 읽었다")
print("; ".join(problems))
sys.exit(1 if problems else 0)
PY
    ); then pass "상태: 빌드 $2, 압축 파일 하나, 권한 700/600, 플러그인이 같은 값을 읽음"; else bad "상태(빌드 $2): $msg"; fi
  }
  # hold_lock <폴더> <초> : 그 폴더의 잠금을 잡은 채 기다리는 프로세스를 띄운다(잠금을 잡은 뒤 ready 파일을 만든다)
  hold_lock() {
    rm -f "$t/ready"
    python3 -I -c '
import fcntl, os, sys, time
fd = os.open(os.path.join(sys.argv[1], ".publish.lock"), os.O_RDWR | os.O_CREAT, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
open(sys.argv[3], "w").close()
time.sleep(float(sys.argv[2]))' "$1" "$2" "$t/ready" &
    holder=$!
    local i=0
    while [ ! -e "$t/ready" ] && [ $i -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
  }

  fake_zip "$t/a.zip" 0.1.0 202601010000 "$ca"
  fake_zip "$t/a2.zip" 0.1.0 202601010000 "$ca" 70
  fake_zip "$t/a3.zip" 0.1.0 202601010000 "$ca" 80
  fake_zip "$t/b.zip" 0.1.0 202601020000 "$ca" 100
  fake_zip "$t/bad-build.zip" 0.1.0 2026010100001 "$ca"
  fake_zip "$t/text-build.zip" 0.1.0 "$ca" "$ca"
  printf 'not a zip' > "$t/not.zip"

  seed "$t/a.zip"
  run --home "$home" --zip "$t/a.zip"
  expect_rc 0 "첫 게시"; no_path "첫 게시"; state "$home" 202601010000 "$ca"
  expect_out "설치 기록과 지금 도는 플러그인(실행 기록)이 모두 이 앱과 같은 커밋" "같은 커밋이면 통과하고 설치·실행 기록 모두 같다고 알림"
  case "$out" in *"$ca_full"*|*"$run_pid"*|*"$run_at"*) bad "통과 출력에 기록 값(전체 해시·pid·시각)이 있다" ;; *) pass "통과 출력에 기록 값 없음" ;; esac

  # 지울 것: 규칙에 맞는 이름의 일반 파일, 끊긴 게시의 임시 파일. 둘 것: 그 밖의 모든 항목(폴더 밖을 가리키는 링크 포함).
  printf 'old' > "$rel/HEJO-0.0.9-202512310000.zip"
  printf 'old' > "$rel/HEJO-0.0.9-202512300000-0123abcd.zip"
  printf 'x' > "$rel/.publish-zip-0123456789ab.tmp"
  mkdir -p "$t/outside"
  printf 'victim' > "$t/outside/victim.zip"
  chmod 644 "$t/outside/victim.zip"
  ln -s "$t/outside/victim.zip" "$rel/HEJO-0.0.8-202512300000.zip"
  mkdir "$rel/HEJO-0.0.7-202512300000.zip"
  printf 'n' > "$rel/notes.zip"
  printf 'n' > "$rel/HEJO-0.1.0-1.zip"
  printf 'n' > "$rel/readme.txt"
  keep="HEJO-0.0.8-202512300000.zip,HEJO-0.0.7-202512300000.zip,notes.zip,HEJO-0.1.0-1.zip,readme.txt"
  seed "$t/b.zip"
  run --home "$home" --zip "$t/b.zip"
  expect_rc 0 "더 새 빌드 게시"; no_path "더 새 빌드 게시"; state "$home" 202601020000 "$ca"
  expect_out "이전 압축 파일 3개 지움, 관계없는 항목 5개는 그대로 둠" "규칙에 맞는 압축 파일 3개만 지우고 관계없는 5개는 두었다고 알림"
  if [ -e "$rel/.publish-zip-0123456789ab.tmp" ]; then bad "끊긴 게시의 임시 파일이 남았다"; else pass "끊긴 게시의 임시 파일을 지움"; fi
  if [ "$(cat "$t/outside/victim.zip")" = victim ] && [ "$(stat -f %Lp "$t/outside/victim.zip")" = 644 ] && [ -L "$rel/HEJO-0.0.8-202512300000.zip" ]; then
    pass "폴더 밖을 가리키는 링크와 그 대상은 그대로"; else bad "링크 또는 그 대상이 바뀌었다"; fi

  seed "$t/a.zip"
  run --home "$home" --zip "$t/a.zip"
  expect_rc 3 "더 오래된 빌드는 거부"; no_path "거부"; state "$home" 202601020000 "$ca"

  run --home "$home" --zip "$t/a.zip" --force
  expect_rc 0 "--force로 더 오래된 빌드 게시"; state "$home" 202601010000 "$ca"

  # 같은 빌드: 같은 바이트면 바꾸지 않고, 다른 바이트면 --force 없이는 거부, --force면 다른 이름으로 둔 뒤 기록을 바꾼다
  run --home "$home" --zip "$t/a.zip"
  expect_rc 0 "같은 빌드 같은 바이트 다시 게시"; expect_out "바꾸지 않았다" "같은 바이트는 바꾸지 않았다고 알림"
  state "$home" 202601010000 "$ca"
  seed "$t/a2.zip"
  run --home "$home" --zip "$t/a2.zip"
  expect_rc 4 "같은 빌드 다른 바이트는 --force 없이 거부"; no_path "같은 빌드 거부"; state "$home" 202601010000 "$ca"
  expect_out "다른 내용으로 이미 게시되어 있다" "같은 빌드 거부 이유"
  a2_sha8=$(shasum -a 256 "$t/a2.zip" | cut -c1-8)
  run --home "$home" --zip "$t/a2.zip" --force
  expect_rc 0 "--force로 같은 빌드 다른 바이트 게시"; state "$home" 202601010000 "$ca"
  if [ -f "$rel/HEJO-0.1.0-202601010000-$a2_sha8.zip" ] && [ ! -e "$rel/HEJO-0.1.0-202601010000.zip" ]; then
    pass "새 바이트는 해시를 붙인 다른 이름, 이전 파일은 기록을 바꾼 뒤 지움"; else bad "같은 빌드 다시 게시의 파일 이름이 다르다"; fi
  seed "$t/a3.zip"
  run --home "$home" --zip "$t/a3.zip" --force
  expect_rc 0 "--force로 같은 빌드를 한 번 더"; state "$home" 202601010000 "$ca"

  # 빌드 번호 규칙: 올바른 UTC 시각 12자리, 미래(지금 + 10분 초과)는 --force로도 게시하지 않는다
  for b in 0 999999999999 202602300000 202302010000 210001010000 202601012400 202601010060 202600010000 "$(stamp 60)"; do
    fake_zip "$t/rule.zip" 0.1.0 "$b" "$ca"
    run --home "$home" --zip "$t/rule.zip" --force
    expect_rc 1 "빌드 $b 거부(--force로도)"; no_path "빌드 $b 거부"; state "$home" 202601010000 "$ca"
  done
  fake_zip "$t/rule.zip" 0.1.0 "$(stamp 60)" "$ca"
  run --home "$home" --zip "$t/rule.zip"
  expect_out "보다 미래다" "미래 빌드 거부 이유"
  fake_zip "$t/rule.zip" 0.1.0 0 "$ca"
  run --home "$home" --zip "$t/rule.zip"
  expect_out "빌드 번호 0(개발용 빌드)은 게시하지 않는다" "빌드 0 거부 이유"
  fake_zip "$t/rule.zip" 0.1.0 202602300000 "$ca"
  run --home "$home" --zip "$t/rule.zip"
  expect_out "실제 있는 날짜" "없는 날짜 거부 이유"

  for z in bad-build text-build not; do
    run --home "$home" --zip "$t/$z.zip"
    expect_rc 1 "올바르지 않은 압축 파일($z) 거부"; no_path "거부($z)"; state "$home" 202601010000 "$ca"
  done
  run --home "$home" --zip "$t/missing.zip"
  expect_rc 1 "없는 압축 파일 거부"

  cb_full=$ca_full; cb=$ca
  release_commit 0.2.0
  local same_tree=0
  if [ "$(g rev-parse HEAD~1:plugin)" = "$(g rev-parse HEAD:plugin)" ] && [ "$ca_full" != "$cb_full" ]; then same_tree=1; fi
  record "$home" "$ca_full"; running "$home" "\"$ca_full\""
  fake_zip "$t/c.zip" 0.2.0 202601030000 "$ca" 10
  seed "$t/c.zip"
  run --home "$home" --zip "$t/c.zip"
  expect_rc 0 "새 버전 게시"; state "$home" 202601030000 "$ca"

  # 같은 커밋 확인: 앱 커밋(짧은 해시를 저장소에서 푼 전체 해시)과 설치 기록이 글자 그대로 같을 때만 게시한다.
  # 거부(종료 6)는 쓰기 전에 일어나므로 이미 게시된 latest.json과 압축 파일은 바이트 그대로 남는다.
  if [ "$same_tree" -eq 1 ]; then pass "준비: 커밋 A·B의 plugin/ 내용이 같다"; else bad "준비: 커밋 A·B의 plugin/ 내용이 다르거나 같은 커밋이다"; fi
  # snap : 릴리스 폴더의 목록과 파일 해시(폴더로 둔 항목은 shasum이 건너뛴다)
  snap() { (cd "$rel" && ls -A && { shasum -a 256 latest.json HEJO-*.zip 2>/dev/null || true; }); }
  local before unknown=0000000 rec="$home/plugins/hejo_app/.installed-commit" bad_value
  case "$ca_full$cb_full" in *"$unknown"*) unknown=1111111 ;; esac
  before="$(snap)"
  # reject6 <설명> [설치 기록에 있던 값] : 종료 6, 안내, 경로·설치 기록 값 없음, 기존 릴리스 그대로
  reject6() {
    expect_rc 6 "$1: 같은 커밋이 아니면 거부"; no_path "$1"
    expect_out "같은 커밋이 아니다" "$1: 거부 이유"; expect_out "install.sh" "$1: 설치 안내"; expect_out "다시 게시" "$1: 다시 게시 안내"
    case "$out" in *"$ca_full"*|*"$cb_full"*) bad "$1: 출력에 전체 해시(설치 기록 값)가 있다" ;; *) pass "$1: 출력에 전체 해시 없음" ;; esac
    if [ -n "${2:-}" ]; then case "$out" in *"$2"*) bad "$1: 출력에 설치 기록 값이 있다" ;; *) pass "$1: 출력에 설치 기록 값 없음" ;; esac; fi
    if [ "$(snap)" = "$before" ]; then pass "$1: 기존 latest.json·압축 파일 그대로"; else bad "$1: 기존 릴리스가 바뀌었다"; fi
    state "$home" 202601030000 "$ca"
  }
  fake_zip "$t/m-b.zip" 0.2.0 202601031200 "$cb" 10
  fake_zip "$t/m-empty.zip" 0.2.0 202601031200 "" 10
  fake_zip "$t/m-unknown.zip" 0.2.0 202601031200 "$unknown" 10
  fake_zip "$t/m-a.zip" 0.2.0 202601031200 "$ca" 12
  run --home "$home" --zip "$t/m-b.zip"
  reject6 "다른 커밋(plugin/ 내용은 같음)"; expect_out "커밋 $cb" "다른 커밋: 앱의 짧은 해시를 알림"; expect_out "commit-mismatch" "다른 커밋: 사유 종류"
  run --home "$home" --zip "$t/m-empty.zip"
  reject6 "빈 커밋"; expect_out "app-commit-empty" "빈 커밋: 사유 종류"
  run --home "$home" --zip "$t/m-unknown.zip"
  reject6 "저장소에 없는 해시"; expect_out "app-commit-unknown" "없는 해시: 사유 종류"
  mkdir -p "$t/notgit"
  run --home "$home" --zip "$t/m-a.zip" --source "$t/notgit"
  reject6 "git 저장소가 아닌 --source"; expect_out "repo-unreadable" "git 아님: 사유 종류"
  rm -f "$rec"
  run --home "$home" --zip "$t/m-a.zip"
  reject6 "설치 기록 없음"; expect_out "record-missing" "기록 없음: 사유 종류"
  printf '%s\n' "$ca_full" > "$t/outside/installed-commit"
  ln -s "$t/outside/installed-commit" "$rec"
  run --home "$home" --zip "$t/m-a.zip"
  reject6 "설치 기록이 심볼릭 링크(가리키는 값은 맞음)"; expect_out "record-link" "기록 링크: 사유 종류"
  rm -f "$rec"
  for bad_value in "$ca" "$(printf '%s' "$ca_full" | tr 'a-f' 'A-F')" "not-a-commit-value-zz" " $ca_full"; do
    record "$home" "$bad_value"
    run --home "$home" --zip "$t/m-a.zip"
    # 짧은 해시 기록은 앱의 짧은 해시와 글자가 같아 값 검사에서 뺀다(앱의 짧은 해시는 출력해도 된다)
    if [ "$bad_value" = "$ca" ]; then reject6 "설치 기록 형식 오류(짧은 해시)"; else reject6 "설치 기록 형식 오류" "$bad_value"; fi
    expect_out "record-invalid" "기록 형식 오류: 사유 종류"
  done
  record "$home" "$cb_full"
  run --home "$home" --zip "$t/m-a.zip"
  reject6 "설치 기록이 다른 커밋" "$cb_full"
  record "$home" "$ca_full"

  # 실행 기록: 설치 기록이 맞아도 지금 도는 플러그인의 실행 기록(<홈>/hejo_app/running.json)의 commit이 앱의 전체 해시와
  # 글자 그대로 같아야 게시한다. 거부(종료 6)는 쓰기 전이라 기존 릴리스는 그대로다.
  local runrec="$home/hejo_app/running.json" fresh="$t/fresh-home"
  # run6 <설명> <사유 종류> [기록에 있던 값] : 종료 6, 서비스 재시작 안내, 경로·전체 해시·기록 값(pid·시각) 없음, 기존 릴리스 그대로
  run6() {
    expect_rc 6 "$1: 지금 도는 플러그인이 같은 커밋이 아니면 거부"; no_path "$1"
    expect_out "지금 도는 서버 플러그인이 그 커밋이 아니다" "$1: 거부 이유"; expect_out "커밋 $ca)" "$1: 앱의 짧은 해시를 알림"
    expect_out "$2" "$1: 사유 종류"
    expect_out "service.sh restart" "$1: 서비스 재시작 안내"; expect_out "다시 게시" "$1: 다시 게시 안내"
    case "$out" in *"$ca_full"*|*"$cb_full"*|*"$run_pid"*|*"$run_at"*|*running.json*) bad "$1: 출력에 기록 값 또는 파일 이름이 있다" ;;
      *) pass "$1: 출력에 전체 해시·pid·시각·파일 이름 없음" ;; esac
    if [ -n "${3:-}" ]; then case "$out" in *"$3"*) bad "$1: 출력에 기록 값이 있다" ;; *) pass "$1: 출력에 기록 값 없음" ;; esac; fi
    if [ "$(snap)" = "$before" ]; then pass "$1: 기존 latest.json·압축 파일 그대로"; else bad "$1: 기존 릴리스가 바뀌었다"; fi
    state "$home" 202601030000 "$ca"
  }
  rm -f "$runrec"
  run --home "$home" --zip "$t/m-a.zip"
  run6 "실행 기록 없음" running-missing
  mkdir -p "$fresh"; record "$fresh" "$ca_full"
  rc=0; out=$(bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" --home "$fresh" --zip "$t/m-a.zip" 2>&1) || rc=$?
  expect_rc 6 "hejo_app 폴더가 없는 홈은 거부"; expect_out "running-missing" "hejo_app 폴더 없음: 사유 종류"; no_path "hejo_app 폴더 없음"
  if [ ! -e "$fresh/hejo_app" ]; then pass "확인 단계에서 hejo_app 폴더를 만들지 않는다"; else bad "확인 단계에서 hejo_app 폴더가 생겼다"; fi
  running "$home" "\"$cb_full\""
  run --home "$home" --zip "$t/m-a.zip"
  run6 "실행 기록이 다른 커밋(설치는 맞음)" running-mismatch
  running "$home" null
  run --home "$home" --zip "$t/m-a.zip"
  run6 "실행 기록 commit이 null" running-mismatch
  rm -f "$runrec"
  printf '{"commit": "%s", "pid": %s, "started_at": "%s"}\n' "$ca_full" "$run_pid" "$run_at" > "$t/outside/running.json"
  ln -s "$t/outside/running.json" "$runrec"
  run --home "$home" --zip "$t/m-a.zip"
  run6 "실행 기록이 심볼릭 링크(가리키는 값은 맞음)" running-invalid
  rm -f "$runrec"; mkdir "$runrec"
  run --home "$home" --zip "$t/m-a.zip"
  run6 "실행 기록이 폴더(일반 파일 아님)" running-invalid
  rmdir "$runrec"
  local i big_pad bad_names=() bad_recs=()
  big_pad=$(printf '%5000s' '')
  # bad_case <이름> <내용> : 모양 오류 경우를 목록에 더한다(commit 형식 경우 말고는 commit 값이 맞아 모양만 틀렸다)
  bad_case() { bad_names+=("$1"); bad_recs+=("$2"); }
  bad_case "JSON 아님" "not json"
  bad_case "객체 아님(배열)" "[\"$ca_full\", $run_pid, \"$run_at\"]"
  bad_case "키 빠짐(started_at)" "{\"commit\": \"$ca_full\", \"pid\": $run_pid}"
  bad_case "키 더 있음" "{\"commit\": \"$ca_full\", \"pid\": $run_pid, \"started_at\": \"$run_at\", \"extra\": 1}"
  bad_case "키 중복" "{\"commit\": \"$ca_full\", \"commit\": \"$ca_full\", \"pid\": $run_pid, \"started_at\": \"$run_at\"}"
  bad_case "commit 형식 오류(대문자)" "{\"commit\": \"$(printf '%s' "$ca_full" | tr 'a-f' 'A-F')\", \"pid\": $run_pid, \"started_at\": \"$run_at\"}"
  bad_case "commit 형식 오류(짧은 해시)" "{\"commit\": \"$ca\", \"pid\": $run_pid, \"started_at\": \"$run_at\"}"
  bad_case "commit 형식 오류(뒤 공백)" "{\"commit\": \"$ca_full \", \"pid\": $run_pid, \"started_at\": \"$run_at\"}"
  bad_case "commit 형식 오류(숫자)" "{\"commit\": 1, \"pid\": $run_pid, \"started_at\": \"$run_at\"}"
  bad_case "pid가 문자열" "{\"commit\": \"$ca_full\", \"pid\": \"$run_pid\", \"started_at\": \"$run_at\"}"
  bad_case "pid가 bool" "{\"commit\": \"$ca_full\", \"pid\": true, \"started_at\": \"$run_at\"}"
  bad_case "pid가 실수" "{\"commit\": \"$ca_full\", \"pid\": 1.5, \"started_at\": \"$run_at\"}"
  bad_case "started_at이 문자열 아님" "{\"commit\": \"$ca_full\", \"pid\": $run_pid, \"started_at\": 1}"
  bad_case "지나치게 큰 파일" "{\"commit\": \"$ca_full\", \"pid\": $run_pid, \"started_at\": \"$run_at\"}$big_pad"
  for i in "${!bad_names[@]}"; do
    running_raw "$home" "${bad_recs[$i]}"
    run --home "$home" --zip "$t/m-a.zip"
    run6 "실행 기록 모양 오류: ${bad_names[$i]}" running-invalid
  done
  printf '\377\376{}' > "$runrec"
  run --home "$home" --zip "$t/m-a.zip"
  run6 "실행 기록이 UTF-8 아님" running-invalid
  running "$home" "\"$ca_full\""
  seed "$t/m-a.zip"
  run --home "$home" --zip "$t/m-a.zip"
  expect_rc 0 "실행 기록을 맞춘 뒤 다시 게시"
  expect_out "설치 기록과 지금 도는 플러그인(실행 기록)이 모두 이 앱과 같은 커밋($ca)이다" "통과 때 설치·실행 기록 모두 같다고 알림"
  state "$home" 202601031200 "$ca"
  seed "$t/c.zip"
  run --home "$home" --zip "$t/c.zip" --force
  expect_rc 0 "--force로 앞의 빌드로 되돌림"; state "$home" 202601030000 "$ca"
  before="$(snap)"

  # 짧은 해시가 두 커밋에 걸려 모호함 → app-commit-unknown. 빈 커밋을 git fast-import로 빠르게 만들고(시각을 고정해 해시가
  # 언제나 같다) 앞 4자리가 겹치는 두 커밋을 찾는다. 상한(2000개) 안에 못 찾으면 실패로 둔다.
  local amb="$t/amb" amb_prefix="" amb_n=0 amb_batch=250
  git init -q --template= "$amb" || bad "모호성 시험용 임시 저장소를 만들지 못했다"
  while [ -z "$amb_prefix" ] && [ "$amb_n" -lt 2000 ]; do
    python3 -I -c '
import sys
start, count = int(sys.argv[1]), int(sys.argv[2])
out = []
for i in range(start, start + count):
    msg = "empty %d\n" % i
    parent = "from refs/heads/main^0\n" if i == start and start > 0 else ""  # 다음 묶음은 앞 묶음 끝에 잇는다
    out.append("commit refs/heads/main\ncommitter test <user@example.com> %d +0000\ndata %d\n%s%s\n"
               % (1767225600 + i, len(msg), msg, parent))
sys.stdout.write("".join(out))' "$amb_n" "$amb_batch" | git -C "$amb" fast-import --quiet || { bad "빈 커밋을 만들지 못했다"; break; }
    amb_n=$((amb_n + amb_batch))
    amb_prefix=$(git -C "$amb" rev-list refs/heads/main | cut -c1-4 | sort | uniq -d | awk 'NR == 1')
  done
  local amb_count amb_full
  amb_count=$(git -C "$amb" rev-list --count refs/heads/main 2>/dev/null || echo 0)
  if [ -n "$amb_prefix" ] && [ "$amb_count" = "$amb_n" ] \
      && ! git -C "$amb" rev-parse --verify --quiet "$amb_prefix^{commit}" >/dev/null 2>&1; then
    pass "준비: 빈 커밋 ${amb_n}개 안에서 앞 4자리가 겹치는 두 커밋을 찾음(git도 모호하다고 봄)"
    fake_zip "$t/m-amb.zip" 0.2.0 202601031200 "$amb_prefix" 10
    run --home "$home" --zip "$t/m-amb.zip" --source "$amb"
    reject6 "짧은 해시가 두 커밋에 걸려 모호함"; expect_out "app-commit-unknown" "모호한 해시: 사유 종류"
    expect_out "커밋 $amb_prefix)" "모호한 해시: 앱의 짧은 해시를 알림"
    amb_full=$(git -C "$amb" rev-list refs/heads/main | awk -v p="$amb_prefix" 'index($0, p) == 1')
    local leaked=0 h
    for h in $amb_full; do case "$out" in *"$h"*) leaked=1 ;; esac; done
    if [ "$leaked" -eq 0 ]; then pass "모호한 해시: 출력에 후보 전체 해시 없음"; else bad "모호한 해시: 출력에 후보 전체 해시가 있다"; fi
  else
    bad "준비: 빈 커밋 2000개 안에서 앞 4자리가 겹치는 두 커밋을 찾지 못했다"
  fi

  # --source 없이: 스크립트가 든 저장소에서 앱 커밋을 푼다. 임시 저장소의 scripts/package/에 실행에 필요한 사본만 두고 커밋한다.
  local self="$t/self" self_home="$t/self-home" s_full s_short s_before
  mkdir -p "$self/scripts/package" "$self_home"
  cp "$SCRIPT_DIR/publish-app.sh" "$SCRIPT_DIR"/release_*.py "$self/scripts/package/"
  version_files "$self" 0.2.0
  git init -q --template= "$self" \
    && git -C "$self" remote add origin https://github.com/example/fixture.git \
    && git -C "$self" -c user.name=test -c user.email=user@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null add -A \
    && git -C "$self" -c user.name=test -c user.email=user@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m self \
    || bad "스크립트 사본 저장소를 만들지 못했다"
  s_full=$(git -C "$self" rev-parse HEAD); s_short=$(git -C "$self" rev-parse --short HEAD)
  record "$self_home" "$s_full"; running "$self_home" "\"$s_full\""
  fake_zip "$t/self.zip" 0.2.0 202601031200 "$s_short" 10
  seed "$t/self.zip" "$GH_FIXTURE_DIR" "$self"
  rc=0; out=$(bash "$self/scripts/package/publish-app.sh" --allow-adhoc --home "$self_home" --zip "$t/self.zip" 2>&1) || rc=$?
  expect_rc 0 "--source 없이 스크립트가 든 저장소의 커밋으로 풀어 게시"; no_path "--source 없음 게시"
  keep="" state "$self_home" 202601031200 "$s_short"  # 이 홈에는 그대로 둘 항목이 없다($keep은 이 줄에서만 비운다)
  s_before="$(cd "$self_home/hejo_app/app-releases" && ls -A && shasum -a 256 latest.json HEJO-*.zip)"
  rc=0; out=$(bash "$self/scripts/package/publish-app.sh" --allow-adhoc --home "$self_home" --zip "$t/m-a.zip" 2>&1) || rc=$?
  expect_rc 6 "--source 없이 그 저장소에 없는 해시는 거부"; expect_out "app-commit-unknown" "--source 없음 없는 해시: 사유 종류"
  no_path "--source 없음 없는 해시"
  case "$out" in *"$s_full"*|*"$ca_full"*) bad "--source 없음 거부: 출력에 전체 해시가 있다" ;; *) pass "--source 없음 거부: 출력에 전체 해시 없음" ;; esac
  if [ "$(cd "$self_home/hejo_app/app-releases" && ls -A && shasum -a 256 latest.json HEJO-*.zip)" = "$s_before" ]; then
    pass "--source 없음 거부: 기존 릴리스 그대로"; else bad "--source 없음 거부: 기존 릴리스가 바뀌었다"; fi

  # 잠금: 다른 게시가 잠금을 쥐고 있으면 정해진 시간만 기다린 뒤 거부하고 아무것도 바꾸지 않는다
  fake_zip "$t/b.zip" 0.2.0 202601020000 "$ca" 100
  seed "$t/b.zip"
  hold_lock "$rel" 30
  rc=0; out=$(HEJO_PUBLISH_LOCK_WAIT=1 bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" --home "$home" --zip "$t/b.zip" --force 2>&1) || rc=$?
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null || true
  expect_rc 5 "잠금을 얻지 못하면 거부"; no_path "잠금 거부"; expect_out "잠금을 얻지 못했다" "잠금 거부 이유"
  state "$home" 202601030000 "$ca"
  seed "$t/c.zip"
  hold_lock "$rel" 1
  rc=0; out=$(HEJO_PUBLISH_LOCK_WAIT=20 bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" --home "$home" --zip "$t/c.zip" 2>&1) || rc=$?
  wait "$holder" 2>/dev/null || true
  expect_rc 0 "잠금이 풀리면 이어서 게시"; expect_out "다른 게시가 끝나기를 기다린다" "기다린다고 알림"

  # 동시에 둘: 하나씩 차례로 돌아 기록은 언제나 남은 압축 파일 하나를 가리킨다
  fake_zip "$t/d.zip" 0.2.0 202601040000 "$ca" 20
  fake_zip "$t/e.zip" 0.2.0 202601050000 "$ca" 30
  seed "$t/d.zip" "$t/fixture-d"
  seed "$t/e.zip" "$t/fixture-e"
  GH_FIXTURE_DIR="$t/fixture-d" bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" --home "$home" --zip "$t/d.zip" >/dev/null 2>&1 & p1=$!
  GH_FIXTURE_DIR="$t/fixture-e" bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" --home "$home" --zip "$t/e.zip" >/dev/null 2>&1 & p2=$!
  r1=0; wait "$p1" || r1=$?; r2=0; wait "$p2" || r2=$?
  if [ "$r2" -eq 0 ] && { [ "$r1" -eq 0 ] || [ "$r1" -eq 3 ]; }; then pass "동시 게시 둘(종료 코드 $r1, $r2)"; else bad "동시 게시 종료 코드 $r1, $r2"; fi
  state "$home" 202601050000 "$ca"

  # 심볼릭 링크·폴더 아닌 것은 거부하고 링크 대상을 건드리지 않는다. 같은 커밋 확인은 통과하도록 각 홈에 맞는 설치 기록과
  # 실행 기록을 둔다(홈 자체가 링크인 l4는 홈 확인에서 먼저 거부되므로 링크 대상에 기록을 두지 않는다). hejo_app이 링크인 l2는
  # 실행 기록을 읽는 단계에서 링크를 따라가지 않고 먼저 거부한다(종료 6, running-invalid. 링크 대상에 실행 기록이 맞게 있어도).
  mkdir -p "$t/target" "$t/l1/hejo_app" "$t/l2" "$t/l3/hejo_app"
  record "$t/l1" "$ca_full"; record "$t/l2" "$ca_full"; record "$t/l3" "$ca_full"
  running "$t/l1" "\"$ca_full\""; running "$t/l3" "\"$ca_full\""
  chmod 755 "$t/target"
  printf 'keep' > "$t/target/HEJO-0.0.1-202501010000.zip"
  printf '{"commit": "%s", "pid": %s, "started_at": "%s"}\n' "$ca_full" "$run_pid" "$run_at" > "$t/target/running.json"
  chmod 644 "$t/target/HEJO-0.0.1-202501010000.zip" "$t/target/running.json"
  ln -s "$t/target" "$t/l1/hejo_app/app-releases"
  ln -s "$t/target" "$t/l2/hejo_app"
  ln -s "$t/target" "$t/l4"
  printf 'f' > "$t/l3/hejo_app/app-releases"
  fake_zip "$t/a.zip" 0.2.0 202601010000 "$ca"
  seed "$t/a.zip"
  for case_home in l1 l4 l3; do
    run --home "$t/$case_home" --zip "$t/a.zip"
    expect_rc 1 "$case_home: 링크이거나 폴더가 아닌 곳은 거부"; no_path "$case_home 거부"
  done
  run --home "$t/l2" --zip "$t/a.zip"
  expect_rc 6 "l2: hejo_app이 링크면 실행 기록 단계에서 거부"; no_path "l2 거부"; expect_out "running-invalid" "hejo_app 링크: 사유 종류"
  run --home "$t/l1" --zip "$t/a.zip"; expect_out "app-releases 폴더가 심볼릭 링크라 거부한다" "릴리스 폴더 링크 거부 이유"
  run --home "$t/l4" --zip "$t/a.zip"; expect_out "Hermes 홈 폴더(--home)가 심볼릭 링크라 거부한다" "홈 링크 거부 이유"
  run --home "$t/l3" --zip "$t/a.zip"; expect_out "app-releases 폴더가 폴더가 아니다" "폴더 아님 거부 이유"
  if [ "$(ls -A "$t/target" | tr '\n' ' ')" = "HEJO-0.0.1-202501010000.zip running.json " ] && [ "$(stat -f %Lp "$t/target")" = 755 ] \
      && [ "$(stat -f %Lp "$t/target/HEJO-0.0.1-202501010000.zip")" = 644 ]; then
    pass "링크 대상 폴더와 그 안의 압축 파일은 그대로"; else bad "링크 대상 폴더가 바뀌었다"; fi

  mkdir -p "$t/env-home"
  record "$t/env-home" "$ca_full"; running "$t/env-home" "\"$ca_full\""
  rc=0; out=$(HERMES_HOME="$t/env-home" bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --source "$repo" --zip "$t/a.zip" 2>&1) || rc=$?
  keep=""
  expect_rc 0 "--home 없이 \$HERMES_HOME에 게시"; no_path "\$HERMES_HOME"; state "$t/env-home" 202601010000 "$ca"

  # 지금 시각 + 9분까지는 받는다(여유 10분)
  fake_zip "$t/soon.zip" 0.2.0 "$(stamp 9)" "$ca"
  seed "$t/soon.zip"
  run --home "$t/env-home" --zip "$t/soon.zip"
  expect_rc 0 "지금 + 9분 빌드는 게시"

  # 고정 인증서 서명: 없으면(서명 없음·ad-hoc) --allow-adhoc 없이는 거부하고 아무것도 바꾸지 않는다. 있으면 그대로 게시한다.
  # 고정 인증서는 이 시험이 만든 임시 키체인에만 만들고(검색 목록에 넣지 않는다) 끝나면 지운다.
  local sig_home="$t/sig-home" before_list kc pw
  release_commit 0.3.0
  mkdir -p "$sig_home"
  record "$sig_home" "$ca_full"; running "$sig_home" "\"$ca_full\""
  # signed_zip <파일> <빌드> [서명 인증서 이름] : 진짜 실행 파일이 든 HEJO.app을 sign-app.sh로 서명해 묶는다(이름이 없으면 ad-hoc).
  signed_zip() {
    local stage="$t/stage-$2"
    rm -rf "$stage"
    mkdir -p "$stage/HEJO.app/Contents/MacOS"
    cp /usr/bin/true "$stage/HEJO.app/Contents/MacOS/HejoApp"
    python3 -I -c 'import plistlib, sys; open(sys.argv[1], "wb").write(plistlib.dumps({"CFBundleIdentifier": "app.hejo.HEJO", "CFBundleExecutable": "HejoApp", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0.3.0", "CFBundleVersion": sys.argv[2], "HejoBuildCommit": sys.argv[3]}))' \
      "$stage/HEJO.app/Contents/Info.plist" "$2" "$ca"
    if [ -n "${3:-}" ]; then
      HEJO_SIGNING_IDENTITY="$3" HEJO_SIGNING_KEYCHAIN="$kc" bash "$SCRIPT_DIR/sign-app.sh" "$stage/HEJO.app" >/dev/null
    else
      bash "$SCRIPT_DIR/sign-app.sh" "$stage/HEJO.app" >/dev/null
    fi
    /usr/bin/ditto -c -k --keepParent "$stage/HEJO.app" "$1"
  }
  fake_zip "$t/unsigned.zip" 0.3.0 202601060000 "$ca"
  run_strict --home "$sig_home" --zip "$t/unsigned.zip"
  expect_rc 1 "서명 없는 압축 파일은 --allow-adhoc 없이 거부"; no_path "서명 없음 거부"
  expect_out "고정 인증서로 서명되어 있지 않다" "서명 없음 거부 이유"; expect_out "--allow-adhoc" "넘기는 옵션을 알림"
  if [ ! -e "$sig_home/hejo_app/app-releases/latest.json" ]; then pass "거부하면 아무것도 게시하지 않는다"; else bad "거부했는데 기록이 생겼다"; fi
  if command -v codesign >/dev/null 2>&1 && command -v security >/dev/null 2>&1 && [ -x /usr/bin/openssl ]; then
    signed_zip "$t/adhoc.zip" 202601060000
    seed "$t/adhoc.zip"
    run_strict --home "$sig_home" --zip "$t/adhoc.zip"
    expect_rc 1 "ad-hoc 서명 압축 파일은 --allow-adhoc 없이 거부"; expect_out "설치된 앱은 같은 인증서로 서명된 업데이트만 받으므로" "ad-hoc 거부 이유"
    run_strict --home "$sig_home" --zip "$t/adhoc.zip" --allow-adhoc
    expect_rc 0 "--allow-adhoc이면 ad-hoc 압축 파일도 게시"; expect_out "주의: 고정 인증서 서명이 없는" "ad-hoc 게시를 주의로 알림"
    keep=""; state "$sig_home" 202601060000 "$ca"

    before_list="$(security list-keychains)"
    kc="$t/publish-test.keychain-db"
    pw="$(/usr/bin/openssl rand -hex 24)"
    if security create-keychain -p "$pw" "$kc" >/dev/null 2>&1; then
      security set-keychain-settings "$kc" >/dev/null 2>&1
      security unlock-keychain -p "$pw" "$kc" >/dev/null 2>&1
      local signer="HEJO Publish Test $(/usr/bin/openssl rand -hex 4)"
      if bash "$SCRIPT_DIR/make-signing-identity.sh" --name "$signer" --keychain "$kc" --days 2 >/dev/null 2>&1; then
        signed_zip "$t/identity.zip" 202601070000 "$signer"
        seed "$t/identity.zip"
        run_strict --home "$sig_home" --zip "$t/identity.zip"
        expect_rc 0 "고정 인증서로 서명한 압축 파일은 옵션 없이 게시"; no_path "고정 서명 게시"
        case "$out" in *"$signer"*|*"주의"*) bad "고정 서명 게시 출력에 인증서 이름이나 주의가 있다" ;; *) pass "고정 서명 게시 출력에 인증서 이름·주의 없음" ;; esac
        state "$sig_home" 202601070000 "$ca"
      else
        bad "임시 키체인에 서명 인증서를 만들지 못했다"
      fi
      security delete-keychain "$kc" >/dev/null 2>&1 || bad "임시 키체인을 지우지 못했다"
    else
      bad "임시 키체인을 만들지 못했다"
    fi
    if [ "$(security list-keychains)" = "$before_list" ] && [ ! -e "$kc" ]; then pass "키체인 검색 목록이 그대로이고 임시 키체인이 남지 않았다"
    else bad "키체인 검색 목록이 바뀌었거나 임시 키체인이 남았다"; fi
  else
    echo "건너뜀: codesign·security·/usr/bin/openssl이 없어 진짜 서명 게시 시험을 하지 않았다"
  fi

  run --bogus
  expect_rc 2 "모르는 인자는 사용법 오류"

  if [ "$fails" -eq 0 ]; then echo "publish-app.sh 자체 시험 통과"; return 0; fi
  echo "publish-app.sh 자체 시험 실패: ${fails}개" >&2
  return 1
}

# -- 인자 ----------------------------------------------------------------------------------------------------------
HOME_DIR="${HERMES_HOME:-$HOME/.hermes}"
SOURCE_REPO="$REPO_ROOT"
ZIP=""
FORCE=0
ALLOW_ADHOC=0

while [ $# -gt 0 ]; do
  case "$1" in
    --self-test) self_test; exit $? ;;
    --home)   [ $# -ge 2 ] || { usage; exit 2; }; HOME_DIR="$2"; shift 2 ;;
    --source) [ $# -ge 2 ] || { usage; exit 2; }; SOURCE_REPO="$2"; shift 2 ;;
    --zip)    [[ -n "${2:-}" && "$2" != --* ]] || { usage; exit 2; }; ZIP="$2"; shift 2 ;;
    --force)  FORCE=1; shift ;;
    --allow-adhoc) ALLOW_ADHOC=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done

[ -n "$ZIP" ] || { usage; exit 2; }
[ -d "$HOME_DIR" ] || die "Hermes 홈 폴더가 없다(--home 또는 \$HERMES_HOME 확인)"
[ -f "$ZIP" ] || die "압축 파일이 없다"
umask 077
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/hejo-publish-input.XXXXXX")" || die "임시 폴더를 만들지 못했다"
trap 'rm -rf "$STAGE"' EXIT
cat 2>/dev/null < "$ZIP" > "$STAGE/input.zip" || die "게시할 압축 파일을 복사하지 못했다"
require_identity_signature "$STAGE/input.zip" "$ALLOW_ADHOC"
publish_zip "$HOME_DIR" "$STAGE/input.zip" "$FORCE" "$SOURCE_REPO"
