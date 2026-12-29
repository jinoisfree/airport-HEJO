"""0.8.18의 코드로 DB를 만들고 다시 여는 하위 프로세스(`test_upgrade_from_0818.py`가 부른다).

`python release_0818.py <0.8.18 저장소> build|reopen <HERMES_HOME> <작업 폴더>`. `hejo_app`과 시험 대역을 모두 그 저장소에서 읽으므로
합친 코드의 모듈은 하나도 쓰지 않는다. 결과는 표준 출력의 마지막 줄에 JSON으로 적는다.
"""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(sys.argv[1])
sys.path[:1] = [str(ROOT / "plugin"), str(ROOT / "plugin/tests"), str(ROOT / "plugin/tests/studio")]

import home_guard  # noqa: E402

home_guard.install()

import asyncio  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import threading  # noqa: E402
import uuid  # noqa: E402
from types import SimpleNamespace  # noqa: E402

import test_development_flow as flow  # noqa: E402
from fake_hermes import Complete, Delta, FakeHermes, Gate, Wait  # noqa: E402
from harness import make_env, messages, new_topic, send, wait_for  # noqa: E402
from hejo_app import runtime  # noqa: E402
from hejo_app.head.types import MemorySource  # noqa: E402
from hejo_app.studio.consent import OneTimeConsent, fingerprint  # noqa: E402
from hejo_app.studio.development import Caller, JobService  # noqa: E402
from hejo_app.studio.paseo import PaseoUnavailable  # noqa: E402
from stage6_util import upload  # noqa: E402

SERVER, HEAD, LEAD = "local", "mira", "atlas"
READY = {"state": "ready", "message": "", "guide_url": None}
ARTIFACT = '정리했어요.\n\n````hejo-artifact id="plan" type="document" title="일정"\n# 첫날\n````\n'


# -- 개발실 --------------------------------------------------------------------------------------------------------------
class Room(flow.Native):
    """작업마다 자기 세션을 여는 0.8.18 연결부 대역."""

    def ensure_workspace_session(self, request_id, *, title, **_):
        self.raw = flow.raw_view(f"ses_{title}", self.repo)
        return {"workspace": f"ws_ses_{title}", "session": f"ses_{title}", "created": True}


def develop(db: Path, repo: Path, name: str):
    """저장소 `repo`의 개발 작업 하나."""
    flow.WORKFLOW, flow.PUSH_ID = f"wf_{name}", str(uuid.uuid5(uuid.NAMESPACE_URL, name))
    env = SimpleNamespace(repo=repo, store=OneTimeConsent(), connector=Room(repo))
    target = SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private", branch="main",
                             paths=("src",), checkout=str(repo))
    env.service = JobService(db, connector=env.connector, targets=lambda: {"tool": target}, inspect=lambda *a, **k: [],
                             consent=lambda *a: env.store.consume(fingerprint(*a)), pusher=flow.Forbidden("pusher"),
                             guest_tool=flow.Forbidden("guest_tool"), clock=lambda: 1000.0)
    return env, flow.create(env, request_id=f"req_{name}", title=name)


def push(env, job, reply):
    """HEJO의 푸시 준비·동의·실행. `reply`는 흐름이 실행에 답하는 것이다."""
    body = flow.push_body(flow.prepare(env, job, f"prep_{job['title']}"))
    flow.approve(env, body)
    env.connector.replies["workflow.push-execute"] = reply
    return env.service.push(flow.DEV, body)["job"]


