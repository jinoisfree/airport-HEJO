#!/usr/bin/env bash
# HEJO.app 번들 생성(맥북 설치용). 사용법:
#   build-app.sh [--source <저장소 사본 경로>] [--out <출력 폴더>] [--show-signer]
# 기본 소스는 이 저장소 최상위, 기본 출력은 <저장소>/dist(git 무시 폴더).
# 출력 폴더의 이전 HEJO.app은 이 스크립트가 만든 것이므로 덮어쓴다.
# 서명(sign-app.sh): HEJO_SIGNING_IDENTITY(+ HEJO_SIGNING_KEYCHAIN)가 있으면 그 고정 인증서로, 없으면 ad-hoc(개발용)으로 한다.
# 출력에는 서명 종류만 쓴다. --show-signer를 주면 서명 인증서의 SHA-1도 쓴다.
#
# 개발실 지원 릴리스(선택): 아래 셋 중 하나라도 주면 개발실 릴리스로 본다. 셋 모두(+ 선택 철회 목록) 있어야 하고
# image_approval.py가 외부 승인 서명·버전·빌드·manifest·구성요소 해시를 고정 신뢰 기준으로 대조해 통과해야만, 그 승인된 manifest
# sha256을 앱 서명 전에 Contents/Resources/StudioImage.sha256으로 넣는다. 승인이 없거나 틀리면 빌드는 실패한다(일반 앱으로 대체하지
# 않는다). 아무것도 주지 않으면 지금과 똑같은 일반 앱(StudioImage.sha256 없음)을 만든다.
#   --studio-images <이미지 세트 폴더>   (또는 STUDIO_IMAGE_DIR)       Image·root.img·manifest.json
#   --studio-approval <승인 파일>        (또는 STUDIO_IMAGE_APPROVAL)
#   --studio-trust <신뢰 파일>           (또는 STUDIO_IMAGE_TRUST)      이미지 세트와 따로 보관한 고정 공개 키·지문
#   --studio-revocations <철회 목록>     (또는 STUDIO_IMAGE_REVOCATIONS, 선택)
set -euo pipefail

APP_NAME="HEJO"
EXEC_NAME="HejoApp"
BUNDLE_ID="app.hejo.HEJO"          # 개인 식별자 없는 상수
MIN_MACOS="14.0"

