#!/usr/bin/env bash
# 웹앱 /api/status 와 플러그인 /api/plugins/hejo_app/health 를 확인한다. 토큰 값은 출력하지 않는다.
#   bash scripts/hermes/health.sh [대기초]   (기본 60초까지 기다림)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need curl

WAIT=${1:-60}
i=0
until curl -fsS --max-time 3 "$HEJO_BASE_URL/api/status" >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -le "$WAIT" ] || die "웹앱이 $WAIT 초 안에 응답하지 않았다($HEJO_BASE_URL/api/status)"
  sleep 1
done
echo "status: $(curl -fsS --max-time 5 "$HEJO_BASE_URL/api/status" | python3 -c 'import json,sys; d=json.load(sys.stdin); print({k:d.get(k) for k in ("version","auth_required","overall")})')"

TOKEN=$(hejo_token)
[ -n "$TOKEN" ] || die "웹앱 HTML에서 루프백 세션 토큰을 읽지 못했다(게이트 모드이거나 SPA가 없음)"
code=$(curl -sS -o /tmp/hejo-health.$$ -w '%{http_code}' --max-time 10 -H "X-Hermes-Session-Token: $TOKEN" "$HEJO_BASE_URL/api/plugins/$HEJO_PLUGIN_NAME/health" || true)
echo "health: HTTP $code"
python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])),ensure_ascii=False))' "/tmp/hejo-health.$$" 2>/dev/null || head -c 300 "/tmp/hejo-health.$$"
rm -f "/tmp/hejo-health.$$"
[ "$code" = "200" ]
