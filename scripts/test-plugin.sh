#!/usr/bin/env bash
# test-plugin.sh: 플러그인 시험 전체를 나눠 동시에 돌린다.
# 시험용 컴퓨터를 정해 두었고 쓸 수 있으면 거기서, 아니면 이 컴퓨터에서 돌린다.
#
#   bash scripts/test-plugin.sh               전체 시험
#   bash scripts/test-plugin.sh --local       이번만 이 컴퓨터에서
#   bash scripts/test-plugin.sh --jobs 4      동시 실행 수 지정(기본: 시험용 컴퓨터는 논리 코어의 4/5, 이 컴퓨터는 절반)
#   bash scripts/test-plugin.sh --remote-off  시험용 컴퓨터를 쓰지 않는다(다시 켤 때까지 유지)
#   bash scripts/test-plugin.sh --remote-on   다시 쓴다
#   bash scripts/test-plugin.sh --status      지금 설정을 보여 준다
#
# 시험용 컴퓨터는 이 저장소의 로컬 Git 설정에만 적는다. 같은 저장소의 모든 worktree에 적용된다.
#   git config hejo.testHost user@example.com
# 그 컴퓨터에는 비밀번호 없는 SSH 접속, git, uv, 이 컴퓨터와 같은 버전의 파이썬이 필요하다.
#
# 보내는 것: 커밋하지 않은 변경을 포함한 작업 파일과 현재 커밋까지의 Git 기록. git이 무시하는 파일은 보내지 않는다.
# 이 컴퓨터에서 돌리는 경우: 접속이 안 될 때, 배터리로 쓰는 중 50% 이하일 때, 준비에 실패했을 때,
# 도중에 연결이 끊겼을 때(받던 결과는 버리고 처음부터), 시험 환경 변수를 직접 지정했을 때.
# 시험용 컴퓨터에서는 낮은 우선순위로 돌리고, 임시 파일은 끝나면 지운다. 꺼져서 못 지운 것은 다음 실행 때 지운다.
#
# 종료 코드: 0 모두 통과, 1 시험 실패 또는 시험 누락, 2 사용법 오류, 3 시험 준비 실패, 4 도중 중단, 130 사용자 중단.
set -euo pipefail

root="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
prefix=/tmp/hejo-plugin-test
min_battery=50
export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"

say() { echo "test-plugin: $*" >&2; }

# 앞선 실행이 지우지 못한 임시 폴더를 지운다. 실행 중인 것은 남긴다. 시험용 컴퓨터에도 이 함수를 그대로 보낸다.
clean_stale() {
  local dir pid
  for dir in "$1".*; do
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ] || continue
    pid="$(cat "$dir/pid" 2>/dev/null || true)"
    if [ -n "$pid" ]; then
      ps -ww -o command= -p "$pid" 2>/dev/null | grep -qF -e "$dir" -e test-plugin.sh && continue
    else
      [ -n "$(find "$dir" -maxdepth 0 -mmin +10)" ] || continue
    fi
    rm -rf "$dir"
  done
}

# 시험용 컴퓨터에서 실행된다. "ok <임시 폴더>" 또는 "no <이유>" 한 줄을 돌려준다.
prepare_host() {
  local power percent dir
  clean_stale "$1"
  power="$(pmset -g batt 2>/dev/null || true)"
  if [[ "$power" == *"'Battery Power'"* ]]; then
    percent="$(grep -oE '[0-9]+%' <<<"$power" | head -1 | tr -d %)"
    if [ "${percent:-0}" -le "$2" ]; then echo "no 배터리 ${percent:-?}%"; return; fi
  fi
  command -v uv >/dev/null && command -v git >/dev/null || { echo "no uv나 git이 없음"; return; }
  dir="$(mktemp -d "$1.XXXXXX")" && mkdir "$dir/repo" || { echo "no 임시 폴더를 만들지 못함"; return; }
  echo "ok $dir"
}

