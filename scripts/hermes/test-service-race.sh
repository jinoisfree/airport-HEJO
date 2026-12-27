#!/usr/bin/env bash
# service.sh install|restart 의 재등록 경합(G1)과 게이트 전용 규칙(비밀번호 로그인만, 계약 1.2절) 시험. 가짜 launchctl·lsof 를 임시 PATH 맨 앞에 두고 돌린다.
#   bash scripts/hermes/test-service-race.sh
# 실제 launchctl·lsof 는 부르지 않고(가짜가 먼저 잡힌다), HOME·HERMES_HOME 도 임시 폴더라 실제 서비스·plist 에 손대지 않는다.
# 종료 코드: 0 전부 통과, 1 실패.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SERVICE="$HERE/service.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-svc-race.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; STATE="$TMP/state"; mkdir -p "$BIN" "$STATE" "$TMP/home"
GATE_ENV="$TMP/home/.hermes/hejo_app/gate.env"
seed_gate() { mkdir -p "$(dirname "$GATE_ENV")"; printf "HERMES_DASHBOARD_BASIC_AUTH_USERNAME='tester'\n" > "$GATE_ENV"; chmod 600 "$GATE_ENV"; }

# 가짜 launchctl: 상태는 $FAKE_STATE 의 파일들로 둔다. 호출은 calls.log 에 남긴다.
#   registered      등록됨
#   print_lag       bootout 뒤에도 print 가 성공하는 남은 횟수(내려가는 중)
#   port_lag        등록이 사라진 뒤에도 포트가 잡혀 있는 남은 lsof 횟수
#   boot_fail       bootstrap 이 실패해야 하는 남은 횟수(-1 이면 계속 실패)
#   lag_forever     있으면 bootout 이 끝나지 않는다(print 가 계속 성공)
cat > "$BIN/launchctl" <<'FAKE'
#!/bin/bash
S=${FAKE_STATE:?}
echo "launchctl $1" >> "$S/calls.log"
rd() { cat "$S/$1" 2>/dev/null || echo 0; }
case "$1" in
  print)
    [ -e "$S/lag_forever" ] && exit 0
    if [ -e "$S/registered" ]; then exit 0; fi
    n=$(rd print_lag)
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$S/print_lag"; exit 0; fi
    exit 113 ;;
  bootout)
    if [ -e "$S/registered" ]; then rm -f "$S/registered"; fi
    exit 0 ;;
  bootstrap)
    echo "bootstrap" >> "$S/bootstrap.log"
    if [ -e "$S/lag_forever" ] || [ "$(rd print_lag)" -gt 0 ] || [ "$(rd port_lag)" -gt 0 ]; then
      echo "Bootstrap failed: 5: Input/output error" >&2; exit 5
    fi
    n=$(rd boot_fail)
    if [ "$n" -ne 0 ]; then
      [ "$n" -gt 0 ] && echo $((n - 1)) > "$S/boot_fail"
      echo "Bootstrap failed: 5: Input/output error" >&2; exit 5
    fi
    touch "$S/registered"; exit 0 ;;
  kickstart) echo "kickstart 는 쓰지 않는다" >&2; exit 9 ;;
  *) exit 0 ;;
esac
FAKE
cat > "$BIN/lsof" <<'FAKE'
#!/bin/bash
S=${FAKE_STATE:?}
echo "lsof" >> "$S/calls.log"
[ -e "$S/lag_forever" ] && { echo "COMMAND PID"; exit 0; }
# 등록이 사라진 뒤에만 포트 잔여 횟수를 줄인다(등록돼 있으면 서비스가 쓰는 포트라 잡혀 있다고 본다).
if [ -e "$S/registered" ]; then echo "COMMAND PID"; exit 0; fi
n=$(cat "$S/port_lag" 2>/dev/null || echo 0)
if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$S/port_lag"; echo "COMMAND PID"; exit 0; fi
exit 1
FAKE
chmod +x "$BIN/launchctl" "$BIN/lsof"
cat > "$BIN/hermes" <<'FAKE'
#!/bin/bash
[ "$HERMES_DASHBOARD_BASIC_AUTH_USERNAME" = tester ] &&
  [ -f "$HERMES_WEB_DIST/index.html" ] &&
  [ "$*" = "dashboard --no-open --isolated --host 127.0.0.1 --port 59999" ]
