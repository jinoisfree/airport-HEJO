"""AI 개발실의 끝맺음을 처음부터 끝까지 잇는 시험(작업 069c3bdb, acceptance.md의 E2E).

앞 절반은 실제 채팅 서비스·실제 개발 작업 서비스·실제 헤드 모듈과 보고 길을 잇고 모델과 개발 세션(Paseo)만 가짜다. 뒤 절반은 실제
연결부·`Discovery`·WebSocket으로 가짜 데몬에 붙어 조회 한 번이 여는 접속 수를 센다(데몬이 받은 소켓 수).
갈래별 시험은 서로를 대역으로 쓰므로, 여기서는 이어 붙였을 때만 드러나는 것을 본다.
"""

from __future__ import annotations

import asyncio
import itertools
import secrets
import sys
import time
from datetime import timedelta
from pathlib import Path
from types import SimpleNamespace

import pytest

for _folder in ("studio", "studio/paseo"):
    sys.path.insert(0, str(Path(__file__).parent / _folder))

from fake_hermes import Complete, Gate, Wait  # noqa: E402
from harness import async_test, make_env, wait_for  # noqa: E402
from head.test_acceptance_delegation import HEAD, ask_head, delegations, reports, rows, stage, tool, turns  # noqa: E402
from hejo_app import runtime as rt_mod  # noqa: E402
from hejo_app.constants import HEAD_RELAY_MARKER  # noqa: E402
from hejo_app.studio.development import Caller  # noqa: E402
from hejo_app.studio.paseo import PaseoConnector  # noqa: E402
from hejo_app.studio.paseo.connector import timeline_item  # noqa: E402
from hejo_app.studio.paseo.discovery import Discovery  # noqa: E402
from hejo_app.studio.service import build_jobs  # noqa: E402
from paseo_fake_daemon import FakeDaemon  # noqa: E402
from test_development_lead import CHOICE, CREATE, LEAD as DEV_LEAD, ME, Admin, Chat, git, raw_view  # noqa: E402

LEAD = "atlas"
SERVER = "local"
READY = {"state": "ready", "message": "", "guide_url": None}
START = dict(method="solo", build=None, model=None, review=None, placement="worktree", scope="마저 해 줘")