die() { echo "build-app.sh: 오류: $*" >&2; exit 1; }
usage() { echo "사용법: build-app.sh [--source <저장소 사본 경로>] [--out <출력 폴더>] [--show-signer] [--studio-images <폴더> --studio-approval <파일> --studio-trust <파일> [--studio-revocations <파일>]]" >&2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOURCE="$REPO_ROOT"
OUT=""
SIGN_ARGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --source) [ $# -ge 2 ] || { usage; die "--source 값이 없다"; }; SOURCE="$2"; shift 2 ;;
    --out)    [ $# -ge 2 ] || { usage; die "--out 값이 없다"; };    OUT="$2";    shift 2 ;;
    --show-signer) SIGN_ARGS=(--show-signer); shift ;;
    --studio-images)      [ $# -ge 2 ] || { usage; die "--studio-images 값이 없다"; };      STUDIO_IMAGE_DIR="$2";         shift 2 ;;
    --studio-approval)    [ $# -ge 2 ] || { usage; die "--studio-approval 값이 없다"; };    STUDIO_IMAGE_APPROVAL="$2";    shift 2 ;;
    --studio-trust)       [ $# -ge 2 ] || { usage; die "--studio-trust 값이 없다"; };       STUDIO_IMAGE_TRUST="$2";       shift 2 ;;
    --studio-revocations) [ $# -ge 2 ] || { usage; die "--studio-revocations 값이 없다"; }; STUDIO_IMAGE_REVOCATIONS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "알 수 없는 인자: $1" ;;
  esac
done

[ -d "$SOURCE" ] || die "소스 폴더가 없다: $SOURCE"
SOURCE="$(cd "$SOURCE" && pwd)"
PACKAGE_PATH="$SOURCE/apps/macos/HejoApp"
[ -f "$PACKAGE_PATH/Package.swift" ] || die "HejoApp 패키지를 찾지 못했다: $PACKAGE_PATH/Package.swift"

# 빌드 번호(CFBundleVersion): 소스 HEAD의 커밋 시각을 UTC로 적은 12자리 YYYYMMDDHHMM. 커밋 순서대로 커지고 같은 커밋이면
# 같은 값이다. 소스가 git 저장소가 아니면 개발용 0. HEJO_BUILD로 덮어쓸 수 있다. 0이 아닌 값은 release_rules.py의 규칙
# (연도 2024~2099의 실제 있는 UTC 날짜·시각)에 맞아야 한다. 게시(publish-app.sh)는 0과 미래 시각을 거부한다.
# 커밋(HejoBuildCommit): 짧은 git 해시, 모르면 빈 문자열.
command -v python3 >/dev/null 2>&1 || die "필요한 도구가 없다: python3"
BUILD_NUMBER="0"
BUILD_COMMIT=""
if commit_time="$(TZ=UTC git -C "$SOURCE" log -1 --format=%cd --date=format-local:%Y%m%d%H%M 2>/dev/null)" \
    && [ -n "$commit_time" ]; then
  BUILD_NUMBER="$commit_time"
fi
if hash_value="$(git -C "$SOURCE" rev-parse --short HEAD 2>/dev/null)" && [[ "$hash_value" =~ ^[0-9a-f]+$ ]]; then
  BUILD_COMMIT="$hash_value"
fi
if [ -n "${HEJO_BUILD:-}" ]; then
  python3 -I "$SCRIPT_DIR/release_rules.py" check-build "$HEJO_BUILD" --allow-dev \
    || die "HEJO_BUILD가 올바르지 않다(0 또는 YYYYMMDDHHMM)"
  BUILD_NUMBER="$HEJO_BUILD"
elif [ "$BUILD_NUMBER" != "0" ]; then
  python3 -I "$SCRIPT_DIR/release_rules.py" check-build "$BUILD_NUMBER" \
    || die "소스 HEAD의 커밋 시각으로 만든 빌드 번호가 올바르지 않다(HEJO_BUILD로 정할 수 있다)"
fi

# 선택한 소스의 VERSION을 쓴다. HEJO_VERSION이 있으면 공통 검사기가 일치 여부를 확인한다.
APP_VERSION="$(python3 -I "$SCRIPT_DIR/release_check.py" check --source "$SOURCE")" \
  || die "소스 버전 검사 실패"

# 개발실 지원 릴리스: 빌드 전에 한 번(빠른 실패), 서명 직전에 한 번 더(그 사이 바뀐 파일 차단) 검사한다.
STUDIO_IMAGE_DIR="${STUDIO_IMAGE_DIR:-}"
STUDIO_IMAGE_APPROVAL="${STUDIO_IMAGE_APPROVAL:-}"
STUDIO_IMAGE_TRUST="${STUDIO_IMAGE_TRUST:-}"
STUDIO_IMAGE_REVOCATIONS="${STUDIO_IMAGE_REVOCATIONS:-}"
STUDIO_RELEASE=0
APPROVED_IMAGE_SHA=""
if [ -n "$STUDIO_IMAGE_DIR$STUDIO_IMAGE_APPROVAL$STUDIO_IMAGE_TRUST$STUDIO_IMAGE_REVOCATIONS" ]; then
  STUDIO_RELEASE=1
fi
studio_image_check() {
  local args=(verify --images "$STUDIO_IMAGE_DIR" --version "$APP_VERSION" --build "$BUILD_NUMBER")
  [ -n "$STUDIO_IMAGE_APPROVAL" ] && args+=(--approval "$STUDIO_IMAGE_APPROVAL")
  [ -n "$STUDIO_IMAGE_TRUST" ] && args+=(--trust "$STUDIO_IMAGE_TRUST")
  [ -n "$STUDIO_IMAGE_REVOCATIONS" ] && args+=(--revocations "$STUDIO_IMAGE_REVOCATIONS")
  python3 -I "$SCRIPT_DIR/image_approval.py" "${args[@]}"
}
if [ "$STUDIO_RELEASE" -eq 1 ]; then
  [ -n "$STUDIO_IMAGE_DIR" ] || die "개발실 릴리스에 이미지 세트(--studio-images)가 없다"
  [ -n "$STUDIO_IMAGE_APPROVAL" ] || die "개발실 릴리스에 외부 승인 파일(--studio-approval)이 없다(rejected: approval-missing)"
  [ -n "$STUDIO_IMAGE_TRUST" ] || die "개발실 릴리스에 고정 신뢰 파일(--studio-trust)이 없다(rejected: trust-missing)"
  echo "==> 개발실 이미지 승인 검사"
  APPROVED_IMAGE_SHA="$(studio_image_check)" || die "개발실 이미지 승인 검사를 통과하지 못했다(위 사유 코드). 개발실 릴리스를 만들지 않는다"
  [[ "$APPROVED_IMAGE_SHA" =~ ^[0-9a-f]{64}$ ]] || die "승인 검사 결과가 올바르지 않다"
fi

[ -n "$OUT" ] || OUT="$REPO_ROOT/dist"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

for tool in swift plutil codesign; do
  command -v "$tool" >/dev/null 2>&1 || die "필요한 도구가 없다: $tool (Xcode 또는 Command Line Tools 설치 필요)"
done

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
mkdir -p "$APP/Contents/Helpers"
cp "$BIN_DIR/HejoStudioHelper" "$APP/Contents/Helpers/HejoStudioHelper"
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
  <key>NSAppleEventsUsageDescription</key><string>사용자가 허용한 Mail 계정에서 Claude 내보내기 시작과 준비 알림을 확인합니다.</string>
  <key>NSMicrophoneUsageDescription</key><string>헤드와 음성으로 통화할 때만 마이크를 씁니다. 통화 중 음성은 ChatGPT 음성 서비스(OpenAI)로 바로 전송됩니다.</string>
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

if [ "$STUDIO_RELEASE" -eq 1 ]; then
  # 승인된 값만 넣는다. 서명 직전에 다시 검사해 첫 검사와 같은 값일 때만 쓴다(스스로 계산한 해시를 쓰는 길은 없다).
  recheck="$(studio_image_check)" || { rm -rf "$APP"; die "서명 직전 개발실 이미지 재검사 실패(위 사유 코드)"; }
  [ "$recheck" = "$APPROVED_IMAGE_SHA" ] || { rm -rf "$APP"; die "서명 직전 개발실 이미지 승인 값이 바뀌었다"; }
  printf '%s\n' "$APPROVED_IMAGE_SHA" > "$APP/Contents/Resources/StudioImage.sha256"
  echo "개발실 이미지: 외부 승인 확인(StudioImage.sha256 포함)"
fi

echo "==> 서명"
bash "$SCRIPT_DIR/sign-app.sh" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} "$APP" || die "서명하지 못했다"

echo "완료: $APP (버전 $APP_VERSION, 빌드 $BUILD_NUMBER, 커밋 ${BUILD_COMMIT:-모름})"
