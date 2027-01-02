"""U10 Paseo 개발 흐름 작업(runtime paseo)의 서버 판정. 가짜 연결부·실제 SQLite·임시 git 저장소로 시험한다."""

import json
import os
import sqlite3
import subprocess
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

import pytest

import test_development_lead as lead_flow
from harness import DeviceKey
from hejo_app.errors import ApiError
from hejo_app.studio import conflicts, device_check
from hejo_app.studio.consent import fingerprint
from hejo_app.studio.development import Caller, JobService, remote
from hejo_app.studio.development import flow as flows
from hejo_app.studio.development import lead as leads
from hejo_app.studio.development.jobs import FLOW_REJECTED
from hejo_app.studio.device_consent import DeviceConsent
from hejo_app.studio.paseo import PaseoUnavailable
from test_development_lead import CHOICE, PUSH_ID, landed, managed, origin, push_plugin, reported, send_commit

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"


def example(name):
    return json.loads((EXAMPLES / name).read_text())


CREATE = example("studio-jobs-post-ok.json")["request"]["body"]
STATUS_FLOW = example("studio-jobs-post-status-flow.json")["response"]
FLOW_EXAMPLE = example("studio-jobs-post-flow.json")
OPTIONS_EXAMPLE = example("studio-jobs-post-flow-options.json")
QUESTION_EXAMPLE = example("studio-jobs-post-question.json")
JOB_KEYS = set(STATUS_FLOW["job"]) - {"execution", "usage_gauge"}  # Native 대역에는 해당 실행·잔여 근거가 없다.
TIMELINE_KEYS = set(STATUS_FLOW["timeline"][0])
DEV = Caller("server-a", frozenset({"dev"}))
OTHER = Caller("server-a", frozenset({"helper"}))
WORKFLOW = "wf_example_1"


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
        self.session_reports = {}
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
        raw = self.session_reports.get(session, self.raw)
        state = {"plugin": self.plugin, "workflow": json.loads(json.dumps(raw))
                 if self.plugin == "running" and raw is not None else None}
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


class Mac:
    """등록된 시험용 맥 한 대와 진짜 서명 확인."""

    def __init__(self, folder, clock):
        self.key = DeviceKey(folder)
        self.devices = {self.key.id: self.key.key}
        self.consent = DeviceConsent(clock=lambda: clock[0],
                                     registry=lambda: device_check.Registry(dict(self.devices), False))

    def sign(self, record):
        """앱처럼 화면의 승인 기록으로 지문을 내고 서명한 요청 본문."""
        digest = fingerprint(record["developer"], "push", {"approval": record, "message_id": None})
        return {"approval_id": record["approval_id"], "consent": self.key.proof(self.consent.issue(), digest)}


@pytest.fixture
def env(tmp_path):
    repo = tmp_path / "work" / "tool"
    repo.mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    base = commit(repo, "README.md", "base\n")
    state = SimpleNamespace(repo=repo, base=base, bare=origin(repo), clock=[1000.0], pushes=[])
    state.mac = Mac(tmp_path, state.clock)
    state.targets = {"tool": SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private",
                                             branch="main", paths=("src",), checkout=str(repo))}
    state.connector = Native(repo)
    state.connector.replies = push_plugin(lambda _: state.connector.raw)

    def pusher(request):
        state.pushes.append(request)
        send_commit(dict(request, repository=request["checkout"]))
        return {"state": "pushed", "commit": request["commit"]}

    def make(path=None, **changes):
        options = dict(connector=state.connector, targets=lambda: dict(state.targets), inspect=conflicts.inspect,
                       consent=state.mac.consent, pusher=pusher, guest_tool=Forbidden("guest_tool"),
                       clock=lambda: state.clock[0])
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

LANDED = ["status", "reopen", "archive", "delete"]
STALE = example("studio-approvals-post-stale.json")["response"]["error"]


def built(env, text="print('ok')\n"):
    """개발 세션이 커밋을 남기고 그 커밋을 푸시 대상으로 보고했다."""
    head = commit(env.repo, "src/tool.py", text)
    env.connector.raw.update(startChoice=CHOICE, phase="execute", progress="active", managedPush=None,
                             pushTargets=reported(env.repo, head))
    return head


def reported_in_session(env, job, head):
    """별개 작업도 같은 커밋을 보고할 때 그 작업의 계획 세션에 귀속한다."""
    session = job["session"]
    env.connector.session_reports[session] = raw_view(session, env.repo, id=f"wf_{session}", phase="execute",
                                                   startChoice=CHOICE, pushTargets=reported(env.repo, head))


def review(env, job, request_id="prep_1"):
    return run(env, job, "prepare_push", request_id)


def approve(env, record):
    return env.service.approve(DEV, env.mac.sign(record))


def shown_push(env):
    """푸시 검토까지 연 작업: (작업, 올릴 커밋, 승인 기록)."""
    job = create(env)
    head = built(env)
    return job, head, review(env, job)["push"]["approval"]


def executions(env):
    return len(env.connector.calls("workflow.push-execute"))


def watch(env, count=1):
    """푸시 감시가 원격을 한 번씩 읽게 한다(작업마다 60초에 한 번)."""
    for _ in range(count):
        env.clock[0] += 60
        env.service.tick()


