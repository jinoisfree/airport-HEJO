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

# R2: 플러그인 켜기·끄기 앞뒤로 Hermes 환경의 패키지 목록을 기록한다(읽기 전용, 저장소 밖 stage4 폴더).
bash "$(dirname "${BASH_SOURCE[0]}")/deps-snapshot.sh" before
"$HERMES_BIN" plugins enable "$HEJO_PLUGIN_NAME"
# 기존 hejo는 삭제하지 않고 비활성화만 한다. 이미 꺼져 있거나 없으면 명령이 실패해도 설치는 계속한다.
"$HERMES_BIN" plugins disable "$HEJO_OLD_PLUGIN_NAME" || echo "경고: 기존 hejo 비활성화 명령이 실패했다(이미 꺼져 있거나 없음)"
bash "$(dirname "${BASH_SOURCE[0]}")/deps-snapshot.sh" after
echo "다음: bash scripts/hermes/service.sh install   (웹앱 시작·재시작)"
