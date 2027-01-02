#!/usr/bin/env bash
# 업데이트 전 Hermes 호환 검사기(계약 1.7절, REQ-HV15-06).
#
#   bash scripts/hermes/check-compat.sh --hermes-ref <정식 태그> [--static-only [--hermes-src <폴더>]] [--report <파일>] [--log-dir <폴더>]
#   (--log-dir: 끝날 때 게이트웨이·모델 등 진단 기록의 요약을 남긴다. 저장소 밖 폴더를 준다)
#
# 추가 검사는 한 번에 하나만 고른다. 공식 복제본의 격리 실행이라 --hermes-ref와 --report만 함께 쓸 수 있다.
#   --vault 는 격리 금고 시험만 실행한다.
#   --vault-rpc-only 는 제품 지원 추가 전에 같은 격리 조건으로 Gateway만 검증한다.
#   --agent-tools 는 기본 시험에 더해 직원 위임·코드 실행·훅을 검사한다.
#   --bridge-events 는 격리 직원에서 대행 도구 tool_call 호출의 게이트웨이 이벤트 순서만 관측한다.
#   --devroom-profile 은 공유 게이트웨이에서 개발팀장의 hejo_devroom 호출이 프로필 대조로 거절되는지 관측하고,
#     이어 같은 팀장으로 읽기(knowledge·material)와 기억·자동 기억 검토·세션 교체를 확인한다.
#   --learning 은 학습 동작을 관측한다. --learning-cost를 함께 주면 비용 실측도 돕는다.
#   --skills 는 격리 직원으로 스킬 장터 종단 시험(T7)을 돈다.
#   --follow-up [--plugin-src <HEJO 저장소>] 는 백그라운드 완료 뒤의 후속 답(F1~F10)만 검사한다. --plugin-src는 여기서만 쓴다.
#   --schedule 은 예약(플러그인의 HermesCron·Schedules, 앱이 쓰는 웹앱의 /api/cron)만 검사한다. 실제 예정 시각을 기다려 15분 넘게 걸린다.
#   --secret-rpc-only 는 시크릿 대화가 기대는 Hermes 동작(도구 제한·검색 제외·삭제)을 게이트웨이에 직접 물어 확인한다.
#   --secret 은 시크릿 대화를 HEJO의 REST 경로로 확인한다(시크릿 주제가 구현된 플러그인이 필요하다).
#
# 1. 후보 받기: 태그를 임시 폴더에 얕게 복제한다(--hermes-src면 그 폴더를 읽기만 한다. --static-only와만 함께 쓴다).
# 2. 정적 검사(check_compat.py static): 선언 파일(plugin/hejo_app/hermes_surface.json) 대 후보의 공개 API·OpenRPC·메서드 장부·소스.
# 3. 실제 시험(정적 통과 뒤, --static-only가 아닐 때): 후보를 임시 가상 환경에 설치하고 임시 HOME·HERMES_HOME에서 가짜 모델 서버와
#    공유 게이트웨이(임의 루프백 포트, 비밀번호 로그인)를 띄운 뒤, 옛 경로 세션 연속성 → 헤드 전달 → HEJO 시나리오 → 웹앱 →
#    plugins validate를 돈다.
# 4. 보고서: 항목마다 PASS/FAIL과 이유. 비밀·토큰·실제 경로는 쓰지 않는다. 하나라도 실패하면 종료 1, 사용법 오류는 2.
#
# 안전: 실제 ~/.hermes·키체인·launchctl·호스트 게이트웨이·포트 9119를 쓰지 않는다(gateway attach에 --start를 주지 않고
# 게이트웨이는 `gateway run --listen`으로 직접 띄운다). 외부 네트워크는 프록시를 닫힌 루프백 포트로 돌려 막고, Hermes 프로세스의
# 루프백 밖 연결을 lsof로 기록한다. 임시 폴더와 프로세스는 trap으로 지운다.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLUGIN="$ROOT/plugin"   # 검사할 HEJO 플러그인. 복사와 선언 파일은 모두 여기서 읽는다
REPO_URL="https://github.com/NousResearch/hermes-agent.git"
REF="" SRC="" STATIC_ONLY=0 REPORT="" LOGDIR="" PLUGIN_SRC=""
MODE=""   # 처음 고른 추가 검사의 이름
VAULT=0 AGENT_TOOLS=0 BRIDGE=0 DEVROOM=0 LEARNING=0 SKILLS=0 FOLLOW=0 SCHEDULE=0 SECRET=0 SECRET_RPC=0
LEARNING_COST=0
VAULT_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --hermes-ref|--hermes-src|--report|--log-dir|--plugin-src)
      [ -n "${2:-}" ] && [[ "$2" != --* ]] || { echo "$1 값이 필요합니다" >&2; exit 2; } ;;
  esac
  case "$1" in
    --hermes-ref) REF="${2:-}"; shift 2 ;;
    --vault) VAULT=1; MODE="${MODE:-$1}"; shift ;;
    --vault-rpc-only) VAULT=1; VAULT_ARGS=(--rpc-only); MODE="${MODE:-$1}"; shift ;;
    --agent-tools) AGENT_TOOLS=1; MODE="${MODE:-$1}"; shift ;;
    --bridge-events) BRIDGE=1; MODE="${MODE:-$1}"; shift ;;
    --devroom-profile) DEVROOM=1; MODE="${MODE:-$1}"; shift ;;
    --learning) LEARNING=1; MODE="${MODE:-$1}"; shift ;;
    --learning-cost) LEARNING_COST=1; shift ;;
    --skills) SKILLS=1; MODE="${MODE:-$1}"; shift ;;
    --follow-up) FOLLOW=1; MODE="${MODE:-$1}"; shift ;;
    --schedule) SCHEDULE=1; MODE="${MODE:-$1}"; shift ;;
    --secret) SECRET=1; MODE="${MODE:-$1}"; shift ;;
    --secret-rpc-only) SECRET_RPC=1; MODE="${MODE:-$1}"; shift ;;
    --plugin-src) PLUGIN_SRC="${2:-}"; shift 2 ;;
    --hermes-src) SRC="${2:-}"; shift 2 ;;
    --static-only) STATIC_ONLY=1; shift ;;
    --report) REPORT="${2:-}"; shift 2 ;;
    --log-dir) LOGDIR="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,/^# 4\. /p' "$0"; exit 0 ;;
    *) echo "알 수 없는 인자: $1" >&2; exit 2 ;;
  esac
