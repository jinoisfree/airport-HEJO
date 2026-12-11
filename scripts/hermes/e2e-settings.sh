#!/usr/bin/env bash
# R7: 직원 설정 쓰기 E2E(승인 모드·승인 시간 제한·추론·툴셋 하나·스킬 하나: 쓰기 → 다시 읽기 → 원래 값 복원). 모델은 읽기만 한다.
#   bash scripts/hermes/e2e-settings.sh [--worktree | --rev <커밋>]      기본: 시험 대시보드(실제 호스트에 쓰지 않음)
#   bash scripts/hermes/e2e-settings.sh --real                           실제 호스트 루프백 웹앱의 hejo-test-1 프로필에만 쓴다
#
# 시험 대시보드 모드: 임시 HERMES_HOME·임시 HOME·빈 루프백 포트·고정 시험 세션 토큰(매 실행 새로 만들어 어디에도 출력하지 않음)으로
#   `hermes dashboard`를 띄우고(대상 커밋의 plugin/ 을 임시 plugins/hejo_app 으로 복사), 임시 프로필 hejo-test-1(+ 건드리면 안 되는 hejo-test-other)을
#   만들어 그 프로필에서 쓰기 → 다시 읽기 → 복원을 단정한다. 끝나면 프로세스(그룹)·임시 폴더·포트를 정리하고 확인한다.
#   --worktree 는 작업 폴더의 plugin/ 을, --rev 는 그 커밋의 plugin/ 을 쓴다(기본 HEAD).
# --real 모드: 먼저 가드(hejo-test-1 존재, 루프백 모드, 프로필 폴더 존재)를 통과해야 쓴다. 다른 프로필·전역 config.yaml 은 sha256 만 읽는다.
# 원래 값은 권한 600 임시 파일(mktemp, 저장소·보고서 밖)에 기록하고, 실패·중단(trap)에도 복원을 시도한다.
# 로그에는 설정 값·경로·토큰을 쓰지 않는다. 종료 코드: 0 통과, 1 단정 실패, 2 사용법, 4 가드 실패, 5 복원 실패, 그 외 기동 실패.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
export PYTHONDONTWRITEBYTECODE=1
need python3; need curl

MODE=test; REV=HEAD; USE_WORKTREE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --real) MODE=real ;;
    --worktree) USE_WORKTREE=1 ;;
    --rev) shift; REV=${1:?--rev 에 커밋이 필요하다} ;;
    -h|--help) sed -n '2,14p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "사용법: e2e-settings.sh [--real | --worktree | --rev <커밋>]" >&2; exit 2 ;;
  esac
  shift
done

STATE_FILE=$(mktemp "${TMPDIR:-/tmp}/hejo-e2e-settings.XXXXXX")   # 권한 600(mktemp 기본)
chmod 600 "$STATE_FILE"
TMP=
DASH_PID=
PORT=
TOKEN=
RUN_BASE=
RC=0

restore_if_dirty() {
  [ -s "$STATE_FILE" ] || return 0
  [ -n "$TOKEN" ] && [ -n "$RUN_BASE" ] || return 0
  if python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("dirty") else 1)' "$STATE_FILE" 2>/dev/null; then
    echo "복원이 끝나지 않은 상태 파일 발견: 복원을 다시 시도한다"
    HEJO_E2E_TOKEN="$TOKEN" python3 -I "$HERE/e2e_settings.py" restore --base "$RUN_BASE" --state "$STATE_FILE" || true
  fi
}

cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  restore_if_dirty
  # 상태 파일: 복원이 끝났으면(dirty=false) 지운다. 아니면 남기고 이름(경로 아님)만 알린다.
  if [ -s "$STATE_FILE" ] && python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("dirty") else 1)' "$STATE_FILE" 2>/dev/null; then
    echo "경고: 복원하지 못한 원래 값 파일이 남아 있다: $(basename "$STATE_FILE") (임시 폴더 안, 권한 600)" >&2
    [ "$rc" -ne 0 ] || rc=5
  else
    rm -f "$STATE_FILE"
  fi
  if [ "$MODE" = test ]; then
    if [ -n "$DASH_PID" ]; then
      kill -TERM -- "-$DASH_PID" 2>/dev/null || kill -TERM "$DASH_PID" 2>/dev/null || true
      local i=0
      while [ "$i" -lt 20 ] && kill -0 "$DASH_PID" 2>/dev/null; do i=$((i + 1)); sleep 0.25; done
      kill -KILL -- "-$DASH_PID" 2>/dev/null || true
      wait "$DASH_PID" 2>/dev/null || true
    fi
    [ -z "$TMP" ] || rm -rf "$TMP"
    local left_proc=0 left_dir=0 left_port=0
    if [ -n "$DASH_PID" ] && ps -A -o pgid= 2>/dev/null | tr -d ' ' | grep -qx "$DASH_PID"; then left_proc=1; fi
    if [ -n "$TMP" ] && [ -e "$TMP" ]; then left_dir=1; fi
    if [ -n "$PORT" ] && lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then left_port=1; fi
    if [ "$left_proc$left_dir$left_port" = 000 ]; then
      echo "정리 확인: 남은 프로세스 없음, 임시 폴더 없음, 포트 해제됨"
    else
      echo "정리 실패: 프로세스=$left_proc 폴더=$left_dir 포트=$left_port" >&2
      [ "$rc" -ne 0 ] || rc=1
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if [ "$MODE" = real ]; then
  # ---- 실제 호스트: 루프백 웹앱만. 토큰은 웹앱 HTML 에서 읽고 출력하지 않는다. ----
  RUN_BASE="$HEJO_BASE_URL"
  TOKEN=$(hejo_token || true)
  [ -n "$TOKEN" ] || { echo "가드 실패: 루프백 세션 토큰을 읽지 못했다(웹앱이 꺼졌거나 게이트 모드)" >&2; exit 4; }
  echo "모드: 실제 호스트(--real), 대상 프로필은 hejo-test-1 하나"
  HEJO_E2E_TOKEN="$TOKEN" python3 -I "$HERE/e2e_settings.py" run --base "$RUN_BASE" --home "$HERMES_HOME" --state "$STATE_FILE" --real || RC=$?
  exit "$RC"
