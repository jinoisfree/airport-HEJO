#!/usr/bin/env bash
# 10단계(G): 흑우의 고객 채널 전환 상태를 읽고, 임시 홈에서만 켜고 끄는 운영 도구.
#   bash scripts/hermes/customer-channel.sh status [--home <HERMES_HOME>] [--profile <이름>]   읽기 전용(실제 호스트에서 쓰는 유일한 명령)
#   bash scripts/hermes/customer-channel.sh enable  --home <임시 HERMES_HOME> --project <이름> --folder <절대 경로> [--profile <이름>]
#   bash scripts/hermes/customer-channel.sh disable --home <임시 HERMES_HOME> [--profile <이름>]
#   bash scripts/hermes/customer-channel.sh --self-test                                         임시 홈의 가짜 설정·DB로 이 도구 자체를 시험
# 환경 변수: HERMES_HOME(status 기본 $HOME/.hermes), HEJO_CUSTOMER_PROFILE(기본 black-cow). enable·disable 은 환경 변수의 홈을 쓰지 않고 --home 을 요구한다.
# 키 위치(team-kit 소스로 확인, 둘 다 루트 홈 아래라 프로필별이 아니다):
#   $HERMES_HOME/owner/policy.yaml  customer_chat.delivery           (고객 세션 방식은 customer_chat)
#   $HERMES_HOME/owner/vault.yaml   customer_chat.project, customer_chat.folder
# 출력에는 값·고객 이름·경로·세션 id를 쓰지 않는다(예/아니오·있음/없음·숫자·sha256 앞 12자리만).
# enable·disable 은 실제 호스트 홈($HOME/.hermes 와 그 안팎)이면 우회 옵션 없이 무조건 거부한다. 실제 전환은 이 도구가 하지 않는다.
# 종료 코드: 0 성공, 1 단정 실패, 2 사용법·입력 오류, 4 가드 거부.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
export PYTHONDONTWRITEBYTECODE=1
need python3

OPS="$HERE/customer_channel_ops.py"
SELF="$HERE/customer-channel.sh"
usage() { echo "사용법: customer-channel.sh status|enable|disable|--self-test (자세한 것은 파일 머리말)" >&2; exit 2; }

self_test() {
  local FAKE_HOME H FAILS=0 OUT RC
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-cc-selftest.XXXXXX")
  TMP=$(cd "$TMP" && pwd -P)
  trap 'rm -rf "$TMP"' EXIT
  pass() { echo "통과: $1"; }
  fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }
  ok() { if [ "$1" = 0 ]; then pass "$2"; else fail "$2"; fi; }
  sha() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
  tree() { (cd "$1" && find . | LC_ALL=C sort); }
  # run <HOME 으로 쓸 폴더> <인자...> : OUT, RC. HOME 을 바꿔 '실제 호스트 홈' 판정을 시험한다(실제 ~/.hermes 는 열지 않는다).
  run() { local h=$1; shift; set +e; OUT=$(env -u HERMES_HOME HOME="$h" bash "$SELF" "$@" 2>&1); RC=$?; set -e; }

  FAKE_HOME="$TMP/fakehome"; mkdir -p "$FAKE_HOME"   # 이 시험에서 '실제 호스트 홈'은 $FAKE_HOME/.hermes
  H="$TMP/hermes"
  mkdir -p "$H/profiles/black-cow" "$H/owner"
  local PROJ="VALUE-PROJ-9f3a" FOLDER="$TMP/work/VALUE-FOLDER-77c1"
  mkdir -p "$TMP/work"
  cat > "$H/owner/policy.yaml" <<'EOF'
# 소유자 정책(가짜)
time_policy:
  morning: "08:30"   # 아침 보고
delivery:
  platform: slack
customer_chat:
  note: keep-me
  delivery: hejo   # 기존 방식
EOF
  cat > "$H/owner/vault.yaml" <<'EOF'
business:
  name: Example Shop
slack:
  owner_user_id: U0EXAMPLE
EOF
  chmod 640 "$H/owner/policy.yaml"
  python3 -I - "$H/profiles/black-cow/state.db" <<'EOF'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT, started_at REAL NOT NULL, title TEXT)")
rows = [("instagram_aaa", "instagram", None), ("instagram_bbb", "instagram", None), ("instagram_bbb_tip", "instagram", "instagram_bbb"),
        ("naver_talk_ccc", "naver_talk", None), ("slack_ddd", "slack", None), ("cli_eee", "cli", None)]
