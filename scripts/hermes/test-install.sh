#!/usr/bin/env bash
# 설치와 임시 게이트 기동의 CLI 계약을 대역으로 확인한다. 실제 Hermes·Swift·HTTP 호출 없음.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/hejo-install-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" HERMES_HOME="$T/home/.hermes" HERMES_BIN="$T/bin/hermes"
export HEJO_STAGE3_DIR="$T/stage3" HEJO_STAGE4_DIR="$T/stage4" CALLS="$T/calls"
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin" "$T/stage3/backup" "$HERMES_HOME/plugins/hejo" "$HERMES_HOME/plugins/conduit_push"
touch "$T/stage3/backup/SHA256SUMS" "$HERMES_HOME/plugins/hejo/plugin.yaml"
for profile in kai mei; do
  mkdir -p "$HERMES_HOME/profiles/$profile"
  touch "$HERMES_HOME/profiles/$profile/config.yaml"
done
mkdir -p "$HERMES_HOME/profiles/empty"
# kai는 전체 사본, mei는 금고 도구만 든 작은 설치를 가진다.
KAI="$HERMES_HOME/profiles/kai/plugins/hejo_app" MEI="$HERMES_HOME/profiles/mei/plugins/hejo_app"
mkdir -p "$KAI" "$MEI"
echo old > "$KAI/.installed-commit"; echo cli > "$KAI/.vault-staff-v1"; touch "$KAI/removed.py" "$MEI/plugin.yaml"
cat > "$HERMES_BIN" <<'STUB'
#!/bin/bash
set -eu
case "$*" in
  "--run-module pip freeze") echo "stub==1"; exit ;;
  "--run-module httpx")
    case "${PROBE:-}" in
      missing) echo "No module named 'httpx'" >&2; exit 1 ;;
      package) echo "No module named httpx.__main__; 'httpx' is a package" >&2; exit 1 ;;
      silent) exit 1 ;;
    esac
    exit 0 ;;
  --run-module*) exit 0 ;;
  "gateway run --listen 127.0.0.1:"*)
    CALLS=$(dirname "$(dirname "$0")")/calls
    [ "$HERMES_HOME" = "$HOME/.hermes" ] && [ "$HOME" != "$(dirname "$CALLS")/home" ] || exit 1
    [ -z "${HOST_MARKER:-}" ] && [ -d "$HERMES_GATEWAY_LOCK_DIR" ] || exit 1
    [ -f "$HERMES_HOME/plugins/hejo_app/plugin.yaml" ] && [ "${4##*:}" != 9119 ] || exit 1
    grep -q 'default: hejo-fake' "$HERMES_HOME/config.yaml" || exit 1
    grep -Eq '^  base_url: http://127\.0\.0\.1:[0-9]+/v1$' "$HERMES_HOME/config.yaml" || exit 1
    echo gateway >> "$CALLS"
    exec sleep 15 ;;
esac
echo "$*" >> "$CALLS"
case "$*" in
  "-p default plugins enable hejo_app") test -f "$HERMES_HOME/plugins/hejo_app/plugin.yaml" ;;
  "-p mei plugins list --json") echo '[{"name":"hejo","status":"disabled"}]' ;;
  "-p "*' plugins list --json') echo '[{"name":"hejo","status":"enabled"},{"name":"conduit_push","status":"enabled"}]' ;;
  "-p default plugins disable hejo") exit 0 ;;
  "-p kai plugins disable hejo") exit "${DISABLE_RC:-0}" ;;
  *) exit 10 ;;
esac
STUB
cat > "$T/bin/curl" <<'STUB'
#!/bin/bash
grep -qx gateway "$CALLS" || exit 1
case "$*" in
  */api/status) echo '{"auth_required":true}' ;;
  */health) echo 401 ;;
  */login) echo 200 ;;
  *) exit 1 ;;
