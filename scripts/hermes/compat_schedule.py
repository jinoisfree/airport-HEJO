"""check-compat.sh --schedule 전용. 예약(계약 6절)을 임시 환경의 실제 Hermes에서 검사한다.

두 길을 본다.
- 플러그인: 복사한 HEJO의 `service.schedules`(HermesCron·Maker·Results)와 예약 REST. HEJO는 이 프로세스의 웹 서버로 띄운다.
- 앱: 웹앱(`hermes dashboard`)의 `/api/cron/…`. HEJO가 만든 예약을 다시 읽어 맞춰 보는 데도 쓴다.

예약의 할 일과 답은 가짜 모델(`fake_model_server.py --schedule`)의 고정 표식이다. 신호, 재개, 전문 조회 후 첫 실행, 한 번짜리,
매일 예약 옮기기는 실제 시각을 기다린다. `hermes cron run`으로 앞당긴 실행은 예정된 차례를 쓰지 않는다.

장면이 중단되면 그 장면이 FAIL이고 뒤 항목은 확인하지 못한 것이다. 출력에는 이름·상태·고정 표식만 쓴다(본문·번호·경로 없음).
판정 함수 자체 시험은 `test_schedule_compat.py`.
"""
from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import re
import secrets
import signal
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
from contextlib import closing
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from check_compat import Api, login, wait_until
from compat_follow_up import Hejo, ProbeFailure

EMPLOYEE = "hejo-cron"
ZONE = "Asia/Seoul"
RUN_SECONDS = 180       # 실행 하나: 명령 시작 → 직원 답 → 기록
SHOW_SECONDS = 60       # 화면이나 목록에 보이기까지
MOVE_AHEAD = 13         # 분. 옮기기는 예정 시각 10분 안쪽에서 시작하지 않는다
TICKER_SECONDS = 240    # 예정 시각 → Hermes 점검(60초마다) → 실행 끝
NUMBER = re.compile(r"\b(?:[a-z]+_)?[0-9a-f]{10,}\b")
LEGACY_TURN = "[HEJO 매일 실행 "
SIGNAL_NAME = "HEJO_SIGNAL_TITLE"
SIGNAL_PROMPT = "[[cron:finance_signal]]"
SIGNAL_ANSWER = "HEJO_CRON_DONE_finance_signal"
SIGNAL_MARKS = (SIGNAL_NAME, SIGNAL_PROMPT, SIGNAL_ANSWER)


# -- 판정(순수 함수) -------------------------------------------------------------------------------------------------
def masked(text):
    """예약·메시지 번호를 가린다."""
    return NUMBER.sub("#", str(text))


def mismatch(want, got):
    """값이 다른 칸의 이름. 값은 적지 않는다."""
    wrong = [key for key, value in want.items() if (got or {}).get(key) != value]
    return "값이 다른 칸: " + ", ".join(wrong) if wrong else ""


def moment(value):
    """Hermes의 시각이나 API 시각을 같은 초인지 견줄 수 있게 맞춘다. 시각이 아니면 `None`."""
    try:
        found = datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return None
    return found.astimezone(timezone.utc).replace(microsecond=0)


def flat(job):
    """웹앱이 준 예약에서 견줄 값만."""
    job = job or {}
    return {**job, "expr": (job.get("schedule") or {}).get("expr"), "next_run_at": moment(job.get("next_run_at")),
            "workdir": os.path.realpath(job["workdir"]) if job.get("workdir") else None}


def results(messages):
    return [m for m in messages if m.get("schedule")]


def judge_results(messages, job_id, marks, *, ok=True):
    """그 대화의 예약 결과가 `marks`의 순서대로 하나씩만 있는가. 어긋난 이유 또는 빈 글."""
    found = results(messages)
    if len(found) != len(marks):
        return f"예약 결과가 {len(found)}개(기대 {len(marks)}개)"
    for message, mark in zip(found, marks):
        link = message["schedule"]
        if mark not in message["text"]:
            return "결과의 글에 그 실행의 답이 없음"
        if message["state"] != "completed" or message["author_kind"] != "agent" or message["delivery_id"] is not None:
            return "결과가 끝난 직원 글이 아님"
        if (link.get("profile"), link.get("job_id"), link.get("ok")) != (EMPLOYEE, job_id, ok):
            return "결과의 예약 표시가 다름"
    return ""


def judge_daily(messages, job_id, runs, asked, due, next_run_at, mark):
    """옮긴 예약이 그날 한 번만 돌았는가(옛 실행기의 글이 없고, Hermes 실행·모델 요청·결과가 하나씩)."""
    reasons = [judge_results(messages, job_id, [mark])]
    if any(m["text"].startswith(LEGACY_TURN) for m in messages):
        reasons.append("옛 실행기도 실행함")
    if runs != 1:
        reasons.append(f"Hermes 실행이 {runs}번")
    if asked != 1:
        reasons.append(f"모델 요청이 {asked}번")
    if next_run_at != due + timedelta(days=1):
        reasons.append("다음 실행이 하루 뒤가 아님")
    return "; ".join(reason for reason in reasons if reason)


def judge_signal(*, before, after, due, messages, model_calls, delivery_calls, deliveries, evidence):
    """Hermes가 신호만 실행한 구간과 HEJO가 대화에서 답을 받은 구간을 따로 센다."""
    reasons = [mismatch({"name": "금융 예약", "prompt": "", "workdir": None, "script": "hejo-signal.py", "enabled": True,
                         "deliver": "local", "no_agent": True, "catch_up": True, "next_run_at": due}, flat(before))]
    last = moment(after.get("last_run_at"))
    if not last or last < due - timedelta(minutes=1) or before.get("last_run_at") is not None:
        reasons.append("정시 실행으로 바뀐 마지막 시각 없음")
    if model_calls:
        reasons.append(f"신호 실행 중 모델 요청 {model_calls}번")
    turns = sum(m["author_kind"] == "user" and SIGNAL_PROMPT in m["text"] for m in messages)
    answers = sum(m["author_kind"] == "agent" and m.get("delivery_id") is not None and m["state"] == "completed"
                  and SIGNAL_ANSWER in m["text"] for m in messages)
    if (turns, deliveries, delivery_calls, answers) != (1, 1, 1, 1) or results(messages):
        reasons.append(f"원래 요청 {turns}개, 전달 {deliveries}개, 답 요청 {delivery_calls}번, 답 {answers}개, 복사 {len(results(messages))}개")
    text = json.dumps([before, after, *evidence], ensure_ascii=False)
    leaks = sum(text.count(marker) for marker in SIGNAL_MARKS)
    if leaks:
        reasons.append(f"표식 노출 {leaks}건")
    return "; ".join(filter(None, reasons))


def judge_resume(*, before, after, expected, reported, runs, asked):
    """실행된 차례 수와 남은 횟수, 원래 설정, 응답·목록의 다음 차례를 각각 확인한다."""
    want = {key: before[key] for key in ("id", "schedule", "timezone", "grace_minutes", "catch_up", "repeat")}
    reasons = [mismatch({**want, "enabled": True, "next_run_at": expected}, flat(after))]
    if reported != expected:
        reasons.append("응답 시각이 다름")
    if runs or asked:
        reasons.append(f"멈춘 동안 지난 차례를 실행함(실행 {runs}번, 모델 요청 {asked}번)")
    return "; ".join(filter(None, reasons))


def judge_weekly(*, due, job, messages, deliveries, model_calls):
    """주간 신호가 이미 돌고 HEJO가 하루 늦게 확인한 경우다."""
    last = moment(job.get("last_run_at"))
    if not last or last < due - timedelta(minutes=1):
        return "주간 신호의 실제 실행이 없음"
    expected = {"author_kind": "agent", "state": "completed", "delivery_id": None,
                "text": "예약 시각이 지나 이번 차례를 실행하지 못했어요."}
    if deliveries or model_calls or len(messages) != 1 or results(messages) or mismatch(expected, messages[0]):
        return f"안내만 하나 있어야 함(글 {len(messages)}개, 전달 {deliveries}개, 모델 요청 {model_calls}번)"
    return mismatch({"catch_up": True, "next_run_at": due + timedelta(days=7)}, flat(job))


