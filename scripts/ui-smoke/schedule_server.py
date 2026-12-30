#!/usr/bin/env python3
"""예약 화면을 눈으로 확인할 때 쓰는 가짜 Hermes 웹앱(표준 라이브러리만). 실제 Hermes·모델·호스트와 관계가 없다.

  python3 -I scripts/ui-smoke/schedule_server.py --port N [--empty] [--blueprints FILE]

- 로그인과 나머지 경로는 `skill_market_server.py`의 것을 그대로 쓴다: user@example.com / pw_example_1.
- 예약, 실행 기록, 메모장, 문제 기록, 대화를 메모리에 들고 실제처럼 바꾼다. 다섯 초마다 때가 된 예약을 실행하고 `run_seconds` 뒤에 끝낸다.
  끝난 실행은 연결한 대화에 결과 글로 들어가고 `message.created` 이벤트로 나간다.
- --empty 는 예약 없이 시작한다. --blueprints 는 Hermes 견본 응답(`{"blueprints": […]}`) 파일이다. 없으면 계약 예시 하나만 준다.
- --signals active|paused|pending|deleted 는 금융과 아티팩트 신호(실행 중인 일정, 멈춤, 등록 대기, 주제 삭제)를 더한다.
- `POST /__control` 에 JSON을 보내면 상태를 바꾼다:
    refuse(true면 모든 /api 요청의 연결을 끊음), cron(false면 예약 경로가 404), plugin(false면 `/schedules`가 404), run_seconds, outcome("ok"|"fail"),
    trigger("done" 끝난 뒤 답함 | "now" 바로 답함), heartbeat(실행기 마지막 신호, 초), create("ok"|"lost" 만들고 답을 잃음|"424"),
    put("ok"|"fail"), link("ok"|"fail"), resume("ok"|"fail"|"old"|"lost"), broken_staff(목록이 500인 직원)
- `GET /__log` 는 받은 쓰기 요청이다.
"""
import argparse
import json
import pathlib
import re
import secrets
import sys
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from zoneinfo import ZoneInfo

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import skill_market_server as base  # noqa: E402

SEOUL = ZoneInfo("Asia/Seoul")
CTL = {"cron": True, "plugin": True, "run_seconds": 8, "outcome": "ok", "trigger": "done", "heartbeat": 9, "create": "ok", "put": "ok", "link": "ok",
       "resume": "ok", "broken_staff": None}
UPDATE_ONLY = {"failure_deliver", "reasoning_effort", "attach_to_session", "monitor_script", "monitor_url", "interpreter", "pinned"}
LOCK = threading.RLock()
JOBS: dict = {}       # 예약 번호 → Hermes 예약
RUNS: dict = {}       # 예약 번호 → 실행 행(새것부터)
ANSWERS: dict = {}    # 실행의 세션 번호 → 마지막 답
LINKS: dict = {}      # (직원, 예약 번호) → ScheduleLink
ARTIFACTS: dict = {}  # 아티팩트 번호 → 상세
NOTES: dict = {}
INCIDENTS: dict = {}  # 직원 → 문제 기록
TOPICS: dict = {}
MESSAGES: dict = {}   # 대화 번호 → 글
EVENTS: list = []     # (번호, 종류, 내용)
BLUEPRINTS: list = []
PROJECTS = [("proj_example_head", "관제실", "head", ["atlas"]), ("proj_example_1", "랜딩 페이지", "general", ["atlas", "mira", "nova"]),
            ("proj_example_2", "가게 운영", "general", ["mira"])]


def now():
    return datetime.now(timezone.utc)


def stamp(at):
    return at.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def values(text, low, high):
    out = set()
    for part in text.split(","):
        body, _, step = part.partition("/")
        first, _, last = (f"{low}-{high}" if body == "*" else body).partition("-")
        out |= set(range(int(first), int(last or (high if step else first)) + 1, int(step or 1)))
    return out


