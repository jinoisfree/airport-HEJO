#!/usr/bin/env bash
# 시험 전용 게이트 E2E 도구: 임시 HOME·HERMES_HOME에서 가짜 모델과 게이트웨이 API를 띄우고
# HejoCore의 GateE2E 시험을 돌린 뒤, 종료·실패·중단 어느 쪽이든 프로세스(자식 그룹 포함)와 임시 폴더를 정리한다.
#   bash scripts/hermes/e2e-gate.sh [커밋]      (기본 HEAD)
# 실제 $HERMES_HOME·실제 9119 서비스는 쓰지 않는다. 비밀번호는 매 실행마다 새로 만들어 어디에도 출력·기록하지 않는다.
# 종료 코드: 0 통과, 3 GateE2E 시험 파일 없음, 그 외 실패.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need git; need python3; need curl; need tar
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"

REV=${1:-HEJO_HEAD}
[ "$REV" != HEJO_HEAD ] || REV=HEAD
REAL_HOME_DIR=$HERMES_HOME
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-e2e.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
DASH_PID=
MODEL_PID=
PORT=
PASSWORD=

# 정리: 게이트웨이 프로세스 그룹과 가짜 모델을 종료하고 임시 폴더를 지운 뒤 남은 것이 없는지 확인한다.
cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if [ -n "$DASH_PID" ]; then
    kill -TERM -- "-$DASH_PID" 2>/dev/null || kill -TERM "$DASH_PID" 2>/dev/null || true
    local i=0
    while [ "$i" -lt 20 ] && kill -0 "$DASH_PID" 2>/dev/null; do i=$((i + 1)); sleep 0.25; done
    kill -KILL -- "-$DASH_PID" 2>/dev/null || true
    wait "$DASH_PID" 2>/dev/null || true
  fi
  if [ -n "$MODEL_PID" ]; then
    kill "$MODEL_PID" 2>/dev/null || true
    wait "$MODEL_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
  local left_proc=0 left_dir=0 left_port=0
  if [ -n "$DASH_PID" ] && ps -A -o pgid= 2>/dev/null | tr -d ' ' | grep -qx "$DASH_PID"; then left_proc=1; fi
  if [ -e "$TMP" ]; then left_dir=1; fi
  if [ -n "$PORT" ] && lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then left_port=1; fi
  if [ "$left_proc$left_dir$left_port" = 000 ]; then
    echo "정리 확인: 남은 프로세스 없음, 임시 폴더 없음, 포트 해제됨"
  else
    echo "정리 실패: 프로세스=$left_proc 폴더=$left_dir 포트=$left_port" >&2
    [ "$rc" -ne 0 ] || rc=1
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# 임시 HERMES_HOME 이 실제 것과 다른 폴더인지 확인한다.
case "$TMP" in "$REAL_HOME_DIR"|"$REAL_HOME_DIR"/*) die "임시 폴더가 실제 HERMES_HOME 안이다" ;; esac
export HOME="$TMP/home" HERMES_HOME="$TMP/home/.hermes"
mkdir -p "$TMP/locks" "$TMP/tmp"

# (b) 빈 포트
PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
[ "$PORT" != 9119 ] && [ "$PORT" != "$HEJO_PORT" ] || die "고른 포트가 실제 서비스 포트와 같다"

# (c) 대상 커밋의 plugin/ 을 임시 plugins/hejo_app 으로, 최소 설정은 직접 쓴다(hermes plugins enable 은 쓰지 않는다)
mkdir -p "$HERMES_HOME/plugins" "$TMP/stage"
git -C "$HEJO_REPO_ROOT" archive "$REV" plugin | tar -x -C "$TMP/stage"
[ -f "$TMP/stage/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 커밋에 없다"
mv "$TMP/stage/plugin" "$HERMES_HOME/plugins/$HEJO_PLUGIN_NAME"
rm -rf "$TMP/stage"
python3 -I "$HERE/fake_model_server.py" --port-file "$TMP/model.port" &
MODEL_PID=$!
for _ in {1..50}; do [ -s "$TMP/model.port" ] && break; sleep 0.1; done
MODEL_PORT=$(cat "$TMP/model.port") || die "가짜 모델 기동 실패"
[ "$MODEL_PORT" != 9119 ] && [ "$MODEL_PORT" != "$HEJO_PORT" ] || die "가짜 모델 포트 충돌"
cat > "$HERMES_HOME/config.yaml" <<EOF
model:
  provider: custom
  base_url: http://127.0.0.1:$MODEL_PORT/v1
  default: hejo-fake
  api_key: fake-model-key
  context_length: 65536
plugins:
  enabled: [$HEJO_PLUGIN_NAME]
  auto_update_check_hours: 0
webapp:
  public_url: https://example.com
dashboard:
  basic_auth:
    username: e2e-user
auth:
  adopt_external_logins: false
nous:
  guest: false
updates:
  check: false
model_catalog:
  enabled: false
EOF
echo "임시 게이트웨이 준비: 포트 $PORT, 커밋 $(git -C "$HEJO_REPO_ROOT" rev-parse --short "$REV")"

# (d) 시험 전용 계정(평문 환경 변수는 이 프로세스 트리에만 있다)
PASSWORD=$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(24))')
SECRET=$(python3 -I -c 'import secrets; print(secrets.token_hex(32))')
# 새 세션(setsid)으로 띄워 프로세스 그룹 = DASH_PID 가 되게 한다.
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="$PASSWORD" HERMES_DASHBOARD_BASIC_AUTH_SECRET="$SECRET" \
python3 -I -c '
import os, sys
os.setsid()
os.chdir(os.environ["HOME"])
env = {k: os.environ[k] for k in ("HOME", "HERMES_HOME", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD",
                                    "HERMES_DASHBOARD_BASIC_AUTH_SECRET")}
env.update(PATH="/usr/bin:/bin", HERMES_GATEWAY_LOCK_DIR=sys.argv[1]+"/locks", TMPDIR=sys.argv[1]+"/tmp",
           HERMES_DISABLE_LAZY_INSTALLS="1", NO_PROXY="127.0.0.1,localhost")
for key in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
    env[key] = env[key.lower()] = "http://127.0.0.1:9"
os.execve(sys.argv[2], sys.argv[2:], env)
' "$TMP" "$HERMES_BIN" gateway run --listen "127.0.0.1:$PORT" \
  > "$TMP/gateway.log" 2>&1 < /dev/null &
DASH_PID=$!
disown "$DASH_PID" 2>/dev/null || true # 종료 때 셸이 "Terminated" 작업 메시지를 찍지 않게 한다
unset SECRET

# (e) /api/status 가 auth_required: true 가 될 때까지 기다린다
BASE="http://127.0.0.1:$PORT"
ready=
i=0
while [ "$i" -lt 60 ]; do
  if ! kill -0 "$DASH_PID" 2>/dev/null; then break; fi
  v=$(curl -fsS --max-time 2 "$BASE/api/status" 2>/dev/null | python3 -c 'import json,sys; print(str(bool(json.load(sys.stdin).get("auth_required"))).lower())' 2>/dev/null || true)
  if [ "$v" = true ]; then ready=1; break; fi
  i=$((i + 1)); sleep 1
done
if [ -z "$ready" ]; then
  echo "임시 게이트웨이 기동 실패(60초 안에 auth_required=true 가 되지 않음)" >&2
  exit 1
fi
echo "게이트웨이 기동 성공: /api/status auth_required=true (게이트 모드)"

fail=0
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$BASE/api/plugins/$HEJO_PLUGIN_NAME/health" || true)
echo "비인증 GET /api/plugins/$HEJO_PLUGIN_NAME/health: HTTP ${c:-000} (기대 401)"
[ "$c" = 401 ] || fail=1
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$BASE/login" || true)
echo "GET /login: HTTP ${c:-000} (기대 200)"
[ "$c" = 200 ] || fail=1
[ "$fail" -eq 0 ] || { echo "게이트 확인 실패" >&2; exit 1; }

# (e) GateE2E 시험. 시험 파일이 아직 없으면 알리고 비-0 종료.
CORE="$HEJO_REPO_ROOT/apps/macos/HejoCore"
if [ ! -f "$CORE/Tests/HejoCoreTests/GateE2ETests.swift" ]; then
  echo "시험 없음: Tests/HejoCoreTests/GateE2ETests.swift"
  exit 3
fi
need swift
HEJO_E2E_BASE_URL="$BASE" HEJO_E2E_USER=e2e-user HEJO_E2E_PASSWORD="$PASSWORD" \
  swift test --package-path "$CORE" --filter GateE2E
echo "GateE2E 시험 통과"
