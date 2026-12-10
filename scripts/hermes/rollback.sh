#!/usr/bin/env bash
# 되돌리기(작성·검토용, 3단계에서는 실행하지 않는다):
#   1) 웹앱 서비스 해제 2) 설치한 플러그인 폴더 제거 3) 백업한 config.yaml 복원
# 플러그인 DB($HERMES_HOME/hejo_app/)와 실측용 hejo-test- 프로필은 지우지 않는다(사용자 결정 전).
#   bash scripts/hermes/rollback.sh --yes
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ "${1:-}" = "--yes" ] || die "되돌리기는 확인이 필요하다: bash scripts/hermes/rollback.sh --yes"
[ -f "$HEJO_BACKUP_DIR/config.yaml" ] || die "백업이 없다: $HEJO_BACKUP_DIR"
( cd "$HEJO_BACKUP_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null ) || die "백업 sha256이 맞지 않는다"

bash "$(dirname "${BASH_SOURCE[0]}")/service.sh" uninstall
rm -rf "${HERMES_HOME:?}/plugins/$HEJO_PLUGIN_NAME"
cp -p "$HEJO_BACKUP_DIR/config.yaml" "$HERMES_HOME/config.yaml"
echo "되돌림 완료. Hermes 웹앱·게이트웨이는 사용자가 필요할 때 다시 시작한다."
echo "남겨 둔 것: $HERMES_HOME/$HEJO_PLUGIN_NAME/ (플러그인 DB), hejo-test- 접두 실측 프로필"