# -- 헤드에서 헤드까지 ----------------------------------------------------------------------------------------------------
class Paseo:
    """개발 세션 연결부 대역. 세션마다 상태·흐름·기록을 따로 갖고, 발주·보내기·흐름 명령을 받으면 그 세션이 다시 돈다."""

    supports_compact = False

    def __init__(self, repo, now):
        self.repo, self.now, self._n = repo, now, itertools.count(1)
        self.sessions: dict[str, SimpleNamespace] = {}
        self.created: dict[str, str] = {}

    def _session(self, workspace, *, main=True):
        n = next(self._n)
        sid = f"ses_example_{n}"
        self.sessions[sid] = SimpleNamespace(id=sid, workspace=workspace or f"ws_example_{n}", main=main, status="running", items=[],
                                             raw=raw_view(sid, self.repo, id=f"wf_example_{n}", mode="general", startChoice=CHOICE))
        return self.sessions[sid]

    def run(self, sid):
        """세션이 다시 돈다."""
        one = self.sessions[sid]
        one.status = "running"
        one.raw.update(progress="active")

    def finish(self, sid, text):
        """새 답을 쓰고 푸시할 것 없이 끝난다."""
        one = self.sessions[sid]
        one.status = "idle"
        one.raw.update(progress="no_push", detail="푸시할 변경이 없습니다.")
        seq = len(one.items) + 1
        one.items.append(timeline_item({"type": "assistant_message", "messageId": f"{sid}-{seq}", "text": text}, seq, "parent",
                                       at=self.now().strftime("%Y-%m-%dT%H:%M:%S.000Z")))

    def pushed(self, sid, text):
        """새 답을 쓰고 Paseo 앱에서 푸시까지 끝났다. 커밋은 임시 원격에 실제로 올라간다."""
        self.finish(sid, text)
        one = self.sessions[sid]
        (self.repo / "src").mkdir(exist_ok=True)
        (self.repo / "src" / "size.txt").write_text(f"{text}\n")
        git(self.repo, "add", "src")
        git(self.repo, "commit", "-q", "-m", "size")
        git(self.repo, "push", "-q", "origin", "main")
        targets = [dict(repository=str(self.repo), remote="origin", branch="main", commit=git(self.repo, "rev-parse", "HEAD"))]
        one.raw.update(progress="pushed", pushTargets=targets, managedPush=dict(
            id=f"push_{sid}", workflowId=one.raw["id"], epoch=1, state="pushed", targets=targets))

    def catalog(self):
        """개발 기본값의 계획 모델과 시험이 고르는 모델."""
        return [dict(id=model, label=model, reasoning=[dict(id=level, label=level) for level in ("medium", "high")],
                     default_reasoning="medium") for model in ("claude-opus-5-6", "model-example")]

    def ensure_workspace_session(self, request_id, *, cwd, title, model, reasoning, prompt, message_id, images=None):
        new = request_id not in self.created
        if new:
            self.created[request_id] = self._session(None).id
        one = self.sessions[self.created[request_id]]
        return {"workspace": one.workspace, "session": one.id, "created": new}

    def ensure_tab(self, request_id, *, workspace, cwd, title, model, reasoning, prompt, message_id, images=None):
        new = request_id not in self.created
        if new:
            self.created[request_id] = self._session(workspace, main=False).id
        return {"session": self.created[request_id], "created": new}

    def send(self, session, text, *, message_id, model=None, reasoning=None, images=None):
        self.run(session)

    def flow_invoke(self, method, payload):
        if method == "workflow.models":
            model = {"claude": "claude-opus-5-6", "codex": "gpt-6.3-astra"}[payload["provider"]]
            return {"models": [{"id": model, "label": model, "thinkingOptions": [
                {"id": level, "label": level} for level in ("medium", "high")]}]}
        for one in self.sessions.values():
            if one.raw["id"] == payload.get("id"):
                self.run(one.id)
        return {"ok": True, "detail": "완료했습니다."}

    def tabs(self, workspace, *, include_archived=False):
        found = [dict(id=one.id, title="탭", state={"idle": "waiting"}.get(one.status, one.status), pending=0,
                      created_at=f"2026-01-01T00:00:{n:02d}Z")
                 for n, one in enumerate(self.sessions.values()) if one.workspace == workspace]
        return [dict(t, archived=False) for t in found] if include_archived else found

    def snapshot(self, session):
        return dict(exists=True, archived=False, status=self.sessions[session].status, model="model-example", reasoning="medium",
                    usage=None, compacting=False)

    def timeline(self, session, limit=200):
        return [dict(i) for i in self.sessions[session].items]

    def flow_state(self, session):
        return {"plugin": "running", "workflow": dict(self.sessions[session].raw)}

    def pending_questions(self, session):
        return []

    def archived_of(self, targets):
        return {t: False for t in targets}


