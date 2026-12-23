#!/usr/bin/env bash
# 맥 앱의 OfficeMotion.swift를 고치지 않고 함께 컴파일해, 웹앱 motion.js와 대조할 기록을 만든다.
#   record.sh          기록(plugin/tests/webapp/fixtures/office-motion.json)을 다시 만든다.
#   record.sh --check  지금 기록이 맥 원본에서 나온 것과 같은지만 본다.
# 종료 코드: 0 통과, 1 다름, 2 준비 안 됨(swiftc 없음)이나 잘못된 사용.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(cd "$HERE/../../.." && pwd -P)
SOURCE=apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift
RECORD="$ROOT/plugin/tests/webapp/fixtures/office-motion.json"

MODE=${1:-}
if [ $# -gt 1 ] || { [ -n "$MODE" ] && [ "$MODE" != --check ]; }; then
  echo "사용법: record.sh [--check]" >&2
  exit 2
fi
command -v swiftc >/dev/null || { echo "swiftc 명령이 필요해요." >&2; exit 2; }

WORK=$(mktemp -d /tmp/hejo-office-trace.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' INT TERM

swiftc -swift-version 6 -module-cache-path "$WORK/modules" -o "$WORK/office-trace" \
  "$ROOT/$SOURCE" "$HERE/Scene.swift" "$HERE/main.swift"
"$WORK/office-trace" "$SOURCE" "$(shasum -a 256 "$ROOT/$SOURCE" | cut -d ' ' -f 1)" >"$WORK/office-motion.json"

if [ "$MODE" = --check ]; then
  if cmp "$WORK/office-motion.json" "$RECORD"; then
    echo "PASS 기록이 맥 원본과 같음"
    exit 0
  fi
  echo "FAIL 기록이 맥 원본과 다름. bash scripts/webapp/office_trace/record.sh로 다시 만드세요." >&2
  exit 1
fi
mkdir -p "$(dirname "$RECORD")"
cp "$WORK/office-motion.json" "$RECORD"
echo "기록 $(wc -c <"$RECORD" | tr -d ' ')바이트"
