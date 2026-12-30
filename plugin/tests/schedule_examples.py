"""예약 경로 시험과 계약 예시 재생에서 공유하는 앞 상태."""

from dataclasses import replace
from datetime import timedelta

from harness import Env
from hejo_app.hermes_cron import CronDraft


def complete_once(env: Env, profile: str, job_id: str) -> None:
    """되살릴 수 있는 앞 상태. 반복이 횟수를 채운 경우와 구별한다."""
    entry = env.cron.stored[profile, job_id]
    at = env.runtime.store.now_ts()
    entry.draft = replace(entry.draft, schedule=at, repeat=1, completed=1)
    entry.job = replace(entry.job, schedule=at, repeat=1, completed=1, enabled=False, state="completed",
                        next_run_at=None, last_run_at=at)


def prepare_schedule_example(env: Env, name: str) -> None:
    store = env.runtime.store
    book = env.runtime.service.schedules.book
    if name in ("schedules-list-ok.json", "schedules-put-signal-conflict.json"):
        for kind, job_id in (("finance", "c1b2c3d4e5f6"), ("artifact", "d1b2c3d4e5f6")):
            artifact_id = None
            if kind == "artifact":
                artifact_id = "art_example_1"
                store.run("INSERT INTO artifacts(id, topic_id, profile, slug, kind, title, created_at, updated_at, updated_ord) "
                          "VALUES (?, 'topic_example_1', 'atlas', 'example', 'document', '예시', ?, ?, 1)",
                          (artifact_id, store.now_ts(), store.now_ts()))
            book.begin(kind, profile="atlas", owner="head", name="원래 이름", topic_id="topic_example_1", signal=kind,
                       artifact_id=artifact_id, due="2026-01-05T00:00:00Z",
                       draft={"prompt": "예시 할 일", "schedule": "0 9 * * *", "timezone": "Asia/Seoul"})
            book.created(kind, job_id)
            book.ready(kind)
    elif name == "schedules-rearm-ok.json":
        complete_once(env, "atlas", "a1b2c3d4e5f6")
    elif name == "schedules-resume-ok.json":
        job = env.cron.stored["atlas", "a1b2c3d4e5f6"]
        job.draft = replace(job.draft, schedule="0 0 * * 1", timezone="UTC")
        job.job = replace(job.job, schedule=job.draft.schedule, next_run_at="2026-01-04T00:00:00Z")
    elif name == "schedules-resume-conflict.json":
        at = (env.clock.now() + timedelta(seconds=1)).isoformat()
        made = env.cron.create("atlas", CronDraft("지난 예약", "할 일", at), "예시")
        job = env.cron.stored.pop(("atlas", made))
        job.job = replace(job.job, id="b1b2c3d4e5f6")
        env.cron.stored["atlas", job.job.id] = job
        env.clock.advance(300)  # Hermes는 2분까지 늦은 한 번짜리는 켠다
