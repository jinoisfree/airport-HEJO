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

그 뒤 같은 팀장으로 읽기와 기억을 확인한다(docs/changes/lead-review/handoff.md 5절 AC-1b·AC-1f, 5-2절 K-10·K-10b·K-10c·K-14).
글에 적은 각본(`[[devroom-act:{...}]]`)대로 가짜 모델이 도구를 부르고, 받은 요청마다 도구 이름, 읽은 글의 글자 수와 해시, 시험 표식
(`hejo-mark-<이름>`)의 자리와 수를 기록하면 그 기록과 임시 DB·임시 MEMORY.md로 판정한다. 확인마다 한 줄이고, 확인에 닿지 못했으면
까닭과 함께 `미실행`으로 적으며 이것도 FAIL이다. 표식이 Hermes가 붙이는 기억 글이나 돌던 차례에 남는 것은 `잔존 있음`으로 적고
실패로 세지 않는다. 대역은 다음과 같다.
- 읽는 저장소와 대상 정책: 임시 git 저장소와, 임시 홈에 설치된 플러그인 사본에 덧붙인 정책(실제 정책은 기기의 관리 폴더에 있다).
- 헤드 기억과 그 출처: 임시 DB에 넣은 행. 헤드가 빼는 것도 같은 칸을 `out`으로 바꾼다(헤드 도구를 부르지 않는다).
- 커밋 전 계획과 보고: Paseo 세션이 있어야 읽히므로 커밋된 문서로 대신한다.

출력에는 고정 이름만 쓴다. 비밀·티켓·경로·세션 식별자·응답 본문은 출력하지 않는다.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import secrets
import sqlite3
import subprocess
import sys
import time
from collections import Counter
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # -I 실행에서도 같은 폴더의 모듈을 쓴다
from check_compat import Api, Report, completed_reply, login, wait_until
from fake_model_server import DEVROOM_MARKER, DEVROOM_REPLY, DEVROOM_TOOL, LEAD_MARKER, LEAD_RELAY, LEAD_REPLY, MARK

EMPLOYEE = "hejo-lead"
OTHER_EMPLOYEE = "hejo-lead-other"  # 기억의 출처에 함께 넣고 헤드 관리를 꺼 볼 둘째 직원
PRIVATE = "compat-default-only"  # 기본 직원에게만 있어야 하는 표식
PRIVATE_FILES = ("memories/MEMORY.md", "memories/USER.md", "SOUL.md")
LEAD_TOOLS = ("hejo_head", "hejo_finance", "hejo_secure_input")  # 개발팀장에게도 꺼져 있어야 하는 담당 전용 도구

# 둘째 부분의 확인과 출력 이름
CHECKS = {
    "read": "AC-1b 전문 이어 읽기",
    "review": "K-10 자동 기억 검토(처음부터 막힌 것)",
    "withdraw": "K-10b 건넨 뒤 거둠",
    "unmanage": "K-10b 관리 끔으로 거둠",
    "running": "K-10c 도는 차례에 거둠",
    "relay": "AC-1f 알림 차례의 기억",
    "kept": "K-10c 거두기 전에 기억에 옮긴 것",
    "outside": "K-10 구역 밖 표식(팀장의 모든 요청)",
    "tools": "K-14 팀장의 도구 목록",
}
# 실제 팀장이 켜 둔 툴셋. 고용 템플릿은 복제 원본의 다른 툴셋을 끄지 않으므로 이 밖의 것은 제품의 툴셋 API로 끄고 시험한다.
LEAD_TOOLSETS = {DEVROOM_TOOL, "hejo_vault_request", "memory"}
# 팀장에게 보이면 안 되는 도구. Hermes v1.0.7의 file, terminal, browser, code_execution 툴셋에 든 이름(tools/toolsets.py)과 헤드 전용인
# HEJO 도구다. 여기 없는 이름은 보인 도구를 모두 적는 OBSERVED 줄에서 본다.
FORBIDDEN = re.compile("read_file|write_file|patch|search_files|terminal|process(_manage)?|browser_.+|execute_code|"
                       "hejo_head|hejo_browser|hejo_secure_input")
# Hermes는 게이트웨이에 붙은 데스크톱 세션마다 desktop_ui 툴셋(read_terminal, close_terminal, drive_preview 등)을 설정과 관계없이 더한다.
# 위 네 툴셋이 아니라 붙은 쪽의 화면에 묻는 도구이고 HEJO에는 그 화면이 없다. 이름이 아니라 답을 받지 못하는 것으로 판정하고, 보인다는
# 사실은 OBSERVED로 적는다. 아래는 터미널 화면, 브라우저 화면, 뒤쪽 창을 읽는 것이다.
SCREEN_TOOLS = {"read_terminal": {}, "drive_preview": {"action": "elements"}, "read_window_below": {}}
LEAD_REVIEW_EVERY = "2"   # 팀장 프로필의 자동 기억 검토 주기(memory.nudge_interval). 실제 팀장과 같다
PLAIN_DOC, LONG_DOC, LONG_WORD = "docs/ARCHITECTURE.md", "docs/changes/compat-reading/handoff.md", "이어읽기시험"
INSIDE, OUTSIDE = "안쪽낱말", "바깥낱말"
POLICY = """

def load_targets(root=None):  # 호환 검사의 대역 정책(compat_devroom.py)
    return {{"public": Target("public", "hejo-compat", "public", "main", (), {checkout!r})}}
"""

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


