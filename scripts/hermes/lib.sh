#!/usr/bin/env bash
# 3단계 설치 도구 공통 설정. 개인 경로는 하드코딩하지 않고 $HOME·$HERMES_HOME·저장소 위치에서 계산한다.
# 다른 스크립트가 `source`한다. bash 3.2(macOS 기본)에서 돈다.

HEJO_REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
HERMES_HOME=${HERMES_HOME:-$HOME/.hermes}
HERMES_BIN=${HERMES_BIN:-$(command -v hermes || true)}
[ -n "$HERMES_BIN" ] || HERMES_BIN="$HOME/.local/bin/hermes"
HEJO_PLUGIN_NAME=hejo_app
HEJO_OLD_PLUGIN_NAME=hejo
HEJO_HOST=127.0.0.1
HEJO_PORT=${HEJO_PORT:-9119}
HEJO_BASE_URL="http://$HEJO_HOST:$HEJO_PORT"
# 저장소 밖 로그·백업 위치(저장소 옆 hejo-logs/stage3).
HEJO_STAGE3_DIR=${HEJO_STAGE3_DIR:-$HEJO_REPO_ROOT/../hejo-logs/stage3}
HEJO_BACKUP_DIR="$HEJO_STAGE3_DIR/backup"
HEJO_MEASURE_DIR="$HEJO_STAGE3_DIR/measure"
# 새로 만드는 사용자 LaunchAgent(기존 서비스와 이름이 겹치지 않는다).
HEJO_SERVICE_LABEL=app.hejo.hermes-web
HEJO_SERVICE_PLIST="$HOME/Library/LaunchAgents/$HEJO_SERVICE_LABEL.plist"
HEJO_SERVICE_LOG="$HERMES_HOME/logs/$HEJO_SERVICE_LABEL.log"

die() { echo "오류: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 이(가) 필요하다"; }

# 루프백 모드 세션 토큰을 웹앱 HTML에서 읽어 표준 출력으로 낸다(화면·로그에 찍지 않는 호출자만 쓴다).
hejo_token() {
  curl -fsS --max-time 10 "$HEJO_BASE_URL/" | sed -n 's/.*__HERMES_SESSION_TOKEN__="\([^"]*\)".*/\1/p' | head -n 1
}
