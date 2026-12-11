#!/usr/bin/env bash
# 10단계(G): 고객 채널 임시 Hermes E2E. 실제 호스트·실제 ~/.hermes 설정·state.db는 열지 않는다(라이브러리 소스 읽기만).
#   bash scripts/hermes/e2e-customer.sh
# 임시 HERMES_HOME·임시 HOME 에서 Hermes 파이썬으로 다음을 한다(모두 끝에 삭제):
#   1) customer-channel.sh enable(임시 홈)로 흑우 흉내 프로필의 소유자 설정을 켜고(status 로 값 없이 확인),
#   2) 실제 hermes_state.SessionDB + team-kit conduit_chat 으로 연결 전 고객 세션 3개(옛 카드)를 만들고, 연결(connected_at 기록) 뒤 새 세션 1개와
#      옛 세션 1개에 새 카드를 붙이고(행 시각·서버 시각은 시험이 통제),
#   3) 플러그인 런타임(build_runtime + 실제 HermesCustomerSessions)으로 발견·가져오기를 돌려 주제 2개·옛 카드 0개·새 카드 2개만 메시지·origin·세션 묶임·중복 없음·보관 후 되살림,
#      같은 값 재PUT 의 connected_at 불변, 끊고 다시 연결하면 갱신·끊긴 동안의 행 무시를 단정하고,
#   4) 버튼 글자를 실제 어댑터로 보내 가짜 Hermes 게이트웨이가 {뿌리 session id, profile} 로 resume·submit 받고 그 고객 세션의 사용자 턴으로 들어감을 단정한다.
# 라이브러리 위치(plugin/tests/test_stage10_real_library.py 와 같은 환경 변수, 저장소에 적지 않는다):
#   HEJO_HERMES_AGENT_DIR  기본 $HOME/.hermes/hermes-agent            (Hermes 소스 루트: hermes_state.py 가 있는 폴더)
#   HEJO_TEAMKIT_LIB       기본 $HOME/.hermes/plugin-store/team-kit/lib (hermes_team_services/ 가 있는 폴더)
# Hermes 파이썬: HEJO_HERMES_PYTHON, 없으면 $HEJO_HERMES_AGENT_DIR/venv/bin/python3, 없으면 hermes 실행 파일(HERMES_BIN)의 shebang·exec 인터프리터.
#   후보마다 hermes_state·conduit_chat·ruamel.yaml import 가 되는지 확인해 처음 통과한 것을 쓴다(없으면 사유와 함께 종료 코드 3, hermes 명령은 실행하지 않는다).
# 출력에는 고객 이름·글·경로·설정 값이 없다. 단정은 `통과:`/`실패:` 줄. 종료 코드: 0 통과, 1 단정 실패, 3 실행 불가(Hermes 파이썬·라이브러리 없음).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
export PYTHONDONTWRITEBYTECODE=1

AGENT_DIR=${HEJO_HERMES_AGENT_DIR:-$HOME/.hermes/hermes-agent}
TEAMKIT_LIB=${HEJO_TEAMKIT_LIB:-$HOME/.hermes/plugin-store/team-kit/lib}
REAL_HOME_DIR=$HOME   # 실제 HOME(라이브러리 위치 기본값 계산용). 아래부터 HOME 은 임시 폴더로 바꾼다.
[ -f "$AGENT_DIR/hermes_state.py" ] || { echo "실행 불가: Hermes 소스 루트에 hermes_state.py 가 없다(HEJO_HERMES_AGENT_DIR)" >&2; exit 3; }
[ -f "$TEAMKIT_LIB/hermes_team_services/conduit_chat.py" ] || { echo "실행 불가: team-kit lib 에 conduit_chat.py 가 없다(HEJO_TEAMKIT_LIB)" >&2; exit 3; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-e2e-customer.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
case "$TMP" in "$REAL_HOME_DIR/.hermes"|"$REAL_HOME_DIR/.hermes"/*) echo "거부: 임시 폴더가 실제 HERMES_HOME 안이다" >&2; exit 4 ;; esac
T_HOME="$TMP/home"            # 임시 HOME(작업 폴더·플러그인 기본 폴더는 여기 아래)
T_HERMES="$TMP/hermes"        # 임시 HERMES_HOME
WORK="$T_HOME/flowave-e2e"    # 프로젝트·고객 채널 작업 폴더
PROFILE=black-cow
PROJECT=flowave-e2e
mkdir -p "$T_HOME" "$WORK" "$T_HERMES/profiles/$PROFILE" "$T_HERMES/owner"

# Hermes 파이썬 찾기. 후보를 임시 홈 환경에서 import 시험한다(읽기만, 바이트코드 없음).
probe() {
  HOME="$T_HOME" HERMES_HOME="$T_HERMES" PYTHONDONTWRITEBYTECODE=1 "$1" -I -c '
import sys
sys.dont_write_bytecode = True
sys.path[:0] = [sys.argv[1], sys.argv[2]]
import hermes_state, hermes_cli.profiles, hermes_schedule.policy, ruamel.yaml
import hermes_team_services.conduit_chat
' "$AGENT_DIR" "$TEAMKIT_LIB" >/dev/null 2>&1
}
candidates() {
  [ -z "${HEJO_HERMES_PYTHON:-}" ] || echo "$HEJO_HERMES_PYTHON"
  echo "$AGENT_DIR/venv/bin/python3"
  if [ -f "$HERMES_BIN" ]; then
    # 실행 파일 첫 줄이 shebang(절대 경로 인터프리터)이면 그것, 아니면 `exec <절대 경로>` 줄의 인터프리터
    local first; first=$(head -n 1 "$HERMES_BIN" 2>/dev/null || true)
    case "$first" in "#!"/*) set -- $first; case "${1#\#!}" in */env) ;; /bin/sh|/bin/bash) ;; *) echo "${1#\#!}" ;; esac ;; esac
    sed -n 's/^exec \(\/[^ ]*python[^ ]*\) .*/\1/p' "$HERMES_BIN" 2>/dev/null | head -n 1 || true
  fi
}
PY=
TRIED=0
while IFS= read -r cand; do
  [ -n "$cand" ] && [ -x "$cand" ] || continue
  TRIED=$((TRIED + 1))
  if probe "$cand"; then PY=$cand; break; fi