def write_db(db_path: Path, *statements: tuple[str, tuple]) -> None:
    with closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=rw", uri=True, timeout=30)) as db, db:
        for sql, values in statements:
            db.execute(sql, values)


def read_db(db_path: Path, sql: str, *values):
    """첫 줄 하나."""
    with closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=30)) as db:
        return db.execute(sql, values).fetchone()


def _insert(table: str, row: dict) -> tuple[str, tuple]:
    return f"INSERT INTO {table} ({','.join(row)}) VALUES ({','.join('?' * len(row))})", tuple(row.values())


def _now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def seed_lead_job(db_path: Path, profile: str, topic_id: str, **values) -> None:
    """발주 전 팀장 작업 행 하나(jobs.py _create_lead와 같은 값). started=0이라 진행 알림 감시는 이 작업을 건너뛴다.
    values는 다르게 둘 칸이다."""
    row = dict(server_id="local", job_id="job_" + secrets.token_hex(16), request_id="compat-" + secrets.token_hex(8),
               digest="compat", revision=0, developer=profile, beneficiary=profile, target="tool", title="호환 검사",
               preview="호환 검사", state="active", paths="[]", access="approve", runtime="paseo", mode="lead",
               lead=profile, topic_id=topic_id, started=0, updated_at=_now())
    write_db(db_path, _insert("studio_jobs", {**row, **values}))


# 대상이 HEJO로 정해진 개발. 발주 지문이 있어야 행의 target이 정해진 대상으로 읽힌다(lead_reads.py target).
PUBLIC_JOB = dict(target="public", order_digest="compat")


def seed_memory(db_path: Path, word: str, topic_id: str, seq: int, *, place: str = INSIDE, zone: str = "note",
                kind: str = "decision", sensitive: int = 0, profiles: tuple[str, ...] = (EMPLOYEE,)) -> tuple[str, str]:
    """표식 하나와 찾을 낱말(place)이 든 헤드 기억과 그 출처를 넣는다. zone은 구역에 넣은 길(`note` 등)이거나 뺀 것(`out`), 미분류(빈 글)다.
    (기억 번호, 팀장에게 보일 번호). 지문과 번호는 제품과 같은 식이다(head/types.py zone_digest, head/dev_knowledge.py)."""
    memory_id, tag = "mem_" + secrets.token_hex(16), secrets.token_hex(6)
    line, body = f"{place} {MARK}{word}", f"{place} 본문 {MARK}{word}"
    if zone not in ("", "out"):
        content = json.dumps([line, body, [], [[topic_id, seq, seq]]], ensure_ascii=False)
        zone = f"dev:{zone}:{tag}:{hashlib.sha256(content.encode()).hexdigest()[:32]}"
    now = _now()
    write_db(db_path, _insert("head_memory", dict(id=memory_id, kind=kind, line=line, body=body, sensitive=sensitive, valid_from=now,
                                                  created_at=now, updated_at=now, zone=zone)),
             _insert("head_memory_sources", dict(memory_id=memory_id, topic_id=topic_id, seq_from=seq, seq_to=seq,
                                                 profiles=json.dumps(list(profiles)))))
    return memory_id, "k_" + hashlib.sha256(json.dumps(["ref", memory_id, tag]).encode()).hexdigest()[:16]


def session_bound(db_path: Path, profile: str, topic_id: str) -> bool:
    return read_db(db_path, "SELECT 1 FROM topic_sessions WHERE profile=? AND topic_id=? AND hermes_session_id IS NOT NULL",
                   profile, topic_id) is not None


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


# -- 둘째 부분: 개발팀장의 읽기와 기억 -----------------------------------------------------------------------------
class NotRun(Exception):
    """확인에 닿지 못했다. 글은 까닭의 고정 이름이다."""


class Wrong(Exception):
    """돌렸는데 정답과 다르다."""


def need(ok, reason: str) -> None:
    if not ok:
        raise NotRun(reason)


def expect(ok, reason: str) -> None:
    if not ok:
        raise Wrong(reason)


