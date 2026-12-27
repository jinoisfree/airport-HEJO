"""수락 시험: 헤드 저장소와 위임 보고(작업 head-delegation, `docs/changes/head-delegation/handoff.md` 8절).

HTTP 수준(공개 라우터 + `FakeHermes`)으로 본다. 기대값의 출처는 그 문서 2절의 수락 기준과 계약 V7.7이다. 시험 설명의 `T-DG-NN`이
8절의 시험 ID다. "꺼짐"은 엔진의 작업을 버리는 것이다. DB에 `queued`·`running` 전달이 그대로 남고 다음 시작이 이어 듣는다.
"""

from __future__ import annotations

import asyncio
import json
import logging
import stat
from pathlib import Path
from typing import Any

from fake_hermes import Approval, Complete, FakeHermes, Gate, Question, Raise, Wait
from harness import Env, async_test, make_env, messages, new_topic, parse_sse, send, wait_for
from hejo_app import constants, runtime as rt_mod
from hejo_app.adapter import HermesError
from hejo_app.constants import (
    HEAD_BRIEF_MARKER,
    HEAD_DELEGATE_MAX_ROUNDS,
    HEAD_FILES_DIR,
    HEAD_FILES_MARKER,
    HEAD_GUIDE_GEN,
    HEAD_GUIDE_MARKER,
    HEAD_RELAY_MARKER,
    HEAD_RELAY_MAX_ATTEMPTS,
)
from hejo_app.runtime import build_runtime
from stage6_util import upload

HEAD = "default"
ROLLBACK_SQL = Path(__file__).resolve().parents[3] / "docs" / "changes" / "head-delegation" / "rollback.sql"


# -- 도우미 ------------------------------------------------------------------------------------------------------------
async def stage(env: Env) -> tuple[str, str]:
    """헤드(default)를 지정하고 헤드·atlas·mira가 있는 프로젝트와 헤드가 답할 주제를 만든다. (project_id, topic_id)."""
    env.fake.toolset_configured["hejo_head"] = True
    revision = (await env.ok(await env.get("/head")))["revision"]
    await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))
    return await new_topic(env, members=(HEAD, "atlas", "mira"), lead="atlas", title="헤드 방")


def turns(env: Env, profile: str) -> list[dict[str, Any]]:
    return [c for c in env.fake.calls_of("run_turn") if c["profile"] == profile]


def tool(session: str, caller: str = HEAD, **command: Any) -> dict[str, Any]:
    return json.loads(rt_mod.dispatch_head(caller, session, {"command": command}))


def store_of(env: Env):
    return rt_mod.get_runtime().store


def rows(env: Env, sql: str, params: tuple = ()) -> list[dict[str, Any]]:
    return [dict(r) for r in store_of(env).all(sql, params)]


def delegations(env: Env) -> list[dict[str, Any]]:
    return rows(env, "SELECT * FROM head_delegations ORDER BY seq")


def reports(env: Env, state: str | None = None) -> list[dict[str, Any]]:
    found = rows(env, "SELECT * FROM deliveries WHERE head_relay IS NOT NULL ORDER BY seq")
    return [r for r in found if state is None or r["state"] == state]


async def ask_head(env: Env, topic: str, text: str, *, attachments: list[str] | None = None) -> tuple[dict[str, Any], str, Gate]:
    """헤드에게 글을 보내고 헤드의 턴을 문 앞에 세운다. (사용자 글, 헤드의 Hermes 세션, 문)."""
    gate = Gate()
    env.fake.script(HEAD, Wait(gate), Complete(text="넘겼어요"))
    body: dict[str, Any] = {"text": text, "to": [HEAD]}
    if attachments:
        body["attachments"] = attachments
    before = len(turns(env, HEAD))
    sent = await env.ok(await env.post(f"/topics/{topic}/messages", body), 201)
    await wait_for(lambda: len(turns(env, HEAD)) > before)
    return sent["message"], turns(env, HEAD)[-1]["session"], gate


async def delegate(env: Env, topic: str, project: str, *, text: str = "atlas에게 맡겨 줘", title: str = "넘긴 일",
                   **connect: Any) -> tuple[dict[str, Any], dict[str, Any]]:
    """헤드가 한 건을 넘기고 헤드의 첫 턴을 끝낸다. (원래 사용자 글, 연결 결과 줄)."""
    origin, session, gate = await ask_head(env, topic, text)
    linked = tool(session, action="connect", profile="atlas", project_id=project, title=title, **connect)
    assert linked["ok"], linked
    gate.open()
    return origin, linked["rows"][0]


class FakePhotos:
    """`head.result_photo.ResultPhotos` 대역. `shots`는 아직 답에 붙지 않은 사진, `wanted`는 아직 읽지 않은 위임 요청이다."""

    IMAGE = b"\xff\xd8\xffresult-pixels\xff\xd9"

    def __init__(self, reason: str | None = None):
        self.reason, self.check = reason, lambda: True
        self.taken: list[tuple[str, str, str]] = []
        self.shots: dict[str, tuple[bytes, Any]] = {}
        self.popped: list[str] = []
        self.requests: list[str] = []
        self.wanted: set[str] = set()

    def install(self, env: Env) -> "FakePhotos":
        env.runtime.service.result_photos = env.runtime.engine.result_photos = env.runtime.head.ops.photos = self
        return self

    def take(self, profile: str, delivery_id: str, tab: str) -> str | None:
        self.taken.append((profile, delivery_id, tab))
        if self.reason is None:
            self.shots[delivery_id] = (self.IMAGE, lambda: self.check())
        return self.reason

    def pop(self, delivery_id: str) -> tuple[bytes, Any] | None:
        self.popped.append(delivery_id)
        return self.shots.pop(delivery_id, None)

    def request(self, delivery_id: str) -> None:
        self.requests.append(delivery_id)
        self.wanted.add(delivery_id)

    def requested(self, delivery_id: str) -> bool:
        found = delivery_id in self.wanted
        self.wanted.discard(delivery_id)
        return found


async def crash(env: Env, runtime: Any = None) -> None:
    """꺼짐 흉내: 엔진 작업을 버린다. DB에는 그때의 `queued`·`running` 전달이 그대로 남는다."""
    await (runtime or env.runtime).engine.shutdown()


def reopen(env: Env) -> Any:
    """같은 홈으로 플러그인을 다시 시작한다(끝나지 않은 전달을 이어 듣기 시작한다). 보고 복구는 `head_catch_up`이 따로 한다."""
    runtime = build_runtime(env.home, env.fake, env.fake, clock=env.clock)
    rt_mod.install(runtime)
    return runtime


async def settle(runtime: Any) -> None:
    await asyncio.wait_for(runtime.engine.idle(), timeout=10)


def head_texts(env: Env) -> list[str]:
    return [c["text"] for c in turns(env, HEAD)]


def assert_only_reports_after_first(env: Env, original: str) -> None:
    """헤드가 받은 턴: 원래 사용자 글은 처음 한 번뿐이고 나머지는 모두 보고 글이다(원문 재실행 없음)."""
    texts = head_texts(env)
    assert texts.count(original) == 1 and texts[0] == original
    assert all(t.startswith(HEAD_RELAY_MARKER) for t in texts[1:]), texts


def everything_seen(env: Env) -> str:
    """모든 직원이 받은 턴(글·맥락·첨부)을 한 글자열로."""
    return json.dumps(env.fake.calls_of("run_turn"), ensure_ascii=False, default=str)


# -- REQ-HDG-01 헤드 저장소 ---------------------------------------------------------------------------------------------
@async_test
async def test_upload_to_head_lands_in_store_and_is_announced(tmp_path, monkeypatch):
    """T-DG-01 (01.AC-01·04)."""
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        image = await upload(env, topic, "capture.png", "image/png", b"\x89PNG-capture")
        note = await upload(env, topic, "memo.txt", "text/plain", b"memo-body")
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "이거 봐", "to": [HEAD], "attachments": [image["id"], note["id"]]}), 201)
        await env.idle()
        files = rows(env, "SELECT * FROM head_files ORDER BY seq")
        assert [(f["name"], f["source"], f["attachment_id"]) for f in files] == [
            ("capture.png", "upload", image["id"]), ("memo.txt", "upload", note["id"])]
        root = tmp_path / "hejo_app" / HEAD_FILES_DIR
        assert (root / files[0]["id"]).read_bytes() == b"\x89PNG-capture"
        block = turns(env, HEAD)[-1]["context_block"]
        assert HEAD_FILES_MARKER in block and all(f["id"] in block and f["name"] in block for f in files)

        # 같은 글을 다시 전달해도(다른 글에 같은 첨부를 다시 써도) 첨부 하나에 한 번만 들어간다
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "다시", "to": [HEAD], "attachments": [image["id"]]}), 201)
        await env.idle()
        assert store_of(env).scalar("SELECT COUNT(*) FROM head_files") == 2

        # 헤드가 아닌 직원이 받은 글의 첨부는 들어가지 않는다
        other = await upload(env, topic, "atlas-only.txt", "text/plain", b"x")
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "atlas만", "to": ["atlas"], "attachments": [other["id"]]}), 201)
        await env.idle()
        assert store_of(env).scalar("SELECT COUNT(*) FROM head_files") == 2
        assert HEAD_FILES_MARKER not in (turns(env, "atlas")[-1]["context_block"] or "")

        # 저장소가 가득 차면: 전송은 그대로 성공하고 헤드에게 못 들어갔다고 알린다(01.AC-04)
        monkeypatch.setattr(constants, "HEAD_FILES_MAX_COUNT", 2)
        full = await upload(env, topic, "late.txt", "text/plain", b"late")
        sent = await env.post(f"/topics/{topic}/messages", {"text": "하나 더", "to": [HEAD], "attachments": [full["id"]]})
        assert sent.status_code == 201
        await env.idle()
        assert store_of(env).scalar("SELECT COUNT(*) FROM head_files") == 2
        block = turns(env, HEAD)[-1]["context_block"]
        assert HEAD_FILES_MARKER in block and "late.txt" in block and "가득" in block
        assert (await messages(env, topic))[-1]["state"] == "completed"


