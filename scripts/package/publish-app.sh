#!/usr/bin/env bash
# HEJO.app 압축 파일을 서버의 현재 릴리스로 게시한다(앱 자체 갱신, 계약 6절·10절). 사용법:
#   publish-app.sh [--home <HERMES_HOME>] [--out <출력 폴더>] [--source <저장소 사본 경로>] [--zip <압축 파일>] [--force] [--allow-adhoc]
#   publish-app.sh --self-test     임시 홈과 가짜 압축 파일로 이 스크립트 자체를 시험한다(swift 빌드 없음, 서명은 임시 키체인만)
# 하는 일:
#   0. 압축 파일 안의 HEJO.app이 고정 인증서로 서명되어 있지 않으면(ad-hoc·서명 없음·서명 깨짐) 거부한다. 고정 서명으로 설치된
#      앱은 자기와 같은 인증서로 서명된 업데이트만 받으므로 그런 빌드를 게시하면 그 앱들은 받지 않는다. 개발·시험용으로 일부러
#      게시할 때만 --allow-adhoc을 준다. 서명한 인증서에 대해서는 latest.json에 아무것도 적지 않는다.
#   1. --zip이 없으면 make-zip.sh --out <출력 폴더>(기본 <저장소>/dist)로 압축 파일을 만들거나(HEJO.app이 이미 있으면 그것을 묶음)
#      그 결과 HEJO-<버전>-<빌드>.zip을 쓴다.
#   2. 버전·빌드·커밋은 압축 파일 안의 HEJO.app/Contents/Info.plist에서 읽는다(CFBundleShortVersionString·CFBundleVersion·
#      HejoBuildCommit). 그래서 게시 기록은 언제나 압축 파일의 내용과 맞는다.
#   3. 빌드 번호는 release_rules.py의 규칙(연도 2024~2099의 실제 있는 UTC 시각 12자리)에 맞아야 하고 지금 UTC 시각 + 10분보다
#      크면 안 된다. 개발용 0도 거부한다. 클라이언트는 더 작은 빌드를 받지 않으므로 이 두 거부는 넘기는 옵션이 없다.
#   4. <HERMES_HOME>/hejo_app/app-releases/(폴더 700, 파일 600)의 잠금 파일 .publish.lock에 배타 잠금(flock)을 걸고(기본 60초,
#      HEJO_PUBLISH_LOCK_WAIT초까지 기다림) 게시가 끝날 때까지 쥔다. 홈·hejo_app·app-releases가 심볼릭 링크이거나 지금 사용자
#      소유의 폴더가 아니면 거부한다.
#   5. 압축 파일을 지금 기록이 가리키지 않는 이름(HEJO-<버전>-<빌드>.zip, 같은 이름이 쓰이고 있으면 -<sha256 앞 8자>를 붙임)으로
#      두고 latest.json {version, build, commit, size, sha256, file}을 원자적 이름 바꾸기로 갈아 끼운 뒤, 폴더 바로 안의 일반 파일 중
#      그 이름 규칙에 맞는 이전 압축 파일만 지운다. 관계없는 항목은 두고 그 개수를 알린다.
#   이미 게시된 빌드가 더 크면 거부한다(--force로 덮어씀). 같은 빌드를 같은 바이트로 다시 게시하면 바꾸지 않고, 다른 바이트면
#   거부한다(--force로 덮어씀).
# --home 기본값은 $HERMES_HOME, 없으면 $HOME/.hermes. Hermes 홈 아래 경로는 출력하지 않는다(폴더 이름 app-releases만).
# 종료 코드: 0 게시함(또는 같은 것이 이미 게시됨), 1 오류·거부(고정 서명 없음, 빌드 번호 규칙, 미래 빌드, 링크·소유자), 2 사용법,
#   3 더 새 빌드가 이미 게시됨, 4 같은 빌드가 다른 내용으로 이미 게시됨, 5 다른 게시가 잠금을 쥐고 있음.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

