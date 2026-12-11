"""R7: 직원 설정 쓰기 E2E(플러그인 REST). e2e-settings.sh 가 부른다(직접 부르지 않는다).

  e2e_settings.py run     --base URL --home DIR --state FILE [--real | --test-dashboard]
  e2e_settings.py restore --base URL --state FILE

대상 프로필은 상수 TARGET(`hejo-test-1`) 하나뿐이고 바꾸는 인자가 없다. 세션 토큰은 환경 변수 HEJO_E2E_TOKEN 으로만 받는다.
출력 규칙: 설정 값·경로·토큰·이름 값은 쓰지 않는다. 라벨(항목 이름)과 통과/실패, 해시 앞 12자리, 일치/불일치만 쓴다.
종료 코드: 0 통과, 1 단정 실패(복원은 시도함), 2 사용법, 4 가드 실패(아무것도 쓰기 전), 5 복원 실패.
"""
import argparse
import hashlib
import json
import os
import signal
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hejo_rest import Api, error_code, main_guard, say  # noqa: E402

TARGET = "hejo-test-1"
REASONING_VALUES = ["low", "high", "medium", "minimal", "xhigh", "max", "ultra"]  # 쓰기 후보(앞쪽 우선). `none` 은 따로 본다.


class GuardFailure(Exception):
    pass


class AssertionFailure(Exception):
    pass


# ---- 읽기 -----------------------------------------------------------------------------------------------------------
def view(cfg):
    """GET /agents/{p}/config 응답을 비교용으로 단순화한다."""
    appr = cfg.get("approvals") or {}
    return {
        "model": cfg.get("model"),
        "reasoning": cfg.get("reasoning"),
        "mode": appr.get("mode"),
        "timeout": appr.get("timeout"),
        "toolsets": {t["name"]: bool(t["enabled"]) for t in cfg.get("toolsets", [])},
        "configured": {t["name"]: bool(t.get("configured")) for t in cfg.get("toolsets", [])},
        "skills": {s["name"]: bool(s["enabled"]) for s in cfg.get("skills", [])},
    }


def read_view(api):
    status, cfg = api.plugin("GET", "/agents/%s/config" % TARGET)
    if status != 200 or not isinstance(cfg, dict):
        raise AssertionFailure("GET /agents/%s/config 가 200 이 아니다(HTTP %s)" % ("{profile}", status))
    return view(cfg)


def check(cond, label):
    if cond:
        say("통과: %s" % label)
    else:
        say("실패: %s" % label)
        raise AssertionFailure(label)


def same(actual, expected):
    """expected 의 키만 비교한다(model·toolsets 등은 항목별로 호출자가 넣는다)."""
    return all(actual.get(k) == v for k, v in expected.items())


# ---- 상태 파일(권한 600, 원래 값) ----------------------------------------------------------------------------------------
def save_state(path, state):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(state, f)
    os.chmod(path, 0o600)


def load_state(path):
    with open(path) as f:
        return json.load(f)


# ---- 해시(다른 프로필·전역 설정) ----------------------------------------------------------------------------------------
def config_hashes(home):
    """{라벨: sha256 hex 또는 None}. 라벨은 '전역'과 '다른 프로필 #n'(정렬 순서)이라 이름·경로가 새지 않는다. TARGET 은 뺀다."""
    out = {}

    def digest(path):
        try:
            with open(path, "rb") as f:
                return hashlib.sha256(f.read()).hexdigest()
        except OSError:
            return None

    out["전역 설정"] = digest(os.path.join(home, "config.yaml"))
    root = os.path.join(home, "profiles")
    names = sorted(n for n in (os.listdir(root) if os.path.isdir(root) else []) if n != TARGET and os.path.isdir(os.path.join(root, n)))
    for i, name in enumerate(names, 1):
        out["다른 프로필 #%d" % i] = digest(os.path.join(root, name, "config.yaml"))
    return out


def compare_hashes(before, after):
    ok = True
    for label in sorted(set(before) | set(after)):
        b, a = before.get(label), after.get(label)
        match = label in before and label in after and b == a
        say("%s sha256 앞 12자리 %s → %s: %s" % (label, (b or "없음")[:12], (a or "없음")[:12], "일치" if match else "불일치"))
        ok = ok and match
    return ok


# ---- 가드 ---------------------------------------------------------------------------------------------------------------
def guard(api, home, real):
    status, st = api.call("GET", "/api/status")
    if status != 200 or not isinstance(st, dict):
        raise GuardFailure("웹앱이 응답하지 않는다(/api/status HTTP %s)" % status)
    if real and st.get("auth_required"):
        raise GuardFailure("게이트 모드(auth_required: true) 웹앱이다. --real 은 루프백 모드에서만 돈다")
    status, _ = api.plugin("GET", "/health")
    if status != 200:
        raise GuardFailure("플러그인 /health 가 200 이 아니다(HTTP %s). 토큰 또는 플러그인 설치 확인" % status)
    status, agents = api.plugin("GET", "/agents")
    if status != 200 or not isinstance(agents, dict):
        raise GuardFailure("GET /agents 실패(HTTP %s)" % status)
    names = [a.get("profile") for a in agents.get("items", []) if isinstance(a, dict)]
    if TARGET not in names:
        raise GuardFailure("%s 프로필이 없다. 먼저 만들어 둬야 한다(다른 프로필에는 쓰지 않는다)" % TARGET)
    if not os.path.isdir(os.path.join(home, "profiles", TARGET)):
        raise GuardFailure("%s 프로필 폴더가 HERMES_HOME 아래에 없다(웹앱과 HERMES_HOME 이 서로 다른 데이터를 가리킨다)" % TARGET)
    say("가드 통과: 대상은 %s 하나뿐, 다른 프로필 %d개는 읽기(해시)만" % (TARGET, len([n for n in names if n not in (TARGET, "default")])))


