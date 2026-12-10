#!/usr/bin/env bash
# 설치 전 백업: config.yaml 사본, plugins 이름 목록, 활성 플러그인 줄, sha256. 비밀값 파일(.env·키)은 복사하지 않는다.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ -f "$HERMES_HOME/config.yaml" ] || die "config.yaml 없음: $HERMES_HOME"
umask 077
mkdir -p "$HEJO_BACKUP_DIR"
chmod 700 "$HEJO_BACKUP_DIR"
cp -p "$HERMES_HOME/config.yaml" "$HEJO_BACKUP_DIR/config.yaml"
chmod 600 "$HEJO_BACKUP_DIR/config.yaml"
ls -1 "$HERMES_HOME/plugins" 2>/dev/null | LC_ALL=C sort > "$HEJO_BACKUP_DIR/plugins.txt" || : > "$HEJO_BACKUP_DIR/plugins.txt"
# 활성 플러그인 블록만 따로 기록(되돌리기 검토용). config.yaml의 다른 항목은 읽어 내지 않는다.
sed -n '/^plugins:/,/^[^ #-]/p' "$HERMES_HOME/config.yaml" | sed '$d' > "$HEJO_BACKUP_DIR/plugins-block.txt" || :
( cd "$HEJO_BACKUP_DIR" && shasum -a 256 config.yaml plugins.txt plugins-block.txt > SHA256SUMS )
chmod 600 "$HEJO_BACKUP_DIR"/*
echo "백업 완료: $HEJO_BACKUP_DIR"
cat "$HEJO_BACKUP_DIR/SHA256SUMS"