def judge_options(job, skills):
    """여러 스킬의 순서, 이어 보기, 추론, 모델과 놓친 차례 설정을 원본과 복사본 모두에서 확인한다."""
    return mismatch({"skills": skills, "model": "hejo-fake-alt", "provider": "hejo-alt", "reasoning_effort": "high",
                     "context_from": ["self"], "repeat": {"times": 4, "completed": 0}, "catch_up": False,
                     "enabled": False}, job)


def judge_near(messages, runs, due, next_run_at, mark):
    """예정 시각이 가까워 옛 실행기가 돌린 예약: 그날 한 번만 돌고, 옮긴 예약은 다음 날부터다."""
    reasons = []
    turns = sum(m["text"].startswith(LEGACY_TURN) for m in messages if m["author_kind"] == "user")
    answers = sum(mark in m["text"] for m in messages if m["author_kind"] == "agent")
    if turns != 1 or answers != 1:
        reasons.append(f"옛 실행 {turns}번, 답 {answers}개(기대 하나씩)")
    if results(messages) or runs:
        reasons.append(f"옮긴 예약도 그날 실행함(실행 {runs}번)")
    if next_run_at != due + timedelta(days=1):
        reasons.append("다음 실행이 다음 날 같은 시각이 아님")
    return "; ".join(reasons)


def requests(log, scenario):
    """가짜 모델이 받은 그 각본의 요청 줄."""
    return [line for line in log.splitlines() if f" scenario={scenario} " in line]


def whole_minute(at):
    """그 시각이거나 그 뒤의 첫 정각 분."""
    return (at + timedelta(seconds=59, microseconds=999999)).replace(second=0, microsecond=0)


def seed_legacy(home, rows, interrupted=None):
    """격리한 HEJO를 내린 동안에만 0.8.19의 표와 이전 도중 끊긴 행을 재현한다."""
    path = home / "hejo_app/hejo.db"
    if not isolated(home) or path.resolve() != home.resolve() / "hejo_app/hejo.db" or not path.is_file():
        raise ProbeFailure("격리한 시험 DB가 없음")
    with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True)) as db, db:
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("CREATE TABLE IF NOT EXISTS daily_jobs ("
                   "id TEXT PRIMARY KEY, topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE, "
                   "profile TEXT NOT NULL, prompt TEXT NOT NULL, due TEXT NOT NULL, "
                   "artifact_id TEXT REFERENCES artifacts(id) ON DELETE CASCADE, UNIQUE(topic_id, profile, prompt, due))")
        db.execute("CREATE INDEX IF NOT EXISTS daily_due ON daily_jobs(due)")
        db.executemany("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES (?, ?, ?, ?, ?)",
                       [(key, topic, EMPLOYEE, prompt, due) for key, topic, prompt, due in rows])
        if interrupted:
            (key, topic, prompt, due), = rows
            old = dict(id=key, topic_id=topic, profile=EMPLOYEE, prompt=prompt, due=due, artifact_id=None)
            draft = {**interrupted, "first": due, "moved": old}
            db.execute("INSERT INTO schedule_jobs(key,profile,owner,state,name,draft,wants_topic,topic_id,since) "
                       "VALUES (?,?,'chat','making',?,?,1,?,?)",
                       ("daily:" + key, EMPLOYEE, prompt, json.dumps(draft), topic, datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))


def stage_script(home):
    """호환 검사 사본의 새 시험 직원에게만 설치 때의 파일을 준비한다. 기존 파일은 덮지 않는다."""
    source = home / "plugins/hejo_app/hejo_app/schedules/hejo-signal.py"
    employee = home / "profiles" / EMPLOYEE
    scripts = employee / "scripts"
    if (not isolated(home) or not employee.is_dir()
            or any(p.resolve() != home.resolve() / p.relative_to(home) for p in (scripts, source))):
        raise ProbeFailure("격리한 신호 시험 경로가 아님")
    scripts.mkdir(mode=0o700, exist_ok=True)
    try:
        with (scripts / source.name).open("xb") as target:
            os.fchmod(target.fileno(), 0o700)
            target.write(source.read_bytes())
    except FileExistsError as exc:
        raise ProbeFailure("같은 이름의 신호 파일이 이미 있음") from exc


def signal_log_leaks(home):
    """격리한 검사 로그와 예약 출력에서 표식이 나온 파일 수만 돌려준다."""
    from compat_secret import log_files, logs_with

    if not isolated(home):
        raise ProbeFailure("격리한 로그 경로가 아님")
    root = home.parent.parent
    output = [path for folder in (home, home / "profiles" / EMPLOYEE)
              for path in (folder / "cron/output").rglob("*") if path.is_file()]
    files = log_files(home, [root / "gateway.log", root / "web.log", *output])
    if not files or any(not path.resolve().is_relative_to(root.resolve()) for path in files):
        raise ProbeFailure("검사할 로그가 없거나 격리 범위를 벗어남")
    return len(logs_with(files, SIGNAL_MARKS, home))


# -- 출력 ----------------------------------------------------------------------------------------------------------
class Report:
    def __init__(self):
        self.failed = False

    def check(self, name, ok, reason=""):
        self.failed |= not ok
        print(f"{'PASS' if ok else 'FAIL'} 예약 {name}" + (f": {masked(reason)}" if not ok and reason else ""), flush=True)
        return ok

    def same(self, name, reason):
        """어긋난 이유가 비어 있으면 통과."""
        return self.check(name, not reason, reason)

    def say(self, line):
        print("OBSERVED 예약 " + masked(line), flush=True)


class Warnings(logging.Handler):
    """플러그인이 남긴 예약 경고. 번호와 사유 코드만 있는 줄이다."""

    def __init__(self):
        super().__init__(logging.WARNING)
        self.lines = {}

    def emit(self, record):
        line = masked(record.getMessage())
        if "예약" in line:
            self.lines[line] = self.lines.get(line, 0) + 1


def failure(exc):
    """예외를 고정 사유와 이 파일의 줄 번호로만 옮긴다."""
    lines = [str(f.lineno) for f in traceback.extract_tb(exc.__traceback__) if Path(f.filename) == Path(__file__)]
    return (str(exc) if isinstance(exc, ProbeFailure) else type(exc).__name__) + " 위치 " + "/".join(lines)


