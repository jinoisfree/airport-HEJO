#!/usr/bin/env bash
# window-perf.sh: 격리한 시험 창 측정기(N19WindowPerfTests)를 릴리스 빌드로 만들고 돌린다.
#
#   bash scripts/perf/window-perf.sh build      <저장소> <임시폴더> base|cand
#   bash scripts/perf/window-perf.sh run        <저장소> <임시폴더> base|cand <회차>
#   bash scripts/perf/window-perf.sh fullscreen <저장소> <임시폴더> base|cand <회차>
#
# 실행은 임시 HOME·CFFIXED_USER_HOME·HERMES_HOME에서 하고, sandbox-exec로 외부 통신·키체인 서비스·
# 실제 ~/.hermes·키체인 파일·메시지 기록·환경설정 폴더를 막는다. 로그는 <임시폴더>/<base|cand>-<동작><회차>.log.
set -euo pipefail

action="${1:?build|run|fullscreen}"
repo="$(CDPATH= cd "${2:?저장소}" && pwd -P)"
mkdir -p "${3:?임시폴더}"
work="$(CDPATH= cd "$3" && pwd -P)"
label="${4:?base|cand}"

# 기존 시험이 DEBUG에만 있는 자리(CenterView.measureRow)를 써서, 릴리스 최적화에 -DDEBUG를 함께 준다.
# N19_CONFIG=debug는 측정기 동작 확인용이다. 그 수치는 비교에 쓰지 않는다.
config="${N19_CONFIG:-release}"
flags=(--disable-sandbox -c "$config" --scratch-path "${N19_SCRATCH:-$work/$label-build}")
if [[ "$config" == release ]]; then flags+=(-Xswiftc -enable-testing -Xswiftc -DDEBUG); fi
case "$label" in
  base) flags+=(-Xswiftc -DN19_BASELINE) ;;
  cand) ;;
  *) echo "window-perf: base 또는 cand" >&2; exit 2 ;;
esac

free="$(df -g "$work" | awk 'NR==2 {print $4}')"
if (( free < 5 )); then echo "window-perf: 디스크 여유가 5GiB 아래다(${free}GiB)." >&2; exit 2; fi

case "$action" in
  build)
    # 아무 시험도 고르지 않아 빌드만 한다.
    bash "$repo/scripts/test-app.sh" "${flags[@]}" --filter N19BuildOnlyNoSuchTest 2>&1 | tee "$work/$label-build.log"
    ;;
  run|fullscreen)
    round="${5:?회차}"
    test=measure
    [[ "$action" == fullscreen ]] && test=fullScreen
    home="$work/$label-home-$action$round"
    mkdir -p "$home/hermes"
    real="$HOME"
    profile="(version 1)(allow default)
      (deny network-outbound (remote ip))
      (deny mach-lookup (global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\"))
      (deny file-read* file-write* (subpath \"$real/.hermes\") (subpath \"$real/Library/Keychains\")
        (subpath \"$real/Library/Messages\") (subpath \"$real/Library/Preferences\"))"
    env HEJO_PERF=1 HEJO_PERF_DIR="$work" HOME="$home" CFFIXED_USER_HOME="$home" HERMES_HOME="$home/hermes" \
      sandbox-exec -p "$profile" \
      bash "$repo/scripts/test-app.sh" "${flags[@]}" --skip-build --filter "N19WindowPerfTests/$test" 2>&1 | tee "$work/$label-$action$round.log"
    ;;
  *) echo "window-perf: build|run|fullscreen" >&2; exit 2 ;;
esac