def disconnect(env):
    """원격을 읽을 수 없게 한다. 되돌리는 함수를 준다."""
    git(env.repo, "remote", "set-url", "origin", str(env.bare) + ".missing")
    return lambda: git(env.repo, "remote", "set-url", "origin", str(env.bare))


def test_prepare_push_only_shows_what_would_be_sent(env):
    example_push = example("studio-jobs-post-prepare-push.json")["response"]["push"]
    job = create(env)
    head = built(env)
    result = review(env, job)
    push, record = result["push"], result["push"]["approval"]
    assert set(push) == set(example_push) and set(record) == set(example_push["approval"])
    assert record == dict(approval_id=record["approval_id"], kind="push", job_id=job["job_id"], developer="dev", flight=None,
                          topic_id=None, title=CREATE["title"], target="tool", remote="origin", branch="main", commit=head,
                          base=env.base, checks_sha256=push["checks_sha256"], shown_at=1000)
    assert {k: push[k] for k in ("target", "remote", "branch", "commit", "base")} == \
        {k: record[k] for k in ("target", "remote", "branch", "commit", "base")}
    assert push["files"] == ["src/tool.py"] and push["summary"] == example_push["summary"]
    assert push["checks"] == example_push["checks"] and push["conflicts"] == push["reasons"] == []
    assert push["expires_at"] == "1970-01-02T00:16:40Z"               # 보여 준 때(1000초)부터 24시간
    assert result["job"]["revision"] == job["revision"] and result["job"]["state"] == "waiting"
    assert env.connector.invokes == [] and landed(env.bare) == env.base   # Paseo의 푸시 준비도 만들지 않는다
    assert str(env.repo) not in json.dumps(result)


def test_same_content_keeps_the_approval_and_any_change_replaces_it(env):
    job, head, first = shown_push(env)
    env.clock[0] += 24 * 3600 - 1
    env.service = env.make()                                          # 다시 시작해도 같은 기록이다
    assert review(env, job, "prep_2")["push"]["approval"] == first
    env.clock[0] += 1
    expired = env.mac.sign(first)
    denied(409, env.service.approve, DEV, expired)                    # 24시간이 지났다
    second = review(env, job, "prep_3")["push"]["approval"]
    assert second["shown_at"] == first["shown_at"] + 24 * 3600 and second["commit"] == head
    told = run(env, job, "message", "m1", text="하나 더")["job"]       # 그사이 지시가 있었다(revision이 바뀜)
    denied(409, approve, env, second)
    third = review(env, told, "prep_4")["push"]["approval"]
    changed = built(env, "print('changed')\n")
    fourth = review(env, told, "prep_5")["push"]["approval"]
    assert fourth["commit"] == changed and third["commit"] == head
    denied(409, approve, env, third)
    assert len({r["approval_id"] for r in (first, second, third, fourth)}) == 4 and executions(env) == 0
    assert approve(env, fourth)["push"] == {"state": "pushed", "commit": changed}


@pytest.mark.parametrize("problem, code", [("none", "no_device"), ("many", "too_many_devices")])
def test_missing_device_is_a_reason_but_not_a_failed_check(env, problem, code):
    """서명할 기기가 없으면 이유로만 알린다. 검사와 승인 기록은 그대로다."""
    registry = device_check.Registry({}, problem == "many")
    env.service = env.make(consent=DeviceConsent(clock=lambda: env.clock[0], registry=lambda: registry))
    job = create(env)
    built(env)
    push = review(env, job)["push"]
    assert [r["code"] for r in push["reasons"]] == [code] and push["conflicts"] == [] and push["approval"] is not None


def test_approved_push_runs_the_plugin_once(env):
    job, head, record = shown_push(env)
    done = approve(env, record)
    assert done["push"] == {"state": "pushed", "commit": head} and landed(env.bare) == head
    assert done["job"]["state"] == "completed" and done["job"]["capabilities"] == LANDED
    assert done["job"]["revision"] == job["revision"] + 2             # 보내기 전 기록과 완료
    assert [name for name, _ in env.connector.invokes] == ["workflow.push-prepare", "workflow.push-execute"]
    assert env.connector.calls("workflow.push-prepare") == [{"id": WORKFLOW}]
    # 플러그인은 requestId로 승인에 묶인 푸시 기록 id만 받는다(0.21.1 실측).
    assert env.connector.calls("workflow.push-execute") == [{"id": WORKFLOW, "approved": True, "requestId": PUSH_ID}]
    assert env.pushes == [] and str(env.repo) not in json.dumps(done)
    denied(409, approve, env, record)                                 # 쓴 승인은 새 서명으로도 다시 실행하지 않는다
    assert executions(env) == 1


def test_approval_needs_the_signature_of_this_record(env, tmp_path):
    job, head, record = shown_push(env)
    signed = env.mac.sign(record)
    denied(422, env.service.approve, DEV, dict(signed, approved=True))
    denied(422, env.service.approve, DEV, dict(signed, commit=head))
    denied(422, env.service.approve, DEV, {"consent": signed["consent"]})
    denied(403, env.service.approve, OTHER, signed)                   # 다른 직원의 작업
    denied(409, env.service.approve, DEV, dict(signed, approval_id="apr_" + "0" * 32))
    denied(403, env.service.approve, DEV, {"approval_id": record["approval_id"]})
    error = denied(403, env.service.approve, DEV, Mac(tmp_path, env.clock).sign(record))   # 등록되지 않은 맥
    assert error.message == example("studio-approvals-post-unsigned.json")["response"]["error"]["message"]
    denied(403, approve, env, dict(record, commit=env.base))          # 화면에 보인 내용이 저장된 승인과 다르다
    assert stored(env, job)["approval"] is not None and env.connector.invokes == []
    assert approve(env, record)["push"] == {"state": "pushed", "commit": head}   # 거절된 서명은 승인을 쓰지 않았다