# -- 장면 ----------------------------------------------------------------------------------------------------------
class Probe:
    def __init__(self, args, report):
        self.args, self.report = args, report
        self.check, self.same, self.say = report.check, report.same, report.say
        self.hejo = Hejo()
        self.hejo.api.timeout = 240
        self.web = Api(args.base, login(args.base, args.username, args.password_file.read_text(encoding="utf-8").strip()), 240)
        self.post("/hire", {"template": "developer", "name": EMPLOYEE, "display_name": "예약 직원"})
        work = args.work / "schedule"
        work.mkdir(parents=True, exist_ok=True)
        self.work = os.path.realpath(work)
        self.project = self.post("/projects", {"name": "예약 검사", "members": [EMPLOYEE], "lead": EMPLOYEE,
                                               "workspace_path": self.work})["id"]

    # -- 부르기 --
    @property
    def runtime(self):
        from hejo_app import runtime

        return runtime.get_runtime()

    @property
    def schedules(self):
        return self.runtime.service.schedules

    @property
    def cron(self):
        return self.schedules.cron

    def call(self, api, method, path, body=None, query=None, want=200):
        status, data = api.call(method, path, body, query)
        if status != want:
            raise ProbeFailure(f"{method} {masked(path)} HTTP {status}(기대 {want})")
        return data

    def post(self, path, body):
        return self.call(self.hejo.api, "POST", path, body, want=201)

    def rest(self, method, path, body=None, want=200):
        """앱이 쓰는 Hermes 예약 경로."""
        return self.call(self.web, method, "/api/cron" + path, body, {"profile": EMPLOYEE}, want)

    def raw(self, job_id):
        return next((job for job in self.rest("GET", "/jobs") if job["id"] == job_id), None)

    def job(self, job_id):
        return next((job for job in self.cron.jobs(EMPLOYEE) if job.id == job_id), None)

    def runs(self, job_id):
        return self.cron.runs(EMPLOYEE, job_id)

    def tick(self):
        """HEJO의 예약 점검 한 번(30초마다 도는 것을 기다리지 않는다)."""
        asyncio.run_coroutine_threadsafe(self.schedules.tick(), self.hejo.loop).result(240)

    # -- 대화 --
    def topic(self, title):
        return self.post(f"/projects/{self.project}/topics", {"title": title})["id"]

    def messages(self, topic):
        items = self.call(self.hejo.api, "GET", f"/topics/{topic}/messages", query={"limit": "50"})["items"]
        return sorted(items, key=lambda m: m["seq"])

    def answer(self, topic, text):
        """글을 보내고 그 전달의 끝난 답을 돌려준다."""
        sent = self.post(f"/topics/{topic}/messages", {"text": text, "to": [EMPLOYEE]})["deliveries"][0]["id"]
        found = wait_until(lambda: next((m["text"] for m in self.messages(topic) if m["delivery_id"] == sent
                                         and m["author_kind"] == "agent" and m["state"] == "completed"), None), RUN_SECONDS, 0.5)
        if found is None:
            raise ProbeFailure("보낸 글의 끝난 답이 없음")
        return found

    def shown(self, topic, count, seconds=RUN_SECONDS):
        """예약 결과가 `count`개가 될 때까지 점검하고 마지막 메시지들을 돌려준다."""
        def look():
            self.tick()
            return len(results(self.messages(topic))) >= count

        wait_until(look, seconds, 1)
        return self.messages(topic)

    # -- 예약 --
    def make(self, name, prompt, schedule="0 9 * * *", *, zone=ZONE, reason="HEJO 시험"):
        """플러그인으로 멈춘 채 만든다."""
        from hejo_app.hermes_cron import CronDraft

        return self.cron.create(EMPLOYEE, CronDraft(name, prompt, schedule, timezone=zone), reason)

    def link(self, job_id, name, topic):
        return self.call(self.hejo.api, "PUT", f"/schedules/{EMPLOYEE}/{job_id}", {"name": name, "topic_id": topic})

    def linked(self, title, prompt, **options):
        """켜 두고 새 대화에 연결한 예약. (예약 번호, 대화)."""
        job_id, topic = self.make(title, prompt, **options), self.topic(title)
        self.link(job_id, title, topic)
        self.cron.resume(EMPLOYEE, job_id)
        return job_id, topic

    def upgrade(self, rows, interrupted=None):
        """점검이 도는 새 DB에 행을 끼워 넣지 않고 기동 때의 이전 경로를 탄다."""
        from hejo_app.clock import format_ts

        self.hejo.stop()
        try:
            seed_legacy(self.args.home, [(key, topic, text, format_ts(due)) for key, topic, text, due in rows], interrupted)
        finally:
            self.hejo.start()

    def old_row(self, old_id):
        return self.runtime.store.one("SELECT due FROM daily_jobs WHERE id = ?", (old_id,))

    def moved(self, old_id, seconds=SHOW_SECONDS):
        """옛 행이 빠지고 만들기가 끝난 연결 행."""
        def look():
            self.tick()
            row = self.schedules.book.by_key(f"daily:{old_id}")
            return row if row and row.state == "ready" and self.old_row(old_id) is None else None

        return wait_until(look, seconds, 1)

    def go(self, name):
        (self.args.signals / f"{name}.go").touch()

    def held(self, name):
        return bool(wait_until(lambda: (self.args.signals / f"{name}.held").exists(), RUN_SECONDS, 0.05))

    def asked(self, scenario):
        return requests(self.args.model_log.read_text(encoding="utf-8"), scenario)

    def stopped(self, job_id):
        """도는 실행이 없어진 뒤의 마지막 기록. 거절된 실행도 기록에 `failed`로 남으므로 `live_execution`부터 본다."""
        def look():
            job = self.raw(job_id) or {}
            return None if job.get("live_execution") else job.get("latest_execution")

        return wait_until(look, SHOW_SECONDS, 0.5) or {}

    def unanswered(self, title, run, messages):
        """직원이 답하지 못한 실행의 글은 HEJO나 Hermes의 고정 문구다."""
        self.say(f"{title}의 세션 끝={run.end_reason if run else '끝나지 않음'}, 대화에 든 글 {len(messages)}개"
                 + "".join(f"(ok={str(m['schedule']['ok']).lower()}, {m['text'].splitlines()[0]})" for m in messages))

    def resume(self, job_id, want=200):
        return self.call(self.hejo.api, "POST", f"/schedules/{EMPLOYEE}/{job_id}/resume", want=want)

    # -- 모델을 쓰지 않는 신호와 대화의 답을 분리해 센다 --
    def signal_job(self, due, schedule):
        from hejo_app.clock import format_ts
        from hejo_app.hermes_cron import CronDraft

        topic = self.post(f"/projects/{self.finance}/topics", {"title": "신호 검사"})["id"]
        draft = CronDraft(SIGNAL_NAME, SIGNAL_PROMPT, schedule, timezone=ZONE, signal="finance")
        made = self.schedules.make("probe:" + secrets.token_hex(8), profile=EMPLOYEE, draft=draft,
                                   owner="head", topic_id=topic, first=format_ts(due))
        self.resume(made.job_id, want=409)
        return topic, made.job_id

    def while_offline(self, job_id, due, *, late=0, tomorrow=False):
        """HEJO만 내린다. 별도 프로세스인 Hermes 웹앱에서 읽고 이 동안의 모델 요청을 전부 센다."""
        from hejo_app.clock import SystemClock

        self.hejo.stop()
        try:
            start = self.args.model_log.stat().st_size
            if datetime.now(timezone.utc) >= due - timedelta(minutes=1):
                raise ProbeFailure("정시 실행 전 HEJO 중단을 확인할 시간이 부족함")
            until = due + timedelta(seconds=late)
            time.sleep(max(0, (until - datetime.now(timezone.utc)).total_seconds()))

            def completed():
                job = self.raw(job_id) or {}
                last = moment(job.get("last_run_at"))
                return job if last and last >= due - timedelta(minutes=1) and not job.get("live_execution") else None

            after = wait_until(completed, TICKER_SECONDS, 1) or {}
            with self.args.model_log.open("rb") as log:
                log.seek(start)
                calls = sum(b"POST " in line for line in log)
        finally:
            if tomorrow:
                # 날짜 경계는 HEJO의 시계만 주입한다. Hermes·시스템 시각은 바꾸지 않는다.
                with patch.object(SystemClock, "now", return_value=due + timedelta(days=1)):
                    self.hejo.start()
                    self.tick()
                    self.tick()
            else:
                self.hejo.start()
        return after, calls

    def signal(self):
        from hejo_app import hermes_cron as gate
        from hejo_app.clock import format_ts
        from hejo_app.hermes_cron import CronDraft

        stage_script(self.args.home)
        state = self.call(self.hejo.api, "POST", "/finance", {"action": "chat_state"})["rows"][0]
        self.call(self.hejo.api, "POST", "/finance", {"action": "chat_assign", "revision": state["revision"], "profile": EMPLOYEE})
        self.finance = state["project_id"]
        due = whole_minute(datetime.now(timezone.utc) + timedelta(minutes=3))
        with patch.object(gate, "_spawn", wraps=gate._spawn) as invoked:
            topic, job_id = self.signal_job(due, format_ts(due))
        commands = [item.args[1] for item in invoked.call_args_list]
        self.check("신호: 실제 만들기 명령 하나", sum(args[0] == "create" for args in commands) == 1)
        before = self.raw(job_id)
        links = self.call(self.hejo.api, "GET", "/schedules")

        # 주기 예약도 같은 시각에 첫 차례를 기다린다. HEJO 재기동 전까지는 멈춰 있어야 한다.
        first_topic = self.topic("늦은 시작")
        first = self.schedules.make("probe:" + secrets.token_hex(8), profile=EMPLOYEE,
                                    draft=CronDraft("늦은 시작", "[[cron:late_start]]", "every 6h", timezone=ZONE, catch_up=True),
                                    topic_id=first_topic, owner="head", start=format_ts(due), first=format_ts(due))
        self.check("첫 차례: 시작을 기다리는 동안 멈춤", not self.job(first.job_id).enabled)
        after, calls = self.while_offline(job_id, due, late=121)

        def answered():
            self.tick()
            return any(SIGNAL_ANSWER in m["text"] and m["state"] == "completed" for m in self.messages(topic))

        wait_until(answered, RUN_SECONDS, 1)
        self.shown(first_topic, 1)
        self.hejo.restart()
        self.tick()
        count = self.runtime.store.scalar(
            "SELECT count(*) FROM deliveries d JOIN messages m ON d.message_id=m.id "
            "WHERE m.topic_id=? AND m.written_by='system' AND d.recipient_profile=? AND instr(m.text,?)>0",
            (topic, EMPLOYEE, SIGNAL_PROMPT))
        evidence = [commands, links, self.call(self.hejo.api, "GET", "/schedules"), self.rest("GET", f"/jobs/{job_id}/runs"),
                    self.messages(first_topic)]
        self.same("신호: 모델 0회, 완료 시각 변화, 121초 뒤 원래 대화에 한 번만 전달, 표식 노출 0건", judge_signal(
            before=before, after=after, due=due, messages=self.messages(topic), model_calls=calls, deliveries=count,
            delivery_calls=len(self.asked("cron_finance_signal")), evidence=evidence))
        leaks = signal_log_leaks(self.args.home)
        self.check("신호: 로그와 예약 출력에 표식 없음", leaks == 0, f"표식 노출 파일 {leaks}개")
        runs = self.runs(first.job_id)
        self.check("첫 차례: HEJO가 늦게 켜져도 주기 예약은 한 번", len(runs) == len(self.asked("cron_late_start")) == 1
                   and moment(runs[0].started_at) >= due, f"실행 {len(runs)}번")
        self.same("첫 차례: 원래 대화에 결과 하나", judge_results(self.messages(first_topic), first.job_id, ["HEJO_CRON_DONE_late_start"]))

    def weekly(self):
        due = whole_minute(datetime.now(timezone.utc) + timedelta(minutes=3))
        local = due.astimezone(timezone(timedelta(hours=9)))
        topic, job_id = self.signal_job(due, f"{local.minute} {local.hour} * * {local.isoweekday() % 7}")
        self.cron.run(EMPLOYEE, job_id)
        early = wait_until(lambda: moment((self.raw(job_id) or {}).get("last_run_at")), SHOW_SECONDS)
        self.tick()
        self.check("신호: 이른 수동 실행으로는 전달하지 않음", bool(early and early < due - timedelta(minutes=1))
                   and not self.messages(topic) and flat(self.raw(job_id))["next_run_at"] == due)
        job, calls = self.while_offline(job_id, due, tomorrow=True)
        self.hejo.restart()
        self.tick()
        self.same("신호: 하루 늦은 HEJO 시계에서 주간 차례 안내 한 번", judge_weekly(
            due=due, job=job, messages=self.messages(topic), model_calls=calls,
            deliveries=self.runtime.store.scalar("SELECT count(*) FROM deliveries WHERE topic_id=?", (topic,))))

    def detail(self):
        """허용판을 정하기 위한 검사라서 이 프로세스의 선택 함수 판정만 잠깐 연다."""
        from hejo_app import hermes_cron as gate

        name, text = "전문 조회", "가" * 120 + " [[cron:detail]]"
        with patch.object(gate, "_detail_allowed", return_value=True):
            first, same = self.make(name, text), self.make(name, text + " 둘")
            try:
                self.cron.detail(EMPLOYEE, first)
            except gate.HermesUnsupported:
                refused = True
            else:
                refused = False
            self.check("전문: 같은 이름이 둘이면 거절", refused and self.raw(first)["prompt"] == text
                       and self.raw(same)["prompt"] == text + " 둘")
            self.cron.remove(EMPLOYEE, same)
            self.check("전문: 멈춘 예약의 100자 뒤까지 같음", self.cron.detail(EMPLOYEE, first).prompt == text)
            named = gate._named_job

            def race(profile, key):
                self.cron.remove(profile, first)
                return named(profile, key)

            with patch.object(gate, "_named_job", side_effect=race) as read:
                try:
                    self.cron.detail(EMPLOYEE, first)
                except gate.HermesUnsupported:
                    refused = True
                else:
                    refused = False
            self.check("전문: 목록을 읽은 뒤 사라진 이름으로 만들지 않음", refused and read.call_count == 1
                       and not any(job["name"] == name for job in self.rest("GET", "/jobs")))

            at = whole_minute(datetime.now(timezone.utc) + timedelta(minutes=3))
            job_id, topic = self.linked("켜진 전문", text, schedule=at.isoformat())
            before = self.raw(job_id)
            draft = self.cron.detail(EMPLOYEE, job_id)
            self.check("전문: 켜진 예약의 전문과 실행기 재등록 전후 설정 보존", draft.prompt == text
                       and not mismatch({k: before[k] for k in ("id", "enabled", "next_run_at", "repeat", "schedule", "prompt")},
                                        self.raw(job_id)))
            self.detail_job = job_id, topic, at

    def detail_run(self):
        job_id, topic, at = self.detail_job
        left = (at - datetime.now(timezone.utc)).total_seconds()
        self.same("전문: 조회 후 실제 시간이 되면 결과 하나", judge_results(
            self.shown(topic, 1, max(0, left) + TICKER_SECONDS), job_id, ["HEJO_CRON_DONE_detail"]))
        runs = self.runs(job_id)
        self.check("전문: 조회 뒤에도 한 번만 실행", len(runs) == len(self.asked("cron_detail")) == 1
                   and moment(runs[0].started_at) >= at - timedelta(minutes=1))

    def options(self):
        from hejo_app import hermes_cron as gate

        config = self.call(self.hejo.api, "GET", f"/agents/{EMPLOYEE}/config")
        skills = [item["name"] for item in config["skills"] if item["enabled"]][:2]
        if len(skills) != 2:
            raise ProbeFailure("여러 스킬을 비교할 수 없음")
        draft = gate.CronDraft("설정 원본", "[[cron:options]]", "0 9 * * *", timezone=ZONE, skills=tuple(skills),
                               model="hejo-fake-alt", provider="hejo-alt", reasoning_effort="high",
                               continuity=True, repeat=4, catch_up=False)
        original = self.cron.create(EMPLOYEE, draft, "HEJO 시험")
        self.same("설정: 켜지 않고 스킬 둘·모델·추론·이어 보기·횟수·따라잡기 끔 저장", judge_options(self.raw(original), skills))
        with patch.object(gate, "_detail_allowed", return_value=True):
            saved = self.cron.detail(EMPLOYEE, original)
        self.cron.remove(EMPLOYEE, original)
        copy_id = self.cron.create(EMPLOYEE, saved, "HEJO 시험")
        self.same("설정: 전문을 읽어 다시 만들어도 같은 설정", judge_options(self.raw(copy_id), skills))
        self.cron.remove(EMPLOYEE, copy_id)

    def pause_both(self):
        from hejo_app.hermes_cron import CronDraft

        self.paused = []
        self.pause_due = whole_minute(datetime.now(timezone.utc) + timedelta(minutes=3))
        local = self.pause_due.astimezone(timezone(timedelta(hours=9)))
        for key in ("resume", "changed"):
            draft = CronDraft(key, f"[[cron:{key}]]", f"{local.minute} {local.hour} * * *", timezone=ZONE,
                              grace_minutes=95, catch_up=True, repeat=3)
            job_id = self.cron.create(EMPLOYEE, draft, "HEJO 시험")
            self.cron.resume(EMPLOYEE, job_id)
            self.cron.pause(EMPLOYEE, job_id)
            expected = self.pause_due + timedelta(days=1)
            if key == "changed":
                expected = self.pause_due + timedelta(hours=6)
                self.cron.edit(EMPLOYEE, job_id, {"schedule": f"{local.minute} {(local.hour + 6) % 24} * * *"})
            before = self.raw(job_id)
            self.same(f"잠시 멈춤({key}): 차례·유예·횟수 유지", mismatch(
                {"enabled": False, "next_run_at": self.pause_due, "grace_minutes": 95,
                 "repeat": {"times": 3, "completed": 0}, "catch_up": True}, flat(before)))
            self.paused.append((key, before, expected))

    def resume_both(self):
        from hejo_app import hermes_cron as gate

        time.sleep(max(0, (self.pause_due - datetime.now(timezone.utc)).total_seconds() + 2))
        resumed = []
        with patch.object(gate, "_detail_allowed", return_value=True):
            for key, before, expected in self.paused:
                job_id = before["id"]
                reported = moment(self.resume(job_id)["next_run_at"])
                self.check(f"다시 켜기({key}): 같은 요청을 반복해도 같은 다음 시각", moment(self.resume(job_id)["next_run_at"]) == reported)
                resumed.append((key, before, expected, reported))
        time.sleep(65)  # 다음 실행기 점검이 지나서도 지난 차례가 실행되지 않아야 한다.
        for key, before, expected, reported in resumed:
            job_id = before["id"]
            self.same(f"다시 켜기({key}): 지난 차례 실행 없이 다음 차례, 원래 유예·횟수 유지", judge_resume(
                before=before, after=self.raw(job_id), expected=expected, reported=reported,
                runs=len(self.runs(job_id)), asked=len(self.asked("cron_" + key))))
            self.cron.remove(EMPLOYEE, job_id)

    # -- 오래 걸리는 것을 먼저 시작한다 --
    def start_waits(self):
        now = datetime.now(timezone.utc)
        text = "옮길 일 [[cron:moved]]"
        self.check("새 설치: 옛 매일 예약 없음", self.runtime.store.scalar("SELECT COUNT(*) FROM daily_jobs") == 0)
        due, topic = whole_minute(now + timedelta(minutes=MOVE_AHEAD)), self.topic("옮길 예약")
        near_due, near_topic = whole_minute(now + timedelta(minutes=3)), self.topic("곧 도는 예약")
        near, old = secrets.token_hex(5), secrets.token_hex(5)
        self.upgrade([(near, near_topic, "곧 할 일 [[cron:near]]", near_due), (old, topic, text, due)])
        self.near = {"old": near, "topic": near_topic, "due": near_due}
        row = self.moved(old)
        jobs = [job for job in self.rest("GET", "/jobs") if job["name"] == text]
        if not self.check("옮기기: 옛 행이 빠지고 Hermes 예약 하나가 됨", row is not None and len(jobs) == 1,
                          f"옮김 {row is not None}, 같은 이름의 예약 {len(jobs)}개"):
            raise ProbeFailure("매일 예약이 옮겨지지 않음")
        self.move = {"job": row.job_id, "topic": topic, "due": due, "old": old}
        local = due.astimezone(timezone(timedelta(hours=9)))
        self.same("옮기기: 시각·시간대·할 일·작업 폴더·유예가 같음", mismatch(
            {"id": row.job_id, "prompt": text, "expr": f"{local.minute} {local.hour} * * *", "timezone": ZONE, "deliver": "local",
             "grace_minutes": 24 * 60 - (local.hour * 60 + local.minute), "workdir": self.work, "enabled": True, "state": "scheduled",
             "next_run_at": due}, flat(jobs[0])))
        self.check("옮기기: 결과를 받을 대화가 그대로", row.topic_id == topic, "연결한 대화가 다름")
        self.check("옮기기: 예정 시각이 가까우면 옮기지 않음", self.old_row(near) is not None
                   and self.schedules.book.by_key(f"daily:{near}") is None, "10분 안쪽의 예약을 옮김")
        self.hejo.restart()
        self.tick()
        count = sum(job["name"] == text for job in self.rest("GET", "/jobs"))
        self.check("옮기기: HEJO를 다시 켜고 점검해도 하나", count == 1, f"{count}개")

        at = whole_minute(datetime.now(timezone.utc) + timedelta(minutes=2))
        job_id, topic = self.linked("한 번짜리", "[[cron:once]]", schedule=at.isoformat())
        self.once = {"job": job_id, "topic": topic}
        self.same("한 번짜리: 만들고 켜면 정한 시각이 다음 실행", mismatch({"next_run_at": at, "enabled": True}, flat(self.raw(job_id))))

    # -- 플러그인 한 바퀴 --
    def round_trip(self):
        name, reason = "-이름 \"검사\"", "HEJO 시험 이유"
        prompt = "- 첫 줄 \"따옴표\" '하나'\n--옵션처럼 보이는 줄\n\n[[cron:basic]] $HOME 끝"
        from hejo_app.hermes_cron import CronConflict, CronDraft, CronNotFound

        job_id = self.cron.create(EMPLOYEE, CronDraft(name, prompt, "0 9 * * *", ZONE, self.work, 30), reason)
        self.same("만들기: 멈춘 채 만들어지고 글자가 그대로", mismatch(
            {"name": name, "prompt": prompt, "expr": "0 9 * * *", "timezone": ZONE, "grace_minutes": 30, "workdir": self.work,
             "deliver": "local", "enabled": False, "state": "paused", "paused_reason": reason}, flat(self.raw(job_id))))
        listed = self.job(job_id)
        self.check("목록: 멈춘 예약과 이유", listed is not None
                   and (listed.name, listed.schedule, listed.enabled, listed.state, listed.paused_reason)
                   == (name, "0 9 * * *", False, "paused", reason), "목록에 없거나 값이 다름")
        name, prompt = "고친 이름", "--고친 할 일\n- 둘째 줄 [[cron:basic]]"
        self.cron.edit(EMPLOYEE, job_id, {"name": name, "prompt": prompt, "schedule": "30 10 * * *", "timezone": "UTC"})
        self.same("고치기: 이름·할 일·일정·시간대", mismatch(
            {"name": name, "prompt": prompt, "expr": "30 10 * * *", "timezone": "UTC", "workdir": self.work, "enabled": False},
            flat(self.raw(job_id))))
        try:
            self.cron.run(EMPLOYEE, job_id)
            refused = False
        except CronConflict:
            refused = True
        self.check("지금 실행: 멈춘 예약은 거절", refused, "거절하지 않음")
        topic = self.topic("예약 한 바퀴")
        self.check("연결: 받을 대화가 저장됨", self.link(job_id, name, topic).get("destination") == "topic", "destination이 topic이 아님")
        self.cron.resume(EMPLOYEE, job_id)
        on = flat(self.raw(job_id))
        self.same("켜기: 켜지고 다음 실행 시각이 생김", mismatch({"enabled": True, "state": "scheduled"}, on)
                  or ("" if on["next_run_at"] else "다음 실행 시각이 없음"))

        self.cron.run(EMPLOYEE, job_id)
        messages = self.shown(topic, 1)
        self.same("실행: 결과가 대화에 들어옴", judge_results(messages, job_id, ["HEJO_CRON_DONE_basic"]))
        self.same("실행: 앞당겨도 예정된 차례는 그대로", mismatch({"next_run_at": on["next_run_at"], "enabled": True}, flat(self.raw(job_id))))
        self.tick()
        self.hejo.restart()
        self.tick()
        self.same("실행: 다시 켜고 점검해도 결과는 한 번", judge_results(self.messages(topic), job_id, ["HEJO_CRON_DONE_basic"]))
        reply = self.answer(topic, "앞의 결과를 보고 답해 주세요 [[cron-ask:basic]]")
        lines = self.asked("cron_ask_basic")
        self.check("답장: 모델이 받은 요청에 결과가 들어 있음", "HEJO_CRON_SEEN_basic" in reply and bool(lines)
                   and all(line.endswith("seen=yes") for line in lines), f"요청 {len(lines)}개 가운데 결과가 없는 것이 있음")

        self.cron.edit(EMPLOYEE, job_id, {"prompt": "[[cron:hold_stop]]"})
        self.cron.run(EMPLOYEE, job_id)
        if not self.held("hold_stop"):
            raise ProbeFailure("붙잡은 실행이 시작되지 않음")
        self.cron.run(EMPLOYEE, job_id)  # 이미 도는 중이라 새로 띄우지 않는다
        cancel = f"/schedules/{EMPLOYEE}/{job_id}/cancel"
        said = self.call(self.hejo.api, "POST", cancel, {"reason": "시험 중지 이유"})
        run = self.stopped(job_id)
        self.go("hold_stop")
        self.check("중지: 도는 실행이 멈춤", said == {"cancelled": True} and run.get("status") == "cancelled",
                   f"응답 {json.dumps(said)}, 기록 {run.get('status') or '없음'}")
        self.check("중지: 적은 이유가 실행 기록에 남음", "시험 중지 이유" in str(run.get("error")), "기록에 이유가 없음")
        self.check("중지: 도는 동안 다시 실행해도 한 번", len(self.asked("cron_hold_stop")) == 1, f"모델 요청 {len(self.asked('cron_hold_stop'))}번")
        self.same("중지: 예약은 그대로 켜져 있음", mismatch({"enabled": True, "next_run_at": on["next_run_at"]}, flat(self.raw(job_id))))
        ended = wait_until(lambda: next((r for r in self.runs(job_id)[:1] if r.ended_at), None), SHOW_SECONDS, 1)
        self.tick()
        extra = results(self.messages(topic))[1:]
        self.unanswered("중지한 실행", ended, extra)
        self.check("중지: 멈춘 실행의 글을 대화에 넣지 않음", ended is not None and not extra,
                   f"글 {len(extra)}개를 넣음" if ended else "세션이 끝나지 않음")
        said = self.call(self.hejo.api, "POST", cancel, {"reason": ""})
        self.check("중지: 도는 실행이 없으면 거짓", said == {"cancelled": False}, json.dumps(said))
        self.cron.pause(EMPLOYEE, job_id)
        self.same("멈추기", mismatch({"enabled": False, "state": "paused"}, flat(self.raw(job_id))))
        ran = [run.key for run in self.runs(job_id)]
        self.cron.remove(EMPLOYEE, job_id)
        gone = self.job(job_id) is None
        try:
            self.cron.remove(EMPLOYEE, job_id)
            missing = False
        except CronNotFound:
            missing = True
        self.check("지우기: 목록에서 사라지고 다시 지우면 없는 예약", gone and missing, f"사라짐 {gone}, 없는 예약 {missing}")
        left = {run.key: self.cron.run_status(EMPLOYEE, job_id, run.key) for run in self.runs(job_id)}
        self.check("지우기: 끝난 실행의 기록과 상태는 계속 읽힘", len(ran) == 2 and list(left) == ran and left[ran[0]] == "cancelled",
                   f"지우기 전 {len(ran)}개, 지운 뒤 {len(left)}개")

    def notepad(self):
        job_id = self.make("메모 예약", "[[cron:note]]")
        path = f"/schedules/{EMPLOYEE}/{job_id}/notepad"
        want = {"여러 줄": "첫 줄\n\n- 목록\n  가짜 = 값\n    updated: 어제\n끝", "-빼기로 시작": "--값도 빼기", "이름 = 같음": "값 = 둘"}
        for key, value in want.items():
            shown = self.call(self.hejo.api, "PUT", path, {"key": key, "value": value})
        got = {note["key"]: note for note in self.call(self.hejo.api, "GET", path)["notes"]}
        self.same("메모장: 여러 줄과 -로 시작하는 글이 그대로", mismatch(want, {key: note["value"] for key, note in got.items()})
                  or ("" if len(got) == len(want) == len(shown["notes"]) else f"메모 {len(got)}개(기대 {len(want)}개)"))
        self.check("메모장: 모두 고칠 수 있고 고친 시각이 있음", all(note["editable"] and note["updated_at"] for note in got.values()),
                   "고칠 수 없거나 시각이 없는 메모가 있음")
        want["여러 줄"] = "- 바꾼 값\n둘째 줄"
        self.call(self.hejo.api, "PUT", path, {"key": "여러 줄", "value": want["여러 줄"]})
        del want["이름 = 같음"]
        for _ in range(2):  # 이미 없는 메모를 지워도 성공이다
            self.call(self.hejo.api, "PUT", path, {"key": "이름 = 같음", "value": None})
        got = {note["key"]: note["value"] for note in self.call(self.hejo.api, "GET", path)["notes"]}
        self.check("메모장: 고치기와 지우기", got == want, "남은 메모가 다름")
        self.cron.remove(EMPLOYEE, job_id)

    def incidents(self):
        job_id, topic = self.linked("실패 예약", "[[cron:fail]]")
        self.cron.run(EMPLOYEE, job_id)
        messages = self.shown(topic, 1)
        self.same("실패: 까닭이 대화에 한 번 들어옴", judge_results(messages, job_id, ["HEJO_CRON_EVIDENCE"], ok=False))
        self.check("실패: Hermes의 실패 표시는 보이지 않음", not any("[CRON_FAILURE]" in m["text"] for m in messages), "표시가 글에 남음")
        path = f"/schedules/{EMPLOYEE}/incidents"

        def mine():
            return [row for row in self.call(self.hejo.api, "GET", path)["incidents"] if row["job_id"] == job_id]

        found = wait_until(mine, SHOW_SECONDS, 1) or []
        self.check("문제 기록: 실패 하나가 열려 있음", len(found) == 1 and found[0]["state"] in ("detected", "alerted")
                   and bool(found[0]["first_seen_at"]), f"{len(found)}개" + "".join(f" {row['state']}" for row in found))
        if found:
            ack = f"{path}/{found[0]['id']}/ack"
            said = self.call(self.hejo.api, "POST", ack, {})
            self.check("문제 기록: 확인하면 닫힘", said.get("state") == "closed" and [row["state"] for row in mine()] == ["closed"], "닫히지 않음")
            again = self.hejo.api.call("POST", ack, {})[0]
            self.check("문제 기록: 이미 확인한 것은 404", again == 404, f"HTTP {again}")
            self.say(f"문제 기록의 종류={found[0]['failure_type']}")
        self.cron.remove(EMPLOYEE, job_id)

        job_id, topic = self.linked("모델이 거절한 예약", "[[cron:down]]")
        self.cron.run(EMPLOYEE, job_id)
        ended = wait_until(lambda: next((run for run in self.runs(job_id) if run.ended_at), None), RUN_SECONDS, 1)
        self.tick()
        found = results(self.messages(topic))
        self.check("실패: 모델이 답하지 못한 실행을 성공으로 넣지 않음", ended is not None and [m["schedule"]["ok"] for m in found] == [False],
                   f"결과 {len(found)}개" + (", ok가 참" if any(m["schedule"]["ok"] for m in found) else ""))
        self.unanswered("모델이 거절한 실행", ended, found)
        self.cron.remove(EMPLOYEE, job_id)

    def detached(self):
        """실행을 띄운 HEJO 프로세스가 갑자기 죽어도 실행은 끝까지 간다."""
        job_id, topic = self.linked("떼어 띄운 예약", "[[cron:hold_detach]]")
        child = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "detach", str(self.args.home), job_id],
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
        try:
            started = child.stdout.readline().strip() == b"started"
            held = started and self.held("hold_detach")
        finally:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait(30)
            child.stdout.close()
        if not held:
            raise ProbeFailure("떼어 띄운 실행이 시작되지 않음")
        time.sleep(3)  # 부모를 잃은 실행이 뒤따라 죽는다면 그 사이에 죽는다
        self.go("hold_detach")
        self.same("지금 실행: 띄운 프로세스가 죽어도 끝나고 결과가 들어옴",
                  judge_results(self.shown(topic, 1), job_id, ["HEJO_CRON_DONE_hold_detach"]))
        reasons = [run.end_reason for run in self.runs(job_id)]
        self.check("지금 실행: 정상으로 끝난 실행 하나", reasons == ["cron_complete"], f"{reasons}")
        self.cron.remove(EMPLOYEE, job_id)

    def broken_move(self):
        """Hermes에 만든 뒤 번호를 적기 전에 끊긴 옮기기."""
        from hejo_app.schedules.maker import daily_draft

        text, topic, old = "끊긴 일 [[cron:broken]]", self.topic("끊긴 옮기기"), secrets.token_hex(5)
        due = whole_minute(datetime.now(timezone.utc) + timedelta(hours=6))
        draft = daily_draft(text, due, self.work)
        made = self.cron.create(EMPLOYEE, draft, f"HEJO daily:{old}")
        fields = ("name", "prompt", "schedule", "timezone", "workdir", "grace_minutes")
        self.upgrade([(old, topic, text, due)], {k: getattr(draft, k) for k in fields})
        row = self.moved(old)
        same = [job["id"] for job in self.rest("GET", "/jobs") if job["name"] == text]
        self.check("끊긴 옮기기: 이미 만든 예약을 이어 씀", row is not None and row.job_id == made and same == [made],
                   f"옮김 {row is not None}, 같은 이름의 예약 {len(same)}개")
        if row is None:
            raise ProbeFailure("끊긴 옮기기를 잇지 못함")
        self.same("끊긴 옮기기: 켜지고 다음 실행이 옛 예정 시각", mismatch({"enabled": True, "next_run_at": due}, flat(self.raw(made))))
        self.cron.run(EMPLOYEE, made)
        self.same("옮긴 예약: 실행 결과가 원래 대화에 한 번", judge_results(self.shown(topic, 1), made, ["HEJO_CRON_DONE_broken"]))
        self.call(self.hejo.api, "DELETE", f"/topics/{topic}")

        def gone():
            self.tick()
            return self.job(made) is None

        self.check("옮긴 예약: 대화를 지우면 Hermes 예약도 지워짐", bool(wait_until(gone, SHOW_SECONDS, 1)), "예약이 남음")

    # -- 앱이 쓰는 REST --
    def app(self):
        body = {"name": "앱 예약", "prompt": "[[cron:hold_app]]", "schedule": "15 7 * * *", "timezone": ZONE, "deliver": "local",
                "paused": True, "paused_reason": "시험으로 멈춤"}
        job_id = self.rest("POST", "/jobs", body)["id"]
        self.same("앱 REST: 이유를 적어 멈춘 채 만들기", mismatch(
            {"name": body["name"], "prompt": body["prompt"], "expr": "15 7 * * *", "timezone": ZONE, "enabled": False,
             "state": "paused", "paused_reason": "시험으로 멈춤"}, flat(self.raw(job_id))))
        scripts = self.args.home / "profiles" / EMPLOYEE / "scripts"
        scripts.mkdir(parents=True, exist_ok=True)
        (scripts / "watch.py").write_text("print('hejo')\n", encoding="utf-8")
        path = f"/jobs/{job_id}"
        # 지켜보기는 스크립트와 주소 가운데 하나만 쓸 수 있어 두 번에 나눠 넣는다
        six = {"failure_deliver": "local", "reasoning_effort": "high", "interpreter": sys.executable, "attach_to_session": True}
        self.rest("PUT", path, {"updates": {**six, "pinned": True, "monitor_script": "watch.py"}})
        got = flat(self.raw(job_id))
        self.same("앱 REST: 일곱 칸 고치기(지켜볼 스크립트까지 여섯)", mismatch({**six, "monitor_script": "watch.py"}, got))
        self.check("앱 REST: 모델 고정은 지금 모델이 적힘", bool(got.get("model")) and bool(got.get("provider")), "모델이나 제공자가 비어 있음")
        self.say(f"고정한 예약의 응답에 pinned 칸 {'있음' if 'pinned' in got else '없음'}")
        url = "https://example.com/watch"
        self.rest("PUT", path, {"updates": {"monitor_script": None, "monitor_url": url}})
        self.same("앱 REST: 지켜볼 주소로 바꾸기", mismatch({**six, "monitor_script": None, "monitor_url": url}, flat(self.raw(job_id))))
        both = self.web.call("PUT", f"/api/cron{path}", {"updates": {"monitor_script": "watch.py"}}, {"profile": EMPLOYEE})[0]
        self.say(f"지켜볼 스크립트와 주소를 함께 두면 HTTP {both}")
        self.rest("PUT", path, {"updates": {"monitor_script": None, "monitor_url": None}})
        before = flat(self.raw(job_id))
        resumed = self.resume(job_id)
        after = flat(self.raw(job_id))
        self.check("앱 REST: HEJO가 확인한 다음 시각과 Hermes 목록이 같음", moment(resumed["next_run_at"]) == after["next_run_at"])
        self.same("앱 REST: 켠 뒤 다시 읽어도 값이 같음", mismatch(
            {**{key: before[key] for key in (*six, "name", "prompt", "expr", "timezone", "model", "provider", "monitor_url")},
             "enabled": True, "state": "scheduled"}, after) or ("" if after["next_run_at"] else "다음 실행 시각이 없음"))
        self.rest("POST", path + "/pause")
        self.rest("POST", path + "/resume")
        self.check("옛 앱 REST: 직접 켜기도 유지", self.raw(job_id)["enabled"] is True)

        topic = self.topic("앱 예약")
        self.link(job_id, body["name"], topic)
        self.trigger(job_id, path)
        self.press_twice(job_id, path)
        self.tick()
        answers = [m for m in results(self.messages(topic)) if "HEJO_CRON_DONE_hold_twice" in m["text"]]
        self.same("앱 REST: 앱이 만든 예약의 결과도 연결한 대화에 한 번", judge_results(answers, job_id, ["HEJO_CRON_DONE_hold_twice"]))
        self.rest("POST", path + "/pause")
        self.rest("PUT", path, {"updates": {"prompt": "[[cron:paused]]"}})
        status = self.web.call("POST", f"/api/cron{path}/trigger", None, {"profile": EMPLOYEE})[0]
        done = wait_until(lambda: next((run for run in self.runs(job_id) if run.ended_at and "HEJO_CRON_DONE_paused" in run.text), None),
                          RUN_SECONDS if status == 200 else 1, 1)
        now = flat(self.raw(job_id))
        self.say(f"멈춘 예약의 trigger HTTP {status}, 실행 {'끝남' if done else '없음'}, 그 뒤 {'켜짐' if now.get('enabled') else '멈춤'}({now.get('state')})")
        runs = self.rest("GET", path + "/runs")["runs"]
        self.say("실행 목록의 execution_outcome " + (",".join(sorted({(run.get("execution_outcome") or {}).get("status") or "없음"
                                                                for run in runs})) or "실행 없음"))
        self.rest("DELETE", path)
        status = self.web.call("GET", f"/api/cron{path}", None, {"profile": EMPLOYEE})[0]
        self.check("앱 REST: 삭제하면 404", status == 404 and self.raw(job_id) is None, f"HTTP {status}")

        targets = self.rest("GET", "/delivery-targets")["targets"]
        self.check("앱 REST: 받을 곳에 local이 있음", any(t.get("id") == "local" and t.get("name") for t in targets), f"{len(targets)}곳")
        prints = self.rest("GET", "/blueprints")["blueprints"]
        self.check("앱 REST: 견본 목록", bool(prints) and all(p.get("key") and p.get("title") and isinstance(p.get("fields"), list)
                                                          for p in prints), f"{len(prints)}개 가운데 key·title·fields가 없는 것이 있음")
        self.say(f"받을 곳 {len(targets)}곳, 견본 {len(prints)}개")
        lost = self.web.call("GET", "/api/cron/jobs", None, {"profile": "hejo-nobody"})[0]
        self.check("앱 REST: 없는 직원은 404", lost == 404, f"HTTP {lost}")
        bad = self.web.call("POST", "/api/cron/jobs", {**body, "schedule": "읽을 수 없는 일정"}, {"profile": EMPLOYEE})[0]
        self.check("앱 REST: 읽을 수 없는 일정은 400", bad == 400, f"HTTP {bad}")

    def trigger(self, job_id, path):
        """`trigger`가 언제 답하는지 잰다. 모델 응답을 붙잡아 두어 실행이 끝난 뒤의 답과 가른다."""
        answers, began = [], time.monotonic()

        def press():
            answers.append((*self.web.call("POST", f"/api/cron{path}/trigger", None, {"profile": EMPLOYEE}), time.monotonic() - began))

        thread = threading.Thread(target=press, daemon=True)
        thread.start()
        held = self.held("hold_app")
        thread.join(15)
        early = bool(answers)
        if held:
            live = (self.raw(job_id) or {}).get("live_execution") or {}
            self.check("앱 REST: 도는 동안 live_execution이 있음", live.get("status") in ("claimed", "running"), live.get("status") or "없음")
            said = self.rest("POST", path + "/cancel")
            run = self.stopped(job_id)
            self.check("앱 REST: 중지", said.get("cancelled") is True and run.get("status") == "cancelled",
                       f"응답 {said.get('cancelled')}, 기록 {run.get('status') or '없음'}")
        self.go("hold_app")
        thread.join(RUN_SECONDS)
        status, seconds = (answers[0][0], round(answers[0][2], 1)) if answers else (None, None)
        self.check("앱 REST: 지금 실행", held and status == 200, f"HTTP {status}, 실행 시작 {held}")
        self.say(f"trigger는 {'실행이 끝나기 전에' if early else '실행이 끝난 뒤에'} 답함(HTTP {status}, {seconds}초)")
        idle = self.rest("POST", path + "/cancel")
        self.check("앱 REST: 도는 실행이 없으면 cancelled가 거짓", idle.get("cancelled") is False, f"{idle.get('cancelled')}")

    def press_twice(self, job_id, path):
        self.rest("PUT", path, {"updates": {"prompt": "[[cron:hold_twice]]"}})
        first = threading.Thread(target=self.web.call, args=("POST", f"/api/cron{path}/trigger", None, {"profile": EMPLOYEE}), daemon=True)
        first.start()
        if not self.held("hold_twice"):
            raise ProbeFailure("붙잡은 실행이 시작되지 않음")
        again = self.web.call("POST", f"/api/cron{path}/trigger", None, {"profile": EMPLOYEE})[0]
        now = self.raw(job_id) or {}
        self.go("hold_twice")
        first.join(RUN_SECONDS)
        self.stopped(job_id)
        self.check("앱 REST: 도는 중에 또 누르면 409이고 한 번만 돎", again == 409 and len(self.asked("cron_hold_twice")) == 1,
                   f"HTTP {again}, 모델 요청 {len(self.asked('cron_hold_twice'))}번")
        self.say("거절된 직후의 기록 " + ", ".join(f"{key}={(now.get(key) or {}).get('status') or '없음'}"
                                              for key in ("latest_execution", "live_execution")))

    # -- 시각을 기다린 것 --
    def one_shot(self):
        job_id, topic = self.once["job"], self.once["topic"]
        self.same("한 번짜리: 정한 시각에 실행되어 결과가 한 번", judge_results(self.shown(topic, 1, TICKER_SECONDS), job_id, ["HEJO_CRON_DONE_once"]))
        done = wait_until(lambda: next((job for job in [self.job(job_id)] if job and job.state == "completed"), None), SHOW_SECONDS, 1)
        if not self.check("한 번짜리: 끝난 예약으로 남음", done is not None and not done.enabled, "completed가 아님"):
            return
        self.resume(job_id, want=409)
        self.check("다시 켜기: 끝난 한 번짜리는 거절하고 유지", self.job(job_id) == done)
        rearm = "/schedules/" + EMPLOYEE + "/{}/rearm"
        at = whole_minute(datetime.now(timezone.utc) + timedelta(minutes=1))
        body = {"at": at.isoformat()}
        status = self.hejo.api.call("POST", rearm.format(self.move["job"]), body)[0]
        self.check("되살리기: 반복 예약은 409", status == 409, f"HTTP {status}")
        said = self.call(self.hejo.api, "POST", rearm.format(job_id), body)
        self.same("되살리기: 새 시각으로 켜짐", "" if moment(said.get("next_run_at")) == at else "응답의 시각이 다름")
        self.same("되살리기: 새 시각에 한 번 더 실행됨", judge_results(
            self.shown(topic, 2, TICKER_SECONDS), job_id, ["HEJO_CRON_DONE_once", "HEJO_CRON_DONE_once"]))
        self.cron.remove(EMPLOYEE, job_id)

    def moved_day(self):
        job_id, topic, due = self.move["job"], self.move["topic"], self.move["due"]
        left = (due - datetime.now(timezone.utc)).total_seconds()
        messages = self.shown(topic, 1, max(left, 0) + TICKER_SECONDS)
        got = flat(self.raw(job_id))
        self.same("옮긴 예약: 예정 시각에 하루 한 번만 실행", judge_daily(
            messages, job_id, len(self.runs(job_id)), len(self.asked("cron_moved")), due, got["next_run_at"], "HEJO_CRON_DONE_moved"))

    def near_day(self):
        old, topic, due = self.near["old"], self.near["topic"], self.near["due"]
        left = (due + timedelta(minutes=10) - datetime.now(timezone.utc)).total_seconds()
        row = self.moved(old, max(left, 0) + TICKER_SECONDS)
        if not self.check("곧 도는 예약: 그날 실행이 끝난 뒤 옮겨짐", row is not None, "옮겨지지 않음"):
            return
        got = flat(self.raw(row.job_id))
        self.same("곧 도는 예약: 옛 실행기로 그날 한 번, Hermes는 다음 날부터", judge_near(
            self.messages(topic), len(self.runs(row.job_id)), due, got["next_run_at"], "HEJO_CRON_DONE_near"))