def jobs(db: Path, repo: Path) -> dict:
    """0.8.18이 남기는 개발 작업의 모양 여섯 가지. 값은 작업 번호와 그때 흐름의 보고다."""
    flow.DEV = Caller(SERVER, frozenset({"dev"}))
    flow.git(repo, "init", "-q", "-b", "main")
    flow.commit(repo, "README.md", "base\n")
    lost, made = PaseoUnavailable("lost", code="timeout"), {}

    def keep(env, job):
        made[job["title"]] = {"job_id": job["job_id"], "raw": env.connector.raw}

    env, job = develop(db, repo, "working")
    keep(env, job)

    env, job = develop(db, repo, "pushed")
    keep(env, push(env, job, flow.executed(env)))

    env, job = develop(db, repo, "outside")                       # 흐름의 보고만으로 끝냈다
    head = flow.commit(repo, "src/tool.py", "print('ok')\n")
    env.connector.raw["managedPush"] = flow.managed(env, head, state="pushed")
    keep(env, flow.status(env, job)["job"])

    env, job = develop(db, repo, "reopened")
    job = push(env, job, flow.executed(env))
    keep(env, flow.run(env, job, "reopen", "req_reopen")["job"])

    env, job = develop(db, repo, "unknown")
    keep(env, push(env, job, lost))

    env, job = develop(db, repo, "unsent")                        # 올라가지 않은 것을 확인해 push_state만 비웠다
    push(env, job, lost)
    env.connector.raw["managedPush"]["state"] = "failed"
    env.connector.replies["workflow.push-recheck"] = env.connector.raw["managedPush"]
    keep(env, env.service.command(flow.DEV, dict(command="recheck", job_id=job["job_id"]))["job"])
    return made


async def paired(env, work: Path, head_topic: str) -> dict:
    """헤드 대화에서 팀장에게 맡긴 개발 하나(실제 조립을 거친다)."""
    service = env.runtime.service
    room, lead = service.studio_jobs, Caller(SERVER, frozenset({LEAD}))
    target = SimpleNamespace(key="public", repository="example-public-repository", visibility="public", branch="main",
                             paths=("src",), checkout=str(work))
    room.connector, room.targets, room._readiness = flow.Native(work), lambda: {"public": target}, lambda: READY
    service.studio_chat.loop = asyncio.get_running_loop()
    await asyncio.to_thread(room.command, lead, dict(command="lead_set", request_id="req_lead", profile=LEAD))
    return await asyncio.to_thread(lambda: service.head_dev.start(
        head_profile=HEAD, head_topic_id=head_topic, origin_key="msg_origin", title="글자 크기 고치기",
        instruction="설정 창 글자를 키워 주세요"))


# -- 대화 ----------------------------------------------------------------------------------------------------------------
async def before_steer(home: Path, step: str) -> None:
    """첫 접수 전, 첫 이벤트 전 또는 첨부 준비 중에 끼워 넣기가 남은 채 종료한다."""
    fake, opening = FakeHermes.with_team(), threading.Event()
    async with make_env(home, fake=fake) as env:
        _, topic = await new_topic(env, ("nova",))

        def block(*args, **kwargs):
            opening.set()
            threading.Event().wait(10)

        run_turn = fake.run_turn

        async def pause(request):
            if step == "parent_only":
                await anext(run_turn(request))  # Hermes만 접수하고 HEJO에는 첫 이벤트를 넘기지 않는다.
            opening.set()
            await asyncio.Event().wait()
            yield {}

        body = {"text": "둘째", "to": ["nova"], "mode": "steer"}
        if step == "uploading":
            fake.script("nova", Delta("작성 중"), Wait(Gate()))
            fake.steer = block
            body["attachments"] = [(await upload(env, topic))["id"]]
        elif step == "before_open":
            fake.open_session = block
        else:
            fake.run_turn = pause
        first = (await send(env, topic, "첫째", ["nova"]))["deliveries"][0]["id"]
        if step == "uploading":
            await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE delivery_id=?", (first,)) == "작성 중")
        else:
            await wait_for(opening.is_set)
        response = await env.ok(await env.post(f"/topics/{topic}/messages", body), 201)
        await wait_for(opening.is_set)
        third = (await send(env, topic, "셋째", ["nova"]))["deliveries"][0]["id"]
        assert bool(fake.calls_of("run_turn")) == (step in ("parent_only", "uploading")) and not fake.calls_of("steer")
        home_guard.assert_clean()
        print(json.dumps({"first": first, "second": response["deliveries"][0]["id"], "third": third}), flush=True)
        os._exit(0)


