"""U10 Paseo 개발 흐름 작업(runtime paseo)의 서버 판정. 가짜 연결부·실제 SQLite·임시 git 저장소로 시험한다."""

import json
import os
import sqlite3
import subprocess
import uuid
from pathlib import Path
from types import SimpleNamespace

import pytest

import test_development_lead as lead_flow
from hejo_app.errors import ApiError
from hejo_app.studio.consent import OneTimeConsent, fingerprint
from hejo_app.studio.development import Caller, JobService
from hejo_app.studio.development import flow as flows
from hejo_app.studio.development import lead as leads
from hejo_app.studio.development.jobs import FLOW_REJECTED
from hejo_app.studio.paseo import PaseoUnavailable

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"


def example(name):
    return json.loads((EXAMPLES / name).read_text())


CREATE = example("studio-jobs-post-ok.json")["request"]["body"]
STATUS_FLOW = example("studio-jobs-post-status-flow.json")["response"]
FLOW_EXAMPLE = example("studio-jobs-post-flow.json")
OPTIONS_EXAMPLE = example("studio-jobs-post-flow-options.json")
QUESTION_EXAMPLE = example("studio-jobs-post-question.json")
JOB_KEYS = set(STATUS_FLOW["job"])
TIMELINE_KEYS = set(STATUS_FLOW["timeline"][0])
DEV = Caller("server-a", frozenset({"dev"}))
OTHER = Caller("server-a", frozenset({"helper"}))
WORKFLOW = "wf_example_1"
PUSH_ID = "3f0c9a52-7a51-4d7e-9f0e-1c2b3a4d5e6f"


def git(repo, *args):
    env = dict(PATH=os.environ.get("PATH", "/usr/bin:/bin"), HOME=str(repo), GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME="Example", GIT_AUTHOR_EMAIL="user@example.com",
               GIT_COMMITTER_NAME="Example", GIT_COMMITTER_EMAIL="user@example.com")
    return subprocess.run(["git", "-C", str(repo), *args], check=True, env=env, capture_output=True,
                          text=True).stdout.strip()


def commit(repo, name, text):
    path = Path(repo) / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    git(repo, "add", name)
    git(repo, "commit", "-q", "-m", name)
    return git(repo, "rev-parse", "HEAD")


def raw_view(session, repo, **changes):
    """workflow.status의 한 항목(플러그인 원본 모양). 경로 필드를 일부러 넣는다."""
    value = dict(id=WORKFLOW, number=1, title="엑셀 분석 도구", cwd=str(repo), contract=12, mode="undecided",
                 phase="plan", status="active", progress="active", detail="첫 작업을 기다리고 있습니다.",
                 brainstorm=False, startScope=CREATE["prompt"], startWait=[], startChoice=None, selection=None,
                 followUp=None, heldApproval=None, managedPush=None, planAgentId=session, executeAgentId=None,
                 pushTargets=[], repositories=[str(repo)], verification=[], cycles=0, turns=1)
    value.update(changes)
    return value


class Native:
    """runtime paseo 작업용 가짜 연결부(브랜치 N의 PaseoConnector 인터페이스)."""

    supports_compact = True

    def __init__(self, repo):
        self.repo = repo
        self.models = [dict(id="model-example", label="Model Example",
                            reasoning=[dict(id="medium", label="Medium")], default_reasoning="medium")]
        self.sessions = {}
        self.native = []
        self.fail_native = 0
        self.sent = []
        self.status = "idle"
        self.usage = {"used": 25000, "max": 200000}
        self.plugin = "running"
        self.raw = None
        self.federation = None
        self.fail_state = False
        self.invokes = []
        self.replies = {}
        self.items = []
        self.pending = []
        self.fail_pending = False
        self.answers = []

    def catalog(self):
        return [dict(m) for m in self.models]

    def ensure_workspace_session(self, request_id, *, cwd, title, model, reasoning, prompt, message_id):
        self.native.append(dict(request_id=request_id, cwd=cwd, title=title, model=model, reasoning=reasoning,
                                prompt=prompt, message_id=message_id))
        created = request_id not in self.sessions
        self.sessions.setdefault(request_id, "ses_example_1" if not self.sessions else f"ses_{len(self.sessions)}")
        if self.fail_native:
            self.fail_native -= 1
            raise ConnectionError("lost")
        if created and self.raw is None:
            self.raw = raw_view(self.sessions[request_id], self.repo)
        session = self.sessions[request_id]
        return {"workspace": "ws_" + session, "session": session, "created": created}

    def ensure_session(self, *args, **kwargs):
        raise AssertionError("paseo 작업은 격리 세션을 만들지 않는다")

    def workflow(self, session):
        raise AssertionError("paseo 작업은 flow_state를 쓴다")

    def send(self, session, text, *, message_id, model=None, reasoning=None):
        self.sent.append((session, text, message_id))

    def interrupt(self, session):
        pass

    def compact(self, session, *, message_id):
        pass

    def tabs(self, workspace, *, include_archived=False):
        if include_archived:
            return [dict(id=workspace.removeprefix("ws_"), state="waiting", pending=len(self.pending))]
        return None

    def snapshot(self, session):
        return dict(exists=True, status=self.status, model="model-example", reasoning="medium", usage=self.usage,
                    compacting=False)

    def timeline(self, session, limit=200):
        return [dict(item) for item in self.items]

    def flow_state(self, session):
        if self.fail_state:
            raise PaseoUnavailable("down", code="timeout")
        state = {"plugin": self.plugin, "workflow": json.loads(json.dumps(self.raw))
                 if self.plugin == "running" and self.raw is not None else None}
        if self.federation is not None:
            state["federation"] = self.federation
        return state

    def flow_invoke(self, method, payload):
        self.invokes.append((method, json.loads(json.dumps(payload))))
        reply = self.replies.get(method, {"ok": True, "detail": "완료했습니다."})
        if isinstance(reply, Exception):
            raise reply
        return reply(payload) if callable(reply) else reply

    def pending_questions(self, session):
        if self.fail_pending:
            raise TimeoutError("down")
        return json.loads(json.dumps(self.pending))

    def answer_question(self, session, question_id, *, answers, action_id):
        self.answers.append((session, question_id, answers, action_id))
        self.pending = [q for q in self.pending if q["id"] != question_id]

    def calls(self, method):
        return [payload for name, payload in self.invokes if name == method]


class Forbidden:
    def __init__(self, name):
        self.name = name

    def __call__(self, *args, **kwargs):
        raise AssertionError(f"{self.name} must not be called")


@pytest.fixture
def env(tmp_path):
    repo = tmp_path / "work" / "tool"
    repo.mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    base = commit(repo, "README.md", "base\n")
    state = SimpleNamespace(repo=repo, base=base, store=OneTimeConsent(), clock=[1000.0], pushes=[], conflicts=[])
    state.targets = {"tool": SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private",
                                             branch="main", paths=("src",), checkout=str(repo))}
    state.connector = Native(repo)

    def pusher(request):
        state.pushes.append(request)
        return {"state": "pushed", "commit": request["commit"]}

    def consent(profile, operation, body):
        return state.store.consume(fingerprint(profile, operation, body))

    def make(path=None, **changes):
        options = dict(connector=state.connector, targets=lambda: dict(state.targets),
                       inspect=lambda *a, **k: list(state.conflicts), consent=consent, pusher=pusher,
                       guest_tool=Forbidden("guest_tool"), clock=lambda: state.clock[0])
        options.update(changes)
        return JobService(path or tmp_path / "hermes_home" / "hejo.db", **options)

    state.make = make
    state.service = make()
    return state


def denied(status, fn, *args, **kwargs):
    with pytest.raises(ApiError) as exc:
        fn(*args, **kwargs)
    assert exc.value.status == status, exc.value.code
    return exc.value


def create(env, **changes):
    return env.service.command(DEV, dict(CREATE, **changes))["job"]


def status(env, job):
    return env.service.command(DEV, dict(command="status", job_id=job["job_id"]))


def run(env, job, command, request_id, **extra):
    return env.service.command(DEV, dict(command=command, request_id=request_id, job_id=job["job_id"],
                                         revision=job["revision"], **extra))


