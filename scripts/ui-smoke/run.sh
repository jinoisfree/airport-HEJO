#!/usr/bin/env bash
# HEJO AX 스모크: 손쉬운 사용(Accessibility) API로 HEJO.app 을 실제로 눌러 controls.md 항목을 확인한다.
#   bash scripts/ui-smoke/run.sh [--app <HEJO.app>] [--strict] [--list] [-h]
#
# 순서: (1) 손쉬운 사용 권한 점검 — 없으면 아무것도 실행하지 않고 종료 코드 3 + 수동 체크리스트 출력.
#       (2) 임시 HERMES_HOME + 다른 루프백 포트 + 시험 전용 계정(무작위)으로 게이트 모드 대시보드(scripts/hermes/e2e-gate.sh 와 같은 방식)를 띄운다.
#       (3) HEJO.app(scripts/package/build-app.sh, 임시 폴더 출력)을 `-hejo.connection.address http://127.0.0.1:<포트>` 로 띄워
#           AX 로 로그인하고 T1·G1·G3·C1–C4·H1·H4·I1–I4·I6·M1 을 누른다. 결과는 플러그인 DB(sqlite3 읽기)와 화면 AX 상태로 확인한다.
#       (4) 항목마다 PASS/FAIL/SKIP + 이유 한 줄, 마지막에 요약. trap 으로 앱·대시보드·키체인 시험 항목·임시 폴더를 정리한다.
# 종료 코드: 0 실패 없음, 1 실패(또는 --strict 에서 SKIP 있음), 2 사용법·도구 오류, 3 손쉬운 사용 권한 없음.
# 비밀번호·토큰은 출력·기록하지 않는다(시험 계정은 실행마다 무작위, 임시 폴더·프로세스 환경에만 있다).
# 실제 ~/.hermes·실제 9119 서비스는 쓰지 않는다. 앱은 시험 전용 번들 ID 로 다시 서명해 실제 앱 설정과 분리한다.
# bash 3.2(macOS 기본)에서 돈다.
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
CHECKLIST="$HERE/checklist.md"
EXIT_NOPERM=3

STRICT=0
APP_SRC=${HEJO_UI_SMOKE_APP:-}
DEBUG=${HEJO_UI_SMOKE_DEBUG:-0}

die() { echo "오류: $*" >&2; exit 2; }

usage() {
  cat <<'USAGE'
사용법: bash scripts/ui-smoke/run.sh [옵션]
  --app <HEJO.app>  이미 만든 앱 번들을 쓴다(없으면 build-app.sh 로 임시 폴더에 만든다). HEJO_UI_SMOKE_APP 도 같다.
  --strict          SKIP(미검증)이 있어도 종료 코드 1 로 본다.
  --list            수동 체크리스트만 출력하고 끝낸다.
  -h, --help        이 도움말.
환경 변수: HEJO_UI_SMOKE_FAKE_NO_PERMISSION=1 이면 권한 없음 경로를 시험한다. HEJO_UI_SMOKE_DEBUG=1 이면 실패 시 AX 트리(보안 입력칸 값 제외)를 표준 오류로 덮어 쓴다.
종료 코드: 0 실패 없음 / 1 실패 / 2 사용법·도구 오류 / 3 손쉬운 사용 권한 없음.
USAGE
}

print_checklist() {
  [ -f "$CHECKLIST" ] || die "체크리스트 파일이 없다: $CHECKLIST"
  echo "수동 확인 목록(사용자가 직접 확인, 원본: scripts/ui-smoke/checklist.md):"
  grep '^- ' "$CHECKLIST"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --app) [ $# -ge 2 ] || die "--app 값이 없다"; APP_SRC=$2; shift 2 ;;
    --strict) STRICT=1; shift ;;
    --list) print_checklist; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "알 수 없는 인자: $1" ;;
  esac
done

# ---------------------------------------------------------------------------------------------------------
# (1) 손쉬운 사용 권한 점검. 아무것도 만들거나 띄우기 전에 한다(컴파일·앱·대시보드 없음).
#     권한 요청 창은 띄우지 않는다(AXIsProcessTrusted, 프롬프트 옵션 없음). 점검은 이 셸을 띄운 앱(터미널 등)의 권한이다.
# ---------------------------------------------------------------------------------------------------------
ax_trusted() {
  [ "${HEJO_UI_SMOKE_FAKE_NO_PERMISSION:-0}" = 1 ] && return 1   # 권한 없음 경로 시험용(이 스크립트 자체 시험)
  python3 -I -c '
import ctypes, sys
lib = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
lib.AXIsProcessTrusted.restype = ctypes.c_bool
sys.exit(0 if lib.AXIsProcessTrusted() else 1)
' 2>/dev/null
}

no_permission() {
  echo "[미검증] 손쉬운 사용 권한 없음"
  echo "이 스크립트를 실행한 앱(터미널 등)에 손쉬운 사용 권한이 없어 AX 스모크를 실행하지 않았다(앱·대시보드·임시 폴더 모두 만들지 않음)."
  echo "허용하려면: 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용 에서 이 터미널 앱을 켜고, 다시 실행한다."
  echo "권한 허용은 사용자 몫이다. 그 전까지 아래 항목은 [미검증]이며 사용자가 직접 확인한다."
  echo
  print_checklist
  exit "$EXIT_NOPERM"
}

[ "$(uname -s)" = Darwin ] || die "macOS 에서만 동작한다"
command -v python3 >/dev/null 2>&1 || die "python3 이(가) 필요하다"
ax_trusted || no_permission

# ---------------------------------------------------------------------------------------------------------
# 권한이 있으면 여기부터 실행한다.
# ---------------------------------------------------------------------------------------------------------
for tool in swiftc sqlite3 curl tar security plutil codesign lsof; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool 이(가) 필요하다"
done
. "$REPO/scripts/hermes/lib.sh"          # 정의만 한다(HERMES_BIN 등). 이 파일은 읽기만 한다.
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"
REAL_HOME_DIR=$(cd "$HERMES_HOME" 2>/dev/null && pwd -P || echo "$HERMES_HOME")

TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-uismoke.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
DASH_PID=
APP_PID=
PORT=
PASSWORD=
BUNDLE_ID="app.hejo.HEJO.uismoke"        # 시험 전용(실제 app.hejo.HEJO 설정과 분리)
KEYCHAIN_SERVICE="hejo.app.credentials"  # KeychainCredentialStore.defaultService 와 같은 상수
AX=
BASE=
DB=