class World:
    """헤드(default)와 개발팀장(atlas)이 있는 서버 하나. 개발실은 실제 조립으로 붙인다."""

    def __init__(self, env, tmp_path):
        self.env, self.tmp = env, tmp_path
        self.repo = tmp_path / "work" / "public"
        self.repo.mkdir(parents=True)
        git(self.repo, "init", "-q", "-b", "main")
        (self.repo / "README.md").write_text("base\n")
        git(self.repo, "add", "README.md")
        git(self.repo, "commit", "-q", "-m", "base")
        git(tmp_path, "init", "-q", "--bare", "-b", "main", "origin.git")
        git(self.repo, "remote", "add", "origin", str(tmp_path / "origin.git"))
        git(self.repo, "push", "-q", "origin", "main")
        self.paseo = Paseo(self.repo, lambda: env.clock.now())
        self.requests = itertools.count(1)

    async def open(self):
        self.project, self.head = await stage(self.env)
        self.attach()
        await self.do(self.jobs.command, self.caller, dict(command="lead_set", request_id="req_lead_1", profile=LEAD))
        return self

    def attach(self):
        """개발 작업 서비스를 (다시) 만든다. DB와 채팅은 그대로다."""
        rt_mod._attach_local_studio(self.env.runtime)
        self.service = self.env.runtime.service
        self.jobs = self.service.studio_jobs
        target = SimpleNamespace(key="public", repository="example-public-repository", visibility="public", branch="main",
                                 paths=("src",), checkout=str(self.repo))
        self.jobs.connector, self.jobs.targets, self.jobs._readiness = self.paseo, lambda: {"public": target}, lambda: READY
        self.jobs.clock = lambda: self.env.clock.now().timestamp()
        self.jobs._base_sync = lambda *_: "current"
        self.service.studio_chat.loop = asyncio.get_running_loop()
        self.caller = Caller(SERVER, frozenset({LEAD, HEAD, "mira"}), written_by="user")

    async def do(self, fn, *args, **kwargs):
        """작업 스레드에서 부른다(개발 작업 서비스와 헤드 도구는 이벤트 루프 밖에서 돈다)."""
        return await asyncio.to_thread(lambda: fn(*args, **kwargs))

    async def ask(self, text, head=None, **command):
        """사용자가 헤드에게 말하고 헤드가 도구 하나를 부른 뒤 답을 끝낸다. (사용자 글 id, 도구 결과)."""
        message, session, gate = await ask_head(self.env, head or self.head, text)
        result = await self.do(tool, session, **command)
        gate.open()
        await wait_for(lambda: self.delivery(message["id"])["state"] == "done")
        return message["id"], result

    def delivery(self, message_id):
        return rows(self.env, "SELECT * FROM deliveries WHERE message_id = ? AND head_relay IS NULL", (message_id,))[-1]

    def pair(self, head=None):
        return rows(self.env, "SELECT * FROM studio_jobs WHERE head_topic_id = ?", (head or self.head,))[0]

    def job(self, job_id):
        return rows(self.env, "SELECT * FROM studio_jobs WHERE job_id = ?", (job_id,))[0]

    async def begin(self, text="개발실에서 빌드 번호 확인해 줘", title="빌드 번호 확인"):
        """헤드가 맡기고 팀장이 발주했다. (사용자 글 id, 작업 id, Paseo 세션)."""
        message, result = await self.ask(text, action="dev_start", title=title, instruction=f"{title} 부탁합니다")
        assert result["ok"], result
        await self.env.idle()
        job_id = self.pair()["job_id"]
        await self.do(self.jobs.lead_order, job_id, title=title, target="public", brief=f"{title} 요청서")
        self.pass_time()
        return message, job_id, self.job(job_id)["session"]

    def pass_time(self, seconds=1):
        self.env.clock.advance(seconds)

    async def tick(self):
        await self.do(self.jobs.tick)
        await self.env.idle()

    async def link(self, head=None):
        return (await self.env.ok(await self.env.get(f"/topics/{head or self.head}")))["dev_link"]

    async def status(self, job_id):
        return (await self.do(self.jobs.command, self.caller, dict(command="status", job_id=job_id)))["job"]

    async def run(self, job_id, command, **extra):
        shown = await self.status(job_id)
        return await self.do(self.jobs.command, self.caller, dict(
            command=command, request_id=f"req_run_{next(self.requests)}", job_id=job_id, revision=shown["revision"], **extra))

    def told(self, job_id, text):
        """팀장 대화에 간 알림 가운데 그 답을 담은 것."""
        return rows(self.env, "SELECT * FROM messages WHERE topic_id = ? AND author_kind = 'user' AND instr(text, ?) > 0 ORDER BY seq",
                    (self.job(job_id)["topic_id"], text))

    def reported(self):
        """헤드 보고가 붙은 사용자 글 id(온 순서)와 보고 턴의 글."""
        done = reports(self.env, "done")
        assert len(done) == len(reports(self.env)), "끝나지 않은 보고가 있다"
        texts = {c["delivery_id"]: c["text"] for c in turns(self.env, HEAD)}
        return [(d["message_id"], texts[d["id"]]) for d in done]

    async def lead_busy(self, job_id):
        """사용자가 팀장에게 다른 것을 물어 팀장이 답하는 중이다. 답을 끝내는 문을 돌려준다."""
        gate = Gate()
        self.env.fake.script(LEAD, Wait(gate), Complete(text="그건 이렇습니다"))
        before = len(turns(self.env, LEAD))
        await self.env.ok(await self.env.post(f"/topics/{self.job(job_id)['topic_id']}/messages",
                                              {"text": "그런데 이건 왜 그래?", "to": [LEAD]}), 201)
        await wait_for(lambda: len(turns(self.env, LEAD)) > before)
        return gate


