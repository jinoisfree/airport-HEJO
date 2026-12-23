#!/usr/bin/env bash
# 대상 커밋의 plugin/을 $HERMES_HOME/plugins/hejo_app/ 에 git archive로 복사(심볼릭 링크 아님)하고,
# 전체를 복사해 둔 직원 프로필의 사본도 같은 커밋으로 맞춘 뒤, Hermes 공식 명령으로 hejo_app을 켜고 기존 hejo를 끈다(삭제 안 함). 서비스 등록·재시작은 service.sh가 한다.
#   bash scripts/hermes/install.sh [커밋]      (기본 HEAD)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need git; need tar; need python3

REV=${1:-HEAD}
[ -f "$HEJO_BACKUP_DIR/SHA256SUMS" ] || die "백업이 먼저 필요하다: bash scripts/hermes/backup.sh"
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"
bash "$(dirname "${BASH_SOURCE[0]}")/check-deps.sh"

DEST="$HERMES_HOME/plugins/$HEJO_PLUGIN_NAME"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/hejo-install.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
git -C "$HEJO_REPO_ROOT" archive "$REV" plugin | tar -x -C "$STAGE"
[ -f "$STAGE/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 커밋에 없다"

# 이전에 이 스크립트로 설치한 hejo_app만 교체한다(다른 플러그인 폴더는 건드리지 않는다).
install_copy() {
  local dest=$1 record="$STAGE/plugin/.vault-staff-v1"
  # 직원 사본에만 있는 금고 도구 설치 기록은 남긴다(vault_staff_install.py).
  rm -f "$record"
  if [ -f "$dest/.vault-staff-v1" ]; then cp -p "$dest/.vault-staff-v1" "$record"; fi
  rm -rf "$dest"
  cp -R "$STAGE/plugin" "$dest"
  git -C "$HEJO_REPO_ROOT" rev-parse "$REV" > "$dest/.installed-commit"
  echo "설치됨: $dest (커밋 $(cat "$dest/.installed-commit"))"
}
# 플러그인은 프로필 홈마다 따로 읽힌다. 전체를 복사해 둔 직원(개발실·금융 도구를 쓰는 직원)이 옛 판에 남지 않게 한다.
# 금고 도구만 든 작은 설치에는 .installed-commit이 없으며 앱이 따로 맞춘다.
targets=("$DEST")
for copy in "$HERMES_HOME"/profiles/*/plugins/"$HEJO_PLUGIN_NAME"; do
  if [ -f "$copy/.installed-commit" ]; then targets+=("$copy"); fi
done
# 본체만 새 판이 되고 멈추지 않게, 하나라도 바꾸기 전에 모두 확인한다.
for copy in "${targets[@]}"; do
  if [ -L "$copy" ]; then die "$copy 가 심볼릭 링크다. 복사 설치만 허용한다"; fi
done
mkdir -p "$HERMES_HOME/plugins"
for copy in "${targets[@]}"; do install_copy "$copy"; done

# R2: 플러그인 켜기·끄기 앞뒤로 Hermes 환경의 패키지 목록을 기록한다(읽기 전용, 저장소 밖 stage4 폴더).
bash "$(dirname "${BASH_SOURCE[0]}")/deps-snapshot.sh" before
"$HERMES_BIN" -p default plugins enable "$HEJO_PLUGIN_NAME"
# 프로필마다 실제로 활성화된 hejo만 끈다. 조회 실패를 미설치로 간주하지 않는다.
disable_old_plugin() {
  local profile=$1 active
  active=$("$HERMES_BIN" -p "$profile" plugins list --json | python3 -I -c '
import json, sys
plugins = json.load(sys.stdin)
if not isinstance(plugins, list):
    sys.exit(1)
print(int(any(p["name"] == sys.argv[1] and p["status"] == "enabled" for p in plugins)))
' "$HEJO_OLD_PLUGIN_NAME") || die "기존 플러그인 상태 조회 실패"
  if [ "$active" = 1 ]; then
    "$HERMES_BIN" -p "$profile" plugins disable "$HEJO_OLD_PLUGIN_NAME"
  fi
}
disable_old_plugin default
for directory in "$HERMES_HOME"/profiles/*; do
  # 설정이 없는 빈 디렉터리를 CLI 호출로 프로필로 만들지 않는다.
  [ -f "$directory/config.yaml" ] && [ ! -L "$directory" ] || continue
  profile=${directory##*/}
  [[ "$profile" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] && [ "$profile" != default ] || continue
  disable_old_plugin "$profile"
done
bash "$(dirname "${BASH_SOURCE[0]}")/deps-snapshot.sh" after
echo "공유 게이트웨이가 실행 중인지 확인하고 웹 UI를 준비한 뒤 bash scripts/hermes/service.sh install"
