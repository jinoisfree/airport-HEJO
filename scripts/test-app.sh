#!/usr/bin/env bash
# test-app.sh: HejoApp 시험을 동시 실행 수를 제한해 돌린다.
# 제한이 없으면 모든 시험이 한꺼번에 시작해 메인 스레드 하나를 다투고, 기다리던 시험이 시간 초과로 실패한다.
#
#   bash scripts/test-app.sh                                    전체 시험
#   bash scripts/test-app.sh --filter MessageFollowScrollTests  일부만(인자는 swift test에 그대로 넘긴다)
#   HEJO_TEST_WIDTH=4 bash scripts/test-app.sh                  동시 실행 수 지정(기본: 논리 코어 수)
#
# 종료 코드는 swift test의 것을 그대로 돌려준다. HEJO_TEST_WIDTH가 1 이상의 정수가 아니면 2.
# 한계: 제한에 쓰는 변수 이름에 EXPERIMENTAL이 있어 도구 버전이 바뀌면 무시될 수 있다.
# 그때는 시험이 다시 흔들려 실패로 드러난다.
set -euo pipefail

root="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
width="${HEJO_TEST_WIDTH-$(sysctl -n hw.logicalcpu)}"

if ! [[ "$width" =~ ^[1-9][0-9]*$ ]]; then
  echo "test-app: HEJO_TEST_WIDTH는 1 이상의 정수여야 한다(앞자리 0 없이)." >&2
  exit 2
fi

export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="$width"
echo "test-app: 동시 실행 수 $width"
exec swift test --package-path "$root/apps/macos/HejoApp" "$@"
