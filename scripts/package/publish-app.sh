#!/usr/bin/env bash
# HEJO.app 압축 파일을 서버의 현재 릴리스로 게시한다(앱 자체 갱신, 계약 6절·10절). 사용법:
#   publish-app.sh [--home <HERMES_HOME>] [--out <출력 폴더>] [--source <저장소 사본 경로>] [--zip <압축 파일>] [--force]
#   publish-app.sh --self-test     임시 홈과 가짜 압축 파일로 이 스크립트 자체를 시험한다(swift 빌드 없음)
# 하는 일:
#   1. --zip이 없으면 make-zip.sh --out <출력 폴더>(기본 <저장소>/dist)로 압축 파일을 만들거나(HEJO.app이 이미 있으면 그것을 묶음)
#      그 결과 HEJO-<버전>-<빌드>.zip을 쓴다.
#   2. 버전·빌드·커밋은 압축 파일 안의 HEJO.app/Contents/Info.plist에서 읽는다(CFBundleShortVersionString·CFBundleVersion·
#      HejoBuildCommit). 그래서 게시 기록은 언제나 압축 파일의 내용과 맞는다.
#   3. <HERMES_HOME>/hejo_app/app-releases/(폴더 700, 파일 600)에 HEJO-<버전>-<빌드>.zip으로 복사하고 latest.json
#      {version, build, commit, size, sha256, file}을 원자적 이름 바꾸기로 갈아 끼운 뒤 다른 압축 파일을 모두 지운다.
#   이미 게시된 빌드가 더 크면(숫자 비교) 거부한다(--force로 덮어씀). 같은 빌드는 다시 게시한다.
# --home 기본값은 $HERMES_HOME, 없으면 $HOME/.hermes. Hermes 홈 아래 경로는 출력하지 않는다(폴더 이름 app-releases만).
# 종료 코드: 0 게시함, 1 오류, 2 사용법, 3 더 새 빌드가 이미 게시되어 거부함.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

die() { echo "publish-app.sh: 오류: $*" >&2; exit 1; }
usage() { echo "사용법: publish-app.sh [--home <HERMES_HOME>] [--out <출력 폴더>] [--source <저장소 사본 경로>] [--zip <압축 파일>] [--force] | --self-test" >&2; }

# publish_zip <HERMES_HOME> <압축 파일> <force 0|1> : 게시한다. 출력에 경로를 쓰지 않는다.
publish_zip() {
  command -v python3 >/dev/null 2>&1 || die "필요한 도구가 없다: python3"
  python3 -I - "$1" "$2" "$3" <<'PY'
import hashlib, json, os, plistlib, re, secrets, stat, sys, zipfile

MAX_BYTES = 209715200
FOLDER_NAME = "app-releases"
home, source, force = sys.argv[1], sys.argv[2], sys.argv[3] == "1"


def fail(message, code=1):
    print("publish-app.sh: 오류: " + message, file=sys.stderr)
    sys.exit(code)


def read_meta(path):
    try:
        with zipfile.ZipFile(path) as zf:
            info = plistlib.loads(zf.read("HEJO.app/Contents/Info.plist"))
    except (OSError, zipfile.BadZipFile, KeyError, plistlib.InvalidFileException, ValueError):
        fail("압축 파일에서 HEJO.app/Contents/Info.plist를 읽지 못했다")
    version = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    commit = info.get("HejoBuildCommit", "")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9A-Za-z._-]{1,64}", version):
        fail("버전(CFBundleShortVersionString)이 올바르지 않다")
    if not isinstance(build, str) or not re.fullmatch(r"[0-9]{1,12}", build):
        fail("빌드 번호(CFBundleVersion)가 1~12자리 숫자가 아니다")
    if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{0,40}", commit):
        fail("커밋(HejoBuildCommit)이 올바르지 않다")
    return version, build, commit


def previous_build(folder):
    try:
        with open(os.path.join(folder, "latest.json"), "rb") as fh:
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
    return build


def write_new(folder, prefix, writer):
    """폴더 안 임시 파일(600)에 쓰고 fsync한 뒤 임시 이름을 돌려준다. 임시 이름은 .zip으로 끝나지 않는다."""
    tmp = os.path.join(folder, ".publish-%s-%s.tmp" % (prefix, secrets.token_hex(6)))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as out:
            result = writer(out)
            out.flush()
            os.fsync(out.fileno())
        os.chmod(tmp, 0o600)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return tmp, result