esac
STUB
cat > "$T/bin/swift" <<'STUB'
#!/bin/bash
test -n "$HEJO_E2E_PASSWORD" && echo swift >> "$CALLS"
STUB
chmod +x "$T/bin/"*
fail=0
for probe in missing package silent unavailable; do
  bin=$HERMES_BIN
  if [ "$probe" = unavailable ]; then bin="$T/bin/absent"; fi
  rc=0
  PROBE="$probe" HERMES_BIN="$bin" bash "$HERE/check-deps.sh" > "$T/out" 2>&1 || rc=$?
  case "$probe" in
    package) [ "$rc" = 0 ] && grep -qx '있음: httpx' "$T/out" ;;
    missing) [ "$rc" = 1 ] && grep -qx '없음: httpx' "$T/out" ;;
    *) [ "$rc" = 1 ] && grep -q 'Hermes 모듈 확인 실패' "$T/out" && ! grep -qx '있음: httpx' "$T/out" ;;
  esac && echo "통과: 모듈 확인 $probe" || { echo "실패: 모듈 확인 $probe"; fail=1; }
done
if bash "$HERE/install.sh" > "$T/out" 2>&1 &&
   grep -qx -- '-p default plugins disable hejo' "$CALLS" &&
   grep -qx -- '-p kai plugins disable hejo' "$CALLS" &&
   ! grep -Eq 'mei plugins disable|conduit_push|empty plugins' "$CALLS" &&
   [ -f "$HERMES_HOME/plugins/hejo/plugin.yaml" ] && [ -d "$HERMES_HOME/plugins/conduit_push" ]; then
  echo "통과: 기본·이름 있는 프로필에서 활성 hejo만 끄고 파일 보존"
else echo "실패: 설치·프로필별 비활성화"; fail=1; fi
if diff -r -x .vault-staff-v1 "$HERMES_HOME/plugins/hejo_app" "$KAI" > /dev/null &&
   [ "$(cat "$KAI/.vault-staff-v1")" = cli ] && [ ! -e "$HERMES_HOME/plugins/hejo_app/.vault-staff-v1" ] &&
   [ "$(ls -A "$MEI")" = plugin.yaml ] && [ ! -e "$HERMES_HOME/profiles/empty/plugins" ]; then
  echo "통과: 직원의 전체 사본만 본체와 같은 커밋으로 교체"
else echo "실패: 직원 사본 교체"; fail=1; fi
# 직원 사본 하나가 링크면 본체도 바꾸지 않고 멈춘다.
mkdir -p "$HERMES_HOME/profiles/mei-link/plugins"; ln -s "$KAI" "$HERMES_HOME/profiles/mei-link/plugins/hejo_app"
echo before > "$HERMES_HOME/plugins/hejo_app/.installed-commit"
if ! bash "$HERE/install.sh" > "$T/out" 2>&1 && grep -q '심볼릭 링크' "$T/out" &&
   [ "$(cat "$HERMES_HOME/plugins/hejo_app/.installed-commit")" = before ]; then
  echo "통과: 직원 사본이 링크면 아무것도 바꾸지 않고 중단"
else echo "실패: 링크인 직원 사본 확인"; fail=1; fi
rm -r "$HERMES_HOME/profiles/mei-link"
rc=0
DISABLE_RC=7 bash "$HERE/install.sh" > "$T/out" 2>&1 || rc=$?
if [ "$rc" -ne 7 ] || grep -q 'service.sh install' "$T/out"; then
  echo "실패: 비활성화 실패가 설치 성공으로 표시됨"; fail=1
else echo "통과: 비활성화 실패 시 설치 중단"; fi
if HOST_MARKER=forbidden bash "$HERE/e2e-gate.sh" > "$T/out" 2>&1 && grep -qx swift "$CALLS"; then
  echo "통과: 임시 홈·임의 포트의 게이트웨이에서 게이트 확인 후 Swift 호출"
else echo "실패: 임시 게이트웨이 호출"; fail=1; fi
exit "$fail"
