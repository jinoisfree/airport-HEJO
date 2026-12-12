#!/usr/bin/env bash
# HEJO AX 스모크: 손쉬운 사용(Accessibility) API로 HEJO.app 을 실제로 눌러 controls.md 항목을 확인한다.
#   bash scripts/ui-smoke/run.sh [--app <HEJO.app>] [--strict] [--list] [-h]
#
# 순서: (1) 손쉬운 사용 권한 점검 — 없으면 아무것도 실행하지 않고 종료 코드 3 + 수동 체크리스트 출력.
#       (2) 임시 HERMES_HOME + 다른 루프백 포트 + 시험 전용 계정(무작위)으로 게이트 모드 대시보드(scripts/hermes/e2e-gate.sh 와 같은 방식)를 띄운다.
#       (3) HEJO.app(scripts/package/build-app.sh, 임시 폴더 출력)을 `-hejo.connection.address http://127.0.0.1:<포트>` 로 띄워
#           AX 로 로그인하고 T1·G1·G3·C1–C4·H1·H4·I1–I4·I6·M1 을 누른다. 결과는 플러그인 DB(sqlite3 읽기)와 화면 AX 상태로 확인한다.
#           메뉴 막대에 "설정…" 이 있으면 설정 창을 열어 S1(표시만)·S4·S5·S6·S7·S9·S13–S17·S23 도 누른다(없으면 SKIP). 결과는 앱 설정(defaults)·대시보드·플러그인 DB 로 확인한다.
#           10단계: 시드한 고객 채널 프로젝트(출처 인스타, 카드가 마지막 메시지인 고객 주제 '고객 A', 일반 주제)로 CU1–CU4 도 누른다(주제 행·채팅 머리 출처 접미,
#           카드·next 버튼, '의견' 버튼 전송, 프로젝트 칩·고객 채널 카드의 켜기·바꾸기·끄기 흐름). 전부 AXPress, 시드는 임시 플러그인 DB 에만 쓴다.
#           10단계 추가(채팅 화면 보완): BP1(탑승권 표 64pt·채팅 머리 높이 ≤ 80pt·메시지 목록 비율), H9(대화 복사 버튼: 클립보드 글·완료 안내), H4(작업 줄에 중지 버튼 없음·입력창 정지는 있음),
#           S16(메시지 아래 '다시 시도' 버튼만 설정으로 숨김, 메시지별 '복사' 버튼은 아예 없음). H9 는 시스템 클립보드를 덮어쓰므로 실행 전 전체를 저장하고 끝에(비정상 종료 때도) 되돌린다.
#       (4) 항목마다 PASS/FAIL/SKIP + 이유 한 줄, 마지막에 요약. trap 으로 앱·대시보드·키체인 시험 항목·임시 폴더를 정리한다.
# 종료 코드: 0 실패 없음, 1 실패(또는 --strict 에서 SKIP 있음), 2 사용법·도구 오류, 3 손쉬운 사용 권한 없음.
# 비밀번호·토큰은 출력·기록하지 않는다(시험 계정은 실행마다 무작위, 임시 폴더·프로세스 환경에만 있다).
# 실제 ~/.hermes·실제 9119 서비스는 쓰지 않는다. 앱은 시험 전용 번들 ID 로 다시 서명해 실제 앱 설정과 분리한다.
# 시험 대시보드(와 그 안의 플러그인·Hermes)는 임시 HOME(임시 폴더 아래 가짜 홈)으로 돌려, 새 프로젝트 기본 폴더(`~/HEJO/<이름>`)가 실제 홈에 생기지 않게 한다.
# 앱(HEJO.app)은 키체인 때문에 실제 홈 사용자 컨텍스트를 그대로 쓴다. 끝에 실제 ~/HEJO 의 실행 전후 폴더 이름 목록을 비교해 새 폴더가 없음을 확인한다.
# H9 는 사용자의 시스템 클립보드를 쓴다: 시작 전 전체(모든 항목·형식)를 임시 폴더(0700)에 저장하고, 시험 직후와 정리 단계(trap)에서 되돌린다. 클립보드 내용은 출력하지 않는다.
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
FAKE_HOME=
REAL_HEJO_DIR="$HOME/HEJO"                 # 실제 홈의 작업 폴더 루트. 시험이 여기에 아무것도 만들지 않아야 한다(이름만 비교).
REAL_HEJO_BEFORE=
REAL_HEJO_BEFORE_EXISTS=0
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

# 실제 ~/HEJO 의 실행 전 이름 목록과 지금을 비교해, 새로 생긴 이름만 한 줄씩 낸다(없으면 빈 출력). 이 함수는 읽기만 한다.
real_hejo_names() { ls -1A "$REAL_HEJO_DIR" 2>/dev/null | LC_ALL=C sort; }
real_hejo_new_names() {
  local now
  now=$(real_hejo_names)
  if [ "$REAL_HEJO_BEFORE_EXISTS" = 0 ] && [ -d "$REAL_HEJO_DIR" ]; then
    # 실행 전에는 폴더 자체가 없었다: 폴더가 생겼으면 안의 이름들(비었으면 폴더 자체)을 알린다.
    [ -n "$now" ] && printf '%s\n' "$now" || echo "(~/HEJO 폴더 자체가 새로 생김)"
    return 0
  fi
  [ -n "$now" ] || return 0
  # 실행 전 목록에 없던 이름만(comm -13: 두 번째 파일에만 있는 줄).
  comm -13 <(printf '%s\n' "$REAL_HEJO_BEFORE") <(printf '%s\n' "$now")
}

# 클립보드 보호(H9): 저장본은 $TMP(0700) 안에만 둔다. 정리 단계에서도 되돌려, 시험이 중간에 끊겨도 사용자 클립보드가 남지 않게 한다. 내용은 출력하지 않는다.
CLIP_SAVE="$TMP/clipboard.save"
CLIP_SAVED=0
clip_save() { [ -n "$AX" ] && "$AX" pb-save "$CLIP_SAVE" >/dev/null 2>&1 && CLIP_SAVED=1; }
clip_restore() { # 저장했다면 되돌린다(세 번까지 시도). 저장 안 했으면 아무것도 안 한다. 못 되돌리면 1
  [ "$CLIP_SAVED" = 1 ] || return 0
  local try=0
  while [ "$try" -lt 3 ]; do
    "$AX" pb-restore "$CLIP_SAVE" >/dev/null 2>&1 && { CLIP_SAVED=0; rm -f "$CLIP_SAVE"; return 0; }
    try=$((try + 1)); sleep 0.3
  done
  return 1
}

# 정리: 앱 → 대시보드(프로세스 그룹) → 시험 키체인 항목·시험 앱 설정 → 임시 폴더. 남은 것이 있으면 알리고 비-0.
cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if ! clip_restore; then echo "정리 실패: 시험 전 사용자 클립보드를 되돌리지 못했다(H9 가 덮어쓴 상태일 수 있음)" >&2; [ "$rc" -ne 0 ] || rc=1; fi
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
  local left_proc=0 left_dir=0 left_port=0 left_key=0 left_app=0 real_new=""
  if [ -n "$DASH_PID" ] && ps -A -o pgid= 2>/dev/null | tr -d ' ' | grep -qx "$DASH_PID"; then left_proc=1; fi
  if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then left_app=1; fi
  if [ -e "$TMP" ]; then left_dir=1; fi
  if [ -n "$PORT" ] && lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then left_port=1; fi
  if [ -n "$PORT" ] && security find-generic-password -s "$KEYCHAIN_SERVICE" -a "hermes-connection@127.0.0.1:$PORT" >/dev/null 2>&1; then left_key=1; fi
  real_new=$(real_hejo_new_names)
  if [ "$left_proc$left_app$left_dir$left_port$left_key" = 00000 ] && [ -z "$real_new" ]; then
    echo "정리 확인: 앱·대시보드 프로세스 없음, 임시 폴더(임시 홈 포함) 없음, 포트 해제됨, 시험 키체인 항목 없음, 실제 ~/HEJO 에 새 폴더 없음(실행 전후 이름 비교)"
  else
    if [ -n "$real_new" ]; then
      echo "정리 실패: 실제 ~/HEJO 에 시험 중 새로 생긴 항목이 있다(이름만): $(printf '%s' "$real_new" | tr '\n' ' ')— 시험 소유가 맞으면 직접 지운다(README '정리 방법')" >&2
    fi
    echo "정리 결과: 대시보드=$left_proc 앱=$left_app 폴더=$left_dir 포트=$left_port 키체인=$left_key 실제~/HEJO새항목=$([ -n "$real_new" ] && echo 있음 || echo 없음) (README 의 '정리 방법' 참고)" >&2
    [ "$rc" -ne 0 ] || rc=1
  fi
  exit "$rc"
}
# 실제 ~/HEJO 실행 전 목록(이름만). 시험이 끝난 뒤 같은 방법으로 다시 읽어 비교한다.
if [ -d "$REAL_HEJO_DIR" ]; then REAL_HEJO_BEFORE_EXISTS=1; REAL_HEJO_BEFORE=$(real_hejo_names); fi
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

