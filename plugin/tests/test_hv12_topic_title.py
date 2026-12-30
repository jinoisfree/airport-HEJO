"""hejo-v1-2 REQ-HV12-02: 담당 직원이 주제 제목을 정한다(계약 9.5절, 10절 `topic_title_pending:<topic_id>`, 11.4절 11항).

시험 번호는 인계서(docs/changes/hejo-v1-2/handoff.md) 7절의 T-02-01~06이다. 가짜 Hermes의 `Delta`(조각을 원하는 대로 나눔)·
`Wait`(문이 열릴 때까지 멈춤)·`Complete(text=…)`(조각 없이 완료 본문만)·`Raise`(스트림 도중 실패)를 쓴다.
"""

from __future__ import annotations

import asyncio
from typing import Any

import pytest

from fake_hermes import Complete, Delta, Gate, Raise, Wait
from harness import async_test, make_env, wait_for, without_artifact_guide
from hejo_app.document_guide import GUIDE_TEXT as COMMON
from hejo_app import format_guide, topic_title
from hejo_app.constants import TITLE_MARK_SCAN_MAX_CHARS
from hejo_app.runner import HermesError
from hejo_app.topic_title import GUIDE_TEXT_CODED as GUIDE_TEXT, MARK_OPEN, pending_key, scan_mark, strip_mark
from test_stage10_resume import _customer_topic

MARK = "[[주제: 메일 정리]]"
BODY = "메일 세 통을 정리했어요.\n- 첫째\n- 둘째"


# -- 도우미 --------------------------------------------------------------------------------------------------------
async def make_project(env, members=("mira", "atlas"), lead: str | None = "mira", name="프로젝트") -> str:
    body: dict[str, Any] = {"name": name, "members": list(members)}
    if lead:
        body["lead"] = lead
    return (await env.ok(await env.post("/projects", body), 201))["id"]


async def start(env, pid: str, text: str = "메일 확인해 줘", **extra: Any) -> dict[str, Any]:
    return await env.ok(await env.post(f"/projects/{pid}/topics/start", {"text": text, **extra}), 201)


def drain(queue: asyncio.Queue) -> list[tuple[str, dict[str, Any]]]:
    out = []
    while not queue.empty():
        ev = queue.get_nowait()
        out.append((ev.type, ev.data))
    return out


def renamed(events) -> list[dict[str, Any]]:
    return [d for t, d in events if t == "topic.updated" and d["reason"] == "renamed"]


def deltas_of(events, message_id: str) -> list[dict[str, Any]]:
    return [d for t, d in events if t == "message.delta" and d["message_id"] == message_id]


def completed_of(events, message_id: str) -> list[dict[str, Any]]:
    return [d for t, d in events if t == "message.completed" and d["message"]["id"] == message_id]


def reply_of(env, delivery_id: str):
    return env.runtime.store.one(
        "SELECT m.* FROM messages m JOIN deliveries d ON d.reply_message_id = m.id WHERE d.id = ?", (delivery_id,))


def title_of(env, tid: str) -> str:
    return env.runtime.store.scalar("SELECT title FROM topics WHERE id = ?", (tid,))


def pending(env, tid: str) -> bool:
    return topic_title.is_pending(env.runtime.store, tid)


def has_title_guide(block: str | None) -> bool:
    return bool(block) and GUIDE_TEXT in block


def turns_of(env, profile: str | None = None) -> list[dict[str, Any]]:
    return [t for t in env.fake.calls_of("run_turn") if profile is None or t["profile"] == profile]


def no_mark_anywhere(events) -> bool:
    import json

    return all(MARK_OPEN not in json.dumps(d, ensure_ascii=False) for t, d in events if t != "topic.updated")


