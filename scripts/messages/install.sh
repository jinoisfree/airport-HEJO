#!/usr/bin/env bash
# 문자 도우미(HejoMessages)를 이 Mac의 사용자 LaunchAgent로 설치·확인·제거한다.
#   bash scripts/messages/install.sh [install|status|uninstall]     (기본 install)
# install   빌드하고 서명해 설치 폴더와 plist를 바꿔 넣고 다시 시작한다. 실패하면 옛 설치를 그대로 둔다.
# status    설치·실행·소켓 파일을 보여 준다. 실행 중이면 0, 아니면 1. 도우미에 요청을 보내지 않는다(웹 서비스의 연결만 받는다).
# uninstall 도우미를 내리고 설치한 것을 지운다. 여러 번 해도 된다.
# 서명: HEJO_SIGNING_IDENTITY의 인증서, 없으면 make-signing-identity.sh의 기본 이름, 그것도 없으면 임시 서명.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../hermes/lib.sh"

LABEL=app.hejo.messages
DOMAIN="gui/$(id -u)"
PACKAGE="$HEJO_REPO_ROOT/apps/macos/HejoMessages"
PARENT="$HOME/Library/Application Support/HEJO"
INSTALL_DIR="$PARENT/Messages"
WORK="$PARENT/.Messages.installing"      # 새 파일을 만들고 옛 설치를 잠시 두는 곳(같은 디스크라 이름만 바꿔 넣는다)
PROGRAM="$INSTALL_DIR/HejoMessages"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SOCKET="$HERMES_HOME/hejo_app/messages.sock"

# 바꾸거나 지울 경로가 예상한 자리인지 본다. 링크를 따라가 다른 폴더를 지우지 않는다.
check_paths() {
  case "$HOME" in /?*) ;; *) die "HOME이 절대 경로가 아니다" ;; esac
  case "$HERMES_HOME" in /?*) ;; *) die "HERMES_HOME이 절대 경로가 아니다" ;; esac
  if [ -e "$PARENT" ] || [ -L "$PARENT" ]; then
    [ "$(cd "$PARENT" && pwd -P)" = "$(cd "$HOME" && pwd -P)/Library/Application Support/HEJO" ] \
      || die "설치 폴더의 위치가 예상과 다르다(링크): $PARENT"
  fi
  local dir
  for dir in "$INSTALL_DIR" "$WORK"; do
    [ ! -L "$dir" ] || die "폴더가 아니라 링크다: $dir"
    [ ! -e "$dir" ] || [ -d "$dir" ] || die "폴더가 아니다: $dir"
  done
  if [ -e "$SOCKET" ] || [ -L "$SOCKET" ]; then
    [ -S "$SOCKET" ] && [ ! -L "$SOCKET" ] || die "소켓이 아닌 파일이 있다: $SOCKET"
  fi
}

# --- launchd ---
is_registered() { launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; }

running_pid() { { launchctl print "$DOMAIN/$LABEL" 2>/dev/null || true; } | sed -nE 's/^[[:space:]]*pid = ([0-9]+)$/\1/p'; }

# bootout은 다 내려가기 전에 돌아오므로 등록이 사라질 때까지 최대 30초 기다린다.
unload() {
  is_registered || return 0
  launchctl bootout "$DOMAIN/$LABEL" || true
  local left=60
  while is_registered; do
    left=$((left - 1))
    [ "$left" -gt 0 ] || { echo "도우미가 30초 안에 내려가지 않았다" >&2; return 1; }
    sleep 0.5
  done
}

# 내리고 다시 등록한다. 등록이 실패하면 2초씩 쉬며 세 번 더 해 본다.
reload() {
  unload || return 1
  local left=3
  until launchctl bootstrap "$DOMAIN" "$PLIST"; do
    [ "$left" -gt 0 ] || return 1
    left=$((left - 1))
    sleep 2
  done
}