fi

# ---- 시험 대시보드 ----
need git; need tar
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"
REAL_HOME_DIR=$(cd "$HERMES_HOME" 2>/dev/null && pwd -P || echo "$HERMES_HOME")
TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-e2e-settings.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
case "$TMP" in "$REAL_HOME_DIR"|"$REAL_HOME_DIR"/*) die "임시 폴더가 실제 HERMES_HOME 안이다" ;; esac
mkdir -p "$TMP/home" "$TMP/plugins"
PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
[ "$PORT" != "$HEJO_PORT" ] || die "고른 포트가 실제 서비스 포트와 같다"

if [ "$USE_WORKTREE" -eq 1 ]; then
  [ -f "$HEJO_REPO_ROOT/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 작업 폴더에 없다"
  mkdir -p "$TMP/plugins/$HEJO_PLUGIN_NAME"
  ( cd "$HEJO_REPO_ROOT/plugin" && tar -cf - --exclude __pycache__ --exclude tests --exclude '*.pyc' . ) | tar -x -C "$TMP/plugins/$HEJO_PLUGIN_NAME"
  SRC="작업 폴더"
else
  mkdir -p "$TMP/stage"
  git -C "$HEJO_REPO_ROOT" archive "$REV" plugin | tar -x -C "$TMP/stage"
  [ -f "$TMP/stage/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 커밋에 없다"
  mv "$TMP/stage/plugin" "$TMP/plugins/$HEJO_PLUGIN_NAME"; rm -rf "$TMP/stage"
  SRC="커밋 $(git -C "$HEJO_REPO_ROOT" rev-parse --short "$REV")"
fi
printf 'plugins:\n  enabled:\n    - %s\n' "$HEJO_PLUGIN_NAME" > "$TMP/config.yaml"
echo "임시 대시보드 준비: 포트 $PORT, 플러그인 출처 $SRC (HERMES_HOME·HOME 모두 임시)"

TOKEN=$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(24))')
RUN_BASE="http://127.0.0.1:$PORT"
# 임시 HERMES_HOME·HOME, 시험 전용 세션 토큰. 새 세션(setsid)으로 띄워 프로세스 그룹 = DASH_PID.
HOME="$TMP/home" HERMES_HOME="$TMP" HERMES_DASHBOARD_SESSION_TOKEN="$TOKEN" \
python3 -I -c '
import os, sys
os.setsid()
os.execv(sys.argv[1], sys.argv[1:])
' "$HERMES_BIN" dashboard --no-open --skip-build --isolated --host 127.0.0.1 --port "$PORT" \
  > "$TMP/dashboard.log" 2>&1 < /dev/null &
DASH_PID=$!
disown "$DASH_PID" 2>/dev/null || true

# 첫 기동은 격리 런타임 준비로 1~2분 걸릴 수 있다(최대 240초).
ready=
i=0
while [ "$i" -lt 240 ]; do
  kill -0 "$DASH_PID" 2>/dev/null || break
  if curl -fsS --max-time 2 -H "X-Hermes-Session-Token: $TOKEN" "$RUN_BASE/api/plugins/$HEJO_PLUGIN_NAME/health" >/dev/null 2>&1; then ready=1; break; fi
  i=$((i + 1)); sleep 1
done
if [ -z "$ready" ]; then
  echo "대시보드 기동 실패(240초 안에 플러그인 /health 200 이 되지 않음). 로그 요약:" >&2
  grep -Ei 'error|traceback|refus' "$TMP/dashboard.log" 2>/dev/null | sed "s/$TOKEN/<token>/g" | tail -n 5 >&2 || true
  exit 1
fi
echo "대시보드 기동 성공(루프백 모드, 시험 세션 토큰)"

# 임시 프로필: 시험 대상 hejo-test-1, 그리고 건드려지면 안 되는 구경꾼 hejo-test-other
for p in hejo-test-1 hejo-test-other; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 60 -H "X-Hermes-Session-Token: $TOKEN" -H 'Content-Type: application/json' \
    -X POST "$RUN_BASE/api/profiles" -d "{\"name\":\"$p\",\"clone_from_default\":true}" || true)
  [ "$code" = 200 ] || { echo "임시 프로필 만들기 실패(HTTP ${code:-000})" >&2; exit 1; }
done
echo "임시 프로필 2개 준비(대상 1, 구경꾼 1)"

HEJO_E2E_TOKEN="$TOKEN" python3 -I "$HERE/e2e_settings.py" run --base "$RUN_BASE" --home "$TMP" --state "$STATE_FILE" --test-dashboard || RC=$?
if [ "$RC" -eq 0 ]; then echo "e2e-settings(시험 대시보드) 통과"; else echo "e2e-settings(시험 대시보드) 실패: 종료 코드 $RC" >&2; fi
exit "$RC"
