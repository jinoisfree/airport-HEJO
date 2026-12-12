#!/usr/bin/env bash
# HEJO.app 번들 생성(맥북 설치용). 사용법:
#   build-app.sh [--source <저장소 사본 경로>] [--out <출력 폴더>]
# 기본 소스는 이 저장소 최상위, 기본 출력은 <저장소>/dist(git 무시 폴더).
# 출력 폴더의 이전 HEJO.app은 이 스크립트가 만든 것이므로 덮어쓴다.
set -euo pipefail

APP_NAME="HEJO"
EXEC_NAME="HejoApp"
BUNDLE_ID="app.hejo.HEJO"          # 개인 식별자 없는 상수
APP_VERSION="${HEJO_VERSION:-0.1.0}"
MIN_MACOS="14.0"

die() { echo "build-app.sh: 오류: $*" >&2; exit 1; }
usage() { echo "사용법: build-app.sh [--source <저장소 사본 경로>] [--out <출력 폴더>]" >&2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOURCE="$REPO_ROOT"
OUT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --source) [ $# -ge 2 ] || { usage; die "--source 값이 없다"; }; SOURCE="$2"; shift 2 ;;
    --out)    [ $# -ge 2 ] || { usage; die "--out 값이 없다"; };    OUT="$2";    shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "알 수 없는 인자: $1" ;;
  esac
done

[ -d "$SOURCE" ] || die "소스 폴더가 없다: $SOURCE"
SOURCE="$(cd "$SOURCE" && pwd)"
PACKAGE_PATH="$SOURCE/apps/macos/HejoApp"
[ -f "$PACKAGE_PATH/Package.swift" ] || die "HejoApp 패키지를 찾지 못했다: $PACKAGE_PATH/Package.swift"
[ -n "$OUT" ] || OUT="$REPO_ROOT/dist"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

for tool in swift plutil codesign; do
  command -v "$tool" >/dev/null 2>&1 || die "필요한 도구가 없다: $tool (Xcode 또는 Command Line Tools 설치 필요)"
done

# 빌드 번호(CFBundleVersion): 소스 HEAD의 커밋 시각을 UTC로 적은 12자리 YYYYMMDDHHMM. 커밋 순서대로 커지고 같은 커밋이면
# 같은 값이다. 소스가 git 저장소가 아니면 0. HEJO_BUILD(1~12자리 숫자)로 덮어쓸 수 있다.
# 커밋(HejoBuildCommit): 짧은 git 해시, 모르면 빈 문자열.
BUILD_NUMBER="0"
BUILD_COMMIT=""
if commit_time="$(TZ=UTC git -C "$SOURCE" log -1 --format=%cd --date=format-local:%Y%m%d%H%M 2>/dev/null)" \
    && [[ "$commit_time" =~ ^[0-9]{12}$ ]]; then
  BUILD_NUMBER="$commit_time"
fi
if hash_value="$(git -C "$SOURCE" rev-parse --short HEAD 2>/dev/null)" && [[ "$hash_value" =~ ^[0-9a-f]+$ ]]; then
  BUILD_COMMIT="$hash_value"
fi
if [ -n "${HEJO_BUILD:-}" ]; then
  [[ "$HEJO_BUILD" =~ ^[0-9]{1,12}$ ]] || die "HEJO_BUILD는 1~12자리 숫자여야 한다"
  BUILD_NUMBER="$HEJO_BUILD"
fi

echo "==> release 빌드: $PACKAGE_PATH"
swift build -c release --package-path "$PACKAGE_PATH" || die "swift build 실패"

BIN_DIR="$(swift build -c release --package-path "$PACKAGE_PATH" --show-bin-path 2>/dev/null)" \
  || die "빌드 결과 위치를 알아내지 못했다(--show-bin-path)"
BIN="$BIN_DIR/$EXEC_NAME"
RES_BUNDLE="$BIN_DIR/${EXEC_NAME}_${EXEC_NAME}.bundle"
[ -x "$BIN" ] || die "실행 파일이 없다: $BIN"
[ -d "$RES_BUNDLE" ] || die "SwiftPM 리소스 번들이 없다: $RES_BUNDLE"

APP="$OUT/$APP_NAME.app"
echo "==> 번들 조립: $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXEC_NAME"
# 리소스 번들 위치 근거: SwiftPM이 생성한 resource_bundle_accessor.swift의 Bundle.module은
# 후보 경로 중 Bundle.main.resourceURL(앱 번들이면 Contents/Resources)을 가장 먼저 찾는다.
cp -R "$RES_BUNDLE" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$EXEC_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>HejoBuildCommit</key><string>$BUILD_COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" || die "Info.plist 검사 실패"

echo "==> ad-hoc 서명"
codesign --force --deep -s - "$APP" || die "codesign 서명 실패"
codesign --verify --deep --strict "$APP" || die "codesign 검증 실패"

echo "완료: $APP (버전 $APP_VERSION, 빌드 $BUILD_NUMBER, 커밋 ${BUILD_COMMIT:-모름})"