@async_test
async def test_head_saves_lists_deletes_and_refusals_leave_nothing(tmp_path, monkeypatch):
    """T-DG-02 (01.AC-02·03·06)."""
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "파일 만들어")
        made = tmp_path / "work" / "report.txt"
        made.parent.mkdir()
        made.write_bytes(b"report-body")
        root = tmp_path / "hejo_app" / HEAD_FILES_DIR

        saved = tool(session, action="file_save", path=str(made), name="보고서.txt")
        assert saved["ok"] and set(saved["rows"][0]) == {"file_id", "name", "mime", "size", "source", "created_at"}
        file_id = saved["rows"][0]["file_id"]
        assert (saved["rows"][0]["name"], saved["rows"][0]["source"], saved["rows"][0]["size"]) == ("보고서.txt", "head", 11)
        assert (root / file_id).read_bytes() == b"report-body"
        second = tool(session, action="file_save", path=str(made))["rows"][0]
        assert [r["file_id"] for r in tool(session, action="files")["rows"]] == [second["file_id"], file_id]  # 최근 것부터

        # 거절: 아무것도 남기지 않는다(01.AC-03)
        empty = tmp_path / "work" / "empty.txt"
        empty.write_bytes(b"")
        big = tmp_path / "work" / "big.bin"
        big.write_bytes(b"0123456789")
        link = tmp_path / "work" / "db-link"
        link.symlink_to(tmp_path / "hejo_app" / "hejo.db")
        before = (store_of(env).scalar("SELECT COUNT(*) FROM head_files"), sorted(p.name for p in root.iterdir()))
        refused = [dict(path="relative.txt"), dict(path=str(tmp_path / "work" / "none.txt")), dict(path=str(tmp_path / "work")),
                   dict(path=str(empty)), dict(path=str(tmp_path / "hejo_app" / "hejo.db")), dict(path=str(link))]
        for args in refused:
            result = tool(session, action="file_save", **args)
            assert result["ok"] is False and str(tmp_path) not in result["error"], args
        monkeypatch.setattr(constants, "HEAD_FILE_MAX_BYTES", 5)
        assert tool(session, action="file_save", path=str(big))["ok"] is False
        monkeypatch.setattr(constants, "HEAD_FILE_MAX_BYTES", constants.ATTACHMENT_MAX_BYTES)
        monkeypatch.setattr(constants, "HEAD_FILES_MAX_COUNT", 2)
        assert tool(session, action="file_save", path=str(big))["ok"] is False
        monkeypatch.setattr(constants, "HEAD_FILES_MAX_COUNT", 500)
        monkeypatch.setattr(constants, "HEAD_FILES_MAX_TOTAL_BYTES", 25)
        assert tool(session, action="file_save", path=str(big))["ok"] is False
        monkeypatch.setattr(constants, "HEAD_FILES_MAX_TOTAL_BYTES", 2 * 1024 ** 3)
        assert (store_of(env).scalar("SELECT COUNT(*) FROM head_files"), sorted(p.name for p in root.iterdir())) == before

        # 삭제: 목록과 디스크에서 모두 빠진다
        assert tool(session, action="file_delete", file_id=file_id) == {"ok": True, "rows": [{"file_id": file_id, "status": "deleted"}]}
        assert not (root / file_id).exists() and file_id not in [r["file_id"] for r in tool(session, action="files")["rows"]]
        assert tool(session, action="file_delete", file_id=file_id)["ok"] is False

        # 파일 없는 행은 목록에 나오지 않고 넘기기에서 거절된다(01.AC-06)
        (root / second["file_id"]).unlink()
        assert tool(session, action="files")["rows"] == []
        count = store_of(env).scalar("SELECT COUNT(*) FROM messages")
        assert tool(session, action="connect", profile="atlas", topic_id=topic, instruction="보내", file_ids=[second["file_id"]])["ok"] is False
        assert store_of(env).scalar("SELECT COUNT(*) FROM messages") == count
        gate.open()
        await env.idle()

    # 행 없는 디스크 파일은 시작 때 지운다(01.AC-06)
    orphan = tmp_path / "hejo_app" / HEAD_FILES_DIR / "hfile_orphan"
    orphan.write_bytes(b"left")
    reopened = build_runtime(tmp_path, FakeHermes.with_team(), FakeHermes.with_team())
    assert not orphan.exists()
    await reopened.shutdown()


@async_test
async def test_store_path_never_leaves_the_plugin(tmp_path, caplog):
    """T-DG-03a (01.AC-05): 저장소 경로는 도구 결과·응답·이벤트·어느 직원의 턴·로그에도 없다. 폴더 700, 파일 600."""
    caplog.set_level(logging.DEBUG)
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        root = tmp_path / "hejo_app" / HEAD_FILES_DIR
        seen: list[str] = []
        async with env.stream() as stream:
            image = await upload(env, topic, "capture.png", "image/png", b"\x89PNG-capture")
            origin, session, gate = await ask_head(env, topic, "이 캡처를 atlas에게 보내", attachments=[image["id"]])
            made = tmp_path / "made.txt"
            made.write_bytes(b"made")
            results = [tool(session, action="file_save", path=str(made)), tool(session, action="files"),
                       tool(session, action="file_save", path=str(tmp_path / "missing.txt")),
                       tool(session, action="file_delete", file_id="hfile_none")]
            ids = [r["file_id"] for r in results[1]["rows"]]
            results.append(tool(session, action="connect", profile="atlas", project_id=project, title="캡처", instruction="보내 줘",
                                file_ids=ids))
            assert results[-1]["ok"]
            gate.open()
            await env.idle()
            responses = [await env.get(f"/topics/{topic}/messages"), await env.get("/pending"), await env.get("/head"),
                         await env.get(f"/topics/{results[-1]['rows'][0]['topic_id']}/messages"), await env.get("/projects")]
            seen += [json.dumps(r, ensure_ascii=False) for r in results] + [r.text for r in responses]
            seen.append(await stream.read_until(lambda t: t.count("message.completed") >= 3))
        seen.append(everything_seen(env))
        seen.append(caplog.text)
        needle = str(root)
        assert all(needle not in text and HEAD_FILES_DIR + "/" not in text for text in seen)
        assert stat.S_IMODE(root.stat().st_mode) == 0o700
        files = list(root.iterdir())
        assert files and all(stat.S_IMODE(p.stat().st_mode) == 0o600 for p in files)


@async_test
async def test_non_head_cannot_list_save_or_delete(tmp_path):
    """T-DG-03b (01.AC-05): 헤드가 아닌 직원의 세션과 HEJO 주제가 아닌 세션은 저장소 동작이 모두 거절되고 저장소는 그대로다."""
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        image = await upload(env, topic, "secret-capture.png", "image/png", b"\x89PNG-secret")
        _, session, gate = await ask_head(env, topic, "보관해", attachments=[image["id"]])
        file_id = tool(session, action="files")["rows"][0]["file_id"]
        gate.open()
        await env.idle()
        await send(env, topic, "atlas 차례", ["atlas"])
        await env.idle()
        atlas_session = turns(env, "atlas")[-1]["session"]
        root = tmp_path / "hejo_app" / HEAD_FILES_DIR
        before = (rows(env, "SELECT * FROM head_files"), sorted(p.name for p in root.iterdir()))
        made = tmp_path / "x.txt"
        made.write_bytes(b"x")
        for caller, sess in (("atlas", atlas_session), ("atlas", session), (HEAD, "sess_not_hejo"), (HEAD, atlas_session)):
            for command in (dict(action="files"), dict(action="file_save", path=str(made)), dict(action="file_delete", file_id=file_id)):
                result = tool(sess, caller=caller, **command)
                text = json.dumps(result, ensure_ascii=False)
                assert result["ok"] is False and file_id not in text and "secret-capture" not in text, (caller, command)
        assert (rows(env, "SELECT * FROM head_files"), sorted(p.name for p in root.iterdir())) == before


