"""헤드 연결(`head.connect.Connector`)의 지시문·파일·차수·중복 판정 단위 시험(REQ-HDG-02, REQ-HDG-03.AC-04).

기억 저장소·범위·저장소·전송은 이 파일 안의 작은 대역이다(실제 DB를 쓰지 않는다). 개발팀장에게 가는 연결의 거절(T-4.2)만 실제
조립에서 본다.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import threading
from types import SimpleNamespace

import pytest

import hejo_app.head as head_pkg
from harness import async_test, make_env, new_topic
from hejo_app.constants import (
    ATTACHMENT_MAX_IMAGES,
    ATTACHMENT_MAX_TOTAL,
    HEAD_BRIEF_MAX_CHARS,
    HEAD_INSTRUCTION_MAX_CHARS,
    HEAD_ORIGIN_QUOTE_MAX_CHARS,
)
from hejo_app.head.connect import (
    BRIEF_HEADER,
    EMPTY_INSTRUCTION,
    LONG_INSTRUCTION,
    NO_FILES,
    NO_ORIGIN,
    NO_RELAY,
    TOO_DEEP,
    TOO_MANY_FILES,
    TOO_MANY_IMAGES,
    Connector,
    digest_of,
)
from hejo_app.head.types import (
    AnsweringTurn,
    ConnectRequest,
    ConnectResult,
    ConvMessage,
    Delegation,
    HeadFile,
    MemoryItem,
    ProjectInfo,
    Refused,
    SessionFlags,
    TopicInfo,
)
from hejo_app.head_dev import HeadDev

from .test_acceptance_delegation import ask_head, rows, stage, tool, turns

AUTHORED = "이 글은 헤드 hera가 사용자 요청을 대신 전달한 글입니다(사용자가 직접 쓴 글이 아닙니다)."
MISSING = "파일을 찾을 수 없습니다."


# -- 대역 --------------------------------------------------------------------------------------------------------------
def delegation(did: str, *, round: int = 1, origin_delivery_id: str = "d_head", digest: str = "") -> Delegation:
    return Delegation(id=did, head_profile="hera", origin_topic_id="t_head", origin_message_id="m_origin",
                      origin_delivery_id=origin_delivery_id, origin_session_id="ts_head", target_profile="mira",
                      target_topic_id="t_prev", target_message_id="m_prev", target_delivery_id="d_prev",
                      created_topic=True, digest=digest, round=round, state="sent", report_delivery_id=None,
                      report_attempts=0, stopped_by_user=False, created_at="2026-01-01T00:00:00Z", reported_at=None)


class FakeMem:
    """`Connector`가 부르는 `MemoryStoreP` 메서드만."""

    def __init__(self):
        self.origin = ConvMessage(id="m_origin", topic_id="t_head", seq=1, author_kind="user", author_profile=None,
                                  recipients=("hera",), text="견적서 정리해 줘 비밀", created_at="2026-01-01T00:00:00Z")
        self.turn: AnsweringTurn | None = AnsweringTurn(delivery_id="d_head", session_id="ts_head", message=self.origin,
                                                        relay_id=None)
        self.topics = {
            "t_work": TopicInfo(id="t_work", project_id="p1", title="견적", flight_no=2, archived=False, finance=False,
                                last_message_at=None),
        }
        self.projects = {"p1": ProjectInfo(id="p1", name="일반", finance=False, lead_profile=None,
                                           members=("hera", "mira")),
                         "p2": ProjectInfo(id="p2", name="둘째", finance=False, lead_profile=None,
                                           members=("hera", "mira"))}
        self.items: dict[str, MemoryItem] = {}
        self.delegations: dict[str, Delegation] = {}
        self.same_calls: list[tuple[str, str]] = []

    def answering_turn(self, topic_session_id):
        assert topic_session_id == "ts_head"
        return self.turn

    def topic(self, topic_id):
        return self.topics.get(topic_id)

    def project(self, project_id):
        return self.projects.get(project_id)

    def get(self, memory_id):
        return self.items.get(memory_id)

    def sources(self, memory_id):
        return ()

    def delegation(self, delegation_id):
        return self.delegations.get(delegation_id)

    def delegation_same(self, origin_delivery_id, digest):
        self.same_calls.append((origin_delivery_id, digest))
        for d in self.delegations.values():
            if d.origin_delivery_id == origin_delivery_id and d.digest == digest:
                return d
        return None


class FakeScope:
    def head(self):
        return "hera"

    def is_managed(self, profile):
        return True

    def visible(self, item, sources):
        return True


class FakeFiles:
    def __init__(self, files: list[HeadFile]):
        self.by_id = {f.id: f for f in files}

    def get(self, file_id):
        f = self.by_id.get(file_id)
        if f is None:
            raise Refused(MISSING)
        return f


def head_file(fid: str, kind: str = "file") -> HeadFile:
    return HeadFile(id=fid, name=fid + ".bin", mime="image/png" if kind == "image" else "application/pdf", size=10,
                    kind=kind, source="head", origin_topic_id=None, origin_message_id=None, attachment_id=None,
                    created_at="2026-01-01T00:00:00Z")


class World:
    def __init__(self, files: list[HeadFile] | None = None, *, with_files: bool = True):
        self.mem, self.sent = FakeMem(), []
        store = FakeFiles(files or [head_file("f1"), head_file("f2"), head_file("i1", "image")]) if with_files else None
        self.connector = Connector(self.mem, FakeScope(), self.send, finance_lead=lambda: "nova",
                                   mask=lambda s: s.replace("비밀", "***"), files=store)
        self.flags = SessionFlags(topic_session_id="ts_head", topic_id="t_head", profile="hera", guide_sent_at=None,
                                  index_sent_at=None)

    def send(self, req: ConnectRequest) -> ConnectResult:
        self.sent.append(req)
        return ConnectResult(topic_id=req.topic_id or "t_new", message_id="m_new", delivery_id="d_new",
                             created_topic=req.topic_id is None, delegation_id="g_new")

    def connect(self, **kw):
        kw.setdefault("profile", "mira")
        if "project_id" not in kw and "title" not in kw:
            kw.setdefault("topic_id", "t_work")
        return self.connector.connect(self.flags, **kw)


@pytest.fixture
def w() -> World:
    return World()


def test_selective_claude_brief_rechecks_retries(w, mem, clock, tmp_path):
    from hejo_app.head.claude_memory import ClaudeMemoryReader

    root = tmp_path / "memory"
    root.mkdir()
    path = root / "selected.md"
    path.write_text("지침서\n비밀번호: example")
    other = root / "other.md"
    other.write_text("무관한 정보")
    settings = [{"path": str(root), "enabled": True}]
    mem.save_claude_settings(0, settings)

    def connector():
        return Connector(w.mem, FakeScope(), w.send, finance_lead=lambda: "nova",
                         mask=lambda s: s.replace("비밀", "***"), claude=ClaudeMemoryReader(mem, clock, tmp_path / "hermes"))

    mid = ClaudeMemoryReader(mem, clock, tmp_path / "hermes").search("지침서", 1)[0].id
    w.connector = connector()
    w.mem.items["k1"] = MemoryItem(id="k1", kind="decision", line="HEJO 결정")
    w.connect(memory_ids=("k1", mid, mid, "cm_invalid"), instruction="진행해 줘")
    stored = w.sent[0].brief
    assert json.loads(stored)["claude_ids"] == [mid]
    assert all(s not in stored for s in ("지침서", "example", str(path), "무관한 정보"))
    restarted = connector()
    old = restarted.delivery_brief(stored)
    unassigned = FakeScope()
    unassigned.head = lambda: ""
    disabled = Connector(w.mem, unassigned, w.send, finance_lead=lambda: "nova",
                         claude=ClaudeMemoryReader(mem, clock, tmp_path / "hermes"))
    assert disabled.delivery_brief(stored) == json.loads(stored)["text"]
    assert old.startswith(BRIEF_HEADER) and "HEJO 결정" in old and "무관한 정보" not in old
    assert "[클로드 기억] 지침서" in old and "비밀번호: [가림]" in old
    path.write_text("업데이트\n" + "가" * 3000)
    new = restarted.delivery_brief(stored)
    assert "업데이트" in new and len(new) == 2000 and AUTHORED in new and "견적서 정리해 줘 ***" in new
    path.unlink()
    plain = json.loads(stored)["text"]
    assert restarted.delivery_brief(stored) == plain == restarted.delivery_brief(plain)
    assert restarted.delivery_brief(stored[:-1]) == ""
    path.write_text("다시 작성")
    mem.save_claude_settings(1, [])
    assert restarted.delivery_brief(stored) == plain


# -- 본문과 브리핑 -----------------------------------------------------------------------------------------------------
def test_without_instruction_is_original_text(w):
    w.mem.items["k1"] = MemoryItem(id="k1", kind="decision", line="A안으로 간다")
    res = w.connect(memory_ids=("k1",), note="급함")
    req = w.sent[0]
    assert res.delegation_id == "g_new"
    assert req.text == "견적서 정리해 줘 비밀" and req.authored is False and req.files == ()
    assert req.brief == "\n".join([BRIEF_HEADER, "- [decision] A안으로 간다", "헤드 메모: 급함"])
    assert (req.origin_topic_id, req.origin_message_id) == ("t_head", "m_origin")
    assert (req.origin_delivery_id, req.origin_session_id, req.round) == ("d_head", "ts_head", 1)
    assert req.digest == digest_of(profile="mira", topic_id="t_work", memory_ids=("k1",), note="급함")
    assert req.topic_id == "t_work" and req.project_id == "p1" and req.title is None


def test_without_instruction_and_nothing_to_brief_is_empty(w):
    w.connect()
    assert w.sent[0].brief == ""


def test_with_instruction_is_authored_with_quote(w):
    w.connect(instruction="  견적서 세 건을 표로 정리해 주세요.  ")
    req = w.sent[0]
    assert req.text == "견적서 세 건을 표로 정리해 주세요." and req.authored is True
    assert req.brief.split("\n") == [BRIEF_HEADER, AUTHORED, "사용자 원문: 견적서 정리해 줘 ***"]


def test_authored_quote_is_cut_and_kept_before_memory(w):
    w.mem.origin = ConvMessage(**{**w.mem.origin.__dict__, "text": "가" * (HEAD_ORIGIN_QUOTE_MAX_CHARS + 50)})
    w.mem.turn = AnsweringTurn(delivery_id="d_head", session_id="ts_head", message=w.mem.origin, relay_id=None)
    w.mem.items["k1"] = MemoryItem(id="k1", kind="decision", line="줄", body="나" * 3000)
    w.connect(instruction="해 주세요", memory_ids=("k1",))
    lines = w.sent[0].brief.split("\n")
    assert lines[:2] == [BRIEF_HEADER, AUTHORED]
    assert lines[2] == "사용자 원문: " + "가" * (HEAD_ORIGIN_QUOTE_MAX_CHARS - 1) + "…"
    assert lines[3] == "- [decision] 줄"
    assert len(w.sent[0].brief) == HEAD_BRIEF_MAX_CHARS and w.sent[0].brief.endswith("…")


def test_files_are_picked_in_order_without_duplicates(w):
    w.connect(file_ids=("f2", "i1", "f2", "f1"))
    assert [f.id for f in w.sent[0].files] == ["f2", "i1", "f1"]
    assert w.sent[0].digest == digest_of(profile="mira", topic_id="t_work", file_ids=("f1", "f2", "i1"))


def test_new_topic_request(w):
    w.connect(project_id="p1", title=" 새 일 ")
    req = w.sent[0]
    assert req.topic_id is None and req.project_id == "p1" and req.title == " 새 일 "


# -- 거절 --------------------------------------------------------------------------------------------------------------
def refused(w: World, reason: str, **kw):
    with pytest.raises(Refused) as e:
        w.connect(**kw)
    assert str(e.value) == reason
    assert w.sent == []


def test_refuse_empty_instruction(w):
    refused(w, EMPTY_INSTRUCTION, instruction="   \n ")


def test_refuse_long_instruction(w):
    w.connect(instruction="가" * HEAD_INSTRUCTION_MAX_CHARS)  # 경계는 통과
    w.sent.clear()
    refused(w, LONG_INSTRUCTION, instruction="가" * (HEAD_INSTRUCTION_MAX_CHARS + 1))


def test_refuse_unknown_file(w):
    refused(w, MISSING, file_ids=("f1", "nope"))


def test_refuse_files_without_store():
    refused(World(with_files=False), NO_FILES, file_ids=("f1",))


def test_refuse_too_many_images():
    images = [head_file(f"i{n}", "image") for n in range(ATTACHMENT_MAX_IMAGES + 1)]
    w = World(images)
    w.connect(file_ids=tuple(f.id for f in images[:ATTACHMENT_MAX_IMAGES]))  # 10개는 통과
    w.sent.clear()
    refused(w, TOO_MANY_IMAGES, file_ids=tuple(f.id for f in images))


def test_refuse_too_many_files():
    files = [head_file(f"f{n}") for n in range(ATTACHMENT_MAX_TOTAL + 1)]
    w = World(files)
    w.connect(file_ids=tuple(f.id for f in files[:ATTACHMENT_MAX_TOTAL]))  # 20개는 통과
    w.sent.clear()
    refused(w, TOO_MANY_FILES, file_ids=tuple(f.id for f in files))


def test_refuse_no_origin(w):
    w.mem.turn = None
    refused(w, NO_ORIGIN, instruction="해 주세요")


def test_refuse_round_over_limit(w):
    w.mem.delegations["g3"] = delegation("g3", round=3)
    w.mem.turn = AnsweringTurn(delivery_id="d_report", session_id="ts_head", message=w.mem.origin, relay_id="g3")
    refused(w, TOO_DEEP)


def test_refuse_unknown_relay(w):
    w.mem.turn = AnsweringTurn(delivery_id="d_report", session_id="ts_head", message=w.mem.origin, relay_id="gone")
    refused(w, NO_RELAY)


# -- 차수 --------------------------------------------------------------------------------------------------------------
def test_round_from_relay(w):
    w.mem.delegations["g2"] = delegation("g2", round=2)
    w.mem.turn = AnsweringTurn(delivery_id="d_report", session_id="ts_head", message=w.mem.origin, relay_id="g2")
    w.connect()
    assert w.sent[0].round == 3 and w.sent[0].origin_delivery_id == "d_report"


# -- 중복 --------------------------------------------------------------------------------------------------------------
def test_same_delegation_is_returned_without_send(w):
    d = digest_of(profile="mira", topic_id="t_work", instruction="해 주세요", file_ids=("f1",))
    w.mem.delegations["g1"] = delegation("g1", digest=d)
    res = w.connect(instruction="  해 주세요", file_ids=("f1", "f1"))
    assert w.sent == []
    assert res == ConnectResult(topic_id="t_prev", message_id="m_prev", delivery_id="d_prev", created_topic=True,
                                delegation_id="g1")
    assert w.mem.same_calls == [("d_head", d)]


def test_same_digest_in_other_turn_is_new(w):
    d = digest_of(profile="mira", topic_id="t_work")
    w.mem.delegations["g1"] = delegation("g1", digest=d, origin_delivery_id="d_other")
    w.connect()
    assert len(w.sent) == 1


# -- digest 정규화 -----------------------------------------------------------------------------------------------------
BASE = dict(profile="mira", topic_id=None, project_id="p1", title="새 일", instruction="해 주세요",
            file_ids=("f1", "f2"), memory_ids=("k1",), note="메모")


@pytest.mark.parametrize("change, same", [
    ({}, True),                                                     # (가)
    ({"file_ids": ("f1",)}, False),                                 # (나)
    ({"title": "다른 일"}, False),                                   # (다)
    ({"project_id": "p2"}, False),                                  # (라)
    ({"file_ids": ("f2", "f1", "f2")}, True),                       # (마) 파일 순서·중복
    ({"instruction": "  해 주세요\n"}, True),                        # (마) 지시문 앞뒤 공백
    ({"title": "  새 일 ", "note": " 메모 "}, True),
    ({"memory_ids": ("k1", "k1")}, True),
    ({"instruction": None}, False),
    ({"note": ""}, False),
    ({"profile": "nova"}, False),
    ({"photo": True}, False),                                       # 결과 사진 요청은 참일 때만 값에 들어간다
    ({"photo": False}, True),
])
def test_digest_normalization(change, same):
    assert (digest_of(**{**BASE, **change}) == digest_of(**BASE)) is same


def test_digest_existing_topic_ignores_project_and_title():  # (바)
    a = digest_of(**{**BASE, "topic_id": "t_work", "project_id": None, "title": None})
    b = digest_of(**{**BASE, "topic_id": "t_work", "project_id": "p2", "title": "아무거나"})
    assert a == b


def test_digest_definition():
    expected = {"profile": "mira", "topic_id": None, "project_id": "p1", "title": "새 일", "instruction": "해 주세요",
                "file_ids": ["f1", "f2"], "memory_ids": ["k1"], "note": "메모"}
    raw = json.dumps(expected, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    assert digest_of(**{**BASE, "file_ids": ("f2", "f1"), "title": " 새 일 "}) == hashlib.sha256(raw).hexdigest()


def test_connect_passes_the_photo_request(w):
    w.connect(photo=True)
    w.connect()
    assert [r.photo for r in w.sent] == [True, False]
    assert w.sent[0].digest == digest_of(profile="mira", topic_id="t_work", photo=True) != w.sent[1].digest


def test_connect_digest_differs_by_project_and_title(w):
    w.connect(project_id="p1", title="새 일")
    w.connect(project_id="p2", title="새 일")
    w.connect(project_id="p1", title="다른 일")
    assert len({r.digest for r in w.sent}) == 3


# -- 전송을 넘기는 루프(`HeadDesk.send`) -----------------------------------------------------------------------------------
class SendDesk(head_pkg.HeadDesk):
    """전송 본문만 대역이다. 불린 스레드를 적고 정한 결과를 돌려주거나 정한 오류를 낸다."""

    def __init__(self, error: Exception | None = None):
        super().__init__(SimpleNamespace(), SimpleNamespace())
        self.error, self.result, self.threads = error, object(), []

    def _send(self, request):
        self.threads.append(threading.get_ident())
        if self.error is not None:
            raise self.error
        return self.result


@pytest.mark.parametrize("error", [None, RuntimeError("전송 실패")])
@pytest.mark.parametrize("from_thread", [False, True])
@async_test
async def test_send_runs_once_on_the_loop(monkeypatch, from_thread, error):
    """루프 안에서 부르든 도구 스레드에서 부르든 전송은 루프 스레드에서 한 번이고, 전송이 낸 RuntimeError도 그대로 올라온다."""
    monkeypatch.setattr(head_pkg, "CONNECT_TIMEOUT_SECONDS", 1)
    desk = SendDesk(error)
    desk.loop = asyncio.get_running_loop()

    async def send():
        return await asyncio.to_thread(desk.send, None) if from_thread else desk.send(None)

    if error is None:
        assert await send() is desk.result
    else:
        with pytest.raises(RuntimeError) as e:
            await send()
        assert e.value is error
    await asyncio.sleep(0)  # 루프에 잘못 남긴 두 번째 전송이 있으면 여기서 돈다
    assert desk.threads == [threading.get_ident()]


@pytest.mark.parametrize("closed", [False, True])
def test_send_without_a_loop_is_refused(closed):
    desk = SendDesk()
    if closed:
        desk.loop = asyncio.new_event_loop()
        desk.loop.close()
    with pytest.raises(RuntimeError, match="연결을 전송할 이벤트 루프가 없습니다"):
        desk.send(None)
    assert desk.threads == []


# -- 개발팀장에게 가는 연결(AC-4.2) ---------------------------------------------------------------------------------------
CREATED_TABLES = ("topics", "messages", "deliveries", "head_delegations", "attachments", "head_files")


@async_test
async def test_connect_to_the_dev_lead_creates_nothing(tmp_path):
    """T-4.2: 원문·지시문·새 주제·파일 모두 거절되고 주제·글·전달·위임·첨부가 그대로다. 같은 연결이 다른 직원에게는 된다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        _, work = await new_topic(env, members=("default", "atlas", "mira"), title="기존 일")
        jobs = SimpleNamespace(routes_lead=lambda server_id, profile: (server_id, profile) == ("local", "atlas"))
        env.runtime.service.head_dev = HeadDev(SimpleNamespace(studio_jobs=jobs))
        _, session, gate = await ask_head(env, topic, "개발팀장에게 맡겨 줘")
        made = tmp_path / "made.txt"
        made.write_bytes(b"made")
        file_id = tool(session, action="file_save", path=str(made))["rows"][0]["file_id"]
        targets = [dict(topic_id=work), dict(topic_id=work, instruction="고쳐 주세요"),
                   dict(project_id=project, title="새 일", instruction="고쳐 주세요"),
                   dict(topic_id=work, instruction="고쳐 주세요", file_ids=[file_id])]

        def snapshot():
            return {t: rows(env, f"SELECT * FROM {t}") for t in CREATED_TABLES}

        before = snapshot()
        for target in targets:
            out = tool(session, action="connect", profile="atlas", **target)
            assert out["ok"] is False
            for phrase in ("dev_start", "dev_tell", "먼저 사용자에게 물으세요"):
                assert phrase in out["error"], phrase
        assert snapshot() == before

        for target in targets:
            assert tool(session, action="connect", profile="mira", **target)["ok"] is True
        gate.open()
        await env.idle()
        assert turns(env, "atlas") == [] and len(turns(env, "mira")) == len(targets)
