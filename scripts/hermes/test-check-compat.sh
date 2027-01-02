#!/usr/bin/env bash
# 업데이트 전 호환 검사기의 자체 시험(REQ-HV15-06 AC-02·AC-03·AC-04). 네트워크·실제 Hermes 없이 돈다.
#
#   bash scripts/hermes/test-check-compat.sh
#
# 1. 선언 파일대로 공개 이름·메서드·장부·소스를 갖춘 가짜 후보 트리를 임시 폴더에 만든다.
# 2. 그대로의 선언 파일 → 정적 검사 종료 0. 이때 정적 검사기는 감사 훅 아래에서 돌아 실제 ~/.hermes를 열면 즉시 실패한다.
#    선택 CLI(`machines list·test --json`)가 있는 후보와 없는 후보 모두 종료 0이고 있음·없음이 보고된다.
# 3. 선언 파일 사본에 없는 메서드(필수)·비공개 import를 넣으면 → 종료 1, 그 두 항목이 FAIL로 보고된다(값·경로 없이).
# 4. `check-compat.sh --hermes-src <가짜 후보> --static-only` → 종료 0, Hermes 프로세스를 띄우지 않고, 임시 폴더를 남기지 않고, 포트 9119를 건드리지 않는다.
# 종료 코드: 0 전부 통과, 1 실패.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
T="$(mktemp -d /tmp/hcct.XXXXXX)"
trap 'rm -rf "$T"' EXIT INT TERM
FAILS=0
pass() { echo "통과: $1"; }
fail() { echo "실패: $1" >&2; FAILS=$((FAILS + 1)); }

python3 -I - "$ROOT/plugin/hejo_app/hermes_surface.json" "$T/cand" <<'PY'
import json, sys
from pathlib import Path
surface, out = json.load(open(sys.argv[1])), Path(sys.argv[2])
entries = sorted({f"{i['module']}:{i['name']}" for i in surface["imports"]} | {"hermes_cli.chat_launch:hermes_command"})
(out / "hermes_cli/data").mkdir(parents=True)
(out / "hermes_cli/data/plugin_api.json").write_text(json.dumps({"groups": [{"source": "fake", "entries": entries}]}))
for entry in entries:
    module, name = entry.split(":")
    path = out.joinpath(*module.split(".")).with_suffix(".py")
    path.parent.mkdir(parents=True, exist_ok=True)
    for parent in [path.parent, *path.parent.parents]:
        if parent == out:
            break
        (parent / "__init__.py").touch()
    with path.open("a") as fh:
        fh.write(f"{name} = None\n")
open_schema = {"type": "object"}
methods = [{"name": m["name"], "params": [{"name": "params", "schema": open_schema}]} for m in surface["gateway"]["methods"]]
(out / "apps/shared/src").mkdir(parents=True)
(out / "apps/shared/src/gateway-contract.openrpc.json").write_text(json.dumps({"methods": methods, "x-canonical-methods": [], "components": {"schemas": {}}}))
ledger = [{"handler": m["name"], "kind": "rpc", "decision": "authority" if m["required"] else "undecided"} for m in surface["gateway"]["methods"]]
(out / "tests/hermes_cli").mkdir(parents=True)
(out / "tests/hermes_cli/serve_handler_ledger.json").write_text(json.dumps({"handlers": ledger}))
(out / "gateway").mkdir()
caps = ", ".join(f"'{c}'" for c in surface["gateway"]["required_capabilities"])
(out / "gateway/contract.py").write_text(f"PROTOCOL = '{surface['gateway']['protocol']}'\nCAPS = [{caps}]\n")
(out / "tui_gateway").mkdir()
(out / "tui_gateway/__init__.py").touch()
(out / "hermes_cli/subcommands").mkdir(parents=True, exist_ok=True)
(out / "hermes_cli/subcommands/gateway.py").write_text('SUB = ("attach", "--json")\n')
(out / "hermes_cli/subcommands/memory.py").write_text('SUB = ("reset", "off")\n')
chat = out / "hermes_cli/chat_launch.py"
chat.write_text(chat.read_text().replace("hermes_command = None", "def hermes_command(args=()):\n    return []"))
PY

