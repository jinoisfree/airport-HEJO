#!/usr/bin/env bash
# HEJO.app을 zip으로 묶고 sha256을 적는다. 사용법:
#   make-zip.sh [--out <출력 폴더>]
# 출력 폴더(기본 <저장소>/dist)에 HEJO.app이 없으면 build-app.sh를 먼저 돌린다.
# 항상 새로 빌드하려면 출력 폴더의 HEJO.app을 지우고 실행한다.
set -euo pipefail

die() { echo "make-zip.sh: 오류: $*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT="$REPO_ROOT/dist"

while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || die "--out 값이 없다"; OUT="$2"; shift 2 ;;
    -h|--help) echo "사용법: make-zip.sh [--out <출력 폴더>]" >&2; exit 0 ;;
    *) die "알 수 없는 인자: $1" ;;
  esac
done

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
APP="$OUT/HEJO.app"

if [ ! -d "$APP" ]; then
  bash "$SCRIPT_DIR/build-app.sh" --out "$OUT" || die "앱 빌드 실패"
fi
[ -d "$APP" ] || die "HEJO.app이 없다: $APP"

VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")" \
  || die "Info.plist에서 버전을 읽지 못했다"
[ -n "$VERSION" ] || die "버전이 비어 있다"

ZIP="HEJO-$VERSION.zip"
rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"
ditto -c -k --keepParent "$APP" "$OUT/$ZIP" || die "ditto 압축 실패"
(cd "$OUT" && shasum -a 256 "$ZIP" > "$ZIP.sha256") || die "sha256 계산 실패"

echo "완료: $OUT/$ZIP"
cat "$OUT/$ZIP.sha256"
