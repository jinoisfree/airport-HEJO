#!/usr/bin/env bash
# 빌드 Mac에 HEJO 코드 서명용 자체 서명 인증서(개인 키 포함)를 한 번 만든다. 사용법:
#   make-signing-identity.sh [--name "HEJO Local Signing"] [--keychain <키체인 파일>] [--days 3650]
#   make-signing-identity.sh --self-test     임시 키체인만 써서 이 스크립트와 sign-app.sh를 시험한다
# 하는 일: /usr/bin/openssl로 RSA 2048 키와 인증서(키 용도 digitalSignature, 확장 키 용도 codeSigning, CA 아님)를 만들어
#   로그인 키체인(또는 --keychain)에 넣는다. 개인 키는 codesign만 쓸 수 있게 넣는다(-T /usr/bin/codesign).
#   키 재료는 권한 700인 임시 폴더에만 잠깐 두고, 끝나면(실패해도) 0으로 덮어쓴 뒤 지운다.
# 하지 않는 일: 키체인 검색 목록·기본 키체인·신뢰 설정·파티션 목록을 바꾸지 않고, 로그인 암호를 묻거나 다루지 않는다.
# 같은 이름의 서명 인증서가 이미 있으면 만들지 않는다. 출력에 인증서 해시·키체인 경로를 쓰지 않는다.
# 종료 코드: 0 만듦(자체 시험 통과), 1 오류·거부, 2 사용법.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPENSSL=/usr/bin/openssl

die() { echo "make-signing-identity.sh: 오류: $*" >&2; exit 1; }
usage() { echo "사용법: make-signing-identity.sh [--name <이름>] [--keychain <키체인 파일>] [--days <일 수>] | --self-test" >&2; }

# identity_count <이름> [키체인...] : 그 이름(글자 그대로)의 코드 서명 인증서 수. 키체인을 주지 않으면 기본 검색 목록.
identity_count() {
  local name="$1"
  shift
  security find-identity -p codesigning "$@" 2>/dev/null \
    | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(.*)"( \([^"]*\))?$/\1 \2/p' \
    | while read -r hash found; do if [ "$found" = "$name" ]; then echo "$hash"; fi; done \
    | sort -u | grep -c . || true
}