FAKE
chmod +x "$BIN/hermes"

FAILS=0
pass() { echo "통과: $1"; }
fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }

# 한 시나리오 실행: run <이름> <서브명령> [상태 파일=값 ...]. 결과는 RC, CALLS(전체 호출), BOOTSTRAPS(bootstrap 횟수), OUT.
run() {
  local name=$1 sub=$2; shift 2
  rm -rf "$STATE"; mkdir -p "$STATE"
  : > "$STATE/calls.log"; : > "$STATE/bootstrap.log"
  local kv
  for kv in "$@"; do
    case "$kv" in *=*) printf '%s' "${kv#*=}" > "$STATE/${kv%%=*}" ;; *) touch "$STATE/$kv" ;; esac
  done
  # 서비스가 이미 등록돼 있는 시나리오는 'registered' 로 표시하고 plist 파일도 만든다(restart 가 요구한다).
  OUT=$(PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_STATE="$STATE" HOME="$TMP/home" HERMES_HOME="$TMP/home/.hermes" \
    HERMES_BIN="$BIN/hermes" HEJO_PORT=59999 \
    HEJO_BOOTOUT_WAIT_SECONDS="${WAIT:-5}" HEJO_POLL_INTERVAL=0.05 HEJO_BOOTSTRAP_RETRY_DELAY=0.1 \
    bash "$SERVICE" "$sub" 2>&1)
  RC=$?
  CALLS=$(cat "$STATE/calls.log")
  BOOTSTRAPS=$(wc -l < "$STATE/bootstrap.log" | tr -d ' ')
  BOOTOUTS=$(grep -c '^launchctl bootout' "$STATE/calls.log" || true)
}
seed_plist() { mkdir -p "$TMP/home/Library/LaunchAgents"; : > "$TMP/home/Library/LaunchAgents/app.hejo.hermes-web.plist"; }

# 0. 게이트 설정이 없으면 install 은 서비스를 만들지 않는다(루프백 모드 서비스 없음).
run "게이트 없음" install
[ "$RC" -ne 0 ] && [ "$BOOTSTRAPS" -eq 0 ] && [ ! -e "$TMP/home/Library/LaunchAgents/app.hejo.hermes-web.plist" ] && printf '%s' "$OUT" | grep -q '비밀번호 로그인만 지원' \
  && pass "게이트 없음: install 거부(plist·bootstrap 없음, 안내 출력)" || fail "게이트 없음 rc=$RC bootstrap=$BOOTSTRAPS"
seed_gate
export HERMES_WEB_DIST="$TMP/web dist"
run "UI 없음" install registered
[ "$RC" -ne 0 ] && [ "$BOOTSTRAPS" -eq 0 ] && [ "$BOOTOUTS" -eq 0 ] && printf '%s' "$OUT" | grep -q HERMES_WEB_DIST \
  && pass "UI 미준비: 기존 서비스를 내리기 전에 거부" || fail "UI 미준비: install rc=$RC"
mkdir -p "$HERMES_WEB_DIST"; touch "$HERMES_WEB_DIST/index.html"

# 1. 등록 안 됨: bootout 없이 bootstrap 한 번.
run "첫 설치" install
[ "$RC" -eq 0 ] && [ "$BOOTSTRAPS" -eq 1 ] && [ "$BOOTOUTS" -eq 0 ] && pass "첫 설치: bootout 없이 bootstrap 1회" || fail "첫 설치 rc=$RC bootstrap=$BOOTSTRAPS bootout=$BOOTOUTS"
printf '%s' "$OUT" | grep -q '모드: 게이트(비밀번호 로그인)' && grep -q 'gate.env' "$TMP/home/Library/LaunchAgents/app.hejo.hermes-web.plist" \
  && pass "첫 설치: 게이트 모드 plist(gate.env를 읽어 실행)" || fail "첫 설치: 게이트 모드 plist가 아니다"