def flow(env, job, request_id, action, value):
    return run(env, job, "flow", request_id, action=action, input=value)


START = FLOW_EXAMPLE["request"]["body"]["input"]


# ---- 생성·표시 ----

def test_create_opens_native_session_once_without_guest_tool(env):
    env.connector.fail_native = 1
    denied(503, create, env)
    job = create(env)
    assert set(job) == JOB_KEYS and job["runtime"] == "paseo" and job["session"] == "ses_example_1"
    assert job["scope"] == STATUS_FLOW["job"]["scope"] and job["access"] == "approve"
    first, second = env.connector.native
    assert first == second                                            # 같은 요청은 같은 값·같은 메시지 ID로만 다시 부른다
    assert first["cwd"] == str(env.repo) and first["prompt"] == CREATE["prompt"] and first["title"] == CREATE["title"]
    assert first["message_id"].startswith("hejo-") and first["model"] == CREATE.get("model")
    assert env.connector.sent == []                                   # 첫 요청은 세션 생성과 함께 보낸다
    assert create(env)["job_id"] == job["job_id"] and len(env.connector.native) == 2
    reopened = env.make().command(DEV, dict(CREATE))["job"]
    assert reopened["job_id"] == job["job_id"] and len(env.connector.native) == 2


def test_status_matches_example_shape(env):
    job = create(env)
    env.connector.items = [
        dict(seq=1, kind="user_message", actor="user", summary=CREATE["prompt"], call_id=None, status=None,
             text=CREATE["prompt"], at="2026-01-01T00:00:00Z", origin="hejo"),   # 연결부가 id 접두로 판별한 값
        dict(seq=2, kind="tool_call", actor="parent", summary="Read", call_id="call_example_1", status="completed",
             text=None, at="2026-01-01T00:00:01.500Z"),                # 소수 초는 초 단위로 맞춘다
        dict(seq=3, kind="assistant_message", actor="parent", summary="어떤 방식으로 진행할지 골라 주세요.",
             call_id=None, status=None, text="어떤 방식으로 진행할지 골라 주세요.", at="2026-01-01T09:00:02+09:00"),
        dict(seq=4, kind="plugin", actor="parent", summary="", call_id=None, status=None, text=None,
             plugin_id="role-workflow", plugin_kind="mode-picker", plugin_item_id="card_example_1",
             data={"workflowId": WORKFLOW}, at="2026-01-01T00:00:03Z"),
    ]
    result = status(env, job)
    shown = result["job"]
    assert set(shown) == JOB_KEYS
    for key in ("runtime", "flow", "flow_note", "questions", "workflow", "scope", "usage", "models", "session"):
        assert shown[key] == STATUS_FLOW["job"][key], key
    assert shown["capabilities"] == ["status", "message", "cancel", "compact", "complete", "prepare_push", "flow",
                                     "flow_options", "archive", "tab_create", "delete"]
    assert shown["archived"] is False and shown["tabs"] == STATUS_FLOW["job"]["tabs"]
    assert all(set(item) == TIMELINE_KEYS for item in result["timeline"])
    # 예시와 순번만 다르다(원본의 두 배).
    assert [dict(i, seq=None) for i in result["timeline"]] == [dict(i, seq=None) for i in STATUS_FLOW["timeline"]]
    assert [i["seq"] for i in result["timeline"]] == [2, 4, 6, 8]
    assert WORKFLOW not in json.dumps(result["timeline"]) and str(env.repo) not in json.dumps(result)


def test_timeline_origin_values_and_fallback():
    """origin: user_message만 hejo·workflow·paseo, 다른 항목(상태 블록 report 카드 포함)은 null. 연결부 값이 없으면
    본문 머리말로만 판별한다."""
    items = [
        dict(seq=1, kind="user_message", actor="user", summary="a", text="요청", origin="hejo"),
        dict(seq=2, kind="user_message", actor="user", summary="b", text="작업 ID: wf\n이번 지시"),
        dict(seq=3, kind="user_message", actor="user", summary="c", text="직접 지시"),
        dict(seq=4, kind="user_message", actor="user", summary="d", text="x", origin="bogus"),
        dict(seq=5, kind="assistant_message", actor="parent", summary="e", origin="paseo",
             text='끝<paseo-workflow>{"status":"done"}</paseo-workflow>'),
        dict(seq=6, kind="plugin", actor="parent", plugin_kind="mode-picker", plugin_id="role-workflow", data={}),
    ]
    shown = flows.timeline(items, 200)
    assert [(i["kind"], i["origin"]) for i in shown] == [
        ("user_message", "hejo"), ("user_message", "workflow"), ("user_message", "paseo"), ("user_message", "paseo"),
        ("assistant_message", None), ("card", None), ("card", None)]


def test_flow_note_and_connector_failures(env):
    job = create(env)
    env.connector.plugin = "missing"
    shown = status(env, job)["job"]
    assert shown["flow"] is None and shown["workflow"] is None
    assert shown["flow_note"] == "이 서버의 Paseo에는 개발 흐름 플러그인이 없어 일반 채팅으로 진행해요"
    assert "flow" not in shown["capabilities"] and "flow_options" not in shown["capabilities"]
    env.connector.plugin = "running"
    env.connector.raw = raw_view("ses_other", env.repo, id="")       # 이 세션이 흐름에 등록되지 않음
    shown = status(env, job)["job"]
    assert shown["flow"] is None and shown["flow_note"] is None
    env.connector.raw = raw_view(job["session"], env.repo)
    env.connector.fail_state = True
    env.connector.fail_pending = True
    shown = status(env, job)["job"]
    assert shown["flow"] is None and shown["flow_note"] is None and shown["questions"] == []
    assert shown["state"] == "waiting"


def test_flow_view_mapping_drops_paths(env):
    job = create(env)
    repo = str(env.repo)
    env.connector.federation = {"available": False, "reason": "no devices"}
    env.connector.raw = raw_view(
        job["session"], env.repo, mode="general", phase="execute", status="needs_input", brainstorm=True,
        detail=f"보고서 {repo}/report.md 를 확인하세요.\n둘째 줄",
        startWait=["검증 모델을 고르세요"],
        startChoice=dict(version=12, method="cross", build="single",
                         model=dict(provider="codex", model="model-x", thinking="high"),
                         review=dict(provider="claude", model="model-y", thinking=""), placement="worktree",
                         scope="범위", requestId="req_x"),
        selection=dict(stage="ready", provider="codex", model="model-x", thinking="high", pending=None,
                       answered=[], explicitRead=False, error=""),
        reviewSelection=dict(stage="model", provider="claude", model="", thinking=None, pending=None, answered=[],
                             explicitRead=False, error="", enabled=True),
        planReview=dict(stage="reviewing", round=2, maxRounds=20, hash="a" * 64,
                        verdict=dict(planHash="a" * 64, verdict="BLOCKED", findings=[]), path=f"{repo}/review.md",
                        outcome=None, error=""),
        followUp=dict(generation=3, stage="saved", round=1, maxRounds=5, hash="b" * 64, path=f"{repo}/f.md",
                      reason="검토 대기", action="approve", step=2, steps=["저장", "검증"], waiting=True,
                      skippable=True),
        heldApproval=dict(id=7, decisionHash="c" * 64, summary="계획 요약", handoff=f"{repo}/handoff.md"),
        managedPush=dict(id=PUSH_ID, workflowId=WORKFLOW, epoch=1, state="prepared", createdAt="x", updatedAt="x",
                         approvedAt=None, targets=[], error=""))
    shown = status(env, job)["job"]["flow"]
    assert shown == {
        "workflow_id": WORKFLOW, "contract": 12, "mode": "general", "method": "cross", "phase": "execute",
        "status": "needs_input", "progress": "active", "detail": "보고서 … 를 확인하세요.", "brainstorm": True,
        "federation_available": False,
        "start": {"scope": CREATE["prompt"], "wait": ["검증 모델을 고르세요"],
                  "choice": {"method": "cross", "build": "single",
                             "model": {"provider": "codex", "model": "model-x", "thinking": "high"},
                             "review": {"provider": "claude", "model": "model-y", "thinking": ""},
                             "placement": "worktree"}},
        "selection": {"stage": "ready", "provider": "codex", "model": "model-x", "thinking": "high", "error": ""},
        "held": {"id": 7, "summary": "계획 요약"},
        "plan_review": {"stage": "reviewing", "round": 2, "max_rounds": 20, "verdict": "BLOCKED", "outcome": None,
                        "error": ""},
        "review_selection": {"stage": "model", "provider": "claude", "model": "", "thinking": None, "enabled": True,
                             "error": ""},
        "follow_up": {"generation": 3, "stage": "saved", "round": 1, "max_rounds": 5, "hash": "b" * 64,
                      "reason": "검토 대기", "action": "approve", "step": 2, "steps": ["저장", "검증"],
                      "waiting": True, "skippable": True, "renewable": False, "blocked_verdict": False},
        "push_state": "prepared",
    }
    assert repo not in json.dumps(shown) and "/" not in json.dumps(shown)
    env.connector.federation = None
    assert status(env, job)["job"]["flow"]["federation_available"] is True