@pytest.mark.parametrize("targets, code", [
    ("two", "multiple_targets"), ("other_repo", "outside_target"), ("other_branch", "outside_target"),
    ("other_remote", "outside_target"), ("none", "multiple_targets")])
def test_flow_push_target_must_be_this_checkout(env, tmp_path, targets, code):
    job, head, record = shown_push(env)
    [one] = reported(env.repo, head)
    other = tmp_path / "other"
    other.mkdir()
    shapes = {"two": [one, dict(one, repository=str(other))], "other_repo": [dict(one, repository=str(other))],
              "other_branch": [dict(one, branch="dev")], "other_remote": [dict(one, remote="mirror")], "none": []}
    env.connector.raw["pushTargets"] = shapes[targets]
    error = denied(409, approve, env, record)
    assert [r["code"] for r in error.details["reasons"]] == [code]
    result = review(env, job, "prep_2")
    push = result["push"]
    assert push["conflicts"] == [r["code"] for r in push["reasons"]] == [code]
    assert push["commit"] is None and push["approval"] is None and push["expires_at"] is None
    assert str(other) not in json.dumps(result) and env.connector.invokes == []
    send_commit(one)                                                  # 대상이 정해지지 않았으면 올라가 있어도 완료가 아니다
    watch(env, 2)
    assert stored(env, job)["state"] == "active"


def leave_changes(env):
    (env.repo / "src/left.py").write_text("left\n")


def answers(method, reply):
    return lambda env: env.connector.replies.update({method: reply})


def prepared_as(commit_=None, state="prepared"):
    """플러그인의 준비가 승인과 다른 커밋이거나 다른 상태다."""
    def change(env):
        raw = dict(env.connector.raw, pushTargets=reported(env.repo, commit_(env) if commit_ else env.connector.raw[
            "pushTargets"][0]["commit"]))
        env.connector.replies["workflow.push-prepare"] = lambda payload: managed(raw, state)
    return change


@pytest.mark.parametrize("change, status_, codes", [
    (leave_changes, 409, ["uncommitted_changes"]),
    (disconnect, 409, ["remote_unknown"]),
    (lambda env: built(env, "print('newer')\n"), 409, None),
    (lambda env: setattr(env.connector, "fail_state", True), 503, None),
    (answers("workflow.push-prepare", PaseoUnavailable("no targets", code="rejected")), 409, None),
    (answers("workflow.push-prepare", PaseoUnavailable("down", code="timeout")), 503, None),
    (answers("workflow.push-prepare", {"id": "x"}), 503, None),
    (prepared_as(lambda env: env.base), 409, None),
    (prepared_as(state="running"), 409, None),
], ids=["changed_files", "remote_unread", "newer_commit", "flow_down", "refused", "down", "unreadable", "other_commit",
        "not_prepared"])
def test_refusal_before_sending_spends_the_approval_and_leaves_nothing(env, change, status_, codes):
    """승인을 쓴 뒤 보내기 전에 막히면 아무것도 보내지 않고 결과 불명도 아니다. 쓴 승인은 되살리지 않는다."""
    job, head, record = shown_push(env)
    change(env)
    error = denied(status_, approve, env, record)
    if status_ == 409:
        assert error.message == STALE["message"]
    assert [r["code"] for r in error.details.get("reasons", [])] == (codes or [])
    after = stored(env, job)
    assert (after["approval"], after["push_state"], after["last_push"], after["revision"]) == (None, None, None, job["revision"])
    denied(409, approve, env, record)
    assert executions(env) == 0 and landed(env.bare) == env.base


class Killed(BaseException):
    """그 자리에서 서버 프로세스가 끝났다."""


def kill(*_, **__):
    raise Killed


def stop_at(env, monkeypatch, step):
    real_update, execute = env.service._update, env.connector.replies["workflow.push-execute"]

    def update(db, job, **values):
        if values.get("push_state") == "unknown":
            kill()
        return real_update(db, job, **values)

    if step == "recheck":
        env.service.inspect = kill
    elif step == "prepare":
        env.connector.replies["workflow.push-prepare"] = kill
    elif step == "record":
        env.service._update = update
    elif step == "execute":
        env.connector.replies["workflow.push-execute"] = kill
    elif step == "sent":
        env.connector.replies["workflow.push-execute"] = lambda payload: (execute(payload), kill())
    else:
        monkeypatch.setattr(remote, "contains", kill)


@pytest.mark.parametrize("step, recorded, arrived", [
    ("recheck", False, False), ("prepare", False, False), ("record", False, False), ("execute", True, False),
    ("sent", True, True), ("judge", True, True)])