SCENES = (("신호와 늦은 첫 차례", "signal"), ("오래 걸리는 준비", "start_waits"),
          ("전문 조회", "detail"), ("잠시 멈춤", "pause_both"), ("설정 복사", "options"), ("한 바퀴", "round_trip"), ("메모장", "notepad"),
          ("문제 기록", "incidents"), ("떼어 실행", "detached"), ("끊긴 옮기기", "broken_move"), ("앱 REST", "app"),
          ("한 번짜리", "one_shot"), ("전문 조회 뒤 실행", "detail_run"), ("다시 켜기", "resume_both"),
          ("옮긴 예약의 하루", "moved_day"), ("곧 도는 예약의 하루", "near_day"), ("늦은 주간 신호", "weekly"))


def run(args):
    sys.path.insert(0, str(args.home / "plugins/hejo_app"))
    report, warnings = Report(), Warnings()
    logging.getLogger("hejo_app").addHandler(warnings)
    try:
        probe = Probe(args, report)
    except Exception as exc:  # noqa: BLE001 - 준비 실패는 모든 장면의 실패다
        return report.check("준비", False, failure(exc))
    for title, name in SCENES:
        began = time.monotonic()
        try:
            getattr(probe, name)()
        except Exception as exc:  # noqa: BLE001 - 한 장면의 중단이 다음 장면을 막지 않는다
            report.check(title, False, "검사 중단(뒤 항목은 확인하지 못함) " + failure(exc))
        report.say(f"{title} 걸린 시간 {round(time.monotonic() - began)}초")
    for line, count in warnings.lines.items():
        report.say(f"HEJO 경고 {count}번: {line}")
    probe.hejo.closing = True
    try:
        probe.hejo.stop()
    except Exception as exc:  # noqa: BLE001
        report.check("정리", False, failure(exc))
    return not report.failed