def main():
    if not os.path.isfile(source):
        fail("압축 파일이 없다")
    version, build, commit = read_meta(source)
    size = os.path.getsize(source)
    if not 1 <= size <= MAX_BYTES:
        fail("압축 파일 크기가 1바이트 이상 %d바이트 이하가 아니다" % MAX_BYTES)
    name = "HEJO-%s-%s.zip" % (version, build)

    os.umask(0o077)
    folder = os.path.join(home, "hejo_app", FOLDER_NAME)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    os.chmod(folder, 0o700)

    prev = previous_build(folder)
    if prev is not None and int(prev) > int(build) and not force:
        fail("이미 게시된 빌드 %s가 게시하려는 빌드 %s보다 새롭다(덮어쓰려면 --force)" % (prev, build), 3)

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

    tmp_zip, (sha256, copied) = write_new(folder, "zip", copy)
    if copied != size:
        os.unlink(tmp_zip)
        fail("복사하는 동안 압축 파일 크기가 바뀌었다")
    os.replace(tmp_zip, os.path.join(folder, name))

    manifest = {"version": version, "build": build, "commit": commit, "size": size, "sha256": sha256, "file": name}
    data = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
    tmp_json, _ = write_new(folder, "json", lambda out: out.write(data))
    os.replace(tmp_json, os.path.join(folder, "latest.json"))

    removed = 0
    for entry in os.listdir(folder):
        if entry in (name, "latest.json"):
            continue
        path = os.path.join(folder, entry)
        st = os.lstat(path)
        if stat.S_ISDIR(st.st_mode):
            continue
        if entry.endswith(".zip"):
            os.unlink(path)
            removed += 1
        elif entry.startswith(".publish-"):
            os.unlink(path)  # 끊긴 이전 게시의 임시 파일
    try:
        dfd = os.open(folder, os.O_RDONLY)
        try:
            os.fsync(dfd)
        finally:
            os.close(dfd)
    except OSError:
        pass

    print("게시함: 버전 %s, 빌드 %s, 커밋 %s, 크기 %d바이트" % (version, build, commit or "모름", size))
    print("sha256 %s" % sha256)
    print("보관 폴더 %s: 압축 파일 1개 남김, 이전 압축 파일 %d개 지움" % (FOLDER_NAME, removed))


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
  local home="$t/home" fails=0 out rc
  mkdir -p "$home"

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
  run() { rc=0; out=$(bash "$SCRIPT_DIR/publish-app.sh" "$@" 2>&1) || rc=$?; }
  pass() { echo "통과: $1"; }
  bad() { echo "실패: $1" >&2; fails=$((fails + 1)); }
  expect_rc() { if [ "$rc" -eq "$1" ]; then pass "$2 (종료 코드 $rc)"; else bad "$2: 종료 코드 $rc (기대 $1)"; printf '%s\n' "$out" >&2; fi; }
  no_path() { case "$out" in *"$t"*) bad "출력에 임시 경로가 있다 - $1" ;; *) pass "출력에 경로 없음 - $1" ;; esac; }
  # state <홈> <기대 빌드> <기대 커밋> : 폴더·파일 권한, 압축 파일 하나, 기록의 키·값, 플러그인 검사기가 받아들이는지
  state() {
    local msg
    if msg=$(python3 -I - "$1" "$2" "$3" "$REPO_ROOT/plugin" <<'PY'
import hashlib, json, os, stat, sys
home, build, commit, plugin = sys.argv[1:5]
folder = os.path.join(home, "hejo_app", "app-releases")
problems = []
if stat.S_IMODE(os.stat(folder).st_mode) != 0o700:
    problems.append("폴더 권한이 700이 아니다")
zips = sorted(n for n in os.listdir(folder) if n.endswith(".zip"))
others = sorted(n for n in os.listdir(folder) if not n.endswith(".zip") and n != "latest.json")
if len(zips) != 1:
    problems.append("압축 파일이 %d개" % len(zips))
if others:
    problems.append("다른 파일이 남았다")
data = json.load(open(os.path.join(folder, "latest.json")))
if set(data) != {"version", "build", "commit", "size", "sha256", "file"}:
    problems.append("기록의 키가 다르다")
if data.get("build") != build or data.get("commit") != commit:
    problems.append("기록의 빌드·커밋이 다르다")
if zips and data.get("file") != zips[0]:
    problems.append("기록의 file이 남은 압축 파일과 다르다")
if zips:
    raw = open(os.path.join(folder, zips[0]), "rb").read()
    if data.get("size") != len(raw) or data.get("sha256") != hashlib.sha256(raw).hexdigest():
        problems.append("기록의 크기·sha256이 파일과 다르다")
    if data.get("file") != "HEJO-%s-%s.zip" % (data.get("version"), build):
        problems.append("압축 파일 이름이 HEJO-<버전>-<빌드>.zip이 아니다")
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

  fake_zip "$t/a.zip" 0.1.0 202601010000 a1b2c3d
  fake_zip "$t/b.zip" 0.1.0 202601020000 e5f6a7b 100
  fake_zip "$t/c.zip" 0.2.0 202601030000 "" 10
  fake_zip "$t/bad-build.zip" 0.1.0 2026010100001 a1b2c3d
  fake_zip "$t/text-build.zip" 0.1.0 a1b2c3d a1b2c3d
  printf 'not a zip' > "$t/not.zip"

  run --home "$home" --zip "$t/a.zip"
  expect_rc 0 "첫 게시"; no_path "첫 게시"; state "$home" 202601010000 a1b2c3d

  printf 'old' > "$home/hejo_app/app-releases/HEJO-0.0.9-202512310000.zip"
  printf 'x' > "$home/hejo_app/app-releases/.publish-zip-stale.tmp"
  run --home "$home" --zip "$t/b.zip"
  expect_rc 0 "더 새 빌드 게시"; no_path "더 새 빌드 게시"; state "$home" 202601020000 e5f6a7b
  case "$out" in *"이전 압축 파일 2개 지움"*) pass "이전 압축 파일 2개를 지웠다고 알림" ;; *) bad "지운 개수 알림이 없다" ;; esac

  run --home "$home" --zip "$t/a.zip"
  expect_rc 3 "더 오래된 빌드는 거부"; no_path "거부"; state "$home" 202601020000 e5f6a7b

  run --home "$home" --zip "$t/a.zip" --force
  expect_rc 0 "--force로 더 오래된 빌드 게시"; state "$home" 202601010000 a1b2c3d

  run --home "$home" --zip "$t/a.zip"
  expect_rc 0 "같은 빌드 다시 게시"; state "$home" 202601010000 a1b2c3d

  for z in bad-build text-build not; do
    run --home "$home" --zip "$t/$z.zip"
    expect_rc 1 "올바르지 않은 압축 파일($z) 거부"; no_path "거부($z)"; state "$home" 202601010000 a1b2c3d
  done
  run --home "$home" --zip "$t/missing.zip"
  expect_rc 1 "없는 압축 파일 거부"

  run --home "$home" --zip "$t/c.zip"
  expect_rc 0 "커밋을 모르는 빌드 게시"; state "$home" 202601030000 ""

  mkdir -p "$t/env-home"
  rc=0; out=$(HERMES_HOME="$t/env-home" bash "$SCRIPT_DIR/publish-app.sh" --zip "$t/a.zip" 2>&1) || rc=$?
  expect_rc 0 "--home 없이 \$HERMES_HOME에 게시"; no_path "\$HERMES_HOME"; state "$t/env-home" 202601010000 a1b2c3d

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

while [ $# -gt 0 ]; do
  case "$1" in
    --self-test) self_test; exit $? ;;
    --home)   [ $# -ge 2 ] || { usage; exit 2; }; HOME_DIR="$2"; shift 2 ;;
    --out)    [ $# -ge 2 ] || { usage; exit 2; }; OUT="$2"; shift 2 ;;
    --source) [ $# -ge 2 ] || { usage; exit 2; }; SOURCE_ARGS=(--source "$2"); shift 2 ;;
    --zip)    [ $# -ge 2 ] || { usage; exit 2; }; ZIP="$2"; shift 2 ;;
    --force)  FORCE=1; shift ;;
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

publish_zip "$HOME_DIR" "$ZIP" "$FORCE"
