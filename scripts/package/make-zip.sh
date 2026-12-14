#!/usr/bin/env bash
# HEJO.app을 zip으로 묶고 sha256을 적는다. 사용법:
#   make-zip.sh [--out <출력 폴더>] [--source <저장소 사본 경로>]
# 출력 폴더(기본 <저장소>/dist)에 HEJO.app이 없으면 build-app.sh를 먼저 돌린다(--source는 그때 build-app.sh로 넘긴다).
# 압축 파일 이름은 HEJO-<버전>-<빌드>.zip(+ .sha256)이라 한 버전의 두 빌드가 겹치지 않는다.
# 항상 새로 빌드하려면 출력 폴더의 HEJO.app을 지우고 실행한다.
set -euo pipefail

die() { echo "make-zip.sh: 오류: $*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT="$REPO_ROOT/dist"
SOURCE_ARGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || die "--out 값이 없다"; OUT="$2"; shift 2 ;;
    --source) [ $# -ge 2 ] || die "--source 값이 없다"; SOURCE_ARGS=(--source "$2"); shift 2 ;;
    -h|--help) echo "사용법: make-zip.sh [--out <출력 폴더>] [--source <저장소 사본 경로>]" >&2; exit 0 ;;
    *) die "알 수 없는 인자: $1" ;;
  esac
done

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
APP="$OUT/HEJO.app"

# 개발실 릴리스(STUDIO_IMAGE_* 환경, build-app.sh 참고)를 요청하면 이미 있는 HEJO.app을 쓰지 않고 항상 새로 빌드한다
# (승인 검사 없이 만든 일반 앱을 대신 묶는 일이 없게). 빌드가 실패하면 묶지 않는다.
STUDIO_REQUESTED=0
[ -z "${STUDIO_IMAGE_DIR:-}${STUDIO_IMAGE_APPROVAL:-}${STUDIO_IMAGE_TRUST:-}${STUDIO_IMAGE_REVOCATIONS:-}" ] || STUDIO_REQUESTED=1
if [ "$STUDIO_REQUESTED" -eq 1 ]; then
  rm -rf "$APP"
fi
if [ ! -d "$APP" ]; then
  bash "$SCRIPT_DIR/build-app.sh" --out "$OUT" ${SOURCE_ARGS[@]+"${SOURCE_ARGS[@]}"} || die "앱 빌드 실패"
fi
[ -d "$APP" ] || die "HEJO.app이 없다: $APP"
if [ "$STUDIO_REQUESTED" -eq 1 ]; then
  [ -f "$APP/Contents/Resources/StudioImage.sha256" ] || die "개발실 릴리스인데 승인된 StudioImage.sha256이 없다"
fi

VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")" \
  || die "Info.plist에서 버전을 읽지 못했다"
[ -n "$VERSION" ] || die "버전이 비어 있다"
BUILD="$(plutil -extract CFBundleVersion raw -o - "$APP/Contents/Info.plist")" \
  || die "Info.plist에서 빌드 번호를 읽지 못했다"
[[ "$BUILD" =~ ^[0-9]{1,12}$ ]] || die "빌드 번호가 1~12자리 숫자가 아니다(이전 방식으로 만든 HEJO.app이면 지우고 다시 실행한다)"

ZIP="HEJO-$VERSION-$BUILD.zip"
rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"
ditto -c -k --keepParent "$APP" "$OUT/$ZIP" || die "ditto 압축 실패"
(cd "$OUT" && shasum -a 256 "$ZIP" > "$ZIP.sha256") || die "sha256 계산 실패"

echo "완료: $OUT/$ZIP"
cat "$OUT/$ZIP.sha256"
