#!/usr/bin/env bash
# Hermes 웹앱(대시보드)을 127.0.0.1에만 바인드하는 사용자 LaunchAgent 하나로 등록·해제한다.
#   bash scripts/hermes/service.sh install | restart | uninstall | status
# install·restart는 bootout 완료(등록 사라짐·포트 해제)를 최대 30초 기다린 뒤 bootstrap하고, 실패하면 2초씩 쉬며 최대 3회 다시 시도한다.
# 공식 gateway 서비스와 별도로 게이트 인증을 적용한 브라우저 UI만 관리한다. 직원 세션은 실행 중인 공유 게이트웨이에 붙는다.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

UID_NUM=$(id -u)
DOMAIN="gui/$UID_NUM"

# 게이트 설정 파일(있으면 게이트 모드). 비밀은 plist에 쓰지 않고 실행 때 이 파일을 읽는다.
GATE_ENV="$HERMES_HOME/hejo_app/gate.env"

# plist 문자열 값에 들어가는 &,<,> 를 이스케이프한다.
xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

write_plist() {
  mkdir -p "$(dirname "$HEJO_SERVICE_PLIST")" "$(dirname "$HEJO_SERVICE_LOG")"
  local args
  # 게이트 모드만: sh가 gate.env를 환경 변수로 읽어 hermes를 exec한다(plist에는 경로만 있다). gate.env가 없으면 install이 먼저 멈춘다.
  [ -f "$GATE_ENV" ] || die "게이트 설정이 없다(gate.env)"
  # 준비된 번들을 명시하면 launchd에서 패키지 설치·빌드가 일어나지 않는다.
  local cmd='set -ea; . "$1"; set +a; exec "$2" dashboard --no-open --isolated --host "$3" --port "$4"'
  args="    <string>/bin/sh</string>
    <string>-c</string>
    <string>$(xml_escape "$cmd")</string>
    <string>hejo</string>
    <string>$(xml_escape "$GATE_ENV")</string>
    <string>$(xml_escape "$HERMES_BIN")</string>
    <string>$HEJO_HOST</string>
    <string>$(xml_escape "$HEJO_PORT")</string>"
  ( umask 077; cat > "$HEJO_SERVICE_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$HEJO_SERVICE_LABEL</string>
  <key>ProgramArguments</key>
  <array>
$args
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HERMES_HOME</key><string>$(xml_escape "$HERMES_HOME")</string>
    <key>HERMES_WEB_DIST</key><string>$(xml_escape "$HERMES_WEB_DIST")</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$(xml_escape "$HEJO_SERVICE_LOG")</string>
  <key>StandardErrorPath</key><string>$(xml_escape "$HEJO_SERVICE_LOG")</string>
</dict>
</plist>
PLIST
  )
  chmod 600 "$HEJO_SERVICE_PLIST"
  plutil -lint "$HEJO_SERVICE_PLIST" >/dev/null
}

# --- 재등록 경합 방지(G1) ---------------------------------------------------------------------------------------
# `launchctl bootout`은 서비스가 완전히 내려가기 전에 돌아온다. 바로 `bootstrap`하면 "Input/output error"로 실패하므로
#  (1) 서비스가 `launchctl print`에서 사라지고 포트가 풀릴 때까지 기다린 뒤 (2) bootstrap이 실패하면 짧게 쉬고 다시 시도한다.
# 시험에서 줄일 수 있게 환경 변수로 바꿀 수 있다. 기본: 최대 30초 대기, 0.5초 간격, 처음 시도 뒤 2초씩 쉬며 최대 3회 재시도.
BOOTOUT_WAIT_SECONDS=${HEJO_BOOTOUT_WAIT_SECONDS:-30}
POLL_INTERVAL=${HEJO_POLL_INTERVAL:-0.5}
BOOTSTRAP_RETRIES=${HEJO_BOOTSTRAP_RETRIES:-3}
BOOTSTRAP_RETRY_DELAY=${HEJO_BOOTSTRAP_RETRY_DELAY:-2}