kill_app() {
  [ -n "$APP_PID" ] || return 0
  if kill -0 "$APP_PID" 2>/dev/null; then
    kill -TERM "$APP_PID" 2>/dev/null || true
    local i=0
    while [ "$i" -lt 12 ] && kill -0 "$APP_PID" 2>/dev/null; do i=$((i + 1)); sleep 0.25; done
    kill -KILL "$APP_PID" 2>/dev/null || true
  fi
  wait "$APP_PID" 2>/dev/null || true
}

# 정리: 앱 → 대시보드(프로세스 그룹) → 시험 키체인 항목·시험 앱 설정 → 임시 폴더. 남은 것이 있으면 알리고 비-0.
cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  kill_app
  if [ -n "$DASH_PID" ]; then
    kill -TERM -- "-$DASH_PID" 2>/dev/null || kill -TERM "$DASH_PID" 2>/dev/null || true
    local i=0
    while [ "$i" -lt 20 ] && kill -0 "$DASH_PID" 2>/dev/null; do i=$((i + 1)); sleep 0.25; done
    kill -KILL -- "-$DASH_PID" 2>/dev/null || true
    wait "$DASH_PID" 2>/dev/null || true
  fi
  if [ -n "$PORT" ]; then
    # 앱이 로그인 직후 저장한 키체인 항목(주소별 계정 이름, 이 실행의 무작위 포트라 이 실행 것만 지운다).
    security delete-generic-password -s "$KEYCHAIN_SERVICE" -a "hermes-connection@127.0.0.1:$PORT" >/dev/null 2>&1 || true
  fi
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$BUNDLE_ID.plist"
  rm -rf "$TMP"
  local left_proc=0 left_dir=0 left_port=0 left_key=0 left_app=0
  if [ -n "$DASH_PID" ] && ps -A -o pgid= 2>/dev/null | tr -d ' ' | grep -qx "$DASH_PID"; then left_proc=1; fi
  if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then left_app=1; fi
  if [ -e "$TMP" ]; then left_dir=1; fi
  if [ -n "$PORT" ] && lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then left_port=1; fi
  if [ -n "$PORT" ] && security find-generic-password -s "$KEYCHAIN_SERVICE" -a "hermes-connection@127.0.0.1:$PORT" >/dev/null 2>&1; then left_key=1; fi
  if [ "$left_proc$left_app$left_dir$left_port$left_key" = 00000 ]; then
    echo "정리 확인: 앱·대시보드 프로세스 없음, 임시 폴더 없음, 포트 해제됨, 시험 키체인 항목 없음"
  else
    echo "정리 실패: 대시보드=$left_proc 앱=$left_app 폴더=$left_dir 포트=$left_port 키체인=$left_key (README 의 '정리 방법' 참고)" >&2
    [ "$rc" -ne 0 ] || rc=1
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

