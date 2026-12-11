#!/usr/bin/env bash
# e2e-settings.sh --real 과 measure-steer.sh --real 의 가드·복원·분류 로직을 가짜 서버(fake_hermes_server.py)로 시험한다.
#   bash scripts/hermes/test-real-mode-guards.sh
# 가짜 서버는 127.0.0.1 임시 포트에서만 돌고, HERMES_HOME·TMPDIR 도 임시 폴더다. 실제 호스트·실제 ~/.hermes·모델은 쓰지 않는다.
# customer-channel.sh 의 쓰기 명령(enable·disable)이 '실제 호스트 홈'을 무조건 거부하는지도 시험한다(HOME 을 임시 폴더로 바꿔 그 안의 .hermes 를 실제 홈으로 본다).
# 종료 코드: 0 전부 통과, 1 실패.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
export PYTHONDONTWRITEBYTECODE=1
TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-realguards.XXXXXX")
SERVER_PID=
stop_server() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; SERVER_PID=; fi
}
trap 'stop_server; rm -rf "$TMP"' EXIT

FAILS=0
pass() { echo "통과: $1"; }
fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }
ok_if() { # ok_if <설명> <명령...>
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi
}

PORT=
start_server() { # start_server <시나리오> [busy-mode]
  stop_server
  rm -rf "$TMP/home" "$TMP/tmpdir"; mkdir -p "$TMP/home/profiles/hejo-test-1" "$TMP/home/profiles/other" "$TMP/tmpdir"
  printf 'plugins:\n  enabled:\n    - hejo_app\n' > "$TMP/home/config.yaml"
  printf 'model: x\n' > "$TMP/home/profiles/other/config.yaml"
  printf 'model: y\n' > "$TMP/home/profiles/hejo-test-1/config.yaml"
  [ "$1" != no-profile-dir ] || rm -rf "$TMP/home/profiles/hejo-test-1"
  PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
  : > "$TMP/writes.log"; rm -f "$TMP/state.json"
  python3 -I "$HERE/fake_hermes_server.py" --port "$PORT" --home "$TMP/home" --scenario "$1" --state-out "$TMP/state.json" \
    --writelog "$TMP/writes.log" --busy-mode "${2:-interrupt}" >/dev/null 2>&1 &
  SERVER_PID=$!
  local i=0
  until curl -fsS --max-time 1 "http://127.0.0.1:$PORT/api/status" >/dev/null 2>&1; do
    i=$((i + 1)); [ "$i" -lt 50 ] || { echo "가짜 서버 기동 실패" >&2; exit 1; }; sleep 0.1
  done
}

pyj() { python3 -I -c "import json; d=json.load(open('$TMP/state.json')); $1"; }
writes() { wc -l < "$TMP/writes.log" | tr -d ' '; }

e2e() { # e2e [인자...] : OUT, RC
  OUT=$(TMPDIR="$TMP/tmpdir" HERMES_HOME="$TMP/home" HEJO_PORT="$PORT" bash "$HERE/e2e-settings.sh" --real "$@" 2>&1); RC=$?
}
steer() { # steer [env...] : OUT, RC
  OUT=$(env HERMES_HOME="$TMP/home" HEJO_PORT="$PORT" HEJO_STEER_GRACE_SECONDS=0.5 HEJO_STEER_MIN_LIVE_SECONDS=0.3 HEJO_STEER_LIVE_TIMEOUT=3 "$@" bash "$HERE/measure-steer.sh" --real 2>&1); RC=$?
}