# run_tests <저장소> <임시 폴더> <동시 실행 수> [uv sync 인자…] -- [run_shards 인자…]
run_tests() {
  local repo="$1" work="$2" jobs="$3" sync=()
  shift 3
  while [ "$1" != -- ]; do sync+=("$1"); shift; done
  shift
  unset VIRTUAL_ENV
  uv sync --quiet --frozen --directory "$repo/plugin" ${sync[@]+"${sync[@]}"} </dev/null >&2 || return 3
  exec "$repo/plugin/.venv/bin/python" "$repo/scripts/plugin-tests/run_shards.py" \
    --work "$work" --jobs "$jobs" "$@"
}

# 자식을 뒤에서 돌리고 기다린다. 중단 신호를 받으면 자식까지 끝낸다.
child=""
hold() {
  local code=0
  child=$!
  wait "$child" || code=$?
  child=""
  return "$code"
}
cores="$(getconf _NPROCESSORS_ONLN)"
work="" remote_dir=""
finish() {
  if [ -n "$child" ]; then kill -TERM "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi
  if [ -n "$work" ]; then rm -rf "$work"; fi
  if [ -n "$remote_dir" ]; then (remote "rm -rf $remote_dir" </dev/null >/dev/null 2>&1) || true; fi
}

# 시험용 컴퓨터 쪽 진입점. 마지막 줄의 표지가 도착해야만 보낸 쪽이 결과로 인정한다.
if [ "${1-}" = --on-test-host ]; then
  work="$2" jobs="${3:-$(( (cores * 4 + 4) / 5 ))}" python="$4"
  [ "$root" = "$work/repo" ] || exit 2
  echo $$ > "$work/pid"
  trap finish EXIT
  trap 'exit 4' INT TERM HUP
  code=0
  (
    cd "$root"
    git -c init.defaultBranch=main init --quiet
    git -c gc.auto=0 -c maintenance.auto=false fetch --quiet "$work/history" HEAD
    git update-ref HEAD FETCH_HEAD
    git read-tree HEAD
  ) </dev/null >&2 || code=3
  if [ "$code" = 0 ]; then
    renice -n 10 -p $$ >/dev/null  # 그 컴퓨터를 쓰는 사람을 방해하지 않는다.
    run_tests "$root" "$work" "$jobs" --python "$python" --no-python-downloads -- --watch-stdin <&0 &
    hold || code=$?
  fi
  cd /
  rm -rf "$work"
  echo "@@test-plugin ${work##*/} $code"
  work=""
  exit "$code"
fi

local_reason="" jobs=""
config() { git -C "$root" config --local "$@"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --local) local_reason="--local로 지정함" ;;
    --jobs)
      jobs="${2-}"
      [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { say "--jobs에는 1 이상의 정수를 적는다."; exit 2; }
      shift ;;
    --remote-off) config hejo.testHostOff true; say "시험용 컴퓨터를 쓰지 않는다. 다시 켤 때까지 이 컴퓨터에서 돌린다."; exit 0 ;;
    --remote-on) config --unset-all hejo.testHostOff || true; say "시험용 컴퓨터를 쓸 수 있으면 거기서 돌린다."; exit 0 ;;
    --status)
      [ -n "$(config hejo.testHost || true)" ] && say "시험용 컴퓨터: 정해 둠" || say "시험용 컴퓨터: 정하지 않음"
      [ "$(config --type=bool hejo.testHostOff || true)" = true ] && say "사용: 꺼 둠" || say "사용: 켜 둠"
      exit 0 ;;
    *) say "모르는 인자: $1 (사용법은 파일 첫머리)"; exit 2 ;;
  esac
  shift
done
command -v uv >/dev/null || { say "uv가 필요하다."; exit 3; }

host="$(config hejo.testHost || true)"
if [ -n "$local_reason" ]; then :
elif [ -z "$host" ]; then local_reason="시험용 컴퓨터를 정하지 않음"
elif [[ "$host" == -* ]]; then say "hejo.testHost 값이 올바르지 않다."; exit 2
elif [ "$(config --type=bool hejo.testHostOff || true)" = true ]; then local_reason="시험용 컴퓨터 사용을 꺼 둠"
elif [ -n "${HEJO_TEST_BROWSER-}${HEJO_HERMES_AGENT_DIR-}" ]; then local_reason="이 컴퓨터의 시험 환경 변수를 지정함"
fi

