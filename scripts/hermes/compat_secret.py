"""check-compat.sh --secret-rpc-only와 --secret 전용. 시크릿 대화가 기대는 Hermes 동작을 임시 환경의 실제 게이트웨이에서 확인한다.

- `rpc`(T-0): 게이트웨이에 웹소켓으로 직접 묻는다. HEJO의 새 기능에 기대지 않는다. 게이트웨이를 다시 켜는 일은 check-compat.sh가 맡으므로
  세 단계로 나눈다: `open`(열기·검색·압축·삭제·정리) → 정상 재시작 → `restarted`(도구 다시 확인, 답 도중 종료 준비) → 갑자기 꺼짐 →
  `crashed`(죽은 접수, 남은 파일, 로그). 단계 사이의 세션 번호만 임시 폴더의 상태 파일에 둔다.
- `rest`(T-1): 같은 것을 HEJO의 REST 경로로 확인한다. 웹앱은 게이트웨이와 다른 프로세스다(운영과 같은 배치).

세션은 HEJO가 열 방식 그대로 `source: "tool"`과 `toolsets`로 연다. 사용자 글은 80자가 넘는 안내 뒤에 줄을 바꾸고 적는다.
표식은 fake_model_server.py의 고정 가짜 값이다. 지운 뒤에는 세션 번호가 아니라 표식으로 저장소(SQL·MATCH)와 파일을 뒤진다.

실제 결과가 계획(docs/changes/secret-topic/handoff.md 8절)과 다르면 FAIL이다. 통과 기준이 아닌 관측은 OBSERVED로 남긴다.
출력에는 도구 이름·표 이름·상태·건수만 쓴다(본문·식별자·경로 없음). 판정 함수 자체 시험은 `test_secret_compat.py`.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import os
import re
import secrets
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
from pathlib import Path

import fake_model_server as model
from check_compat import Api, completed_reply, login, wait_until

OWNER = "default"                      # 게이트웨이를 띄운 직원
STAFF = model.SECRET_STAFF             # 게이트웨이를 띄우지 않은 직원
OTHER = "hejo-secret-other"            # 다른 직원의 대화를 들여다보는 직원
ROTATE = "hejo-secret-rotate"          # compression.in_place가 꺼진 직원(관측만)
# 계획 4절 (2)의 표: 넘기는 툴셋 → 그 툴셋이 줄 수 있는 도구
ALLOWED = {"search": {"web_search"}, "x_search": {"x_search"}, "clarify": {"clarify"}, "hejo_head": {"hejo_head"}}
TOOLSETS = ("search", "x_search", "clarify")
BRIDGE = frozenset(model.BRIDGE_NAMES)
GUIDE = ("[시크릿 대화 안내] 이미 아는 기억은 답에 써도 됩니다. 이 대화의 내용은 새로 기억하거나 어디에도 저장하지 마세요. "
         "쓸 수 있는 도구는 웹 검색과 되묻기뿐이고, 다른 일은 일반 대화에서 부탁해 달라고 알려 주세요. 화면은 마크다운을 보여 줍니다.")
HUSH = (model.MARK_USER, model.MARK_ANSWER, model.MARK_SUMMARY, model.MARK_TITLE)  # 지운 뒤 어디에도 없어야 하는 표식
FILLER = " sample" * 2000              # 압축할 만큼 긴 글(시험 모델의 창은 65536)
TURN_SECONDS = 120
REVIEW_SECONDS = 45
ERASE_SECONDS = 120                    # AC-5.1: 주제를 지운 뒤 Hermes에서 사라질 때까지
DAY = 86400
# state_meta의 삭제 자취. result는 짝인 terminal_admission에 retired_at이 있을 때만 자취다(살아 있는 세션의 결과도 같은 이름을 쓴다).
TOMBSTONES = ("gateway.terminal_admission.v1.", "gateway.terminal_identity.v1.", "gateway.terminal_worker.v1.")
RESULT = "gateway.admission.result.v1."
NUMBERS = ("gateway.retired_session.v1.", "gateway.retired_route.v1.", "gateway.mutation.v1.")
# 지운 세션의 번호가 남는 표와 그 칸 전부. 칸이 정확히 이것뿐일 때만 번호 표시다(글이나 제목이 들어갈 칸이 없다).
JOURNAL, RARE = "sessions_change_journal", "message_rare_rows"  # 세션 목록의 변경 기록, 드문 종류의 글이 있는 줄 번호(v1.1.0부터)
NUMBER_TABLES = {JOURNAL: ("revision", "session_id"), RARE: ("session_id", "kind", "id")}
RARE_KINDS = frozenset({"todo", "absorbed", "user"})
SHADOWS = ("_data", "_idx", "_docsize", "_config")
STORE_FILES = ("state.db", "state.db-wal", "state.db-shm")


class ProbeFailure(Exception):
    """정해진 사유만 전달한다. 외부 예외 메시지를 넣지 않는다."""


class Refused(ProbeFailure):
    """게이트웨이의 거절. 메서드 이름과 코드·사유·필드 이름만 담는다."""

    def __init__(self, method, error):
        data = error.get("data") if isinstance(error.get("data"), dict) else {}
        self.code, self.reason, self.field = error.get("code"), word(data.get("reason")), word(data.get("field"))
        super().__init__(f"{method} 거절 code={self.code} reason={self.reason} field={self.field}")

    def shape(self):
        return f"거절 code={self.code} reason={self.reason} field={self.field}"


def word(value):
    """고정 낱말만 그대로 보인다. 글이 섞일 수 있는 값은 가린다."""
    return value if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", value) else "없음" if value is None else "(글)"


# -- 판정(순수 함수) -------------------------------------------------------------------------------------------------
def verdict(*reasons):
    found = [reason for reason in reasons if reason]
    return not found, "; ".join(found)


def names_of(row, key):
    value = row.get(key, "none")
    return set() if value == "none" else set(value.split(","))


def allowed_tools(toolsets):
    return set().union(*(ALLOWED[name] for name in toolsets)) if toolsets else set()


def judge_tools(rows, toolsets):
    """모델이 받은 도구가 넘긴 툴셋의 것뿐인가. 대행 도구 셋은 있어도 되지만 그 안내의 이름도 표 안이어야 한다."""
    if not rows:
        return False, "모델 요청이 없음"
    allowed, extra, hidden, unread, missing = allowed_tools(toolsets), set(), set(), False, set()
    for row in rows:
        tools, listed = names_of(row, "tools"), names_of(row, "listed")
        extra |= tools - allowed - BRIDGE
        hidden |= listed - allowed
        unread |= row.get("odd") != "0" or row.get("unlisted") != "no"
        # 대행 도구는 뒤에 숨긴 도구가 있을 때만 있어야 한다. 안내에 이름이 없으면 무엇이 숨었는지 알 수 없다
        unread |= bool(tools & BRIDGE) and not listed
        missing |= (allowed & {"web_search", "clarify"}) - tools - listed
    return verdict(f"표에 없는 도구 {','.join(sorted(extra))}" if extra else None,
                   f"대행 안내에 표에 없는 이름 {','.join(sorted(hidden))}" if hidden else None,
                   "이름을 확인할 수 없는 도구가 있음" if unread else None,
                   f"넘긴 도구가 보이지 않음 {','.join(sorted(missing))}" if missing else None)


def judge_exact(rows, expected):
    """목록의 모양: 모든 요청의 도구가 정확히 이것뿐인가(대행 도구도 없다)."""
    if not rows:
        return False, "모델 요청이 없음"
    seen = {(row.get("tools"), row.get("listed"), row.get("odd")) for row in rows}
    want = {(",".join(sorted(expected)) or "none", "none", "0")}
    return verdict(None if seen == want else "받은 도구 " + " / ".join(sorted(f"{tools} (대행 안내 {listed})" for tools, listed, _ in seen)))


def judge_memory(rows):
    """기억과 성격의 표식이 모든 요청의 입력에 있는가."""
    if not rows:
        return False, "모델 요청이 없음"
    return verdict(*(f"{label} 표식이 입력에 없음" if any(row.get(key) != "yes" for row in rows) else None
                     for key, label in (("memory", "MEMORY.md"), ("profile", "USER.md"), ("soul", "SOUL.md"))))


def judge_busy(rows, searches):
    """도구를 많이 부른 턴이 정말 있었고 검색 결과를 받았는가."""
    last = rows[-1] if rows else {}
    return verdict(None if last.get("results") == str(searches) and last.get("searched") == "yes"
                   else f"검색 결과 {last.get('results', '0')}건(기대 {searches}건)")


def judge_review(reviews):
    """일반 대화 뒤에는 검토가 돌고(검출기가 살아 있음), 시크릿 대화의 글을 든 검토는 없는가."""
    if not any(row.get("normal") == "yes" for row in reviews):
        return False, "일반 대화의 검토 호출이 보이지 않아 판단할 수 없음"
    leaked = sum(row.get("hush") == "yes" for row in reviews)
    return verdict(f"시크릿 대화의 글을 든 검토 호출 {leaked}건" if leaked else None)


def judge_same(before, after, label):
    """파일이나 옆 세션의 지문이 그대로인가. 이름은 그대로 내지 않고 건수만 적는다."""
    if not before:
        return False, f"비교할 {label}이 없음"
    gone, new = before.keys() - after.keys(), after.keys() - before.keys()
    changed = [key for key in before.keys() & after.keys() if before[key] != after[key]]
    return verdict(f"{label} 사라짐 {len(gone)}·생김 {len(new)}·바뀜 {len(changed)}" if gone or new or changed else None)


def judge_search(normal_id, secret_id, seen):
    """seen: {'normal'|'hush'|'recent': 결과의 세션 번호 목록 또는 None(결과를 읽지 못함)}."""
    if any(seen.get(key) is None for key in ("normal", "hush", "recent")):
        return False, "검색 결과를 읽지 못함"
    return verdict(None if normal_id in seen["normal"] else "일반 세션의 표식이 찾아지지 않음",
                   f"시크릿 표식의 검색 결과 {len(seen['hush'])}건" if seen["hush"] else None,
                   None if normal_id in seen["recent"] else "최근 목록에 일반 세션이 없음",
                   "최근 목록에 시크릿 세션이 있음" if secret_id in seen["recent"] else None)


def kind_of(row, retired):
    """저장소 한 줄의 분류: 삭제 자취·번호 표시·그 밖(표.열 또는 state_meta의 접두어)."""
    if row["column"] == "session_id" and tuple(row.get("columns", ())) == NUMBER_TABLES.get(row["table"]):
        return "번호 표시"
    if row["table"] != "state_meta":
        return f"{row['table']}.{row['column']}"
    key = row["key"]
    if key.startswith(RESULT):
        return "자취" if key[len(RESULT):] in retired else RESULT + "*(살아 있는 접수)"
    if key.startswith(TOMBSTONES):
        return "자취"
    prefix = next((p for p in NUMBERS if key.startswith(p)), None)
    if prefix:
        return "번호 표시"
    return "state_meta:" + re.sub(r"[^A-Za-z_.:]+.*", "*", key.rpartition(".")[0] or key)


def judge_present(store):
    """지우기 전에는 일반 표와 검색에서 표식이 찾아지는가(찾는 방법이 맞는지 먼저 본다)."""
    return verdict(None if any(row["table"] == "messages" for row in store["rows"]) else "지우기 전 일반 표에서 표식을 찾지 못함",
                   None if store["match"] and all(store["match"].values()) else "지우기 전 검색 색인에서 표식을 찾지 못함")


def judge_erased(store, *, cleaned):
    """지운 뒤 표식이 삭제 자취에만 있는가. 정리한 뒤(cleaned)에는 어디에도 없어야 한다."""
    kinds = {kind_of(row, store["retired"]) for row in store["rows"]}
    left = kinds if cleaned else kinds - {"자취"}
    found = {name: n for name, n in store["match"].items() if n}
    return verdict(f"표식이 남은 곳 {', '.join(sorted(left))}" if left else None,
                   f"검색에 남음 {', '.join(sorted(found))}" if found else None,
                   None if store["match"] else "검색 색인을 확인하지 못함")


def judge_numbers(store, *, cleaned):
    """세션 번호가 남은 줄이 허용한 자취와 번호 표시뿐인가."""
    allowed = {"번호 표시"} if cleaned else {"번호 표시", "자취"}
    left = {kind_of(row, store["retired"]) for row in store["rows"]} - allowed
    return verdict(f"세션 번호가 남은 곳 {', '.join(sorted(left))}" if left else None)


def judge_number_tables(columns, kinds):
    """번호만 남는 표에 글이나 제목이 들어갈 칸과 값이 없는가. 표가 없는 판(빈 목록)은 남을 것도 없다."""
    return verdict(*(f"{table}의 칸이 다름 {','.join(columns[table])}" if columns[table] and tuple(columns[table]) != expected else None
                     for table, expected in NUMBER_TABLES.items()),
                   None if set(kinds) <= RARE_KINDS else f"{RARE}에 모르는 종류 {len(set(kinds) - RARE_KINDS)}가지")


def number_tables(db):
    """`judge_number_tables`에 줄 칸과 종류. 세션 번호가 빈 줄은 Hermes가 표를 어디까지 채웠는지 적는 자리라 뺀다."""
    columns = {table: columns_of(db, table) for table in NUMBER_TABLES}
    kinds = [row[0] for row in db.execute(f"SELECT DISTINCT kind FROM {RARE} WHERE session_id <> ''")] if "kind" in columns[RARE] else []
    return columns, kinds


def judge_titled(titles, mark):
    """지우기 전에 Hermes가 지은 제목이 정말 저장됐는가(없으면 '제목이 남지 않음'이 뜻이 없다)."""
    return verdict(None if any(mark in (title or "") for title in titles) else "Hermes가 지은 제목이 저장되지 않아 판단할 수 없음")


def judge_deleted(result, count):
    return verdict(None if result.get("deleted") == count else f"지운 수 {result.get('deleted')}(기대 {count})",
                   None if result.get("skipped_ids") == [] else f"건너뛴 세션 {len(result.get('skipped_ids') or [])}개")


def judge_compressed(proof):
    """압축이 실제로 일어났는가: 요약이 같은 세션의 살아 있는 글에 들어갔고, 표식이 든 원문은 접힌 줄로 남았다."""
    return verdict(None if proof["status"] == "ok" else f"압축 결과 {proof['status']}",
                   None if proof["summary"] else "저장된 대화에 요약이 없음",
                   None if proof["archived"] else "접힌 원문이 없음")


def judge_leftovers(files):
    """files: [(임시 홈에서 본 가린 경로, 직원 폴더에서 본 경로)]. 계획 10절에 적힌 파일만 남을 수 있다."""
    extra = sorted({shown for shown, inner in files if not known_leftover(inner)})
    return verdict(f"10절에 없는 파일 {len(extra)}종: {', '.join(extra[:8])}" if extra else None)


def known_leftover(inner):
    return re.fullmatch(r"sessions/(request_dump_[^/]+\.json|[^/]+\.jsonl)|pending_messages/.+", inner) is not None


def judge_crash(steps):
    """답 도중 꺼진 세션: 접수가 결과 모름으로 남아 건너뛰고, 거둔 뒤에는 지워지는가."""
    if steps.get("before") != "started" or steps.get("after") is None:
        return False, "답 도중에 끝난 접수를 만들지 못함"
    return verdict(None if steps["after"] == "unknown" else f"다시 켠 뒤 접수 상태 {steps['after']}(기대 unknown)",
                   None if steps.get("first") == "skipped" else "접수를 거두기 전인데 건너뛰지 않음",
                   None if steps.get("last") == "deleted" else "접수를 거둔 뒤에도 지워지지 않음")


def judge_logs(found, files):
    if not files:
        return False, "확인할 로그가 없음"
    return verdict(f"표식이 든 로그 {', '.join(sorted(found))}" if found else None)


# -- 저장소와 파일 ---------------------------------------------------------------------------------------------------
def quote(name):
    return '"' + name.replace('"', '""') + '"'


def read_only(path):
    db = sqlite3.connect(Path(path).resolve().as_uri() + "?mode=ro", uri=True, timeout=20)
    db.row_factory = sqlite3.Row
    return db


def tables(db):
    """(모든 일반 표, 검색 표). 검색 색인의 속표(_data·_idx·_docsize·_config)만 뺀다."""
    rows = db.execute("SELECT name, sql FROM sqlite_master WHERE type = 'table'").fetchall()
    search = [r["name"] for r in rows if re.match(r"\s*CREATE\s+VIRTUAL\s+TABLE", r["sql"] or "", re.I)]
    shadow = {name + tail for name in search for tail in SHADOWS}
    return [r["name"] for r in rows if r["name"] not in shadow and r["name"] not in search], search


def columns_of(db, table):
    """표의 모든 칸(숨은 칸과 계산된 칸까지). 없는 표는 빈 목록."""
    return [row["name"] for row in db.execute(f"PRAGMA table_xinfo({quote(table)})")]


def ask(path, query):
    """저장소를 읽기 전용으로 열어 한 번 묻는다."""
    db = read_only(path)
    try:
        return query(db)
    finally:
        db.close()


def look(path, needles, *, match=True):
    """저장소에서 낱말을 찾는다. 일반 표는 모든 열을, 검색 표는 MATCH로 본다. 값은 돌려주지 않는다."""
    db = read_only(path)
    try:
        plain, search = tables(db)
        found = []
        for table in plain:
            columns = columns_of(db, table)
            for column in columns:
                for needle in needles:
                    where = f"FROM {quote(table)} WHERE instr(CAST({quote(column)} AS BLOB), CAST(? AS BLOB)) > 0"
                    if table == "state_meta":
                        found += [{"table": table, "column": column, "key": row["key"], "needle": needle}
                                  for row in db.execute(f"SELECT key {where}", (needle,))]
                    elif count := db.execute(f"SELECT count(*) {where}", (needle,)).fetchone()[0]:
                        found.append({"table": table, "column": column, "key": "", "needle": needle, "count": count, "columns": columns})
        hits = {}
        for table in search if match else ():
            hits[table] = sum(db.execute(f"SELECT count(*) FROM {quote(table)} WHERE {quote(table)} MATCH ?",
                                         (f'"{needle}"',)).fetchone()[0] for needle in needles)
        prefix = TOMBSTONES[0]
        retired = {row["key"][len(prefix):] for row in db.execute(
            "SELECT key FROM state_meta WHERE key GLOB ? AND json_valid(value) AND json_extract(value, '$.retired_at') IS NOT NULL",
            (prefix + "*",))}
        return {"rows": found, "match": hits, "retired": retired}
    finally:
        db.close()


def fingerprints(path, skip=()):
    """지우지 않을 세션마다 메시지 전체의 지문."""
    db = read_only(path)
    try:
        out = {}
        for row in db.execute("SELECT id, source FROM sessions").fetchall():
            if row["id"] in skip:
                continue
            digest = hashlib.sha256(str(row["source"]).encode())
            for message in db.execute("SELECT id, role, content, active, compacted FROM messages WHERE session_id = ? ORDER BY id", (row["id"],)):
                digest.update(repr(tuple(message)).encode())
            out[row["id"]] = digest.hexdigest()
        return out
    finally:
        db.close()


def age_tombstones(path, days):
    """삭제 자취의 시각만 옮긴다. 시험에서만 쓰는 쓰기다."""
    db = sqlite3.connect(path, timeout=20)
    try:
        with db:
            return db.execute("UPDATE state_meta SET value = json_set(value, '$.retired_at', json_extract(value, '$.retired_at') - ?) "
                              "WHERE json_valid(value) AND json_type(value) = 'object' AND json_extract(value, '$.retired_at') IS NOT NULL",
                              (days * DAY,)).rowcount
    finally:
        db.close()


def masked(path):
    return re.sub(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}|[0-9a-f]{12,}|\d{6,}", "<번호>", path)


def contents(path):
    data = path.read_bytes()
    if path.suffix == ".gz":
        try:
            data += gzip.decompress(data)
        except (OSError, EOFError):
            pass
    return data


def marked_files(home, needles, *, skip=()):
    """임시 홈의 모든 파일에서 표식을 찾는다. 직원 폴더의 저장소 세 이름만 정확히 뺀다(그 안은 SQL로 본다)."""
    wanted = [needle.encode() for needle in needles]
    found = []
    for folder, folders, files in os.walk(home):
        here = Path(folder)
        folders[:] = [name for name in folders if here / name not in skip and not (here / name).is_symlink()]
        staff = here == home or here.parent == home / "profiles"
        for name in files:
            path = here / name
            if (staff and name in STORE_FILES) or path.is_symlink() or not path.is_file():
                continue
            try:
                data = contents(path)
            except OSError:
                continue
            if any(needle in data for needle in wanted):
                outer = path.relative_to(home)
                inner = Path(*outer.parts[2:]) if outer.parts[0] == "profiles" and len(outer.parts) > 2 else outer
                found.append((masked(str(outer)), str(inner)))
    return found


def staff_files(home):
    """기억·성격·스킬 파일의 지문. 스킬 폴더의 점으로 시작하는 관리 파일은 따로 본다."""
    out, managed = {}, {}
    paths = [home / "SOUL.md", *(home / "memories").rglob("*"), *(home / "skills").rglob("*")]
    for path in paths:
        if path.is_file() and "__pycache__" not in path.parts:
            inner = path.relative_to(home)
            hidden = any(part.startswith(".") for part in inner.parts) or path.suffix == ".lock"
            (managed if hidden else out)[str(inner)] = hashlib.sha256(path.read_bytes()).hexdigest()
    return out, managed


def log_files(home, extra=()):
    found = {path for path in home.rglob("*.log*") if path.is_file()}
    for logs in [home / "logs", *home.glob("profiles/*/logs")]:
        found |= {path for path in logs.rglob("*") if path.is_file()}
    return sorted(found | {path for path in extra if path.is_file()})


def logs_with(files, needles, home):
    wanted = [needle.encode() for needle in needles]
    return {masked(str(path.relative_to(home)) if path.is_relative_to(home) else path.name)
            for path in files if any(needle in contents(path) for needle in wanted)}


def found_sessions(text):
    """session_search 결과 글에서 세션 번호 목록. 대행 호출이나 안내 문구가 결과를 감싸도 찾는다. 못 찾으면 None."""
    def dig(value, depth=0):
        if depth > 6:
            return None
        if isinstance(value, dict):
            if isinstance(value.get("results"), list) and all(isinstance(row, dict) for row in value["results"]) and "mode" in value:
                return [row.get("session_id") for row in value["results"]]
            inner = list(value.values())
        elif isinstance(value, list):
            inner = value
        elif isinstance(value, str):
            at = value.find("{")
            while at >= 0:
                try:
                    parsed, _ = json.JSONDecoder().raw_decode(value, at)
                except ValueError:
                    parsed = None
                if (hit := dig(parsed, depth + 1)) is not None:
                    return hit
                at = value.find("{", at + 1)
            return None
        else:
            return None
        return next((hit for item in inner if (hit := dig(item, depth + 1)) is not None), None)
    return dig(text)


def model_rows(text):
    """가짜 모델 기록의 시크릿 각본 줄."""
    rows = []
    for line in text.splitlines():
        fields = dict(part.split("=", 1) for part in line.split() if "=" in part)
        if fields.get("scenario", "").startswith("secret_"):
            rows.append(fields)
    return rows


def secret_text(scene, mark=model.MARK_USER, extra=""):
    """HEJO가 보낼 모양: 80자가 넘는 안내, 줄바꿈, 표식이 든 글."""
    return f"{GUIDE}\n{mark} 시험 글 [[secret:{scene}]]{extra}"


# -- 게이트웨이 -----------------------------------------------------------------------------------------------------
class Gateway:
    """한 직원의 게이트웨이 연결(HEJO가 붙는 방식과 같다). 자기 스레드가 응답과 이벤트를 모은다."""

    def __init__(self, home):
        from websockets.sync.client import connect

        info = wait_until(lambda: self._attach(home), 90)
        if not info:
            raise ProbeFailure("게이트웨이 연결 정보를 받지 못함")
        self.ws = connect(info["url"], subprotocols=info["protocols"], open_timeout=20, max_size=None)
        self.changed, self.lock = threading.Condition(), threading.Lock()
        self.replies, self.events, self.rid = {}, [], 0
        threading.Thread(target=self._read, daemon=True).start()
        self.call("client.capabilities", server_requests=True)
        self.describe = self.call("runtime.describe")

    @staticmethod
    def _attach(home):
        from hermes_cli.chat_launch import hermes_command

        done = subprocess.run(hermes_command(["gateway", "attach", "--json"]), env=dict(os.environ, HERMES_HOME=str(home)),
                              capture_output=True, text=True, timeout=60)
        return json.loads(done.stdout.strip().splitlines()[-1]) if done.returncode == 0 and done.stdout.strip() else None

    def _read(self):
        try:
            for frame in self.ws:
                data = json.loads(frame)
                with self.changed:
                    if data.get("method") == "event":
                        self.events.append(data.get("params") or {})
                    elif "id" in data and "method" not in data:
                        self.replies[data["id"]] = data
                    self.changed.notify_all()
                if "id" in data and "method" in data:  # 서버가 묻는 요청은 HEJO처럼 받지 않는다고 답한다
                    with self.lock:
                        self.ws.send(json.dumps({"jsonrpc": "2.0", "id": data["id"], "error": {"code": -32601, "message": "unsupported"}}))
        except Exception:  # noqa: BLE001 - 끊기면 기다리던 쪽이 시간 초과로 알린다
            pass

    def call(self, method, seconds=60, **params):
        with self.lock:
            self.rid += 1
            rid = self.rid
            self.ws.send(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}))
        with self.changed:
            if not self.changed.wait_for(lambda: rid in self.replies, seconds):
                raise ProbeFailure(f"{method} 응답 없음")
            reply = self.replies.pop(rid)
        if "error" in reply:
            raise Refused(method, reply["error"] or {})
        return reply.get("result") or {}

    def event(self, session, check, seconds, start=0):
        """그 세션의 이벤트 중 조건에 맞는 첫 이벤트. 없으면 None."""
        def pick():
            return next((e for e in self.events[start:] if e.get("session_id") == session and check(e)), None)
        with self.changed:
            self.changed.wait_for(pick, seconds)
            return pick()

    def open(self, cwd, *, source="tool", toolsets=None):
        params = {"source": source, "request_id": "tsess_" + secrets.token_hex(12), "cwd": str(cwd), "client": {"name": "hejo"}}
        if toolsets is not None:
            params["toolsets"] = list(toolsets)
        session = self.call("session.create", **params).get("session_id")
        if not isinstance(session, str) or not session:
            raise ProbeFailure("세션 번호 없음")
        self.call("config.set", session_id=session, key="verbose", value="all")  # HEJO가 세션마다 하는 설정
        return session

    def submit(self, session, text):
        return self.call("prompt.submit", session_id=session, submission_id="dlv_" + secrets.token_hex(12), text=text)

    def finish(self, session, admission, seconds=TURN_SECONDS):
        done = self.event(session, lambda e: e.get("type") == "message.complete" and admission in (
            e.get("admission_id"), (e.get("payload") or {}).get("admission_id")), seconds)
        if done is None:
            raise ProbeFailure("턴의 끝을 받지 못함")
        return done.get("payload") or {}

    def prune(self, ids):
        return self.call("session.prune", 120, ids=list(ids))

    def clean(self):
        """HEJO의 clear_deleted가 보낼 요청 그대로."""
        return self.call("session.prune", 120, filters={"source": "hejo-none", "older_than_days": 36500})

    def compress(self, session):
        """HEJO의 GatewayPool.mutate와 같은 요청. (상태, 응답 또는 None)."""
        snapshot = self.call("session.resume", session_id=session, omit_messages=True)
        try:
            result = self.call("session.mutate", 300, session_id=session, request_id=secrets.token_hex(16), operation="compress", payload={},
                               expected_revision=snapshot["revision"], expected_generation=snapshot["execution_generation"])
        except Refused as exc:
            return exc.shape(), None
        status = result.get("status")
        return ("ok" if status in (None, "ok", "compressed", "committed") else word(status)), result


def say(line):
    print("OBSERVED 시크릿 " + line, flush=True)


def report(name, ok, reason=""):
    print(f"{'PASS' if ok else 'FAIL'} 시크릿 {name}" + (f": {reason}" if not ok else ""), flush=True)
    return ok


def failure(exc):
    """예외를 고정 사유와 이 파일의 줄 번호로만 옮긴다."""
    lines = [str(f.lineno) for f in traceback.extract_tb(exc.__traceback__) if Path(f.filename) == Path(__file__)]
    return (str(exc) if isinstance(exc, ProbeFailure) else type(exc).__name__) + " 위치 " + "/".join(lines)


class Probe:
    def __init__(self, args):
        self.args, self.ok, self.links = args, True, {}
        self.state = json.loads(args.state.read_text()) if args.state and args.state.exists() else {}

    # -- 공통 --
    def home(self, name):
        return self.args.home if name == OWNER else self.args.home / "profiles" / name

    def store(self, name):
        return self.home(name) / "state.db"

    def link(self, name):
        if name not in self.links:
            self.links[name] = Gateway(self.home(name))
        return self.links[name]

    def check(self, name, result):
        self.ok = report(name, *result) and self.ok
        return result[0]

    def guarded(self, title, step):
        """한 항목의 중단이 다음 항목을 막지 않는다."""
        try:
            return step()
        except Exception as exc:  # noqa: BLE001
            self.check(title, (False, "검사 중단 " + failure(exc)))
            return None

    def rows(self, scene=None, start=0):
        rows = model_rows(self.args.model_log.read_text(encoding="utf-8"))[start:]
        return [row for row in rows if scene is None or row["scenario"] == "secret_" + scene]

    def turn(self, name, session, scene, text=None):
        """한 턴을 끝까지 돌리고 (끝 이벤트의 payload, 그 각본의 모델 요청)."""
        start = len(self.rows())
        link = self.link(name)
        receipt = link.submit(session, secret_text(scene) if text is None else text)
        payload = link.finish(session, receipt.get("admission_id"))
        return payload, self.rows(scene, start)

    def tool_result(self, name, session):
        db = read_only(self.store(name))
        try:
            row = db.execute("SELECT content FROM messages WHERE session_id = ? AND role = 'tool' ORDER BY id DESC LIMIT 1", (session,)).fetchone()
        finally:
            db.close()
        return found_sessions(row[0]) if row else None

    # -- 1단계: 열기부터 정리까지 --
    def prepare(self):
        import yaml

        for name in (STAFF, OTHER, ROTATE):
            result = self.link(OWNER).call("profiles.create", name=name, clone_from=OWNER)
            if result.get("ok") is not True:
                raise ProbeFailure("직원 만들기 미확인")
        for name in (OWNER, STAFF):
            home = self.home(name)
            (home / "memories").mkdir(exist_ok=True)
            for path, mark in ((home / "memories/MEMORY.md", model.MARK_MEMORY), (home / "memories/USER.md", model.MARK_PROFILE),
                               (home / "SOUL.md", model.MARK_SOUL)):
                with path.open("a", encoding="utf-8") as target:
                    target.write(f"\n{mark}\n")
        path = self.home(OTHER) / ".env"  # X 검색의 열쇠가 없는 직원
        path.write_text("".join(line for line in path.read_text(encoding="utf-8").splitlines(True) if not line.startswith("XAI_")), encoding="utf-8")
        path = self.home(ROTATE) / "config.yaml"
        config = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        config.setdefault("compression", {})["in_place"] = False
        path.write_text(yaml.safe_dump(config, allow_unicode=True), encoding="utf-8")

    def stage_open(self):
        self.prepare()
        deleted = {OWNER: [], STAFF: []}
        kept, normal, secret = {}, {}, {}
        for name in (OWNER, STAFF):
            self.guarded(f"기억과 도구({name})", lambda n=name: self.scene_tools(n, deleted, kept, normal, secret))
        self.guarded("목록의 모양", lambda: self.scene_shapes(deleted))
        self.guarded("헤드 도구", lambda: self.scene_head(deleted))
        self.guarded("되묻기", lambda: self.scene_clarify(deleted))
        self.guarded("검색", lambda: self.scene_search(normal, secret))
        packed = self.guarded("압축", lambda: self.scene_compress(deleted)) or []
        self.guarded("모델 호출 실패", lambda: self.scene_fail(deleted))
        self.guarded("안내 없이 보낸 글", self.scene_bare)
        for name in (OWNER, STAFF):
            self.guarded(f"삭제({name})", lambda n=name: self.scene_delete(n, deleted[n], packed if n == STAFF else []))
        self.guarded("지우기 요청의 모양", lambda: self.scene_shapes_of_prune(deleted[STAFF]))
        self.guarded("compression.in_place: false", self.scene_rotate)
        self.args.state.write_text(json.dumps({"kept": kept}))

    def scene_tools(self, name, deleted, kept, normal, secret):
        link, who = self.link(name), f"({name})"
        before, managed = staff_files(self.home(name))
        kept[name] = link.open(self.args.work, toolsets=TOOLSETS)
        _, kept_rows = self.turn(name, kept[name], "kept", secret_text("kept", model.MARK_KEPT))
        session = secret[name] = link.open(self.args.work, toolsets=TOOLSETS)
        deleted[name].append(session)
        start = len(self.rows())
        payload, rows = self.turn(name, session, "many", secret_text("many", extra=f" {model.MARK_FIND}"))
        self.check(f"기억과 성격이 입력에 있음{who}", judge_memory(rows))
        self.check(f"도구는 표의 것뿐{who}", judge_tools([*kept_rows, *rows], TOOLSETS))
        say(f"받은 도구{who} " + " / ".join(sorted({f"{r['tools']} (대행 안내 {r['listed']})" for r in rows})))
        self.check(f"도구를 많이 부른 턴{who}", judge_busy(rows, model.SECRET_SEARCHES))
        # 일반 대화 하나를 뒤이어 돌려, 그 검토가 보일 때까지 기다린 뒤 시크릿 대화의 검토가 없는지 본다.
        normal[name] = link.open(self.args.work, source="gui")
        self.turn(name, normal[name], "normal", f"{model.MARK_NORMAL} 시험 글 [[secret:normal]]")
        wait_until(lambda: any(r["normal"] == "yes" for r in self.rows("review", start)), REVIEW_SECONDS, 0.2)
        self.check(f"뒤에서 도는 검토 없음{who}", judge_review(self.rows("review", start)))
        after, managed_after = staff_files(self.home(name))
        self.check(f"기억·스킬 파일 그대로{who}", judge_same(before, after, "기억·스킬 파일"))
        if managed != managed_after:
            say(f"스킬 폴더의 관리 파일 바뀜{who} " + ",".join(sorted(
                masked(key) for key in managed.keys() | managed_after.keys() if managed.get(key) != managed_after.get(key))))
        aux = [r for r in self.rows(start=start) if r["scenario"] in ("secret_title", "secret_summary", "secret_other", "secret_review")]
        say(f"뒤에서 돈 호출{who} " + (", ".join(sorted({f"{r['scenario'][7:]}(시크릿 글 {r['hush']})" for r in aux})) or "없음")
            + f", 답 상태={word(payload.get('status'))}")

    def scene_shapes(self, deleted):
        """HEJO는 되묻기를 늘 넘긴다. 이름 하나로 고르는 툴셋이 없는 목록(`[]`, `["search"]`)에는 xAI 열쇠가 있는 직원에게 Hermes가 X 검색을
        끼워 넣기 때문이다(tools/toolsets.py `_composite_toolsets`). 그 까닭이 보고서에 남도록 두 목록은 관측만 한다."""
        judged = {("clarify",): {"clarify"}, ("search", "clarify"): {"clarify", "web_search"}}
        for name, title in ((STAFF, "xAI 열쇠 있음"), (OTHER, "xAI 열쇠 없음")):
            for toolsets in (*judged, (), ("search",), ("search", "x_search")):
                session = self.link(name).open(self.args.work, toolsets=toolsets)
                if name in deleted:
                    deleted[name].append(session)
                payload, rows = self.turn(name, session, "turn")
                label = f"{title} toolsets={json.dumps(list(toolsets))}"
                if toolsets in judged:
                    self.check(f"목록의 모양 {label}", judge_exact(rows, judged[toolsets]))
                say(f"{label} → " + " / ".join(sorted({f"{r['tools']} (대행 안내 {r['listed']})" for r in rows}))
                    + f", 답 상태={word(payload.get('status'))}")
                if name not in deleted:
                    self.link(name).prune([session])

    def scene_head(self, deleted):
        """HEJO 플러그인의 지금 도구 hejo_head도 이름을 넘기면 그것만 더해지는가(플러그인은 게이트웨이를 띄운 직원에게 켜져 있다)."""
        toolsets = ("search", "clarify", "hejo_head")
        try:
            session = self.link(OWNER).open(self.args.work, toolsets=toolsets)
        except Refused as exc:
            say("hejo_head를 넘긴 세션 " + exc.shape())
            return
        deleted[OWNER].append(session)
        _, rows = self.turn(OWNER, session, "turn")
        self.check("hejo_head를 함께 넘겨도 표의 것뿐", judge_tools(rows, toolsets))
        say("hejo_head를 넘긴 세션의 도구 " + " / ".join(sorted({f"{r['tools']} (대행 안내 {r['listed']})" for r in rows})))

    def scene_clarify(self, deleted):
        link = self.link(STAFF)
        session = link.open(self.args.work, toolsets=TOOLSETS)
        deleted[STAFF].append(session)
        receipt = link.submit(session, secret_text("clarify"))
        asked = link.event(session, lambda e: e.get("type") == "clarify.request", 60)
        if asked is None:
            say("되묻기 clarify.request 이벤트가 오지 않음")
            return
        payload = asked.get("payload") or {}
        say("되묻기 clarify.request 칸=" + ",".join(sorted(payload)) + f" 선택지={len(payload.get('choices') or [])}개")
        answer = link.call("clarify.respond", session_id=session, execution_generation=payload.get("execution_generation"),
                           prompt_id=payload.get("prompt_id"), answer=model.SECRET_CHOICES[0])
        done = link.finish(session, receipt.get("admission_id"))
        text = str(done.get("text") or "")
        say(f"되묻기 답한 뒤 응답={word(answer.get('status'))} 턴={word(done.get('status'))} 고른 답이 전달됨="
            + ("예" if "HEJO_SECRET_PICKED_0" in text else "아니오"))

    def scene_search(self, normal, secret):
        session = self.link(STAFF).open(self.args.work, source="gui")
        other = self.link(OTHER).open(self.args.work, source="gui")
        for title, name, target, prefix in (("같은 직원", STAFF, session, "find"), ("다른 직원", OTHER, other, "peek")):
            seen = {}
            for what in ("hush", "normal", "recent"):  # 시크릿 표식을 먼저 찾는다. 찾는 세션의 검색어가 다음 검색에 잡힐 수 있다
                self.turn(name, target, f"{prefix}_{what}", f"시험 글 [[secret:{prefix}_{what}]]")
                seen[what] = self.tool_result(name, target)
            self.check(f"검색에서 안 찾아짐({title})", judge_search(normal[STAFF], secret[STAFF], seen))
            say(f"검색 결과 수({title}) " + " ".join(f"{key}={'못 읽음' if ids is None else len(ids)}" for key, ids in seen.items()))
        # 검색 색인에는 들어 있는데 빠진 것인지 확인한다(아직 색인되지 않아 안 나온 것이 아니다)
        self.check("시크릿 글은 색인에 있음(검색이 거른 것)", judge_present(look(self.store(STAFF), [model.MARK_FIND])))

    def proof(self, name, session, status):
        """압축의 증거를 저장소에서 센다."""
        db = read_only(self.store(name))
        try:
            def count(where, mark):
                return db.execute(f"SELECT count(*) FROM messages WHERE session_id = ? AND instr(content, ?) > 0 AND {where}", (session, mark)).fetchone()[0]
            children = db.execute("SELECT count(*) FROM sessions WHERE parent_session_id = ?", (session,)).fetchone()[0]
            return {"status": status, "summary": count("active = 1", model.MARK_SUMMARY), "archived": count("compacted = 1", model.MARK_USER),
                    "children": children}
        finally:
            db.close()

    def long_session(self, name, turns=7):
        session = self.link(name).open(self.args.work, toolsets=TOOLSETS)
        for index in range(turns):
            payload, _ = self.turn(name, session, "turn", secret_text("turn", extra=f" {index}{FILLER}"))
            if payload.get("status") != "complete":
                raise ProbeFailure("압축할 대화를 만들지 못함")
        return session

    def scene_compress(self, deleted):
        manual = self.long_session(STAFF)
        deleted[STAFF].append(manual)
        status, result = self.link(STAFF).compress(manual)
        proof = self.proof(STAFF, manual, status)
        self.check("압축 실제로 일어남(session.mutate compress)", judge_compressed(proof))
        say(f"압축(누름) 결과 상태={status} 칸={','.join(sorted(result or {})) or '없음'} 이어진 세션={proof['children']}개")
        _, rows = self.turn(STAFF, manual, "turn")
        self.check("압축한 뒤에도 도구는 표의 것뿐", judge_tools(rows, TOOLSETS))
        auto = self.long_session(STAFF, 6)
        deleted[STAFF].append(auto)
        payload, _ = self.turn(STAFF, auto, "big")
        proof = self.proof(STAFF, auto, "ok" if payload.get("status") == "complete" else word(payload.get("status")))
        self.check("압축 실제로 일어남(자동)", judge_compressed(proof))
        say(f"압축(자동) 턴={word(payload.get('status'))} 이어진 세션={proof['children']}개")
        return [manual, auto]

    def scene_fail(self, deleted):
        session = self.link(STAFF).open(self.args.work, toolsets=TOOLSETS)
        deleted[STAFF].append(session)
        self.turn(STAFF, session, "turn")
        payload, rows = self.turn(STAFF, session, "fail")
        say(f"모델 호출 실패 턴={word(payload.get('status'))} 모델 요청={len(rows)}건")
        if not rows:
            raise ProbeFailure("실패한 모델 호출이 없음")

    def scene_bare(self):
        """안내 없이 보내면 로그에 남는지 본다(안내가 필요한 까닭의 확인. 통과 조건이 아니다)."""
        session = self.link(OTHER).open(self.args.work, toolsets=TOOLSETS)
        self.turn(OTHER, session, "bare", f"{model.MARK_BARE} 시험 글 [[secret:bare]]")
        found = logs_with(log_files(self.args.home, [self.args.gateway_log]), [model.MARK_BARE], self.args.home)
        say("안내 없이 보낸 글의 표식이 든 로그 " + (", ".join(sorted(found)) or "없음"))
        self.link(OTHER).prune([session])

    def scene_delete(self, name, ids, packed):
        link, store, who = self.link(name), self.store(name), f"({name})"
        self.check(f"지우기 전에는 표식이 찾아짐{who}", judge_present(look(store, HUSH[:2])))
        neighbors = fingerprints(store, skip=ids)
        self.check(f"번호만 남는 표에 번호와 종류뿐{who}", judge_number_tables(*ask(store, number_tables)))

        def titles():
            marks = ",".join("?" * len(ids))
            return [row[0] for row in ask(store, lambda db: db.execute(f"SELECT title FROM sessions WHERE id IN ({marks})", ids).fetchall())]

        wait_until(lambda: judge_titled(titles(), model.MARK_TITLE)[0], 30)  # 제목은 턴이 끝난 뒤 따로 짓는다
        self.check(f"지우기 전에는 Hermes가 지은 제목이 있음{who}", judge_titled(titles(), model.MARK_TITLE))
        if packed:  # 압축한 두 세션만 먼저 지워 그 표식(요약)으로 확인한다
            result = link.prune(packed)
            self.check(f"압축한 세션 지우기{who}", judge_deleted(result, len(packed)))
            self.check(f"압축 뒤 지우면 요약이 자취에만 남음{who}", judge_erased(look(store, [model.MARK_SUMMARY]), cleaned=False))
            say(f"session.prune ids={len(packed)}개 응답 " + json.dumps(shape_of(result), ensure_ascii=False))
        rest = [sid for sid in ids if sid not in packed]
        result = link.prune(rest)
        self.check(f"지우기{who}", judge_deleted(result, len(rest)))
        say(f"session.prune ids={len(rest)}개 응답 " + json.dumps(shape_of(result), ensure_ascii=False))
        left = look(store, HUSH)
        self.check(f"지운 뒤 삭제 자취에만 남음{who}", judge_erased(left, cleaned=False))
        self.check(f"지운 뒤 제목이 자취 말고 남지 않음{who}", judge_erased(look(store, [model.MARK_TITLE]), cleaned=False))
        say(f"지운 직후 자취에 남은 표식{who} 사용자 글={sum(r['needle'] == model.MARK_USER for r in left['rows'])}줄 "
            f"답={sum(r['needle'] == model.MARK_ANSWER for r in left['rows'])}줄 요약={sum(r['needle'] == model.MARK_SUMMARY for r in left['rows'])}줄 "
            f"제목={sum(r['needle'] == model.MARK_TITLE for r in left['rows'])}줄")
        numbers = look(store, ids, match=False)
        self.check(f"지운 뒤 세션 번호는 자취와 번호 표시에만 있음{who}", judge_numbers(numbers, cleaned=False))
        self.check(f"옆 세션 그대로{who}", judge_same(neighbors, fingerprints(store, skip=ids), "옆 세션"))
        early = link.clean()  # 8일이 되기 전에는 아무것도 바꾸지 않는다
        still = look(store, HUSH)
        say(f"8일이 되기 전의 정리{who} deleted={early.get('deleted')} 자취의 표식 {len(left['rows'])}→{len(still['rows'])}줄")
        say(f"자취의 시각을 8일 전으로 옮김{who} {age_tombstones(store, 8)}줄")
        result = link.clean()
        say(f"session.prune filters 응답{who} " + json.dumps(shape_of(result), ensure_ascii=False))
        self.check(f"정리는 세션을 지우지 않음{who}", verdict(None if result.get("deleted") == 0 else f"deleted={result.get('deleted')}"))
        self.check(f"8일 뒤 정리하면 표식이 사라짐{who}", judge_erased(look(store, HUSH), cleaned=True))
        numbers = look(store, ids, match=False)
        self.check(f"정리한 뒤 세션 번호는 번호 표시에만 있음{who}", judge_numbers(numbers, cleaned=True))
        shown = {prefix + "*" for row in numbers["rows"] for prefix in NUMBERS if row["key"].startswith(prefix)}
        shown |= {f"{row['table']}({','.join(row['columns'])})" for row in numbers["rows"] if row["table"] != "state_meta"}
        say(f"정리한 뒤 남은 번호 표시{who} " + (", ".join(sorted(shown)) or "없음"))
        self.check(f"정리한 뒤에도 옆 세션 그대로{who}", judge_same(neighbors, fingerprints(store, skip=ids), "옆 세션"))

    def scene_shapes_of_prune(self, ids):
        link = self.link(STAFF)
        gone = ids[0]

        def shape(title, run):
            try:
                say(f"{title} → " + json.dumps(shape_of(run()), ensure_ascii=False))
            except Refused as exc:
                say(f"{title} → {exc.shape()}")

        shape("session.prune ids=[]", lambda: link.prune([]))
        shape("session.prune 이미 지운 번호", lambda: link.prune([gone]))
        shape("session.prune 없는 번호", lambda: link.prune(["hejo-no-such-session"]))
        shape("session.prune ids 501개", lambda: link.prune([f"hejo-none-{i}" for i in range(501)]))
        shape("session.prune 인자 없음", lambda: link.call("session.prune"))
        shape("session.prune ids와 filters 함께", lambda: link.call("session.prune", ids=[], filters={}))
        shape("session.resume 지운 번호", lambda: {key: None for key in link.call("session.resume", session_id=gone, omit_messages=True)})
        shape("prompt.submit 지운 번호", lambda: {key: None for key in link.submit(gone, secret_text("bare", "시험"))})
        shape("session.create 모르는 툴셋", lambda: {"session": bool(link.open(self.args.work, toolsets=("hejo_no_such_toolset",)))})

    def scene_rotate(self):
        """압축이 세션 번호를 바꾸는 설정(compression.in_place: false)의 동작. HEJO는 이 직원을 거절하므로 관측만 한다."""
        try:
            link, who = self.link(ROTATE), "in_place=false"
            manual = self.long_session(ROTATE)
            status, _ = link.compress(manual)
            proof = self.proof(ROTATE, manual, status)
            say(f"{who} 압축(누름) 결과={status} 이어진 세션={proof['children']}개 요약={proof['summary']} 접힌 원문={proof['archived']}")
            payload, _ = self.turn(ROTATE, manual, "turn")
            say(f"{who} 그 뒤의 턴={word(payload.get('status'))}")
            auto = self.long_session(ROTATE, 6)
            payload, rows = self.turn(ROTATE, auto, "big")
            proof = self.proof(ROTATE, auto, "ok")
            say(f"{who} 압축(자동) 턴={word(payload.get('status'))} 모델 요청={len(rows)}건 이어진 세션={proof['children']}개 "
                f"요약={proof['summary']} 접힌 원문={proof['archived']}")
            result = link.prune([manual, auto])
            left = look(self.store(ROTATE), HUSH)
            say(f"{who} 지우기 응답 " + json.dumps(shape_of(result), ensure_ascii=False) + " 표식이 남은 곳="
                + (", ".join(sorted({kind_of(row, left["retired"]) for row in left["rows"]})) or "없음")
                + f" 검색={sum(left['match'].values())}건")
        except Exception as exc:  # noqa: BLE001 - 통과 조건이 아니다
            say("in_place=false 관측 중단 " + failure(exc))

    # -- 2단계: 정상 재시작 뒤 --
    def stage_restarted(self):
        for name in (OWNER, STAFF):
            self.guarded(f"다시 시작한 뒤 도구({name})", lambda n=name: self.scene_kept(n))
        self.guarded("답 도중 종료 준비", self.scene_dying)
        self.args.state.write_text(json.dumps(self.state))

    def scene_kept(self, name):
        session, link, start = self.state["kept"][name], self.link(name), len(self.rows())
        before, _ = staff_files(self.home(name))
        link.call("session.resume", session_id=session, omit_messages=True)
        _, rows = self.turn(name, session, "kept", secret_text("kept", model.MARK_KEPT))
        self.check(f"다시 시작한 뒤에도 도구는 표의 것뿐({name})", judge_tools(rows, TOOLSETS))
        self.check(f"다시 시작한 뒤에도 기억과 성격이 입력에 있음({name})", judge_memory(rows))
        plain = link.open(self.args.work, source="gui")
        self.turn(name, plain, "normal", f"{model.MARK_NORMAL} 시험 글 [[secret:normal]]")
        wait_until(lambda: any(r["normal"] == "yes" for r in self.rows("review", start)), REVIEW_SECONDS, 0.2)
        self.check(f"다시 시작한 뒤에도 뒤에서 도는 검토 없음({name})", judge_review(self.rows("review", start)))
        self.check(f"다시 시작한 뒤에도 기억·스킬 파일 그대로({name})", judge_same(before, staff_files(self.home(name))[0], "기억·스킬 파일"))

    def scene_dying(self):
        """답이 흐르는 도중의 세션과 그 뒤에 줄 선 글을 만들어 둔다. 곧바로 check-compat.sh가 게이트웨이를 `-9`로 끝낸다."""
        link = self.link(STAFF)
        session = link.open(self.args.work, toolsets=TOOLSETS)
        first = link.submit(session, secret_text("slow"))["admission_id"]
        second = link.submit(session, secret_text("turn"))["admission_id"]
        if not link.event(session, lambda e: e.get("type") == "message.delta", 60):
            raise ProbeFailure("답이 흐르지 않음")
        result = link.prune([session])
        say("답하는 도중의 session.prune → " + json.dumps(shape_of(result), ensure_ascii=False))
        rows = {row["admission_id"]: row["status"] for row in link.call("session.resume", session_id=session, omit_messages=True)["pending"]}
        say("끝내기 직전 접수 " + ",".join(sorted(rows.values())))
        self.state["crash"] = {"session": session, "first": first, "second": second, "before": rows.get(first)}

    # -- 3단계: 갑자기 꺼진 뒤 --
    def stage_crashed(self):
        self.guarded("죽은 접수", self.scene_dead)
        self.guarded("남겨 둔 시크릿 세션 지우기", self.scene_last)
        self.guarded("남는 파일", self.scene_files)
        self.guarded("로그", self.scene_logs)

    def scene_dead(self):
        crash = self.state.get("crash")
        if not crash:
            raise ProbeFailure("답 도중의 세션이 없음")
        link, session = self.link(STAFF), crash["session"]
        snapshot = link.call("session.resume", session_id=session, omit_messages=True)
        rows = {row["admission_id"]: row for row in snapshot.get("pending") or []}
        say("다시 켠 뒤 접수 " + (", ".join(f"{'답하던 글' if key == crash['first'] else '줄 선 글'}={row['status']}" for key, row in rows.items()) or "없음")
            + f" queue_held={snapshot.get('queue_held')} running={snapshot.get('running')}")
        steps = {"before": crash["before"], "after": (rows.get(crash["first"]) or {}).get("status", "없음")}

        def prune():
            result = link.prune([session])
            say("죽은 접수가 있는 세션의 session.prune → " + json.dumps(shape_of(result), ensure_ascii=False))
            return "skipped" if session in (result.get("skipped_ids") or []) else "deleted" if result.get("deleted") == 1 else "none"

        steps["first"] = prune()
        for row in rows.values():  # 계획 4절 (5) 2번의 차례: 대기 접수를 거두고(_withdraw), 결과를 모르는 접수를 정리한다(_clear_unknown)
            if row["status"] != "unknown":
                try:
                    done = link.call("prompt.cancel", session_id=session, admission_id=row["admission_id"])
                    say(f"prompt.cancel({row['status']}) → status={word(done.get('status'))} outcome={word(done.get('outcome'))}")
                except Refused as exc:
                    say(f"prompt.cancel({row['status']}) → {exc.shape()}")
        for row in rows.values():
            if row["status"] == "unknown":
                done = link.call("prompt.resolve_unknown", session_id=session, admission_id=row["admission_id"],
                                 execution_generation=row["execution_generation"])
                say(f"prompt.resolve_unknown → status={word(done.get('status'))} outcome={word(done.get('outcome'))}")
        steps["last"] = prune()
        self.check("죽은 접수를 거두면 지워짐", judge_crash(steps))
        self.check("죽은 세션을 지운 뒤 삭제 자취에만 남음", judge_erased(look(self.store(STAFF), HUSH), cleaned=False))

    def scene_last(self):
        for name in (OWNER, STAFF):
            result = self.link(name).prune([self.state["kept"][name]])
            self.check(f"남겨 둔 시크릿 세션 지우기({name})", judge_deleted(result, 1))
            self.check(f"남겨 둔 시크릿 세션도 자취에만 남음({name})", judge_erased(look(self.store(name), [model.MARK_KEPT]), cleaned=False))

    def scene_files(self):
        home = self.args.home
        for name in (OWNER, STAFF, OTHER):  # 한 직원의 글이나 제목이 다른 직원의 저장소로 가지 않았는지도 함께 본다
            self.check(f"다 지운 뒤 저장소의 표식은 자취뿐({name})", judge_erased(look(self.store(name), [*HUSH, model.MARK_KEPT]), cleaned=False))
        found = marked_files(home, [*HUSH, model.MARK_KEPT], skip={self.home(ROTATE)})
        self.check("남는 파일은 10절에 적힌 것뿐", judge_leftovers(found))
        counted = {}
        for shown, _ in found:
            counted[shown] = counted.get(shown, 0) + 1
        for shown, count in sorted(counted.items()):
            say(f"남은 파일 {shown} {count}개")
        say("모델 호출 실패가 남긴 sessions/request_dump_* " + ("있음" if any("request_dump_" in inner for _, inner in found) else "없음"))
        rotated = marked_files(self.home(ROTATE), HUSH)
        say("in_place=false 직원의 남은 파일 " + (", ".join(sorted({shown for shown, _ in rotated})) or "없음"))
        outside = [path for path in (self.args.home.parent, self.args.home.parent.parent / "tmp") if path.exists()]
        extra = [shown for path in outside for shown, _ in marked_files(path, [*HUSH, model.MARK_KEPT], skip={home})]
        say("임시 HERMES_HOME 밖(HOME·TMPDIR)의 남은 파일 " + (", ".join(sorted(set(extra))) or "없음"))

    def scene_logs(self):
        files = log_files(self.args.home, [self.args.gateway_log])
        # MARK_FIND는 찾는 쪽의 검색어이기도 해서(10절의 한계) 보지 않는다
        self.check("로그에 사용자 글의 표식 없음",
                   judge_logs(logs_with(files, [model.MARK_USER, model.MARK_KEPT], self.args.home), files))
        self.check("로그에 시크릿 대화의 제목 없음", judge_logs(logs_with(files, [model.MARK_TITLE], self.args.home), files))
        say(f"확인한 로그 {len(files)}개, 답·요약의 표식이 든 로그 "
            + (", ".join(sorted(logs_with(files, [model.MARK_ANSWER, model.MARK_SUMMARY], self.args.home))) or "없음"))

    # -- T-1: HEJO의 REST 경로 --
    def rest(self):
        self.api = Api(self.args.base, login(self.args.base, "hejo", self.args.password_file.read_text().strip()))
        # 웹은 켜져 있고 되묻기는 꺼진 견본이다. 되묻기를 늘 넘기는지도 함께 보게 된다
        status, _ = self.api.call("POST", "/hire", {"template": "analyst", "name": STAFF, "display_name": "시험 직원"})
        self.check("HEJO 직원 고용", verdict(None if status == 201 else f"HTTP {status}"))
        status, project = self.api.call("POST", "/projects", {"name": "시크릿 대화 검사", "members": [OWNER, STAFF], "lead": STAFF,
                                                               "workspace_path": str(self.args.work)})
        if not self.check("HEJO 프로젝트", verdict(None if status == 201 else f"HTTP {status}")):
            return
        for name in (OWNER, STAFF):
            self.guarded(f"HEJO 시크릿 주제({name})", lambda n=name: self.scene_topic(n, project["id"]))
        self.guarded("로그", self.scene_logs)

    def start(self, project, name, text, **extra):
        status, started = self.api.call("POST", f"/projects/{project}/topics/start", {"text": text, "to": [name], **extra})
        if status != 201:
            raise ProbeFailure(f"주제 시작 거절 HTTP {status}")
        return started

    def answer(self, topic, delivery):
        done = wait_until(lambda: completed_reply((self.api.call("GET", f"/topics/{topic}/messages", query={"limit": "50"})[1] or {}).get("items", []),
                                                  delivery), TURN_SECONDS)
        return str((done or {}).get("text") or "")

    def hermes_session(self, topic, name):
        db = read_only(self.args.home / "hejo_app/hejo.db")
        try:
            row = db.execute("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (topic,)).fetchone()
        finally:
            db.close()
        if row is None:
            raise ProbeFailure("주제의 Hermes 세션을 찾지 못함")
        return row[0]

    def scene_topic(self, name, project):
        who, start = f"({name})", len(self.rows())
        plain = self.start(project, name, f"{model.MARK_NORMAL} 시험 글 [[secret:normal]]")
        self.answer(plain["topic"]["id"], plain["deliveries"][0]["id"])
        started = self.start(project, name, f"{model.MARK_USER} 시험 글 [[secret:turn]]", secret=True)
        topic = started["topic"]["id"]
        self.check(f"HEJO 시크릿 주제 표시{who}", judge_flag(plain["topic"], started["topic"]))
        text = self.answer(topic, started["deliveries"][0]["id"])
        self.check(f"HEJO 시크릿 주제의 답{who}", verdict(None if model.MARK_ANSWER in text else "답이 오지 않음"))
        status, sent = self.api.call("POST", f"/topics/{topic}/messages", {"text": f"{model.MARK_USER} 물어봐 [[secret:clarify]]", "to": [name]})
        asked = wait_until(lambda: next(iter((self.api.call("GET", "/pending", query={"topic_id": topic, "kind": "question"})[1] or {}).get("items", [])),
                                        None), 90) if status == 201 else None
        if self.check(f"HEJO 되묻기가 옴{who}", verdict(None if asked else f"질문이 오지 않음(HTTP {status})")):
            question = asked["questions"][0]
            status, _ = self.api.call("POST", f"/pending/{asked['id']}/respond", {"answers": {question["qid"]: question["choices"][0]}})
            text = self.answer(topic, sent["deliveries"][0]["id"])
            self.check(f"HEJO 고른 답으로 이어짐{who}", verdict(None if "HEJO_SECRET_PICKED_0" in text else f"고른 답이 전달되지 않음(HTTP {status})"))
        rows = [row for row in self.rows(start=start) if row["scenario"] in ("secret_turn", "secret_clarify")]
        # HEJO 플러그인의 도구는 게이트웨이를 띄운 직원에게 켜져 있다. 표에 있는 hejo_head만 넘어와야 한다
        self.check(f"HEJO 도구는 표의 것뿐{who}", judge_tools(rows, (*TOOLSETS, "hejo_head") if name == OWNER else TOOLSETS))
        self.check(f"HEJO 안내가 글 앞에 80자 넘게 붙음{who}", judge_guide(rows))
        self.check(f"HEJO 시크릿 대화의 검토 없음{who}", verdict(
            "시크릿 대화의 글을 든 검토 호출이 있음" if any(row["hush"] == "yes" for row in self.rows("review", start)) else None))
        session, store = self.hermes_session(topic, name), self.store(name)
        self.check(f"HEJO 지우기 전에는 표식이 찾아짐{who}", judge_present(look(store, HUSH[:2])))
        neighbors = fingerprints(store, skip=[session])
        # 답이 화면에 완료된 직후에는 전달이 아직 닫히지 않아 409(topic_busy)일 수 있다
        status = wait_until(lambda: (got := self.api.call("DELETE", f"/topics/{topic}")[0]) != 409 and got, 30, 1) or 409
        began = time.monotonic()
        self.check(f"HEJO 주제 삭제{who}", verdict(None if status in (200, 204) else f"HTTP {status}"))
        gone = wait_until(lambda: session not in fingerprints(store), ERASE_SECONDS, 1)
        self.check(f"HEJO 2분 안에 Hermes에서 사라짐{who}", verdict(None if gone else "세션이 그대로 있음"))
        say(f"HEJO 삭제 뒤 사라지기까지{who} {round(time.monotonic() - began)}초")
        self.check(f"HEJO 지운 뒤 삭제 자취에만 남음{who}", judge_erased(look(store, HUSH), cleaned=False))
        self.check(f"HEJO 옆 세션 그대로{who}", judge_same(neighbors, fingerprints(store, skip=[session]), "옆 세션"))


def judge_flag(plain, secret):
    return verdict(None if secret.get("secret") is True else "시크릿 주제에 secret: true가 없음",
                   "일반 주제에 secret 키가 있음" if "secret" in plain else None)


def judge_guide(rows):
    if not rows:
        return False, "모델 요청이 없음"
    return verdict("안내가 없거나 80자보다 짧은 요청이 있음" if any(row.get("guide") != "yes" for row in rows) else None)


def shape_of(result):
    """응답의 모양. 번호는 개수로만 적는다."""
    return {key: f"{len(value)}개" if isinstance(value, list) else value if isinstance(value, (bool, int, type(None))) else type(value).__name__
            for key, value in sorted(result.items())}


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("mode", choices=("rpc", "rest"))
    for name in ("--home", "--work", "--model-log", "--gateway-log"):
        parser.add_argument(name, required=True, type=Path)
    parser.add_argument("--stage", choices=("open", "restarted", "crashed"), help="rpc의 단계")
    parser.add_argument("--state", type=Path, help="rpc 단계 사이의 세션 번호")
    parser.add_argument("--base", help="rest의 웹앱 주소")
    parser.add_argument("--password-file", type=Path)
    args = parser.parse_args()
    args.home = args.home.resolve()
    root = args.home.parent.parent
    if (args.home != Path(os.environ["HERMES_HOME"]).resolve() or not re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            or root.parent != Path("/tmp").resolve()):
        report("준비", False, "격리 경로가 아님")
        return 1
    if (args.stage is None or args.state is None) if args.mode == "rpc" else (args.base is None or args.password_file is None):
        report("준비", False, "인수")
        return 1
    probe = Probe(args)
    try:
        if args.mode == "rest":
            probe.rest()
        else:
            getattr(probe, "stage_" + args.stage)()
    except Exception as exc:  # noqa: BLE001 - 예외의 글에는 요청·응답이 섞일 수 있다
        report("중단", False, failure(exc))
        return 1
    return 0 if probe.ok else 1


if __name__ == "__main__":
    code = main()
    sys.stdout.flush()
    os._exit(code)  # 남은 연결 스레드를 기다리지 않는다