die() { echo "publish-app.sh: 오류: $*" >&2; exit 1; }
usage() { echo "사용법: publish-app.sh [--home <HERMES_HOME>] [--out <출력 폴더>] [--source <저장소 사본 경로>] [--zip <압축 파일>] [--force] [--allow-adhoc] | --self-test" >&2; }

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

# publish_zip <HERMES_HOME> <압축 파일> <force 0|1> : 게시한다. 출력에 경로를 쓰지 않는다.
publish_zip() {
  command -v python3 >/dev/null 2>&1 || die "필요한 도구가 없다: python3"
  python3 -I - "$SCRIPT_DIR/release_rules.py" "$1" "$2" "$3" <<'PY'
import errno, fcntl, hashlib, importlib.util, json, os, plistlib, re, secrets, stat, sys, time, zipfile

MAX_BYTES = 209715200
FOLDER_NAME = "app-releases"
MANIFEST_NAME = "latest.json"
LOCK_NAME = ".publish.lock"
rules_path, home, source, force = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"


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
    """이전 기록이 가리키는 파일이 폴더 바로 안의 일반 파일이고 크기가 맞는가."""
    name = prev.get("file")
    if not isinstance(name, str) or not rules.is_archive_name(name):
        return False
    try:
        st = os.stat(name, dir_fd=folder_fd, follow_symlinks=False)
    except OSError:
        return False
    return stat.S_ISREG(st.st_mode) and st.st_size == prev.get("size")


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
    if copied != size:
        os.unlink(tmp_zip, dir_fd=folder_fd)
        fail("복사하는 동안 압축 파일 크기가 바뀌었다")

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
  local home="$t/home" fails=0 out rc keep="" rel
  mkdir -p "$home"
  rel="$home/hejo_app/app-releases"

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
  run() { rc=0; out=$(bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc "$@" 2>&1) || rc=$?; }
  run_strict() { rc=0; out=$(bash "$SCRIPT_DIR/publish-app.sh" "$@" 2>&1) || rc=$?; }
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

  fake_zip "$t/a.zip" 0.1.0 202601010000 a1b2c3d
  fake_zip "$t/a2.zip" 0.1.0 202601010000 a1b2c3d 70
  fake_zip "$t/a3.zip" 0.1.0 202601010000 a1b2c3d 80
  fake_zip "$t/b.zip" 0.1.0 202601020000 e5f6a7b 100
  fake_zip "$t/c.zip" 0.2.0 202601030000 "" 10
  fake_zip "$t/bad-build.zip" 0.1.0 2026010100001 a1b2c3d
  fake_zip "$t/text-build.zip" 0.1.0 a1b2c3d a1b2c3d
  printf 'not a zip' > "$t/not.zip"

  run --home "$home" --zip "$t/a.zip"
  expect_rc 0 "첫 게시"; no_path "첫 게시"; state "$home" 202601010000 a1b2c3d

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
  run --home "$home" --zip "$t/b.zip"
  expect_rc 0 "더 새 빌드 게시"; no_path "더 새 빌드 게시"; state "$home" 202601020000 e5f6a7b
  expect_out "이전 압축 파일 3개 지움, 관계없는 항목 5개는 그대로 둠" "규칙에 맞는 압축 파일 3개만 지우고 관계없는 5개는 두었다고 알림"
  if [ -e "$rel/.publish-zip-0123456789ab.tmp" ]; then bad "끊긴 게시의 임시 파일이 남았다"; else pass "끊긴 게시의 임시 파일을 지움"; fi
  if [ "$(cat "$t/outside/victim.zip")" = victim ] && [ "$(stat -f %Lp "$t/outside/victim.zip")" = 644 ] && [ -L "$rel/HEJO-0.0.8-202512300000.zip" ]; then
    pass "폴더 밖을 가리키는 링크와 그 대상은 그대로"; else bad "링크 또는 그 대상이 바뀌었다"; fi

  run --home "$home" --zip "$t/a.zip"
  expect_rc 3 "더 오래된 빌드는 거부"; no_path "거부"; state "$home" 202601020000 e5f6a7b

  run --home "$home" --zip "$t/a.zip" --force
  expect_rc 0 "--force로 더 오래된 빌드 게시"; state "$home" 202601010000 a1b2c3d

  # 같은 빌드: 같은 바이트면 바꾸지 않고, 다른 바이트면 --force 없이는 거부, --force면 다른 이름으로 둔 뒤 기록을 바꾼다
  run --home "$home" --zip "$t/a.zip"
  expect_rc 0 "같은 빌드 같은 바이트 다시 게시"; expect_out "바꾸지 않았다" "같은 바이트는 바꾸지 않았다고 알림"
  state "$home" 202601010000 a1b2c3d
  run --home "$home" --zip "$t/a2.zip"
  expect_rc 4 "같은 빌드 다른 바이트는 --force 없이 거부"; no_path "같은 빌드 거부"; state "$home" 202601010000 a1b2c3d
  expect_out "다른 내용으로 이미 게시되어 있다" "같은 빌드 거부 이유"
  a2_sha8=$(shasum -a 256 "$t/a2.zip" | cut -c1-8)
  run --home "$home" --zip "$t/a2.zip" --force
  expect_rc 0 "--force로 같은 빌드 다른 바이트 게시"; state "$home" 202601010000 a1b2c3d
  if [ -f "$rel/HEJO-0.1.0-202601010000-$a2_sha8.zip" ] && [ ! -e "$rel/HEJO-0.1.0-202601010000.zip" ]; then
    pass "새 바이트는 해시를 붙인 다른 이름, 이전 파일은 기록을 바꾼 뒤 지움"; else bad "같은 빌드 다시 게시의 파일 이름이 다르다"; fi
  run --home "$home" --zip "$t/a3.zip" --force
  expect_rc 0 "--force로 같은 빌드를 한 번 더"; state "$home" 202601010000 a1b2c3d

  # 빌드 번호 규칙: 올바른 UTC 시각 12자리, 미래(지금 + 10분 초과)는 --force로도 게시하지 않는다
  for b in 0 999999999999 202602300000 202302010000 210001010000 202601012400 202601010060 202600010000 "$(stamp 60)"; do
    fake_zip "$t/rule.zip" 0.1.0 "$b" a1b2c3d
    run --home "$home" --zip "$t/rule.zip" --force
    expect_rc 1 "빌드 $b 거부(--force로도)"; no_path "빌드 $b 거부"; state "$home" 202601010000 a1b2c3d
  done
  fake_zip "$t/rule.zip" 0.1.0 "$(stamp 60)" a1b2c3d
  run --home "$home" --zip "$t/rule.zip"
  expect_out "보다 미래다" "미래 빌드 거부 이유"
  fake_zip "$t/rule.zip" 0.1.0 0 a1b2c3d
  run --home "$home" --zip "$t/rule.zip"
  expect_out "빌드 번호 0(개발용 빌드)은 게시하지 않는다" "빌드 0 거부 이유"
  fake_zip "$t/rule.zip" 0.1.0 202602300000 a1b2c3d
  run --home "$home" --zip "$t/rule.zip"
  expect_out "실제 있는 날짜" "없는 날짜 거부 이유"

  for z in bad-build text-build not; do
    run --home "$home" --zip "$t/$z.zip"
    expect_rc 1 "올바르지 않은 압축 파일($z) 거부"; no_path "거부($z)"; state "$home" 202601010000 a1b2c3d
  done
  run --home "$home" --zip "$t/missing.zip"
  expect_rc 1 "없는 압축 파일 거부"

  run --home "$home" --zip "$t/c.zip"
  expect_rc 0 "커밋을 모르는 빌드 게시"; state "$home" 202601030000 ""

  # 잠금: 다른 게시가 잠금을 쥐고 있으면 정해진 시간만 기다린 뒤 거부하고 아무것도 바꾸지 않는다
  hold_lock "$rel" 30
  rc=0; out=$(HEJO_PUBLISH_LOCK_WAIT=1 bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --home "$home" --zip "$t/b.zip" --force 2>&1) || rc=$?
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null || true
  expect_rc 5 "잠금을 얻지 못하면 거부"; no_path "잠금 거부"; expect_out "잠금을 얻지 못했다" "잠금 거부 이유"
  state "$home" 202601030000 ""
  hold_lock "$rel" 1
  rc=0; out=$(HEJO_PUBLISH_LOCK_WAIT=20 bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --home "$home" --zip "$t/c.zip" 2>&1) || rc=$?
  wait "$holder" 2>/dev/null || true
  expect_rc 0 "잠금이 풀리면 이어서 게시"; expect_out "다른 게시가 끝나기를 기다린다" "기다린다고 알림"

  # 동시에 둘: 하나씩 차례로 돌아 기록은 언제나 남은 압축 파일 하나를 가리킨다
  fake_zip "$t/d.zip" 0.2.0 202601040000 d1d1d1d 20
  fake_zip "$t/e.zip" 0.2.0 202601050000 e1e1e1e 30
  bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --home "$home" --zip "$t/d.zip" >/dev/null 2>&1 & p1=$!
  bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --home "$home" --zip "$t/e.zip" >/dev/null 2>&1 & p2=$!
  r1=0; wait "$p1" || r1=$?; r2=0; wait "$p2" || r2=$?
  if [ "$r2" -eq 0 ] && { [ "$r1" -eq 0 ] || [ "$r1" -eq 3 ]; }; then pass "동시 게시 둘(종료 코드 $r1, $r2)"; else bad "동시 게시 종료 코드 $r1, $r2"; fi
  state "$home" 202601050000 e1e1e1e

  # 심볼릭 링크·폴더 아닌 것은 거부하고 링크 대상을 건드리지 않는다
  mkdir -p "$t/target" "$t/l1/hejo_app" "$t/l2" "$t/l3/hejo_app"
  chmod 755 "$t/target"
  printf 'keep' > "$t/target/HEJO-0.0.1-202501010000.zip"
  chmod 644 "$t/target/HEJO-0.0.1-202501010000.zip"
  ln -s "$t/target" "$t/l1/hejo_app/app-releases"
  ln -s "$t/target" "$t/l2/hejo_app"
  ln -s "$t/target" "$t/l4"
  printf 'f' > "$t/l3/hejo_app/app-releases"
  for case_home in l1 l2 l4 l3; do
    run --home "$t/$case_home" --zip "$t/a.zip"
    expect_rc 1 "$case_home: 링크이거나 폴더가 아닌 곳은 거부"; no_path "$case_home 거부"
  done
  run --home "$t/l1" --zip "$t/a.zip"; expect_out "app-releases 폴더가 심볼릭 링크라 거부한다" "릴리스 폴더 링크 거부 이유"
  run --home "$t/l2" --zip "$t/a.zip"; expect_out "hejo_app 폴더가 심볼릭 링크라 거부한다" "hejo_app 링크 거부 이유"
  run --home "$t/l4" --zip "$t/a.zip"; expect_out "Hermes 홈 폴더(--home)가 심볼릭 링크라 거부한다" "홈 링크 거부 이유"
  run --home "$t/l3" --zip "$t/a.zip"; expect_out "app-releases 폴더가 폴더가 아니다" "폴더 아님 거부 이유"
  if [ "$(ls -A "$t/target")" = "HEJO-0.0.1-202501010000.zip" ] && [ "$(stat -f %Lp "$t/target")" = 755 ] \
      && [ "$(stat -f %Lp "$t/target/HEJO-0.0.1-202501010000.zip")" = 644 ]; then
    pass "링크 대상 폴더와 그 안의 압축 파일은 그대로"; else bad "링크 대상 폴더가 바뀌었다"; fi

  mkdir -p "$t/env-home"
  rc=0; out=$(HERMES_HOME="$t/env-home" bash "$SCRIPT_DIR/publish-app.sh" --allow-adhoc --zip "$t/a.zip" 2>&1) || rc=$?
  keep=""
  expect_rc 0 "--home 없이 \$HERMES_HOME에 게시"; no_path "\$HERMES_HOME"; state "$t/env-home" 202601010000 a1b2c3d

  # 지금 시각 + 9분까지는 받는다(여유 10분)
  fake_zip "$t/soon.zip" 0.1.0 "$(stamp 9)" a1b2c3d
  run --home "$t/env-home" --zip "$t/soon.zip"
  expect_rc 0 "지금 + 9분 빌드는 게시"

  # 고정 인증서 서명: 없으면(서명 없음·ad-hoc) --allow-adhoc 없이는 거부하고 아무것도 바꾸지 않는다. 있으면 그대로 게시한다.
  # 고정 인증서는 이 시험이 만든 임시 키체인에만 만들고(검색 목록에 넣지 않는다) 끝나면 지운다.
  local sig_home="$t/sig-home" before_list kc pw
  mkdir -p "$sig_home"
  # signed_zip <파일> <빌드> [서명 인증서 이름] : 진짜 실행 파일이 든 HEJO.app을 sign-app.sh로 서명해 묶는다(이름이 없으면 ad-hoc).
  signed_zip() {
    local stage="$t/stage-$2"
    rm -rf "$stage"
    mkdir -p "$stage/HEJO.app/Contents/MacOS"
    cp /usr/bin/true "$stage/HEJO.app/Contents/MacOS/HejoApp"
    python3 -I -c 'import plistlib, sys; open(sys.argv[1], "wb").write(plistlib.dumps({"CFBundleIdentifier": "app.hejo.HEJO", "CFBundleExecutable": "HejoApp", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0.3.0", "CFBundleVersion": sys.argv[2], "HejoBuildCommit": "abcdef0"}))' \
      "$stage/HEJO.app/Contents/Info.plist" "$2"
    if [ -n "${3:-}" ]; then
      HEJO_SIGNING_IDENTITY="$3" HEJO_SIGNING_KEYCHAIN="$kc" bash "$SCRIPT_DIR/sign-app.sh" "$stage/HEJO.app" >/dev/null
    else
      bash "$SCRIPT_DIR/sign-app.sh" "$stage/HEJO.app" >/dev/null
    fi
    /usr/bin/ditto -c -k --keepParent "$stage/HEJO.app" "$1"
  }
  fake_zip "$t/unsigned.zip" 0.3.0 202601060000 abcdef0
  run_strict --home "$sig_home" --zip "$t/unsigned.zip"
  expect_rc 1 "서명 없는 압축 파일은 --allow-adhoc 없이 거부"; no_path "서명 없음 거부"
  expect_out "고정 인증서로 서명되어 있지 않다" "서명 없음 거부 이유"; expect_out "--allow-adhoc" "넘기는 옵션을 알림"
  if [ ! -e "$sig_home/hejo_app/app-releases/latest.json" ]; then pass "거부하면 아무것도 게시하지 않는다"; else bad "거부했는데 기록이 생겼다"; fi
  if command -v codesign >/dev/null 2>&1 && command -v security >/dev/null 2>&1 && [ -x /usr/bin/openssl ]; then
    signed_zip "$t/adhoc.zip" 202601060000
    run_strict --home "$sig_home" --zip "$t/adhoc.zip"
    expect_rc 1 "ad-hoc 서명 압축 파일은 --allow-adhoc 없이 거부"; expect_out "설치된 앱은 같은 인증서로 서명된 업데이트만 받으므로" "ad-hoc 거부 이유"
    run_strict --home "$sig_home" --zip "$t/adhoc.zip" --allow-adhoc
    expect_rc 0 "--allow-adhoc이면 ad-hoc 압축 파일도 게시"; expect_out "주의: 고정 인증서 서명이 없는" "ad-hoc 게시를 주의로 알림"
    keep=""; state "$sig_home" 202601060000 abcdef0

    before_list="$(security list-keychains)"
    kc="$t/publish-test.keychain-db"
    pw="$(/usr/bin/openssl rand -hex 24)"
    if security create-keychain -p "$pw" "$kc" >/dev/null 2>&1; then
      security set-keychain-settings "$kc" >/dev/null 2>&1
      security unlock-keychain -p "$pw" "$kc" >/dev/null 2>&1
      local signer="HEJO Publish Test $(/usr/bin/openssl rand -hex 4)"
      if bash "$SCRIPT_DIR/make-signing-identity.sh" --name "$signer" --keychain "$kc" --days 2 >/dev/null 2>&1; then
        signed_zip "$t/identity.zip" 202601070000 "$signer"
        run_strict --home "$sig_home" --zip "$t/identity.zip"
        expect_rc 0 "고정 인증서로 서명한 압축 파일은 옵션 없이 게시"; no_path "고정 서명 게시"
        case "$out" in *"$signer"*|*"주의"*) bad "고정 서명 게시 출력에 인증서 이름이나 주의가 있다" ;; *) pass "고정 서명 게시 출력에 인증서 이름·주의 없음" ;; esac
        state "$sig_home" 202601070000 abcdef0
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
OUT=""
SOURCE_ARGS=()
ZIP=""
FORCE=0
ALLOW_ADHOC=0

