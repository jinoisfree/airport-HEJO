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
HERMES_WEB_DIST=${HERMES_WEB_DIST:-$HERMES_HOME/hermes-agent/hermes_cli/web_dist}

die() { echo "오류: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 이(가) 필요하다"; }

# HEJO는 비밀번호 로그인(게이트 모드)만 지원한다(계약 1.2절). 인증이 필요한 읽기는 gate-read.sh(로그인 뒤 허용된 GET 하나)로 한다.
