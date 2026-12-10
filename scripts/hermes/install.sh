#!/usr/bin/env bash
# 대상 커밋의 plugin/을 $HERMES_HOME/plugins/hejo_app/ 에 git archive로 복사(심볼릭 링크 아님)하고,
# Hermes 공식 명령으로 hejo_app을 켜고 기존 hejo를 끈다(삭제 안 함). 서비스 등록·재시작은 service.sh가 한다.
#   bash scripts/hermes/install.sh [커밋]      (기본 HEAD)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need git; need tar

REV=${1:-HEAD}
[ -f "$HEJO_BACKUP_DIR/SHA256SUMS" ] || die "백업이 먼저 필요하다: bash scripts/hermes/backup.sh"
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"
bash "$(dirname "${BASH_SOURCE[0]}")/check-deps.sh"

DEST="$HERMES_HOME/plugins/$HEJO_PLUGIN_NAME"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/hejo-install.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
git -C "$HEJO_REPO_ROOT" archive "$REV" plugin | tar -x -C "$STAGE"
[ -f "$STAGE/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 커밋에 없다"

mkdir -p "$HERMES_HOME/plugins"
# 이전에 이 스크립트로 설치한 hejo_app만 교체한다(다른 플러그인 폴더는 건드리지 않는다).
if [ -L "$DEST" ]; then die "$DEST 가 심볼릭 링크다. 복사 설치만 허용한다"; fi
rm -rf "$DEST"
cp -R "$STAGE/plugin" "$DEST"
git -C "$HEJO_REPO_ROOT" rev-parse "$REV" > "$DEST/.installed-commit"
echo "설치됨: $DEST (커밋 $(cat "$DEST/.installed-commit"))"

"$HERMES_BIN" plugins enable "$HEJO_PLUGIN_NAME"
if "$HERMES_BIN" plugins list 2>/dev/null | grep -Eq "(^|[^a-z_])$HEJO_OLD_PLUGIN_NAME([^a-z_]|\$)"; then
  "$HERMES_BIN" plugins disable "$HEJO_OLD_PLUGIN_NAME" || echo "경고: 기존 hejo 비활성화 명령이 실패했다(확인 필요)"
fi
echo "다음: bash scripts/hermes/service.sh install   (웹앱 시작·재시작)"