# 5초마다 확인해 세 번 답이 없으면(약 15초) 끊긴 것으로 본다. 중단할 때 바로 끝낼 수 있게 exec하므로 하위 셸에서 부른다.
remote() {
  exec ssh -T -S none -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "$host" "$@"
}
send() {
  local bundle
  git -C "$root" bundle create --quiet - HEAD | remote "cat > $remote_dir/history" &
  bundle=$!
  # 지운 파일은 목록에 남아 있으므로 실제로 있는 것만 보낸다.
  git -C "$root" ls-files -z --cached --others --exclude-standard -- . ':(exclude).private-patterns' |
    while IFS= read -r -d '' file; do
      if [ -e "$root/$file" ] || [ -L "$root/$file" ]; then printf '%s\0' "$file"; fi
    done | sort -zu > "$work/files"
  COPYFILE_DISABLE=1 tar --no-xattrs -czf - -C "$root" --null -T "$work/files" |
    remote "tar -xzf - -C $remote_dir/repo"
  wait "$bundle"
}
heartbeat() { while echo; do sleep 5; done; }

# 성공하면 결과를 출력하고 code를 정한다. 결과로 인정할 수 없으면 local_reason을 채운다.
try_host() {
  local answer python last
  say "시험용 컴퓨터에 접속한다."
  { declare -f clean_stale prepare_host
    echo 'export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"'
    echo "prepare_host $prefix $min_battery"; } > "$work/prepare.sh"
  remote 'bash -s' < "$work/prepare.sh" > "$work/answer" 2>/dev/null &
  hold || { local_reason="시험용 컴퓨터에 접속하지 못함"; return; }
  answer="$(tail -n 1 "$work/answer")"
  case "$answer" in
    "ok $prefix."*) remote_dir="${answer#ok }" ;;
    "no "*) local_reason="시험용 컴퓨터: ${answer#no }"; return ;;
    *) local_reason="시험용 컴퓨터의 답을 알 수 없음"; return ;;
  esac
  [[ "$remote_dir" =~ ^$prefix\.[A-Za-z0-9]+$ ]] || { remote_dir=""; local_reason="시험용 컴퓨터의 답을 알 수 없음"; return; }
  python="$("$(uv python find --directory "$root/plugin" 2>/dev/null)" -c 'import sys; print("%d.%d" % sys.version_info[:2])')" ||
    { local_reason="보낼 파이썬 버전을 알 수 없음"; return; }

  send </dev/null &
  hold || { local_reason="시험용 컴퓨터에 파일을 보내지 못함"; return; }
  say "시험용 컴퓨터에서 돌린다."
  remote "bash $remote_dir/repo/scripts/test-plugin.sh --on-test-host $remote_dir '$jobs' $python" \
    < <(heartbeat 2>/dev/null) > "$work/output" &
  hold || true
  last="$(tail -n 1 "$work/output")"
  case "$last" in
    "@@test-plugin ${remote_dir##*/} 0") code=0 ;;
    "@@test-plugin ${remote_dir##*/} 1") code=1 ;;
    "@@test-plugin ${remote_dir##*/} 3") remote_dir=""; local_reason="시험용 컴퓨터에서 시험 준비에 실패함"; return ;;
    *) local_reason="시험 도중 시험용 컴퓨터와 연결이 끊김"; return ;;
  esac
  remote_dir=""  # 표지는 상대가 임시 파일을 지운 뒤에 온다.
  sed '$d' "$work/output"
}

trap finish EXIT
trap 'exit 130' INT TERM HUP
clean_stale "$prefix"
work="$(mktemp -d "$prefix.XXXXXX")"
echo $$ > "$work/pid"
code=""
place="시험용 컴퓨터에서 돌림"
if [ -z "$local_reason" ]; then try_host; fi
if [ -z "$code" ]; then
  place="이 컴퓨터에서 돌림($local_reason)"
  say "$place"
  mkdir "$work/run"
  code=0
  run_tests "$root" "$work/run" "${jobs:-$(( (cores + 1) / 2 ))}" -- &
  hold || code=$?
fi
echo "$place"
exit "$code"