done
[ -n "$REF" ] || [ -n "$SRC" ] || { echo "--hermes-ref 또는 --hermes-src가 필요합니다" >&2; exit 2; }
if [ "$LEARNING_COST" = 1 ] && [ "$LEARNING" != 1 ]; then
  echo "--learning-cost는 --learning과 함께 써야 합니다" >&2
  exit 2
fi

# 추가 검사는 가짜 모델의 각본과 임시 홈의 구성이 서로 달라 한 번에 하나만 돈다. 원문 기록을 남기지 않는 새 복제본에서만 돈다.
if [ -n "$MODE" ] && { [ $((VAULT + AGENT_TOOLS + BRIDGE + DEVROOM + LEARNING + SKILLS + FOLLOW + SCHEDULE + SECRET + SECRET_RPC)) -gt 1 ] ||
     [ -n "$SRC" ] || [ "$STATIC_ONLY" = 1 ] || [ -n "$LOGDIR" ]; }; then
  echo "$MODE 검사는 --hermes-src, --static-only, --log-dir나 다른 추가 검사와 함께 쓸 수 없습니다" >&2
  exit 2
fi
# 실제 시험은 후보 폴더에 설치하고 그 안의 hermes를 실행한다. 받은 폴더(설치본일 수 있다)는 읽기만 하는 정적 검사에만 쓴다.
if [ -n "$SRC" ] && [ "$STATIC_ONLY" != 1 ]; then
  echo "--hermes-src는 --static-only와만 함께 쓸 수 있습니다" >&2
  exit 2
fi
if [ -n "$PLUGIN_SRC" ]; then
  [ "$FOLLOW" = 1 ] || { echo "--plugin-src는 --follow-up과만 함께 쓸 수 있습니다" >&2; exit 2; }
  [ -f "$PLUGIN_SRC/plugin/hejo_app/hermes_surface.json" ] || { echo "--plugin-src에는 plugin/hejo_app이 든 HEJO 저장소 폴더를 줍니다" >&2; exit 2; }
  PLUGIN="$(cd "$PLUGIN_SRC/plugin" && pwd)"
fi
SURFACE="$PLUGIN/hejo_app/hermes_surface.json"
SECRET_ANY=$((SECRET + SECRET_RPC))   # 두 방식이 함께 쓰는 준비(가짜 모델 각본·검색·직원 구성)
T="$(mktemp -d /tmp/hcc.XXXXXX)" || exit 1
if [ "$DEVROOM" = 1 ] || [ "$SECRET_ANY" = 1 ]; then
  # macOS의 /tmp는 링크다. 제품의 프로필 확인(adapter.py _profile_at)은 푼 경로와 HERMES_HOME을 그대로 비교하므로 실제 경로를 쓴다.
  REAL_T="$(cd "$T" && pwd -P)" && [ -n "$REAL_T" ] || { rm -rf "$T"; exit 1; }
  T="$REAL_T"
fi
PIDS=()
cleanup() {
  for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill "$pid" 2>/dev/null; done
  # 안전망: 이 실행의 임시 폴더를 명령 줄에 가진 프로세스(게이트웨이가 띄운 자식 포함)만 끝낸다
  pkill -f "$T/" 2>/dev/null
  sleep 2
  for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null; done
  pkill -9 -f "$T/" 2>/dev/null
  if [ -n "$LOGDIR" ]; then
    # 후보가 출력한 경로와 자격 증명이 섞일 수 있으므로 원문 대신 고정 항목별 건수만 남긴다.
    if ! (mkdir -p "$LOGDIR" && {
      for f in "$T"/{clone.err,build.log,gateway.log,web.log,model.log,legacy.err,resume.err,validate.err,net.log} "$T/h/.hermes/logs/"{agent,errors}.log; do
        [ -f "$f" ] || continue
        LC_ALL=C awk -v name="${f##*/}" '
          /ERROR|Error|Traceback/ {errors++} /WARN/ {warnings++} /[Tt]imeout/ {timeouts++}
          END {printf "%s lines=%d errors=%d warnings=%d timeouts=%d\n", name, NR, errors, warnings, timeouts}
        ' "$f" || exit 1
      done
      cat "$OUT"
    } > "$LOGDIR/diagnostics.log") 2>/dev/null; then
      echo "진단 요약 저장 실패" >&2
    fi
  fi
  # 장터 검사 도구를 고칠 때만 쓰는 진단 사본(가짜 값만 있는 격리 실행의 기록). 평소에는 남기지 않는다.
  if [ "$SKILLS" = 1 ] && [ -n "${HEJO_SKILLS_DEBUG_DIR:-}" ] && mkdir -p "$HEJO_SKILLS_DEBUG_DIR" 2>/dev/null; then
    cp "$T"/{skills-debug.log,gateway.log,model.log,build.log,report.txt} "$T/public/requests.jsonl" "$HEJO_SKILLS_DEBUG_DIR/" 2>/dev/null
  fi
  rm -rf "$T"
}
trap cleanup EXIT INT TERM

