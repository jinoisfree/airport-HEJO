#!/usr/bin/env bash
# HEJO.app 번들에 서명한다(build-app.sh가 부르고, make-signing-identity.sh 자체 시험이 같은 코드로 시험한다). 사용법:
#   sign-app.sh [--show-signer] <HEJO.app>
# HEJO_SIGNING_IDENTITY가 있으면 그 이름(또는 인증서 SHA-1 40자)의 코드 서명 인증서로, 없으면 ad-hoc(개발용)으로 서명한다.
# HEJO_SIGNING_KEYCHAIN이 있으면 그 키체인 파일에서만 인증서를 찾는다(없으면 기본 검색 목록).
# 고정 인증서로 서명할 때는 지정 요구 사항(designated requirement)을 신뢰 설정과 상관없이 정해 둔다:
#   designated => identifier "app.hejo.HEJO" and certificate leaf = H"<서명 인증서의 SHA-1>"
# 설치된 앱은 이 요구 사항을 만족하는 업데이트만 받는다. 출력에는 서명 종류 한 줄만 쓰고 인증서 이름·해시는 쓰지 않는다
# (--show-signer를 주면 서명 인증서의 SHA-1을 한 줄 더 쓴다).
set -euo pipefail

BUNDLE_ID="app.hejo.HEJO"

die() { echo "sign-app.sh: 오류: $*" >&2; exit 1; }
usage() { echo "사용법: sign-app.sh [--show-signer] <HEJO.app>" >&2; }

SHOW_SIGNER=0
APP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --show-signer) SHOW_SIGNER=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) usage; die "알 수 없는 인자: $1" ;;
    *) [ -z "$APP" ] || { usage; die "번들은 하나만 받는다"; }; APP="$1"; shift ;;
  esac
done
[ -n "$APP" ] || { usage; die "번들 경로가 없다"; }
[ -d "$APP" ] || die "번들이 없다"
for tool in codesign security plutil shasum; do
  command -v "$tool" >/dev/null 2>&1 || die "필요한 도구가 없다: $tool"
done
[ "$(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist" 2>/dev/null)" = "$BUNDLE_ID" ] \
  || die "번들 ID가 $BUNDLE_ID가 아니다"

IDENTITY="${HEJO_SIGNING_IDENTITY:-}"
KEYCHAIN="${HEJO_SIGNING_KEYCHAIN:-}"
KEYCHAIN_ARGS=()
SIGN_KEYCHAIN_ARGS=()
if [ -n "$KEYCHAIN" ]; then
  [ -n "$IDENTITY" ] || die "HEJO_SIGNING_KEYCHAIN만 있고 HEJO_SIGNING_IDENTITY가 없다"
  [ -f "$KEYCHAIN" ] || die "HEJO_SIGNING_KEYCHAIN의 키체인 파일이 없다"
  KEYCHAIN_ARGS=("$KEYCHAIN")
  SIGN_KEYCHAIN_ARGS=(--keychain "$KEYCHAIN")
fi

# 코드 서명 인증서 목록에서 이름이 글자 그대로 같거나(대소문자 구분) SHA-1이 같은 것의 SHA-1을 겹치지 않게 한 줄씩 쓴다.
matching_hashes() {
  security find-identity -p codesigning ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} 2>/dev/null \
    | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(.*)"( \([^"]*\))?$/\1 \2/p' \
    | while read -r hash name; do
        if [ "$name" = "$IDENTITY" ] || [ "$hash" = "$(printf '%s' "$IDENTITY" | tr 'a-f' 'A-F')" ]; then echo "$hash"; fi
      done | sort -u
}

sign_helper() {
  local helper="$APP/Contents/Helpers/HejoStudioHelper"
  [ -f "$helper" ] || return 0
  codesign --force --sign "$1" ${SIGN_KEYCHAIN_ARGS[@]+"${SIGN_KEYCHAIN_ARGS[@]}"} --entitlements "$(dirname "$0")/studio.entitlements" "$helper" || die "개발실 헬퍼 서명 실패"
  codesign --verify --strict "$helper" || die "개발실 헬퍼 검증 실패"
  codesign -d --entitlements - "$helper" 2>/dev/null | grep -q 'com.apple.security.virtualization' || die "가상화 권한 누락"
}

if [ -n "$IDENTITY" ]; then
  hashes="$(matching_hashes)" || hashes=""
  count=$(printf '%s' "$hashes" | grep -c . || true)
  [ "$count" -ne 0 ] || die "HEJO_SIGNING_IDENTITY의 코드 서명 인증서를 찾지 못했다(이름 확인, 없으면 make-signing-identity.sh로 만든다)"
  [ "$count" -eq 1 ] || die "HEJO_SIGNING_IDENTITY와 같은 이름의 코드 서명 인증서가 ${count}개라 고를 수 없다(하나만 남기거나 SHA-1 40자로 정한다)"
  SHA1="$hashes"
  REQUIREMENT="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$(printf '%s' "$SHA1" | tr 'A-F' 'a-f')\""
  # 이름 대신 찾은 인증서의 SHA-1로 서명한다(codesign의 이름 찾기는 부분 일치라 다른 인증서를 고를 수 있다).
  sign_helper "$SHA1"
  codesign --force --sign "$SHA1" ${SIGN_KEYCHAIN_ARGS[@]+"${SIGN_KEYCHAIN_ARGS[@]}"} \
    --requirements "=designated => $REQUIREMENT" "$APP" >/dev/null 2>&1 || die "codesign 서명 실패(첫 사용이면 키체인 접근 허용 창을 확인한다)"
else
  sign_helper -
  codesign --force --sign - "$APP" >/dev/null 2>&1 || die "codesign ad-hoc 서명 실패"
fi
codesign --verify --deep --strict "$APP" >/dev/null 2>&1 || die "codesign 검증 실패"

# 서명된 결과를 다시 읽어 확인한다: 고정 인증서면 맨 앞 인증서의 SHA-1과 지정 요구 사항이 위에서 정한 것과 같아야 한다.
details="$(codesign -d --verbose=2 "$APP" 2>&1)" || die "서명 정보를 읽지 못했다"
if [ -n "$IDENTITY" ]; then
  work="$(mktemp -d "${TMPDIR:-/tmp}/hejo-sign-app.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  codesign -d --extract-certificates="$work/cert" "$APP" >/dev/null 2>&1 || die "서명 인증서를 꺼내지 못했다"
  leaf="$(shasum -a 1 "$work/cert0" | cut -d' ' -f1 | tr 'a-f' 'A-F')"
  [ "$leaf" = "$SHA1" ] || die "번들의 서명 인증서가 고른 인증서와 다르다"
  designated="$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^designated => //p')"
  [ "$designated" = "$REQUIREMENT" ] || die "번들의 지정 요구 사항이 정한 것과 다르다"
  case "$details" in *"Signature=adhoc"*) die "고정 인증서로 서명했는데 ad-hoc 서명이 남았다" ;; esac
  echo "서명: 고정 인증서"
  if [ "$SHOW_SIGNER" -eq 1 ]; then echo "서명 인증서 SHA-1: $SHA1"; fi
else
  case "$details" in *"Signature=adhoc"*) ;; *) die "ad-hoc 서명을 확인하지 못했다" ;; esac
  echo "서명: ad-hoc(개발용)"
  if [ "$SHOW_SIGNER" -eq 1 ]; then echo "서명 인증서 SHA-1: 없음(ad-hoc)"; fi
fi