@async_test
async def test_only_selected_files_reach_the_target(tmp_path):
    """T-DG-03c (01.AC-07): 고른 파일의 사본만 대상 주제의 첨부가 된다. 고르지 않은 파일은 어느 직원의 턴에도 없다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        uploads = [await upload(env, topic, f"file-{mark}.txt", "text/plain", f"content-{mark}-표식".encode()) for mark in "ABC"]
        origin, session, gate = await ask_head(env, topic, "A만 atlas에게 보내", attachments=[u["id"] for u in uploads])
        listed = {r["name"]: r["file_id"] for r in tool(session, action="files")["rows"]}
        linked = tool(session, action="connect", profile="atlas", project_id=project, title="A 전달", instruction="A 파일을 확인해 줘",
                      file_ids=[listed["file-A.txt"]])
        assert linked["ok"]
        gate.open()
        await env.idle()
        await send(env, topic, "mira도 한마디", ["mira"])
        await env.idle()
        target = linked["rows"][0]["topic_id"]
        copies = rows(env, "SELECT * FROM attachments WHERE topic_id = ?", (target,))
        assert [c["name"] for c in copies] == ["file-A.txt"]
        assert Path(copies[0]["path"]).read_bytes() == "content-A-표식".encode()
        assert copies[0]["id"] != uploads[0]["id"]  # 원래 주제의 첨부가 아니라 대상 주제의 새 첨부(사본)다
        routed = next(m for m in await messages(env, target) if "route" in m)
        assert [a["name"] for a in routed["attachments"]] == ["file-A.txt"]
        delivered = next(c for c in turns(env, "atlas") if c["text"] == "A 파일을 확인해 줘")
        assert [a["name"] for a in delivered["attachments"]] == ["file-A.txt"]
        for profile in ("atlas", "mira"):
            seen = json.dumps(turns(env, profile), ensure_ascii=False, default=str)
            for hidden in ("file-B.txt", "file-C.txt", listed["file-B.txt"], listed["file-C.txt"], "content-B", "content-C",
                           HEAD_FILES_MARKER):
                assert hidden not in seen, (profile, hidden)
        assert any(HEAD_FILES_MARKER in (c["context_block"] or "") for c in turns(env, HEAD))


# -- REQ-HDG-02 지시문과 파일을 넘기기 -----------------------------------------------------------------------------------
@async_test
async def test_connect_with_instruction_and_files_creates_marked_message_with_copies(tmp_path):
    """T-DG-04 (02.AC-01·02·05)."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        image = await upload(env, topic, "review.png", "image/png", b"\x89PNG-review")
        original = "메일로 후기 캡처를 보내 달라고 atlas에게 시켜"
        origin, session, gate = await ask_head(env, topic, original, attachments=[image["id"]])
        file_id = tool(session, action="files")["rows"][0]["file_id"]
        instruction = "받는 사람 user@example.com 에게 첨부한 캡처를 메일로 보내 주세요."
        linked = tool(session, action="connect", profile="atlas", project_id=project, title="메일 발송", instruction=f"  {instruction}  ",
                      file_ids=[file_id])
        assert linked["ok"] and linked["rows"][0]["created_topic"] is True
        gate.open()
        await env.idle()
        target = linked["rows"][0]["topic_id"]
        routed = next(m for m in await messages(env, target) if m["author_kind"] == "user")
        assert routed["text"] == instruction and routed["recipients"] == ["atlas"]
        assert routed["route"] == {"head_profile": HEAD, "origin_topic_id": topic, "origin_message_id": origin["id"], "authored": "head"}
        assert [(a["name"], a["kind"]) for a in routed["attachments"]] == [("review.png", "image")]
        delivered = next(c for c in turns(env, "atlas") if c["text"] == instruction)
        block = delivered["context_block"]
        assert HEAD_BRIEF_MARKER in block and "대신 전달" in block and original in block
        assert [a["name"] for a in delivered["attachments"]] == ["review.png"]
        assert HEAD_BRIEF_MARKER not in json.dumps(await messages(env, target), ensure_ascii=False)
        records = delegations(env)
        assert len(records) == 1 and records[0]["id"]
        assert (records[0]["target_topic_id"], records[0]["target_message_id"], records[0]["origin_message_id"], records[0]["round"]) == (
            target, routed["id"], origin["id"], 1)

        # instruction이 없으면 원문 그대로이고 authored 키가 없다(3절 보존)
        plain_origin, session, gate = await ask_head(env, topic, "이 글 그대로 atlas에게")
        plain = tool(session, action="connect", profile="atlas", topic_id=target)
        gate.open()
        await env.idle()
        message = next(m for m in await messages(env, target) if m["id"] == plain["rows"][0]["message_id"])
        assert message["text"] == "이 글 그대로 atlas에게" and "authored" not in message["route"] and "attachments" not in message


@async_test
async def test_connect_refusals_create_nothing(tmp_path, monkeypatch):
    """T-DG-05a (02.AC-03)."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        await env.ok(await env.put("/head/scope/mira", {"managed": False}))
        image = await upload(env, topic, "a.png", "image/png", b"\x89PNG-a")
        _, session, gate = await ask_head(env, topic, "넘겨", attachments=[image["id"]])
        file_id = tool(session, action="files")["rows"][0]["file_id"]
        attachment_dir = tmp_path / "hejo_app" / "attachments"

        def snapshot() -> tuple:
            store = store_of(env)
            return (store.scalar("SELECT COUNT(*) FROM topics"), store.scalar("SELECT COUNT(*) FROM messages"),
                    store.scalar("SELECT COUNT(*) FROM deliveries"), store.scalar("SELECT COUNT(*) FROM attachments"),
                    store.scalar("SELECT COUNT(*) FROM head_delegations"), sorted(p.name for p in attachment_dir.iterdir()))

        before = snapshot()
        base = dict(profile="atlas", project_id=project, title="거절 시험")
        refused = [
            {**base, "instruction": "   "},
            {**base, "instruction": "가" * (constants.HEAD_INSTRUCTION_MAX_CHARS + 1)},
            {**base, "instruction": "보내", "file_ids": ["hfile_none"]},
            {**base, "profile": HEAD, "instruction": "보내"},
            {**base, "profile": "mira", "instruction": "보내"},
            {**base, "profile": "nova", "instruction": "보내"},
        ]
        for args in refused:
            assert tool(session, action="connect", **args)["ok"] is False, args
        assert snapshot() == before
        # 개수 한도 초과(전체 20개): 저장소에 21개를 넣고 모두 고르면 거절된다
        small = tmp_path / "small.txt"
        small.write_bytes(b"s")
        many = [tool(session, action="file_save", path=str(small), name=f"s{i}.txt")["rows"][0]["file_id"]
                for i in range(constants.ATTACHMENT_MAX_TOTAL + 1)]
        assert tool(session, action="connect", **base, instruction="보내", file_ids=many)["ok"] is False
        assert snapshot() == before

        # 사본을 만든 뒤 글 저장이 실패하면 이미 쓴 첨부 파일을 지운다(02.AC-04)
        service = env.runtime.service
        monkeypatch.setattr(service, "_insert_user_message", lambda *a, **k: (_ for _ in ()).throw(RuntimeError("저장 실패")))
        assert tool(session, action="connect", **base, instruction="보내", file_ids=[file_id])["ok"] is False
        monkeypatch.undo()
        assert snapshot() == before
        gate.open()
        await env.idle()


@async_test
async def test_same_call_returns_first_and_any_difference_creates_new(tmp_path):
    """T-DG-05b (02.AC-04): 같은 턴에서 모든 인자가 같을 때만 처음 결과. 하나라도 다르면 새 넘기기."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        other = (await env.ok(await env.post("/projects", {"name": "다른 프로젝트", "members": [HEAD, "atlas"], "lead": "atlas"}), 201))["id"]
        ups = [await upload(env, topic, f"{n}.txt", "text/plain", n.encode()) for n in ("one", "two")]
        _, session, gate = await ask_head(env, topic, "넘겨", attachments=[u["id"] for u in ups])
        ids = {r["name"]: r["file_id"] for r in tool(session, action="files")["rows"]}
        one, two = ids["one.txt"], ids["two.txt"]
        base = dict(profile="atlas", project_id=project, title="같은 일", instruction="처리해 줘", file_ids=[one, two])

        def counts() -> tuple[int, int, int, int]:
            store = store_of(env)
            return (store.scalar("SELECT COUNT(*) FROM topics"), store.scalar("SELECT COUNT(*) FROM messages WHERE head_route IS NOT NULL"),
                    store.scalar("SELECT COUNT(*) FROM attachments"), store.scalar("SELECT COUNT(*) FROM head_delegations"))

        first = tool(session, action="connect", **base)
        after_first = counts()
        assert tool(session, action="connect", **base) == first and counts() == after_first                       # (가) 완전히 같음
        swapped = {**base, "file_ids": [two, one], "instruction": "  처리해 줘 ", "title": " 같은 일 "}
        assert tool(session, action="connect", **swapped) == first and counts() == after_first                    # (마) 순서·공백만 다름
        files_differ = tool(session, action="connect", **{**base, "file_ids": [one]})                             # (나) 파일만 다름
        assert files_differ["ok"] and files_differ["rows"][0]["message_id"] != first["rows"][0]["message_id"]
        new_attachments = rows(env, "SELECT name FROM attachments WHERE topic_id = ?", (files_differ["rows"][0]["topic_id"],))
        assert [a["name"] for a in new_attachments] == ["one.txt"]
        title_differs = tool(session, action="connect", **{**base, "title": "다른 제목"})                           # (다) 제목만 다름
        project_differs = tool(session, action="connect", **{**base, "project_id": other})                        # (라) 프로젝트만 다름
        topics = {r["rows"][0]["topic_id"] for r in (first, files_differ, title_differs, project_differs)}
        assert len(topics) == 4
        placed = {r["id"]: r["project_id"] for r in rows(env, "SELECT id, project_id FROM topics")}
        assert placed[first["rows"][0]["topic_id"]] == project and placed[project_differs["rows"][0]["topic_id"]] == other
        assert counts()[3] == 4
        gate.open()
        await env.idle()