# 2) 그대로: 종료 0, 실제 ~/.hermes를 열지 않는다(감사 훅)
GUARD="$T/guard.py"
cat > "$GUARD" <<'PY'
import os, runpy, sys
real = os.path.realpath(os.path.join(os.path.expanduser("~"), ".hermes"))
def hook(event, args):
    if event in ("open", "os.listdir", "os.scandir") and args and isinstance(args[0], (str, bytes, os.PathLike)):
        path = os.path.realpath(os.fsdecode(args[0]))
        if path == real or path.startswith(real + os.sep):
            sys.stderr.write("REAL_HERMES_ACCESS\n"); os._exit(9)
sys.addaudithook(hook)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
OUT="$(python3 -I "$GUARD" "$HERE/check_compat.py" static --hermes-src "$T/cand" --surface "$ROOT/plugin/hejo_app/hermes_surface.json" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && pass "그대로의 선언 파일: 정적 검사 종료 0" || { fail "그대로의 선언 파일: 종료 $RC"; echo "$OUT" | grep '^FAIL' >&2; }
echo "$OUT" | grep -q REAL_HERMES_ACCESS && fail "정적 검사가 실제 ~/.hermes를 열었다" || pass "정적 검사 중 실제 ~/.hermes 접근 0건(감사 훅)"

# 2-1) 선택 CLI(machines list·test --json): 없거나 일부만 있어도 종료 0이고, 하위 명령과 --json을 각각 본다.
machines_case() { # <설명> <list 기대> <test 기대>. 후보 소스는 $T/cand에 미리 만든다
  local out rc
  out="$(python3 -I "$GUARD" "$HERE/check_compat.py" static --hermes-src "$T/cand" --surface "$ROOT/plugin/hejo_app/hermes_surface.json" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && grep -qxF "PASS cli machines list --json: $2(선택)" <<< "$out" &&
     grep -qxF "PASS cli machines test --json: $3(선택)" <<< "$out" && grep -qxF "PASS cli gateway attach --json" <<< "$out"; then
    pass "선택 CLI $1: 종료 0, list $2·test $3"
  else
    fail "선택 CLI $1: 종료 $rc 또는 보고 불일치"; grep ' cli ' <<< "$out" >&2
  fi
}
machines_case "명령 없는 후보" 없음 없음
MACHINES_CMD="$T/cand/hermes_cli/machines_cmd.py"
cat > "$MACHINES_CMD" <<'PY'
def register_cli(parser):
    from hermes_cli.subcommands._shared import add_json_flag
    subs = parser.add_subparsers(dest="machines_action")
    p_list = subs.add_parser("list", aliases=["ls"])
    add_json_flag(p_list, "Output JSON")
    p_test = subs.add_parser("test", aliases=["check"])
    p_test.add_argument("name", nargs="?")
    p_test.add_argument("--json", action="store_true")
PY
machines_case "machines 등록이 없는 후보" 없음 없음
cat > "$T/cand/hermes_cli/subcommands/machines.py" <<'PY'
def build_machines_parser(subparsers):
    machines_parser = subparsers.add_parser("machines", help="Saved machines")
PY
machines_case "명령 있는 후보" 있음 있음
cat > "$MACHINES_CMD" <<'PY'
def register_cli(parser):
    subs = parser.add_subparsers(dest="machines_action")
    p = subs.add_parser("list")
    add_json_flag(p, "Output JSON")
    p = subs.add_parser("test")
    p.add_argument("name", nargs="?")
    p = subs.add_parser("add")
    add_json_flag(p, "Output JSON")
PY
machines_case "test에 --json이 없는 후보" 있음 없음
cat > "$MACHINES_CMD" <<'PY'
def register_cli(parser):
    subs = parser.add_subparsers(dest="machines_action")
    p_test = subs.add_parser("test")
    add_json_flag(p_test, "Output JSON")
PY
machines_case "list가 없는 후보" 없음 있음
echo '# "machines" "list" "test" --json' > "$MACHINES_CMD"
machines_case "파일만 있는 후보" 없음 없음
echo 'def register_cli(:' > "$MACHINES_CMD"
machines_case "읽을 수 없는 후보" 없음 없음
rm "$MACHINES_CMD" "$T/cand/hermes_cli/subcommands/machines.py"