case "$TMP" in "$REAL_HOME_DIR"|"$REAL_HOME_DIR"/*) die "임시 폴더가 실제 HERMES_HOME 안이다" ;; esac
export HERMES_HOME="$TMP/hermes-home"
mkdir -p "$HERMES_HOME"
[ "$HERMES_HOME" != "$REAL_HOME_DIR" ] || die "HERMES_HOME 이 임시 폴더를 가리키지 않는다"
DB="$HERMES_HOME/hejo_app/hejo.db"
# 임시 HOME: 시험 대시보드(플러그인·Hermes 포함)만 이 가짜 홈에서 돈다. 새 프로젝트 기본 폴더(~/HEJO/<이름>)·`~` 확장이 여기로 간다.
FAKE_HOME="$TMP/home"
mkdir -p "$FAKE_HOME"
[ "$FAKE_HOME" != "$HOME" ] || die "임시 HOME 이 실제 HOME 과 같다"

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
  HOME="$FAKE_HOME" \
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
  step "임시 대시보드 시작 중(임시 HOME 사용): 127.0.0.1:$PORT (--isolated 첫 기동은 의존 패키지 준비로 1~2분 걸릴 수 있다)"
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
#       + 10단계: 고객 채널 프로젝트 1개(주제 2: 고객 주제 '고객 A'(인스타, 마지막 메시지가 카드)·일반 주제).
#       + 10단계 추가: 같은 프로젝트에 주제 '복사 시험'(메시지 105개 = 두 페이지, 실패·중지됨 답 포함, 마지막 근처에 '다시 시도'가 보이는 실패 답) — H9·BP1·S16 용.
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
  # 10단계 고객 채널: 프로젝트(직원 P1 이 멤버·담당) 하나와 그 안의 주제 둘(고객 주제 '고객 A' 먼저 → HJ001, 일반 주제). 고객 채널·출처·카드는 아래 seed.py 가 DB 에 얹는다.
  PROJ_C="smoke-cust-$SFX"
  PC=$(api POST /projects "{\"name\":\"$PROJ_C\",\"members\":[\"$P1\"],\"lead\":\"$P1\"}" | jget id) || return 1
  local resp
  CUST_TITLE="고객 A"; PLAIN_TITLE="smoke-plain-$SFX"
  resp=$(api POST "/projects/$PC/topics" "{\"title\":\"$CUST_TITLE\"}") || return 1
  T_ID_cust=$(printf '%s' "$resp" | jget id) || return 1
  T_CODE_cust=$(printf '%s' "$resp" | jget flight_code) || return 1
  resp=$(api POST "/projects/$PC/topics" "{\"title\":\"$PLAIN_TITLE\"}") || return 1
  T_ID_plain=$(printf '%s' "$resp" | jget id) || return 1
  T_CODE_plain=$(printf '%s' "$resp" | jget flight_code) || return 1
  # 10단계 추가: 대화 복사(H9)·머리 높이(BP1)·'다시 시도' 버튼(S16) 시험 주제. 메시지는 seed.py 가 DB 에 넣고, 기대값 계산용 목록을 COPY_MANIFEST 에 쓴다.
  COPY_TITLE="smoke-copy-$SFX"; COPY_MANIFEST="$TMP/copy-manifest.json"
  resp=$(api POST "/projects/$PC/topics" "{\"title\":\"$COPY_TITLE\"}") || return 1
  T_ID_copy=$(printf '%s' "$resp" | jget id) || return 1
  T_CODE_copy=$(printf '%s' "$resp" | jget flight_code) || return 1
  # 10단계 추가 7: 서식 본문(R1) 시험 주제. 직원 답 하나에 제목·목록·코드 블록·표·인라인 코드 마크다운을 넣는다(seed.py format).
  FMT_TITLE="smoke-format-$SFX"
  resp=$(api POST "/projects/$PC/topics" "{\"title\":\"$FMT_TITLE\"}") || return 1
  T_ID_fmt=$(printf '%s' "$resp" | jget id) || return 1
  T_CODE_fmt=$(printf '%s' "$resp" | jget flight_code) || return 1
  python3 -I -c '
import json, sys
a = sys.argv
json.dump({"profile": a[1], "project_id": a[2], "held": [a[3], a[4]], "busy": [a[5], a[6], a[7]],
           "customer": {"project_id": a[9], "topic_id": a[10], "profile": a[1]},
           "copy": {"project_id": a[9], "topic_id": a[11], "profile": a[1], "manifest": a[12]},
           "format": {"project_id": a[9], "topic_id": a[13], "profile": a[1]}}, open(a[8], "w"))
' "$P1" "$PA" "$T_ID_held1" "$T_ID_held2" "$T_ID_busy1" "$T_ID_busy2" "$T_ID_busy3" "$TMP/seed.json" "$PC" "$T_ID_cust" "$T_ID_copy" "$COPY_MANIFEST" "$T_ID_fmt"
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
  # hejo-v1-2: 새 주제는 제목 대신 "무엇을 할까요?" 카드에 쓴 글로 시작한다. 제목은 임시 제목(글 첫 줄 앞 40자)이거나
  # 직원이 정한 값이라 제목으로 찾지 않고, 그 글이 첫 사용자 메시지인 주제로 찾는다.
  local text="smoke-newtopic-$SFX" before
  local q="select count(*) from topics t join messages m on m.topic_id = t.id where t.project_id='$(sq "$PA")' and m.seq = 1 and m.author_kind = 'user' and m.text='$(sq "$text")'"
  before=$(dbq "select count(*) from topics where project_id='$(sq "$PA")'" | head -n 1)
  a_press role=AXButton "text=+ New Topic" || { rec FAIL C4 "'+ New Topic' 를 누르지 못함"; return; }
  a_wait 8 role=AXButton "text=보내기" || { rec FAIL C4 "새 주제 카드가 열리지 않음"; dbg_tree C4; return; }
  a_set "$text" "role=AXTextField|AXTextArea" "text=할 일 입력" || { rec FAIL C4 "글 입력 실패"; return; }
  sleep 0.4
  a_press role=AXButton "text=보내기" || { rec FAIL C4 "'보내기' 가 눌리지 않음(비활성?)"; dbg_tree C4; return; }
  if ! db_wait_eq 10 "$q" 1; then
    rec FAIL C4 "POST /projects/{id}/topics/start 결과(첫 글이 그 글인 topics 행)가 DB에 없음"; dbg_tree C4; return
  fi
  local code
  code=$(dbq "select 'HJ' || printf('%03d', t.flight_no) from topics t join messages m on m.topic_id = t.id where t.project_id='$(sq "$PA")' and m.seq = 1 and m.text='$(sq "$text")'" | head -n 1)
  if a_wait 10 "text~탑승권 $code,"; then
    rec PASS C4 "새 주제 시작 → DB 에 $code 생성(이전 ${before}개 → 추가, 첫 글 일치), 바로 선택되어 채팅 머리에 표시"
  else
    rec FAIL C4 "DB 에는 생겼으나($code) 화면에서 선택·표시되지 않음"; dbg_tree C4
  fi
  C4_CODE=$code
}

test_G3() {
  need_login || { skip_all_login G3; return; }
  local name="smoke-newproj-$SFX"
  a_press role=AXButton "text=+ New Project" || { rec FAIL G3 "'+ New Project' 를 누르지 못함"; return; }
  a_wait 8 role=AXButton "text=만들기" || { rec FAIL G3 "새 프로젝트 카드가 열리지 않음"; dbg_tree G3; return; }
  # 이름이 비면 만들기가 비활성이어야 한다.
  local disabled_ok=0
  [ "$("$AX" press "$APP_PID" role=AXButton "text=만들기" >/dev/null 2>&1; echo $?)" = 4 ] && disabled_ok=1
  a_set "$name" role=AXTextField "text=프로젝트 이름" || { rec FAIL G3 "이름 입력 실패"; return; }
  sleep 0.4
  # G3m(10단계 추가 6): 이름만 있고 참여 직원이 없으면 만들기는 여전히 비활성, 안내 문구가 보인다.
  a_wait 10 "text=newproject.member.$P1" || { rec FAIL G3 "참여 직원 목록에 $P1 체크 상자(newproject.member.$P1)가 없음"; dbg_tree G3; return; }
  local nocrew_ok=0 hint_ok=0
  [ "$("$AX" press "$APP_PID" role=AXButton "text=만들기" >/dev/null 2>&1; echo $?)" = 4 ] && nocrew_ok=1
  a_has "text=newproject.hint" && hint_ok=1
  a_press "text=newproject.member.$P1" || { rec FAIL G3 "참여 직원 $P1 체크를 누르지 못함"; return; }
  sleep 0.4
  a_press role=AXButton "text=만들기" || { rec FAIL G3 "직원을 고른 뒤에도 '만들기' 가 눌리지 않음"; dbg_tree G3; return; }
  if ! db_wait_eq 10 "select count(*) from projects where name='$(sq "$name")'" 1; then
    rec FAIL G3 "POST /projects 결과(projects 행)가 DB 에 없음"; dbg_tree G3; return
  fi
  local member_ok=0
  db_wait_eq 10 "select count(*) from project_members m join projects p on p.id=m.project_id where p.name='$(sq "$name")' and m.profile='$(sq "$P1")'" 1 && member_ok=1
  if [ "$member_ok" = 1 ] && [ "$nocrew_ok" = 1 ] && a_wait 10 role=AXStaticText "text~ $name"; then
    rec PASS G3 "새 프로젝트: 이름만으론 만들기 비활성(G3m), 직원 $P1 체크 뒤 만들기 → DB 생성·참여 직원 기록, 목록에 추가되고 선택됨(이름 빈칸 비활성: $([ "$disabled_ok" = 1 ] && echo 확인 || echo 미확인), 안내 문구: $([ "$hint_ok" = 1 ] && echo 확인 || echo 미확인))"
  elif [ "$member_ok" != 1 ] || [ "$nocrew_ok" != 1 ]; then
    rec FAIL G3 "G3m 위반: 직원 없이 만들기 비활성=$nocrew_ok, project_members 에 $P1 기록=$member_ok"; dbg_tree G3
  else
    rec FAIL G3 "DB 에는 생겼으나 화면에서 선택·표시되지 않음"; dbg_tree G3
  fi
  select_project "$PROJ_A" >/dev/null 2>&1 || true
  a_wait 10 role=AXButton "text~$T_CODE_quiet " || true
}

test_C1() {
  # 10단계 추가 4: ＋(직원 입장·퇴장) → 팝오버에서 S26 으로 고용한 직원을 입장시키고, 퇴장 확인을 거쳐 뺀다.
  need_login || { skip_all_login C1; return; }
  local name="${HIRED_S26:-}"
  [ -n "$name" ] || { rec SKIP C1 "S26(설정 창 고용)이 직원을 만들지 못해 입장시킬 직원이 없음"; return; }
  select_project "$PROJ_A" || { rec FAIL C1 "프로젝트 박스($PROJ_A)를 누르지 못함"; return; }
  a_wait 10 role=AXButton "text=crew.manage" || { rec FAIL C1 "직원 줄 끝에 ＋(crew.manage '직원 입장·퇴장')가 없음"; dbg_tree C1; return; }
  a_press role=AXButton "text=crew.manage" || { rec FAIL C1 "＋ 를 누르지 못함"; return; }
  a_wait 10 role=AXButton "text=crew.enter.$name" || { rec FAIL C1 "팝오버에 새 직원 '$name' 의 '입장' 버튼이 없음(GET /agents 목록)"; dbg_tree C1; return; }
  local ok=1 why=""
  a_has role=AXButton "text=crew.manage.hireLink" || { ok=0; why="팝오버 맨 아래 '새 직원 고용은 설정 › 직원에서' 링크가 없음"; }
  a_has role=AXButton "text=crew.leave.$P1" || { ok=0; why="${why:+$why; }이미 들어와 있는 직원 $P1 에 '퇴장' 버튼이 없음"; }
  a_press role=AXButton "text=crew.enter.$name" || { rec FAIL C1 "'입장' 을 누르지 못함"; return; }
  db_wait_eq 10 "select count(*) from project_members where profile='$(sq "$name")' and project_id='$(sq "$PA")'" 1 \
    || { ok=0; why="${why:+$why; }입장을 눌러도 project_members 에 들어가지 않음(POST /projects/{id}/members)"; }
  a_wait 10 role=AXButton "text=crew.leave.$name" || { ok=0; why="${why:+$why; }입장 뒤 그 줄이 '퇴장' 으로 바뀌지 않음"; }
  a_press role=AXButton "text=crew.leave.$name" || { ok=0; why="${why:+$why; }'퇴장' 을 누르지 못함"; }
  a_wait 8 role=AXButton "text=crew.leave.confirm.$name" || { ok=0; why="${why:+$why; }퇴장 확인 단계가 나오지 않음"; }
  [ "$(dbq "select count(*) from project_members where profile='$(sq "$name")' and project_id='$(sq "$PA")'" | head -n 1)" = 1 ] \
    || { ok=0; why="${why:+$why; }확인 전에 이미 빠짐(확인 단계 없이 DELETE)"; }
  a_press role=AXButton "text=crew.leave.confirm.$name" || { ok=0; why="${why:+$why; }'퇴장 확인' 을 누르지 못함"; }
  db_wait_eq 10 "select count(*) from project_members where profile='$(sq "$name")' and project_id='$(sq "$PA")'" 0 \
    || { ok=0; why="${why:+$why; }퇴장 확인 뒤에도 project_members 에 남음(DELETE /projects/{id}/members/{p})"; }
  a_key escape >/dev/null 2>&1 || true
  if [ "$ok" = 1 ]; then
    rec PASS C1 "＋(직원 입장·퇴장) → 팝오버(GET /agents): '$name' 입장(DB 반영)·'퇴장'→확인→퇴장(DB 반영), 기존 직원 '퇴장' 표시, '새 직원 고용은 설정 › 직원에서' 링크 있음"
  else
    rec FAIL C1 "$why"; dbg_tree C1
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

# 입력창 칩(AXButton, 이름 = 칩 글자)을 눌러 선택 창을 연 뒤 줄(AXButton, 이름 '값, 설명')을 누른다.
chip_pick() { # 칩 제목 항목 부분 글자
  "$AX" press "$APP_PID" role=AXButton "text=$1" >/dev/null 2>&1 || true
  a_wait 4 role=AXButton "text~$2," || return 1
  a_press role=AXButton "text~$2,"
}
test_I6() {
  need_login || { skip_all_login I6; return; }
  select_topic quiet || { rec FAIL I6 "시험 주제(quiet)를 선택하지 못함"; return; }
  composer_set "@$P1 " || { rec SKIP I6 "입력창을 찾지 못함"; return; }
  a_wait 8 role=AXButton "text=Ask" enabled=1 || { rec SKIP I6 "허용 칩(Ask)이 활성으로 보이지 않음(받는 직원 설정 조회 대기) — AX 라벨 확인 필요"; dbg_tree I6; composer_set ""; return; }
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

# BP1(10단계 추가): 채팅 머리(탑승권, 표 64pt) 높이 ≤ 80pt(바깥 여백 포함, 시안 boarding-mock.html)이고 메시지 목록이 머리 아래에 따로 놓여 채팅 영역의 60% 이상을 쓴다.
#   머리 AX 라벨 '탑승권 HJ…, 제목, 상태' 형식 유지, '대화 복사' 버튼(AX 이름 '대화 복사', id chat.copyConversation)이 머리 줄 안에 있다.
#   높이는 AX 위치·크기(`ax-helper frames`)로 재고 계산은 check-layout.py 가 한다(기준 상수·한계는 그 파일 머리말).
test_BP1() {
  need_login || { skip_all_login BP1; return; }
  select_copy_topic || { rec FAIL BP1 "시험 주제(복사 시험)를 선택하지 못함"; return; }
  local st; st=$(cu_topic_status "$T_ID_copy")
  [ -n "$st" ] || { rec FAIL BP1 "시험 대시보드에서 주제 상태를 읽지 못함(GET /topics/{id})"; return; }
  cu_label_wait 8 "" "탑승권 $T_CODE_copy, $COPY_TITLE, $st" "탑승권 $T_CODE_copy, $COPY_TITLE, " "$st" \
    || { rec FAIL BP1 "채팅 머리 라벨이 '탑승권 $T_CODE_copy, $COPY_TITLE, $st' 가 아님(형식 변경됨)"; dbg_tree BP1머리; return; }
  a_wait 6 role=AXButton "text=대화 복사" "text=chat.copyConversation" \
    || { rec FAIL BP1 "'대화 복사' 버튼(AX 이름 '대화 복사', id chat.copyConversation)이 채팅 머리에 없음"; dbg_tree BP1복사버튼; return; }
  local f="$TMP/frames"; mkdir -p "$f"
  "$AX" frames "$APP_PID" "text~탑승권 $T_CODE_copy," > "$f/head.txt" 2>/dev/null
  "$AX" frames "$APP_PID" role=AXButton "text=chat.copyConversation" > "$f/button.txt" 2>/dev/null
  "$AX" frames "$APP_PID" role=AXScrollArea > "$f/scroll.txt" 2>/dev/null
  "$AX" frames "$APP_PID" role=AXWindow > "$f/window.txt" 2>/dev/null
  local out rc
  out=$(python3 -I "$HERE/check-layout.py" "$f/head.txt" "$f/button.txt" "$f/scroll.txt" "$f/window.txt"); rc=$?
  case "$rc" in
    0) rec PASS BP1 "채팅 머리 라벨 '탑승권 $T_CODE_copy, $COPY_TITLE, $st' 유지, '대화 복사' 버튼이 머리 줄 안, 머리·목록 겹침 없음: $(printf '%s' "$out" | head -n 1)" ;;
    3) rec SKIP BP1 "높이를 재지 못함($(printf '%s' "$out" | head -n 1)) — AX 에 위치·크기가 없음"; dbg_tree BP1 ;;
    *) rec FAIL BP1 "$(printf '%s' "$out" | tr '\n' ';')"; dbg_tree BP1 ;;
  esac
  rm -rf "$f"
}

# H9(10단계 추가): '대화 복사' 버튼을 AXPress 로 누르면 (1) 클립보드 첫 줄이 `HJ… <프로젝트> → <제목>`, 이어 빈 줄, 그다음 `[YYYY-MM-DD HH:mm] 이름: 본문` 줄이
#   시드한 메시지 수(105, 두 페이지)만큼 시간순으로 있고(실패·중지된 답은 `(실패)`·`(중지됨)`) (2) 안내 `대화 N개를 복사했어요`(id chat.copyConversation.status)가 N=시드 수로 약 2초 보이다 사라진다.
#   (3) 메시지 아래 '복사' 버튼과 중지 버튼이 없다(진행 중 답이 없는 주제에서도 작업 줄 중지 버튼 없음).
#   클립보드 보호: 시험 전 시스템 클립보드 전체를 저장하고(ax-helper pb-save) 표식 글을 넣은 뒤 누르고, 읽은 직후 되돌린다(정리 단계에서도 한 번 더). 읽는 것은 pbpaste, 내용은 출력하지 않는다.
#   저장을 못 하면 사용자 클립보드를 건드리지 않도록 이 시험을 SKIP(수동 체크리스트 H9)한다.
test_H9() {
  need_login || { skip_all_login H9; return; }
  command -v pbpaste >/dev/null 2>&1 || { rec SKIP H9 "pbpaste 가 없어 클립보드를 읽을 수 없음(수동 체크리스트 H9)"; return; }
  select_copy_topic || { rec FAIL H9 "시험 주제(복사 시험)를 선택하지 못함"; return; }
  [ -s "$COPY_MANIFEST" ] || { rec FAIL H9 "시드 목록($COPY_MANIFEST)이 없음"; return; }
  local n; n=$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$COPY_MANIFEST") || { rec FAIL H9 "시드 목록을 읽지 못함"; return; }
  a_wait 8 role=AXButton "text=대화 복사" "text=chat.copyConversation" \
    || { rec FAIL H9 "'대화 복사' 버튼(AX 이름 '대화 복사', id chat.copyConversation)이 없음"; dbg_tree H9버튼; return; }
  local ok=1 why="" copies stops
  copies=$(copy_button_count); stops=$(a_count role=AXButton "text~중지" | head -n 1)
  [ "${copies:-0}" = 0 ] || { ok=0; why="메시지 아래 '복사' 버튼(message.copy·'복사')이 ${copies}개 있음"; }
  [ "${stops:-0}" = 0 ] || { ok=0; why="${why:+$why; }진행 중 답이 없는 주제의 채팅 영역에 '…중지…' 버튼이 ${stops}개 있음"; }
  a_has "text=workline.stop" && { ok=0; why="${why:+$why; }workline.stop 요소가 있음"; }
  if [ "$ok" != 1 ]; then rec FAIL H9 "$why"; dbg_tree H9; return; fi
  # --- 사용자 클립보드 보호 ---
  if ! clip_save; then rec SKIP H9 "사용자 클립보드를 저장하지 못해(복원 불가) 누르기 시험을 하지 않음 — 수동 체크리스트 H9 로 확인"; return; fi
  if ! printf 'hejo-smoke-sentinel-%s' "$SFX" | "$AX" pb-set >/dev/null 2>&1; then
    clip_restore; rec SKIP H9 "클립보드에 표식 글을 넣지 못해 실행하지 않음(수동 체크리스트 H9)"; return
  fi
  a_press role=AXButton "text=chat.copyConversation" || { clip_restore; rec FAIL H9 "'대화 복사' 버튼을 누르지 못함"; return; }
  # 안내는 약 2초만 보인다 → 0.05초 간격으로 빠르게 확인한다.
  local toast=0 seen=""
  HEJO_AX_POLL=0.05 "$AX" wait "$APP_PID" 8 "text=chat.copyConversation.status" "text=대화 ${n}개를 복사했어요" >/dev/null 2>&1 && toast=1
  LC_ALL=en_US.UTF-8 pbpaste > "$TMP/clip.out" 2>/dev/null
  if [ "$toast" != 1 ]; then seen=$("$AX" tree "$APP_PID" 40 2>/dev/null | grep -o '대화 [0-9]*개를 복사했어요' | head -n 1); fi
  clip_restore || echo "경고: 사용자 클립보드를 되돌리지 못했다(정리 단계에서 다시 시도)" >&2
  local check cr
  check=$(python3 -I "$HERE/check-copy.py" "$COPY_MANIFEST" "$TMP/clip.out" "$T_CODE_copy" "$PROJ_C" "$COPY_TITLE"); cr=$?
  rm -f "$TMP/clip.out"
  if [ "$cr" != 0 ]; then ok=0; why="클립보드 글이 기대와 다름: $(printf '%s' "$check" | tr '\n' ';')"; fi
  if [ "$toast" != 1 ]; then
    ok=0; why="${why:+$why; }안내 '대화 ${n}개를 복사했어요'(id chat.copyConversation.status)를 보지 못함${seen:+(보인 안내: $seen)}"
  fi
  if [ "$ok" = 1 ]; then
    a_gone 8 "text=chat.copyConversation.status" || { rec FAIL H9 "안내가 8초가 지나도 사라지지 않음(약 2초만 보여야 함)"; return; }
    rec PASS H9 "'대화 복사' AXPress → 클립보드 첫 줄 '$T_CODE_copy $PROJ_C → $COPY_TITLE', 빈 줄, 메시지 ${n}줄(두 페이지, 시간순·시각·이름·(실패)·(중지됨) 일치), 안내 '대화 ${n}개를 복사했어요' 보였다가 사라짐, 메시지 아래 '복사' 버튼·중지 버튼 없음, 사용자 클립보드 복원"
  else
    rec FAIL H9 "$why"; dbg_tree H9
  fi
}

# H4(10단계 추가로 바뀜): 작업 줄(진행 중 직원 답)에 **중지 버튼이 없다**. 중지는 입력창 보내기 자리의 정지(I4)로만 한다.
#   진행 중 상태는 seed.py 가 busy 주제에 넣은 스트리밍 답 + 진행 중 전달로 만든다(FakeHermes 없이 DB 시드. 작업 줄 글은 활동이 없으니 '답변을 작성하고 있습니다').
#   단정: 작업 줄 글이 보임 · AX 트리 어디에도 AXButton '…중지…'·`workline.stop` 이 없음 · 입력창 정지 버튼(`composer.stop`, 이름 '정지')은 있음.
test_H4() {
  need_login || { skip_all_login H4; return; }
  select_topic busy1 || { rec FAIL H4 "진행 중 주제(busy1)를 선택하지 못함"; return; }
  if ! a_wait 8 "text~답변을 작성하고 있습니다"; then
    rec SKIP H4 "작업 줄 문구('답변을 작성하고 있습니다') AX 요소가 보이지 않아 작업 줄 옆을 확인하지 못함"; dbg_tree H4; return
  fi
  local ok=1 why=""
  a_has role=AXButton "text~중지" && { ok=0; why="작업 줄이 있는 채팅 영역에 이름에 '중지'가 든 버튼이 있음"; }
  a_has "text=workline.stop" && { ok=0; why="${why:+$why; }AX id workline.stop 요소가 있음"; }
  a_wait 4 role=AXButton "text=composer.stop" "text=정지" || { ok=0; why="${why:+$why; }입력창 정지 버튼(composer.stop, 이름 '정지')이 없음"; }
  if [ "$ok" = 1 ]; then
    rec PASS H4 "진행 중 답(작업 줄 '답변을 작성하고 있습니다') 옆에 중지 버튼 없음(AXButton '…중지…'·workline.stop 0개), 입력창 정지 버튼(composer.stop·'정지')은 있음; 정지 동작은 I4 가 확인"
  else
    rec FAIL H4 "$why"; dbg_tree H4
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
  local before after pet_unwired=0 pet_note="펫 설정 창 열림"
  if [ "$ok" = 1 ]; then
    before=$("$AX" windows "$APP_PID" 2>/dev/null)
    "$AX" menubar "$APP_PID" HEJO "펫 설정…" >/dev/null 2>&1 || { ok=0; why="메뉴 '펫 설정…' 을 누르지 못함"; }
    # 창 수만 1.5초 뒤 비교하면 느린 실행에서 놓친다(10단계 보완 2 스모크) → 설정 창 제목이 보일 때까지 최대 6초 기다린 뒤 비교한다.
    local opened=0
    [ "$S_READY" = ok ] && a_wait 6 role=AXWindow "text=$SETTINGS_TITLE" && opened=1
    [ "$opened" = 1 ] || sleep 1.5
    after=$("$AX" windows "$APP_PID" 2>/dev/null)
    if [ "$ok" = 1 ] && [ "$opened" != 1 ] && ! [ "${after:-0}" -gt "${before:-0}" ] 2>/dev/null; then
      if [ "$S_READY" = ok ]; then
        ok=0; why="펫 설정 창이 열리지 않음(창 수 ${before:-?}→${after:-?})"
      else
        # 설정 창이 앱에 연결되기 전에는 "펫 설정…" 이 열 창이 없다(옛 펫 설정 창은 7단계에서 제거됨). 실패가 아니라 별도 SKIP(M1b)으로 구분한다.
        pet_unwired=1; pet_note="펫 설정 창은 미연결(M1b SKIP)"
      fi
    elif [ "$ok" = 1 ] && [ "$S_READY" = ok ]; then
      a_has role=AXWindow "text=$SETTINGS_TITLE" && pet_note="'펫 설정…' 이 '$SETTINGS_TITLE' 창을 엶" || pet_note="펫 설정 창 열림(제목 '$SETTINGS_TITLE' 은 미확인)"
    fi
  fi
  if [ "$ok" = 1 ]; then
    "$AX" menubar "$APP_PID" HEJO "HEJO 종료" >/dev/null 2>&1 || { ok=0; why="메뉴 'HEJO 종료' 를 누르지 못함"; }
    local i=0
    while [ "$ok" = 1 ] && kill -0 "$APP_PID" 2>/dev/null && [ "$i" -lt 20 ]; do i=$((i + 1)); sleep 0.5; done
    if [ "$ok" = 1 ] && kill -0 "$APP_PID" 2>/dev/null; then ok=0; why="'HEJO 종료' 뒤에도 앱 프로세스가 남음"; fi
  fi
  if [ "$ok" = 1 ]; then
    rec PASS M1 "터미널 열기/닫기 토글(숨김↔표시), $pet_note, HEJO 종료로 프로세스 끝남"
    [ "$pet_unwired" = 0 ] || rec SKIP M1b "메뉴 '펫 설정…' 을 눌러도 열리는 창이 없음(창 없음: 설정 창이 앱에 연결되지 않음) — 연결되면 '$SETTINGS_TITLE' 창의 펫 탭이 열려야 함"
  else
    rec FAIL M1 "$why"; dbg_tree M1
  fi
}


# ---------------------------------------------------------------------------------------------------------
# 설정 창(7단계, controls.md S1–S25 중 화면에서 누를 수 있는 것). 메뉴 막대 "설정…" 로 연다.
#   메뉴 항목이 없으면(설정 창이 아직 App 에 연결되지 않음) 모두 SKIP, 창이 안 뜨면 SKIP(창 없음).
#   Picker·입력칸·스위치는 라벨이 앞쪽 형제 글자로만 노출돼서 `after=<라벨>` 질의로 찾는다(ax-helper 참고).
#   확인 근거: 앱 설정(defaults read <시험 번들 ID>)·대시보드 응답·플러그인 DB. 시스템 대화상자·시스템 등록(로그인 항목·알림 권한·단축키)은 누르지 않는다.
# ---------------------------------------------------------------------------------------------------------
SETTINGS_TITLE="HEJO 설정"
S_READY=""      # ok | nomenu | nowindow (settings_probe 가 정한다)
SK_THEME=hejo.settings.general.theme
SK_MOTION=hejo.settings.general.reduceMotion
SK_LOGIN=hejo.settings.general.launchAtLogin
SK_SENDKEY=hejo.settings.chat.sendKey
SK_SENDMODE=hejo.settings.chat.defaultSendMode
SK_TOOLDISP=hejo.settings.chat.toolDisplay
SK_MSGBTN=hejo.settings.chat.messageButtons
SK_SERVERS=hejo.settings.connection.servers
PK_NAME=hejo.pet.name
PK_BUBBLE=hejo.pet.bubbleAlwaysShown

dflt() { defaults read "$BUNDLE_ID" "$1" 2>/dev/null; }          # 값이 없으면 빈 출력
dflt_wait() { # 초 키 기대값
  local end=$((SECONDS + $1)) v
  while [ "$SECONDS" -le "$end" ]; do
    v=$(dflt "$2"); [ "$v" = "$3" ] && return 0
    sleep 0.3
  done
  return 1
}

# 설정 창 열기: 0 열림, 2 메뉴 항목 없음(또는 눌리지 않음), 3 눌렀으나 창이 안 보임. 이미 열려 있어도 앞으로 가져온다.
settings_open() {
  "$AX" menubar "$APP_PID" HEJO "설정…" >/dev/null 2>&1 || return 2
  a_wait 8 role=AXWindow "text=$SETTINGS_TITLE" || return 3
  return 0
}
settings_close() { "$AX" close-titled "$APP_PID" "$SETTINGS_TITLE" >/dev/null 2>&1 || true; sleep 0.4; }
settings_probe() {
  settings_open; case $? in 0) S_READY=ok ;; 2) S_READY=nomenu ;; *) S_READY=nowindow ;; esac
  [ "$S_READY" = ok ] && settings_close
}
s_need() { # ID — 설정 창을 열 수 없으면 SKIP 을 남기고 1
  case "$S_READY" in
    ok) return 0 ;;
    nomenu) rec SKIP "$1" "메뉴 막대에 '설정…' 항목이 없음(설정 창이 아직 앱에 연결되지 않음) — 필요한 AX 라벨: 메뉴 항목 '설정…'" ;;
    *) rec SKIP "$1" "'설정…' 을 눌렀으나 '$SETTINGS_TITLE' 창(AXWindow 제목)이 보이지 않음" ;;
  esac
  return 1
}
s_tab() { # 탭 이름 + 그 탭에만 있는 요소 질의... : 창을 열고 탭을 눌러 요소가 나올 때까지 기다린다
  local tab=$1; shift
  settings_open || return 1
  a_press role=AXRadioButton "text=$tab" || return 1
  a_wait 6 "$@"
}
popup_pick() { # 라벨 항목 [=|~] — 라벨 뒤의 팝업(Picker)을 열어 항목을 고른다
  local label=$1 item=$2 mode=${3:-=}
  "$AX" press "$APP_PID" role=AXPopUpButton "after=$label" >/dev/null 2>&1 || true   # 메뉴 추적으로 돌아오는 값은 무시
  a_wait 4 role=AXMenuItem "text$mode$item" || return 1
  a_press role=AXMenuItem "text$mode$item"
}
popup_value() { a_get role=AXPopUpButton "after=$1"; }
switch_value() { a_get role=AXCheckBox "after=$1"; }

# 한 팝업 항목을 고르고 defaults 가 기대값이 되는지까지: 0 일치, 1 못 고름(라벨 없음), 2 골랐으나 저장 안 됨
pick_and_check() { # 라벨 항목 모드 키 기대값
  # 앞 선택의 메뉴가 닫히는 중이면 팝업 누르기가 헛돌 수 있다(실행마다 S5·S15 가 달라짐) → 잠깐 기다리고, 못 고르거나 저장이 안 되면 한 번 더 시도한다.
  local attempt rc
  for attempt in 1 2; do
    sleep 0.4
    if popup_pick "$1" "$2" "$3"; then
      dflt_wait 6 "$4" "$5" && return 0
      rc=2
    else
      rc=1
    fi
    "$AX" key "$APP_PID" escape >/dev/null 2>&1 || true   # 열린 채 남은 메뉴가 있으면 닫는다
  done
  return $rc
}

test_S1() {
  s_need S1 || return
  s_tab 일반 role=AXStaticText "text=로그인할 때 HEJO 열기" || { rec SKIP S1 "일반 탭 또는 '로그인할 때 HEJO 열기' 라벨 없음"; return; }
  local v; v=$(switch_value "로그인할 때 HEJO 열기")
  if [ -n "$v" ] && [ "$(dflt $SK_LOGIN)" != 1 ]; then
    rec PASS S1 "표시만 확인: 스위치 '로그인할 때 HEJO 열기' 상태=$v, 저장 값 꺼짐 — 누르지 않음(로그인 항목 등록은 사용자 Mac 에 시스템 항목을 남기므로 수동 체크리스트)"
  else
    rec FAIL S1 "스위치 값을 읽지 못했거나 아무것도 안 눌렀는데 저장 값이 켜짐(value='${v:-없음}')"
  fi
}

test_S4() {
  s_need S4 || return
  s_tab 일반 role=AXStaticText "text=테마" || { rec SKIP S4 "일반 탭 또는 '테마' 라벨 없음"; return; }
  pick_and_check 테마 다크 = $SK_THEME dark; local rc=$?
  if [ $rc = 1 ]; then rec SKIP S4 "'테마' 팝업 또는 항목 '다크' 를 찾지 못함(AX 라벨 필요)"; return; fi
  [ $rc = 0 ] && [ "$(popup_value 테마)" = 다크 ] || { rec FAIL S4 "'다크' 를 골랐으나 저장 값/표시가 바뀌지 않음(theme='$(dflt $SK_THEME)')"; return; }
  if pick_and_check 테마 "시스템 따름" = $SK_THEME system; then
    rec PASS S4 "테마 → 다크 선택 시 저장 값 dark 와 팝업 표시 변경, 시스템 따름으로 되돌림(저장 값 system); 실제 색 반영은 수동"
  else
    rec FAIL S4 "'시스템 따름' 으로 되돌리지 못함"
  fi
}

test_S5() {
  s_need S5 || return
  s_tab 일반 role=AXStaticText "text=동작 줄이기" || { rec SKIP S5 "일반 탭 또는 '동작 줄이기' 라벨 없음"; return; }
  pick_and_check "동작 줄이기" "항상 켬" = $SK_MOTION alwaysOn; local rc=$?
  if [ $rc = 1 ]; then rec SKIP S5 "'동작 줄이기' 팝업 또는 항목 '항상 켬' 을 찾지 못함"; return; fi
  [ $rc = 0 ] || { rec FAIL S5 "'항상 켬' 을 골랐으나 저장 값이 바뀌지 않음(reduceMotion='$(dflt $SK_MOTION)')"; return; }
  if pick_and_check "동작 줄이기" "시스템 따름" = $SK_MOTION followSystem; then
    rec PASS S5 "동작 줄이기 → 항상 켬 선택 시 저장 값 alwaysOn, 시스템 따름으로 되돌림(followSystem); 활주로·펫 정지는 수동"
  else
    rec FAIL S5 "'시스템 따름' 으로 되돌리지 못함"
  fi
}

# 터미널 조작이 필요한 항목은 설정 창을 닫고(좌표 클릭이 설정 창에 가리지 않게) 주제·초안을 만들어 둔 뒤 설정 창을 다시 연다.
test_S13() {
  need_login || { skip_all_login S13; return; }
  s_need S13 || return
  settings_close
  select_topic quiet || { rec FAIL S13 "시험 주제(quiet)를 선택하지 못함"; return; }
  composer_set "@$P1 draft-s13-$SFX" || { rec SKIP S13 "입력창을 찾지 못함"; return; }
  a_wait 6 role=AXButton "text=보내기" enabled=1 || { rec SKIP S13 "보내기 버튼 라벨 없음(글이 있어도 활성이 안 됨)"; dbg_tree S13; composer_set ""; return; }
  local help_readable=0
  a_has role=AXButton "text=보내기 (↩)" && help_readable=1     # 보내기 버튼 도움말(AXHelp)이 보내기 키를 알린다
  [ "$help_readable" = 1 ] || dbg_tree S13도움말
  s_tab 채팅 role=AXStaticText "text=보내기 키" || { rec SKIP S13 "채팅 탭 또는 '보내기 키' 라벨 없음"; composer_set ""; return; }
  pick_and_check "보내기 키" "⌘↩로 보내기" '~' $SK_SENDKEY commandEnter; local rc=$?
  if [ $rc = 1 ]; then rec SKIP S13 "'보내기 키' 팝업 또는 항목 '⌘↩로 보내기' 를 찾지 못함"; settings_close; composer_set ""; return; fi
  local effect="입력창 보내기 버튼 도움말 반영은 미확인(도움말 AX 값 없음)"
  if [ $rc = 0 ] && [ "$help_readable" = 1 ]; then
    if a_wait 5 role=AXButton "text=보내기 (⌘↩)"; then effect="보내기 버튼 도움말 '보내기 (↩)' → '보내기 (⌘↩)' 로 바뀜(입력창이 설정을 따름)"; else rc=3; fi
  fi
  pick_and_check "보내기 키" "Enter로 보내기" '~' $SK_SENDKEY enter || true
  settings_close; composer_set "" || true
  case $rc in
    0) rec PASS S13 "보내기 키 → ⌘↩ 선택 시 저장 값 commandEnter 로 바뀌고 $effect, Enter 로 되돌림. 실제 키 입력(Enter·⌘↩)은 수동" ;;
    3) rec FAIL S13 "저장 값은 바뀌었으나 입력창 보내기 버튼 도움말이 '(⌘↩)' 로 바뀌지 않음(입력창이 설정을 따르지 않음)" ;;
    *) rec FAIL S13 "'⌘↩로 보내기' 를 골랐으나 저장 값이 바뀌지 않음(sendKey='$(dflt $SK_SENDKEY)')" ;;
  esac
}

test_S14() {
  need_login || { skip_all_login S14; return; }
  s_need S14 || return
  settings_close
  select_topic busy1 || { rec FAIL S14 "진행 중 주제(busy1)를 선택하지 못함"; return; }
  composer_set "@$P1 draft-s14-$SFX" || { rec SKIP S14 "입력창을 찾지 못함"; return; }
  local help_readable=0
  a_wait 6 role=AXButton "text=보내기" enabled=1 && a_has role=AXButton "text=대기열에 보내기 (⌥↩ 끼워 넣기를 시도 · 현재 답에 반영되지 않을 수 있어요)" && help_readable=1
  [ "$help_readable" = 1 ] || dbg_tree S14도움말
  s_tab 채팅 role=AXStaticText "text=답하는 중에 보내면" || { rec SKIP S14 "채팅 탭 또는 '답하는 중에 보내면' 라벨 없음"; composer_set ""; return; }
  pick_and_check "답하는 중에 보내면" "끼워 넣기 시도" = $SK_SENDMODE steer; local rc=$?
  if [ $rc = 1 ]; then rec SKIP S14 "'답하는 중에 보내면' 팝업 또는 항목 '끼워 넣기 시도' 를 찾지 못함"; settings_close; composer_set ""; return; fi
  local effect="진행 중 주제 보내기 버튼 도움말 반영은 미확인(도움말 AX 값 없음)"
  if [ $rc = 0 ] && [ "$help_readable" = 1 ]; then
    if a_wait 5 role=AXButton "text=끼워 넣기를 시도 · 현재 답에 반영되지 않을 수 있어요 (⌥↩ 대기열)"; then effect="진행 중 주제 보내기 버튼 도움말 '대기열에 보내기' → '끼워 넣기를 시도' 로 바뀜"; else rc=3; fi
  fi
  pick_and_check "답하는 중에 보내면" "대기" = $SK_SENDMODE queue || true
  settings_close; composer_set "" || true
  case $rc in
    0) rec PASS S14 "답하는 중 보내기 → 끼워 넣기 시도 선택 시 저장 값 steer 로 바뀌고 $effect, 대기로 되돌림" ;;
    3) rec FAIL S14 "저장 값은 바뀌었으나 진행 중 주제 보내기 버튼 도움말이 '끼워 넣기를 시도' 로 바뀌지 않음" ;;
    *) rec FAIL S14 "'끼워 넣기' 를 골랐으나 저장 값이 바뀌지 않음(defaultSendMode='$(dflt $SK_SENDMODE)')" ;;
  esac
}

test_S15() {
  s_need S15 || return
  s_tab 채팅 role=AXStaticText "text=도구·스킬 표시" || { rec SKIP S15 "채팅 탭 또는 '도구·스킬 표시' 라벨 없음"; return; }
  pick_and_check "도구·스킬 표시" 요약 = $SK_TOOLDISP summary; local rc=$?
  if [ $rc = 1 ]; then rec SKIP S15 "'도구·스킬 표시' 팝업 또는 항목 '요약' 을 찾지 못함"; return; fi
  [ $rc = 0 ] || { rec FAIL S15 "'요약' 을 골랐으나 저장 값이 바뀌지 않음(toolDisplay='$(dflt $SK_TOOLDISP)')"; return; }
  local ok2=0 ok3=0
  pick_and_check "도구·스킬 표시" 끔 = $SK_TOOLDISP off && ok2=1
  pick_and_check "도구·스킬 표시" 자세히 = $SK_TOOLDISP detailed && ok3=1
  if [ "$ok2$ok3" = 11 ]; then
    rec PASS S15 "도구·스킬 표시 → 요약·끔·자세히 선택마다 저장 값 summary·off·detailed 로 바뀜; 작업 줄 표시 반영은 시험 데이터에 도구 활동이 없어 미확인(수동)"
  else
    rec FAIL S15 "끔/자세히 선택 뒤 저장 값이 바뀌지 않음(toolDisplay='$(dflt $SK_TOOLDISP)')"
  fi
}

# 10단계 추가: 시험용 '복사 시험' 주제(PROJ_C, 메시지 105개)를 고른다. 두 페이지짜리 기록이고 마지막 근처에 전달 id 가 있는 실패 답이 있어 '다시 시도'가 보인다.
# R1(10단계 추가 7): 서식 본문. seed.py format 주제의 직원 답(제목·목록·코드 블록·표·인라인 코드)이 원문 기호 없이 그려져야 한다.
#   단정: 제목·코드·표 칸·인라인 코드 글이 AX 트리에 보임 · 원문 기호('## 서식', '```', '|---|')가 AX 값 어디에도 없음.
test_R1() {
  need_login || { skip_all_login R1; return; }
  select_project "$PROJ_C" || { rec FAIL R1 "프로젝트 박스($PROJ_C)를 누르지 못함"; return; }
  a_wait 10 role=AXButton "text~$T_CODE_fmt " || { rec FAIL R1 "서식 시험 주제($T_CODE_fmt)가 목록에 없음"; return; }
  select_topic fmt || { rec FAIL R1 "서식 시험 주제를 선택하지 못함"; return; }
  a_wait 10 "text~서식 시험 제목" || { rec FAIL R1 "직원 답의 제목 글 '서식 시험 제목' 이 보이지 않음"; dbg_tree R1; return; }
  local ok=1 why="" item n
  for item in "echo format-smoke-code" "서식표칸" "서식 목록 둘" "fmt-inline"; do
    a_has "text~$item" || { ok=0; why="${why:+$why; }'$item' 글이 보이지 않음"; }
  done
  for item in "## 서식" '```' '|---|' '`fmt-inline`'; do
    n=$(a_count "text~$item" | head -n 1)
    [ "${n:-0}" = 0 ] || { ok=0; why="${why:+$why; }원문 기호 '$item' 가 AX 값에 ${n}곳 남음"; }
  done
  if [ "$ok" = 1 ]; then
    rec PASS R1 "서식 본문: 제목·목록·코드 블록·표 칸·인라인 코드가 원문 기호 없이 그려짐"
  else
    rec FAIL R1 "$why"; dbg_tree R1
  fi
}

select_copy_topic() {
  select_project "$PROJ_C" || return 1
  a_wait 10 role=AXButton "text~$T_CODE_copy " || return 1
  select_topic copy
}
# 메시지 아래 버튼 개수. 10단계부터 '복사' 버튼은 아예 없다(우클릭 메뉴 H6·채팅 머리 H9 로 대신): AX id `message.copy` 도, 이름이 정확히 '복사'인 버튼도 0 이어야 한다.
retry_count() { local r; r=$(a_count role=AXButton "text=message.retry" | head -n 1); echo "${r:-0}"; }
copy_button_count() {
  local c t
  c=$(a_count "text=message.copy" | head -n 1); t=$(a_count role=AXButton "text=복사" | head -n 1)
  echo $((${c:-0} + ${t:-0}))
}
test_S16() {
  need_login || { skip_all_login S16; return; }
  s_need S16 || return
  settings_close
  select_copy_topic || { rec FAIL S16 "시험 주제(복사 시험, 실패 답 포함)를 선택하지 못함"; return; }
  local label="메시지 아래 '다시 시도' 버튼 보이기" old_label="메시지 아래 버튼(복사·다시 시도) 보이기" retry_before retry_after copies
  # 실패 답은 목록 맨 아래 가까이에 있어 처음부터 보인다(메시지 불러오기를 잠깐 기다린다).
  a_wait 10 role=AXButton "text=message.retry" || true
  retry_before=$(retry_count); copies=$(copy_button_count)
  [ "${retry_before:-0}" -gt 0 ] 2>/dev/null || { dbg_tree S16다시시도; rec FAIL S16 "시드한 실패 답 아래 '다시 시도' 버튼(message.retry)이 보이지 않음"; return; }
  [ "${copies:-0}" = 0 ] || { dbg_tree S16복사버튼; rec FAIL S16 "메시지 아래 '복사' 버튼(message.copy·이름 '복사')이 ${copies}개 있음(10단계부터 없어야 함)"; return; }
  s_tab 채팅 role=AXStaticText "text=$label" || { rec SKIP S16 "채팅 탭 또는 스위치 라벨 '$label' 없음(설정 창 토글 이름이 바뀌었어야 함)"; return; }
  a_has role=AXStaticText "text=$old_label" && { rec FAIL S16 "설정 창에 옛 토글 이름('$old_label')이 남아 있음"; return; }
  a_press role=AXCheckBox "after=$label" || { rec SKIP S16 "'다시 시도' 버튼 스위치를 누르지 못함"; return; }
  if ! dflt_wait 6 $SK_MSGBTN 0; then rec FAIL S16 "스위치를 눌렀으나 저장 값이 0 이 되지 않음(messageButtons='$(dflt $SK_MSGBTN)')"; return; fi
  local t=0
  retry_after=$(retry_count)
  while [ "${retry_after:-0}" != 0 ] && [ "$t" -lt 12 ]; do t=$((t + 1)); sleep 0.5; retry_after=$(retry_count); done
  if [ "${retry_after:-0}" != 0 ]; then
    dbg_tree S16끈뒤
    a_press role=AXCheckBox "after=$label" >/dev/null; dflt_wait 4 $SK_MSGBTN 1
    rec FAIL S16 "저장 값은 0 이 됐으나 '다시 시도' 버튼이 ${retry_before}개에서 ${retry_after}개로만 줄어듦(사라지지 않음)"; return
  fi
  copies=$(copy_button_count)
  [ "${copies:-0}" = 0 ] || { a_press role=AXCheckBox "after=$label" >/dev/null; rec FAIL S16 "끈 뒤 메시지 아래 '복사' 버튼이 ${copies}개 보임"; return; }
  a_press role=AXCheckBox "after=$label" || true
  if dflt_wait 6 $SK_MSGBTN 1; then
    a_wait 8 role=AXButton "text=message.retry" || true
    retry_after=$(retry_count); copies=$(copy_button_count)
    if [ "${retry_after:-0}" -gt 0 ] 2>/dev/null && [ "${copies:-0}" = 0 ]; then
      rec PASS S16 "'다시 시도' 버튼 보이기 → 끄면 저장 값 0·버튼 ${retry_before}개가 사라짐, 다시 켜면 저장 값 1·버튼 ${retry_after}개 복귀; 메시지 아래 '복사' 버튼(message.copy·'복사')은 켜도 꺼도 0개; 옛 토글 이름 없음"
    else
      rec FAIL S16 "다시 켠 뒤 '다시 시도' 버튼 ${retry_after:-0}개·'복사' 버튼 ${copies:-0}개(기대: 1개 이상·0개)"
    fi
  else
    rec FAIL S16 "다시 켰으나 저장 값이 1 이 되지 않음"
  fi
}

test_S6() {
  s_need S6 || return
  s_tab 연결 role=AXStaticText "text=Hermes 버전" || { rec SKIP S6 "연결 탭 또는 상태 라벨('Hermes 버전') 없음"; return; }
  local shown=0 mark=0
  a_has role=AXStaticText "text=$BASE" && shown=1
  a_has role=AXImage "text=선택됨" && mark=1
  if [ "$shown" = 1 ] && [ "$mark" = 1 ]; then
    rec PASS S6 "서버 목록에 연결 중인 주소 $BASE 가 '선택됨' 표시와 함께 보임(전환 '사용' 은 누르지 않음: 목록의 '이 Mac' 기본 항목이 실제 서비스 포트를 가리킴)"
  elif [ "$shown" = 0 ]; then
    rec FAIL S6 "서버 목록에 연결 중인 주소($BASE)가 보이지 않음"
  else
    rec FAIL S6 "연결 중인 서버에 '선택됨' 표시가 없음"
  fi
}

access_log_count() { grep -c 'GET /api/status' "$TMP/dashboard.log" 2>/dev/null || true; }
test_S7() {
  s_need S7 || return
  s_tab 연결 role=AXStaticText "text=Hermes 버전" || { rec SKIP S7 "연결 탭 또는 상태 라벨('Hermes 버전') 없음"; return; }
  a_wait 10 role=AXButton "text=새로 고침" enabled=1 || { rec SKIP S7 "'새로 고침' 버튼이 활성으로 보이지 않음"; return; }
  local before after v server_version
  before=$(access_log_count)
  a_press role=AXButton "text=새로 고침" || { rec FAIL S7 "'새로 고침' 을 누르지 못함"; return; }
  sleep 1.5
  a_wait 10 role=AXButton "text=새로 고침" enabled=1 || true
  v=$(a_get role=AXStaticText "after=Hermes 버전")
  server_version=$(curl -fsS --max-time 5 "$BASE/api/status" 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("version",""))' 2>/dev/null || true)
  after=$(access_log_count)
  local proof
  if [ "${after:-0}" -gt "${before:-0}" ] 2>/dev/null; then proof="대시보드가 /api/status 요청을 새로 받음(+$((after - before)))"
  else proof="대시보드 요청 기록으로는 증가 미확인(접근 로그 없음?)"; fi
  if [ -z "$v" ] || [ "$v" = "—" ]; then
    rec FAIL S7 "새로 고침 뒤에도 'Hermes 버전' 값이 비어 있음('${v:-없음}', 서버 version='${server_version:-?}')"
  elif [ -n "$server_version" ] && [ "$v" != "$server_version" ] && ! printf '%s' "$v" | grep -qF "$server_version"; then
    rec FAIL S7 "화면 'Hermes 버전'='$v' 이(가) 서버 /api/status version='$server_version' 과 다름"
  else
    rec PASS S7 "새로 고침 → 'Hermes 버전'='$v'(서버 값과 일치), $proof"
  fi
}

test_S9() {
  s_need S9 || return
  s_tab 연결 role=AXStaticText "text=서버 주소 (예: https://example.com)" || { rec SKIP S9 "연결 탭 또는 서버 주소 입력칸 라벨 없음"; return; }
  local field=(role=AXTextField "after=서버 주소 (예: https://example.com)") add=(role=AXButton "text=추가" "after=서버 주소 (예: https://example.com)")
  local good="https://hejo-uismoke.example.test" ok=1 why="" servers
  # 1) 규칙에 맞지 않는 주소(비루프백 http)는 거절하고 목록·저장 값을 바꾸지 않는다.
  a_set "http://example.com" "${field[@]}" || { rec SKIP S9 "서버 주소 입력칸에 값을 넣지 못함"; return; }
  sleep 0.3
  a_press "${add[@]}" || { rec SKIP S9 "'추가' 버튼을 누르지 못함"; return; }
  a_wait 5 role=AXStaticText "text~https만" || { ok=0; why="http://example.com 을 추가했는데 거절 문구('https만')가 보이지 않음"; }
  dflt $SK_SERVERS | grep -qF "http://example.com" && { ok=0; why="${why:+$why; }거절돼야 할 주소가 저장됨"; }
  # 2) 올바른 주소는 목록과 저장 값에 더해진다.
  if [ "$ok" = 1 ]; then
    a_set "$good" "${field[@]}"; sleep 0.3; a_press "${add[@]}" || { ok=0; why="올바른 주소의 '추가' 를 누르지 못함"; }
    if [ "$ok" = 1 ]; then
      a_wait 6 role=AXStaticText "text=$good" || { ok=0; why="추가한 주소가 목록에 보이지 않음"; }
      sleep 0.6; servers=$(dflt $SK_SERVERS)
      printf '%s' "$servers" | grep -qF "$good" || { ok=0; why="${why:+$why; }추가한 주소가 저장 값에 없음"; }
    fi
  fi
  # 3) 삭제하면 목록과 저장 값에서 빠진다(그 주소의 키체인 항목 삭제도 함께: 항목은 처음부터 없어도 오류 없이 끝나야 함).
  if [ "$ok" = 1 ]; then
    a_press role=AXButton "text=삭제" "after=서버" || { ok=0; why="추가한 서버의 '삭제' 를 누르지 못함"; }
    if [ "$ok" = 1 ]; then
      a_gone 6 role=AXStaticText "text=$good" || { ok=0; why="삭제 뒤에도 목록에 남음"; }
      sleep 0.6; dflt $SK_SERVERS | grep -qF "$good" && { ok=0; why="${why:+$why; }삭제 뒤에도 저장 값에 남음"; }
    fi
  fi
  if [ "$ok" = 1 ]; then
    rec PASS S9 "서버 추가 주소 검증: http://example.com 거절('https만' 문구, 저장 안 됨), https 주소 추가(목록·저장 값), 삭제(목록·저장 값에서 빠짐)"
  else
    rec FAIL S9 "$why"
  fi
}

test_S17() {
  s_need S17 || return
  s_tab 펫 role=AXStaticText "text=펫 이름" || { rec SKIP S17 "펫 탭 또는 '펫 이름' 라벨 없음"; return; }
  local name="smoke-$SFX" ok=1 why="" n_prev
  a_set "$name" role=AXTextField "after=펫 이름" || { rec SKIP S17 "펫 이름 입력칸에 값을 넣지 못함"; return; }
  sleep 0.3; a_confirm role=AXTextField "after=펫 이름" || { ok=0; why="펫 이름 입력칸 Enter 저장 동작 없음"; }
  [ "$ok" = 1 ] && { dflt_wait 6 $PK_NAME "$name" || { ok=0; why="펫 이름이 저장되지 않음(name='$(dflt $PK_NAME)')"; }; }
  if [ "$ok" = 1 ]; then
    a_press role=AXCheckBox "after=말풍선 항상 보이기" || { ok=0; why="'말풍선 항상 보이기' 스위치를 누르지 못함"; }
    [ "$ok" = 1 ] && { dflt_wait 8 $PK_BUBBLE 1 || { ok=0; why="말풍선 항상 보이기가 저장되지 않음(값='$(dflt $PK_BUBBLE)')"; }; }
    a_press role=AXCheckBox "after=말풍선 항상 보이기" >/dev/null 2>&1 || true
    [ "$ok" = 1 ] && { dflt_wait 8 $PK_BUBBLE 0 || { ok=0; why="말풍선 항상 보이기를 다시 끄지 못함"; }; }
  fi
  local present=""
  a_has role=AXCheckBox "after=세 손가락 탭으로 터미널 여닫기" && present=", 세 손가락 탭 스위치 표시"
  a_has role=AXButton "text=펫 위치 초기화" && present="$present, 미리보기·위치 초기화 버튼 표시"
  if [ "$ok" = 1 ]; then
    rec PASS S17 "펫 탭: 이름 Enter 저장(hejo.pet.name), 말풍선 항상 보이기 켜고 끔(hejo.pet.bubbleAlwaysShown)$present; 세 손가락 탭·미리보기는 누르지 않음(실제 트랙패드·펫 동작 의존, 수동)"
  else
    rec FAIL S17 "$why"
  fi
}

test_S23() {
  s_need S23 || return
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -b "$TMP/cookies" "$BASE/api/plugins/$HEJO_PLUGIN_NAME/settings")
  if [ "$code" != 200 ]; then rec SKIP S23 "시험 대시보드의 플러그인에 GET /settings 가 아직 없음(HTTP $code) — 기본 폴더 저장 확인 불가"; return; fi
  s_tab 프로젝트 role=AXHeading "text=새 프로젝트 기본 폴더" || { rec SKIP S23 "프로젝트 탭 또는 '새 프로젝트 기본 폴더' 제목 없음"; return; }
  local field=(role=AXTextField "after=~/HEJO") save=(role=AXButton "text=저장" "after=~/HEJO")
  local rel="smoke-root-$SFX" want ok=1 why="" got proj_path
  want="$FAKE_HOME/$rel"
  a_set "~/$rel" "${field[@]}" || { rec SKIP S23 "기본 폴더 입력칸에 값을 넣지 못함"; return; }
  sleep 0.3
  a_press "${save[@]}" || { rec SKIP S23 "'저장' 버튼을 누르지 못함"; return; }
  local end=$((SECONDS + 10)); got=""
  while [ "$SECONDS" -le "$end" ]; do
    got=$(api GET /settings | jget workspace_root 2>/dev/null); [ "$got" = "$want" ] && break; sleep 0.4
  done
  [ "$got" = "$want" ] || { ok=0; why="저장 뒤 서버 workspace_root 가 입력과 다름('~/$rel' → 서버 '${got:-없음}', 기대 임시 홈 아래)"; }
  [ "$ok" = 1 ] && { [ -d "$want" ] || { ok=0; why="서버가 폴더를 만들지 않음"; }; }
  [ "$ok" = 1 ] && { a_wait 6 role=AXStaticText "text~$want" || { ok=0; why="화면의 '지금:' 문구가 저장된 경로로 바뀌지 않음"; }; }
  if [ "$ok" = 1 ]; then
    proj_path=$(api POST /projects "{\"name\":\"smoke-s23-$SFX\"}" | jget workspace_path 2>/dev/null)
    [ "$proj_path" = "$want/smoke-s23-$SFX" ] && [ -d "$proj_path" ] || { ok=0; why="이후 새 프로젝트의 기본 폴더가 새 위치를 따르지 않음(workspace_path='${proj_path:-없음}')"; }
  fi
  # 홈 밖 경로는 거절하고 값을 바꾸지 않는다(앱이 이 Mac 홈 기준으로 먼저 검사).
  if [ "$ok" = 1 ]; then
    a_set "/etc/hejo-smoke-$SFX" "${field[@]}"; sleep 0.3; a_press "${save[@]}" || true
    a_wait 5 role=AXStaticText "text~홈 폴더 아래의 폴더만" || { ok=0; why="홈 밖 경로 거절 문구가 보이지 않음"; }
    got=$(api GET /settings | jget workspace_root 2>/dev/null)
    [ "$got" = "$want" ] || { ok=0; why="${why:+$why; }홈 밖 경로가 서버 값을 바꿈('$got')"; }
  fi
  # 원래대로(~/HEJO)
  a_set "~/HEJO" "${field[@]}" >/dev/null 2>&1; sleep 0.3; a_press "${save[@]}" >/dev/null 2>&1 || true
  if [ "$ok" = 1 ]; then
    rec PASS S23 "기본 폴더 '~/$rel' 저장 → 서버 workspace_root=임시 홈 아래, 폴더 생성, 이후 새 프로젝트가 그 아래에 만들어짐, 홈 밖 경로 거절(서버 값 그대로); 원래대로 되돌림"
  else
    rec FAIL S23 "$why"
  fi
}

# ---------------------------------------------------------------------------------------------------------
# 고객 채널(10단계 CU1–CU4). seed.py 가 임시 플러그인 DB 에 얹은 프로젝트(PROJ_C: 고객 채널 연결·출처 인스타·톡톡)와 그 안의 주제 둘로 시험한다.
#   고객 주제 '고객 A'(출처 인스타, 마지막 메시지가 카드 `CARD_TITLE`, next 승인·거절·의견·종결), 일반 주제(smoke-plain-*).
#   AX 이름은 화면 소스(CustomerCardViews·CustomerChannelCard·CenterView·ChatView)의 accessibilityLabel 그대로다. 모두 AXPress(좌표 클릭 대체 0건이 정상).
#   끄기·바꾸기는 시험 대시보드의 시드 프로젝트에서만 일어난다(임시 HERMES_HOME). 실제 서버·실제 ~/HEJO 와 무관하다.
# ---------------------------------------------------------------------------------------------------------
CARD_TITLE="고객 A 답장 승인 요청"          # seed.py 의 CARD_TITLE 과 같다
CARD_BUTTONS=(승인 거절 의견 종결)
CU_OPINION="의견"

cu_select_customer_topic() { # 프로젝트 PROJ_C 를 고르고 고객 주제 행을 눌러 채팅 머리가 바뀔 때까지
  select_project "$PROJ_C" || return 1
  a_wait 10 role=AXButton "text~$T_CODE_cust " || return 1
  select_topic cust
}
cu_topic_status() { api GET "/topics/$1" | jget status 2>/dev/null; }   # 화면 라벨의 상태 글자(DEPARTED 등)와 같다
# 라벨 확인: 정확히 일치하면 통과, 아니면 (SwiftUI 가 라벨 앞뒤에 무엇을 붙인 경우를 대비해) 부분 글자 둘이 같은 요소에 있으면 통과.
cu_label_wait() { # 초 역할(빈 글자면 역할 무시) 정확한 라벨 부분글자1 부분글자2
  if [ -n "$2" ]; then
    a_wait "$1" "role=$2" "text=$3" && return 0
    a_has "role=$2" "text~$4" "text~$5"
  else
    a_wait "$1" "text=$3" && return 0
    a_has "text~$4" "text~$5"
  fi
}
cu_close_overlay() { a_press role=AXButton "text=고객 채널 닫기" >/dev/null 2>&1 || true; a_gone 6 role=AXButton "text=고객 채널 닫기" || true; }

test_CU1() {
  need_login || { skip_all_login CU1; return; }
  select_project "$PROJ_C" || { rec FAIL CU1 "고객 채널 프로젝트($PROJ_C) 박스를 눌러도 경로가 바뀌지 않음"; dbg_tree CU1; return; }
  local st_c st_p
  st_c=$(cu_topic_status "$T_ID_cust"); st_p=$(cu_topic_status "$T_ID_plain")
  if [ -z "$st_c" ] || [ -z "$st_p" ]; then rec FAIL CU1 "시험 대시보드에서 주제 상태를 읽지 못함(GET /topics/{id})"; return; fi
  local ok=1 why=""
  cu_label_wait 10 AXButton "$T_CODE_cust $CUST_TITLE $st_c, 인스타" "$T_CODE_cust $CUST_TITLE " ", 인스타" \
    || { ok=0; why="고객 주제 행 라벨이 '$T_CODE_cust $CUST_TITLE $st_c, 인스타' 가 아님(출처 접미 없음)"; dbg_tree CU1행; }
  if [ "$ok" = 1 ]; then
    a_wait 6 role=AXButton "text~$T_CODE_plain $PLAIN_TITLE " \
      || { ok=0; why="일반 주제 행 라벨이 '$T_CODE_plain $PLAIN_TITLE $st_p' 가 아님"; }
    a_has role=AXButton "text~$T_CODE_plain " "text~, 인스타" && { ok=0; why="일반 주제 행에도 '인스타' 접미가 붙음"; }
  fi
  if [ "$ok" = 1 ]; then
    select_topic cust || { ok=0; why="고객 주제 행을 눌러도 채팅 머리가 바뀌지 않음"; }
    [ "$ok" = 1 ] && { cu_label_wait 6 "" "탑승권 $T_CODE_cust, $CUST_TITLE, $st_c, 인스타" "탑승권 $T_CODE_cust, $CUST_TITLE, " ", 인스타" || { ok=0; why="채팅 머리 라벨이 '탑승권 $T_CODE_cust, $CUST_TITLE, $st_c, 인스타' 가 아님"; dbg_tree CU1머리; }; }
  fi
  if [ "$ok" = 1 ]; then
    rec PASS CU1 "고객 주제 행 AX 라벨 '$T_CODE_cust $CUST_TITLE $st_c, 인스타'(출처 접미), 일반 주제 행엔 접미 없음, 채팅 머리 '탑승권 $T_CODE_cust, $CUST_TITLE, $st_c, 인스타'"
  else
    rec FAIL CU1 "$why"
  fi
}

test_CU2() {
  need_login || { skip_all_login CU2; return; }
  cu_select_customer_topic || { rec FAIL CU2 "고객 주제($T_CODE_cust)를 선택하지 못함"; dbg_tree CU2; return; }
  if ! a_wait 12 "text~고객 카드, $CARD_TITLE"; then
    rec FAIL CU2 "'고객 카드, $CARD_TITLE …' AX 라벨의 카드가 채팅에 보이지 않음(card 시드 또는 카드 그리기 문제)"; dbg_tree CU2; return
  fi
  local missing="" label
  for label in "${CARD_BUTTONS[@]}"; do
    a_has role=AXButton "text=고객 카드 버튼 $label" enabled=1 || missing="$missing $label"
  done
  if [ -n "$missing" ]; then rec FAIL CU2 "카드 아래 next 버튼이 없거나 비활성:$missing (AX 이름 '고객 카드 버튼 <글자>')"; dbg_tree CU2; return; fi
  rec PASS CU2 "카드 AX 라벨 '고객 카드, $CARD_TITLE, …' 표시, 마지막 메시지가 카드라 '고객 카드 버튼' ${CARD_BUTTONS[*]} 4개가 활성"
}

test_CU3() {
  need_login || { skip_all_login CU3; return; }
  cu_select_customer_topic || { rec FAIL CU3 "고객 주제($T_CODE_cust)를 선택하지 못함"; dbg_tree CU3; return; }
  a_wait 12 role=AXButton "text=고객 카드 버튼 $CU_OPINION" enabled=1 || { rec FAIL CU3 "'고객 카드 버튼 $CU_OPINION' 이 보이지 않음(CU2 와 같은 원인)"; dbg_tree CU3; return; }
  local q
  q="select count(*) from messages where topic_id='$(sq "$T_ID_cust")' and author_kind='user' and text='$(sq "$CU_OPINION")'"
  [ "$(dbq "$q" | head -n 1)" = 0 ] || { rec FAIL CU3 "누르기 전에 이미 사용자 메시지 '$CU_OPINION' 이 있음(시드 오류)"; return; }
  a_press role=AXButton "text=고객 카드 버튼 $CU_OPINION" || { rec FAIL CU3 "'고객 카드 버튼 $CU_OPINION' 을 AXPress 로 누르지 못함"; dbg_tree CU3; return; }
  if ! db_wait_eq 10 "$q" 1; then rec FAIL CU3 "버튼을 눌러도 글자 '$CU_OPINION' 이 사용자 메시지로 보내지지 않음(POST /topics/{id}/messages 결과 행 없음)"; dbg_tree CU3; return; fi
  # 받는 직원은 서버가 정한다(마지막 답한 직원 = 카드를 올린 직원). 시험 대시보드의 메시지 목록 REST 조회로도 확인한다.
  local rec_ok=0 rest_ok=0
  [ "$(dbq "select count(*) from messages where topic_id='$(sq "$T_ID_cust")' and author_kind='user' and text='$(sq "$CU_OPINION")' and instr(recipients, '\"$(sq "$P1")\"') > 0" | head -n 1)" = 1 ] && rec_ok=1
  api GET "/topics/$T_ID_cust/messages" | python3 -I -c '
import json, sys
items = json.load(sys.stdin)["items"]
user = [m for m in items if m["author_kind"] == "user" and m["text"] == sys.argv[1]]
newest = max(items, key=lambda m: m["seq"])
sys.exit(0 if user and newest["card"] is None else 1)' "$CU_OPINION" 2>/dev/null && rest_ok=1
  if ! a_gone 12 role=AXButton "text~고객 카드 버튼 "; then
    rec FAIL CU3 "글자는 보내졌으나 마지막 메시지가 더 이상 카드가 아닌데도 카드 버튼이 남아 있음"; dbg_tree CU3; return
  fi
  if a_has "text~고객 카드, $CARD_TITLE"; then
    rec PASS CU3 "'고객 카드 버튼 $CU_OPINION' AXPress → 글자 '$CU_OPINION' 이 사용자 메시지로 전송(받는 직원 $P1 기록: $([ "$rec_ok" = 1 ] && echo 확인 || echo 미확인); 메시지 목록 REST 의 마지막 메시지가 카드 아님: $([ "$rest_ok" = 1 ] && echo 확인 || echo 미확인)), 카드 버튼 4개 모두 사라지고 카드 본문은 그대로"
  else
    rec FAIL CU3 "카드 버튼은 사라졌으나 카드 본문까지 사라짐"
  fi
}

test_CU4() {
  need_login || { skip_all_login CU4; return; }
  local ok=1 why="" label
  # (a) 연결 안 된 프로젝트(PROJ_A): 칩 '고객 채널, 연결 안 됨' → 카드 '고객 채널 켜기…' → 폼(직원·출처·연결) → 켜기 취소 → 닫기. 저장하지 않는다.
  select_project "$PROJ_A" || { rec FAIL CU4 "프로젝트 박스($PROJ_A)를 누르지 못함"; return; }
  a_wait 10 role=AXButton "text=고객 채널, 연결 안 됨" || { rec FAIL CU4 "연결 안 된 프로젝트 헤더에 칩 '고객 채널, 연결 안 됨' 이 없음"; dbg_tree CU4a; return; }
  a_press role=AXButton "text=고객 채널, 연결 안 됨" || { rec FAIL CU4 "칩 '고객 채널, 연결 안 됨' 을 누르지 못함"; return; }
  a_wait 8 role=AXButton "text=고객 채널 켜기…" enabled=1 || { rec FAIL CU4 "고객 채널 카드가 열리지 않았거나 '고객 채널 켜기…' 가 없음"; dbg_tree CU4a; cu_close_overlay; return; }
  a_press role=AXButton "text=고객 채널 켜기…" || { ok=0; why="'고객 채널 켜기…' 를 누르지 못함"; }
  if [ "$ok" = 1 ]; then
    a_wait 8 role=AXButton "text=고객 채널 직원 $P1" || { ok=0; why="켜기 폼에 '고객 채널 직원 $P1' 이 없음"; }
    for label in "고객 채널 출처 인스타" "고객 채널 출처 톡톡"; do
      a_has "text=$label" || { ok=0; why="${why:+$why; }켜기 폼에 '$label' 이 없음"; }
    done
    a_has role=AXButton "text=고객 채널 연결" || { ok=0; why="${why:+$why; }켜기 폼에 '고객 채널 연결' 이 없음"; }
    a_press role=AXButton "text=고객 채널 켜기 취소" || { ok=0; why="${why:+$why; }'고객 채널 켜기 취소' 를 누르지 못함"; }
    a_wait 6 role=AXButton "text=고객 채널 켜기…" || { ok=0; why="${why:+$why; }취소해도 카드가 처음으로 돌아가지 않음"; }
  fi
  cu_close_overlay
  [ "$(dbq "select count(*) from projects where id='$(sq "$PA")' and customer_channel is not null" | head -n 1)" = 0 ] || { ok=0; why="${why:+$why; }취소했는데 $PROJ_A 에 고객 채널이 저장됨"; }
  [ "$ok" = 1 ] || { rec FAIL CU4 "$why"; dbg_tree CU4a; return; }

  # (b) 연결된 프로젝트(PROJ_C): 칩 '고객 채널, 연결됨, <직원>, 인스타·톡톡' → '고객 채널 바꾸기…'(폼을 열고 취소) → '고객 채널 끄기'.
  select_project "$PROJ_C" || { rec FAIL CU4 "고객 채널 프로젝트($PROJ_C)를 선택하지 못함"; return; }
  a_wait 10 role=AXButton "text~고객 채널, 연결됨, " "text~, 인스타·톡톡" || { rec FAIL CU4 "연결된 프로젝트 헤더에 칩 '고객 채널, 연결됨, <직원>, 인스타·톡톡' 이 없음"; dbg_tree CU4b; return; }
  a_press role=AXButton "text~고객 채널, 연결됨, " || { rec FAIL CU4 "연결됨 칩을 누르지 못함"; return; }
  a_wait 8 role=AXButton "text=고객 채널 바꾸기…" enabled=1 || { rec FAIL CU4 "연결된 카드에 '고객 채널 바꾸기…' 가 없음"; dbg_tree CU4b; cu_close_overlay; return; }
  a_has "text~고객 채널 상태, 연결됨, " || { ok=0; why="카드의 상태 줄 '고객 채널 상태, 연결됨, …' 이 없음"; }
  a_has "text~만든 주제는 그대로" || { ok=0; why="${why:+$why; }끄기 전 안내('이미 만든 주제는 그대로 남아요')가 보이지 않음"; }
  a_has role=AXButton "text=고객 채널 끄기" enabled=1 || { ok=0; why="${why:+$why; }'고객 채널 끄기' 가 없음"; }
  a_press role=AXButton "text=고객 채널 바꾸기…" || { ok=0; why="${why:+$why; }'고객 채널 바꾸기…' 를 누르지 못함"; }
  if [ "$ok" = 1 ]; then
    a_wait 8 role=AXButton "text=고객 채널 저장" || { ok=0; why="바꾸기 폼에 '고객 채널 저장' 이 없음"; }
    a_has role=AXButton "text=고객 채널 직원 $P1" || { ok=0; why="${why:+$why; }바꾸기 폼에 '고객 채널 직원 $P1' 이 없음"; }
    a_has "text=고객 채널 출처 인스타" && a_has "text=고객 채널 출처 톡톡" || { ok=0; why="${why:+$why; }바꾸기 폼에 출처 체크박스가 없음"; }
    a_press role=AXButton "text=고객 채널 켜기 취소" || { ok=0; why="${why:+$why; }'고객 채널 켜기 취소' 를 누르지 못함"; }
    a_wait 6 role=AXButton "text=고객 채널 끄기" || { ok=0; why="${why:+$why; }취소 뒤 카드가 처음으로 돌아가지 않음"; }
  fi
  [ "$ok" = 1 ] || { rec FAIL CU4 "$why"; dbg_tree CU4b; cu_close_overlay; return; }
  a_press role=AXButton "text=고객 채널 끄기" || { rec FAIL CU4 "'고객 채널 끄기' 를 누르지 못함"; cu_close_overlay; return; }
  db_wait_eq 10 "select customer_channel is null from projects where id='$(sq "$PC")'" 1 || { ok=0; why="끄기를 눌러도 DB 의 고객 채널 연결이 지워지지 않음(DELETE /projects/{id}/customer-channel)"; }
  a_wait 8 "text~고객 채널을 껐어요" || { ok=0; why="${why:+$why; }끈 뒤 안내('고객 채널을 껐어요 … 그대로 남아 있어요')가 보이지 않음"; }
  [ "$(dbq "select count(*) from topics where id='$(sq "$T_ID_cust")' and origin is not null and origin_session_id is not null" | head -n 1)" = 1 ] \
    || { ok=0; why="${why:+$why; }끄자 이미 만든 고객 주제가 바뀌거나 사라짐"; }
  cu_close_overlay
  a_wait 8 role=AXButton "text=고객 채널, 연결 안 됨" || { ok=0; why="${why:+$why; }끈 뒤 칩이 '고객 채널, 연결 안 됨' 으로 바뀌지 않음"; }
  cu_label_wait 8 AXButton "$T_CODE_cust $CUST_TITLE $(cu_topic_status "$T_ID_cust"), 인스타" "$T_CODE_cust $CUST_TITLE " ", 인스타" || { ok=0; why="${why:+$why; }끈 뒤 고객 주제 행(출처 접미 포함)이 사라짐"; }
  # 다른 시험(H4·I4)이 PROJ_A 의 주제를 쓰므로 원래 프로젝트로 돌려놓는다.
  select_project "$PROJ_A" >/dev/null 2>&1 || true
  a_wait 10 role=AXButton "text~$T_CODE_quiet " || true
  if [ "$ok" = 1 ]; then
    rec PASS CU4 "칩 '고객 채널, 연결 안 됨'→'고객 채널 켜기…'(폼 직원·출처·연결·켜기 취소), 칩 '고객 채널, 연결됨, …, 인스타·톡톡'→'고객 채널 바꾸기…'(폼 저장·취소)→'고객 채널 끄기': 연결 해제(DB), '만든 주제는 그대로' 안내·'고객 채널을 껐어요' 표시, 고객 주제 행 유지(시험 대시보드 안에서만)"
  else
    rec FAIL CU4 "$why"; dbg_tree CU4끄기
  fi
}

# S26(10단계 추가 4): 설정 창 직원 탭의 '＋ 새 직원 고용' — 고용만 하고 어느 프로젝트에도 넣지 않는다(project_id 없음).
test_S26() {
  s_need S26 || return
  local name="hejo-test-$SFX-h"
  s_tab 직원 role=AXButton "text=settings.agents.hire" || { rec FAIL S26 "직원 탭에 '＋ 새 직원 고용'(settings.agents.hire)이 없음"; dbg_tree S26; return; }
  a_press role=AXButton "text=settings.agents.hire" || { rec FAIL S26 "'＋ 새 직원 고용' 을 누르지 못함"; return; }
  a_wait 15 "text=settings.hire.template.developer" || { rec FAIL S26 "고용 시트에 템플릿(GET /hire/templates)이 나오지 않음"; dbg_tree S26; return; }
  a_press "text=settings.hire.template.developer" || { rec FAIL S26 "템플릿 카드를 누르지 못함"; return; }
  a_set "$name" "text=settings.hire.name" || { rec FAIL S26 "이름 입력 실패"; return; }
  sleep 0.4
  a_press role=AXButton "text=settings.hire.submit" || { rec FAIL S26 "'고용' 이 눌리지 않음"; dbg_tree S26; return; }
  if ! db_wait_eq 40 "select count(*) from hired_profiles where name='$(sq "$name")'" 1; then rec FAIL S26 "고용 결과(hired_profiles)가 DB 에 없음"; dbg_tree S26; return; fi
  local in_proj dir=no notice=no
  in_proj=$(dbq "select count(*) from project_members where profile='$(sq "$name")'" | head -n 1)
  [ -d "$HERMES_HOME/profiles/$name" ] && dir=yes
  a_wait 10 "text~프로젝트의 ＋에서 입장" && notice=yes
  a_press role=AXButton "text=settings.hire.close" >/dev/null 2>&1 || a_press role=AXButton "text=닫기" >/dev/null 2>&1 || true
  settings_close
  if [ "${in_proj:-1}" = 0 ] && [ "$dir" = yes ] && [ "$notice" = yes ]; then
    HIRED_S26="$name"
    rec PASS S26 "설정 › 직원 '＋ 새 직원 고용' → 템플릿·이름 → 고용: hired_profiles 기록, 임시 HERMES_HOME 에 프로필 생성, 어느 프로젝트에도 들어가지 않음(project_members 0), '프로젝트의 ＋에서 입장' 안내"
  else
    rec FAIL S26 "고용 결과 불일치(project_members=${in_proj:-?}(0이어야 함) 임시 프로필 폴더=$dir 안내=$notice)"; dbg_tree S26
  fi
}

# 창 목록에서 터미널 창(가장 큰 창)과 펫 창(작은 창, 너비 400 미만)의 번호·프레임을 고른다. 출력: "n x y w h"
term_frame() { "$AX" winframes "$APP_PID" 2>/dev/null | awk '$4*$5 > best {best=$4*$5; line=$0} END {if (best >= 400*300) print line}'; }
pet_frame() { "$AX" winframes "$APP_PID" 2>/dev/null | awk '$4<400 && $5<600 {print; exit}'; }

# L1(10단계 추가 3): 창 크기 — AXSize 로 크기를 바꾸면 바뀌고, 최소보다 작게 요청하면 최소(1228×680)에서 멈춘다.
test_L1() {
  need_login || { skip_all_login L1; return; }
  local f n x y w h nw nh ok=1 why=""
  f=$(term_frame); [ -n "$f" ] || { rec FAIL L1 "터미널 창을 찾지 못함(winframes)"; return; }
  read -r n x y w h <<<"$f"
  # 화면 보이는 영역이 최대 크기라 '지금보다 크게'는 화면 폭에 막힐 수 있다 → 최소(1228×680)보다 조금 큰 크기로 바꿔 본다.
  local rw=1268 rh=700
  [ "$w" -eq "$rw" ] && [ "$h" -eq "$rh" ] && { rw=1288; rh=720; }
  "$AX" winsize "$APP_PID" "$n" "$rw" "$rh" || { ok=0; why="AXSize 설정이 거부됨(창이 크기 조절 불가?)"; }
  sleep 0.6
  read -r _ _ _ nw nh <<<"$(term_frame)"
  { [ "${nw:-0}" -ge $((rw - 4)) ] && [ "${nw:-0}" -le $((rw + 4)) ] && [ "${nh:-0}" -ge $((rh - 4)) ] && [ "${nh:-0}" -le $((rh + 4)) ]; } \
    || { ok=0; why="${why:+$why; }AXSize 뒤 크기가 ${nw:-?}×${nh:-?}(요청 ${rw}×${rh})"; }
  "$AX" winsize "$APP_PID" "$n" 600 400 >/dev/null 2>&1 || true
  sleep 0.6
  read -r _ _ _ nw nh <<<"$(term_frame)"
  { [ "${nw:-0}" -ge 1228 ] && [ "${nh:-0}" -ge 680 ]; } || { ok=0; why="${why:+$why; }최소보다 작게 요청하자 ${nw:-?}×${nh:-?} 로 줄어듦(최소 1228×680)"; }
  local minw=$nw minh=$nh
  "$AX" winsize "$APP_PID" "$n" "$w" "$h" >/dev/null 2>&1 || true
  sleep 0.6
  if [ "$ok" = 1 ]; then rec PASS L1 "AXSize 로 ${w}×${h}→${rw}×${rh} 바뀜, 600×400 요청은 ${minw}×${minh}(최소 1228×680 이상)에서 멈춤, 원래 크기로 복원"
  else rec FAIL L1 "$why"; fi
}

# L2(10단계 추가 3): 가운데·채팅 사이 손잡이 '채팅 너비 조절' — 증가·감소(24pt)로 채팅 너비 값이 바뀐다.
test_L2() {
  need_login || { skip_all_login L2; return; }
  a_wait 8 "text=채팅 너비 조절" || { rec FAIL L2 "손잡이 '채팅 너비 조절' 이 AX 트리에 없음"; dbg_tree L2; return; }
  local v0 v1 v2 n0 n1 n2
  v0=$(a_get "text=채팅 너비 조절"); n0=${v0%pt}
  "$AX" increment "$APP_PID" "text=채팅 너비 조절"; local rc=$?
  [ "$rc" = 4 ] && { rec FAIL L2 "손잡이에 AXIncrement 동작이 없음(조절 가능 요소가 아님)"; return; }
  sleep 0.5; v1=$(a_get "text=채팅 너비 조절"); n1=${v1%pt}
  "$AX" decrement "$APP_PID" "text=채팅 너비 조절" >/dev/null 2>&1 || true
  sleep 0.5; v2=$(a_get "text=채팅 너비 조절"); n2=${v2%pt}
  if [ -n "$n0" ] && [ -n "$n1" ] && [ "$((n1 - n0))" = 24 ] && [ "$n2" = "$n0" ]; then
    rec PASS L2 "손잡이 '채팅 너비 조절' 증가 ${n0}→${n1}pt(+24), 감소로 ${n2}pt 복귀"
  else
    rec FAIL L2 "증가·감소 뒤 값이 기대와 다름(처음 '${v0}', 증가 뒤 '${v1}', 감소 뒤 '${v2}', 증가 +24 기대)"
  fi
}

# PET(10단계 추가 2): 펫을 끌면 터미널 창이 같은 만큼 움직이고, 창을 옮기면 펫이 같은 만큼 따라온다.
# 펫 끌기는 AX 동작이 없어(PetView 가 마우스 이벤트로 끈다) CGEvent 끌기(ax-helper drag)를 쓴다. 창 옮기기는 AXPosition 설정.
test_PET() {
  need_login || { skip_all_login PET; return; }
  local tf pf tn tx ty pn px py pw ph ok=1 why=""
  tf=$(term_frame); pf=$(pet_frame)
  [ -n "$tf" ] && [ -n "$pf" ] || { rec SKIP PET "터미널 창 또는 펫 창을 찾지 못함(펫이 없는 실행 환경일 수 있음)"; return; }
  read -r tn tx ty _ _ <<<"$tf"; read -r pn px py pw ph <<<"$pf"
  # (a) 창 옮기기 → 펫 따라옴
  "$AX" winmove "$APP_PID" "$tn" $((tx + 40)) "$ty" || { ok=0; why="터미널 창 AXPosition 설정이 거부됨"; }
  sleep 0.8
  local px2 tx2
  read -r _ px2 _ _ _ <<<"$(pet_frame)"; read -r _ tx2 _ _ _ <<<"$(term_frame)"
  local dw=$((tx2 - tx)) dp=$((px2 - px))
  { [ "$dw" -ne 0 ] && [ "${dp#-}" -ge $(( ${dw#-} - 2 )) ] && [ "${dp#-}" -le $(( ${dw#-} + 2 )) ]; } \
    || { ok=0; why="${why:+$why; }창을 ${dw}pt 옮겼는데 펫이 ${dp}pt 움직임(같아야 함)"; }
  # (b) 펫 끌기 → 창 따라옴. 끄는 점은 펫 창 안 스프라이트 몸통 근처(가로 113/192, 세로 127/208).
  read -r _ px py pw ph <<<"$(pet_frame)"; read -r _ tx ty _ _ <<<"$(term_frame)"
  local sx=$((px + pw * 113 / 192)) sy=$((py + ph * 127 / 208))
  "$AX" drag "$APP_PID" "$sx" "$sy" -60 0; local drc=$?
  sleep 0.8
  local px3 tx3
  read -r _ px3 _ _ _ <<<"$(pet_frame)"; read -r _ tx3 _ _ _ <<<"$(term_frame)"
  local dp2=$((px3 - px)) dw2=$((tx3 - tx))
  if [ "$drc" = 5 ]; then ok=0; why="${why:+$why; }펫 위치의 맨 앞 창이 이 앱 것이 아니라 끌기를 보내지 않음"
  elif [ "$dp2" = 0 ]; then ok=0; why="${why:+$why; }CGEvent 끌기로 펫이 움직이지 않음(끄는 점 ${sx},${sy})"
  else
    { [ "${dw2#-}" -ge $(( ${dp2#-} - 2 )) ] && [ "${dw2#-}" -le $(( ${dp2#-} + 2 )) ]; } || { ok=0; why="${why:+$why; }펫을 ${dp2}pt 끌었는데 창이 ${dw2}pt 움직임(같아야 함)"; }
  fi
  if [ "$ok" = 1 ]; then rec PASS PET "창 AXPosition +${dw}pt → 펫 ${dp}pt 따라옴, 펫 CGEvent 끌기 ${dp2}pt → 창 ${dw2}pt 같이 움직임(좌표 클릭 아님: 끌기는 CGEvent, 창 이동은 AX)"
  else rec FAIL PET "$why"; fi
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
step "시드: 프로젝트 2·직원 1(임시 프로필 $P1)·주제 6(조용 1, 허락 대기 2, 진행 중 3) + 고객 채널 프로젝트 1(주제 3: 고객 A(인스타·카드), 일반, 복사 시험(메시지 105개))"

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
test_I1
test_I3
test_I2
test_I6
settings_probe
test_S1
test_S4
test_S5
test_S6
test_S7
test_S9
test_S13
test_S14
test_S15
test_S16
test_S17
test_S23
test_S26
settings_close
test_C1
test_CU1
test_CU2
test_CU3
test_CU4
test_BP1
test_H9
test_R1
# BP1·H9·R1 가 PROJ_C 의 '복사 시험' 주제를 썼으므로 다른 시험(H4·I4)이 쓰는 PROJ_A 로 돌려놓는다.
if need_login; then
  select_project "$PROJ_A" >/dev/null 2>&1 || true
  a_wait 10 role=AXButton "text~$T_CODE_quiet " || true
fi
test_H4
test_I4
test_L2
test_L1
test_PET
test_M1

echo
echo "===== 요약 ====="
printf '%s\n' "${RESULT_LINES[@]:-}"
echo "PASS $N_PASS / FAIL $N_FAIL / SKIP $N_SKIP (SKIP 은 미검증)"
N_COORD=0
[ -s "$HEJO_AX_LOG" ] && N_COORD=$(wc -l < "$HEJO_AX_LOG" | tr -d ' ')
# 요소를 먼저 AXPress 로 누르고, AXPress 동작이 없을 때만 좌표 클릭으로 대신한다(ax-helper press). 이 숫자가 0 이 아니면 접근성 회귀다.
echo "좌표 클릭 대체 ${N_COORD}건 (AXPress 동작이 없는 요소만 좌표 클릭, 0 이어야 정상)"
if [ "$N_COORD" -gt 0 ]; then
  echo "AXPress 동작이 없어 좌표 클릭으로 대신한 요소(화면 쪽에서 접근성 동작을 더해야 함):"
  sed -e 's/"HJ[0-9]* .*"$/"출발 안내판 주제 행"/' -e 's/", 주제 [0-9]*, .*"$/"GATES 프로젝트 박스"/' \
      -e 's/"[^"]*, 주제 [0-9]*, [A-Z]*"$/"GATES 프로젝트 박스"/' "$HEJO_AX_LOG" | sort | uniq -c | sed 's/^ */  /'
fi
rc=0
[ "$N_FAIL" -eq 0 ] || rc=1
if [ "$STRICT" = 1 ] && [ "$N_SKIP" -gt 0 ]; then rc=1; fi
[ "$rc" -ne 0 ] || echo "결과: 실패 없음"
exit "$rc"