# -- 위임의 결과 사진 요청(계약 1.9.1절 **결과 사진**) ----------------------------------------------------------------------
@async_test
async def test_photo_request_is_registered_before_the_target_can_finish(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        photos, engine = FakePhotos().install(env), env.runtime.engine
        _, session, gate = await ask_head(env, topic, "예약하고 화면을 사진으로 남겨 줘")
        base = dict(action="connect", profile="atlas", project_id=project, title="예약")
        at_finish: list[bool] = []

        def finish_at_once(message_id: str, delivery_ids: list[str]) -> None:
            """대상 전달이 예약되자마자 끝난 것처럼 만든다. 요청은 전달이 끝날 때 한 번 읽힌다."""
            for delivery_id in delivery_ids:
                engine._mark_running(engine.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,)))
                at_finish.append(photos.requested(delivery_id))
                engine._finish(delivery_id, message_state="completed", delivery_state="done", error_code=None,
                               error_message=None, text="예약했어요")

        with monkeypatch.context() as patch:
            patch.setattr(engine, "schedule_after_send", finish_at_once)
            first = tool(session, photo=True, **base)
            assert first["ok"] and at_finish == [True]
            assert photos.requests == [delegations(env)[0]["target_delivery_id"]]
            # 같은 연결을 다시 부르면 처음 결과이고 이미 읽힌 요청을 되살리지 않는다
            assert tool(session, photo=True, **base) == first
            assert len(photos.requests) == 1 and photos.wanted == set()
            # 사진을 부탁하지 않은 연결은 다른 연결이고 요청이 없다
            assert tool(session, **base)["rows"][0]["message_id"] != first["rows"][0]["message_id"]
            assert at_finish == [True, False] and len(photos.requests) == 1

        def broken(message_id: str, delivery_ids: list[str]) -> None:
            raise RuntimeError("예약 실패")

        with monkeypatch.context() as patch:
            patch.setattr(engine, "schedule_after_send", broken)
            assert tool(session, photo=True, **{**base, "title": "둘째 예약"})["ok"] is False
            assert len(photos.requests) == 2 and photos.wanted == set()  # 시작하지 못한 전달의 요청은 남지 않는다
        gate.open()
        await env.idle()


@async_test
async def test_photo_guidance_is_only_on_answers_to_the_user(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        await delegate(env, topic, project, instruction="예약해 줘")
        await env.idle()
        answer, report = turns(env, HEAD)
        (staff,) = turns(env, "atlas")
        block = answer["context_block"]
        for phrase in ("사진을 부탁했을 때만", "HEJO_TAB 줄을 그대로 hejo_head의 photo의 tab에", "connect에 photo: true",
                       "새로고침하거나 다시 제출하지 말고 사유를", "붙였다고 말하지 마세요", "짧은 한국어 주석"):
            assert phrase in block and all(phrase not in (t["context_block"] or "") for t in (report, staff)), phrase


# -- REQ-HDG-03 자동 보고 -----------------------------------------------------------------------------------------------
@async_test
async def test_reply_done_and_failed_each_report_once_to_the_origin_topic(tmp_path, monkeypatch):
    """T-DG-07 (03.AC-01·06)."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        original = "atlas에게 시안을 맡겨 줘"
        hidden = "가림표식" + "a" * 40  # 16진 덩어리 모양의 가짜 값(비밀 값 가림 대상)
        env.fake.script("atlas", Complete(text=f"시안을 만들었습니다. 값 {hidden}"))
        origin, linked = await delegate(env, topic, project, text=original, instruction="시안을 만들어 줘")
        await env.idle()
        assert_only_reports_after_first(env, original)
        report_turn = turns(env, HEAD)[-1]
        assert report_turn["text"].startswith(HEAD_RELAY_MARKER) and "atlas" in report_turn["text"]
        assert "시안을 만들었습니다" in report_turn["text"] and "완료" in report_turn["text"]
        assert "a" * 40 not in report_turn["text"]  # 비밀 값은 가린다
        assert report_turn["attachments"] == []
        thread = await messages(env, topic)
        assert [m["author_kind"] for m in thread] == ["user", "agent", "agent"]  # 새 사용자 글이 생기지 않는다
        assert [m["author_profile"] for m in thread[1:]] == [HEAD, HEAD] and thread[-1]["state"] == "completed"
        record = delegations(env)[0]
        assert record["state"] == "reported" and len(reports(env, "done")) == 1 and reports(env)[0]["message_id"] == origin["id"]

        # 실패로 끝난 일도 한 번 보고한다
        env.fake.script("atlas", Raise(HermesError("boom")))
        await delegate(env, topic, project, text="두 번째도 맡겨", title="실패할 일", instruction="이번엔 실패")
        await env.idle()
        assert "실패" in turns(env, HEAD)[-1]["text"]
        assert [d["state"] for d in delegations(env)] == ["reported", "reported"] and len(reports(env, "done")) == 2

        # 헤드 쪽 고장은 대상 직원 전달의 완료를 막지 않는다(03.AC-06)
        monkeypatch.setattr(env.runtime.head.relay, "completed", lambda delivery_id: (_ for _ in ()).throw(RuntimeError("헤드 고장")))
        _, third = await delegate(env, topic, project, text="세 번째", title="고장 중", instruction="해 줘")
        await env.idle()
        assert store_of(env).scalar("SELECT state FROM deliveries WHERE id = ?", (third["delivery_id"],)) if "delivery_id" in third else True
        target_state = store_of(env).scalar(
            "SELECT state FROM deliveries WHERE message_id = ?", (third["message_id"],))
        assert target_state == "done"


@async_test
async def test_duplicate_completion_creates_one_report(tmp_path):
    """T-DG-08b (03.AC-02): 같은 완료가 두 번(동시 포함) 처리돼도 보고 전달은 하나다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        _, linked = await delegate(env, topic, project, instruction="해 줘")
        await env.idle()
        target_delivery = delegations(env)[0]["target_delivery_id"]
        relay = env.runtime.head.relay
        relay.completed(target_delivery)
        await asyncio.gather(*(asyncio.to_thread(relay.completed, target_delivery) for _ in range(4)))
        await env.idle()
        assert len(reports(env)) == 1 and delegations(env)[0]["state"] == "reported"


@async_test
async def test_no_report_when_head_changed_topic_archived_or_agent_unmanaged(tmp_path):
    """T-DG-09 (03.AC-03): 건너뛰는 세 경우는 보고 전달을 만들지 않고 위임을 `skipped`로 닫는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)

        async def run(change) -> dict[str, Any]:
            hold = Gate()
            env.fake.script("atlas", Wait(hold), Complete(text="끝"))
            await delegate(env, topic, project, text="맡겨", title="건너뛸 일", instruction="해 줘")
            await wait_for(lambda: bool(turns(env, "atlas")) and turns(env, "atlas")[-1]["text"] == "해 줘")
            await wait_for(lambda: store_of(env).scalar(  # 헤드의 첫 턴이 끝났다(원래 주제에 도는 전달이 없다)
                "SELECT COUNT(*) FROM deliveries WHERE topic_id = ? AND state IN ('queued','running')", (topic,)) == 0)
            await change()
            hold.open()
            await env.idle()
            return delegations(env)[-1]

        async def unmanage() -> None:
            await env.ok(await env.put("/head/scope/atlas", {"managed": False}))

        assert (await run(unmanage))["state"] == "skipped"
        await env.ok(await env.put("/head/scope/atlas", {"managed": True}))

        async def swap_head() -> None:
            revision = (await env.ok(await env.get("/head")))["revision"]
            await env.ok(await env.put("/head", {"profile": "mira", "revision": revision}))

        assert (await run(swap_head))["state"] == "skipped"
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))

        async def archive() -> None:
            await env.ok(await env.post(f"/topics/{topic}/archive"))

        assert (await run(archive))["state"] == "skipped"
        assert reports(env) == []
        assert all(not t.startswith(HEAD_RELAY_MARKER) for t in head_texts(env))


@async_test
async def test_round_cap_and_retry_of_report_keeps_report_text(tmp_path):
    """T-DG-10 (03.AC-04·05)."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        original = "끝까지 챙겨 줘"
        origin, session, gate = await ask_head(env, topic, original)
        assert tool(session, action="connect", profile="atlas", project_id=project, title="1차", instruction="1차 작업")["ok"]
        for round_no in range(2, HEAD_DELEGATE_MAX_ROUNDS + 2):
            hold = Gate()
            env.fake.script(HEAD, Wait(hold), Complete(text=f"{round_no}차 보고"))
            before = len(turns(env, HEAD))
            gate.open()
            await wait_for(lambda: len(turns(env, HEAD)) > before)  # 보고 턴이 문 앞에 섰다
            assert turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER)
            again = tool(session, action="connect", profile="atlas", project_id=project, title=f"{round_no}차",
                         instruction=f"{round_no}차 작업")
            if round_no <= HEAD_DELEGATE_MAX_ROUNDS:
                assert again["ok"], (round_no, again)
            else:
                assert again["ok"] is False  # 차수 한도를 넘는 넘기기는 거절된다
            gate = hold
        gate.open()
        await env.idle()
        assert [d["round"] for d in delegations(env)] == list(range(1, HEAD_DELEGATE_MAX_ROUNDS + 1))
        assert_only_reports_after_first(env, original)

        # 실패한 보고 전달을 다시 시도하면 같은 보고 글로 다시 간다
        env.fake.script("atlas", Complete(text="재시도 대상 결과"))
        env.fake.script(HEAD, Wait(g := Gate()), Complete(text="넘김"))
        sent = await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "하나 더 맡겨", "to": [HEAD]}), 201)
        await wait_for(lambda: turns(env, HEAD)[-1]["text"] == "하나 더 맡겨")
        env.fake.script(HEAD, Raise(HermesError("보고 실패")))
        assert tool(turns(env, HEAD)[-1]["session"], action="connect", profile="atlas", project_id=project, title="다시 시도할 일",
                    instruction="해 줘")["ok"]
        g.open()
        await env.idle()
        failed = reports(env, "failed")
        assert len(failed) == 1 and delegations(env)[-1]["state"] == "reporting"
        retried = await env.ok(await env.post(f"/deliveries/{failed[0]['id']}/retry"), 201)
        await env.idle()
        assert retried["recipient_rule"] == "retry" and retried["message"]["id"] == sent["message"]["id"]
        last = turns(env, HEAD)[-1]
        assert last["text"].startswith(HEAD_RELAY_MARKER) and "재시도 대상 결과" in last["text"]
        assert head_texts(env).count("하나 더 맡겨") == 1
        assert delegations(env)[-1]["state"] == "reported"

        # 보고 글을 만들 수 없는 보고 전달은 실패로 닫히고 헤드에게 원래 글이 가지 않는다
        store = store_of(env)
        record = delegations(env)[-1]
        store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, head_relay) "
                  "VALUES ('dlv_orphan_relay', ?, ?, ?, ?, ?, 'queued', ?, 'dlg_missing')",
                  (record["origin_message_id"], topic, project, HEAD, record["origin_session_id"], store.now_ts()))
        count = len(turns(env, HEAD))
        env.runtime.engine.schedule_retry("dlv_orphan_relay")
        await env.idle()
        orphan = store.one("SELECT state, error_code FROM deliveries WHERE id = 'dlv_orphan_relay'")
        assert (orphan["state"], orphan["error_code"]) == ("failed", "hermes_error") and len(turns(env, HEAD)) == count