def test_a_spent_approval_never_sends_again_wherever_the_server_stops(env, monkeypatch, step, recorded, arrived):
    """승인을 쓴 뒤 어느 단계에서 끊겨도 같은 승인으로 두 번 보내지 않는다. 보냈는지 모르는 것은 감시가 원격으로 끝낸다."""
    job, head, record = shown_push(env)
    stop_at(env, monkeypatch, step)
    with pytest.raises(Killed):
        approve(env, record)
    monkeypatch.undo()
    env.connector.replies = push_plugin(lambda _: env.connector.raw)
    env.service = env.make()                                          # 다시 시작
    assert stored(env, job)["push_state"] == ("unknown" if recorded else None) and stored(env, job)["approval"] is None
    denied(409, approve, env, record)
    sent = executions(env)
    assert sent == (1 if recorded else 0)
    watch(env, 3)
    assert executions(env) == sent                                    # 감시는 확인만 하고 다시 보내지 않는다
    assert landed(env.bare) == (head if arrived else env.base)
    shown = status(env, job)["job"]
    assert (shown["state"] == "completed") is arrived
    if not arrived:
        again = review(env, shown, "prep_2")["push"]["approval"]       # 새로 승인받으면 보낸다
        assert again["approval_id"] != record["approval_id"]
        denied(409, approve, env, record)
        assert approve(env, again)["push"] == {"state": "pushed", "commit": head} and executions(env) == sent + 1