def parse(text):
    """일정 글자 → Hermes `schedule` 객체. 읽지 못하면 ValueError."""
    every = re.fullmatch(r"every (\d+)([mhd])", text)
    if every:
        return {"kind": "interval", "minutes": int(every[1]) * {"m": 1, "h": 60, "d": 1440}[every[2]], "display": text}
    if len(text.split()) == 5:
        for part, (low, high) in zip(text.split(), ((0, 59), (0, 23), (1, 31), (1, 12), (0, 7))):
            if not values(part, low, high) <= set(range(low, high + 1)):
                raise ValueError(text)
        return {"kind": "cron", "expr": text, "display": text}
    return {"kind": "once", "run_at": datetime.fromisoformat(text).astimezone().isoformat(), "display": text}


def following(schedule, zone, after):
    if schedule["kind"] == "interval":
        return after + timedelta(minutes=schedule["minutes"])
    if schedule["kind"] == "once":
        at = datetime.fromisoformat(schedule["run_at"])
        return at if at > after else None
    tz = ZoneInfo(zone) if zone else SEOUL
    minute, hour, day, month, week = schedule["expr"].split()
    local = after.astimezone(tz)
    for offset in range(4 * 366):
        date = (local + timedelta(days=offset)).date()
        on_day, on_week = date.day in values(day, 1, 31), date.isoweekday() % 7 in {d % 7 for d in values(week, 0, 7)}
        if date.month not in values(month, 1, 12) or not (on_day or on_week if day != "*" and week != "*" else on_day and on_week):
            continue
        for h in sorted(values(hour, 0, 23)):
            for m in sorted(values(minute, 0, 59)):
                at = datetime(date.year, date.month, date.day, h, m, tzinfo=tz)
                if at > after:
                    return at
    return None


def add_job(profile, body, **extra):
    schedule = parse(body["schedule"])
    job = {**base.example("hermes/cron-jobs-ok.json")["response"][0], "id": secrets.token_hex(6), "profile": profile, "profile_name": profile,
           "name": body.get("name") or body.get("prompt", "")[:50], "schedule": schedule, "schedule_display": schedule["display"],
           "repeat": {"times": body.get("repeat") or (1 if schedule["kind"] == "once" else None), "completed": 0},
           "created_at": now().isoformat(), "last_run_at": None, "last_status": None, "latest_execution": None, "live_execution": None,
           "skills": body.get("skills") or [], "skill": None, "context_from": body.get("context_from")}
    for key in ("prompt", "deliver", "model", "provider", "base_url", "script", "no_agent", "enabled_toolsets", "workdir", "timezone", "grace_minutes",
                "catch_up", "wrap_response"):
        job[key] = body.get(key, {"deliver": "local", "no_agent": False, "prompt": ""}.get(key))
    due = following(schedule, job["timezone"], now())
    job.update(enabled=True, state="scheduled", next_run_at=due.isoformat() if due else None)
    if body.get("paused"):
        job.update(enabled=False, state="paused", paused_at=now().isoformat(), paused_reason=body.get("paused_reason"), next_run_at=None)
    job.update(extra)
    JOBS[job["id"]], RUNS[job["id"]], NOTES[job["id"]] = job, [], {}
    return job


def begin(job, source="scheduler"):
    """실행을 시작한다. 이미 돌고 있으면 None."""
    with LOCK:
        if job["live_execution"]:
            return None
        execution = {**base.example("hermes/cron-jobs-ok.json")["response"][1]["live_execution"], "id": "exec_" + secrets.token_hex(4), "job_id": job["id"],
                     "source": source, "claimed_at": now().isoformat(), "started_at": now().isoformat(), "scheduled_instant": job["next_run_at"]}
        job.update(live_execution=execution, latest_execution=execution, enabled=True, state="scheduled", paused_at=None, paused_reason=None)
        due = following(job["schedule"], job["timezone"], now())
        job["next_run_at"] = due.isoformat() if due else None
    threading.Timer(CTL["run_seconds"], end, (job, execution, CTL["outcome"])).start()
    return execution