# ---- 복원 ---------------------------------------------------------------------------------------------------------------
def restore(api, state):
    """원래 값으로 되돌리고 다시 읽어 확인한다. 성공하면 True."""
    orig = state["original"]
    body = {"approvals": {"mode": orig["mode"], "timeout": orig["timeout"]}}
    if state.get("reasoning_restorable"):
        body["reasoning"] = orig["reasoning"]
    status, _ = api.plugin("PUT", "/agents/%s/config" % TARGET, body)
    ok = status == 200
    for kind, key in (("toolsets", "toolset"), ("skills", "skill")):
        name = state.get(key)
        if name:
            status, _ = api.plugin("PUT", "/agents/%s/%s/%s" % (TARGET, kind, name), {"enabled": orig[kind][name]})
            ok = ok and status == 200
    try:
        now = read_view(api)
    except AssertionFailure:
        return False
    # 모델은 쓰지 않았으니 같아야 한다. 툴셋·스킬 전체 맵도 같아야 한다.
    now = {k: v for k, v in now.items() if k != "configured"}
    return ok and now == orig


# ---- 본 시험 ------------------------------------------------------------------------------------------------------------
def run_steps(api, state, state_path, orig, test_dashboard):
    expected = dict(orig)

    def put_cfg(body, label):
        status, payload = api.plugin("PUT", "/agents/%s/config" % TARGET, body)
        check(status == 200, "%s: PUT /agents/{profile}/config 200 (확인 요구·오류 없음)" % label)
        if isinstance(payload, dict):
            check(view(payload)["mode"] == expected["mode"] and view(payload)["timeout"] == expected["timeout"], "%s: PUT 응답이 새 값을 담음" % label)
        got = read_view(api)
        check(same(got, {k: expected[k] for k in ("model", "reasoning", "mode", "timeout")}), "%s: 다시 읽기 일치(모델 불변 포함)" % label)
        check(got["toolsets"] == expected["toolsets"] and got["skills"] == expected["skills"], "%s: 툴셋·스킬 불변" % label)

    # 1. 승인 모드
    other = "manual" if orig["mode"] != "manual" else "smart"
    modes = [other] + (["off"] if test_dashboard and other != "off" else [])
    for m in modes:
        expected["mode"] = m
        put_cfg({"approvals": {"mode": m}}, "승인 모드 변경" + (" (off)" if m == "off" else ""))
    # 2. 승인 시간 제한
    t = orig["timeout"] + 7 if orig["timeout"] + 7 <= 3600 else orig["timeout"] - 7
    expected["timeout"] = t
    put_cfg({"approvals": {"timeout": t}}, "승인 시간 제한 변경")
    # 3. 추론
    if state["reasoning_restorable"]:
        new = next(v for v in REASONING_VALUES if v != orig["reasoning"])
        expected["reasoning"] = new
        put_cfg({"reasoning": new}, "추론 변경")
        if test_dashboard:
            status, payload = api.plugin("PUT", "/agents/%s/config" % TARGET, {"reasoning": "none"})
            if status == 200:
                expected["reasoning"] = "none"
                check(read_view(api)["reasoning"] == "none", "추론 none(끔) 쓰기 → 다시 읽기 일치")
            elif status == 400 and error_code(payload) == "invalid_value":
                say("건너뜀: 추론 none 쓰기(이 플러그인은 none 을 받지 않는다)")
            else:
                check(False, "추론 none 쓰기 응답 이상(HTTP %s)" % status)
    else:
        say("건너뜀: 추론 변경(원래 값을 되돌리는 쓰기를 플러그인이 받지 않아 쓰지 않는다)")
    # 4. 툴셋 하나
    name = state.get("toolset")
    if name:
        flip = not orig["toolsets"][name]
        status, payload = api.plugin("PUT", "/agents/%s/toolsets/%s" % (TARGET, name), {"enabled": flip})
        check(status == 200 and isinstance(payload, dict) and payload.get("enabled") is flip, "툴셋 하나 켜기/끄기: PUT 응답이 새 값")
        expected["toolsets"] = dict(orig["toolsets"], **{name: flip})
        got = read_view(api)
        check(got["toolsets"] == expected["toolsets"], "툴셋 하나 켜기/끄기: 다시 읽기 일치(다른 툴셋 불변)")
        check(got["skills"] == expected["skills"] and got["mode"] == expected["mode"], "툴셋 쓰기가 스킬·승인 설정을 건드리지 않음")
    else:
        say("건너뜀: 툴셋(연결된 툴셋이 없다)")
    # 5. 스킬 하나
    name = state.get("skill")
    if name:
        flip = not orig["skills"][name]
        status, payload = api.plugin("PUT", "/agents/%s/skills/%s" % (TARGET, name), {"enabled": flip})
        check(status == 200 and isinstance(payload, dict) and payload.get("enabled") is flip, "스킬 하나 켜기/끄기: PUT 응답이 새 값")
        expected["skills"] = dict(orig["skills"], **{name: flip})
        got = read_view(api)
        check(got["skills"] == expected["skills"], "스킬 하나 켜기/끄기: 다시 읽기 일치(다른 스킬 불변)")
        check(got["toolsets"] == expected["toolsets"], "스킬 쓰기가 툴셋을 건드리지 않음")
    else:
        say("건너뜀: 스킬(스킬이 없다)")
    # 6. 모델은 쓰지 않았다: 마지막으로 한 번 더 읽어 원래와 같은지 본다.
    check(read_view(api)["model"] == orig["model"], "모델은 쓰지 않음(읽기만): 원래와 같음")