# -- T-02-01 안내가 붙는다/안 붙는다 ---------------------------------------------------------------------------------
@async_test
async def test_t02_01_guide_on_first_message_of_a_started_topic_and_after_format_guide(hermes_home):
    """첫 글(붙음, 서식 안내가 맨 앞이고 그 뒤 제목 안내). 첫 답에 표식이 없으면 둘째 글까지 붙고 셋째 글에는 안 붙는다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("표식 없이 답해요"), Complete())
        data = await start(env, pid)
        await env.idle()
        block = without_artifact_guide(turns_of(env)[0]["context_block"])
        assert block == f"{format_guide.GUIDE_TEXT}\n\n{COMMON}\n\n{GUIDE_TEXT}"  # 서식 → 공통 → 제목
        assert data["message"]["text"] == "메일 확인해 줘" and turns_of(env)[0]["text"] == "메일 확인해 줘"  # 본문에는 없다
        assert MARK_OPEN not in (await env.ok(await env.get(f"/topics/{data['topic']['id']}/messages")))["items"][0]["text"]
        for text in ("둘째 글", "셋째 글"):
            await env.ok(await env.post(f"/topics/{data['topic']['id']}/messages", {"text": text}), 201)
            await env.idle()
        assert [has_title_guide(turn["context_block"]) for turn in turns_of(env)] == [True, True, False]
        assert pending(env, data["topic"]["id"])  # 표식이 없었으므로 표시는 그대로


@async_test
async def test_t02_01_title_is_decided_on_the_second_message_when_the_first_answer_has_no_mark(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("표식 없이 답해요"), Complete())
        env.fake.script("mira", Delta(f"{MARK}\n{BODY}"), Complete())
        tid = (await start(env, pid))["topic"]["id"]
        await env.idle()
        second = await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "둘째 글"}), 201)
        await env.idle()
        assert reply_of(env, second["deliveries"][0]["id"])["text"] == BODY
        assert title_of(env, tid) == "메일 정리" and not pending(env, tid)


@pytest.mark.parametrize("heard", ["", "[[주제: 메", f"{MARK}\n메일"], ids=["nothing", "half_mark", "after_mark"])
@async_test
async def test_t02_01_restart_during_the_first_answer_still_sets_the_title(hermes_home, heard):
    """첫 답 도중 재시작: 표식 줄은 화면에 보이지 않고 제목이 들어간다."""
    gate = Gate()
    raw = f"{MARK}\n{BODY}"
    async with make_env(hermes_home) as env:
        fake = env.fake
        pid = await make_project(env)
        fake.script("mira", *([Delta(heard)] if heard else []), Wait(gate), Delta(raw[len(heard):]), Complete())
        data = await start(env, pid)
        await wait_for(lambda: turns_of(env) != [])
    async with make_env(hermes_home, fake=fake) as env:
        queue = env.runtime.bus.subscribe()
        gate.open()
        await env.idle()
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert (reply["state"], reply["text"]) == ("completed", BODY)
        assert title_of(env, data["topic"]["id"]) == "메일 정리" and not pending(env, data["topic"]["id"])
        assert no_mark_anywhere(drain(queue)) and len(turns_of(env)) == 1


@async_test
async def test_t02_01_guide_attached_even_when_format_guide_is_off(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/settings", {"format_guide": False}))
        pid = await make_project(env)
        await start(env, pid)
        await env.idle()
        assert without_artifact_guide(turns_of(env)[0]["context_block"]) == COMMON + "\n\n" + GUIDE_TEXT


@async_test
async def test_t02_01_guide_with_context_block_goes_between(hermes_home):
    """두 직원을 부른 첫 글: 맥락 블록이 있으면 제목 안내 뒤에 `\\n\\n`으로 붙는다(서식 안내는 맨 앞)."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        data = await start(env, pid, to=["mira", "atlas"])
        await env.idle()
        for turn in turns_of(env):
            assert without_artifact_guide(turn["context_block"]).startswith(f"{format_guide.GUIDE_TEXT}\n\n{COMMON}\n\n{GUIDE_TEXT}")
        assert data["topic"]["id"]


