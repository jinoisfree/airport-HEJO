#!/usr/bin/env bash
# 대상 커밋의 plugin/을 $HERMES_HOME/plugins/hejo_app/ 에 git archive로 복사(심볼릭 링크 아님)하고,
# 전체를 복사해 둔 직원 프로필의 사본도 같은 커밋으로 맞춘 뒤, Hermes 공식 명령으로 hejo_app을 켜고 기존 hejo를 끄고(삭제 안 함) 게이트웨이를 다시 켠다.
# 본체의 설치 기록(.installed-commit)은 게이트웨이까지 다시 켠 뒤에만 적는다. 기록이 없으면 publish-app.sh가 게시를 거절한다.
# 서비스(HEJO 본체) 등록·재시작은 이어서 service.sh가 한다.
#   bash scripts/hermes/install.sh [커밋]      (기본 HEAD. 옛 커밋을 주면 본체와 직원 사본이 모두 그 커밋이 된다)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need git; need tar; need python3

REV=${1:-HEAD}
[ -f "$HEJO_BACKUP_DIR/SHA256SUMS" ] || die "백업이 먼저 필요하다: bash scripts/hermes/backup.sh"
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"
bash "$(dirname "${BASH_SOURCE[0]}")/check-deps.sh"

COMMIT=$(git -C "$HEJO_REPO_ROOT" rev-parse --verify "$REV^{commit}")
DEST="$HERMES_HOME/plugins/$HEJO_PLUGIN_NAME"
# 사본을 다 만든 뒤 바꿔 끼우는 준비 폴더. Hermes는 .install- 로 시작하는 폴더를 플러그인으로 읽지 않는다.
NEXT_NAME=".install-$HEJO_PLUGIN_NAME"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/hejo-install.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
git -C "$HEJO_REPO_ROOT" archive "$COMMIT" plugin | tar -x -C "$STAGE"
[ -f "$STAGE/plugin/plugin.yaml" ] || die "plugin/plugin.yaml 이 커밋에 없다"

# 이 스크립트로 설치한 hejo_app만 교체한다(다른 플러그인 폴더는 건드리지 않는다).
install_copy() {
  local dest=$1 next old record="$STAGE/plugin/.vault-staff-v1"
  next="$(dirname "$dest")/$NEXT_NAME"
  # 직원 사본에만 있는 금고 도구 설치 기록은 남긴다(vault_staff_install.py). 바꿔 끼우다 끊겼으면 준비 폴더에 있다.
  rm -f "$record"
  for old in "$next" "$dest"; do
    if [ -f "$old/.vault-staff-v1" ]; then cp -p "$old/.vault-staff-v1" "$record"; fi
  done
  rm -rf "$next"
  cp -R "$STAGE/plugin" "$next"
  # 본체의 설치 기록은 게이트웨이를 다시 켠 뒤에 적는다.
  [ "$dest" = "$DEST" ] || printf '%s\n' "$COMMIT" > "$next/.installed-commit"
  rm -rf "$dest"
  mv "$next" "$dest"
  echo "복사됨: $dest (커밋 $COMMIT)"
}
# 플러그인은 프로필 홈마다 따로 읽힌다. 전체를 복사해 둔 직원(개발실·금융 도구를 쓰는 직원)이 옛 판에 남지 않게 한다.
# 복사하다 끊겨 dashboard/나 준비 폴더만 남은 사본도 다시 설치한다. 금고 도구만 든 작은 설치에는 셋 다 없으며 앱이 따로 맞춘다.
targets=("$DEST")
for plugins in "$HERMES_HOME"/profiles/*/plugins; do
  copy="$plugins/$HEJO_PLUGIN_NAME"
  if [ -f "$copy/.installed-commit" ] || [ -d "$copy/dashboard" ] || [ -d "$plugins/$NEXT_NAME" ]; then targets+=("$copy"); fi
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
# 답하는 중인 대화가 있으면 Hermes가 이 터미널에서 묻는다(화면을 돌리지 않는다). 거절하거나 실패하면 설치 기록 없이 끝난다.
"$HERMES_BIN" -p default gateway restart --detach ||
  die "게이트웨이를 다시 켜지 못했다. 설치가 끝나지 않았으므로, 답하는 중인 대화가 없을 때 같은 명령을 다시 실행한다"
printf '%s\n' "$COMMIT" > "$DEST/.installed-commit"
echo "설치됨: 커밋 $COMMIT. 다음: bash scripts/hermes/service.sh restart (처음이면 웹 UI를 준비한 뒤 service.sh install)"
