"""실시간 게이트웨이 도구 쌍부터 헤드 사진과 완료 이벤트, 재조회 및 만료까지."""
import asyncio
import base64
import hashlib
import json
from unittest.mock import AsyncMock

import pytest

from fake_hermes import Complete, FakeHermes, Gate, Raise, Wait
from harness import async_test, make_env, messages, new_topic, parse_sse, send, wait_for
from head.test_acceptance_delegation import HEAD, FakePhotos, ask_head, stage, tool, turns
from hejo_app import attachments, engine
from hejo_app.adapter import GatewayRunner, HermesError
from hejo_app.head import browser_cdp, search_screen
from test_secure_input_processes import _Pool

URL = "https://example.com/search?q=synthetic"
ENDPOINT = "http://127.0.0.1:9"
JPEG = b"\xff\xd8\xffsynthetic-pixels\xff\xd9"
DIGEST = hashlib.sha256(URL.encode()).hexdigest()


SHOT = (JPEG, (ENDPOINT, "P1", "L1"))  # capture_search는 그림과 찍힌 문서를 함께 준다(인증 화면 보호, 설계 4.6)


def _runner(monkeypatch):
    pool = _Pool()
    fake = FakeHermes.with_team()
    fake.run_turn = GatewayRunner(pool).run_turn
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: ENDPOINT)
    # 이 브라우저에는 인증 카드가 뜬 적 있는 문서가 없다(시작 표식이 비어 있다).
    monkeypatch.setattr("hejo_app.head.auth_watch.open_documents", AsyncMock(return_value=frozenset()))
    return fake, pool


async def _answer(env, pool, topic, profile=HEAD, status="complete"):
    await send(env, topic, "검색", [profile])
    await wait_for(lambda: pool.session is not None)
    tool = dict(name="browser_exec", tool_id="call", args={"code": f"new_tab('{URL}')"})
    pool.event(5, "tool.start", tool)
    pool.event(6, "tool.complete", dict(tool, result=json.dumps(
        {"success": True, "exit_code": 0, "output": "private-result"}), is_error=False))
    pool.event(7, "message.complete", {"status": status, "text": "검색 결과입니다."})
    await env.idle()


@async_test
async def test_completed_search_attachment(hermes_home, monkeypatch, caplog):
    fake, pool = _runner(monkeypatch)
    capture = AsyncMock(return_value=SHOT)
    monkeypatch.setattr(search_screen, "capture_search", capture)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await stage(env)
        async with env.stream() as stream:
            await _answer(env, pool, tid)
            await stream.read_until(lambda t: "event: message.completed" in t)
            await stream.close()
        capture.assert_awaited_once_with(ENDPOINT, DIGEST, None)
        _, reply = await messages(env, tid)
        [photo] = reply["attachments"]
        assert photo == {"id": photo["id"], "name": "검색 결과.jpg", "mime": "image/jpeg",
                         "size": len(JPEG), "kind": "image"}
        [event] = [e for e in parse_sse(stream.text)[0] if e.event == "message.completed"]
        assert event.data["message"] == reply
        for marker in (URL, DIGEST, "private-result", "synthetic-pixels", base64.b64encode(JPEG).decode()):
            assert marker not in stream.text + caplog.text + repr(reply)
        store = env.runtime.store
        aid = photo["id"]
        path = f"/topics/{tid}/attachments/{aid}"
        data = await env.ok(await env.get(path))
        assert base64.b64decode(data["data_base64"]) == JPEG
        assert attachments.attachment_path(store, aid).stat().st_mode & 0o777 == 0o600
        _, other = await new_topic(env, name="다른 주제")
        assert (await env.get(f"/topics/{other}/attachments/{aid}")).status_code == 404
        blocked = await env.post(f"/topics/{tid}/messages", {"text": "다시", "attachments": [aid]})
        assert blocked.status_code == 404 and blocked.json()["error"]["code"] == "attachment_not_found"
        assert len(await messages(env, tid)) == 2
        env.runtime.engine._finish(reply["delivery_id"], message_state="completed", delivery_state="done",
                                   error_code=None, error_message=None, text="중복", photo=JPEG)
        assert (await messages(env, tid))[-1] == reply
        assert len(list(attachments.attachments_dir(store).iterdir())) == 1
        env.clock.advance(7 * 86400 + 1)
        assert "attachments" not in (await messages(env, tid))[-1]
        assert (await env.get(path)).status_code == 404
        assert attachments.sweep(store) == 1
        assert not attachments.attachment_path(store, aid).exists()


@pytest.mark.parametrize("case", ["other", "interrupted", "timeout", "exception", "storage", "row",
                                 "rotation", "endpoint", "pending", "delegated", "closed"])