# --- 설치 ---
# 이름이 글자 그대로 같거나 SHA-1이 같은 서명 인증서의 SHA-1(scripts/package/sign-app.sh와 같은 방식).
signing_hashes() {
  security find-identity -p codesigning 2>/dev/null \
    | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(.*)"( \([^"]*\))?$/\1 \2/p' \
    | while read -r hash name; do
        if [ "$name" = "$1" ] || [ "$hash" = "$(printf '%s' "$1" | tr 'a-f' 'A-F')" ]; then echo "$hash"; fi
      done | sort -u
}

# 다시 빌드해도 macOS가 같은 프로그램으로 알아보게 지정 요구 사항을 식별자와 인증서로 정한다. 임시 서명은 그럴 수 없다.
sign() {
  local hashes count out
  hashes=$(signing_hashes "${HEJO_SIGNING_IDENTITY:-HEJO Local Signing}") || hashes=""
  count=$(printf '%s' "$hashes" | grep -c . || true)
  [ "$count" -le 1 ] || die "같은 이름의 서명 인증서가 ${count}개다. HEJO_SIGNING_IDENTITY에 SHA-1 40자를 적는다"
  if [ "$count" -eq 1 ]; then
    SIGNED=fixed
    out=$(codesign --force --sign "$hashes" --identifier "$LABEL" \
      --requirements "=designated => identifier \"$LABEL\" and certificate leaf = H\"$(printf '%s' "$hashes" | tr 'A-F' 'a-f')\"" \
      "$1" 2>&1) || die "서명 실패(처음이면 키체인 접근 허용 창을 확인한다): $out"
  else
    [ -z "${HEJO_SIGNING_IDENTITY:-}" ] || die "HEJO_SIGNING_IDENTITY의 서명 인증서를 찾지 못했다"
    SIGNED=adhoc
    out=$(codesign --force --sign - --identifier "$LABEL" "$1" 2>&1) || die "임시 서명 실패: $out"
  fi
  out=$(codesign --verify --strict "$1" 2>&1) || die "서명 확인 실패: $out"
}

# plutil이 값을 넣으므로 경로의 공백·&·<·> 가 그대로 보존된다.
write_plist() {
  plutil -create xml1 "$1" >/dev/null
  plutil -insert Label -string "$LABEL" "$1"
  plutil -insert ProgramArguments -array "$1"
  plutil -insert ProgramArguments -string "$PROGRAM" -append "$1"
  plutil -insert EnvironmentVariables -dictionary "$1"
  plutil -insert EnvironmentVariables.HERMES_HOME -string "$HERMES_HOME" "$1"
  plutil -insert EnvironmentVariables.IMSG_CONTACTS_SOURCE -string addressbook "$1"
  plutil -insert RunAtLoad -bool true "$1"
  plutil -insert KeepAlive -bool true "$1"
  plutil -insert StandardOutPath -string /dev/null "$1"
  plutil -insert StandardErrorPath -string /dev/null "$1"
  plutil -lint "$1" >/dev/null
}

# 도중에 끝나면 치워 둔 옛 설치를 되돌리고 다시 띄운다.
restore() {
  if [ -d "$WORK/old" ]; then
    rm -rf "$INSTALL_DIR"
    mv "$WORK/old" "$INSTALL_DIR"
    if [ -f "$WORK/old.plist" ]; then mv -f "$WORK/old.plist" "$PLIST"; fi
    if reload; then echo "옛 설치로 되돌렸다" >&2
    else echo "옛 설치의 파일은 되돌렸지만 다시 띄우지 못했다" >&2; fi
  fi
  rm -rf "$WORK"
}