def detach(home, job_id):
    """갑자기 죽을 HEJO를 대신한다. 실행을 띄웠다고 알리고 죽기를 기다린다."""
    sys.path.insert(0, str(home / "plugins/hejo_app"))
    from hejo_app.hermes_cron import HermesCron
    from hejo_app.hermes_gateway import GatewayPool

    HermesCron(GatewayPool()).run(EMPLOYEE, job_id)
    print("started", flush=True)
    time.sleep(600)


def isolated(home, src=None):
    """이 도구가 만든 임시 환경에서만 돈다."""
    root = home.resolve().parent.parent
    return (home.resolve() == root / "h/.hermes" == Path(os.environ.get("HERMES_HOME", "/")).resolve()
            and bool(re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name))
            and (src is None or src.resolve() == root / "hermes"))


def main():
    if sys.argv[1:2] == ["detach"]:
        home = Path(sys.argv[2])
        if not isolated(home):
            return 1
        detach(home, sys.argv[3])
        return 0
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    for name in ("--src", "--home", "--work", "--signals", "--model-log", "--password-file"):
        parser.add_argument(name, required=True, type=Path)
    parser.add_argument("--base", required=True)
    parser.add_argument("--username", required=True)
    args = parser.parse_args()
    if not isolated(args.home, args.src):
        Report().check("준비", False, "격리 경로가 아님")
        return 1
    return 0 if run(args) else 1


if __name__ == "__main__":
    code = main()
    sys.stdout.flush()
    os._exit(code)  # 남은 관측 스레드를 기다리지 않는다