@async_test
async def test_omitted_or_failed_photo_does_not_break_delivery(hermes_home, monkeypatch, case):
    fake, pool = _runner(monkeypatch)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await stage(env)
        store = env.runtime.store

        def fail(*args):
            raise OSError("no storage")

        async def capture(*args):
            if case == "timeout":
                await asyncio.sleep(2)
            if case == "exception":
                raise ValueError("no capture")
            if case == "rotation":
                head = env.runtime.head
                head.scope.assign("atlas", "")
                head.scope.assign(HEAD, "")
            if case == "endpoint":
                monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: None)
            if case == "closed":
                delivery = store.scalar("SELECT id FROM deliveries WHERE state='running'")
                env.runtime.engine._finish(delivery, message_state="cancelled", delivery_state="failed",
                                           error_code="interrupted", error_message="중단", text=None)
            return SHOT

        shot = AsyncMock(side_effect=capture)
        monkeypatch.setattr(search_screen, "capture_search", shot)
        if case == "timeout":
            monkeypatch.setattr(engine, "SEARCH_PHOTO_TIMEOUT", .1)
        if case in ("storage", "row"):
            monkeypatch.setattr(attachments, "write_file" if case == "storage" else "insert_row", fail)
        if case == "pending":
            # 대기 중인 보안 입력 카드가 있으면 screen_ticket이 None이라 찍지 않는다(하나뿐인 판정).
            env.runtime.service.secure_inputs.create(
                profile="other", session="pending", topic_id="other", mode="text", label="인증", live=lambda: True,
                focus=browser_cdp.Focus(ENDPOINT, "P9", "ws://127.0.0.1:9/devtools/page/P9", "https://example.com", 7))
        if case == "delegated":
            monkeypatch.setattr(env.runtime.head.mem, "delegations_linked", lambda _: [object()])
        await _answer(env, pool, tid, profile="atlas" if case == "other" else HEAD,
                      status="interrupted" if case == "interrupted" else "complete")
        reply = (await messages(env, tid))[-1]
        assert "attachments" not in reply
        assert reply["state"] == {"interrupted": "failed", "closed": "cancelled"}.get(case, "completed")
        if reply["state"] == "completed":
            assert reply["text"] == "검색 결과입니다."
        assert shot.await_count == int(case not in ("other", "interrupted", "pending", "delegated"))
        assert store.scalar("SELECT count(*) FROM attachments") == 0
        assert not list(attachments.attachments_dir(store).glob("*"))


# -- 사용자가 부탁한 결과 사진(계약 1.9.1절 **결과 사진**). 촬영은 대역이고 붙이기만 본다 ------------------------------------------
TAB = "HEJO_TAB " + "a" * 32 + " " + "b" * 32


def _files(env):
    store = env.runtime.store
    return store.scalar("SELECT count(*) FROM attachments"), len(list(attachments.attachments_dir(store).glob("*")))


def _checks(*answers):
    """확인 함수의 답을 차례로 준다(저장 직전, 저장 직후)."""
    left = list(answers)
    return lambda: left.pop(0)


async def _shot(env, topic, *steps):
    """헤드가 답하는 중에 사진을 찍고 `steps`로 답을 끝낸다. (전달 id, 마지막 답)."""
    gate = Gate()
    env.fake.script(HEAD, Wait(gate), *steps)
    before = len(turns(env, HEAD))
    sent = await send(env, topic, "예약 화면을 사진으로 남겨 줘", [HEAD])
    await wait_for(lambda: len(turns(env, HEAD)) > before)
    assert tool(turns(env, HEAD)[-1]["session"], action="photo", tab=TAB)["ok"]
    gate.open()
    await env.idle()
    return sent["deliveries"][0]["id"], (await messages(env, topic))[-1]