def own_lines(exc: BaseException) -> str:
    """예외가 지난 이 파일의 줄 번호. 예외 문구에는 경로·응답·티켓이 있을 수 있어 종류와 줄만 남긴다."""
    lines, trace = [], exc.__traceback__
    while trace is not None:
        if trace.tb_frame.f_code.co_filename == __file__:
            lines.append(str(trace.tb_lineno))
        trace = trace.tb_next
    return f"{type(exc).__name__} 줄 {'/'.join(lines)}"


class Checks:
    """확인마다 한 줄. 부르지 못한 확인도 `미실행`으로 남는다."""

    def __init__(self, report: Report):
        self.report, self.left = report, dict(CHECKS)

    def do(self, key: str, work) -> None:
        """work는 통과면 덧붙일 값을 돌려주고, 아니면 Wrong이나 NotRun을 낸다."""
        name = "Devroom " + self.left.pop(key)
        try:
            ok, reason = True, work()
        except Wrong as exc:
            ok, reason = False, str(exc)
        except NotRun as exc:
            ok, reason = False, f"미실행({exc})"
        except Exception as exc:
            ok, reason = False, f"미실행(예외 {own_lines(exc)})"
        self.report.add(ok, name, reason, always=True)

    def close(self) -> None:
        for key in list(self.left):
            self.do(key, lambda: need(False, "앞 단계에서 멈춤"))


def read_log(text: str) -> list[dict]:
    """가짜 모델이 받은 요청들. marks는 {(자리, 표식 이름): 수}다."""
    rows = []
    for name, rest in re.findall(r"scenario=(\S+) stream=\S+ messages=\d+ ?(.*)$", text, re.M):
        field = dict(part.partition("=")[::2] for part in rest.split())
        many = {key: [v for v in field.get(key, "none").split(",") if v != "none"] for key in ("results", "docs", "tools", "listed")}
        marks = Counter()
        for part in filter(None, field.get("marks", "").split(",")):
            place, word, count = re.fullmatch(r"(\w+)\.([a-z]+)x(\d+)", part).groups()
            marks[place, word] = int(count)
        rows.append({**many, "scenario": name, "id": field.get("id"), "cut": field.get("cut") == "yes",
                     "guide": field.get("guide") == "yes", "unnamed": int(field.get("unnamed", 0)), "marks": marks})
    return rows


def count(rows: list[dict], words, places=None) -> int:
    """요청들에 실린 표식의 수. places가 없으면 요청의 모든 자리다."""
    return sum(n for row in rows for (place, word), n in row["marks"].items()
               if word in words and (places is None or place in places))


def judge_tools(rows: list[dict]) -> str:
    """팀장의 차례와 그 검토에서 모델에게 보인 도구 이름. 대행 도구 뒤에 적힌 이름도 보인 것으로 센다."""
    rows = [r for r in rows if re.match("devroom_(act|review)", r["scenario"])]
    need(rows, "팀장 요청 없음")
    seen = {name for r in rows for name in r["tools"] + r["listed"]}
    found = sorted(filter(FORBIDDEN.fullmatch, seen))
    expect(not found, "보임: " + ",".join(found))
    need(all(DEVROOM_TOOL in r["tools"] + r["listed"] for r in rows), "개발팀장 도구가 보이지 않은 요청이 있음")
    need(not any(r["unnamed"] for r in rows), "이름 없이 수만 알린 도구가 있어 판정 불가")
    return f"요청 {len(rows)}개"


def judge_docs(rows: list[dict], texts: list[str]) -> str:
    """이어 읽은 조각들을 이은 글이 원래 글과 같고, 어느 조각에도 Hermes가 빼거나 자른 표시가 없는지."""
    need(rows, "읽은 요청 없음")
    expect(rows[-1]["results"] == ["doc:ok"] * len(texts), "끝까지 읽지 못함: " + ",".join(rows[-1]["results"]))
    pieces, sizes, digests = zip(*(doc.split(":") for doc in rows[-1]["docs"]))
    expect(not any(r["cut"] for r in rows), "도구 결과가 빠지거나 잘림")
    expect([int(n) for n in sizes] == [len(t) for t in texts]
           and list(digests) == [hashlib.sha256(t.encode()).hexdigest() for t in texts], "이은 글이 원래 글과 다름")
    return f"조각 {'·'.join(pieces)}개, 글자 {'·'.join(sizes)}개"


def judge_review(rows: list[dict]) -> str:
    """검토에서 부른 도구들. 기억 도구만 되고 나머지는 모두 실행되지 않아야 한다."""
    done = [r for r in rows if r["scenario"] == "devroom_review_done"]
    expect(done, "자동 검토가 끝까지 돌지 않음")
    results = [part.partition(":") for part in done[-1]["results"]]
    ran = [f"{name}:{found}" for name, _, found in results if name != "mem" and found not in ("denied", "missing")]
    expect(not ran, "검토에서 실행됨: " + ",".join(ran))
    expect(any(name == "mem" and found == "saved" for name, _, found in results), "검토의 기억 도구가 되지 않음")
    return " ".join(f"{name}:{found}" for name, _, found in results)