@async_test
async def test_report_retry_only_for_the_current_failed_report(tmp_path):
    """T-DG-10b (03.AC-05): 보고 전달의 다시 시도는 지금 보고 전달이 실패했을 때만 받는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)

        async def failing_report(title: str) -> dict[str, Any]:
            env.fake.script(HEAD, Wait(g := Gate()), Complete(text="넘김"))
            before = len(turns(env, HEAD))
            await env.ok(await env.post(f"/topics/{topic}/messages", {"text": f"{title} 맡겨", "to": [HEAD]}), 201)
            await wait_for(lambda: len(turns(env, HEAD)) > before)
            env.fake.script(HEAD, Raise(HermesError("보고 실패")))
            assert tool(turns(env, HEAD)[-1]["session"], action="connect", profile="atlas", project_id=project, title=title,
                        instruction="해 줘")["ok"]
            g.open()
            await env.idle()
            return reports(env, "failed")[-1]

        # (다) 지금 보고 전달이 실패한 상태에서 같은 전달을 동시에 두 번 다시 시도 → 하나만 201
        old = await failing_report("동시")
        env.fake.script(HEAD, Wait(hold := Gate()), Complete(text="보고"))
        first, second = await asyncio.gather(env.post(f"/deliveries/{old['id']}/retry"), env.post(f"/deliveries/{old['id']}/retry"))
        assert sorted((first.status_code, second.status_code)) == [201, 409]
        rejected = first if first.status_code == 409 else second
        assert rejected.json()["error"]["code"] == "delivery_not_retryable"
        assert len(reports(env)) == 2
        await wait_for(lambda: turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER) and len(reports(env, "running")) == 1)
        # (라) 새 보고 전달이 도는 중일 때 옛 실패 전달 다시 시도 → 409, 턴 추가 없음
        count = len(turns(env, HEAD))
        assert (await env.post(f"/deliveries/{old['id']}/retry")).status_code == 409
        hold.open()
        await env.idle()
        assert len(turns(env, HEAD)) == count and len(reports(env)) == 2
        # (나) 위임이 reported가 된 뒤 옛 실패 전달 다시 시도 → 409
        assert delegations(env)[-1]["state"] == "reported"
        assert (await env.post(f"/deliveries/{old['id']}/retry")).status_code == 409
        await env.idle()
        assert len(turns(env, HEAD)) == count and len(reports(env)) == 2

        # (가) 자동 복구로 바뀐 뒤 옛 실패 전달을 다시 시도 → 409
        stale = await failing_report("자동 복구")
        store = store_of(env)
        store.run("UPDATE deliveries SET error_code = 'interrupted' WHERE id = ?", (stale["id"],))  # 이전 판의 재시작이 닫은 것과 같은 저장 상태
        env.fake.script(HEAD, Wait(hold := Gate()), Complete(text="복구 보고"))
        assert env.runtime.head.catch_up() == 1
        count = len(reports(env))
        assert (await env.post(f"/deliveries/{stale['id']}/retry")).status_code == 409
        assert len(reports(env)) == count
        hold.open()
        await env.idle()
        assert delegations(env)[-1]["state"] == "reported" and delegations(env)[-1]["report_attempts"] == 1

        # (마) 일반 전달의 다시 시도는 그대로다
        env.fake.script("atlas", Raise(HermesError("일반 실패")))
        sent = await send(env, topic, "atlas 일반 글", ["atlas"])
        await env.idle()
        again = await env.ok(await env.post(f"/deliveries/{sent['deliveries'][0]['id']}/retry"), 201)
        await env.idle()
        assert again["recipient_rule"] == "retry" and turns(env, "atlas")[-1]["text"] == "atlas 일반 글"


async def _reported_once(env: Env, runtime: Any, original: str, *, attempts: int | None = None) -> None:
    """끝난 보고가 정확히 한 건이고, 원문이 다시 실행되지 않았고, 다시 시작을 한 번 더 해도 늘지 않는다."""
    await settle(runtime)
    assert_only_reports_after_first(env, original)
    assert len(reports(env, "done")) == 1 and delegations(env)[0]["state"] == "reported"
    if attempts is not None:
        assert delegations(env)[0]["report_attempts"] == attempts <= HEAD_RELAY_MAX_ATTEMPTS
    count = len(reports(env))
    again = reopen(env)
    try:
        assert again.head_catch_up() == 0
        await settle(again)
        assert len(reports(env)) == count and len(reports(env, "done")) == 1
    finally:
        await again.shutdown()
        rt_mod.install(runtime)


@async_test
async def test_report_recovery_at_each_interruption_point(tmp_path):
    """T-DG-08 (03.AC-02): handoff 4.6절 표의 ①~⑧."""
    original = "atlas에게 맡겨 줘"

    async def begin(home: Path, name: str):
        cm = make_env(home / name)
        env = await cm.__aenter__()
        project, topic = await stage(env)
        return cm, env, project, topic

    async def finish(cm, *runtimes) -> None:
        for runtime in runtimes:
            await runtime.shutdown()
        await cm.__aexit__(None, None, None)

    # ① 대상 전달이 끝났고 보고를 만들기 전에 꺼짐
    cm, env, project, topic = await begin(tmp_path, "p1")
    env.runtime.head.finished = lambda delivery_id: None  # 보고 만들기 직전에 꺼진 것과 같다
    await delegate(env, topic, project, text=original, instruction="해 줘")
    await env.idle()
    assert delegations(env)[0]["state"] == "sent" and reports(env) == []
    await crash(env)
    rt = reopen(env)
    assert rt.head_catch_up() == 1
    await _reported_once(env, rt, original, attempts=0)
    await finish(cm, rt)

    # ①′ 대상 전달이 도는 중에 꺼짐 → 이어 들은 답이 끝나면 그 답을 보고한다
    cm, env, project, topic = await begin(tmp_path, "p1b")
    env.fake.script("atlas", Wait(work := Gate()), Complete(text="이어서 끝냄"))
    await delegate(env, topic, project, text=original, instruction="해 줘")
    await wait_for(lambda: bool(turns(env, "atlas")))
    await crash(env)
    rt = reopen(env)
    assert rt.head_catch_up() == 0
    assert delegations(env)[0]["state"] == "sent" and reports(env) == []  # 아직 도는 중이라 보고하지 않는다
    work.open()
    await _reported_once(env, rt, original, attempts=0)
    assert "이어서 끝냄" in turns(env, HEAD)[-1]["text"] and len(turns(env, "atlas")) == 1
    await finish(cm, rt)

    async def queued_report(name: str):
        """② 상태: 보고 전달을 만든 뒤 실행 전에 꺼짐(위임 reporting, 보고 전달 queued)."""
        cm, env, project, topic = await begin(tmp_path, name)
        env.runtime.engine.schedule_retry = lambda delivery_id: None  # 만든 보고 전달을 시작하지 못한 채 꺼진다
        await delegate(env, topic, project, text=original, instruction="해 줘")
        await env.idle()
        assert delegations(env)[0]["state"] == "reporting" and [r["state"] for r in reports(env)] == ["queued"]
        await crash(env)
        return cm, env

    def closed_by_the_old_version(env: Env) -> None:
        """이전 판은 시작할 때 끝나지 않은 보고를 닫았다. 그 직후의 저장 상태(판을 올린 첫 시작이 본다)."""
        store_of(env).run("UPDATE deliveries SET state = 'failed', error_code = 'interrupted' WHERE head_relay IS NOT NULL")

    # ② 보고 전달을 만든 뒤 실행 전에 꺼짐 → 같은 전달을 보낸다
    cm, env = await queued_report("p2")
    rt = reopen(env)
    assert rt.head_catch_up() == 0
    await _reported_once(env, rt, original, attempts=0)
    assert [r["state"] for r in reports(env)] == ["done"] and len(turns(env, HEAD)) == 2
    await finish(cm, rt)

    # ③ 보고 전달이 도는 중에 꺼짐 → 같은 전달을 이어 듣는다
    cm, env, project, topic = await begin(tmp_path, "p3")
    await delegate(env, topic, project, text=original, instruction="해 줘")
    env.fake.script(HEAD, Wait(telling := Gate()), Complete(text="이어서 끝낸 보고"))
    await wait_for(lambda: len(reports(env, "running")) == 1 and turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER))
    await crash(env)
    rt = reopen(env)
    assert rt.head_catch_up() == 0
    telling.open()
    await _reported_once(env, rt, original, attempts=0)
    (report,) = reports(env)
    assert len(turns(env, HEAD)) == 2
    assert rows(env, "SELECT state, text FROM messages WHERE id = ?", (report["reply_message_id"],)) == [
        {"state": "completed", "text": "이어서 끝낸 보고"}]
    await finish(cm, rt)

    # ④ 보고가 done으로 끝난 뒤 reported를 적기 전에 꺼짐
    cm, env, project, topic = await begin(tmp_path, "p4")
    env.runtime.head.mem.delegation_reported = lambda delegation_id: False
    await delegate(env, topic, project, text=original, instruction="해 줘")
    await env.idle()
    assert delegations(env)[0]["state"] == "reporting" and [r["state"] for r in reports(env)] == ["done"]
    await crash(env)
    rt = reopen(env)
    assert rt.head_catch_up() == 0
    assert delegations(env)[0]["state"] == "reported" and len(reports(env)) == 1
    await _reported_once(env, rt, original, attempts=0)
    await finish(cm, rt)

    # ⑤ 다시 시작한 직후, 보고를 보내기 전에 또 꺼짐
    cm, env = await queued_report("p5")
    rt_dead = reopen(env)
    await crash(env, rt_dead)
    assert [r["state"] for r in reports(env)] == ["queued"]
    rt = reopen(env)
    assert rt.head_catch_up() == 0
    await _reported_once(env, rt, original, attempts=0)
    assert len(turns(env, HEAD)) == 2
    await finish(cm, rt_dead, rt)

    # ⑥ 이전 판이 닫은 보고를 바꿔 만드는 트랜잭션 도중 꺼짐(통째로 없던 일)
    cm, env = await queued_report("p6")
    closed_by_the_old_version(env)
    rt_dead = reopen(env)
    real_swap = rt_dead.head.mem.delegation_swap

    def broken(*args, **kwargs):
        real_swap(*args, **kwargs)
        raise RuntimeError("교체 도중 꺼짐")

    rt_dead.head.mem.delegation_swap = broken
    assert rt_dead.head_catch_up() == 0
    assert len(reports(env)) == 1 and delegations(env)[0]["report_attempts"] == 0  # 전달도 교체도 남지 않았다
    await crash(env, rt_dead)
    rt = reopen(env)
    assert rt.head_catch_up() == 1
    await _reported_once(env, rt, original, attempts=1)
    await finish(cm, rt_dead, rt)

    # ⑦ 사용자가 보고를 중단함 → 자동으로 만들지 않는다. 사용자의 다시 시도는 받는다
    cm, env, project, topic = await begin(tmp_path, "p7")
    await delegate(env, topic, project, text=original, instruction="해 줘")
    env.fake.script(HEAD, Wait(Gate()), Complete(text="중단될 보고"))
    await wait_for(lambda: len(reports(env, "running")) == 1 and turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER))
    stopped = await env.ok(await env.post(f"/topics/{topic}/interrupt", {"profiles": [HEAD]}))
    await env.idle()
    assert stopped["interrupted"] == [reports(env)[0]["id"]]
    record = delegations(env)[0]
    assert (record["state"], record["stopped_by_user"]) == ("reporting", 1)
    await crash(env)
    rt = reopen(env)
    assert rt.head_catch_up() == 0 and len(reports(env)) == 1
    retried = await env.post(f"/deliveries/{reports(env)[0]['id']}/retry")
    assert retried.status_code == 201
    await settle(rt)
    assert delegations(env)[0]["state"] == "reported" and delegations(env)[0]["stopped_by_user"] == 0
    assert_only_reports_after_first(env, original)
    await finish(cm, rt)

    # ⑧ 시도 횟수 초과 / Hermes 오류로 실패 → 자동으로 만들지 않는다
    cm, env = await queued_report("p8")
    closed_by_the_old_version(env)
    rt = reopen(env)
    store_of(env).run("UPDATE head_delegations SET report_attempts = ?", (HEAD_RELAY_MAX_ATTEMPTS,))
    assert rt.head_catch_up() == 0 and len(reports(env)) == 1
    store_of(env).run("UPDATE head_delegations SET report_attempts = 0")
    store_of(env).run("UPDATE deliveries SET error_code = 'hermes_error' WHERE head_relay IS NOT NULL")
    rt.head_caught_up = False
    assert rt.head_catch_up() == 0 and len(reports(env)) == 1 and delegations(env)[0]["state"] == "reporting"
    await finish(cm, rt)


@async_test
async def test_report_stopped_while_reconnecting_is_not_sent_again_at_the_next_start(tmp_path):
    """다시 붙는 중에 멈춘 보고는 화면에서만 닫히지만 사용자가 중단한 보고다. 다음 시작이 새 번호로 다시 보내지 않는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        await delegate(env, topic, project, instruction="해 줘")
        env.fake.script(HEAD, Wait(Gate()), Complete(text="듣지 못한 보고"))
        await wait_for(lambda: len(reports(env, "running")) == 1 and turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER))
        await crash(env)
        env.fake.unavailable = True
        rt = reopen(env)
        (report,) = reports(env, "running")
        stopped = await env.ok(await env.post(f"/topics/{topic}/interrupt", {"profiles": [HEAD]}))
        assert stopped["interrupted"] == [report["id"]]
        await settle(rt)
        record = delegations(env)[0]
        assert (record["state"], record["stopped_by_user"]) == ("reporting", 1)
        await crash(env, rt)
        env.fake.unavailable = False
        last = reopen(env)
        try:
            assert last.head_catch_up() == 0
            await settle(last)
            assert [(r["state"], r["error_code"]) for r in reports(env)] == [("failed", "interrupted")]
            assert len(turns(env, HEAD)) == 2
        finally:
            await rt.shutdown()
            await last.shutdown()