def world(fn):
    @async_test
    async def run(hermes_home, tmp_path, **kwargs):
        async with make_env(hermes_home) as env:
            await fn(await World(env, tmp_path).open(), **kwargs)
    run.__name__, run.__doc__ = fn.__name__, fn.__doc__
    return run


@pytest.fixture
def hermes_home(isolated_home):
    return isolated_home


@world
async def test_check_only_work_ends_is_reported_once_and_the_same_topic_starts_another(w):
    """T-E.1, T-3.2a: 맡김 → 확인만 하고 끝남 → 팀장 알림 → 팀장 답 → 헤드 보고 → 같은 대화에서 새 개발."""
    origin, job_id, session = await w.begin()
    await w.tick()
    assert (await w.link())["status"] == "boarding" and "finished" not in await w.status(job_id) and delegations(w.env) == []

    w.env.fake.script(LEAD, Complete(text="팀장이 정리한 결과: 4321"))
    w.paseo.finish(session, "빌드 번호는 4321입니다")
    for _ in range(4):
        await w.tick()
    link = await w.link()
    assert (link["job_id"], link["stage"], link["status"], link["attention"]) == (job_id, "done", "departed", None)
    assert (await w.status(job_id))["finished"] is True
    assert len(w.told(job_id, "빌드 번호는 4321입니다")) == 1
    [(message, text)] = w.reported()
    assert message == origin and text.startswith(HEAD_RELAY_MARKER) and "팀장이 정리한 결과: 4321" in text
    assert [d["state"] for d in delegations(w.env)] == ["reported"]

    later, result = await w.ask("이번엔 글자 크기를 고쳐 줘", action="dev_start", title="글자 크기", instruction="키워 주세요")
    assert result["ok"], result
    await w.env.idle()
    new = w.pair()
    assert new["job_id"] != job_id and new["head_origin"] == later
    assert w.job(job_id)["head_topic_id"] is None and (await w.link())["status"] == "boarding"
    await w.tick()
    assert len(w.reported()) == 1


@world
async def test_push_done_is_reported_to_the_head_once(w):
    """T-3.2a(푸시 완료): 푸시가 끝나면 팀장 알림 한 번, 헤드 보고 한 번이다."""
    origin, job_id, session = await w.begin(title="글자 크기")
    await w.tick()                                                          # 시작 알림은 푸시 전에 갔다
    w.env.fake.script(LEAD, Complete(text="팀장: 푸시까지 끝났어요"))
    w.paseo.pushed(session, "글자를 키웠습니다")
    for _ in range(4):
        await w.tick()
    link = await w.link()
    assert (link["stage"], link["status"]) == ("landed", "departed")
    [(message, text)] = w.reported()
    assert message == origin and "팀장: 푸시까지 끝났어요" in text and len(delegations(w.env)) == 1


@world
async def test_result_seen_while_the_lead_is_busy_stays_with_the_old_message_after_a_new_start(w):
    """T-3.2b: 팀장이 다른 글에 답하는 동안 끝난 일은, 그 사이 `dev_start`가 와도 옛 사용자 글에 보고된다."""
    origin, job_id, session = await w.begin()
    gate = await w.lead_busy(job_id)
    w.paseo.finish(session, "빌드 번호는 4321입니다")
    await w.do(w.jobs.tick)
    assert w.told(job_id, "4321") == []                                     # 답하는 중에는 보내지 않는다
    later, result = await w.ask("다른 개발도 맡겨 줘", action="dev_start", title="다른 개발", instruction="해 주세요")
    assert result["ok"], result
    second = w.pair()["job_id"]
    gate.open()
    await w.env.idle()
    for _ in range(3):
        await w.tick()
    assert len(w.told(job_id, "4321")) == 1 and w.told(second, "4321") == []
    assert [m for m, _ in w.reported()] == [origin] and later != origin