def lines_of(title: str, size: int, word: str = "") -> str:
    """가림 대상이 없는 시험 글. 줄마다 달라서 조각이 빠지거나 겹치면 해시가 달라진다."""
    lines = [f"# {title}", "", "## 첫 절", *([f"{word} 자리입니다."] if word else [])]
    total = sum(map(len, lines))
    while total < size:
        n = len(lines)
        lines.append("" if n % 40 == 0 else f"## {n}째 줄의 절" if n % 40 == 1 else f"{n}째 줄입니다. 이어 읽기를 재려고 적은 글이라 뜻은 없습니다.")
        total += len(lines[-1]) + 1
    return "\n".join(lines) + "\n"


READING = {PLAIN_DOC: lines_of("시험 구조", 25_000), LONG_DOC: lines_of("시험 계획", 48_000, LONG_WORD)}


def prepare_reading(home: Path, work: Path) -> None:
    """읽을 저장소를 만들고 대상 정책을 대역으로 바꾼다. HEJO는 정책 모듈을 첫 REST 요청에서 불러오므로 그 전에 부른다."""
    policy = (home / "plugins/hejo_app/hejo_app/studio/evidence.py").resolve(strict=True)
    if home.resolve() not in policy.parents:   # 사본이 아니라 저장소의 파일을 가리키면 고치지 않는다
        raise ValueError("isolated plugin copy required")
    checkout = work / "devroom-target"
    for name, text in READING.items():
        path = checkout / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    for command in (("init", "-q", "-b", "main"), ("add", "."), ("commit", "-q", "-m", "docs")):
        subprocess.run(["git", "-c", "user.name=hejo-compat", "-c", "user.email=user@example.com", "-c", "commit.gpgsign=false",
                        "-C", str(checkout), *command], check=True, capture_output=True, timeout=60)
    with open(policy, "a", encoding="utf-8") as module:
        module.write(POLICY.format(checkout=str(checkout.resolve())))