WORK=""
# 임시 키 재료를 0으로 덮어쓴 뒤 지운다(EXIT·INT·TERM).
wipe_work() {
  [ -n "$WORK" ] && [ -d "$WORK" ] || return 0
  local f size
  for f in "$WORK"/*; do
    [ -f "$f" ] || continue
    size=$(wc -c < "$f" | tr -d ' ')
    [ "$size" -gt 0 ] && dd if=/dev/zero of="$f" bs="$size" count=1 conv=notrunc >/dev/null 2>&1 || true
  done
  rm -rf "$WORK"
  WORK=""
}

# create_identity <이름> <키체인 파일> <일 수> : 이름 검사 없이 만들어 넣는다(자체 시험이 같은 이름 둘을 만들 때도 쓴다).
create_identity() {
  local name="$1" keychain="$2" days="$3"
  umask 077
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/hejo-signing-id.XXXXXX")" || die "임시 폴더를 만들지 못했다"
  chmod 700 "$WORK"
  trap wipe_work EXIT
  trap 'wipe_work; exit 1' INT TERM
  cat > "$WORK/req.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF
  "$OPENSSL" genrsa -out "$WORK/key.pem" 2048 >/dev/null 2>&1 || die "openssl로 RSA 키를 만들지 못했다"
  # security import는 PKCS#1 형식(첫 줄이 "BEGIN RSA PRIVATE KEY")의 키를 받는다(PKCS#8 "BEGIN PRIVATE KEY"는 받지 않는다).
  case "$(head -n 1 "$WORK/key.pem")" in *"BEGIN RSA PRIVATE KEY"*) ;; *) die "openssl이 만든 키 형식이 예상과 다르다" ;; esac
  "$OPENSSL" req -x509 -new -key "$WORK/key.pem" -out "$WORK/cert.pem" -days "$days" -sha256 -config "$WORK/req.cnf" >/dev/null 2>&1 \
    || die "openssl로 인증서를 만들지 못했다"
  security import "$WORK/key.pem" -k "$keychain" -t priv -f openssl -T /usr/bin/codesign >/dev/null 2>&1 \
    || die "개인 키를 키체인에 넣지 못했다(키체인이 잠겨 있으면 먼저 연다)"
  security import "$WORK/cert.pem" -k "$keychain" -t cert -f pemseq >/dev/null 2>&1 \
    || die "인증서를 키체인에 넣지 못했다(개인 키는 이미 들어갔다. 키체인 접근에서 지운 뒤 다시 실행한다)"
  wipe_work
  trap - EXIT INT TERM
}

login_keychain() {
  security login-keychain 2>/dev/null | sed -nE 's/^ *"(.*)"$/\1/p' | head -n 1
}

make_identity() {
  local name="$1" keychain="$2" days="$3"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9\ ._-]{0,63}$ ]] || die "이름은 영문·숫자로 시작하고 영문·숫자·공백·.·_·-만 쓴 64자 이하여야 한다"
  [[ "$days" =~ ^[0-9]{1,5}$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 36500 ] || die "--days는 1~36500이어야 한다"
  [ -x "$OPENSSL" ] || die "필요한 도구가 없다: $OPENSSL"
  command -v security >/dev/null 2>&1 || die "필요한 도구가 없다: security"
  if [ -z "$keychain" ]; then
    keychain="$(login_keychain)"
    [ -n "$keychain" ] || die "로그인 키체인을 찾지 못했다(--keychain으로 정한다)"
  fi
  [ -f "$keychain" ] || die "키체인 파일이 없다"
  if [ "$(identity_count "$name" "$keychain")" -ne 0 ] || [ "$(identity_count "$name")" -ne 0 ]; then
    echo "make-signing-identity.sh: 오류: 이름이 \"$name\"인 서명 인증서가 이미 있어 만들지 않았다." >&2
    echo "  새로 만들려면 먼저 백업(키체인 접근에서 내보내기)한 뒤 지운다: security delete-identity -c \"$name\" [키체인 파일]" >&2
    echo "  지우면 그 인증서로 서명된 설치된 앱은 자동 업데이트를 받지 못해 한 번 손으로 다시 설치해야 한다." >&2
    exit 1
  fi
  create_identity "$name" "$keychain" "$days"
  [ "$(identity_count "$name" "$keychain")" -eq 1 ] || die "넣은 서명 인증서를 다시 찾지 못했다"
  cat <<EOF
서명 인증서를 만들어 키체인에 넣었다: "$name" (RSA 2048, ${days}일)
다음 단계:
  1. 빌드할 때 이 이름을 알려 준다: export HEJO_SIGNING_IDENTITY="$name"
     (로그인 키체인이 아닌 곳에 넣었으면 HEJO_SIGNING_KEYCHAIN에 그 키체인 파일도 정한다)
     그 뒤 bash scripts/package/build-app.sh 가 이 인증서로 서명하고 "서명: 고정 인증서"라고 알린다.
  2. codesign이 이 키를 처음 쓸 때 키체인 접근 확인창이 뜰 수 있다.
     "항상 허용": 다음부터 묻지 않아 빌드가 사람 없이 돈다.  "허용": 이번 한 번만이라 빌드할 때마다 묻는다.
  3. 키체인 접근 앱에서 이 인증서(개인 키 포함)를 .p12로 내보내 안전한 곳에 백업한다.
     잃어버리면 이 인증서로 서명된 설치된 앱은 자동 업데이트를 받지 못해, 새 인증서로 만든 앱을 한 번 손으로 다시 설치해야 한다.
EOF
}

# -- 자체 시험 ------------------------------------------------------------------------------------------------------
# 격리된 시험 홈은 기본·로그인 키체인이 없을 수 있다. 이 상태도 전후 비교한다.
keychain_snapshot() {
  local result
  if result=$(LC_ALL=C security "$1" 2>&1); then
    printf 'present:%s\n' "$result"
  else
    case "$1:$result" in
      "default-keychain:security: SecKeychainCopyDefault: A default keychain could not be found."|\
      "login-keychain:security: SecKeychainCopyLogin: The specified keychain could not be found.")
        printf 'absent\n' ;;
      *) return 1 ;;
    esac
  fi
}

self_test() {
  # t·kc는 끝날 때 도는 정리(trap)가 읽으므로 local이 아니다.
  local fails=0 pw out rc before_list before_default before_login name1 name2 hash1 dr
  t="$(mktemp -d "${TMPDIR:-/tmp}/hejo-signing-test.XXXXXX")"
  chmod 700 "$t"
  kc="$t/self-test.keychain-db"
  pass() { echo "통과: $1"; }
  bad() { echo "실패: $1" >&2; fails=$((fails + 1)); }
  cleanup_test() {
    if [ -e "${kc:-}" ]; then security delete-keychain "$kc" >/dev/null 2>&1 || true; fi
    if [ -n "${t:-}" ]; then rm -rf "$t"; fi
  }
  trap cleanup_test EXIT
  trap 'cleanup_test; exit 1' INT TERM

  before_list="$(security list-keychains)"
  before_default="$(keychain_snapshot default-keychain)"
  before_login="$(keychain_snapshot login-keychain)"

  pw="$("$OPENSSL" rand -hex 24)"
  security create-keychain -p "$pw" "$kc" >/dev/null 2>&1 || { echo "임시 키체인을 만들지 못했다" >&2; return 1; }
  security set-keychain-settings "$kc" >/dev/null 2>&1   # 임시 키체인만: 시험 중 저절로 잠기지 않게
  security unlock-keychain -p "$pw" "$kc" >/dev/null 2>&1 || { bad "임시 키체인을 열지 못했다"; }
  if [ "$(security list-keychains)" = "$before_list" ]; then pass "임시 키체인을 만들어도 검색 목록은 그대로"; else bad "임시 키체인이 검색 목록에 들어갔다"; fi

  name1="HEJO Self Test $("$OPENSSL" rand -hex 4)"
  name2="HEJO Self Test $("$OPENSSL" rand -hex 4) B"
  mkdir -p "$t/tmp"
  run() { rc=0; out=$(TMPDIR="$t/tmp" bash "$SCRIPT_DIR/make-signing-identity.sh" "$@" 2>&1) || rc=$?; }
  sign() { rc=0; out=$(bash "$SCRIPT_DIR/sign-app.sh" "$@" 2>&1) || rc=$?; }
  fake_app() {
    mkdir -p "$1/Contents/MacOS"
    cp /usr/bin/true "$1/Contents/MacOS/HejoApp"
    cat > "$1/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.hejo.HEJO</string>
  <key>CFBundleExecutable</key><string>HejoApp</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  }
  satisfies() { codesign --verify --deep --strict -R "$t/first.req" "$1" >/dev/null 2>&1; }

  run --name "$name1" --keychain "$kc"
  if [ "$rc" -eq 0 ]; then pass "첫 인증서 만들기"; else bad "첫 인증서 만들기: 종료 코드 $rc"; printf '%s\n' "$out" >&2; fi
  case "$out" in *"항상 허용"*"허용"*"백업"*) pass "다음 단계 안내(항상 허용·허용·백업)" ;; *) bad "다음 단계 안내가 없다" ;; esac
  case "$out" in *"$t"*) bad "출력에 키체인 경로가 있다" ;; *) pass "출력에 키체인 경로 없음" ;; esac
  if [ -z "$(ls -A "$t/tmp")" ]; then pass "임시 키 재료가 남지 않았다"; else bad "임시 폴더에 키 재료가 남았다"; fi
  if [ "$(identity_count "$name1" "$kc")" -eq 1 ]; then pass "임시 키체인에 서명 인증서 하나"; else bad "임시 키체인의 서명 인증서 수가 1이 아니다"; fi
  hash1="$(security find-certificate -c "$name1" -Z "$kc" 2>/dev/null | sed -nE 's/^SHA-1 hash: ([0-9A-F]{40})$/\1/p' | head -n 1)"
  [ -n "$hash1" ] && pass "인증서 SHA-1을 따로 읽음" || bad "인증서 SHA-1을 읽지 못했다"
  if "$OPENSSL" x509 -noout -text -in <(security find-certificate -c "$name1" -p "$kc") 2>/dev/null \
      | tr -d '\n' | grep -q "Extended Key Usage: critical *Code Signing"; then
    pass "인증서의 확장 키 용도는 codeSigning"; else bad "인증서에 codeSigning 확장 키 용도가 없다"; fi

  run --name "$name1" --keychain "$kc"
  if [ "$rc" -eq 1 ]; then pass "같은 이름은 거부(종료 코드 1)"; else bad "같은 이름 거부: 종료 코드 $rc"; fi
  case "$out" in *"security delete-identity -c"*) pass "지우는 방법을 알림" ;; *) bad "지우는 방법 안내가 없다" ;; esac
  run --name 'bad"name' --keychain "$kc"
  [ "$rc" -eq 1 ] && pass "허용하지 않는 글자의 이름은 거부" || bad "이상한 이름 거부: 종료 코드 $rc"
  run --name "$name2" --keychain "$t/missing.keychain-db"
  [ "$rc" -eq 1 ] && pass "없는 키체인 파일은 거부" || bad "없는 키체인 거부: 종료 코드 $rc"
  run --bogus
  [ "$rc" -eq 2 ] && pass "모르는 인자는 사용법 오류" || bad "모르는 인자: 종료 코드 $rc"
  run --name "$name2" --keychain "$kc" --days 30
  [ "$rc" -eq 0 ] && pass "두 번째 인증서 만들기" || bad "두 번째 인증서: 종료 코드 $rc"

  # 첫 빌드: 지정 요구 사항은 번들 ID와 서명 인증서의 SHA-1만 본다.
  fake_app "$t/first/HEJO.app"
  HEJO_SIGNING_IDENTITY="$name1" HEJO_SIGNING_KEYCHAIN="$kc" sign "$t/first/HEJO.app"
  if [ "$rc" -eq 0 ] && [ "$out" = "서명: 고정 인증서" ]; then pass "고정 인증서 서명은 종류 한 줄만 알림"; else bad "고정 인증서 서명: 종료 코드 $rc, 출력 '$out'"; fi
  case "$out" in *"$name1"*|*"$hash1"*) bad "서명 출력에 인증서 이름·해시가 있다" ;; *) pass "서명 출력에 인증서 이름·해시 없음" ;; esac
  dr="$(codesign -d -r- "$t/first/HEJO.app" 2>/dev/null | sed -n 's/^designated => //p')"
  local lower
  lower="$(printf '%s' "$hash1" | tr 'A-F' 'a-f')"
  if [ "$dr" = "identifier \"app.hejo.HEJO\" and certificate leaf = H\"$lower\"" ]; then
    pass "지정 요구 사항: identifier \"app.hejo.HEJO\" and certificate leaf = H\"<SHA-1>\""; else bad "지정 요구 사항이 다르다: $dr"; fi
  printf '%s\n' "$dr" > "$t/first.req"
  HEJO_SIGNING_IDENTITY="$name1" HEJO_SIGNING_KEYCHAIN="$kc" sign --show-signer "$t/first/HEJO.app"
  case "$out" in *"SHA-1: $hash1"*) pass "--show-signer는 SHA-1을 알림" ;; *) bad "--show-signer 출력에 SHA-1이 없다" ;; esac
  HEJO_SIGNING_IDENTITY="$lower" HEJO_SIGNING_KEYCHAIN="$kc" sign "$t/first/HEJO.app"
  [ "$rc" -eq 0 ] && pass "SHA-1 40자로도 고를 수 있다" || bad "SHA-1로 고르기: 종료 코드 $rc"

  fake_app "$t/second/HEJO.app"
  plutil -insert CFBundleVersion -string 2 "$t/second/HEJO.app/Contents/Info.plist"
  HEJO_SIGNING_IDENTITY="$name1" HEJO_SIGNING_KEYCHAIN="$kc" sign "$t/second/HEJO.app"
  if [ "$rc" -eq 0 ] && satisfies "$t/second/HEJO.app"; then pass "같은 인증서로 서명한 다음 빌드는 첫 빌드의 요구 사항을 만족"; else bad "같은 인증서의 다음 빌드가 요구 사항을 만족하지 않는다"; fi

  fake_app "$t/adhoc/HEJO.app"
  sign "$t/adhoc/HEJO.app"
  [ "$out" = "서명: ad-hoc(개발용)" ] && pass "인증서가 없으면 ad-hoc이라고 알림" || bad "ad-hoc 서명 출력: '$out'"
  if satisfies "$t/adhoc/HEJO.app"; then bad "ad-hoc 빌드가 요구 사항을 만족했다"; else pass "ad-hoc 빌드는 첫 빌드의 요구 사항을 만족하지 않는다"; fi

  fake_app "$t/other/HEJO.app"
  HEJO_SIGNING_IDENTITY="$name2" HEJO_SIGNING_KEYCHAIN="$kc" sign "$t/other/HEJO.app"
  if [ "$rc" -eq 0 ] && ! satisfies "$t/other/HEJO.app"; then pass "다른 인증서로 서명한 빌드는 요구 사항을 만족하지 않는다"; else bad "다른 인증서 빌드 확인이 틀렸다"; fi

  # 고칠 수 없는 경우는 서명하지 않는다: 없는 이름, 같은 이름 둘.
  HEJO_SIGNING_IDENTITY="HEJO Self Test none" HEJO_SIGNING_KEYCHAIN="$kc" sign "$t/other/HEJO.app"
  case "$rc:$out" in 1:*"찾지 못했다"*) pass "없는 인증서 이름은 거부" ;; *) bad "없는 이름: 종료 코드 $rc" ;; esac
  case "$out" in *"HEJO Self Test none"*) bad "오류에 인증서 이름이 있다" ;; *) pass "오류에 인증서 이름 없음" ;; esac
  ( create_identity "$name2" "$kc" 30 ) >/dev/null 2>&1 || bad "같은 이름 두 번째 인증서를 만들지 못했다"
  HEJO_SIGNING_IDENTITY="$name2" HEJO_SIGNING_KEYCHAIN="$kc" sign "$t/other/HEJO.app"
  case "$rc:$out" in 1:*"2개라 고를 수 없다"*) pass "같은 이름이 둘이면 거부" ;; *) bad "같은 이름 둘: 종료 코드 $rc, '$out'" ;; esac

  # 이 스크립트는 신뢰 설정·파티션 목록·검색 목록·기본 키체인을 바꾸는 명령을 쓰지 않는다.
  if grep -Eq "add-trusted-""cert|set-key-partition-""list|list-keychains +-""s|default-keychain +-""s|login-keychain +-""s" \
      "$SCRIPT_DIR/make-signing-identity.sh" "$SCRIPT_DIR/sign-app.sh"; then
    bad "금지한 키체인 설정 명령이 스크립트에 있다"; else pass "신뢰·파티션·검색 목록·기본 키체인을 바꾸는 명령 없음"; fi

  security delete-keychain "$kc" >/dev/null 2>&1 || bad "임시 키체인을 지우지 못했다"
  [ ! -e "$kc" ] && pass "임시 키체인을 지움" || bad "임시 키체인 파일이 남았다"
  if [ "$(security list-keychains)" = "$before_list" ] && [ "$(keychain_snapshot default-keychain)" = "$before_default" ] \
      && [ "$(keychain_snapshot login-keychain)" = "$before_login" ]; then
    pass "검색 목록·기본 키체인·로그인 키체인이 시험 전과 같다"; else bad "검색 목록 또는 기본·로그인 키체인이 바뀌었다"; fi

  if [ "$fails" -eq 0 ]; then echo "make-signing-identity.sh 자체 시험 통과"; return 0; fi
  echo "make-signing-identity.sh 자체 시험 실패: ${fails}개" >&2
  return 1
}

# -- 인자 ----------------------------------------------------------------------------------------------------------
NAME="HEJO Local Signing"
KEYCHAIN=""
DAYS=3650
while [ $# -gt 0 ]; do
  case "$1" in
    --self-test) self_test; exit $? ;;
    --name)     [ $# -ge 2 ] || { usage; exit 2; }; NAME="$2"; shift 2 ;;
    --keychain) [ $# -ge 2 ] || { usage; exit 2; }; KEYCHAIN="$2"; shift 2 ;;
    --days)     [ $# -ge 2 ] || { usage; exit 2; }; DAYS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done

make_identity "$NAME" "$KEYCHAIN" "$DAYS"
