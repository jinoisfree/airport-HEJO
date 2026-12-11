#!/usr/bin/env bash
# Hermes 웹앱(대시보드)을 127.0.0.1에만 바인드하는 사용자 LaunchAgent 하나로 등록·해제한다.
#   bash scripts/hermes/service.sh install | restart | uninstall | status
# install·restart는 bootout 완료(등록 사라짐·포트 해제)를 최대 30초 기다린 뒤 bootstrap하고, 실패하면 2초씩 쉬며 최대 3회 다시 시도한다.
# 공식 서비스 등록 명령이 없어(`hermes dashboard`는 서비스 관리자·PID 파일 없음) 직접 plist를 만든다.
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
  if [ -f "$GATE_ENV" ]; then
    # 게이트 모드: sh가 gate.env를 환경 변수로 읽어 hermes를 exec한다(plist에는 경로만 있다).
    local cmd
    cmd="set -a; . \"$GATE_ENV\"; set +a; exec \"$HERMES_BIN\" dashboard --no-open --skip-build --isolated --host $HEJO_HOST --port $HEJO_PORT"
    args="    <string>/bin/sh</string>
    <string>-c</string>
    <string>$(xml_escape "$cmd")</string>"
  else
    args="    <string>$HERMES_BIN</string>
    <string>dashboard</string>
    <string>--no-open</string>
    <string>--skip-build</string>
    <string>--isolated</string>
    <string>--host</string><string>$HEJO_HOST</string>
    <string>--port</string><string>$HEJO_PORT</string>"
  fi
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
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$HEJO_SERVICE_LOG</string>
  <key>StandardErrorPath</key><string>$HEJO_SERVICE_LOG</string>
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
    # 다른 프로세스가 이미 이 포트를 쓰고 있으면 멈춘다(기존 서비스를 멈추지 않는다).
    if port_in_use && ! is_registered; then
      die "포트 $HEJO_PORT 를 다른 프로세스가 쓰고 있다"
    fi
    write_plist
    reregister || exit 1
    if [ -f "$GATE_ENV" ]; then echo "모드: 게이트(로그인 필요)"; else echo "모드: 루프백"; fi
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