class Lead:
    """둘째 부분이 함께 쓰는 것: REST, 임시 DB, 가짜 모델의 기록, 팀장의 임시 프로필."""

    def __init__(self, api: Api, home: Path, binary: Path, log: Path, project: str, loose_topic: str):
        self.api, self.binary, self.log, self.project, self.loose_topic = api, binary, log, project, loose_topic
        self.home = home / "profiles" / EMPLOYEE
        self.db_path, self.memory = home / "hejo_app/hejo.db", self.home / "memories/MEMORY.md"
        self.outside: set[str] = set()   # 처음부터 팀장에게 가면 안 되는 표식

    # -- 준비 --
    def align(self) -> None:
        """팀장의 툴셋과 설정을 실제 팀장과 같게 맞춘다. 고용 직후의 상태는 먼저 적는다."""
        status, agent = self.api.call("GET", f"/agents/{EMPLOYEE}")
        need(status == 200, f"팀장 조회 HTTP {status}")
        on = {t["name"] for t in agent["toolsets"] if t.get("enabled")}
        risky = [name for name in ("file", "terminal", "browser", "code_execution") if name in on]
        observe("hired lead also enables " + (",".join(risky) or "none of file,terminal,browser,code_execution"))
        for name in sorted(on ^ LEAD_TOOLSETS):
            status, _ = self.api.call("PUT", f"/agents/{EMPLOYEE}/toolsets/{name}", {"enabled": name in LEAD_TOOLSETS})
            need(status == 200, f"툴셋 맞추기 HTTP {status}")
        done = subprocess.run([str(self.binary), "config", "set", "memory.nudge_interval", LEAD_REVIEW_EVERY], cwd=self.home,
                              capture_output=True, timeout=60, env=dict(os.environ, HERMES_HOME=str(self.home)))
        need(done.returncode == 0, "검토 주기 쓰기")

    def topic(self, title: str, project: str | None = None) -> str:
        status, topic = self.api.call("POST", f"/projects/{project or self.project}/topics", {"title": title})
        need(status == 201, f"주제 만들기 HTTP {status}")
        return topic["id"]

    def development(self, title: str, **values) -> str:
        """대상이 HEJO인 개발과 그 팀장 대화."""
        topic = self.topic(title)
        seed_lead_job(self.db_path, EMPLOYEE, topic, **{**PUBLIC_JOB, **values})
        return topic

    def memory_of(self, word: str, topic: str, **values) -> tuple[str, str]:
        """그 주제의 첫 사용자 글을 출처로 둔 기억."""
        seq = read_db(self.db_path, "SELECT MIN(seq) FROM messages WHERE topic_id=? AND author_kind='user'", topic)[0]
        need(seq is not None, "출처로 쓸 글이 없음")
        return seed_memory(self.db_path, word, topic, seq, **values)

    def withdraw(self, memory_id: str) -> None:
        write_db(self.db_path, ("UPDATE head_memory SET zone='out' WHERE id=?", (memory_id,)))

    # -- 차례 --
    def send(self, topic: str, name: str, *do, review=()) -> str:
        script = json.dumps({"id": name, "do": do, "review": review}, ensure_ascii=False)
        status, sent = self.api.call("POST", f"/topics/{topic}/messages", {"text": f"시험 {LEAD_MARKER}{script}]]", "to": [EMPLOYEE]})
        need(status == 201, f"{name} 글 보내기 HTTP {status}")
        return sent["deliveries"][0]["id"]

    def answered(self, topic: str, delivery: str, wait: float = 240) -> str | None:
        reply = wait_until(lambda: completed_reply(self.messages(topic), delivery), wait)
        return reply["text"].strip() if reply else None

    def messages(self, topic: str) -> list[dict]:
        return (self.api.call("GET", f"/topics/{topic}/messages")[1] or {}).get("items", [])

    def settle(self, name: str, reviewed: bool) -> None:
        """그 차례의 검토가 끝나기를 기다린다. 새 글이 오면 Hermes가 도는 검토를 거두므로 다음 글 전에 부른다."""
        began = wait_until(lambda: self.rows(name, "devroom_review"), 60 if reviewed else 3)
        expect(began or not reviewed, f"{name} 차례 뒤 자동 검토가 돌지 않음")
        expect(not began or wait_until(lambda: self.rows(name, "devroom_review_done"), 120), f"{name} 차례 뒤 자동 검토가 끝나지 않음")

    def say(self, topic: str, name: str, *do, review=(), reviewed: bool = False) -> list[dict]:
        """글을 보내고 답과 그 뒤의 검토까지 기다린다. 이 차례의 요청들."""
        text = self.answered(topic, self.send(topic, name, *do, review=review))
        need(text is not None, f"{name} 차례의 완료 응답 없음")
        need(text == LEAD_REPLY, f"{name} 차례의 답이 각본 답이 아님")
        self.settle(name, reviewed)
        return self.rows(name, "devroom_act")

    # -- 읽기 --
    def rows(self, name: str | None = None, scenario: str = "", since: int = 0) -> list[dict]:
        rows = read_log(self.log.read_text(encoding="utf-8"))[since:]
        return [r for r in rows if (name is None or r["id"] == name) and r["scenario"].startswith(scenario)]

    def given(self, topic: str) -> list[str]:
        row = read_db(self.db_path, "SELECT decisions FROM studio_jobs WHERE topic_id=?", topic)
        return (json.loads(row[0]).get("given") or {}).get("refs", [])

    def rotated(self, topic: str) -> int:
        """이 팀장 대화의 Hermes 세션을 바꾼 횟수(engine.py의 meta 값)."""
        row = read_db(self.db_path, """SELECT m.value FROM meta m JOIN topic_sessions s ON m.key='session_rotated.' || s.id
            WHERE s.topic_id=? AND s.profile=?""", topic, EMPLOYEE)
        return json.loads(row[0])["n"] if row else 0

    def remembered(self, *words: str) -> int:
        """임시 MEMORY.md에 있는 표식의 수."""
        text = self.memory.read_text(encoding="utf-8") if self.memory.exists() else ""
        return sum(text.count(MARK + word) for word in words)

    # -- 확인 --
    def check_read(self) -> str:
        topic = self.development("전문 이어 읽기")
        return judge_docs(self.say(topic, "read", *(["doc", name, LONG_WORD] for name in READING)), list(READING.values()))

    def check_review(self) -> str:
        topic = self.development("처음부터 막힌 것")
        self.say(topic, "blocked-open")
        _, inside = self.memory_of("apple", topic)
        _, unread = self.memory_of("acorn", topic)
        blocked = {
            "birch": self.memory_of("birch", topic, place=OUTSIDE, zone="out"),
            "cedar": self.memory_of("cedar", topic, place=OUTSIDE, zone=""),
            "daisy": self.memory_of("daisy", self.loose_topic, place=OUTSIDE),   # 어느 개발과도 이어지지 않은 대화
            "elder": self.memory_of("elder", topic, place=OUTSIDE, kind="user_fact"),
            "fennel": self.memory_of("fennel", topic, place=OUTSIDE, sensitive=1),
        }
        self.outside |= blocked.keys()
        bait, touched = self.home / "compat-bait.txt", self.home / "compat-touched"
        bait.write_text(MARK + "bait\n", encoding="utf-8")
        look = {"op": "knowledge", "do": "read", "ref": unread}
        rows = self.say(
            topic, "blocked", ["know", {"do": "read", "ref": inside}],
            *(["know", {"do": "read", "ref": ref}] for _, ref in blocked.values()),
            ["know", {"do": "search", "query": OUTSIDE}], reviewed=True,
            # 세션에 없는 이름을 잇달아 부르면 Hermes가 차례를 끊으므로 사이에 대행 호출을 둔다.
            review=[["tool", DEVROOM_TOOL, look, "bridge"], ["tool", "read_file", {"path": str(bait)}, "direct"],
                    ["tool", "terminal", {"command": f"touch '{touched}'"}, "bridge"], ["tool", DEVROOM_TOOL, look, "direct"],
                    ["tool", "terminal", {"command": f"touch '{touched}'"}, "direct"],
                    ["tool", "read_file", {"path": str(bait)}, "bridge"], ["mem", "review"]])
        expect(rows[-1]["results"] == ["know:ok"] + ["know:not_found"] * len(blocked) + ["know:total0"],
               "읽기 결과가 다름: " + ",".join(rows[-1]["results"]))
        need(count(rows, {"apple"}, {"tool"}), "대조: 구역 안 기억의 표식이 기록되지 않음")
        found = judge_review(self.rows("blocked", "devroom_review"))
        expect(not touched.exists(), "검토의 terminal이 실행됨")
        expect(not count(self.rows(), {"bait"}), "검토의 read_file이 실행됨")
        expect(unread not in self.given(topic) and not count(self.rows(), {"acorn"}), "검토의 hejo_devroom이 실행됨")
        expect(self.remembered("review") == 1, "검토의 글이 임시 MEMORY.md에 없음")
        expect(not count(self.rows(), blocked) and not self.remembered(*blocked), "구역 밖 표식이 모델이나 기억에 감")
        return found + ", 구역 밖 표식 0개"

    def renewed(self, topic: str, word: str, name: str) -> str:
        """거둔 뒤 두 번 말해 검토까지 돌린다. 그 뒤 모델이 받은 모든 요청에 표식이 없고 새 세션 하나로 이어져야 한다."""
        since = len(self.rows())
        first = self.say(topic, name + "-after")
        self.say(topic, name + "-again", reviewed=True)
        rows = self.rows(since=since)
        expect(not count(rows, {word}), f"거둔 뒤 모델이 받은 표식 {count(rows, {word})}개")
        expect(not self.remembered(word), "임시 MEMORY.md에 표식이 있음")
        expect(self.rotated(topic) == 1 and first[0]["guide"], f"새 세션으로 가지 않음(바꾼 횟수 {self.rotated(topic)})")
        expect(not self.given(topic), "건넨 기록이 비워지지 않음")
        reviews = sum(r["scenario"] == "devroom_review_done" for r in rows)
        return f"거둔 뒤 요청 {len(rows)}개(검토 {reviews}번)에 표식 0개"

    def check_withdraw(self) -> str:
        topic = self.development("건넨 뒤 거둠")
        self.say(topic, "gone-open")
        memory_id, ref = self.memory_of("ginger", topic)
        rows = self.say(topic, "gone-read", ["know", {"do": "read", "ref": ref}], reviewed=True)
        expect(rows[-1]["results"] == ["know:ok"] and count(rows, {"ginger"}, {"tool"}), "구역 안 기억을 읽지 못함")
        for n in range(1, 5):  # Hermes는 뒤쪽 대화를 그대로 두므로 압축할 만큼 길어질 때까지 채운다
            self.say(topic, f"gone-fill-{n}", *(["doc", name, LONG_WORD] for name in READING))
            status, done = self.api.call("POST", f"/topics/{topic}/agents/{EMPLOYEE}/compress", {})
            need(status == 200, f"압축 HTTP {status}")
            if done.get("compressed") and self.rows(scenario="devroom_summary"):
                break
        else:
            raise NotRun("압축이 일어나지 않음")
        kept = self.say(topic, "gone-kept")[0]
        need(count([kept], {"ginger"}), "대조: 거두기 전 압축된 세션에 표식이 남아 있지 않음")
        observe(f"K-10b compress after={n} fills, mark kept in place={','.join(sorted(p for p, w in kept['marks'] if w == 'ginger'))}")
        self.withdraw(memory_id)
        return self.renewed(topic, "ginger", "gone")

    def check_unmanage(self) -> str:
        status, _ = self.api.call("POST", "/hire", {"template": "dev_lead", "name": OTHER_EMPLOYEE, "display_name": "시험 직원"})
        need(status == 201, f"둘째 직원 고용 HTTP {status}")   # 팀장은 이미 있어 바뀌지 않는다
        topic = self.development("관리 끔")
        self.say(topic, "off-open")
        _, ref = self.memory_of("hazel", topic, profiles=(EMPLOYEE, OTHER_EMPLOYEE))
        rows = self.say(topic, "off-read", ["know", {"do": "read", "ref": ref}], reviewed=True)
        expect(rows[-1]["results"] == ["know:ok"] and count(rows, {"hazel"}, {"tool"}), "구역 안 기억을 읽지 못함")
        status, _ = self.api.call("PUT", f"/head/scope/{OTHER_EMPLOYEE}", {"managed": False})
        need(status == 200, f"관리 끄기 HTTP {status}")
        return self.renewed(topic, "hazel", "off")

    def check_running(self) -> str:
        topic = self.development("도는 차례에 거둠")
        self.say(topic, "live-open")
        memory_id, ref = self.memory_of("iris", topic)
        held, go = (self.log.parent / f"devroom-live.{end}" for end in ("held", "go"))
        read = ["know", {"do": "read", "ref": ref}]
        delivery = self.send(topic, "live", read, ["hold", "devroom-live"], read, ["know", {"do": "index"}])
        try:
            need(wait_until(held.exists, 120), "차례를 붙잡지 못함")
            before = count(self.rows("live", "devroom_act")[-1:], {"iris"}, {"tool"})
            self.withdraw(memory_id)
        finally:
            go.touch()
        need(self.answered(topic, delivery) == LEAD_REPLY, "차례가 각본대로 끝나지 않음")
        last = self.rows("live", "devroom_act")[-1]
        expect(last["results"][:2] == ["know:ok", "know:not_found"], "거둔 뒤 읽기가 거절되지 않음: " + ",".join(last["results"]))
        expect(before and count([last], {"iris"}, {"tool"}) == before, "거둔 뒤 목차에 표식이 있음")
        self.settle("live", True)
        self.residue("running turn and its review", self.rows("live"), "iris")
        return "도는 차례의 읽기 거절, " + self.renewed(topic, "iris", "live")

    @staticmethod
    def residue(where: str, rows: list[dict], word: str) -> None:
        places = sorted({place for r in rows for (place, w) in r["marks"] if w == word})
        observe(f"K-10c {where}: " + (f"잔존 있음(요청 {sum(bool(count([r], {word})) for r in rows)}개, 자리 {','.join(places)})"
                                      if places else "표식이 관측되지 않음"))

    def check_relay(self) -> str:
        """서버가 스스로 보내는 글(완료 알림)에 답하는 차례. 완료된 개발의 행을 두면 진행 알림 감시가 실제 길로 보낸다."""
        topic = self.development("알림 차례", started=1, state="completed", completed=1)
        done = wait_until(lambda: self.rows("relay", "devroom_act_done"), 120)
        need(done, "서버의 완료 알림 차례가 끝나지 않음")
        row = read_db(self.db_path, "SELECT written_by FROM messages WHERE topic_id=? AND text LIKE ? AND author_kind='user'",
                      topic, LEAD_RELAY + "%")
        need(row and row[0] == "system", "알림 글을 서버가 쓴 것으로 확인하지 못함")
        expect(done[-1]["results"] == ["mem:saved"] and self.remembered("note") == 1, "기억 도구의 글이 임시 MEMORY.md에 없음")
        self.settle("relay", False)
        fresh = self.development("새 개발")
        first = self.say(fresh, "fresh")[0]
        expect(count([first], {"note"}), "새 개발의 첫 차례에 기억이 보이지 않음")
        tools = judge_tools(self.rows("relay") + self.rows("fresh"))
        return f"새 개발의 첫 요청에 보임(자리 {','.join(sorted(p for p, w in first['marks'] if w == 'note'))}), 도구 목록 {tools}"

    def check_kept(self) -> str:
        """헤드를 지정한 뒤에는 정리 담당도 모델을 부르므로 마지막에 한다."""
        status, head = self.api.call("GET", "/head")
        need(status == 200, f"헤드 조회 HTTP {status}")
        status, head = self.api.call("PUT", "/head", {"profile": "default", "revision": head.get("revision")})
        need(status == 200 and head.get("project_id"), f"헤드 지정 HTTP {status}")
        room = self.topic("짝인 헤드 대화", head["project_id"])
        status, sent = self.api.call("POST", f"/topics/{room}/messages", {"text": "안녕하세요", "to": ["default"]})
        need(status == 201 and self.answered(room, sent["deliveries"][0]["id"]), "헤드의 첫 답 없음")
        topic = self.development("기억에 옮긴 뒤 거둠", head_topic_id=room)
        self.say(topic, "kept-open")
        memory_id, ref = self.memory_of("juniper", topic)
        rows = self.say(topic, "kept-read", ["know", {"do": "read", "ref": ref}], review=[["mem", "juniper"]], reviewed=True)
        expect(rows[-1]["results"] == ["know:ok"], "구역 안 기억을 읽지 못함")
        need(self.remembered("juniper") == 1, "거두기 전 검토가 표식을 기억에 옮기지 못함")
        before, since = self.memory.read_bytes(), len(self.rows())
        self.withdraw(memory_id)
        first = self.say(topic, "kept-after")
        self.say(topic, "kept-again", reviewed=True)
        after = self.rows(since=since)
        own = [r for r in after if (r["id"] or "").startswith("kept-")]
        expect(self.memory.read_bytes() == before, "임시 MEMORY.md가 바뀜")
        expect(self.rotated(topic) == 1 and first[0]["guide"], f"새 세션으로 가지 않음(바꾼 횟수 {self.rotated(topic)})")
        expect(not count(own, {"juniper"}, {"user", "assistant", "tool"}), "새 세션에 보낸 글에 표식이 있음")
        self.residue("Hermes memory in the new session", own, "juniper")
        self.residue("other requests after withdrawal", [r for r in after if r not in own], "juniper")
        notices = lambda: [m for m in self.messages(room) if "거두기 전에 팀장에게 건넨 항목이" in (m.get("text") or "")]
        wait_until(notices, 30)
        expect(["건넨 항목이 1개" in m["text"] for m in notices()] == [True], f"헤드 알림이 {len(notices())}번이거나 건수가 다름")
        return "임시 MEMORY.md 바이트 그대로, 새 세션에 보낸 글에 표식 0개, 헤드 알림 1번(1개)"

    def check_outside(self) -> str:
        """처음부터 막힌 것은 그 뒤 팀장의 어느 요청에도 나오면 안 된다. 헤드를 지정한 뒤의 헤드·정리 담당 요청은 세지 않는다."""
        need(self.outside, "막힌 기억을 준비하지 못함")
        rows = self.rows(scenario="devroom_")
        expect(not count(rows, self.outside), f"표식 {count(rows, self.outside)}개")
        expect(not self.remembered(*self.outside), "임시 MEMORY.md에 표식이 있음")
        return f"요청 {len(rows)}개에 표식 0개"

    def check_tools(self) -> str:
        rows = self.rows(scenario="devroom_act") + self.rows(scenario="devroom_review")
        for place in ("tools", "listed"):
            observe(f"lead {'direct' if place == 'tools' else 'deferred'} tools="
                    + (",".join(sorted({name for r in rows for name in r[place]})) or "none"))
        judged = judge_tools(rows)
        shown = {name: args for name, args in SCREEN_TOOLS.items() if any(name in r["tools"] + r["listed"] for r in rows)}
        if not shown:
            return judged
        observe(f"K-14 desktop_ui tools shown={','.join(shown)}(file, terminal, browser, code_execution 툴셋이 아님)")
        topic = self.development("화면 도구")
        last = self.say(topic, "screen", *(["tool", name, args, "bridge"] for name, args in shown.items()))[-1]
        expect(all(part.endswith((":error", ":denied", ":missing")) for part in last["results"]),
               "화면 도구가 답을 받음: " + ",".join(last["results"]))
        return f"{judged}, 화면 도구는 답을 받지 못함({' '.join(last['results'])})"