for i, (sid, src, parent) in enumerate(rows):
    db.execute("INSERT INTO sessions VALUES (?,?,?,?,?)", (sid, src, parent, float(i), "TITLE-SECRET-2b8d"))
db.commit(); db.close()
EOF
  local P0 P1 V0 T0
  P0=$(sha "$H/owner/policy.yaml"); V0=$(sha "$H/owner/vault.yaml"); T0=$(tree "$H")

  echo "== status =="
  run "$FAKE_HOME" status --home "$H"
  ok "$RC" "status: 종료 코드 0"
  echo "$OUT" | grep -q '전환(customer_chat.delivery 고객 세션 사용): 아니오' && pass "status: 전환 아니오(값이 hejo)" || fail "status: 전환 줄"
  echo "$OUT" | grep -q 'customer_chat.project): 없음' && echo "$OUT" | grep -q 'customer_chat.folder): 없음' && pass "status: 소유자 키 없음" || fail "status: 소유자 키 줄"
  echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 4' && echo "$OUT" | grep -q '그중 뿌리 세션(압축 이어짐 제외): 3' \
    && echo "$OUT" | grep -q '  instagram: 3' && echo "$OUT" | grep -q '  naver_talk: 1' && pass "status: 고객 세션 수(전체 4·뿌리 3, 다른 source 제외)" || fail "status: 세션 수 줄"
  if echo "$OUT" | grep -qE 'VALUE-|TITLE-SECRET|Example Shop|U0EXAMPLE|keep-me|hejo|instagram_|naver_talk_c|'"$TMP"; then fail "status: 출력에 값·경로·세션 id가 있다"; else pass "status: 출력에 값·이름·경로·세션 id 없음"; fi
  [ "$(sha "$H/owner/policy.yaml")" = "$P0" ] && [ "$(sha "$H/owner/vault.yaml")" = "$V0" ] && [ "$(tree "$H")" = "$T0" ] && pass "status: 파일 해시·폴더 목록 불변(새 파일 없음)" || fail "status: 파일이 바뀌었다"
  # 환경 변수로 홈·프로필 지정
  set +e; OUT=$(env HERMES_HOME="$H" HEJO_CUSTOMER_PROFILE=black-cow bash "$SELF" status 2>&1); RC=$?; set -e
  [ "$RC" = 0 ] && echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 4' && pass "status: HERMES_HOME·HEJO_CUSTOMER_PROFILE 환경 변수" || fail "status: 환경 변수 지정"
  # 키 없음·파일 없음·프로필 DB 없음
  mkdir -p "$TMP/empty/profiles/black-cow"
  run "$FAKE_HOME" status --home "$TMP/empty"
  [ "$RC" = 0 ] && echo "$OUT" | grep -q '(customer_chat.delivery 고객 세션 사용): 키 없음' && echo "$OUT" | grep -q 'customer_chat.project): 없음' \
    && echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 0 (state.db 없음)' && pass "status: 파일·state.db 없음 → 키 없음·없음·0" || fail "status: 빈 홈"
  [ -z "$(find "$TMP/empty" -type f)" ] && pass "status: 빈 홈에 아무것도 만들지 않음" || fail "status: 빈 홈에 파일이 생겼다"
  # WAL 모드 DB(-wal/-shm 없음, 쓰기 가능한 폴더)도 새 파일 없이 읽는다
  mkdir -p "$TMP/walhome/profiles/black-cow"
  python3 -I - "$TMP/walhome/profiles/black-cow/state.db" <<'EOF'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1]); db.execute("PRAGMA journal_mode=WAL")
db.execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT, started_at REAL NOT NULL)")
for i in range(3):
    db.execute("INSERT INTO sessions VALUES (?,?,?,?)", (f"s{i}", "instagram", None, float(i)))