def end(job, execution, outcome):
    with LOCK:
        if execution["status"] != "running":
            return
        good = outcome == "ok"
        execution.update(status={"ok": "completed", "fail": "failed"}.get(outcome, outcome), finished_at=now().isoformat(),
                         error=None if good else "provider timeout" if outcome == "fail" else "cancelled", delivery_outcome="suppressed" if good else None)
        text = "세 가지를 정리했어요.\n\n1. 오전 회의 두 건\n2. 답장할 메일 세 통\n3. 오늘까지 낼 서류 하나" if good else None
        add_run(job, execution["id"], text, datetime.fromisoformat(execution["started_at"]), now(), execution["status"])
        job["repeat"]["completed"] += 1
        over = job["next_run_at"] is None or job["repeat"]["times"] == job["repeat"]["completed"]
        job.update(live_execution=None, last_run_at=now().isoformat(), last_status="ok" if good else "error", last_error=execution["error"],
                   failure_streak=0 if good else job["failure_streak"] + 1)
        if over:
            job.update(enabled=False, state="completed", next_run_at=None)
        link = LINKS.get((job["profile"], job["id"]))
        if link and not link.get("signal") and link["topic_id"] and outcome in ("ok", "fail"):
            say(link["topic_id"], text or "이번에는 답을 받지 못했어요.", job["profile"],
                {"profile": job["profile"], "job_id": job["id"], "name": job["name"], "ok": good})


def add_run(job, key, text, started, ended, status):
    ANSWERS["cron_" + key] = text
    RUNS[job["id"]].insert(0, {**base.example("hermes/cron-runs-ok.json")["response"]["runs"][0], "id": "cron_" + key, "title": job["name"], "preview": job["prompt"][:60],
                               "started_at": started.timestamp(), "ended_at": ended.timestamp(), "last_active": ended.timestamp(), "cron_job_id": job["id"],
                               "cron_execution_id": key, "profile": job["profile"], "end_reason": "cron_complete" if text else "cron_incomplete_no_output",
                               "execution_outcome": {"status": status, "delivery_outcome": "suppressed" if text else None}})


def say(topic_id, text, author, schedule=None):
    rows = MESSAGES.setdefault(topic_id, [])
    row = {**base.example("plugin/messages-list-ok.json")["response"]["items"][1 if author else 0], "id": "msg_" + secrets.token_hex(5), "topic_id": topic_id,
           "seq": len(rows) + 1, "text": text, "created_at": stamp(now()), "completed_at": stamp(now()), "author_profile": author, "delivery_id": None}
    row.pop("rating", None)
    if schedule:
        row["schedule"] = schedule
    rows.append(row)
    TOPICS[topic_id].update(updated_at=stamp(now()), last_message_at=stamp(now()))
    EVENTS.append((len(EVENTS) + 1, "message.created", {"project_id": TOPICS[topic_id]["project_id"], "topic_id": topic_id, "message": row, "deliveries": []}))
    return row


def add_topic(project_id, title):
    number = 100 + len(TOPICS)
    members = next(m for i, _, _, m in PROJECTS if i == project_id)
    topic = {**base.example("plugin/topics-list-ok.json")["response"]["items"][0], "id": "topic_" + secrets.token_hex(4), "project_id": project_id, "title": title,
             "flight_no": number, "flight_code": f"HJ{number}", "status": "DEPARTED", "agents": members[:1], "created_at": stamp(now()), "updated_at": stamp(now()),
             "last_message_at": stamp(now()), "default_recipient": {"profile": members[0], "reason": "last_responder"}}
    TOPICS[topic["id"]] = topic
    MESSAGES[topic["id"]] = []
    return topic


def project(row):
    ident, name, kind, members = row
    shape = base.example("plugin/projects-get-head.json" if kind == "head" else "plugin/projects-get-ok.json")["response"]
    names = dict(base.AGENTS)
    member = {**base.example("plugin/projects-list-ok.json")["response"]["items"][0]["members"][0], "status": "STANDBY"}
    return {**shape, "id": ident, "name": name, "kind": kind, "status": "DEPARTED", "customer_channel": None, "topic_count": len(TOPICS),
            "members": [{**member, "profile": m, "display_name": names[m]} for m in members], "lead_profile": members[0]}


def link_of(profile, job_id):
    return {"profile": profile, "job_id": job_id, "name": JOBS[job_id]["name"] if job_id in JOBS else "", "destination": "none", "topic_id": None,
            "pause_note": None, "paused_at": None, "seen_execution_id": None}


