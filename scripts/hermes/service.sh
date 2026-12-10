#!/usr/bin/env bash
# Hermes 웹앱(대시보드)을 127.0.0.1에만 바인드하는 사용자 LaunchAgent 하나로 등록·해제한다.
#   bash scripts/hermes/service.sh install | restart | uninstall | status
# 공식 서비스 등록 명령이 없어(`hermes dashboard`는 서비스 관리자·PID 파일 없음) 직접 plist를 만든다.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

UID_NUM=$(id -u)
DOMAIN="gui/$UID_NUM"

write_plist() {
  mkdir -p "$(dirname "$HEJO_SERVICE_PLIST")" "$(dirname "$HEJO_SERVICE_LOG")"
  cat > "$HEJO_SERVICE_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$HEJO_SERVICE_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$HERMES_BIN</string>
    <string>dashboard</string>
    <string>--no-open</string>
    <string>--skip-build</string>
    <string>--isolated</string>
    <string>--host</string><string>$HEJO_HOST</string>
    <string>--port</string><string>$HEJO_PORT</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$HEJO_SERVICE_LOG</string>
  <key>StandardErrorPath</key><string>$HEJO_SERVICE_LOG</string>
</dict>
</plist>
PLIST
  plutil -lint "$HEJO_SERVICE_PLIST" >/dev/null
}

case "${1:-}" in
  install)
    # 다른 프로세스가 이미 이 포트를 쓰고 있으면 멈춘다(기존 서비스를 멈추지 않는다).
    if lsof -nP -iTCP:"$HEJO_PORT" -sTCP:LISTEN >/dev/null 2>&1 && ! launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" >/dev/null 2>&1; then
      die "포트 $HEJO_PORT 를 다른 프로세스가 쓰고 있다"
    fi
    write_plist
    launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" >/dev/null 2>&1 && launchctl bootout "$DOMAIN/$HEJO_SERVICE_LABEL" || true
    launchctl bootstrap "$DOMAIN" "$HEJO_SERVICE_PLIST"
    echo "등록됨: $HEJO_SERVICE_PLIST (해제: bash scripts/hermes/service.sh uninstall)"
    ;;
  restart)
    launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" >/dev/null 2>&1 || die "등록되어 있지 않다. install 먼저"
    launchctl kickstart -k "$DOMAIN/$HEJO_SERVICE_LABEL"
    ;;
  uninstall)
    launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" >/dev/null 2>&1 && launchctl bootout "$DOMAIN/$HEJO_SERVICE_LABEL" || true
    rm -f "$HEJO_SERVICE_PLIST"
    echo "해제됨: $HEJO_SERVICE_LABEL"
    ;;
  status)
    launchctl print "$DOMAIN/$HEJO_SERVICE_LABEL" 2>&1 | sed -n '1,12p' | grep -E 'state|pid|last exit|program' || echo "등록되어 있지 않다"
    ;;
  *) echo "사용법: service.sh install|restart|uninstall|status" >&2; exit 2 ;;
esac
