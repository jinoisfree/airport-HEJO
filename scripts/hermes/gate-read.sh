#!/usr/bin/env bash
# 게이트 모드(auth_required 참)에서 쓰는 읽기 전용 운영 도구. 비밀번호로 로그인한 뒤 허용된 GET 하나만 읽어 JSON을 출력한다.
#
#   bash scripts/hermes/gate-read.sh [--base-url http://127.0.0.1:9119] [--username <이름>] [--provider <방식>]
#                                    [--password-file <권한 600 파일>] [--method GET] <경로>
#   bash scripts/hermes/gate-read.sh --self-test     로컬 시험 서버(fake_hermes_server.py, 127.0.0.1 임시 포트)로 이 도구를 시험
#
# 허용 경로(GET 만): /api/status, 플러그인 /health, /projects[?limit&before|after], /projects/<id>(고객 채널 상태는 응답의 customer_channel),
#   /summary[?utc_offset_minutes]. 플러그인 경로는 /api/plugins/hejo_app/… 전체로 적어도 된다. 그 밖의 경로·메서드는
#   요청을 하나도 보내기 전에 거절한다(종료 2).
# 비밀번호: --password-file(권한 600, 내 소유, 일반 파일, 첫 줄) 또는 터미널 숨김 입력으로만 받는다. 명령 인자·환경 변수로는 받지 않는다.
# 쿠키: 권한 700 임시 폴더 안에만 두고 끝날 때(trap) 폴더째 지운다. 비밀번호·쿠키 값·해시는 어떤 출력에도 쓰지 않는다.
# 대상은 루프백(127.0.0.1·localhost)만. 실패해도 다시 시도하지 않는다. 로그아웃 요청은 보내지 않는다(쿠키를 지우는 것으로 끝낸다).
# 종료 코드: 0 성공, 2 사용법·허용 목록 거절·비밀번호 입력 오류, 3 게이트 꺼짐, 4 로그인 401, 5 로그인 429,
#            6 연결 실패·예상 밖 응답, 7 대상 GET 이 200 이 아님, 8 로그인 뒤에도 세션 거부. 자체 시험 실패는 1.
# bash 3.2(macOS 기본)에서 돈다.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SELF="$HERE/gate-read.sh"
CORE="$HERE/gate_read.py"
PY=${HEJO_PYTHON:-python3}

err() { echo "오류: $*" >&2; }
usage() {
  echo "사용법: gate-read.sh [--base-url URL] [--username 이름] [--provider 방식] [--password-file 파일] [--method GET] <경로> | --self-test" >&2
  exit 2
}
file_mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
file_owner() { stat -f %u "$1" 2>/dev/null || stat -c %u "$1"; }

main() {
  local base="http://127.0.0.1:${HEJO_PORT:-9119}" user="" provider="" pwfile="" method=GET path="" have_path=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --password|--password=*|-p)
        err "비밀번호는 명령 인자로 받지 않는다(--password-file 또는 숨김 입력). 받은 값은 쓰지 않았다"; exit 2 ;;
      --base-url) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
      --username) [ $# -ge 2 ] || usage; user=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; provider=$2; shift 2 ;;
      --password-file) [ $# -ge 2 ] || usage; pwfile=$2; shift 2 ;;
      --method) [ $# -ge 2 ] || usage; method=$2; shift 2 ;;
      --) shift; [ $# -eq 1 ] || usage; path=$1; have_path=1; shift ;;
      -*) err "알 수 없는 인자다(값은 출력하지 않는다)"; usage ;;
      *) [ "$have_path" -eq 0 ] || usage; path=$1; have_path=1; shift ;;
    esac
  done
  [ "$have_path" -eq 1 ] || usage

  # 1. 허용 목록 판정(네트워크 없음). 거절이면 여기서 끝나고 요청은 하나도 가지 않는다.
  "$PY" -I -B "$CORE" check --method "$method" --path "$path" --base-url "$base" >/dev/null

  # 2. 비밀번호 출처 확인(값은 읽지 않는다).
  if [ -n "$pwfile" ]; then
    [ ! -L "$pwfile" ] || { err "비밀번호 파일이 심볼릭 링크다. 일반 파일만 받는다"; exit 2; }
    [ -f "$pwfile" ] || { err "비밀번호 파일이 없거나 일반 파일이 아니다"; exit 2; }
    [ "$(file_mode "$pwfile")" = 600 ] || { err "비밀번호 파일 권한이 600이 아니다(chmod 600 <파일>). 읽지 않았다"; exit 2; }
    [ "$(file_owner "$pwfile")" = "$(id -u)" ] || { err "비밀번호 파일의 소유자가 현재 사용자가 아니다. 읽지 않았다"; exit 2; }
  elif [ ! -t 0 ]; then
    err "비밀번호는 --password-file(권한 600) 또는 터미널 숨김 입력으로만 받는다(표준 입력이 터미널이 아님)"; exit 2
  fi
  if [ -z "$user" ]; then
    [ -t 0 ] || { err "--username 이 필요하다"; exit 2; }
    printf '사용자 이름: ' >&2
    IFS= read -r user || true
    [ -n "$user" ] || { err "사용자 이름이 비어 있다"; exit 2; }
  fi

  # 3. 쿠키 임시 폴더(권한 700). 끝나면 어떤 경로로 끝나든 지운다.
  local ck
  ck=$(umask 077 && mktemp -d "${TMPDIR:-/tmp}/hejo-gate-read.XXXXXX") || { err "임시 폴더를 만들지 못했다"; exit 6; }
  chmod 700 "$ck"
  CK_DIR=$ck
  trap 'rm -rf "$CK_DIR"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  local rc=0 args
  args=(read --method "$method" --path "$path" --base-url "$base" --cookie-dir "$ck" --username "$user")
  [ -z "$provider" ] || args+=(--provider "$provider")
  if [ -n "$pwfile" ]; then
    "$PY" -I -B "$CORE" "${args[@]}" < "$pwfile" || rc=$?
  else
    local pw=""
    printf '비밀번호(입력은 화면에 보이지 않는다): ' >&2
    IFS= read -r -s pw || true
    printf '\n' >&2
    [ -n "$pw" ] || { err "비밀번호가 비어 있다"; exit 2; }
    printf '%s\n' "$pw" | "$PY" -I -B "$CORE" "${args[@]}" || rc=$?
    pw=
  fi
  exit "$rc"
}