plist="$TMP/home/Library/LaunchAgents/app.hejo.hermes-web.plist"
python3 -I -c '
import plistlib, subprocess, sys
with open(sys.argv[1], "rb") as src:
    p = plistlib.load(src)
if sys.argv[2] not in p["ProgramArguments"]:
    sys.exit(1)
sys.exit(subprocess.call(p["ProgramArguments"], env=p["EnvironmentVariables"]))
' "$plist" "$BIN/hermes" && pass "전용 대시보드에 준비된 UI 경로 전달" || fail "대시보드 실행 인자·UI 경로"

# 2. 재설치 + 등록이 늦게 사라짐 + 포트가 늦게 풀림: 기다린 뒤 첫 bootstrap 이 성공해야 한다(가짜는 아직 내려가는 중이면 실패시킨다).
run "재설치 경합" install registered print_lag=4 port_lag=3
[ "$RC" -eq 0 ] && [ "$BOOTOUTS" -eq 1 ] && [ "$BOOTSTRAPS" -eq 1 ] && pass "재설치 경합: bootout 완료를 기다려 bootstrap 1회로 성공" || fail "재설치 경합 rc=$RC bootout=$BOOTOUTS bootstrap=$BOOTSTRAPS"
printf '%s\n' "$CALLS" | grep -q '^launchctl print' && printf '%s\n' "$CALLS" | grep -q '^lsof' && pass "재설치 경합: print·lsof 로 완료를 확인" || fail "재설치 경합: 완료 확인 호출 없음"

# 3. restart 도 같은 경로. bootstrap 이 두 번 실패한 뒤 성공 -> 3회 호출.
seed_plist
run "restart 재시도" restart registered print_lag=2 boot_fail=2
[ "$RC" -eq 0 ] && [ "$BOOTSTRAPS" -eq 3 ] && [ "$BOOTOUTS" -eq 1 ] && pass "restart: bootstrap 2번 실패 뒤 3번째에 성공" || fail "restart 재시도 rc=$RC bootstrap=$BOOTSTRAPS bootout=$BOOTOUTS"
printf '%s\n' "$CALLS" | grep -q 'kickstart' && fail "restart 가 kickstart 를 불렀다" || pass "restart: kickstart 안 씀"

# 4. 재시도 한도: 처음 1회 + 재시도 3회 = 4회 실패하면 비-0.
seed_plist
run "계속 실패" install registered boot_fail=-1
[ "$RC" -ne 0 ] && [ "$BOOTSTRAPS" -eq 4 ] && pass "계속 실패: bootstrap 4회(처음 1 + 재시도 3) 뒤 비-0 종료" || fail "계속 실패 rc=$RC bootstrap=$BOOTSTRAPS"

# 4b. 3회 실패 뒤 4번째 성공은 통과(한도 경계).
run "경계" install registered boot_fail=3
[ "$RC" -eq 0 ] && [ "$BOOTSTRAPS" -eq 4 ] && pass "경계: 3번 실패 뒤 4번째에 성공" || fail "경계 rc=$RC bootstrap=$BOOTSTRAPS"

# 5. bootout 이 끝나지 않으면 제한 시간 뒤 bootstrap 하지 않고 비-0.
WAIT=1 run "내려가지 않음" install registered lag_forever
unset WAIT
[ "$RC" -ne 0 ] && [ "$BOOTSTRAPS" -eq 0 ] && pass "bootout 미완료: 제한 시간 뒤 bootstrap 없이 비-0 종료" || fail "내려가지 않음 rc=$RC bootstrap=$BOOTSTRAPS"
printf '%s' "$OUT" | grep -q '안에 서비스가 내려가지 않았다' && pass "bootout 미완료: 사유 출력" || fail "bootout 미완료: 사유 없음"