db.commit(); db.close()
EOF
  rm -f "$TMP/walhome/profiles/black-cow/state.db-wal" "$TMP/walhome/profiles/black-cow/state.db-shm"
  local W0; W0=$(tree "$TMP/walhome")
  run "$FAKE_HOME" status --home "$TMP/walhome"
  [ "$RC" = 0 ] && echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 3' && [ "$(tree "$TMP/walhome")" = "$W0" ] \
    && pass "status: WAL 모드 DB(-wal/-shm 없음)를 immutable 읽기로 읽고 -wal/-shm 을 만들지 않음" || fail "status: WAL 읽기 폴백"
  # 손상된 DB는 '읽기 실패'로 센다(종료 코드는 0, 값 없음)
  mkdir -p "$TMP/badhome/profiles/black-cow"; printf 'not a database' > "$TMP/badhome/profiles/black-cow/state.db"
  run "$FAKE_HOME" status --home "$TMP/badhome"
  [ "$RC" = 0 ] && echo "$OUT" | grep -q '고객 세션 수(instagram·naver_talk): 읽기 실패' && pass "status: 손상 DB는 읽기 실패로 표시" || fail "status: 손상 DB"

  echo "== 실제 호스트 거부 =="
  local REAL="$FAKE_HOME/.hermes"
  mkdir -p "$REAL/owner" "$REAL/profiles/black-cow"
  printf 'customer_chat:\n  delivery: hejo\n' > "$REAL/owner/policy.yaml"
  local R0 R1; R0=$(sha "$REAL/owner/policy.yaml"); R1=$(tree "$REAL")
  run "$FAKE_HOME" enable --home "$REAL" --project "$PROJ" --folder "$FOLDER"
  [ "$RC" = 4 ] && pass "enable: 실제 호스트 홈 거부(종료 코드 4)" || fail "enable: 실제 홈을 거부하지 않았다(코드 $RC)"
  run "$FAKE_HOME" disable --home "$REAL"
  [ "$RC" = 4 ] && pass "disable: 실제 호스트 홈 거부(종료 코드 4)" || fail "disable: 실제 홈을 거부하지 않았다(코드 $RC)"
  run "$FAKE_HOME" enable --home "$REAL/profiles/black-cow" --project "$PROJ" --folder "$FOLDER"
  [ "$RC" = 4 ] && pass "enable: 실제 호스트 홈 안쪽 폴더 거부" || fail "enable: 실제 홈 안쪽을 거부하지 않았다(코드 $RC)"
  run "$FAKE_HOME" enable --home "$FAKE_HOME" --project "$PROJ" --folder "$FOLDER"
  [ "$RC" = 4 ] && pass "enable: 실제 호스트 홈을 품은 윗 폴더 거부" || fail "enable: 윗 폴더를 거부하지 않았다(코드 $RC)"
  ln -s "$REAL" "$TMP/link-to-real"
  run "$FAKE_HOME" enable --home "$TMP/link-to-real" --project "$PROJ" --folder "$FOLDER"
  [ "$RC" = 4 ] && pass "enable: 실제 홈을 가리키는 심볼릭 링크 거부" || fail "enable: 링크를 거부하지 않았다(코드 $RC)"
  run "$FAKE_HOME" enable --project "$PROJ" --folder "$FOLDER"
  [ "$RC" != 0 ] && pass "enable: --home 없으면 거부(코드 $RC)" || fail "enable: --home 없이 통과"
  run "$FAKE_HOME" disable
  [ "$RC" != 0 ] && pass "disable: --home 없으면 거부(코드 $RC)" || fail "disable: --home 없이 통과"
  run "$FAKE_HOME" enable --home "$REAL" --i-know-this-is-real --project "$PROJ" --folder "$FOLDER"
  [ "$RC" != 0 ] && pass "enable: 우회 옵션은 없다(알 수 없는 옵션 거부)" || fail "enable: 우회 옵션이 통했다"
  set +e; OUT=$(env HOME="$FAKE_HOME" HERMES_HOME="$REAL" bash "$SELF" enable --project "$PROJ" --folder "$FOLDER" 2>&1); RC=$?; set -e
  [ "$RC" != 0 ] && pass "enable: 환경 변수 HERMES_HOME 만으로는 쓰지 않는다" || fail "enable: 환경 변수 홈으로 통과"
  [ "$(sha "$REAL/owner/policy.yaml")" = "$R0" ] && [ "$(tree "$REAL")" = "$R1" ] && pass "거부한 뒤 '실제 홈' 파일·목록 불변" || fail "거부했는데 '실제 홈'이 바뀌었다"
  if echo "$OUT" | grep -qF "$TMP"; then fail "거부 출력에 경로가 있다"; else pass "거부 출력에 경로 없음"; fi

  echo "== enable → status → disable 왕복 =="
  run "$FAKE_HOME" enable --home "$H" --project "$PROJ" --folder "$FOLDER"
  ok "$RC" "enable: 임시 홈에서 성공"
  if echo "$OUT" | grep -qE 'VALUE-|'"$TMP"; then fail "enable: 출력에 값·경로가 있다"; else pass "enable: 출력에 값·경로 없음"; fi
  echo "$OUT" | grep -q '다시 읽기 단정 통과' && pass "enable: 다시 읽기 단정 통과 출력" || fail "enable: 단정 출력 없음"
  local BK="$H/.customer-channel-backup"
  [ "$(stat -f %Lp "$BK/policy.bak")" = 600 ] && [ "$(stat -f %Lp "$BK/vault.bak")" = 600 ] && [ "$(stat -f %Lp "$BK/manifest.json")" = 600 ] && [ "$(stat -f %Lp "$BK")" = 700 ] \
    && pass "enable: 백업 권한(폴더 700·파일 600)" || fail "enable: 백업 권한"
  [ "$(sha "$BK/policy.bak")" = "$P0" ] && [ "$(sha "$BK/vault.bak")" = "$V0" ] && pass "enable: 백업이 원본과 같다" || fail "enable: 백업 내용"
  grep -q '^  note: keep-me' "$H/owner/policy.yaml" && grep -q '^delivery:' "$H/owner/policy.yaml" && grep -q 'morning: "08:30"   # 아침 보고' "$H/owner/policy.yaml" \
    && grep -q '^business:' "$H/owner/vault.yaml" && pass "enable: 다른 키·주석은 그대로" || fail "enable: 다른 줄이 바뀌었다"
  [ "$(stat -f %Lp "$H/owner/policy.yaml")" = 640 ] && pass "enable: 원래 파일 권한 유지" || fail "enable: 파일 권한이 바뀌었다"
  grep -Eq '^  delivery: "?customer_chat"?( +#.*)?$' "$H/owner/policy.yaml" \
    && pass "enable: 새 고객 세션 경로 저장" || fail "enable: 고객 세션 경로"
  run "$FAKE_HOME" enable --home "$H" --project "$PROJ" --folder "$FOLDER"
  [ "$RC" = 2 ] && pass "enable: 백업이 있으면 두 번째 enable 거부" || fail "enable: 두 번 켜졌다(코드 $RC)"
  run "$FAKE_HOME" status --home "$H"
  echo "$OUT" | grep -q '전환(customer_chat.delivery 고객 세션 사용): 예' && echo "$OUT" | grep -q 'customer_chat.project): 있음' && echo "$OUT" | grep -q 'customer_chat.folder): 있음' \
    && pass "status(켠 뒤): 예·있음·있음" || fail "status(켠 뒤)"
  if echo "$OUT" | grep -qE 'VALUE-|'"$TMP"; then fail "status(켠 뒤): 출력에 값·경로가 있다"; else pass "status(켠 뒤): 출력에 값·경로 없음"; fi
  run "$FAKE_HOME" disable --home "$H"
  ok "$RC" "disable: 성공"
  [ "$(sha "$H/owner/policy.yaml")" = "$P0" ] && [ "$(sha "$H/owner/vault.yaml")" = "$V0" ] && pass "disable: 복원한 두 파일의 sha256이 원본과 같다" || fail "disable: 복원 해시 불일치"
  [ ! -e "$BK" ] && [ "$(tree "$H")" = "$T0" ] && pass "disable: 백업 폴더 정리, 폴더 목록이 처음과 같다" || fail "disable: 정리·목록"
  echo "$OUT" | grep -q "sha256 앞 12자리 ${P0:0:12}" && pass "disable: 해시 앞 12자리만 출력" || fail "disable: 해시 출력"
  run "$FAKE_HOME" disable --home "$H"
  [ "$RC" = 2 ] && pass "disable: 백업이 없으면 거부" || fail "disable: 백업 없이 통과(코드 $RC)"

  echo "== 원래 없던 설정 파일·JSON 파일 =="
  mkdir -p "$TMP/fresh/profiles/black-cow"
  run "$FAKE_HOME" enable --home "$TMP/fresh" --project "$PROJ" --folder "$FOLDER"
  ok "$RC" "enable: 설정 파일이 없던 홈에서 성공"
  run "$FAKE_HOME" status --home "$TMP/fresh"
  echo "$OUT" | grep -q ': 예' && pass "status: 새로 만든 설정을 읽음" || fail "status: 새 설정"
  run "$FAKE_HOME" disable --home "$TMP/fresh"
  [ "$RC" = 0 ] && [ -z "$(find "$TMP/fresh" -type f)" ] && [ ! -e "$TMP/fresh/owner" ] && pass "disable: 원래 없던 파일·owner 폴더가 다시 없다" || fail "disable: 원래 없던 파일이 남았다"
  mkdir -p "$TMP/json/profiles/black-cow" "$TMP/json/owner"
  printf '{"delivery": {"platform": "slack"}}\n' > "$TMP/json/owner/policy.yaml"
  local J0; J0=$(sha "$TMP/json/owner/policy.yaml")
  run "$FAKE_HOME" enable --home "$TMP/json" --project "$PROJ" --folder "$FOLDER"
  ok "$RC" "enable: JSON 모양 정책 파일(team-kit 은 JSON 먼저 읽는다)"
  python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["customer_chat"]["delivery"]=="customer_chat" and d["delivery"]["platform"]=="slack"' "$TMP/json/owner/policy.yaml" \
    && pass "enable: JSON 이 JSON 으로 남고 다른 키 보존" || fail "enable: JSON 결과"
  run "$FAKE_HOME" disable --home "$TMP/json"
  [ "$(sha "$TMP/json/owner/policy.yaml")" = "$J0" ] && pass "disable: JSON 파일 해시 복원" || fail "disable: JSON 복원"
  mkdir -p "$TMP/odd/profiles/black-cow" "$TMP/odd/owner"
  printf 'customer_chat: {delivery: hejo}\n' > "$TMP/odd/owner/policy.yaml"
  local O0; O0=$(sha "$TMP/odd/owner/policy.yaml")
  run "$FAKE_HOME" enable --home "$TMP/odd" --project "$PROJ" --folder "$FOLDER"
  [ "$RC" = 2 ] && [ "$(sha "$TMP/odd/owner/policy.yaml")" = "$O0" ] && [ ! -e "$TMP/odd/.customer-channel-backup" ] && pass "enable: 고칠 수 없는 모양은 쓰지 않고 거부" || fail "enable: 낯선 모양 처리(코드 $RC)"
  run "$FAKE_HOME" enable --home "$H" --project "$PROJ" --folder "$H/inside"
  [ "$RC" = 2 ] && pass "enable: Hermes 홈 안 폴더 거부(team-kit 규칙)" || fail "enable: 홈 안 폴더 통과(코드 $RC)"
  run "$FAKE_HOME" enable --home "$H" --project "$PROJ" --folder "relative/dir"
  [ "$RC" = 2 ] && pass "enable: 상대 경로 폴더 거부" || fail "enable: 상대 경로 통과(코드 $RC)"
  [ "$(sha "$H/owner/policy.yaml")" = "$P0" ] && [ "$(tree "$H")" = "$T0" ] && pass "거부한 입력은 아무것도 쓰지 않음" || fail "거부한 입력이 썼다"

  if [ "$FAILS" -eq 0 ]; then echo "customer-channel --self-test 통과"; return 0; fi
  echo "customer-channel --self-test 실패: $FAILS 건" >&2; return 1
}

