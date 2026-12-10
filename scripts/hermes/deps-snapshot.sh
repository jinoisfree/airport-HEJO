#!/usr/bin/env bash
# R2: Hermes 환경에 설치된 패키지 목록을 읽기 전용으로 저장한다(설치·변경 없음).
#   bash scripts/hermes/deps-snapshot.sh before|after|<라벨>
# 저장 위치: $HEJO_STAGE4_DIR/deps-<라벨>.txt (기본 저장소 옆 ../hejo-logs/stage4). 라벨이 after면 before와 diff해 deps-diff.txt를 남긴다.
# 목록 방법: pip가 있으면 `hermes --run-module pip freeze`, 없으면 `hermes --print-runtime-command`가 주는
#   파이썬·부트스트랩(의존성 선택 포함) 뒤에 importlib.metadata 코드를 붙여 `이름==버전`을 출력한다.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need python3

LABEL=${1:-}
[ -n "$LABEL" ] || die "사용법: deps-snapshot.sh <라벨>(before|after)"
case "$LABEL" in *[!A-Za-z0-9_-]*) die "라벨은 영숫자·_·-만 쓴다" ;; esac
[ -x "$HERMES_BIN" ] || die "hermes 실행 파일을 찾지 못했다"

HEJO_STAGE4_DIR=${HEJO_STAGE4_DIR:-$HEJO_REPO_ROOT/../hejo-logs/stage4}
mkdir -p "$HEJO_STAGE4_DIR"
OUT="$HEJO_STAGE4_DIR/deps-$LABEL.txt"
TMP=$(mktemp "${TMPDIR:-/tmp}/hejo-deps.XXXXXX")
trap 'rm -f "$TMP"' EXIT

# 1) pip가 있는 환경이면 pip freeze(읽기 전용).
if "$HERMES_BIN" --run-module pip --version >/dev/null 2>&1; then
  "$HERMES_BIN" --run-module pip freeze 2>/dev/null > "$TMP" || : > "$TMP"
fi

# 2) 없으면 importlib.metadata. 런타임 명령의 부트스트랩에서 마지막 진입 줄만 우리 코드로 바꾼다.
if [ ! -s "$TMP" ]; then
  "$HERMES_BIN" --print-runtime-command 2>/dev/null | python3 -I -c '
import json, subprocess, sys
cmd = json.load(sys.stdin)
head, marker = cmd[3], "runpy.run_module("
cut = head.rfind(marker)
if cut < 0:
    sys.exit("런타임 명령 모양을 알 수 없다")
code = ("import importlib.metadata as m\n"
        "seen = set()\n"
        "for d in m.distributions():\n"
        "    n = d.metadata[\"Name\"]\n"
        "    if n and (n.lower(), d.version) not in seen:\n"
        "        seen.add((n.lower(), d.version)); print(n + \"==\" + d.version)\n")
cmd[3] = head[:cut] + "exec(" + repr(code) + ")"
sys.stdout.write(subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout)
' > "$TMP" || : > "$TMP"
fi

COUNT=$(grep -c '==' "$TMP" || true)
[ "$COUNT" -gt 0 ] || die "패키지 목록을 얻지 못했다"
LC_ALL=C sort -f -u "$TMP" > "$OUT"
chmod 600 "$OUT"
echo "의존성 스냅샷($LABEL): $COUNT 항목 -> $OUT"

if [ "$LABEL" = after ]; then
  if [ -f "$HEJO_STAGE4_DIR/deps-before.txt" ]; then
    if diff "$HEJO_STAGE4_DIR/deps-before.txt" "$OUT" > "$HEJO_STAGE4_DIR/deps-diff.txt"; then
      echo "의존성 전후 차이 없음 ($HEJO_STAGE4_DIR/deps-diff.txt 는 비어 있음)"
    else
      echo "의존성 전후 차이 있음: $HEJO_STAGE4_DIR/deps-diff.txt"
    fi
  else
    echo "경고: before 스냅샷이 없어 diff를 만들지 못했다" >&2
  fi
fi
