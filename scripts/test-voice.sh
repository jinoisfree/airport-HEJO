#!/usr/bin/env bash
# test-voice.sh: 헤드 음성대화의 JavaScript 시험을 돌린다(Node.js 내장 시험 도구, 설치할 패키지 없음).
#
#   bash scripts/test-voice.sh                       전체
#   bash scripts/test-voice.sh korean.test.mjs       그 파일만
set -euo pipefail

root="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tests="$root/scripts/voice/tests"

if ! command -v node >/dev/null; then
  echo "test-voice: node가 필요하다." >&2
  exit 2
fi

files=()
if [ "$#" -gt 0 ]; then
  for name in "$@"; do files+=("$tests/$name"); done
else
  files=("$tests"/*.test.mjs)
fi
exec node --test "${files[@]}"