@async_test
async def test_result_photo_is_attached_to_the_completed_answer(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        delivery, reply = await _shot(env, tid, Complete(text="예약했어요"))
        [photo] = reply["attachments"]
        assert photo == {"id": photo["id"], "name": "결과 화면.jpg", "mime": "image/jpeg",
                         "size": len(FakePhotos.IMAGE), "kind": "image"}
        data = await env.ok(await env.get(f"/topics/{tid}/attachments/{photo['id']}"))
        assert base64.b64decode(data["data_base64"]) == FakePhotos.IMAGE
        assert photos.shots == {} and set(photos.popped) == {delivery}
        # 다음 답에는 붙지 않는다
        await send(env, tid, "고마워", [HEAD])
        await env.idle()
        assert "attachments" not in (await messages(env, tid))[-1] and _files(env) == (1, 1)


@pytest.mark.parametrize("case", ["failed", "stream", "blocked", "blocked_after_save"])
@async_test
async def test_result_photo_is_discarded(hermes_home, case):
    async with make_env(hermes_home) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        if case.startswith("blocked"):
            photos.check = _checks(*((False,) if case == "blocked" else (True, False)))
        end = {"failed": Complete(status="error"), "stream": Raise(HermesError("끊김"))}.get(case, Complete(text="예약했어요"))
        _, reply = await _shot(env, tid, end)
        assert reply["state"] == ("completed" if case.startswith("blocked") else "failed")
        assert "attachments" not in reply and photos.shots == {} and _files(env) == (0, 0)


@async_test
async def test_result_photo_is_discarded_when_the_user_stops_the_answer(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        _, session, gate = await ask_head(env, tid, "예약해 줘")
        assert tool(session, action="photo", tab=TAB)["ok"]
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        gate.open()
        await env.idle()
        reply = (await messages(env, tid))[-1]
        assert reply["state"] == "cancelled" and "attachments" not in reply
        assert photos.shots == {} and _files(env) == (0, 0)


@pytest.mark.parametrize("follow_up", [False, True])
@async_test
async def test_result_photo_taken_while_the_answer_is_closing_is_discarded(hermes_home, follow_up):
    """엔진이 사진을 꺼낸 뒤 전달을 닫기 전에 촬영이 끝나도 사진이 메모리에 남지 않는다."""
    async with make_env(hermes_home) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        engine, late = env.runtime.engine, []
        _, session, gate = await ask_head(env, tid, "예약해 줘")
        if follow_up:
            gate.open()
            await env.idle()
            gate = Gate()
            env.fake.auto_turn(session, Wait(gate), Complete(text="예약했어요"))
            await wait_for(lambda: env.runtime.store.scalar("SELECT id FROM deliveries WHERE follow_up_of IS NOT NULL"))
        cancel = engine.devices.cancel

        def closing(delivery_id):  # `_finish`의 첫 줄. 이 턴에서 처음 꺼내는 순간 촬영이 끝나게 한다
            pop = photos.pop

            def first(key):
                photos.pop = pop
                shot = pop(key)
                late.append(tool(session, action="photo", tab=TAB)["ok"])
                return shot

            photos.pop = first
            return cancel(delivery_id)

        engine.devices.cancel = closing
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        gate.open()
        await env.idle()
        assert late and all(late) and photos.shots == {} and _files(env) == (0, 0)


@pytest.mark.parametrize("checks,names", [((True, True), ["결과 화면.jpg"]), ((True, False), []), ((False,), ["검색 결과.jpg"])])
@async_test
async def test_result_photo_comes_before_the_search_photo(hermes_home, monkeypatch, checks, names):
    fake, pool = _runner(monkeypatch)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        photos.check = _checks(*checks)

        async def capture(*args):  # 검색 사진을 찍는 때는 헤드의 턴이 아직 끝나지 않은 때다
            photos.take(HEAD, env.runtime.store.scalar("SELECT id FROM deliveries WHERE state='running'"), TAB)
            return SHOT

        monkeypatch.setattr(search_screen, "capture_search", capture)
        await _answer(env, pool, tid)
        reply = (await messages(env, tid))[-1]
        assert [a["name"] for a in reply.get("attachments", [])] == names
        assert photos.shots == {} and _files(env) == (len(names), len(names))


@pytest.mark.parametrize("text,shown", [("예약이 끝났어요", True), ("[SILENT]", False)])
@async_test
async def test_result_photo_on_a_follow_up_answer(hermes_home, text, shown):
    """후속 답에도 붙는다. 보일 내용이 없어 지워지는 후속 답이면 사진도 남지 않는다."""
    async with make_env(hermes_home) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        await send(env, tid, "예약이 끝나면 사진을 남겨 줘", [HEAD])
        await env.idle()
        session, gate = turns(env, HEAD)[-1]["session"], Gate()
        env.fake.auto_turn(session, Wait(gate), Complete(text=text))
        await wait_for(lambda: env.runtime.store.scalar("SELECT id FROM deliveries WHERE follow_up_of IS NOT NULL"))
        assert tool(session, action="photo", tab=TAB)["ok"]
        gate.open()
        await env.idle()
        replies = await messages(env, tid)
        assert len(replies) == (3 if shown else 2) and "attachments" not in replies[1]
        assert [a["name"] for a in replies[-1].get("attachments", [])] == (["결과 화면.jpg"] if shown else [])
        assert photos.shots == {} and _files(env) == (int(shown), int(shown))


@async_test
async def test_finishing_an_ended_delivery_leaves_no_result_photo(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await stage(env)
        photos = FakePhotos().install(env)
        sent = await send(env, tid, "안녕", [HEAD])
        await env.idle()
        delivery, before = sent["deliveries"][0]["id"], await messages(env, tid)
        photos.take(HEAD, delivery, TAB)
        env.runtime.engine._finish(delivery, message_state="completed", delivery_state="done", error_code=None,
                                   error_message=None, text="중복")
        assert photos.shots == {} and await messages(env, tid) == before and _files(env) == (0, 0)
        del env.runtime.engine.result_photos  # 이 부품이 없는 조립에서도 답은 끝난다
        await send(env, tid, "다시", [HEAD])
        await env.idle()
        assert (await messages(env, tid))[-1]["state"] == "completed"