@async_test
async def test_t02_01_no_guide_on_retry_after_mark_cleared(hermes_home):
    """표시가 지워진 뒤의 첫 글 재시도에는 붙지 않는다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Raise(HermesError("가짜 실패")))
        data = await start(env, pid)
        await env.idle()
        tid, did = data["topic"]["id"], data["deliveries"][0]["id"]
        assert has_title_guide(turns_of(env)[0]["context_block"])
        await env.ok(await env.request("PATCH", f"/topics/{tid}", body={"title": "사용자 제목"}))
        assert not pending(env, tid)
        env.fake.script("mira", Delta(f"{MARK}\n{BODY}"), Complete())
        retry = await env.ok(await env.post(f"/deliveries/{did}/retry"), 201)
        await env.idle()
        assert not has_title_guide(turns_of(env)[1]["context_block"])
        assert reply_of(env, retry["deliveries"][0]["id"])["text"] == f"{MARK}\n{BODY}"  # 안내 없이 시작한 답은 손대지 않는다
        assert title_of(env, tid) == "사용자 제목"


@async_test
async def test_t02_01_no_guide_on_customer_topic(hermes_home):
    async with make_env(hermes_home) as env:
        _pid, tid = await _customer_topic(env)
        env.fake.script("mira", Delta(f"{MARK}\n답"), Complete())
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        assert not has_title_guide(turns_of(env)[0]["context_block"])
        assert not pending(env, tid)
        assert env.runtime.store.scalar(
            "SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'agent' ORDER BY seq DESC LIMIT 1", (tid,)) == f"{MARK}\n답"


@async_test
async def test_t02_01_no_guide_on_archived_topic(hermes_home):
    """보관된 주제: 표시가 있어도 붙이지 않는다(보관된 주제에서는 전달을 시작할 수 없으므로 판정 함수를 직접 본다)."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Raise(HermesError("가짜 실패")))
        data = await start(env, pid)
        await env.idle()
        tid = data["topic"]["id"]
        user_msg = env.runtime.store.one("SELECT * FROM messages WHERE id = ?", (data["message"]["id"],))
        assert topic_title.guide_needed(env.runtime.store, tid, user_msg) is True
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        assert pending(env, tid)
        assert topic_title.guide_needed(env.runtime.store, tid, user_msg) is False