# ---------------------------------------------------------------------------
# --self-test: Hermes 대시보드를 띄우지 않는다. 실제 ~/.hermes·실제 서버에 접속하지 않는다.
# ---------------------------------------------------------------------------
self_test() {
  local T FAILS=0 PORT SRV_PID="" OUT ERR RC N0 N1 PW USERN=tester
  T=$(mktemp -d "${TMPDIR:-/tmp}/hejo-gate-read-test.XXXXXX")
  T=$(cd "$T" && pwd -P)
  ST_T=$T
  trap 'st_stop; rm -rf "$ST_T"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  mkdir -p "$T/tt" "$T/home"
  : > "$T/all-out"

  pass() { echo "통과: $1"; }
  fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }
  check() { if [ "$1" = 0 ]; then pass "$2"; else fail "$2"; fi; }
  reqs() { if [ -f "$T/req" ]; then wc -l < "$T/req" | tr -d ' '; else echo 0; fi; }
  logins() { if [ -f "$T/req" ]; then grep -c '^POST /auth/password-login$' "$T/req" || true; else echo 0; fi; }
  tmp_clean() { [ -z "$(ls -A "$T/tt")" ]; }

  st_start() {  # 시나리오
    st_stop
    PORT=$("$PY" -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
    : > "$T/req"
    "$PY" -I -B "$HERE/fake_hermes_server.py" --port "$PORT" --home "$T/home" --writelog "$T/writelog" \
      --scenario "$1" --gate-user "$USERN" --gate-password-file "$T/pw" --reqlog "$T/req" --cookie-out "$T/issued" \
      >/dev/null 2>&1 &
    SRV_PID=$!
    local i=0
    until curl -fsS --noproxy '*' --max-time 1 -o /dev/null "http://127.0.0.1:$PORT/api/status" 2>/dev/null; do
      i=$((i + 1))
      [ "$i" -le 50 ] || { fail "시험 서버가 뜨지 않았다($1)"; return 1; }
      sleep 0.1
    done
    : > "$T/req"   # 준비 확인 요청은 세지 않는다
  }
  st_stop() {
    if [ -n "${SRV_PID:-}" ]; then kill "$SRV_PID" 2>/dev/null || true; wait "$SRV_PID" 2>/dev/null || true; SRV_PID=""; fi
  }
  # run <인자...> : 도구를 TMPDIR=$T/tt 로 돌린다. 표준 입력은 터미널이 아니다. OUT/ERR/RC
  run() {
    set +e
    TMPDIR="$T/tt" bash "$SELF" --base-url "http://127.0.0.1:$PORT" "$@" > "$T/o" 2> "$T/e" < /dev/null
    RC=$?
    set -e
    OUT=$(cat "$T/o"); ERR=$(cat "$T/e")
    cat "$T/o" "$T/e" >> "$T/all-out"
  }

  PW="pwSELFTEST$("$PY" -I -c 'import secrets; print(secrets.token_hex(12))')"
  (umask 077; printf '%s\n' "$PW" > "$T/pw")
  chmod 600 "$T/pw"
  (umask 077; printf 'wrong-%s\n' "$PW" > "$T/pw-wrong")
  chmod 600 "$T/pw-wrong"

  # --- 게이트 켜짐: 허용 GET 성공
  st_start gatemode
  run --username "$USERN" --password-file "$T/pw" /health
  check "$([ "$RC" = 0 ] && printf '%s' "$OUT" | "$PY" -I -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get("contract_version")=="1" else 1)' && echo 0 || echo 1)" \
    "로그인 뒤 GET /health 성공(종료 $RC, contract_version 1)"
  check "$(printf 'GET /api/status\nGET /api/auth/providers\nPOST /auth/password-login\nGET /api/plugins/hejo_app/health\n' | cmp -s - "$T/req" && echo 0 || echo 1)" \
    "서버가 받은 요청은 status·providers·로그인 1회·대상 GET 뿐"
  check "$(tmp_clean && echo 0 || echo 1)" "끝난 뒤 쿠키 임시 폴더가 없음"
  local p
  for p in /projects '/projects?limit=10' '/summary?utc_offset_minutes=540' \
           /api/status /api/plugins/hejo_app/summary; do
    run --username "$USERN" --password-file "$T/pw" "$p"
    check "$([ "$RC" = 0 ] && [ -n "$OUT" ] && tmp_clean && echo 0 || echo 1)" "허용 GET $p 성공(종료 $RC), 임시 폴더 없음"
  done
  run --username "$USERN" --password-file "$T/pw" /projects/proj_example_1
  check "$([ "$RC" = 0 ] && tmp_clean && printf '%s' "$OUT" | "$PY" -I -c 'import json,sys; d=json.load(sys.stdin); c=d.get("customer_channel"); sys.exit(0 if d.get("id")=="proj_example_1" and isinstance(c,dict) and c.get("profile") and c.get("connected_at") else 1)' && echo 0 || echo 1)" \
    "허용 GET /projects/<id> 성공(종료 $RC), 응답에 customer_channel 있음, 임시 폴더 없음"
  N0=$(reqs)
  run --username "$USERN" --password-file "$T/pw" /projects/proj_example_1/customer-channel
  local rcc=$RC ecc=$ERR
  run --username "$USERN" --password-file "$T/pw" /api/plugins/hejo_app/projects/proj_example_1/customer-channel
  check "$([ "$rcc" = 2 ] && [ "$RC" = 2 ] && printf '%s' "$ecc" | grep -q '허용 목록 밖의 경로다' && [ "$N0" = "$(reqs)" ] && tmp_clean && echo 0 || echo 1)" \
    "GET /projects/<id>/customer-channel 은 허용 목록 밖으로 거절(종료 $rcc, $RC), 서버 요청 0건"
  run --username "$USERN" --password-file "$T/pw" /projects/proj_missing
  check "$([ "$RC" = 7 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'HTTP 404 (project_not_found)' && echo 0 || echo 1)" \
    "대상 GET 404 는 종료 7과 오류 코드만(종료 $RC)"

  # --- 허용 목록 밖 경로·메서드: 서버에 요청이 가지 않는다
  N0=$(reqs)
  local bad=""
  for p in /projects/proj_example_1/customer-channel /projects/proj_example_1/members /projects/proj_example_1/topics \
           /api/config /api/auth/me /api/plugins/hejo_app/events /auth/password-login /projects/../health \
           '/summary?x=1' '/projects?limit=1&limit=2' '/projects?before=a&after=b' 'health' '/health#x' '/api/status/' \
           '/projects/%2e%2e/customer-channel'; do
    run --username "$USERN" --password-file "$T/pw" "$p"
    [ "$RC" = 2 ] || bad="$bad $p(rc=$RC)"
  done
  for m in POST PUT DELETE PATCH get; do
    run --username "$USERN" --password-file "$T/pw" --method "$m" /health
    [ "$RC" = 2 ] || bad="$bad $m(rc=$RC)"
  done
  N1=$(reqs)
  check "$([ -z "$bad" ] && [ "$N0" = "$N1" ] && tmp_clean && echo 0 || echo 1)" \
    "허용 목록 밖 경로 15개·메서드 5개 거절(종료 2), 서버 요청 0건(전 $N0, 후 $N1)${bad:+, 어긋남:$bad}"
  run --base-url http://example.com:80 --username "$USERN" --password-file "$T/pw" /health
  check "$([ "$RC" = 2 ] && [ "$N1" = "$(reqs)" ] && echo 0 || echo 1)" "루프백이 아닌 대상 거절(종료 $RC)"

  # --- 비밀번호 입력 규칙
  N0=$(reqs)
  chmod 644 "$T/pw"
  run --username "$USERN" --password-file "$T/pw" /health
  local r644=$RC e644=$ERR
  chmod 640 "$T/pw"
  run --username "$USERN" --password-file "$T/pw" /health
  local r640=$RC
  chmod 600 "$T/pw"
  ln -s "$T/pw" "$T/pw-link"
  run --username "$USERN" --password-file "$T/pw-link" /health
  local rlink=$RC
  run --username "$USERN" --password-file "$T/nope" /health
  local rnone=$RC
  run --username "$USERN" /health
  local rnotty=$RC
  run --username "$USERN" --password "$PW" /health
  local rarg=$RC
  run --username "$USERN" "--password=$PW" /health
  local rarg2=$RC
  check "$([ "$r644" = 2 ] && [ "$r640" = 2 ] && printf '%s' "$e644" | grep -q '권한이 600이 아니다' && echo 0 || echo 1)" \
    "권한 644·640 비밀번호 파일 거절(종료 $r644, $r640)"
  check "$([ "$rlink" = 2 ] && [ "$rnone" = 2 ] && [ "$rnotty" = 2 ] && echo 0 || echo 1)" \
    "심볼릭 링크·없는 파일·터미널 아닌 입력 거절(종료 $rlink, $rnone, $rnotty)"
  check "$([ "$rarg" = 2 ] && [ "$rarg2" = 2 ] && echo 0 || echo 1)" "명령 인자의 비밀번호 거절(종료 $rarg, $rarg2)"
  check "$([ "$N0" = "$(reqs)" ] && tmp_clean && echo 0 || echo 1)" "비밀번호 입력 거절 때 서버 요청 0건, 임시 폴더 없음"

  # --- 401: 틀린 비밀번호, 다시 시도하지 않음
  N0=$(logins)
  run --username "$USERN" --password-file "$T/pw-wrong" /health
  check "$([ "$RC" = 4 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q '로그인 실패(HTTP 401)' && [ "$(logins)" = $((N0 + 1)) ] && tmp_clean && echo 0 || echo 1)" \
    "로그인 401: 종료 $RC, 구별 메시지, 로그인 요청 1회(재시도 없음)"
  run --username nobody --password-file "$T/pw" /health
  check "$([ "$RC" = 4 ] && echo 0 || echo 1)" "다른 사용자 이름도 401(종료 $RC)"
  local c
  c=$(curl -s --noproxy '*' -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$PORT/api/plugins/hejo_app/health" || true)
  check "$([ "$c" = 401 ] && echo 0 || echo 1)" "쿠키 없는 플러그인 GET 은 시험 서버에서 401(HTTP $c)"
  st_stop

  # --- 429
  st_start gatemode-429
  run --username "$USERN" --password-file "$T/pw" /health
  check "$([ "$RC" = 5 ] && printf '%s' "$ERR" | grep -q '로그인 횟수 제한(HTTP 429)' && [ "$(logins)" = 1 ] && ! grep -q 'hejo_app' "$T/req" && tmp_clean && echo 0 || echo 1)" \
    "로그인 429: 종료 $RC, 구별 메시지, 로그인 요청 1회, 대상 GET 없음"
  st_stop

  # --- 게이트 꺼짐
  st_start gatemode-off
  run --username "$USERN" --password-file "$T/pw" /health
  check "$([ "$RC" = 3 ] && printf '%s' "$ERR" | grep -q '게이트가 꺼져 있다' && [ "$(logins)" = 0 ] && [ "$(reqs)" = 1 ] && tmp_clean && echo 0 || echo 1)" \
    "게이트 꺼짐: 종료 $RC, 구별 메시지, /api/status 1건 뒤 로그인하지 않음"
  st_stop

  # --- 서버가 없을 때(연결 실패)
  run --username "$USERN" --password-file "$T/pw" /health
  check "$([ "$RC" = 6 ] && tmp_clean && echo 0 || echo 1)" "연결 실패: 종료 $RC, 임시 폴더 없음"

  # --- 출력에 비밀번호·쿠키 값이 없음
  local leak=0 v
  grep -qF -- "$PW" "$T/all-out" && leak=1
  [ -s "$T/issued" ] || leak=2
  if [ -f "$T/issued" ]; then
    while IFS= read -r v; do
      [ -n "$v" ] && grep -qF -- "$v" "$T/all-out" && leak=1
    done < "$T/issued"
  fi
  check "$([ "$leak" = 0 ] && echo 0 || echo 1)" \
    "모든 실행의 표준 출력·오류에 비밀번호와 발급된 쿠키 값($(wc -l < "$T/issued" | tr -d ' ')개)이 없음"

  if [ "$FAILS" -eq 0 ]; then echo "gate-read self-test 통과"; return 0; fi
  echo "gate-read self-test 실패 ${FAILS}건" >&2
  return 1
}

case "${1:-}" in
  --self-test) [ $# -eq 1 ] || usage; self_test; exit $? ;;
  "") usage ;;
  *) main "$@" ;;
esac