@world
async def test_result_seen_while_the_lead_is_busy_stays_with_the_old_message_after_a_new_order(w):
    """T-3.2c: 같은 상황에서 새 글의 `dev_tell`이 와도 옛 결과는 옛 글에, 새 결과는 새 글에 붙는다."""
    origin, job_id, session = await w.begin()
    gate = await w.lead_busy(job_id)
    w.paseo.finish(session, "빌드 번호는 4321입니다")
    await w.do(w.jobs.tick)
    later, result = await w.ask("버전도 봐 줘", action="dev_tell", instruction="버전도 확인해 주세요")
    assert result["ok"], result
    gate.open()
    await w.env.idle()
    await w.tick()
    assert [m for m, _ in w.reported()] == [origin]
    await w.do(w.jobs.lead_tell, job_id, "버전도 확인해 주세요", "key-1")
    w.pass_time()
    w.paseo.finish(session, "버전은 9.9.9입니다")
    for _ in range(3):
        await w.tick()
    assert [m for m, _ in w.reported()] == [origin, later]
    assert len(w.told(job_id, "4321")) == 1 and len(w.told(job_id, "9.9.9")) == 1


@world
async def test_result_not_yet_seen_stays_with_the_old_message_after_a_new_order(w):
    """T-3.2d: 서버가 보기 전에 새 글의 `dev_tell`이 와도 옛 끝남은 옛 글에 보고된다."""
    origin, job_id, session = await w.begin()
    w.paseo.finish(session, "빌드 번호는 4321입니다")
    _, result = await w.ask("버전도 봐 줘", action="dev_tell", instruction="버전도 확인해 주세요")
    assert result["ok"], result
    await w.env.idle()
    for _ in range(3):
        await w.tick()
    assert [m for m, _ in w.reported()] == [origin] and len(w.told(job_id, "4321")) == 1


@pytest.mark.parametrize("way", ["message", "flow", "tab", "app"])
@pytest.mark.parametrize("seen", [True, False])
def test_unpaired_work_reports_the_old_result_only(hermes_home, tmp_path, seen, way):
    """T-3.2g: 보내기 전에 짝이 바뀐 끝남은 원래 글에 한 번 보고되고, 그 뒤 직접 이어 한 일은 팀장에게만 알린다."""
    @world
    async def body(w):
        origin, job_id, session = await w.begin()
        gate = await w.lead_busy(job_id) if seen else None
        w.paseo.finish(session, "빌드 번호는 4321입니다")
        if seen:
            await w.do(w.jobs.tick)
        _, result = await w.ask("다른 개발도 맡겨 줘", action="dev_start", title="다른 개발", instruction="해 주세요")
        assert result["ok"], result
        if gate is not None:
            gate.open()
        await w.env.idle()
        await w.tick()
        assert [m for m, _ in w.reported()] == [origin] and len(w.told(job_id, "4321")) == 1

        w.pass_time()
        if way == "message":
            await w.run(job_id, "message", text="버전도 봐 줘", to="paseo")
        elif way == "flow":
            await w.run(job_id, "flow", action="begin_development", input=START)
        elif way == "tab":
            await w.run(job_id, "tab_create", prompt="버전도 봐 줘")
        else:
            w.paseo.run(session)
        await w.tick()
        assert "finished" not in await w.status(job_id)
        w.pass_time()
        for sid, one in list(w.paseo.sessions.items()):
            if one.workspace == w.paseo.sessions[session].workspace and sid != session:
                one.status = "idle"
        w.paseo.finish(session, "버전은 9.9.9입니다")
        for _ in range(3):
            await w.tick()
        assert (await w.status(job_id))["finished"] is True
        assert len(w.told(job_id, "9.9.9")) == 1
        assert [m for m, _ in w.reported()] == [origin] and len(delegations(w.env)) == 1

    body(hermes_home, tmp_path)