@async_test
async def test_t02_01_no_guide_on_title_route_topic_with_same_first_text(hermes_home):
    """기존 `{title}` 방식으로 만든 주제: 첫 글이 제목과 글자까지 같아도 붙지 않고, 답의 표식도 손대지 않는다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        topic = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "메일 확인해 줘"}), 201)
        env.fake.script("mira", Delta(f"{MARK}\n{BODY}"), Complete())
        sent = await env.ok(await env.post(f"/topics/{topic['id']}/messages", {"text": "메일 확인해 줘"}), 201)
        await env.idle()
        assert not has_title_guide(turns_of(env)[0]["context_block"])
        assert reply_of(env, sent["deliveries"][0]["id"])["text"] == f"{MARK}\n{BODY}"
        assert title_of(env, topic["id"]) == "메일 확인해 줘"


def test_t02_01_guide_text_shape():
    lines = GUIDE_TEXT.split("\n")
    assert len(lines) <= 3 and lines[0].startswith("[HEJO 주제 안내]") and "[[주제:" in GUIDE_TEXT


# -- T-02-02 표식 순수 함수 표 -------------------------------------------------------------------------------------
@pytest.mark.parametrize("text, expected_text, expected_title", [
    ("[[주제: 메일 정리]]\n본문", "본문", "메일 정리"),                                   # 정상
    ("\n\n  [[주제: 메일 정리]]\n본문", "본문", "메일 정리"),                              # 앞 빈 줄·공백
    ("[[주제: 메일 정리\n본문 ]]", "[[주제: 메일 정리\n본문 ]]", None),                     # 같은 줄에 ]] 없음
    ("[[주제: " + "가" * 200 + "]]\n본문", "[[주제: " + "가" * 200 + "]]\n본문", None),    # 200자 안에 ]] 없음
    ("[[주제:   ]]\n본문", "본문", ""),                                                  # 빈 제목: 줄은 떼고 제목은 비어 있다
    ("[[주제: " + "나" * 130 + "]]\n본문", None, "나" * 120),                              # 120자 초과 → 앞 120자
    ("[[주제: 메일 정리]]  \n\n\n\n본문\n\n끝", "본문\n\n끝", "메일 정리"),                   # 표식 뒤 공백·빈 줄 여러 개
    ("안녕하세요.\n[[주제: 메일 정리]]\n본문", "안녕하세요.\n[[주제: 메일 정리]]\n본문", None),  # 본문 중간의 [[주제:
    ("[[주제: 메일 정리]] 바로 답", "바로 답", "메일 정리"),                                  # 같은 줄의 ]] 뒤 공백까지 뗀다
    ("[주제: 메일 정리]]\n본문", "[주제: 메일 정리]]\n본문", None),                           # 모양이 다름
    ("[[주제: 메일 정리]]", "", "메일 정리"),                                              # 표식 줄만
])
def test_t02_02_mark_pure_function_table(text, expected_text, expected_title):
    stripped, title = strip_mark(text)
    if expected_text is not None:
        assert stripped == expected_text
    assert title == expected_title
    if expected_title is None:
        assert stripped == text  # 표식이 아니면 한 글자도 바뀌지 않는다


def test_t02_02_scan_limit_and_streaming_states():
    near = "[[주제: " + "가" * (TITLE_MARK_SCAN_MAX_CHARS - len("[[주제: ") - 2) + "]]"  # ]]가 정확히 200자 안에서 끝난다
    assert len(near) == TITLE_MARK_SCAN_MAX_CHARS and scan_mark(near + "\n본문", final=True).state == "mark"
    over = "[[주제: " + "가" * (TITLE_MARK_SCAN_MAX_CHARS - len("[[주제: ") - 1) + "]]"  # ]]의 둘째 글자가 201번째
    assert scan_mark(over + "\n본문", final=True).state == "none"
    assert scan_mark("", final=False).state == "pending"
    assert scan_mark("  \n", final=False).state == "pending"
    assert scan_mark("[[주", final=False).state == "pending"
    assert scan_mark("[[주", final=True).state == "none"
    assert scan_mark("[[주제: 제", final=False).state == "pending"
    assert scan_mark("안", final=False).state == "none"
    partial = scan_mark("[[주제: 제목]]\n", final=False)
    assert (partial.state, partial.title, partial.settled) == ("mark", "제목", False)  # 제목은 알았지만 뗄 범위는 아직
    settled = scan_mark("[[주제: 제목]]\n본", final=False)
    assert (settled.state, settled.settled, "[[주제: 제목]]\n본"[settled.end:]) == ("mark", True, "본")
    indented = scan_mark("[[주제: 제목]]\n  들여쓴 본문", final=True)
    assert "[[주제: 제목]]\n  들여쓴 본문"[indented.end:] == "  들여쓴 본문"  # 줄바꿈만 떼고 다음 줄의 들여쓰기는 남긴다


# -- T-02-03 입력 방식별 -------------------------------------------------------------------------------------------
@pytest.mark.parametrize("mode", ["one_chunk", "per_char", "complete_only"])
@async_test
async def test_t02_03_input_modes(hermes_home, mode):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        raw = f"{MARK}\n\n{BODY}"
        if mode == "one_chunk":
            env.fake.script("mira", Delta(raw), Complete())
        elif mode == "per_char":
            env.fake.script("mira", *[Delta(ch) for ch in raw], Complete())
        else:
            env.fake.script("mira", Complete(text=raw))
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        await env.idle()
        events = drain(queue)
        tid = data["topic"]["id"]
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert reply["text"] == BODY and reply["state"] == "completed"
        done = completed_of(events, reply["id"])
        assert len(done) == 1 and done[0]["message"]["text"] == BODY
        assert no_mark_anywhere(events)
        assert len(renamed(events)) == 1 and renamed(events)[0]["topic"]["title"] == "메일 정리"
        assert title_of(env, tid) == "메일 정리" and not pending(env, tid)
        deltas = deltas_of(events, reply["id"])
        if mode == "complete_only":
            assert deltas == []
        else:
            assert "".join(d["text"] for d in deltas) == BODY
            assert [d["index"] for d in deltas] == list(range(len(deltas)))
        # renamed는 완료보다 먼저 나간다
        kinds = [(t, d.get("reason")) for t, d in events]
        assert kinds.index(("topic.updated", "renamed")) < kinds.index(("message.completed", None))


@async_test
async def test_t02_03_answer_without_mark_is_untouched_char_by_char(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        raw = "  [주제 아님] 그냥 답이에요"
        env.fake.script("mira", *[Delta(ch) for ch in raw], Complete())
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        await env.idle()
        events = drain(queue)
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert reply["text"] == raw and "".join(d["text"] for d in deltas_of(events, reply["id"])) == raw
        assert renamed(events) == [] and pending(env, data["topic"]["id"]) and title_of(env, data["topic"]["id"]) == "메일 확인해 줘"


@async_test
async def test_review_whitespace_chunk_then_completion_text_with_mark_is_stripped_and_applied(hermes_home):
    """공백뿐인 조각만 오고 완료 본문에 표식이 있으면: 조각 쪽 판정이 나지 않았으므로 완료 본문에서 표식을 떼고 제목을 적용한다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("\n"), Complete(text="[[주제: X]]\n답"))
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        await env.idle()
        events = drain(queue)
        tid = data["topic"]["id"]
        reply = reply_of(env, data["deliveries"][0]["id"])
        done = completed_of(events, reply["id"])
        assert reply["text"] == "답" and len(done) == 1 and done[0]["message"]["text"] == "답"
        assert no_mark_anywhere(events)
        assert len(renamed(events)) == 1 and title_of(env, tid) == "X" and not pending(env, tid)