done <<EOT
$(candidates)
EOT
if [ -z "$PY" ]; then
  echo "실행 불가: hermes_state·conduit_chat·ruamel.yaml 을 import 할 수 있는 Hermes 파이썬을 찾지 못했다(시험한 후보 ${TRIED}개)." >&2
  echo "  HEJO_HERMES_PYTHON 으로 그 파이썬을 지정하거나, HEJO_HERMES_AGENT_DIR·HEJO_TEAMKIT_LIB 를 확인한다." >&2
  exit 3
fi
echo "Hermes 파이썬 확인(후보 ${TRIED}개 중 import 통과), 임시 홈 준비"

FAILS=0
pass() { echo "통과: $1"; }
fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }
sha() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
cc() { env -u HERMES_HOME HOME="$T_HOME" bash "$HERE/customer-channel.sh" "$@"; }

# 흑우 흉내: 소유자 설정(정책·금고) 시작 모양. 아직 전환 전(delivery 는 기존 방식).
cat > "$T_HERMES/owner/policy.yaml" <<'YAML'
delivery:
  platform: slack
customer_chat:
  delivery: hejo
YAML
cat > "$T_HERMES/owner/vault.yaml" <<'YAML'
business:
  name: Example Shop
YAML
P0=$(sha "$T_HERMES/owner/policy.yaml"); V0=$(sha "$T_HERMES/owner/vault.yaml")

OUT=$(cc status --home "$T_HERMES" --profile "$PROFILE" 2>&1) || true
if echo "$OUT" | grep -q '전환(customer_chat.delivery 가 conduit 인가): 아니오' && echo "$OUT" | grep -q 'customer_chat.project): 없음'; then pass "status(전환 전): 아니오·키 없음"; else fail "status(전환 전)"; fi
OUT=$(cc enable --home "$T_HERMES" --profile "$PROFILE" --project "$PROJECT" --folder "$WORK" 2>&1) && pass "customer-channel.sh enable(임시 홈)" || { fail "enable"; echo "$OUT" | tail -3 >&2; }
OUT=$(cc status --home "$T_HERMES" --profile "$PROFILE" 2>&1) || true
if echo "$OUT" | grep -q '전환(customer_chat.delivery 가 conduit 인가): 예' && echo "$OUT" | grep -q 'customer_chat.folder): 있음' && echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 0'; then
  pass "status(전환 뒤): 예·있음·고객 세션 0"
else fail "status(전환 뒤)"; fi

RC=0
HOME="$T_HOME" HERMES_HOME="$T_HERMES" PYTHONDONTWRITEBYTECODE=1 TMPDIR="$TMP" \
  "$PY" -I "$HERE/e2e_customer.py" --root "$T_HERMES" --work "$WORK" --repo "$HEJO_REPO_ROOT" \
  --agent-dir "$AGENT_DIR" --teamkit-lib "$TEAMKIT_LIB" --profile "$PROFILE" --project "$PROJECT" || RC=$?
[ "$RC" -eq 0 ] || fail "파이썬 쪽 E2E 종료 코드 $RC"

OUT=$(cc status --home "$T_HERMES" --profile "$PROFILE" 2>&1) || true
if echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 5' && echo "$OUT" | grep -q '그중 뿌리 세션(압축 이어짐 제외): 5'; then pass "status(실행 뒤): 고객 세션 5개(뿌리 5)"; else fail "status(실행 뒤) 세션 수"; fi
if echo "$OUT" | grep -qE 'VALUE|flowave|Example Shop|'"$TMP"; then fail "status 출력에 값·경로가 있다"; else pass "status 출력에 값·경로 없음"; fi
OUT=$(cc disable --home "$T_HERMES" --profile "$PROFILE" 2>&1) && pass "customer-channel.sh disable(임시 홈)" || fail "disable"
if [ "$(sha "$T_HERMES/owner/policy.yaml")" = "$P0" ] && [ "$(sha "$T_HERMES/owner/vault.yaml")" = "$V0" ]; then pass "disable 뒤 두 설정 파일 sha256이 처음과 같다"; else fail "disable 뒤 해시"; fi

rm -rf "$TMP"
if [ ! -e "$TMP" ]; then pass "임시 폴더 삭제 확인"; else fail "임시 폴더가 남았다"; fi
if [ "$FAILS" -eq 0 ]; then echo "e2e-customer 통과"; exit 0; fi
echo "e2e-customer 실패: $FAILS 건" >&2
exit 1