def test_questions_and_capabilities(env):
    job = create(env)
    env.connector.pending = [
        dict(id="perm_example_1", kind="question", title="질문", questions=[
            dict(question="어느 시트를 분석할까요?", header="시트", multi_select=False,
                 options=[dict(label="첫 시트", description="기본"), dict(label="모든 시트")])],
            actions=[dict(id="deny", label="거절", behavior="deny")]),
        dict(id="perm_2", kind="weird", title="도구", questions=[dict(question="무시")],
             actions=[dict(id="allow", label="허용", behavior="allow"), dict(id="x", behavior="maybe")]),
        dict(kind="tool"),
    ]
    shown = status(env, job)["job"]
    assert shown["capabilities"][-5:] == ["flow", "flow_options", "question", "archive", "tab_create"]
    assert shown["questions"] == [
        dict(id="perm_example_1", kind="question", title="질문", questions=[
            dict(question="어느 시트를 분석할까요?", header="시트", multi_select=False,
                 options=[dict(label="첫 시트", description="기본"), dict(label="모든 시트", description="")])],
            actions=[dict(id="deny", label="거절", behavior="deny")]),
        dict(id="perm_2", kind="other", title="도구", questions=[],
             actions=[dict(id="allow", label="허용", behavior="allow")]),
    ]


# ---- 타임라인 ----

def test_timeline_cards_and_report_blocks(env):
    job = create(env)
    repo = str(env.repo)
    block = json.dumps({"status": "result", "summary": "구현 완료", "next": "", "handoff": f"{repo}/h.md",
                        "checks": ["pytest 통과", 3]}, ensure_ascii=False)
    plugin = dict(kind="plugin", actor="parent", summary="", call_id=None, status=None, text=None,
                  plugin_id="role-workflow")
    env.connector.items = [
        dict(seq=1, kind="assistant_message", actor="parent", summary="요약",
             text=f"작업을 마쳤어요.\n<paseo-workflow>{block}</paseo-workflow>"),
        dict(seq=2, kind="assistant_message", actor="parent", summary="깨진 블록",
             text="그대로 <paseo-workflow>{not json</paseo-workflow>"),
        dict(plugin, seq=3, plugin_kind="general-agent", plugin_item_id="g1",
             data={"choice": {"provider": "claude", "model": "m", "thinking": ""}, "message": "일반 진행",
                   "workflowId": WORKFLOW}),
        dict(plugin, seq=3, plugin_kind="placement-picker", plugin_item_id="p1",
             data={"workflowId": WORKFLOW, "number": 4, "title": "작업"}),
        dict(plugin, seq=2, plugin_kind="follow-up-wait", plugin_item_id="f1",
             data={"workflowId": WORKFLOW, "generation": 1, "stage": "saved", "hash": "h"}),
        dict(plugin, seq=5, plugin_kind="push-approval", plugin_item_id="",
             data={"workflowId": WORKFLOW, "key": "k"}),
        dict(plugin, seq=6, plugin_kind="new-kind", plugin_item_id="n1", data={"workflowId": WORKFLOW}),
        dict(plugin, seq=7, plugin_id="other-plugin", plugin_kind="mode-picker", plugin_item_id="o1", data={}),
        dict(seq=8, kind="reasoning", actor="child", summary="생각", text="가" * 25000),
        dict(seq="x", kind="tool_call"),
    ]
    timeline = status(env, job)["timeline"]
    seqs = [i["seq"] for i in timeline]
    assert seqs == sorted(set(seqs)) and all(type(s) is int for s in seqs)
    assert seqs == [2, 3, 4, 6, 7, 8, 10, 12, 14, 16]
    report, card = timeline[0], timeline[1]
    assert report["text"] == "작업을 마쳤어요." and report["summary"] == "작업을 마쳤어요." and report["card"] is None
    assert card["kind"] == "card" and card["text"] is None and card["summary"] == "report"
    assert card["card"] == {"kind": "report", "id": "report_3",
                            "data": {"status": "result", "summary": "구현 완료", "next": "", "checks": ["pytest 통과"]}}
    assert timeline[2]["text"].endswith("</paseo-workflow>") and timeline[2]["card"] is None
    cards = [i["card"] for i in timeline[3:9]]
    assert cards == [
        {"kind": "general-agent", "id": "g1",
         "data": {"choice": {"provider": "claude", "model": "m", "thinking": ""}, "message": "일반 진행"}},
        {"kind": "placement-picker", "id": "p1", "data": {"number": 4, "title": "작업"}},
        {"kind": "follow-up-wait", "id": "f1", "data": {"generation": 1, "stage": "saved", "hash": "h"}},
        {"kind": "push-approval", "id": "card_10", "data": {}},
        {"kind": "unknown", "id": "n1", "data": {"plugin_kind": "new-kind"}},
        {"kind": "unknown", "id": "o1", "data": {"plugin_kind": "mode-picker"}},
    ]
    assert timeline[-1]["kind"] == "reasoning" and len(timeline[-1]["text"]) == 20000
    dumped = json.dumps(timeline, ensure_ascii=False)
    assert WORKFLOW not in dumped and repo not in dumped and "handoff" not in dumped


# ---- flow 명령 ----

def test_begin_development_fills_server_fields_once(env):
    job = create(env)
    env.connector.replies["workflow.begin-development"] = {"ok": True,
                                                         "detail": "현재 대화에서 단독개발을 시작했습니다."}
    body = dict(FLOW_EXAMPLE["request"]["body"], job_id=job["job_id"], revision=job["revision"])
    result = env.service.command(DEV, body)
    assert result["result"] == FLOW_EXAMPLE["response"]["result"]
    assert set(result) == set(FLOW_EXAMPLE["response"]) and result["job"]["revision"] == job["revision"] + 1
    [payload] = env.connector.calls("workflow.begin-development")
    assert payload == {"id": WORKFLOW, "choice": dict(START, version=12, requestId=body["request_id"])}
    again = env.service.command(DEV, body)                           # 같은 요청은 같은 결과, 다시 보내지 않는다
    assert again["result"] == result["result"] and len(env.connector.invokes) == 1
    assert env.make().command(DEV, body)["result"] == result["result"] and len(env.connector.invokes) == 1
    denied(409, env.service.command, DEV, dict(body, input=dict(START, scope="다른 범위")))
    denied(409, flow, env, job, "req_new", "select_mode", {"mode": "brainstorm"})   # 오래된 revision