@pytest.mark.parametrize("services", [1, 2])
def test_two_approvals_at_once_send_once(env, services):
    """같은 승인의 요청 둘이 동시에 왔다(한 서비스, 또는 같은 DB를 쓰는 두 서비스)."""
    job, head, record = shown_push(env)
    pool_, gate = [env.service, env.make()][:services] * (2 // services), threading.Barrier(2, timeout=10)
    bodies = [env.mac.sign(record) for _ in range(2)]

    def send(service, body):
        gate.wait()
        try:
            return service.approve(DEV, body)["push"]["state"]
        except ApiError as error:
            return str(error.status)

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = sorted(pool.map(send, pool_, bodies))
    assert results == ["409", "pushed"] and executions(env) == 1 and landed(env.bare) == head


def test_nothing_interrupts_an_approved_push_while_it_is_rechecked(env):
    """승인을 쓴 때부터 보관·삭제·지시는 기다리지 않고 거절된다. 상태 조회는 푸시가 끝난 뒤의 값을 준다(서로 기다리지 않는다)."""
    job, head, record = shown_push(env)
    inspected, held, go = env.service.inspect, threading.Event(), threading.Event()

    def inspect(*args, **options):
        held.set()
        assert go.wait(20)
        return inspected(*args, **options)

    env.service.inspect = inspect
    with ThreadPoolExecutor(max_workers=2) as pool:
        try:
            pushed = pool.submit(approve, env, record)
            assert held.wait(20)
            [item] = env.service.command(DEV, dict(command="list", developer="dev"))["items"]
            assert item["capabilities"] == ["status"]
            for command, extra in (("archive", {}), ("delete", {}), ("message", dict(text="멈춰 줘")), ("prepare_push", {})):
                denied(409, run, env, job, command, f"req_{command}", **extra)
            asked = pool.submit(status, env, job)
        finally:
            go.set()
        assert pushed.result(30)["push"] == {"state": "pushed", "commit": head}
        assert asked.result(30)["job"]["job_id"] == job["job_id"]
    assert env.connector.sent == [] and stored(env, job)["state"] == "completed"


def test_lost_answer_is_settled_by_the_remote(env):
    """플러그인의 답을 잃어도 원격에 있으면 완료이고, 답이 성공이어도 원격에서 확인하지 못하면 결과 불명이다."""
    job, head, record = shown_push(env)
    execute = env.connector.replies["workflow.push-execute"]

    def lost(payload):
        execute(payload)
        raise PaseoUnavailable("lost", code="timeout")

    env.connector.replies["workflow.push-execute"] = lost
    assert approve(env, record)["push"] == {"state": "pushed", "commit": head}


def test_success_that_the_remote_cannot_confirm_stays_unknown_until_it_is_read(env):
    job, head, record = shown_push(env)
    execute, back = env.connector.replies["workflow.push-execute"], []

    def cut(payload):
        answer = execute(payload)
        back.append(disconnect(env))
        return answer

    env.connector.replies["workflow.push-execute"] = cut
    done = approve(env, record)
    assert done["push"] == {"state": "unknown", "commit": head} and done["job"]["capabilities"] == ["status"]
    assert done["job"]["revision"] == job["revision"] + 1 and done["job"]["state"] == "waiting"
    watch(env)
    assert stored(env, job)["push_state"] == "unknown" and env.connector.calls("workflow.push-recheck") == []
    back[0]()
    env.clock[0] += 300                                               # 읽지 못한 저장소는 5분 쉰다
    env.service.tick()
    shown = status(env, job)["job"]
    assert shown["state"] == "completed" and shown["revision"] == job["revision"] + 2 and executions(env) == 1


@pytest.mark.parametrize("reply, released", [("failed", True), ("prepared", True), ("running", False), ("checking", False),
                                             ("unknown", False), ("other_push", False), ("down", False)])
def test_unknown_push_is_released_only_when_it_surely_ended_unsent(env, reply, released):
    job, head, record = shown_push(env)
    env.connector.replies["workflow.push-execute"] = PaseoUnavailable("lost", code="timeout")
    done = approve(env, record)
    assert done["push"] == {"state": "unknown", "commit": head} and done["job"]["capabilities"] == ["status"]
    denied(409, flow, env, done["job"], "f1", "control", {"action": "pause"})
    denied(409, review, env, done["job"], "prep_2")
    current = env.connector.raw["managedPush"]
    env.connector.replies["workflow.push-recheck"] = {
        "other_push": dict(current, id=str(uuid.uuid4()), state="failed"),
        "down": TimeoutError("down")}.get(reply, dict(current, state=reply))
    env.service = env.make()
    watch(env, 2)
    checks = env.connector.calls("workflow.push-recheck")
    assert checks == [{"id": WORKFLOW, "requestId": PUSH_ID}] * (1 if released else 2)
    shown = status(env, job)["job"]
    assert ("prepare_push" in shown["capabilities"]) is released
    assert shown["revision"] == done["job"]["revision"] + (1 if released else 0)
    denied(409, approve, env, record)
    assert executions(env) == 1
    # 끝까지 모르거나 풀린 뒤에도 사용자가 서버에서 그 커밋을 직접 올리면 끝난다.
    send_commit(*env.connector.raw["pushTargets"])
    watch(env)
    assert status(env, job)["job"]["state"] == "completed" and executions(env) == 1


def stored(env, job):
    db = sqlite3.connect(env.service.db_path)
    try:
        row = db.execute("SELECT state, completed, approval, push_state, last_push, revision FROM studio_jobs "
                         "WHERE job_id=?", (job["job_id"],)).fetchone()
    finally:
        db.close()
    return dict(zip(("state", "completed", "approval", "push_state", "last_push", "revision"), row))


def by_hejo(env, record):
    assert approve(env, record)["push"]["state"] == "pushed"


def by_paseo_app(env, record):
    """Paseo 앱의 푸시 화면에서 준비하고 실행했다."""
    plugin = push_plugin(lambda _: env.connector.raw)
    push = plugin["workflow.push-prepare"]({"id": WORKFLOW})
    plugin["workflow.push-execute"]({"id": WORKFLOW, "approved": True, "requestId": push["id"]})


def by_terminal(env, record):
    send_commit(*env.connector.raw["pushTargets"])


@pytest.mark.parametrize("push, raised", [(by_hejo, 2), (by_paseo_app, 1), (by_terminal, 1)])
def test_a_landed_commit_completes_the_job_whoever_sent_it(env, push, raised):
    job, head, record = shown_push(env)
    push(env, record)
    if push is not by_hejo:
        listed = env.service.command(DEV, dict(command="list", developer="dev"))["items"]
        assert [i["state"] for i in listed] == ["waiting"] == [status(env, job)["job"]["state"]]   # 조회는 원격을 읽지 않는다
        watch(env)
    done = status(env, job)["job"]
    assert (done["state"], done["completed"], done["capabilities"]) == ("completed", True, LANDED)
    assert done["revision"] == job["revision"] + raised
    after = stored(env, job)
    assert (after["approval"], after["push_state"], after["completed"]) == (None, "pushed", 1)
    assert json.loads(after["last_push"])["commit"] == head and str(env.repo) not in after["last_push"]
    denied(409, approve, env, record)                                 # 보여 줬던 승인도 함께 사라졌다
    watch(env, 2)
    assert status(env, job)["job"]["revision"] == done["revision"]
    # 다시 열어도 같은 커밋으로 또 끝내지 않는다. 새 커밋이 올라가면 다시 끝난다.
    reopened = run(env, done, "reopen", "r1")["job"]
    watch(env, 2)
    assert status(env, job)["job"]["revision"] == reopened["revision"] and stored(env, job)["state"] == "active"
    built(env, "print('more')\n")
    send_commit(*env.connector.raw["pushTargets"])
    watch(env)
    assert stored(env, job)["state"] == "completed"
    assert executions(env) == (1 if push is by_hejo else 0) and env.pushes == []


def waits(**raw):
    """그 흐름 값을 넣고, 되돌리는 함수를 준다."""
    def change(env):
        before = {k: env.connector.raw[k] for k in raw}
        env.connector.raw.update(raw)
        return lambda: env.connector.raw.update(before)
    return change


def sets(name, value):
    def change(env):
        before = getattr(env.connector, name)
        setattr(env.connector, name, value)
        return lambda: setattr(env.connector, name, before)
    return change


def beside(**tab):
    """같은 작업 공간에 탭이 하나 더 있다."""
    def change(env):
        main = env.connector.tabs

        def tabs(workspace, *, include_archived=False):
            found = [*main(workspace, include_archived=True),
                     dict(dict(id="ses_side", title="확인", created_at="2026-01-01T00:00:01Z", state="waiting", pending=0), **tab)]
            return [t for t in found if include_archived or not t.get("archived")]

        return sets("tabs", tabs)(env)
    return change


tabs_unread = sets("tabs", lambda workspace, *, include_archived=False: None)


@pytest.mark.parametrize("change", [
    disconnect, sets("status", "running"), sets("status", "initializing"),
    sets("pending", [dict(id="q1", kind="question", title="질문", questions=[dict(question="어느 시트?")], actions=[])]),
    waits(startChoice=None, phase="plan"),
    waits(followUp=dict(lead_flow.FOLLOW, stage="scope", hash="h1")),
    sets("fail_state", True), sets("fail_pending", True), sets("plugin", "missing"),
    beside(state="running"), beside(state="queued"), beside(state="failed"), beside(state="unknown"), beside(pending=1),
    beside(state="running", archived=True), tabs_unread,
], ids=["remote_unread", "running", "starting", "question", "start", "review", "flow_down", "questions_down", "no_plugin",
        "tab_running", "tab_starting", "tab_failed", "tab_unknown", "tab_question", "archived_tab_running", "tabs_unread"])
def test_a_landed_commit_waits_until_the_work_is_at_rest(env, change):
    """원격에 있어도 읽지 못했거나 어느 탭이든 일하는 중이거나 사용자의 결정을 기다리면 완료가 아니다. 풀리면 끝난다."""
    job = create(env)
    built(env)
    send_commit(*env.connector.raw["pushTargets"])
    back = change(env)
    watch(env, 2)
    assert (stored(env, job)["state"], stored(env, job)["revision"]) == ("active", job["revision"])
    back()
    env.clock[0] += 300
    env.service.tick()
    assert stored(env, job)["state"] == "completed"


@pytest.mark.parametrize("change", [beside(state="running"), tabs_unread], ids=["tab_running", "tabs_unread"])
def test_an_approved_push_is_unsettled_until_every_tab_rests(env, change):
    """승인해 보낸 푸시도 같은 판정이다. 다시 보내지 않고, 탭이 쉬는 것을 확인하면 끝난다."""
    job, head, record = shown_push(env)
    back = change(env)
    assert approve(env, record)["push"] == {"state": "unknown", "commit": head} and landed(env.bare) == head
    watch(env, 2)
    assert (stored(env, job)["state"], stored(env, job)["push_state"]) == ("active", "unknown")
    back()
    watch(env)
    assert stored(env, job)["state"] == "completed" and executions(env) == 1


def main_failed(env, job):
    env.connector.status = "error"
    env.connector.tabs = lambda workspace, *, include_archived=False: [dict(id=job["session"], state="failed", pending=0)]


def paused(env, job):
    env.connector.status = "running"
    run(env, status(env, job)["job"], "pause", "req_pause")
    env.connector.status = "idle"


@pytest.mark.parametrize("change", [
    lambda env, job: beside()(env), lambda env, job: beside(state="closed")(env),
    lambda env, job: beside(state="failed", archived=True)(env), main_failed, paused,
], ids=["resting_tab", "closed_tab", "archived_tab", "main_failed", "paused"])
def test_tabs_put_away_and_a_stopped_session_do_not_hold_a_landed_commit(env, change):
    job = create(env)
    built(env)
    change(env, job)
    send_commit(*env.connector.raw["pushTargets"])
    watch(env)
    assert stored(env, job)["state"] == "completed"


def said_pushed(env):
    """플러그인은 올렸다고 하지만 원격에는 없다."""
    built(env)
    env.connector.raw.update(managedPush=managed(env.connector.raw, "pushed"), progress="pushed")


def other_commit_landed(env):
    head = built(env)
    other = git(env.repo, "commit-tree", "-m", "other", "-p", env.base, f"{head}^{{tree}}")
    send_commit(*reported(env.repo, other))


def nothing_new(env):
    env.connector.raw.update(startChoice=CHOICE, phase="execute", pushTargets=reported(env.repo, env.base))


def two_targets(env):
    built(env)
    send_commit(*env.connector.raw["pushTargets"])
    env.connector.raw["pushTargets"] *= 2


def merged_from_elsewhere(env):
    """기준에서 이어지지 않은 커밋이 병합으로 원격에 들어갔다."""
    tree = git(env.repo, "rev-parse", f"{env.base}^{{tree}}")
    side = git(env.repo, "commit-tree", "-m", "side", tree)
    merge = git(env.repo, "commit-tree", "-m", "merge", "-p", env.base, "-p", side, tree)
    send_commit(*reported(env.repo, merge))
    env.connector.raw.update(startChoice=CHOICE, phase="execute", pushTargets=reported(env.repo, side))


def base_is_gone(env):
    """작업 사본에 기준 커밋이 없어 이어진 커밋인지 확인할 수 없다."""
    built(env)
    send_commit(*env.connector.raw["pushTargets"])
    with sqlite3.connect(env.service.db_path) as db:
        db.execute("UPDATE studio_jobs SET base=?", ("f" * 40,))


@pytest.mark.parametrize("change", [said_pushed, other_commit_landed, nothing_new, two_targets, merged_from_elsewhere,
                                    base_is_gone])
def test_job_is_not_complete_without_its_new_commit_on_the_remote(env, change):
    job = create(env)
    change(env)
    watch(env, 3)
    assert (stored(env, job)["state"], stored(env, job)["push_state"], stored(env, job)["revision"]) == (
        "active", None, job["revision"])
    assert "pushed" not in status(env, job)["job"]


def pushed(env, job):
    """응답이 말하는 푸시 완료. 상태 조회와 목록이 같고, 아니면 키가 없다."""
    [listed] = env.service.command(DEV, dict(command="list", developer="dev"))["items"]
    found = status(env, job)["job"].get("pushed", "없음")
    assert listed.get("pushed", "없음") == found
    return found


@pytest.mark.parametrize("push", [by_hejo, by_paseo_app, by_terminal])
def test_pushed_is_said_only_after_the_server_saw_the_commit_on_the_remote(env, push):
    """누가 올렸든 원격에서 확인한 뒤에만 pushed다. 다시 연 작업은 그때 확인한 커밋에 머무는 동안만 그렇다."""
    job, _, record = shown_push(env)
    assert pushed(env, job) == "없음"
    push(env, record)
    if push is not by_hejo:
        assert pushed(env, job) == "없음"                              # 올라갔어도 아직 원격을 읽지 않았다
        watch(env)
    assert pushed(env, job) is True
    reopened = run(env, status(env, job)["job"], "reopen", "r1")["job"]
    assert reopened.get("pushed") is True and pushed(env, job) is True
    built(env, "print('more')\n")
    assert pushed(env, job) == "없음"                                  # 새 커밋은 아직 올라가지 않았다
    send_commit(*env.connector.raw["pushTargets"])
    watch(env)
    assert pushed(env, job) is True


def test_an_unconfirmed_push_is_not_pushed(env):
    job, head, record = shown_push(env)
    env.connector.replies["workflow.push-execute"] = PaseoUnavailable("lost", code="timeout")
    assert approve(env, record)["push"] == {"state": "unknown", "commit": head}
    env.connector.raw.update(managedPush=managed(env.connector.raw, "pushed"), progress="pushed")
    assert pushed(env, job) == "없음"


@pytest.mark.parametrize("change", [built, said_pushed])
def test_a_job_finished_by_hand_is_completed_but_not_pushed(env, change):
    """수동 완료는 완료일 뿐이다. 흐름이 올렸다고 해도, 전에 확인한 커밋이 있어도 푸시 완료로 보이지 않는다."""
    job = create(env)
    change(env)
    done = run(env, job, "complete", "c1")["job"]
    assert done["completed"] is True and "pushed" not in done and pushed(env, job) == "없음"
    again = run(env, done, "reopen", "r1")["job"]
    assert "pushed" not in again
    send_commit(*env.connector.raw["pushTargets"])
    watch(env)
    landed_job = run(env, status(env, job)["job"], "reopen", "r2")["job"]
    assert landed_job["pushed"] is True
    assert "pushed" not in run(env, landed_job, "complete", "c2")["job"]


def counted(monkeypatch):
    """감시가 원격을 읽은 기록: (커밋, 한도). 읽는 곳은 늘 정해진 주소 하나다."""
    reads, contains = [], remote.contains

    def counting(checkout, branch, commit_, **options):
        assert options["address"] == remote.source(checkout)
        reads.append((commit_, {k: v for k, v in options.items() if k != "address"}))
        return contains(checkout, branch, commit_, **options)

    monkeypatch.setattr(remote, "contains", counting)
    return reads


def test_watch_reads_one_remote_a_cycle_and_each_job_once_a_minute(env, monkeypatch):
    jobs = []
    for n in range(3):
        env.clock[0] += 1                                              # 처음 보는 순서는 updated_at이 정한다
        jobs.append(create(env, request_id=f"req_{n}"))
    head = built(env)
    for job in jobs[1:]:
        reported_in_session(env, job, head)
    reads = counted(monkeypatch)
    for count in (1, 2, 3, 3, 3):                                      # 한 주기에 하나, 1분 안에는 다시 읽지 않는다
        env.service.tick()
        assert reads == [(head, {"timeout": 10.0})] * count
    env.clock[0] += 59
    env.service.tick()
    assert len(reads) == 3
    send_commit(*env.connector.raw["pushTargets"])
    env.clock[0] += 1
    for done in (1, 2, 3):                                             # 오래 안 본 것부터 하나씩 끝난다
        env.service.tick()
        assert [stored(env, job)["state"] for job in jobs] == ["completed"] * done + ["active"] * (3 - done)
    env.clock[0] += 60
    env.service.tick()
    assert len(reads) == 6                                             # 끝난 작업은 더 보지 않는다
    assert env.connector.invokes == [] and env.pushes == []


def test_unreadable_remote_rests_for_the_watch_but_not_for_the_user(env, monkeypatch):
    first, second = (create(env, request_id=f"req_{n}") for n in "ab")
    head = built(env)
    back, reads = disconnect(env), counted(monkeypatch)
    env.service.tick()
    assert len(reads) == 1
    env.clock[0] += 299
    env.service.tick()
    env.service.tick()
    assert len(reads) == 1                                             # 같은 저장소의 다른 작업도 5분 쉰다
    assert review(env, first)["push"]["conflicts"] == ["remote_unknown", "shared_checkout"]
    back()
    run(env, second, "complete", "c1")
    assert review(env, first, "prep_2")["push"]["approval"]["commit"] == head
    env.clock[0] += 1
    env.service.tick()
    assert len(reads) == 2


def test_watch_does_not_wait_for_a_held_job_and_keeps_others_going(env):
    held, free = create(env, request_id="req_held"), create(env, request_id="req_free")
    head = built(env)
    reported_in_session(env, free, head)
    send_commit(*env.connector.raw["pushTargets"])
    with env.service._lock("job", DEV.server_id, held["job_id"]):       # 명령이 작업을 쥐고 있다
        env.service.tick()
        env.service.tick()
        assert stored(env, held)["state"] == "active" and stored(env, free)["state"] == "completed"
    assert env.service._locks == {}                                    # 쓰는 쪽이 없으면 잠금 표에 남지 않는다
    watch(env)
    assert stored(env, held)["state"] == "completed" and stored(env, held)["revision"] == held["revision"] + 1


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


def test_external_reads_happen_outside_write_transaction(env, monkeypatch):
    """생성의 모델 목록, 푸시 검토·실행·감시의 세션·흐름·git·원격 읽기 동안 다른 저장소가 같은 DB에 쓸 수 있다."""
    seen = []
    real_catalog, real_snapshot, real_state = env.connector.catalog, env.connector.snapshot, env.connector.flow_state
    env.connector.catalog = lambda: (seen.append(("catalog", _locked_write(env))), real_catalog())[1]
    job = create(env)
    built(env)
    env.connector.snapshot = lambda s: (seen.append(("snapshot", _locked_write(env))), real_snapshot(s))[1]
    env.connector.flow_state = lambda s: (seen.append(("flow", _locked_write(env))), real_state(s))[1]
    inspected, contains = env.service.inspect, remote.contains
    env.service.inspect = lambda *a, **k: (seen.append(("inspect", _locked_write(env))), inspected(*a, **k))[1]
    monkeypatch.setattr(remote, "contains", lambda *a, **k: (seen.append(("remote", _locked_write(env))), contains(*a, **k))[1])
    watch(env)
    assert {name for name, _ in seen} >= {"catalog", "snapshot", "flow", "remote"}
    assert approve(env, review(env, job)["push"]["approval"])["push"]["state"] == "pushed"
    assert "inspect" in {name for name, _ in seen}
    assert all(ok for _, ok in seen), seen


@pytest.mark.parametrize("value", [["job"], {"x": 1}, 7])
def test_non_string_job_id_is_422_before_lock(env, value):
    job = create(env)
    for command in ("message", "prepare_push", "cancel"):
        body = dict(command=command, request_id="req_bad", job_id=value, revision=job["revision"], text="x")
        if command == "prepare_push":
            body.pop("text")
        denied(422, env.service.command, DEV, body)
    denied(422, env.service.command, DEV, dict(command="recheck", job_id=job["job_id"]))   # 없앤 명령
    denied(404, env.service.command, DEV, dict(command="cancel", request_id="r", job_id="job_missing", revision=0))
    assert env.service._locks == {}                                    # 없는 작업의 잠금도 남지 않는다


def test_incomplete_flow_state_does_not_offer_a_direct_push(env):
    job = create(env)
    built(env)
    env.connector.flow_state = lambda session: {"plugin": "running"}
    denied(503, review, env, job)
    assert env.pushes == [] and env.connector.invokes == []


def test_paseo_job_without_flow_sends_the_checked_out_commit(env):
    """흐름이 없으면 작업 사본의 HEAD를 서버가 직접 올린다. 로컬 main이 다른 곳을 가리켜도 그렇다."""
    job = create(env)
    env.connector.plugin = "missing"
    git(env.repo, "checkout", "-q", "-b", "work/feature")
    head = commit(env.repo, "src/tool.py", "print('local')\n")
    record = review(env, job)["push"]["approval"]
    assert record["commit"] == head and git(env.repo, "rev-parse", "main") == env.base
    assert approve(env, record)["push"] == {"state": "pushed", "commit": head}
    assert landed(env.bare) == head and len(env.pushes) == 1 and env.connector.invokes == []


def test_unknown_push_without_a_flow_is_settled_by_the_remote_alone(env):
    job = create(env)
    env.connector.plugin = "missing"
    head = commit(env.repo, "src/tool.py", "print('local')\n")

    def lost(request):
        env.pushes.append(request)
        raise TimeoutError("lost")

    env.service = env.make(pusher=lost)
    record = review(env, job)["push"]["approval"]
    assert approve(env, record)["push"] == {"state": "unknown", "commit": head}
    watch(env)
    shown = status(env, job)["job"]
    assert "prepare_push" in shown["capabilities"] and len(env.pushes) == 1   # 올라가지 않았다: 새로 승인받게 푼다
    denied(409, approve, env, record)
    env.service = env.make()
    assert approve(env, review(env, shown, "prep_2")["push"]["approval"])["push"]["state"] == "pushed"
    assert landed(env.bare) == head and len(env.pushes) == 2


def test_rows_written_by_the_previous_version_are_read_and_their_approval_is_void(env):
    """이전 판이 남긴 conflict·approval·last_push 모양은 오류 없이 읽고, 그 승인은 쓸 수 없다."""
    job = create(env)
    head = built(env)
    old = dict(approval_id="push_" + "a" * 16, target="tool", remote="origin", branch="main", commit=head, base=env.base,
               checks_sha256="0" * 64, expires=env.clock[0] + 30, seal="b" * 64, managed=dict(id=PUSH_ID, epoch=1))
    last = dict(approval_id="push_" + "c" * 16, remote="origin", branch="main", commit=env.base, base=None, external=True)
    db = sqlite3.connect(env.service.db_path)
    db.execute("UPDATE studio_jobs SET conflict='remote_moved', approval=?, last_push=?, consumed=?",
               (json.dumps(old), json.dumps(last), json.dumps([last["approval_id"]])))
    db.commit()
    db.close()
    env.service = env.make()
    assert "conflict" not in status(env, job)["job"]
    for number in (old["approval_id"], last["approval_id"]):
        denied(409, env.service.approve, DEV, {"approval_id": number, "consent": {}})
    assert executions(env) == 0
    record = review(env, job)["push"]["approval"]
    assert record["approval_id"] != old["approval_id"]
    assert approve(env, record)["push"] == {"state": "pushed", "commit": head}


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