@async_test
async def test_review_whitespace_chunk_then_completion_text_without_mark_is_unchanged(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        raw = "그냥 답이에요\n둘째 줄"
        env.fake.script("mira", Delta("\n"), Complete(text=raw))
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        await env.idle()
        events = drain(queue)
        tid = data["topic"]["id"]
        reply = reply_of(env, data["deliveries"][0]["id"])
        done = completed_of(events, reply["id"])
        assert reply["text"] == raw and len(done) == 1 and done[0]["message"]["text"] == raw
        assert renamed(events) == [] and pending(env, tid) and title_of(env, tid) == "메일 확인해 줘"


# -- T-02-04 제목은 답이 끝나기 전에 바뀐다 -------------------------------------------------------------------------
@async_test
async def test_t02_04_title_changes_before_the_answer_completes(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        gate = Gate()
        env.fake.script("mira", Delta("[[주제: 새 제목]]\n본"), Wait(gate), Delta("문입니다"), Complete())
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        tid = data["topic"]["id"]
        seen: list[tuple[str, dict[str, Any]]] = []

        def renamed_seen() -> bool:
            seen.extend(drain(queue))
            return bool(renamed(seen))

        await wait_for(renamed_seen)
        assert renamed(seen)[0]["topic"]["title"] == "새 제목" and renamed(seen)[0]["takeoff"] is False
        assert renamed(seen)[0]["previous_status"] == "BOARDING"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["title"] == "새 제목"
        assert not any(t == "message.completed" for t, _ in seen)  # 아직 끝나지 않았다
        reply_id = reply_of(env, data["deliveries"][0]["id"])["id"]
        assert [d["text"] for d in deltas_of(seen, reply_id)] == ["본"]
        gate.open()
        await env.idle()
        seen.extend(drain(queue))
        assert reply_of(env, data["deliveries"][0]["id"])["text"] == "본문입니다"
        assert len(completed_of(seen, reply_id)) == 1 and len(renamed(seen)) == 1


# -- T-02-05 한 번만 적용 ------------------------------------------------------------------------------------------
async def _two_way(env, mira_steps, atlas_steps, text="메일 확인해 줘"):
    """mira·atlas 둘에게 보낸다. 둘 다 문에서 멈춘 채 턴이 시작되게 한 뒤(둘 다 안내가 붙음) mira 먼저, atlas 나중으로 흘린다."""
    pid = await make_project(env)
    gm, ga = Gate(), Gate()
    env.fake.script("mira", Wait(gm), *mira_steps)
    env.fake.script("atlas", Wait(ga), *atlas_steps)
    queue = env.runtime.bus.subscribe()
    data = await start(env, pid, text, to=["mira", "atlas"])
    await wait_for(lambda: len(turns_of(env)) == 2)
    assert all(has_title_guide(t["context_block"]) for t in turns_of(env))
    gm.open()
    await wait_for(lambda: env.runtime.store.scalar(
        "SELECT state FROM deliveries WHERE id = ?", (data["deliveries"][0]["id"],)) in ("done", "failed"))
    ga.open()
    await env.idle()
    return data, drain(queue)


@async_test
async def test_t02_05_a_two_employees_first_recognized_wins_and_both_lines_are_stripped(hermes_home):
    async with make_env(hermes_home) as env:
        data, events = await _two_way(
            env, [Delta("[[주제: 미라 제목]]\n미라 답"), Complete()], [Delta("[[주제: 아틀라스 제목]]\n아틀라스 답"), Complete()])
        tid = data["topic"]["id"]
        assert len(renamed(events)) == 1 and renamed(events)[0]["topic"]["title"] == "미라 제목"
        assert title_of(env, tid) == "미라 제목" and not pending(env, tid)
        m, a = (reply_of(env, d["id"]) for d in data["deliveries"])
        assert (m["text"], a["text"]) == ("미라 답", "아틀라스 답")  # 나중 직원도 표시는 없지만 표식 줄은 떼어졌다
        assert no_mark_anywhere(events)


@async_test
async def test_t02_05_b_user_patch_first_wins(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Delta("[[주제: 직원 제목]]\n답"), Complete())
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        tid = data["topic"]["id"]
        await wait_for(lambda: len(turns_of(env)) == 1)
        await env.ok(await env.request("PATCH", f"/topics/{tid}", body={"title": "사용자 제목"}))
        assert not pending(env, tid)
        gate.open()
        await env.idle()
        events = drain(queue)
        assert title_of(env, tid) == "사용자 제목" and not pending(env, tid)
        assert [r["topic"]["title"] for r in renamed(events)] == ["사용자 제목"]
        assert reply_of(env, data["deliveries"][0]["id"])["text"] == "답"


@async_test
async def test_t02_05_c_same_title_as_derived_clears_mark_without_renamed_and_blocks_others(hermes_home):
    async with make_env(hermes_home) as env:
        data, events = await _two_way(
            env, [Delta("[[주제: 메일 확인해 줘]]\n미라 답"), Complete()], [Delta("[[주제: 다른 제목]]\n아틀라스 답"), Complete()])
        tid = data["topic"]["id"]
        assert renamed(events) == []
        assert not pending(env, tid) and title_of(env, tid) == "메일 확인해 줘"
        m, a = (reply_of(env, d["id"]) for d in data["deliveries"])
        assert (m["text"], a["text"]) == ("미라 답", "아틀라스 답")


@async_test
async def test_t02_05_d_after_c_retry_of_first_message_has_no_guide_and_keeps_mark(hermes_home):
    async with make_env(hermes_home) as env:
        data, _events = await _two_way(
            env, [Delta("[[주제: 메일 확인해 줘]]\n미라 답"), Complete()], [Raise(HermesError("가짜 실패"))])
        tid = data["topic"]["id"]
        atlas_delivery = data["deliveries"][1]["id"]
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (atlas_delivery,)) == "failed"
        assert not pending(env, tid)
        env.fake.script("atlas", Delta("[[주제: 재시도 제목]]\n재시도 답"), Complete())
        queue = env.runtime.bus.subscribe()
        retry = await env.ok(await env.post(f"/deliveries/{atlas_delivery}/retry"), 201)
        await env.idle()
        events = drain(queue)
        assert not has_title_guide(turns_of(env, "atlas")[-1]["context_block"])
        assert reply_of(env, retry["deliveries"][0]["id"])["text"] == "[[주제: 재시도 제목]]\n재시도 답"
        assert renamed(events) == [] and title_of(env, tid) == "메일 확인해 줘"


@async_test
async def test_t02_05_e_archived_topic_is_not_renamed_and_keeps_mark(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Delta("[[주제: 직원 제목]]\n답"), Complete())
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        tid = data["topic"]["id"]
        await wait_for(lambda: len(turns_of(env)) == 1)
        # 진행 중인 주제는 API로 보관할 수 없으므로 '알아본 순간 보관돼 있음'을 DB로 만든다(제목 적용 기준 ④)
        env.runtime.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (tid,))
        gate.open()
        await env.idle()
        events = drain(queue)
        assert renamed(events) == [] and pending(env, tid) and title_of(env, tid) == "메일 확인해 줘"
        assert reply_of(env, data["deliveries"][0]["id"])["text"] == "답"  # 안내를 붙였으므로 줄은 뗀다
        # 순수 적용 함수도 같은 결과
        assert topic_title.apply_title(env.runtime.store, tid, "다른 제목") is False and pending(env, tid)


