#!/usr/bin/env bash
# 되돌리기(작성·검토용). 순서:
#   (a) 게이트 설정 해제(gate.sh disable)  (b) hermes plugins disable hejo_app  (c) hermes plugins enable hejo
#   (d) $HERMES_HOME/plugins/hejo_app 제거  (e) 서비스 해제
# 백업 config.yaml 전체 복원은 --restore-config 를 줄 때만 한다(없으면 config.yaml을 덮어쓰지 않는다).
# 플러그인 DB($HERMES_HOME/hejo_app/)와 실측용 hejo-test- 프로필은 지우지 않는다(사용자 결정 전).
#   bash scripts/hermes/rollback.sh --yes [--restore-config]
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

YES=0; RESTORE=0
for a in "$@"; do
  case "$a" in
    --yes) YES=1 ;;
    --restore-config) RESTORE=1 ;;
    *) die "알 수 없는 인자: $a (사용법: rollback.sh --yes [--restore-config])" ;;
  esac
done
[ "$YES" -eq 1 ] || die "되돌리기는 확인이 필요하다: bash scripts/hermes/rollback.sh --yes [--restore-config]"
if [ "$RESTORE" -eq 1 ]; then
  [ -f "$HEJO_BACKUP_DIR/config.yaml" ] || die "백업이 없다: $HEJO_BACKUP_DIR"
  ( cd "$HEJO_BACKUP_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null ) || die "백업 sha256이 맞지 않는다"
fi

HERE=$(dirname "${BASH_SOURCE[0]}")
# (a) 게이트 설정 해제
if [ -f "$HERE/gate.sh" ]; then
  bash "$HERE/gate.sh" disable || echo "경고: 게이트 해제가 실패했다(계속한다)"
fi
# (b) 새 플러그인 끄기, (c) 기존 플러그인 켜기. 이미 그 상태이거나 없으면 실패해도 계속한다.
"$HERMES_BIN" plugins disable "$HEJO_PLUGIN_NAME" || echo "경고: $HEJO_PLUGIN_NAME 비활성화 명령이 실패했다(계속한다)"
"$HERMES_BIN" plugins enable "$HEJO_OLD_PLUGIN_NAME" || echo "경고: $HEJO_OLD_PLUGIN_NAME 활성화 명령이 실패했다(계속한다)"
# (d) 설치한 플러그인 폴더 제거
rm -rf "${HERMES_HOME:?}/plugins/$HEJO_PLUGIN_NAME"
# (e) 서비스 해제
bash "$HERE/service.sh" uninstall
# 선택: config.yaml 전체 복원
if [ "$RESTORE" -eq 1 ]; then
  cp -p "$HEJO_BACKUP_DIR/config.yaml" "$HERMES_HOME/config.yaml"
  echo "config.yaml 을 백업으로 복원했다"
else
  echo "config.yaml 은 덮어쓰지 않았다(전체 복원: --restore-config)"
fi
echo "되돌림 완료. Hermes 웹앱·게이트웨이는 사용자가 필요할 때 다시 시작한다."
echo "남겨 둔 것: $HERMES_HOME/$HEJO_PLUGIN_NAME/ (플러그인 DB), hejo-test- 접두 실측 프로필"