async def build(home: Path, work: Path) -> None:
    fake = FakeHermes.with_team()
    async with make_env(home, fake=fake) as env:
        rt, store = env.runtime, env.runtime.store
        runtime._attach_local_studio(rt)
        fake.toolset_configured["hejo_head"] = True
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))

        project, tower = await new_topic(env, (HEAD, "nova", LEAD), lead=HEAD, title="관제실")
        await send(env, tower, "이번 주 일정을 기억해 줘", [HEAD])
        await env.idle()
        plan = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "여행 일정"}), 201))["id"]
        fake.script("nova", Complete(text=ARTIFACT))
        await send(env, plan, "일정을 만들어 줘", ["nova"])
        await env.idle()
        memory = rt.head.mem.add(kind="decision", line="출발은 월요일", body="비행기는 오전", project_id=project, topic_id=plan,
                                 sources=(MemorySource(plan, 1, 2, ("nova",)),))
        rt.service.schedules.book.put("nova", "job_morning", {"name": "아침 정리", "topic_id": plan})
        pair = await paired(env, work, tower)
        await env.idle()
        made = await asyncio.to_thread(jobs, store.path, work)

        # 답하는 중에 꺼진다: 돌던 답, 거기에 끼워 넣은 글, 그 뒤에 줄 선 글이 남는다.
        busy = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "조사"}), 201))["id"]
        fake.script("nova", Delta("찾는 중"), Wait(Gate()))
        running = (await send(env, busy, "숙소를 찾아 줘", ["nova"]))["deliveries"][0]["id"]
        await wait_for(lambda: store.scalar("SELECT text FROM messages WHERE delivery_id = ?", (running,)) == "찾는 중")
        steered = (await env.ok(await env.post(f"/topics/{busy}/messages", {"text": "역 근처로", "to": ["nova"], "mode": "steer"}),
                                201))["deliveries"][0]["id"]
        await wait_for(lambda: bool(fake.calls_of("steer")))
        queued = (await send(env, busy, "식당도 찾아 줘", ["nova"]))["deliveries"][0]["id"]

        print(json.dumps({
            "project": project, "tower": tower, "plan": plan, "busy": busy, "lead_topic": pair["topic_id"], "memory": memory.id,
            "deliveries": {"running": running, "steered": steered, "queued": queued}, "jobs": made,
            "sessions": fake.sessions, "messages": {t: await messages(env, t) for t in (tower, plan, busy)},
        }, ensure_ascii=False))
        home_guard.assert_clean()
        sys.stdout.flush()
        os._exit(0)                                               # 끝내기 절차 없이 꺼진다. WAL도 그대로 남는다


async def reopen(home: Path) -> None:
    """합친 코드가 연 DB를 0.8.18로 되돌려 연다: 읽고, 한 번 답하고, 정상으로 끝낸다."""
    async with make_env(home) as env:
        runtime._attach_local_studio(env.runtime)
        env.runtime.service.studio_jobs._readiness = lambda: READY
        store = env.runtime.store
        topics = [r["id"] for r in store.all("SELECT id FROM topics ORDER BY rowid")]
        [plan] = [r["id"] for r in store.all("SELECT id FROM topics WHERE title = '여행 일정'")]
        await send(env, plan, "되돌린 판의 글", ["nova"])
        await env.idle()
        listed = await asyncio.to_thread(env.runtime.service.studio_jobs.command, Caller(SERVER, frozenset({"dev"})),
                                         dict(command="list", developer="dev"))
        print(json.dumps({
            "messages": {t: await messages(env, t) for t in topics}, "memories": [m.line for m in env.runtime.head.mem.items()],
            "completed": {j["title"]: j["completed"] for j in listed["items"]},
        }, ensure_ascii=False))
    home_guard.assert_clean()


if __name__ == "__main__":
    step, place = sys.argv[2], Path(sys.argv[3])
    if step in ("before_open", "before_submit", "parent_only", "uploading"):
        asyncio.run(before_steer(place, step))
    else:
        asyncio.run(build(place, Path(sys.argv[4])) if step == "build" else reopen(place))