@world
async def test_work_the_user_continues_in_the_devroom_is_reported_to_the_last_head_message(w):
    """T-3.2i: 짝인 채로 사용자가 개발실에서 직접 이어 한 일은 헤드가 마지막으로 맡긴 글에 보고된다."""
    origin, job_id, session = await w.begin()
    w.paseo.finish(session, "빌드 번호는 4321입니다")
    await w.tick()
    await w.tick()
    w.pass_time()
    await w.run(job_id, "message", text="버전도 봐 줘", to="paseo")
    w.pass_time()
    w.paseo.finish(session, "버전은 9.9.9입니다")
    for _ in range(3):
        await w.tick()
    assert [m for m, _ in w.reported()] == [origin, origin] and len(w.told(job_id, "9.9.9")) == 1


@world
async def test_interrupted_cleanup_sends_nothing_twice(w):
    """T-3.1c: 알림과 위임이 저장된 뒤 기록을 지우기 전에 끊겨도, 다시 시작하면 글·위임·보고가 하나씩이다."""
    origin, job_id, session = await w.begin()
    chat, sent = w.service.studio_chat, []
    real = chat.send_ended

    def cut(*args, **kwargs):
        real(*args, **kwargs)
        sent.append(args)
        raise SystemError("서버가 꺼졌다")

    chat.send_ended = cut
    w.paseo.finish(session, "빌드 번호는 4321입니다")
    await w.tick()
    assert len(sent) == 1 and w.job(job_id)["endings"]
    w.attach()
    for _ in range(3):
        await w.tick()
    assert not w.job(job_id)["endings"]
    assert len(w.told(job_id, "4321")) == 1 and len(delegations(w.env)) == 1
    assert [m for m, _ in w.reported()] == [origin]


# -- 조회 한 번이 여는 접속 -------------------------------------------------------------------------------------------------
class Daemon:
    """가짜 데몬에 실제 연결부로 붙은 개발 작업 서비스와 끝난 작업 n개."""

    def __init__(self, tmp_path, count, *, timeout=5.0):
        repo = tmp_path / "work" / "tool"
        repo.mkdir(parents=True)
        git(repo, "init", "-q", "-b", "main")
        (repo / "README.md").write_text("base\n")
        git(repo, "add", "README.md")
        git(repo, "commit", "-q", "-m", "base")
        home = tmp_path / "paseo"
        home.mkdir(mode=0o700)
        token = "cred-" + secrets.token_hex(16)
        (home / "local-credential").write_text(token + "\n")
        (home / "local-credential").chmod(0o600)
        self.fake = FakeDaemon(token)
        self.fake.plugins = [{"id": "role-workflow", "path": "/p", "enabled": True, "status": "running"}]
        target = SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private", branch="main",
                                 paths=("src",), checkout=str(repo))
        environ = {"HEJO_PASEO_HOME": str(home), "HEJO_PASEO_ENDPOINT": f"ws://127.0.0.1:{self.fake.port}"}
        discovery = Discovery(environ, user_home=tmp_path, targets=lambda: {"tool": target}, ttl=3600.0,
                              connect=lambda h, e: PaseoConnector(h, e, timeout=timeout))
        self.jobs = build_jobs(tmp_path / "hermes_home" / "hejo_app" / "jobs.db", lambda *a: False, {}, chat=Chat([time.time()]),
                               discovery=discovery, admin=Admin())
        self.jobs.targets = lambda: {"tool": target}
        self.jobs.command(ME, dict(command="lead_set", request_id="req_lead_1", profile=DEV_LEAD))
        body = {k: v for k, v in CREATE.items() if k not in ("model", "reasoning")}
        self.ids, flows = [], []
        for n in range(count):
            job = self.jobs.command(ME, dict(body, developer=DEV_LEAD, request_id=f"req_job_{n}"))["job"]
            workspace = self.fake.add_workspace(directory=str(repo))
            agent = self.fake.add_agent(workspace=workspace)
            flows.append(raw_view(agent, repo, id=f"wf_example_{n}", progress="no_push", startChoice=CHOICE))
            self.fake.timelines[agent] = [{"seqStart": 1, "timestamp": "2026-01-01T00:00:00.000Z",
                                           "item": {"type": "assistant_message", "text": "확인했습니다"}}]
            with self.jobs._txn() as db:
                db.execute("UPDATE studio_jobs SET session=?, workspace=?, target='tool' WHERE job_id=?",
                           (agent, workspace, job["job_id"]))
            self.ids.append(job["job_id"])
        self.fake.plugin_outputs["workflow.status"] = {"settings": {}, "workflows": flows}

    def list(self):
        return self.jobs.command(ME, dict(command="list", developer=DEV_LEAD))["items"]

    def status(self):
        return self.jobs.command(ME, dict(command="status", job_id=self.ids[0]))["job"]

    def opened(self, fn):
        """fn이 여는 접속 수와 그 결과."""
        before = self.fake.tcp_connections()
        result = fn()
        return self.fake.tcp_connections() - before, result


