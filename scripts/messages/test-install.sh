#!/usr/bin/env bash
# install.sh 시험. 임시 저장소·임시 홈과 가짜 swift·launchctl·codesign·security로만 돈다.
#   bash scripts/messages/test-install.sh
# 실제 홈·launchd·키체인을 건드리지 않는다. plist 확인에 쓰는 plutil만 진짜다. 종료 코드: 0 모두 통과, 1 실패.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/hejo-messages-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
export FAKE="$T/fake" PATH="$T/bin:$PATH"
# 공백과 XML 특수문자가 든 경로로 모든 시험을 돌린다.
export HOME="$T/ho me & <집> \"q\" 'a'"
export HERMES_HOME="$HOME/her mes & <h>"
unset HEJO_SIGNING_IDENTITY
mkdir -p "$T/bin" "$FAKE/out" "$HOME" "$HERMES_HOME/hejo_app" \
  "$T/repo/scripts/messages" "$T/repo/scripts/hermes" "$T/repo/apps/macos/HejoMessages"
cp "$HERE/install.sh" "$T/repo/scripts/messages/"
cp "$HERE/../hermes/lib.sh" "$T/repo/scripts/hermes/"
touch "$T/repo/apps/macos/HejoMessages/Package.swift"

DIR="$HOME/Library/Application Support/HEJO/Messages"
WORK="$HOME/Library/Application Support/HEJO/.Messages.installing"
PLIST="$HOME/Library/LaunchAgents/app.hejo.messages.plist"
SOCKET="$HERMES_HOME/hejo_app/messages.sock"

# $FAKE/build_fail 이 있으면 빌드가 실패한다. 실행 파일의 내용은 $FAKE/version 이다.
cat > "$T/bin/swift" <<'STUB'
#!/bin/bash
echo "$*" >> "$FAKE/swift.log"
case "$*" in *--show-bin-path*) echo "$FAKE/out"; exit 0 ;; esac
[ ! -e "$FAKE/build_fail" ] || exit 1
cp "$FAKE/version" "$FAKE/out/HejoMessages"; chmod 755 "$FAKE/out/HejoMessages"
for name in PhoneNumberKit_PhoneNumberKit Other_Other; do
  mkdir -p "$FAKE/out/$name.bundle"; echo data > "$FAKE/out/$name.bundle/data.json"
done
STUB
# $FAKE/boot_fail 에 적힌 횟수만큼 등록이 실패한다. $FAKE/lag 에 적힌 횟수만큼 내린 뒤에도 등록이 남아 보인다.
cat > "$T/bin/launchctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$FAKE/launchctl.log"
take() { local n; n=$(cat "$FAKE/$1" 2>/dev/null || echo 0); [ "$n" -gt 0 ] && echo $((n - 1)) > "$FAKE/$1"; }
case "$1" in
  print)
    if [ -e "$FAKE/registered" ]; then
      printf '%s = {\n\tstate = running\n' "$2"
      [ -e "$FAKE/stopped" ] || printf '\tpid = 4242\n'
      printf '}\n'; exit 0
    fi
    take lag || exit 113 ;;
  bootout) rm "$FAKE/registered" ;;
  bootstrap)
    [ ! -e "$FAKE/registered" ] && [ -f "$3" ] || exit 5
    if take boot_fail; then exit 5; fi
    touch "$FAKE/registered" ;;
  *) exit 9 ;;
esac
STUB
cat > "$T/bin/codesign" <<'STUB'
#!/bin/bash
echo "$*" >> "$FAKE/codesign.log"
[ ! -e "$FAKE/sign_fail" ]
STUB
cat > "$T/bin/security" <<'STUB'
#!/bin/bash
[ "$1" = find-identity ] || exit 9
cat "$FAKE/identities" 2>/dev/null
STUB
printf '#!/bin/bash\n' > "$T/bin/sleep"
chmod +x "$T/bin/"*

