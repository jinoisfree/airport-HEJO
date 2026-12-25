#!/usr/bin/env bash
# 플러그인 실행에 필요한 서드파티 모듈이 Hermes 환경에 있는지 확인한다(설치는 하지 않는다).
# `hermes --run-module <모듈>`은 모듈이 없으면 "No module named <모듈>"로 끝난다(있으면 다른 메시지).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

missing=0
# httpx와 cryptography는 아이폰 알림이 쓴다. 버전은 plugin/pyproject.toml의 dependencies에 적혀 있다.
for module in fastapi starlette httpx cryptography; do
  rc=0
  out=$("$HERMES_BIN" --run-module "$module" 2>&1) || rc=$?
  if [ "$rc" -eq 126 ] || [ "$rc" -eq 127 ] || { [ "$rc" -ne 0 ] && [ -z "$out" ]; }; then
    die "Hermes 모듈 확인 실패: $module (종료 $rc)"
  elif printf '%s\n' "$out" | grep -Eq "No module named '?$module'?\$"; then
    echo "없음: $module"
    missing=1
  else
    echo "있음: $module"
  fi
done
[ "$missing" -eq 0 ] || die "Hermes 환경에 필요한 모듈이 없다(패키지 설치는 하지 않는다)"