echo "== e2e-settings.sh --real (가짜 서버) =="
# 정상: 모든 쓰기가 hejo-test-1 에만 가고, 끝나면 원래 값으로 돌아오며, 다른 프로필·전역 파일은 그대로.
start_server ok; e2e
[ "$RC" -eq 0 ] && pass "ok: 종료 코드 0" || { fail "ok: 종료 코드 $RC"; echo "$OUT" | tail -5 >&2; }
echo "$OUT" | grep -q '가드 통과' && pass "ok: 가드 통과 출력" || fail "ok: 가드 출력 없음"
[ "$(grep -vc 'hejo-test-1' "$TMP/writes.log")" -eq 0 ] && [ "$(writes)" -gt 5 ] && pass "ok: 쓰기 $(writes)건이 모두 hejo-test-1 경로" || fail "ok: hejo-test-1 밖 쓰기 또는 쓰기 없음"
ok_if "ok: 서버 설정이 원래 값으로 복원됨" pyj "assert d['cfg']==d['orig']"
echo "$OUT" | grep -q '다른 프로필 #1 sha256 앞 12자리 .*: 일치' && echo "$OUT" | grep -q '전역 설정 sha256 앞 12자리 .*: 일치' && pass "ok: 해시 일치 로그(앞 12자리만)" || fail "ok: 해시 로그"
if echo "$OUT" | grep -Eq 'faketoken|fake-model|fakeprov|/tmp/|/var/|hejo-test-other'; then fail "ok: 로그에 토큰·값·경로가 있다"; else pass "ok: 로그에 토큰·모델 값·경로 없음"; fi
[ -z "$(ls "$TMP/tmpdir")" ] && pass "ok: 원래 값 임시 파일이 정리됨" || fail "ok: 임시 파일 남음"
ok_if "ok: 서버가 본 쓰기에 model 쓰기 없음(모델 경로 미사용)" pyj "assert d['cfg']['model']==d['orig']['model']"

# 가드: hejo-test-1 이 없으면 아무것도 쓰지 않는다.
start_server no-target; e2e
[ "$RC" -eq 4 ] && [ "$(writes)" -eq 0 ] && pass "no-target: 종료 코드 4, 쓰기 0건" || fail "no-target: rc=$RC writes=$(writes)"
start_server no-profile-dir; e2e
[ "$RC" -eq 4 ] && [ "$(writes)" -eq 0 ] && pass "no-profile-dir: 종료 코드 4, 쓰기 0건" || fail "no-profile-dir: rc=$RC writes=$(writes)"
start_server gate; e2e
[ "$RC" -eq 4 ] && [ "$(writes)" -eq 0 ] && pass "gate: 게이트 모드면 종료 코드 4, 쓰기 0건" || fail "gate: rc=$RC writes=$(writes)"
# 토큰을 못 읽으면(서버 없음) 4
stop_server; PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'); e2e
[ "$RC" -eq 4 ] && pass "웹앱 없음: 종료 코드 4" || fail "웹앱 없음: rc=$RC"

# 다른 프로필 설정 파일이 바뀌면 실패(종료 코드 1)하되 복원은 한다.
start_server leak; e2e
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q '불일치' && pass "leak: 다른 프로필 파일 변경을 불일치로 잡아 종료 코드 1" || fail "leak: rc=$RC"
ok_if "leak: 그래도 설정은 원래 값으로 복원됨" pyj "assert d['cfg']==d['orig']"

# 복원이 안 되면 5, 원래 값 파일을 남긴다(권한 600).
start_server norestore; e2e
[ "$RC" -eq 5 ] && pass "norestore: 복원 실패는 종료 코드 5" || fail "norestore: rc=$RC"
f=$(ls "$TMP/tmpdir"/hejo-e2e-settings.* 2>/dev/null | head -n 1)
if [ -n "$f" ] && [ "$(stat -f '%Lp' "$f")" = 600 ]; then pass "norestore: 원래 값 파일이 권한 600 으로 남음"; else fail "norestore: 원래 값 파일/권한"; fi
echo "$OUT" | grep -q '복원하지 못한 원래 값 파일이 남아 있다' && pass "norestore: 남은 파일 안내(이름만)" || fail "norestore: 안내 없음"

# 추론 null 을 받지 않는 플러그인: 추론은 쓰지 않고 건너뛴다(원래 값 그대로).
start_server no-null; e2e
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q '건너뜀: 추론 변경' && pass "no-null: 추론 쓰기 건너뛰고 통과" || fail "no-null: rc=$RC"
ok_if "no-null: 추론 원래 값 유지" pyj "assert d['cfg']['reasoning'] is None and d['cfg']==d['orig']"