def seed():
    head, plan, shop = (add_topic(p, t) for p, t in (("proj_example_head", "오늘 할 일"), ("proj_example_1", "주간 소식"), ("proj_example_2", "주문 확인")))
    say(head["id"], "안녕하세요. 예약은 말로 부탁해도 돼요.", "atlas")
    rows = [("atlas", "아침 브리핑", "오늘 일정과 답장할 메일을 정리해 줘", "0 9 * * *", head, {}),
            ("mira", "주문 확인", "새 주문을 확인하고 배송할 것을 정리해 줘", "0 */3 * * *", shop, {"deliver": "telegram"}),
            ("nova", "평일 소식 모음", "AI 소식을 세 줄로 정리해 줘", "0 14 * * 1-5", plan, {"skills": ["news"], "context_from": ["self"]}),
            ("nova", "서버 점검", "바뀐 것이 있으면 알려 줘", "every 30m", None, {}), ("mira", "월말 정산", "이번 달 매출을 표로 정리해 줘", "0 10 1 * *", shop, {})]
    made = []
    for profile, name, prompt, schedule, topic, extra in rows:
        job = add_job(profile, {"name": name, "prompt": prompt, "schedule": schedule, "timezone": "Asia/Seoul", **extra})
        made.append(job)
        if topic:
            LINKS[profile, job["id"]] = {**link_of(profile, job["id"]), "destination": "topic", "topic_id": topic["id"]}
        for back in (1, 2, 3):
            at = now() - timedelta(days=back, minutes=5)
            add_run(job, f"exec_{job['id'][:4]}_{back}", "정리한 내용이에요.", at, at + timedelta(seconds=70), "completed")
        RUNS[job["id"]].reverse()
        latest = {**base.example("hermes/cron-jobs-ok.json")["response"][0]["latest_execution"], "id": RUNS[job["id"]][0]["cron_execution_id"], "job_id": job["id"]}
        job.update(last_run_at=(now() - timedelta(days=1)).isoformat(), last_status="ok", latest_execution=latest)
    failed = made[1]
    failed["latest_execution"].update(status="failed", error="provider timeout", finished_at=now().isoformat())
    failed.update(last_status="error", last_error="provider timeout", failure_streak=2)
    made[4].update(enabled=False, state="paused", paused_at=now().isoformat(), next_run_at=None)
    LINKS["mira", made[4]["id"]].update(pause_note="연말이라 쉬는 중", paused_at=stamp(now()))
    done = add_job("atlas", {"name": "회의 준비", "prompt": "회의 자료를 모아 줘", "schedule": (now() + timedelta(days=1)).isoformat()})
    done.update(enabled=False, state="completed", next_run_at=None, last_status="ok", last_run_at=(now() - timedelta(days=2)).isoformat())
    NOTES[made[0]["id"]]["보고 방식"] = {"key": "보고 방식", "value": "짧게\n중요한 것부터", "updated_at": stamp(now()), "editable": True}
    INCIDENTS["mira"] = [{"id": "inc_example_1", "state": "alerted", "job_id": failed["id"], "failure_type": "provider_timeout",
                          "first_seen_at": stamp(now() - timedelta(days=1)), "last_seen_at": stamp(now()), "error": "provider timeout"}]


def seed_signals(state):
    detail = base.example("plugin/artifacts-get-ok.json")["response"]
    item = detail["artifact"]
    topic_id = next(t["id"] for t in TOPICS.values() if t["project_id"] == item["project_id"])
    item.update(daily=state != "deleted", topic_id=None if state == "deleted" else topic_id)
    ARTIFACTS[item["id"]] = detail
    for signal, profile, name in [("finance", "atlas", "금융 예약"), ("artifact", item["profile"], "아티팩트 새로 만들기")]:
        if signal == "artifact" and state in {"pending", "deleted"}:
            continue
        job = add_job(profile, {"name": name, "schedule": "0 11 * * *", "no_agent": True, "script": "hejo-signal.py",
                                "paused": signal == "artifact" and state == "paused"})
        link = {**link_of(profile, job["id"]), "signal": signal}
        if signal == "artifact":
            link.update(artifact_id=item["id"], destination="topic", topic_id=item["topic_id"])
        LINKS[profile, job["id"]] = link


def clock():
    while True:
        time.sleep(5)
        with LOCK:
            due = [j for j in JOBS.values() if j["enabled"] and j["next_run_at"] and datetime.fromisoformat(j["next_run_at"]) <= now()]
        for job in due:
            begin(job)