OUT="$T/report.txt"
note() { printf '%s\n' "$*" | tee -a "$OUT" || exit 1; }
finish() {
  local code=$1
  local failed
  failed=$(awk '/^FAIL / {n++} END {print n+0}' "$OUT") || exit 1
  [ "$failed" -gt 0 ] && code=1
  note "RESULT $([ "$code" -eq 0 ] && echo PASS || echo FAIL) (실패 ${failed}개)"
  if [ -n "$REPORT" ] && ! cp "$OUT" "$REPORT" 2>/dev/null; then
    echo "보고서 저장 실패" >&2
    exit 1
  fi
  exit "$code"
}

# 검사 프로세스가 결과를 쓰기 전에 중단돼도 실패로 처리한다.
run_check() {
  local stage=$1 rc=0 rows='^(PASS|FAIL) '
  if [ "$stage" = learning ]; then rows='^((PASS|FAIL) learning M[1-6](: |$)|OBSERVED learning )'; fi
  if [ "$stage" = skills ]; then rows='^((PASS|FAIL) skills |OBSERVED skills )'; fi
  shift
  "$@" > "$T/items" 2>/dev/null || rc=$?
  if ! grep -E "$rows" "$T/items" >> "$OUT"; then
    note "FAIL $stage: 검사 결과 없음(종료 $rc)"
    return 1
  fi
  if grep -E "$rows" "$T/items" | grep '^FAIL '; then
    return 1
  fi
  if [ "$rc" -ne 0 ]; then
    note "FAIL $stage: 검사 중단(종료 $rc)"
    return 1
  fi
  if [ "$stage" = learning ]; then
    local probe count
    for probe in M1 M2 M3 M4 M5 M6; do
      count="$(grep -Ec "^PASS learning $probe(: |$)" "$T/items")"
      if [ "$count" -ne 1 ]; then
        note "FAIL $stage: $probe 결과 누락 또는 중복"
        return 1
      fi
    done
  fi
}

note "check-compat: static_only=$STATIC_ONLY"
CHECK_NAME="${MODE#--}"
if [ "${#VAULT_ARGS[@]}" -gt 0 ]; then CHECK_NAME=vault-rpc-only; fi
note "INFO 검사: ${CHECK_NAME:-base}"
if [ "$LEARNING_COST" = 1 ]; then note "INFO learning 비용 실측 포함"; fi
if [ -z "$SRC" ]; then
  if ! git clone --quiet --depth 1 --branch "$REF" "$REPO_URL" "$T/hermes" 2>"$T/clone.err"; then
    note "FAIL 후보 받기: git clone 실패"; finish 1
  fi
  SRC="$T/hermes"
fi
commit=""
if [ -e "$SRC/.git" ]; then
  commit="$(git -C "$SRC" rev-parse --verify HEAD 2>/dev/null || true)"
