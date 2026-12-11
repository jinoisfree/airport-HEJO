#!/usr/bin/env bash
# F3: `mode: steer`(⌥↩) 실측. 실제 호스트 루프백 웹앱에서 `hejo-test-1` 프로필에만, 메시지 2개(A는 queue, B는 steer)로 잰다.
#   bash scripts/hermes/measure-steer.sh --real
# 시험 대시보드에는 모델이 없어 기본 모드가 없다: --real 이 없으면 아무것도 하지 않고 종료 코드 2.
# 사전 준비(구현 담당): hejo-test-1 이 이미 멤버인 기존 프로젝트가 하나 있어야 한다(없으면 중단, 프로젝트는 만들지 않는다).
# 출력: `busy_input_mode: <값 하나>`(읽기만), `결과: .steers|.interrupts|.unknown`, `근거: <한 줄>`.
# 시험 주제는 끝나면 보관(archive)한다. 메시지 본문·직원 답·토큰·경로는 출력하지 않는다.
# 종료 코드: 0 분류 완료, 1 실행 중 오류, 2 사용법(--real 없음), 4 가드 실패(모델 호출 전 중단).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
export PYTHONDONTWRITEBYTECODE=1
need python3; need curl

[ "${1:-}" = "--real" ] && [ $# -eq 1 ] || {
  echo "사용법: measure-steer.sh --real   (시험 대시보드에는 모델이 없어 --real 전용이다)" >&2
  exit 2
}

TOKEN=$(hejo_token || true)
[ -n "$TOKEN" ] || { echo "중단: 루프백 세션 토큰을 읽지 못했다(웹앱이 꺼졌거나 게이트 모드)" >&2; exit 4; }
HEJO_E2E_TOKEN="$TOKEN" exec python3 -I "$HERE/measure_steer.py" --base "$HEJO_BASE_URL" --real