install_helper() {
  local tool bin_dir
  for tool in swift codesign security plutil launchctl; do need "$tool"; done
  check_paths
  [ -f "$PACKAGE/Package.swift" ] || die "도우미 소스가 없다: $PACKAGE"

  swift build -c release --force-resolved-versions --package-path "$PACKAGE" || die "빌드 실패. 바꾼 것은 없다"
  bin_dir=$(swift build -c release --force-resolved-versions --package-path "$PACKAGE" --show-bin-path) \
    || die "빌드 결과의 위치를 알아내지 못했다"
  [ -x "$bin_dir/HejoMessages" ] || die "빌드 결과에 HejoMessages가 없다"
  # 전화번호 자료 묶음이 실행 파일 옆에 없으면 도우미가 실행 중에 멈춘다.
  ls -d "$bin_dir"/PhoneNumberKit*.bundle >/dev/null 2>&1 || die "빌드 결과에 PhoneNumberKit 자원 묶음이 없다"

  umask 077
  mkdir -p "$PARENT" "$(dirname "$PLIST")"
  check_paths
  rm -rf "$WORK"
  trap restore EXIT
  trap 'exit 1' INT TERM HUP
  mkdir -p "$WORK/new"
  cp "$bin_dir/HejoMessages" "$WORK/new/"
  cp -R "$bin_dir"/*.bundle "$WORK/new/"
  chmod 700 "$WORK/new" "$WORK/new/HejoMessages"
  sign "$WORK/new/HejoMessages"
  write_plist "$WORK/new.plist"
  chmod 600 "$WORK/new.plist"

  # 여기부터 바꿔 넣는다. 등록까지 성공해야 옛 설치를 버린다.
  if [ -f "$PLIST" ]; then cp -p "$PLIST" "$WORK/old.plist"; fi
  if [ -d "$INSTALL_DIR" ]; then mv "$INSTALL_DIR" "$WORK/old"; fi
  mv "$WORK/new" "$INSTALL_DIR"
  mv -f "$WORK/new.plist" "$PLIST"
  reload || die "launchd에 등록하지 못했다"
  trap 'rm -rf "$WORK"' EXIT

  echo "설치했다: $PROGRAM"
  if [ "$SIGNED" = fixed ]; then echo "서명: 고정 인증서"
  else echo "서명: 임시 서명. 다시 빌드해 설치하면 아래 권한을 다시 켜야 할 수 있다"; fi
  cat <<EOF

직접 할 일:
  1. 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에서 + 를 눌러 아래 파일을 추가하고 켠다.
     (파일 고르는 창에서 Command+Shift+G를 누르면 위치를 붙여 넣을 수 있다)
     $PROGRAM
  2. 켠 뒤 도우미를 다시 시작한다: launchctl kickstart -k $DOMAIN/$LABEL
  3. 첫 문자를 보낼 때 "메시지를 제어하도록 허용" 창이 뜨면 허용을 누른다.
EOF
}

show_status() {
  local pid
  pid=$(running_pid)
  if [ -x "$PROGRAM" ] && [ -f "$PLIST" ]; then echo "설치: 됨 ($PROGRAM)"
  elif [ -e "$INSTALL_DIR" ] || [ -e "$PLIST" ]; then echo "설치: 일부만 있음(다시 설치 필요)"
  else echo "설치: 안 됨"; fi
  if [ -n "$pid" ]; then echo "실행: 실행 중 (pid $pid)"
  elif is_registered; then echo "실행: 등록됐지만 멈춤"
  else echo "실행: 등록 안 됨"; fi
  if [ -S "$SOCKET" ]; then echo "소켓: 있음"; else echo "소켓: 없음"; fi
  [ -n "$pid" ]
}

uninstall_helper() {
  check_paths
  unload || die "도우미를 내리지 못해 파일을 지우지 않았다"
  rm -f "$PLIST" "$SOCKET"
  rm -rf "$INSTALL_DIR" "$WORK"
  cat <<EOF
제거했다: $LABEL
macOS 권한은 스크립트가 지울 수 없다. 시스템 설정 > 개인정보 보호 및 보안에서 직접 끈다:
  1. 전체 디스크 접근 권한 > HejoMessages
  2. 자동화 > HejoMessages > 메시지
EOF
}

case "${1:-install}" in
  install) install_helper ;;
  status) show_status ;;
  uninstall) uninstall_helper ;;
  *) echo "사용법: install.sh [install|status|uninstall]" >&2; exit 2 ;;
esac