# 중간에 종료 신호(Python 쪽)가 오면 복원한 뒤 끝난다.
start_server slow-toolset
( TMPDIR="$TMP/tmpdir" HERMES_HOME="$TMP/home" HEJO_PORT="$PORT" bash "$HERE/e2e-settings.sh" --real > "$TMP/sig.out" 2>&1; echo $? > "$TMP/sig.rc" ) &
SIG_BG=$!
i=0; until grep -q 'toolsets' "$TMP/writes.log" 2>/dev/null; do i=$((i + 1)); [ "$i" -lt 100 ] || break; sleep 0.1; done
pkill -TERM -f "e2e_settings.py run --base http://127.0.0.1:$PORT" 2>/dev/null || true
wait "$SIG_BG" 2>/dev/null
SRC=$(cat "$TMP/sig.rc" 2>/dev/null || echo 99)
[ "$SRC" -ne 0 ] && pass "신호 중단: 종료 코드 $SRC (비-0)" || fail "신호 중단: 종료 코드 0"
sleep 3.5   # 서버가 느린 요청을 마칠 시간
ok_if "신호 중단: 서버 설정이 원래 값으로 복원됨" pyj "assert d['cfg']==d['orig']"
[ -z "$(ls "$TMP/tmpdir" 2>/dev/null)" ] && pass "신호 중단: 복원 뒤 임시 파일 정리됨" || fail "신호 중단: 임시 파일 남음"

echo "== measure-steer.sh --real (가짜 서버) =="
export HEJO_UNUSED=1
OUT=$(HERMES_HOME="$TMP/home" HEJO_PORT=1 bash "$HERE/measure-steer.sh" 2>&1); RC=$?
[ "$RC" -eq 2 ] && pass "--real 없음: 종료 코드 2, 아무것도 하지 않음" || fail "--real 없음: rc=$RC"

assert_common() { # <이름>: 공통 단정
  local n=$1
  if echo "$OUT" | grep -Eq 'faketoken|천천히|추가 부탁|HJ[0-9A-F]{4}|/tmp/|/var/'; then fail "$n: 출력에 본문·토큰·경로가 있다"; else pass "$n: 출력에 본문·마커·토큰·경로 없음"; fi
  [ "$(echo "$OUT" | grep -c '^busy_input_mode: ')" -eq 1 ] && pass "$n: busy_input_mode 한 줄(값 하나)" || fail "$n: busy_input_mode 줄 수"
  [ "$(echo "$OUT" | grep -c '^결과: ')" -eq 1 ] && [ "$(echo "$OUT" | grep -c '^근거: ')" -eq 1 ] && pass "$n: 결과·근거 한 줄씩" || fail "$n: 결과·근거 줄 수"
  ok_if "$n: 시험 주제를 보관함" pyj "assert d['archived']==['topic1']"
  ok_if "$n: 모델 호출은 최대 2턴(queue, steer 순)" pyj "m=[p['mode'] for p in d['posts']]; assert m in (['queue','steer'],['queue'])"
  ok_if "$n: 수신자는 hejo-test-1 하나" pyj "assert all(p['to']==['hejo-test-1'] for p in d['posts'])"
  ok_if "$n: 설정은 읽기만(쓰기 없음)" pyj "assert d['cfg']==d['orig']"
  [ "$(grep -cE 'agents|config|toolsets|skills' "$TMP/writes.log")" -eq 0 ] && pass "$n: 직원 설정 쓰기 호출 없음" || fail "$n: 직원 설정 쓰기가 있다"
}

