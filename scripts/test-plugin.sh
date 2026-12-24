#!/usr/bin/env bash
# test-plugin.sh: 플러그인 시험 전체를 나눠 동시에 돌린다.
# 어디서 돌릴지는 Paseo의 시험용 컴퓨터 도구(test-host)가 정한다. 그 도구가 없으면 이 컴퓨터에서 돌린다.
#
#   bash scripts/test-plugin.sh               전체 시험
#   bash scripts/test-plugin.sh --local       이번만 이 컴퓨터에서
#   bash scripts/test-plugin.sh --jobs 4      동시 실행 수 지정(기본: 시험용 컴퓨터는 논리 코어의 4/5, 이 컴퓨터는 절반)
#
# 시험용 컴퓨터에는 uv와 이 컴퓨터와 같은 버전의 파이썬이 필요하다. 없으면 이 컴퓨터에서 돌린다.
# 시험 환경 변수(HEJO_TEST_BROWSER, HEJO_HERMES_AGENT_DIR)는 이 컴퓨터의 경로이므로 지정하면 이 컴퓨터에서 돌린다.
# 표준 출력의 마지막 줄에 돌린 곳을 적는다.
#
# 종료 코드: 0 모두 통과, 1 시험 실패 또는 시험 누락, 2 사용법 오류, 3 시험 준비 실패, 4 도중 중단, 130 사용자 중단.
set -euo pipefail

root="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tool="${PASEO_HOME:-$HOME/.paseo}/airport/modules/test-host/test-host.py"
export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"

say() { echo "test-plugin: $*" >&2; }

here="" jobs=""
while [ $# -gt 0 ]; do
  case "$1" in
    --local) here=1 ;;
    --jobs)
      jobs="${2-}"
      [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { say "--jobs에는 1 이상의 정수를 적는다."; exit 2; }
      shift ;;
    *) say "모르는 인자: $1 (사용법은 파일 첫머리)"; exit 2 ;;
  esac
  shift
done
command -v uv >/dev/null || { say "uv가 필요하다."; exit 3; }
unset VIRTUAL_ENV

# 두 명령은 저장소 최상위에서 돈다. TEST_HOST_*는 도구가 정하며, 도구가 없으면 아래에서 정한다.
setup='uv sync --quiet --frozen --directory plugin'
tests='exec plugin/.venv/bin/python scripts/plugin-tests/run_shards.py --work "$TEST_HOST_WORK" --jobs "$TEST_HOST_JOBS"'

if [ -f "$tool" ]; then
  if [ -n "${HEJO_TEST_BROWSER-}${HEJO_HERMES_AGENT_DIR-}" ]; then
    say "이 컴퓨터의 시험 환경 변수를 지정해 이 컴퓨터에서 돌린다."
    here=1
  fi
  python="$("$(uv python find --directory "$root/plugin" 2>/dev/null)" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)" ||
    { say "보낼 파이썬 버전을 알 수 없어 이 컴퓨터에서 돌린다."; here=1; }
  setup="if [ \"\$TEST_HOST_PLACE\" = local ]; then $setup; else $setup --python $python --no-python-downloads; fi"
  exec python3 "$tool" run --project "$root" ${here:+--local} ${jobs:+--jobs "$jobs"} \
    --exclude .private-patterns --setup "$setup" -- /bin/bash -c "$tests"
fi

# 자식을 뒤에서 돌리고 기다린다. 중단 신호를 받으면 자식까지 끝낸다.
work="" child=""
run() {
  local code=0
  "$@" </dev/null &
  child=$!
  wait "$child" || code=$?
  child=""
  return "$code"
}
finish() {
  if [ -n "$child" ]; then kill -TERM "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi
  if [ -n "$work" ]; then rm -rf "$work"; fi
}
trap finish EXIT
trap 'exit 130' INT TERM HUP
work="$(mktemp -d /tmp/hejo-plugin-test.XXXXXX)"
export TEST_HOST_WORK="$work" TEST_HOST_JOBS="${jobs:-$(( ($(getconf _NPROCESSORS_ONLN) + 1) / 2 ))}"
cd "$root"
code=0
if run bash -c "$setup" >&2; then
  run bash -c "$tests" || code=$?
else
  say "시험 준비에 실패했다."
  code=3
fi
echo "이 컴퓨터에서 돌림(시험용 컴퓨터 도구가 없음)"
exit "$code"