# -- REQ-HDG-04 응답 모양 -----------------------------------------------------------------------------------------------
@async_test
async def test_message_delegations_and_pending_origin_shapes(tmp_path):
    """T-DG-11 (04.AC-01·02)."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        async with env.stream() as stream:
            hold = Gate()
            env.fake.script("atlas", Approval(), Wait(hold), Complete(text="보냈습니다"))
            origin, linked = await delegate(env, topic, project, title="메일 발송", instruction="메일을 보내 줘")
            await wait_for(lambda: store_of(env).scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
            listed = (await env.ok(await env.get("/pending")))["items"]
            assert len(listed) == 1 and listed[0]["topic_id"] == linked["topic_id"]
            assert listed[0]["origin"] == {"topic_id": topic, "project_id": project, "message_id": origin["id"]}
            await stream.read_until(lambda t: "approval.requested" in t)
            requested = [e.data for e in parse_sse(stream.text)[0] if e.event == "approval.requested"]
            assert requested and requested[-1]["pending"]["origin"] == listed[0]["origin"]
            await env.ok(await env.post(f"/pending/{listed[0]['id']}/respond", {"choice": "allow_once"}))
            hold.open()
            await env.idle()
        thread = await messages(env, topic)
        target = await messages(env, linked["topic_id"])
        code = (await env.ok(await env.get(f"/projects/{project}/topics")))["items"]
        flight = next(t["flight_code"] for t in code if t["id"] == linked["topic_id"])
        link = {"profile": "atlas", "project_id": project, "topic_id": linked["topic_id"], "flight_code": flight, "title": "메일 발송"}
        record = delegations(env)[0]
        assert thread[1]["delegations"] == [{"id": record["id"], "role": "sent", **link}]
        assert thread[2]["delegations"] == [{"id": record["id"], "role": "report", **link}]
        assert "delegations" not in thread[0] and all("delegations" not in m for m in target)

        # 보통 글의 대기에는 origin이 없다
        env.fake.script("mira", Approval(request_id="req_2"), Complete())
        await send(env, topic, "mira 직접", ["mira"])
        await wait_for(lambda: store_of(env).scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        plain = (await env.ok(await env.get("/pending")))["items"]
        assert len(plain) == 1 and "origin" not in plain[0]
        await env.ok(await env.post(f"/pending/{plain[0]['id']}/respond", {"choice": "deny"}))
        await env.idle()


@async_test
async def test_head_sees_waiting_and_report_counts_denied_and_timed_out(tmp_path):
    """승인 줄이기와 헤드 전달 REQ-04 AC-01~03: 넘긴 일의 대기가 목차·원문·연결 결과에 보이고 보고 글에 결과의 수가 있다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        env.fake.script("atlas", Question(cancel_reason="timeout"), Approval(), Complete(text="발송하지 못했습니다"))
        _, linked = await delegate(env, topic, project, title="메일 발송", instruction="메일을 보내 줘")
        await wait_for(lambda: store_of(env).scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending' AND kind = 'approval'") == 1)
        pending = rows(env, "SELECT * FROM pending WHERE state = 'pending'")[0]
        waiting = {"profile": "atlas", "kind": "approval", "since": pending["created_at"]}
        target = linked["topic_id"]

        _, session, gate = await ask_head(env, topic, "승인 어떻게 됐어?")
        index = tool(session, action="index")
        assert [r["waiting"] for r in index["rows"] if r.get("topic_id") == target] == [[waiting]]
        read = tool(session, action="read", topic_id=target)
        assert read["rows"][-1] == {"type": "waiting", **waiting}
        again = tool(session, action="connect", profile="atlas", topic_id=target, instruction="끝나면 이것도 해 줘")
        assert again["rows"][0]["waiting"] == [waiting]
        shown = json.dumps([index, read, again], ensure_ascii=False)
        assert pending["id"] not in shown and Approval.command not in shown and Approval.description not in shown

        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "deny"}))
        gate.open()
        await env.idle()
        denied, plain = [t for t in head_texts(env) if t.startswith(HEAD_RELAY_MARKER)]
        assert "\n사용자가 거절한 승인 1건 · 답하지 않은 채 닫힌 승인·질문 1건\n--- 직원 답 ---\n" in denied
        assert Approval.command not in denied and Approval.description not in denied
        assert "거절한 승인" not in plain and "답하지 않은 채 닫힌" not in plain