fail=0
pass() { echo "통과: $1"; }
bad() { echo "실패: $1"; fail=1; sed 's/^/    /' "$T/out"; }
# run <명령> : 결과 코드는 rc, 출력은 $T/out
run() { rc=0; /bin/bash "$T/repo/scripts/messages/install.sh" "$@" > "$T/out" 2>&1 || rc=$?; }
value() { plutil -extract "$1" raw -o - "$PLIST"; }
mode() { stat -f %Lp "$1"; }
installed() { [ "$(cat "$DIR/HejoMessages" 2>/dev/null)" = "$1" ] && [ ! -e "$WORK" ] && [ -e "$FAKE/registered" ]; }
make_socket() {
  python3 -I -c 'import os, socket, sys; os.chdir(sys.argv[1]); socket.socket(socket.AF_UNIX).bind("messages.sock")' "$(dirname "$SOCKET")"
}

run status
[ "$rc" -eq 1 ] && grep -q '설치: 안 됨' "$T/out" && pass "설치 전 상태는 1" || bad "설치 전 상태"

echo one > "$FAKE/version"
run
[ "$rc" -eq 0 ] && installed one && pass "기본 명령으로 설치·등록" || bad "처음 설치(종료 $rc)"
grep -q -- '^build -c release --force-resolved-versions --package-path .*/apps/macos/HejoMessages$' "$FAKE/swift.log" \
  && pass "고정된 버전으로만 빌드" || bad "빌드 인자"
[ "$(mode "$DIR")" = 700 ] && [ "$(mode "$DIR/HejoMessages")" = 700 ] && [ "$(mode "$PLIST")" = 600 ] \
  && pass "설치 폴더 0700, plist 0600" || bad "권한"
[ -f "$DIR/PhoneNumberKit_PhoneNumberKit.bundle/data.json" ] && [ -f "$DIR/Other_Other.bundle/data.json" ] \
  && pass "자원 묶음을 실행 파일 옆에 설치" || bad "자원 묶음"
plutil -lint "$PLIST" > /dev/null && [ "$(value Label)" = app.hejo.messages ] \
  && [ "$(value ProgramArguments)" = 1 ] && [ "$(value ProgramArguments.0)" = "$DIR/HejoMessages" ] \
  && [ "$(value EnvironmentVariables.HERMES_HOME)" = "$HERMES_HOME" ] \
  && [ "$(value EnvironmentVariables.IMSG_CONTACTS_SOURCE)" = addressbook ] \
  && [ "$(value RunAtLoad)" = true ] && [ "$(value KeepAlive)" = true ] \
  && [ "$(value StandardOutPath)" = /dev/null ] && [ "$(value StandardErrorPath)" = /dev/null ] \
  && pass "특수문자 경로가 든 plist 내용" || bad "plist 내용"
grep -q -- '--sign - --identifier app.hejo.messages' "$FAKE/codesign.log" && grep -q '권한을 다시 켜야' "$T/out" \
  && pass "인증서가 없으면 임시 서명하고 알림" || bad "임시 서명"
grep -qF "$DIR/HejoMessages" "$T/out" && grep -q '전체 디스크 접근 권한' "$T/out" && grep -q '메시지를 제어하도록 허용' "$T/out" \
  && pass "직접 할 일 안내" || bad "직접 할 일 안내"

make_socket
: > "$FAKE/launchctl.log"
run status
[ "$rc" -eq 0 ] && grep -q 'pid 4242' "$T/out" && grep -q '소켓: 있음' "$T/out" && ! grep -qv '^print ' "$FAKE/launchctl.log" \
  && pass "실행 중 상태는 0, pid와 소켓 표시" || bad "실행 중 상태(종료 $rc)"
touch "$FAKE/stopped"; run status; rm "$FAKE/stopped"
[ "$rc" -eq 1 ] && grep -q '등록됐지만 멈춤' "$T/out" && pass "등록만 되고 멈춘 상태는 1" || bad "멈춘 상태(종료 $rc)"