while [ $# -gt 0 ]; do
  case "$1" in
    --self-test) self_test; exit $? ;;
    --home)   [ $# -ge 2 ] || { usage; exit 2; }; HOME_DIR="$2"; shift 2 ;;
    --out)    [ $# -ge 2 ] || { usage; exit 2; }; OUT="$2"; shift 2 ;;
    --source) [ $# -ge 2 ] || { usage; exit 2; }; SOURCE_ARGS=(--source "$2"); shift 2 ;;
    --zip)    [ $# -ge 2 ] || { usage; exit 2; }; ZIP="$2"; shift 2 ;;
    --force)  FORCE=1; shift ;;
    --allow-adhoc) ALLOW_ADHOC=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done

[ -d "$HOME_DIR" ] || die "Hermes 홈 폴더가 없다(--home 또는 \$HERMES_HOME 확인)"

if [ -z "$ZIP" ]; then
  [ -n "$OUT" ] || OUT="$REPO_ROOT/dist"
  bash "$SCRIPT_DIR/make-zip.sh" --out "$OUT" ${SOURCE_ARGS[@]+"${SOURCE_ARGS[@]}"} || die "압축 파일을 만들지 못했다"
  OUT="$(cd "$OUT" && pwd)"
  PLIST="$OUT/HEJO.app/Contents/Info.plist"
  VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")" || die "Info.plist에서 버전을 읽지 못했다"
  BUILD="$(plutil -extract CFBundleVersion raw -o - "$PLIST")" || die "Info.plist에서 빌드 번호를 읽지 못했다"
  ZIP="$OUT/HEJO-$VERSION-$BUILD.zip"
  [ -f "$ZIP" ] || die "만든 압축 파일을 찾지 못했다: HEJO-$VERSION-$BUILD.zip"
fi

[ -f "$ZIP" ] || die "압축 파일이 없다"
require_identity_signature "$ZIP" "$ALLOW_ADHOC"
publish_zip "$HOME_DIR" "$ZIP" "$FORCE"