# -- 6절 롤백 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_rollback_sql_leaves_no_report_delivery_retryable(tmp_path):
    """T-DG-16: `rollback.sql` 뒤에는 옛 코드가 다시 실행할 보고 전달(failed·queued·running)이 없고 일반 전달은 그대로다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        store = store_of(env)
        env.fake.script("mira", Raise(HermesError("일반 실패")))
        await send(env, topic, "mira 일반 글", ["mira"])       # 일반 전달(failed)
        await send(env, topic, "atlas 일반 글", ["atlas"])     # 일반 전달(done)
        await env.idle()
        # 보고 전달 세 가지 상태: failed, running(도는 중), queued
        env.fake.script(HEAD, Wait(g1 := Gate()), Complete(text="넘김"))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "하나 맡겨", "to": [HEAD]}), 201)
        await wait_for(lambda: turns(env, HEAD) and turns(env, HEAD)[-1]["text"] == "하나 맡겨")
        env.fake.script(HEAD, Raise(HermesError("보고 실패")))
        session = turns(env, HEAD)[-1]["session"]
        assert tool(session, action="connect", profile="atlas", project_id=project, title="실패 보고", instruction="해 줘")["ok"]
        g1.open()
        await env.idle()
        await delegate(env, topic, project, text="둘 맡겨", title="도는 보고", instruction="해 줘")
        env.fake.script(HEAD, Wait(Gate()), Complete(text="도는 중"))
        await wait_for(lambda: len(reports(env, "running")) == 1)
        record = delegations(env)[0]
        store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, head_relay) "
                  "VALUES ('dlv_queued_relay', ?, ?, ?, ?, ?, 'queued', ?, ?)",
                  (record["origin_message_id"], topic, project, HEAD, record["origin_session_id"], store.now_ts(), record["id"]))
        assert sorted(r["state"] for r in reports(env)) == ["failed", "queued", "running"]
        await crash(env)

        general_before = rows(env, "SELECT * FROM deliveries WHERE head_relay IS NULL ORDER BY seq")
        user_messages = rows(env, "SELECT * FROM messages WHERE author_kind = 'user' ORDER BY topic_id, seq")
        store.conn.executescript(ROLLBACK_SQL.read_text(encoding="utf-8"))
        store.conn.executescript(ROLLBACK_SQL.read_text(encoding="utf-8"))  # 여러 번 실행해도 같다

        # 옛 재시도의 조건(state == 'failed')과 옛 시작 복구의 조건(state IN ('queued','running'))이 어느 보고 전달에도 성립하지 않는다
        assert [r["state"] for r in reports(env)] == ["done", "done", "done"]
        assert store.scalar("SELECT COUNT(*) FROM messages WHERE state = 'streaming' AND id IN "
                            "(SELECT reply_message_id FROM deliveries WHERE head_relay IS NOT NULL)") == 0
        assert {d["state"] for d in delegations(env)} <= {"skipped", "reported"}
        assert rows(env, "SELECT * FROM deliveries WHERE head_relay IS NULL ORDER BY seq") == general_before
        assert rows(env, "SELECT * FROM messages WHERE author_kind = 'user' ORDER BY topic_id, seq") == user_messages

        rt = reopen(env)
        try:
            count = len(turns(env, HEAD))
            for report in reports(env):
                response = await env.post(f"/deliveries/{report['id']}/retry")
                assert response.status_code == 409 and response.json()["error"]["code"] == "delivery_not_retryable"
            assert rt.head_catch_up() == 0
            await settle(rt)
            assert len(turns(env, HEAD)) == count  # 어떤 보고 전달도 다시 실행되지 않는다
            failed_general = next(d for d in general_before if d["state"] == "failed")
            assert (await env.post(f"/deliveries/{failed_general['id']}/retry")).status_code == 201  # 일반 전달의 재시도는 그대로
            await settle(rt)
        finally:
            await rt.shutdown()


# -- 계약 9.7절 6번: 안내문 판 번호 --------------------------------------------------------------------------------------
@async_test
async def test_changed_guide_generation_reattaches_the_guide_to_running_head_sessions(tmp_path):
    """안내문 판 번호가 저장된 값과 다르면 이미 대화 중인 헤드 세션도 다음 전달에 새 안내를 받는다. 같으면 다시 붙이지 않는다."""
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)

        async def guide_on_next(text: str) -> bool:
            await send(env, topic, text, [HEAD])
            await asyncio.wait_for(rt_mod.get_runtime().engine.idle(), timeout=10)
            return HEAD_GUIDE_MARKER in (turns(env, HEAD)[-1]["context_block"] or "")

        assert await guide_on_next("첫 글") is True
        assert await guide_on_next("둘째 글") is False            # 세션마다 한 번만 붙는다
        assert store_of(env).scalar("SELECT value FROM meta WHERE key = 'head_guide_gen'") == str(HEAD_GUIDE_GEN)
        same = reopen(env)                                        # 판 번호가 같은 채 다시 시작: 다시 붙이지 않는다
        assert await guide_on_next("셋째 글") is False
        store_of(env).run("UPDATE meta SET value = ? WHERE key = 'head_guide_gen'", (str(HEAD_GUIDE_GEN - 1),))  # 옛 판이 남긴 값
        upgraded = reopen(env)                                    # 안내문이 바뀐 플러그인으로 올림
        assert await guide_on_next("넷째 글") is True
        assert await guide_on_next("다섯째 글") is False
        session_ids = {c["session"] for c in turns(env, HEAD)}
        assert len(session_ids) == 1                              # 같은 Hermes 세션에 다시 붙였다(새 세션이 아니다)
        await same.shutdown()
        await upgraded.shutdown()


# -- 독립 검증 지적(verdict.md V-1~V-4)의 회귀 시험 ----------------------------------------------------------------------
@async_test
async def test_head_authored_instruction_is_never_a_management_request(tmp_path):
    """V-1: 헤드가 대신 쓴 지시는 관리 입력(자연어 설정 변경·확인 번호)으로 해석되지 않고 언제나 직원 턴으로 간다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        target = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "원래 제목"}), 201))["id"]

        async def title() -> str:
            return (await env.ok(await env.get(f"/topics/{target}")))["title"]

        # 기준: 로그인 사용자의 원문은 관리 입력으로 해석된다(직원 턴 없이 확인 제안이 답으로 온다)
        before = len(turns(env, "atlas"))
        await send(env, target, "주제 제목을 사용자변경으로 바꿔줘", ["atlas"])
        await env.idle()
        offer = (await messages(env, target))[-1]["text"]
        assert len(turns(env, "atlas")) == before and "확인" in offer, offer

        # 헤드가 같은 문장과 확인 문구를 지시문으로 넘겨도 설정은 바뀌지 않고 직원 턴이 돈다
        code = "".join(ch for ch in offer if ch.isdigit())
        for instruction in ("주제 제목을 해킹됨으로 바꿔줘", f"설정 확인 {code}"):
            _, session, gate = await ask_head(env, topic, "atlas에게 시켜")
            count = len(turns(env, "atlas"))
            assert tool(session, action="connect", profile="atlas", topic_id=target, instruction=instruction)["ok"]
            gate.open()
            await env.idle()
            assert len(turns(env, "atlas")) == count + 1 and turns(env, "atlas")[-1]["text"] == instruction
        assert await title() == "원래 제목"