def test_flow_rejections(env):
    job = create(env)
    bad = [("select_mode", {"mode": "general"}), ("select_mode", {"mode": "brainstorm", "id": "wf_x"}),
           ("begin_development", dict(START, requestId="r")), ("begin_development", dict(START, version=12)),
           ("begin_development", {k: v for k, v in START.items() if k != "scope"}),
           ("begin_development", dict(START, method="team")),
           ("begin_development", dict(START, model={"provider": "other", "model": "m"})),
           ("control", {"action": "push"}), ("control", {"action": "pause", "approved": True}),
           ("push_execute", {}), ("answer_coordination", {}), ("follow_up", {"action": "approve", "id": "x"}),
           ("select_executor", "not-object"), ("follow_up", {"action": "x" * (33 * 1024)})]
    for number, (action, value) in enumerate(bad):
        denied(422, flow, env, job, f"bad_{number}", action, value)
    for extra in ({"workflow_id": WORKFLOW}, {"session": "s"}):
        denied(422, env.service.command, DEV, dict(command="flow", request_id="x1", job_id=job["job_id"],
                                                   revision=job["revision"], action="control",
                                                   input={"action": "pause"}, **extra))
    assert env.connector.invokes == []
    # 흐름이 없으면 409이고 기록하지 않는다(같은 request_id로 나중에 다시 보낼 수 있다).
    env.connector.plugin = "missing"
    denied(409, flow, env, job, "c1", "control", {"action": "pause"})
    env.connector.plugin = "running"
    result = flow(env, job, "c1", "control", {"action": "pause", "message": ""})
    assert result["result"]["ok"] is True and env.connector.calls("workflow.control") == [
        {"id": WORKFLOW, "action": "pause", "message": ""}]
    denied(403, env.service.command, OTHER, dict(command="flow", request_id="c2", job_id=job["job_id"],
                                                 revision=result["job"]["revision"], action="control",
                                                 input={"action": "resume"}))


def test_flow_plugin_rejection_and_unavailable(env):
    job = create(env)
    env.connector.replies["workflow.select-placement"] = PaseoUnavailable(f"bad {env.repo}", code="rejected")
    result = flow(env, job, "p1", "select_placement", {"placement": "wait"})
    assert result["result"] == {"ok": False, "detail": FLOW_REJECTED}
    assert result["job"]["revision"] == job["revision"] + 1
    assert flow(env, job, "p1", "select_placement", {"placement": "wait"})["result"] == result["result"]
    assert len(env.connector.invokes) == 1
    current = result["job"]
    env.connector.replies["workflow.select-executor"] = PaseoUnavailable("down", code="timeout")
    value = {"provider": "codex", "model": "model-x", "thinking": "high"}
    error = denied(503, flow, env, current, "e1", "select_executor", value)
    assert error.code == "studio_unavailable"
    env.connector.replies["workflow.select-executor"] = {"ok": False, "detail": f"모델 없음 {env.repo}/x\n자세히"}
    retried = flow(env, current, "e1", "select_executor", value)    # 끝나지 않은 요청은 다시 보낸다
    assert retried["result"] == {"ok": False, "detail": "모델 없음 …"}
    assert env.connector.calls("workflow.select-executor") == [dict(value, id=WORKFLOW)] * 2
    env.connector.replies["workflow.cancel-implementation-reservation"] = "not an object"
    odd = flow(env, retried["job"], "x1", "cancel_reservation", {})
    assert odd["result"] == {"ok": False, "detail": FLOW_REJECTED}


def test_timeline_utc_year_boundaries():
    rows = flows.timeline([
        {"kind": "user_message", "seq": 1, "at": "0001-01-01T00:00:00+01:00"},
        {"kind": "assistant_message", "seq": 2, "at": "9999-12-31T23:59:59.999999Z"},
        {"kind": "assistant_message", "seq": 3, "at": "2026-01-01T01:00:00.123+09:00"},
    ], 100)
    assert [item["at"] for item in rows] == [None, "9999-12-31T23:59:59Z", "2025-12-31T16:00:00Z"]


def test_flow_options_ignore_malformed_lists():
    assert flows.models({"models": 1, "error": "오류"}) == {"models": [], "error": "오류"}
    assert flows.review_options({"providers": True}) == {"providers": []}
    providers = flows.review_options({"providers": [
        {"provider": "claude", "models": 1},
        {"provider": "codex", "models": [{"id": "m", "thinkingOptions": 1, "reason": "설명"}]},
    ]})["providers"]
    assert providers[0]["models"] == []
    assert providers[1]["models"] == [
        {"id": "m", "label": "m", "is_default": False, "thinking": [], "reason": "설명"}]


def test_flow_options(env):
    job = create(env)
    env.connector.replies["workflow.models"] = {
        "models": [{"id": "model-example", "label": "Model Example", "isDefault": True,
                    "thinkingOptions": [{"id": "medium", "label": "medium", "isDefault": True}]},
                   {"label": "버림"}], "error": None}
    body = dict(OPTIONS_EXAMPLE["request"]["body"], job_id=job["job_id"])
    assert env.service.command(DEV, body) == OPTIONS_EXAMPLE["response"]
    assert env.connector.calls("workflow.models") == [{"provider": "claude"}]
    env.connector.replies["workflow.review-options"] = {"providers": [
        {"provider": "claude", "mode": "plan", "reason": None,
         "models": [{"id": "m1", "label": "M1", "isDefault": True, "reason": None}]},
        {"provider": "codex", "mode": "auto", "reason": "꺼진 제품입니다.", "models": []},
        {"provider": "other", "mode": "x", "models": []}]}
    options = env.service.command(DEV, dict(command="flow_options", job_id=job["job_id"], what="review_options"))
    assert options == {"options": {"providers": [
        {"provider": "claude", "mode": "plan", "reason": None,
         "models": [{"id": "m1", "label": "M1", "is_default": True, "thinking": [], "reason": None}]},
        {"provider": "codex", "mode": "auto", "reason": "꺼진 제품입니다.", "models": []}]}}
    assert env.connector.calls("workflow.review-options") == [{"id": WORKFLOW}]
    for bad in (dict(what="other"), dict(what="review_options", provider="claude"), dict(what="models", provider="x"),
                dict(what="models", request_id="r")):
        denied(422, env.service.command, DEV, dict(command="flow_options", job_id=job["job_id"], **bad))
    denied(403, env.service.command, OTHER, dict(body))
    env.connector.replies["workflow.models"] = PaseoUnavailable("x", code="rejected")
    denied(503, env.service.command, DEV, dict(body))
    env.connector.plugin = "missing"
    denied(409, env.service.command, DEV, dict(body))


# ---- 응답 요청 ----

def test_question_answers_and_actions(env):
    job = create(env)
    env.connector.pending = [
        dict(id="perm_example_1", kind="question", title="질문", questions=[
            dict(question="어느 시트를 분석할까요?", header="시트", multi_select=False,
                 options=[dict(label="첫 시트")])], actions=[dict(id="deny", label="거절", behavior="deny")]),
        dict(id="perm_tool", kind="tool", title="도구 허용", questions=[],
             actions=[dict(id="allow_once", label="허용", behavior="allow")])]
    body = dict(QUESTION_EXAMPLE["request"]["body"], job_id=job["job_id"], revision=job["revision"])
    for bad in (dict(answers={"없는 질문": "첫 시트"}), dict(answers={"어느 시트를 분석할까요?": 1}), dict(answers={}),
                dict(answers=body["answers"], action_id="deny"), dict(action_id="nope")):
        changed = {k: v for k, v in body.items() if k not in ("answers",)}
        denied(422, env.service.command, DEV, dict(changed, **bad))
    denied(422, env.service.command, DEV, {k: v for k, v in body.items() if k != "answers"})
    denied(422, run, env, job, "question", "q_tool", question_id="perm_tool", answers=body["answers"])
    denied(409, run, env, job, "question", "q_none", question_id="perm_missing", action_id="deny")
    assert env.connector.answers == []
    answered = env.service.command(DEV, body)
    assert set(answered) == {"job"} and answered["job"]["revision"] == job["revision"] + 1
    assert env.connector.answers == [("ses_example_1", "perm_example_1", body["answers"], None)]
    assert env.service.command(DEV, body)["job"]["revision"] == job["revision"] + 1   # 같은 요청은 한 번
    assert len(env.connector.answers) == 1
    shown = answered["job"]
    assert [q["id"] for q in shown["questions"]] == ["perm_tool"]
    allowed = run(env, shown, "question", "q2", question_id="perm_tool", action_id="allow_once")
    assert env.connector.answers[-1] == ("ses_example_1", "perm_tool", None, "allow_once")
    assert allowed["job"]["questions"] == [] and "question" not in allowed["job"]["capabilities"]
    denied(409, run, env, allowed["job"], "question", "q3", question_id="perm_tool", action_id="allow_once")


