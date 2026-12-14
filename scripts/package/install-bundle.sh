#!/usr/bin/env bash
# 개발실 배포 묶음 설치·갱신·검사·되돌리기·복구·제거. 모든 명령은 명시한 대상(--prefix, 필요하면 --app-dir)에만 동작하고
# 기본 대상은 없다(빠지면 `refused: prefix-required`). 사용법:
#   install-bundle.sh install  --bundle <묶음 폴더> --prefix <P> --app-dir <A> --trust <신뢰 파일> --job-marker <작업 중 표식>
#                              [--revocations <철회 목록>] [--allow-adhoc]
#   install-bundle.sh verify   --prefix <P> --app-dir <A> --trust <신뢰 파일> [--revocations <철회 목록>] [--allow-adhoc]
#   install-bundle.sh rollback --prefix <P> --app-dir <A> --trust <신뢰 파일> --job-marker <표식> [--revocations …] [--allow-adhoc]
#   install-bundle.sh recover  --prefix <P>
#   install-bundle.sh uninstall --prefix <P> --job-marker <표식>
# 이미지 캐시: <P>/Studio/Images(읽기 전용 파일), 설치 기록: <P>/Studio/.hejo-install, 앱: <A>/HEJO.app.
# 실제 앱이 읽는 위치는 P=~/Library/Application Support 이다(README 참고). 시험은 임시 폴더만 쓴다.
# 종료: 0 성공, 1 거절(`refused: <사유 코드>` 또는 verify의 `blocked: <사유 코드>`), 3 작업 중이라 거절.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "install-bundle.sh: 오류: 필요한 도구가 없다: python3" >&2; exit 1; }
case "${1:-}" in
  install|verify|rollback|recover|uninstall) ;;
  *) echo "사용법: install-bundle.sh install|verify|rollback|recover|uninstall --prefix <대상> …" >&2; exit 2 ;;
esac
exec python3 -I "$SCRIPT_DIR/bundle_rules.py" "$@"