fi
if [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then
  note "PASS 후보 받기: $commit"
else
  note "INFO 후보 커밋 미확인"
fi

run_check "정적 검사" python3 -I "$ROOT/scripts/hermes/check_compat.py" static --hermes-src "$SRC" --surface "$SURFACE" ||
  { note "정적 검사 실패: 실제 시험을 건너뜁니다"; finish 1; }
[ "$STATIC_ONLY" -eq 1 ] && finish 0

# -- 실제 시험 ----------------------------------------------------------------------------------------------------
PY314="$(command -v python3.14 || true)"
[ -n "$PY314" ] || { note "FAIL 실제 시험 준비: python3.14가 없음(후보 Hermes는 3.14가 필요)"; finish 1; }
H="$T/h" HH="$T/h/.hermes"
mkdir -p "$HH" "$T/locks" "$T/tmp" "$H/work"
export UV_CACHE_DIR="${UV_CACHE_DIR:-$(uv cache dir 2>/dev/null || echo "$T/uvcache")}"
# 설치(의존성·도구 내려받기는 설치 단계의 네트워크다. Hermes 실행 중의 외부 호출은 아래에서 막는다)
if ! (cd "$SRC" && env HOME="$H" HERMES_HOME="$HH" "$PY314" -m pm.build_env --source . --out "$T/venv" >"$T/build.log" 2>&1); then
  note "FAIL 실제 시험 준비: 후보 가상 환경 설치 실패"; finish 1
fi
VPY="$T/venv/bin/python"   # 시험 도우미(씨앗·연속성)를 돌리는 후보 Hermes 파이썬
if [ "$VAULT" = 1 ] || [ "$BRIDGE" = 1 ] || [ "$LEARNING" = 1 ] || [ "$SECRET_ANY" = 1 ]; then
  TOOL=Vault
  [ "$SECRET_ANY" = 1 ] && TOOL=시크릿
  [ "$BRIDGE" = 1 ] && TOOL=Bridge
  [ "$LEARNING" = 1 ] && TOOL=learning
  HOME="$H" HERMES_HOME="$HH" uv pip install --python "$VPY" 'websockets>=14,<17' 'PyYAML>=6,<7' >>"$T/build.log" 2>&1 ||
    { note "FAIL $TOOL 검사 도구 설치"; finish 1; }
elif [ "$AGENT_TOOLS" = 1 ]; then
  HOME="$H" HERMES_HOME="$HH" uv pip install --python "$VPY" 'PyYAML>=6,<7' >>"$T/build.log" 2>&1 ||
    { note "FAIL 직원 도구 검사 의존성 설치"; finish 1; }
fi
# 문서화된 소스 설치(`source ./activate`, PM 개발 절차)로 설치본 실행 파일(<복제본>/.hermes/bin/hermes)과 의존 환경을 준비한다.
# 공개 hermes_command가 이 실행 파일을 돌려준다(플러그인이 gateway attach에 쓰는 argv).
if ! (cd "$SRC" && env -i PATH="/usr/bin:/bin:$(dirname "$PY314")" HOME="$H" HERMES_HOME="$HH" HERMES_RUNTIME_DIR="$HH/tools" \
      UV_CACHE_DIR="$UV_CACHE_DIR" bash -c 'source ./activate' >>"$T/build.log" 2>&1) || [ ! -x "$SRC/.hermes/bin/hermes" ]; then
  note "FAIL 실제 시험 준비: 소스 설치(activate) 실패"; finish 1
fi
HERMES_BIN="$SRC/.hermes/bin/hermes"
note "PASS 실제 시험 준비: 임시 가상 환경 설치"

# 비어 있는 임의 루프백 포트. 실제 서비스의 자리인 포트 9119가 나오면 다시 고른다.
free_port() {
  local port
  port="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
  if [ "$port" = 9119 ]; then free_port; else printf '%s' "$port"; fi   # 포트 9119 금지
}
MODEL_ARGS=(--port-file "$T/model.port" --log "$T/model.log")
if [ "$AGENT_TOOLS" = 1 ]; then MODEL_ARGS+=(--agent-tools); fi
if [ "$LEARNING" = 1 ]; then MODEL_ARGS+=(--learning); fi
if [ "$SKILLS" = 1 ]; then MODEL_ARGS+=(--skills); fi
if [ "$FOLLOW" = 1 ]; then mkdir -p "$T/signals"; MODEL_ARGS+=(--follow-up "$T/signals"); fi
if [ "$SCHEDULE" = 1 ]; then mkdir -p "$T/signals"; MODEL_ARGS+=(--schedule "$T/signals"); fi
if [ "$SECRET_ANY" = 1 ]; then MODEL_ARGS+=(--secret); fi
nohup python3 -I "$ROOT/scripts/hermes/fake_model_server.py" "${MODEL_ARGS[@]}" >/dev/null 2>&1 &
PIDS+=($!)
for _ in $(seq 1 50); do [ -s "$T/model.port" ] && break; sleep 0.1; done
MP="$(cat "$T/model.port" 2>/dev/null)"; GP="$(free_port)"
[ -n "$MP" ] && [ -n "$GP" ] && [ "$MP" != 9119 ] || { note "FAIL 실제 시험 준비: 임의 포트 할당 실패(포트 9119 금지)"; finish 1; }
CFGV="$(awk '/"_config_version": [0-9]+/ { sub(/^.*"_config_version": /, ""); print int($0); exit }' "$SRC/hermes_cli/config_defaults.py" 2>/dev/null)" &&
  [ -n "$CFGV" ] || { note "FAIL 실제 시험 준비: 설정 버전 조회 실패"; finish 1; }
PW="$(python3 -c 'import secrets;print(secrets.token_urlsafe(18))')"
printf '%s' "$PW" > "$T/pw"; chmod 600 "$T/pw"
MODEL_KEY=fake-model-key
if [ "$LEARNING" = 1 ]; then
  printf 'HEJO_FAKE_KEY=%s\n' "$MODEL_KEY" > "$HH/.env" || { note "FAIL 학습 환경 파일 준비"; finish 1; }
  MODEL_KEY='${HEJO_FAKE_KEY}'
fi
if [ "$SECRET_ANY" = 1 ]; then
  # 웹 검색과 X 검색이 직원에게 켜진 구성. 둘 다 가짜 모델 서버(루프백)를 가리킨다.
  printf '%s\n' "SEARXNG_URL=http://127.0.0.1:$MP" XAI_API_KEY=fake-xai-key "XAI_BASE_URL=http://127.0.0.1:$MP/v1" > "$HH/.env" ||
    { note "FAIL 시크릿 환경 파일 준비"; finish 1; }
fi
# 직접 첨부 모드와 별개로 전송 직전에도 모델의 이미지 지원 여부를 확인한다.
cat > "$HH/config.yaml" <<EOF
_config_version: $CFGV
agent:
  image_input_mode: native
model:
  provider: custom
  base_url: http://127.0.0.1:$MP/v1
  default: hejo-fake
  supports_vision: true
  api_key: $MODEL_KEY
  context_length: 65536
providers:
  hejo-alt:
    base_url: http://127.0.0.1:$MP/v1
    api_key: fake-model-key
    models:
      - hejo-fake-alt
updates:
  check: false
model_catalog:
  enabled: false
models_dev:
  url: http://127.0.0.1:$MP/models-dev.json
plugins:
  auto_update_check_hours: 0
  enabled:
    - hejo_app
EOF
if [ "$LEARNING" = 1 ]; then
  cat >> "$HH/config.yaml" <<EOF
    - hejo_learning_probe
memory:
  nudge_interval: 1
skills:
  creation_nudge_interval: 1
EOF
fi
if [ "$SKILLS" = 1 ]; then
  cat >> "$HH/config.yaml" <<EOF
    - hejo_t7_probe
EOF
fi
cat >> "$HH/config.yaml" <<EOF
security:
  allow_lazy_installs: false
nous:
  guest: false
  keepalive_interval_seconds: 0
auth:
  adopt_external_logins: false
cli:
  expose_on_path: false
approvals:
  mode: manual
webapp:
  public_url: http://hejo-compat.example.com
dashboard:
  basic_auth:
    username: hejo
EOF
if [ "$DEVROOM" = 1 ]; then
  # 한 프로세스가 여러 프로필을 서빙하는 구성을 판에 따른 기본값에 맡기지 않고 명시한다(compat_bridge.py와 같다).
  cat >> "$HH/config.yaml" <<EOF
gateway:
  multiplex_profiles: true
EOF
fi
if [ "$SECRET_ANY" = 1 ]; then
  # 검토 간격을 1로 두어 일반 대화에서는 뒤 검토가 매번 돌게 한다. 시크릿 대화에서 안 도는 것과 견준다.
  cat >> "$HH/config.yaml" <<EOF
gateway:
  multiplex_profiles: true
memory:
  nudge_interval: 1
skills:
  creation_nudge_interval: 1
web:
  search_backend: searxng
EOF
fi
mkdir -p "$HH/plugins"
if [ "$LEARNING" = 1 ]; then
  rsync -a --exclude __pycache__ "$ROOT/scripts/hermes/probe_plugins/"{hejo_learning_probe,hejo_probe_memory} "$HH/plugins/" ||
    { note "FAIL 학습 관측 플러그인 복사"; finish 1; }
fi
copy_plugin() {
  rm -rf "$HH/plugins/hejo_app" &&
    rsync -a --exclude .venv --exclude tests --exclude __pycache__ --exclude uv.lock "$PLUGIN/" "$HH/plugins/hejo_app/"
}
copy_plugin || { note "FAIL 실제 시험 준비: 플러그인 복사"; finish 1; }
ENVV=(env -i PATH=/usr/bin:/bin HOME="$H" HERMES_HOME="$HH" HERMES_GATEWAY_LOCK_DIR="$T/locks" TMPDIR="$T/tmp"
      HERMES_DISABLE_LAZY_INSTALLS=1 HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="$PW"
      HERMES_DASHBOARD_BASIC_AUTH_SECRET="compat-signing-$(python3 -c 'import secrets;print(secrets.token_hex(8))')"
      HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9 NO_PROXY=127.0.0.1,localhost
      http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 no_proxy=127.0.0.1,localhost)

SKILLS_TOOL="$ROOT/scripts/hermes/compat_skills.py"
# 플러그인을 임시 HERMES_HOME에 복사하고, 공개 원문 주소 상수만 가짜 공개 서버(루프백)로 바꾼다. 교체 시험에서도 같은 길을 쓴다.
skills_plugin() {
  copy_plugin &&
    run_check skills python3 -I "$SKILLS_TOOL" prepare --root "$T" --plugin-root "$PLUGIN" --public-port "$PUBP" "$@"
}
if [ "$SKILLS" = 1 ]; then
  # 가짜 토큰: 공개 원문 요청에 로그인 정보가 붙지 않는지 볼 때 환경에 있어야 한다.
  ENVV+=(GITHUB_TOKEN=tok_example_t7_github GH_TOKEN=tok_example_t7_gh)
  mkdir -p "$T/public"
  nohup python3 -I "$SKILLS_TOOL" public --dir "$T/public" >/dev/null 2>&1 &
  PIDS+=($!)
  for _ in $(seq 1 50); do [ -s "$T/public/port" ] && break; sleep 0.1; done
  PUBP="$(cat "$T/public/port" 2>/dev/null)"
  [ -n "$PUBP" ] && [ "$PUBP" != 9119 ] || { note "FAIL skills 준비: 가짜 공개 서버 포트 할당 실패(임의 포트, 포트 9119 금지)"; finish 1; }
  skills_plugin --src "$SRC" --fixtures || finish 1
  grep -E '^PASS skills ' "$T/items" || true
fi

if [ "$VAULT" = 1 ]; then
  run_check "Vault auth" "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_vault_auth.py" "$SRC" || finish 1
  run_check "Vault recovery" "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_vault_recovery.py" "$SRC" || finish 1
  grep '^PASS ' "$T/items"
  run_check "Vault" "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_vault.py" "$SRC" "$HERMES_BIN" ${VAULT_ARGS[@]+"${VAULT_ARGS[@]}"} || finish 1
  grep '^PASS Vault' "$T/items"
  if [ "${#VAULT_ARGS[@]}" -eq 0 ]; then
    for manager in onepassword bitwarden; do
      grep -q "scenario=vault_${manager} " "$T/model.log" ||
        { note "FAIL Vault 직원 요청 각본 누락"; finish 1; }
    done
    [ "$(grep -c '^OBSERVED Vault route ' "$T/items")" = 2 ] &&
      grep -q '^PASS Vault route ' "$T/items" ||
      { note "FAIL Vault 직원별 전달 판단 누락"; finish 1; }
    grep -E '^(OBSERVED|PASS) Vault route ' "$T/items" | tee -a "$OUT" || finish 1
  fi
  finish 0
fi

if [ "$BRIDGE" = 1 ]; then
  # 판정(PASS/FAIL)과 함께 관측한 이벤트 순서(OBSERVED, 이름·고정 시험값만)를 보고서에 남긴다.
  BRIDGE_RC=0
  run_check "Bridge" "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_bridge.py" "$SRC" "$HERMES_BIN" || BRIDGE_RC=1
  grep -E '^OBSERVED Bridge ' "$T/items" | tee -a "$OUT" || true
  finish "$BRIDGE_RC"
fi

if [ "$LEARNING" = 0 ] && [ "$DEVROOM" = 0 ] && [ "$SKILLS" = 0 ] && [ "$FOLLOW" = 0 ] && [ "$SCHEDULE" = 0 ] &&
   [ "$SECRET_ANY" = 0 ]; then
  # 1) 옛 경로 세션(공유 게이트웨이가 뜨기 전, 옛 HEJO가 쓰던 tui_gateway 처리기로)
  LEGACY="$(cd "$H/work" && "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_continuity.py" legacy-create "$H/work" 2>"$T/legacy.err" | tail -1)" || LEGACY=""
  LEGACY_ID="$(printf '%s' "$LEGACY" | python3 -c 'import json,sys
try: print(json.load(sys.stdin)["stored_session_id"])
except Exception: print("")')" || LEGACY_ID=""
  if [ -n "$LEGACY_ID" ]; then note "PASS 옛 경로 세션 만들기(tui_gateway 처리기)"; else note "FAIL 옛 경로 세션 만들기: 저장 세션 ID 없음"; fi
fi

# 2) 공유 게이트웨이(직접 띄움: launchctl을 거치지 않는다). env·nohup은 자기를 그 명령으로 바꾸므로 $!가 게이트웨이 자신이다.
start_gateway() {
  cd "$H/work" || finish 1
  "${ENVV[@]}" nohup "$HERMES_BIN" gateway run --listen "127.0.0.1:$GP" >>"$T/gateway.log" 2>&1 &
  GW_PID=$!
  PIDS+=("$GW_PID")
  cd "$ROOT" || finish 1
  for _ in $(seq 1 240); do
    curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$GP/api/status" 2>/dev/null | grep -q 200 && break; sleep 1
  done
}

# 이 실행이 띄운 게이트웨이만 끝낸다. `-9`를 주면 갑자기 꺼진 상황이 된다. 연결 기록은 게이트웨이와 함께 멈춘다.
stop_gateway() {
  kill "$NET_PID" 2>/dev/null
  kill "$@" "$GW_PID" 2>/dev/null
  for _ in $(seq 1 180); do kill -0 "$GW_PID" 2>/dev/null || break; sleep 0.5; done
  kill -9 "$GW_PID" 2>/dev/null
  pkill -9 -f "gateway run --listen 127.0.0.1:$GP" 2>/dev/null
}

# 게이트웨이 프로세스의 연결을 2초마다 적는다(8단계가 루프백 밖 연결을 센다).
record_calls() {
  local pids
  pids="$(pgrep -f "gateway run --listen 127.0.0.1:$GP" | paste -sd, -)" && [ -n "$pids" ] || return 1
  ( while :; do
      if ! lsof -nP -a -p "$pids" -i 2>/dev/null | awk 'NR>1{print $9}' >> "$T/net.log"; then
        touch "$T/net.failed"
        break
      fi
      sleep 2
    done ) &
  NET_PID=$!
  PIDS+=("$NET_PID")
}

start_gateway
if ! curl -s "http://127.0.0.1:$GP/api/status" | python3 -c 'import json,sys;d=json.load(sys.stdin);sys.exit(0 if d.get("auth_required") else 1)' 2>/dev/null; then
  note "FAIL 게이트웨이 기동(비밀번호 로그인): /api/status가 준비되지 않았거나 auth_required가 거짓"; finish 1
fi
note "PASS 게이트웨이 기동(비밀번호 로그인, auth_required: true)"
record_calls || { note "FAIL 외부 호출: 게이트웨이 프로세스 조회 실패"; finish 1; }

# 2-1) 플러그인이 쓰는 attach argv(공개 hermes_command)가 그 게이트웨이에 붙는지 먼저 본다. 성공 출력(티켓)은 남기지 않는다.
if "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/check_compat.py" attach >/dev/null 2>&1; then
  note "PASS gateway attach --json(공개 hermes_command argv)"
else
  note "FAIL gateway attach --json(공개 hermes_command argv): 종료 $?"
fi

# 운영과 같은 배치: 웹앱을 게이트웨이와 다른 프로세스로 띄운다. 화면은 보지 않으므로 웹 화면을 빌드하지 않는다.
# 인자는 그 프로세스에만 더할 `이름=값`이다.
start_web() {
  WP="$(free_port)"
  mkdir -p "$T/web" && echo '<!doctype html>' >"$T/web/index.html"
  (cd "$H/work" && exec "${ENVV[@]}" HERMES_WEB_DIST="$T/web" HERMES_DASHBOARD_PUBLIC_URL=http://hejo-compat.example.com "$@" \
    "$HERMES_BIN" dashboard --no-open --skip-build --isolated --host 127.0.0.1 --port "$WP") >"$T/web.log" 2>&1 &
  WEB_PID=$!
  PIDS+=("$WEB_PID")
  for _ in $(seq 1 120); do
    curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WP/api/status" 2>/dev/null | grep -q 200 && break; sleep 1
  done
}

stop_web() {
  kill "$WEB_PID" 2>/dev/null
  wait "$WEB_PID" 2>/dev/null
}

CHECK_RC=0
if [ "$LEARNING" = 1 ]; then
  LEARNING_ARGS=()
  if [ "$LEARNING_COST" = 1 ]; then LEARNING_ARGS+=(--cost); fi
  run_check learning "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_learning.py" \
    --src "$SRC" --hermes-bin "$HERMES_BIN" --base "http://127.0.0.1:$GP" --password-file "$T/pw" \
    --home "$HH" --work "$H/work" --model-log "$T/model.log" --plugin-root "$PLUGIN" ${LEARNING_ARGS[@]+"${LEARNING_ARGS[@]}"} || CHECK_RC=1
  grep -E '^(PASS|OBSERVED) learning ' "$T/items" || true
elif [ "$DEVROOM" = 1 ]; then
  # 판정(PASS/FAIL)은 프로필 대조와, 그 뒤 팀장의 읽기와 기억 확인 9줄이다(닿지 못한 확인은 미실행으로 FAIL).
  # 대조를 지난 뒤의 결과와 주의·잔존(OBSERVED)도 보고서에 남긴다.
  run_check "Devroom" "${ENVV[@]}" "$VPY" -I "$ROOT/scripts/hermes/compat_devroom.py" \
    --base "http://127.0.0.1:$GP" --password-file "$T/pw" --home "$HH" --work "$H/work" \
    --hermes-bin "$HERMES_BIN" --model-log "$T/model.log" || CHECK_RC=1
  grep -E '^PASS Devroom ' "$T/items" || true
  grep -E '^OBSERVED Devroom ' "$T/items" | tee -a "$OUT" || true
elif [ "$SKILLS" = 1 ]; then
  skills_run() {
    run_check skills "${ENVV[@]}" "$VPY" -I "$SKILLS_TOOL" run --phase "$1" --root "$T" --src "$SRC" --hermes-bin "$HERMES_BIN" \
      --base "http://127.0.0.1:$GP" --username hejo --password-file "$T/pw" --plugin-root "$PLUGIN" || CHECK_RC=1
    grep -E '^(PASS|OBSERVED) skills ' "$T/items" || true
  }
  skills_run main
  note "INFO skills 앱이 하는 판단(설치 사전 확인·완료 판정, 키 3~5단계)은 같은 규칙을 시험 도우미로 옮겨 적어 요청 0번을 보인 것이다. 앱 코드의 시험(T3)을 대신하지 않는다"
  note "INFO skills 공식 스킬(복제본 안의 자료)만 설치했다. 외부 출처 설치는 네트워크를 막아 확인하지 않았다(T9)"
  # 플러그인 교체(install.sh와 같은 방식: 폴더를 지우고 새로 복사)와 게이트웨이 재시작 뒤에도 스킬과 설명이 남는지 본다.
  stop_gateway
  if ! skills_plugin; then
    CHECK_RC=1
  else
    start_gateway
    if record_calls; then
      note "PASS skills 플러그인 교체 뒤 게이트웨이 재기동"
      skills_run replaced
    else
      note "FAIL skills 플러그인 교체 뒤 게이트웨이 재기동: 프로세스 조회 실패"; CHECK_RC=1
    fi
  fi
elif [ "$FOLLOW" = 1 ]; then
  # HEJO 플러그인은 위에서 복사한 사본을 별도 웹 프로세스로 띄운다(실제 배치와 같다). 관측(OBSERVED)은 이름·상태·고정 표식만 남긴다.
  run_check "follow-up" "${ENVV[@]}" "$VPY" -B "$ROOT/scripts/hermes/compat_follow_up.py" --src "$SRC" \
    --home "$HH" --work "$H/work" --signals "$T/signals" --model-log "$T/model.log" || CHECK_RC=1
  grep -E '^PASS ' "$T/items" || true
  grep -E '^OBSERVED follow-up ' "$T/items" | tee -a "$OUT" || true
elif [ "$SCHEDULE" = 1 ]; then
  # 웹앱에는 표준 경로 /api/cron만 부른다. HEJO 본체는 compat_schedule.py가 띄운 사본 하나뿐이다.
  start_web
  run_check "예약" "${ENVV[@]}" "$VPY" -B "$ROOT/scripts/hermes/compat_schedule.py" --src "$SRC" --home "$HH" --work "$H/work" \
    --signals "$T/signals" --model-log "$T/model.log" --base "http://127.0.0.1:$WP" --username hejo --password-file "$T/pw" || CHECK_RC=1
  grep -E '^PASS ' "$T/items" || true
  grep -E '^OBSERVED 예약 ' "$T/items" | tee -a "$OUT" || true
elif [ "$SECRET_ANY" = 1 ]; then
  secret_check() {   # <방식> <그 방식의 인자…>
    run_check "시크릿" "${ENVV[@]}" "$VPY" -B "$ROOT/scripts/hermes/compat_secret.py" "$@" \
      --home "$HH" --work "$H/work" --model-log "$T/model.log" --gateway-log "$T/gateway.log" || CHECK_RC=1
    grep -E '^PASS ' "$T/items" || true
    grep -E '^OBSERVED 시크릿 ' "$T/items" | tee -a "$OUT" || true
  }
  if [ "$SECRET" = 1 ]; then
    start_web
    secret_check rest --base "http://127.0.0.1:$WP" --password-file "$T/pw"
  else
    # 단계 사이에 게이트웨이를 다시 켠다. 처음은 정상 종료, 다음은 답하는 도중의 갑자기 꺼짐이다.
    secret_check rpc --stage open --state "$T/secret.json"
    stop_gateway; start_gateway
    record_calls || { note "FAIL 외부 호출: 게이트웨이 프로세스 조회 실패"; finish 1; }
    secret_check rpc --stage restarted --state "$T/secret.json"
    stop_gateway -9; start_gateway
    record_calls || { note "FAIL 외부 호출: 게이트웨이 프로세스 조회 실패"; finish 1; }
    secret_check rpc --stage crashed --state "$T/secret.json"
  fi
else
  # 3) 세션 연속성: 옛 경로 세션을 새 경로가 이어 쓴다(AC-05)
  if [ -n "$LEGACY_ID" ]; then
    RES="$(cd "$H/work" && "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/compat_continuity.py" resume "$PLUGIN" "$LEGACY_ID" 2>"$T/resume.err" | tail -1)" || RES=""
    if printf '%s' "$RES" | python3 -c 'import json,sys;d=json.load(sys.stdin);sys.exit(0 if d.get("status")=="complete" and d.get("old_turn_in_session") and d.get("new_turn_in_session") else 1)' 2>/dev/null; then
      note "PASS 세션 연속성(session.resume 완료, 같은 세션에서 옛 턴과 새 턴 확인)"
    else
      note "FAIL 세션 연속성: session.resume 완료 또는 두 턴의 동일 세션 저장 미확인"
    fi
  fi

  # 3-1) 같은 전달 번호는 한 번만 실행되고 새 연결이 이어 듣는다(계약 2절). 정상 종료와 갑자기 꺼짐을 사이에 넣는다.
  admission() {
    run_check "다시 접수" "${ENVV[@]}" "$VPY" "$ROOT/scripts/hermes/check_compat.py" admission --plugin "$PLUGIN" --state "$T/admission.json" --stage "$1" || CHECK_RC=1
    grep -E '^OBSERVED 다시 접수' "$T/items" | tee -a "$OUT" || true
  }
  restart_gateway() {
    stop_gateway "$@"
    start_gateway
    record_calls || { note "FAIL 외부 호출: 게이트웨이 프로세스 조회 실패"; finish 1; }
  }
  admission running
  restart_gateway
  admission restarted
  restart_gateway -9
  admission crashed

  # 4) 운영과 같은 배치: HEJO 본체가 있는 웹앱을 게이트웨이와 다른 프로세스로 띄워 헤드 전달을 본다.
  #    본체는 한 번에 하나만 살아 있어야 하므로, 게이트웨이의 HEJO를 처음 부르는 5)보다 먼저 하고 끝나면 웹앱을 내린다.
  start_web
  RUNNING="$HH/hejo_app/running.json"
  if [ ! -e "$RUNNING" ]; then note "PASS 본체 켜기: 요청이 없으면 게이트웨이와 이름 없는 웹앱에서는 켜지지 않음"
  else note "FAIL 본체 켜기: 요청이 없는데 HEJO 웹 서비스가 아닌 곳에서 켜짐"; CHECK_RC=1; fi
  run_check "헤드 전달" python3 -I "$ROOT/scripts/hermes/check_compat.py" scenario --head --base "http://127.0.0.1:$WP" --username hejo \
    --password-file "$T/pw" --workspace "$H/work/head" --employee hejo-staff || CHECK_RC=1
  stop_web

  # 4-1) HEJO 웹 서비스의 이름으로 켜면 플러그인 요청이 없어도 본체가 켜져 실행 기록을 쓴다(`/api/status`만 부른다).
  rm -f "$RUNNING"
  start_web XPC_SERVICE_NAME=app.hejo.hermes-web
  for _ in $(seq 1 30); do [ -e "$RUNNING" ] && break; sleep 1; done
  if [ -e "$RUNNING" ]; then note "PASS 본체 켜기: HEJO 웹 서비스가 켜질 때 함께 켜짐"
  else note "FAIL 본체 켜기: HEJO 웹 서비스가 켜졌는데 본체가 켜지지 않음"; CHECK_RC=1; fi
  stop_web

  # 5) HEJO 시나리오(HEJO REST, 비밀번호 로그인)
  # 씨앗은 후보 Hermes 코드라 시나리오 도구(호스트 환경)가 불러도 임시 홈만 보게 한다.
  SEED="[\"/usr/bin/env\", \"-i\", \"PATH=/usr/bin:/bin\", \"HOME=$H\", \"HERMES_HOME=$HH\", \"$VPY\", \"$ROOT/scripts/hermes/compat_seed.py\", \"$HH/profiles/hejo-compat\"]"
  run_check "HEJO 시나리오" python3 -I "$ROOT/scripts/hermes/check_compat.py" scenario --base "http://127.0.0.1:$GP" --username hejo --password-file "$T/pw" \
    --workspace "$H/work/project" --employee hejo-compat --seed-cmd "$SEED" || CHECK_RC=1
  if [ "$AGENT_TOOLS" = 1 ]; then
    run_check "직원 도구" "${ENVV[@]}" "$VPY" -I "$ROOT/scripts/hermes/check_compat.py" scenario \
      --base "http://127.0.0.1:$GP" --username hejo --password-file "$T/pw" \
      --workspace "$H/work/agent-tools" --employee hejo-tools --agent-tools "$HERMES_BIN" || CHECK_RC=1
    grep -E '^PASS ' "$T/items" || true
  fi

  # 6) 웹앱(정적 경로·로그인 게이트·이벤트)
  run_check "웹앱" python3 -I "$ROOT/scripts/hermes/compat_webapp.py" --base "http://127.0.0.1:$GP" --username hejo --password-file "$T/pw" || CHECK_RC=1

  # 7) plugins validate
  if "${ENVV[@]}" "$HERMES_BIN" plugins validate "$HH/plugins/hejo_app" --json >"$T/validate.json" 2>"$T/validate.err"; then VRC=0; else VRC=$?; fi
  run_check "plugins validate" python3 -I - "$T/validate.json" "$VRC" <<'PY' || CHECK_RC=1
import json, sys
path, rc = sys.argv[1], int(sys.argv[2])
try:
    data = json.load(open(path))
except Exception:
    print(f"FAIL plugins validate: JSON을 읽지 못함(종료 {rc})"); sys.exit()
checks = {c.get("name"): c for c in data.get("checks", [])}
private = [w for w in data.get("warnings", []) if "import" in str(w).lower() and "private" in str(w).lower()]
core = next((c for n, c in checks.items() if "core override" in str(n).lower()), None)
failed = [n for n, c in checks.items() if not c.get("ok")]
print(("PASS" if rc == 0 and data.get("ok") else "FAIL") + f" plugins validate 종료 {rc}" + (": 실패 " + ", ".join(map(str, failed)) if failed else ""))
print(("PASS" if not private else "FAIL") + f" plugins validate 비공개 import 경고 {len(private)}건")
print(("PASS" if core is None or core.get("ok") else "FAIL") + " plugins validate core override " + ("검사 없음" if core is None else ("0건" if core.get("ok") else "지적 있음")))
PY
fi

# 8) 외부 호출 기록(루프백 밖 연결)
if [ -f "$T/net.failed" ] || [ ! -s "$T/net.log" ] ||
   ! EXT="$(awk '!/127\.0\.0\.1|localhost|\[::1\]|\*:/ && !seen[$0]++ {n++} END {print n+0}' "$T/net.log" 2>/dev/null)"; then
  note "FAIL 외부 호출: 연결 관측 또는 집계 실패"
elif [ "$EXT" -eq 0 ]; then
  note "PASS 외부 호출 0건(게이트웨이 프로세스의 루프백 밖 연결, lsof 2초 간격)"
else
  note "FAIL 외부 호출 ${EXT}건(루프백 밖 연결이 보임)"
fi
if REQUESTS="$(awk 'END {print NR}' "$T/model.log" 2>/dev/null)"; then
  note "INFO 가짜 모델 요청 ${REQUESTS}건"
else
  note "FAIL 가짜 모델 요청: 집계 실패"
fi
finish "$CHECK_RC"