# 다시 설치: 내려가는 데 시간이 걸리고 등록이 두 번 실패해도 끝낸다. 옛 설치에만 있던 파일은 남지 않는다.
SHA=0123456789ABCDEF0123456789ABCDEF01234567
printf '  1) %s "HEJO Local Signing" (CSSMERR_TP_NOT_TRUSTED)\n  2) %s "HEJO Local Signing 2"\n' "$SHA" "${SHA/0/F}" > "$FAKE/identities"
echo two > "$FAKE/version"; touch "$DIR/removed"; echo 3 > "$FAKE/lag"; echo 2 > "$FAKE/boot_fail"; : > "$FAKE/codesign.log"
run install
[ "$rc" -eq 0 ] && installed two && [ ! -e "$DIR/removed" ] && pass "다시 설치하면 새 파일로 바뀌고 다시 시작" || bad "다시 설치(종료 $rc)"
grep -qF -- "--sign $SHA --identifier app.hejo.messages" "$FAKE/codesign.log" \
  && grep -qF "certificate leaf = H\"$(printf '%s' "$SHA" | tr 'A-F' 'a-f')\"" "$FAKE/codesign.log" \
  && grep -q '서명: 고정 인증서' "$T/out" && pass "고정 인증서가 있으면 그것으로 서명" || bad "고정 인증서 서명"

# 실패 때 옛 설치(two)가 남는다.
echo three > "$FAKE/version"; cp "$PLIST" "$T/plist.before"
kept() { [ "$rc" -ne 0 ] && installed two && cmp -s "$PLIST" "$T/plist.before"; }
touch "$FAKE/build_fail"; run install; rm "$FAKE/build_fail"
kept && pass "빌드 실패 때 옛 설치 유지" || bad "빌드 실패(종료 $rc)"
touch "$FAKE/sign_fail"; run install; rm "$FAKE/sign_fail"
kept && pass "서명 실패 때 옛 설치 유지" || bad "서명 실패(종료 $rc)"
HEJO_SIGNING_IDENTITY="No Such" run install
kept && grep -q '찾지 못했다' "$T/out" && pass "지정한 인증서가 없으면 임시 서명으로 넘어가지 않음" || bad "없는 인증서(종료 $rc)"
echo 4 > "$FAKE/boot_fail"; HERMES_HOME="$HOME/other" run install
kept && grep -q '옛 설치로 되돌렸다' "$T/out" && pass "등록 실패 때 옛 파일과 plist로 되돌려 다시 띄움" || bad "등록 실패(종료 $rc)"

# 예상 밖의 자리는 지우지 않는다.
mv "$DIR" "$T/elsewhere"; ln -s "$T/elsewhere" "$DIR"
run uninstall
[ "$rc" -eq 1 ] && [ -f "$T/elsewhere/HejoMessages" ] && [ -f "$PLIST" ] && [ -e "$FAKE/registered" ] \
  && pass "설치 폴더가 링크면 아무것도 지우지 않음" || bad "링크인 설치 폴더(종료 $rc)"
rm "$DIR"; mv "$T/elsewhere" "$DIR"
rm "$SOCKET"; echo keep > "$SOCKET"
run uninstall
[ "$rc" -eq 1 ] && [ -f "$SOCKET" ] && [ -d "$DIR" ] && pass "소켓이 아닌 파일이면 지우지 않음" || bad "소켓이 아닌 파일(종료 $rc)"
rm "$SOCKET"; make_socket

touch "$HERMES_HOME/hejo_app/hejo.db" "$HOME/Library/Application Support/HEJO/other"
run uninstall
gone() { [ "$rc" -eq 0 ] && [ ! -e "$DIR" ] && [ ! -e "$PLIST" ] && [ ! -e "$SOCKET" ] && [ ! -e "$FAKE/registered" ]; }
gone && [ -f "$HERMES_HOME/hejo_app/hejo.db" ] && [ -f "$HOME/Library/Application Support/HEJO/other" ] \
  && pass "제거하면 설치한 것만 지움" || bad "제거(종료 $rc)"
grep -q '전체 디스크 접근 권한' "$T/out" && grep -q '자동화' "$T/out" && pass "권한을 끌 두 곳 안내" || bad "권한 안내"
run uninstall
gone && pass "두 번 제거해도 성공" || bad "두 번 제거(종료 $rc)"
run nope
[ "$rc" -eq 2 ] && pass "모르는 명령은 2" || bad "모르는 명령(종료 $rc)"
exit "$fail"