# 3) 사본에 없는 메서드·비공개 import → 종료 1과 실패 항목
python3 -I - "$ROOT/plugin/hejo_app/hermes_surface.json" "$T/bad.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["imports"].append({"module": "hermes_cli.profiles", "name": "get_profile_dir", "required": True})
s["gateway"]["methods"].append({"name": "session.no_such_method", "required": True, "sample_params": {}})
json.dump(s, open(sys.argv[2], "w"))
PY
OUT="$(python3 -I "$HERE/check_compat.py" static --hermes-src "$T/cand" --surface "$T/bad.json" 2>&1)"; RC=$?
[ "$RC" -eq 1 ] && pass "어긋난 사본: 종료 1" || fail "어긋난 사본: 종료 $RC"
echo "$OUT" | grep -q '^FAIL import hermes_cli.profiles:get_profile_dir: 공개 API 목록' && pass "비공개 import가 실패 항목으로 보고됨" || fail "비공개 import 실패 항목 없음"
echo "$OUT" | grep -q '^FAIL method session.no_such_method 명세: OpenRPC 명세에 없음' && pass "없는 필수 메서드가 실패 항목으로 보고됨" || fail "없는 메서드 실패 항목 없음"
echo "$OUT" | grep -q "$T" && fail "보고서에 임시 경로가 나왔다" || pass "보고서에 경로 없음"

# 4) --static-only: Hermes 실행 없음, 임시 폴더 잔여 없음, 9119 그대로
before_tmp=$(ls -d /tmp/hcc.* 2>/dev/null | wc -l | tr -d ' ')
before_9119=$(lsof -nP -iTCP:9119 -sTCP:LISTEN 2>/dev/null | wc -l | tr -d ' ')
bash "$HERE/check-compat.sh" --hermes-src "$T/cand" --static-only --report "$T/report.txt" > "$T/static.out" 2>&1 &
pid=$!
seen=0
while kill -0 "$pid" 2>/dev/null; do
  # 이 실행이 띄운 Hermes만 본다(호스트에서 도는 다른 Hermes는 세지 않는다): 후보 설치본·임시 가상 환경·임시 홈의 프로세스
  pgrep -f "$T/cand/\.hermes/bin|/tmp/hcc\.[A-Za-z0-9]+/(venv|h/)" >/dev/null 2>&1 && seen=1
  sleep 0.1
done
wait "$pid"; RC=$?
[ "$RC" -eq 0 ] && pass "--static-only: 종료 0" || { fail "--static-only: 종료 $RC"; tail -5 "$T/static.out" >&2; }
[ "$seen" -eq 0 ] && pass "--static-only: Hermes 프로세스를 띄우지 않음(프로세스 목록 0.1초 간격)" || fail "--static-only 중 Hermes 프로세스가 보였다"
grep -q "실제 시험 준비" "$T/report.txt" && fail "--static-only인데 실제 시험 단계가 있다" || pass "--static-only: 실제 시험 단계 없음"
after_tmp=$(ls -d /tmp/hcc.* 2>/dev/null | wc -l | tr -d ' ')
[ "$after_tmp" -eq "$before_tmp" ] && pass "임시 폴더 잔여 0(trap)" || fail "임시 폴더가 남았다($before_tmp → $after_tmp)"
after_9119=$(lsof -nP -iTCP:9119 -sTCP:LISTEN 2>/dev/null | wc -l | tr -d ' ')
[ "$after_9119" -eq "$before_9119" ] && pass "포트 9119 변화 없음" || fail "포트 9119 상태가 바뀌었다"
grep -n "9119" "$HERE/check-compat.sh" | grep -v '^\s*#' | grep -qv 'GP" = "9119"\|9119를 쓰지\|9119는 쓰지\|포트 9119' && fail "검사기가 9119를 쓴다" || pass "검사기 설정에 9119 없음(임의 포트, 9119가 나오면 다시 고른다)"

# 5) 후보 필수 파일이 없으면 정적 검사를 중단하고 경로 없이 실패를 보고한다.
mkdir "$T/empty"
bash "$HERE/check-compat.sh" --hermes-ref v1.0.2 --hermes-src "$T/empty" --static-only --report "$T/empty.txt" > "$T/empty.out" 2>&1
RC=$?
[ "$RC" -eq 1 ] && pass "빈 후보: 종료 1" || fail "빈 후보: 종료 $RC"
if grep -q '^FAIL .*plugin_api.json' "$T/empty.txt" && grep -q '^RESULT FAIL' "$T/empty.out" &&
   ! grep -Eq "$T|Traceback|RESULT PASS" "$T/empty.txt" "$T/empty.out"; then
  pass "빈 후보: 경로 없이 누락 파일과 실패 보고"