@pytest.fixture
def daemon(tmp_path):
    made = []

    def make(count, **options):
        made.append(Daemon(tmp_path, count, **options))
        return made[-1]
    yield make
    for one in made:
        one.fake.stop()


@pytest.mark.parametrize("count", [1, 5])
def test_each_read_opens_one_connection_however_many_jobs(daemon, count):
    """T-6.1: 상태 조회·목록·감시 한 주기가 여는 접속은 작업 수와 관계없이 하나다."""
    d = daemon(count)
    opened, job = d.opened(d.status)
    assert opened == 1 and job["finished"] is True
    opened, items = d.opened(d.list)
    assert opened == 1 and [i["finished"] for i in items] == [True] * count
    assert [d.opened(d.jobs.tick)[0] for _ in range(3)] == [1, 1, 1]


def test_daemon_that_always_drops_costs_two_connections(daemon):
    """T-6.2a: 요청마다 끊겨도 목록은 접속 둘로 끝나고, 못 읽은 작업은 지금의 읽기 실패 모양이다. 다음 조회는 새로 시작한다."""
    d = daemon(5)
    kinds = ("fetch_agent_request", "fetch_workspace_request", "fetch_agents_request", "plugin.list.request",
             "fetch_agent_timeline_request", "list_provider_models_request", "plugin.rpc.invoke.request")
    d.fake.drop_response = dict.fromkeys(kinds, 1000)
    opened, items = d.opened(d.list)
    assert opened == 2 and len(items) == 5
    assert all(i["state"] == "unknown" and i["flow"] is None and "finished" not in i for i in items)
    d.fake.drop_response = {}
    opened, items = d.opened(d.list)
    assert opened == 1 and all(i["finished"] for i in items)


def test_daemon_that_never_answers_costs_two_timeouts(daemon):
    """T-6.2b: 답하지 않는 데몬에서는 시간 초과 두 번 뒤 바로 끝나고, 다음 조회는 새로 접속한다."""
    d = daemon(5, timeout=0.5)
    asked = len(d.fake.requests)
    kinds = {t: 3.0 for t in ("fetch_agent_request", "fetch_workspace_request", "fetch_agents_request", "plugin.list.request",
                              "fetch_agent_timeline_request", "plugin.rpc.invoke.request")}
    d.fake.delay = dict(kinds)
    began = time.monotonic()
    opened, items = d.opened(d.list)
    took = time.monotonic() - began
    slow = [r for r in d.fake.requests[asked:] if r["type"] in kinds]
    assert opened == 2 and len(items) == 5 and len(slow) == 2
    assert all(i["state"] == "unknown" for i in items) and took < 2.5
    d.fake.delay = {}
    opened, items = d.opened(d.list)
    assert opened == 1 and all(i["finished"] for i in items)
