#!/usr/bin/env bash
# 관제실 낮밤의 계산 기록을 맥 원본(OfficeDaylight.swift)으로 만든다. 웹앱의 daylight.js를 이 기록과 대조한다.
#
#   bash scripts/webapp/daylight_trace/trace.sh           기록을 다시 만든다
#   bash scripts/webapp/daylight_trace/trace.sh --check   지금 기록이 맥 원본과 같은지만 본다(다르면 종료 1)
#
# macOS의 Command Line Tools(swiftc)가 필요하다. colors는 이 컴퓨터의 macOS가 정한 시스템 색이라 OS가 바뀌면 달라질 수 있다.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
macos="$root/apps/macos"
source="$macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeDaylight.swift"
fixture="$root/plugin/tests/webapp/fixtures/office-daylight.json"

case "${1:-}" in
  ''|--check) ;;
  *) echo "사용법: trace.sh [--check]" >&2; exit 2 ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

swiftc -swift-version 6 -parse-as-library -emit-library -static -emit-module -module-name HejoCore \
  -emit-module-path "$work/HejoCore.swiftmodule" -o "$work/libHejoCore.a" \
  "$macos/HejoCore/Sources/HejoCore/Network/ServerDisplayClock.swift"
swiftc -swift-version 6 -module-name DaylightTrace -I "$work" -L "$work" -lHejoCore -o "$work/trace" \
  "$here/main.swift" "$here/support.swift" "$source"

# 해시의 프로세스별 무작위 값을 끈다. 원본의 비행체 고르기가 실행마다 달라지지 않게 한다.
export SWIFT_DETERMINISTIC_HASHING=1
{
  # 평소 시험이 이 해시로 원본만 바뀐 것을 알아챈다.
  printf '{"sha256":"%s",\n' "$(shasum -a 256 "$source" | cut -d' ' -f1)"
  printf '"colors":%s,\n"runs":[\n' "$("$work/trace" colors)"
  DAYLIGHT_SEED=0 "$work/trace"
  printf ',\n'
  DAYLIGHT_SEED=4821 "$work/trace"
  printf ',\n'
  DAYLIGHT_SEED=99999 "$work/trace"
  printf ']}\n'
} > "$work/office-daylight.json"

if [ "${1:-}" = --check ]; then
  if ! cmp -s "$work/office-daylight.json" "$fixture"; then
    echo "낮밤 기록이 맥 원본과 다르다. trace.sh로 다시 만들고 daylight.js를 맞춘다." >&2
    exit 1
  fi
  echo "낮밤 기록이 맥 원본과 같다."
else
  mkdir -p "$(dirname "$fixture")"
  cp "$work/office-daylight.json" "$fixture"
  echo "만들었다: ${fixture#"$root"/}"
fi