# 6. restart: 등록 없음이면 거부(아무것도 안 부름).
run "restart 미등록" restart
[ "$RC" -ne 0 ] && [ "$BOOTSTRAPS" -eq 0 ] && [ "$BOOTOUTS" -eq 0 ] && pass "restart 미등록: 거부" || fail "restart 미등록 rc=$RC"

# 6b. gate.sh enable 로 비밀번호를 바꿔도 gate.env 의 다른 줄은 글자까지 남고 세션 서명 값도 그대로다. 값은 화면에 나오지 않는다.
cat > "$BIN/tailscale" <<'FAKE'
#!/bin/bash
case "$*" in
  "status --json") echo '{"Self":{"DNSName":"mac.example.com."}}' ;;
  "serve status --json") echo '{"TCP":{"59999":{"HTTPS":true}},"Web":{"mac.example.com:59999":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:59999"}}}}}' ;;
  *) exit 1 ;;
esac
FAKE
cat > "$BIN/curl" <<'FAKE'
#!/bin/bash
echo '{"auth_required":true}'
FAKE
chmod +x "$BIN/tailscale" "$BIN/curl"
cat > "$TMP/kept" <<'LINES'
# 백업 볼륨
HEJO_RECALL_VOLUME_UUID=00000000-0000-0000-0000-000000000000
HEJO_RECALL_MOUNT='/Volumes/Example Disk'

  export HEJO_FINANCE_PORT="59998"
umask 077
LINES
{ echo "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH='scrypt\$old'"; cat "$TMP/kept"
  echo "export HERMES_DASHBOARD_BASIC_AUTH_SECRET='old-secret'"; } >> "$GATE_ENV"
cat > "$TMP/credentials" <<'LINES'
HERMES_DASHBOARD_BASIC_AUTH_USERNAME=tester
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=scrypt$16384$8$1$AAAA$BBBB
LINES
chmod 600 "$TMP/credentials"
cat > "$TMP/want" <<'LINES'
HERMES_DASHBOARD_PUBLIC_URL='https://mac.example.com:59999'
HERMES_DASHBOARD_BASIC_AUTH_USERNAME='tester'
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH='scrypt$16384$8$1$AAAA$BBBB'
HERMES_DASHBOARD_BASIC_AUTH_SECRET='old-secret'
LINES
cat "$TMP/kept" >> "$TMP/want"
rm -rf "$STATE"; mkdir -p "$STATE"; touch "$STATE/registered"
OUT=$(PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_STATE="$STATE" HOME="$TMP/home" HERMES_HOME="$TMP/home/.hermes" HERMES_BIN="$BIN/hermes" HEJO_PORT=59999 \
  HEJO_POLL_INTERVAL=0.05 bash "$HERE/gate.sh" enable --credentials-file "$TMP/credentials" 2>&1); RC=$?
[ "$RC" -eq 0 ] && cmp -s "$TMP/want" "$GATE_ENV" && [ "$(stat -f %Lp "$GATE_ENV")" = 600 ] \
  && pass "gate.sh enable: 맡은 네 값만 바꾸고 다른 줄은 그대로" || fail "gate.sh enable rc=$RC"
printf '%s' "$OUT" | grep -qE 'old-secret|scrypt|Example Disk|59998|mac\.example' && fail "gate.sh enable 이 값을 화면에 찍었다" || pass "gate.sh enable: 값을 화면에 찍지 않음"