# ---- runtime별 명령 ----

def test_runtime_command_matrix(env):
    job = create(env)
    for command, extra in (("access", dict(access="auto")), ("approve_scope", dict(proposal_sha256="0" * 64))):
        denied(409, run, env, job, command, f"{command}_1", **extra)
    denied(409, env.service.command, DEV, dict(command="seed", job_id=job["job_id"], generation="gen_x"))
    denied(409, env.service.command, DEV, dict(command="caller", job_id=job["job_id"], generation="gen_x",
                                               session=job["session"], tool_use_id="t1"))
    denied(409, env.service.command, DEV, dict(command="apply", request_id="a1", job_id=job["job_id"],
                                               generation="gen_x",
                                               files=[dict(path="src/a.py", sha256="0" * 64, content="x")]))
    message = run(env, job, "message", "m1", text="계속", access="auto")["job"]
    assert message["access"] == "approve" and message["scope"]["state"] == "none"
    assert env.connector.sent == [("ses_example_1", "계속", env.connector.sent[0][2])]
    # 이전 격리 실행 작업은 흐름 명령을 받지 않는다.
    env.connector.ensure_session = lambda request_id, **kw: {"session": "ses_isolated", "created": True}
    env.service = env.make(guest_tool=lambda job: {"command": "guest-helper", "args": [], "env": {}})
    env.service.new_runtime = "isolated"
    old = create(env, request_id="req_isolated")
    assert old["runtime"] == "isolated" and "flow" not in old["capabilities"]
    denied(409, flow, env, old, "f1", "control", {"action": "pause"})
    denied(409, env.service.command, DEV, dict(command="flow_options", job_id=old["job_id"], what="models"))
    denied(409, run, env, old, "question", "q1", question_id="perm_1", action_id="allow")
    done = run(env, message, "complete", "c1")["job"]
    assert "flow" not in done["capabilities"] and done["flow"] is None
    denied(409, flow, env, done, "f2", "control", {"action": "pause"})


def test_migration_marks_old_develop_rows_isolated(env, tmp_path):
    path = tmp_path / "old" / "hejo.db"
    path.parent.mkdir()
    old = """CREATE TABLE studio_jobs (server_id TEXT NOT NULL, job_id TEXT NOT NULL, request_id TEXT NOT NULL,
        digest TEXT NOT NULL, revision INTEGER NOT NULL, developer TEXT NOT NULL, beneficiary TEXT NOT NULL,
        target TEXT NOT NULL, title TEXT NOT NULL, preview TEXT NOT NULL, model TEXT, reasoning TEXT,
        state TEXT NOT NULL, completed INTEGER NOT NULL DEFAULT 0, session TEXT, started INTEGER NOT NULL DEFAULT 0,
        base TEXT, paths TEXT NOT NULL, conflict TEXT, approval TEXT, consumed TEXT NOT NULL DEFAULT '[]',
        last_push TEXT, push_state TEXT, commands TEXT NOT NULL DEFAULT '{}', updated_at TEXT NOT NULL,
        mode TEXT NOT NULL DEFAULT 'develop', topic_id TEXT, notice TEXT, access TEXT NOT NULL DEFAULT 'approve',
        scope TEXT, applies TEXT NOT NULL DEFAULT '{}',
        PRIMARY KEY (server_id, job_id), UNIQUE (server_id, request_id))"""
    with sqlite3.connect(path) as db:
        db.execute(old)
        for job_id, mode in (("job_dev", "develop"), ("job_chat", "chat")):
            db.execute("""INSERT INTO studio_jobs (server_id, job_id, request_id, digest, revision, developer,
                beneficiary, target, title, preview, state, paths, updated_at, mode)
                VALUES ('server-a',?,?,'d',0,'dev','helper','tool','이전','이전','completed','[]',
                '2026-01-01T00:00:00Z',?)""", (job_id, "req_" + job_id, mode))
    for _ in range(2):
        env.make(path)
    with sqlite3.connect(path) as db:
        rows = dict(db.execute("SELECT job_id, runtime FROM studio_jobs").fetchall())
    assert rows == {"job_dev": "isolated", "job_chat": None}
    service = env.make(path)
    created = service.command(DEV, dict(CREATE))["job"]
    assert created["runtime"] == "paseo"
    with sqlite3.connect(path) as db:
        assert db.execute("SELECT runtime FROM studio_jobs WHERE job_id=?", (created["job_id"],)).fetchone() == \
            ("paseo",)


def test_readiness_does_not_need_isolation_helper(env):
    ready = {"state": "ready", "message": "개발 준비가 됐어요.", "guide_url": None}
    env.service = env.make(readiness=lambda: ready)
    job = create(env)
    assert job["mode"] == "develop" and job["runtime"] == "paseo"


# ---- 푸시 ----

def managed(env, commit, *, state="prepared", epoch=1, targets=None):
    return {"id": PUSH_ID, "workflowId": WORKFLOW, "epoch": epoch, "state": state, "createdAt": "t",
            "updatedAt": "t", "approvedAt": None, "error": "",
            "targets": targets if targets is not None else [
                {"repository": str(env.repo), "remote": "origin", "branch": "main", "commit": commit,
                 "remoteUrl": "https://example.com/tools.git", "exitCode": None, "verified": None,
                 "alreadyIncluded": False}]}


def prepare(env, job, request_id="prep_1", **options):
    head = commit(env.repo, "src/tool.py", "print('ok')\n" + request_id)
    prepared = managed(env, head, **options)

    def reply(payload):
        env.connector.raw["managedPush"] = prepared
        return prepared

    env.connector.replies["workflow.push-prepare"] = reply
    return env.service.command(DEV, dict(command="prepare_push", request_id=request_id, job_id=job["job_id"],
                                         revision=job["revision"]))


def push_body(result, request_id="push_1"):
    job, push = result["job"], result["push"]
    return dict(request_id=request_id, job_id=job["job_id"], revision=job["revision"],
                **{k: push[k] for k in ("approval_id", "target", "remote", "branch", "commit", "base",
                                        "checks_sha256")})


def approve(env, body):
    return env.store.approve("dev", "push", body)


def executed(env, state="pushed"):
    def reply(payload):
        current = dict(env.connector.raw["managedPush"], state=state)
        env.connector.raw["managedPush"] = current
        return current
    return reply


def test_flow_push_executes_plugin_once(env):
    job = create(env)
    result = prepare(env, job)
    push = result["push"]
    assert env.connector.calls("workflow.push-prepare") == [{"id": WORKFLOW}]
    assert push["commit"] == git(env.repo, "rev-parse", "HEAD") and push["base"] == env.base
    assert push["files"] == ["src/tool.py"] and push["conflicts"] == [] and push["remote"] == "origin"
    assert all(c["passed"] for c in push["checks"]) and str(env.repo) not in json.dumps(result)
    body = push_body(result)
    denied(403, env.service.push, DEV, body)                         # 동의 없음: 실행 0
    assert env.connector.calls("workflow.push-execute") == []
    approve(env, body)
    env.connector.replies["workflow.push-execute"] = executed(env)
    done = env.service.push(DEV, body)
    assert done["push"] == {"state": "pushed", "commit": push["commit"]}
    assert done["job"]["state"] == "completed" and done["job"]["capabilities"] == ["status", "reopen", "archive", "delete"]
    [call] = env.connector.calls("workflow.push-execute")
    # 플러그인은 requestId로 승인에 묶인 푸시 기록 id만 받는다(0.21.1 실측).
    assert call == {"id": WORKFLOW, "approved": True, "requestId": PUSH_ID}
    assert env.pushes == []
    approve(env, body)
    denied(409, env.service.push, DEV, body)                         # 소비된 승인은 다시 실행하지 않는다
    assert len(env.connector.calls("workflow.push-execute")) == 1


@pytest.mark.parametrize("targets, code", [
    ("two", "multiple_targets"), ("other_repo", "outside_target"), ("other_branch", "outside_target"),
    ("other_remote", "outside_target"), ("none", "multiple_targets")])