for pair in "steer-steered:.steers:steer" "steer-interrupted:.interrupts:interrupt" "steer-queued-separate:.unknown:queue" "steer-queued-ignored:.unknown:interrupt" "steer-early-finish:.unknown:interrupt"; do
  sc=${pair%%:*}; rest=${pair#*:}; want=${rest%%:*}; busy=${rest#*:}
  start_server "$sc" "$busy"; steer
  [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "^결과: $want\$" && pass "$sc: 결과 $want" || { fail "$sc: rc=$RC 기대 $want"; echo "$OUT" | grep '^결과\|^근거\|^중단' >&2; }
  echo "$OUT" | grep -q "^busy_input_mode: $busy\$" && pass "$sc: busy_input_mode $busy 그대로 읽음" || fail "$sc: busy_input_mode 값"
  assert_common "$sc"
done
echo "$OUT" | grep -q 'B 는 보내지 않는다' && ok_if "steer-early-finish: B 를 보내지 않음(모델 호출 1턴)" pyj "assert len(d['posts'])==1"
start_server steer-queued-separate queue; steer; echo "$OUT" | grep -q '^근거: 따로 이어짐(queued)' && pass "queued-separate: 근거에 따로 이어짐(queued)" || fail "queued-separate 근거"
start_server steer-interrupted interrupt; steer; echo "$OUT" | grep -q '^근거: A 답이 cancelled(interrupted)로 끊김' && pass "interrupted: 근거에 cancelled(interrupted)" || fail "interrupted 근거"
start_server steer-steered steer; steer; echo "$OUT" | grep -q '^근거: 하나의 답에 합쳐짐(steered)' && pass "steered: 근거에 합쳐짐(steered)" || fail "steered 근거"

# 가드: 대상이 속한 기존 프로젝트가 없으면 중단(프로젝트·주제·메시지를 만들지 않는다).
start_server steer-no-project; steer
[ "$RC" -eq 4 ] && echo "$OUT" | grep -q '^중단: .*기존 프로젝트가 없다' && [ "$(writes)" -eq 0 ] && pass "no-project: 종료 코드 4, 사유 출력, 쓰기·모델 호출 0건" || fail "no-project: rc=$RC writes=$(writes)"
# 가드: 게이트 모드면 중단
start_server gate; steer
[ "$RC" -eq 4 ] && [ "$(writes)" -eq 0 ] && pass "gate: 종료 코드 4, 쓰기 0건" || fail "gate(steer): rc=$RC writes=$(writes)"
# 중간 실패: A 가 시작되지 않으면 종료 코드 1이지만 시험 주제는 보관한다.
start_server steer-a-never-starts; steer
[ "$RC" -eq 1 ] && pass "a-never-starts: 종료 코드 1" || fail "a-never-starts: rc=$RC"
ok_if "a-never-starts: 그래도 시험 주제를 보관함, 모델 호출 1턴" pyj "assert d['archived']==['topic1'] and len(d['posts'])==1"
# busy_input_mode 값이 이상하면 Hermes 와 같이 실효 값 interrupt 하나만 출력한다(원래 문자열은 출력하지 않는다).
start_server steer-steered 'weird<value>'; steer
echo "$OUT" | grep -q '^busy_input_mode: interrupt$' && ! echo "$OUT" | grep -q 'weird' && pass "이상한 busy_input_mode 값은 실효 값 interrupt 로만 출력" || fail "busy_input_mode 정규화"

echo "== classify 표 =="
python3 -I - "$HERE" <<'PY' || FAILS=$((FAILS + 1))
import sys
sys.path.insert(0, sys.argv[1])
import measure_steer as m
R = lambda i, s, mk=False: {"id": i, "state": s, "has_marker": mk}
cases = [
    ("steers", dict(a_state="completed", a_reply_id="a", a_has_marker=True, b_merged=True, replies=[R("a", "completed", True)], busy_input_mode="steer"), ".steers"),
    ("steers+interrupt 모드", dict(a_state="completed", a_reply_id="a", a_has_marker=True, b_merged=True, replies=[R("a", "completed", True)], busy_input_mode="interrupt"), ".steers"),
    ("interrupts", dict(a_state="cancelled", a_reply_id="a", a_has_marker=False, b_merged=True, replies=[R("a", "cancelled"), R("b", "completed", True)], busy_input_mode="interrupt"), ".interrupts"),
    ("interrupts(새 답 없음)", dict(a_state="cancelled", a_reply_id="a", replies=[R("a", "cancelled")]), ".interrupts"),
    ("queued 별도 답", dict(a_state="completed", a_reply_id="a", b_merged=False, replies=[R("a", "completed"), R("b", "completed", True)]), ".unknown"),
    ("합쳐졌으나 반영 안 됨", dict(a_state="completed", a_reply_id="a", a_has_marker=False, b_merged=True, replies=[R("a", "completed")]), ".unknown"),
    ("붙지 않음", dict(a_state="completed", a_reply_id="a", b_merged=False, b_state_at_send="queued", replies=[R("a", "completed")]), ".unknown"),
    ("A 실패", dict(a_state="failed", a_reply_id="a", replies=[R("a", "failed")]), ".unknown"),
    ("A 없음", dict(a_state=None, a_reply_id=None, replies=[]), ".unknown"),
    ("A 먼저 끝남", dict(a_done_before_b=True, a_state="completed", a_reply_id="a", a_has_marker=True, b_merged=True, replies=[R("a", "completed", True)]), ".unknown"),
]
bad = 0
for name, facts, want in cases:
    got, why = m.classify(facts)
    ok = got == want and "\n" not in why and why
    print(("통과" if ok else "실패") + ": classify " + name + " -> " + got)
    bad += 0 if ok else 1
sys.exit(1 if bad else 0)
PY

echo "== customer-channel.sh enable·disable 실제 호스트 거부 =="
# 가짜 '실제 호스트': HOME=$TMP/cc/home, 실제 홈=$TMP/cc/home/.hermes. 아무 우회 옵션도 통하지 않고, 거부 뒤 파일·폴더 목록이 그대로여야 한다.
CC="$TMP/cc"; CCHOME="$CC/home"; CCREAL="$CCHOME/.hermes"; CCTMPHOME="$CC/temp-hermes"
mkdir -p "$CCREAL/owner" "$CCREAL/profiles/black-cow" "$CCTMPHOME/profiles/black-cow" "$CC/work"
printf 'customer_chat:\n  delivery: hejo\n' > "$CCREAL/owner/policy.yaml"
printf 'business:\n  name: Example\n' > "$CCREAL/owner/vault.yaml"
cc_list() { (cd "$CCREAL" && find . -type f -exec shasum -a 256 {} + | LC_ALL=C sort; find . | LC_ALL=C sort) | shasum -a 256; }
CC0=$(cc_list)
ccrun() { OUT=$(env -u HERMES_HOME HOME="$CCHOME" bash "$HERE/customer-channel.sh" "$@" 2>&1); RC=$?; }
ccrun enable --home "$CCREAL" --project p --folder "$CC/work"
[ "$RC" -eq 4 ] && pass "customer-channel enable: 실제 호스트 홈 → 종료 코드 4" || fail "customer-channel enable 실제 홈: rc=$RC"
ccrun disable --home "$CCREAL"
[ "$RC" -eq 4 ] && pass "customer-channel disable: 실제 호스트 홈 → 종료 코드 4" || fail "customer-channel disable 실제 홈: rc=$RC"
ccrun enable --home "$CCREAL/profiles/black-cow" --project p --folder "$CC/work"
[ "$RC" -eq 4 ] && pass "customer-channel enable: 실제 호스트 홈 안쪽 → 종료 코드 4" || fail "customer-channel 안쪽: rc=$RC"
ccrun enable --home "$CCHOME" --project p --folder "$CC/work"
[ "$RC" -eq 4 ] && pass "customer-channel enable: 실제 호스트 홈을 품은 윗 폴더 → 종료 코드 4" || fail "customer-channel 윗 폴더: rc=$RC"
ln -s "$CCREAL" "$CC/link"; ccrun enable --home "$CC/link" --project p --folder "$CC/work"
[ "$RC" -eq 4 ] && pass "customer-channel enable: 실제 홈을 가리키는 링크 → 종료 코드 4" || fail "customer-channel 링크: rc=$RC"
ccrun enable --project p --folder "$CC/work"
[ "$RC" -ne 0 ] && pass "customer-channel enable: --home 없음 → 거부" || fail "customer-channel --home 없이 통과"
ccrun enable --home "$CCREAL" --i-know-this-is-real --project p --folder "$CC/work"
[ "$RC" -ne 0 ] && pass "customer-channel enable: 우회 옵션 없음" || fail "customer-channel 우회 옵션이 통했다"
OUT=$(env HOME="$CCHOME" HERMES_HOME="$CCREAL" bash "$HERE/customer-channel.sh" enable --project p --folder "$CC/work" 2>&1); RC=$?
[ "$RC" -ne 0 ] && pass "customer-channel enable: 환경 변수 HERMES_HOME 으로는 쓰지 않음" || fail "customer-channel 환경 변수 홈으로 통과"
ccrun status --home "$CCREAL"
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q 'customer_chat.project): 없음' && pass "customer-channel status: 읽기 전용으로 동작" || fail "customer-channel status: rc=$RC"
[ "$(cc_list)" = "$CC0" ] && pass "customer-channel: 거부·status 뒤 가짜 실제 홈의 파일 해시·폴더 목록 불변" || fail "customer-channel: 가짜 실제 홈이 바뀌었다"
ccrun enable --home "$CCTMPHOME" --project p --folder "$CC/work"
[ "$RC" -eq 0 ] && pass "customer-channel enable: 임시 홈은 통과(대조)" || fail "customer-channel 임시 홈 enable: rc=$RC"
ccrun disable --home "$CCTMPHOME"
[ "$RC" -eq 0 ] && [ -z "$(find "$CCTMPHOME" -type f)" ] && pass "customer-channel disable: 임시 홈 복원(대조)" || fail "customer-channel 임시 홈 disable: rc=$RC"

echo "---"
if [ "$FAILS" -eq 0 ]; then echo "실제 호스트 모드 가드·분류 시험 통과"; exit 0; else echo "실제 호스트 모드 가드·분류 시험 실패: $FAILS 건" >&2; exit 1; fi