class Handler(base.Handler):
    def route(self, method):
        if self.path == "/__control" and method == "POST":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
            base.CTL.update({k: body.pop(k) for k in ("refuse",) if k in body})
            unknown = set(body) - set(CTL)
            CTL.update({k: v for k, v in body.items() if k in CTL})
            return self.reply(400 if unknown else 200, {"unknown": sorted(unknown)} if unknown else {**CTL, "refuse": base.CTL["refuse"]})
        return super().route(method)

    def note(self, method, path, body):
        """앱이 보낸 예약 쓰기 요청을 한 줄로 남긴다(단추가 실제로 요청을 보내는지 볼 때)."""
        if method != "GET":
            print(method, path, json.dumps(body, ensure_ascii=False), flush=True)

    # -- Hermes 예약 경로 ----------------------------------------------------------------------------------------
    def hermes(self, method, path, query, body):
        match = re.fullmatch(r"/api/sessions/([^/]+)/messages", path)
        if match and match[1] in ANSWERS:
            rows = [{"role": "user", "content": "할 일"}, {"role": "assistant", "content": ANSWERS[match[1]]}]
            return self.reply(200, {"session_id": match[1], "profile": query.get("profile"), "messages": rows, "count": len(rows)})
        if not path.startswith("/api/cron/"):
            return super().hermes(method, path, query, body)
        self.note(method, path, body)
        if not CTL["cron"]:
            return self.reply(404, {"detail": "Not Found"})
        profile = query.get("profile")
        if profile not in dict(base.AGENTS):
            return self.reply(404, {"detail": f"Profile '{profile}' does not exist."})
        if path == "/api/cron/jobs" and method == "GET":
            if profile == CTL["broken_staff"]:
                return self.reply(500, {"detail": "Internal Server Error"})
            with LOCK:
                return self.reply(200, [{**j, "scheduler_heartbeat_age_s": CTL["heartbeat"]} for j in JOBS.values() if j["profile"] == profile])
        if path == "/api/cron/jobs" and method == "POST":
            return self.create(profile, body)
        if path == "/api/cron/delivery-targets":
            return self.reply(200, base.example("hermes/cron-targets-ok.json")["response"])
        if path == "/api/cron/blueprints":
            return self.reply(200, {"blueprints": BLUEPRINTS})
        match = re.fullmatch(r"/api/cron/jobs/([^/]+)(?:/(\w+))?", path)
        job = JOBS.get(match[1]) if match else None
        if match and match[2] == "runs":
            limit = int(query.get("limit", 20))
            return self.reply(200, {"runs": RUNS.get(match[1], [])[:limit], "limit": limit})
        if job is None or job["profile"] != profile:
            return self.reply(404, {"detail": "Job not found"})
        return self.change(method, match[2], job, body)

    def create(self, profile, body):
        try:
            job = add_job(profile, {k: v for k, v in body.items() if k not in UPDATE_ONLY})   # Hermes처럼 말없이 버린다
        except ValueError:
            return self.reply(400, {"detail": f"Invalid schedule '{body.get('schedule')}'."})
        if CTL["create"] == "lost":
            CTL["create"] = "ok"
            self.close_connection = True
            return self.connection.close()
        if CTL["create"] == "424":
            CTL["create"] = "ok"
            return self.reply(424, {"detail": {**base.example("hermes/cron-create-saved-424.json")["response"]["detail"], "job_id": job["id"]}})
        return self.reply(200, job)

    def change(self, method, verb, job, body):
        if method == "DELETE":
            with LOCK:
                del JOBS[job["id"]]
            return self.reply(200, {"ok": True})
        if method == "PUT":
            if CTL["put"] == "fail":
                return self.reply(400, {"detail": "script does not exist"})
            updates = dict(body["updates"])
            if "schedule" in updates:
                try:
                    schedule = parse(updates.pop("schedule"))
                except ValueError:
                    return self.reply(400, {"detail": "Invalid schedule"})
                job.update(schedule=schedule, schedule_display=schedule["display"])
            if "repeat" in updates:
                job["repeat"]["times"] = updates.pop("repeat")
            job.update(updates)
            if job["enabled"]:
                due = following(job["schedule"], job["timezone"], now())
                job["next_run_at"] = due.isoformat() if due else None
        elif verb == "pause":
            job.update(enabled=False, state="paused", paused_at=now().isoformat(), paused_reason=None, next_run_at=None)
        elif verb == "resume":
            due = following(job["schedule"], job["timezone"], now())
            if CTL["resume"] == "fail" or due is None:
                return self.reply(400, {"detail": "cannot resume"})
            job.update(enabled=True, state="scheduled", paused_at=None, paused_reason=None, next_run_at=due.isoformat())
        elif verb == "trigger":
            execution = begin(job, "manual")
            if execution is None:
                return self.reply(409, base.example("hermes/cron-trigger-busy-409.json")["response"])
            while CTL["trigger"] == "done" and execution["status"] == "running":
                time.sleep(0.2)
        elif verb == "cancel":
            execution = job["live_execution"]
            if execution:
                threading.Timer(1.5, end, (job, execution, "cancelled")).start()
            return self.reply(200, {**base.example("hermes/cron-cancel-ok.json")["response"], "cancelled": bool(execution),
                                    "execution_id": execution and execution["id"]})
        return self.reply(200, job)

    # -- 플러그인 경로 -------------------------------------------------------------------------------------------
    def plugin(self, method, path, query, body):
        if path.startswith("/schedules"):
            return self.schedules(method, path, body) if CTL["plugin"] else self.reply(404, {"detail": "Not Found"})
        page = {"limit": 30, "before": None, "after": None, "bytes_capped": False}
        if path == "/head":
            return self.reply(200, {**base.example("plugin/head-get-ok.json")["response"], "profile": "atlas"})
        if path == "/projects" and method == "GET":
            return self.reply(200, {"items": [project(p) for p in PROJECTS if p[2] != "head"], "page": page})
        match = re.fullmatch(r"/projects/([^/]+)(/topics)?", path)
        if match and method == "GET" and not match[2]:
            found = next((p for p in PROJECTS if p[0] == match[1]), None)
            return self.reply(200, project(found)) if found else super().plugin(method, path, query, body)
        if match and match[2]:
            if method == "POST":
                return self.reply(201, add_topic(match[1], body["title"]))
            items = [t for t in TOPICS.values() if t["project_id"] == match[1]]
            return self.reply(200, {"items": items[::-1], "page": page, "counts": {"all": len(items), "active": 0, "done": len(items)}})
        match = re.fullmatch(r"/topics/([^/]+)(/messages)?", path)
        if match and match[1] in TOPICS:
            if not match[2]:
                return self.reply(200, TOPICS[match[1]])
            if method == "GET":
                return self.reply(200, {**base.example("plugin/messages-list-ok.json")["response"], "items": MESSAGES[match[1]], "page": page})
        if path == "/models" or re.fullmatch(r"/agents/[^/]+/models", path):
            return self.reply(200, base.example("plugin/models-ok.json")["response"])
        if path == "/pending":
            return self.reply(200, {"items": [], "count": 0, "truncated": False, "card_topics": []})
        if path == "/artifacts":
            items = [row["artifact"] for row in ARTIFACTS.values() if query.get("view") != "daily" or row["artifact"]["daily"]]
            return self.reply(200, {**base.example("plugin/artifacts-list-ok.json")["response"], "items": items, "total": len(items), "page": page})
        if path.startswith("/artifacts/") and (detail := ARTIFACTS.get(path.split("/")[-1])):
            if method == "PATCH" and body.get("daily") is False:
                with LOCK:
                    detail["artifact"]["daily"] = False
                    for key, link in list(LINKS.items()):
                        if link.get("artifact_id") == detail["artifact"]["id"]:
                            LINKS.pop(key)
                            JOBS.pop(key[1], None)
            return self.reply(200, detail)
        if path == "/events":
            return self.events()
        return super().plugin(method, path, query, body)

    def events(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        sent = len(EVENTS)
        try:
            while not base.CTL["refuse"]:
                for number, kind, data in EVENTS[sent:]:
                    self.wfile.write(f"id: {number}\nevent: {kind}\ndata: {json.dumps(data, ensure_ascii=False)}\n\n".encode())
                    sent = number
                self.wfile.write(b": keepalive\n\n")
                self.wfile.flush()
                time.sleep(1)
        except OSError:
            pass
        self.close_connection = True

    def schedules(self, method, path, body):
        self.note(method, path, body)
        gone = base.example("plugin/schedules-cancel-not-found.json")["response"]
        if path == "/schedules":
            return self.reply(200, {"schedules": [{**link, "name": JOBS[key[1]]["name"]} for key, link in LINKS.items() if key[1] in JOBS], "moving": 0})
        parts = path.split("/")[2:]
        if parts[1:] == ["incidents"]:
            return self.reply(200, {"incidents": INCIDENTS.get(parts[0], [])})
        if len(parts) == 4 and parts[1] == "incidents":
            row = next((r for r in INCIDENTS.get(parts[0], []) if r["id"] == parts[2]), None)
            if row is None:
                return self.reply(404, base.example("plugin/schedules-incident-ack-not-found.json")["response"])
            row["state"] = "closed"
            return self.reply(200, {"id": row["id"], "state": "closed"})
        profile, job_id, verb = parts[0], parts[1], parts[2] if len(parts) > 2 else None
        job = JOBS.get(job_id)
        if job is None or job["profile"] != profile:
            return self.reply(404, gone)
        if verb is None:
            if LINKS.get((profile, job_id), {}).get("signal"):
                return self.reply(409, base.example("plugin/schedules-put-signal-conflict.json")["response"])
            if CTL["link"] == "fail":
                return self.reply(503, base.example("plugin/schedules-list-db-unavailable.json")["response"])
            link = LINKS.setdefault((profile, job_id), link_of(profile, job_id))
            link.update(body)
            if "topic_id" in body:
                link["destination"] = "topic" if body["topic_id"] else "none"
            return self.reply(200, link)
        if verb == "notepad":
            if method == "PUT" and body["value"] is None:
                NOTES[job_id].pop(body["key"], None)
            elif method == "PUT":
                NOTES[job_id][body["key"]] = {"key": body["key"], "value": body["value"], "updated_at": stamp(now()), "editable": True}
            return self.reply(200, {"notes": list(NOTES[job_id].values())})
        if verb == "cancel":
            execution = job["live_execution"]
            if execution:
                threading.Timer(1.5, end, (job, execution, "cancelled")).start()
            return self.reply(200, {"cancelled": bool(execution)})
        if verb == "resume":
            if CTL["resume"] == "old":
                return self.reply(404, {"detail": "Not Found"})
            if LINKS.get((profile, job_id), {}).get("signal") == "finance" or job["name"].startswith("hejo-recall"):
                return self.reply(409, {"error": {"code": "conflict", "message": "여기서 켤 수 없는 예약입니다."}})
            if job["enabled"]:
                due = datetime.fromisoformat(job["next_run_at"]) if job["next_run_at"] else None
            else:
                due = following(job["schedule"], job["timezone"], now())
            if not due or CTL["resume"] == "fail" or job["state"] == "completed":
                return self.reply(409, base.example("plugin/schedules-resume-conflict.json")["response"])
            job.update(enabled=True, state="scheduled", paused_at=None, paused_reason=None, next_run_at=due.isoformat())
            if CTL["resume"] == "lost":
                CTL["resume"] = "ok"
                self.close_connection = True
                return self.connection.close()
            return self.reply(200, {"next_run_at": stamp(due)})
        if job["state"] != "completed":
            return self.reply(409, base.example("plugin/schedules-rearm-conflict.json")["response"])
        schedule = parse(body["at"].replace("Z", "+00:00"))
        job.update(schedule=schedule, schedule_display=schedule["display"], enabled=True, state="scheduled", next_run_at=schedule["run_at"],
                   repeat={"times": 1, "completed": 0})
        return self.reply(200, {"next_run_at": stamp(datetime.fromisoformat(schedule["run_at"]))})


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--empty", action="store_true")
    parser.add_argument("--signals", choices=("active", "paused", "pending", "deleted"))
    parser.add_argument("--blueprints", type=pathlib.Path)
    args = parser.parse_args()
    BLUEPRINTS.extend((json.loads(args.blueprints.read_text(encoding="utf-8")) if args.blueprints
                       else base.example("hermes/cron-blueprints-ok.json")["response"])["blueprints"])
    if not args.empty:
        seed()
        if args.signals:
            seed_signals(args.signals)
    threading.Thread(target=clock, daemon=True).start()
    print("준비됨", flush=True)
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