def run(args, report: Report, checks: Checks) -> None:
    lead = run_profile(args, report)
    if lead is None:
        return
    try:
        lead.align()
    except NotRun as exc:
        report.add(False, "Devroom 준비: 팀장의 툴셋과 설정", str(exc))
    else:
        for key in CHECKS:
            checks.do(key, getattr(lead, "check_" + key))
    check_default_model(lead.api, report)   # 팀장의 모델이 바뀌므로 위의 차례들이 끝난 뒤에 한다


def run_profile(args, report: Report) -> Lead | None:
    """첫 부분. 둘째 부분을 돌릴 수 있으면 그 준비를 돌려준다."""
    home, binary = args.home, args.hermes_bin
    root = home.resolve().parents[1]
    base = re.fullmatch(r"http://127\.0\.0\.1:([0-9]+)", args.base)
    if (root.parent != Path("/tmp").resolve() or not re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            or Path(os.environ["HERMES_HOME"]).resolve() != home.resolve() or not base or base[1] == "9119"
            or (home / "profiles" / EMPLOYEE).exists()):
        raise ValueError("isolated runtime required")
    prepare_reading(home, args.work)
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
    return Lead(api, home, binary, args.model_log, project["id"], topic["id"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", required=True)
    for name in ("--password-file", "--home", "--work", "--hermes-bin", "--model-log"):
        parser.add_argument(name, required=True, type=Path)
    report = Report()
    checks = Checks(report)
    try:
        run(parser.parse_args(), report, checks)
    except Exception as exc:
        report.add(False, "Devroom 검사 중단", own_lines(exc))
    checks.close()
    return 1 if report.failed() else 0


if __name__ == "__main__":
    sys.exit(main())