def cmd_run(args):
    api = Api(args.base)
    guard(api, args.home, args.real)
    orig = read_view(api)
    # 쓰기 대상 항목 고르기(결정적): 연결된 툴셋 중 이름순 첫째, 스킬 이름순 첫째.
    toolset = next((n for n in sorted(orig["toolsets"]) if orig["configured"].get(n)), None)
    skill = next(iter(sorted(orig["skills"])), None)
    # 추론: 되돌리는 쓰기가 받아지는지 원래 값으로 한 번 써 본다(값이 안 바뀌는 쓰기).
    status, _ = api.plugin("PUT", "/agents/%s/config" % TARGET, {"reasoning": orig["reasoning"]})
    reasoning_restorable = status == 200
    if reasoning_restorable:
        check(read_view(api)["reasoning"] == orig["reasoning"], "추론 되돌림 경로 사전 확인(원래 값을 그대로 씀)")
    state = {"original": {k: v for k, v in orig.items() if k != "configured"}, "toolset": toolset, "skill": skill,
             "reasoning_restorable": reasoning_restorable, "dirty": True}
    orig_cmp = state["original"]
    save_state(args.state, state)  # 첫 쓰기 전에 원래 값을 파일에 남긴다(dirty=true)
    say("원래 값을 권한 600 임시 파일에 기록함(값은 출력하지 않음)")
    before = config_hashes(args.home)
    failure = None
    try:
        run_steps(api, state, args.state, orig_cmp, args.test_dashboard)
    except AssertionFailure as exc:
        failure = exc
    except BaseException as exc:  # SIGTERM(SystemExit) 포함: 복원한 뒤 다시 올린다
        failure = exc
    restored = restore(api, state)
    if restored:
        state["dirty"] = False
        save_state(args.state, state)
    say("%s: 원래 값으로 복원 후 다시 읽어 전체 일치" % ("통과" if restored else "실패"))
    hashes_ok = compare_hashes(before, config_hashes(args.home))
    check_ok = hashes_ok
    say("%s: 다른 프로필·전역 설정 파일 불변" % ("통과" if check_ok else "실패"))
    if not restored:
        say("복원 실패: 원래 값 파일을 남겨 둔다(e2e-settings.sh 가 restore 를 다시 시도한다)")
        return 5
    if failure is not None:
        if isinstance(failure, AssertionFailure):
            say("단정 실패: 위 '실패' 줄 확인(복원은 끝남)")
            return 1
        raise failure
    return 0 if check_ok else 1


def cmd_restore(args):
    api = Api(args.base)
    state = load_state(args.state)
    if not state.get("dirty"):
        say("복원할 것 없음(dirty=false)")
        return 0
    ok = restore(api, state)
    if ok:
        state["dirty"] = False
        save_state(args.state, state)
    say("%s: 복원(재시도)" % ("통과" if ok else "실패"))
    return 0 if ok else 5


def main():
    main_guard()
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--base", required=True)
    r.add_argument("--home", required=True)
    r.add_argument("--state", required=True)
    g = r.add_mutually_exclusive_group(required=True)
    g.add_argument("--real", action="store_true")
    g.add_argument("--test-dashboard", action="store_true")
    s = sub.add_parser("restore")
    s.add_argument("--base", required=True)
    s.add_argument("--state", required=True)
    args = ap.parse_args()
    # 종료 신호도 복원을 거치게 한다.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    signal.signal(signal.SIGINT, lambda *_: sys.exit(130))
    try:
        return cmd_run(args) if args.cmd == "run" else cmd_restore(args)
    except GuardFailure as exc:
        say("가드 실패: %s" % exc)
        return 4
    except AssertionFailure as exc:
        say("실패: %s" % exc)
        return 1


if __name__ == "__main__":
    sys.exit(main())
