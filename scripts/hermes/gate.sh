#!/usr/bin/env bash
# 게이트 모드(다른 Mac에서 Tailscale HTTPS로 접속) 켜기·끄기·점검. 비밀번호·해시·호스트 이름을 화면·로그에 남기지 않는다.
#   bash scripts/hermes/gate.sh hash
#   bash scripts/hermes/gate.sh enable --credentials-file <파일(권한 600)>
#   bash scripts/hermes/gate.sh status | probe
#   (disable 은 거부한다: HEJO는 비밀번호 로그인만 지원한다. 노출 중단은 service.sh uninstall, 전체 되돌리기는 rollback.sh)
# 설정은 우리 LaunchAgent 프로세스에만 환경 변수로 준다($HERMES_HOME/hejo_app/gate.env). config.yaml·Tailscale 설정은 바꾸지 않는다.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
GATE_ENV="$HERMES_HOME/hejo_app/gate.env"
K_USER=HERMES_DASHBOARD_BASIC_AUTH_USERNAME
K_HASH=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH
K_PLAIN=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD
K_SECRET=HERMES_DASHBOARD_BASIC_AUTH_SECRET
K_URL=HERMES_DASHBOARD_PUBLIC_URL

file_mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }

ts_bin() {
  if command -v tailscale >/dev/null 2>&1; then command -v tailscale
  elif [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then echo /Applications/Tailscale.app/Contents/MacOS/Tailscale
  else return 1; fi
}

# tailnet 이름(Self.DNSName, 끝 점 제거)을 표준 출력으로 낸다. 호출자는 화면에 찍지 않는다.
ts_name() {
  local ts; ts=$(ts_bin) || return 1
  "$ts" status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null
}

# 출력에 호스트 이름이 섞이면 <host>로 가린다(표준 입력 -> 표준 출력).
mask_host() { local n="${1:-}"; if [ -n "$n" ]; then sed "s/$(printf '%s' "$n" | sed 's/[.[\*^$/]/\\&/g')/<host>/g"; else cat; fi; }

# serve 설정 점검: 통과하면 0. 아니면 이유와 직접 할 명령을 출력하고 1. (serve는 만들지 않는다)
check_serve() {
  local name="$1" ts out rc=0
  ts=$(ts_bin) || { echo "tailscale 명령이 없다" >&2; return 1; }
  out=$("$ts" serve status --json 2>/dev/null) || out='{}'
  printf '%s' "$out" | python3 -c '
import json, sys
name, port = sys.argv[1], sys.argv[2]
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
key = name + ":" + port
tcp = (d.get("TCP") or {}).get(port) or {}
web = (d.get("Web") or {}).get(key) or {}
fun = (d.get("AllowFunnel") or {}).get(key)
if fun:
    print("중단: 이 포트(" + port + ")에 Funnel(인터넷 공개)이 켜져 있다. 직접 끈다: tailscale funnel --https=" + port + " off")
    sys.exit(1)
if not tcp.get("HTTPS") or not web:
    print("중단: tailscale serve에 HTTPS " + port + " 매핑이 없다. 직접 만든다: tailscale serve --bg --https=" + port + " http://127.0.0.1:" + port)
    sys.exit(1)
targets = [(h or {}).get("Proxy", "") for h in (web.get("Handlers") or {}).values()]
ok = ("http://127.0.0.1:" + port, "http://localhost:" + port)
if not targets or any(t.rstrip("/") not in ok for t in targets):
    print("중단: HTTPS " + port + " 매핑이 127.0.0.1:" + port + " 로 넘기지 않는다. 직접 고친다: tailscale serve --bg --https=" + port + " http://127.0.0.1:" + port)
    sys.exit(1)
print("serve 매핑 확인: https://<host>:" + port + " -> 127.0.0.1:" + port + " (tailnet 전용, Funnel 없음)")
' "$name" "$HEJO_PORT" || rc=$?
  return "$rc"
}

# 대시보드 /api/status 의 auth_required 값(true/false)을 낸다. 응답이 없으면 빈 문자열.
auth_required() {
  curl -fsS --max-time 3 "$HEJO_BASE_URL/api/status" 2>/dev/null \
    | python3 -c 'import json,sys; print(str(bool(json.load(sys.stdin).get("auth_required"))).lower())' 2>/dev/null || true
}

cmd_hash() {
  local p1 p2
  if [ -t 0 ]; then printf '비밀번호: ' >&2; fi
  IFS= read -r -s p1 || true
  if [ -t 0 ]; then printf '\n다시 입력: ' >&2; fi
  IFS= read -r -s p2 || true
  if [ -t 0 ]; then printf '\n' >&2; fi
  [ -n "$p1" ] || die "비밀번호가 비어 있다"
  [ "$p1" = "$p2" ] || die "두 입력이 다르다"
  [ "${#p1}" -ge 8 ] || die "비밀번호는 8자 이상이어야 한다"
  # 비밀번호는 파이프(표준 입력)로만 넘긴다. 인자·환경 변수에 두지 않는다.
  printf '%s' "$p1" | python3 -I -c '
import base64, hashlib, secrets, sys
pw = sys.stdin.read().encode("utf-8")
salt = secrets.token_bytes(16)
dk = hashlib.scrypt(pw, salt=salt, n=16384, r=8, p=1, dklen=32, maxmem=0)
print("HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=scrypt$16384$8$1$%s$%s" % (base64.b64encode(salt).decode(), base64.b64encode(dk).decode()))
'
  p1=; p2=
}

# 자격 파일 검증 후 gate.env 내용을 표준 출력으로 낸다. 값은 화면에 나오지 않게 호출자가 파일로 받는다.
# 이 스크립트가 맡은 네 값(OWNED)은 작은따옴표로 감싼 KEY='값' 줄로 새로 쓰고, 기존 gate.env의 다른 줄(백업 볼륨·가계부 포트 등)은 글자 그대로 옮긴다.
# 인자: 자격 파일, 공개 주소, 기존 gate.env(없으면 빈 문자열)
render_gate_env() {
  python3 -I -c '
import re, secrets, sys
cred, url, old = sys.argv[1], sys.argv[2], sys.argv[3]
OWNED = ("HERMES_DASHBOARD_PUBLIC_URL", "HERMES_DASHBOARD_BASIC_AUTH_USERNAME",
         "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH", "HERMES_DASHBOARD_BASIC_AUTH_SECRET")
def parse(lines):
    out = {}
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        line = re.sub(r"^export\s+", "", line)
        if "=" not in line:
            sys.exit("자격 파일에 KEY=VALUE 가 아닌 줄이 있다")
        k, v = line.split("=", 1)
        if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"\x27":
            v = v[1:-1]
        out[k.strip()] = v
    return out
c = parse(open(cred, encoding="utf-8"))
if "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD" in c:
    sys.exit("비밀번호 평문 변수(HERMES_DASHBOARD_BASIC_AUTH_PASSWORD)는 허용하지 않는다. gate.sh hash 로 해시를 만든다")
if set(c) - set(OWNED[1:]):
    sys.exit("자격 파일에 허용하지 않는 변수가 있다(허용: USERNAME, PASSWORD_HASH, SECRET)")
user = c.get("HERMES_DASHBOARD_BASIC_AUTH_USERNAME", "")
h = c.get("HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH", "")
if not user:
    sys.exit("자격 파일에 HERMES_DASHBOARD_BASIC_AUTH_USERNAME 이 없다")
if not h.startswith("scrypt$") or len(h.split("$")) != 6:
    sys.exit("자격 파일의 HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH 가 scrypt$... 형식이 아니다")
own, rest = [], []
if old:
    for raw in open(old, encoding="utf-8", errors="surrogateescape", newline=""):
        name = re.match(r"\s*(?:export\s+)?(\w+)=", raw)
        (own if name and name[1] in OWNED else rest).append(raw)
secret = c.get(OWNED[3]) or parse(own).get(OWNED[3]) or secrets.token_hex(32)
values = (url, user, h, secret)
for v in values:
    if any(ch in v for ch in "\x27\n\r\x00"):
        sys.exit("값에 작은따옴표나 줄바꿈이 들어 있다")
sys.stdout.reconfigure(encoding="utf-8", errors="surrogateescape")
for k, v in zip(OWNED, values):
    print("%s=\x27%s\x27" % (k, v))
sys.stdout.writelines(rest)
' "$@"
}

cmd_disable() {
  # 게이트를 끄는 것은 지원하지 않는다: HEJO는 비밀번호 로그인(게이트 모드)만 지원하고(계약 1.2절) 앱은 게이트가 꺼진 Hermes에 접속하지 않는다.
  # 게이트 없이 서비스를 다시 등록하면 인증 없는 웹앱만 남는다. 노출을 멈추려면 서비스를 내리고, 전체 되돌리기는 rollback.sh를 쓴다.
  echo "거부: HEJO는 비밀번호 로그인(게이트 모드)만 지원하므로 게이트를 끄지 않는다(아무것도 바꾸지 않았다)." >&2
  echo "  웹앱 노출을 멈추려면: bash scripts/hermes/service.sh uninstall" >&2
  echo "  HEJO를 모두 되돌리려면: bash scripts/hermes/rollback.sh --yes" >&2
  echo "  자격을 바꾸려면: bash scripts/hermes/gate.sh enable --credentials-file <새 파일>" >&2
  return 2
}

cmd_enable() {
  local cred=
  while [ $# -gt 0 ]; do
    case "$1" in
      --credentials-file) [ $# -ge 2 ] || die "--credentials-file 에 경로가 필요하다"; cred="$2"; shift 2 ;;
      *) die "알 수 없는 인자: $1" ;;
    esac
  done
  [ -n "$cred" ] || die "사용법: gate.sh enable --credentials-file <파일>"
  [ -f "$cred" ] || die "자격 파일이 없다"
  [ "$(file_mode "$cred")" = 600 ] || die "자격 파일 권한이 600이 아니다: chmod 600 <파일>"
  need curl; need python3

  local name url tmp
  name=$(ts_name) || die "tailscale status 에서 이 호스트의 이름을 얻지 못했다"
  [ -n "$name" ] || die "tailnet 이름이 비어 있다"
  url="https://$name:$HEJO_PORT"
  echo "공개 주소: https://<host>:$HEJO_PORT"

  check_serve "$name" || exit 1

  mkdir -p "$HERMES_HOME/hejo_app"
  tmp=$(mktemp "$HERMES_HOME/hejo_app/.gate.env.XXXXXX")
  chmod 600 "$tmp"
  local old= backup=
  if [ -f "$GATE_ENV" ]; then
    old="$GATE_ENV"
    backup=$(mktemp "$HERMES_HOME/hejo_app/.gate.env.prev.XXXXXX"); chmod 600 "$backup"; cp -p "$GATE_ENV" "$backup"
  fi
  if ! render_gate_env "$cred" "$url" "$old" > "$tmp"; then
    rm -f "$tmp" ${backup:+"$backup"}; exit 1
  fi
  mv -f "$tmp" "$GATE_ENV"
  chmod 600 "$GATE_ENV"
  echo "gate.env 작성됨(권한 600)"

  local fail=
  if ! bash "$SCRIPT_DIR/service.sh" install; then
    fail="서비스 등록에 실패했다"
  else
    local i=0 ar=
    while [ "$i" -lt 30 ]; do
      ar=$(auth_required)
      [ -n "$ar" ] && break
      i=$((i + 1)); sleep 1
    done
    if [ -z "$ar" ]; then
      fail="30초 안에 /api/status 응답이 없다(로그: $HEJO_SERVICE_LOG 의 마지막 줄을 직접 확인)"
    elif [ "$ar" != true ]; then
      fail="/api/status 의 auth_required 가 true 가 아니다(게이트가 켜지지 않음)"
    fi
  fi
  if [ -n "$fail" ]; then
    echo "실패: $fail" >&2
    # 자동 되돌림(루프백 서비스는 만들지 않는다): 이전 게이트 설정이 있었으면 그것으로 되돌려 다시 등록하고, 없었으면 서비스를 내린다.
    if [ -n "$backup" ]; then
      echo "자동 되돌림: 이전 gate.env 로 복원하고 서비스를 다시 등록한다" >&2
      mv -f "$backup" "$GATE_ENV"; chmod 600 "$GATE_ENV"
      bash "$SCRIPT_DIR/service.sh" install >&2 || echo "다시 등록도 실패했다. 직접: bash scripts/hermes/service.sh install" >&2
    else
      echo "자동 되돌림: 새 gate.env 를 지우고 서비스를 내린다(게이트 없는 서비스는 두지 않는다)" >&2
      rm -f "$GATE_ENV"
      bash "$SCRIPT_DIR/service.sh" uninstall >&2 || echo "서비스 해제도 실패했다. 직접: bash scripts/hermes/service.sh uninstall" >&2
    fi
    exit 1
  fi
  [ -z "$backup" ] || rm -f "$backup"
  echo "게이트 모드 켜짐: /api/status auth_required=true. 다음: bash scripts/hermes/gate.sh probe"
}

cmd_status() {
  if [ -f "$GATE_ENV" ]; then
    echo "gate.env: 있음(권한 $(file_mode "$GATE_ENV"))"
    local k
    for k in $K_URL $K_USER $K_HASH $K_SECRET; do
      if grep -q "^$k=" "$GATE_ENV"; then echo "  $k: 설정됨"; else echo "  $k: 없음"; fi
    done
  else
    echo "gate.env: 없음"
  fi
  local ar; ar=$(auth_required)
  echo "모드(/api/status auth_required): ${ar:-응답 없음}"
  local name; name=$(ts_name 2>/dev/null || true)
  if [ -z "$name" ]; then echo "tailscale: 이름을 읽지 못했다"; return 0; fi
  local out rc=0
  out=$(check_serve "$name" 2>&1) || rc=$?
  printf '%s\n' "$out" | mask_host "$name"
  if [ "$rc" -eq 0 ]; then echo "serve 매핑: 있음, Funnel: 없음"; fi
}

cmd_probe() {
  need curl
  local name; name=$(ts_name) || die "tailscale status 에서 이름을 얻지 못했다"
  [ -n "$name" ] || die "tailnet 이름이 비어 있다"
  local base="https://$name:$HEJO_PORT" bad=0 c
  echo "대상: https://<host>:$HEJO_PORT"
  c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$base/api/plugins/$HEJO_PLUGIN_NAME/health" 2>/dev/null || true)
  echo "GET /api/plugins/$HEJO_PLUGIN_NAME/health (비인증): HTTP ${c:-000} (기대 401)"
  [ "$c" = 401 ] || bad=1
  c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$base/login" 2>/dev/null || true)
  echo "GET /login: HTTP ${c:-000} (기대 200)"
  [ "$c" = 200 ] || bad=1
  if [ "$bad" -eq 0 ]; then echo "probe 통과"; else echo "probe 실패" >&2; return 1; fi
}

case "${1:-}" in
  hash) cmd_hash ;;
  enable) shift; cmd_enable "$@" ;;
  disable) cmd_disable || exit $? ;;
  status) cmd_status ;;
  probe) cmd_probe ;;
  *) echo "사용법: gate.sh hash | enable --credentials-file <파일> | status | probe (disable 은 거부)" >&2; exit 2 ;;
esac