def test_flow_push_target_must_be_this_checkout(env, tmp_path, targets, code):
    job = create(env)
    head = git(env.repo, "rev-parse", "HEAD")
    one = {"repository": str(env.repo), "remote": "origin", "branch": "main", "commit": head, "remoteUrl": "u"}
    other = tmp_path / "other"
    other.mkdir()
    shapes = {"two": [one, dict(one, repository=str(other))], "other_repo": [dict(one, repository=str(other))],
              "other_branch": [dict(one, branch="dev")], "other_remote": [dict(one, remote="mirror")], "none": []}
    result = prepare(env, job, targets=shapes[targets])
    assert code in result["push"]["conflicts"] and result["job"]["conflict"] is not None
    assert str(other) not in json.dumps(result)
    body = push_body(result)
    approve(env, body)
    denied(409, env.service.push, DEV, body)
    assert env.connector.calls("workflow.push-execute") == [] and env.pushes == []


def test_flow_push_requires_same_prepared_push(env):
    job = create(env)
    result = prepare(env, job)
    body = push_body(result)
    approve(env, body)
    env.connector.raw["managedPush"] = dict(env.connector.raw["managedPush"], epoch=2)
    denied(409, env.service.push, DEV, body)
    env.connector.raw["managedPush"] = dict(env.connector.raw["managedPush"], epoch=1, state="running")
    denied(409, env.service.push, DEV, body)
    env.connector.fail_state = True
    denied(503, env.service.push, DEV, body)
    env.connector.fail_state = False
    env.connector.raw["managedPush"] = dict(env.connector.raw["managedPush"], state="prepared")
    env.connector.replies["workflow.push-execute"] = executed(env)
    assert env.service.push(DEV, body)["push"]["state"] == "pushed"  # 거절된 시도는 동의를 쓰지 않았다
    assert len(env.connector.calls("workflow.push-execute")) == 1


def test_flow_prepare_rejected_by_plugin(env):
    job = create(env)
    env.connector.replies["workflow.push-prepare"] = PaseoUnavailable("no targets", code="rejected")
    denied(409, env.service.command, DEV, dict(command="prepare_push", request_id="p1", job_id=job["job_id"],
                                               revision=job["revision"]))
    env.connector.replies["workflow.push-prepare"] = {"id": "x"}
    denied(503, env.service.command, DEV, dict(command="prepare_push", request_id="p2", job_id=job["job_id"],
                                               revision=job["revision"]))


@pytest.mark.parametrize("reply, outcome", [("pushed", "pushed"), ("failed", "not_pushed"),
                                            ("prepared", "not_pushed"), ("checking", "unknown"),
                                            ("other_push", "unknown"), ("raise", "unknown")])
def test_flow_push_unknown_then_recheck(env, reply, outcome):
    job = create(env)
    result = prepare(env, job)
    body = push_body(result)
    approve(env, body)
    env.connector.replies["workflow.push-execute"] = PaseoUnavailable("lost", code="timeout")
    lost = env.service.push(DEV, body)
    assert lost["push"]["state"] == "unknown" and lost["job"]["capabilities"] == ["status", "recheck"]
    assert "flow" not in lost["job"]["capabilities"]
    denied(409, flow, env, lost["job"], "f1", "control", {"action": "pause"})
    current = env.connector.raw["managedPush"]
    if reply == "raise":
        env.connector.replies["workflow.push-recheck"] = TimeoutError("down")
    elif reply == "other_push":
        env.connector.replies["workflow.push-recheck"] = dict(current, id=str(uuid.uuid4()), state="pushed")
    else:
        env.connector.replies["workflow.push-recheck"] = dict(current, state=reply)
    checked = env.make().command(DEV, dict(command="recheck", job_id=job["job_id"]))
    assert checked["push"] == {"state": outcome, "commit": result["push"]["commit"]}
    first = env.connector.calls("workflow.push-recheck")
    assert len(first) == 1 and first[0] == {"id": WORKFLOW, "requestId": PUSH_ID}
    if outcome == "pushed":
        assert checked["job"]["state"] == "completed"
    elif outcome == "not_pushed":
        assert "prepare_push" in checked["job"]["capabilities"]
    else:
        assert checked["job"]["capabilities"] == ["status", "recheck"]
        env.service.command(DEV, dict(command="recheck", job_id=job["job_id"]))
        second = env.connector.calls("workflow.push-recheck")
        assert len(second) == 2 and all(c == {"id": WORKFLOW, "requestId": PUSH_ID} for c in second)
    approve(env, body)
    denied(409, env.service.push, DEV, body)
    assert len(env.connector.calls("workflow.push-execute")) == 1 and env.pushes == []


EXTERNAL_PUSH = "8d0f6b1e-0000-4000-8000-00000000e001"


def stored(env, job):
    db = sqlite3.connect(env.service.db_path)
    try:
        row = db.execute("SELECT state, completed, approval, push_state, last_push, revision FROM studio_jobs "
                         "WHERE job_id=?", (job["job_id"],)).fetchone()
    finally:
        db.close()
    return dict(zip(("state", "completed", "approval", "push_state", "last_push", "revision"), row))


def test_external_push_completes_job_once_without_running_push(env):
    """U13: Paseo 앱에서 푸시(HEJO가 실행하지 않은 managedPush가 pushed)하면 status에서 한 번 completed로 반영한다."""
    job = create(env)
    result = prepare(env, job)                                        # 열려 있던 HEJO 푸시 준비(승인)
    body = push_body(result)
    approve(env, body)
    head = result["push"]["commit"]
    env.connector.raw["managedPush"] = dict(managed(env, head, state="pushed"), id=EXTERNAL_PUSH)
    before = stored(env, job)
    assert before["approval"] is not None and before["state"] == "active"
    shown = status(env, job)["job"]
    assert shown["state"] == "completed" and shown["completed"] is True
    assert shown["capabilities"] == ["status", "reopen", "archive", "delete"]
    assert shown["revision"] == before["revision"] + 1
    after = stored(env, job)
    assert after["approval"] is None and after["push_state"] == "pushed" and after["completed"] == 1
    last = json.loads(after["last_push"])
    assert last == {"managed": {"workflow_id": WORKFLOW, "id": EXTERNAL_PUSH, "epoch": 1}, "commit": head,
                    "external": True}
    assert str(env.repo) not in after["last_push"]                    # 경로 값은 남기지 않는다
    # 한 번만: 다시 조회해도 revision이 그대로다. 푸시 실행·재확인·동의 소비는 없다.
    assert status(env, job)["job"]["revision"] == shown["revision"]
    listed = env.service.command(DEV, dict(command="list", developer="dev"))["items"]
    assert [i["revision"] for i in listed] == [shown["revision"]]
    assert env.connector.calls("workflow.push-execute") == [] and env.connector.calls("workflow.push-recheck") == []
    assert env.pushes == []
    assert env.store.consume(fingerprint("dev", "push", body)) is True   # 사용자 동의는 그대로 남아 있다
    denied(409, env.service.push, DEV, body)                          # 폐기된 준비로는 실행하지 않는다
    # 다시 열어도 같은 바깥 푸시를 두 번 반영하지 않는다.
    reopened = run(env, shown, "reopen", "r1")["job"]
    assert reopened["state"] != "completed"
    assert status(env, job)["job"]["revision"] == reopened["revision"]


def test_external_push_reflected_from_list(env):
    job = create(env)
    head = git(env.repo, "rev-parse", "HEAD")
    env.connector.raw["managedPush"] = dict(managed(env, head, state="pushed"), id=EXTERNAL_PUSH)
    [item] = env.service.command(DEV, dict(command="list", developer="dev"))["items"]
    assert item["state"] == "completed" and item["revision"] == job["revision"] + 1
    assert env.connector.invokes == []


@pytest.mark.parametrize("shape", ["prepared", "running", "failed", "unknown", "no_id", "missing_plugin", "down"])
def test_external_push_needs_pushed_state(env, shape):
    job = create(env)
    head = git(env.repo, "rev-parse", "HEAD")
    if shape == "no_id":
        env.connector.raw["managedPush"] = {k: v for k, v in managed(env, head, state="pushed").items() if k != "id"}
    elif shape == "missing_plugin":
        env.connector.raw["managedPush"] = managed(env, head, state="pushed")
        env.connector.plugin = "missing"
    elif shape == "down":
        env.connector.raw["managedPush"] = managed(env, head, state="pushed")
        env.connector.fail_state = True
    else:
        env.connector.raw["managedPush"] = managed(env, head, state=shape)
    shown = status(env, job)["job"]
    assert shown["state"] != "completed" and shown["revision"] == job["revision"]


