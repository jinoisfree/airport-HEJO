#!/usr/bin/env bash
# 대역 서버를 임시 폴더에 띄우고 사파리 엔진(WKWebView)으로 웹앱의 핵심 흐름을 확인한다.
# 종료 코드: 0 통과, 1 실패, 2 준비 안 됨(swift·uv 없음).
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(cd "$HERE/../.." && pwd -P)
for tool in swift uv; do
  command -v "$tool" >/dev/null || { echo "$tool 명령이 필요해요." >&2; exit 2; }
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/hejo-webkit.XXXXXX")
SERVER=''
cleanup() {
  if [ -n "$SERVER" ]; then
    kill "$SERVER" 2>/dev/null || true
    wait "$SERVER" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

(cd "$ROOT/plugin" && exec uv run python tests/webapp_server.py --demo) >"$WORK/server.log" 2>&1 &
SERVER=$!

for _ in $(seq 1 300); do
  grep -q '^비밀번호: ' "$WORK/server.log" && break
  kill -0 "$SERVER" 2>/dev/null || break
  sleep 0.1
done
value() { sed -n "s/^$1: //p" "$WORK/server.log" | head -1; }
URL=$(value 주소)
if [ -z "$URL" ]; then
  echo "FAIL 대역 서버가 뜨지 않음"
  cat "$WORK/server.log"
  exit 1
fi

if swift "$HERE/webkit_check.swift" "$URL" "$(value 아이디)" "$(value 비밀번호)"; then
  exit 0
fi
echo "--- 서버 기록 ---"
tail -20 "$WORK/server.log"
exit 1