case "$TMP" in "$REAL_HOME_DIR"|"$REAL_HOME_DIR"/*) die "임시 폴더가 실제 HERMES_HOME 안이다" ;; esac
export HERMES_HOME="$TMP/hermes-home"
mkdir -p "$HERMES_HOME"
[ "$HERMES_HOME" != "$REAL_HOME_DIR" ] || die "HERMES_HOME 이 임시 폴더를 가리키지 않는다"
DB="$HERMES_HOME/hejo_app/hejo.db"

# ---------------------------------------------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------------------------------------------
N_PASS=0; N_FAIL=0; N_SKIP=0
RESULT_LINES=()
rec() { # 상태 ID 이유
  local status=$1 id=$2 reason=$3
  case "$status" in PASS) N_PASS=$((N_PASS + 1)) ;; FAIL) N_FAIL=$((N_FAIL + 1)) ;; SKIP) N_SKIP=$((N_SKIP + 1)) ;; esac
  local line
  line=$(printf '[%s] %-3s %s' "$status" "$id" "$reason")
  RESULT_LINES+=("$line")
  echo "$line"
}
step() { echo "· $*"; }

# ---------------------------------------------------------------------------------------------------------
# 도우미: AX, DB, API
# ---------------------------------------------------------------------------------------------------------
a_count() { "$AX" count "$APP_PID" "$@" 2>/dev/null; }
a_has() { "$AX" count "$APP_PID" "$@" >/dev/null 2>&1; }
a_wait() { local t=$1; shift; "$AX" wait "$APP_PID" "$t" "$@" >/dev/null 2>&1; }
a_press() { "$AX" press "$APP_PID" "$@" >/dev/null 2>&1; }
a_confirm() { "$AX" confirm "$APP_PID" "$@" >/dev/null 2>&1; }
a_get() { "$AX" get "$APP_PID" "$@" 2>/dev/null; }
a_set() { local v=$1; shift; printf '%s' "$v" | "$AX" set "$APP_PID" "$@" >/dev/null 2>&1; }
a_key() { "$AX" key "$APP_PID" "$1" >/dev/null 2>&1; }
a_gone() { # 시간 안에 요소가 사라지면 0
  local t=$1; shift
  local end=$((SECONDS + t))
  while [ "$SECONDS" -le "$end" ]; do
    a_has "$@" || return 0
    sleep 0.3
  done
  return 1
}
dbg_tree() {
  [ "$DEBUG" = 1 ] || return 0
  echo "---- AX 트리($1) ----" >&2
  "$AX" tree "$APP_PID" 40 >&2 2>/dev/null || true
  echo "----" >&2
}

dbq() { sqlite3 -readonly -batch "$DB" "$1" 2>/dev/null; }
sq() { printf '%s' "$1" | sed "s/'/''/g"; }   # SQL 문자열 리터럴용(시험이 만든 값만 넣는다)
# SQL 이 낸 첫 줄이 기대값과 같아질 때까지 기다린다.
db_wait_eq() { # 초 SQL 기대값
  local end=$((SECONDS + $1)) v
  while [ "$SECONDS" -le "$end" ]; do
    v=$(dbq "$2" | head -n 1)
    [ "$v" = "$3" ] && return 0
    sleep 0.4
  done
  return 1
}
db_wait_gt() { # 초 SQL 기준값(정수) — SQL 결과가 기준값보다 커질 때까지
  local end=$((SECONDS + $1)) v
  while [ "$SECONDS" -le "$end" ]; do
    v=$(dbq "$2" | head -n 1)
    [ -n "$v" ] && [ "$v" -gt "$3" ] 2>/dev/null && return 0
    sleep 0.4
  done
  return 1
}

jget() { python3 -I -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
api() { # 메서드 경로 [JSON 본문]
  local method=$1 path=$2 body=${3:-}
  if [ -n "$body" ]; then
    printf '%s' "$body" | curl -sS --max-time 60 -b "$TMP/cookies" -X "$method" -H 'Content-Type: application/json' \
      --data-binary @- "$BASE/api/plugins/$HEJO_PLUGIN_NAME$path"
  else
    curl -sS --max-time 60 -b "$TMP/cookies" -X "$method" "$BASE/api/plugins/$HEJO_PLUGIN_NAME$path"
  fi
}
rand_hex() { python3 -I -c 'import secrets; print(secrets.token_hex(int(__import__("sys").argv[1])))' "$1"; }

# ---------------------------------------------------------------------------------------------------------
# (2) 시험 대시보드(e2e-gate.sh 와 같은 방식, 그 파일은 고치지 않고 구조만 따른다)
# ---------------------------------------------------------------------------------------------------------
start_dashboard() {
  mkdir -p "$HERMES_HOME/plugins" "$TMP/stage"
  # 작업 폴더의 plugin/ 을 그대로 쓴다(6단계 변경 포함). 시험·캐시는 빼고 복사한다.
  tar -C "$REPO" --exclude=__pycache__ --exclude=tests --exclude='*.pyc' -cf - plugin | tar -x -C "$TMP/stage"
  [ -f "$TMP/stage/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 없다"
  mv "$TMP/stage/plugin" "$HERMES_HOME/plugins/$HEJO_PLUGIN_NAME"
  rm -rf "$TMP/stage"
  printf 'plugins:\n  enabled:\n    - %s\n' "$HEJO_PLUGIN_NAME" > "$HERMES_HOME/config.yaml"
  PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
  [ "$PORT" != "$HEJO_PORT" ] || die "고른 포트가 실제 서비스 포트와 같다"
  BASE="http://127.0.0.1:$PORT"
  PASSWORD=$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(24))')
  local secret
  secret=$(python3 -I -c 'import secrets; print(secrets.token_hex(32))')
  HERMES_DASHBOARD_BASIC_AUTH_USERNAME=ui-smoke-user \
  HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="$PASSWORD" \
  HERMES_DASHBOARD_BASIC_AUTH_SECRET="$secret" \
  HERMES_DASHBOARD_PUBLIC_URL=https://hejo-uismoke.example.test \
  python3 -I -c '
import os, sys
os.setsid()
os.execv(sys.argv[1], sys.argv[1:])
' "$HERMES_BIN" dashboard --no-open --skip-build --isolated --host 127.0.0.1 --port "$PORT" \
    > "$TMP/dashboard.log" 2>&1 < /dev/null &
  DASH_PID=$!
  disown "$DASH_PID" 2>/dev/null || true
  step "임시 대시보드 시작 중: 127.0.0.1:$PORT (--isolated 첫 기동은 의존 패키지 준비로 1~2분 걸릴 수 있다)"
}

wait_dashboard() {
  local i=0 v
  while [ "$i" -lt 240 ]; do
    kill -0 "$DASH_PID" 2>/dev/null || break
    v=$(curl -fsS --max-time 2 "$BASE/api/status" 2>/dev/null | python3 -I -c 'import json,sys; print(str(bool(json.load(sys.stdin).get("auth_required"))).lower())' 2>/dev/null || true)
    [ "$v" = true ] && return 0
    i=$((i + 1)); sleep 1
  done
  echo "대시보드 기동 실패(240초 안에 auth_required=true 가 되지 않음). 로그 요약:" >&2
  grep -Ei 'error|traceback|refus|auth' "$TMP/dashboard.log" 2>/dev/null | sed "s/$PASSWORD/<pw>/g" | tail -n 5 >&2 || true
  return 1
}

login_api() {
  local provider
  provider=$(curl -fsS --max-time 10 "$BASE/api/auth/providers" | python3 -I -c '
import json,sys
for p in json.load(sys.stdin)["providers"]:
    if p.get("supports_password"):
        print(p["name"]); break')
  [ -n "$provider" ] || return 1
  PROVIDER=$provider
  PW="$PASSWORD" PROV="$provider" python3 -I -c '
import json, os
print(json.dumps({"provider": os.environ["PROV"], "username": "ui-smoke-user", "password": os.environ["PW"], "next": "/"}))' \
    | curl -sS --max-time 20 -c "$TMP/cookies" -X POST -H 'Content-Type: application/json' --data-binary @- \
        "$BASE/auth/password-login" -o /dev/null -w '%{http_code}' | grep -qx 200
}

# 시드: 프로젝트 2개, 직원 1명(실제 임시 프로필, 고용 API), 주제 6개(조용한 1, 허락 대기 2, 진행 중 3).
seed_world() {
  SFX=$(rand_hex 3)
  PROJ_A="smoke-alpha-$SFX"; PROJ_B="smoke-bravo-$SFX"; P1="hejo-test-$SFX"
  PA=$(api POST /projects "{\"name\":\"$PROJ_A\"}" | jget id) || return 1
  PB=$(api POST /projects "{\"name\":\"$PROJ_B\"}" | jget id) || return 1
  api POST /hire "{\"template\":\"assistant\",\"name\":\"$P1\",\"project_id\":\"$PA\"}" | jget profile >/dev/null || return 1
  local name tid code
  for name in quiet held1 held2 busy1 busy2 busy3; do
    local resp
    resp=$(api POST "/projects/$PA/topics" "{\"title\":\"smoke-$name-$SFX\"}") || return 1
    tid=$(printf '%s' "$resp" | jget id) || return 1
    code=$(printf '%s' "$resp" | jget flight_code) || return 1
    eval "T_ID_$name=$tid; T_CODE_$name=$code; T_TITLE_$name=smoke-$name-$SFX"
  done
  python3 -I -c '
import json, sys
a = sys.argv
json.dump({"profile": a[1], "project_id": a[2], "held": [a[3], a[4]], "busy": [a[5], a[6], a[7]]}, open(a[8], "w"))
' "$P1" "$PA" "$T_ID_held1" "$T_ID_held2" "$T_ID_busy1" "$T_ID_busy2" "$T_ID_busy3" "$TMP/seed.json"
  python3 -I "$HERE/seed.py" "$DB" "$TMP/seed.json"
}

# ---------------------------------------------------------------------------------------------------------
# (3) 앱 준비와 실행
# ---------------------------------------------------------------------------------------------------------
prepare_app() {
  mkdir -p "$TMP/app"
  if [ -n "$APP_SRC" ]; then
    [ -d "$APP_SRC/Contents/MacOS" ] || die "HEJO.app 이 아니다: $APP_SRC"
    ditto "$APP_SRC" "$TMP/app/HEJO.app"
  else
    step "HEJO.app 만드는 중(release 빌드, 몇 분 걸릴 수 있다)"
    if ! bash "$REPO/scripts/package/build-app.sh" --out "$TMP/build" > "$TMP/build.log" 2>&1; then
      echo "앱 빌드 실패. 로그 끝부분:" >&2; tail -n 15 "$TMP/build.log" >&2
      return 1
    fi
    mv "$TMP/build/HEJO.app" "$TMP/app/HEJO.app"
  fi
  # 실제 앱 설정(UserDefaults)과 분리: 번들 ID 만 시험용으로 바꾸고 ad-hoc 으로 다시 서명한다.
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$TMP/app/HEJO.app/Contents/Info.plist" || return 1
  codesign --force --deep -s - "$TMP/app/HEJO.app" >/dev/null 2>&1 || return 1
  step "앱 준비 완료(시험용 번들 ID, 임시 폴더)"
}

launch_app() {
  "$TMP/app/HEJO.app/Contents/MacOS/HejoApp" -hejo.connection.address "http://127.0.0.1:$PORT" \
    > "$TMP/app.log" 2>&1 < /dev/null &
  APP_PID=$!
  disown "$APP_PID" 2>/dev/null || true
  local i=0
  while [ "$i" -lt 40 ]; do
    kill -0 "$APP_PID" 2>/dev/null || return 1
    # 메뉴 막대 아이콘(AXMenuExtra)이 AX 트리에 생기면 앱이 떴다고 본다(메뉴를 열지는 않는다).
    if "$AX" probe "$APP_PID" >/dev/null 2>&1 && "$AX" tree "$APP_PID" 3 2>/dev/null | grep -q AXMenuExtra; then return 0; fi
    i=$((i + 1)); sleep 0.5
  done
  return 1
}

LOGGED_IN=0
need_login() { [ "$LOGGED_IN" = 1 ]; }
skip_all_login() { rec SKIP "$1" "로그인 실패 또는 터미널 창 열기 실패로 실행 못 함"; }

select_topic() { # 이름(T_CODE_x 의 x). 행을 눌러 탑승권이 그 편명으로 바뀔 때까지 기다린다.
  local var=T_CODE_$1 code
  eval "code=\$$var"
  a_press role=AXButton "text~$code " || return 1
  a_wait 8 "text~탑승권 $code,"
}
select_project() { # 프로젝트 이름
  a_press role=AXButton "text~$1, " || return 1
  a_wait 8 role=AXStaticText "text~ $1"
}
# 입력창: 접근성 라벨 "메시지 입력"(AXTextArea/AXTextField)이 있으면 그것, 없으면 창의 마지막 텍스트 입력칸.
composer_q() {
  if a_has "role=AXTextField|AXTextArea" "text=메시지 입력"; then
    COMPOSER_Q=("role=AXTextField|AXTextArea" "text=메시지 입력")
  else
    COMPOSER_Q=("role=AXTextField|AXTextArea" "nth=-1")
  fi
}
composer_set() { composer_q; a_set "$1" "${COMPOSER_Q[@]}"; }
composer_text() { composer_q; a_get "${COMPOSER_Q[@]}"; }
composer_confirm() { composer_q; a_confirm "${COMPOSER_Q[@]}"; }
composer_click() { composer_q; "$AX" click "$APP_PID" "${COMPOSER_Q[@]}" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------------------------------------
# 항목별 시험
# ---------------------------------------------------------------------------------------------------------
test_login() {
  step "터미널 열기(메뉴 막대) → 로그인 카드에 시험 계정 입력(AX)"
  if ! "$AX" menubar "$APP_PID" HEJO "터미널 열기/닫기" >/dev/null 2>&1; then return 1; fi
  a_wait 15 role=AXButton "text=터미널 닫기" || { dbg_tree 터미널열기; return 1; }
  a_wait 25 role=AXTextField "text=아이디" || { dbg_tree 로그인카드; return 1; }
  a_set "ui-smoke-user" role=AXTextField "text=아이디" || return 1
  printf '%s' "$PASSWORD" | "$AX" set "$APP_PID" role=AXTextField "text=비밀번호" >/dev/null 2>&1 || return 1
  sleep 0.4
  a_press role=AXButton "text=로그인" || return 1
  a_wait 25 role=AXStaticText "text=Hermes 연결됨" || { dbg_tree 로그인후; return 1; }
  a_wait 20 role=AXButton "text~$PROJ_A, " || { dbg_tree 프로젝트목록; return 1; }
  a_wait 20 role=AXButton "text~$T_CODE_held2 "
  return 0
}

test_G1() {
  need_login || { skip_all_login G1; return; }
  if ! select_project "$PROJ_B"; then rec FAIL G1 "프로젝트 박스($PROJ_B)를 눌러도 위쪽 경로가 바뀌지 않음"; dbg_tree G1; return; fi
  local to_a=0
  select_project "$PROJ_A" && a_wait 10 role=AXButton "text~$T_CODE_quiet " && to_a=1
  if [ "$to_a" = 1 ]; then
    rec PASS G1 "다른 프로젝트 박스 클릭 → 경로가 그 프로젝트로 바뀜, 되돌아오면 주제 목록 첫 페이지가 다시 나옴"
  else
    rec FAIL G1 "원래 프로젝트로 돌아왔을 때 주제 목록이 나오지 않음"; dbg_tree G1
  fi
}

test_C2() {
  need_login || { skip_all_login C2; return; }
  # 주제: quiet(DEPARTED) 1, held 2(HOLDING), busy 3(BOARDING) → ALL 6 · ACTIVE 5 · DONE 1
  if ! a_wait 10 role=AXButton "text=ALL 6"; then rec FAIL C2 "카운트 'ALL 6' 이 보이지 않음(ACTIVE·DONE 합계 확인 불가)"; dbg_tree C2; return; fi
  local ok=1 why=""
  a_has role=AXButton "text=ACTIVE 5" && a_has role=AXButton "text=DONE 1" || { ok=0; why="ACTIVE 5·DONE 1 카운트 아님"; }
  if [ "$ok" = 1 ]; then
    a_press role=AXButton "text~ACTIVE " && a_gone 8 role=AXButton "text~$T_CODE_quiet " && a_has role=AXButton "text~$T_CODE_held1 " || { ok=0; why="ACTIVE 필터 뒤 목록이 진행·대기 주제만이 아님"; }
  fi
  if [ "$ok" = 1 ]; then
    a_press role=AXButton "text~DONE " && a_wait 8 role=AXButton "text~$T_CODE_quiet " && a_gone 8 role=AXButton "text~$T_CODE_held1 " || { ok=0; why="DONE 필터 뒤 목록이 끝난 주제만이 아님"; }
  fi
  a_press role=AXButton "text~ALL " && a_wait 8 role=AXButton "text~$T_CODE_held1 " || { ok=0; why="${why:+$why; }ALL 로 되돌리지 못함"; }
  if [ "$ok" = 1 ]; then rec PASS C2 "ALL 6·ACTIVE 5·DONE 1 표시, ACTIVE/DONE/ALL 누를 때마다 목록이 그 필터로 바뀜"; else rec FAIL C2 "$why"; dbg_tree C2; fi
}

test_C3() {
  need_login || { skip_all_login C3; return; }
  if select_topic quiet; then
    rec PASS C3 "주제 행 클릭 → 채팅 머리가 그 편명($T_CODE_quiet)으로 바뀜"
  else
    rec FAIL C3 "주제 행($T_CODE_quiet)을 눌러도 채팅 머리가 바뀌지 않음"; dbg_tree C3
  fi
}

test_T1() {
  need_login || { skip_all_login T1; return; }
  # 선택은 quiet 주제. /pending 순서: held1, held2.
  if ! a_wait 10 role=AXButton "text=내 답 필요 2" enabled=1; then rec FAIL T1 "'내 답 필요 2'(시드한 허락 대기 2건)가 활성 상태로 보이지 않음"; dbg_tree T1; return; fi
  local seq="" code
  for expected in held1 held2 held1; do
    a_press role=AXButton "text~내 답 필요" || { rec FAIL T1 "'내 답 필요' 버튼을 누르지 못함"; return; }
    eval "code=\$T_CODE_$expected"
    if a_wait 8 "text~탑승권 $code,"; then seq="$seq $expected"; else rec FAIL T1 "누른 뒤 탑승권이 $code($expected)로 바뀌지 않음(지금까지:$seq)"; dbg_tree T1; return; fi
  done
  rec PASS T1 "내 답 필요 2 → held1 → held2 → 처음(held1)으로 순환 이동"
}

H1_COUNT_SQL() { echo "select count(*) from events where type='approval.resolved' and json_extract(data,'\$.choice')='$1' and json_extract(data,'\$.resolved_by')='user'"; }

test_H1() {
  need_login || { skip_all_login H1; return; }
  local ok_n=0 missing="" failed="" entry label choice before
  for entry in "한 번 허락:allow_once" "이 주제에서 항상:allow_always_topic" "거절:deny"; do
    label=${entry%%:*}; choice=${entry##*:}
    if ! a_wait 5 role=AXButton "text=$label" enabled=1; then
      # 앞 응답이 닫혔거나 되돌려진 경우: 남은 대기 주제로 한 번 이동해 본다.
      a_press role=AXButton "text~내 답 필요" || true
      a_wait 6 role=AXButton "text=$label" enabled=1 || { missing="$missing $label"; continue; }
    fi
    before=$(dbq "$(H1_COUNT_SQL "$choice")" | head -n 1); before=${before:-0}
    a_press role=AXButton "text=$label" || { failed="$failed $label(누르기 실패)"; continue; }
    if db_wait_gt 10 "$(H1_COUNT_SQL "$choice")" "$before"; then
      ok_n=$((ok_n + 1))
    else
      failed="$failed $label(approval.resolved:$choice 이벤트 없음)"
    fi
    sleep 1.5   # 시험 환경에는 실제 Hermes 턴이 없어 전달이 실패하면 플러그인이 대기를 되돌린다(카드가 다시 나온다)
  done
  local cleared
  cleared=$(dbq "select count(*) from messages where cleared=1" | head -n 1)
  if [ "$ok_n" = 3 ] && [ -z "$failed" ]; then
    rec PASS H1 "한 번 허락·이 주제에서 항상·거절 → 각각 approval.resolved(user) 이벤트 기록(허락한 답 CLEARED ${cleared:-0}건)"
  elif [ -n "$failed" ]; then
    rec FAIL H1 "누른 뒤 기록 안 됨:$failed (확인된 ${ok_n}/3)"; dbg_tree H1
  else
    rec SKIP H1 "카드가 닫혀 눌러 보지 못한 선택:$missing (확인된 ${ok_n}/3; 시험 대시보드에는 실제 Hermes 턴이 없어 카드가 되돌아오지 않을 수 있음)"
  fi
}

test_C4() {
  need_login || { skip_all_login C4; return; }
  local title="smoke-newtopic-$SFX" before
  before=$(dbq "select count(*) from topics where project_id='$(sq "$PA")'" | head -n 1)
  a_press role=AXButton "text=＋ 새 주제" || { rec FAIL C4 "'＋ 새 주제' 를 누르지 못함"; return; }
  a_wait 8 role=AXButton "text=만들기" || { rec FAIL C4 "새 주제 카드가 열리지 않음"; dbg_tree C4; return; }
  a_set "$title" role=AXTextField "text=주제 제목" || { rec FAIL C4 "제목 입력 실패"; return; }
  sleep 0.4
  a_press role=AXButton "text=만들기" || { rec FAIL C4 "'만들기' 가 눌리지 않음(비활성?)"; dbg_tree C4; return; }
  if ! db_wait_eq 10 "select count(*) from topics where title='$(sq "$title")' and project_id='$(sq "$PA")'" 1; then
    rec FAIL C4 "POST /projects/{id}/topics 결과(topics 행)가 DB에 없음"; dbg_tree C4; return
  fi
  local code
  code=$(dbq "select 'HJ' || printf('%03d', flight_no) from topics where title='$(sq "$title")'" | head -n 1)
  if a_wait 10 "text~탑승권 $code,"; then
    rec PASS C4 "새 주제 만들기 → DB 에 $code 생성(이전 ${before}개 → 추가), 바로 선택되어 채팅 머리에 표시"
  else
    rec FAIL C4 "DB 에는 생겼으나($code) 화면에서 선택·표시되지 않음"; dbg_tree C4
  fi
  C4_CODE=$code
}

test_G3() {
  need_login || { skip_all_login G3; return; }
  local name="smoke-newproj-$SFX"
  a_press role=AXButton "text=＋ 새 프로젝트" || { rec FAIL G3 "'＋ 새 프로젝트' 를 누르지 못함"; return; }
  a_wait 8 role=AXButton "text=만들기" || { rec FAIL G3 "새 프로젝트 카드가 열리지 않음"; dbg_tree G3; return; }
  # 이름이 비면 만들기가 비활성이어야 한다.
  local disabled_ok=0
  [ "$("$AX" press "$APP_PID" role=AXButton "text=만들기" >/dev/null 2>&1; echo $?)" = 4 ] && disabled_ok=1
  a_set "$name" role=AXTextField "text=프로젝트 이름" || { rec FAIL G3 "이름 입력 실패"; return; }
  sleep 0.4
  a_press role=AXButton "text=만들기" || { rec FAIL G3 "'만들기' 가 눌리지 않음"; dbg_tree G3; return; }
  if ! db_wait_eq 10 "select count(*) from projects where name='$(sq "$name")'" 1; then
    rec FAIL G3 "POST /projects 결과(projects 행)가 DB 에 없음"; dbg_tree G3; return
  fi
  if a_wait 10 role=AXStaticText "text~ $name"; then
    rec PASS G3 "새 프로젝트 만들기 → DB 생성, 목록 끝에 추가되고 선택됨(이름 빈칸일 때 만들기 비활성: $([ "$disabled_ok" = 1 ] && echo 확인 || echo 미확인))"
  else
    rec FAIL G3 "DB 에는 생겼으나 화면에서 선택·표시되지 않음"; dbg_tree G3
  fi
  select_project "$PROJ_A" >/dev/null 2>&1 || true
  a_wait 10 role=AXButton "text~$T_CODE_quiet " || true
}

test_C1() {
  need_login || { skip_all_login C1; return; }
  local name="hejo-test-$SFX-b"
  a_press role=AXButton "text=직원 고용" || { rec FAIL C1 "'＋ 고용' 을 누르지 못함"; return; }
  if ! a_wait 20 role=AXButton "text~개발자"; then rec FAIL C1 "역할 템플릿(GET /hire/templates)이 카드에 나오지 않음"; dbg_tree C1; return; fi
  a_press role=AXButton "text~개발자" || { rec FAIL C1 "템플릿 카드를 누르지 못함"; return; }
  a_set "$name" role=AXTextField "text=이름 (영문 프로필 이름)" || { rec FAIL C1 "이름 입력 실패"; return; }
  sleep 0.4
  a_press role=AXButton "text=고용" || { rec FAIL C1 "'고용' 이 눌리지 않음"; dbg_tree C1; return; }
  if ! a_wait 40 role=AXStaticText "text~님을 고용했어요"; then rec FAIL C1 "'고용했어요' 결과 문구가 나오지 않음"; dbg_tree C1; return; fi
  local in_db in_proj dir=no
  in_db=$(dbq "select count(*) from hired_profiles where name='$(sq "$name")'" | head -n 1)
  in_proj=$(dbq "select count(*) from project_members where profile='$(sq "$name")' and project_id='$(sq "$PA")'" | head -n 1)
  [ -d "$HERMES_HOME/profiles/$name" ] && dir=yes
  local tools=""
  a_has role=AXStaticText "text~연결이 필요한 도구" && tools=", 연결 필요 도구 목록 표시"
  a_press role=AXButton "text=닫기" || true
  if [ "${in_db:-0}" = 1 ] && [ "${in_proj:-0}" = 1 ] && [ "$dir" = yes ]; then
    rec PASS C1 "템플릿 선택 → 고용 → hired_profiles·project_members 에 기록, 임시 HERMES_HOME 에 프로필 생성$tools"
  else
    rec FAIL C1 "고용 결과 불일치(hired_profiles=${in_db:-?} project_members=${in_proj:-?} 임시 프로필 폴더=$dir)"; dbg_tree C1
  fi
}

# AX 확인 동작이 없는 입력칸(NSTextView): 클릭으로 키 입력 포커스를 주고 Return 을 보낸다. 앱이 맨 앞이 아니면 키 입력이 거부되므로 몇 번 다시 해 본다.
i1_key_return() {
  local n
  for n in 1 2 3 4; do
    composer_click && sleep 1 && a_key return && db_wait_eq 5 "$1" 1 && return 0
    [ "$(dbq "$1" | head -n 1)" = 0 ] || return 0
  done
  return 1
}

test_I1() {
  need_login || { skip_all_login I1; return; }
  select_topic quiet || { rec FAIL I1 "시험 주제(quiet)를 선택하지 못함"; return; }
  local text="ui-smoke enter $SFX" q
  q="select count(*) from messages where author_kind='user' and text='$(sq "@$P1 $text")'"
  composer_set "@$P1 $text" || { rec SKIP I1 "입력창을 찾지 못함(AX: 마지막 AXTextField) — 라벨 필요 목록 참고"; dbg_tree I1; return; }
  sleep 0.5
  local how="" confirm_rc=1
  composer_confirm; confirm_rc=$?
  if [ "$confirm_rc" = 0 ] && db_wait_eq 6 "$q" 1; then
    how="AX 확인 동작(입력칸 Enter 제출)"
  elif [ "$confirm_rc" = 0 ]; then
    rec FAIL I1 "입력칸 확인(Enter 제출) 동작은 성공했으나 메시지 행이 생기지 않음"; dbg_tree I1; return
  elif i1_key_return "$q"; then
    how="입력칸 클릭 후 Return 키 입력"
  else
    rec SKIP I1 "입력칸에 AX 확인 동작이 없고 Return 키 입력(앱이 맨 앞일 때만 보냄)으로도 보내지지 않음 — 수동 확인 필요(Enter 라벨·동작 필요 목록 참고)"; dbg_tree I1; return
  fi
  local delivered left
  delivered=$(dbq "select count(*) from deliveries d join messages m on m.id=d.message_id where m.text='$(sq "@$P1 $text")' and d.recipient_profile='$(sq "$P1")'" | head -n 1)
  sleep 0.8; left=$(composer_text)
  if [ "${delivered:-0}" -ge 1 ] 2>/dev/null && [ -z "$left" ]; then
    rec PASS I1 "$how → POST messages 결과: 사용자 메시지+전달(to=$P1) 기록, 입력창 비워짐"
  elif [ "${delivered:-0}" -ge 1 ] 2>/dev/null; then
    rec FAIL I1 "보내졌으나 입력창이 비워지지 않음"
  else
    rec FAIL I1 "메시지는 있으나 받는 직원 전달(deliveries)이 없음"
  fi
}

test_I3() {
  need_login || { skip_all_login I3; return; }
  select_topic quiet || { rec FAIL I3 "시험 주제(quiet)를 선택하지 못함"; return; }
  local text="ui-smoke button $SFX" q
  q="select count(*) from messages where author_kind='user' and text='$(sq "@$P1 $text")'"
  composer_set "@$P1 $text" || { rec SKIP I3 "입력창을 찾지 못함"; return; }
  if ! a_wait 6 role=AXButton "text=보내기" enabled=1; then rec SKIP I3 "보내기 버튼 AX 라벨('보내기')을 찾지 못함 — 라벨 필요 목록 참고"; dbg_tree I3; return; fi
  a_press role=AXButton "text=보내기" || { rec FAIL I3 "보내기 버튼을 누르지 못함"; return; }
  if db_wait_eq 8 "$q" 1; then
    rec PASS I3 "보내기 버튼 → 사용자 메시지 기록(Enter 와 같은 요청)"
  else
    rec FAIL I3 "보내기 버튼을 눌러도 메시지 행이 생기지 않음"; dbg_tree I3
  fi
}

test_I2() {
  need_login || { skip_all_login I2; return; }
  select_topic quiet || { rec FAIL I2 "시험 주제(quiet)를 선택하지 못함"; return; }
  composer_set "@" || { rec SKIP I2 "입력창을 찾지 못함"; return; }
  if a_wait 4 "text~멘션 $P1"; then
    a_press "text~멘션 $P1" || true
    sleep 0.6
    local v
    v=$(composer_text)
    case "$v" in
      *"@$P1"*) rec PASS I2 "@ 입력 → 멘션 후보 목록 → 선택하면 입력창에 @$P1 토큰이 들어감" ;;
      *) rec FAIL I2 "후보를 눌렀으나 입력창에 @$P1 가 들어가지 않음"; dbg_tree I2 ;;
    esac
  else
    rec SKIP I2 "멘션 팝오버가 없거나 라벨 없음(필요한 AX 라벨: '멘션 <직원 이름>') — 화면에 @ 자동완성 목록이 안 뜸"
  fi
  composer_set "" || true
}

# 메뉴 칩(Menu)은 눌러 메뉴를 연 뒤 항목을 누른다. 눌림이 메뉴 추적으로 늦게 돌아오거나 실패해도 항목이 보이면 계속한다.
chip_pick() { # 칩 제목 항목 부분 글자
  "$AX" press "$APP_PID" role=AXMenuButton "text=$1" >/dev/null 2>&1 || true
  a_wait 4 role=AXMenuItem "text~$2" || return 1
  a_press role=AXMenuItem "text~$2"
}
test_I6() {
  need_login || { skip_all_login I6; return; }
  select_topic quiet || { rec FAIL I6 "시험 주제(quiet)를 선택하지 못함"; return; }
  composer_set "@$P1 " || { rec SKIP I6 "입력창을 찾지 못함"; return; }
  a_wait 8 role=AXMenuButton "text=Ask" enabled=1 || { rec SKIP I6 "허용 칩(Ask)이 활성으로 보이지 않음(받는 직원 설정 조회 대기) — AX 라벨 확인 필요"; dbg_tree I6; composer_set ""; return; }
  local tid ok=1 why=""
  tid=$(sq "$T_ID_quiet")
  chip_pick Ask "Accept edits" && db_wait_eq 8 "select permission from agent_settings where topic_id='$tid' and profile='$(sq "$P1")'" "Accept edits" \
    || { ok=0; why="허용 칩 → 'Accept edits' 선택이 agent_settings 에 저장되지 않음"; }
  if [ "$ok" = 1 ]; then
    sleep 0.6
    chip_pick 기본 "High" && db_wait_eq 8 "select reasoning from agent_settings where topic_id='$tid' and profile='$(sq "$P1")'" "High" \
      || { ok=0; why="추론 칩 → 'High' 선택이 agent_settings 에 저장되지 않음"; }
  fi
  composer_set "" || true
  if [ "$ok" = 1 ]; then rec PASS I6 "허용 칩 Accept edits·추론 칩 High → PUT settings 부분 저장(agent_settings 확인); 모델 칩·단축키는 미검증"; else rec FAIL I6 "$why"; dbg_tree I6; fi
}

stop_state() { # 주제 id → 'failed|interrupted|cancelled' 형태
  dbq "select d.state || '|' || coalesce(d.error_code,'') || '|' || m.state from deliveries d join messages m on m.id=d.reply_message_id where d.topic_id='$(sq "$1")' limit 1" | head -n 1
}

test_H4() {
  need_login || { skip_all_login H4; return; }
  select_topic busy1 || { rec FAIL H4 "진행 중 주제(busy1)를 선택하지 못함"; return; }
  if ! a_wait 6 role=AXButton "text~중지"; then
    rec SKIP H4 "작업 줄의 중지 버튼 AX 라벨 없음(필요: '중지', 작업 줄 문구 요소) — 6단계 화면 반영 전일 수 있음"; dbg_tree H4; return
  fi
  local activity="작업 줄 문구는 FakeHermes 시험이 덮음(이벤트가 없어 미확인)"
  a_press role=AXButton "text~중지" || { rec FAIL H4 "중지 버튼을 누르지 못함"; return; }
  if db_wait_eq 10 "select state || '|' || coalesce(error_code,'') from deliveries where topic_id='$(sq "$T_ID_busy1")'" "failed|interrupted"; then
    local pending_flag=""
    a_wait 5 "text~중지를 요청했어요" && pending_flag=", '중지를 요청했어요' 표시"
    rec PASS H4 "그 직원의 중지 → 전달 failed(interrupted), 답 $(stop_state "$T_ID_busy1" | cut -d'|' -f3)$pending_flag ($activity)"
  else
    rec FAIL H4 "중지를 눌러도 전달이 interrupted 로 닫히지 않음"; dbg_tree H4
  fi
}

test_I4() {
  need_login || { skip_all_login I4; return; }
  select_topic busy2 || { rec FAIL I4 "진행 중 주제(busy2)를 선택하지 못함"; return; }
  if ! a_wait 6 role=AXButton "text~정지"; then
    rec SKIP I4 "입력창 정지 버튼 AX 라벨 없음(필요: '정지') — 6단계 화면 반영 전일 수 있음"; dbg_tree I4; return
  fi
  composer_set "draft-keep-$SFX" || true
  a_press role=AXButton "text~정지" || { rec FAIL I4 "정지 버튼을 누르지 못함"; return; }
  if ! db_wait_eq 10 "select state || '|' || coalesce(error_code,'') from deliveries where topic_id='$(sq "$T_ID_busy2")'" "failed|interrupted"; then
    rec FAIL I4 "정지를 눌러도 전달이 interrupted 로 닫히지 않음"; dbg_tree I4; return
  fi
  local kept esc="Esc 미확인"
  kept=$(composer_text)
  # Esc 정지(최선): 별도 진행 중 주제(busy3)에서 입력창에 포커스를 두고 Esc 키 입력을 이 앱에만 보낸다.
  if select_topic busy3 && composer_set "draft-esc-$SFX" && a_key escape \
     && db_wait_eq 8 "select state || '|' || coalesce(error_code,'') from deliveries where topic_id='$(sq "$T_ID_busy3")'" "failed|interrupted"; then
    esc="Esc 정지 확인"
  fi
  if [ "$kept" = "draft-keep-$SFX" ]; then
    rec PASS I4 "정지 버튼 → 전달 failed(interrupted), 초안 유지($esc)"
  else
    rec FAIL I4 "정지 뒤 입력창 초안이 사라짐"; dbg_tree I4
  fi
  composer_set "" || true
}

test_M1() {
  need_login || { skip_all_login M1; return; }
  local ok=1 why=""
  # 열기는 로그인 단계에서 이미 확인했다. 닫기 → 다시 열기 → 펫 설정 → 종료.
  "$AX" menubar "$APP_PID" HEJO "터미널 열기/닫기" >/dev/null 2>&1 || { ok=0; why="메뉴 '터미널 열기/닫기' 를 누르지 못함"; }
  if [ "$ok" = 1 ]; then a_gone 8 role=AXButton "text=터미널 닫기" || { ok=0; why="토글 뒤에도 터미널 창이 숨겨지지 않음"; }; fi
  if [ "$ok" = 1 ]; then
    "$AX" menubar "$APP_PID" HEJO "터미널 열기/닫기" >/dev/null 2>&1 && a_wait 8 role=AXButton "text=터미널 닫기" || { ok=0; why="다시 토글해도 터미널 창이 나타나지 않음"; }
  fi
  local before after
  if [ "$ok" = 1 ]; then
    before=$("$AX" windows "$APP_PID" 2>/dev/null)
    "$AX" menubar "$APP_PID" HEJO "펫 설정…" >/dev/null 2>&1 || { ok=0; why="메뉴 '펫 설정…' 을 누르지 못함"; }
    sleep 1.5
    after=$("$AX" windows "$APP_PID" 2>/dev/null)
    if [ "$ok" = 1 ] && ! [ "${after:-0}" -gt "${before:-0}" ] 2>/dev/null; then ok=0; why="펫 설정 창이 열리지 않음(창 수 ${before:-?}→${after:-?})"; fi
  fi
  if [ "$ok" = 1 ]; then
    "$AX" menubar "$APP_PID" HEJO "HEJO 종료" >/dev/null 2>&1 || { ok=0; why="메뉴 'HEJO 종료' 를 누르지 못함"; }
    local i=0
    while [ "$ok" = 1 ] && kill -0 "$APP_PID" 2>/dev/null && [ "$i" -lt 20 ]; do i=$((i + 1)); sleep 0.5; done
    if [ "$ok" = 1 ] && kill -0 "$APP_PID" 2>/dev/null; then ok=0; why="'HEJO 종료' 뒤에도 앱 프로세스가 남음"; fi
  fi
  if [ "$ok" = 1 ]; then
    rec PASS M1 "터미널 열기/닫기 토글(숨김↔표시), 펫 설정 창 열림, HEJO 종료로 프로세스 끝남"
  else
    rec FAIL M1 "$why"; dbg_tree M1
  fi
}

# ---------------------------------------------------------------------------------------------------------
# 실행
# ---------------------------------------------------------------------------------------------------------
echo "HEJO AX 스모크 시작(손쉬운 사용 권한 확인됨). 임시 폴더는 끝나면 지워진다."
AX_BIN_DIR="$TMP/bin"; mkdir -p "$AX_BIN_DIR"
step "AX 도우미 컴파일"
swiftc -O -swift-version 5 "$HERE/ax-helper.swift" -o "$AX_BIN_DIR/ax" 2> "$TMP/swiftc.log" || { tail -n 10 "$TMP/swiftc.log" >&2; die "ax-helper 컴파일 실패"; }
AX="$AX_BIN_DIR/ax"
export HEJO_AX_LOG="$TMP/ax-click-fallback.log"   # AXPress 동작이 없어 좌표 클릭으로 대신한 요소(보고용)
"$AX" trusted || no_permission

start_dashboard
prepare_app || die "앱 준비 실패"
wait_dashboard || exit 1
step "대시보드 기동 확인: /api/status auth_required=true (게이트 모드)"
login_api || die "시험 계정으로 API 로그인에 실패했다"
seed_world || die "시험 데이터 시드 실패"
step "시드: 프로젝트 2·직원 1(임시 프로필 $P1)·주제 6(조용 1, 허락 대기 2, 진행 중 3)"

launch_app || { echo "앱을 띄우지 못했다(app.log 요약):" >&2; tail -n 5 "$TMP/app.log" >&2; exit 1; }
# 앱 프로세스의 AX 트리를 실제로 읽을 수 있는지(권한이 이 프로세스 트리에 통하는지)
"$AX" probe "$APP_PID" || no_permission

if test_login; then
  LOGGED_IN=1
  step "로그인 성공(시험 계정, 앱의 키체인 저장은 끝나면 정리)"
else
  LOGGED_IN=0
  rec FAIL LOGIN "터미널 열기·로그인 카드 입력·로그인 완료 중 하나가 실패(이후 항목은 SKIP)"
fi

C4_CODE=
test_G1
test_C2
test_C3
test_T1
test_H1
test_C4
test_G3
test_C1
test_I1
test_I3
test_I2
test_I6
test_H4
test_I4
test_M1

echo
echo "===== 요약 ====="
printf '%s\n' "${RESULT_LINES[@]:-}"
echo "PASS $N_PASS / FAIL $N_FAIL / SKIP $N_SKIP (SKIP 은 미검증)"
if [ -s "$HEJO_AX_LOG" ]; then
  echo "AXPress 동작이 없어 좌표 클릭으로 대신한 요소(화면 쪽에서 접근성 동작을 더해야 함):"
  sed -e 's/"HJ[0-9]* .*"$/"출발 안내판 주제 행"/' -e 's/", 주제 [0-9]*, .*"$/"GATES 프로젝트 박스"/' \
      -e 's/"[^"]*, 주제 [0-9]*, [A-Z]*"$/"GATES 프로젝트 박스"/' "$HEJO_AX_LOG" | sort | uniq -c | sed 's/^ */  /'
fi
rc=0
[ "$N_FAIL" -eq 0 ] || rc=1
if [ "$STRICT" = 1 ] && [ "$N_SKIP" -gt 0 ]; then rc=1; fi
[ "$rc" -ne 0 ] || echo "결과: 실패 없음"
exit "$rc"
