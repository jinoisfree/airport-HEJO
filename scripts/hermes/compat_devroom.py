"""check-compat.sh --devroom-profile 전용. 공유 게이트웨이에서 개발팀장의 `hejo_devroom` 호출이 프로필 대조로 거절되는지 관측한다.

먼저 기본 직원에 기억·성격·헤드 도구를 넣고 고용해, 새 직원에게는 없고 플러그인과 모델은 그대로 쓰는지 본다(계약 6절 **고용 템플릿**).
임시 직원을 dev_lead로 고용해 팀장으로 지정하고, 그 프로필을 이 시험의 게이트웨이 프로세스가 서빙하는지 확인한 뒤
가짜 모델(`[[devroom-profile]]`)이 팀장 턴에서 도구를 두 번 부르게 한다.

판정(PASS/FAIL)은 첫 호출로 한다. 처리기(`studio/devroom/__init__.py` make_handler)는 세션 → 프로필 대조 → 인자 검사 → HEJO 본체로 가는
통로(`tool_relay.py`) 순서로 본다. 그래서 status에 없는 필드를 넣은 호출의 결과가
- 인자 거절이면 프로필 대조를 통과했다.
- "이 직원은 …"이면 프로필 대조 거절이다.
- 코드 없는 "개발실 연결을 확인하세요."이면 통로에 닿기 전이므로 프로필을 확인하다 난 예외다.
둘째 호출(정상 status)의 결과는 대조 뒤의 경로(통로, 팀장 작업 확인)를 보여 주는 관측이며 OBSERVED로만 남긴다.
Paseo가 없는 격리 환경이라 팀장 작업은 임시 DB에 행 하나를 직접 넣어 준비한다(대역).

출력에는 고정 이름만 쓴다. 비밀·티켓·경로·세션 식별자·응답 본문은 출력하지 않는다.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import secrets
import sqlite3
import subprocess
import sys
import time
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # -I 실행에서도 같은 폴더의 모듈을 쓴다
from check_compat import Api, Report, completed_reply, login, wait_until
from fake_model_server import DEVROOM_MARKER, DEVROOM_REPLY, DEVROOM_TOOL

EMPLOYEE = "hejo-lead"
PRIVATE = "compat-default-only"  # 기본 직원에게만 있어야 하는 표식
PRIVATE_FILES = ("memories/MEMORY.md", "memories/USER.md", "SOUL.md")
LEAD_TOOLS = ("hejo_head", "hejo_finance", "hejo_secure_input")  # 개발팀장에게도 꺼져 있어야 하는 담당 전용 도구

FIRST = {
    "profile_refused": "프로필 대조에서 거절됨(등록·호출·홈 프로필 불일치)",
    "unavailable": "프로필을 확인하다 예외가 남(통로에 닿기 전의 연결 불가 거절)",
    "session_refused": "판정 불가: 세션 ID가 없어 프로필 대조에 닿지 못함",
    "guard_blocked": "판정 불가: 도구 관문이 호출을 막음",
    "hidden": "판정 불가: 팀장 턴에 도구도 대행 도구도 보이지 않음",
}
SECOND = {
    "profile_refused": "프로필 대조에서 거절됨",
    "ok": "정상 결과(통로와 팀장 작업 확인까지 통과)",
    "no_lead_job": "주의: 준비한 팀장 작업이 있는데도 작업 없음 거절(전달된 프로필이나 세션이 팀장 대화와 다를 수 있음)",
    "relay_unsent": "주의: 대조 뒤 도구 통로가 HEJO 본체에 닿지 못함(실행되지 않음)",
    "relay_unanswered": "주의: 도구 통로로 보냈으나 HEJO 본체의 답을 받지 못함(실행 여부 모름)",
    "unavailable": "주의: 대조 뒤 연결 불가 거절(코드 없음. 통로 오류가 아닌 예외)",
    "api_refused": "주의: 작업 서비스의 거절(코드 있음)",
    "session_refused": "주의: 통로 뒤 이 대화 사용 불가 거절",
}


def judge(first: str, second: str) -> tuple[bool, str]:
    """프로필 대조 판정. 대조를 지난 뒤의 거절은 통과로 본다. (통과 여부, 실패 이유)."""
    if first != "args_refused":
        return False, FIRST.get(first, "판정 불가: 알 수 없는 결과")
    if second == "profile_refused":
        return False, "첫 호출은 통과했으나 둘째 호출이 프로필 대조에서 거절됨"
    return True, ""


def parse_reply(text: str | None) -> tuple[str, str] | None:
    parts = (text or "").strip().split(":")
    if len(parts) != 3 or parts[0] != DEVROOM_REPLY or not all(re.fullmatch("[a-z_]+", p) for p in parts[1:]):
        return None
    return parts[1], parts[2]


def seed_lead_job(db_path: Path, profile: str, topic_id: str) -> None:
    """발주 전 팀장 작업 행 하나(jobs.py _create_lead와 같은 값). started=0이라 진행 알림 감시는 이 작업을 건너뛴다."""
    row = dict(server_id="local", job_id="job_" + secrets.token_hex(16), request_id="compat-" + secrets.token_hex(8),
               digest="compat", revision=0, developer=profile, beneficiary=profile, target="tool", title="호환 검사",
               preview="호환 검사", state="active", paths="[]", access="approve", runtime="paseo", mode="lead",
               lead=profile, topic_id=topic_id, started=0,
               updated_at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    with closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=rw", uri=True, timeout=30)) as db, db:
        db.execute(f"INSERT INTO studio_jobs ({','.join(row)}) VALUES ({','.join('?' * len(row))})", tuple(row.values()))


def session_bound(db_path: Path, profile: str, topic_id: str) -> bool:
    with closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=30)) as db:
        return db.execute("SELECT 1 FROM topic_sessions WHERE profile=? AND topic_id=? AND hermes_session_id IS NOT NULL",
                          (profile, topic_id)).fetchone() is not None


def served_by(binary: Path, home: Path, port: int) -> bool:
    """그 프로필의 `gateway attach`가 이 시험의 게이트웨이 주소와 그 프로필을 돌려주는지. 출력(티켓)은 남기지 않는다."""
    deadline = time.monotonic() + 120
    while True:
        done = subprocess.run([str(binary), "gateway", "attach", "--json"], cwd=home, capture_output=True, text=True,
                              timeout=60, env=dict(os.environ, HERMES_HOME=str(home)))
        lines = done.stdout.strip().splitlines()
        data = json.loads(lines[-1]) if lines else {}
        if done.returncode == 0:
            return (data.get("url") == f"ws://127.0.0.1:{port}/api/ws"
                    and Path(data["endpoint"]["profile_id"]).resolve() == home.resolve())
        if data.get("state") != "starting" or time.monotonic() >= deadline:
            return False
        time.sleep(0.5)


def observe(line: str) -> None:
    print("OBSERVED Devroom " + line, flush=True)


def hired_toolset(status: int, data) -> str:
    """고용 응답에서 팀장 툴셋이 어느 목록에 있었는지. 다른 값은 출력하지 않는다."""
    if status != 201 or not isinstance(data, dict):
        return f"toolset=unknown(HTTP {status})"
    place = next((name for name in ("enabled", "unavailable") if DEVROOM_TOOL in (data.get("toolsets_" + name) or [])),
                 "missing")
    return f"toolset={place}"


def seed_default(home: Path) -> dict[str, bytes]:
    """기본 직원의 기억과 성격에 표식을 적는다(대역). 적은 파일의 내용을 돌려준다."""
    (home / "memories").mkdir(exist_ok=True)
    for name in PRIVATE_FILES:
        (home / name).write_text(f"{PRIVATE} {name}\n", encoding="utf-8")
    return {name: (home / name).read_bytes() for name in PRIVATE_FILES}


def check_separation(api: Api, report: Report, home: Path, seeded: dict[str, bytes]) -> None:
    """새 직원에게 기본 직원의 기억·성격·담당 전용 도구가 없고 플러그인은 있는지, 기본 직원의 파일은 그대로인지 본다."""
    employee = home / "profiles" / EMPLOYEE
    leaked = [name for name in PRIVATE_FILES if (employee / name).exists() and PRIVATE.encode() in (employee / name).read_bytes()]
    report.add(not leaked, "Devroom 고용: 새 직원에게 기본 직원의 기억·성격이 없음", ", ".join(leaked))
    changed = [name for name, data in seeded.items() if not (home / name).exists() or (home / name).read_bytes() != data]
    report.add(not changed, "Devroom 고용: 기본 직원의 기억·성격 파일이 그대로", ", ".join(changed))
    status, config = api.call("GET", f"/agents/{EMPLOYEE}/config")
    tools = {t["name"]: t["enabled"] for t in (config or {}).get("toolsets") or []}
    left = [f"{name}={'켜짐' if tools.get(name) else '목록에 없음'}" for name in LEAD_TOOLS if tools.get(name) is not False]
    report.add(status == 200 and not left, "Devroom 고용: 새 직원에게 담당 전용 도구가 꺼져 있음", f"HTTP {status} {', '.join(left)}")
    report.add((employee / "plugins/hejo_app").exists(), "Devroom 고용: 새 직원에게 플러그인이 있음", "플러그인 사본 없음")


def check_default_model(api: Api, report: Report) -> None:
    """이름 있는 제공자의 모델을 새 직원의 기본 모델로 저장한다(이름 없는 `custom` 끝점은 Hermes가 프로필에 고정하지 않는다)."""
    status, models = api.call("GET", "/models", query={"agent": EMPLOYEE})
    listed = (models or {}).get("models") or []
    current = (models or {}).get("current") or {}
    target = next((m for m in listed if m.get("provider") != "custom"
                   and (m.get("provider"), m.get("id")) != (current.get("provider"), current.get("id"))), None)
    if not report.add(target is not None, "Devroom 고용: 새 직원의 모델 목록", f"HTTP {status} {len(listed)}개"):
        return
    body = {"model": {"provider": target["provider"], "id": target["id"]}}
    status, _ = api.call("PUT", f"/agents/{EMPLOYEE}/config", body)
    if status == 409:
        status, _ = api.call("PUT", f"/agents/{EMPLOYEE}/config", {**body, "confirm": True})
    report.add(status == 200, "Devroom 고용: 새 직원의 기본 모델 저장", f"HTTP {status}")


def run(args, report: Report) -> None:
    home, binary = args.home, args.hermes_bin
    root = home.resolve().parents[1]
    base = re.fullmatch(r"http://127\.0\.0\.1:([0-9]+)", args.base)
    if (root.parent != Path("/tmp").resolve() or not re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            or Path(os.environ["HERMES_HOME"]).resolve() != home.resolve() or not base or base[1] == "9119"
            or (home / "profiles" / EMPLOYEE).exists()):
        raise ValueError("isolated runtime required")
    api = Api(args.base, login(args.base, "hejo", args.password_file.read_text(encoding="utf-8").strip()))

    # 고용 원본을 지정하지 않는다. 제품이 기본 직원을 복제해 비운 hejo-hire로 고용하므로, 비워야 할 것을 기본 직원에 먼저 넣는다.
    seeded = seed_default(home)
    status, data = api.call("PUT", f"/agents/default/toolsets/{LEAD_TOOLS[0]}", {"enabled": True})
    if not report.add(status == 200 and (data or {}).get("enabled") is True, "Devroom 준비: 기본 직원의 헤드 도구", f"HTTP {status}"):
        return
    status, data = api.call("POST", "/hire", {"template": "dev_lead", "name": EMPLOYEE, "display_name": "시험 팀장"})
    observe("hired lead " + hired_toolset(status, data))
    if not report.add(status == 201, "Devroom 준비: 개발팀장 고용", f"HTTP {status}"):
        return
    check_separation(api, report, home, seeded)
    status, data = api.call("PUT", f"/agents/{EMPLOYEE}/toolsets/{DEVROOM_TOOL}", {"enabled": True})
    if not report.add(status == 200 and (data or {}).get("enabled") is True, "Devroom 준비: 팀장 툴셋", f"HTTP {status}"):
        return
    # 이 명령은 작업 서비스가 채팅 경로를 쓸 이벤트 루프도 연결한다(api.py _studio_jobs).
    status, data = api.call("POST", "/studio/jobs", {"command": "lead"})
    lead = (data or {}).get("lead") or {}
    if not report.add(status == 200 and lead.get("profile") == EMPLOYEE, "Devroom 준비: 팀장 지정", f"HTTP {status}"):
        return
    profile_home = home / "profiles" / EMPLOYEE
    if not report.add(served_by(binary, profile_home, int(base[1])), "Devroom 준비: 공유 게이트웨이가 팀장 프로필을 서빙",
                      "attach 실패 또는 다른 게이트웨이"):
        return

    workspace = args.work / "devroom"
    workspace.mkdir()
    status, project = api.call("POST", "/projects", {"name": "개발팀장 검사", "members": [EMPLOYEE], "lead": EMPLOYEE,
                                                    "workspace_path": str(workspace)})
    if not report.add(status == 201, "Devroom 준비: 프로젝트", f"HTTP {status}"):
        return
    status, topic = api.call("POST", f"/projects/{project['id']}/topics", {"title": "개발팀장 검사"})
    if not report.add(status == 201, "Devroom 준비: 주제", f"HTTP {status}"):
        return
    db_path = home / "hejo_app/hejo.db"
    seed_lead_job(db_path, EMPLOYEE, topic["id"])
    observe("lead job=seeded(임시 DB에 넣은 대역 행, Paseo 세션 없음)")

    path = f"/topics/{topic['id']}/messages"
    status, sent = api.call("POST", path, {"text": DEVROOM_MARKER, "to": [EMPLOYEE]})
    if not report.add(status == 201, "Devroom 팀장 턴 시작", f"HTTP {status}"):
        return
    delivery = sent["deliveries"][0]["id"]
    reply = wait_until(lambda: completed_reply((api.call("GET", path)[1] or {}).get("items", []), delivery), 180)
    results = parse_reply((reply or {}).get("text"))
    if not report.add(results is not None, "Devroom 팀장 턴 완료", "각본 답이 아님" if reply else "완료 응답 없음"):
        return
    scenarios = set(re.findall(r"scenario=(devroom_\w+)", args.model_log.read_text(encoding="utf-8")))
    modes = ["bridged" if f"devroom_{n}_bridged" in scenarios else "direct" if f"devroom_{n}_direct" in scenarios
             else "none" for n in (1, 2)]
    first, second = results
    observe(f"first call mode={modes[0]} result={first}")
    observe(f"second call mode={modes[1]} result={second}: {SECOND.get(second, '대조 뒤 결과를 분류하지 못함')}")
    observe(f"lead session bound={'yes' if session_bound(db_path, EMPLOYEE, topic['id']) else 'no'}")
    ok, reason = judge(first, second)
    report.add(ok, "Devroom 프로필 대조(팀장의 hejo_devroom이 거절되지 않음)", reason)
    check_default_model(api, report)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", required=True)
    for name in ("--password-file", "--home", "--work", "--hermes-bin", "--model-log"):
        parser.add_argument(name, required=True, type=Path)
    report = Report()
    try:
        run(parser.parse_args(), report)
    except Exception as exc:  # 예외 문구에는 경로·응답·티켓이 있을 수 있다. 종류와 이 파일의 줄 번호만 남긴다.
        lines, trace = [], exc.__traceback__
        while trace is not None:
            if trace.tb_frame.f_code.co_filename == __file__:
                lines.append(str(trace.tb_lineno))
            trace = trace.tb_next
        report.add(False, "Devroom 검사 중단", f"{type(exc).__name__} 줄 {'/'.join(lines)}")
    return 1 if report.failed() else 0


if __name__ == "__main__":
    sys.exit(main())