else
  fail "빈 후보: 실패 항목 누락 또는 경로 노출"
fi

# 6) FAIL 행 없이 중단된 검사와 후보가 남긴 원문은 보고서·콘솔·진단 요약에서 분리한다.
(
  python3() {
    echo 'PASS 중단 전 항목'
    echo 'ticket=fixture-out ws://localhost/fixture-url'
    echo 'Bearer fixture-token password=fixture-password' >&2
    return 17
  }
  export -f python3
  bash "$HERE/check-compat.sh" --hermes-src "$T/cand" --static-only --report "$T/crash.txt" --log-dir "$T/log"
) > "$T/crash.out" 2>&1
RC=$?
if [ "$RC" -eq 1 ] && grep -q '^FAIL .*17' "$T/crash.out" && grep -q '^RESULT FAIL' "$T/crash.txt" &&
   grep -q '^RESULT FAIL' "$T/log/diagnostics.log" && ! grep -ERq "$T|fixture-" "$T/crash.out" "$T/crash.txt" "$T/log"; then
  pass "하위 검사 중단: 종료 1, 원문 없이 실패 보고"
else
  fail "하위 검사 중단: 실패 보고 누락 또는 원문 노출"
fi

# 7) 실제 attach 대신 양쪽 스트림에 가짜 자격 증명을 출력하고 실패하는 명령을 쓴다.
OUT="$(python3 -I - "$HERE/check_compat.py" 2>&1 <<'PY'
import runpy, sys, types
chat = types.ModuleType("hermes_cli.chat_launch")
chat.hermes_command = lambda args: [sys.executable, "-c", """
import sys
print("ticket=fixture-out ws://localhost/fixture-url")
print("Bearer fixture-token password=fixture-password", file=sys.stderr)
sys.exit(7)
"""]
sys.modules[chat.__name__] = chat
sys.argv = [sys.argv[1], "attach"]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
)"; RC=$?
[ "$RC" -eq 7 ] && [ -z "$OUT" ] && pass "attach 실패: 출력 없이 종료 코드 전달" || fail "attach 실패 시 원문 노출 또는 코드 유실"

# 설정 변경 직후에는 이전 턴이 완료돼 있어도 새 전달의 답을 기다려야 한다.
if python3 -I - "$HERE/check_compat.py" <<'PY'
import runpy, sys
select = runpy.run_path(sys.argv[1])["completed_reply"]
old = dict(delivery_id="old", author_kind="agent", state="completed")
new = dict(old, delivery_id="new")
assert select([old], "new") is None
assert select([old, dict(new, state="streaming")], "new") is None
assert select([old, new], "new") == new
assert select([old, dict(new, state="failed")], "new") is None
PY
then pass "전달별 완료 응답 구분"; else fail "이전 응답으로 새 턴을 완료 처리"; fi

if HERMES_HOME="$T/home" python3 -IB "$HERE/test_vision_compat.py"; then
  pass "이미지 두 장과 질문 전달 판정"
else
  fail "이미지 두 장과 질문 전달 판정"
fi

# 충돌은 작업 폴더를 만들기 전에 거절해야 한다. 그 뒤의 복제·설치·Hermes 실행도 차단한다.
for option in --hermes-src --static-only --log-dir --vault --vault-rpc-only --agent-tools; do
  args=("$option")
  case "$option" in
    --hermes-src) args+=("$T/cand") ;;
    --log-dir) args+=("$T/learning-log") ;;
  esac
  (
    mktemp() { echo unexpected-mktemp >&2; return 1; }
    export -f mktemp
    HERMES_HOME="$T/home" bash "$HERE/check-compat.sh" --hermes-ref v1.0.6 --learning "${args[@]}"
  ) > "$T/conflict.out" 2>&1
  RC=$?
  if [ "$RC" -eq 2 ] && grep -q '^--learning ' "$T/conflict.out" && ! grep -q unexpected-mktemp "$T/conflict.out"; then
    pass "--learning $option 충돌: 임시 폴더 생성과 Hermes 실행 전 종료 2"
  else
    fail "--learning $option 충돌 처리 실패(종료 $RC)"
  fi
done

if HERMES_HOME="$T/home" python3 -IB "$HERE/test_devroom_compat.py"; then
  pass "개발팀장 도구 결과 분류와 프로필 대조 판정"