@async_test
async def test_t02_05_f_empty_title_keeps_mark_and_next_employee_applies(hermes_home):
    async with make_env(hermes_home) as env:
        data, events = await _two_way(
            env, [Delta("[[주제:   ]]\n미라 답"), Complete()], [Delta("[[주제: 아틀라스 제목]]\n아틀라스 답"), Complete()])
        tid = data["topic"]["id"]
        m, a = (reply_of(env, d["id"]) for d in data["deliveries"])
        assert (m["text"], a["text"]) == ("미라 답", "아틀라스 답")
        assert [r["topic"]["title"] for r in renamed(events)] == ["아틀라스 제목"]
        assert title_of(env, tid) == "아틀라스 제목" and not pending(env, tid)


@async_test
async def test_t02_05_f_empty_title_alone_keeps_mark(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("[[주제:]]\n답"), Complete())
        data = await start(env, pid)
        await env.idle()
        tid = data["topic"]["id"]
        assert pending(env, tid) and title_of(env, tid) == "메일 확인해 줘"
        assert reply_of(env, data["deliveries"][0]["id"])["text"] == "답"


@async_test
async def test_t02_05_g_user_patch_after_guided_start_strips_line_everywhere(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        gate = Gate()
        raw = "[[주제: 직원 제목]]\n\n" + BODY
        env.fake.script("mira", Wait(gate), *[Delta(ch) for ch in raw], Complete())
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        tid = data["topic"]["id"]
        await wait_for(lambda: len(turns_of(env)) == 1)
        assert has_title_guide(turns_of(env)[0]["context_block"])  # 안내를 붙여 시작했다
        await env.ok(await env.request("PATCH", f"/topics/{tid}", body={"title": "사용자 제목"}))
        gate.open()
        await env.idle()
        events = drain(queue)
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert reply["text"] == BODY
        assert "".join(d["text"] for d in deltas_of(events, reply["id"])) == BODY
        assert completed_of(events, reply["id"])[0]["message"]["text"] == BODY
        assert no_mark_anywhere(events)
        assert title_of(env, tid) == "사용자 제목"
        assert [r["topic"]["title"] for r in renamed(events)] == ["사용자 제목"]  # 사용자의 1번뿐


# -- T-02-06 표식 도중 실패·중단 ------------------------------------------------------------------------------------
@async_test
async def test_t02_06_failure_before_mark_completes_keeps_text_as_received(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("[[주제: 미"), Delta("완"), Raise(HermesError("가짜 실패")))
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        await env.idle()
        events = drain(queue)
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert (reply["state"], reply["error_code"], reply["text"]) == ("failed", "hermes_error", "[[주제: 미완")
        assert "".join(d["text"] for d in deltas_of(events, reply["id"])) == "[[주제: 미완"
        assert completed_of(events, reply["id"])[0]["message"]["text"] == "[[주제: 미완"
        assert renamed(events) == [] and pending(env, data["topic"]["id"])


@async_test
async def test_t02_06_interrupt_before_mark_completes_keeps_text_as_received(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        gate = Gate()
        env.fake.script("mira", Delta("[[주제: 미완"), Wait(gate), Complete())
        data = await start(env, pid)
        tid = data["topic"]["id"]
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT state FROM deliveries WHERE id = ?", (data["deliveries"][0]["id"],)) == "running" and bool(turns_of(env)))
        await asyncio.sleep(0.05)
        out = await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        assert out["interrupted"] == [data["deliveries"][0]["id"]]
        await env.idle()
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert (reply["state"], reply["text"]) == ("cancelled", "[[주제: 미완")
        assert pending(env, tid)


@pytest.mark.parametrize("chunks, expected_text", [
    (["[[주제: 완성]]\n본문 일"], "본문 일"),       # 표식 완성 뒤 본문 중에 실패
    (["[[주제: 완성]]", "\n"], ""),                  # 표식 줄까지만 받고 실패(뗄 범위가 끝나지 않은 채)
])
@async_test
async def test_t02_06_failure_after_mark_completes_strips_and_applies(hermes_home, chunks, expected_text):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", *[Delta(c) for c in chunks], Raise(HermesError("가짜 실패")))
        queue = env.runtime.bus.subscribe()
        data = await start(env, pid)
        await env.idle()
        events = drain(queue)
        tid = data["topic"]["id"]
        reply = reply_of(env, data["deliveries"][0]["id"])
        assert (reply["state"], reply["text"]) == ("failed", expected_text)
        assert "".join(d["text"] for d in deltas_of(events, reply["id"])) == expected_text
        assert no_mark_anywhere(events)
        assert title_of(env, tid) == "완성" and not pending(env, tid) and len(renamed(events)) == 1
