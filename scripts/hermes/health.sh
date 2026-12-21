#!/usr/bin/env bash
# 웹앱 /api/status 와 플러그인 /api/plugins/hejo_app/health 를 확인한다(비밀번호 로그인만, 계약 1.2절).
#
#   bash scripts/hermes/health.sh [--wait 초] [--base-url http://127.0.0.1:9119] [--username <이름>] [--password-file <권한 600 파일>]
#   bash scripts/hermes/health.sh --self-test     가짜 게이트 서버(fake_hermes_server.py, 127.0.0.1 임시 포트)로 이 도구를 시험
#
# 1. /api/status(공개)가 응답할 때까지 기다린다(기본 60초). auth_required 가 거짓이면 HEJO가 쓰지 않는 Hermes라 멈춘다(종료 3).
# 2. 로그인과 /health 읽기는 gate-read.sh 가 한다(비밀번호는 --password-file 또는 숨김 입력, 쿠키는 임시 폴더, 값은 출력하지 않는다).
# 3. 플러그인 상태·계약 버전·스키마 버전과 Hermes 호환 확인(hermes.status·version·missing)을 한 줄씩 출력한다.
# 종료 코드: 0 정상(hermes.status ok·unknown), 3 게이트 꺼짐, 6 웹앱 응답 없음, 9 hermes.status incompatible,
#            그 밖은 gate-read.sh 의 종료 코드(2 입력 오류, 4 로그인 401, 5 429, 7 /health 가 200 이 아님 등). 자체 시험 실패는 1.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
PY=${HEJO_PYTHON:-python3}

main() {
  local wait=60 base="http://127.0.0.1:${HEJO_PORT:-9119}" fwd=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --wait) [ $# -ge 2 ] || exit 2; wait=$2; shift 2 ;;
      --base-url) [ $# -ge 2 ] || exit 2; base=$2; shift 2 ;;
      --username|--password-file|--provider) [ $# -ge 2 ] || exit 2; fwd+=("$1" "$2"); shift 2 ;;
      *) echo "사용법: health.sh [--wait 초] [--base-url URL] [--username 이름] [--password-file 파일] | --self-test" >&2; exit 2 ;;
    esac
  done
  local i=0 status=""
  until status=$(curl -fsS --noproxy '*' --max-time 3 "$base/api/status" 2>/dev/null); do
    i=$((i + 1))
    [ "$i" -le "$wait" ] || { echo "오류: 웹앱이 $wait 초 안에 응답하지 않았다(/api/status)" >&2; exit 6; }
    sleep 1
  done
  local ar
  ar=$(printf '%s' "$status" | "$PY" -I -c 'import json,sys; d=json.load(sys.stdin); print("status: version=%s auth_required=%s overall=%s" % (d.get("version"), d.get("auth_required"), d.get("overall"))); print("true" if d.get("auth_required") is True else "false")')
  echo "$ar" | sed -n 1p
  if [ "$(echo "$ar" | sed -n 2p)" != true ]; then
    echo "오류: 게이트(비밀번호 로그인)가 꺼진 Hermes다. HEJO는 비밀번호 로그인만 지원한다: bash scripts/hermes/gate.sh enable --credentials-file <파일>" >&2
    exit 3
  fi
  local out rc=0
  out=$(bash "$HERE/gate-read.sh" --base-url "$base" ${fwd[@]+"${fwd[@]}"} /health) || rc=$?
  [ "$rc" -eq 0 ] || { echo "오류: 플러그인 /health 를 읽지 못했다(gate-read 종료 $rc)" >&2; exit "$rc"; }
  printf '%s' "$out" | "$PY" -I -c '
import json, sys
d = json.load(sys.stdin)
print("health: plugin=%s version=%s contract=%s schema=%s" % (d.get("plugin"), d.get("version"), d.get("contract_version"), d.get("schema_version")))
h = d.get("hermes")
if not isinstance(h, dict):
    print("hermes: 알 수 없음(이 플러그인은 호환 확인을 알리지 않는다)")
    sys.exit(0)
print("hermes: status=%s version=%s missing=%s" % (h.get("status"), h.get("version"), ", ".join(h.get("missing") or []) or "-"))
sys.exit(9 if h.get("status") == "incompatible" else 0)
'
}