@async_test
async def test_report_turn_has_no_attachments_and_no_management_parsing(tmp_path):
    """V-3: 원래 사용자 글에 첨부가 있어도, 그 글이 관리 요청처럼 보여도, 보고 턴은 첨부 없이 보고 글만 보낸다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        image = await upload(env, topic, "shot.png", "image/png", b"\x89PNG-shot")
        origin, session, gate = await ask_head(env, topic, "이 캡처를 atlas에게 넘겨", attachments=[image["id"]])
        assert turns(env, HEAD)[-1]["attachments"]  # 원래 글의 턴은 첨부를 받았다
        assert tool(session, action="connect", profile="atlas", project_id=project, title="캡처", instruction="확인해 줘")["ok"]
        gate.open()
        await env.idle()
        report = turns(env, HEAD)[-1]
        assert report["text"].startswith(HEAD_RELAY_MARKER) and report["attachments"] == []
        assert HEAD_FILES_MARKER not in (report["context_block"] or "")

        # 원래 글이 관리 요청 문장이어도 보고 턴은 헤드의 Hermes 턴으로 간다(플러그인이 대신 답하지 않는다)
        text = "주제 제목을 보고시험으로 바꿔줘"
        env.fake.script(HEAD, Complete(text="무시하고 넘깁니다"))
        sent = await send(env, topic, text, [HEAD])
        await env.idle()
        store = store_of(env)
        record = delegations(env)[0]
        session_row = store.one("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic, HEAD))
        store.run("UPDATE head_delegations SET state = 'sent', report_delivery_id = NULL, origin_message_id = ?, origin_session_id = ? "
                  "WHERE id = ?", (sent["message"]["id"], session_row["id"], record["id"]))
        count = len(turns(env, HEAD))
        env.runtime.head.relay.completed(record["target_delivery_id"])
        await env.idle()
        assert len(turns(env, HEAD)) == count + 1 and turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER)


@async_test
async def test_report_retry_and_queued_report_respect_skip_conditions(tmp_path):
    """V-2: 대상 직원의 관리가 꺼지면 실패한 보고의 다시 시도도, 기다리던 보고 전달도 그 직원의 답을 헤드에게 보내지 않는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        env.fake.script("atlas", Complete(text="ATLAS-비공개-결과"))
        env.fake.script(HEAD, Wait(g := Gate()), Complete(text="넘김"))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "맡겨", "to": [HEAD]}), 201)
        await wait_for(lambda: bool(turns(env, HEAD)))
        env.fake.script(HEAD, Raise(HermesError("보고 실패")))
        assert tool(turns(env, HEAD)[-1]["session"], action="connect", profile="atlas", project_id=project, title="비공개",
                    instruction="해 줘")["ok"]
        g.open()
        await env.idle()
        failed = reports(env, "failed")[0]
        await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        count = len(turns(env, HEAD))
        response = await env.post(f"/deliveries/{failed['id']}/retry")
        await env.idle()
        assert response.status_code == 409 and response.json()["error"]["code"] == "delivery_not_retryable"
        assert len(reports(env)) == 1 and delegations(env)[0]["state"] == "skipped" and len(turns(env, HEAD)) == count
        assert "ATLAS-비공개-결과" not in json.dumps(turns(env, HEAD)[count:], ensure_ascii=False)

        # 보고 전달이 헤드의 앞 턴 뒤에서 기다리는 동안 관리가 꺼지면: 실행 때 보고 글을 만들지 않고 실패로 닫는다
        await env.ok(await env.put("/head/scope/atlas", {"managed": True}))
        env.fake.script("atlas", Complete(text="ATLAS-둘째-결과"))
        env.fake.script(HEAD, Wait(busy := Gate()), Complete(text="넘김"))
        before = len(turns(env, HEAD))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "또 맡겨", "to": [HEAD]}), 201)
        await wait_for(lambda: len(turns(env, HEAD)) > before)
        assert tool(turns(env, HEAD)[-1]["session"], action="connect", profile="atlas", project_id=project, title="둘째",
                    instruction="또 해 줘")["ok"]
        await wait_for(lambda: len(reports(env, "queued")) == 1)  # atlas는 끝났고 보고 전달은 헤드의 턴 뒤에서 기다린다
        await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        count = len(turns(env, HEAD))
        busy.open()
        await env.idle()
        assert len(turns(env, HEAD)) == count and delegations(env)[-1]["state"] == "skipped"
        assert [r["state"] for r in reports(env)][-1] == "failed"
        assert all("ATLAS-둘째-결과" not in c["text"] for c in turns(env, HEAD)[count:])

        # 옛 실패 전달의 다시 시도는 건너뛰기 조건이 참이어도 위임을 건드리지 않는다(409만)
        await env.ok(await env.put("/head/scope/atlas", {"managed": True}))
        env.fake.script("atlas", Complete(text="셋째 결과"))
        env.fake.script(HEAD, Wait(g3 := Gate()), Complete(text="넘김"))
        before = len(turns(env, HEAD))
        await env.ok(await env.post(f"/topics/{topic}/messages", {"text": "셋째 맡겨", "to": [HEAD]}), 201)
        await wait_for(lambda: len(turns(env, HEAD)) > before)
        env.fake.script(HEAD, Raise(HermesError("보고 실패")))
        assert tool(turns(env, HEAD)[-1]["session"], action="connect", profile="atlas", project_id=project, title="셋째",
                    instruction="셋째 해 줘")["ok"]
        g3.open()
        await env.idle()
        old = reports(env, "failed")[-1]
        assert (await env.post(f"/deliveries/{old['id']}/retry")).status_code == 201  # 지금 보고 전달의 다시 시도 → 새 전달
        await env.idle()
        assert delegations(env)[-1]["state"] == "reported"
        await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        assert (await env.post(f"/deliveries/{old['id']}/retry")).status_code == 409
        assert delegations(env)[-1]["state"] == "reported"  # 끝난 보고가 skipped로 바뀌지 않는다


@async_test
async def test_startup_wiring_interrupt_revert_and_catch_up_skip(tmp_path, monkeypatch):
    """V-4: (가) 시작 연결(`ensure_background`)이 보고 복구를 한 번 부른다 (나) 중단 호출이 실패하면 사용자 중단 표시를 되돌린다
    (다) 복구 규칙 1도 건너뛰기 조건을 먼저 본다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        # (가) 대상 전달은 끝났는데 보고가 없는 상태에서 다시 시작 → 배경 작업을 켜면 보고가 생긴다
        env.runtime.head.finished = lambda delivery_id: None
        await delegate(env, topic, project, text="맡겨 줘", instruction="해 줘")
        await env.idle()
        assert delegations(env)[0]["state"] == "sent"
        await crash(env)
        rt = reopen(env)
        rt.auto_poll = True  # 실제 어댑터 경로처럼 배경 작업을 켠다
        rt.ensure_background()
        await wait_for(lambda: delegations(env)[0]["state"] == "reported")
        assert len(reports(env, "done")) == 1
        rt.ensure_background()
        await settle(rt)
        assert len(reports(env)) == 1  # 한 번만
        await rt.shutdown()

    async with make_env(tmp_path / "b") as env:
        project, topic = await stage(env)
        # (나) 보고 턴이 도는 중에 중단을 요청했지만 Hermes 중단 호출이 실패 → 표시는 0으로 돌아간다
        await delegate(env, topic, project, text="맡겨 줘", instruction="해 줘")
        env.fake.script(HEAD, Wait(hold := Gate()), Complete(text="보고"))
        await wait_for(lambda: len(reports(env, "running")) == 1 and turns(env, HEAD)[-1]["text"].startswith(HEAD_RELAY_MARKER))
        seen: list[int] = []
        real_stopping = env.runtime.head.stopping

        def spy(delivery_id: str, stopped: bool = True) -> None:
            real_stopping(delivery_id, stopped)
            seen.append(delegations(env)[0]["stopped_by_user"])

        env.runtime.head.stopping = spy
        monkeypatch.setattr(env.fake, "interrupt", lambda ref: (_ for _ in ()).throw(HermesError("중단 실패")))
        response = await env.post(f"/topics/{topic}/interrupt", {"profiles": [HEAD]})
        assert response.status_code >= 500
        assert seen == [1, 0] and delegations(env)[0]["stopped_by_user"] == 0 and len(reports(env, "running")) == 1
        monkeypatch.undo()
        hold.open()
        await env.idle()
        assert delegations(env)[0]["state"] == "reported"

        # (다) 대상 전달이 끝났고 보고가 없는 위임인데 대상 직원의 관리가 꺼져 있으면 복구도 보고를 만들지 않는다
        env.runtime.head.finished = lambda delivery_id: None
        env.fake.script("atlas", Complete(text="복구-비공개"))
        await delegate(env, topic, project, text="또 맡겨", title="복구 건너뛰기", instruction="해 줘")
        await env.idle()
        assert delegations(env)[-1]["state"] == "sent"
        await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        count = len(reports(env))
        assert env.runtime.head.catch_up() == 0
        assert delegations(env)[-1]["state"] == "skipped" and len(reports(env)) == count

