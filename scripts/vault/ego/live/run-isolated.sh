#!/bin/bash
# 설치본 Ego Lite 격리 실행(증거 3). 저장소 루트에서 `bash scripts/vault/ego/live/run-isolated.sh`.
#
# - 설치본 앱을 이 스크립트의 자식으로 띄운다: 임시 사용자 데이터 폴더, 임시 HOME, 고유 전용 서비스 이름.
# - 운영 Ego 서비스·운영 프로필·운영 프로세스는 조회하지도 열지도 않는다. 기본 서비스 탐색은 없다.
#   CLI는 항상 --ego-server-name=<이 실행의 고유 이름>으로만 연결한다.
# - 분리 확인 (a) 자식 명령줄, (b) 브라우저 보고 프로필 경로, (c) 저장소 표식 셋이 모두 맞아야 결제 단계로 간다.
# - 외부 통신은 막는다(닫힌 루프백 프록시, 루프백 외 이름 해석 실패). 키체인은 모의 키체인을 쓴다.
# - 종료·중단 때 trap으로 자식 프로세스 그룹과 임시 폴더를 지운다.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../../../.." && pwd -P)
APP_DIR="/Applications/ego lite.app"
APP="$APP_DIR/Contents/MacOS/ego lite"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :KSVersion" "$APP_DIR/Contents/Info.plist")
# 앱과 같은 판의 CLI를 쓴다(PATH의 ego-browser는 다른 판을 가리킬 수 있다).
CLI="$APP_DIR/Contents/Frameworks/ego Framework.framework/Versions/$VERSION/Helpers/ego-browser"
[ -x "$APP" ] && [ -x "$CLI" ] || { echo "설치본 실행 차단: 설치본 없음"; exit 3; }

# 짧은 경로를 쓴다. 브라우저의 로컬 IPC 경로는 길이 제한이 있다.
TEMP=$(cd "$(mktemp -d /tmp/hejo-ego-XXXXXX)" && pwd -P)
SERVER="hejo-iso-$(/usr/bin/uuidgen | /usr/bin/tr 'A-Z' 'a-z' | /usr/bin/cut -c1-12)"
APP_PID=""

cleanup() {
  status=$?
  if [ -n "$APP_PID" ]; then
    kill -TERM -- "-$APP_PID" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$APP_PID" 2>/dev/null || break
      sleep 0.5
    done
    kill -KILL -- "-$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    if kill -0 "$APP_PID" 2>/dev/null; then echo "정리: 자식 프로세스 남음"; else echo "정리: 자식 프로세스 종료"; fi
  fi
  rm -rf "$TEMP"
  [ -e "$TEMP" ] && echo "정리: 임시 폴더 남음" || echo "정리: 임시 폴더 삭제"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

mkdir -p "$TEMP/home" "$TEMP/profile" "$TEMP/tmp" "$TEMP/hermes"
echo "설치본 판: $VERSION"

# 자식은 자기 프로세스 그룹을 갖는다(set -m). 정리 때 그룹 전체를 끝낸다.
set -m
env -i PATH=/usr/bin:/bin HOME="$TEMP/home" CFFIXED_USER_HOME="$TEMP/home" TMPDIR="$TEMP/tmp/" \
  "$APP" --user-data-dir="$TEMP/profile" --ego-server-name="$SERVER" \
  --no-first-run --skip-onboarding --no-default-browser-check --use-mock-keychain \
  --disable-sync --disable-background-networking --disable-component-update \
  --proxy-server=http://127.0.0.1:9 --host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE 127.0.0.1" \
  >/dev/null 2>&1 &
APP_PID=$!
set +m

# (a) 자식 프로세스 자신의 명령줄
if /bin/ps -o command= -p "$APP_PID" | /usr/bin/grep -qF -- "--user-data-dir=$TEMP/profile"; then
  echo "(a) 자식 명령줄에 임시 폴더: 일치"
else
  echo "(a) 자식 명령줄에 임시 폴더: 불일치"; echo "설치본 실행 차단"; exit 4
fi

ready=""
for _ in $(seq 1 60); do
  out=$(printf 'console.log("HEJO-READY " + typeof createTaskSpace)' |
    env -i PATH=/usr/bin:/bin HOME="$TEMP/home" CFFIXED_USER_HOME="$TEMP/home" \
    "$CLI" --ego-server-name="$SERVER" nodejs 2>&1 || true)
  case "$out" in *"HEJO-READY function"*) ready=1; break ;; esac
  kill -0 "$APP_PID" 2>/dev/null || break
  sleep 1
done
if [ -z "$ready" ]; then
  case "$out" in
    *onboarding*) echo "설치본 실행 차단: 전용 서비스가 첫 실행 안내를 요구함" ;;
    *bootstrap*) echo "설치본 실행 차단: 전용 서비스를 찾지 못함" ;;
    *) echo "설치본 실행 차단: 전용 서비스 연결 실패" ;;
  esac
  exit 5
fi
echo "전용 서비스 연결: 성공"

cd "$ROOT/plugin"
printf '%s\n' "{\"temp\":\"$TEMP/tmp\",\"profile\":\"$TEMP/profile\",\"home\":\"$TEMP/home\",\"cli\":\"$CLI\",\"server\":\"$SERVER\"}" |
  HEJO_EGO_ISOLATED=1 HERMES_HOME="$TEMP/hermes" uv run --frozen python -I -B "$ROOT/scripts/vault/ego/live/run_isolated.py"