class Counting(Native):
    """flow_state를 세션마다 센다. broken 세션은 읽기에 실패한다."""

    def __init__(self, repo):
        super().__init__(repo)
        self.reads = []
        self.broken = set()

    def flow_state(self, session):
        self.reads.append(session)
        if session in self.broken:
            raise TimeoutError("down")
        return super().flow_state(session)


def test_tick_reflects_external_push_of_develop_jobs_once_with_cap(env):
    """U13: 런타임 주기도 lead 아닌 paseo 작업의 바깥 푸시를 반영한다. 주기마다 오래 안 본 것부터 최대 3개, 한 번만."""
    env.connector = Counting(env.repo)
    service = env.service = env.make()                                # 대화 연결이 없어도 반영은 돈다
    jobs = []
    for i in range(5):
        env.clock[0] += 1                                              # updated_at 순서를 정한다
        jobs.append(create(env, request_id=f"req_tick_{i}"))
    sessions = [stored_session(env, job) for job in jobs]
    assert len(set(sessions)) == 5
    env.connector.reads = []                                           # 생성 응답의 표시 읽기는 세지 않는다
    assert service.tick() == 0
    assert env.connector.reads == sessions[:3]                         # 한 번도 안 본 것은 updated_at 순
    env.connector.reads = []
    service.tick()
    assert env.connector.reads == sessions[3:] + sessions[:1]          # 그다음은 가장 오래 안 본 것부터
    env.connector.reads = []
    status(env, jobs[2])                                               # 조회도 '본 것'이다
    env.connector.reads = []
    service.tick()
    assert env.connector.reads == [sessions[1], sessions[3], sessions[4]]
    # 바깥 푸시: 한 주기에 셋, 다음 주기에 나머지. 반영된 작업은 더 읽지 않는다.
    head = git(env.repo, "rev-parse", "HEAD")
    env.connector.raw["managedPush"] = dict(managed(env, head, state="pushed"), id=EXTERNAL_PUSH)
    service.tick()
    assert sum(stored(env, job)["state"] == "completed" for job in jobs) == 3
    service.tick()
    assert all(stored(env, job)["state"] == "completed" and stored(env, job)["revision"] == job["revision"] + 1
               for job in jobs)
    env.connector.reads = []
    service.tick()
    assert env.connector.reads == []
    assert all(stored(env, job)["revision"] == job["revision"] + 1 for job in jobs)   # 한 번만 반영
    assert env.connector.invokes == [] and env.pushes == []


def test_tick_absorb_skips_locked_job_and_swallows_errors(env):
    env.connector = Counting(env.repo)
    service = env.service = env.make()
    first, second = create(env, request_id="req_lock_1"), create(env, request_id="req_lock_2")
    env.connector.broken.add(stored_session(env, first))               # 한 작업의 읽기 실패는 다른 작업을 막지 않는다
    head = git(env.repo, "rev-parse", "HEAD")
    env.connector.raw["managedPush"] = dict(managed(env, head, state="pushed"), id=EXTERNAL_PUSH)
    with service._lock("job", DEV.server_id, second["job_id"]):         # 명령이 작업을 쥐고 있다
        assert service.tick() == 0                                     # 잠금을 기다리지 않고 끝난다
        assert stored(env, second)["state"] != "completed" and stored(env, first)["state"] != "completed"
    assert service._locks == {}                                        # 쓰는 쪽이 없으면 잠금 표에 남지 않는다
    service.tick()
    assert stored(env, second)["state"] == "completed" and stored(env, second)["revision"] == second["revision"] + 1
    assert stored(env, first)["state"] != "completed"
    env.connector.broken.clear()
    service.tick()
    assert stored(env, first)["state"] == "completed"


@pytest.fixture
def leading(env):
    """발주한 팀장 작업 하나. 다음 주기에 알릴 사건이 둘(질문, 보고) 있다."""
    env.chat, env.admin = lead_flow.Chat(env.clock), lead_flow.Admin()
    env.reopen = lambda: env.make(chat=env.chat, admin=env.admin)       # 같은 DB로 다시 시작한 서비스
    env.service = env.reopen()
    lead_flow.designate(env)
    env.job = lead_flow.create(env)
    lead_flow.order(env, env.job)
    env.connector.pending = [dict(id="q1", kind="question", title="형식", actions=[], questions=[
        dict(question="출력 형식은?", options=[dict(label="표")])])]
    env.connector.items = [dict(seq=5, kind="assistant_message", actor="parent", summary="", at=None,
                                text='<paseo-workflow>{"status":"done","summary":"구현 끝"}</paseo-workflow>')]
    return env


def relay_titles(env, topic="topic_1"):
    return [text.split("\n")[0].removeprefix(leads.RELAY_PREFIX).strip() for text in lead_flow.relays(env, topic)]


def recorded(env):
    """보낸 것으로 적힌 사건 수."""
    db = sqlite3.connect(env.service.db_path)
    try:
        [value] = db.execute("SELECT relays FROM studio_jobs WHERE job_id=?", (env.job["job_id"],)).fetchone()
    finally:
        db.close()
    return len(json.loads(value or "{}"))


def cancel_lead(env):
    job = lead_flow.status(env, env.job)["job"]
    assert lead_flow.run(env, job, "cancel", "req_cancel")["job"]["state"] == "cancelled"


def cancel_before_send(env, monkeypatch, after):
    """사건을 모은 뒤, 알림 after개를 보내고 다음 알림의 전송 잠금을 잡기 직전에 사용자가 취소한다."""
    armed, remember, busy = [], env.service._remember, env.chat.busy

    def remembered(job, notes):
        remember(job, notes)
        armed.append(True)

    def checked(topic_id):
        if armed and len(relay_titles(env)) == after:
            armed.clear()
            monkeypatch.undo()
            cancel_lead(env)
        return busy(topic_id)

    monkeypatch.setattr(env.service, "_remember", remembered)
    monkeypatch.setattr(env.chat, "busy", checked)


@pytest.mark.parametrize("after", [0, 1])
def test_tick_sends_nothing_once_the_job_is_cancelled(leading, monkeypatch, after):
    """모아 둔 알림은 전송 직전에 취소됐으면 보내지 않는다. 다음 주기와 재시작 뒤에도 나가지 않고 다른 작업의 알림을 막지 않는다."""
    env = leading
    cancel_before_send(env, monkeypatch, after)
    assert env.service.tick() == after
    assert stored(env, env.job)["state"] == "cancelled"
    expected = ["Paseo가 질문했어요", "새 보고가 왔어요"][:after]
    assert relay_titles(env) == expected
    assert recorded(env) == after                                      # 보낸 것만 보낸 것으로 남는다
    assert env.service.tick() == 0 and env.reopen().tick() == 0
    assert relay_titles(env) == expected
    other = lead_flow.create(env, request_id="req_other")
    lead_flow.order(env, other)
    assert env.service.tick() == 2 and env.service.tick() == 0
    assert relay_titles(env, other["topic_id"]) == ["Paseo가 질문했어요", "새 보고가 왔어요"]
    assert relay_titles(env) == expected


@pytest.mark.parametrize("saved", [False, True])
@pytest.mark.parametrize("cancelled", [False, True])
def test_tick_retries_a_failed_relay_unless_cancelled(leading, monkeypatch, saved, cancelled):
    """전달에 실패한 알림은 다음 주기에 같은 글 id로 다시 보내 하나씩만 남는다(저장되고 응답만 잃은 때도). 그사이 취소했으면 다시 보내지 않는다."""
    env, send = leading, leading.chat.send

    def failing(topic_id, developer, text, client_message_id):
        if saved:
            send(topic_id, developer, text, client_message_id)
        raise TimeoutError("lost")

    with monkeypatch.context() as patch:
        patch.setattr(env.chat, "send", failing)
        assert env.service.tick() == 0
    assert recorded(env) == 0
    first = ["Paseo가 질문했어요"] if saved else []
    assert relay_titles(env) == first
    if cancelled:
        cancel_lead(env)
        assert env.service.tick() == 0 and env.reopen().tick() == 0
        assert relay_titles(env) == first
        return
    assert env.service.tick() == 2 and env.service.tick() == 0 and env.reopen().tick() == 0
    assert relay_titles(env) == ["Paseo가 질문했어요", "새 보고가 왔어요"]