is_registered() { launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" >/dev/null 2>&1; }
port_in_use() { lsof -nP -iTCP:"$HEJO_PORT" -sTCP:LISTEN >/dev/null 2>&1; }

# bootout 뒤: 등록이 사라지고 포트가 풀릴 때까지 기다린다. 제한 시간 안에 안 되면 비-0.
wait_bootout_done() {
  local deadline=$(( $(date +%s) + BOOTOUT_WAIT_SECONDS ))
  while is_registered || port_in_use; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "오류: bootout 뒤 ${BOOTOUT_WAIT_SECONDS}초 안에 서비스가 내려가지 않았다(등록 남음 또는 포트 $HEJO_PORT 사용 중)" >&2
      return 1
    fi
    sleep "$POLL_INTERVAL"
  done
}

# bootstrap. 실패하면 DELAY초 쉬고 최대 RETRIES회 다시 시도한다(처음 시도 포함 총 1+RETRIES회).
bootstrap_with_retry() {
  local attempt=0
  while :; do
    if launchctl bootstrap "$DOMAIN" "$HEJO_SERVICE_PLIST"; then return 0; fi
    if [ "$attempt" -ge "$BOOTSTRAP_RETRIES" ]; then
      echo "오류: bootstrap이 $((attempt + 1))번 실패했다" >&2
      return 1
    fi
    attempt=$((attempt + 1))
    echo "bootstrap 실패, ${BOOTSTRAP_RETRY_DELAY}초 뒤 다시 시도($attempt/$BOOTSTRAP_RETRIES)" >&2
    sleep "$BOOTSTRAP_RETRY_DELAY"
  done
}

# 등록돼 있으면 bootout하고 완료를 기다린 뒤 bootstrap한다(없으면 바로 bootstrap).
reregister() {
  if is_registered; then
    launchctl bootout "$DOMAIN/$HEJO_SERVICE_LABEL" || true
    wait_bootout_done || return 1
  fi
  bootstrap_with_retry
}

case "${1:-}" in
  install)
    # HEJO는 비밀번호 로그인(게이트 모드)만 지원한다(계약 1.2절): 게이트 설정이 없으면 서비스를 만들지 않는다(루프백 모드 서비스 없음).
    [ -f "$GATE_ENV" ] || die "게이트 설정($HERMES_HOME/hejo_app/gate.env)이 없다. HEJO는 비밀번호 로그인만 지원한다: 먼저 bash scripts/hermes/gate.sh enable --credentials-file <파일>"
    # 다른 프로세스가 이미 이 포트를 쓰고 있으면 멈춘다(기존 서비스를 멈추지 않는다).
    if port_in_use && ! is_registered; then
      die "포트 $HEJO_PORT 를 다른 프로세스가 쓰고 있다"
    fi
    [[ "$HERMES_WEB_DIST" = /* ]] && [ -f "$HERMES_WEB_DIST/index.html" ] || die "HERMES_WEB_DIST/index.html 없음. Hermes 소스에서 pnpm install --frozen-lockfile --filter web... && pnpm --dir web run build 후 HERMES_WEB_DIST를 빌드한 hermes_cli/web_dist 절대 경로로 지정한다"
    write_plist
    reregister || exit 1
    echo "모드: 게이트(비밀번호 로그인)"
    echo "등록됨: $HEJO_SERVICE_PLIST (해제: bash scripts/hermes/service.sh uninstall)"
    ;;
  restart)
    is_registered || die "등록되어 있지 않다. install 먼저"
    [ -f "$HEJO_SERVICE_PLIST" ] || die "plist 파일이 없다. install 먼저"
    reregister || exit 1
    echo "재시작됨: $HEJO_SERVICE_LABEL"
    ;;
  uninstall)
    if is_registered; then launchctl bootout "$DOMAIN/$HEJO_SERVICE_LABEL" || true; fi
    rm -f "$HEJO_SERVICE_PLIST"
    echo "해제됨: $HEJO_SERVICE_LABEL"
    ;;
  status)
    launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" 2>&1 | sed -n '1,12p' | grep -E 'state|pid|last exit|program' || echo "등록되어 있지 않다"
    ;;
  *) echo "사용법: service.sh install|restart|uninstall|status" >&2; exit 2 ;;
esac