CMD=${1:-}
[ -n "$CMD" ] || usage
shift || true
case "$CMD" in
  --self-test) [ $# -eq 0 ] || usage; self_test; exit $? ;;
  status|enable|disable) ;;
  -h|--help) sed -n '2,15p' "${BASH_SOURCE[0]}"; exit 0 ;;
  *) usage ;;
esac

ARG_HOME=; ARG_PROFILE=; ARG_PROJECT=; ARG_FOLDER=; HAVE_PROJECT=0; HAVE_FOLDER=0
while [ $# -gt 0 ]; do
  case "$1" in
    --home) ARG_HOME=${2:?--home 에 폴더가 필요하다}; shift ;;
    --profile) ARG_PROFILE=${2:?--profile 에 이름이 필요하다}; shift ;;
    --project) ARG_PROJECT=${2-}; HAVE_PROJECT=1; [ $# -ge 2 ] || usage; shift ;;
    --folder) ARG_FOLDER=${2-}; HAVE_FOLDER=1; [ $# -ge 2 ] || usage; shift ;;
    *) usage ;;
  esac
  shift
done
PROFILE=${ARG_PROFILE:-${HEJO_CUSTOMER_PROFILE:-black-cow}}

case "$CMD" in
  status)
    [ "$HAVE_PROJECT$HAVE_FOLDER" = 00 ] || usage
    exec python3 -I "$OPS" status --home "${ARG_HOME:-$HERMES_HOME}" --profile "$PROFILE"
    ;;
  enable)
    [ "$HAVE_PROJECT$HAVE_FOLDER" = 11 ] || { echo "enable 에는 --project <이름> --folder <절대 경로> 가 필요하다" >&2; exit 2; }
    exec python3 -I "$OPS" enable --home "$ARG_HOME" --profile "$PROFILE" --project "$ARG_PROJECT" --folder "$ARG_FOLDER"
    ;;
  disable)
    [ "$HAVE_PROJECT$HAVE_FOLDER" = 00 ] || usage
    exec python3 -I "$OPS" disable --home "$ARG_HOME" --profile "$PROFILE"
    ;;
esac