else
  fail "개발팀장 도구 결과 분류와 프로필 대조 판정"
fi

for option in --hermes-src --static-only --log-dir --vault --vault-rpc-only --agent-tools --bridge-events --learning; do
  args=("$option")
  case "$option" in
    --hermes-src) args+=("$T/cand") ;;
    --log-dir) args+=("$T/devroom-log") ;;
  esac
  (
    mktemp() { echo unexpected-mktemp >&2; return 1; }
    export -f mktemp
    HERMES_HOME="$T/home" bash "$HERE/check-compat.sh" --hermes-ref v1.0.7 --devroom-profile "${args[@]}"
  ) > "$T/conflict.out" 2>&1
  RC=$?
  if [ "$RC" -eq 2 ] && grep -q '^--devroom-profile ' "$T/conflict.out" && ! grep -q unexpected-mktemp "$T/conflict.out"; then
    pass "--devroom-profile $option 충돌: 임시 폴더 생성과 Hermes 실행 전 종료 2"
  else
    fail "--devroom-profile $option 충돌 처리 실패(종료 $RC)"
  fi
done

if HERMES_HOME="$T/home" python3 -IB "$HERE/test_secret_compat.py" >/dev/null 2>&1; then
  pass "시크릿 대화 검사의 판정과 가짜 모델 각본"
else
  fail "시크릿 대화 검사의 판정과 가짜 모델 각본"
fi

# 나머지 추가 검사도 어느 짝이든 같은 자리에서 거절한다. --vault와 --vault-rpc-only는 같은 검사의 두 방식이라 함께 줄 수 있다.
for first in --vault --vault-rpc-only --agent-tools --bridge-events --skills --follow-up --schedule --secret --secret-rpc-only; do
  BAD=""
  for option in --hermes-src --static-only --log-dir --vault --vault-rpc-only --agent-tools --bridge-events --devroom-profile \
                --learning --skills --follow-up --schedule --secret --secret-rpc-only; do
    case "$first $option" in "$first $first"|"--vault --vault-rpc-only"|"--vault-rpc-only --vault") continue ;; esac
    args=("$option")
    case "$option" in
      --hermes-src) args+=("$T/cand") ;;
      --log-dir) args+=("$T/pair-log") ;;
    esac
    (
      mktemp() { echo unexpected-mktemp >&2; return 1; }
      export -f mktemp
      HERMES_HOME="$T/home" bash "$HERE/check-compat.sh" --hermes-ref v1.0.7 "$first" "${args[@]}"
    ) > "$T/conflict.out" 2>&1
    RC=$?
    { [ "$RC" -eq 2 ] && grep -q -- "^$first " "$T/conflict.out" && ! grep -q unexpected-mktemp "$T/conflict.out"; } ||
      BAD="$BAD $option(종료 $RC)"
  done
  if [ -z "$BAD" ]; then
    pass "$first 충돌: 어느 짝이든 임시 폴더 생성과 Hermes 실행 전 종료 2"
  else
    fail "$first 충돌 처리 실패:$BAD"
  fi
done

# --static-only 없는 --hermes-src는 그 폴더에 설치하고 그 안의 hermes를 실행하게 되므로 작업 폴더를 만들기 전에 거절한다.
for ref in "" v1.0.6; do
  args=(--hermes-src "$T/cand")
  [ -z "$ref" ] || args+=(--hermes-ref "$ref")
  (
    mktemp() { echo unexpected-mktemp >&2; return 1; }
    export -f mktemp
    HERMES_HOME="$T/home" bash "$HERE/check-compat.sh" "${args[@]}"
  ) > "$T/conflict.out" 2>&1
  RC=$?
  if [ "$RC" -eq 2 ] && grep -q '^--hermes-src' "$T/conflict.out" && ! grep -q unexpected-mktemp "$T/conflict.out"; then
    pass "--static-only 없는 --hermes-src${ref:+(--hermes-ref 동반)}: 임시 폴더 생성과 Hermes 실행 전 종료 2"
  else
    fail "--static-only 없는 --hermes-src${ref:+(--hermes-ref 동반)} 처리 실패(종료 $RC)"
  fi
done

if [ "$FAILS" -eq 0 ]; then echo "check-compat self-test 통과"; exit 0; fi
echo "check-compat self-test 실패 ${FAILS}건" >&2; exit 1
