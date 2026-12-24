"""T4·T5 전달 계약. 실제 외부 문서 편집 결과는 이 시험에서 판정하지 않는다."""

import pytest

from fake_hermes import Complete, Raise
from harness import async_test, make_env, messages, new_topic, send, without_artifact_guide
from head.test_acceptance_delegation import HEAD, delegate, stage, turns
from hejo_app.document_guide import GUIDE_TEXT
from hejo_app.runner import HermesUnavailable
from stage6_util import ok_message, upload
from test_stage10_resume import _customer_topic

MARKER = "[HEJO 공통 작업 안내]"


@async_test
async def test_head_delegation_and_report_each_receive_one_guide_before_private_context(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        original = "ABC와 Abc  두 행 중 수정 대상을 확인해 줘"
        instruction = "비고 열이 없으면 먼저 물어봐"
        _, linked = await delegate(env, topic, project, text=original, instruction=instruction)
        await env.idle()
        first, report = turns(env, HEAD)
        worker, = turns(env, "atlas")
        for turn, marker in ((first, "[HEJO 헤드 안내]"), (worker, "[HEJO 헤드 브리핑]")):
            block = without_artifact_guide(turn["context_block"])
            assert block.count(MARKER) == 1
            assert block.startswith("[HEJO 서식 안내]")
            assert block.split("\n\n")[1].startswith(MARKER + "\n")
            assert block.split("\n\n")[2].startswith(marker)
        assert first["text"] == original and worker["text"] == instruction
        assert original in worker["context_block"].split("[HEJO 헤드 브리핑]")[1]
        assert report["text"].startswith("[HEJO 위임 결과]")
        assert report["context_block"].startswith(MARKER + "\n")
        assert report["context_block"].count(MARKER) == 1
        for tid in (topic, linked["topic_id"]):
            assert MARKER not in str(await messages(env, tid))


@async_test
async def test_retry_and_followup_keep_document_rules_without_formatting_or_attachment_changes(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/settings", {"format_guide": False}))
        _, topic = await new_topic(env, ("mira",))
        file = await upload(env, topic, "table.png")
        env.fake.script("mira", Raise(HermesUnavailable("중단")))
        text = "ABC, Abc, A BC 중 기존 행의 비고만 수정해 줘"
        sent = await ok_message(env, topic, text=text, to=["mira"], attachments=[file["id"]])
        await env.idle()
        failed = sent["deliveries"][0]["id"]
        await env.ok(await env.post(f"/deliveries/{failed}/retry"), 201)
        await env.idle()
        await send(env, topic, "반영 여부 확인", ["mira"])
        await env.idle()
        first, retry, followup = turns(env, "mira")
        assert first["text"] == retry["text"] == text
        assert first["attachments"] == retry["attachments"]
        assert [a["name"] for a in retry["attachments"]] == ["table.png"]
        guide = without_artifact_guide(first["context_block"])
        assert guide == retry["context_block"] == followup["context_block"]
        assert guide.startswith(MARKER + "\n") and guide.count(MARKER) == 1
        for rule in ("원본과 구조", "부분 수정 기능", "대소문자와 공백", "기존 항목", "하나로 특정되지 않으면 먼저 질문",
                     "clarify", "원래 관제실", "제자리", "나머지 셀·서식·링크", "부분 수정이 불가능하면 이유",
                     "구조 변경", "복제·재생성·삭제", "실행 전에 사용자에게 확인", "기존 승인 절차",
                     "다시 쓰기 전에 반영 상태", "완료 전에는 재조회", "누락·중복·요청 외 변경"):
            assert rule in guide


def test_clear_deletion_is_not_asked_twice_but_approval_stays():
    line, = [line for line in GUIDE_TEXT.splitlines() if "삭제" in line]
    for rule in ("요청에 없는 구조 변경(열 추가 등)·복제·재생성·삭제는 실행 전에 사용자에게 확인",
                 "대상과 삭제를 분명히 지시했으면 말로 다시 묻지 말고 진행", "승인 카드가 뜨면 그것이 확인",
                 "대상이 불명확한 삭제는 먼저 질문", "반드시 기존 승인 절차", "건너뛰거나 우회하지 마세요"):
        assert rule in line, rule


@async_test
async def test_guide_does_not_consume_the_context_limit(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("atlas", Complete(text="가" * 4100))
        await send(env, topic, "기존 표", ["atlas"])
        await env.idle()
        await send(env, topic, "확인", ["mira"])
        await env.idle()
        turn, = turns(env, "mira")
        formatting, guide, context = without_artifact_guide(turn["context_block"]).split("\n\n")
        assert formatting.startswith("[HEJO 서식 안내]") and guide.startswith(MARKER + "\n")
        assert context == ("atlas: " + "가" * 4100)[:4000]


@pytest.mark.parametrize("missing", ["origin", "origin_session_id"])
@async_test
async def test_either_customer_signal_excludes_guide_even_after_compression_and_settings_change(hermes_home, missing):
    async with make_env(hermes_home) as env:
        _, topic = await _customer_topic(env)
        env.runtime.store.run(f"UPDATE topics SET {missing} = NULL WHERE id = ?", (topic,))
        await send(env, topic, "승인", ["mira"])
        await env.idle()
        env.fake.compress_result = {"used": 100, "limit": 200000}
        assert (await env.ok(await env.post(f"/topics/{topic}/agents/mira/compress", {})))["compressed"]
        await env.ok(await env.put("/settings", {"format_guide": False}))
        for text in ("거절", "종결"):
            await send(env, topic, text, ["mira"])
            await env.idle()
        assert [(t["text"], t["context_block"]) for t in turns(env, "mira")] == [
            ("승인", None), ("거절", None), ("종결", None)]
        await send(env, topic, "확인", ["atlas"])
        await env.idle()
        other, = turns(env, "atlas")
        assert MARKER not in (other["context_block"] or "")