# 7. 다른 프로세스가 포트를 쓰는데 우리 서비스가 아니면 install 은 멈춘다(기존 동작 유지).
rm -rf "$STATE"; mkdir -p "$STATE"; : > "$STATE/calls.log"; : > "$STATE/bootstrap.log"
cat > "$BIN/lsof" <<'FAKE'
#!/bin/bash
echo "COMMAND PID"; exit 0
FAKE
OUT=$(PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_STATE="$STATE" HOME="$TMP/home" HERMES_HOME="$TMP/home/.hermes" HERMES_BIN=/usr/bin/true HEJO_PORT=59999 bash "$SERVICE" install 2>&1); RC=$?
[ "$RC" -ne 0 ] && [ ! -s "$STATE/bootstrap.log" ] && pass "다른 프로세스가 포트 사용: install 거부" || fail "포트 사용 거부 rc=$RC"

# 7b. gate.sh disable 은 거부한다: gate.env 그대로, launchctl 을 부르지 않는다(루프백 재등록 없음).
rm -rf "$STATE"; mkdir -p "$STATE"; : > "$STATE/calls.log"; : > "$STATE/bootstrap.log"
before=$(cksum < "$GATE_ENV")
OUT=$(PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_STATE="$STATE" HOME="$TMP/home" HERMES_HOME="$TMP/home/.hermes" HERMES_BIN=/usr/bin/true HEJO_PORT=59999 bash "$HERE/gate.sh" disable 2>&1); RC=$?
[ "$RC" -eq 2 ] && [ "$(cksum < "$GATE_ENV")" = "$before" ] && [ ! -s "$STATE/calls.log" ] && printf '%s' "$OUT" | grep -q '거부: HEJO는 비밀번호 로그인' \
  && pass "gate.sh disable: 거부(종료 2, gate.env 그대로, launchctl 호출 없음)" || fail "gate.sh disable rc=$RC"
grep -n '루프백' "$SERVICE" "$HERE/gate.sh" "$HERE/lib.sh" "$HERE/health.sh" | grep -v '없음\|없다\|않는다\|금지' >/dev/null && fail "운영 도구에 루프백 모드 경로가 남았다" || pass "service.sh·gate.sh·lib.sh·health.sh 에 루프백 모드 경로 없음"

# 7c. rollback.sh 는 hejo_app 만 끄고 걷어 낸다. 옛 hejo 는 켜지 않고 플러그인 DB 는 남긴다.
cat > "$BIN/hermes" <<'FAKE'
#!/bin/bash
echo "$*" >> "$FAKE_STATE/hermes.log"
FAKE
rm -rf "$STATE"; mkdir -p "$STATE" "$TMP/home/.hermes/plugins/hejo_app"; touch "$TMP/home/.hermes/hejo_app/hejo.db"
OUT=$(PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_STATE="$STATE" HOME="$TMP/home" HERMES_HOME="$TMP/home/.hermes" HERMES_BIN="$BIN/hermes" HEJO_PORT=59999 bash "$HERE/rollback.sh" --yes 2>&1); RC=$?
[ "$RC" -eq 0 ] && [ "$(cat "$STATE/hermes.log")" = "plugins disable hejo_app" ] && [ ! -e "$TMP/home/.hermes/plugins/hejo_app" ] \
  && [ ! -e "$GATE_ENV" ] && [ -e "$TMP/home/.hermes/hejo_app/hejo.db" ] \
  && pass "rollback.sh: hejo_app 만 걷어 내고 옛 hejo 는 켜지 않음" || fail "rollback.sh rc=$RC"

# 8. 실제 launchctl 을 부르지 않았다는 확인: service.sh 가 launchctl·lsof 를 절대 경로로 부르지 않는다.
if grep -nE '(/bin|/usr/bin|/sbin)/(launchctl|lsof)' "$SERVICE" >/dev/null; then fail "service.sh 가 launchctl/lsof 를 절대 경로로 부른다"; else pass "service.sh 는 PATH 로만 launchctl·lsof 를 부른다(가짜가 먼저 잡힘)"; fi

echo "---"
if [ "$FAILS" -eq 0 ]; then echo "service 경합 시험 통과"; exit 0; else echo "service 경합 시험 실패: $FAILS 건" >&2; exit 1; fi