self_test() {
  local T FAILS=0 PORT SRV_PID="" OUT RC
  T=$(mktemp -d "${TMPDIR:-/tmp}/hejo-health-test.XXXXXX"); T=$(cd "$T" && pwd -P)
  HT=$T  # trap 은 함수가 끝난 뒤에도 돌므로 전역 이름으로 둔다
  trap 'st_stop; rm -rf "${HT:-}"' EXIT
  mkdir -p "$T/home" "$T/tt"
  printf 'pw-%s\n' "$("$PY" -I -c 'import secrets; print(secrets.token_hex(8))')" > "$T/pw"; chmod 600 "$T/pw"
  pass() { echo "통과: $1"; }
  fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }
  st_stop() { if [ -n "${SRV_PID:-}" ]; then kill "$SRV_PID" 2>/dev/null || true; wait "$SRV_PID" 2>/dev/null || true; SRV_PID=""; fi; }
  st_start() {
    st_stop
    PORT=$("$PY" -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
    "$PY" -I -B "$HERE/fake_hermes_server.py" --port "$PORT" --home "$T/home" --writelog "$T/writelog" --scenario "$1" \
      --gate-user tester --gate-password-file "$T/pw" --cookie-out "$T/issued" >/dev/null 2>&1 &
    SRV_PID=$!
    local i=0
    until curl -fsS --noproxy '*' --max-time 1 -o /dev/null "http://127.0.0.1:$PORT/api/status" 2>/dev/null; do
      i=$((i + 1)); [ "$i" -le 50 ] || { fail "시험 서버가 뜨지 않았다($1)"; return 1; }; sleep 0.1
    done
  }
  run() { set +e; OUT=$(TMPDIR="$T/tt" bash "$HERE/health.sh" --wait 2 --base-url "http://127.0.0.1:$PORT" "$@" 2>&1 < /dev/null); RC=$?; set -e; }

  st_start gatemode
  run --username tester --password-file "$T/pw"
  [ "$RC" -eq 0 ] && pass "게이트 모드: 로그인 뒤 /health 읽기 종료 0" || fail "게이트 모드 종료 $RC"
  echo "$OUT" | grep -q '^health: plugin=hejo_app version=fake contract=1 schema=4$' && pass "스키마 4 출력" || fail "스키마 표시 불일치"
  echo "$OUT" | grep -q '^hermes: status=ok version=1.0.2 missing=-$' && pass "hermes.status 출력(ok, v1.0.2)" || fail "hermes 줄 없음"
  echo "$OUT" | grep -q 'auth_required=True' && pass "/api/status 요약 출력" || fail "status 요약 없음"
  if grep -qF "$(head -n 1 "$T/pw")" <<<"$OUT" || { [ -s "$T/issued" ] && grep -qF "$(head -n 1 "$T/issued")" <<<"$OUT"; }; then fail "출력에 비밀번호나 쿠키 값이 있다"; else pass "출력에 비밀번호·쿠키 값 없음"; fi
  st_start gatemode-incompatible
  run --username tester --password-file "$T/pw"
  [ "$RC" -eq 9 ] && echo "$OUT" | grep -q '^hermes: status=incompatible version=None missing=method:session.mutate$' && pass "호환 실패: 종료 9와 빠진 항목" || fail "호환 실패 종료 $RC"
  st_start gatemode-off
  run --username tester --password-file "$T/pw"
  [ "$RC" -eq 3 ] && echo "$OUT" | grep -q '비밀번호 로그인만 지원' && pass "게이트 꺼짐: 종료 3과 안내(로그인 시도 없음)" || fail "게이트 꺼짐 종료 $RC"
  st_stop
  run --username tester --password-file "$T/pw"
  [ "$RC" -eq 6 ] && pass "서버 없음: 종료 6" || fail "서버 없음 종료 $RC"
  [ -z "$(ls -A "$T/tt")" ] && pass "쿠키 임시 폴더 잔여 0" || fail "임시 폴더가 남았다"
  ! grep -n 'X-Hermes-Session-Token\|__HERMES_SESSION_TOKEN__' "$HERE/health.sh" "$HERE/lib.sh" | grep -v 'grep -n' >/dev/null && pass "루프백 토큰 경로 없음(health.sh·lib.sh)" || fail "루프백 토큰 경로가 남았다"
  if [ "$FAILS" -eq 0 ]; then echo "health self-test 통과"; return 0; fi
  echo "health self-test 실패 ${FAILS}건" >&2; return 1
}

if [ "${1:-}" = "--self-test" ]; then self_test; exit $?; fi
main "$@"