def test_timeline_seq_stable_when_child_rows_leave_window(env):
    """하위 에이전트 행이 조회 창에서 빠져도 같은 원본 항목의 seq는 조회마다 같다(작업별 순번표)."""
    job = create(env)
    parent = lambda seq, text: dict(seq=seq, kind="assistant_message", actor="parent", summary=text, text=text)
    kid = lambda seq, second: dict(seq=seq, kind="tool_call", actor="child", summary="Read", call_id=f"c{seq}",
                                   status="completed", at="2026-01-01T00:00:%02dZ" % second)
    env.connector.items = [parent(1, "가"), kid(5, 1), kid(6, 2), parent(2, "나"), parent(3, "다")]
    first = {i["text"]: i["seq"] for i in status(env, job)["timeline"] if i["text"]}
    assert first["가"] == 2                                            # 이전과 같은 규칙으로 시작한다(원본 seq의 두 배)
    env.connector.items = [parent(2, "나"), parent(3, "다"), parent(4, "라")]
    again = status(env, job)["timeline"]
    seqs = {i["text"]: i["seq"] for i in again if i["text"]}
    assert seqs["나"] == first["나"] and seqs["다"] == first["다"]
    assert seqs["라"] > seqs["다"] and [i["seq"] for i in again] == sorted({i["seq"] for i in again})
    assert flows.timeline_keyed([kid(5, 1), kid(5, 2), kid(5, 2)], 100)[1][0] == "c5@2026-01-01T00:00:02Z"
    assert flows.timeline_keyed([kid(5, 1), kid(5, 2), kid(5, 2)], 100)[2][0] == "c5@2026-01-01T00:00:02Z#2"


def _locked_write(env):
    """다른 저장소(같은 DB 파일의 일반 채팅 Store 등)의 쓰기. 쓰기 잠금을 기다리지 않는다."""
    db = sqlite3.connect(env.service.db_path, timeout=0.05)
    try:
        db.execute("CREATE TABLE IF NOT EXISTS other_store (v INTEGER)")
        db.execute("INSERT INTO other_store VALUES (1)")
        db.commit()
        return True
    except sqlite3.OperationalError:
        return False
    finally:
        db.close()


def test_external_reads_happen_outside_write_transaction(env):
    """생성의 모델 목록, 푸시 준비·실행의 세션·흐름·git 검사 동안 다른 저장소가 같은 DB에 쓸 수 있다."""
    seen = []
    real_catalog, real_snapshot, real_state = env.connector.catalog, env.connector.snapshot, env.connector.flow_state
    env.connector.catalog = lambda: (seen.append(("catalog", _locked_write(env))), real_catalog())[1]
    job = create(env)
    result = prepare(env, job)
    env.connector.snapshot = lambda s: (seen.append(("snapshot", _locked_write(env))), real_snapshot(s))[1]
    env.connector.flow_state = lambda s: (seen.append(("flow", _locked_write(env))), real_state(s))[1]
    inspected = env.service.inspect
    env.service.inspect = lambda *a, **k: (seen.append(("inspect", _locked_write(env))), inspected(*a, **k))[1]
    body = push_body(result)
    approve(env, body)
    env.connector.replies["workflow.push-execute"] = executed(env)
    assert env.service.push(DEV, body)["push"]["state"] == "pushed"
    assert {name for name, _ in seen} >= {"catalog", "snapshot", "flow", "inspect"}
    assert all(ok for _, ok in seen), seen


@pytest.mark.parametrize("value", [["job"], {"x": 1}, 7])
def test_non_string_job_id_is_422_before_lock(env, value):
    job = create(env)
    for command in ("message", "prepare_push", "recheck", "cancel"):
        body = dict(command=command, request_id="req_bad", job_id=value, revision=job["revision"], text="x")
        if command in ("prepare_push", "recheck"):
            body.pop("text")
        denied(422, env.service.command, DEV, body)
    denied(404, env.service.command, DEV, dict(command="cancel", request_id="r", job_id="job_missing", revision=0))
    assert env.service._locks == {}                                    # 없는 작업의 잠금도 남지 않는다


def test_external_push_to_other_target_is_not_reflected(env, tmp_path):
    job = create(env)
    head = git(env.repo, "rev-parse", "HEAD")
    other = tmp_path / "other"
    other.mkdir()
    shapes = [[dict(repository=str(other), remote="origin", branch="main", commit=head)],
              [dict(repository=str(env.repo), remote="origin", branch="dev", commit=head)],
              [dict(repository=str(env.repo), remote="origin", branch="main", commit=head)] * 2]
    for targets in shapes:
        env.connector.raw["managedPush"] = dict(managed(env, head, state="pushed", targets=targets), id=EXTERNAL_PUSH)
        assert status(env, job)["job"]["state"] != "completed"
        env.service.tick()
        assert stored(env, job)["state"] != "completed"


def stored_session(env, job):
    db = sqlite3.connect(env.service.db_path)
    try:
        return db.execute("SELECT session FROM studio_jobs WHERE job_id=?", (job["job_id"],)).fetchone()[0]
    finally:
        db.close()


def test_own_unknown_push_stays_on_recheck_path(env):
    """HEJO가 실행해 결과가 불명인 같은 푸시(id)는 바깥 푸시로 반영하지 않고 recheck로만 확인한다."""
    job = create(env)
    result = prepare(env, job)
    body = push_body(result)
    approve(env, body)
    env.connector.replies["workflow.push-execute"] = PaseoUnavailable("lost", code="timeout")
    lost = env.service.push(DEV, body)
    env.connector.raw["managedPush"] = dict(env.connector.raw["managedPush"], state="pushed")
    shown = status(env, job)["job"]
    assert shown["capabilities"] == ["status", "recheck"] and shown["revision"] == lost["job"]["revision"]
    assert env.connector.calls("workflow.push-recheck") == []


def test_paseo_job_without_flow_uses_local_git_push(env):
    job = create(env)
    env.connector.plugin = "missing"
    commit(env.repo, "src/tool.py", "print('local')\n")
    result = env.service.command(DEV, dict(command="prepare_push", request_id="p1", job_id=job["job_id"],
                                           revision=job["revision"]))
    assert result["push"]["conflicts"] == [] and env.connector.invokes == []
    body = push_body(result)
    approve(env, body)
    assert env.service.push(DEV, body)["push"]["state"] == "pushed"
    assert len(env.pushes) == 1 and env.connector.invokes == []


# ---- 순수 함수 ----

def test_safe_text_removes_paths():
    assert flows.safe("열기 /srv/work/a.py 와 ~/x/y 그리고 src/a.py") == "열기 … 와 … 그리고 src/a.py"
    assert flows.line("첫 줄\n둘째 줄") == "첫 줄"
    assert flows.report("본문") == ("본문", None)
    assert flows.report("<paseo-workflow>[1]</paseo-workflow>") == ("<paseo-workflow>[1]</paseo-workflow>", None)


def test_timeline_redacts_checkout_path(env):
    """세션 메시지에 적힌 작업 사본 경로(적힌 그대로·실제 경로)는 응답에서 논리 대상으로 바뀐다(실측에서 푸시대상 줄로 발견)."""
    job = create(env)
    repo = str(env.repo)
    real = os.path.realpath(repo)
    line = f'푸시대상: [{{"repository":"{repo}","remote":"origin"}}] 또 {real}/src/tool.py'
    env.connector.items = [dict(seq=1, kind="assistant_message", actor="parent", summary=line, call_id=None, status=None,
                                text=line)]
    out = json.dumps(status(env, job), ensure_ascii=False)
    assert repo not in out and real not in out and "[tool]/src/tool.py" in out
